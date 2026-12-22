#!/usr/bin/env bash
# boost.sh 시험 — 임시 HOME 으로 스위치 파일 경로를 돌려 돈다. 시각 함수를 함께 쓰는 fable-pause.sh 와 status line 표시도 본다.
# 실제 ~/.local/state · ~/.local/bin 은 건드리지 않는다. 모두 통과하면 0, 하나라도 어긋나면 1.
# 사용: bash scripts/tests/boost.test.sh
set -euo pipefail

SCRIPTS="$(cd "$(dirname "$0")/.." && pwd)"
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
STATUSLINE="${REPO}/claude/scripts/statusline-command.sh"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/boost-test.XXXXXX")"
HOME_DIR="${ROOT}/home"
OUT="${ROOT}/out"
BIN="${HOME_DIR}/.local/bin"
STATE="${HOME_DIR}/.local/state/claude"
BOOST_FILE="${STATE}/boost-until"
PAUSE_FILE="${STATE}/fable-paused-until"
DEEPSEEK_FILE="${STATE}/use-deepseek"

passCount=0
failCount=0

cleanUp() {
  rm -rf "${ROOT}"
}

trap cleanUp EXIT

# 스크립트가 macOS 의 BSD date (-j · -r <초>) 를 쓴다 — Linux CI 에는 없다
if ! date -j -f "%Y-%m-%d" "2027-01-04" +%s >/dev/null 2>&1; then
  echo "  skip  BSD date 없음 (Linux) — 건너뜀"
  exit 0
fi

#--------------------------------------------------------------------------
# 단언
#--------------------------------------------------------------------------
pass() {
  passCount=$(( passCount + 1 ))
  echo "  ok    ${1}"
}

fail() {
  failCount=$(( failCount + 1 ))
  echo "  FAIL  ${1}"
}

assertEq() {
  local name="${1}"
  local expected="${2}"
  local actual="${3}"

  if [[ "${expected}" == "${actual}" ]]; then
    pass "${name}"
    return
  fi

  fail "${name} (기대: ${expected} / 실제: ${actual})"
}

assertTrue() {
  local name="${1}"

  shift

  if "$@"; then
    pass "${name}"
    return
  fi

  fail "${name}"
}

fileContains() {
  grep -qF -- "${2}" "${1}"
}

fileNotContains() {
  ! grep -qF -- "${2}" "${1}"
}

# 인자: 기대 epoch 초, 실제 값. 명령이 도는 동안 흐른 몇 초는 봐준다
isNear() {
  [[ "${2}" =~ ^[0-9]+$ ]] || return 1
  (( ${2} >= ${1} && ${2} <= ${1} + 5 ))
}

#--------------------------------------------------------------------------
# 도우미
#--------------------------------------------------------------------------
# 시험 장비의 스위치 경로 변수가 새어 들지 않게 비우고, macOS 기본 bash 로 돌린다
runIsolated() {
  env -u CLAUDE_BOOST_FILE -u CLAUDE_FABLE_PAUSE_FILE -u XDG_STATE_HOME HOME="${HOME_DIR}" "$@"
}

runBoost() {
  runIsolated /bin/bash "${SCRIPTS}/boost.sh" "$@" > "${OUT}/stdout" 2> "${OUT}/stderr"
}

runFable() {
  runIsolated /bin/bash "${SCRIPTS}/fable-pause.sh" "$@" > "${OUT}/stdout" 2> "${OUT}/stderr"
}

# status line 은 공백을 줄바꿈 없는 공백 (U+00A0) 으로 바꿔 찍는다 — 견주기 쉽게 되돌린다
runStatusline() {
  local raw
  raw=$(printf '{"model":{"display_name":"Opus"}}' | runIsolated /bin/bash "${STATUSLINE}")

  printf '%s\n' "${raw//$'\xC2\xA0'/ }" > "${OUT}/stdout"
}

resetState() {
  rm -rf "${STATE}"
  mkdir -p "${STATE}"
}

firstLine() {
  sed -n 1p "${1}"
}

# 인자: 이름, boost 인자…. 거부하고 (종료코드 2) 있던 스위치 파일을 그대로 두는지 본다
assertRejected() {
  local name="${1}" rc=0

  shift
  resetState
  printf '4102444800\nmanual\n' > "${BOOST_FILE}"
  runBoost "$@" || rc=$?

  assertEq "${name}: exit 2" 2 "${rc}"
  assertTrue "${name}: 오류 메시지" test -s "${OUT}/stderr"
  assertEq "${name}: 스위치 파일 그대로" $'4102444800\nmanual' "$(cat "${BOOST_FILE}")"
  assertEq "${name}: 임시 파일 없음" "boost-until" "$(ls "${STATE}")"
}

mkdir -p "${OUT}" "${BIN}"

#--------------------------------------------------------------------------
# 1. 켜기 — 생략 · 기간
#--------------------------------------------------------------------------
echo "1. 켜기 (생략 · 기간)"
rm -rf "${STATE}"
now=$(date +%s)
runBoost on
assertTrue "생략: 24시간 뒤" isNear $(( now + 86400 )) "$(firstLine "${BOOST_FILE}")"
assertEq "생략: 둘째 줄 manual" "manual" "$(sed -n 2p "${BOOST_FILE}")"
assertTrue "생략: 켜짐" fileContains "${OUT}/stdout" "boost: 켜짐"
assertTrue "생략: 남은 시간" fileContains "${OUT}/stdout" "(남은 24h0m)"
assertTrue "생략: 열린 세션 안내" fileContains "${OUT}/stdout" "열린 세션은 다음 메시지부터"
assertTrue "생략: 쉼 줄 없음" fileNotContains "${OUT}/stdout" "Fable 쉼"

for entry in 24h:86400 90m:5400 1h30m:5400 2d:172800; do
  resetState
  now=$(date +%s)
  runBoost on "${entry%%:*}"
  assertTrue "기간 ${entry%%:*}" isNear $(( now + ${entry##*:} )) "$(firstLine "${BOOST_FILE}")"
done

#--------------------------------------------------------------------------
# 2. 켜기 — 시각 (다음 그 시각)
#--------------------------------------------------------------------------
echo "2. 켜기 (시각)"
for offset in -7200 7200; do
  resetState
  now=$(date +%s)
  clock=$(date -r $(( now + offset )) +%H:%M)
  runBoost on "${clock}"
  until=$(firstLine "${BOOST_FILE}")
  assertEq "시각 ${offset}초: 그 시각" "${clock}:00" "$(date -r "${until}" +%H:%M:%S)"
  assertTrue "시각 ${offset}초: 앞으로 하루 안" test "${until}" -gt "${now}" -a "${until}" -le $(( now + 86405 ))
done

#--------------------------------------------------------------------------
# 3. 켜기 — 날짜
#--------------------------------------------------------------------------
echo "3. 켜기 (날짜)"
nextYear=$(( $(date +%Y) + 1 ))
leapYear=$(( (nextYear + 3) / 4 * 4 ))

resetState
runBoost on "${nextYear}-01-04T09:00"
assertEq "날짜 · 시각" "${nextYear}-01-04 09:00:00" "$(date -r "$(firstLine "${BOOST_FILE}")" '+%Y-%m-%d %H:%M:%S')"
assertTrue "다른 해: 연도까지 보임" fileContains "${OUT}/stdout" "켜짐 — ${nextYear}-01-04 09:00 까지"

resetState
runBoost on "${nextYear}-01-04"
assertEq "날짜만: 그날 00:00" "${nextYear}-01-04 00:00:00" "$(date -r "$(firstLine "${BOOST_FILE}")" '+%Y-%m-%d %H:%M:%S')"

resetState
runBoost on "${leapYear}-02-29"
assertEq "윤년 2월 29일" "${leapYear}-02-29 00:00:00" "$(date -r "$(firstLine "${BOOST_FILE}")" '+%Y-%m-%d %H:%M:%S')"

resetState
until=$(( $(date +%s) + 60 ))
printf '%s\nmanual\n' "${until}" > "${BOOST_FILE}"
runBoost

# 한 해의 마지막 1분에 돌면 끝나는 해가 달라 연도가 붙는다
expectedUntil=$(date -r "${until}" '+%m-%d %H:%M')
[[ "$(date -r "${until}" +%Y)" == "$(date +%Y)" ]] || expectedUntil=$(date -r "${until}" '+%Y-%m-%d %H:%M')
assertTrue "같은 해: 연도 없음" fileContains "${OUT}/stdout" "켜짐 — ${expectedUntil} 까지"

#--------------------------------------------------------------------------
# 4. 잘못된 입력 — 거부하고 스위치 파일을 바꾸지 않는다
#--------------------------------------------------------------------------
echo "4. 잘못된 입력"
assertRejected "지난 날짜" on 2020-01-04
assertTrue "지난 날짜: 까닭" fileContains "${OUT}/stderr" "이미 지난 기한입니다: 2020-01-04"
assertRejected "지난 날짜 · 시각" on 2020-01-04T09:00
assertRejected "없는 날짜" on "${nextYear}-02-30"
assertTrue "없는 날짜: 까닭" fileContains "${OUT}/stderr" "기한을 읽지 못했습니다: ${nextYear}-02-30"
assertRejected "없는 날짜 · 시각" on "${nextYear}-02-30T09:00"
assertRejected "평년 2월 29일" on "$(( leapYear + 1 ))-02-29"
assertRejected "없는 달" on "${nextYear}-13-01"
assertRejected "없는 시각 (날짜)" on "${nextYear}-01-04T25:00"
assertRejected "없는 시각" on 25:00
assertRejected "초까지 쓴 날짜" on "${nextYear}-01-04T09:00:00"
assertRejected "날짜와 시각을 띄어 씀" on "${nextYear}-01-04" 09:00
assertRejected "0 기간" on 0h
assertRejected "모르는 말" on tomorrow
assertRejected "모르는 명령" 24h

resetState
rc=0
runBoost on "${nextYear}-02-30" || rc=$?
assertEq "꺼진 채 거부: exit 2" 2 "${rc}"
assertTrue "꺼진 채 거부: 스위치 파일 없음" test ! -e "${BOOST_FILE}"

for flag in -h --help help; do
  rc=0
  runBoost "${flag}" || rc=$?
  assertEq "${flag}: exit 0" 0 "${rc}"
  assertTrue "${flag}: 사용법" fileContains "${OUT}/stderr" "사용: boost on"
done

#--------------------------------------------------------------------------
# 5. 끄기 · 지난 기한 · 깨진 파일
#--------------------------------------------------------------------------
echo "5. 끄기 · 꺼짐 판정"
resetState
runBoost on 2h
runBoost off
assertTrue "off: 스위치 파일 없음" test ! -e "${BOOST_FILE}"
assertTrue "off: 꺼짐" fileContains "${OUT}/stdout" "boost: 꺼짐"
rc=0
runBoost off || rc=$?
assertEq "꺼진 채 off: exit 0" 0 "${rc}"
runBoost status
assertTrue "파일 없음: 꺼짐" fileContains "${OUT}/stdout" "boost: 꺼짐"

for content in $'1000000000\nmanual' 'abc' '' '-5' '12 34'; do
  printf '%s\n' "${content}" > "${BOOST_FILE}"
  rc=0
  runBoost || rc=$?
  assertEq "꺼짐 판정 [${content%%$'\n'*}]: exit 0" 0 "${rc}"
  assertTrue "꺼짐 판정 [${content%%$'\n'*}]: 꺼짐" fileContains "${OUT}/stdout" "boost: 꺼짐"
  runStatusline
  assertTrue "꺼짐 판정 [${content%%$'\n'*}]: status line 에 없음" fileNotContains "${OUT}/stdout" "boost~"
done

printf '%s' $(( $(date +%s) + 3600 )) > "${BOOST_FILE}"
runBoost
assertTrue "줄바꿈 없는 한 줄: 켜짐" fileContains "${OUT}/stdout" "boost: 켜짐"

#--------------------------------------------------------------------------
# 6. 쉼과 겹침 · status line
#--------------------------------------------------------------------------
echo "6. 쉼과 겹침 · status line"
resetState
runStatusline
assertTrue "둘 다 꺼짐: 표시 없음" fileNotContains "${OUT}/stdout" "boost~"
assertTrue "둘 다 꺼짐: 모델명은 보임" fileContains "${OUT}/stdout" "Opus"

runBoost on 2d
boostLabel="boost~$(date -r "$(firstLine "${BOOST_FILE}")" '+%m-%d %H:%M')"
runStatusline
assertTrue "boost 만: ${boostLabel}" fileContains "${OUT}/stdout" "${boostLabel}"
assertTrue "boost 만: 쉼 표시 없음" fileNotContains "${OUT}/stdout" "Fable쉼~"

runFable off 5h
runBoost status
assertTrue "겹침: boost 켜짐" fileContains "${OUT}/stdout" "boost: 켜짐"
assertTrue "겹침: 쉼이 먼저" fileContains "${OUT}/stdout" "Fable 쉼이 먼저라 지금은 Opus"
runStatusline
assertTrue "겹침: 쉼 표시" fileContains "${OUT}/stdout" "Fable쉼~$(date -r "$(firstLine "${PAUSE_FILE}")" '+%H:%M')"
assertTrue "겹침: boost 표시 없음" fileNotContains "${OUT}/stdout" "boost~"

printf '1000000000\nmanual\n' > "${PAUSE_FILE}"
runBoost status
assertTrue "지난 쉼: 쉼 줄 없음" fileNotContains "${OUT}/stdout" "Fable 쉼"
runStatusline
assertTrue "지난 쉼: boost 표시" fileContains "${OUT}/stdout" "${boostLabel}"

deepseekLine="DeepSeek 모드가 먼저라 지금은 적용되지 않음 — ds off 하면 다시 적용"

resetState
touch "${DEEPSEEK_FILE}"
runBoost status
assertEq "DeepSeek 만: boost status 그대로" "boost: 꺼짐 — 세션은 원래 모델 규칙을 따름" "$(cat "${OUT}/stdout")"
runStatusline
assertTrue "DeepSeek 만: DeepSeek모드 표시" fileContains "${OUT}/stdout" "DeepSeek모드"
assertTrue "DeepSeek 만: boost 표시 없음" fileNotContains "${OUT}/stdout" "boost~"

resetState
runBoost on 2d
boostLabel="boost~$(date -r "$(firstLine "${BOOST_FILE}")" '+%m-%d %H:%M')"
touch "${DEEPSEEK_FILE}"
runBoost status
assertTrue "boost + DeepSeek: 첫 줄은 켜짐" fileContains "${OUT}/stdout" "boost: 켜짐"
assertEq "boost + DeepSeek: 둘째 줄" "${deepseekLine}" "$(sed -n 2p "${OUT}/stdout")"
runStatusline
assertTrue "boost + DeepSeek: DeepSeek모드 표시" fileContains "${OUT}/stdout" "DeepSeek모드"
assertTrue "boost + DeepSeek: boost 표시 없음" fileNotContains "${OUT}/stdout" "boost~"

runFable off 5h
runBoost status
assertEq "boost + 쉼 + DeepSeek: 둘째 줄" "${deepseekLine}" "$(sed -n 2p "${OUT}/stdout")"
assertTrue "boost + 쉼 + DeepSeek: 쉼 줄 없음" fileNotContains "${OUT}/stdout" "Fable 쉼"
runStatusline
assertTrue "boost + 쉼 + DeepSeek: DeepSeek모드 표시" fileContains "${OUT}/stdout" "DeepSeek모드"
assertTrue "boost + 쉼 + DeepSeek: 쉼 표시 없음" fileNotContains "${OUT}/stdout" "Fable쉼~"
assertTrue "boost + 쉼 + DeepSeek: boost 표시 없음" fileNotContains "${OUT}/stdout" "boost~"

rm "${DEEPSEEK_FILE}"
runBoost status
assertTrue "DeepSeek 끔: 쉼 줄 돌아옴" fileContains "${OUT}/stdout" "Fable 쉼이 먼저라 지금은 Opus"
assertTrue "DeepSeek 끔: DeepSeek 줄 없음" fileNotContains "${OUT}/stdout" "DeepSeek"
runStatusline
assertTrue "DeepSeek 끔: 쉼 표시 돌아옴" fileContains "${OUT}/stdout" "Fable쉼~"
assertTrue "DeepSeek 끔: DeepSeek모드 없음" fileNotContains "${OUT}/stdout" "DeepSeek모드"

rm "${PAUSE_FILE}"
runBoost status
assertTrue "DeepSeek · 쉼 끔: boost 줄만" test "$(wc -l < "${OUT}/stdout")" -eq 1
runStatusline
assertTrue "DeepSeek · 쉼 끔: boost 표시 돌아옴" fileContains "${OUT}/stdout" "${boostLabel}"

#--------------------------------------------------------------------------
# 7. 심링크로 부르기 · 경로 덮기
#--------------------------------------------------------------------------
echo "7. 심링크 · 경로 덮기"
resetState
ln -s "${SCRIPTS}/boost.sh" "${BIN}/boost"
ln -s "${SCRIPTS}/fable-pause.sh" "${BIN}/fable"
ln -s boost "${BIN}/boost-again"

runIsolated PATH="${BIN}:/usr/bin:/bin" boost on 2h > "${OUT}/stdout"
assertTrue "PATH 의 심링크: 켜짐" fileContains "${OUT}/stdout" "boost: 켜짐"
(cd / && runIsolated "${BIN}/boost-again" status) > "${OUT}/stdout"
assertTrue "상대 경로 심링크를 거친 심링크: 켜짐" fileContains "${OUT}/stdout" "boost: 켜짐"
(cd "${BIN}" && runIsolated ./boost off) > "${OUT}/stdout"
assertTrue "상대 경로로 부른 심링크: 꺼짐" fileContains "${OUT}/stdout" "boost: 꺼짐"
runIsolated PATH="${BIN}:/usr/bin:/bin" fable off 90m > "${OUT}/stdout"
assertTrue "fable 심링크: 켜짐" fileContains "${OUT}/stdout" "Fable 쉼: 켜짐"

resetState
runIsolated CLAUDE_BOOST_FILE="${ROOT}/custom/boost" /bin/bash "${SCRIPTS}/boost.sh" on > "${OUT}/stdout"
assertTrue "CLAUDE_BOOST_FILE: 그 파일에 씀" test -s "${ROOT}/custom/boost"
runIsolated XDG_STATE_HOME="${ROOT}/xdg" /bin/bash "${SCRIPTS}/boost.sh" on > "${OUT}/stdout"
assertTrue "XDG_STATE_HOME: 그 아래에 씀" test -s "${ROOT}/xdg/claude/boost-until"
assertTrue "기본 경로에는 쓰지 않음" test ! -e "${BOOST_FILE}"

#--------------------------------------------------------------------------
# 8. fable 은 그대로
#--------------------------------------------------------------------------
echo "8. fable off · on · status"
resetState
now=$(date +%s)
runFable off
until=$(firstLine "${PAUSE_FILE}")
assertTrue "off: 5시간 뒤" isNear $(( now + 18000 )) "${until}"
assertEq "off: 둘째 줄 manual" "manual" "$(sed -n 2p "${PAUSE_FILE}")"
expected="Fable 쉼: 켜짐 — $(date -r "${until}" '+%m-%d %H:%M') 까지 (남은 5h0m) · manual — 새 세션 · 하위 세션 · Fable 서브에이전트는 Opus"
assertEq "off: 출력" "${expected}"$'\n'"이미 떠 있는 Fable 세션은 그 세션에서 /model opus 로 바꿉니다" "$(cat "${OUT}/stdout")"
runFable status
assertEq "status (켜짐): 출력" "${expected}" "$(cat "${OUT}/stdout")"
runFable on
expected="Fable 쉼: 꺼짐 — 새 세션은 원래 모델 (대화형 메인 · 태스크 세션 · 해석형 하위 세션은 Fable)"
assertEq "on: 출력" "${expected}" "$(cat "${OUT}/stdout")"
assertTrue "on: 스위치 파일 없음" test ! -e "${PAUSE_FILE}"
runFable
assertEq "인자 없음: status 와 같음" "${expected}" "$(cat "${OUT}/stdout")"

fableUsage="사용: fable off [기간 — 5h · 90m · 1h30m · 2d · 14:30, 기본 5h] | fable on | fable status"

for spec in "${nextYear}-01-04" "${nextYear}-01-04T09:00" 25:00; do
  rc=0
  runFable off "${spec}" || rc=$?
  assertEq "off ${spec}: exit 2" 2 "${rc}"
  assertEq "off ${spec}: 메시지" "기간을 읽지 못했습니다: ${spec}"$'\n'"${fableUsage}" "$(cat "${OUT}/stderr")"
  assertTrue "off ${spec}: 스위치 파일 없음" test ! -e "${PAUSE_FILE}"
done

rc=0
runFable bogus || rc=$?
assertEq "모르는 명령: exit 2" 2 "${rc}"
assertEq "모르는 명령: 사용법" "${fableUsage}" "$(cat "${OUT}/stderr")"

#--------------------------------------------------------------------------
# 9. make sync 가 링크한다
#--------------------------------------------------------------------------
echo "9. make sync 연결"
assertTrue "Makefile 링크 목록에 있음" fileContains "${REPO}/Makefile" "scripts/boost.sh:.local/bin/boost"

echo
echo "통과 ${passCount} · 실패 ${failCount}"

if (( failCount > 0 )); then
  exit 1
fi

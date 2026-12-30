#!/usr/bin/env bash
# 메뉴 막대 플러그인 (swiftbar/dotfiles.5m.sh) 시험 — 격리 HOME 의 상태 파일로 업데이트 부분과 합친 모양을 확인한다.
# 하네스 점검 부분의 줄 · 날짜 셈은 harness-check.test.sh 가 본다. SwiftBar · launchctl · 갱신 스크립트는 부르지 않는다.
# 모두 통과하면 0, 하나라도 어긋나면 1. 사용: bash scripts/tests/dotfiles-menu.test.sh
set -euo pipefail

REPO="$(cd "$(dirname "$0")/../.." && pwd)"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/dotfiles-menu-test.XXXXXX")"
HOME_DIR="${ROOT}/home"
MENU="${ROOT}/menu"
MENU_ERRORS="${ROOT}/menu-stderr"

UPDATER="${HOME_DIR}/.local/bin/dotfiles-auto-update"
UPDATE_STATE="${HOME_DIR}/.local/state/dotfiles-update"
UPDATE_LOG="${HOME_DIR}/Library/Logs/dotfiles-auto-update.log"
CHECK_STATE="${HOME_DIR}/.local/state/harness-check"
ENABLED="${HOME_DIR}/.config/dotfiles/harness-check"
CHECKER="${HOME_DIR}/.local/bin/harness-check"

NOW=1798558200   # 2026-12-29 15:30 UTC
DAY=86400
TEXT_COLOR="color=#1d1d1f,#f5f5f7"

passCount=0
failCount=0

cleanUp() {
  rm -rf "${ROOT}"
}

trap cleanUp EXIT

pass() {
  passCount=$(( passCount + 1 ))
  echo "  ok    ${1}"
}

fail() {
  failCount=$(( failCount + 1 ))
  echo "  FAIL  ${1}"
}

assertEq() {
  if [[ "${2}" == "${3}" ]]; then
    pass "${1}"
    return
  fi

  fail "${1} (기대: ${2} / 실제: ${3})"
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

menuTitle() {
  head -n 1 "${MENU}"
}

menuHas() {
  grep -qxF -- "${1}" "${MENU}"
}

menuLacks() {
  ! grep -qF -- "${1}" "${MENU}"
}

# 인자: 줄. 그 바로 다음 줄을 출력한다
lineAfter() {
  grep -xF -A 1 -- "${1}" "${MENU}" | tail -n 1
}

# 인자: 환경 변수... (FRAME=3 처럼)
runMenu() {
  env -i HOME="${HOME_DIR}" TZ=UTC DOTFILES_MENU_NOW="${NOW}" "$@" /bin/bash "${REPO}/swiftbar/dotfiles.5m.sh" > "${MENU}" 2>"${MENU_ERRORS}"
}

# 인자: 대상, 상태, 상세, 시작 epoch, 메뉴 줄
addStatus() {
  printf '%s\t%s\t%s\t%s\t%s\n' "$@" >> "${UPDATE_STATE}/status"
}

# 인자: 마지막 실행 epoch
addLastRun() {
  printf 'last_run\t표시용 시각\t%s\n' "${1}" >> "${UPDATE_STATE}/status"
}

writeNormalStatus() {
  rm -f "${UPDATE_STATE}/status"
  addStatus dotfiles latest "최신" "$(( NOW - 9 * DAY ))" "dotfiles: 최신"
  addStatus plugins latest "최신" "$(( NOW - 9 * DAY ))" "플러그인: 최신"
  addLastRun "$(( NOW - 4 * 3600 ))"
}

# 업데이트만 있는 장비 (점검 명령 없음). 갱신 스크립트는 불리면 흔적을 남기는 가짜다
resetWorld() {
  rm -rf "${HOME_DIR}"
  mkdir -p "$(dirname "${UPDATER}")" "${UPDATE_STATE}" "$(dirname "${UPDATE_LOG}")" "${CHECK_STATE}" "$(dirname "${ENABLED}")"
  printf '#!/bin/sh\ntouch "%s/called"\n' "${ROOT}" > "${UPDATER}"
  chmod +x "${UPDATER}"
  writeNormalStatus
}

# 점검 명령도 불리면 흔적을 남기는 가짜다
installChecker() {
  cp "${UPDATER}" "${CHECKER}"
}

enableCheck() {
  echo 30 > "${ENABLED}"
  echo "$(( NOW - 3600 ))" > "${CHECK_STATE}/enabled-at"
  echo "$(( NOW - 3600 ))" > "${CHECK_STATE}/last-success"
}

testNormal() {
  echo "1. 정상 · 꺼진 장비 · 없는 것"
  resetWorld
  runMenu
  assertEq "정상: 아이콘만" ":checklist:" "$(menuTitle)"
  assertTrue "정상: 부분 제목" menuHas "업데이트 | size=11 ${TEXT_COLOR}"
  assertTrue "정상: dotfiles" menuHas "dotfiles: 최신 | ${TEXT_COLOR}"
  assertTrue "정상: 플러그인" menuHas "플러그인: 최신 | ${TEXT_COLOR}"
  assertTrue "정상: 마지막 확인" menuHas "마지막 확인: 12월 29일 11:30 | color=gray"
  assertTrue "정상: 지금 업데이트" menuHas "지금 업데이트 | bash=${UPDATER} terminal=false refresh=true"
  assertTrue "정상: 로그 열기" menuHas "로그 열기 | bash=/usr/bin/open param1=-t param2=${UPDATE_LOG} terminal=false"
  assertTrue "정상: 주황 없음" menuLacks orange
  assertTrue "점검 명령 없음: 점검 부분 없음" menuLacks "점검"
  assertEq "점검 명령 없음: 구분선 하나" 1 "$(grep -cx -- '---' "${MENU}")"

  enableCheck
  runMenu
  assertEq "둘 다 정상: 아이콘만" ":checklist:" "$(menuTitle)"
  assertEq "둘 다 정상: 부분 사이의 구분선" "하네스 점검 | size=11 ${TEXT_COLOR}" "$(grep -x -A 1 -- '---' "${MENU}" | tail -n 1)"
  assertEq "둘 다 정상: 구분선 둘" 2 "$(grep -cx -- '---' "${MENU}")"

  rm "${UPDATER}"
  runMenu
  assertTrue "갱신 스크립트 없음: 업데이트 부분 없음" menuLacks "업데이트"
  assertTrue "갱신 스크립트 없음: 점검 부분은 보임" menuHas "하네스 점검 | size=11 ${TEXT_COLOR}"

  rm "${ENABLED}"
  runMenu
  assertEq "둘 다 없음: 출력 없음" "" "$(cat "${MENU}" "${MENU_ERRORS}")"

  resetWorld
  rm "${UPDATE_STATE}/status"
  runMenu
  assertEq "상태 파일 없음: 아이콘만" ":checklist:" "$(menuTitle)"
  assertTrue "상태 파일 없음: 말함" menuHas "아직 확인한 적 없음 | color=gray"
  assertTrue "상태 파일 없음: 지금 업데이트" menuHas "지금 업데이트 | bash=${UPDATER} terminal=false refresh=true"
  assertEq "상태 파일 없음: 오류 없음" "" "$(cat "${MENU_ERRORS}")"
}

testDisabledCheck() {
  local section

  section="$(printf '%s\n' "---" "하네스 점검 | size=11 ${TEXT_COLOR}" "꺼짐 | color=gray" \
    "이 장비에서 켜기 | bash=${CHECKER} param1=--enable terminal=false refresh=true")"

  echo "1-1. 꺼진 하네스 점검"
  resetWorld
  installChecker
  runMenu
  assertEq "꺼짐: 아이콘만" ":checklist:" "$(menuTitle)"
  assertEq "꺼짐: 업데이트 뒤에 제목 · 꺼짐 · 켜기만" "${section}" "$(sed '1,/^로그 열기 /d' "${MENU}")"
  assertEq "꺼짐: 오류 없음" "" "$(cat "${MENU_ERRORS}")"
  cp "${MENU}" "${MENU}.clean"

  printf 'a\nb\n' > "${CHECK_STATE}/unread"
  printf '%s\t이유\t할 일\n' "$(( NOW - 60 ))" > "${CHECK_STATE}/last-failure"
  echo "$(( NOW - 60 )) 3" > "${CHECK_STATE}/failures"
  echo "$(( NOW - 60 ))" > "${CHECK_STATE}/skipped-busy"
  echo "$(( NOW - 90 * DAY ))" > "${CHECK_STATE}/enabled-at"
  touch "${CHECK_STATE}/mail-failed" "${CHECK_STATE}/report.md"
  mkdir "${CHECK_STATE}/lock"
  echo "$$" > "${CHECK_STATE}/lock/pid"
  echo "$(( NOW - 60 ))" > "${CHECK_STATE}/lock/started"
  runMenu
  assertEq "꺼짐 + 남은 상태 파일: 제목과 메뉴가 그대로" "$(cat "${MENU}.clean")" "$(cat "${MENU}")"

  echo 30 > "${ENABLED}"
  runMenu
  assertEq "같은 상태 파일로 켜짐: 도는 중" "점검 중… | sfimage=progress.indicator" "$(menuTitle)"
  assertTrue "켜짐: 끄기" menuHas "이 장비에서 끄기 | bash=${CHECKER} param1=--disable terminal=false refresh=true"
  assertTrue "켜짐: 켜기 없음" menuLacks "이 장비에서 켜기"
  assertTrue "켜짐: 꺼짐 없음" menuLacks "꺼짐"

  rm "${ENABLED}"
  chmod -x "${CHECKER}"
  runMenu
  assertEq "꺼짐 + 실행할 수 없는 점검 명령: 아이콘만" ":checklist:" "$(menuTitle)"
  assertTrue "꺼짐 + 실행할 수 없는 점검 명령: 점검 부분 없음" menuLacks "점검"

  chmod +x "${CHECKER}"
  rm "${UPDATER}"
  runMenu
  assertEq "꺼짐 + 업데이트 부분 없음: 출력 없음" "" "$(cat "${MENU}" "${MENU_ERRORS}")"
}

testProblems() {
  echo "2. 업데이트 문제 · 안 본 지적 · 숫자 합"
  resetWorld
  enableCheck
  printf 'a\nb\n' > "${CHECK_STATE}/unread"
  runMenu
  assertEq "안 본 지적만: 수, 주황 아님" "2 | sfimage=checklist" "$(menuTitle)"

  rm "${UPDATE_STATE}/status"
  addStatus dotfiles manual "미커밋 변경이 있어 받지 않음 — 직접 정리" "$(( NOW - DAY ))" "dotfiles: 미커밋 변경 있음"
  addStatus plugins failed "jq 명령 없음" "" "플러그인: jq 명령 없음"
  addStatus brewfile manual "Brewfile 이 바뀜" "$(( NOW - DAY ))" "Brewfile: 새 패키지 설치 필요"
  addLastRun "${NOW}"
  printf '%s\n' "2026-12-28 11:00:00 dotfiles: 지난 실행의 오류" "2026-12-29 11:00:00 ===== 시작 =====" \
    "2026-12-29 11:00:01 dotfiles: fatal: unable to access 'https://example.invalid/': 닿지 | 못함" \
    "2026-12-29 11:00:02 dotfiles: manual — 상태 줄" > "${UPDATE_LOG}"
  runMenu
  assertEq "둘 다: 문제 수 + 안 본 지적 수, 주황" "5 | sfimage=checklist sfcolor=orange" "$(menuTitle)"
  assertTrue "문제: 하위 메뉴가 열리는 주황 줄" menuHas "dotfiles: 미커밋 변경 있음 | color=orange refresh=true"
  assertTrue "문제: 상세의 앞" menuHas "--미커밋 변경이 있어 받지 않음 | ${TEXT_COLOR}"
  assertTrue "문제: 상세의 할 일" menuHas "--직접 정리 | ${TEXT_COLOR}"
  assertTrue "문제: 시작" menuHas "--시작: 12월 28일 15:30 | color=gray"
  assertTrue "문제: 이번 실행의 오류" menuHas "--오류: 닿지 · 못함 | color=gray"
  assertTrue "문제: 지난 실행의 오류는 없음" menuLacks "지난 실행"
  assertTrue "시작 시각이 빈 줄: 상세가 밀리지 않음" menuHas "--jq 명령 없음 | ${TEXT_COLOR}"
  assertEq "확인함은 Brewfile 에만" "--확인함 (표시 지우기) | bash=${UPDATER} param1=--dismiss param2=brewfile terminal=false refresh=true" "$(grep '확인함' "${MENU}")"

  rm "${CHECK_STATE}/unread"
  runMenu
  assertEq "업데이트 문제만: 수와 주황" "3 | sfimage=checklist sfcolor=orange" "$(menuTitle)"

  writeNormalStatus
  touch "${CHECK_STATE}/mail-failed"
  runMenu
  assertEq "점검 문제만: 주황 아이콘" ":checklist: | sfcolor=orange" "$(menuTitle)"

  echo "3. 받아오지 못함 · 오래된 실행"
  resetWorld
  rm "${UPDATE_STATE}/status"
  addStatus dotfiles unreachable "원격에서 받아오지 못함" "$(( NOW - DAY ))" "dotfiles: 원격에 닿지 못함"
  addLastRun "$(( NOW - 3 * DAY ))"
  runMenu
  assertEq "24시간 · 3일까지: 문제 아님" ":checklist:" "$(menuTitle)"
  assertTrue "24시간까지: 보통 줄" menuHas "dotfiles: 원격에 닿지 못함 | ${TEXT_COLOR}"

  rm "${UPDATE_STATE}/status"
  addStatus dotfiles unreachable "원격에서 받아오지 못함" "$(( NOW - DAY - 1 ))" "dotfiles: 원격에 닿지 못함"
  addLastRun "$(( NOW - 4 * DAY ))"
  runMenu
  assertEq "넘으면: 둘 다 문제" "2 | sfimage=checklist sfcolor=orange" "$(menuTitle)"
  assertTrue "24시간 넘음: 주황" menuHas "dotfiles: 원격에 닿지 못함 (하루 넘게) | color=orange refresh=true"
  assertTrue "3일 넘음: 주황" menuHas "자동 갱신: 4일째 돌지 않음 | color=orange"
}

testMarketplaces() {
  local plugins="플러그인: 최신 | ${TEXT_COLOR}"

  echo "4. 마켓플레이스"
  resetWorld
  runMenu
  assertEq "기록 없음: 그 줄만 빠짐" "마지막 확인: 12월 29일 11:30 | color=gray" "$(lineAfter "${plugins}")"

  printf 'first-market\tlatest\nsecond-market\tlatest\n' > "${UPDATE_STATE}/marketplaces"
  runMenu
  assertEq "정상: 플러그인 바로 아래" "  first-market: 최신 | trim=false ${TEXT_COLOR}" "$(lineAfter "${plugins}")"
  assertTrue "정상: 둘째" menuHas "  second-market: 최신 | trim=false ${TEXT_COLOR}"

  printf 'first-market\tlatest\nsecond-market\tfailed\n' > "${UPDATE_STATE}/marketplaces"
  rm "${UPDATE_STATE}/status"
  addStatus plugins manual "갱신 실패: beta" "${NOW}" "플러그인: 갱신 실패 1개"
  addLastRun "${NOW}"
  runMenu
  assertTrue "하나만 실패: 나머지는 최신" menuHas "  first-market: 최신 | trim=false ${TEXT_COLOR}"
  assertTrue "하나만 실패: 실패 줄" menuHas "  second-market: 갱신 실패 | trim=false color=orange"
  assertEq "하나만 실패: 문제는 플러그인 하나로 셈" "1 | sfimage=checklist sfcolor=orange" "$(menuTitle)"
}

testRunning() {
  echo "5. 도는 중"
  resetWorld
  enableCheck
  addStatus brewfile manual "Brewfile 이 바뀜" "${NOW}" "Brewfile: 새 패키지 설치 필요"
  mkdir "${UPDATE_STATE}/lock"
  echo "$$" > "${UPDATE_STATE}/lock/pid"
  TZ=UTC touch -t 202612291528 "${UPDATE_STATE}/lock"
  runMenu
  assertEq "업데이트: 프레임이 없으면 다 찬 표시" "갱신 중… | sfimage=progress.indicator sfvalue=1" "$(menuTitle)"
  assertTrue "업데이트: 시작 시각" menuHas "갱신 중… (15:28 시작 — 끝나면 이 메뉴가 바뀜) | color=gray"
  assertTrue "업데이트: 지금 업데이트가 없음" menuLacks "지금 업데이트"
  cp "${MENU}" "${MENU}.full"
  runMenu FRAME=2
  assertEq "FRAME: 그 칸" "갱신 중… | sfimage=progress.indicator sfvalue=0.375" "$(menuTitle)"
  assertEq "FRAME: 점검 부분까지 나머지는 같음" "$(tail -n +2 "${MENU}.full")" "$(tail -n +2 "${MENU}")"
  assertTrue "FRAME: 점검 부분" menuHas "새 지적 없음 | ${TEXT_COLOR}"
  runMenu FRAME=9
  assertEq "깨진 FRAME: 다 찬 표시" "갱신 중… | sfimage=progress.indicator sfvalue=1" "$(menuTitle)"

  mkdir "${CHECK_STATE}/lock"
  echo "$$" > "${CHECK_STATE}/lock/pid"
  echo "$(( NOW - 60 ))" > "${CHECK_STATE}/lock/started"
  runMenu
  assertEq "둘 다 도는 중: 업데이트가 먼저" "갱신 중… | sfimage=progress.indicator sfvalue=1" "$(menuTitle)"
  assertTrue "둘 다 도는 중: 점검도 시작 시각" menuHas "점검 중… (15:29 시작) | color=gray"

  bash -c 'echo $$' > "${UPDATE_STATE}/lock/pid"
  runMenu
  assertEq "죽은 업데이트 잠금: 점검만 도는 중" "점검 중… | sfimage=progress.indicator" "$(menuTitle)"
  assertTrue "점검만 도는 중: 지금 업데이트는 누를 수 있음" menuHas "지금 업데이트 | bash=${UPDATER} terminal=false refresh=true"
}

testText() {
  local long="가나다라마바사아자차카타파하가나다라마바사아자차카타파하가나다라마바사아자차카타파하가나다라마바사아자차카타파하가나다라마바사아자차카타파하"

  echo "6. 긴 문구 · | · 제어 문자 · 깨진 값"
  resetWorld
  rm "${UPDATE_STATE}/status"
  addStatus dotfiles manual "${long}" "어제" "${long}"
  addStatus plugins latest "최신" "${NOW}" $'이름 | bash=/x\r param1=y'
  addLastRun "${NOW}"
  printf 'market | bash=/x\tlatest\n%s\tlatest\n' "${long}" > "${UPDATE_STATE}/marketplaces"
  runMenu
  assertTrue "긴 메뉴 줄: 40자" menuHas "${long:0:39}… | color=orange refresh=true"
  assertTrue "긴 상세: 60자" menuHas "--${long:0:59}… | ${TEXT_COLOR}"
  assertTrue "긴 마켓플레이스 이름: 40자" menuHas "  ${long:0:39}…: 최신 | trim=false ${TEXT_COLOR}"
  assertTrue "| 와 제어 문자: 설정으로 읽히지 않음" menuHas "이름 · bash=/x  param1=y | ${TEXT_COLOR}"
  assertTrue "마켓플레이스 이름의 |" menuHas "  market · bash=/x: 최신 | trim=false ${TEXT_COLOR}"
  assertTrue "깨진 시작 시각: 줄을 뺌" menuLacks "시작:"
  assertEq "깨진 값: 오류 없음" "" "$(cat "${MENU_ERRORS}")"

  printf 'dotfiles\tmanual\t옛 판의 상세\t%s\n' "${NOW}" > "${UPDATE_STATE}/status"
  runMenu
  assertTrue "메뉴 줄 칸이 없는 옛 상태: 대상과 상세" menuHas "dotfiles: 옛 판의 상세 | color=orange refresh=true"
}

# 다시 그리기를 부르는 두 스크립트가 있는 플러그인을 가리키는지
testPluginName() {
  local script name

  echo "7. 다시 그리기가 부르는 이름"

  for script in dotfiles-auto-update harness-check; do
    name="$(sed -n 's/^readonly SWIFTBAR_PLUGIN="\(.*\)"$/\1/p' "${REPO}/scripts/${script}.sh")"
    assertTrue "${script}: ${name}" test -x "${REPO}/swiftbar/${name}.5m.sh"
  done
}

testPluginName

# macOS 의 date · stat 로 돌므로 그것이 없는 곳 (CI 의 ubuntu) 에서는 건너뛴다
if /bin/date -r 0 -v+1d >/dev/null 2>&1; then
  testNormal
  testDisabledCheck
  testProblems
  testMarketplaces
  testRunning
  testText
  assertTrue "메뉴를 그리는 동안 갱신 스크립트 · 점검 명령을 부르지 않음" test ! -e "${ROOT}/called"
else
  echo "  건너뜀 — macOS 의 date 가 없음"
fi

echo
echo "통과 ${passCount} · 실패 ${failCount}"

if (( failCount > 0 )); then
  exit 1
fi

#!/usr/bin/env bash
# 메뉴 막대 플러그인 (swiftbar/sleepguard.5s.sh) 시험 — 격리 HOME 의 상태 파일로 잠자기 방지 · 업데이트 부분과 합친 모양을 확인한다.
# 하네스 점검 부분의 줄 · 날짜 셈은 harness-check.test.sh 가 본다. SwiftBar · launchctl · 갱신 스크립트는 부르지 않는다.
# 잠자기 방지는 진짜 scripts/sleepguard-toggle.sh 를 가짜 pmset · sudo 로 돌린다 — 이 장비의 잠자기 설정은 읽지도 바꾸지도 않는다.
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
GRAY="color=#6e6e73,#a1a1a6"
RED="color=#d70015,#ff6b62"

SLEEPGUARD="${HOME_DIR}/.local/bin/sleepguard"
SLEEP_STATE="${HOME_DIR}/.local/state/sleepguard"
FAKE_BIN="${ROOT}/bin"
SLEEP_DISABLED="${ROOT}/sleep-disabled"   # 가짜 pmset 의 SleepDisabled 값
UPDATE_BUTTON="지금 업데이트 | bash=${UPDATER} terminal=false refresh=true"
CHECK_BUTTON="새 버전 확인 | bash=${UPDATER} param1=--check terminal=false refresh=true"

# 배지마다의 그림 (ON_* · OFF_*) — 메뉴가 읽는 것과 같은 파일
. "${REPO}/swiftbar/.menu-icons.sh"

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
  env -i HOME="${HOME_DIR}" TZ=UTC DOTFILES_MENU_NOW="${NOW}" SLEEPGUARD_PMSET="${FAKE_BIN}/pmset" "$@" \
    /bin/bash "${REPO}/swiftbar/sleepguard.5s.sh" > "${MENU}" 2>"${MENU_ERRORS}"
}

# 인자: 시험 이름, 배지 (none · new · problem · count1~10 · arrow0~3). 잠자기 방지가 켜짐인지는 가짜 pmset 의 값으로 안다
assertTitle() {
  local mark=OFF icon

  [[ "$(cat "${SLEEP_DISABLED}")" != "1" ]] || mark=ON

  case "${2}" in
    none) icon="${mark}_ICON" ;;
    new) icon="${mark}_NEW_ICON" ;;
    problem) icon="${mark}_PROBLEM_ICON" ;;
    count*) icon="${mark}_COUNT_ICONS[$(( ${2#count} - 1 ))]" ;;
    arrow*) icon="${mark}_ARROW_ICONS[${2#arrow}]" ;;
  esac

  assertEq "${1}" "| image=${!icon}" "$(menuTitle)"
}

# 첫 단계 메뉴의 문구만 (구분선 · 하위 메뉴 · 설정은 뺌) 한 줄로
firstLevel() {
  tail -n +2 "${MENU}" | grep -v '^--' | sed 's/ | .*//' | paste -sd '/' -
}

# 인자: 대상, 상태, 상세, 시작 epoch, 메뉴 줄
addStatus() {
  printf '%s\t%s\t%s\t%s\t%s\n' "$@" >> "${UPDATE_STATE}/status"
}

# 인자: 마지막 실행 epoch
addLastRun() {
  printf 'last_run\t표시용 시각\t%s\n' "${1}" >> "${UPDATE_STATE}/status"
}

# 인자: 확인한 epoch, 결과 줄 (칸은 = 로 나눔)... — 새 업데이트 확인의 결과 파일
writeAvailable() {
  printf 'checked\t%s\n' "${1}" > "${UPDATE_STATE}/available"

  shift
  printf '%s\n' "$@" | tr '=' '\t' >> "${UPDATE_STATE}/available"
}

# 새 것 없음 — 마켓플레이스 둘
writeNoneAvailable() {
  writeAvailable "$(( NOW - 1800 ))" dotfiles=none plugins=none marketplace=first-market=none marketplace=second-market=none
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
  cp "${REPO}/scripts/sleepguard-toggle.sh" "${SLEEPGUARD}"
  echo 0 > "${SLEEP_DISABLED}"
  chmod +x "${UPDATER}" "${SLEEPGUARD}"
  writeNormalStatus
  writeNoneAvailable
}

# pmset 은 값 파일을 읽고 쓰고, sudo 는 -n 을 빼고 그대로 부른다
installFakes() {
  mkdir -p "${FAKE_BIN}"
  printf '#!/bin/sh\n[ "$2" != disablesleep ] || { echo "$3" > "%s"; exit 0; }\necho " SleepDisabled\t\t$(cat "%s")"\n' \
    "${SLEEP_DISABLED}" "${SLEEP_DISABLED}" > "${FAKE_BIN}/pmset"
  printf '#!/bin/sh\nshift\nexec "$@"\n' > "${FAKE_BIN}/sudo"
  chmod +x "${FAKE_BIN}/pmset" "${FAKE_BIN}/sudo"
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
  assertTitle "정상: 배지 없음" none
  assertEq "정상: 첫 단계" "잠자기 방지: 꺼짐/켜기/업데이트: 최신/새 버전 확인/더 보기" "$(firstLevel)"
  assertTrue "정상: 상태 줄은 회색" menuHas "업데이트: 최신 | ${GRAY}"
  assertTrue "정상: 새 버전 확인" menuHas "${CHECK_BUTTON}"
  assertEq "정상: 더 보기의 첫 줄" "--dotfiles: 최신 | ${GRAY}" "$(lineAfter "더 보기 | refresh=true")"
  assertTrue "정상: 시각" menuHas "--확인 15:00 · 업데이트 11:30 | ${GRAY}"
  assertEq "정상: 더 보기의 지금 업데이트는 로그 위에" "--업데이트 로그 열기 | bash=/usr/bin/open param1=-t param2=${UPDATE_LOG} terminal=false" "$(lineAfter "--${UPDATE_BUTTON}")"
  assertTrue "정상: 빨간 줄 없음" menuLacks "${RED}"
  assertTrue "점검 명령 없음: 점검 부분 없음" menuLacks "점검"
  assertEq "정상: 오류 없음" "" "$(cat "${MENU_ERRORS}")"

  enableCheck
  runMenu
  assertTitle "점검도 켜짐: 배지 없음" none
  assertEq "점검도 켜짐: 첫 단계" "잠자기 방지: 꺼짐/켜기/업데이트: 최신/새 버전 확인/하네스 점검: 새 지적 없음/더 보기" "$(firstLevel)"
  assertEq "점검도 켜짐: 더 보기의 두 부분 사이에 구분선" 1 "$(grep -cx -- '-----' "${MENU}")"
  touch "${CHECK_STATE}/report.md"
  runMenu
  assertEq "보고서 있음: 상태 줄 바로 아래" "보고서 열기 | bash=${CHECKER} param1=--open terminal=false refresh=true" "$(lineAfter "하네스 점검: 새 지적 없음 | ${GRAY}")"

  rm "${UPDATER}"
  runMenu
  assertTrue "갱신 스크립트 없음: 업데이트 부분 없음" menuLacks "업데이트"
  assertEq "갱신 스크립트 없음: 나머지" "잠자기 방지: 꺼짐/켜기/하네스 점검: 새 지적 없음/보고서 열기/더 보기" "$(firstLevel)"

  rm "${ENABLED}"
  runMenu
  assertEq "업데이트 · 점검 없음: 잠자기 방지만" "잠자기 방지: 꺼짐/켜기" "$(firstLevel)"
  assertEq "업데이트 · 점검 없음: 오류 없음" "" "$(cat "${MENU_ERRORS}")"

  resetWorld
  rm "${UPDATE_STATE}/status" "${UPDATE_STATE}/available"
  runMenu
  assertTitle "상태 파일 없음: 배지 없음" none
  assertTrue "상태 파일 없음: 확인 못함" menuHas "업데이트: 확인 못함 | ${GRAY}"
  assertTrue "상태 파일 없음: 시각" menuHas "--확인 아직 없음 · 업데이트 아직 없음 | ${GRAY}"
  assertEq "상태 파일 없음: 오류 없음" "" "$(cat "${MENU_ERRORS}")"
}

testDisabledCheck() {
  local button="--이 장비에서 점검 켜기 | bash=${CHECKER} param1=--enable terminal=false refresh=true"

  echo "1-1. 꺼진 하네스 점검"
  resetWorld
  installChecker
  runMenu
  assertEq "꺼짐: 첫 단계에는 없음" "잠자기 방지: 꺼짐/켜기/업데이트: 최신/새 버전 확인/더 보기" "$(firstLevel)"
  assertEq "꺼짐: 더 보기 끝에 켜기만" "${button}" "$(sed '1,/^-----$/d' "${MENU}")"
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
  assertTitle "같은 상태 파일로 켜짐: 도는 중이 문제보다 먼저" arrow0
  assertTrue "켜짐: 끄기" menuHas "--이 장비에서 점검 끄기 | bash=${CHECKER} param1=--disable terminal=false refresh=true"
  assertTrue "켜짐: 켜기 없음" menuLacks "점검 켜기"

  rm "${ENABLED}"
  rm "${UPDATER}"
  runMenu
  assertEq "꺼짐 + 업데이트 부분 없음: 더 보기에 켜기만" "${button}" "$(lineAfter "더 보기 | refresh=true")"
  chmod -x "${CHECKER}"
  runMenu
  assertTrue "꺼짐 + 실행할 수 없는 점검 명령: 점검 부분 없음" menuLacks "점검"
}

testSleepguard() {
  local item="bash=${SLEEPGUARD}"
  local state frame

  echo "1-2. 잠자기 방지"
  resetWorld
  runMenu
  assertEq "꺼짐: 켜기의 하위 메뉴" "--1시간 | ${item} param1=on param2=60 terminal=false refresh=true" "$(lineAfter "켜기 | refresh=true")"
  assertTrue "꺼짐: 4시간" menuHas "--4시간 | ${item} param1=on param2=240 terminal=false refresh=true"
  assertTrue "꺼짐: 무제한" menuHas "--무제한 | ${item} param1=on terminal=false refresh=true"

  echo 1 > "${SLEEP_DISABLED}"
  runMenu
  assertTitle "무제한: 커피잔" none
  assertEq "무제한: 바로 아래 끄기" "끄기 | ${item} param1=off terminal=false refresh=true" "$(lineAfter "잠자기 방지: 켜짐 (무제한) | ${GRAY}")"
  assertTrue "무제한: 켜기 없음" menuLacks "켜기"

  mkdir -p "${SLEEP_STATE}"
  echo "$(( $(date +%s) + 7230 ))" > "${SLEEP_STATE}/expires-at"
  runMenu PATH="${FAKE_BIN}:/usr/bin:/bin"
  assertTrue "시간 정함: 남은 시간" menuHas "잠자기 방지: 켜짐 (2시간 0분 남음) | ${GRAY}"
  assertEq "시간 정함: 아직 켜져 있음" 1 "$(cat "${SLEEP_DISABLED}")"

  echo "1-3. 만료 해제 (tick)"
  # 플러그인이 PATH 를 스스로 정하므로 만료 해제의 가짜 sudo 는 sleepguard 앞에 끼워 넣는다
  printf '#!/bin/bash\necho "$1" >> "%s/ticks"\nPATH="%s:${PATH}" exec /bin/bash "%s" "$@"\n' \
    "${ROOT}" "${FAKE_BIN}" "${REPO}/scripts/sleepguard-toggle.sh" > "${SLEEPGUARD}"
  echo "$(( $(date +%s) - 1 ))" > "${SLEEP_STATE}/expires-at"
  runMenu
  assertEq "만료: 풀림" 0 "$(cat "${SLEEP_DISABLED}")"
  assertTrue "만료: 예약을 지움" test ! -e "${SLEEP_STATE}/expires-at"
  assertTitle "만료: 같은 실행에서 바로 달" none
  assertTrue "만료: 메뉴도 꺼짐" menuHas "잠자기 방지: 꺼짐 | ${GRAY}"

  for state in "업데이트 · 점검 없음" "깨진 상태 파일" "정상"; do
    rm -f "${ROOT}/ticks"
    resetWorldKeepingSleepguard

    case "${state}" in
      "업데이트 · 점검 없음") rm "${UPDATER}" ;;
      "깨진 상태 파일") printf '\t\t|\n\x01' | tee "${UPDATE_STATE}/status" "${UPDATE_STATE}/marketplaces" > "${UPDATE_STATE}/available" ;;
    esac

    runMenu
    assertEq "tick (${state}): 맨 먼저 불림" tick "$(head -n 1 "${ROOT}/ticks")"
  done

  rm "${ROOT}/ticks"

  for frame in 0 1 2 3; do
    runMenu FRAME="${frame}"
  done

  assertEq "tick (도는 중): 한 바퀴에 한 번" 1 "$(grep -cx tick "${ROOT}/ticks")"
  rm "${ROOT}/ticks"
  runMenu FRAME=x
  assertEq "tick (깨진 FRAME): 불림" 1 "$(grep -cx tick "${ROOT}/ticks")"

  echo "1-4. sleepguard 없음"
  resetWorld
  rm "${SLEEPGUARD}"
  runMenu
  assertTitle "sleepguard 없음: 문제 배지" problem
  assertEq "sleepguard 없음: 할 일" "--make sync && make sleepguard | ${GRAY}" "$(lineAfter "잠자기 방지: sleepguard 미설치 | ${RED} refresh=true")"
  assertTrue "sleepguard 없음: 업데이트 부분은 보임" menuHas "업데이트: 최신 | ${GRAY}"
  assertEq "sleepguard 없음: 오류 없음" "" "$(cat "${MENU_ERRORS}")"
}

# 부른 것을 적는 가짜 sleepguard 는 두고 나머지만 처음으로
resetWorldKeepingSleepguard() {
  cp "${SLEEPGUARD}" "${ROOT}/sleepguard"
  resetWorld
  cp "${ROOT}/sleepguard" "${SLEEPGUARD}"
}

# 켜짐 · 꺼짐마다 배지와 우선순위 (없음 → 새 버전 → 안 본 지적 → 문제 → 도는 중 순서로 쌓아 간다)
testBadges() {
  local disabled count

  echo "1-5. 배지"
  assertEq "그림: 건수 열 가지 · 흐르는 화살표 네 장면" "10 10 4 4" \
    "${#ON_COUNT_ICONS[@]} ${#OFF_COUNT_ICONS[@]} ${#ON_ARROW_ICONS[@]} ${#OFF_ARROW_ICONS[@]}"
  assertEq "그림: 모두 다름 (밝은 · 어두운 막대용까지)" 44 "$(grep -oE "iVBOR[A-Za-z0-9+/=]+" "${REPO}/swiftbar/.menu-icons.sh" | sort -u | grep -c .)"

  for disabled in 0 1; do
    resetWorld
    echo "${disabled}" > "${SLEEP_DISABLED}"
    runMenu
    assertTitle "켜짐 ${disabled}: 없음" none
    writeAvailable "$(( NOW - 60 ))" dotfiles=new plugins=none
    runMenu
    assertTitle "켜짐 ${disabled}: 새 버전" new
    enableCheck

    for count in 1 9 10 12; do
      seq "${count}" > "${CHECK_STATE}/unread"
      runMenu
      assertTitle "켜짐 ${disabled}: 안 본 지적 ${count}건이 새 버전보다 먼저" "count$(( count < 10 ? count : 10 ))"
    done

    addStatus brewfile manual "Brewfile 이 바뀜" "${NOW}" "Brewfile: 새 패키지 설치 필요"
    runMenu
    assertTitle "켜짐 ${disabled}: 문제가 안 본 지적보다 먼저" problem
    mkdir "${UPDATE_STATE}/lock"
    echo "$$" > "${UPDATE_STATE}/lock/pid"
    runMenu FRAME=1
    assertTitle "켜짐 ${disabled}: 도는 중이 문제보다 먼저" arrow1
  done
}

testProblems() {
  echo "2. 업데이트 문제 · 안 본 지적"
  resetWorld
  enableCheck
  printf 'a\nb\n' > "${CHECK_STATE}/unread"
  runMenu
  assertTitle "안 본 지적만: 건수 배지" count2

  rm "${UPDATE_STATE}/status"
  addStatus dotfiles manual "미커밋 변경이 있어 받지 않음 — 직접 정리" "$(( NOW - DAY ))" "dotfiles: 미커밋 변경 있음"
  addStatus plugins failed "jq 명령 없음" "" "플러그인: jq 명령 없음"
  addStatus brewfile manual "Brewfile 이 바뀜" "$(( NOW - DAY ))" "Brewfile: 새 패키지 설치 필요"
  addLastRun "${NOW}"
  printf '%s\n' "2026-12-28 11:00:00 dotfiles: 지난 실행의 오류" "2026-12-29 11:00:00 ===== 시작 =====" \
    "2026-12-29 11:00:01 dotfiles: fatal: unable to access 'https://example.invalid/': 닿지 | 못함" \
    "2026-12-29 11:00:02 dotfiles: manual — 상태 줄" > "${UPDATE_LOG}"
  runMenu
  assertTitle "둘 다: 문제 배지" problem
  assertEq "문제: 상태 줄 대신 문제마다 한 줄" \
    "잠자기 방지: 꺼짐/켜기/dotfiles: 미커밋 변경 있음/플러그인: jq 명령 없음/Brewfile: 새 패키지 설치 필요/지금 업데이트/하네스 점검: 새 지적 2건/더 보기" "$(firstLevel)"
  assertTrue "문제: 하위 메뉴가 열리는 빨간 줄" menuHas "dotfiles: 미커밋 변경 있음 | ${RED} refresh=true"
  assertTrue "문제: 상세의 앞" menuHas "--미커밋 변경이 있어 받지 않음 | ${GRAY}"
  assertTrue "문제: 상세의 할 일" menuHas "--직접 정리 | ${GRAY}"
  assertTrue "문제: 시작" menuHas "--시작: 12월 28일 15:30 | ${GRAY}"
  assertTrue "문제: 이번 실행의 오류" menuHas "--오류: 닿지 · 못함 | ${GRAY}"
  assertTrue "문제: 지난 실행의 오류는 없음" menuLacks "지난 실행"
  assertTrue "시작 시각이 빈 줄: 상세가 밀리지 않음" menuHas "--jq 명령 없음 | ${GRAY}"
  assertEq "확인함은 Brewfile 에만" "--확인함 (표시 지우기) | bash=${UPDATER} param1=--dismiss param2=brewfile terminal=false refresh=true" "$(grep '확인함' "${MENU}")"
  assertEq "문제: 지금 업데이트는 첫 단계에 하나만" "${UPDATE_BUTTON}" "$(grep '지금 업데이트' "${MENU}")"

  writeNormalStatus
  rm "${CHECK_STATE}/unread"
  touch "${CHECK_STATE}/mail-failed"
  runMenu
  assertTitle "점검 문제만: 문제 배지" problem
  assertEq "점검 문제만: 상태 줄 대신" "--다음 평일에 다시 보냅니다. | ${GRAY}" "$(lineAfter "하네스 점검: 메일을 보내지 못함 | ${RED} refresh=true")"
  assertTrue "점검 문제만: 상태 줄 없음" menuLacks "새 지적"

  echo "3. 받아오지 못함 · 오래된 실행"
  resetWorld
  rm "${UPDATE_STATE}/status"
  addStatus dotfiles unreachable "원격에서 받아오지 못함" "$(( NOW - DAY ))" "dotfiles: 원격에 닿지 못함"
  addLastRun "$(( NOW - 3 * DAY ))"
  runMenu
  assertTitle "24시간 · 3일까지: 문제 아님" none
  assertTrue "24시간까지: 더 보기에" menuHas "--dotfiles: 원격에 닿지 못함 | ${GRAY}"

  rm "${UPDATE_STATE}/status"
  addStatus dotfiles unreachable "원격에서 받아오지 못함" "$(( NOW - DAY - 1 ))" "dotfiles: 원격에 닿지 못함"
  addLastRun "$(( NOW - 4 * DAY ))"
  runMenu
  assertTitle "넘으면: 둘 다 문제" problem
  assertTrue "24시간 넘음: 빨간 줄" menuHas "dotfiles: 원격에 닿지 못함 (하루 넘게) | ${RED} refresh=true"
  assertEq "3일 넘음: 빨간 줄과 할 일" "--「지금 업데이트」 를 누르거나 업데이트 로그를 봅니다. | ${GRAY}" "$(lineAfter "자동 업데이트: 4일째 돌지 않음 | ${RED} refresh=true")"
}

testMarketplaces() {
  echo "4. 마켓플레이스"
  resetWorld
  printf 'first-market\tlatest\nsecond-market\tlatest\n' > "${UPDATE_STATE}/marketplaces"
  runMenu
  assertEq "정상: dotfiles 바로 아래" "--first-market: 최신 | ${GRAY}" "$(lineAfter "--dotfiles: 최신 | ${GRAY}")"
  assertEq "정상: 둘째" "--second-market: 최신 | ${GRAY}" "$(lineAfter "--first-market: 최신 | ${GRAY}")"
  assertTrue "정상: 플러그인 줄은 마켓플레이스가 대신함" menuLacks "플러그인"

  rm "${UPDATE_STATE}/marketplaces"
  runMenu
  assertTrue "업데이트 기록 없음: 확인 결과의 마켓플레이스" menuHas "--second-market: 최신 | ${GRAY}"

  printf 'first-market\tlatest\nsecond-market\tfailed\n' > "${UPDATE_STATE}/marketplaces"
  rm "${UPDATE_STATE}/status"
  addStatus plugins manual "갱신 실패: beta" "${NOW}" "플러그인: 갱신 실패 1개"
  addLastRun "$(( NOW - 3600 ))"
  runMenu
  assertTrue "하나만 실패: 나머지는 최신" menuHas "--first-market: 최신 | ${GRAY}"
  assertTrue "하나만 실패: 실패 줄" menuHas "--second-market: 업데이트 실패 | ${GRAY}"
  assertTitle "하나만 실패: 문제" problem
  assertEq "하나만 실패: 빨간 줄은 플러그인 하나" 1 "$(grep -cF "${RED}" "${MENU}")"
  assertEq "하나만 실패: 메뉴의 말로" "--업데이트 실패: beta | ${GRAY}" "$(lineAfter "플러그인: 업데이트 실패 1개 | ${RED} refresh=true")"
  assertTrue "하나만 실패: 갱신이라고 하지 않음" menuLacks "갱신"
}

# 새 버전이 없다고 말하는 곳이 없는지. 인자: 시험 이름
assertUnconfirmed() {
  assertTrue "${1}: 상태 줄" menuHas "업데이트: 확인 못함 | ${GRAY}"
  assertTrue "${1}: 단추" menuHas "${CHECK_BUTTON}"
  assertTrue "${1}: dotfiles" menuHas "--dotfiles: 확인 못함 | ${GRAY}"
  assertTrue "${1}: 마켓플레이스" menuHas "--first-market: 확인 못함 | ${GRAY}"
  assertTrue "${1}: 최신이라고 하지 않음" menuLacks "최신"
}

testAvailable() {
  echo "4-1. 새 버전"
  resetWorld
  printf 'first-market\tlatest\nsecond-market\tlatest\n' > "${UPDATE_STATE}/marketplaces"
  writeAvailable "$(( NOW - 60 ))" dotfiles=new plugins=new marketplace=first-market=none marketplace=second-market=new \
    plugin=second-market=beta plugin=second-market=gamma
  runMenu
  assertTitle "새 버전: 화살표 배지" new
  assertEq "새 버전: dotfiles 는 1개로 셈" "${UPDATE_BUTTON}" "$(lineAfter "업데이트: 새 버전 3개 | ${GRAY}")"
  assertTrue "새 버전: 확인 단추 없음" menuLacks "새 버전 확인"
  assertEq "새 버전: 지금 업데이트는 하나만" 1 "$(grep -c '지금 업데이트' "${MENU}")"
  assertTrue "새 버전: dotfiles" menuHas "--dotfiles: 새 버전 있음 | ${GRAY}"
  assertTrue "새 버전: 다른 마켓플레이스는 최신" menuHas "--first-market: 최신 | ${GRAY}"
  assertEq "새 버전: 그 마켓플레이스는 펼쳐지는 밝은 줄" "----beta | ${GRAY}" "$(lineAfter "--second-market: 새 버전 2개 | refresh=true")"
  assertEq "새 버전: 하위 메뉴의 둘째" "----gamma | ${GRAY}" "$(lineAfter "----beta | ${GRAY}")"

  rm "${UPDATE_STATE}/status"
  addStatus dotfiles manual "미커밋 변경이 있어 받지 않음" "${NOW}" "dotfiles: 미커밋 변경 있음"
  addLastRun "$(( NOW - 3600 ))"
  runMenu
  assertTitle "문제 + 새 버전: 문제 배지" problem
  assertTrue "문제 + 새 버전: 상태 줄 없음" menuLacks "업데이트: 새 버전"

  resetWorld
  enableCheck
  printf 'a\nb\n' > "${CHECK_STATE}/unread"
  writeAvailable "$(( NOW - 60 ))" dotfiles=new plugins=unknown marketplace=first-market=unknown
  runMenu
  assertTitle "안 본 지적 + 한쪽만 새 버전: 건수 배지" count2
  assertTrue "한쪽만 새 버전: 확인된 만큼" menuHas "업데이트: 새 버전 1개 | ${GRAY}"

  echo "4-1-1. taskspace 반영"
  resetWorld
  writeAvailable "$(( NOW - 60 ))" dotfiles=none plugins=none taskspace=new
  runMenu
  assertTitle "반영이 남음: 화살표 배지" new
  assertEq "반영이 남음: 하나로 세고 지금 업데이트" "${UPDATE_BUTTON}" "$(lineAfter "업데이트: 새 버전 1개 | ${GRAY}")"
  assertTrue "반영이 남음 (상태 파일에 줄 없음): 더 보기" menuHas "--taskspace: 반영할 것 있음 | ${GRAY}"

  addStatus taskspace latest "최신" "${NOW}" "taskspace: 최신"
  runMenu
  assertEq "반영이 남음 (지난 갱신은 최신): 한 줄만" "--taskspace: 반영할 것 있음 | ${GRAY}" "$(grep 'taskspace' "${MENU}")"

  writeAvailable "$(( NOW - 60 ))" dotfiles=none plugins=none taskspace=none
  runMenu
  assertTitle "남은 것 없음: 배지 없음" none
  assertTrue "남은 것 없음: 상태 줄" menuHas "업데이트: 최신 | ${GRAY}"
  assertTrue "남은 것 없음: 더 보기" menuHas "--taskspace: 최신 | ${GRAY}"

  writeAvailable "$(( NOW - 60 ))" dotfiles=none plugins=none
  runMenu
  assertTrue "taskspace 줄이 없는 옛 결과: 최신" menuHas "업데이트: 최신 | ${GRAY}"
  assertTrue "taskspace 줄이 없는 옛 결과: 확인 못함이 없음" menuLacks "확인 못"

  writeAvailable "$(( NOW - 60 ))" dotfiles=none plugins=none taskspace=unknown
  runMenu
  assertTrue "확인 못함: 상태 줄" menuHas "업데이트: 확인 못함 | ${GRAY}"
  assertTrue "확인 못함: 더 보기" menuHas "--taskspace: 확인 못함 | ${GRAY}"

  writeNormalStatus
  addStatus taskspace manual "반영 실패: solo (시간 초과 600초) — 할 일" "${NOW}" "taskspace: 반영 실패 1곳"
  runMenu
  assertTitle "반영 실패: 문제 배지" problem
  assertEq "반영 실패: 빨간 줄과 어디인지" "--반영 실패: solo (시간 초과 600초) | ${GRAY}" "$(lineAfter "taskspace: 반영 실패 1곳 | ${RED} refresh=true")"

  echo "4-2. 확인 못함 · 낡은 결과"
  resetWorld
  printf 'first-market\tlatest\n' > "${UPDATE_STATE}/marketplaces"
  writeAvailable "$(( NOW - 60 ))" dotfiles=unknown plugins=unknown marketplace=first-market=unknown
  runMenu
  assertUnconfirmed "확인 못함"
  assertTrue "확인 못함: 시각 줄" menuHas "--확인 15:29 (확인 못한 것 있음) · 업데이트 11:30 | ${GRAY}"
  assertTitle "확인 못함: 문제가 아님" none

  writeAvailable "$(( NOW - 60 ))" dotfiles=none plugins=unknown marketplace=first-market=unknown
  runMenu
  assertTrue "일부만 확인: 확인한 대상은 최신" menuHas "--dotfiles: 최신 | ${GRAY}"
  assertTrue "일부만 확인: 전체는 확인 못함" menuHas "업데이트: 확인 못함 | ${GRAY}"

  rm "${UPDATE_STATE}/available"
  runMenu
  assertUnconfirmed "결과 없음"

  writeAvailable "$(( NOW - 3 * 3600 ))" dotfiles=none plugins=none marketplace=first-market=none
  runMenu
  assertTrue "3시간까지: 최신" menuHas "업데이트: 최신 | ${GRAY}"

  writeAvailable "$(( NOW - 3 * 3600 - 1 ))" dotfiles=new plugins=none marketplace=first-market=none
  runMenu
  assertUnconfirmed "3시간 넘음"
  assertTitle "3시간 넘음: 새 버전이 있었어도 배지 없음" none
  assertTrue "3시간 넘음: 시각 줄" menuHas "--확인 12:29 (오래됨) · 업데이트 11:30 | ${GRAY}"

  rm "${UPDATE_STATE}/status"
  addStatus dotfiles latest "최신" "${NOW}" "dotfiles: 최신"
  addStatus plugins latest "최신" "${NOW}" "플러그인: 최신"
  addLastRun "$(( NOW - 60 ))"
  writeAvailable "$(( NOW - 120 ))" dotfiles=new plugins=none marketplace=first-market=none
  runMenu
  assertUnconfirmed "마지막 업데이트보다 앞선 결과"

  printf '깨진 파일\n' > "${UPDATE_STATE}/available"
  runMenu
  assertUnconfirmed "깨진 결과"
  assertEq "깨진 결과: 오류 없음" "" "$(cat "${MENU_ERRORS}")"
}

testRunning() {
  local frame

  echo "5. 도는 중"
  resetWorld
  enableCheck
  mkdir "${UPDATE_STATE}/lock"
  echo "$$" > "${UPDATE_STATE}/lock/pid"
  TZ=UTC touch -t 202612291528 "${UPDATE_STATE}/lock"
  runMenu
  assertTitle "업데이트: 프레임이 없으면 첫 그림" arrow0
  assertEq "업데이트: 한 줄이고 단추 없음" "잠자기 방지: 꺼짐/켜기/업데이트 중… (15:28 시작)/하네스 점검: 새 지적 없음/더 보기" "$(firstLevel)"
  assertTrue "업데이트: 지금 업데이트가 없음" menuLacks "지금 업데이트"
  cp "${MENU}" "${MENU}.full"

  for frame in 0 1 2 3 4; do
    runMenu FRAME="${frame}"
    assertTitle "FRAME ${frame}" "arrow$(( frame % 4 ))"
    assertEq "FRAME ${frame}: 메뉴는 같음" "$(tail -n +2 "${MENU}.full")" "$(tail -n +2 "${MENU}")"
  done

  runMenu FRAME=9
  assertTitle "깨진 FRAME: 첫 그림" arrow0

  mkdir "${CHECK_STATE}/lock"
  echo "$$" > "${CHECK_STATE}/lock/pid"
  echo "$(( NOW - 60 ))" > "${CHECK_STATE}/lock/started"
  runMenu
  assertTrue "둘 다 도는 중: 점검도 시작 시각" menuHas "하네스 점검 중… (15:29 시작) | ${GRAY}"

  bash -c 'echo $$' > "${UPDATE_STATE}/lock/pid"
  runMenu FRAME=3
  assertTitle "점검만 도는 중: 같은 표시" arrow3
  assertTrue "점검만 도는 중: 새 버전 확인은 누를 수 있음" menuHas "${CHECK_BUTTON}"
}

testText() {
  local long="가나다라마바사아자차카타파하가나다라마바사아자차카타파하가나다라마바사아자차카타파하가나다라마바사아자차카타파하가나다라마바사아자차카타파하"

  echo "6. 긴 문구 · | · 제어 문자 · 깨진 값"
  resetWorld
  rm "${UPDATE_STATE}/status"
  addStatus dotfiles manual "${long}" "어제" "${long}"
  addStatus plugins normal "이름" "${NOW}" $'이름 | bash=/x\r param1=y'
  addLastRun "${NOW}"
  printf 'market | bash=/x\tlatest\n%s\tlatest\n' "${long}" > "${UPDATE_STATE}/marketplaces"
  printf 'checked\t%s\ndotfiles\tnone\nplugins\tnone\nmarketplace\tmarket | bash=/x\tnone\nmarketplace\t%s\tnone\n' "${NOW}" "${long}" \
    > "${UPDATE_STATE}/available"
  runMenu
  assertTrue "긴 메뉴 줄: 40자" menuHas "${long:0:39}… | ${RED} refresh=true"
  assertTrue "긴 상세: 60자" menuHas "--${long:0:59}… | ${GRAY}"
  assertTrue "긴 마켓플레이스 이름: 40자" menuHas "--${long:0:39}…: 최신 | ${GRAY}"
  assertTrue "| 와 제어 문자: 설정으로 읽히지 않음" menuHas "--이름 · bash=/x  param1=y | ${GRAY}"
  assertTrue "마켓플레이스 이름의 |" menuHas "--market · bash=/x: 최신 | ${GRAY}"
  assertTrue "깨진 시작 시각: 줄을 뺌" menuLacks "시작:"
  assertEq "깨진 값: 오류 없음" "" "$(cat "${MENU_ERRORS}")"

  printf 'dotfiles\tmanual\t옛 판의 상세\t%s\n' "${NOW}" > "${UPDATE_STATE}/status"
  runMenu
  assertTrue "메뉴 줄 칸이 없는 옛 상태: 대상과 상세" menuHas "dotfiles: 옛 판의 상세 | ${RED} refresh=true"
}

# 다시 그리기를 부르는 두 스크립트가 있는 플러그인을 가리키는지
testPluginName() {
  local script name

  echo "7. 다시 그리기가 부르는 이름"

  for script in dotfiles-auto-update harness-check; do
    name="$(sed -n 's/^readonly SWIFTBAR_PLUGIN="\(.*\)"$/\1/p' "${REPO}/scripts/${script}.sh")"
    assertTrue "${script}: ${name}" test -x "${REPO}/swiftbar/${name}.5s.sh"
  done

  assertEq "SwiftBar 가 플러그인으로 읽는 (보이는) 파일은 하나" "sleepguard.5s.sh" "$(ls "${REPO}/swiftbar")"
}

testPluginName

# macOS 의 date · stat 로 돌므로 그것이 없는 곳 (CI 의 ubuntu) 에서는 건너뛴다
if /bin/date -r 0 -v+1d >/dev/null 2>&1; then
  installFakes
  testNormal
  testDisabledCheck
  testSleepguard
  testBadges
  testProblems
  testMarketplaces
  testAvailable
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

#!/usr/bin/env bash
# dotfiles-auto-update.sh 시험 — 가짜 claude · 격리 HOME 으로 마켓플레이스마다의 결과 기록을 확인한다.
# 저장소 받기는 "명령 없음" 경로로 건너뛰고 메일은 끈다. 실제 claude · SwiftBar · launchctl 은 부르지 않는다.
# 모두 통과하면 0, 하나라도 어긋나면 1. 사용: bash scripts/tests/dotfiles-auto-update.test.sh
set -euo pipefail

REPO="$(cd "$(dirname "$0")/../.." && pwd)"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/dotfiles-auto-update-test.XXXXXX")"
HOME_DIR="${ROOT}/home"
FAKE_BIN="${HOME_DIR}/.local/bin"   # 갱신 스크립트가 PATH 맨 앞에 두는 폴더
STATE="${HOME_DIR}/.local/state/dotfiles-update"
JQ_BIN="$(command -v jq)"

passCount=0
failCount=0

cleanUp() {
  rm -rf "${ROOT}"
}

trap cleanUp EXIT

assertEq() {
  if [[ "${2}" == "${3}" ]]; then
    passCount=$(( passCount + 1 ))
    echo "  ok    ${1}"
    return
  fi

  failCount=$(( failCount + 1 ))
  echo "  FAIL  ${1} (기대: ${2} / 실제: ${3})"
}

resetWorld() {
  rm -rf "${HOME_DIR}"
  mkdir -p "${FAKE_BIN}" "${HOME_DIR}/.claude/plugins" "${STATE}"
  echo '{"first-market":{"autoUpdate":true},"second-market":{"autoUpdate":true},"off-market":{"autoUpdate":false}}' \
    > "${HOME_DIR}/.claude/plugins/known_marketplaces.json"
  echo '{"enabledPlugins":{"alpha@first-market":true,"beta@second-market":true,"gamma@second-market":true,"delta@off-market":true}}' \
    > "${HOME_DIR}/.claude/settings.json"

  # fail-<대상> 파일이 있으면 그 갱신이 실패한다. 내용이 failureCode 다
  cat > "${FAKE_BIN}/claude" <<'EOS'
#!/usr/bin/env bash
target="${3}"
[[ "${2}" != marketplace ]] || target="${4}"
if [[ -f "${HOME}/fail-${target}" ]]; then
  printf '{"failureCode":"%s"}\n' "$(cat "${HOME}/fail-${target}")"
  exit 1
fi
echo '{"updateOutcome":"up_to_date"}'
EOS
  # SwiftBar 가 없는 것으로 보여 다시 그리기를 막는다
  printf '#!/usr/bin/env bash\nexit 1\n' > "${FAKE_BIN}/pgrep"
  chmod +x "${FAKE_BIN}"/*
}

runUpdate() {
  env -i HOME="${HOME_DIR}" PATH="/usr/bin:/bin:/usr/sbin:/sbin:$(dirname "${JQ_BIN}")" \
    DOTFILES_AUTO_UPDATE_MAIL=0 DOTFILES_AUTO_UPDATE_REQUIRE=no-such-command "$@" \
    /bin/bash "${REPO}/scripts/dotfiles-auto-update.sh" > "${ROOT}/stdout" 2>&1
}

marketplaces() {
  tr '\t\n' '= ' < "${STATE}/marketplaces"
}

pluginsStatus() {
  awk -F'\t' '$1 == "plugins" { print $2 " / " $5 }' "${STATE}/status"
}

echo "1. 마켓플레이스마다의 결과"
resetWorld
runUpdate
assertEq "모두 성공: 갱신 대상만, 모두 latest" "first-market=latest second-market=latest " "$(marketplaces)"
assertEq "모두 성공: 플러그인 상태" "latest / 플러그인: 최신" "$(pluginsStatus)"

resetWorld
echo network_error > "${HOME_DIR}/fail-beta@second-market"
runUpdate
assertEq "플러그인 하나 실패: 그 마켓플레이스만 failed" "first-market=latest second-market=failed " "$(marketplaces)"
assertEq "플러그인 하나 실패: 플러그인 상태는 전과 같음" "manual / 플러그인: 갱신 실패 1개" "$(pluginsStatus)"

resetWorld
echo any > "${HOME_DIR}/fail-first-market"
runUpdate
assertEq "마켓플레이스 자체 실패: failed" "first-market=failed second-market=latest " "$(marketplaces)"
assertEq "마켓플레이스 자체 실패: 플러그인 상태는 전과 같음" "latest / 플러그인: 최신" "$(pluginsStatus)"

resetWorld
echo not_installed > "${HOME_DIR}/fail-alpha@first-market"
runUpdate
assertEq "설치 안 됨: 갱신 실패가 아님" "first-market=latest second-market=latest " "$(marketplaces)"
assertEq "설치 안 됨: 플러그인 상태" "manual / 플러그인: 설치 안 됨 1개" "$(pluginsStatus)"

resetWorld
printf 'first-market\tlatest\n' > "${STATE}/marketplaces"
runUpdate DOTFILES_AUTO_UPDATE_CLAUDE=no-such-claude
assertEq "claude 없음: 지난 기록을 치움" "없음" "$([[ -e "${STATE}/marketplaces" ]] || echo 없음)"
assertEq "claude 없음: 플러그인 상태" "skipped / 플러그인: claude 명령 없음" "$(pluginsStatus)"

echo
echo "통과 ${passCount} · 실패 ${failCount}"

if (( failCount > 0 )); then
  exit 1
fi

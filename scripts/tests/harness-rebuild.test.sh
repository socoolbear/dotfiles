#!/usr/bin/env bash
# harness-rebuild 부트스트랩 시험 — 가짜 claude · 가짜 플러그인 스크립트로 격리 HOME 에서 인자 전달을 확인한다.
# 실제 Claude 설치 · 마켓플레이스 · 플러그인 · 설정은 건드리지 않는다. 모두 통과하면 0, 하나라도 어긋나면 1.
# 사용: bash scripts/tests/harness-rebuild.test.sh
set -euo pipefail

SCRIPT="$(cd "$(dirname "$0")/.." && pwd)/harness-rebuild"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/harness-rebuild-test.XXXXXX")"
HOME_DIR="${ROOT}/home"
BIN="${ROOT}/bin"
OUT="${ROOT}/out"
TMP="${ROOT}/tmp"
ASK_TTY_FILE="${ROOT}/no-tty"
PUBLIC_BIN="/usr/bin:/bin:/usr/sbin:/sbin"

CLAUDE_LOG="${ROOT}/claude.log"
PLUGIN_ARGS_LOG="${ROOT}/plugin-args.log"
PLUGIN_SRC_LOG="${ROOT}/plugin-src.log"
PLUGIN_VERSION_LOG="${ROOT}/plugin-version.log"

FAKE_CLAUDE_LIST_JSON=""
FAKE_PLUGIN_RC="0"
PLUGIN_OVERRIDE=""
EXTRA_ENV=()

passCount=0
failCount=0

cleanUp() {
  rm -rf "${ROOT}"
}

trap cleanUp EXIT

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

logContent() {
  if [[ -f "${1}" ]]; then
    cat "${1}"
  fi
}

#--------------------------------------------------------------------------
# 가짜 도구 · 플러그인 스크립트
#--------------------------------------------------------------------------
mkdir -p "${BIN}"

cat > "${BIN}/claude" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
{
  printf 'claude'
  for arg in "$@"; do printf ' %s' "${arg}"; done
  printf '\n'
} >> "${CLAUDE_LOG}"

if [[ "${1:-}" == "plugin" && "${2:-}" == "list" ]]; then
  if [[ -n "${FAKE_CLAUDE_LIST_JSON:-}" ]]; then
    printf '%s\n' "${FAKE_CLAUDE_LIST_JSON}"
  fi
  exit "${FAKE_CLAUDE_LIST_RC:-0}"
fi

if [[ "${FAKE_MARKETPLACE_ADD_FAIL:-}" == "1" && "${1:-}" == "plugin" && "${2:-}" == "marketplace" && "${3:-}" == "add" ]]; then
  exit 1
fi

exit 0
EOF
chmod +x "${BIN}/claude"

# 인자: 플러그인 스크립트 경로, 판 표시 — 불릴 때마다 인자 · 자기 경로 · 판 표시를 기록한다
writePluginScript() {
  local path=$1
  local marker=$2
  local scriptDir

  scriptDir=$(dirname "${path}")
  mkdir -p "${scriptDir}/lib"
  printf '%s\n' '# fake plugin common lib' > "${scriptDir}/lib/common.sh"
  cat > "${path}" <<EOF
#!/usr/bin/env bash
set -euo pipefail
# lib/ 가 없으면 source 가 실패한다 — 부트스트랩이 scripts 폴더 전체를 복사하는지 본다
source "\$(dirname "\${BASH_SOURCE[0]}")/lib/common.sh"
{
  printf 'invoke'
  for arg in "\$@"; do printf ' %s' "\${arg}"; done
  printf '\n'
} >> "\${PLUGIN_ARGS_LOG}"
printf '%s\n' "\${BASH_SOURCE[0]}" >> "\${PLUGIN_SRC_LOG}"
printf '%s\n' "${marker}" >> "\${PLUGIN_VERSION_LOG}"
exit "\${FAKE_PLUGIN_RC:-0}"
EOF
  chmod +x "${path}"
}

resetWorld() {
  rm -rf "${HOME_DIR}" "${OUT}" "${TMP}" "${CLAUDE_LOG}" "${PLUGIN_ARGS_LOG}" "${PLUGIN_SRC_LOG}" "${PLUGIN_VERSION_LOG}"
  mkdir -p "${HOME_DIR}" "${OUT}" "${TMP}"
  ASK_TTY_FILE="${ROOT}/no-tty"
  rm -f "${ASK_TTY_FILE}"
  FAKE_CLAUDE_LIST_JSON=""
  FAKE_PLUGIN_RC="0"
  PLUGIN_OVERRIDE=""
  EXTRA_ENV=()
}

runBootstrap() {
  local rc=0

  env -i \
    HOME="${HOME_DIR}" \
    PATH="${BIN}:${PUBLIC_BIN}" \
    TMPDIR="${TMP}" \
    CLAUDE_LOG="${CLAUDE_LOG}" \
    PLUGIN_ARGS_LOG="${PLUGIN_ARGS_LOG}" \
    PLUGIN_SRC_LOG="${PLUGIN_SRC_LOG}" \
    PLUGIN_VERSION_LOG="${PLUGIN_VERSION_LOG}" \
    FAKE_CLAUDE_LIST_JSON="${FAKE_CLAUDE_LIST_JSON}" \
    FAKE_PLUGIN_RC="${FAKE_PLUGIN_RC}" \
    HARNESS_REBUILD_PLUGIN_SCRIPT="${PLUGIN_OVERRIDE}" \
    HARNESS_REBUILD_TTY="${ASK_TTY_FILE}" \
    ${EXTRA_ENV[@]+"${EXTRA_ENV[@]}"} \
    bash "${SCRIPT}" "$@" >"${OUT}/stdout" 2>"${OUT}/stderr" || rc=$?

  return "${rc}"
}

# 마켓플레이스 installPath 로 플러그인을 찾도록 세계를 만든다
setupListInstall() {
  local installDir="${HOME_DIR}/.claude/plugins/cache/socoolbear-cc-marketplace/harness-rebuild/0.1.0"

  writePluginScript "${installDir}/skills/harness-rebuild/scripts/harness-rebuild.sh" "list"
  FAKE_CLAUDE_LIST_JSON=$(printf '[{"id":"harness-rebuild@socoolbear-cc-marketplace","scope":"user","installPath":"%s"}]' "${installDir}")
}

prepareListWorld() {
  resetWorld
  setupListInstall
}

# 실제 cc-marketplace 의 harness-rebuild 플러그인 스크립트 — 없으면 빈 값
findRealPluginScript() {
  local repo_root cc_dir candidate

  if [[ -n "${HARNESS_REBUILD_REAL_PLUGIN_SCRIPT:-}" && -f "${HARNESS_REBUILD_REAL_PLUGIN_SCRIPT}" ]]; then
    printf '%s\n' "${HARNESS_REBUILD_REAL_PLUGIN_SCRIPT}"
    return 0
  fi

  repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
  cc_dir="${CC_MARKETPLACE_DIR:-$(dirname "${repo_root}")/cc-marketplace}"

  for candidate in \
    "${cc_dir}/plugins/harness-rebuild/skills/harness-rebuild/scripts/harness-rebuild.sh" \
    "${cc_dir}/plugins/harness-rebuild/scripts/harness-rebuild.sh"; do
    if [[ -f "${candidate}" ]]; then
      printf '%s\n' "${candidate}"
      return 0
    fi
  done

  return 1
}

#--------------------------------------------------------------------------
# 1. 도움말
#--------------------------------------------------------------------------
echo "1. 도움말"
resetWorld
rc=0
runBootstrap --help || rc=$?
assertEq "도움말: 성공" 0 "${rc}"
assertTrue "도움말: 사용법" fileContains "${OUT}/stdout" "harness-rebuild"
assertEq "도움말: claude 를 부르지 않음" "" "$(logContent "${CLAUDE_LOG}")"

#--------------------------------------------------------------------------
# 2. 기본은 analyze — 마켓플레이스 등록 · 플러그인 설치 · 임시 사본 실행
#--------------------------------------------------------------------------
echo "2. 기본 analyze"
prepareListWorld
rc=0
runBootstrap || rc=$?
assertEq "analyze: 성공" 0 "${rc}"
assertEq "analyze: 플러그인 인자" "invoke analyze" "$(logContent "${PLUGIN_ARGS_LOG}")"
assertEq "analyze: claude 호출" \
  "$(printf 'claude plugin marketplace add https://github.com/socoolbear/cc-marketplace.git --scope user\nclaude plugin install harness-rebuild@socoolbear-cc-marketplace --scope user\nclaude plugin list --json')" \
  "$(logContent "${CLAUDE_LOG}")"
assertTrue "analyze: 임시 파일에서 실행" bash -c '[[ "$1" == "$2"/harness-rebuild.*/scripts/harness-rebuild.sh && "$1" != "$3" ]]' _ \
  "$(logContent "${PLUGIN_SRC_LOG}")" "${TMP}" "${HOME_DIR}/.claude/plugins/cache/socoolbear-cc-marketplace/harness-rebuild/0.1.0/skills/harness-rebuild/scripts/harness-rebuild.sh"
assertEq "analyze: 임시 폴더 정리" "" "$(ls -A "${TMP}")"

prepareListWorld
rc=0
runBootstrap --check --config /tmp/custom.json || rc=$?
assertEq "--check: 성공" 0 "${rc}"
assertEq "--check: 플러그인 인자" "invoke analyze --config /tmp/custom.json" "$(logContent "${PLUGIN_ARGS_LOG}")"

#--------------------------------------------------------------------------
# 3. 명령과 옵션 그대로 전달
#--------------------------------------------------------------------------
echo "3. 명령 · 옵션 전달"
prepareListWorld
rc=0
runBootstrap analyze --config /c.json || rc=$?
assertEq "analyze --config: 성공" 0 "${rc}"
assertEq "analyze --config: 인자" "invoke analyze --config /c.json" "$(logContent "${PLUGIN_ARGS_LOG}")"

prepareListWorld
rc=0
runBootstrap backup || rc=$?
assertEq "backup: 성공" 0 "${rc}"
assertEq "backup: 인자" "invoke backup" "$(logContent "${PLUGIN_ARGS_LOG}")"

prepareListWorld
rc=0
runBootstrap rollback /tmp/archive.tar.gz --dry-run || rc=$?
assertEq "rollback: 성공" 0 "${rc}"
assertEq "rollback: 인자" "invoke rollback /tmp/archive.tar.gz --dry-run" "$(logContent "${PLUGIN_ARGS_LOG}")"

prepareListWorld
rc=0
runBootstrap apply --dry-run --archive /tmp/a.tar.gz || rc=$?
assertEq "apply --dry-run: 성공" 0 "${rc}"
assertEq "apply --dry-run: 인자" "invoke apply --dry-run --archive /tmp/a.tar.gz" "$(logContent "${PLUGIN_ARGS_LOG}")"

prepareListWorld
rc=0
runBootstrap apply --yes --config /c.json || rc=$?
assertEq "apply --yes: 성공" 0 "${rc}"
assertEq "apply --yes: 인자" "invoke apply --yes --config /c.json" "$(logContent "${PLUGIN_ARGS_LOG}")"

#--------------------------------------------------------------------------
# 4. --apply — 계획 확인 흐름
#--------------------------------------------------------------------------
echo "4. --apply 확인 흐름"
prepareListWorld
printf 'y\n' > "${ASK_TTY_FILE}"
rc=0
runBootstrap --apply --config /c.json || rc=$?
assertEq "--apply y: 성공" 0 "${rc}"
assertEq "--apply y: 계획 뒤 적용" \
  "$(printf 'invoke apply --dry-run --config /c.json\ninvoke apply --yes --config /c.json')" \
  "$(logContent "${PLUGIN_ARGS_LOG}")"
assertTrue "--apply y: 질문" fileContains "${OUT}/stdout" "적용할까요?"

prepareListWorld
printf 'n\n' > "${ASK_TTY_FILE}"
rc=0
runBootstrap --apply || rc=$?
assertEq "--apply n: 적용 안 함 (exit 1)" 1 "${rc}"
assertEq "--apply n: 계획만" "invoke apply --dry-run" "$(logContent "${PLUGIN_ARGS_LOG}")"
assertTrue "--apply n: 안내" fileContains "${OUT}/stdout" "적용하지 않았습니다"

prepareListWorld
rc=0
runBootstrap --apply || rc=$?
assertEq "--apply 비대화형: 적용 안 함 (exit 1)" 1 "${rc}"
assertEq "--apply 비대화형: 계획만" "invoke apply --dry-run" "$(logContent "${PLUGIN_ARGS_LOG}")"
assertTrue "--apply 비대화형: 안내" fileContains "${OUT}/stdout" "계획만 보여 주었습니다"

prepareListWorld
rc=0
runBootstrap --apply --yes --archive /tmp/a.tar.gz || rc=$?
assertEq "--apply --yes: 성공" 0 "${rc}"
assertEq "--apply --yes: 묻지 않고 계획 뒤 적용" \
  "$(printf 'invoke apply --dry-run --archive /tmp/a.tar.gz\ninvoke apply --yes --archive /tmp/a.tar.gz')" \
  "$(logContent "${PLUGIN_ARGS_LOG}")"

prepareListWorld
printf 'y\n' > "${ASK_TTY_FILE}"
FAKE_PLUGIN_RC="1"
rc=0
runBootstrap --apply || rc=$?
assertEq "--apply 계획 실패: rc 1" 1 "${rc}"
assertEq "--apply 계획 실패: 적용하지 않음" "invoke apply --dry-run" "$(logContent "${PLUGIN_ARGS_LOG}")"

#--------------------------------------------------------------------------
# 5. 설치된 플러그인 경로 찾기 — 목록 · 설치 기록 · 캐시 최신
#--------------------------------------------------------------------------
echo "5. 설치 경로 찾기"
resetWorld
writePluginScript "${HOME_DIR}/.claude/plugins/cache/socoolbear-cc-marketplace/harness-rebuild/0.9.0/skills/harness-rebuild/scripts/harness-rebuild.sh" "v0.9.0"
writePluginScript "${HOME_DIR}/.claude/plugins/cache/socoolbear-cc-marketplace/harness-rebuild/0.10.0/skills/harness-rebuild/scripts/harness-rebuild.sh" "v0.10.0"
rc=0
runBootstrap || rc=$?
assertEq "캐시 fallback: 성공" 0 "${rc}"
assertEq "캐시 fallback: 가장 높은 판" "v0.10.0" "$(logContent "${PLUGIN_VERSION_LOG}")"
assertEq "캐시 fallback: 인자" "invoke analyze" "$(logContent "${PLUGIN_ARGS_LOG}")"

resetWorld
installedDir="${HOME_DIR}/.claude/plugins/installed/harness-rebuild"
writePluginScript "${installedDir}/skills/harness-rebuild/scripts/harness-rebuild.sh" "installed"
writePluginScript "${HOME_DIR}/.claude/plugins/cache/socoolbear-cc-marketplace/harness-rebuild/9.9.9/skills/harness-rebuild/scripts/harness-rebuild.sh" "cache"
mkdir -p "${HOME_DIR}/.claude/plugins"
cat > "${HOME_DIR}/.claude/plugins/installed_plugins.json" <<EOF
{"version": 2, "plugins": {"harness-rebuild@socoolbear-cc-marketplace": [{"scope": "user", "version": "0.1.0", "installPath": "${installedDir}"}]}}
EOF
rc=0
runBootstrap || rc=$?
assertEq "설치 기록 fallback: 성공" 0 "${rc}"
assertEq "설치 기록 fallback: 설치 기록 경로 우선" "installed" "$(logContent "${PLUGIN_VERSION_LOG}")"

prepareListWorld
EXTRA_ENV=("FAKE_MARKETPLACE_ADD_FAIL=1")
mkdir -p "${HOME_DIR}/.claude/plugins"
printf '%s\n' '{"socoolbear-cc-marketplace": {}}' > "${HOME_DIR}/.claude/plugins/known_marketplaces.json"
rc=0
runBootstrap || rc=$?
assertEq "이미 등록된 마켓플레이스: 성공" 0 "${rc}"
assertTrue "이미 등록된 마켓플레이스: update 호출" fileContains "${CLAUDE_LOG}" "claude plugin marketplace update socoolbear-cc-marketplace"
assertEq "이미 등록된 마켓플레이스: 플러그인 인자" "invoke analyze" "$(logContent "${PLUGIN_ARGS_LOG}")"

#--------------------------------------------------------------------------
# 6. HARNESS_REBUILD_PLUGIN_SCRIPT override — 설치 단계를 건너뛴다
#--------------------------------------------------------------------------
echo "6. 플러그인 스크립트 override"
resetWorld
writePluginScript "${ROOT}/override-plugin/scripts/harness-rebuild.sh" "override"
PLUGIN_OVERRIDE="${ROOT}/override-plugin/scripts/harness-rebuild.sh"
rc=0
runBootstrap --check || rc=$?
assertEq "override: 성공" 0 "${rc}"
assertEq "override: claude 를 부르지 않음" "" "$(logContent "${CLAUDE_LOG}")"
assertEq "override: 인자" "invoke analyze" "$(logContent "${PLUGIN_ARGS_LOG}")"
assertEq "override: 판" "override" "$(logContent "${PLUGIN_VERSION_LOG}")"
assertTrue "override: 임시 파일에서 실행" bash -c '[[ "$1" == "$2"/harness-rebuild.*/scripts/harness-rebuild.sh && "$1" != "$3" ]]' _ \
  "$(logContent "${PLUGIN_SRC_LOG}")" "${TMP}" "${ROOT}/override-plugin/scripts/harness-rebuild.sh"
assertEq "override: 임시 폴더 정리" "" "$(ls -A "${TMP}")"

#--------------------------------------------------------------------------
# 7. 실제 cc-marketplace 플러그인 스크립트와 통합 (analyze)
#--------------------------------------------------------------------------
echo "7. 실제 플러그인 통합"
real_plugin_script=""
real_plugin_script=$(findRealPluginScript || true)

if [[ -n "${real_plugin_script}" ]] && command -v jq >/dev/null 2>&1; then
  resetWorld
  PLUGIN_OVERRIDE="${real_plugin_script}"
  rc=0
  runBootstrap analyze || rc=$?
  assertEq "실제 플러그인 analyze: 성공" 0 "${rc}"
  assertTrue "실제 플러그인 analyze: 계획 생성" test -f "${HOME_DIR}/.local/state/harness-rebuild/plan.json"
  assertTrue "실제 플러그인 analyze: 보고서 생성" test -f "${HOME_DIR}/.local/state/harness-rebuild/report.md"
  assertEq "실제 플러그인 analyze: 임시 폴더 정리" "" "$(ls -A "${TMP}")"
else
  echo "  skip  실제 cc-marketplace 플러그인 스크립트가 없어서 건너뜀"
fi

#--------------------------------------------------------------------------
# 8. 잘못된 인자
#--------------------------------------------------------------------------
echo "8. 잘못된 인자"
resetWorld
rc=0
runBootstrap bogus || rc=$?
assertEq "잘못된 인자: exit 2" 2 "${rc}"
assertEq "잘못된 인자: claude 를 부르지 않음" "" "$(logContent "${CLAUDE_LOG}")"

rc=0
runBootstrap --bogus || rc=$?
assertEq "잘못된 옵션: exit 2" 2 "${rc}"

echo
echo "통과 ${passCount} · 실패 ${failCount}"

if (( failCount > 0 )); then
  exit 1
fi

#!/usr/bin/env bash
# workspace-refresh.sh 시험 — 가짜 git · 가짜 taskspace 플러그인 스크립트로 격리 HOME 에서 분기를 확인한다.
# 실제 workspace · 네트워크 · taskspace 는 건드리지 않는다. 모두 통과하면 0, 하나라도 어긋나면 1.
# 사용: bash scripts/tests/workspace-refresh.test.sh
set -euo pipefail

SCRIPT="$(cd "$(dirname "$0")/.." && pwd)/workspace-refresh.sh"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/workspace-refresh-test.XXXXXX")"
HOME_DIR="${ROOT}/home"
OUT="${ROOT}/out"
BIN="${ROOT}/bin"
FAKE_DIR="${ROOT}/fake"
FAKE_LOG="${ROOT}/fake.log"
WS="${ROOT}/ws"
TASKSPACE_PLUGIN_DIR="${HOME_DIR}/.claude/plugins/cache/socoolbear-cc-marketplace/taskspace/2.0.0"
PUBLIC_BIN="/usr/bin:/bin:/usr/sbin:/sbin"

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

fileNotContains() {
  ! grep -qF -- "${2}" "${1}"
}

logContent() {
  if [[ -f "${1}" ]]; then
    cat "${1}"
  fi
}

logLines() {
  if [[ -f "${1}" ]]; then
    wc -l < "${1}" | tr -d ' '
  else
    echo 0
  fi
}

#--------------------------------------------------------------------------
# 가짜 도구 · taskspace 플러그인
#--------------------------------------------------------------------------
mkdir -p "${BIN}"

cat > "${BIN}/git" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
{
  printf 'git'
  for arg in "$@"; do printf ' %s' "${arg}"; done
  printf '\n'
} >> "${FAKE_LOG}"

repo=""
if [[ "${1:-}" == "-C" ]]; then
  repo=$2
  shift 2
fi
name=$(basename "${repo}")

case "${1:-}" in
  rev-parse)
    if [[ "${2:-}" == "--git-dir" ]]; then
      if [[ -f "${FAKE_DIR}/${name}.git" ]]; then
        printf '.git\n'
        exit 0
      fi
      exit 128
    fi
    if [[ "${2:-}" == "--verify" ]]; then
      ref=${4:-}
      branch=${ref##*/}
      if [[ -f "${FAKE_DIR}/${name}.remote" ]] && grep -qxF "${branch}" "${FAKE_DIR}/${name}.remote"; then
        printf 'refs/remotes/origin/%s\n' "${branch}"
        exit 0
      fi
      exit 1
    fi
    exit 1
    ;;
  symbolic-ref)
    if [[ "$*" == *"refs/remotes/origin/HEAD"* ]]; then
      if [[ -f "${FAKE_DIR}/${name}.origin-head" ]]; then
        printf 'origin/%s\n' "$(cat "${FAKE_DIR}/${name}.origin-head")"
        exit 0
      fi
      exit 1
    fi
    if [[ "$*" == *"HEAD"* ]]; then
      if [[ -f "${FAKE_DIR}/${name}.current" ]]; then
        cat "${FAKE_DIR}/${name}.current"
        exit 0
      fi
      exit 1
    fi
    exit 1
    ;;
  pull)
    [[ -f "${FAKE_DIR}/${name}.pull-fail" ]] && exit 1
    exit 0
    ;;
esac

exit 0
EOF
chmod +x "${BIN}/git"

writeTaskspacePlugin() {
  local script="${TASKSPACE_PLUGIN_DIR}/skills/taskspace/scripts/taskspace.sh"
  local installed="${HOME_DIR}/.claude/plugins/installed_plugins.json"

  mkdir -p "$(dirname "${script}")" "$(dirname "${installed}")"
  cat > "${script}" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
{
  printf 'taskspace pwd=%s args=' "$(basename "${PWD}")"
  for arg in "$@"; do printf '%s ' "${arg}"; done
  printf 'TASKSPACE_ROOT=%s\n' "${TASKSPACE_ROOT:-unset}"
} >> "${FAKE_LOG}"
name=$(basename "${PWD}")
if [[ -f "${FAKE_DIR}/taskspace-${name}.out" ]]; then
  cat "${FAKE_DIR}/taskspace-${name}.out"
fi
exit "${FAKE_TASKSPACE_RC:-0}"
EOF
  chmod +x "${script}"
  cat > "${installed}" <<EOF
{"version": 2, "plugins": {"taskspace@socoolbear-cc-marketplace": [{"scope": "user", "version": "2.0.0", "installPath": "${TASKSPACE_PLUGIN_DIR}"}]}}
EOF
}

resetWorld() {
  rm -rf "${HOME_DIR}" "${OUT}" "${FAKE_DIR}" "${FAKE_LOG}" "${WS}"
  mkdir -p "${HOME_DIR}" "${OUT}" "${FAKE_DIR}" "${WS}"
  writeTaskspacePlugin
}

runRefresh() {
  local rc=0

  env -i \
    HOME="${HOME_DIR}" \
    PATH="${BIN}:${PUBLIC_BIN}" \
    FAKE_DIR="${FAKE_DIR}" \
    FAKE_LOG="${FAKE_LOG}" \
    TASKSPACE_ROOT="/outside/root" \
    FAKE_TASKSPACE_RC="${FAKE_TASKSPACE_RC:-0}" \
    bash "${SCRIPT}" "$@" >"${OUT}/stdout" 2>"${OUT}/stderr" || rc=$?

  return "${rc}"
}

# 인자: 이름, 현재 브랜치, 기본 브랜치 — 가짜 git 이 볼 저장소 상태를 만든다
setupRepo() {
  local name=$1
  local current=$2
  local branch=$3

  mkdir -p "${WS}/${name}"
  printf '%s\n' '.git' > "${FAKE_DIR}/${name}.git"
  [[ -z "${branch}" ]] || printf '%s\n' "${branch}" > "${FAKE_DIR}/${name}.origin-head"
  [[ -z "${current}" ]] || printf '%s\n' "${current}" > "${FAKE_DIR}/${name}.current"
}

#--------------------------------------------------------------------------
# 1. 인자 없음 — 경고 · exit 0
#--------------------------------------------------------------------------
echo "1. 인자 없음"
resetWorld
rc=0
runRefresh || rc=$?
assertEq "인자 없음: exit 0" 0 "${rc}"
assertTrue "인자 없음: 경고" fileContains "${OUT}/stdout" "workspace 루트를 하나 이상 주세요"
assertTrue "인자 없음: 아무것도 부르지 않음" bash -c '[[ ! -f "$0" ]]' "${FAKE_LOG}"

#--------------------------------------------------------------------------
# 2. git pull — 기본 브랜치 · ff-only 조건과 경고
#--------------------------------------------------------------------------
echo "2. git pull 분기"
resetWorld
setupRepo "mainrepo" "main" "main"
setupRepo "masterrepo" "master" ""
printf '%s\n' 'master' > "${FAKE_DIR}/masterrepo.remote"
setupRepo "feature" "feature" "main"
setupRepo "detached" "" "main"
setupRepo "nobranch" "main" ""
setupRepo "pullfail" "main" "main"
printf '%s\n' '1' > "${FAKE_DIR}/pullfail.pull-fail"
mkdir -p "${WS}/notgit"

rc=0
runRefresh "${WS}/mainrepo" "${WS}/masterrepo" "${WS}/feature" "${WS}/detached" \
  "${WS}/nobranch" "${WS}/pullfail" "${WS}/notgit" || rc=$?
assertEq "pull: exit 0" 0 "${rc}"
assertTrue "pull: mainrepo pull" fileContains "${FAKE_LOG}" "git -C ${WS}/mainrepo pull --ff-only --quiet"
assertTrue "pull: masterrepo pull (main · master fallback)" fileContains "${FAKE_LOG}" "git -C ${WS}/masterrepo pull --ff-only --quiet"
assertTrue "pull: pullfail 도 pull 시도" fileContains "${FAKE_LOG}" "git -C ${WS}/pullfail pull --ff-only --quiet"
assertTrue "pull: feature 는 pull 안 함" fileNotContains "${FAKE_LOG}" "git -C ${WS}/feature pull"
assertTrue "pull: detached 는 pull 안 함" fileNotContains "${FAKE_LOG}" "git -C ${WS}/detached pull"
assertTrue "pull: nobranch 는 pull 안 함" fileNotContains "${FAKE_LOG}" "git -C ${WS}/nobranch pull"
assertTrue "pull: notgit 은 pull 안 함" fileNotContains "${FAKE_LOG}" "git -C ${WS}/notgit pull"
assertTrue "pull: 다른 브랜치 경고" fileContains "${OUT}/stdout" "기본 브랜치 (main) 가 아닌 'feature' 라 받지 않았다"
assertTrue "pull: detached 경고" fileContains "${OUT}/stdout" "기본 브랜치 (main) 가 아닌 'detached' 라 받지 않았다"
assertTrue "pull: 기본 브랜치 없음 경고" fileContains "${OUT}/stdout" "기본 브랜치를 찾지 못해"
assertTrue "pull: pull 실패 경고" fileContains "${OUT}/stdout" "pull --ff-only 실패"
assertTrue "pull: git 저장소 아님 안내" fileContains "${OUT}/stdout" "git 저장소가 아님"
assertTrue "pull: taskspace 없음 안내" fileContains "${OUT}/stdout" "점검할 taskspace 워크스페이스 없음"

#--------------------------------------------------------------------------
# 3. taskspace 점검 — 루트 · 바로 아래 폴더 · 중복 제거 · TASKSPACE_ROOT 제거
#--------------------------------------------------------------------------
echo "3. taskspace 점검"
resetWorld
setupRepo "workspace" "main" "main"
mkdir -p "${WS}/workspace/tasks" "${WS}/workspace/proj/tasks" "${WS}/workspace/proj/.bares" "${WS}/workspace/clean/tasks" "${WS}/workspace/plain"
printf '%s\n' '' > "${WS}/workspace/repos.txt"
printf '%s\n' '' > "${WS}/workspace/clean/repos.txt"
printf '%s\n' '업데이트 반영이 남아 있다: taskspace upgrade 필요' > "${FAKE_DIR}/taskspace-workspace.out"
printf '%s\n' 'MCP 서버가 필요하다' > "${FAKE_DIR}/taskspace-proj.out"

rc=0
runRefresh "${WS}/workspace" "${WS}/workspace/proj" || rc=$?
assertEq "taskspace: exit 0" 0 "${rc}"
assertTrue "taskspace: workspace pull 도 함" fileContains "${FAKE_LOG}" "git -C ${WS}/workspace pull --ff-only --quiet"
assertTrue "taskspace: 루트 check" fileContains "${FAKE_LOG}" "taskspace pwd=workspace args=check TASKSPACE_ROOT=unset"
assertTrue "taskspace: 아래 폴더 check" fileContains "${FAKE_LOG}" "taskspace pwd=proj args=check TASKSPACE_ROOT=unset"
assertEq "taskspace: proj 중복 제거 (한 번)" 1 "$(grep -cF 'taskspace pwd=proj ' "${FAKE_LOG}")"
assertTrue "taskspace: 일반 폴더는 건너뜀" fileNotContains "${FAKE_LOG}" "taskspace pwd=plain"
assertTrue "taskspace: 남은 것 경고" fileContains "${OUT}/stdout" "taskspace 반영이 남음 — 그 워크스페이스에서 세션을 열어 taskspace upgrade (업데이트 반영이 남아 있다: taskspace upgrade 필요)"
assertTrue "taskspace: 요구 사항 경고" fileContains "${OUT}/stdout" "taskspace 가 요구하는 것 중 이 장비에 없는 것이 있음 (MCP 서버가 필요하다)"
assertTrue "taskspace: 남은 것 없음" fileContains "${OUT}/stdout" "clean: taskspace 반영 남은 것 없음"

#--------------------------------------------------------------------------
# 4. taskspace 플러그인 설치본 없음 — 경고 · exit 0
#--------------------------------------------------------------------------
echo "4. taskspace 플러그인 없음"
resetWorld
mkdir -p "${WS}/ws/tasks"
printf '%s\n' '' > "${WS}/ws/repos.txt"
rm -rf "${HOME_DIR}/.claude"
rc=0
runRefresh "${WS}/ws" || rc=$?
assertEq "플러그인 없음: exit 0" 0 "${rc}"
assertTrue "플러그인 없음: 경고" fileContains "${OUT}/stdout" "taskspace 플러그인 설치본을 찾지 못해 워크스페이스를 점검하지 못했다"
assertTrue "플러그인 없음: taskspace 를 부르지 않음" fileNotContains "${FAKE_LOG}" "taskspace pwd="

#--------------------------------------------------------------------------
# 5. --dry-run — pull · check 실행 안 함
#--------------------------------------------------------------------------
echo "5. --dry-run"
resetWorld
setupRepo "ws" "main" "main"
mkdir -p "${WS}/ws/tasks"
printf '%s\n' '' > "${WS}/ws/repos.txt"
ws_real="$(cd "${WS}/ws" && pwd -P)"
rc=0
runRefresh --dry-run "${WS}/ws" || rc=$?
assertEq "dry-run: exit 0" 0 "${rc}"
assertTrue "dry-run: pull 계획" fileContains "${OUT}/stdout" "[dry] git -C ${WS}/ws pull --ff-only --quiet"
assertTrue "dry-run: taskspace 계획" fileContains "${OUT}/stdout" "[dry] taskspace 워크스페이스 점검 (읽기 전용, 알리기만): ${ws_real}"
assertTrue "dry-run: pull 하지 않음" fileNotContains "${FAKE_LOG}" "git -C ${WS}/ws pull"
assertTrue "dry-run: taskspace 부르지 않음" fileNotContains "${FAKE_LOG}" "taskspace pwd="

#--------------------------------------------------------------------------
# 6. 도움말
#--------------------------------------------------------------------------
echo "6. 도움말"
resetWorld
rc=0
runRefresh --help || rc=$?
assertEq "도움말: exit 0" 0 "${rc}"
assertTrue "도움말: 안내" fileContains "${OUT}/stdout" "workspace 후처리"

echo
echo "통과 ${passCount} · 실패 ${failCount}"

if (( failCount > 0 )); then
  exit 1
fi

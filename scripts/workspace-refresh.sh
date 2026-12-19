#!/usr/bin/env bash
#
# workspace 후처리 — workspace 루트(들)를 기본 브랜치에 있을 때만 ff-only 로 받고,
# 그 루트와 바로 아래 폴더의 taskspace 워크스페이스를 설치된 taskspace 플러그인으로 읽기만 점검한다.
# 받지 못하거나 남은 것이 있으면 경고로 알리고 항상 exit 0.
#
# 사용:
#   workspace-refresh.sh [--dry-run] <workspace-dir> [<workspace-dir>...]
#
# harness-rebuild.json 의 checks 에 넣어 부른다:
#   bash $HOME/.dotfiles/scripts/workspace-refresh.sh $HOME/code/personal

set -euo pipefail

readonly MARKETPLACE="socoolbear-cc-marketplace"
readonly TASKSPACE_PLUGIN="taskspace@${MARKETPLACE}"
CLAUDE_DIR="${CLAUDE_CONFIG_DIR:-${HOME}/.claude}"
readonly CLAUDE_DIR
readonly INSTALLED="${CLAUDE_DIR}/plugins/installed_plugins.json"

DRY_RUN=""
DIRS=()

usage() {
    cat <<'EOF'
workspace 후처리 — git workspace pull (기본 브랜치 · ff-only) · taskspace 워크스페이스 읽기 점검.

  workspace-refresh.sh [--dry-run] <workspace-dir> [<workspace-dir>...]
      각 workspace 루트가 git 저장소이고 기본 브랜치에 있을 때만 git pull --ff-only --quiet 를 한다.
      기본 브랜치가 아니거나 받지 못하면 경고만 하고 건너뛴다.
      그 루트와 바로 아래 폴더 가운데 taskspace 루트 (tasks/ + repos.txt 또는 .bares) 에서
      설치된 taskspace 플러그인의 check 를 읽기만 실행하고 출력 줄을 경고로 전한다.
  --dry-run    받기 · 점검을 실행하지 않고 할 일만 출력
  -h | --help  이 도움말

인자가 없거나 점검이 실패해도 경고로만 알리고 exit 0.
EOF
}

say() {
    printf '%s\n' "$*"
}

warn() {
    printf '  ! %s\n' "$*"
}

# 사용자 범위 설치 기록의 값 (scope 없는 옛 기록은 사용자 범위)
installedField() {
    [[ -f "${INSTALLED}" ]] || return 0
    command -v jq >/dev/null 2>&1 || return 0
    jq -r --arg id "$1" --arg field "$2" '
        [.plugins[$id][]? | select((.scope // "user") == "user")] | last
        | (.[$field]? // empty)' "${INSTALLED}" 2>/dev/null || true
}

defaultBranchOf() {
    local repo=$1
    local head candidate

    if head=$(git -C "${repo}" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null); then
        printf '%s\n' "${head#origin/}"
        return 0
    fi

    for candidate in main master; do
        if git -C "${repo}" rev-parse --verify --quiet "refs/remotes/origin/${candidate}" >/dev/null 2>&1; then
            printf '%s\n' "${candidate}"
            return 0
        fi
    done
}

currentBranchOf() {
    git -C "$1" symbolic-ref --quiet --short HEAD 2>/dev/null || true
}

isWorkspacePresent() {
    git -C "$1" rev-parse --git-dir >/dev/null 2>&1
}

# 인자: workspace 루트 — git 저장소면 기본 브랜치에 있을 때만 ff-only pull. 다른 브랜치 · 실패는 경고만
pullWorkspace() {
    local dir=$1
    local branch current

    if [[ ! -d "${dir}" ]]; then
        warn "workspace 가 없어 건너뜀: ${dir}"
        return 0
    fi

    if ! isWorkspacePresent "${dir}"; then
        say "  ${dir}: git 저장소가 아님 — pull 건너뜀"
        return 0
    fi

    branch=$(defaultBranchOf "${dir}")
    current=$(currentBranchOf "${dir}")

    if [[ -z "${branch}" ]]; then
        warn "${dir}: 기본 브랜치를 찾지 못해 (origin/HEAD · main · master 없음) 받지 않았다 — 그 폴더에서 직접 git pull --ff-only"
        return 0
    fi

    if [[ "${current}" != "${branch}" ]]; then
        warn "${dir}: 기본 브랜치 (${branch}) 가 아닌 '${current:-detached}' 라 받지 않았다 — 기본 브랜치로 돌아간 뒤 그 폴더에서 git pull --ff-only"
        return 0
    fi

    if [[ -n "${DRY_RUN}" ]]; then
        say "  [dry] git -C ${dir} pull --ff-only --quiet"
        return 0
    fi

    say "  \$ git -C ${dir} pull --ff-only --quiet"
    if ! git -C "${dir}" pull --ff-only --quiet; then
        warn "${dir}: pull --ff-only 실패 — 미커밋 변경 · 앞선 커밋을 확인한 뒤 그 폴더에서 git pull --ff-only"
    fi
}

# 인자: 폴더 — taskspace 워크스페이스 루트인가 (taskspace.sh 의 is_root 와 check 의 tasks/ 조건)
isTaskspaceRoot() {
    [[ -n "$1" && -d "$1/tasks" ]] && [[ -f "$1/repos.txt" || -d "$1/.bares" ]]
}

# 받은 workspace 루트와 바로 아래 폴더 중 taskspace 루트 (실제 경로로 한 번씩)
listTaskspaces() {
    local dir child real seen=""
    local candidates=()
    local index=0

    while (( index < ${#DIRS[@]} )); do
        dir=${DIRS[$index]}
        index=$(( index + 1 ))
        [[ -d "${dir}" ]] || continue
        candidates+=("${dir}")
        for child in "${dir}"/*/; do
            [[ -d "${child}" ]] && candidates+=("${child%/}")
        done
    done

    index=0
    while (( index < ${#candidates[@]} )); do
        dir=${candidates[$index]}
        index=$(( index + 1 ))
        isTaskspaceRoot "${dir}" || continue
        real=$(cd "${dir}" && pwd -P) || continue
        if grep -qxF -- "${real}" <<<"${seen}"; then
            continue
        fi
        seen="${seen}${real}"$'\n'
        printf '%s\n' "${real}"
    done
}

taskspaceScript() {
    local root

    root=$(installedField "${TASKSPACE_PLUGIN}" installPath)
    [[ -n "${root}" ]] || return 1
    [[ -f "${root}/skills/taskspace/scripts/taskspace.sh" ]] || return 1
    printf '%s\n' "${root}/skills/taskspace/scripts/taskspace.sh"
}

checkTaskspaces() {
    local script dir line output found=""

    script=$(taskspaceScript || true)

    while IFS= read -r dir; do
        [[ -n "${dir}" ]] || continue
        found=1

        if [[ -n "${DRY_RUN}" ]]; then
            say "  [dry] taskspace 워크스페이스 점검 (읽기 전용, 알리기만): ${dir}"
            continue
        fi

        if [[ -z "${script}" ]]; then
            warn "taskspace 플러그인 설치본을 찾지 못해 워크스페이스를 점검하지 못했다: ${dir}"
            continue
        fi

        # TASKSPACE_ROOT 를 전역으로 둔 장비에서도 그 폴더를 루트로 보게 뺀다
        output=$(cd "${dir}" && env -u TASKSPACE_ROOT bash "${script}" check </dev/null 2>/dev/null || true)

        if [[ -z "${output}" ]]; then
            say "  ${dir}: taskspace 반영 남은 것 없음"
            continue
        fi

        while IFS= read -r line; do
            [[ -n "${line}" ]] || continue

            case "${line}" in
                *"업데이트 반영이 남아"*) warn "${dir}: taskspace 반영이 남음 — 그 워크스페이스에서 세션을 열어 taskspace upgrade (${line})" ;;
                *) warn "${dir}: taskspace 가 요구하는 것 중 이 장비에 없는 것이 있음 (${line})" ;;
            esac
        done <<<"${output}"
    done < <(listTaskspaces)

    [[ -n "${found}" ]] || say "  점검할 taskspace 워크스페이스 없음"
}

parseArgs() {
    while (( $# > 0 )); do
        case "$1" in
            --dry-run) DRY_RUN=1 ;;
            -h | --help)
                usage
                exit 0
                ;;
            -*)
                warn "알 수 없는 옵션: $1"
                usage >&2
                ;;
            *) DIRS+=("$1") ;;
        esac
        shift
    done
}

main() {
    local dir index=0

    parseArgs "$@"

    if (( ${#DIRS[@]} == 0 )); then
        warn "인자로 workspace 루트를 하나 이상 주세요: workspace-refresh.sh [--dry-run] <dir>..."
        return 0
    fi

    while (( index < ${#DIRS[@]} )); do
        dir=${DIRS[$index]}
        index=$(( index + 1 ))
        pullWorkspace "${dir}"
    done

    checkTaskspaces
}

main "$@"

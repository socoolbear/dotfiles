#!/usr/bin/env bash
#
# 하네스 reset — 장비마다 하는 단계 (백업 · 자동 갱신 잠금 · 새 구성 설치 · 걷어냄 · 회사 workspace 받기 · 확인) 를 명령 하나로 한다.
# 모든 장비에 적용한 뒤 지운다. 다음 정리 때는 아래 배열만 고쳐 쓴다.
#
# 회사 workspace 는 이 스크립트 apply 로만 받는다 (먼저 손으로 받으면 그 저장소의 규칙 글이 아직 깔리지 않은 새 전역 규칙을 가리킨다).
#
# 사용:
#   harness-reset.sh apply [--ref <브랜치>] [--dry-run]   새 구성으로 맞춘다. --ref 는 dotfiles · 개인 마켓플레이스를 그 브랜치로 (없으면 기본 브랜치)
#   harness-reset.sh rollback <archive> [--dry-run]       apply 가 만든 백업으로 옛 하네스에 돌린다 (회사 workspace 는 돌리지 않는다)
#   --dry-run  상태를 읽기만 하고 할 일을 출력한다. 잠금 · 백업 · 로그 파일도 만들지 않는다
#              (dotfiles 의 git status 가 settings 비공개 필터를 부르므로 그 보관 파일 private.json 은 다시 쓰일 수 있다 — 내용은 같다)
# Claude 세션의 Bash 도구 (2분 제한) 가 아니라 터미널에서 돌린다 — 강제로 끊기면 settings 되돌리기 · 잠금 풀기가 돌지 않는다
#
# apply 의 순서 — 단계마다 지금 상태를 먼저 보고, 이미 끝났으면 건너뛴다 (실패한 뒤 다시 돌리면 남은 것만 한다)
#   1 사전 점검 · 자동 갱신 잠금   2 백업   3 dotfiles 브랜치   4 개인 마켓플레이스 · 남길 플러그인   5 make sync
#   6 걷어냄   7 회사 workspace pull · 옮긴 스킬 정리   8 확인   9 잠금 풀고 사람이 볼 항목
#
# settings.json 지키기 — ~/.claude/settings.json 은 dotfiles 파일로 가는 링크인데 `claude plugin` 명령이 이 파일을 다시 쓴다
# (marketplace remove 는 enabledPlugins 항목까지 지운다). 그런 명령을 묶어 돌리기 전에 떠 두고 끝나면 (실패 · 중단 때도) 되돌린다.
#
# marketplace remove 에는 --scope 를 붙이지 않는다 — --scope user 는 user settings 에 선언이 없으면 실패하고 (새 settings 에는 걷어낼
# 마켓플레이스 선언이 없다), 다른 범위에 선언이 남으면 등록을 두고 선언만 지운다. 범위 없이 $HOME 에서 돌리면 등록 · 설치 · 데이터까지 지운다 (2.1.334 사전 시험)
#
# 시험용으로 바꿀 수 있는 경로: HOME · DOTFILES_DIR · WORKSPACE_DIR · CLAUDE_CONFIG_DIR · XDG_CONFIG_HOME · HARNESS_RESET_BACKUP_DIR · HARNESS_RESET_HOST
# 로그: ~/.local/state/harness-reset/<날짜>.log (dry-run 은 표준출력만)

set -euo pipefail

readonly TAG="harness-before-reset-20261203"
readonly MARKETPLACE="socoolbear-cc-marketplace"
readonly MARKETPLACE_URL="${HARNESS_RESET_MARKETPLACE_URL:-https://github.com/socoolbear/cc-marketplace.git}"

readonly DOTFILES_DIR="${DOTFILES_DIR:-${HOME}/.dotfiles}"
readonly WORKSPACE_DIR="${WORKSPACE_DIR:-${HOME}/code/workspace}"
readonly CLAUDE_DIR="${CLAUDE_CONFIG_DIR:-${HOME}/.claude}"

if [[ -n "${CLAUDE_CONFIG_DIR:-}" ]]; then
    readonly CLAUDE_JSON="${CLAUDE_CONFIG_DIR}/.claude.json"
else
    readonly CLAUDE_JSON="${HOME}/.claude.json"
fi

readonly PRIVATE_CONFIG_DIR="${XDG_CONFIG_HOME:-${HOME}/.config}/claude"
readonly SETTINGS="${CLAUDE_DIR}/settings.json"
readonly DOTFILES_SETTINGS="${DOTFILES_DIR}/claude/settings.json"
readonly INSTALLED="${CLAUDE_DIR}/plugins/installed_plugins.json"
readonly KNOWN="${CLAUDE_DIR}/plugins/known_marketplaces.json"
readonly BACKUP_DIR="${HARNESS_RESET_BACKUP_DIR:-${HOME}/backup_dotfiles}"
readonly STATE_DIR="${HOME}/.local/state/harness-reset"
# rollback 이 회사 workspace 에서 지워진 ~/.config/claude 파일의 내용을 두는 곳 (그 링크가 여기를 가리킨다)
readonly RESTORED_CONFIG_DIR="${STATE_DIR}/private-config"
LOG="${STATE_DIR}/$(date +%Y-%m-%d).log"
readonly LOG
# 자동 갱신 (scripts/dotfiles-auto-update.sh) 과 같은 잠금 — 잡고 있는 동안 예약된 자동 갱신은 받지 않고 넘어간다
readonly LOCK="${HOME}/.local/state/dotfiles-update/lock"
readonly AUTO_UPDATE_STATUS="${HOME}/.local/state/dotfiles-update/status"
HOST="${HARNESS_RESET_HOST:-$(scutil --get LocalHostName 2>/dev/null || hostname -s)}"
readonly HOST

#--------------------------------------------------------------------------
# 목록 — 다음 정리 때는 여기만 고친다
#--------------------------------------------------------------------------

# 남길 플러그인 (내장 cc-plugin-you-should-know@builtin 은 설치 대상이 아니라 뺀다)
KEEP_PLUGINS=(
    "catchup@${MARKETPLACE}"
    "taskspace@${MARKETPLACE}"
    "sessions@${MARKETPLACE}"
    "workstyle@${MARKETPLACE}"
    "cc-safety-net@cc-marketplace"
)

REMOVE_PLUGINS=(
    "typescript-lsp@claude-plugins-official"
    "php-lsp@claude-plugins-official"
    "clangd-lsp@claude-plugins-official"
    "ralph-loop@claude-plugins-official"
    "frontend-design@claude-plugins-official"
    "skill-creator@claude-plugins-official"
    "datadog@claude-plugins-official"
    "codex@openai-codex"
    "phpstorm-plugin@phpstorm-marketplace"
    "documents@${MARKETPLACE}"
    "project-harness@${MARKETPLACE}"
    "programming@${MARKETPLACE}"
    "deploy-guard@${MARKETPLACE}"
    "worktrees@${MARKETPLACE}"
)

REMOVE_MARKETPLACES=(
    "openai-codex"
    "phpstorm-marketplace"
)

# 사용자 범위 MCP. 장비에 있을 때만 지운다
REMOVE_MCP=(
    "shop-prod-reader"
    "payment-prod-reader"
    "exa"
    "payment-pg-local"
    "aside-personal"
)

REMOVE_PATHS=(
    "${HOME}/.local/bin/workstyle"
    "${HOME}/.local/bin/loop-metrics"
    "${HOME}/.local/state/claude-loop"
    "${CLAUDE_DIR}/agent-memory/nestjs-impl-executor"
    "${CLAUDE_DIR}/dev-mods"
    "${CLAUDE_DIR}/skills/excalidraw-skill"
    "${CLAUDE_DIR}/commands/commands"
)

# <링크>|<가리켜야 할 곳의 앞부분>[|<또 다른 앞부분>...] — 예상한 곳을 가리킬 때만 지운다
REMOVE_LINKS=(
    "${PRIVATE_CONFIG_DIR}/deploy-targets|${WORKSPACE_DIR}/policy/|${RESTORED_CONFIG_DIR}/"
    "${PRIVATE_CONFIG_DIR}/deploy-targets.md|${WORKSPACE_DIR}/policy/|${RESTORED_CONFIG_DIR}/"
    "${PRIVATE_CONFIG_DIR}/local-rules.md|${WORKSPACE_DIR}/policy/|${RESTORED_CONFIG_DIR}/"
    "${CLAUDE_DIR}/CLAUDE.md|${DOTFILES_DIR}/claude/"
    "${CLAUDE_DIR}/docs|${DOTFILES_DIR}/claude/"
    "${HOME}/.codex/AGENTS.md|${CLAUDE_DIR}/workstyle/"
)

# 백업할 경로 (링크는 링크 그대로 담는다). ~/.config/claude 는 링크가 가리키는 내용을 따로 담는다 — 회사 workspace 에서 지워지므로
# ~/.claude.json · plugins/*.json · LaunchAgents 는 기록용이라 rollback 이 되살리지 않는다 (MCP 만 골라 되살린다)
BACKUP_PATHS=(
    "${CLAUDE_JSON}"
    "${CLAUDE_DIR}/agents"
    "${CLAUDE_DIR}/commands"
    "${CLAUDE_DIR}/skills"
    "${CLAUDE_DIR}/settings.local.json"
    "${INSTALLED}"
    "${KNOWN}"
    "${CLAUDE_DIR}/plugins/data"
    "${CLAUDE_DIR}/rules"
    "${CLAUDE_DIR}/workstyle"
    "${CLAUDE_DIR}/CLAUDE.md"
    "${CLAUDE_DIR}/docs"
    "${CLAUDE_DIR}/agent-memory"
    "${CLAUDE_DIR}/dev-mods"
    "${HOME}/.local/bin/workstyle"
    "${HOME}/.local/bin/loop-metrics"
    "${HOME}/.codex/AGENTS.md"
    "${HOME}/.codex/AGENTS.override.md"
    "${HOME}/.local/state/claude-loop"
    "${HOME}"/Library/LaunchAgents/com.socoolbear.*.plist
    "${XDG_STATE_HOME:-${HOME}/.local/state}/claude-settings-private"
)

#--------------------------------------------------------------------------
# 공통
#--------------------------------------------------------------------------

DRY_RUN=""
COMMAND=""
REF=""
ARCHIVE=""
ARCHIVE_MADE=""
ROLLBACK_TREE=""
SETTINGS_SAVED=""
SETTINGS_LINK=""
LOCK_HELD=""
WARNINGS=()

usage() {
    cat <<'EOF'
하네스 reset — 장비마다 하는 단계를 명령 하나로 한다.

  harness-reset.sh apply [--ref <브랜치>] [--dry-run]
      백업 → dotfiles 브랜치 → 개인 마켓플레이스 · 남길 플러그인 → make sync → 걷어냄 → 회사 workspace pull → 확인
      --ref 가 없으면 dotfiles · 개인 마켓플레이스를 기본 브랜치로 맞춘다
  harness-reset.sh rollback <archive> [--dry-run]
      apply 가 만든 백업 (~/backup_dotfiles/harness-<날짜>-<장비>.tar.gz) 으로 옛 하네스에 돌린다
  --dry-run  상태를 읽기만 하고 할 일을 출력한다 (잠금 · 백업 · 로그 파일도 만들지 않는다)

회사 workspace 는 이 스크립트 apply 로만 받는다 (먼저 손으로 받으면 그 저장소의 규칙 글이 아직 깔리지 않은 새 전역 규칙을 가리킨다).
EOF
}

say() {
    printf '%s\n' "$*"
}

step() {
    printf '\n== %s\n' "$*"
}

warn() {
    WARNINGS+=("$*")
    printf '  ! %s\n' "$*"
}

die() {
    printf '  x %s\n' "$*" >&2
    exit 1
}

# 인자: 명령... — dry-run 이면 출력만 한다
run() {
    if [[ -n "${DRY_RUN}" ]]; then
        printf '  [dry] %s\n' "$*"
        return 0
    fi

    printf '  $ %s\n' "$*"
    "$@"
}

# claude 명령은 $HOME 에서 표준입력 없이 돌린다 — 실행 위치의 프로젝트 settings 선언까지 건드리지 않게
runClaude() {
    if [[ -n "${DRY_RUN}" ]]; then
        printf '  [dry] claude %s\n' "$*"
        return 0
    fi

    printf '  $ claude %s\n' "$*"
    (cd "${HOME}" && claude "$@" </dev/null)
}

# 인자: 지울 경로 — 빈 값 · 루트 · 홈 자체는 거부한다
assertSafePath() {
    local path=$1

    if [[ -z "${path}" || "${path}" != /* || "${path}" == "/" || "${path%/}" == "${HOME%/}" ]]; then
        die "지우면 안 되는 경로: '${path}'"
    fi
}

removePath() {
    local path=$1

    assertSafePath "${path}"

    if [[ -L "${path}" ]]; then
        run rm -f "${path}"
    else
        run rm -rf "${path}"
    fi
}

makeTempFile() {
    local path

    path=$(mktemp "${TMPDIR:-/tmp}/harness-reset.XXXXXX") || die "임시 파일을 만들지 못했습니다"
    [[ -n "${path}" && -f "${path}" ]] || die "임시 파일을 만들지 못했습니다"
    printf '%s\n' "${path}"
}

makeTempDir() {
    local path

    path=$(mktemp -d "${TMPDIR:-/tmp}/harness-reset.XXXXXX") || die "임시 폴더를 만들지 못했습니다"
    [[ -n "${path}" && -d "${path}" ]] || die "임시 폴더를 만들지 못했습니다"
    printf '%s\n' "${path}"
}

#--------------------------------------------------------------------------
# 자기 복사 · 잠금 · 로그 · 끝내기
#--------------------------------------------------------------------------

# ~/.dotfiles 의 브랜치를 바꾸거나 태그로 돌려도 실행 중인 스크립트가 사라지지 않게 임시 폴더의 사본으로 다시 실행한다
reexecFromCopy() {
    [[ -z "${HARNESS_RESET_COPY:-}" ]] || return 0

    local copyDir
    copyDir=$(makeTempDir)
    cp "${BASH_SOURCE[0]}" "${copyDir}/harness-reset.sh"
    HARNESS_RESET_COPY="${copyDir}" HARNESS_RESET_ORIGIN="${BASH_SOURCE[0]}" exec bash "${copyDir}/harness-reset.sh" "$@"
}

# shellcheck disable=SC2329 # trap (onExit) 으로 부른다
removeCopy() {
    local copyDir="${HARNESS_RESET_COPY:-}"

    [[ -n "${copyDir}" && "$(basename "${copyDir}")" == harness-reset.* && -f "${copyDir}/harness-reset.sh" ]] || return 0
    rm -rf "${copyDir}"
}

acquireLock() {
    local holder

    mkdir -p "$(dirname "${LOCK}")"

    if mkdir "${LOCK}" 2>/dev/null; then
        echo $$ >"${LOCK}/pid"
        LOCK_HELD=1
        return 0
    fi

    holder=$(cat "${LOCK}/pid" 2>/dev/null || true)

    if [[ "${holder}" == "$$" ]]; then
        LOCK_HELD=1
        return 0
    fi

    if [[ -n "${holder}" ]] && kill -0 "${holder}" 2>/dev/null; then
        return 1
    fi

    rm -rf "${LOCK}"
    mkdir "${LOCK}" && echo $$ >"${LOCK}/pid"
    LOCK_HELD=1
}

releaseLock() {
    [[ -n "${LOCK_HELD}" ]] || return 0
    [[ "$(cat "${LOCK}/pid" 2>/dev/null || true)" == "$$" ]] || return 0

    rm -rf "${LOCK}"
    LOCK_HELD=""
}

startLog() {
    mkdir -p "${STATE_DIR}"
    exec > >(tee -a "${LOG}") 2>&1
    say "===== $(date '+%Y-%m-%d %H:%M:%S') ${COMMAND} ${REF:+--ref ${REF} }${ARCHIVE} (장비 ${HOST}) ====="
}

# shellcheck disable=SC2329 # trap 으로 부른다
onExit() {
    local status=$?

    restoreSettings || true
    releaseLock || true

    if (( status != 0 )) && [[ -z "${DRY_RUN}" && -n "${COMMAND}" ]]; then
        local script="${HARNESS_RESET_ORIGIN:-${BASH_SOURCE[0]}}"

        say ""
        say "실패로 멈췄습니다. settings.json 은 되돌렸고 잠금은 풀었습니다. 반쯤 된 상태는 자동으로 되돌리지 않습니다."
        say "  로그: ${LOG}"
        say "  원인을 고친 뒤 이어서: bash ${script} ${COMMAND}${REF:+ --ref ${REF}}${ARCHIVE:+ ${ARCHIVE}}"
        say "  옛 하네스로 되돌리기: bash ${script} rollback ${ARCHIVE_MADE:-${ARCHIVE:-${BACKUP_DIR}/harness-<날짜>-${HOST}.tar.gz}}"
    fi

    removeCopy || true
}

#--------------------------------------------------------------------------
# settings.json 지키기
#--------------------------------------------------------------------------

guardSettings() {
    [[ -z "${DRY_RUN}" && -z "${SETTINGS_SAVED}" && -f "${SETTINGS}" ]] || return 0

    SETTINGS_SAVED=$(makeTempFile)
    SETTINGS_LINK=""
    [[ -L "${SETTINGS}" ]] && SETTINGS_LINK=$(readlink "${SETTINGS}")
    cat "${SETTINGS}" >"${SETTINGS_SAVED}"
}

restoreSettings() {
    [[ -n "${SETTINGS_SAVED}" && -f "${SETTINGS_SAVED}" ]] || return 0

    # 명령이 링크를 실파일로 바꿔 썼으면 링크부터 되살린다
    if [[ -n "${SETTINGS_LINK}" && ! -L "${SETTINGS}" ]]; then
        rm -f "${SETTINGS}"
        ln -s "${SETTINGS_LINK}" "${SETTINGS}"
        say "  settings.json 링크를 되살림 (→ ${SETTINGS_LINK})"
    fi

    if ! cmp -s "${SETTINGS_SAVED}" "${SETTINGS}"; then
        cat "${SETTINGS_SAVED}" >"${SETTINGS}"
        say "  settings.json 을 명령 전 내용으로 되돌림"
    fi

    rm -f "${SETTINGS_SAVED}"
    SETTINGS_SAVED=""
}

#--------------------------------------------------------------------------
# 상태 읽기
#--------------------------------------------------------------------------

# 필터를 거친 비교라 비공개 항목 차이는 더럽다고 보지 않는다. 색인을 다시 쓰지 않게 --no-optional-locks
dotfilesStatus() {
    git -C "${DOTFILES_DIR}" --no-optional-locks status --porcelain
}

defaultBranchOf() {
    local branch

    branch=$(git -C "$1" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null || true)
    branch=${branch#origin/}
    printf '%s\n' "${branch:-master}"
}

currentBranchOf() {
    git -C "$1" symbolic-ref --quiet --short HEAD 2>/dev/null || true
}

isPluginInstalled() {
    [[ -f "${INSTALLED}" ]] || return 1
    jq -e --arg id "$1" '(.plugins[$id] // []) | length > 0' "${INSTALLED}" >/dev/null
}

# 인자: 플러그인 id, 필드 — 사용자 범위 설치 기록의 값
installedField() {
    [[ -f "${INSTALLED}" ]] || return 0
    jq -r --arg id "$1" --arg field "$2" '
        [.plugins[$id][]?] as $entries
        | (($entries | map(select(.scope == "user")) | last) // ($entries | last))
        | (.[$field] // empty)' "${INSTALLED}"
}

isMarketplaceKnown() {
    [[ -f "${KNOWN}" ]] || return 1
    jq -e --arg name "$1" 'has($name)' "${KNOWN}" >/dev/null
}

# 등록된 개인 마켓플레이스의 ref ("" = ref 없음, "-" = 등록 없음)
marketplaceRef() {
    if ! isMarketplaceKnown "${MARKETPLACE}"; then
        printf '%s\n' "-"
        return 0
    fi

    jq -r --arg name "${MARKETPLACE}" '.[$name].source.ref // ""' "${KNOWN}"
}

marketplaceLocation() {
    [[ -f "${KNOWN}" ]] || return 0
    jq -r --arg name "$1" '.[$name].installLocation // empty' "${KNOWN}"
}

isMcpPresent() {
    [[ -f "${CLAUDE_JSON}" ]] || return 1
    jq -e --arg name "$1" '(.mcpServers // {}) | has($name)' "${CLAUDE_JSON}" >/dev/null
}

# 개인 마켓플레이스 플러그인이 마켓플레이스 사본의 지금 판인가. 버전이 있으면 버전, 없으면 (workstyle) 설치 커밋을 사본 HEAD 와 비교한다.
# 다른 마켓플레이스 · 판을 알 수 없는 것은 참으로 본다
isPluginCurrent() {
    local id=$1
    local name=${1%@*}
    local marketplace=${1#*@}
    local location source expected installed

    [[ "${marketplace}" == "${MARKETPLACE}" ]] || return 0

    location=$(marketplaceLocation "${marketplace}")
    [[ -n "${location}" && -f "${location}/.claude-plugin/marketplace.json" ]] || return 0

    source=$(jq -r --arg name "${name}" '.plugins[] | select(.name == $name) | .source | strings' "${location}/.claude-plugin/marketplace.json")
    [[ -n "${source}" ]] || return 0

    expected=$(jq -r '.version // empty' "${location}/${source}/.claude-plugin/plugin.json" 2>/dev/null || true)
    [[ -n "${expected}" ]] || expected=$(jq -r --arg name "${name}" '.plugins[] | select(.name == $name) | .version // empty' "${location}/.claude-plugin/marketplace.json")

    if [[ -n "${expected}" ]]; then
        installed=$(installedField "${id}" version)
    else
        expected=$(git -C "${location}" rev-parse HEAD 2>/dev/null || true)
        installed=$(installedField "${id}" gitCommitSha)
    fi

    [[ -z "${expected}" || "${installed}" == "${expected}" ]]
}

pluginDataDir() {
    printf '%s\n' "${CLAUDE_DIR}/plugins/data/${1/@/-}"
}

#--------------------------------------------------------------------------
# 1 사전 점검 · 잠금
#--------------------------------------------------------------------------

checkTools() {
    local tool missing=()

    for tool in claude jq git make tar; do
        command -v "${tool}" >/dev/null 2>&1 || missing+=("${tool}")
    done

    (( ${#missing[@]} == 0 )) || die "명령이 없습니다: ${missing[*]}"
    git -C "${DOTFILES_DIR}" rev-parse --git-dir >/dev/null 2>&1 || die "dotfiles 저장소가 없습니다: ${DOTFILES_DIR}"

    # 시험 세션처럼 CLAUDE_CONFIG_DIR 이 다른 곳이면 플러그인은 그 폴더, ~/.config · ~/.codex · ~/.local 은 실제 홈이 대상이 되어 섞인다
    if [[ -n "${CLAUDE_CONFIG_DIR:-}" && "${CLAUDE_CONFIG_DIR%/}" != "${HOME}/.claude" ]]; then
        die "CLAUDE_CONFIG_DIR (${CLAUDE_CONFIG_DIR}) 이 ~/.claude 가 아닙니다 — 그 변수 없이 터미널에서 다시 실행하세요"
    fi
}

# rollback 이 settings 의 개인 마켓플레이스 source 에 적은 ref 하나만 더러운 것이면 그것만 지운다 (나머지 변경은 사람이 정리)
clearRollbackRef() {
    local dirty=$1
    local edited

    [[ "${dirty}" == " M claude/settings.json" ]] || return 1
    jq -e --arg name "${MARKETPLACE}" --arg tag "${TAG}" '.extraKnownMarketplaces[$name].source.ref == $tag' "${DOTFILES_SETTINGS}" >/dev/null 2>&1 || return 1

    say "  되돌리기가 settings 에 적은 마켓플레이스 ref (${TAG}) 를 지운다"
    [[ -z "${DRY_RUN}" ]] || return 0

    edited=$(makeTempFile)
    jq --indent 2 --arg name "${MARKETPLACE}" 'del(.extraKnownMarketplaces[$name].source.ref)' "${DOTFILES_SETTINGS}" >"${edited}"
    cat "${edited}" >"${DOTFILES_SETTINGS}"
    rm -f "${edited}"
}

ensureDotfilesClean() {
    local dirty

    dirty=$(dotfilesStatus)
    [[ -n "${dirty}" ]] || return 0

    if clearRollbackRef "${dirty}"; then
        [[ -n "${DRY_RUN}" ]] && return 0
        dirty=$(dotfilesStatus)
        [[ -n "${dirty}" ]] || return 0
    fi

    if [[ -n "${DRY_RUN}" ]]; then
        warn "${DOTFILES_DIR} 에 미커밋 · 미추적 변경이 있어 실제 실행은 여기서 멈춘다:"
        say "${dirty}"
        return 0
    fi

    die "${DOTFILES_DIR} 에 미커밋 · 미추적 변경이 있습니다 — 정리한 뒤 다시 실행하세요:
${dirty}"
}

lockAutoUpdate() {
    if [[ -n "${DRY_RUN}" ]]; then
        local holder

        holder=$(cat "${LOCK}/pid" 2>/dev/null || true)

        if [[ -n "${holder}" ]] && kill -0 "${holder}" 2>/dev/null; then
            warn "자동 갱신이 지금 돌고 있다 (pid ${holder}) — 실제 실행은 끝난 뒤에"
        else
            say "  [dry] 자동 갱신 잠금 잡기: ${LOCK}"
        fi

        return 0
    fi

    acquireLock || die "자동 갱신이 지금 돌고 있습니다 (잠금 ${LOCK}) — 끝난 뒤 다시 실행하세요"
    say "  자동 갱신 잠금을 잡음 — 이 스크립트가 끝날 때까지 예약된 자동 갱신은 넘어간다"
}

#--------------------------------------------------------------------------
# 2 백업
#--------------------------------------------------------------------------

existingArchive() {
    local archives

    shopt -s nullglob
    archives=("${BACKUP_DIR}"/harness-*-"${HOST}".tar.gz)
    shopt -u nullglob

    (( ${#archives[@]} > 0 )) || return 0
    printf '%s\n' "${archives[0]}"
}

writeManifest() {
    local staging=$1
    shift

    {
        say "# 하네스 reset 백업 — ${HOST} · $(date '+%Y-%m-%d %H:%M:%S')"
        say ""
        say "harness-reset.sh apply 가 걷어내기 전에 만든 것. 되돌리기: bash ~/.dotfiles/scripts/harness-reset.sh rollback <이 파일>"
        # shellcheck disable=SC2088 # 안내 글 속 경로
        say "~/.claude.json · plugins/*.json · LaunchAgents 는 기록용 (rollback 은 MCP 만 골라 되살린다)."
        say "config-claude/ 는 ~/.config/claude 링크가 가리키던 내용이다."
        say ""
        say "## 담은 경로"
        printf -- '- /%s\n' "$@"
    } >"${staging}/MANIFEST.md"

    local location
    location=$(marketplaceLocation "${MARKETPLACE}")

    {
        say "dotfiles $(git -C "${DOTFILES_DIR}" rev-parse HEAD 2>/dev/null || echo '?') ($(currentBranchOf "${DOTFILES_DIR}"))"
        say "${MARKETPLACE} $( [[ -n "${location}" ]] && git -C "${location}" rev-parse HEAD 2>/dev/null || echo '?')"
    } >"${staging}/heads.txt"

    launchctl list 2>/dev/null | grep -F socoolbear >"${staging}/launchctl-list.txt" || true
}

# ~/.config/claude 의 항목을 링크를 따라 내용으로 담는다 (끊긴 링크는 건너뜀)
copyPrivateConfig() {
    local staging=$1
    local entry

    [[ -d "${PRIVATE_CONFIG_DIR}" ]] || return 0
    mkdir -p "${staging}/config-claude"

    for entry in "${PRIVATE_CONFIG_DIR}"/* "${PRIVATE_CONFIG_DIR}"/.[!.]*; do
        [[ -e "${entry}" ]] || continue
        cp -RL "${entry}" "${staging}/config-claude/"
    done
}

makeBackup() {
    local existing path final staging
    local members=()

    existing=$(existingArchive)

    if [[ -n "${existing}" ]]; then
        ARCHIVE_MADE="${existing}"
        say "  이 장비의 백업이 이미 있다 — 건너뜀 (${existing})"
        return 0
    fi

    for path in "${BACKUP_PATHS[@]}"; do
        [[ -e "${path}" || -L "${path}" ]] && members+=("${path#/}")
    done

    final="${BACKUP_DIR}/harness-$(date +%Y-%m-%d)-${HOST}.tar.gz"

    if [[ -n "${DRY_RUN}" ]]; then
        say "  [dry] 백업 만들기: ${final}"
        printf '    /%s\n' "${members[@]}"
        say "    + ${PRIVATE_CONFIG_DIR} 의 내용 · MANIFEST.md · heads.txt · launchctl-list.txt"
        return 0
    fi

    mkdir -p "${BACKUP_DIR}"
    staging=$(makeTempDir)
    writeManifest "${staging}" "${members[@]}"
    copyPrivateConfig "${staging}"

    # 임시 이름으로 쓴 뒤 바꾼다 — 반쪽 archive 를 "이미 있음" 으로 보지 않게
    if ! (umask 077 && tar -czf "${final}.partial" -C "${staging}" . -C / "${members[@]}"); then
        rm -rf "${staging}"
        rm -f "${final}.partial"
        die "백업을 만들지 못했습니다 — 백업 없이 걷어내지 않습니다"
    fi

    mv "${final}.partial" "${final}"
    rm -rf "${staging}"
    ARCHIVE_MADE="${final}"
    say "  백업: ${final} ($(du -h "${final}" | cut -f1))"
}

#--------------------------------------------------------------------------
# 3 dotfiles 브랜치
#--------------------------------------------------------------------------

fetchDotfiles() {
    run git -C "${DOTFILES_DIR}" fetch --quiet --tags origin
}

# 인자: 브랜치 — 원격 브랜치가 새 구성인가 (옛 전역 지시 파일이 없고 이 스크립트가 있음). rollback 의 판정과 같은 기준
isNewTree() {
    ! git -C "${DOTFILES_DIR}" cat-file -e "origin/$1:claude/CLAUDE.md" 2>/dev/null \
        && git -C "${DOTFILES_DIR}" cat-file -e "origin/$1:scripts/harness-reset.sh" 2>/dev/null
}

# 인자: 브랜치 — (fetch 한 뒤) 그 브랜치로 바꾸고 원격까지 fast-forward
switchDotfilesBranch() {
    local target=$1
    local current


    current=$(currentBranchOf "${DOTFILES_DIR}")

    if [[ "${current}" == "${target}" ]] && [[ "$(git -C "${DOTFILES_DIR}" rev-parse HEAD)" == "$(git -C "${DOTFILES_DIR}" rev-parse "origin/${target}" 2>/dev/null || true)" ]]; then
        say "  이미 ${target} (원격과 같음)"
        return 0
    fi

    [[ "${current}" == "${target}" ]] || run git -C "${DOTFILES_DIR}" switch --quiet "${target}"
    run git -C "${DOTFILES_DIR}" merge --ff-only --quiet "origin/${target}"
}

#--------------------------------------------------------------------------
# 4 개인 마켓플레이스 · 플러그인
#--------------------------------------------------------------------------

# 인자: 원하는 ref ("" = 없음). remove 와 add 사이에서 실패한 뒤 다시 돌리면 등록이 없으므로 add 부터 한다
registerMarketplace() {
    local want=$1
    local have source="${MARKETPLACE_URL}"

    have=$(marketplaceRef)
    [[ -z "${want}" ]] || source="${MARKETPLACE_URL}#${want}"

    if [[ "${have}" == "${want}" ]]; then
        say "  ${MARKETPLACE} 는 이미 ref '${want:-없음}' 로 등록됨 — 갱신만"
        runClaude plugin marketplace update "${MARKETPLACE}" || warn "${MARKETPLACE} 갱신 실패 — 지금 사본으로 이어감"
        return 0
    fi

    # remove 뒤 add 가 실패하면 개인 플러그인이 모두 빠진 채 멈추므로 받을 수 있는지 먼저 본다
    if [[ -n "${want}" ]] && ! git ls-remote --exit-code "${MARKETPLACE_URL}" "refs/heads/${want}" "refs/tags/${want}" >/dev/null 2>&1; then
        die "${MARKETPLACE_URL} 에서 ${want} (브랜치 · 태그) 를 찾지 못했습니다 — 네트워크 · push 를 확인하세요 (아직 아무것도 바꾸지 않음)"
    fi

    guardSettings
    [[ "${have}" == "-" ]] || runClaude plugin marketplace remove "${MARKETPLACE}"
    runClaude plugin marketplace add "${source}" --scope user
    restoreSettings
}

# settings 의 extraKnownMarketplaces 중 이 장비에 등록되지 않은 것을 등록한다 (개인 마켓플레이스는 registerMarketplace 가 맡음).
# make sync 는 마켓플레이스를 등록하지 않아, 남길 플러그인의 마켓플레이스가 없는 장비는 설치에서 멈춘다
registerDeclaredMarketplaces() {
    local name source found=""

    [[ -f "${SETTINGS}" ]] || return 0

    while IFS=$'\t' read -r name source; do
        [[ -n "${name}" && -n "${source}" ]] || continue
        [[ "${name}" != "${MARKETPLACE}" ]] || continue
        isMarketplaceKnown "${name}" && continue
        found=1
        guardSettings
        runClaude plugin marketplace add "${source}" --scope user
    done < <(jq -r '.extraKnownMarketplaces // {} | to_entries[]
        | [.key, (if .value.source.source == "github" then .value.source.repo else .value.source.url end)
            + (if .value.source.ref then "#" + .value.source.ref else "" end)] | @tsv' "${SETTINGS}")

    restoreSettings
    [[ -n "${found}" ]] || say "  settings 에 적힌 다른 마켓플레이스는 모두 등록돼 있음"
}

# 인자: 플러그인 id... — 없으면 설치, 있는데 마켓플레이스의 지금 판이 아니면 update, 그래도 다르면 데이터를 두고 다시 깐다
ensurePlugins() {
    local id

    guardSettings

    for id in "$@"; do
        if ! isPluginInstalled "${id}"; then
            runClaude plugin install "${id}" --scope user
            continue
        fi

        if isPluginCurrent "${id}"; then
            say "  ${id}: 지금 판"
            continue
        fi

        runClaude plugin update "${id}" --scope user || true

        if [[ -n "${DRY_RUN}" ]]; then
            say "  [dry] (update 뒤에도 판이 다르면) claude plugin uninstall ${id} --keep-data → install"
            continue
        fi

        isPluginCurrent "${id}" && continue
        runClaude plugin uninstall "${id}" --scope user --keep-data
        runClaude plugin install "${id}" --scope user
    done

    restoreSettings
}

# marketplace remove 가 지운 남길 플러그인의 데이터를 백업에서 되살린다 (없거나 다시 깔며 빈 폴더가 된 것만)
restorePluginData() {
    local id dir member

    [[ -n "${ARCHIVE_MADE}" && -f "${ARCHIVE_MADE}" ]] || return 0

    for id in "${KEEP_PLUGINS[@]}"; do
        dir=$(pluginDataDir "${id}")
        [[ -z "$(ls -A "${dir}" 2>/dev/null)" ]] || continue
        member="${dir#/}"
        tar -tzf "${ARCHIVE_MADE}" "${member}" >/dev/null 2>&1 || continue
        run tar -xzf "${ARCHIVE_MADE}" -C / "${member}"
    done
}

#--------------------------------------------------------------------------
# 5 make sync
#--------------------------------------------------------------------------

runMakeSync() {
    guardSettings
    run make -C "${DOTFILES_DIR}" sync
    restoreSettings
}

#--------------------------------------------------------------------------
# 6 걷어냄
#--------------------------------------------------------------------------

removePlugins() {
    local id name found=""

    guardSettings

    for id in "${REMOVE_PLUGINS[@]}"; do
        isPluginInstalled "${id}" || continue
        found=1
        runClaude plugin uninstall "${id}" --scope user
    done

    for name in "${REMOVE_MARKETPLACES[@]}"; do
        isMarketplaceKnown "${name}" || continue
        found=1
        runClaude plugin marketplace remove "${name}"
    done

    restoreSettings
    [[ -n "${found}" ]] || say "  걷어낼 플러그인 · 마켓플레이스 없음"
}

removeMcpServers() {
    local name found=""

    for name in "${REMOVE_MCP[@]}"; do
        isMcpPresent "${name}" || continue
        found=1
        runClaude mcp remove "${name}" --scope user
    done

    [[ -n "${found}" ]] || say "  걷어낼 MCP 없음"
}

# 옛 workstyle 의 규칙 폴더 — 체크아웃으로 가는 심링크든 사본 폴더 (.synced-copy 표시) 든 지운다
removeOldRulesFolder() {
    local folder="${CLAUDE_DIR}/workstyle"

    if [[ -L "${folder}" ]] || [[ -f "${folder}/.synced-copy" ]]; then
        removePath "${folder}"
    elif [[ -e "${folder}" ]]; then
        warn "${folder} 가 옛 workstyle 사본 표시 (.synced-copy) 없는 폴더라 두었다 — 직접 확인"
    fi
}

removeListedPaths() {
    local path found=""

    for path in "${REMOVE_PATHS[@]}"; do
        [[ -e "${path}" || -L "${path}" ]] || continue
        found=1
        removePath "${path}"
    done

    [[ -n "${found}" ]] || say "  지울 경로 없음"
}

# 자동 갱신 상태 파일의 cc-marketplace 줄 — 그 대상을 자동 갱신에서 뺐으므로 남으면 메뉴 막대에 옛 상태가 계속 뜬다
removeAutoUpdateStatusLine() {
    [[ -f "${AUTO_UPDATE_STATUS}" ]] && awk -F'\t' '$1 == "cc-marketplace" { found = 1 } END { exit !found }' "${AUTO_UPDATE_STATUS}" || return 0

    if [[ -n "${DRY_RUN}" ]]; then
        say "  [dry] 자동 갱신 상태 파일의 cc-marketplace 줄 지우기: ${AUTO_UPDATE_STATUS}"
        return 0
    fi

    local tmp="${AUTO_UPDATE_STATUS}.tmp.$$"

    awk -F'\t' '$1 != "cc-marketplace"' "${AUTO_UPDATE_STATUS}" >"${tmp}" && mv -f "${tmp}" "${AUTO_UPDATE_STATUS}"
    say "  자동 갱신 상태 파일의 cc-marketplace 줄을 지움"
}

# 인자: REMOVE_LINKS 항목 — 링크가 적힌 앞부분 중 하나로 시작하는 곳을 가리키면 참
isExpectedLink() {
    local link=${1%%|*}
    local prefixes target prefix

    [[ -L "${link}" ]] || return 1
    target=$(readlink "${link}")
    IFS='|' read -r -a prefixes <<<"${1#*|}"

    for prefix in "${prefixes[@]}"; do
        [[ "${target}" == "${prefix}"* ]] && return 0
    done

    return 1
}

removeListedLinks() {
    local entry link target found=""

    for entry in "${REMOVE_LINKS[@]}"; do
        link=${entry%%|*}

        if [[ -L "${link}" ]]; then
            target=$(readlink "${link}")

            if isExpectedLink "${entry}"; then
                found=1
                removePath "${link}"
            else
                warn "${link} 가 예상 밖의 곳 (${target}) 을 가리켜 두었다"
            fi
        elif [[ -e "${link}" ]]; then
            warn "${link} 가 링크가 아니라 두었다"
        fi
    done

    [[ -n "${found}" ]] || say "  지울 링크 없음"
}

#--------------------------------------------------------------------------
# 7 회사 workspace
#--------------------------------------------------------------------------

isWorkspacePresent() {
    git -C "${WORKSPACE_DIR}" rev-parse --git-dir >/dev/null 2>&1
}

# 기본 브랜치에 있을 때만 pull --ff-only. 다른 작업의 미커밋 변경이 있을 수 있어 stash · reset · checkout 은 쓰지 않고, 안 되면 경고만 한다
pullWorkspace() {
    local branch current

    if ! isWorkspacePresent; then
        say "  회사 workspace 없음 (${WORKSPACE_DIR}) — 건너뜀. ~/.claude/skills 의 스킬은 그대로 둔다"
        return 0
    fi

    branch=$(defaultBranchOf "${WORKSPACE_DIR}")
    current=$(currentBranchOf "${WORKSPACE_DIR}")

    if [[ "${current}" != "${branch}" ]]; then
        warn "회사 workspace 가 기본 브랜치 (${branch}) 가 아닌 '${current:-detached}' 라 받지 않았다 — 기본 브랜치로 돌아간 뒤 그 폴더에서 git pull --ff-only"
        return 0
    fi

    if ! run git -C "${WORKSPACE_DIR}" pull --ff-only --quiet; then
        warn "회사 workspace pull --ff-only 실패 — 미커밋 변경 · 앞선 커밋을 확인한 뒤 그 폴더에서 git pull --ff-only"
    fi
}

# 회사 workspace 의 프로젝트 스킬로 옮긴 사용자 스킬을 ~/.claude/skills 에서 지운다. 회사 쪽 사본이 있을 때만 (dry-run 은 원격 기본 브랜치도 본다)
removeMovedSkills() {
    local dir name branch found=""

    isWorkspacePresent || return 0
    [[ -d "${CLAUDE_DIR}/skills" ]] || return 0
    branch=$(defaultBranchOf "${WORKSPACE_DIR}")

    for dir in "${CLAUDE_DIR}"/skills/*/; do
        dir=${dir%/}
        name=$(basename "${dir}")
        [[ -d "${dir}" && ! -L "${dir}" ]] || continue

        if [[ -f "${WORKSPACE_DIR}/.claude/skills/${name}/SKILL.md" ]]; then
            found=1
            say "  ${name}: 회사 workspace 에 같은 스킬이 있어 사용자 스킬을 지운다"
            removePath "${dir}"
        elif [[ -n "${DRY_RUN}" ]] && git -C "${WORKSPACE_DIR}" cat-file -e "origin/${branch}:.claude/skills/${name}/SKILL.md" 2>/dev/null; then
            found=1
            say "  [dry] ${name}: pull 뒤 회사 workspace 에 같은 스킬이 생기므로 지움 — rm -rf ${dir}"
        fi
    done

    [[ -n "${found}" ]] || say "  옮긴 스킬 없음"
}

#--------------------------------------------------------------------------
# 8 확인
#--------------------------------------------------------------------------

# 설치된 workstyle 의 규칙 복사 훅을 직접 한 번 돌린다 (claude -p 는 비대화형 훅 동작이 바뀔 수 있어 쓰지 않음)
runRulesHook() {
    local root

    root=$(installedField "workstyle@${MARKETPLACE}" installPath)
    [[ -n "${root}" && -f "${root}/hooks/install-rules.sh" ]] || return 1
    CLAUDE_PLUGIN_ROOT="${root}" bash "${root}/hooks/install-rules.sh" >/dev/null
}

verifyApply() {
    local id name path entry link problems=()

    if [[ -n "${DRY_RUN}" ]]; then
        say "  [dry] 설치 목록 · 판 · 걷어낸 것 · 규칙 복사 (${CLAUDE_DIR}/rules/workstyle/core.md) · dotfiles 깨끗함을 확인"
        return 0
    fi

    for id in "${KEEP_PLUGINS[@]}"; do
        isPluginInstalled "${id}" || problems+=("남길 플러그인이 없다: ${id}")
        isPluginCurrent "${id}" || problems+=("마켓플레이스의 지금 판이 아니다: ${id}")
    done

    for id in "${REMOVE_PLUGINS[@]}"; do
        ! isPluginInstalled "${id}" || problems+=("걷어낼 플러그인이 남았다: ${id}")
    done

    for name in "${REMOVE_MARKETPLACES[@]}"; do
        ! isMarketplaceKnown "${name}" || problems+=("걷어낼 마켓플레이스가 남았다: ${name}")
    done

    [[ "$(marketplaceRef)" == "${REF}" ]] || problems+=("${MARKETPLACE} 의 ref 가 '$(marketplaceRef)' 다 (원함: '${REF:-없음}')")

    for name in "${REMOVE_MCP[@]}"; do
        ! isMcpPresent "${name}" || problems+=("걷어낼 MCP 가 남았다: ${name}")
    done

    for path in "${REMOVE_PATHS[@]}"; do
        [[ ! -e "${path}" && ! -L "${path}" ]] || problems+=("지울 경로가 남았다: ${path}")
    done

    for entry in "${REMOVE_LINKS[@]}"; do
        ! isExpectedLink "${entry}" || problems+=("지울 링크가 남았다: ${entry%%|*}")
    done

    [[ ! -L "${CLAUDE_DIR}/workstyle" && ! -f "${CLAUDE_DIR}/workstyle/.synced-copy" ]] || problems+=("옛 규칙 폴더가 남았다: ${CLAUDE_DIR}/workstyle")

    if ! runRulesHook || [[ ! -f "${CLAUDE_DIR}/rules/workstyle/core.md" ]]; then
        problems+=("규칙 복사 훅을 돌려도 ${CLAUDE_DIR}/rules/workstyle/core.md 가 없다")
    fi

    [[ -z "$(dotfilesStatus)" ]] || problems+=("${DOTFILES_DIR} 가 깨끗하지 않다: $(dotfilesStatus | tr '\n' ' ')")

    if (( ${#problems[@]} > 0 )); then
        printf '  x %s\n' "${problems[@]}"
        die "확인에서 ${#problems[@]}건이 남았습니다"
    fi

    say "  설치 목록 · 판 · 걷어낸 것 · 규칙 복사 · dotfiles 모두 통과"
}

#--------------------------------------------------------------------------
# 9 사람이 볼 항목
#--------------------------------------------------------------------------

# 떠 있는 Claude 세션 — 시작할 때 실린 옛 구성으로 계속 돈다 (이름만 보이고 실행 인자의 글은 보이지 않게)
listRunningSessions() {
    ps -Ao pid=,tty=,command= | awk '
        { n = split($3, parts, "/") }
        parts[n] == "claude" {
            name = "(이름 없음)"
            for (i = 4; i < NF; i++) if ($i == "-n" || $i == "--name") { name = $(i + 1); break }
            printf "    pid %s · %s · %s\n", $1, $2, name
        }'
}

printHumanChecks() {
    local sessions

    say "  새 세션을 열어 확인하고 결과를 태스크 notes.md 에 남긴다:"
    say "    - 규칙이 실림 (/memory 에 ${CLAUDE_DIR}/rules/workstyle/core.md)"
    say "    - 팀메이트를 띄울 수 있음 · child-session 자식 하나"
    say "    - tmux 창 아이콘 · 완료 알림 · statusline · ysk-midturn 메모 전달"

    sessions=$(listRunningSessions)
    [[ -n "${sessions}" ]] || return 0

    say "  떠 있는 Claude 세션 — 옛 구성으로 계속 돈다. 다시 열어야 새 구성이 실린다:"
    say "${sessions}"
}

printWarnings() {
    (( ${#WARNINGS[@]} > 0 )) || return 0

    say ""
    say "경고 ${#WARNINGS[@]}건 (실패는 아님 — 직접 확인):"
    printf '  ! %s\n' "${WARNINGS[@]}"
}

#--------------------------------------------------------------------------
# apply
#--------------------------------------------------------------------------

applyHarness() {
    local target

    step "1/9 사전 점검 · 자동 갱신 잠금"
    checkTools
    ensureDotfilesClean
    lockAutoUpdate

    step "2/9 백업"
    makeBackup

    step "3/9 dotfiles → ${REF:-기본 브랜치}"
    target=${REF:-$(defaultBranchOf "${DOTFILES_DIR}")}
    fetchDotfiles
    if ! isNewTree "${target}"; then
        local stale="원격 dotfiles 의 ${target} 가 아직 옛 구성입니다 (claude/CLAUDE.md 가 있거나 harness-reset.sh 가 없음) — push 를 확인하세요"

        [[ -n "${DRY_RUN}" ]] || die "${stale}"
        warn "${stale} (dry-run 은 fetch 하지 않아 지난 fetch 기준)"
    fi

    switchDotfilesBranch "${target}"

    step "4/9 개인 마켓플레이스 (ref '${REF:-없음}') · 남길 플러그인"
    registerMarketplace "${REF}"
    registerDeclaredMarketplaces
    ensurePlugins "${KEEP_PLUGINS[@]}"
    restorePluginData

    step "5/9 make sync"
    runMakeSync

    step "6/9 걷어냄"
    removePlugins
    removeMcpServers
    removeOldRulesFolder
    removeListedPaths
    removeListedLinks
    removeAutoUpdateStatusLine

    step "7/9 회사 workspace"
    pullWorkspace
    removeMovedSkills

    step "8/9 확인"
    verifyApply

    step "9/9 마무리"
    releaseLock
    [[ -n "${DRY_RUN}" ]] || say "  자동 갱신 잠금을 풀었음"
    printHumanChecks
    printWarnings

    if [[ -n "${DRY_RUN}" ]]; then
        say ""
        say "dry-run — 지금 상태 기준이라 앞 단계가 바꿀 것 (브랜치 · 마켓플레이스 사본) 은 반영하지 않았다. 아무것도 바꾸지 않았다"
    fi
}

#--------------------------------------------------------------------------
# rollback
#--------------------------------------------------------------------------

# master 에 병합 전이면 (기본 브랜치에 옛 claude/CLAUDE.md 가 있음) 기본 브랜치, 병합 뒤면 태그로 detach
rollbackDotfiles() {
    local branch

    fetchDotfiles
    branch=$(defaultBranchOf "${DOTFILES_DIR}")

    if git -C "${DOTFILES_DIR}" cat-file -e "origin/${branch}:claude/CLAUDE.md" 2>/dev/null; then
        ROLLBACK_TREE="origin/${branch}"
        switchDotfilesBranch "${branch}"
        return 0
    fi

    ROLLBACK_TREE="${TAG}"

    if [[ "$(git -C "${DOTFILES_DIR}" rev-parse HEAD)" == "$(git -C "${DOTFILES_DIR}" rev-parse "${TAG}^{commit}" 2>/dev/null || true)" ]]; then
        say "  이미 ${TAG}"
        return 0
    fi

    run git -C "${DOTFILES_DIR}" switch --quiet --detach "${TAG}"
    say "  ${TAG} 로 detach — 그동안 dotfiles 자동 갱신은 받지 않는다"
}

# archive 안 파일 하나를 표준출력으로
readArchiveFile() {
    tar -xzf "${ARCHIVE}" -O "$1" 2>/dev/null
}

archiveHas() {
    tar -tzf "${ARCHIVE}" "$1" >/dev/null 2>&1
}

# 걷어낸 마켓플레이스를 archive 의 known_marketplaces.json 출처로 다시 등록한다
restoreMarketplaces() {
    local known name source

    known=$(readArchiveFile "${KNOWN#/}" || true)
    [[ -n "${known}" ]] || { warn "archive 에 known_marketplaces.json 이 없어 마켓플레이스를 다시 등록하지 못했다"; return 0; }

    guardSettings

    for name in "${REMOVE_MARKETPLACES[@]}"; do
        isMarketplaceKnown "${name}" && continue
        source=$(jq -r --arg name "${name}" '
            .[$name].source // empty
            | (if .source == "github" then .repo elif .source == "directory" then .path else .url end)
              + (if .ref then "#" + .ref else "" end)' <<<"${known}")
        [[ -n "${source}" ]] || continue
        runClaude plugin marketplace add "${source}" --scope user || warn "마켓플레이스 ${name} 를 다시 등록하지 못했다"
    done

    restoreSettings
}

# 되돌린 settings 에는 ref 가 없어 다음 갱신 때 main 으로 돌아갈 수 있으므로 작업 파일에 태그 ref 를 적어 둔다 (dotfiles 가 일부러 더러워진다)
pinSettingsRef() {
    local edited

    if ! jq -e --arg name "${MARKETPLACE}" '.extraKnownMarketplaces[$name].source' "${DOTFILES_SETTINGS}" >/dev/null 2>&1; then
        return 0
    fi

    if jq -e --arg name "${MARKETPLACE}" --arg tag "${TAG}" '.extraKnownMarketplaces[$name].source.ref == $tag' "${DOTFILES_SETTINGS}" >/dev/null; then
        return 0
    fi

    say "  settings 의 ${MARKETPLACE} source 에 ref ${TAG} 를 적는다"
    [[ -z "${DRY_RUN}" ]] || return 0

    edited=$(makeTempFile)
    jq --indent 2 --arg name "${MARKETPLACE}" --arg tag "${TAG}" '.extraKnownMarketplaces[$name].source.ref = $tag' "${DOTFILES_SETTINGS}" >"${edited}"
    cat "${edited}" >"${DOTFILES_SETTINGS}"
    rm -f "${edited}"
}

# 새 규칙 폴더를 지우고 archive 의 파일을 되살린다. ~/.claude.json 은 통째로 덮지 않고 걷어낸 MCP 만 되살린다
restoreFiles() {
    local path member members=() entry name target

    [[ ! -e "${CLAUDE_DIR}/rules/workstyle" ]] || removePath "${CLAUDE_DIR}/rules/workstyle"

    for path in "${BACKUP_PATHS[@]}"; do
        case "${path}" in
            "${CLAUDE_JSON}" | "${INSTALLED}" | "${KNOWN}" | "${HOME}"/Library/LaunchAgents/*) continue ;;
        esac

        member="${path#/}"
        archiveHas "${member}" && members+=("${member}")
    done

    (( ${#members[@]} == 0 )) || run tar -xzf "${ARCHIVE}" -C / "${members[@]}"

    # ~/.config/claude — 링크가 살아 있으면 두고, 없거나 끊겼으면 (회사 workspace 에서 지워짐) archive 의 내용을 상태 폴더에 두고 링크로 건다.
    # 링크로 두어야 다음 apply 가 REMOVE_LINKS 로 걷어낸다
    while IFS= read -r entry; do
        [[ -n "${entry}" && "${entry}" != */ ]] || continue
        name=${entry#./config-claude/}
        target="${PRIVATE_CONFIG_DIR}/${name}"
        [[ ! -e "${target}" ]] || continue

        if [[ -n "${DRY_RUN}" ]]; then
            say "  [dry] ${target} → ${RESTORED_CONFIG_DIR}/${name} (archive 의 내용)"
            continue
        fi

        mkdir -p "$(dirname "${RESTORED_CONFIG_DIR}/${name}")" "$(dirname "${target}")"
        readArchiveFile "${entry}" >"${RESTORED_CONFIG_DIR}/${name}"
        [[ ! -L "${target}" ]] || rm -f "${target}"
        ln -s "${RESTORED_CONFIG_DIR}/${name}" "${target}"
        say "  ${target} → ${RESTORED_CONFIG_DIR}/${name} (archive 의 내용)"
    done < <(tar -tzf "${ARCHIVE}" | grep '^\./config-claude/.' || true)

    restoreMcpServers
}

restoreMcpServers() {
    local saved name server

    saved=$(readArchiveFile "${CLAUDE_JSON#/}" || true)
    [[ -n "${saved}" ]] || { warn "archive 에 ${CLAUDE_JSON} 이 없어 MCP 를 되살리지 못했다"; return 0; }

    for name in "${REMOVE_MCP[@]}"; do
        isMcpPresent "${name}" && continue
        server=$(jq -c --arg name "${name}" '.mcpServers[$name] // empty' <<<"${saved}")
        [[ -n "${server}" ]] || continue

        if [[ -n "${DRY_RUN}" ]]; then
            say "  [dry] claude mcp add-json ${name} - --scope user (archive 의 설정)"
            continue
        fi

        say "  \$ claude mcp add-json ${name} - --scope user"
        (cd "${HOME}" && claude mcp add-json "${name}" - --scope user <<<"${server}") || warn "MCP ${name} 를 되살리지 못했다"
    done
}

# 옛 settings 의 enabledPlugins (내장 제외) — dry-run 은 돌아갈 트리의 파일을 읽는다
oldPlugins() {
    local settings

    if [[ -n "${DRY_RUN}" ]]; then
        settings=$(git -C "${DOTFILES_DIR}" show "${ROLLBACK_TREE}:claude/settings.json" 2>/dev/null || echo '{}')
    else
        settings=$(cat "${SETTINGS}")
    fi

    jq -r '.enabledPlugins // {} | keys[] | select(endswith("@builtin") | not)' <<<"${settings}"
}

rollbackHarness() {
    local line plugins=()

    [[ -f "${ARCHIVE}" ]] || die "archive 가 없습니다: ${ARCHIVE}"
    archiveHas "./MANIFEST.md" || die "harness-reset.sh apply 가 만든 archive 가 아닙니다 (MANIFEST.md 없음): ${ARCHIVE}"

    step "1/6 사전 점검 · 자동 갱신 잠금"
    checkTools
    ensureDotfilesClean
    lockAutoUpdate

    step "2/6 dotfiles → 옛 하네스"
    rollbackDotfiles

    step "3/6 개인 마켓플레이스 → ${TAG} · 걷어낸 마켓플레이스"
    registerMarketplace "${TAG}"
    restoreMarketplaces
    pinSettingsRef

    step "4/6 파일 · MCP 되살리기"
    restoreFiles

    step "5/6 옛 플러그인 · make sync"
    while IFS= read -r line; do
        [[ -n "${line}" ]] && plugins+=("${line}")
    done < <(oldPlugins)
    (( ${#plugins[@]} == 0 )) || ensurePlugins "${plugins[@]}"
    runMakeSync

    step "6/6 마무리"
    releaseLock

    if [[ ! -f "${CLAUDE_DIR}/workstyle/AGENTS.md" ]]; then
        say "  ${CLAUDE_DIR}/workstyle/AGENTS.md 가 없다 — 새 세션에서 /workstyle:setup 으로 다시 건다"
    fi

    say "  회사 workspace 는 되돌리지 않았다 (필요하면 revert 커밋으로 따로)"
    say "  다시 새 구성으로: bash <dotfiles>/scripts/harness-reset.sh apply [--ref <브랜치>] (되돌리기가 적은 settings ref 는 apply 가 지운다)"
    printWarnings
}

#--------------------------------------------------------------------------
# main
#--------------------------------------------------------------------------

parseArgs() {
    COMMAND=${1:-}
    shift || true

    while (( $# > 0 )); do
        case "$1" in
            --dry-run) DRY_RUN=1 ;;
            --ref)
                [[ "${COMMAND}" == apply && -n "${2:-}" ]] || { usage >&2; exit 2; }
                REF=$2
                shift
                ;;
            -h | --help) usage; exit 0 ;;
            *)
                [[ "${COMMAND}" == rollback && -z "${ARCHIVE}" ]] || { usage >&2; exit 2; }
                ARCHIVE=$1
                ;;
        esac

        shift
    done

    case "${COMMAND}" in
        apply) ;;
        rollback)
            [[ -n "${ARCHIVE}" ]] || { usage >&2; exit 2; }
            [[ "${ARCHIVE}" == /* ]] || ARCHIVE="${PWD}/${ARCHIVE}"
            ;;
        -h | --help | help) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
}

main() {
    parseArgs "$@"

    if [[ -z "${DRY_RUN}" ]]; then
        reexecFromCopy "$@"
        trap onExit EXIT
        trap 'exit 130' INT TERM
        startLog
    else
        say "dry-run — 상태를 읽기만 하고 할 일을 출력한다"
    fi

    if [[ "${COMMAND}" == apply ]]; then
        applyHarness
    else
        rollbackHarness
    fi
}

main "$@"; exit $?

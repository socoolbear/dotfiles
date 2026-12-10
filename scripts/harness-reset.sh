#!/usr/bin/env bash
#
# 하네스 reset — 장비마다 하는 단계 (백업 · 자동 갱신 잠금 · 새 구성 설치 · 걷어냄 · 회사 workspace 받기 · 확인) 를 명령 하나로 한다.
# 모든 장비에 적용한 뒤 지운다 — 한 줄 진입점 (go) 도 이 파일 안이라 함께 사라지고, 문서의 한 줄 명령도 그때 지운다.
# 다음 정리 때는 아래 배열만 고쳐 쓴다.
#
# 회사 workspace 는 이 스크립트 apply 로만 받는다 (먼저 손으로 받으면 그 저장소의 규칙 글이 아직 깔리지 않은 새 전역 규칙을 가리킨다).
#
# 사용:
#   harness-reset.sh apply [--ref <브랜치>] [--dry-run] [--yes]   새 구성으로 맞춘다. --ref 는 dotfiles · 개인 마켓플레이스를 그 브랜치로 (없으면 기본 브랜치)
#   harness-reset.sh rollback <archive> [--dry-run]               apply 가 만든 백업으로 옛 하네스에 돌린다 (회사 workspace 는 돌리지 않는다)
#   harness-reset.sh go [--check | --apply]                       다른 장비의 한 줄 진입점 — 기본 브랜치로 사전 점검 (dry-run) → 한 번 묻고 → apply → 결과 요약 (파일 · 클립보드)
#              --check  묻지 않고 사전 점검까지만 한다 (대답 n 과 같음). 막힘이 없으면 rc 0
#              --apply  묻지 않고 적용한다 (대답 y 와 같음 — 사전 점검이 막으면 적용하지 않는다)
#              둘 다 터미널이 없어도 돌고 (Claude Code 프롬프트의 ! — 세션의 Bash 도구로는 안전 훅이 막는다), 끝에 결과 요약 전문을 표준출력에도 낸다
#   --dry-run  상태를 읽기만 하고 할 일을 출력한다. 잠금 · 백업 · 로그 파일도 만들지 않는다. 사전 점검은 실제 실행과 같게 돈다 (git fetch 포함)
#              (dotfiles 의 git status 가 settings 비공개 필터를 부르므로 그 보관 파일 private.json 은 다시 쓰일 수 있다 — 내용은 같다.
#               Claude Code 를 한 번도 안 띄운 장비는 사전 점검의 claude auth status 가 빈 설정 파일을, python3 확인이 캐시 폴더를 만든다)
#   --yes      사전 점검에 경고가 있어도 묻지 않고 계속한다 (표준입력이 터미널이 아니면 원래 묻지 않는다)
# Claude 세션의 Bash 도구 (2분 제한) 가 아니라 터미널이나 Claude Code 프롬프트의 ! 로 돌린다 — 강제로 끊기면 settings 되돌리기 · 잠금 풀기가 돌지 않는다
#
# 다른 장비에서는 저장소를 먼저 받지 않고 두 줄 — 점검 요약을 보고 괜찮으면 적용 (받기는 3단계가 백업 · 깨끗함 확인 뒤에 한다):
#   curl -fsSL https://raw.githubusercontent.com/socoolbear/dotfiles/master/scripts/harness-reset.sh | bash -s go --check
#   curl -fsSL https://raw.githubusercontent.com/socoolbear/dotfiles/master/scripts/harness-reset.sh | bash -s go --apply
# 선택지 없이 bash -s go 로 치면 터미널에서 한 번 묻는다. go 는 표준입력으로 읽혀도 되게 자신을 복사하지 않는다 — fetch 한 뒤 원격 기본 브랜치의 스크립트를 임시 파일로 꺼내 apply 를 돌리고,
# 대답은 표준입력이 아니라 터미널 (/dev/tty) 에서 받는다. apply · rollback 을 직접 부를 때는 bash <(git show …) 꼴을 쓰지 않는다
# (시작할 때 자신을 복사하는데 그 꼴은 빈 파일이 복사된다):
#   f=$(mktemp) && git -C ~/.dotfiles fetch -q origin && git -C ~/.dotfiles show origin/master:scripts/harness-reset.sh > "$f" && bash "$f" apply
# 사전 점검만 보려면 apply --dry-run, 적용 뒤 점검만 다시 보려면 apply 를 다시 돌린다 (할 일이 없으면 점검만 돈다)
#
# apply 의 순서 — 단계마다 지금 상태를 먼저 보고, 이미 끝났으면 건너뛴다 (실패한 뒤 다시 돌리면 남은 것만 한다)
#   1 사전 점검 (막음 · 경고 · 정보 · 이 장비에만 있는 것을 모아 한 번에. 막히면 아무것도 바꾸지 않고 rc 1, 경고가 있으면 터미널에서 한 번 묻는다) · 자동 갱신 잠금
#   2 백업 (실행마다 새로 — make sync 가 바꿀 실파일 · 실폴더 · plist 포함)   3 dotfiles 브랜치   4 개인 마켓플레이스 · 남길 플러그인 · cc-safety-net 정책 파일   5 make sync   6 걷어냄
#   7 회사 workspace pull · 옮긴 스킬 정리 · taskspace 워크스페이스 점검 (알리기만)   8 확인 · 장비 점검 (machine.sh · doctor.sh — 남은 FAIL · WARN 은 경고)
#   9 잠금 풀고 사람이 볼 항목
#
# 이 장비에만 있는 것 — 장비마다 업무가 달라 플러그인 · 손으로 넣은 설정 · 규칙 · 스킬이 다를 수 있다. 사전 점검이 알리기만 한다:
#   [그대로 둠] 목록 밖 플러그인 · 마켓플레이스 · MCP · rules/ 의 workstyle 밖 · 사용자 스킬 · 에이전트 · 명령 · settings.local.json · 지킨 것
#   [딸려 지워짐] 지울 마켓플레이스의 목록 밖 플러그인 · 개인 마켓플레이스를 다시 등록하며 빠지는 플러그인 · 회사 workspace 와 이름만 같은 스킬 · 옛 규칙 사본에서 고친 파일
#   [make sync] 링크로 바뀌는 실파일 · 실폴더 · 다른 곳 링크 · 새 틀과 다른 plist   [settings] 지금과 맞출 settings 의 키 차이 (값은 쓰지 않음)   [git] 앞선 · 갈라진 저장소
# 지울 것 — 지울 목록 가운데 이 장비에 지금 있는 것을 사전 점검 뒤에 따로 낸다 (go 의 결과 요약은 맨 앞에 담는다). 이름은 아래 harness-keep 에 그대로 적을 수 있는 꼴
# 지키기 — 지울 목록에 있어도 이 장비에서는 남길 것:
#   ~/.config/claude/harness-keep (이 스크립트만 읽는다, Claude Code 는 읽지 않음) — 한 줄에 이름 하나 (# 뒤는 주석, 빈 줄 · 앞뒤 공백 무시).
#     모든 지울 목록 (플러그인 · 마켓플레이스 · MCP · 경로 · 링크 · 회사 workspace 와 이름이 같아 지우는 스킬) 에서 뺀다. 각 목록에 적힌 꼴 그대로 맞춘다 —
#     플러그인은 이름@마켓플레이스, 경로 · 링크는 ~/… 또는 절대 경로, 스킬은 이름 (또는 ~/.claude/skills/<이름>). 지킨 플러그인의 마켓플레이스도 지킨다
#   ~/.config/claude/machine.json (cc · cct 가 --settings 로 싣는 장비별 설정) 의 enabledPlugins 에서 켠 플러그인과
#     extraKnownMarketplaces 에 선언한 마켓플레이스는 지울 목록에서 뺀다 (지킨 플러그인의 마켓플레이스도). datadog 처럼 지울 목록과 겹치면 machine.json 이 이긴다
#   마켓플레이스를 지켜도 지울 목록에 적힌 그 마켓플레이스의 플러그인은 따로 지켜야 남는다 (목록 밖 플러그인은 딸려 지워지지 않는다)
# dotfiles 의 지금 커밋에 원격에 없는 로컬 커밋이 있으면 사전 점검이 막는다
#
# settings.json 지키기 — ~/.claude/settings.json 은 dotfiles 파일로 가는 링크인데 `claude plugin` 명령이 이 파일을 다시 쓴다
# (marketplace remove 는 enabledPlugins 항목까지 지운다). 그런 명령을 묶어 돌리기 전에 떠 두고 끝나면 (실패 · 중단 때도) 되돌린다.
#
# marketplace remove 에는 --scope 를 붙이지 않는다 — --scope user 는 user settings 에 선언이 없으면 실패하고 (새 settings 에는 걷어낼
# 마켓플레이스 선언이 없다), 다른 범위에 선언이 남으면 등록을 두고 선언만 지운다. 범위 없이 $HOME 에서 돌리면 등록 · 설치 · 데이터까지 지운다 (2.1.334 사전 시험)
#
# 시험용으로 바꿀 수 있는 경로: HOME · DOTFILES_DIR · WORKSPACE_DIR · CLAUDE_CONFIG_DIR · XDG_CONFIG_HOME · HARNESS_RESET_BACKUP_DIR · HARNESS_RESET_HOST
#   HARNESS_RESET_TASKSPACES — 점검할 taskspace 워크스페이스 (콜론으로 나눔, 기본 ~/code/personal. 회사 workspace 자신 · 그 바로 아래 폴더는 늘 본다)
#   HARNESS_RESET_TTY — 선택지 없는 go 가 대답을 읽는 곳 (기본 /dev/tty)
# 로그: ~/.local/state/harness-reset/<날짜>.log (dry-run 은 표준출력만). go 의 결과 요약: ~/.local/state/harness-reset/report-<시각>.md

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
readonly TASKSPACES="${HARNESS_RESET_TASKSPACES:-${HOME}/code/personal}"
readonly DOCTOR_DIR="${DOTFILES_DIR}/.claude/skills/dotfiles-doctor/scripts"
# 장비별 Claude 설정 (dotfiles 밖, cc · cct 가 --settings 로 싣는다) — 여기서 켠 플러그인 · 선언한 마켓플레이스는 지울 목록에서 뺀다
readonly MACHINE_SETTINGS="${PRIVATE_CONFIG_DIR}/machine.json"
# 장비 로컬 지킬 목록 (이 스크립트만 읽는다) — 여기 적은 이름은 모든 지울 목록에서 뺀다
readonly HARNESS_KEEP="${PRIVATE_CONFIG_DIR}/harness-keep"

# 파괴적 명령 가드 — 정책 파일 형식은 검토한 판 기준 (claude/Readme.md). 판이 다르면 정책 파일을 만들지 않는다.
# 검토한 판은 빈칸으로 나눠 적는다 — 먼저 깐 장비는 자동 갱신을 꺼 둬 옛 판에 머물고, 새로 등록하는 장비는 그때의 최신 판이 깔린다
readonly SAFETY_NET="cc-safety-net@cc-marketplace"
readonly SAFETY_NET_REVIEWED="2.8.1 2.9.1 2.9.2"
# 판=검토한 upstream plugin 브랜치 커밋 앞부분 — 적힌 판은 깔린 커밋 (installed_plugins.json 의 gitCommitSha) 까지 맞아야 정책 파일을 만든다.
# 이 목록을 두기 전에 검토한 판 (2.8.1 · 2.9.1) 은 판만 본다
readonly SAFETY_NET_REVIEWED_COMMITS="2.9.2=53ea55a3"
readonly SAFETY_NET_POLICY="${HOME}/.cc-safety-net/policy.json"
readonly SAFETY_NET_POLICY_JSON='{"version": 1, "secret_protection": {"enabled": false}, "destructive_command_protection": {"overrides": {"git.push-delete": "off", "git.branch-force-delete": "off"}}}'

# 짧은 PATH (launchd · 터미널 앱이 띄운 비대화형 셸) 에서 안전 훅이 node 를 찾는 경로 — zsh/zshenv 가 mise shims 를 넣는다
readonly SHORT_PATH="${HOME}/.local/share/mise/shims:/usr/bin:/bin:/usr/sbin:/sbin"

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
# 운영 DB 읽기 MCP (shop-prod-reader · payment-prod-reader · doznut-prod-reader) 는 쓰므로 넣지 않는다
REMOVE_MCP=(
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
ASSUME_YES=""
COMMAND=""
REF=""
TARGET=""
SETTINGS_TREE=""
ARCHIVE=""
ROLLBACK_TREE=""
SETTINGS_SAVED=""
SETTINGS_LINK=""
SETTINGS_TRACKED=""
LOCK_HELD=""
RUN_STARTED=""
RUN_FINISHED=""
POLICY_CREATED=""
PREFLIGHT_REPORT=""
WARNINGS=()
TOP_ALERTS=()
# machine.json 이 지킨 것 (지울 목록에서 뺌) · machine.json · harness-keep 이 지킨 것 중 이미 깔린 플러그인 (개인 마켓플레이스를 다시 등록해 빠지면 다시 깐다)
MACHINE_KEEP_PLUGINS=()
MACHINE_KEEP_MARKETPLACES=()
MACHINE_KEEP_INSTALLED=()
# harness-keep 에 적은 이름 (~ 는 홈으로 펼침) · 지킨 플러그인의 마켓플레이스 · 지울 경로 · 링크에서 뺀 경로
HARNESS_KEEP_NAMES=()
HARNESS_KEEP_MARKETPLACES=()
HARNESS_KEPT_PATHS=()
# make sync 가 링크로 바꾸거나 지우고 다시 거는 실파일 · 실폴더 · 새 틀과 다른 plist — 사전 점검이 찾고 백업이 담는다 (rollback 이 make sync 뒤 되살림)
SYNC_REAL_PATHS=()

usage() {
    cat <<'EOF'
하네스 reset — 장비마다 하는 단계를 명령 하나로 한다.

  harness-reset.sh apply [--ref <브랜치>] [--dry-run] [--yes]
      사전 점검 → 백업 → dotfiles 브랜치 → 개인 마켓플레이스 · 남길 플러그인 → make sync → 걷어냄
      → 회사 workspace pull · taskspace 점검 → 확인 · 장비 점검 → 사람이 볼 항목
      --ref 가 없으면 dotfiles · 개인 마켓플레이스를 기본 브랜치로 맞춘다
      사전 점검에서 막히면 아무것도 바꾸지 않고 rc 1. 사전 점검만 보려면 --dry-run
  harness-reset.sh rollback <archive> [--dry-run]
      apply 가 만든 백업 (~/backup_dotfiles/harness-<날짜>-<장비>.tar.gz) 으로 옛 하네스에 돌린다
  harness-reset.sh go [--check | --apply]
      다른 장비의 한 줄 진입점 — fetch → 기본 브랜치로 사전 점검 (dry-run) → 막힘이 없으면 한 번 묻고 → apply
      → 결과 요약을 ~/.local/state/harness-reset/report-<시각>.md 에 남기고 클립보드에 넣는다
      --check  묻지 않고 사전 점검까지만 (막힘이 없으면 rc 0)
      --apply  묻지 않고 적용 (사전 점검이 막으면 적용하지 않는다)
      두 선택지는 터미널 없이 돌고, 끝에 결과 요약 전문을 표준출력에도 낸다
  --dry-run  상태를 읽기만 하고 할 일을 출력한다 (잠금 · 백업 · 로그 파일도 만들지 않는다)
  --yes      사전 점검에 경고가 있어도 묻지 않고 계속한다

다른 장비에서 (터미널에서 한 줄 — 저장소를 먼저 받지 않는다):
  curl -fsSL https://raw.githubusercontent.com/socoolbear/dotfiles/master/scripts/harness-reset.sh | bash -s go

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
    # 사전 점검은 로그 파일보다 앞에서 돌았으므로 화면에 낸 결과를 로그에만 먼저 적는다
    [[ -z "${PREFLIGHT_REPORT}" ]] || printf '(%s 사전 점검 결과)\n%s' "$(date '+%Y-%m-%d %H:%M:%S')" "${PREFLIGHT_REPORT}" >>"${LOG}"
    exec > >(tee -a "${LOG}") 2>&1
    say "===== $(date '+%Y-%m-%d %H:%M:%S') ${COMMAND} ${REF:+--ref ${REF} }${ARCHIVE} (장비 ${HOST}) ====="
}

# shellcheck disable=SC2329 # trap 으로 부른다
onExit() {
    local status=$?

    restoreSettings || true
    releaseLock || true

    # bash 3.2 는 unbound variable 로 죽을 때 EXIT 트랩에 $? 를 0 으로 넘긴다 — 끝까지 가지 못했으면 실패로 본다
    if (( status == 0 )) && [[ -z "${RUN_FINISHED}" ]]; then
        status=1
    fi

    # 사전 점검에서 멈춘 것은 아무것도 바꾸지 않았으므로 이어서 · 되돌리기 안내를 내지 않는다
    if (( status != 0 )) && [[ -z "${DRY_RUN}" && -n "${RUN_STARTED}" ]]; then
        local script="${HARNESS_RESET_ORIGIN:-${BASH_SOURCE[0]}}"
        local first

        first=${ARCHIVE:-$(firstArchive || true)}

        say ""
        say "실패로 멈췄습니다. settings.json 은 되돌렸고 잠금은 풀었습니다. 반쯤 된 상태는 자동으로 되돌리지 않습니다."
        say "  로그: ${LOG}"
        say "  원인을 고친 뒤 이어서: bash ${script} ${COMMAND}${REF:+ --ref ${REF}}${ARCHIVE:+ ${ARCHIVE}}"
        say "  옛 하네스로 되돌리기: bash ${script} rollback ${first:-${BACKUP_DIR}/harness-<날짜>-<시각>-${HOST}.tar.gz}"
    fi

    removeCopy || true
    exit "${status}"
}

#--------------------------------------------------------------------------
# settings.json 지키기
#--------------------------------------------------------------------------

guardSettings() {
    [[ -z "${DRY_RUN}" && -z "${SETTINGS_SAVED}" && -f "${SETTINGS}" ]] || return 0

    SETTINGS_SAVED=$(makeTempFile)
    SETTINGS_LINK=""
    SETTINGS_TRACKED=""
    [[ -L "${SETTINGS}" ]] && SETTINGS_LINK=$(readlink "${SETTINGS}")
    [[ -L "${SETTINGS}" && "${SETTINGS}" -ef "${DOTFILES_SETTINGS}" ]] && SETTINGS_TRACKED=1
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

    # 내용은 떠 둘 때 dotfiles 파일로 가는 링크였을 때만 되돌린다. 실파일 (빈 홈의 plugin install · Claude Code 를 먼저 쓴 장비) 은
    # make sync 가 링크로 바꾸는 것이 맞는 결과라, 되돌리면 새 링크를 통해 dotfiles 의 settings.json 을 덮어 저장소가 더러워진다
    if [[ -n "${SETTINGS_TRACKED}" ]] && ! cmp -s "${SETTINGS_SAVED}" "${SETTINGS}"; then
        cat "${SETTINGS_SAVED}" >"${SETTINGS}"
        say "  settings.json 을 명령 전 내용으로 되돌림"
    fi

    rm -f "${SETTINGS_SAVED}"
    SETTINGS_SAVED=""
    SETTINGS_TRACKED=""
}

#--------------------------------------------------------------------------
# 상태 읽기
#--------------------------------------------------------------------------

# 필터를 거친 비교라 비공개 항목 차이는 더럽다고 보지 않는다. 색인을 다시 쓰지 않게 --no-optional-locks
dotfilesStatus() {
    git -C "${DOTFILES_DIR}" --no-optional-locks status --porcelain
}

# 인자: 저장소. origin 의 기본 브랜치 — origin/HEAD, 없으면 main · master 중 있는 것 (dotfiles-auto-update.sh 의 defaultBranch 와 같은 순서).
# 못 찾으면 빈 값 (가정하지 않는다 — origin/HEAD 가 없는 main 저장소를 master 로 보고 조용히 안 받던 결함)
defaultBranchOf() {
    local repo=$1
    local head candidate

    if head=$(git -C "${repo}" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null); then
        printf '%s\n' "${head#origin/}"
        return 0
    fi

    for candidate in main master; do
        if git -C "${repo}" rev-parse --verify --quiet "refs/remotes/origin/${candidate}" >/dev/null; then
            printf '%s\n' "${candidate}"
            return 0
        fi
    done
}

currentBranchOf() {
    git -C "$1" symbolic-ref --quiet --short HEAD 2>/dev/null || true
}

# 설치 여부 · 기록은 사용자 범위만 본다 — 제거 · 설치를 --scope user 로 하므로 다른 범위에만 있는 것은 건드리지 않는다 (scope 없는 옛 기록은 사용자 범위)
isPluginInstalled() {
    [[ -f "${INSTALLED}" ]] || return 1
    jq -e --arg id "$1" '(.plugins[$id] // []) | map(select((.scope // "user") == "user")) | length > 0' "${INSTALLED}" >/dev/null
}

# 인자: 플러그인 id, 필드 — 사용자 범위 설치 기록의 값
installedField() {
    [[ -f "${INSTALLED}" ]] || return 0
    jq -r --arg id "$1" --arg field "$2" '
        [.plugins[$id][]? | select((.scope // "user") == "user")] | last
        | (.[$field]? // empty)' "${INSTALLED}"
}

# 인자: 플러그인 id — 사용자 범위가 아닌 설치 기록마다 "범위<탭>프로젝트 경로"
otherScopeInstalls() {
    [[ -f "${INSTALLED}" ]] || return 0
    jq -r --arg id "$1" '.plugins[$id][]? | select((.scope // "user") != "user") | [.scope, (.projectPath // "")] | @tsv' "${INSTALLED}"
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

# 없는 명령을 공백으로 나눠 출력한다
missingTools() {
    local tool missing=""

    for tool in claude jq git make tar; do
        command -v "${tool}" >/dev/null 2>&1 || missing="${missing:+${missing} }${tool}"
    done

    printf '%s\n' "${missing}"
}

isDotfilesRepo() {
    git -C "${DOTFILES_DIR}" rev-parse --git-dir >/dev/null 2>&1
}

# 시험 세션처럼 CLAUDE_CONFIG_DIR 이 다른 곳이면 플러그인은 그 폴더, ~/.config · ~/.codex · ~/.local 은 실제 홈이 대상이 되어 섞인다
isForeignConfigDir() {
    [[ -n "${CLAUDE_CONFIG_DIR:-}" && "${CLAUDE_CONFIG_DIR%/}" != "${HOME}/.claude" ]]
}

checkTools() {
    local missing

    missing=$(missingTools)
    [[ -z "${missing}" ]] || die "명령이 없습니다: ${missing}"
    isDotfilesRepo || die "dotfiles 저장소가 없습니다: ${DOTFILES_DIR}"

    if isForeignConfigDir; then
        die "CLAUDE_CONFIG_DIR (${CLAUDE_CONFIG_DIR}) 이 ~/.claude 가 아닙니다 — 그 변수 없이 터미널에서 다시 실행하세요"
    fi
}

# 인자: dotfiles 의 status --porcelain — rollback 이 settings 의 개인 마켓플레이스 source 에 적은 ref 하나만 더러운 것인가
isOnlyRollbackRef() {
    [[ "$1" == " M claude/settings.json" ]] || return 1
    jq -e --arg name "${MARKETPLACE}" --arg tag "${TAG}" '.extraKnownMarketplaces[$name].source.ref == $tag' "${DOTFILES_SETTINGS}" >/dev/null 2>&1
}

# rollback 이 적은 ref 하나만 더러운 것이면 그것만 지운다 (나머지 변경은 사람이 정리)
clearRollbackRef() {
    local dirty=$1
    local edited

    isOnlyRollbackRef "${dirty}" || return 1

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
# 1 사전 점검 — apply 의 맨 앞 (잠금 · 백업 · 로그 파일보다 앞). dry-run 도 같은 함수가 돈다.
# 파일을 고치지 않는다 (dotfiles git fetch 만 한다). 결과를 모아 한 번에 출력하고, 막는 것이 있으면 rc 1
#--------------------------------------------------------------------------

PRE_BLOCKS=()
PRE_CAUTIONS=()
PRE_INFOS=()

addBlock() {
    PRE_BLOCKS+=("$*")
}

addCaution() {
    PRE_CAUTIONS+=("$*")
}

addInfo() {
    PRE_INFOS+=("$*")
}

# 사전 점검 결과 줄 — 화면에 내고, 로그를 시작할 때 로그에도 적게 모아 둔다
report() {
    printf '%s\n' "$*"
    PREFLIGHT_REPORT+="$*"$'\n'
}

# 짧은 PATH 의 비대화형 셸에서 node 가 도는가 — 안전 훅이 보는 것은 그 세션 PATH 의 node 뿐이다 (workstyle require-safety-runtime.sh)
isNodeOnShortPath() {
    env -i HOME="${HOME}" PATH="${SHORT_PATH}" /bin/sh -c 'node --version' </dev/null >/dev/null 2>&1
}

isPythonWorking() {
    python3 -c 'print(1)' </dev/null >/dev/null 2>&1
}

# 자동 갱신 잠금을 쥔 살아 있는 pid (없으면 1)
autoUpdateHolder() {
    local holder

    holder=$(cat "${LOCK}/pid" 2>/dev/null || true)
    [[ -n "${holder}" ]] && kill -0 "${holder}" 2>/dev/null || return 1
    printf '%s\n' "${holder}"
}

isLoggedIn() {
    (cd "${HOME}" && claude auth status </dev/null >/dev/null 2>&1)
}

# 명령 · 설정 폴더 · node · python3 · dotfiles 위치 — git · jq 없이도 보는 것
preflightEnvironment() {
    local missing

    missing=$(missingTools)
    [[ -z "${missing}" ]] || addBlock "명령이 없다: ${missing}"
    isDotfilesRepo || addBlock "dotfiles 저장소가 없다: ${DOTFILES_DIR}"

    if isForeignConfigDir; then
        addBlock "CLAUDE_CONFIG_DIR (${CLAUDE_CONFIG_DIR}) 이 ~/.claude 가 아니다 — 그 변수 없이 터미널에서 다시 실행"
    fi

    if ! isNodeOnShortPath; then
        if command -v node >/dev/null 2>&1; then
            addCaution "짧은 PATH 에서 node 를 못 찾는다 — Slack 봇 · 터미널 앱이 띄운 세션에서 안전 훅이 모든 도구 호출을 막는다: make -C ${DOTFILES_DIR} mise"
        else
            addBlock "node 가 어디에도 없다 (짧은 PATH 의 mise shims · 지금 셸) — 새 구성의 안전 훅이 모든 도구 호출을 막는다: make -C ${DOTFILES_DIR} mise 뒤 다시 실행"
        fi
    fi

    isPythonWorking || addCaution "python3 가 돌지 않는다 — 결정 기록 · Fable 쉼 자동 켜기가 안 돈다 (Xcode CLT 또는 brew 의 python)"

    if [[ "${DOTFILES_DIR}" != "${HOME}/.dotfiles" ]]; then
        addCaution "dotfiles 가 ~/.dotfiles 가 아니다 (${DOTFILES_DIR}) — settings 가 그 경로로 고정한 ysk-midturn mod 가 실리지 않는다"
    fi
}

# dotfiles 깨끗함 · 원격 · 대상 브랜치 · 개인 마켓플레이스 원격. git fetch 는 작업 트리를 바꾸지 않아 dry-run 도 한다 (1Password 승인 창이 여기서 뜬다)
preflightRemotes() {
    local dirty
    local refs=(HEAD)

    dirty=$(dotfilesStatus)

    if [[ -n "${dirty}" ]] && ! isOnlyRollbackRef "${dirty}"; then
        addBlock "${DOTFILES_DIR} 에 미커밋 · 미추적 변경이 있다 — 정리한 뒤 다시 실행: $(tr '\n' ' ' <<<"${dirty}")"
    fi

    git -C "${DOTFILES_DIR}" fetch --quiet --tags origin || addBlock "dotfiles 원격을 받지 못했다 (git fetch) — 네트워크 · SSH (1Password 승인) 를 확인"
    TARGET=${REF:-$(defaultBranchOf "${DOTFILES_DIR}")}
    SETTINGS_TREE="origin/${TARGET}"

    if [[ -z "${TARGET}" ]]; then
        addBlock "dotfiles 원격의 기본 브랜치를 찾지 못했다 (origin/HEAD · main · master 없음) — --ref 로 지정"
    elif ! git -C "${DOTFILES_DIR}" rev-parse --verify --quiet "refs/remotes/origin/${TARGET}" >/dev/null; then
        addBlock "dotfiles 원격에 ${TARGET} 브랜치가 없다 — push 를 확인"
    elif ! isNewTree "${TARGET}"; then
        addBlock "원격 dotfiles 의 ${TARGET} 가 아직 옛 구성이다 (claude/CLAUDE.md 가 있거나 harness-reset.sh 가 없음) — push 를 확인"
    fi

    blockLocalCommits
    [[ -z "${REF}" ]] || refs=("refs/heads/${REF}" "refs/tags/${REF}")

    if ! git ls-remote --exit-code "${MARKETPLACE_URL}" "${refs[@]}" >/dev/null 2>&1; then
        addBlock "개인 마켓플레이스 원격 (${MARKETPLACE_URL}) 에서 ${REF:-HEAD} 를 조회하지 못했다 — 네트워크 · push 를 확인"
    fi
}

# 자동 갱신 · 로그인 · 회사 workspace · 사용자 범위가 아닌 설치
preflightMachine() {
    local holder branch current id scope project

    if holder=$(autoUpdateHolder); then
        addBlock "자동 갱신이 지금 돌고 있다 (pid ${holder}) — 끝난 뒤 다시 실행"
    fi

    isLoggedIn || addCaution "Claude 로그인이 안 돼 있다 (claude auth status) — 적용은 되지만 새 세션을 열려면 로그인"

    if isWorkspacePresent; then
        branch=$(defaultBranchOf "${WORKSPACE_DIR}")
        current=$(currentBranchOf "${WORKSPACE_DIR}")

        if [[ -z "${branch}" || "${current}" != "${branch}" ]]; then
            addCaution "회사 workspace 가 기본 브랜치 (${branch:-모름}) 가 아닌 '${current:-detached}' 다 — 7단계에서 받지 못한다"
        elif [[ -n "$(git -C "${WORKSPACE_DIR}" --no-optional-locks status --porcelain --untracked-files=no)" ]]; then
            addCaution "회사 workspace 에 미커밋 변경이 있다 — 7단계에서 받지 못할 수 있다"
        fi
    fi

    for id in "${KEEP_PLUGINS[@]}" ${REMOVE_PLUGINS[@]+"${REMOVE_PLUGINS[@]}"}; do
        while IFS=$'\t' read -r scope project; do
            [[ -n "${scope}" ]] || continue
            addCaution "${id} 가 ${scope} 범위로 깔려 있다${project:+ (${project})} — 이 스크립트는 사용자 범위만 다루므로 두었다. 그 프로젝트에서 직접"
        done < <(otherScopeInstalls "${id}")
    done
}

# 지금 상태를 한 줄로 — 옛 하네스 장비 / 새 장비 / 이미 적용됨 / 반쯤 적용됨
describeState() {
    local id name ref branch kind
    local keep=0 plugins=0 marketplaces=0 servers=0

    for id in "${KEEP_PLUGINS[@]}"; do
        if isPluginInstalled "${id}"; then
            keep=$((keep + 1))
        fi
    done

    for id in ${REMOVE_PLUGINS[@]+"${REMOVE_PLUGINS[@]}"}; do
        if isPluginInstalled "${id}"; then
            plugins=$((plugins + 1))
        fi
    done

    for name in ${REMOVE_MARKETPLACES[@]+"${REMOVE_MARKETPLACES[@]}"}; do
        if isMarketplaceKnown "${name}"; then
            marketplaces=$((marketplaces + 1))
        fi
    done

    for name in ${REMOVE_MCP[@]+"${REMOVE_MCP[@]}"}; do
        if isMcpPresent "${name}"; then
            servers=$((servers + 1))
        fi
    done

    ref=$(marketplaceRef)
    branch=$(currentBranchOf "${DOTFILES_DIR}")

    if (( plugins + marketplaces + servers > 0 )); then
        kind="옛 하네스 장비"
    elif (( keep == ${#KEEP_PLUGINS[@]} )) && [[ "${ref}" == "${REF}" && "${branch}" == "${TARGET}" ]]; then
        kind="이미 적용됨 (할 일이 없으면 점검만 돈다)"
    elif (( keep == 0 )) && [[ "${ref}" == "-" ]]; then
        kind="새 장비"
    else
        kind="반쯤 적용됨 (남은 것만 한다)"
    fi

    [[ "${ref}" != "-" ]] || ref="등록 없음"
    printf 'dotfiles %s · %s ref %s · 남길 플러그인 %d/%d · 걷어낼 플러그인 %d · 마켓플레이스 %d · MCP %d → %s\n' \
        "${branch:-detached}" "${MARKETPLACE}" "${ref:-없음}" "${keep}" "${#KEEP_PLUGINS[@]}" "${plugins}" "${marketplaces}" "${servers}" "${kind}"
}

preflightInfo() {
    local sessions count=0

    addInfo "장비 ${HOST} · $(uname -m) · macOS $(sw_vers -productVersion 2>/dev/null || echo '?') · Claude Code $(claude --version </dev/null 2>/dev/null || echo '?') · Homebrew $(brew --prefix 2>/dev/null || echo 없음) · tmux $(command -v tmux >/dev/null 2>&1 && echo 있음 || echo 없음)"

    if isWorkspacePresent; then
        addInfo "회사 workspace 있음 (${WORKSPACE_DIR})"
    else
        addInfo "회사 workspace 없음 — 7단계 건너뜀"
    fi

    addInfo "$(describeState)"
    sessions=$(listRunningSessions)
    [[ -z "${sessions}" ]] || count=$(grep -c . <<<"${sessions}")
    addInfo "떠 있는 Claude 세션 ${count}개"
}

# dotfiles 의 지금 커밋에 원격 · 태그 어디에도 없는 커밋이 있으면 막는다 — 3단계가 다른 브랜치로 바꾸면 그 커밋이 걸리지 않고, 같은 브랜치면 ff-only 에서 멈춘다
blockLocalCommits() {
    local count

    count=$(git -C "${DOTFILES_DIR}" rev-list --count HEAD --not --remotes --tags 2>/dev/null || echo 0)
    (( count == 0 )) && return 0
    addBlock "dotfiles 의 지금 브랜치 ($(currentBranchOf "${DOTFILES_DIR}")) 에 원격에 없는 로컬 커밋이 ${count}개 있다 — push 하거나 정리한 뒤 다시 실행 (git -C ${DOTFILES_DIR} log --oneline HEAD --not --remotes)"
}

#--------------------------------------------------------------------------
# 1 사전 점검 — 이 장비에만 있는 것 (장비마다 업무가 달라 플러그인 · 손으로 넣은 설정 · 규칙 · 스킬이 다를 수 있다).
# 알리기만 한다. 사람이 항목마다 표준에 넣을지 · harness-keep (모든 종류) · machine.json (플러그인 · 마켓플레이스) 에 지킬 것으로 둘지 · 버릴지 정한다
#--------------------------------------------------------------------------

PRE_LOCAL=()
# 지울 것 — "종류<탭>이름" 한 줄씩. REMOVE_CHECKED 는 찾아 봤는가 (명령 · 저장소가 없어 못 봤으면 절을 내지 않는다)
PRE_REMOVE=()
REMOVE_CHECKED=""

addLocal() {
    PRE_LOCAL+=("$*")
}

# 인자: 경로 — 홈 아래면 ~ 로 줄여 보인다 (치환 글의 맨 ~ 는 다시 홈으로 펼쳐져 변수로 넣는다)
shortPath() {
    local tilde="~"

    printf '%s\n' "${1/#${HOME}/${tilde}}"
}

# 인자: 찾을 값, 목록... — 목록에 있는가
isListed() {
    local needle=$1
    local item
    shift

    for item in "$@"; do
        [[ "${item}" == "${needle}" ]] && return 0
    done

    return 1
}

# machine.json 에서 켠 플러그인 · 선언한 마켓플레이스를 지울 목록에서 뺀다. 지킨 플러그인의 마켓플레이스도 지킨다 (마켓플레이스를 지우면 그 플러그인도 빠진다)
loadMachineKeep() {
    local line kept=()

    [[ -f "${MACHINE_SETTINGS}" ]] || return 0
    command -v jq >/dev/null 2>&1 || return 0

    if ! jq -e 'type == "object"' "${MACHINE_SETTINGS}" >/dev/null 2>&1; then
        addCaution "${MACHINE_SETTINGS} 를 JSON 으로 읽지 못했다 — 지킬 목록 없이 간다 (cc · cct 도 이 파일을 --settings 로 싣는다)"
        return 0
    fi

    while IFS= read -r line; do
        [[ -n "${line}" ]] && MACHINE_KEEP_PLUGINS+=("${line}")
    done < <(jq -r '.enabledPlugins // {} | to_entries[] | select(.value == true) | .key' "${MACHINE_SETTINGS}")

    while IFS= read -r line; do
        [[ -n "${line}" ]] && MACHINE_KEEP_MARKETPLACES+=("${line}")
    done < <(jq -r '((.extraKnownMarketplaces // {} | keys[]), (.enabledPlugins // {} | to_entries[] | select(.value == true) | .key | split("@") | last))' "${MACHINE_SETTINGS}" | awk '!seen[$0]++')

    for line in ${REMOVE_PLUGINS[@]+"${REMOVE_PLUGINS[@]}"}; do
        isListed "${line}" ${MACHINE_KEEP_PLUGINS[@]+"${MACHINE_KEEP_PLUGINS[@]}"} || kept+=("${line}")
    done

    REMOVE_PLUGINS=(${kept[@]+"${kept[@]}"})
    kept=()

    for line in ${REMOVE_MARKETPLACES[@]+"${REMOVE_MARKETPLACES[@]}"}; do
        isListed "${line}" ${MACHINE_KEEP_MARKETPLACES[@]+"${MACHINE_KEEP_MARKETPLACES[@]}"} || kept+=("${line}")
    done

    REMOVE_MARKETPLACES=(${kept[@]+"${kept[@]}"})

    for line in ${MACHINE_KEEP_PLUGINS[@]+"${MACHINE_KEEP_PLUGINS[@]}"}; do
        isPluginInstalled "${line}" && MACHINE_KEEP_INSTALLED+=("${line}")
    done

    return 0
}

# 인자: 이름 — harness-keep 에 적었는가 (경로는 ~ 를 펼쳐 맞춘다)
isKept() {
    isListed "$1" ${HARNESS_KEEP_NAMES[@]+"${HARNESS_KEEP_NAMES[@]}"}
}

# 인자: 마켓플레이스 — harness-keep 에 적었거나 지킨 플러그인의 마켓플레이스인가
isKeptMarketplace() {
    isKept "$1" || isListed "$1" ${HARNESS_KEEP_MARKETPLACES[@]+"${HARNESS_KEEP_MARKETPLACES[@]}"}
}

# 인자: 스킬 폴더 — harness-keep 에 그 이름이나 경로를 적었는가
isKeptSkill() {
    isKept "$(basename "$1")" || isKept "$1"
}

# harness-keep 의 이름을 읽는다 — # 뒤 · 앞뒤 공백 · 빈 줄을 빼고, 앞의 ~ 를 홈으로 펼치고 끝의 / 를 뗀다
readHarnessKeep() {
    local line
    local tilde="~"

    while IFS= read -r line; do
        [[ -n "${line}" ]] || continue

        if [[ "${line}" == "${tilde}" || "${line}" == "${tilde}/"* ]]; then
            line="${HOME}${line#"${tilde}"}"
        fi

        if [[ "${line}" == */ && "${line}" != / ]]; then
            line=${line%/}
        fi

        HARNESS_KEEP_NAMES+=("${line}")
        [[ "${line}" != *@* ]] || HARNESS_KEEP_MARKETPLACES+=("${line##*@}")
    done < <(sed -e 's/#.*//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' "${HARNESS_KEEP}")
}

# harness-keep 에 적은 이름을 모든 지울 목록에서 뺀다 (machine.json 과 같은 결 — 지킨 플러그인의 마켓플레이스도 지킨다).
# 회사 workspace 와 이름이 같아 지우는 스킬은 목록이 아니라 지울 때 본다 (removeMovedSkills)
loadHarnessKeep() {
    local line kept=()

    [[ -f "${HARNESS_KEEP}" ]] || return 0
    readHarnessKeep

    for line in ${REMOVE_PLUGINS[@]+"${REMOVE_PLUGINS[@]}"}; do
        isKept "${line}" || kept+=("${line}")
    done

    REMOVE_PLUGINS=(${kept[@]+"${kept[@]}"})
    kept=()

    for line in ${REMOVE_MARKETPLACES[@]+"${REMOVE_MARKETPLACES[@]}"}; do
        isKeptMarketplace "${line}" || kept+=("${line}")
    done

    REMOVE_MARKETPLACES=(${kept[@]+"${kept[@]}"})
    kept=()

    for line in ${REMOVE_MCP[@]+"${REMOVE_MCP[@]}"}; do
        isKept "${line}" || kept+=("${line}")
    done

    REMOVE_MCP=(${kept[@]+"${kept[@]}"})
    kept=()

    for line in ${REMOVE_PATHS[@]+"${REMOVE_PATHS[@]}"}; do
        if isKept "${line}"; then
            HARNESS_KEPT_PATHS+=("${line}")
        else
            kept+=("${line}")
        fi
    done

    REMOVE_PATHS=(${kept[@]+"${kept[@]}"})
    kept=()

    for line in ${REMOVE_LINKS[@]+"${REMOVE_LINKS[@]}"}; do
        if isKept "${line%%|*}"; then
            HARNESS_KEPT_PATHS+=("${line%%|*}")
        else
            kept+=("${line}")
        fi
    done

    REMOVE_LINKS=(${kept[@]+"${kept[@]}"})

    for line in ${HARNESS_KEEP_NAMES[@]+"${HARNESS_KEEP_NAMES[@]}"}; do
        [[ "${line}" == *@* ]] || continue
        isListed "${line}" ${MACHINE_KEEP_INSTALLED[@]+"${MACHINE_KEEP_INSTALLED[@]}"} && continue
        isPluginInstalled "${line}" && MACHINE_KEEP_INSTALLED+=("${line}")
    done

    return 0
}

# 인자: 맞출 트리 안의 경로 — 그 파일 내용
targetTreeFile() {
    git -C "${DOTFILES_DIR}" show "origin/${TARGET}:$1" 2>/dev/null
}

userInstalledPlugins() {
    [[ -f "${INSTALLED}" ]] || return 0
    jq -r '.plugins // {} | to_entries[] | select(any(.value[]?; (.scope // "user") == "user")) | .key' "${INSTALLED}"
}

# 인자: 스킬 이름 — 회사 workspace 의 같은 이름 스킬 SKILL.md (지금 파일, 없으면 원격 기본 브랜치)
workspaceSkill() {
    local branch

    if [[ -f "${WORKSPACE_DIR}/.claude/skills/$1/SKILL.md" ]]; then
        cat "${WORKSPACE_DIR}/.claude/skills/$1/SKILL.md"
        return 0
    fi

    branch=$(defaultBranchOf "${WORKSPACE_DIR}")
    [[ -n "${branch}" ]] || return 1
    git -C "${WORKSPACE_DIR}" show "origin/${branch}:.claude/skills/$1/SKILL.md" 2>/dev/null
}

# 목록 밖 플러그인 · machine.json 이 지킨 것 · 마켓플레이스를 지우거나 개인 마켓플레이스를 다시 등록하며 딸려 빠지는 것
findLocalPlugins() {
    local id marketplace standard have reRegister=""

    standard=$(targetTreeFile claude/settings.json | jq -r '.enabledPlugins // {} | keys[]' 2>/dev/null || true)
    have=$(marketplaceRef)
    [[ "${have}" == "-" || "${have}" == "${REF}" ]] || reRegister=1

    while IFS= read -r id; do
        [[ -n "${id}" ]] || continue
        marketplace=${id##*@}

        if isListed "${id}" ${MACHINE_KEEP_PLUGINS[@]+"${MACHINE_KEEP_PLUGINS[@]}"}; then
            addLocal "[그대로 둠] 플러그인 ${id} — machine.json 이 켜서 지킴${reRegister:+ (개인 마켓플레이스를 다시 등록해 빠지면 다시 깐다)}"
            continue
        fi

        if isKept "${id}"; then
            addLocal "[그대로 둠] 플러그인 ${id} — harness-keep 이 지킴${reRegister:+ (개인 마켓플레이스를 다시 등록해 빠지면 다시 깐다)}"
            continue
        fi

        isListed "${id}" "${KEEP_PLUGINS[@]}" ${REMOVE_PLUGINS[@]+"${REMOVE_PLUGINS[@]}"} && continue

        if isListed "${marketplace}" ${REMOVE_MARKETPLACES[@]+"${REMOVE_MARKETPLACES[@]}"}; then
            addLocal "[딸려 지워짐] 플러그인 ${id} — 마켓플레이스 ${marketplace} 를 지우며 데이터와 함께 빠진다"
        elif [[ "${marketplace}" == "${MARKETPLACE}" && -n "${reRegister}" ]]; then
            addLocal "[딸려 지워짐] 플러그인 ${id} — 개인 마켓플레이스를 다시 등록하며 빠진다 (데이터 포함)"
        elif ! grep -qxF "${id}" <<<"${standard}"; then
            addLocal "[그대로 둠] 플러그인 ${id} (표준 목록 밖)"
        fi
    done < <(userInstalledPlugins)
}

# 목록 밖 마켓플레이스 · MCP — 맞출 settings 가 선언했거나 켠 플러그인이 쓰는 마켓플레이스는 표준이다.
# claude-plugins-official 은 Claude Code 가 스스로 등록하므로 machine.json 이 지킬 때만 알린다
findLocalMarketplacesAndMcp() {
    local name declared

    declared=$(targetTreeFile claude/settings.json | jq -r '(.extraKnownMarketplaces // {} | keys[]), (.enabledPlugins // {} | keys[] | split("@") | last)' 2>/dev/null || true)

    if [[ -f "${KNOWN}" ]]; then
        while IFS= read -r name; do
            [[ -n "${name}" && "${name}" != "${MARKETPLACE}" ]] || continue
            isListed "${name}" ${REMOVE_MARKETPLACES[@]+"${REMOVE_MARKETPLACES[@]}"} && continue
            grep -qxF "${name}" <<<"${declared}" && continue

            if isListed "${name}" ${MACHINE_KEEP_MARKETPLACES[@]+"${MACHINE_KEEP_MARKETPLACES[@]}"}; then
                addLocal "[그대로 둠] 마켓플레이스 ${name} — machine.json 이 지킴"
            elif isKeptMarketplace "${name}"; then
                addLocal "[그대로 둠] 마켓플레이스 ${name} — harness-keep 이 지킴"
            elif [[ "${name}" != claude-plugins-official ]]; then
                addLocal "[그대로 둠] 마켓플레이스 ${name} (표준 목록 밖)"
            fi
        done < <(jq -r 'keys[]' "${KNOWN}")
    fi

    [[ -f "${CLAUDE_JSON}" ]] || return 0

    while IFS= read -r name; do
        [[ -n "${name}" ]] || continue

        if isKept "${name}"; then
            addLocal "[그대로 둠] 사용자 범위 MCP ${name} — harness-keep 이 지킴"
        elif ! isListed "${name}" ${REMOVE_MCP[@]+"${REMOVE_MCP[@]}"}; then
            addLocal "[그대로 둠] 사용자 범위 MCP ${name}"
        fi
    done < <(jq -r '.mcpServers // {} | keys[]' "${CLAUDE_JSON}")
}

# rules/ 의 workstyle 밖 파일 · 사용자 스킬 · 에이전트 · 명령 · settings.local.json
findLocalClaudeFiles() {
    local entry kind name

    for entry in "${CLAUDE_DIR}"/rules/*; do
        [[ -e "${entry}" || -L "${entry}" ]] || continue
        [[ "$(basename "${entry}")" != workstyle ]] || continue
        addLocal "[그대로 둠] 규칙 $(shortPath "${entry}")"
    done

    for kind in skills agents commands; do
        for entry in "${CLAUDE_DIR}/${kind}"/*; do
            [[ -e "${entry}" || -L "${entry}" ]] || continue
            isListed "${entry}" ${REMOVE_PATHS[@]+"${REMOVE_PATHS[@]}"} ${HARNESS_KEPT_PATHS[@]+"${HARNESS_KEPT_PATHS[@]}"} && continue
            name=$(basename "${entry}")

            if [[ "${kind}" == skills && -d "${entry}" && ! -L "${entry}" ]] && isWorkspacePresent && workspaceSkill "${name}" >/dev/null; then
                if isKeptSkill "${entry}"; then
                    addLocal "[그대로 둠] 사용자 스킬 ${name} — harness-keep 이 지킴 (회사 workspace 에 같은 이름 스킬이 있어도 두었다)"
                    continue
                fi

                cmp -s <(workspaceSkill "${name}") "${entry}/SKILL.md" \
                    || addLocal "[딸려 지워짐] 사용자 스킬 ${name} — 회사 workspace 의 같은 이름 스킬과 SKILL.md 가 달라도 지운다 (백업에만 남음)"
                continue
            fi

            addLocal "[그대로 둠] 사용자 ${kind} ${name}"
        done
    done

    [[ ! -e "${CLAUDE_DIR}/settings.local.json" ]] || addLocal "[그대로 둠] $(shortPath "${CLAUDE_DIR}")/settings.local.json (Claude Code 가 사용자 수준에서는 읽지 않는다)"
}

# 옛 규칙 사본 폴더 안에서 사본을 만든 뒤 고친 파일
findEditedOldRules() {
    local folder="${CLAUDE_DIR}/workstyle"
    local edited

    [[ ! -L "${folder}" && -f "${folder}/.synced-copy" ]] || return 0
    edited=$(find "${folder}" -type f -newer "${folder}/.synced-copy" ! -name .synced-copy 2>/dev/null | sed "s|^${folder}/||" | head -5 | tr '\n' ' ')
    [[ -z "${edited}" ]] || addLocal "[딸려 지워짐] 옛 규칙 사본 $(shortPath "${folder}") — 사본 뒤에 고친 파일: ${edited}(백업에만 남음)"
}

# 지울 경로 · 링크 가운데 harness-keep 이 지켜 이 장비에 남는 것
findKeptPaths() {
    local path

    for path in ${HARNESS_KEPT_PATHS[@]+"${HARNESS_KEPT_PATHS[@]}"}; do
        [[ -e "${path}" || -L "${path}" ]] || continue
        addLocal "[그대로 둠] 경로 $(shortPath "${path}") — harness-keep 이 지킴"
    done
}

# 인자: Makefile 변수 이름 — 맞출 트리의 Makefile 에서 그 목록 (src:dst 한 줄씩)
syncLinkList() {
    targetTreeFile Makefile | awk -v name="$1" '
        $1 == name && $2 == ":=" { on = 1; next }
        on { for (i = 1; i <= NF; i++) if ($i != "\\") print $i; if ($NF != "\\") exit }'
}

# 인자: 종류 (single · dir), src:dst — make sync 가 그 자리에서 할 일 중 알릴 것. 실파일 · 실폴더는 백업 대상에 넣는다
checkSyncTarget() {
    local kind=$1
    local entry=$2
    local source="${DOTFILES_DIR}/${entry%%:*}"
    local target="${HOME}/${entry##*:}"
    local shown
    local link

    shown=$(shortPath "${target}")

    if [[ -L "${target}" ]]; then
        link=$(readlink "${target}")
        [[ "${link}" != "${source}" ]] || return 0

        if [[ "${kind}" == single ]]; then
            addLocal "[make sync] ${shown}: 다른 곳으로 가는 링크 (→ ${link}) — make sync 가 그대로 둬 표준 파일이 걸리지 않는다"
        else
            addLocal "[make sync] ${shown}: 다른 곳으로 가는 링크 (→ ${link}) — make sync 가 지우고 표준 폴더로 다시 건다"
        fi

        return 0
    fi

    [[ -e "${target}" ]] || return 0
    SYNC_REAL_PATHS+=("${target}")

    if [[ "${kind}" == single ]]; then
        addLocal "[make sync] ${shown}: 실파일 — 링크로 바뀐다 (백업에 담음)"
    else
        addLocal "[make sync] ${shown}: 실폴더 — 지우고 링크로 바뀐다 (백업에 담음)"
    fi
}

# 인자: 트리 (origin/<브랜치> · HEAD), 틀 경로 — 그 트리의 launchd-agents.sh 가 만들 plist 내용 (render 와 같게)
renderPlist() {
    local mark

    mark=$(git -C "${DOTFILES_DIR}" show "$1:scripts/launchd-agents.sh" 2>/dev/null | sed -n 's/^readonly GENERATED_MARK="\(.*\)"$/\1/p')
    git -C "${DOTFILES_DIR}" show "$1:$2" 2>/dev/null | awk -v mark="${mark}" -v home="${HOME}" 'NR == 1 { print; print mark; next } { gsub(/@HOME@/, home); print }'
}

# 손으로 고친 실파일 plist — 새 틀로 만들 것과도, 지금 트리의 틀로 만들 것과도 다르다 (지금 틀 그대로면 틀이 바뀐 것뿐이라 알리지 않는다). make sync 가 덮어쓴다
checkSyncPlists() {
    local name label plist

    while IFS= read -r name; do
        [[ "${name}" == *.plist ]] || continue
        label=$(basename "${name}" .plist)
        plist="${HOME}/Library/LaunchAgents/${label}.plist"
        [[ -f "${plist}" && ! -L "${plist}" ]] || continue
        cmp -s "${plist}" <(renderPlist "origin/${TARGET}" "${name}") && continue
        cmp -s "${plist}" <(renderPlist HEAD "${name}") && continue

        SYNC_REAL_PATHS+=("${plist}")
        addLocal "[make sync] ~/Library/LaunchAgents/${label}.plist: dotfiles 의 틀로 만든 것과 다르다 (손으로 고침) — 덮어쓴다 (백업에 담음)"
    done < <(git -C "${DOTFILES_DIR}" ls-tree --name-only "origin/${TARGET}" launchd/ 2>/dev/null)
}

findSyncChanges() {
    local entry

    while IFS= read -r entry; do
        [[ "${entry}" == *:* ]] && checkSyncTarget single "${entry}"
    done < <(syncLinkList LINKS_SINGLE)

    while IFS= read -r entry; do
        [[ "${entry}" == *:* ]] && checkSyncTarget dir "${entry}"
    done < <(syncLinkList LINKS_DIR)

    checkSyncPlists
}

# 맞출 settings — checkout 이 만들 내용 (비공개 필터의 smudge 를 거친다), 못 하면 커밋된 내용
targetSettingsForDiff() {
    git -C "${DOTFILES_DIR}" cat-file --filters "origin/${TARGET}:claude/settings.json" 2>/dev/null \
        || targetTreeFile claude/settings.json \
        || echo '{}'
}

# 지금 ~/.claude/settings.json 과 맞출 settings 의 키 차이 — 값은 비밀일 수 있어 키 이름과 추가 · 삭제 · 변경만
findSettingsChanges() {
    local current="{}"
    local line

    if [[ -L "${SETTINGS}" && ! "${SETTINGS}" -ef "${DOTFILES_SETTINGS}" ]]; then
        addCaution "${SETTINGS} 가 dotfiles 가 아닌 곳으로 가는 링크다 (→ $(readlink "${SETTINGS}")) — make sync 가 그대로 둬 새 settings 가 걸리지 않는다"
    elif [[ -f "${SETTINGS}" && ! -L "${SETTINGS}" ]]; then
        addLocal "[settings] $(shortPath "${SETTINGS}"): 실파일 — make sync 가 dotfiles 링크로 바꾼다 (백업에 담음)"
    fi

    [[ ! -f "${SETTINGS}" ]] || current=$(cat "${SETTINGS}")

    while IFS= read -r line; do
        [[ -n "${line}" ]] && addLocal "[settings] ${line}"
    done < <(jq -rn --argjson cur "$(jq -c . <<<"${current}" 2>/dev/null || echo '{}')" --argjson tgt "$(targetSettingsForDiff | jq -c . 2>/dev/null || echo '{}')" '
        def names($items): if ($items | length) > 8 then ($items[:8] | join(", ")) + " 외 \($items | length - 8)개" else ($items | join(", ")) end;
        ["enabledPlugins", "env", "hooks", "permissions", "statusLine"][] as $key
        | $cur[$key] as $have | $tgt[$key] as $want
        | select($have != $want)
        | if ($have | type) == "object" and ($want | type) == "object" then
            [
                ((($want | keys) - ($have | keys)) | select(length > 0) | "추가 " + names(.)),
                ((($have | keys) - ($want | keys)) | select(length > 0) | "삭제 " + names(.)),
                ([($have | keys)[] as $name | select(($want | has($name)) and $have[$name] != $want[$name]) | $name] | select(length > 0) | "변경 " + names(.))
            ] | "\($key) (지금 → 맞출 것): " + join(" · ")
          elif $have == null then "\($key): 맞출 settings 에만 있음"
          elif $want == null then "\($key): 지금 settings 에만 있음"
          else "\($key): 값이 다름"
          end')
}

# 회사 workspace 가 원격 (마지막으로 받은 것) 과 갈라졌는가 — dotfiles 의 로컬 커밋은 blockLocalCommits 가 막는다
findGitChanges() {
    local branch ahead behind others

    others=$(git -C "${DOTFILES_DIR}" rev-list --count --branches --not --remotes --tags HEAD 2>/dev/null || echo 0)
    (( others == 0 )) || addLocal "[git] dotfiles: 다른 로컬 브랜치에 원격에 없는 커밋 ${others}개 — apply 는 건드리지 않는다"

    isWorkspacePresent || return 0
    branch=$(defaultBranchOf "${WORKSPACE_DIR}")
    [[ -n "${branch}" ]] || return 0
    ahead=$(git -C "${WORKSPACE_DIR}" rev-list --count "origin/${branch}..HEAD" 2>/dev/null || echo 0)
    behind=$(git -C "${WORKSPACE_DIR}" rev-list --count "HEAD..origin/${branch}" 2>/dev/null || echo 0)
    (( ahead > 0 )) || return 0

    if (( behind > 0 )); then
        addCaution "회사 workspace 가 원격 ${branch} 와 갈라졌다 (로컬 커밋 ${ahead}개 · 받을 커밋 ${behind}개) — 7단계 pull 이 받지 못한다"
        return 0
    fi

    addLocal "[git] 회사 workspace: 원격 ${branch} 에 없는 로컬 커밋 ${ahead}개 — push 할지 정한다"
}

preflightLocal() {
    findLocalPlugins
    findLocalMarketplacesAndMcp
    findLocalClaudeFiles
    findEditedOldRules
    findKeptPaths
    findSyncChanges
    findSettingsChanges
    findGitChanges
}

printPreflight() {
    local line

    report ""
    report "== 1/9 사전 점검"

    for line in ${PRE_INFOS[@]+"${PRE_INFOS[@]}"}; do
        report "  ${line}"
    done

    if (( ${#PRE_BLOCKS[@]} > 0 )); then
        report "  막음 ${#PRE_BLOCKS[@]}건 — 아무것도 바꾸지 않고 멈춘다:"

        for line in "${PRE_BLOCKS[@]}"; do
            report "    x ${line}"
        done
    fi

    if (( ${#PRE_CAUTIONS[@]} > 0 )); then
        report "  경고 ${#PRE_CAUTIONS[@]}건 — 계속할 수 있음:"

        for line in "${PRE_CAUTIONS[@]}"; do
            report "    ! ${line}"
        done
    fi

    (( ${#PRE_BLOCKS[@]} + ${#PRE_CAUTIONS[@]} > 0 )) || report "  막는 것 · 경고 없음"

    if (( ${#PRE_LOCAL[@]} == 0 )); then
        report "  이 장비에만 있는 것 없음"
        return 0
    fi

    report "  이 장비에만 있는 것 ${#PRE_LOCAL[@]}건 — 항목마다 표준에 넣을지 · $(shortPath "${HARNESS_KEEP}") (모든 종류) · $(shortPath "${MACHINE_SETTINGS}") (플러그인 · 마켓플레이스) 에 지킬 것으로 둘지 · 버릴지 정한다:"

    for line in "${PRE_LOCAL[@]}"; do
        report "    ${line}"
    done
}

# 인자: 종류, 이름
addRemovable() {
    PRE_REMOVE+=("$1"$'\t'"$2")
}

# 지울 것 — 지울 목록 가운데 이 장비에 지금 있는 것 (harness-keep · machine.json 이 지킨 것은 이미 목록에서 빠졌다).
# 이름은 harness-keep 에 그대로 적을 수 있는 꼴 (경로는 ~/…). 회사 workspace 와 이름이 같은 스킬은 7단계가 지운다
findRemovable() {
    local id name path entry

    REMOVE_CHECKED=1

    for id in ${REMOVE_PLUGINS[@]+"${REMOVE_PLUGINS[@]}"}; do
        isPluginInstalled "${id}" || continue
        addRemovable 플러그인 "${id}"
    done

    for name in ${REMOVE_MARKETPLACES[@]+"${REMOVE_MARKETPLACES[@]}"}; do
        isMarketplaceKnown "${name}" || continue
        addRemovable 마켓플레이스 "${name}"
    done

    for name in ${REMOVE_MCP[@]+"${REMOVE_MCP[@]}"}; do
        isMcpPresent "${name}" || continue
        addRemovable MCP "${name}"
    done

    if isWorkspacePresent; then
        for path in "${CLAUDE_DIR}"/skills/*; do
            [[ -d "${path}" && ! -L "${path}" ]] || continue
            isListed "${path}" ${REMOVE_PATHS[@]+"${REMOVE_PATHS[@]}"} && continue
            isKeptSkill "${path}" && continue
            name=$(basename "${path}")
            workspaceSkill "${name}" >/dev/null || continue
            addRemovable 스킬 "${name}"
        done
    fi

    for path in ${REMOVE_PATHS[@]+"${REMOVE_PATHS[@]}"}; do
        [[ -e "${path}" || -L "${path}" ]] || continue
        addRemovable 경로 "$(shortPath "${path}")"
    done

    for entry in ${REMOVE_LINKS[@]+"${REMOVE_LINKS[@]}"}; do
        isExpectedLink "${entry}" || continue
        addRemovable 경로 "$(shortPath "${entry%%|*}")"
    done
}

# 지울 것 — 사전 점검 뒤에 따로 낸다. go 의 결과 요약은 이 절을 맨 앞에 담는다
printRemovable() {
    local kind line shown

    [[ -n "${REMOVE_CHECKED}" ]] || return 0
    report ""
    report "== 지울 것 — 이 장비에 실제로 있는 것 (harness-keep · machine.json 이 지킨 것은 뺌)"

    if (( ${#PRE_REMOVE[@]} == 0 )); then
        report "  없음"
        return 0
    fi

    for kind in 플러그인 마켓플레이스 MCP 스킬 경로; do
        shown=""

        for line in "${PRE_REMOVE[@]}"; do
            [[ "${line%%$'\t'*}" == "${kind}" ]] || continue
            [[ -n "${shown}" ]] || report "  ${kind}"
            shown=1
            report "    ${line#*$'\t'}"
        done
    done

    report "  남기려면 $(shortPath "${HARNESS_KEEP}") 에 이름을 한 줄씩 적는다"
}

# 경고가 있고 표준입력이 터미널이며 --yes 가 없을 때만 한 번 묻는다. 터미널이 아니면 묻지 않고 진행하고 경고는 끝에 다시 낸다
confirmCautions() {
    local answer=""

    (( ${#PRE_CAUTIONS[@]} > 0 )) || return 0
    [[ -z "${DRY_RUN}" && -z "${ASSUME_YES}" && -t 0 ]] || return 0

    read -r -p "경고 ${#PRE_CAUTIONS[@]}건을 두고 계속할까요? [y/N] " answer || true

    case "${answer}" in
        y | Y | yes | YES) return 0 ;;
    esac

    say "멈춤 — 아무것도 바꾸지 않았다"
    exit 1
}

preflightApply() {
    local line

    preflightEnvironment

    # git · jq · 저장소가 있어야 보는 것
    if [[ -z "$(missingTools)" ]] && isDotfilesRepo; then
        loadMachineKeep
        loadHarnessKeep
        preflightRemotes
        preflightMachine
        preflightInfo
        [[ -z "${TARGET}" ]] || preflightLocal
        findRemovable
    fi

    printPreflight
    printRemovable
    (( ${#PRE_BLOCKS[@]} == 0 )) || die "사전 점검에서 ${#PRE_BLOCKS[@]}건이 막아 멈춥니다 — 아무것도 바꾸지 않았습니다"

    for line in ${PRE_CAUTIONS[@]+"${PRE_CAUTIONS[@]}"}; do
        WARNINGS+=("사전 점검: ${line}")
    done

    confirmCautions
}

#--------------------------------------------------------------------------
# 2 백업
#--------------------------------------------------------------------------

# 이 장비의 archive — 새것부터 (만든 시각 순). 백업은 실행마다 새로 만든다
archivesNewestFirst() {
    local archives

    shopt -s nullglob
    archives=("${BACKUP_DIR}"/harness-*-"${HOST}".tar.gz)
    shopt -u nullglob

    (( ${#archives[@]} > 0 )) || return 0
    # shellcheck disable=SC2012 # 이름은 이 스크립트가 만든 꼴 (빈칸 · 줄바꿈 없음)
    ls -1t "${archives[@]}"
}

# 옛 하네스로 되돌릴 archive — 가장 먼저 만든 것 (첫 apply 가 걷어내기 전 상태)
firstArchive() {
    archivesNewestFirst | tail -1
}

writeManifest() {
    local staging=$1
    shift

    {
        say "# 하네스 reset 백업 — ${HOST} · $(date '+%Y-%m-%d %H:%M:%S')"
        say ""
        say "harness-reset.sh apply 가 걷어내기 전에 만든 것 (실행마다 새로). 옛 하네스로 되돌리기: bash ~/.dotfiles/scripts/harness-reset.sh rollback <이 장비의 가장 오래된 archive>"
        # shellcheck disable=SC2088 # 안내 글 속 경로
        say "~/.claude.json · plugins/*.json · LaunchAgents 는 기록용 (rollback 은 MCP 만 골라 되살린다)."
        say "config-claude/ 는 ~/.config/claude 링크가 가리키던 내용이다."
        say "sync-real.txt 는 make sync 가 링크로 바꾸거나 덮어쓸 실파일 · 실폴더 · plist 다 — rollback 이 make sync 뒤 되살린다."
        say ""
        # shellcheck disable=SC2088 # 안내 글 속 경로
        say "~/.claude/settings.json 이 담겼으면 dotfiles 링크가 아니던 실파일이다 — 기록용 (rollback 은 되살리지 않는다)."
        say ""
        say "## 담은 경로"
        (( $# == 0 )) || printf -- '- /%s\n' "$@"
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
    local path final staging
    local members=()

    for path in "${BACKUP_PATHS[@]}"; do
        [[ -e "${path}" || -L "${path}" ]] && members+=("${path#/}")
    done

    # dotfiles 링크가 아닌 실파일 settings.json (Claude Code 를 먼저 쓴 장비) — 5단계 make sync 가 링크로 바꾸므로 기록으로 담는다
    if [[ -f "${SETTINGS}" && ! -L "${SETTINGS}" ]]; then
        members+=("${SETTINGS#/}")
    fi

    # make sync 가 링크로 바꾸거나 덮어쓸 실파일 · 실폴더 · plist (사전 점검이 찾음)
    for path in ${SYNC_REAL_PATHS[@]+"${SYNC_REAL_PATHS[@]}"}; do
        isListed "${path#/}" ${members[@]+"${members[@]}"} || members+=("${path#/}")
    done

    final="${BACKUP_DIR}/harness-$(date +%Y-%m-%d-%H%M%S)-${HOST}.tar.gz"

    # 빈 배열 전개는 ${members[@]+...} 꼴로 — /bin/bash 3.2 는 set -u 에서 빈 "${members[@]}" 를 unbound 로 본다
    if [[ -n "${DRY_RUN}" ]]; then
        say "  [dry] 백업 만들기 (실행마다 새로): ${final}"
        (( ${#members[@]} == 0 )) || printf '    /%s\n' "${members[@]}"
        say "    + ${PRIVATE_CONFIG_DIR} 의 내용 · MANIFEST.md · heads.txt · launchctl-list.txt · sync-real.txt"
        return 0
    fi

    mkdir -p "${BACKUP_DIR}"
    staging=$(makeTempDir)
    writeManifest "${staging}" ${members[@]+"${members[@]}"}
    copyPrivateConfig "${staging}"
    printf '%s\n' ${SYNC_REAL_PATHS[@]+"${SYNC_REAL_PATHS[@]}"} >"${staging}/sync-real.txt"

    # 임시 이름으로 쓴 뒤 바꾼다 — 반쪽 archive 가 남지 않게
    if ! (umask 077 && tar -czf "${final}.partial" -C "${staging}" . -C / ${members[@]+"${members[@]}"}); then
        rm -rf "${staging}"
        rm -f "${final}.partial"
        die "백업을 만들지 못했습니다 — 백업 없이 걷어내지 않습니다"
    fi

    mv "${final}.partial" "${final}"
    rm -rf "${staging}"
    say "  백업: ${final} ($(du -h "${final}" | cut -f1))"
    say "  옛 하네스로 되돌릴 archive (가장 오래된 것): $(firstArchive)"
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

        if ! runClaude plugin marketplace update "${MARKETPLACE}"; then
            # apply 는 멈춘다 — 옛 사본 기준으로 "지금 판" 을 맞춘 뒤 옛 규칙 링크 · 옛 플러그인을 걷어내면 8단계에서 실패해 전역 규칙이 없는 장비가 된다.
            # rollback 은 옛 링크 · 예약 작업을 되살리는 make sync 까지 가야 하므로 경고로 넘긴다
            [[ "${COMMAND}" == rollback ]] || die "${MARKETPLACE} 갱신 실패 — 네트워크를 확인한 뒤 다시 실행하세요 (아직 걷어내기 전)"
            warn "${MARKETPLACE} 갱신 실패 — 지금 사본으로 이어감"
        fi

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

# 맞출 트리의 claude/settings.json 내용 — 실제 실행은 이미 그 트리로 바꾼 dotfiles 파일, dry-run 은 아직 안 바꿨으므로 git 의 그 트리
targetSettings() {
    if [[ -n "${DRY_RUN}" && -n "${SETTINGS_TREE}" ]]; then
        git -C "${DOTFILES_DIR}" show "${SETTINGS_TREE}:claude/settings.json" 2>/dev/null || echo '{}'
        return 0
    fi

    if [[ ! -f "${DOTFILES_SETTINGS}" ]]; then
        echo '{}'
        return 0
    fi

    cat "${DOTFILES_SETTINGS}"
}

isMarketplaceDeclared() {
    targetSettings | jq -e --arg name "$1" '.extraKnownMarketplaces // {} | has($name)' >/dev/null
}

# settings 의 extraKnownMarketplaces 중 이 장비에 등록되지 않은 것을 등록한다 (개인 마켓플레이스는 registerMarketplace 가 맡음).
# make sync 는 마켓플레이스를 등록하지 않아, 남길 플러그인의 마켓플레이스가 없는 장비는 설치에서 멈춘다.
# 선언은 ~/.claude/settings.json 이 아니라 dotfiles 의 것 (3단계 뒤 새 트리 · rollback 은 옛 트리) 에서 읽는다 — make sync 전인 새 장비는 ~ 쪽 파일이 없다.
# 등록하지 못한 것이 있으면 1 (나머지는 이어서 등록한다)
registerDeclaredMarketplaces() {
    local name source found="" failed=""

    while IFS=$'\t' read -r name source; do
        [[ -n "${name}" && -n "${source}" ]] || continue
        [[ "${name}" != "${MARKETPLACE}" ]] || continue
        isMarketplaceKnown "${name}" && continue
        found=1
        guardSettings
        runClaude plugin marketplace add "${source}" --scope user || failed="${failed:+${failed} }${name}"
    done < <(targetSettings | jq -r '.extraKnownMarketplaces // {} | to_entries[]
        | [.key, (if .value.source.source == "github" then .value.source.repo
                  elif .value.source.source == "directory" then .value.source.path
                  else .value.source.url end)
            + (if .value.source.ref then "#" + .value.source.ref else "" end)] | @tsv')

    restoreSettings
    [[ -n "${found}" ]] || say "  settings 에 적힌 다른 마켓플레이스는 모두 등록돼 있음"
    [[ -z "${failed}" ]] || { say "  등록하지 못한 마켓플레이스: ${failed}"; return 1; }
}

# 인자: 플러그인 id — 없으면 설치, 있는데 마켓플레이스의 지금 판이 아니면 update, 그래도 다르면 데이터를 두고 다시 깐다. 실패하면 1
ensurePlugin() {
    local id=$1

    if ! isPluginInstalled "${id}"; then
        runClaude plugin install "${id}" --scope user || return 1
        return 0
    fi

    if isPluginCurrent "${id}"; then
        say "  ${id}: 지금 판"
        return 0
    fi

    runClaude plugin update "${id}" --scope user || true

    if [[ -n "${DRY_RUN}" ]]; then
        say "  [dry] (update 뒤에도 판이 다르면) claude plugin uninstall ${id} --keep-data → install"
        return 0
    fi

    isPluginCurrent "${id}" && return 0
    runClaude plugin uninstall "${id}" --scope user --keep-data || return 1
    runClaude plugin install "${id}" --scope user || return 1
}

# 인자: 실패 때 (die · warn), 플러그인 id... — apply 는 멈추고, rollback 은 make sync 까지 가도록 경고로 넘긴다
ensurePlugins() {
    local onFail=$1
    local id

    shift
    guardSettings

    for id in "$@"; do
        ensurePlugin "${id}" && continue
        [[ "${onFail}" == warn ]] || die "${id} 를 설치하지 못했습니다"
        warn "${id} 를 설치하지 못했다 — 새 세션에서 /plugin 으로 직접"
    done

    restoreSettings
}

# 인자: 판 — 검토한 판 가운데 하나인가
isSafetyNetReviewed() {
    [[ -n "$1" && " ${SAFETY_NET_REVIEWED} " == *" $1 "* ]]
}

# 인자: 판 · 깔린 커밋 — SAFETY_NET_REVIEWED_COMMITS 에 그 판이 있으면 커밋이 검토한 커밋으로 시작하는가 (없으면 참)
isSafetyNetCommitReviewed() {
    local entry

    for entry in ${SAFETY_NET_REVIEWED_COMMITS}; do
        [[ "${entry%%=*}" == "$1" ]] || continue
        [[ "$2" == "${entry#*=}"* ]] && return 0
        return 1
    done

    return 0
}

# 이미 있는 정책 파일에 SAFETY_NET_POLICY_JSON 이 끄는 규칙 가운데 꺼져 있지 않은 것이 있으면 그 규칙을 짚어 직접 더하라고 알린다
warnMissingPolicyOverrides() {
    local rule missing=""

    for rule in $(jq -r '.destructive_command_protection.overrides | keys_unsorted[]' <<<"${SAFETY_NET_POLICY_JSON}"); do
        jq -e --arg rule "${rule}" '.destructive_command_protection.overrides[$rule] == "off"' "${SAFETY_NET_POLICY}" >/dev/null 2>&1 \
            || missing+="${missing:+, }\"${rule}\": \"off\""
    done

    [[ -z "${missing}" ]] || warn "${SAFETY_NET_POLICY} 에 브랜치 삭제 규칙 끄기가 없다 — destructive_command_protection.overrides 에 직접 더할 것: ${missing} (claude/Readme.md)"
}

# ~/.cc-safety-net/policy.json (비밀 파일 보호 끄기 · 원격 브랜치 삭제 · 로컬 브랜치 강제 삭제 규칙 끄기) 이 없을 때만, 깔린 cc-safety-net 이 검토한 판일 때만 만든다 (claude/Readme.md).
# 링크면 (끊긴 것 포함) 건드리지 않고 알린다 — dotfiles 변경에 따라 정책이 바뀌지 않게 실파일로 둔다. 판 · 커밋이 검토한 것과 다르면 형식이 바뀌었을 수 있어 만들지 않는다.
# 이미 있는 파일은 덮어쓰지 않고, 브랜치 삭제 규칙 끄기가 없으면 그 규칙을 짚어 직접 더하라고 알린다
ensureSafetyNetPolicy() {
    local dir version commit

    dir=$(dirname "${SAFETY_NET_POLICY}")

    if [[ -L "${SAFETY_NET_POLICY}" ]]; then
        warn "${SAFETY_NET_POLICY} 가 링크라 두었다 — 링크로 두지 않는다 (dotfiles 변경에 따라 정책이 바뀌지 않게). 실파일로 바꿀 것 (claude/Readme.md)"
        return 0
    fi

    if [[ -e "${SAFETY_NET_POLICY}" ]]; then
        say "  cc-safety-net 정책 파일이 이미 있음 — 그대로 둔다"
        warnMissingPolicyOverrides
        return 0
    fi

    version=$(installedField "${SAFETY_NET}" version)

    if [[ -n "${DRY_RUN}" ]] && ! isSafetyNetReviewed "${version}"; then
        say "  [dry] (설치 뒤 cc-safety-net 이 검토한 판 ${SAFETY_NET_REVIEWED} 가운데 하나면) 정책 파일 만들기: ${SAFETY_NET_POLICY} (폴더 700 · 파일 600)"
        return 0
    fi

    if ! isSafetyNetReviewed "${version}"; then
        warn "cc-safety-net 이 ${version:-설치 기록 없음} 이라 (검토한 판 ${SAFETY_NET_REVIEWED}) 정책 파일을 만들지 않았다 — 정책 파일 형식을 확인해 직접 ${SAFETY_NET_POLICY} (claude/Readme.md)"
        return 0
    fi

    commit=$(installedField "${SAFETY_NET}" gitCommitSha)

    if ! isSafetyNetCommitReviewed "${version}" "${commit}"; then
        warn "cc-safety-net ${version} 의 깔린 커밋 ${commit:0:8} 이 검토한 커밋 (${SAFETY_NET_REVIEWED_COMMITS}) 과 달라 정책 파일을 만들지 않았다 — 그 커밋을 같은 기준으로 본 뒤 직접 ${SAFETY_NET_POLICY} (claude/Readme.md)"
        return 0
    fi

    if [[ -n "${DRY_RUN}" ]]; then
        say "  [dry] 정책 파일 만들기: ${SAFETY_NET_POLICY} (폴더 700 · 파일 600)"
        return 0
    fi

    [[ -d "${dir}" ]] || mkdir -m 700 "${dir}"
    [[ -L "${dir}" ]] || chmod 700 "${dir}"
    (umask 077 && printf '%s\n' "${SAFETY_NET_POLICY_JSON}" >"${SAFETY_NET_POLICY}")
    chmod 600 "${SAFETY_NET_POLICY}"
    POLICY_CREATED=1
    say "  cc-safety-net 정책 파일을 만듦 (비밀 파일 보호 끔 · 원격 브랜치 삭제 · 로컬 브랜치 강제 삭제 규칙 끔): ${SAFETY_NET_POLICY}"
}

# marketplace remove 가 지운 남길 · 지킨 플러그인의 데이터를 백업에서 되살린다 (없거나 다시 깔며 빈 폴더가 된 것만).
# 앞 실행이 지운 뒤 멈췄으면 이번 archive 에는 데이터가 없으므로 새 archive 부터 데이터가 든 것을 찾는다
restorePluginData() {
    local id dir member archive

    for id in "${KEEP_PLUGINS[@]}" ${MACHINE_KEEP_INSTALLED[@]+"${MACHINE_KEEP_INSTALLED[@]}"}; do
        dir=$(pluginDataDir "${id}")
        [[ -z "$(ls -A "${dir}" 2>/dev/null)" ]] || continue
        member="${dir#/}"

        while IFS= read -r archive; do
            tar -tzf "${archive}" "${member}" >/dev/null 2>&1 || continue
            run tar -xzf "${archive}" -C / "${member}"
            break
        done < <(archivesNewestFirst)
    done
}

# machine.json 이 지킨 플러그인 중 이 실행 전에 깔려 있던 것 — 개인 마켓플레이스를 다시 등록하며 빠졌으면 다시 깐다 (실패는 경고)
restoreMachinePlugins() {
    (( ${#MACHINE_KEEP_INSTALLED[@]} > 0 )) || return 0
    ensurePlugins warn "${MACHINE_KEEP_INSTALLED[@]}"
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

    for id in ${REMOVE_PLUGINS[@]+"${REMOVE_PLUGINS[@]}"}; do
        isPluginInstalled "${id}" || continue
        found=1
        runClaude plugin uninstall "${id}" --scope user
    done

    for name in ${REMOVE_MARKETPLACES[@]+"${REMOVE_MARKETPLACES[@]}"}; do
        isMarketplaceKnown "${name}" || continue
        found=1
        runClaude plugin marketplace remove "${name}"
    done

    restoreSettings
    [[ -n "${found}" ]] || say "  걷어낼 플러그인 · 마켓플레이스 없음"
}

removeMcpServers() {
    local name found=""

    for name in ${REMOVE_MCP[@]+"${REMOVE_MCP[@]}"}; do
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

    for path in ${REMOVE_PATHS[@]+"${REMOVE_PATHS[@]}"}; do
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

    for entry in ${REMOVE_LINKS[@]+"${REMOVE_LINKS[@]}"}; do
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

    if [[ -z "${branch}" ]]; then
        warn "회사 workspace 의 기본 브랜치를 찾지 못해 (origin/HEAD · main · master 없음) 받지 않았다 — 그 폴더에서 직접 git pull --ff-only"
        return 0
    fi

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
        isKeptSkill "${dir}" && continue

        if [[ -f "${WORKSPACE_DIR}/.claude/skills/${name}/SKILL.md" ]]; then
            found=1
            say "  ${name}: 회사 workspace 에 같은 스킬이 있어 사용자 스킬을 지운다"
            removePath "${dir}"
        elif [[ -n "${DRY_RUN}" && -n "${branch}" ]] && git -C "${WORKSPACE_DIR}" cat-file -e "origin/${branch}:.claude/skills/${name}/SKILL.md" 2>/dev/null; then
            found=1
            say "  [dry] ${name}: pull 뒤 회사 workspace 에 같은 스킬이 생기므로 지움 — rm -rf ${dir}"
        fi
    done

    [[ -n "${found}" ]] || say "  옮긴 스킬 없음"
}

# 인자: 폴더 — taskspace 워크스페이스 루트인가 (taskspace.sh 의 is_root 와 check 의 tasks/ 조건)
isTaskspaceRoot() {
    [[ -n "$1" && -d "$1/tasks" ]] && [[ -f "$1/repos.txt" || -d "$1/.bares" ]]
}

# 점검할 taskspace 워크스페이스 — HARNESS_RESET_TASKSPACES 와 회사 workspace 자신 · 그 바로 아래 폴더 중 루트인 곳 (실제 경로로 한 번씩)
listTaskspaces() {
    local dir real seen=""
    local candidates=()

    IFS=':' read -r -a candidates <<<"${TASKSPACES}"
    candidates+=("${WORKSPACE_DIR}")

    for dir in "${WORKSPACE_DIR}"/*/; do
        [[ -d "${dir}" ]] && candidates+=("${dir%/}")
    done

    for dir in "${candidates[@]}"; do
        isTaskspaceRoot "${dir}" || continue
        real=$(cd "${dir}" && pwd -P)
        grep -qxF -- "${real}" <<<"${seen}" && continue
        seen="${seen}${real}"$'\n'
        printf '%s\n' "${real}"
    done
}

# 받은 뒤 taskspace 워크스페이스마다 설치된 taskspace 플러그인의 check (읽기 전용) 를 돌려 나온 줄을 경고로 전한다.
# 받기 · upgrade 는 하지 않는다 — upgrade 는 완료 태스크 폴더를 옮기고 INDEX.md · .gitignore 를 고쳐 그 워크스페이스의 다른 세션에 닿고,
# 미커밋 변경이 남아 다음 받기를 막는다. 한 장비가 반영 · push 하면 다른 장비는 워크스페이스를 받는 것으로 끝난다
checkTaskspaces() {
    local root script dir line output found=""

    root=$(installedField "taskspace@${MARKETPLACE}" installPath)
    script="${root}/skills/taskspace/scripts/taskspace.sh"

    while IFS= read -r dir; do
        [[ -n "${dir}" ]] || continue
        found=1

        if [[ -n "${DRY_RUN}" ]]; then
            say "  [dry] taskspace 워크스페이스 점검 (읽기 전용, 알리기만): ${dir}"
            continue
        fi

        if [[ -z "${root}" || ! -f "${script}" ]]; then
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

    for id in ${REMOVE_PLUGINS[@]+"${REMOVE_PLUGINS[@]}"}; do
        ! isPluginInstalled "${id}" || problems+=("걷어낼 플러그인이 남았다: ${id}")
    done

    for name in ${REMOVE_MARKETPLACES[@]+"${REMOVE_MARKETPLACES[@]}"}; do
        ! isMarketplaceKnown "${name}" || problems+=("걷어낼 마켓플레이스가 남았다: ${name}")
    done

    [[ "$(marketplaceRef)" == "${REF}" ]] || problems+=("${MARKETPLACE} 의 ref 가 '$(marketplaceRef)' 다 (원함: '${REF:-없음}')")

    for name in ${REMOVE_MCP[@]+"${REMOVE_MCP[@]}"}; do
        ! isMcpPresent "${name}" || problems+=("걷어낼 MCP 가 남았다: ${name}")
    done

    for path in ${REMOVE_PATHS[@]+"${REMOVE_PATHS[@]}"}; do
        [[ ! -e "${path}" && ! -L "${path}" ]] || problems+=("지울 경로가 남았다: ${path}")
    done

    for entry in ${REMOVE_LINKS[@]+"${REMOVE_LINKS[@]}"}; do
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

runMachineScript() {
    MACHINE_HOME="${HOME}" DOTFILES="${DOTFILES_DIR}" bash "${DOCTOR_DIR}/machine.sh" </dev/null 2>&1 || true
}

runDoctorScript() {
    DOTFILES="${DOTFILES_DIR}" bash "${DOCTOR_DIR}/doctor.sh" </dev/null 2>&1 || true
}

# 인자: 이름, 점검 출력 — 전체는 로그에만, FAIL · WARN 줄은 경고로 (rc 는 0 — MCP 평문 비밀값 · Homebrew 갱신 실패처럼 적용과 무관한 FAIL 이 있다).
# 짧은 PATH 의 node FAIL (장비 점검 7번) 은 끝 요약 맨 위에 따로 올린다
reportCheckOutput() {
    local name=$1
    local output=$2
    local line found=""

    printf '\n----- %s 전체 출력 -----\n%s\n' "${name}" "${output}" >>"${LOG}"

    while IFS= read -r line; do
        case "${line}" in
            "[FAIL] 짧은 PATH 의"*)
                found=1
                TOP_ALERTS+=("${name}: ${line}")
                say "  ! ${name}: ${line}"
                ;;
            "[FAIL] "* | "[WARN] "*)
                found=1
                warn "${name}: ${line}"
                ;;
        esac
    done <<<"${output}"

    [[ -n "${found}" ]] || say "  ${name}: FAIL · WARN 없음"
}

# 적용 뒤 장비 점검 (machine.sh) · dotfiles 점검 (doctor.sh). 예약 작업 미등록 FAIL 이 있으면 make sync 를 한 번 더 돌리고 다시 본다
runPostChecks() {
    local machine

    if [[ -n "${DRY_RUN}" ]]; then
        say "  [dry] 장비 점검: MACHINE_HOME=${HOME} DOTFILES=${DOTFILES_DIR} bash ${DOCTOR_DIR}/machine.sh"
        say "  [dry] dotfiles 점검: DOTFILES=${DOTFILES_DIR} bash ${DOCTOR_DIR}/doctor.sh"
        say "  [dry] (FAIL · WARN 은 경고로 전하고, 전체는 로그에)"
        return 0
    fi

    if [[ ! -f "${DOCTOR_DIR}/machine.sh" || ! -f "${DOCTOR_DIR}/doctor.sh" ]]; then
        warn "점검 스크립트가 없어 적용 뒤 점검을 건너뜀: ${DOCTOR_DIR}"
        return 0
    fi

    machine=$(runMachineScript)

    if grep -qF "launchd 작업이 등록되지 않음" <<<"${machine}"; then
        say "  장비 점검: 예약 작업이 등록되지 않음 — make sync 를 한 번 더 돌린다"
        runMakeSync
        machine=$(runMachineScript)
    fi

    reportCheckOutput "장비 점검" "${machine}"
    reportCheckOutput "dotfiles 점검" "$(runDoctorScript)"
    say "  점검 전체 출력: ${LOG}"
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

# 끝 요약 맨 위에 올릴 것 — 짧은 PATH 의 node 가 없으면 Slack 봇 · 터미널 앱이 띄운 세션에서 안전 훅이 모든 도구 호출을 막는다
printTopAlerts() {
    (( ${#TOP_ALERTS[@]} > 0 )) || return 0

    say "  !! 먼저 볼 것 — 이대로면 짧은 PATH 로 뜬 세션에서 안전 훅이 모든 도구 호출을 막는다 (make -C ${DOTFILES_DIR} mise):"
    printf '     %s\n' "${TOP_ALERTS[@]}"
}

# 깔린 cc-safety-net 판 — 검토한 판과 다르면 경고 (정책 파일 형식 · 막는 규칙이 바뀌었을 수 있다)
reportSafetyNetVersion() {
    local version

    version=$(installedField "${SAFETY_NET}" version)
    [[ -n "${version}" || -z "${DRY_RUN}" ]] || return 0

    if isSafetyNetReviewed "${version}"; then
        say "  cc-safety-net ${version} (검토한 판)"
        return 0
    fi

    warn "cc-safety-net 판이 ${version:-설치 기록 없음} 이다 — 검토한 ${SAFETY_NET_REVIEWED} 과 다르다 (claude/Readme.md 의 시험 기준으로 다시 볼 것)"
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

# 사전 점검 (preflightApply) 은 main 이 로그 파일보다 앞에서 돌린다 — 대상 브랜치 (TARGET) 와 fetch 는 거기서 끝났다
applyHarness() {
    step "1/9 자동 갱신 잠금 (사전 점검 통과)"
    ensureDotfilesClean
    lockAutoUpdate

    step "2/9 백업"
    makeBackup

    step "3/9 dotfiles → ${TARGET}"
    switchDotfilesBranch "${TARGET}"

    step "4/9 개인 마켓플레이스 (ref '${REF:-없음}') · 남길 플러그인 · cc-safety-net 정책 파일"
    registerMarketplace "${REF}"
    registerDeclaredMarketplaces || die "settings 에 적힌 마켓플레이스를 등록하지 못했습니다 — 남길 플러그인을 깔 수 없어 멈춥니다 (아직 걷어내기 전)"
    ensurePlugins die "${KEEP_PLUGINS[@]}"
    restoreMachinePlugins
    restorePluginData
    ensureSafetyNetPolicy

    step "5/9 make sync"
    runMakeSync

    step "6/9 걷어냄"
    removePlugins
    removeMcpServers
    removeOldRulesFolder
    removeListedPaths
    removeListedLinks
    removeAutoUpdateStatusLine

    step "7/9 회사 workspace · taskspace 워크스페이스"
    pullWorkspace
    removeMovedSkills
    checkTaskspaces

    step "8/9 확인 · 장비 점검"
    verifyApply
    runPostChecks

    step "9/9 마무리"
    releaseLock
    [[ -n "${DRY_RUN}" ]] || say "  자동 갱신 잠금을 풀었음"
    printTopAlerts
    printHumanChecks
    reportSafetyNetVersion
    [[ -z "${POLICY_CREATED}" ]] || say "  비밀 파일 보호 · 원격 브랜치 삭제 · 로컬 브랜치 강제 삭제 규칙을 끄는 정책 파일을 만들었다: ${SAFETY_NET_POLICY}"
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

    if [[ -n "${branch}" ]] && git -C "${DOTFILES_DIR}" cat-file -e "origin/${branch}:claude/CLAUDE.md" 2>/dev/null; then
        ROLLBACK_TREE="origin/${branch}"
        SETTINGS_TREE="${ROLLBACK_TREE}"
        switchDotfilesBranch "${branch}"
        return 0
    fi

    ROLLBACK_TREE="${TAG}"
    SETTINGS_TREE="${ROLLBACK_TREE}"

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

# make sync 가 링크로 바꾸거나 덮어쓴 실파일 · 실폴더 · plist (archive 의 sync-real.txt) 를 되살린다 — rollback 의 make sync 뒤에 (그 전이면 다시 링크로 바뀐다).
# plist 는 놓은 뒤 다시 건다
restoreSyncTargets() {
    local path label

    archiveHas "./sync-real.txt" || return 0

    while IFS= read -r path; do
        [[ -n "${path}" ]] || continue
        archiveHas "${path#/}" || continue
        [[ ! -e "${path}" && ! -L "${path}" ]] || removePath "${path}"
        run tar -xzf "${ARCHIVE}" -C / "${path#/}"
        [[ "${path}" == */Library/LaunchAgents/*.plist ]] || continue
        label=$(basename "${path}" .plist)
        run launchctl bootout "gui/$(id -u)/${label}" 2>/dev/null || true
        run launchctl bootstrap "gui/$(id -u)" "${path}" || warn "${label} 을 다시 걸지 못했다 — launchctl bootstrap gui/$(id -u) ${path}"
    done < <(readArchiveFile "./sync-real.txt")
}

# 걷어낸 마켓플레이스 중 되돌린 옛 settings 에 선언이 없는 것을 archive 의 known_marketplaces.json 출처로 다시 등록한다
# (선언된 것은 registerDeclaredMarketplaces 가 선언 기준으로 등록한다 — 선언과 등록의 출처가 다르면 마켓플레이스가 목록에서 빠진다)
restoreMarketplaces() {
    local known name source

    known=$(readArchiveFile "${KNOWN#/}" || true)
    [[ -n "${known}" ]] || { warn "archive 에 known_marketplaces.json 이 없어 마켓플레이스를 다시 등록하지 못했다"; return 0; }

    guardSettings

    for name in ${REMOVE_MARKETPLACES[@]+"${REMOVE_MARKETPLACES[@]}"}; do
        isMarketplaceKnown "${name}" && continue
        isMarketplaceDeclared "${name}" && continue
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

# 되돌릴 옛 플러그인 (내장 제외) — archive 의 설치 기록에서 사용자 범위였던 것. 프로젝트 범위로만 깔려 있던 것을 사용자 범위로 넓히지 않는다.
# 설치 기록이 없거나 비어 있는 archive (새 장비) 는 옛 settings 에서 켜져 있는 것 — dry-run 은 돌아갈 트리의 파일을 읽는다
oldPlugins() {
    local installed settings ids=""

    installed=$(readArchiveFile "${INSTALLED#/}" || true)

    if [[ -n "${installed}" ]]; then
        ids=$(jq -r '.plugins // {} | to_entries[]
            | select(any(.value[]?; (.scope // "user") == "user"))
            | .key | select(endswith("@builtin") | not)' <<<"${installed}" 2>/dev/null || true)
    fi

    if [[ -n "${ids}" ]]; then
        printf '%s\n' "${ids}"
        return 0
    fi

    if [[ -n "${DRY_RUN}" ]]; then
        settings=$(git -C "${DOTFILES_DIR}" show "${ROLLBACK_TREE}:claude/settings.json" 2>/dev/null || echo '{}')
    else
        settings=$(cat "${SETTINGS}")
    fi

    jq -r '.enabledPlugins // {} | to_entries[] | select(.value == true) | .key | select(endswith("@builtin") | not)' <<<"${settings}"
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

    # 선언에 ref 없음 · 등록에 태그 ref 인 동안 claude 명령이 더 돌지 않게 등록 바로 뒤에 settings 에 ref 를 적는다
    step "3/6 개인 마켓플레이스 → ${TAG} · 걷어낸 마켓플레이스"
    registerMarketplace "${TAG}"
    pinSettingsRef
    registerDeclaredMarketplaces || warn "옛 settings 에 적힌 마켓플레이스 일부를 등록하지 못했다 — 그 플러그인은 설치에서 경고로 넘어간다"
    restoreMarketplaces

    step "4/6 파일 · MCP 되살리기"
    restoreFiles

    # make sync 를 먼저 — 옛 플러그인 하나가 실패해도 옛 링크 · 예약 작업은 돌아오게. 설치 실패는 경고로 넘긴다
    step "5/6 make sync · 옛 플러그인 · make sync 가 바꾼 실파일"
    runMakeSync
    restoreSyncTargets

    while IFS= read -r line; do
        [[ -n "${line}" ]] && plugins+=("${line}")
    done < <(oldPlugins)
    (( ${#plugins[@]} == 0 )) || ensurePlugins warn "${plugins[@]}"

    step "6/6 마무리"
    releaseLock

    if [[ ! -f "${CLAUDE_DIR}/workstyle/AGENTS.md" ]]; then
        say "  ${CLAUDE_DIR}/workstyle/AGENTS.md 가 없다 — 새 세션에서 /workstyle:setup 으로 다시 건다"
    fi

    say "  회사 workspace · taskspace 워크스페이스 · ${SAFETY_NET_POLICY} 는 되돌리지 않았다 (회사 workspace 는 필요하면 revert 커밋으로 따로)"
    say "  다시 새 구성으로: bash <dotfiles>/scripts/harness-reset.sh apply [--ref <브랜치>] (되돌리기가 적은 settings ref 는 apply 가 지운다)"
    printWarnings
}

#--------------------------------------------------------------------------
# go — 다른 장비에서 치는 한 줄의 진입점 (curl … | bash -s go)
# 표준입력으로 읽혀 자기 파일이 없을 수 있다 — 자신을 복사하지 않고, 원격 기본 브랜치의 스크립트를 임시 파일로 꺼내 apply 를 따로 돌린다.
# 대답은 터미널에서 받는다 (표준입력은 스크립트가 흘러 들어온 파이프). --check · --apply 는 묻지 않아 터미널 없이 돈다
#--------------------------------------------------------------------------

readonly GO_LINE="curl -fsSL https://raw.githubusercontent.com/socoolbear/dotfiles/master/scripts/harness-reset.sh | bash -s go"
readonly GO_TTY="${HARNESS_RESET_TTY:-/dev/tty}"

# "" (터미널에서 묻는다) · --check · --apply
GO_FLAG=""
GO_SCRIPT=""
GO_KEEP_SCRIPT=""
GO_PREFLIGHT=""
GO_APPLY=""
# 적용을 돌렸는가 — "" (돌리지 않음) · stopped (돌렸으나 멈춤 — 멈춘 단계까지 바뀜) · finished (끝까지)
GO_APPLIED=""

# 적용이 실패 · 중단되면 꺼낸 스크립트는 남긴다 — apply 가 낸 "이어서 / 되돌리기" 줄이 그 파일을 가리킨다
# shellcheck disable=SC2329 # trap 으로 부른다
removeGoFiles() {
    local file

    for file in "${GO_PREFLIGHT}" "${GO_APPLY}"; do
        [[ -z "${file}" ]] || rm -f "${file}"
    done

    [[ -n "${GO_KEEP_SCRIPT}" || -z "${GO_SCRIPT}" ]] || rm -f "${GO_SCRIPT}"
}

# 원격 기본 브랜치를 TARGET 에 — 찾지 못했거나 아직 옛 구성이면 1
pickGoTarget() {
    TARGET=$(defaultBranchOf "${DOTFILES_DIR}")
    [[ -n "${TARGET}" ]] && isNewTree "${TARGET}"
}

canAsk() {
    (: <"${GO_TTY}") 2>/dev/null
}

# 적용의 표준입력 — 터미널이 있으면 터미널, 없으면 (Claude Code 에서 go --apply) /dev/null
goApplyInput() {
    if canAsk; then
        printf '%s\n' "${GO_TTY}"
        return 0
    fi

    printf '%s\n' /dev/null
}

# 인자: 출력 파일, 표준입력, 스크립트 인자... — 꺼낸 스크립트를 돌려 화면과 파일에 함께 낸다 (rc 는 스크립트의 것)
runTargetScript() {
    local out=$1
    local input=$2
    shift 2

    "${BASH}" "${GO_SCRIPT}" "$@" <"${input}" 2>&1 | tee "${out}"
}

# 인자: 출력 파일, 시작 줄 정규식, 끝 줄 정규식 ("" = 파일 끝) — 그 사이 줄 (시작 줄은 빼고)
sliceOutput() {
    [[ -s "$1" ]] || return 0
    awk -v start="$2" -v stop="$3" 'on && stop != "" && $0 ~ stop { exit } on { print } $0 ~ start { on = 1 }' "$1"
}

# 사전 점검의 경고 · 이 장비에만 있는 것 수 안내 (없으면 빈 값)
cautionNote() {
    local cautions locals

    cautions=$(sed -n 's/^  경고 \([0-9][0-9]*\)건 — 계속할 수 있음:$/\1/p' "${GO_PREFLIGHT}" | head -1)
    locals=$(sed -n 's/^  이 장비에만 있는 것 \([0-9][0-9]*\)건 — .*/\1/p' "${GO_PREFLIGHT}" | head -1)
    [[ -n "${cautions}${locals}" ]] || return 0
    printf ' (위에 %s%s%s)' "${cautions:+경고 ${cautions}건}" "${cautions:+${locals:+ · }}" "${locals:+이 장비에만 있는 것 ${locals}건}"
}

# dotfiles 와 개인 마켓플레이스 사본의 지금 커밋
currentCommits() {
    local location=""

    printf 'dotfiles %s %s' "$(currentBranchOf "${DOTFILES_DIR}")" "$(git -C "${DOTFILES_DIR}" log -1 --format='%h %s' 2>/dev/null || true)"

    if command -v jq >/dev/null 2>&1; then
        location=$(marketplaceLocation "${MARKETPLACE}" 2>/dev/null || true)
    fi

    [[ -n "${location}" ]] || return 0
    printf ' · %s %s' "${MARKETPLACE}" "$(git -C "${location}" log -1 --format='%h %s' 2>/dev/null || true)"
}

# 인자: 제목, 내용 — 내용이 있을 때만 코드 블록으로
# shellcheck disable=SC2016 # 백틱은 코드 블록 표시 글자
printReportSection() {
    [[ -n "$2" ]] || return 0

    printf '\n## %s\n\n```\n%s\n```\n' "$1" "$2"
}

# 인자: 결과, 다음 할 일 — 결과 요약 파일을 쓰고 경로를 출력한다
writeGoReport() {
    local result=$1
    local next=$2
    local report target="" rollbackLine=""

    report="${STATE_DIR}/report-$(date +%Y%m%d-%H%M%S).md"
    mkdir -p "${STATE_DIR}"

    if [[ -n "${TARGET}" ]]; then
        target="origin/${TARGET} $(git -C "${DOTFILES_DIR}" log -1 --format='%h %s' "origin/${TARGET}" 2>/dev/null || true)"
    fi

    if [[ -s "${GO_APPLY}" ]]; then
        rollbackLine=$(sed -n 's/^ *옛 하네스로 되돌리기: //p' "${GO_APPLY}" | head -1)
    fi

    {
        say "# 하네스 적용 결과 — ${HOST} · $(date '+%Y-%m-%d %H:%M')"
        say ""
        say "- 결과: ${result}"
        say "- 장비: ${HOST} · $(uname -m) · macOS $(sw_vers -productVersion 2>/dev/null || echo '?')"
        say "- 대상: dotfiles 기본 브랜치 ${target:-정하지 못함}"

        case "${GO_APPLIED}" in
            finished) say "- 적용한 커밋: $(currentCommits)" ;;
            stopped) say "- 적용한 커밋 (멈춘 단계까지): $(currentCommits)" ;;
            *) say "- 대상 커밋: 적용하지 않음 — 이 장비는 지금 $(currentCommits)" ;;
        esac

        [[ -z "${next}" ]] || say "- 다음 할 일: ${next}"
        [[ -z "${rollbackLine}" ]] || say "- 옛 하네스로 되돌리기: ${rollbackLine}"
        [[ ! -s "${GO_APPLY}" ]] || say "- 로그: ${LOG}"
        printReportSection "지울 것 — 이 장비에 실제로 있는 것 (사전 점검 때 · harness-keep · machine.json 이 지킨 것은 뺌)" "$(sliceOutput "${GO_PREFLIGHT}" '^== 지울 것 — ' '^== ')"
        printReportSection "사전 점검" "$(sliceOutput "${GO_PREFLIGHT}" '^== 1/9 사전 점검' '^== ')"
        printReportSection "적용 뒤 점검 (장비 점검 · dotfiles 점검)" "$(sliceOutput "${GO_APPLY}" '^== 8/9 ' '^== 9/9 ' | grep -E '(장비 점검|dotfiles 점검)' || true)"
        printReportSection "사람이 볼 항목" "$(sliceOutput "${GO_APPLY}" '^== 9/9 ' '')"

        if [[ "${result}" == "적용 실패"* ]]; then
            printReportSection "실패 — 마지막 출력" "$(tail -25 "${GO_APPLY}")"
        fi
    } >"${report}"

    printf '%s\n' "${report}"
}

# 인자: rc, 결과, 다음 할 일 — 결과 요약을 남기고 클립보드에 넣은 뒤 끝낸다
finishGo() {
    local status=$1
    local report

    report=$(writeGoReport "$2" "$3")
    say ""
    grep '^- ' "${report}"
    say ""
    say "결과 요약: ${report}"

    if command -v pbcopy >/dev/null 2>&1 && pbcopy <"${report}"; then
        say "클립보드에 복사했어요 — 메인 세션에 붙여 넣으세요"
    else
        say "클립보드에 넣지 못했어요 — 위 파일 내용을 메인 세션에 붙여 넣으세요"
    fi

    # --check · --apply 는 Claude Code 가 바로 보여 줄 수 있게 요약 전문을 끝에 한 번 더 낸다
    [[ -n "${GO_FLAG}" ]] || exit "${status}"
    say ""
    cat "${report}"
    exit "${status}"
}

# 터미널에서 한 번 묻는다 — y 가 아니면 적용하지 않고 끝낸다
askToApply() {
    local answer=""

    canAsk || finishGo 1 "적용 안 함 (터미널이 아님)" "대답을 받을 터미널이 없다 — 터미널에서 같은 한 줄을 치거나, 묻지 않으려면 go --check (점검만) · go --apply (적용)"
    printf '\n사전 점검을 통과했습니다%s. 적용할까요? [y/N] ' "$(cautionNote)"
    read -r answer <"${GO_TTY}" || true

    case "${answer}" in
        y | Y | yes | YES) ;;
        *) finishGo 1 "거절 (아무것도 바꾸지 않음)" "적용하려면 같은 한 줄을 다시 친다" ;;
    esac
}

goHarness() {
    local rc=0
    local blocked="막힘 (아무것도 바꾸지 않음)"

    trap removeGoFiles EXIT
    trap 'exit 130' INT TERM
    say "하네스 적용 — 장비 ${HOST} · ${DOTFILES_DIR}"

    isDotfilesRepo || finishGo 1 "${blocked}" "dotfiles 저장소가 없다 (${DOTFILES_DIR}) — 새 장비면 make fresh 뒤 같은 한 줄을 다시 친다"
    say "  원격 dotfiles 받는 중 (git fetch — 1Password 승인 창이 뜰 수 있다)"
    git -C "${DOTFILES_DIR}" fetch --quiet --tags origin \
        || finishGo 1 "${blocked}" "dotfiles 원격을 받지 못했다 (git fetch) — 네트워크 · SSH (1Password 승인) 를 확인한 뒤 같은 한 줄을 다시 친다"
    pickGoTarget \
        || finishGo 1 "${blocked}" "원격 dotfiles 의 기본 브랜치 (${TARGET:-못 찾음}) 가 아직 새 구성이 아니다 — 병합 · push 를 확인한 뒤 같은 한 줄을 다시 친다"

    GO_SCRIPT=$(makeTempFile)
    git -C "${DOTFILES_DIR}" show "origin/${TARGET}:scripts/harness-reset.sh" >"${GO_SCRIPT}" \
        || finishGo 1 "${blocked}" "origin/${TARGET} 에서 스크립트를 꺼내지 못했다 — 같은 한 줄을 다시 친다"

    step "사전 점검 (dry-run) — origin/${TARGET} 의 스크립트, 아무것도 바꾸지 않는다"
    GO_PREFLIGHT=$(makeTempFile)
    runTargetScript "${GO_PREFLIGHT}" /dev/null apply --dry-run || rc=$?
    (( rc == 0 )) || finishGo 1 "${blocked}" "사전 점검이 막았다 (사전 점검의 x 줄) — 그 이유를 고친 뒤 같은 한 줄을 다시 친다"
    [[ "${GO_FLAG}" != --check ]] \
        || finishGo 0 "점검만 (아무것도 바꾸지 않음)" "지울 것 · 사전 점검 (특히 이 장비에만 있는 것) 이 괜찮으면 --apply 로 적용한다 (${GO_LINE} --apply)"
    [[ "${GO_FLAG}" == --apply ]] || askToApply

    # 경고는 위 질문으로 이미 물었거나 --apply 로 묻지 않기로 했으므로 --yes. 적용이 끝나기 전에 끊기면 꺼낸 스크립트를 남긴다
    step "적용"
    GO_APPLY=$(makeTempFile)
    GO_KEEP_SCRIPT=1
    GO_APPLIED=stopped
    rc=0
    runTargetScript "${GO_APPLY}" "$(goApplyInput)" apply --yes || rc=$?
    (( rc == 0 )) || finishGo "${rc}" "적용 실패 (멈춘 단계까지 바뀜)" "실패 출력의 원인을 고친 뒤 같은 한 줄을 다시 친다 — 남은 것만 한다 (${GO_LINE}${GO_FLAG:+ ${GO_FLAG}})"
    GO_KEEP_SCRIPT=""
    GO_APPLIED=finished
    finishGo 0 "적용 완료" "새 세션을 열어 사람이 볼 항목을 확인한다"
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
            --yes)
                [[ "${COMMAND}" == apply ]] || { usage >&2; exit 2; }
                ASSUME_YES=1
                ;;
            --check | --apply)
                [[ "${COMMAND}" == go && -z "${GO_FLAG}" ]] || { usage >&2; exit 2; }
                GO_FLAG=$1
                ;;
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
        go)
            [[ -z "${DRY_RUN}" ]] || { usage >&2; exit 2; }
            ;;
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

    # go 는 apply 를 따로 돌리므로 자기 복사 · 트랩 · 잠금 없이 바로 간다
    [[ "${COMMAND}" != go ]] || goHarness

    # dry-run 도 트랩을 건다 — 끝까지 가지 못하고 죽은 것을 rc 0 으로 내보내지 않게 (dry-run 에서는 되돌릴 것 · 잠금 · 사본이 없어 그것만 한다)
    if [[ -z "${DRY_RUN}" ]]; then
        reexecFromCopy "$@"
        trap onExit EXIT
        trap 'exit 130' INT TERM
    else
        trap onExit EXIT
        say "dry-run — 상태를 읽기만 하고 할 일을 출력한다"
    fi

    # 사전 점검은 잠금 · 백업 · 로그 파일보다 앞 — 막히면 아무것도 바꾸지 않고 rc 1
    [[ "${COMMAND}" != apply ]] || preflightApply

    if [[ -z "${DRY_RUN}" ]]; then
        startLog
        RUN_STARTED=1
    fi

    if [[ "${COMMAND}" == apply ]]; then
        applyHarness
    else
        rollbackHarness
    fi

    RUN_FINISHED=1
}

main "$@"; exit $?

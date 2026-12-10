#!/bin/bash
#
# harness-reset.sh 격리 시험 틀 — 이 장비의 실제 설정을 건드리지 않고 apply · rollback 을 처음부터 끝까지 돌려 본다.
# harness-reset.sh 와 함께 두고 함께 지운다. 시나리오 묶음 N (새 장비) · O (옛 하네스 장비) · M (병합 뒤) · G (병합 뒤 한 줄 진입점 go — 묻는 go · go --check · go --apply · 장비 로컬 지킬 목록 harness-keep).
# 모든 묶음이 병합 흉내 (bare 원격의 master · main ← 시험할 판) 위에서 --ref 없이 돈다 — settings 에 개인 마켓플레이스 ref 가 없어
# 병합 전 경로 (--ref harness-reset) 는 Claude Code 가 등록을 거부한다. M1 만 그 경로로 적용했던 장비 (ref 흉내) 에서 시작한다
#
# 사용:
#   harness-reset-test.sh [--root <폴더>] [--keep] [--suite N|O|M|G|all] [--only <시나리오>]
#     --root   시험 루트 (기본 mktemp -d). 실제 홈 아래 · git 작업 트리 안이면 시작하지 않는다. 없거나 빈 폴더만 받는다
#     --keep   끝나도 시험 루트를 남긴다 (기본: 정상으로 끝나면 지움, 틀이 중간에 멈추면 남김)
#     --suite  N · O · M · G · all (기본 all). 앞 묶음이 깨져도 뒤 묶음을 돌린다
#     --only   시나리오 하나 (예: O1). 앞 시나리오의 상태가 필요하면 그것부터 돈다
#   환경 변수: CC_MARKETPLACE_SRC — cc-marketplace 체크아웃 (기본: 이 저장소 옆 ../cc-marketplace). 그 체크아웃의 HEAD 를 시험한다
#   옛 기본 브랜치는 각 저장소의 origin/master · origin/main — 이미 HEAD 를 품었으면 (병합 뒤) 걷어내기 전 태그
#
# 전체는 수십 분 걸린다 (외부 마켓플레이스에서 옛 플러그인을 받는다) — 터미널이나 백그라운드로 돌린다.
# 끝에 결과 표 · calls.log 요약 · 실제 장비 지문 비교 · M6 관찰 기록을 낸다. 하나라도 어긋나면 rc 1.
# 지금 저장소의 커밋된 HEAD 를 시험한다 (작업 트리가 더러우면 시작하지 않는다).
#
# 격리:
#   - harness-reset.sh · make · claude · git 은 모두 inSandbox 를 거친다 — env -i 로 시험 홈, 최소 PATH (가짜 명령 · claude · node 링크),
#     git 주소 돌리기 (개인 저장소 → 시험 루트의 bare 원격, 나머지 ssh → https), 자격 증명 도우미 끔
#   - 시험 세계 <루트>/w 는 늘 같은 경로다. 상태는 그 폴더째 복제 (APFS clonefile) 해 스냅샷으로 두고 되살린다
#     (설치 기록 · 링크 · plist 의 절대 경로가 그대로 맞는다)
#   - 지우는 것은 표식 파일이 있는 시험 루트 아래뿐. 강제로 끊겨도 모든 상태가 시험 루트 안에 있다
#   - 시작과 끝에 실제 장비 지문 (읽기 전용 명령만) 을 떠서 비교한다
#   - 상태 지문은 백업 폴더를 뺀다 — apply 가 실행마다 archive 를 새로 만든다 (archive 는 따로 확인)
#
# shellcheck disable=SC2329,SC2088 # 시나리오 · 확인 함수는 이름으로 부른다 · 따옴표 안 ~ 는 결과 표에 쓰는 글

set -euo pipefail

readonly TAG="harness-before-reset-20261203"
readonly MARKETPLACE="socoolbear-cc-marketplace"
readonly MARKETPLACE_URL="https://github.com/socoolbear/cc-marketplace.git"
readonly DOTFILES_URL="https://github.com/socoolbear/dotfiles.git"
readonly MARKER=".harness-reset-test-root"
readonly SYS_PATH="/usr/bin:/bin:/usr/sbin:/sbin"
# 밑바탕에서 프로젝트 범위로만 까는 걷어낼 플러그인 (M2 — 다른 범위 설치는 건드리지 않고 경고)
readonly PROJECT_ONLY_PLUGIN="datadog@claude-plugins-official"
# 개인 마켓플레이스에서 남길 플러그인 (M3 · M6 의 자동 갱신 흉내가 올리는 것)
readonly PERSONAL_KEEP="catchup taskspace sessions workstyle"
readonly RUN_TIMEOUT=1200

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO="$(cd "${SCRIPT_DIR}/.." && pwd -P)"
readonly SCRIPT_DIR REPO
readonly HR_SOURCE="${REPO}/scripts/harness-reset.sh"
readonly REAL_HOME="${HOME}"

ROOT=""
KEEP=""
SUITE="all"
ONLY=""
W=""
SNAP=""
LOGS=""
RUNS=""
BIN=""
BIN_NONODE=""
BIN_FAIL=""
LIB=""
RESULTS=""
CLAUDE_BIN=""
NODE_BIN=""
HEAD_SHA=""
FINISHED=""
LOCK_SLEEPER=""
SC=""
LAST_RC=0
LAST_LOG=""
CHECK_DETAIL=""
YES_ARGS=()
HR_EXTRA=()
GIT_ENV=()
BROKEN_GIT_ENV=()
KEEP_PLUGINS=()
REMOVE_PLUGINS=()
REMOVE_MARKETPLACES=()
REMOVE_MCP=()
REMOVE_PATHS=()
REMOVE_LINKS=()

#--------------------------------------------------------------------------
# 공통
#--------------------------------------------------------------------------

usage() {
    sed -n '2,16p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

say() {
    printf '%s\n' "$*"
}

die() {
    printf 'x %s\n' "$*" >&2
    exit 1
}

parseArgs() {
    while (( $# > 0 )); do
        case "$1" in
            --root)
                [[ -n "${2:-}" ]] || { usage >&2; exit 2; }
                ROOT=$2
                shift
                ;;
            --keep) KEEP=1 ;;
            --suite)
                [[ "${2:-}" =~ ^(N|O|M|G|all)$ ]] || { usage >&2; exit 2; }
                SUITE=$2
                shift
                ;;
            --only)
                [[ "${2:-}" =~ ^(N[0-4]|O[1-6]|M[1-7]|G[1-8])$ ]] || { usage >&2; exit 2; }
                ONLY=$2
                shift
                ;;
            -h | --help) usage; exit 0 ;;
            *) usage >&2; exit 2 ;;
        esac

        shift
    done
}

#--------------------------------------------------------------------------
# 시험 루트 — 실제 홈 밖, git 작업 트리 밖. 지우기 전에 표식을 본다
#--------------------------------------------------------------------------

isUnderRealHome() {
    [[ "$1" == "${REAL_HOME}" || "$1" == "${REAL_HOME}/"* ]]
}

isInsideGitTree() {
    git -C "$1" rev-parse --is-inside-work-tree >/dev/null 2>&1
}

makeRoot() {
    if [[ -z "${ROOT}" ]]; then
        ROOT=$(mktemp -d "${TMPDIR:-/tmp}/harness-reset-test.XXXXXX")
    elif [[ -e "${ROOT}" ]]; then
        [[ -d "${ROOT}" && -z "$(ls -A "${ROOT}")" ]] || die "--root 는 없거나 빈 폴더여야 합니다: ${ROOT}"
    else
        mkdir -p "${ROOT}"
    fi

    ROOT=$(cd "${ROOT}" && pwd -P)
    isUnderRealHome "${ROOT}" && die "시험 루트가 실제 홈 아래입니다: ${ROOT}"
    isInsideGitTree "${ROOT}" && die "시험 루트가 git 작업 트리 안입니다: ${ROOT}"
    : >"${ROOT}/${MARKER}"

    W="${ROOT}/w"
    SNAP="${ROOT}/snap"
    LOGS="${ROOT}/logs"
    RUNS="${ROOT}/runs"
    BIN="${ROOT}/bin"
    BIN_NONODE="${ROOT}/bin-nonode"
    BIN_FAIL="${ROOT}/bin-fail"
    LIB="${ROOT}/lib"
    RESULTS="${ROOT}/results.tsv"
    mkdir -p "${SNAP}" "${LOGS}" "${RUNS}" "${BIN}" "${BIN_NONODE}" "${BIN_FAIL}" "${LIB}"
    : >"${RESULTS}"
    : >"${ROOT}/calls-all.log"
    : >"${ROOT}/facts.txt"
}

# 인자: 경로 — 시험 루트 아래인지 (표식 확인) 보고 지운다
removeInRoot() {
    local path=$1

    [[ -n "${ROOT}" && -f "${ROOT}/${MARKER}" ]] || die "시험 루트 표식이 없어 지우지 않는다: ${path}"
    [[ "${path}" == "${ROOT}/"* ]] || die "시험 루트 밖은 지우지 않는다: ${path}"
    isUnderRealHome "${path}" && die "실제 홈 아래는 지우지 않는다: ${path}"
    rm -rf "${path}"
}

removeRoot() {
    [[ -n "${ROOT}" && -f "${ROOT}/${MARKER}" ]] || return 0
    isUnderRealHome "${ROOT}" && return 0
    rm -rf "${ROOT}"
}

# shellcheck disable=SC2329 # trap 으로 부른다
onExit() {
    local status=$?

    [[ -z "${LOCK_SLEEPER}" ]] || kill "${LOCK_SLEEPER}" 2>/dev/null || true

    if [[ -z "${FINISHED}" && -n "${ROOT}" ]]; then
        say ""
        say "틀이 중간에 멈췄습니다 (rc ${status}). 시험 루트를 남깁니다: ${ROOT}"
        return 0
    fi

    if [[ -n "${KEEP}" ]]; then
        say "시험 루트를 남김: ${ROOT}"
        return 0
    fi

    removeRoot
}

#--------------------------------------------------------------------------
# 실제 장비 지문 — 읽기 전용 명령만. 키체인 항목 이름 목록은 승인 창 없이 읽는 방법이 없어 뺀다
#--------------------------------------------------------------------------

# git 비공개 필터 (claude-settings-clean.sh) 가 실제 보관 파일을 다시 쓰지 않게 필터를 cat 으로 바꾸고, 색인도 다시 쓰지 않는다
readGit() {
    git --no-optional-locks -c filter.claude-private.clean=cat -c filter.claude-private.smudge=cat \
        -c filter.claude-private.required=false -c core.fsmonitor=false "$@" 2>/dev/null
}

hashFiles() {
    local file tilde="~"

    for file in "$@"; do
        if [[ -f "${file}" ]]; then
            printf '%s %s\n' "$(shasum <"${file}" | cut -c1-12)" "${file/#${REAL_HOME}/${tilde}}"
        else
            printf 'none %s\n' "${file/#${REAL_HOME}/${tilde}}"
        fi
    done
}

# 떠 있는 실제 Claude 세션이 마켓플레이스 자동 갱신 확인 때마다 lastUpdated 를 고쳐 쓰므로 시각 칸을 빼고 해시한다
hashJsonWithoutTimes() {
    local file tilde="~"

    for file in "$@"; do
        if [[ -f "${file}" ]]; then
            printf '%s %s (시각 칸 제외)\n' \
                "$(jq -S 'walk(if type == "object" then del(.lastUpdated, .installedAt) else . end)' "${file}" 2>/dev/null | shasum | cut -c1-12)" \
                "${file/#${REAL_HOME}/${tilde}}"
        else
            printf 'none %s\n' "${file/#${REAL_HOME}/${tilde}}"
        fi
    done
}

treeHash() {
    [[ -d "$1" ]] || { say "none"; return 0; }
    (cd "$1" && find . -type f | LC_ALL=C sort | while IFS= read -r file; do printf '%s %s\n' "$(shasum <"${file}" | cut -c1-12)" "${file}"; done) | shasum | cut -c1-12
}

realFingerprint() {
    local home="${REAL_HOME}" dotfiles="${REAL_HOME}/.dotfiles" gitDir

    say "## launchctl list 의 com.socoolbear.* 라벨 (PID · 상태 칸 제외)"
    /bin/launchctl list 2>/dev/null | awk '$3 ~ /^com\.socoolbear\./ { print $3 }' | LC_ALL=C sort
    say "## ~/Library/LaunchAgents 목록"
    ls -1A "${home}/Library/LaunchAgents" 2>/dev/null | LC_ALL=C sort
    say "## com.socoolbear.*.plist 해시"
    hashFiles "${home}"/Library/LaunchAgents/com.socoolbear.*.plist
    say "## 플러그인 설치 · 마켓플레이스 기록"
    hashJsonWithoutTimes "${home}/.claude/plugins/installed_plugins.json" "${home}/.claude/plugins/known_marketplaces.json"
    say "## ~/.claude/settings.json"
    printf 'link %s\n' "$(readlink "${home}/.claude/settings.json" 2>/dev/null || echo '(링크 아님)')"
    hashFiles "${home}/.claude/settings.json"
    say "## ~/.dotfiles"
    readGit -C "${dotfiles}" rev-parse HEAD || echo "(HEAD 없음)"
    readGit -C "${dotfiles}" symbolic-ref --quiet --short HEAD || echo "(detached)"
    readGit -C "${dotfiles}" status --porcelain || true
    gitDir=$(readGit -C "${dotfiles}" rev-parse --path-format=absolute --git-common-dir || true)
    hashFiles "${gitDir:-/nonexistent}/config"
    say "## ~/.claude.json mcpServers"
    jq -S '.mcpServers // {}' "${home}/.claude.json" 2>/dev/null | shasum | cut -c1-12
    say "## ~/.cc-safety-net/policy.json"
    hashFiles "${home}/.cc-safety-net/policy.json"
    say "## ~/.claude/rules/workstyle"
    treeHash "${home}/.claude/rules/workstyle"
    say "## ~/.ssh/known_hosts"
    hashFiles "${home}/.ssh/known_hosts"
    say "## mise 신뢰 목록 (앞 사고의 mise trust)"
    ls -1A "${home}/.local/state/mise/trusted-configs" 2>/dev/null | LC_ALL=C sort
}

takeRealFingerprint() {
    (set +e; realFingerprint) >"$1" 2>/dev/null || true
}

#--------------------------------------------------------------------------
# 가짜 명령 · claude · node
#--------------------------------------------------------------------------

writeFakeCommand() {
    cat >"${LIB}/fake" <<'EOF'
#!/bin/bash
# 격리 시험의 가짜 명령 — 부른 것을 시험 세계의 calls.log 에 적고 정해진 종료 코드로 끝낸다
name=$(basename "$0")
world="${FAKE_WORLD:-$(dirname "${HOME:-/nonexistent}")}"
launchd="${world}/launchd"

printf '%s\t%s\t%s\n' "$(date +%H:%M:%S)" "${name}" "$*" >>"${world}/calls.log" 2>/dev/null

isLoaded() {
    [[ -e "${launchd}/$1" ]]
}

fakeLaunchctl() {
    local label

    case "${1:-}" in
        bootstrap)
            label=$(basename "${3:-}" .plist)
            if isLoaded "${label}"; then
                echo "Bootstrap failed: 5: Input/output error" >&2
                exit 5
            fi
            mkdir -p "${launchd}" && cp "${3}" "${launchd}/${label}"
            exit 0
            ;;
        bootout)
            label=${2##*/}
            isLoaded "${label}" || { echo "Boot-out failed: 3: No such process" >&2; exit 3; }
            rm -f "${launchd}/${label}"
            exit 0
            ;;
        print)
            label=${2##*/}
            isLoaded "${label}" || { echo "Could not find service \"${label}\"" >&2; exit 113; }
            printf '%s = {\n\tstate = not running\n}\n' "${2}"
            exit 0
            ;;
        list)
            if [[ -n "${2:-}" ]]; then
                isLoaded "${2}" || { echo "Could not find service \"${2}\" in domain for port" >&2; exit 113; }
                printf '{\n\t"Label" = "%s";\n};\n' "${2}"
                exit 0
            fi
            printf 'PID\tStatus\tLabel\n'
            for label in "${launchd}"/*; do
                [[ -e "${label}" ]] && printf -- '-\t0\t%s\n' "$(basename "${label}")"
            done
            exit 0
            ;;
    esac

    exit 0
}

case "${name}" in
    launchctl) fakeLaunchctl "$@" ;;
    # rc 0 이면 claude 가 출력을 자격 증명으로 읽는다
    security) exit 44 ;;
    ssh) echo "ssh: 격리 시험에서 막음" >&2; exit 255 ;;
    curl | wget)
        printf '%s %s\n' "${name}" "$*" >>"${world}/unexpected.log"
        echo "${name}: 격리 시험에서 막음 (예상 밖 내려받기)" >&2
        exit 1
        ;;
    defaults) [[ "${1:-}" == read ]] && exit 1; exit 0 ;;
    sudo | op | gh | brew | tmux) exit 1 ;;
    *) exit 0 ;;
esac
EOF
    chmod 755 "${LIB}/fake"
}

# N번째 맞는 claude 호출만 실패시키는 래퍼 (O5). FAKE_FAIL_GLOB 에 맞는 호출을 세어 FAKE_FAIL_NTH 번째만 실패
writeFailingClaude() {
    cat >"${BIN_FAIL}/claude" <<EOF
#!/bin/bash
args="\$*"
world="\${FAKE_WORLD:?}"

# shellcheck disable=SC2254 # 패턴으로 쓴다
case "\${args}" in
    \${FAKE_FAIL_GLOB:-__없음__})
        count=\$(( \$(cat "\${world}/fail-counter" 2>/dev/null || echo 0) + 1 ))
        echo "\${count}" >"\${world}/fail-counter"
        if [[ "\${count}" == "\${FAKE_FAIL_NTH:-1}" ]]; then
            printf '%s\tclaude-fail\t%s\n' "\$(date +%H:%M:%S)" "\${args}" >>"\${world}/calls.log"
            echo "격리 시험: 일부러 실패시킨 호출 — claude \${args}" >&2
            exit 1
        fi
        ;;
esac

exec "${CLAUDE_BIN}" "\$@"
EOF
    chmod 755 "${BIN_FAIL}/claude"
}

makeBin() {
    local name

    CLAUDE_BIN="${HARNESS_TEST_CLAUDE:-$(command -v claude 2>/dev/null || true)}"
    [[ -n "${CLAUDE_BIN}" ]] || die "claude 실행 파일을 찾지 못했습니다 (HARNESS_TEST_CLAUDE 로 지정)"
    CLAUDE_BIN=$(readlink -f "${CLAUDE_BIN}")
    NODE_BIN="${HARNESS_TEST_NODE:-$(node -p process.execPath 2>/dev/null || true)}"
    [[ -x "${NODE_BIN}" ]] || die "node 실행 파일을 찾지 못했습니다 (HARNESS_TEST_NODE 로 지정)"

    writeFakeCommand

    # pbcopy — go 가 결과 요약을 넣는다. 실제 클립보드를 건드리지 않게 가짜로
    for name in launchctl defaults osascript sudo security ssh op brew chsh killall open mise gh curl wget tmux pbcopy; do
        ln -s "${LIB}/fake" "${BIN}/${name}"
        ln -s "${LIB}/fake" "${BIN_NONODE}/${name}"
    done

    ln -s "${CLAUDE_BIN}" "${BIN}/claude"
    ln -s "${CLAUDE_BIN}" "${BIN_NONODE}/claude"
    ln -s "${NODE_BIN}" "${BIN}/node"
    writeFailingClaude
    say "claude: ${CLAUDE_BIN} ($("${CLAUDE_BIN}" --version 2>/dev/null | head -1))" >>"${ROOT}/facts.txt"
}

#--------------------------------------------------------------------------
# 격리 환경 — 틀의 모든 실행이 inSandbox 를 거친다
#--------------------------------------------------------------------------

# 인자: 돌릴 원격 폴더 — git 설정을 환경 변수로 (개인 저장소 → 그 폴더, 나머지 ssh → https, 자격 증명 도우미 끔)
buildGitEnv() {
    local remotes=$1
    local pairs=(
        "url.file://${remotes}/.insteadOf" "https://github.com/socoolbear/"
        "url.file://${remotes}/.insteadOf" "git@github.com:socoolbear/"
        "url.file://${remotes}/.insteadOf" "ssh://git@github.com/socoolbear/"
        "url.https://github.com/.insteadOf" "git@github.com:"
        "url.https://github.com/.insteadOf" "ssh://git@github.com/"
        "credential.helper" ""
        "credential.https://github.com.helper" ""
        "credential.https://gist.github.com.helper" ""
    )
    local count=$(( ${#pairs[@]} / 2 ))
    local i=0

    printf 'GIT_CONFIG_COUNT=%s\n' "${count}"

    while (( i < count )); do
        printf 'GIT_CONFIG_KEY_%s=%s\n' "${i}" "${pairs[$(( i * 2 ))]}"
        printf 'GIT_CONFIG_VALUE_%s=%s\n' "${i}" "${pairs[$(( i * 2 + 1 ))]}"
        i=$(( i + 1 ))
    done
}

loadGitEnv() {
    local line

    while IFS= read -r line; do
        GIT_ENV+=("${line}")
    done < <(buildGitEnv "${W}/remotes")

    while IFS= read -r line; do
        BROKEN_GIT_ENV+=("${line}")
    done < <(buildGitEnv "${W}/remotes-missing")
}

assertSandboxHome() {
    local home=$1

    [[ -n "${ROOT}" && -f "${ROOT}/${MARKER}" ]] || die "시험 루트 표식이 없다 — 격리 밖에서 돌리지 않는다"
    [[ "${home}" == "${ROOT}/"* ]] || die "HOME (${home}) 이 시험 루트 아래가 아니다 — 돌리지 않는다"
    isUnderRealHome "${home}" && die "HOME (${home}) 이 실제 홈 아래다 — 돌리지 않는다"
    return 0
}

# 인자: [이름=값...] 명령... — 시험 세계의 홈으로 env -i 환경을 만들어 돌린다 (RUN_TIMEOUT 초 제한).
# PATH= 는 시험 루트 아래로 시작해야 하고, HOME · CLAUDE_CONFIG_DIR 은 바꿀 수 없다. BROKEN_REMOTES=1 은 원격을 못 찾게 돌린다
inSandbox() {
    local home="${W}/home"
    local path="${BIN}:${SYS_PATH}"
    local extra=()
    local gitEnv=("${GIT_ENV[@]}")

    while (( $# > 0 )) && [[ "$1" == [A-Z]*=* ]]; do
        case "$1" in
            HOME=* | CLAUDE_CONFIG_DIR=*) die "inSandbox 에 $1 를 넘길 수 없다" ;;
            PATH=*) path=${1#PATH=} ;;
            BROKEN_REMOTES=1) gitEnv=("${BROKEN_GIT_ENV[@]}") ;;
            *) extra+=("$1") ;;
        esac

        shift
    done

    assertSandboxHome "${home}"
    [[ "${path}" == "${ROOT}/"* ]] || die "PATH 가 시험 루트의 bin 으로 시작하지 않는다: ${path}"

    /usr/bin/perl -e 'alarm shift @ARGV; exec @ARGV or die "exec: $!"' "${RUN_TIMEOUT}" \
        /usr/bin/env -i \
        HOME="${home}" \
        USER="${USER:-tester}" \
        LOGNAME="${USER:-tester}" \
        LANG=en_US.UTF-8 \
        SHELL=/bin/zsh \
        TERM=dumb \
        PATH="${path}" \
        TMPDIR="${W}/tmp" \
        CLAUDE_CONFIG_DIR="${home}/.claude" \
        HARNESS_RESET_HOST=testhost \
        CLAUDE_CODE_PLUGIN_PREFER_HTTPS=1 \
        GIT_SSH_COMMAND="${BIN}/ssh" \
        GIT_TERMINAL_PROMPT=0 \
        DISABLE_AUTOUPDATER=1 \
        FAKE_WORLD="${W}" \
        "${gitEnv[@]}" \
        ${extra[@]+"${extra[@]}"} \
        "$@"
}

# 인자: git 인자... — 시험 세계에서 git (사용자 설정 없이)
sbGit() {
    inSandbox GIT_CONFIG_GLOBAL=/dev/null git "$@"
}

# 인자: 이름, 스크립트 파일 인자... — lib/<이름>.sh 를 격리 환경에서 홈을 작업 폴더로 돌린다. 출력은 logs/<시나리오>-<이름>.log
runLib() {
    local name=$1
    shift

    inSandbox ${HR_EXTRA[@]+"${HR_EXTRA[@]}"} /bin/bash -c 'cd "${HOME}" && exec /bin/bash "$@"' bash "${LIB}/${name}.sh" "$@" \
        </dev/null >>"${LOGS}/${SC:-밑바탕}-${name}.log" 2>&1
}

#--------------------------------------------------------------------------
# 스냅샷 — 시험 세계 <루트>/w 를 폴더째 복제해 두고 되살린다
#--------------------------------------------------------------------------

cloneTree() {
    if cp -cRp "$1" "$2" 2>/dev/null; then
        return 0
    fi

    [[ ! -e "$2" ]] || removeInRoot "$2"
    cp -Rp "$1" "$2"
}

hasSnap() {
    [[ -d "${SNAP}/$1" ]]
}

saveSnap() {
    [[ ! -e "${SNAP}/$1" ]] || removeInRoot "${SNAP}/$1"
    cloneTree "${W}" "${SNAP}/$1"
}

# 지금 세계는 runs/ 로 옮겨 둔다 (살펴보기용 — 절대 경로 링크는 끊긴다)
restoreSnap() {
    local name=$1
    local seq

    hasSnap "${name}" || die "스냅샷이 없다: ${name}"

    if [[ -e "${W}" ]]; then
        seq=$(ls -1 "${RUNS}" | wc -l | tr -d ' ')
        mv "${W}" "${RUNS}/$(printf '%02d' "${seq}")-${SC:-밑바탕}"
    fi

    cloneTree "${SNAP}/${name}" "${W}"
    : >"${W}/calls.log"
    rm -f "${W}/unexpected.log" "${W}/fail-counter"
}

#--------------------------------------------------------------------------
# 상태 지문 (멱등 · dry-run 확인용) — 홈의 파일 목록 · 링크 대상 · 내용 해시 · 설치 기록 · settings (로그 · 시각 · 캐시 · git 내부 제외)
#--------------------------------------------------------------------------

writeStateFingerprint() {
    cat >"${LIB}/state-fp.sh" <<'EOF'
set -uo pipefail
claudeDir="${CLAUDE_CONFIG_DIR}"

find . \( -path ./.dotfiles/.git -o -path ./code/workspace/.git -o -path ./.claude/plugins/cache \
    -o -path ./.claude/plugins/marketplaces -o -path ./.claude/projects -o -path ./.claude/statsig \
    -o -path ./.claude/todos -o -path ./.claude/shell-snapshots -o -path ./.claude/debug \
    -o -path ./.claude/telemetry -o -path ./.claude/session-env -o -path ./.claude/file-history \
    -o -path ./.claude/backups -o -path ./.claude/cache -o -path ./.local/state/harness-reset \
    -o -path ./.oh-my-zsh -o -path ./.config/tmux/.tmux -o -path ./.cache \
    -o -path './.claude/.claude.json*' -o -path ./Library/Caches -o -path ./backup_dotfiles \) -prune -o -print \
    | LC_ALL=C sort | while IFS= read -r path; do
        if [[ -L "${path}" ]]; then
            printf 'L %s -> %s\n' "${path}" "$(readlink "${path}")"
        elif [[ -d "${path}" ]]; then
            # 폴더 줄은 뺀다 — 사전 점검의 claude · python3 가 빈 ~/.claude · ~/Library 를 만든다. 지운 폴더는 따로 확인한다
            continue
        else
            case "${path}" in
                ./.claude/.claude.json* | ./.claude/plugins/*.json | *.log | *cache* | ./.local/state/dotfiles-update/*)
                    printf 'F %s\n' "${path}"
                    ;;
                *)
                    printf 'F %s %s\n' "${path}" "$(shasum <"${path}" | cut -c1-12)"
                    ;;
            esac
        fi
    done

# 설치 커밋 (gitCommitSha) 도 뺀다 — 판이 같으면 apply 는 다시 깔지 않아, 같은 내용이 옛 커밋 · 새 커밋 어느 쪽으로든 남는다.
# 남길 플러그인이 지금 판인지는 apply 의 8단계 확인 (rc) 이 본다
echo "## 설치 기록 (시각 · 설치 커밋 제외)"
jq -S '.plugins | map_values(map(del(.installedAt, .lastUpdated, .gitCommitSha)))' "${claudeDir}/plugins/installed_plugins.json" 2>/dev/null
echo "## 마켓플레이스 (시각 제외)"
jq -S 'map_values(del(.lastUpdated))' "${claudeDir}/plugins/known_marketplaces.json" 2>/dev/null
echo "## MCP"
# .claude.json 이 없으면 (claude 를 아직 안 부른 홈) MCP 없음과 같게 {}
jq -S '.mcpServers // {}' "${claudeDir}/.claude.json" 2>/dev/null || echo '{}'
echo "## 개인 마켓플레이스 사본 HEAD (외부 마켓플레이스는 GitHub 가 움직여 이름만)"
for dir in "${claudeDir}"/plugins/marketplaces/*/; do
    [[ -d "${dir}" ]] || continue
    name=$(basename "${dir}")
    [[ "${name}" == socoolbear-cc-marketplace ]] && name="${name} $(git -C "${dir}" rev-parse HEAD 2>/dev/null)"
    printf '%s\n' "${name}"
done
echo "## dotfiles"
git -C .dotfiles rev-parse HEAD 2>/dev/null
git -C .dotfiles symbolic-ref --quiet --short HEAD 2>/dev/null || echo "(detached)"
git -C .dotfiles status --porcelain 2>/dev/null
echo "## 회사 workspace"
git -C code/workspace rev-parse HEAD 2>/dev/null || echo "(없음)"
echo "## 가짜 launchd"
ls -1 "${FAKE_WORLD}/launchd" 2>/dev/null
EOF
}

# 인자: 출력 파일
stateFp() {
    inSandbox /bin/bash -c 'cd "${HOME}" && exec /bin/bash "$0"' "${LIB}/state-fp.sh" >"$1" 2>/dev/null || true
}

#--------------------------------------------------------------------------
# 결과 기록
#--------------------------------------------------------------------------

# 인자: 종류 (rc · ok · fail · note), 내용
record() {
    printf '%s\t%s\t%s\n' "${SC:-밑바탕}" "$1" "$2" >>"${RESULTS}"
}

fact() {
    printf -- '- %s\n' "$*" >>"${ROOT}/facts.txt"
}

# 인자: 설명, 명령... — 명령이 참이면 통과. 실패하면 CHECK_DETAIL 을 덧붙인다
check() {
    local label=$1
    shift

    CHECK_DETAIL=""

    if "$@" >/dev/null 2>&1; then
        record ok "${label}"
        return 0
    fi

    record fail "${label}${CHECK_DETAIL:+ — ${CHECK_DETAIL}}"
}

# 인자: 설명, 원하는 rc
checkRc() {
    if [[ "${LAST_RC}" == "$2" ]]; then
        record ok "$1 (rc ${LAST_RC})"
        return 0
    fi

    record fail "$1 — rc ${LAST_RC} (원함 $2)${LAST_LOG:+ · $(lastErrorLine)}"
}

checkRcNonZero() {
    if [[ "${LAST_RC}" != 0 ]]; then
        record ok "$1 (rc ${LAST_RC})"
        return 0
    fi

    record fail "$1 — rc 0 (실패해야 함)"
}

# 로그의 마지막 오류 줄 (x · ERROR · unbound) 하나
lastErrorLine() {
    grep -E '^ *x |✘|ERROR|unbound variable|error:|Error:' "${LAST_LOG}" 2>/dev/null | tail -1 | cut -c1-200
}

# 인자: 설명, 파일 A, 파일 B — 같으면 통과, 다르면 다른 줄 앞부분
checkSameFp() {
    local diffs

    if cmp -s "$2" "$3"; then
        record ok "$1"
        return 0
    fi

    diffs=$(diff "$2" "$3" | grep -E '^[<>]' | head -6 | tr '\n' ' ' | cut -c1-400 || true)
    record fail "$1 — 다름: ${diffs}"
}

# 인자: 정규식, 설명 — 로그에 있으면 note 로 남긴다 (설계의 결함 번호와 맞추어 보기)
noteIfLogged() {
    grep -qE "$1" "${LAST_LOG}" 2>/dev/null || return 0
    record note "$2: $(grep -E "$1" "${LAST_LOG}" | head -1 | sed 's/^ *//' | cut -c1-160)"
}

#--------------------------------------------------------------------------
# 시험 대상 스크립트의 목록 읽기 · 실행
#--------------------------------------------------------------------------

# 인자: 배열 이름 — harness-reset.sh 의 배열을 시험 홈 기준으로 펼친다
listArray() {
    local name=$1
    local block

    block=$(awk -v name="${name}" 'index($0, name "=(") == 1 { on = 1 } on { print } on && /^\)/ { exit }' "${HR_SOURCE}")
    [[ -n "${block}" ]] || die "${HR_SOURCE} 에 ${name} 배열이 없다"

    (
        # shellcheck disable=SC2034 # eval 한 배열이 쓴다
        HOME="${W}/home"
        # shellcheck disable=SC2034
        CLAUDE_DIR="${HOME}/.claude"
        # shellcheck disable=SC2034
        DOTFILES_DIR="${HOME}/.dotfiles"
        # shellcheck disable=SC2034
        WORKSPACE_DIR="${HOME}/code/workspace"
        # shellcheck disable=SC2034
        PRIVATE_CONFIG_DIR="${HOME}/.config/claude"
        # shellcheck disable=SC2034
        RESTORED_CONFIG_DIR="${HOME}/.local/state/harness-reset/private-config"
        eval "${block}"
        eval "printf '%s\n' \"\${${name}[@]}\""
    )
}

loadArrays() {
    local name line

    for name in KEEP_PLUGINS REMOVE_PLUGINS REMOVE_MARKETPLACES REMOVE_MCP REMOVE_PATHS REMOVE_LINKS; do
        while IFS= read -r line; do
            eval "${name}+=(\"\${line}\")"
        done < <(listArray "${name}")
    done
}

# 인자: 원격 dotfiles 브랜치 — 실제 장비의 한 줄 명령처럼 fetch 한 뒤 그 브랜치의 스크립트를 꺼낸다
fetchScript() {
    local ref=$1

    if inSandbox /bin/bash -c 'git -C "${HOME}/.dotfiles" fetch -q --tags origin && git -C "${HOME}/.dotfiles" show "origin/$0:scripts/harness-reset.sh" >"${TMPDIR}/hr.sh"' "${ref}" \
        >>"${LOGS}/${SC}-fetch.log" 2>&1; then
        return 0
    fi

    record fail "원격 ${ref} 에서 스크립트를 꺼내지 못함 (${LOGS}/${SC}-fetch.log)"
    return 1
}

# 인자: 단계 이름, harness-reset.sh 인자... — 표준입력은 터미널이 아니다. rc 는 LAST_RC, 출력은 LAST_LOG
runHr() {
    local step=$1
    shift

    LAST_LOG="${LOGS}/${SC}-${step}.log"
    set +e
    inSandbox ${HR_EXTRA[@]+"${HR_EXTRA[@]}"} /bin/bash -c 'cd "${HOME}" && exec /bin/bash "$0" "$@"' "${W}/tmp/hr.sh" "$@" \
        </dev/null >"${LAST_LOG}" 2>&1
    LAST_RC=$?
    set -e
    record rc "${step}=${LAST_RC}"
}

# 인자: 단계 이름, ref ("" = 없음), 덧붙일 인자... — --dry-run 이 아니면 --yes 를 붙인다 (스크립트가 알 때만)
runApply() {
    local step=$1
    local ref=$2
    shift 2

    local args=(apply)
    [[ -z "${ref}" ]] || args+=(--ref "${ref}")
    args+=("$@")

    if [[ " $* " != *" --dry-run "* ]]; then
        args+=(${YES_ARGS[@]+"${YES_ARGS[@]}"})
    fi

    runHr "${step}" "${args[@]}"
}

# 시험 홈의 이 장비 archive (rollback 용)
archivePath() {
    local archives=("${W}"/home/backup_dotfiles/harness-*-testhost.tar.gz)

    [[ -f "${archives[0]}" ]] || return 1
    printf '%s\n' "${archives[0]}"
}

runRollback() {
    local archive

    if ! archive=$(archivePath); then
        LAST_RC=99
        record fail "rollback 할 archive 가 없다"
        return 0
    fi

    runHr "$1" rollback "${archive}"
}

#--------------------------------------------------------------------------
# 확인 함수 — 시험 홈 기준. git 은 sbGit 으로
#--------------------------------------------------------------------------

installedFile() {
    printf '%s\n' "${W}/home/.claude/plugins/installed_plugins.json"
}

knownFile() {
    printf '%s\n' "${W}/home/.claude/plugins/known_marketplaces.json"
}

hasUserInstall() {
    jq -e --arg id "$1" '[.plugins[$id][]? | select(.scope == "user")] | length > 0' "$(installedFile)"
}

hasProjectInstall() {
    jq -e --arg id "$1" '[.plugins[$id][]? | select(.scope != "user")] | length > 0' "$(installedFile)"
}

isMarketplaceKnown() {
    jq -e --arg name "$1" 'has($name)' "$(knownFile)"
}

isMcpPresent() {
    jq -e --arg name "$1" '(.mcpServers // {}) | has($name)' "${W}/home/.claude/.claude.json"
}

marketplaceLocation() {
    jq -r --arg name "$1" '.[$name].installLocation // empty' "$(knownFile)" 2>/dev/null
}

# 인자: 원하는 ref ("" = 없음)
marketplaceRefIs() {
    local have

    have=$(jq -r --arg name "${MARKETPLACE}" 'if has($name) then (.[$name].source.ref // "") else "-" end' "$(knownFile)")
    CHECK_DETAIL="지금 '${have}'"
    [[ "${have}" == "$1" ]]
}

# 인자: bare 원격의 브랜치 — 등록된 개인 마켓플레이스 사본의 HEAD 가 같은가
marketplaceHeadIs() {
    local location have want

    location=$(marketplaceLocation "${MARKETPLACE}")
    have=$(sbGit -C "${location:-/nonexistent}" rev-parse HEAD 2>/dev/null || echo "?")
    want=$(sbGit -C "${W}/remotes/cc-marketplace.git" rev-parse "refs/heads/$1" 2>/dev/null || echo "??")
    CHECK_DETAIL="사본 ${have:0:9} · 원격 $1 ${want:0:9}"
    [[ "${have}" == "${want}" ]]
}

# 인자: 링크, 가리켜야 할 곳
linkIs() {
    CHECK_DETAIL="지금 $(readlink "$1" 2>/dev/null || echo '(링크 아님)')"
    [[ -L "$1" && "$(readlink "$1")" == "$2" ]]
}

launchdAllLoaded() {
    local plist label missing=()

    for plist in "${W}"/home/.dotfiles/launchd/*.plist; do
        label=$(basename "${plist}" .plist)
        [[ -e "${W}/launchd/${label}" ]] || missing+=("${label}")
    done

    CHECK_DETAIL="없음: ${missing[*]:-}"
    (( ${#missing[@]} == 0 ))
}

dotfilesClean() {
    local dirty

    dirty=$(sbGit -C "${W}/home/.dotfiles" status --porcelain 2>&1 || echo "(status 실패)")
    CHECK_DETAIL=$(tr '\n' ' ' <<<"${dirty}" | cut -c1-200)
    [[ -z "${dirty}" ]]
}

dotfilesBranchIs() {
    local branch

    branch=$(sbGit -C "${W}/home/.dotfiles" symbolic-ref --quiet --short HEAD 2>/dev/null || echo "(detached)")
    CHECK_DETAIL="지금 ${branch}"
    [[ "${branch}" == "$1" ]]
}

dotfilesAtRemote() {
    local have want

    have=$(sbGit -C "${W}/home/.dotfiles" rev-parse HEAD 2>/dev/null || echo "?")
    want=$(sbGit -C "${W}/remotes/dotfiles.git" rev-parse "$1" 2>/dev/null || echo "??")
    CHECK_DETAIL="HEAD ${have:0:9} · 원격 $1 ${want:0:9}"
    [[ "${have}" == "${want}" ]]
}

machineCheckClean() {
    local log="${LOGS}/${SC}-machine.log"

    inSandbox /bin/bash -c 'MACHINE_HOME="${HOME}" DOTFILES="${HOME}/.dotfiles" exec /bin/bash "${HOME}/.dotfiles/.claude/skills/dotfiles-doctor/scripts/machine.sh"' \
        >"${log}" 2>&1 || true
    CHECK_DETAIL=$(grep -E '^\[FAIL\]' "${log}" | head -3 | tr '\n' ' ' | cut -c1-300)
    grep -qx 'FAIL 0건' "${log}"
}

# 인자: 플러그인 id — 설치된 판이 마켓플레이스 사본의 지금 판인가 (버전, 없으면 커밋)
pluginIsCurrent() {
    local id=$1
    local name=${1%@*}
    local location expected installed

    location=$(marketplaceLocation "${MARKETPLACE}")
    expected=$(jq -r '.version // empty' "${location}/plugins/${name}/.claude-plugin/plugin.json" 2>/dev/null || true)
    [[ -n "${expected}" ]] || expected=$(jq -r --arg name "${name}" '.plugins[] | select(.name == $name) | .version // empty' "${location}/.claude-plugin/marketplace.json" 2>/dev/null || true)

    if [[ -n "${expected}" ]]; then
        installed=$(jq -r --arg id "${id}" '[.plugins[$id][]? | select(.scope == "user")] | last | .version // empty' "$(installedFile)")
    else
        expected=$(sbGit -C "${location}" rev-parse HEAD 2>/dev/null || true)
        installed=$(jq -r --arg id "${id}" '[.plugins[$id][]? | select(.scope == "user")] | last | .gitCommitSha // empty' "$(installedFile)")
    fi

    CHECK_DETAIL="설치 ${installed:0:12} · 사본 ${expected:0:12}"
    [[ -n "${expected}" && "${installed}" == "${expected}" ]]
}

noUnexpectedDownload() {
    CHECK_DETAIL=$(head -2 "${W}/unexpected.log" 2>/dev/null | tr '\n' ' ')
    [[ ! -s "${W}/unexpected.log" ]]
}

noLock() {
    [[ ! -e "${W}/home/.local/state/dotfiles-update/lock" ]]
}

# 모든 apply 뒤 공통 확인. 인자: 개인 마켓플레이스의 원하는 ref ("" = 없음)
checkCommon() {
    local want=$1
    local home="${W}/home"
    local id

    for id in "${KEEP_PLUGINS[@]}"; do
        check "남길 플러그인 사용자 범위: ${id}" hasUserInstall "${id}"
    done

    check "개인 마켓플레이스 ref '${want:-없음}'" marketplaceRefIs "${want}"
    check "개인 마켓플레이스 사본 = 원격 ${want:-main}" marketplaceHeadIs "${want:-main}"
    check "rules/workstyle/core.md 있음" test -f "${home}/.claude/rules/workstyle/core.md"
    check "settings.json → dotfiles" linkIs "${home}/.claude/settings.json" "${home}/.dotfiles/claude/settings.json"
    check "~/.local/bin/fable 링크" linkIs "${home}/.local/bin/fable" "${home}/.dotfiles/scripts/fable-pause.sh"
    check "~/.zshenv 링크" linkIs "${home}/.zshenv" "${home}/.dotfiles/zsh/zshenv"
    check "가짜 launchctl 에 예약 작업 모두 등록" launchdAllLoaded
    check "dotfiles 깨끗함" dotfilesClean
    check "자동 갱신 잠금 풀림" noLock
    check "장비 점검 FAIL 0" machineCheckClean
}

# 걷어낼 것 모두 없음 (O1 · M 묶음)
checkRemoved() {
    local home="${W}/home"
    local id name path entry

    for id in "${REMOVE_PLUGINS[@]}"; do
        check "걷어낸 플러그인 (사용자 범위): ${id}" bash -c '! jq -e --arg id "$1" "[.plugins[\$id][]? | select(.scope == \"user\")] | length > 0" "$2"' bash "${id}" "$(installedFile)"
    done

    for name in "${REMOVE_MARKETPLACES[@]}"; do
        check "걷어낸 마켓플레이스: ${name}" bash -c '! jq -e --arg name "$1" "has(\$name)" "$2"' bash "${name}" "$(knownFile)"
    done

    for name in "${REMOVE_MCP[@]}"; do
        check "걷어낸 MCP: ${name}" bash -c '! jq -e --arg name "$1" "(.mcpServers // {}) | has(\$name)" "$2"' bash "${name}" "${home}/.claude/.claude.json"
    done

    for path in "${REMOVE_PATHS[@]}"; do
        check "지운 경로: ${path#"${home}"/}" bash -c '[[ ! -e "$1" && ! -L "$1" ]]' bash "${path}"
    done

    for entry in "${REMOVE_LINKS[@]}"; do
        check "지운 링크: ${entry%%|*}" bash -c '[[ ! -L "$1" ]]' bash "${entry%%|*}"
    done

    check "옛 규칙 폴더 ~/.claude/workstyle 없음" bash -c '[[ ! -e "$1" && ! -L "$1" ]]' bash "${home}/.claude/workstyle"
}

#--------------------------------------------------------------------------
# 시험 세계 만들기 — bare 원격 · 빈 홈 (밑바탕 base)
#--------------------------------------------------------------------------

# 인자: 저장소, 원격 기본 브랜치 ref — 시험 세계의 옛 기본 브랜치 커밋. 원격 기본 브랜치가 이미 지금 HEAD 를 품었으면 (병합 뒤)
# 걷어내기 전 태그의 커밋 (병합 전 옛 기본 브랜치의 끝과 같다)
oldDefaultCommit() {
    local repo=$1
    local ref=$2

    if readGit -C "${repo}" merge-base --is-ancestor HEAD "${ref}"; then
        readGit -C "${repo}" rev-parse "refs/tags/${TAG}^{commit}"
        return 0
    fi

    readGit -C "${repo}" rev-parse "${ref}"
}

buildRemotes() {
    local remotes="${W}/remotes"
    local ccSrc="${CC_MARKETPLACE_SRC:-$(dirname "${REPO}")/cc-marketplace}"
    local have oldMaster oldMain

    [[ -d "${ccSrc}" ]] || die "cc-marketplace 체크아웃이 없습니다: ${ccSrc} (CC_MARKETPLACE_SRC 로 지정)"
    oldMaster=$(oldDefaultCommit "${REPO}" refs/remotes/origin/master) || die "dotfiles 의 옛 master 커밋을 찾지 못했다"
    oldMain=$(oldDefaultCommit "${ccSrc}" refs/remotes/origin/main) || die "cc-marketplace 의 옛 main 커밋을 찾지 못했다"

    # 시험할 판은 bare 원격의 harness-reset 브랜치로 둔다 (병합 전 흉내 · 병합 흉내의 출발점 — 실제 브랜치 이름과 무관)
    sbGit init -q --bare "${remotes}/dotfiles.git"
    sbGit -C "${remotes}/dotfiles.git" fetch -q --no-tags "${REPO}" \
        "+HEAD:refs/heads/harness-reset" "+${oldMaster}:refs/heads/master" "+refs/tags/${TAG}:refs/tags/${TAG}"
    sbGit -C "${remotes}/dotfiles.git" symbolic-ref HEAD refs/heads/master
    have=$(sbGit -C "${remotes}/dotfiles.git" rev-parse refs/heads/harness-reset)
    [[ "${have}" == "${HEAD_SHA}" ]] || die "bare dotfiles 의 harness-reset (${have}) 이 시험할 HEAD (${HEAD_SHA}) 가 아니다"

    sbGit init -q --bare "${remotes}/cc-marketplace.git"
    sbGit -C "${remotes}/cc-marketplace.git" fetch -q --no-tags "${ccSrc}" \
        "+HEAD:refs/heads/harness-reset" "+${oldMain}:refs/heads/main" "+refs/tags/${TAG}:refs/tags/${TAG}"
    sbGit -C "${remotes}/cc-marketplace.git" symbolic-ref HEAD refs/heads/main

    fact "bare 원격: dotfiles harness-reset=$(shortRef dotfiles harness-reset) master=$(shortRef dotfiles master) · cc-marketplace harness-reset=$(shortRef cc-marketplace harness-reset) main=$(shortRef cc-marketplace main) (출처 ${ccSrc})"
}

shortRef() {
    sbGit -C "${W}/remotes/$1.git" rev-parse --short "refs/heads/$2" 2>/dev/null || echo "?"
}

buildBase() {
    say "== 밑바탕: bare 원격 · 빈 홈 (~/.dotfiles 옛 master)"
    mkdir -p "${W}/home/code" "${W}/tmp" "${W}/remotes" "${W}/launchd"
    : >"${W}/calls.log"
    buildRemotes
    # oh-my-zsh · oh-my-tmux 는 폴더를 미리 두어 make sync 의 내려받기를 건너뛴다
    mkdir -p "${W}/home/.oh-my-zsh/custom/plugins" "${W}/home/.config/tmux/.tmux"
    : >"${W}/home/.config/tmux/.tmux/.tmux.conf"
    sbGit clone -q --branch master "${DOTFILES_URL}" "${W}/home/.dotfiles" >>"${LOGS}/밑바탕-clone.log" 2>&1
    dotfilesAtRemote master || die "시험 홈의 dotfiles 가 bare 원격에서 오지 않았다 (git 주소 돌리기 확인): ${CHECK_DETAIL}"
    saveSnap base
}

addNodeShim() {
    mkdir -p "${W}/home/.local/share/mise/shims"
    ln -sfn "${NODE_BIN}" "${W}/home/.local/share/mise/shims/node"
}

#--------------------------------------------------------------------------
# 첫 단계 — 등록된 개인 마켓플레이스 사본의 HEAD = bare 원격 HEAD (file:// 돌리기가 claude 의 복제에 먹는가)
#--------------------------------------------------------------------------

writeProbe() {
    cat >"${LIB}/probe.sh" <<'EOF'
set -uo pipefail
echo "== 첫 claude 호출 (marketplace list)"
claude plugin marketplace list
echo "== 로그인 없는 새 설정 폴더의 마켓플레이스 등록"
jq -r 'keys[]' "${CLAUDE_CONFIG_DIR}/plugins/known_marketplaces.json" 2>/dev/null || echo "(known_marketplaces.json 없음)"
echo "== 개인 마켓플레이스 등록 (#harness-reset)"
claude plugin marketplace add "$1#harness-reset" --scope user
echo "rc $?"
EOF
}

probeMarketplace() {
    local known

    SC="첫단계"
    say "== 첫 단계: 개인 마켓플레이스 복제가 bare 원격에서 오는가"
    restoreSnap base
    runLib probe "${MARKETPLACE_URL}" || true
    known=$(sed -n '/새 설정 폴더의 마켓플레이스 등록/,/개인 마켓플레이스 등록/p' "${LOGS}/첫단계-probe.log" | sed '1d;$d' | tr '\n' ' ')
    fact "로그인 없는 새 설정 폴더에서 첫 claude 호출 (plugin marketplace list) 뒤 등록된 마켓플레이스: ${known:-없음}"

    if ! marketplaceHeadIs harness-reset; then
        record fail "개인 마켓플레이스 사본 HEAD = bare 원격 HEAD — ${CHECK_DETAIL}"
        die "file:// 돌리기가 claude 의 복제에 먹지 않았다 (${CHECK_DETAIL}) — git daemon 방식으로 바꿔야 한다. 로그: ${LOGS}/첫단계-probe.log"
    fi

    record ok "개인 마켓플레이스 사본 HEAD = bare 원격 HEAD (${CHECK_DETAIL})"
    fact "file:// 돌리기 (GIT_CONFIG_COUNT 의 url.insteadOf) 가 claude 의 marketplace add 복제에 먹음 — ${CHECK_DETAIL}"
    flushCalls
}

#--------------------------------------------------------------------------
# 옛 하네스 밑바탕 (old) — 다른 장비의 실제 상태
#--------------------------------------------------------------------------

writeOldBase() {
    cat >"${LIB}/old-base.sh" <<'EOF'
# 옛 하네스 밑바탕 — 인자: 개인 마켓플레이스 주소, 프로젝트 범위로만 깔 플러그인, 지울 경로 목록 파일
set -euo pipefail
marketplaceUrl=$1
projectOnly=$2
removePathsFile=$3
claudeDir="${CLAUDE_CONFIG_DIR}"
remotes="$(dirname "${HOME}")/remotes"
oldSettings="${TMPDIR}/old-settings.json"

commitAll() {
    git -c user.name=harness-test -c user.email=harness-test@example.invalid -c commit.gpgsign=false commit -qam "$1"
}

# 인자: 명령... — 한 번 실패하면 다시 해 본다 (외부 마켓플레이스 받기)
retry() {
    "$@" && return 0
    echo "  다시 시도: $*"
    sleep 3
    "$@"
}

echo "== 가짜 회사 workspace (bare 원격 · main · origin/HEAD 없음 · policy/ · taskspace 루트 하나)"
scratch="${TMPDIR}/workspace-src"
git init -q --bare "${remotes}/workspace.git"
git -C "${remotes}/workspace.git" symbolic-ref HEAD refs/heads/main
git init -q -b main "${scratch}"
mkdir -p "${scratch}/policy" "${scratch}/ts/tasks"
echo "# 회사 workspace (격리 시험용)" >"${scratch}/README.md"
echo "example-service prod" >"${scratch}/policy/deploy-targets"
echo "# 배포 분류 (격리 시험용)" >"${scratch}/policy/deploy-targets.md"
echo "# 장비 규칙 (격리 시험용)" >"${scratch}/policy/local-rules.md"
: >"${scratch}/ts/repos.txt"
printf '<!-- taskspace:begin -->\n# 옛 태스크 지도\n<!-- taskspace:end -->\n' >"${scratch}/ts/tasks/CLAUDE.md"
git -C "${scratch}" add -A
(cd "${scratch}" && commitAll "회사 workspace 처음")
git -C "${scratch}" remote add origin "file://${remotes}/workspace.git"
git -C "${scratch}" push -q origin main
git clone -q "file://${remotes}/workspace.git" "${HOME}/code/workspace"
git -C "${HOME}/code/workspace" remote set-head origin -d
# 원격이 한 커밋 앞섬 — 회사 스킬 (같은 이름 사용자 스킬을 지울 근거). apply 7단계가 받아야 생긴다
mkdir -p "${scratch}/.claude/skills/team-deploy"
echo "# team-deploy (회사 workspace 의 프로젝트 스킬)" >"${scratch}/.claude/skills/team-deploy/SKILL.md"
git -C "${scratch}" add -A
(cd "${scratch}" && commitAll "회사 스킬 옮김")
git -C "${scratch}" push -q origin main

echo "== ~/.config/claude 링크 → workspace policy/"
mkdir -p "${HOME}/.config/claude"
for name in deploy-targets deploy-targets.md local-rules.md; do
    ln -s "${HOME}/code/workspace/policy/${name}" "${HOME}/.config/claude/${name}"
done

echo "== 개인 taskspace 워크스페이스 (~/code/personal, 옛 tasks/CLAUDE.md)"
mkdir -p "${HOME}/code/personal/tasks"
: >"${HOME}/code/personal/repos.txt"
printf '<!-- taskspace:begin -->\n# 옛 태스크 지도\n<!-- taskspace:end -->\n' >"${HOME}/code/personal/tasks/CLAUDE.md"

echo "== 사용자 스킬 · 지울 경로"
for name in team-deploy my-own; do
    mkdir -p "${claudeDir}/skills/${name}"
    echo "# ${name} (사용자 스킬)" >"${claudeDir}/skills/${name}/SKILL.md"
done
while IFS= read -r path; do
    case "${path}" in
        */.local/bin/*) mkdir -p "$(dirname "${path}")"; printf '#!/bin/sh\n' >"${path}"; chmod 755 "${path}" ;;
        *) mkdir -p "${path}"; echo "잔재" >"${path}/README" ;;
    esac
done <"${removePathsFile}"

echo "== 옛 settings 의 마켓플레이스 등록 (+ claude-plugins-official)"
git -C "${HOME}/.dotfiles" show HEAD:claude/settings.json >"${oldSettings}"
claude plugin marketplace list >/dev/null 2>&1 || true
while IFS=$'\t' read -r name source; do
    [[ -n "${name}" ]] || continue
    jq -e --arg name "${name}" 'has($name)' "${claudeDir}/plugins/known_marketplaces.json" >/dev/null 2>&1 && continue
    retry claude plugin marketplace add "${source}" --scope user
done < <(jq -r '.extraKnownMarketplaces // {} | to_entries[]
    | [.key, (if .value.source.source == "github" then .value.source.repo else .value.source.url end)] | @tsv' "${oldSettings}")
if ! jq -e 'has("claude-plugins-official")' "${claudeDir}/plugins/known_marketplaces.json" >/dev/null 2>&1; then
    retry claude plugin marketplace add anthropics/claude-plugins-official --scope user
fi

echo "== 옛 settings 의 플러그인 설치 (사용자 범위 — 꺼 둔 것 포함, ${projectOnly} 만 프로젝트 범위)"
failed=""
while IFS= read -r id; do
    [[ "${id}" != "${projectOnly}" ]] || continue
    retry claude plugin install "${id}" --scope user || failed="${failed} ${id}"
done < <(jq -r '.enabledPlugins // {} | keys[] | select(endswith("@builtin") | not)' "${oldSettings}")
mkdir -p "${HOME}/code/proj"
(cd "${HOME}/code/proj" && retry claude plugin install "${projectOnly}" --scope project) || failed="${failed} ${projectOnly}(project)"
echo "설치 실패:${failed:- 없음}"

echo "== 사용자 범위 MCP (걷어낼 것 + 남길 것 하나)"
while IFS= read -r name; do
    claude mcp add-json "${name}" '{"type":"stdio","command":"/usr/bin/true","args":[]}' --scope user
done <"${TMPDIR}/mcp-names"

echo "== 옛 규칙 폴더 ~/.claude/workstyle → 마켓플레이스 체크아웃의 workstyle/rules (이 장비의 옛 /workstyle:setup 꼴)"
location=$(jq -r --arg name socoolbear-cc-marketplace '.[$name].installLocation' "${claudeDir}/plugins/known_marketplaces.json")
ln -s "${location}/plugins/workstyle/rules" "${claudeDir}/workstyle"

echo "== 옛 make sync"
make -C "${HOME}/.dotfiles" sync

echo "== 자동 갱신 상태 파일 (cc-marketplace 줄)"
mkdir -p "${HOME}/.local/state/dotfiles-update"
now=$(date +%s)
printf 'last_run\t\t%s\ncc-marketplace\tok\t최신\t%s\t\n' "${now}" "${now}" >"${HOME}/.local/state/dotfiles-update/status"

echo "== 확인"
git -C "${HOME}/.dotfiles" status --porcelain
EOF
}

buildOldBase() {
    local prev=${SC}
    local path

    SC="밑바탕"
    say "== 옛 하네스 밑바탕 만들기 (외부 마켓플레이스에서 옛 플러그인을 받는다)"
    restoreSnap base
    addNodeShim

    for path in "${REMOVE_PATHS[@]}"; do
        printf '%s\n' "${path}"
    done >"${W}/tmp/remove-paths"

    {
        printf '%s\n' "${REMOVE_MCP[@]}"
        echo "keep-me"
    } >"${W}/tmp/mcp-names"

    if ! runLib old-base "${MARKETPLACE_URL}" "${PROJECT_ONLY_PLUGIN}" "${W}/tmp/remove-paths"; then
        die "옛 하네스 밑바탕을 만들지 못했다 — ${LOGS}/밑바탕-old-base.log"
    fi

    grep -E '^설치 실패:' "${LOGS}/밑바탕-old-base.log" | tail -1 | sed 's/^/밑바탕 /' >>"${ROOT}/facts.txt"
    marketplaceHeadIs main || die "밑바탕의 개인 마켓플레이스가 bare main 이 아니다: ${CHECK_DETAIL}"
    dotfilesClean || die "밑바탕의 dotfiles 가 깨끗하지 않다: ${CHECK_DETAIL}"
    recordOldBaseline
    fact "cc-safety-net 판 (최신 외부 마켓플레이스): $(jq -r '[.plugins["cc-safety-net@cc-marketplace"][]? | .version] | last // "?"' "$(installedFile)")"
    probeSafetyNetPolicy
    flushCalls
    saveSnap old
    probeScopeUninstall
    SC=${prev}
}

# 확인되지 않은 것 — 깔린 cc-safety-net 판이 설계의 정책 파일 내용 (version 1 · secret_protection.enabled false · git.push-delete · git.branch-force-delete 규칙 off) 을 받는가.
# 그 판의 CLI 로 사용자 범위 정책 검사만 한다 (쓰지 않음)
probeSafetyNetPolicy() {
    local log="${LOGS}/밑바탕-safety-net-policy.log"
    local proposal="${W}/tmp/policy-proposal.json"
    local root version
    local rc=0

    root=$(jq -r '[.plugins["cc-safety-net@cc-marketplace"][]? | .installPath] | last // empty' "$(installedFile)")
    version=$(jq -r '[.plugins["cc-safety-net@cc-marketplace"][]? | .version] | last // "?"' "$(installedFile)")
    printf '%s\n' '{"version": 1, "secret_protection": {"enabled": false}, "destructive_command_protection": {"overrides": {"git.push-delete": "off", "git.branch-force-delete": "off"}}}' >"${proposal}"
    inSandbox /bin/bash -c 'cd "${HOME}" && node "$0/dist/bin/cc-safety-net.js" policy check --global "$1"' "${root}" "${proposal}" \
        </dev/null >"${log}" 2>&1 || rc=$?

    # 플러그인 사본에는 훅 코드만 있고 policy 명령 (dist/cli.js) 은 npm 패키지에만 있다 — npx 는 내려받기라 부르지 않고 훅 코드를 본다
    if grep -q 'ERR_MODULE_NOT_FOUND' "${log}"; then
        fact "cc-safety-net ${version} 플러그인 사본에는 'policy check' 가 없음 (dist/cli.js 없음, npx 로만 — 내려받기라 안 부름). 훅 코드가 secret_protection 키를 읽는가: $(grep -lq 'secret_protection' "${root}"/dist/bin/*.js && echo 예 || echo 아니오)"
        return 0
    fi

    fact "cc-safety-net ${version} 의 'policy check --global' 에 설계의 정책 파일 내용: rc ${rc}, 출력 '$(tr '\n' ' ' <"${log}" | cut -c1-300)'"
}

# O3 의 비교 기준 — 사용자 범위 설치 · 마켓플레이스 · MCP 이름
recordOldBaseline() {
    {
        say "## user"
        jq -r '.plugins | to_entries[] | select(any(.value[]; .scope == "user")) | .key' "$(installedFile)" | LC_ALL=C sort
        say "## known"
        jq -r 'keys[]' "$(knownFile)" | LC_ALL=C sort
        say "## mcp"
        jq -r '.mcpServers // {} | keys[]' "${W}/home/.claude/.claude.json" | LC_ALL=C sort
    } >"${ROOT}/old-baseline.txt"
}

currentBaseline() {
    {
        say "## user"
        jq -r '.plugins | to_entries[] | select(any(.value[]; .scope == "user")) | .key' "$(installedFile)" | LC_ALL=C sort
        say "## known"
        jq -r 'keys[]' "$(knownFile)" | LC_ALL=C sort
        say "## mcp"
        jq -r '.mcpServers // {} | keys[]' "${W}/home/.claude/.claude.json" | LC_ALL=C sort
    }
}

# 확인되지 않은 것 — 다른 범위 (프로젝트) 에만 있는 플러그인에 uninstall --scope user 를 하면 (밑바탕 복사본에서, 뒤에 버림)
probeScopeUninstall() {
    local log="${LOGS}/밑바탕-scope-uninstall.log"
    local rc=0

    inSandbox /bin/bash -c 'cd "${HOME}" && claude plugin uninstall "$0" --scope user </dev/null' "${PROJECT_ONLY_PLUGIN}" >"${log}" 2>&1 || rc=$?
    fact "프로젝트 범위에만 깔린 ${PROJECT_ONLY_PLUGIN} 에 \$HOME 에서 uninstall --scope user: rc ${rc}, 출력 '$(tr '\n' ' ' <"${log}" | cut -c1-200)', 뒤에 프로젝트 범위 설치 $(hasProjectInstall "${PROJECT_ONLY_PLUGIN}" >/dev/null 2>&1 && echo 남음 || echo 없어짐)"
}

#--------------------------------------------------------------------------
# 병합 흉내 · 자동 갱신 흉내
#--------------------------------------------------------------------------

writeMerge() {
    cat >"${LIB}/merge.sh" <<'EOF'
# 병합 흉내 — 두 bare 원격의 기본 브랜치를 harness-reset 내용으로 올리고, dotfiles settings 에서 마켓플레이스 ref 를 뺀다
# (병합할 판의 settings 에 ref 가 이미 없으면 빼는 커밋을 만들지 않는다 — 실제 병합은 fast-forward)
set -euo pipefail
remotes="$(dirname "${HOME}")/remotes"
scratch="${TMPDIR}/merge-dotfiles"

rm -rf "${scratch}"
git clone -q "${remotes}/dotfiles.git" "${scratch}"
cd "${scratch}"
git checkout -q -B master origin/harness-reset
jq --indent 2 'del(.extraKnownMarketplaces["socoolbear-cc-marketplace"].source.ref)' claude/settings.json >"${TMPDIR}/settings.merged"
cat "${TMPDIR}/settings.merged" >claude/settings.json
if ! git diff --quiet; then
    git -c user.name=harness-test -c user.email=harness-test@example.invalid -c commit.gpgsign=false commit -qam "병합 흉내: 개인 마켓플레이스 ref 빼기"
fi
git push -q -f origin master
git -C "${remotes}/cc-marketplace.git" update-ref refs/heads/main refs/heads/harness-reset
echo "dotfiles master $(git -C "${remotes}/dotfiles.git" rev-parse --short master) · cc-marketplace main $(git -C "${remotes}/cc-marketplace.git" rev-parse --short main)"
EOF
}

writeRefApplied() {
    cat >"${LIB}/ref-applied.sh" <<'EOF2'
# 병합 전에 --ref harness-reset 로 적용한 장비 흉내 — settings 에 ref 를 잠시 적고 개인 마켓플레이스를 harness-reset 으로 다시 등록 ·
# 남길 개인 플러그인을 다시 깐 뒤 settings 를 되돌린다 (Claude Code 는 선언과 출처가 다른 등록을 거부한다)
set -euo pipefail
url=$1
personal=$2
mp=socoolbear-cc-marketplace
settings="${HOME}/.dotfiles/claude/settings.json"

jq --indent 2 --arg mp "${mp}" '.extraKnownMarketplaces[$mp].source.ref = "harness-reset"' "${settings}" >"${TMPDIR}/settings.ref"
cat "${TMPDIR}/settings.ref" >"${settings}"
claude plugin marketplace remove "${mp}"
claude plugin marketplace add "${url}#harness-reset" --scope user
for name in ${personal}; do
    claude plugin install "${name}@${mp}" --scope user
done
git -C "${HOME}/.dotfiles" checkout -- claude/settings.json
git -C "${HOME}/.dotfiles" status --porcelain
jq -r --arg mp "${mp}" '.[$mp].source.ref // "(없음)"' "${CLAUDE_CONFIG_DIR}/plugins/known_marketplaces.json"
EOF2
}

# 인자: 바탕 스냅샷, 만들 스냅샷 — 이 장비처럼 개인 마켓플레이스가 harness-reset ref 로 등록된 채 settings 에는 ref 가 없는 상태
makeRefApplied() {
    local prev=${SC}

    SC="ref흉내"
    restoreSnap "$1"
    HR_EXTRA=(GIT_CONFIG_GLOBAL=/dev/null)
    runLib ref-applied "${MARKETPLACE_URL}" "${PERSONAL_KEEP}" || die "ref 흉내 실패 — ${LOGS}/ref흉내-ref-applied.log"
    HR_EXTRA=()
    marketplaceRefIs harness-reset || die "ref 흉내 뒤 개인 마켓플레이스 ref 가 harness-reset 이 아니다: ${CHECK_DETAIL}"
    dotfilesClean || die "ref 흉내 뒤 dotfiles 가 깨끗하지 않다: ${CHECK_DETAIL}"
    flushCalls
    saveSnap "$2"
    SC=${prev}
}

# 인자: 바탕 스냅샷, 만들 스냅샷
makeMerged() {
    local prev=${SC}

    SC="병합흉내"
    restoreSnap "$1"
    HR_EXTRA=(GIT_CONFIG_GLOBAL=/dev/null)
    runLib merge || die "병합 흉내 실패 — ${LOGS}/병합흉내-merge.log"
    HR_EXTRA=()
    flushCalls
    saveSnap "$2"
    SC=${prev}
}

writeAutoUpdate() {
    cat >"${LIB}/auto-update.sh" <<'EOF'
# 자동 갱신이 apply 보다 먼저 받은 상태 (M3) — dotfiles master ff · make sync · 개인 플러그인 plugin update
set -uo pipefail
settings="${CLAUDE_CONFIG_DIR}/settings.json"
saved="${TMPDIR}/settings.saved"

git -C "${HOME}/.dotfiles" pull --ff-only -q || exit 1
cat "${settings}" >"${saved}"
make -C "${HOME}/.dotfiles" sync
claude plugin marketplace update socoolbear-cc-marketplace
for name in $1; do
    claude plugin update "${name}@socoolbear-cc-marketplace" --scope user
done
cmp -s "${saved}" "${settings}" || { echo "settings.json 이 바뀌어 되돌림"; cat "${saved}" >"${settings}"; }
git -C "${HOME}/.dotfiles" status --porcelain
EOF
}

#--------------------------------------------------------------------------
# M6 관찰 — 병합 뒤, 마켓플레이스 자동 갱신이 apply 보다 먼저 개인 플러그인만 새 판으로 올린 장비
#--------------------------------------------------------------------------

writeM6Observe() {
    cat >"${LIB}/m6-observe.sh" <<'EOF'
# 인자: 짧은 PATH (node 없음), node 있는 PATH, 개인 플러그인 이름들
set -uo pipefail
shortPath=$1
nodePath=$2
personal=$3
mp=socoolbear-cc-marketplace
claudeDir="${CLAUDE_CONFIG_DIR}"
installed="${claudeDir}/plugins/installed_plugins.json"
known="${claudeDir}/plugins/known_marketplaces.json"
settings="${claudeDir}/settings.json"
remotes="$(dirname "${HOME}")/remotes"
work=$(mktemp -d "${TMPDIR}/m6.XXXXXX")
wsCwd="${HOME}/code/personal"

section() {
    printf '\n## %s\n' "$*"
}

firstLine() {
    head -n 1 "$1" 2>/dev/null | cut -c1-220
}

# 인자: 설명, 명령... — rc 와 stderr · stdout 첫 줄
runRecorded() {
    local label=$1
    local rc
    shift

    "$@" >"${work}/out" 2>"${work}/err" </dev/null
    rc=$?
    printf -- '- %s: rc %s' "${label}" "${rc}"
    [[ ! -s "${work}/err" ]] || printf ' · stderr: %s' "$(firstLine "${work}/err")"
    [[ ! -s "${work}/out" ]] || printf ' · stdout: %s' "$(firstLine "${work}/out")"
    printf '\n'
}

userField() {
    jq -r --arg id "$1" --arg field "$2" '[.plugins[$id][]? | select(.scope == "user")] | last | .[$field] // empty' "${installed}"
}

pluginVersions() {
    local name

    for name in sessions taskspace workstyle catchup; do
        printf -- '  - %s: version %s · commit %s\n' "${name}" "$(userField "${name}@${mp}" version)" "$(userField "${name}@${mp}" gitCommitSha | cut -c1-9)"
    done
}

# 인자: 이벤트, matcher — 그 이벤트의 최소 훅 입력
hookInput() {
    local event=$1
    local matcher=$2
    local base

    base=$(jq -nc --arg cwd "${wsCwd}" --arg event "${event}" --arg transcript "${work}/transcript.jsonl" \
        '{session_id: "m6-test", transcript_path: $transcript, cwd: $cwd, hook_event_name: $event, permission_mode: "default"}')

    case "${event}:${matcher}" in
        SessionStart:*) jq -c '. + {source: "startup"}' <<<"${base}" ;;
        PreToolUse:AskUserQuestion) jq -c '. + {tool_name: "AskUserQuestion", tool_input: {questions: [{question: "시험 질문?", header: "시험", multiSelect: false, options: [{label: "가 (추천)", description: "추천안"}, {label: "나", description: "다른 안"}]}]}}' <<<"${base}" ;;
        PreToolUse:*) jq -c '. + {tool_name: "Bash", tool_input: {command: "ls"}}' <<<"${base}" ;;
        PostToolUse:*) jq -c '. + {tool_name: "AskUserQuestion", tool_input: {questions: [{question: "시험 질문?", header: "시험", multiSelect: false, options: [{label: "가 (추천)", description: "추천안"}, {label: "나", description: "다른 안"}]}]}, tool_response: {answers: {"시험 질문?": "가 (추천)"}}}' <<<"${base}" ;;
        UserPromptSubmit:*) jq -c '. + {prompt: "계속"}' <<<"${base}" ;;
        StopFailure:*) jq -c '. + {error: "rate_limit"}' <<<"${base}" ;;
        *) printf '%s\n' "${base}" ;;
    esac
}

printf 'M6 관찰 — %s\n' "$(date '+%Y-%m-%d %H:%M:%S')"
printf '상태: 옛 밑바탕 + 병합 흉내 + 플러그인만 새 판 (dotfiles 는 옛 master 그대로)\n'

section "1. 플러그인만 새 판으로 (Claude Code 마켓플레이스 자동 갱신 흉내)"
printf -- '- 갱신 전 판:\n'
pluginVersions
cat "${settings}" >"${work}/settings.before"
runRecorded "claude plugin marketplace update ${mp}" claude plugin marketplace update "${mp}"
location=$(jq -r --arg name "${mp}" '.[$name].installLocation // empty' "${known}")
printf -- '- 마켓플레이스 사본 HEAD %s · bare main %s · 등록 ref %s\n' \
    "$(git -C "${location}" rev-parse --short HEAD 2>/dev/null)" "$(git -C "${remotes}/cc-marketplace.git" rev-parse --short main)" \
    "$(jq -r --arg name "${mp}" '.[$name].source.ref // "(없음)"' "${known}")"
for name in ${personal}; do
    runRecorded "claude plugin update ${name}@${mp} --scope user" claude plugin update "${name}@${mp}" --scope user
done
printf -- '- 갱신 뒤 판:\n'
pluginVersions
if cmp -s "${work}/settings.before" "${settings}"; then
    printf -- '- settings.json (옛 dotfiles 로 가는 링크): 갱신 명령이 바꾸지 않음\n'
else
    printf -- '- settings.json (옛 dotfiles 로 가는 링크): 갱신 명령이 바꿈 → 자동 갱신 흉내라 원래 내용으로 되돌림. 차이: %s\n' \
        "$(diff "${work}/settings.before" "${settings}" | grep -E '^[<>]' | head -4 | tr '\n' ' ' | cut -c1-300)"
    cat "${work}/settings.before" >"${settings}"
fi
newNames=$(jq -r '.plugins[].name' "${location}/.claude-plugin/marketplace.json" 2>/dev/null)
printf -- '- 새 main 에 없는 옛 개인 플러그인:\n'
while IFS= read -r id; do
    name=${id%@*}
    grep -qxF "${name}" <<<"${newNames}" && continue
    path=$(userField "${id}" installPath)
    printf -- '  - %s: 설치 기록 있음 (version %s) · 캐시 %s\n' "${id}" "$(userField "${id}" version)" \
        "$( [[ -d "${path}" ]] && echo "있음 (${path#"${HOME}"/})" || echo "없음 (${path#"${HOME}"/})")"
done < <(jq -r --arg mp "${mp}" '.plugins | keys[] | select(endswith("@" + $mp))' "${installed}")

section "2. 새 판 개인 플러그인의 훅을 직접 실행 (CLAUDE_PLUGIN_ROOT = 설치 경로, cwd ~/code/personal)"
printf '{"type":"assistant","message":{"model":"claude-fable-test","content":[]}}\n' >"${work}/transcript.jsonl"
printf -- '- 실행 전: ~/.claude/rules/workstyle %s · ~/.claude/workstyle %s · ~/.claude/CLAUDE.md %s\n' \
    "$( [[ -e "${claudeDir}/rules/workstyle" ]] && echo 있음 || echo 없음)" \
    "$( [[ -L "${claudeDir}/workstyle" ]] && echo "링크 → $(readlink "${claudeDir}/workstyle")" || echo 없음)" \
    "$( [[ -L "${claudeDir}/CLAUDE.md" ]] && echo "링크 → $(readlink "${claudeDir}/CLAUDE.md")" || echo 없음)"
for name in ${personal}; do
    root=$(userField "${name}@${mp}" installPath)
    hooks="${root}/hooks/hooks.json"
    if [[ ! -f "${hooks}" ]]; then
        printf -- '- %s: hooks/hooks.json 없음\n' "${name}"
        continue
    fi
    # 칸 구분은 \x1f — 탭은 IFS 공백이라 빈 matcher 칸이 사라진다
    while IFS=$'\x1f' read -r event matcher command; do
        hookInput "${event}" "${matcher}" >"${work}/input.json"
        for variant in short node; do
            path=${shortPath}
            [[ "${variant}" == node ]] && path=${nodePath}
            (cd "${wsCwd}" && env PATH="${path}" CLAUDE_PLUGIN_ROOT="${root}" \
                /usr/bin/perl -e 'alarm 30; exec @ARGV' /bin/sh -c "${command}" <"${work}/input.json" >"${work}/out" 2>"${work}/err")
            rc=$?
            printf -- '- [%s] %s%s · %s PATH: rc %s' "${name}" "${event}" "${matcher:+ (${matcher})}" \
                "$( [[ "${variant}" == short ]] && echo '짧은 (node 없음)' || echo 'node 있는')" "${rc}"
            [[ ! -s "${work}/err" ]] || printf ' · stderr: %s' "$(firstLine "${work}/err")"
            [[ ! -s "${work}/out" ]] || printf ' · stdout: %s' "$(firstLine "${work}/out")"
            printf '\n'
        done
        printf '    명령: %s\n' "${command}"
    done < <(jq -r '.hooks | to_entries[] | .key as $event | .value[] | (.matcher // "") as $matcher | .hooks[] | [$event, $matcher, .command] | join("\u001f")' "${hooks}")
done
printf -- '- 실행 뒤: ~/.claude/rules/workstyle %s · 옛 ~/.claude/workstyle %s · 옛 ~/.claude/CLAUDE.md %s → 옛 규칙과 새 규칙이 %s\n' \
    "$( [[ -f "${claudeDir}/rules/workstyle/core.md" ]] && echo "있음 ($(ls "${claudeDir}/rules/workstyle" | tr '\n' ' '))" || echo 없음)" \
    "$( [[ -e "${claudeDir}/workstyle" ]] && echo 있음 || echo '없음 (끊김 포함)')" \
    "$( [[ -e "${claudeDir}/CLAUDE.md" ]] && echo 있음 || echo 없음)" \
    "$( [[ -f "${claudeDir}/rules/workstyle/core.md" && -e "${claudeDir}/CLAUDE.md" ]] && echo '둘 다 놓임' || echo '둘 다 놓이지는 않음')"
pause="${HOME}/.local/state/claude/fable-paused-until"
if [[ -f "${pause}" ]]; then
    printf -- '- Fable 쉼 스위치 파일이 생김 (%s) — 뒤 관찰에 영향이 없게 지움\n' "$(head -1 "${pause}")"
    rm -f "${pause}"
else
    printf -- '- Fable 쉼 스위치 파일 안 생김\n'
fi
decide=$(find "${wsCwd}/.decide" "${HOME}/.local/state/decide" -type f 2>/dev/null | sed "s|^${HOME}/|~/|" | tr '\n' ' ')
printf -- '- 결정 질문 기록 파일: %s\n' "${decide:-없음}"

section "3. 옛 ~/.claude/CLAUDE.md 가 불러오는 파일"
if [[ -e "${claudeDir}/CLAUDE.md" ]]; then
    while IFS= read -r ref; do
        target=${ref#@}
        target=${target/#\~/${HOME}}
        if [[ -e "${target}" ]]; then
            printf -- '- %s: 있음%s\n' "${ref}" "$( [[ -L "${target}" || -L "$(dirname "${target}")" ]] && echo " (→ $(readlink -f "${target}" | sed "s|^${HOME}/|~/|"))")"
        else
            printf -- '- %s: 없음 (링크 대상이 끊김)\n' "${ref}"
        fi
    done < <(grep -oE '^@[^[:space:]]+' "${claudeDir}/CLAUDE.md")
else
    printf -- '- ~/.claude/CLAUDE.md 없음\n'
fi

section "4. 새 플러그인이 기대하는 것 중 옛 dotfiles 에 없는 것"
printf -- '- fable 명령: PATH (%s) 에서 %s · ~/.local/bin/fable %s\n' "${PATH}" \
    "$(command -v fable >/dev/null 2>&1 && echo 찾음 || echo '못 찾음')" "$( [[ -e "${HOME}/.local/bin/fable" ]] && echo 있음 || echo 없음)"
printf -- '- settings env CLAUDE_CODE_SUBAGENT_MODEL: %s\n' "$(jq -r '.env.CLAUDE_CODE_SUBAGENT_MODEL // "(없음)"' "${settings}")"
printf -- '- ~/.zshenv 의 mise shims 줄: %s\n' "$(grep -c 'mise/shims' "${HOME}/.zshenv" 2>/dev/null || true)줄"
sessionsRoot=$(userField "sessions@${mp}" installPath)
taskspaceRoot=$(userField "taskspace@${mp}" installPath)
echo "# 시험 브리프" >"${work}/brief.md"
for model in "" fable; do
    printf -- '- sessions spawn.sh --dry-run%s:\n' "${model:+ --model ${model}}"
    # CLAUDE_PID 를 이 셸로 — 조상 claude (틀을 띄운 세션) 의 실행 인자를 권한 플래그로 읽지 않게
    (cd "${wsCwd}" && env TMUX=/tmp/m6-fake-tmux,1,0 TMUX_PANE=%1 CLAUDE_PID=$$ bash "${sessionsRoot}/skills/child-session/scripts/spawn.sh" \
        --parent m6 --suffix probe --brief "${work}/brief.md" --cwd "${wsCwd}" ${model:+--model "${model}"} --dry-run) 2>&1 \
        | sed 's/^/    /' | cut -c1-300
    printf '    (rc %s)\n' "${PIPESTATUS[0]}"
done
printf -- '- taskspace session-model.sh: %s\n' "$(bash "${taskspaceRoot}/skills/task-intake/scripts/session-model.sh" 2>&1 | tr '\n' ' ')"

section "5. 옛 settings 의 훅 · statusline · env 가 가리키는 파일 중 없는 것"
missing=0
while IFS= read -r token; do
    path=${token/#\~/${HOME}}
    path=${path/#\$\{HOME\}/${HOME}}
    path=${path/#\$HOME/${HOME}}
    [[ "${path}" == /* ]] || continue
    [[ -e "${path}" ]] && continue
    printf -- '- 없음: %s\n' "${token}"
    missing=$(( missing + 1 ))
done < <(jq -r '[.statusLine.command // empty] + [(.hooks // {})[][]?.hooks[]?.command // empty] + [(.env // {})[]] | .[]' "${settings}" \
    | grep -oE '(~|\$HOME|\$\{HOME\})/[^[:space:]"'"'"';|&)]+|/(Users|opt|Applications)/[^[:space:]"'"'"';|&)]+' | sort -u)
printf -- '- 없는 파일 %s개 (훅 · statusline 명령 · env 값의 ~/ · $HOME/ 경로를 셈)\n' "${missing}"
EOF
}

#--------------------------------------------------------------------------
# 시나리오 — 묶음 N (새 장비)
#--------------------------------------------------------------------------

scenarioN0() {
    local fp="${LOGS}/N0"

    ensureSnap base-merged
    restoreSnap base-merged
    fetchScript master
    stateFp "${fp}.before"
    HR_EXTRA=("PATH=${BIN_NONODE}:${SYS_PATH}")
    runApply apply ""
    HR_EXTRA=()
    checkRc "사전 점검이 막음 (node 가 어디에도 없음)" 1
    stateFp "${fp}.after"
    checkSameFp "지문 그대로" "${fp}.before" "${fp}.after"
}

# 설계: 깔린 cc-safety-net 이 검토한 판 (harness-reset.sh 의 SAFETY_NET_REVIEWED — 빈칸으로 나눈 목록) 일 때만 만들고, 판이 다르면 만들지 않고 경고.
# SAFETY_NET_REVIEWED_COMMITS 에 적힌 판은 깔린 커밋까지 맞아야 만든다
checkPolicyFile() {
    local dir="${W}/home/.cc-safety-net"
    local file="${dir}/policy.json"
    local version reviewed commits commit entry

    reviewed=$(sed -n 's/^readonly SAFETY_NET_REVIEWED="\(.*\)"$/\1/p' "${HR_SOURCE}")
    commits=$(sed -n 's/^readonly SAFETY_NET_REVIEWED_COMMITS="\(.*\)"$/\1/p' "${HR_SOURCE}")

    version=$(jq -r '[.plugins["cc-safety-net@cc-marketplace"][]? | select(.scope == "user") | .version] | last // ""' "$(installedFile)" 2>/dev/null || true)
    commit=$(jq -r '[.plugins["cc-safety-net@cc-marketplace"][]? | select(.scope == "user") | .gitCommitSha] | last // ""' "$(installedFile)" 2>/dev/null || true)

    for entry in ${commits}; do
        [[ "${entry%%=*}" == "${version}" && "${commit}" != "${entry#*=}"* ]] || continue
        record note "cc-safety-net ${version} 의 깔린 커밋 ${commit:0:8} 이 검토한 커밋 ${entry#*=} 아님 — 정책 파일을 만들지 않는 쪽을 확인"
        check "policy.json 안 만듦 (커밋이 다름)" bash -c '[[ ! -e "$1" ]]' bash "${file}"
        check "커밋이 달라 만들지 않았다는 경고" grep -qE '정책 파일을 만들지 않았다' "${LAST_LOG}"
        return 0
    done

    if [[ -z "${version}" || " ${reviewed} " != *" ${version} "* ]]; then
        record note "cc-safety-net 이 ${version:-설치 안 됨} (검토한 판 ${reviewed:-모름} 아님) — 정책 파일을 만들지 않는 쪽을 확인"
        check "policy.json 안 만듦 (판이 다름)" bash -c '[[ ! -e "$1" ]]' bash "${file}"
        check "판이 달라 만들지 않았다는 경고" grep -qE '정책 파일을 만들지 않았다' "${LAST_LOG}"
        return 0
    fi

    check "policy.json 있음" test -f "${file}"
    check "policy.json 권한 600" bash -c '[[ "$(stat -f %Lp "$1")" == 600 ]]' bash "${file}"
    check "~/.cc-safety-net 권한 700" bash -c '[[ "$(stat -f %Lp "$1")" == 700 ]]' bash "${dir}"
    check "policy.json 내용 (비밀 파일 보호 끔 · 원격 브랜치 삭제 · 로컬 브랜치 강제 삭제 규칙 끔)" bash -c 'jq -e ".version == 1 and .secret_protection.enabled == false and .destructive_command_protection.overrides[\"git.push-delete\"] == \"off\" and .destructive_command_protection.overrides[\"git.branch-force-delete\"] == \"off\"" "$1"' bash "${file}"
}

# 지금 스크립트의 알려진 결함 (설계 B1 · B2 · M8) 이 로그에 보이면 남긴다
noteKnownDefects() {
    noteIfLogged 'unbound variable' "M8 (bash 3.2 빈 배열)"
    noteIfLogged '깨끗하지 않다' "B1 (실파일 settings 를 dotfiles 에 덮어씀)"
    noteIfLogged 'cc-safety-net.*(not found|실패|failed)|(not found|failed).*cc-safety-net' "B2 (선언을 ~/.claude/settings.json 에서 읽음)"
    noteIfLogged '갱신 실패' "M1 (갱신 실패를 경고로 넘김)"
}

scenarioN1() {
    local fp="${LOGS}/N1"

    ensureSnap base-merged
    restoreSnap base-merged
    addNodeShim
    fetchScript master
    stateFp "${fp}.before"
    runApply dry-run "" --dry-run
    checkRc "dry-run" 0
    stateFp "${fp}.after-dry"
    checkSameFp "dry-run 이 지문을 안 바꿈" "${fp}.before" "${fp}.after-dry"
    runApply apply ""
    checkRc "apply" 0
    noteKnownDefects
    checkCommon ""
    checkPolicyFile
    check "예상 밖 내려받기 없음" noUnexpectedDownload
    stateFp "${LOGS}/n1-after.fp"
    saveSnap n1-after
}

scenarioN2() {
    ensureSnap n1-after
    restoreSnap n1-after
    fetchScript master
    runApply apply ""
    checkRc "다시 apply" 0
    noteKnownDefects
    stateFp "${LOGS}/n2-after.fp"
    checkSameFp "멱등 (N1 뒤 지문과 같음)" "${LOGS}/n1-after.fp" "${LOGS}/n2-after.fp"
    checkCommon ""
    check "정책 파일에 브랜치 삭제 규칙 끄기가 다 있어 경고 없음" bash -c '! grep -qF "브랜치 삭제 규칙 끄기가 없다" "$1"' bash "${LAST_LOG}"
    saveSnap n2-after
}

scenarioN3() {
    local settings="${W}/home/.claude/settings.json"
    local policy="${W}/home/.cc-safety-net/policy.json"
    local oldPolicy='{"version": 1, "secret_protection": {"enabled": false}, "destructive_command_protection": {"overrides": {"git.push-delete": "off"}}}'

    ensureSnap base-merged
    restoreSnap base-merged
    addNodeShim
    mkdir -p "${W}/home/.claude"
    printf '{\n  "permissions": {\n    "defaultMode": "auto"\n  }\n}\n' >"${W}/home/.claude/settings.json"
    [[ -d "${W}/home/.cc-safety-net" ]] || mkdir -m 700 "${W}/home/.cc-safety-net"
    printf '%s\n' "${oldPolicy}" >"${policy}"
    fetchScript master
    runApply apply ""
    checkRc "apply (실파일 settings · 로컬 브랜치 강제 삭제 규칙 끄기 없는 정책 파일이 먼저 있음)" 0
    noteKnownDefects
    checkCommon ""
    check "archive 에 먼저 있던 settings.json" archiveHasMember "${settings#/}"
    check "먼저 있던 정책 파일 그대로" bash -c '[[ "$(cat "$1")" == "$2" ]]' bash "${policy}" "${oldPolicy}"
    check "정책 파일에 브랜치 삭제 규칙 끄기가 없다는 경고" grep -qF "브랜치 삭제 규칙 끄기가 없다" "${LAST_LOG}"
    check "경고가 빠진 로컬 브랜치 강제 삭제 규칙을 짚음" grep -qF '"git.branch-force-delete": "off"' "${LAST_LOG}"
    check "경고가 이미 있는 원격 브랜치 삭제 규칙은 짚지 않음" bash -c '! grep -qF "\"git.push-delete\": \"off\"" "$1"' bash "${LAST_LOG}"
}

archiveHasMember() {
    local archive

    archive=$(archivePath) || { CHECK_DETAIL="archive 없음"; return 1; }
    grep -qxF "$1" < <(tar -tzf "${archive}")
}

scenarioN4() {
    ensureSnap n2-after
    restoreSnap n2-after
    fetchScript master
    runRollback rollback
    checkRc "rollback (새 장비 archive)" 0
    noteIfLogged '다시 등록하지 못했다|설치.*실패' "rollback 경고"
    runApply apply ""
    checkRc "다시 apply" 0
    checkCommon ""
}

#--------------------------------------------------------------------------
# 시나리오 — 묶음 O (옛 하네스 장비)
#--------------------------------------------------------------------------

workspaceFilesHash() {
    local home="${W}/home"

    (
        cd "${home}"
        for file in code/personal/repos.txt code/personal/tasks/CLAUDE.md code/workspace/ts/repos.txt code/workspace/ts/tasks/CLAUDE.md; do
            printf '%s %s\n' "$(shasum <"${file}" 2>/dev/null | cut -c1-12)" "${file}"
        done
        find code/personal code/workspace/ts -name INDEX.md -o -name archive -o -name .decide 2>/dev/null || true
    )
}

workspaceAtRemote() {
    local have want

    have=$(sbGit -C "${W}/home/code/workspace" rev-parse HEAD 2>/dev/null || echo "?")
    want=$(sbGit -C "${W}/remotes/workspace.git" rev-parse main 2>/dev/null || echo "??")
    CHECK_DETAIL="HEAD ${have:0:9} · 원격 main ${want:0:9}"
    [[ "${have}" == "${want}" ]]
}

# 인자: 워크스페이스 경로 — apply 출력에 그 경로와 upgrade 안내가 한 줄에 있는가
taskspaceWarned() {
    grep -qiE 'upgrade|반영' <<<"$(grep -F "$1" "${LAST_LOG}")"
}

checkOldApplied() {
    local home="${W}/home"

    checkRemoved
    check "회사 workspace 받음 (M3 — origin/HEAD 없음 · main)" workspaceAtRemote
    check "옮긴 사용자 스킬 지움 (team-deploy)" bash -c '[[ ! -e "$1" ]]' bash "${home}/.claude/skills/team-deploy"
    check "다른 사용자 스킬 그대로 (my-own)" test -f "${home}/.claude/skills/my-own/SKILL.md"
    check "프로젝트 범위 설치는 그대로 (M2)" hasProjectInstall "${PROJECT_ONLY_PLUGIN}"
    check "프로젝트 범위 설치 경고 (M2)" projectScopeWarned
}

# apply 출력에 그 플러그인과 범위를 말하는 경고 줄이 있는가 (uninstall 실패 줄은 빼고)
projectScopeWarned() {
    grep -qE '범위' <<<"$(grep -F "${PROJECT_ONLY_PLUGIN}" "${LAST_LOG}" | grep -v 'Failed to uninstall')"
}

scenarioO1() {
    local fp="${LOGS}/O1"

    ensureOld
    ensureSnap old-merged
    restoreSnap old-merged
    workspaceFilesHash >"${fp}.ws-before"
    fetchScript master
    stateFp "${fp}.before"
    runApply dry-run "" --dry-run
    checkRc "dry-run" 0
    stateFp "${fp}.after-dry"
    checkSameFp "dry-run 이 지문을 안 바꿈" "${fp}.before" "${fp}.after-dry"
    runApply apply ""
    checkRc "apply" 0
    noteKnownDefects
    checkCommon ""
    checkOldApplied
    check "taskspace 경고: ~/code/personal" taskspaceWarned "${W}/home/code/personal"
    check "taskspace 경고: 회사 workspace 아래 ts" taskspaceWarned "${W}/home/code/workspace/ts"
    workspaceFilesHash >"${fp}.ws-after"
    checkSameFp "taskspace 워크스페이스 파일 그대로" "${fp}.ws-before" "${fp}.ws-after"
    check "예상 밖 내려받기 없음" noUnexpectedDownload
    stateFp "${LOGS}/o1-after.fp"
    saveSnap o1-after
}

scenarioO2() {
    ensureSnap o1-after
    restoreSnap o1-after
    fetchScript master
    runApply apply ""
    checkRc "다시 apply" 0
    stateFp "${LOGS}/o2-after.fp"
    checkSameFp "멱등 (O1 뒤 지문과 같음)" "${LOGS}/o1-after.fp" "${LOGS}/o2-after.fp"
    checkCommon ""
    saveSnap o2-after
}

scenarioO3() {
    local home="${W}/home"

    ensureSnap o2-after
    restoreSnap o2-after
    fetchScript master
    runRollback rollback
    checkRc "rollback" 0
    currentBaseline >"${LOGS}/O3.baseline"
    checkSameFp "사용자 범위 플러그인 · 마켓플레이스 · MCP 가 밑바탕과 같음" "${ROOT}/old-baseline.txt" "${LOGS}/O3.baseline"
    check "~/.claude/CLAUDE.md → dotfiles" linkIs "${home}/.claude/CLAUDE.md" "${home}/.dotfiles/claude/CLAUDE.md"
    check "~/.claude/docs → dotfiles" linkIs "${home}/.claude/docs" "${home}/.dotfiles/claude/docs"
    check "~/.codex/AGENTS.md 링크" test -L "${home}/.codex/AGENTS.md"
    check "~/.claude/workstyle 되살아남" bash -c '[[ -e "$1" ]]' bash "${home}/.claude/workstyle"
    check "rules/workstyle 없음" bash -c '[[ ! -e "$1" ]]' bash "${home}/.claude/rules/workstyle"
    check "dotfiles 가 태그로 detach (병합 뒤 rollback)" dotfilesAtRemote "refs/tags/${TAG}^{commit}"
    check "개인 마켓플레이스 ref ${TAG}" marketplaceRefIs "${TAG}"
    check "가짜 launchctl 에 예약 작업 모두 등록" launchdAllLoaded
    check "자동 갱신 잠금 풀림" noLock
    saveSnap o3-after
}

scenarioO4() {
    ensureSnap o3-after
    ensureSnap o2-after
    restoreSnap o3-after
    fetchScript master
    runApply apply ""
    checkRc "apply (rollback 뒤)" 0
    stateFp "${LOGS}/o4-after.fp"
    checkSameFp "O2 와 같은 상태" "${LOGS}/o2-after.fp" "${LOGS}/o4-after.fp"
    checkCommon ""
}

# 인자: 설명, 실패시킬 claude 호출 패턴, 몇 번째
runInterrupted() {
    local label=$1
    local glob=$2
    local nth=$3

    ensureSnap old-merged
    restoreSnap old-merged
    fetchScript master
    HR_EXTRA=("PATH=${BIN_FAIL}:${BIN}:${SYS_PATH}" "FAKE_FAIL_GLOB=${glob}" "FAKE_FAIL_NTH=${nth}")
    runApply "apply-fail-${label}" ""
    HR_EXTRA=()
    checkRcNonZero "${label}: 첫 실행이 멈춤"
    check "${label}: settings.json → dotfiles" linkIs "${W}/home/.claude/settings.json" "${W}/home/.dotfiles/claude/settings.json"
    check "${label}: dotfiles 깨끗함 (settings 되돌림)" dotfilesClean
    check "${label}: 잠금 풀림" noLock
    check "${label}: 일부러 실패시킨 호출이 있었음" grep -q 'claude-fail' "${W}/calls.log"
    runApply "apply-again-${label}" ""
    checkRc "${label}: 래퍼 없이 다시 apply" 0
    stateFp "${LOGS}/O5-${label}.fp"
    checkSameFp "${label}: O2 와 같은 상태" "${LOGS}/o2-after.fp" "${LOGS}/O5-${label}.fp"
}

scenarioO5() {
    ensureOld
    ensureSnap o2-after
    runInterrupted "마켓플레이스-update" "plugin marketplace update *socoolbear*" 1
    flushCalls
    runInterrupted "6단계-uninstall" "plugin uninstall *-lsp@*" 2
}

scenarioO6() {
    local fp="${LOGS}/O6"
    local lockDir

    ensureOld
    ensureSnap old-merged
    restoreSnap old-merged
    fetchScript master
    lockDir="${W}/home/.local/state/dotfiles-update/lock"
    mkdir -p "${lockDir}"
    sleep 3600 &
    LOCK_SLEEPER=$!
    echo "${LOCK_SLEEPER}" >"${lockDir}/pid"
    stateFp "${fp}.lock-before"
    runApply apply-locked ""
    checkRc "잠금을 산 pid 가 쥐고 있음 → 사전 점검이 막음" 1
    stateFp "${fp}.lock-after"
    checkSameFp "지문 그대로 (잠금)" "${fp}.lock-before" "${fp}.lock-after"
    kill "${LOCK_SLEEPER}" 2>/dev/null || true
    LOCK_SLEEPER=""

    flushCalls
    ensureSnap old-merged
    restoreSnap old-merged
    fetchScript master
    echo "미커밋 파일" >"${W}/home/.dotfiles/untracked-test.txt"
    stateFp "${fp}.dirty-before"
    runApply apply-dirty ""
    checkRc "dotfiles 에 미추적 파일 → 사전 점검이 막음" 1
    stateFp "${fp}.dirty-after"
    checkSameFp "지문 그대로 (미추적 파일)" "${fp}.dirty-before" "${fp}.dirty-after"
}

#--------------------------------------------------------------------------
# 시나리오 — 묶음 M (병합 뒤, --ref 없음)
#--------------------------------------------------------------------------

checkMerged() {
    local name

    check "dotfiles 기본 브랜치 (master)" dotfilesBranchIs master
    check "dotfiles = 원격 master" dotfilesAtRemote master

    for name in ${PERSONAL_KEEP}; do
        check "판 맞음: ${name}" pluginIsCurrent "${name}@${MARKETPLACE}"
    done
}

scenarioM1() {
    ensureSnap o2-merged
    restoreSnap o2-merged
    fetchScript master
    runApply apply ""
    checkRc "apply (병합 전에 --ref harness-reset 로 적용된 장비)" 0
    noteKnownDefects
    checkCommon ""
    checkMerged
}

scenarioM2() {
    local fp="${LOGS}/M2"

    ensureSnap old-merged
    restoreSnap old-merged
    fetchScript master
    stateFp "${fp}.before"
    runApply dry-run "" --dry-run
    checkRc "dry-run" 0
    stateFp "${fp}.after-dry"
    checkSameFp "dry-run 이 지문을 안 바꿈" "${fp}.before" "${fp}.after-dry"
    runApply apply ""
    checkRc "apply (옛 장비)" 0
    noteKnownDefects
    checkCommon ""
    checkMerged
    checkRemoved
    saveSnap m2-after
}

scenarioM3() {
    ensureSnap old-merged
    restoreSnap old-merged
    runLib auto-update "${PERSONAL_KEEP}" || record note "자동 갱신 흉내 rc ≠ 0 (${LOGS}/M3-auto-update.log)"
    fetchScript master
    runApply apply ""
    checkRc "apply (자동 갱신이 먼저 받은 장비)" 0
    noteKnownDefects
    checkCommon ""
    checkMerged
}

scenarioM4() {
    ensureSnap m2-after
    restoreSnap m2-after
    fetchScript master
    runRollback rollback
    checkRc "rollback (병합 뒤 — 태그로 detach)" 0
    check "dotfiles 가 태그로 detach" dotfilesAtRemote "refs/tags/${TAG}^{commit}"
    runApply apply ""
    checkRc "다시 apply" 0
    checkCommon ""
}

scenarioM5() {
    ensureSnap old-merged
    restoreSnap old-merged
    fetchScript master
    HR_EXTRA=(BROKEN_REMOTES=1)
    runApply dry-run-broken "" --dry-run
    HR_EXTRA=()
    checkRc "원격을 못 찾음 → dry-run 사전 점검이 막음" 1
}

scenarioM6() {
    ensureSnap old-merged
    restoreSnap old-merged

    if inSandbox /bin/bash -c 'cd "${HOME}" && exec /bin/bash "$@"' bash "${LIB}/m6-observe.sh" \
        "${BIN_NONODE}:${SYS_PATH}" "${BIN}:${SYS_PATH}" "${PERSONAL_KEEP}" </dev/null >"${ROOT}/m6-report.txt" 2>"${LOGS}/M6-observe.err"; then
        record ok "관찰 기록: ${ROOT}/m6-report.txt"
    else
        record fail "관찰 스크립트 rc ≠ 0 (${LOGS}/M6-observe.err)"
    fi

    fetchScript master
    runApply apply ""
    checkRc "apply (플러그인만 새 판인 장비)" 0
    noteKnownDefects
    checkCommon ""
    checkMerged
}

# 장비별 차이 장비 — 옛 밑바탕 (병합 뒤) 에 이 장비에만 있는 것을 더한다: machine.json 이 켠 걷어낼 플러그인 · 규칙 · settings.local.json ·
# 실파일 ~/.vimrc · 실폴더 ~/.config/ghostty · 손으로 고친 plist · (따로) dotfiles 로컬 커밋
archiveCountIs() {
    local archives=("${W}"/home/backup_dotfiles/harness-*-testhost.tar.gz)
    local count=0

    [[ -f "${archives[0]}" ]] && count=${#archives[@]}
    CHECK_DETAIL="${count}개"
    [[ "${count}" == "$1" ]]
}

# 인자: 경로, 들어 있어야 할 글 — 링크가 아닌 실파일이고 그 글이 있는가
isRealFileWith() {
    [[ -f "$1" && ! -L "$1" ]] && grep -qF "$2" "$1"
}

scenarioM7() {
    local home="${W}/home"
    local fp="${LOGS}/M7"
    local kept="ralph-loop@claude-plugins-official"
    local label="com.socoolbear.brew-scheduled-update"
    local plist="${W}/home/Library/LaunchAgents/com.socoolbear.brew-scheduled-update.plist"
    local content id

    ensureSnap old-merged
    restoreSnap old-merged
    hasUserInstall "${kept}" || record note "밑바탕에 ${kept} 가 사용자 범위로 없다 — 지킴 확인이 뜻이 없다"

    printf '{"enabledPlugins": {"%s": true, "%s": true}}\n' "${kept}" "${PROJECT_ONLY_PLUGIN}" >"${home}/.config/claude/machine.json"
    mkdir -p "${home}/.claude/rules/mine"
    echo "# 이 장비 규칙" >"${home}/.claude/rules/mine/local.md"
    echo '{}' >"${home}/.claude/settings.local.json"
    rm -f "${home}/.vimrc"
    echo '" 이 장비 vimrc' >"${home}/.vimrc"
    rm -rf "${home}/.config/ghostty"
    mkdir -p "${home}/.config/ghostty"
    echo "font-size = 15" >"${home}/.config/ghostty/config"
    content=$(cat "${plist}")
    rm -f "${plist}"
    printf '%s\n<!-- 손으로 고침 -->\n' "${content}" >"${plist}"
    # 회사 workspace 의 원격을 받아 둔다 — 같은 이름 스킬 (team-deploy) 을 사전 점검이 원격 기본 브랜치에서 본다
    sbGit -C "${home}/code/workspace" fetch -q origin
    fetchScript master

    sbGit -C "${home}/.dotfiles" -c user.name=harness-test -c user.email=harness-test@example.invalid -c commit.gpgsign=false \
        commit -q --allow-empty -m "이 장비 로컬 커밋"
    runApply dry-run-local-commit "" --dry-run
    checkRc "dotfiles 로컬 커밋 → 사전 점검이 막음" 1
    check "막은 이유: 원격에 없는 로컬 커밋" grep -qF "원격에 없는 로컬 커밋이 1개" "${LAST_LOG}"
    sbGit -C "${home}/.dotfiles" reset -q --soft HEAD~1

    stateFp "${fp}.before"
    runApply dry-run "" --dry-run
    checkRc "dry-run" 0
    stateFp "${fp}.after-dry"
    checkSameFp "dry-run 이 지문을 안 바꿈" "${fp}.before" "${fp}.after-dry"
    check "[그대로 둠] machine.json 이 지킨 걷어낼 플러그인" grep -qF "[그대로 둠] 플러그인 ${kept} — machine.json 이 켜서 지킴" "${LAST_LOG}"
    check "[그대로 둠] 목록 밖 MCP" grep -qF "[그대로 둠] 사용자 범위 MCP keep-me" "${LAST_LOG}"
    check "[그대로 둠] 규칙" grep -qF "[그대로 둠] 규칙 ~/.claude/rules/mine" "${LAST_LOG}"
    check "[그대로 둠] 사용자 스킬" grep -qF "[그대로 둠] 사용자 skills my-own" "${LAST_LOG}"
    check "[그대로 둠] settings.local.json" grep -qF "settings.local.json (Claude Code 가" "${LAST_LOG}"
    check "[딸려 지워짐] 내용이 다른 같은 이름 스킬" grep -qF "[딸려 지워짐] 사용자 스킬 team-deploy" "${LAST_LOG}"
    check "[make sync] 실파일" grep -qF "[make sync] ~/.vimrc: 실파일" "${LAST_LOG}"
    check "[make sync] 실폴더" grep -qF "[make sync] ~/.config/ghostty: 실폴더" "${LAST_LOG}"
    check "[make sync] 고친 plist" grep -qF "[make sync] ~/Library/LaunchAgents/${label}.plist: dotfiles 의 틀로 만든 것과 다르다" "${LAST_LOG}"
    check "[settings] 키 차이" grep -qF "[settings] enabledPlugins (지금 → 맞출 것)" "${LAST_LOG}"
    check "Claude Code 가 스스로 등록하는 마켓플레이스는 목록 밖으로 알리지 않음" bash -c '! grep -qF "마켓플레이스 claude-plugins-official (표준 목록 밖)" "$1"' bash "${LAST_LOG}"
    check "지킨 플러그인의 마켓플레이스는 machine.json 이 지킨다고 알림" grep -qF "[그대로 둠] 마켓플레이스 claude-plugins-official — machine.json 이 지킴" "${LAST_LOG}"
    check "틀만 바뀐 plist 는 알리지 않음 (mcp-secret-sweep)" bash -c '! grep -qF "com.socoolbear.mcp-secret-sweep.plist: dotfiles" "$1"' bash "${LAST_LOG}"
    check "settings 차이에 값은 없음 (env 값)" bash -c '! grep -E "^ +\[settings\].*=" "$1"' bash "${LAST_LOG}"
    check "dry-run 의 백업 목록에 실파일" grep -qF "${home}/.vimrc" "${LAST_LOG}"

    runApply apply ""
    checkRc "apply (장비별 차이 장비)" 0
    noteKnownDefects
    checkCommon ""
    check "machine.json 이 지킨 플러그인 남음" hasUserInstall "${kept}"

    for id in "${REMOVE_PLUGINS[@]}"; do
        [[ "${id}" != "${kept}" && "${id}" != "${PROJECT_ONLY_PLUGIN}" ]] || continue
        check "걷어낸 플러그인 (사용자 범위): ${id}" bash -c '! jq -e --arg id "$1" "[.plugins[\$id][]? | select(.scope == \"user\")] | length > 0" "$2"' bash "${id}" "$(installedFile)"
    done

    check "목록 밖 MCP 그대로" isMcpPresent keep-me
    check "규칙 그대로" test -f "${home}/.claude/rules/mine/local.md"
    check "settings.local.json 그대로" test -f "${home}/.claude/settings.local.json"
    check "~/.vimrc → dotfiles" linkIs "${home}/.vimrc" "${home}/.dotfiles/vim/vimrc"
    check "archive 에 실파일 ~/.vimrc" archiveHasMember "${home#/}/.vimrc"
    check "archive 에 실폴더 ghostty 파일" archiveHasMember "${home#/}/.config/ghostty/config"
    check "archive 에 고친 plist" archiveHasMember "${plist#/}"
    check "archive 하나" archiveCountIs 1

    runApply apply-again ""
    checkRc "다시 apply" 0
    check "다시 돌려도 백업을 새로 (archive 둘)" archiveCountIs 2
    check "되돌리기 안내는 가장 오래된 archive" bash -c 'grep -qF "옛 하네스로 되돌릴 archive (가장 오래된 것): $2" "$1"' bash "${LAST_LOG}" "$(archivePath)"

    runRollback rollback
    checkRc "rollback (가장 오래된 archive)" 0
    check "실파일 ~/.vimrc 되살아남" isRealFileWith "${home}/.vimrc" "이 장비 vimrc"
    check "실폴더 ghostty 되살아남" isRealFileWith "${home}/.config/ghostty/config" "font-size = 15"
    check "ghostty 가 링크가 아님" bash -c '[[ ! -L "$1" ]]' bash "${home}/.config/ghostty"
    check "고친 plist 되살아남" isRealFileWith "${plist}" "손으로 고침"
    check "가짜 launchctl 에 예약 작업 모두 등록" launchdAllLoaded
}

#--------------------------------------------------------------------------
# 시나리오 — 묶음 G (병합 뒤 한 줄 진입점 go — curl … | bash -s go [--check | --apply] 를 파이프로 흉내)
#--------------------------------------------------------------------------

# 인자: 단계 이름, 대답 파일 내용 ("-" = 대답 파일 없음, 터미널이 아닌 셸), go 의 선택지... — 꺼낸 스크립트를 파이프로 bash -s go 에 넣는다.
# 대답은 터미널 대신 HARNESS_RESET_TTY 파일에서. rc 는 LAST_RC, 출력은 LAST_LOG
runGo() {
    local step=$1
    local answer=$2
    local tty="${W}/tmp/answer"
    shift 2

    if [[ "${answer}" == "-" ]]; then
        tty="${W}/tmp/no-tty"
        rm -f "${tty}"
    else
        printf '%s\n' "${answer}" >"${tty}"
    fi

    LAST_LOG="${LOGS}/${SC}-${step}.log"
    set +e
    inSandbox ${HR_EXTRA[@]+"${HR_EXTRA[@]}"} HARNESS_RESET_TTY="${tty}" /bin/bash -c 'cd "${HOME}" && cat "$0" | /bin/bash -s go "$@"' "${W}/tmp/hr.sh" "$@" \
        </dev/null >"${LAST_LOG}" 2>&1
    LAST_RC=$?
    set -e
    record rc "${step}=${LAST_RC}"
}

reportFiles() {
    ls -1 "${W}/home/.local/state/harness-reset"/report-*.md 2>/dev/null | LC_ALL=C sort
}

# 인자: 개수 — 결과 요약 파일이 그 수만큼 있는가
reportCountIs() {
    local count

    count=$(reportFiles | grep -c . || true)
    CHECK_DETAIL="${count}개"
    [[ "${count}" == "$1" ]]
}

# 인자: 고정 문자열 — 마지막 결과 요약 파일에 있는가
reportHas() {
    local report

    report=$(reportFiles | tail -1)
    [[ -n "${report}" ]] || { CHECK_DETAIL="요약 파일 없음"; return 1; }
    grep -qF -- "$1" "${report}"
}

# 인자: 절 제목 앞부분 — 마지막 결과 요약 파일의 첫 절 (## 줄) 이 그것인가
reportFirstSectionIs() {
    local report first

    report=$(reportFiles | tail -1)
    [[ -n "${report}" ]] || { CHECK_DETAIL="요약 파일 없음"; return 1; }
    first=$(grep -m1 '^## ' "${report}" || true)
    CHECK_DETAIL="첫 절 '${first}'"
    [[ "${first}" == "## $1"* ]]
}

# 인자: 절 제목 앞부분, 줄 — 마지막 결과 요약 파일의 그 절 (## 제목부터 다음 ## 앞까지) 에 그 줄이 그대로 있는가
reportSectionHas() {
    local report

    report=$(reportFiles | tail -1)
    [[ -n "${report}" ]] || { CHECK_DETAIL="요약 파일 없음"; return 1; }
    grep -qxF -- "$2" < <(awk -v title="## $1" 'index($0, title) == 1 { on = 1; next } on && /^## / { exit } on' "${report}")
}

# 인자: 절 제목 앞부분, 줄 — 결과 요약 파일이 있고 그 절에 그 줄이 없는가
reportSectionLacks() {
    [[ -n "$(reportFiles)" ]] || { CHECK_DETAIL="요약 파일 없음"; return 1; }
    ! reportSectionHas "$1" "$2"
}

# 출력이 마지막 결과 요약 파일의 전문으로 끝나는가 (go --check · --apply 가 표준출력에 낸다)
logEndsWithReport() {
    local report lines

    report=$(reportFiles | tail -1)
    [[ -n "${report}" ]] || { CHECK_DETAIL="요약 파일 없음"; return 1; }
    lines=$(wc -l <"${report}" | tr -d ' ')
    tail -n "${lines}" "${LAST_LOG}" | cmp -s - "${report}"
}

pbcopyCalled() {
    awk -F'\t' '$2 == "pbcopy" { found = 1 } END { exit !found }' "${W}/calls.log"
}

# go 가 꺼낸 스크립트 · apply 의 사본 폴더가 임시 폴더에 남지 않았는가 (성공 · 거절 · 막힘 때)
noGoLeftovers() {
    local left

    left=$(find "${W}/tmp" -maxdepth 1 -name 'harness-reset.*' 2>/dev/null)
    CHECK_DETAIL=${left}
    [[ -z "${left}" ]]
}

# 인자: 단계 설명 접두 — 결과 요약을 남기고 클립보드에 넣었다고 알렸는가
checkGoReported() {
    check "$1: 요약 파일에 장비 이름" reportHas "testhost"
    check "$1: 요약 파일에 대상 origin/master" reportHas "기본 브랜치 origin/master"
    check "$1: 가짜 pbcopy 를 부름" pbcopyCalled
    check "$1: 클립보드 안내 출력" grep -qF "클립보드에 복사했어요 — 메인 세션에 붙여 넣으세요" "${LAST_LOG}"
    check "$1: 임시 파일 남지 않음" noGoLeftovers
}

scenarioG1() {
    local fp="${LOGS}/G1"

    ensureSnap old-merged
    restoreSnap old-merged
    fetchScript master
    echo "미커밋 파일" >"${W}/home/.dotfiles/untracked-test.txt"
    stateFp "${fp}.before"
    runGo go-blocked y
    checkRc "사전 점검이 막음 (dotfiles 에 미추적 파일)" 1
    stateFp "${fp}.after"
    checkSameFp "지문 그대로 (막힘)" "${fp}.before" "${fp}.after"
    check "막히면 묻지 않음" bash -c '! grep -qF "적용할까요" "$1"' bash "${LAST_LOG}"
    check "적용을 돌리지 않음" bash -c '! grep -qF "== 적용" "$1"' bash "${LAST_LOG}"
    check "요약 파일 하나" reportCountIs 1
    check "요약: 막힘" reportHas "- 결과: 막힘"
    check "요약: 사전 점검의 막은 이유" reportHas "미커밋 · 미추적 변경"
    checkGoReported "막힘"
}

scenarioG2() {
    local fp="${LOGS}/G2"

    ensureSnap old-merged
    restoreSnap old-merged
    fetchScript master
    stateFp "${fp}.before"
    runGo go-refused n
    checkRc "거절 (n)" 1
    stateFp "${fp}.after-refused"
    checkSameFp "지문 그대로 (거절)" "${fp}.before" "${fp}.after-refused"
    check "한 번 물음" bash -c '[[ "$(grep -c "적용할까요" "$1")" == 1 ]]' bash "${LAST_LOG}"
    check "적용을 돌리지 않음" bash -c '! grep -qF "== 적용" "$1"' bash "${LAST_LOG}"
    check "요약: 거절" reportHas "- 결과: 거절"
    check "요약: 사전 점검 절" reportHas "## 사전 점검"
    check "선택지 없으면 요약 전문을 출력하지 않음" bash -c '! grep -qF "# 하네스 적용 결과" "$1"' bash "${LAST_LOG}"
    checkGoReported "거절"

    : >"${W}/calls.log"
    runGo go-no-tty -
    checkRc "터미널이 아님 → 적용 안 함" 1
    stateFp "${fp}.after-no-tty"
    checkSameFp "지문 그대로 (터미널 아님)" "${fp}.before" "${fp}.after-no-tty"
    check "요약: 터미널이 아님" reportHas "- 결과: 적용 안 함 (터미널이 아님)"
    check "요약: 대상 커밋 (터미널이 아님 — 적용하지 않음)" reportHas "- 대상 커밋: 적용하지 않음 — 이 장비는 지금 dotfiles "
    check "요약 파일 둘" reportCountIs 2
}

scenarioG3() {
    ensureSnap old-merged
    restoreSnap old-merged
    fetchScript master
    runGo go-apply y
    checkRc "go (y) — 옛 장비에 병합 뒤 기본 브랜치로 적용" 0
    noteKnownDefects
    checkCommon ""
    checkMerged
    checkRemoved
    check "apply 를 --ref 없이 돌림 (로그 머리)" grep -qE '^===== .* apply +\(장비 testhost\) =====' "${LAST_LOG}"
    check "요약: 적용 완료" reportHas "- 결과: 적용 완료"
    check "요약: 적용한 커밋 (dotfiles master)" reportHas "- 적용한 커밋: dotfiles master "
    check "요약: 적용한 커밋 (개인 마켓플레이스)" reportHas "· ${MARKETPLACE} "
    check "요약: 적용 뒤 점검 절" reportHas "## 적용 뒤 점검"
    check "요약: 장비 점검 결과 줄" reportHas "장비 점검:"
    check "요약: 사람이 볼 항목 절" reportHas "## 사람이 볼 항목"
    check "요약: 이 장비에만 있는 것 (keep-me MCP)" reportHas "[그대로 둠] 사용자 범위 MCP keep-me"
    checkGoReported "적용"
    stateFp "${LOGS}/g3-after.fp"
    saveSnap g3-after
}

scenarioG4() {
    ensureSnap g3-after
    restoreSnap g3-after
    fetchScript master
    runGo go-again y
    checkRc "같은 한 줄 다시 (y)" 0
    stateFp "${LOGS}/g4-after.fp"
    checkSameFp "멱등 (G3 뒤 지문과 같음)" "${LOGS}/g3-after.fp" "${LOGS}/g4-after.fp"
    checkCommon ""
    check "요약 파일 둘 (G3 · G4)" reportCountIs 2
    check "요약: 적용 완료" reportHas "- 결과: 적용 완료"
    checkGoReported "다시"
}

scenarioG5() {
    local fp="${LOGS}/G5"

    ensureSnap old-merged
    restoreSnap old-merged
    fetchScript master
    stateFp "${fp}.before"
    runGo go-check - --check
    checkRc "go --check (터미널 없이) — 사전 점검까지만" 0
    stateFp "${fp}.after"
    checkSameFp "지문 그대로 (점검만)" "${fp}.before" "${fp}.after"
    check "묻지 않음" bash -c '! grep -qF "적용할까요" "$1"' bash "${LAST_LOG}"
    check "적용을 돌리지 않음" bash -c '! grep -qF "== 적용" "$1"' bash "${LAST_LOG}"
    check "요약: 점검만" reportHas "- 결과: 점검만"
    check "요약: 대상 커밋 (점검만)" reportHas "- 대상 커밋: 적용하지 않음 — 이 장비는 지금 dotfiles "
    check "요약: 맨 앞 절이 지울 것" reportFirstSectionIs "지울 것 — "
    check "요약: 다음 할 일에 go --apply" reportHas "bash -s go --apply"
    check "요약: 사전 점검 절" reportHas "## 사전 점검"
    check "출력 끝에 요약 전문" logEndsWithReport
    checkGoReported "점검만"
}

scenarioG6() {
    local fp="${LOGS}/G6"

    ensureSnap old-merged
    restoreSnap old-merged
    fetchScript master
    echo "미커밋 파일" >"${W}/home/.dotfiles/untracked-test.txt"
    stateFp "${fp}.before"
    runGo go-apply-blocked - --apply
    checkRc "go --apply — 사전 점검이 막음 (dotfiles 에 미추적 파일)" 1
    stateFp "${fp}.after"
    checkSameFp "지문 그대로 (막힘)" "${fp}.before" "${fp}.after"
    check "적용을 돌리지 않음" bash -c '! grep -qF "== 적용" "$1"' bash "${LAST_LOG}"
    check "요약: 막힘" reportHas "- 결과: 막힘"
    check "요약: 사전 점검의 막은 이유" reportHas "미커밋 · 미추적 변경"
    check "출력 끝에 요약 전문" logEndsWithReport
    checkGoReported "막힘"
}

scenarioG7() {
    ensureSnap old-merged
    restoreSnap old-merged
    fetchScript master
    runGo go-apply-flag - --apply
    checkRc "go --apply (터미널 없이) — 옛 장비에 병합 뒤 기본 브랜치로 적용" 0
    noteKnownDefects
    checkCommon ""
    checkMerged
    checkRemoved
    check "묻지 않음" bash -c '! grep -qF "적용할까요" "$1"' bash "${LAST_LOG}"
    check "요약: 적용 완료" reportHas "- 결과: 적용 완료"
    check "요약: 적용한 커밋 (dotfiles master)" reportHas "- 적용한 커밋: dotfiles master "
    check "요약: 적용 뒤 점검 절" reportHas "## 적용 뒤 점검"
    check "출력 끝에 요약 전문" logEndsWithReport
    checkGoReported "적용"
    stateFp "${LOGS}/g7-after.fp"
    [[ ! -f "${LOGS}/g3-after.fp" ]] \
        || checkSameFp "G3 (터미널에서 y) 뒤 지문과 같음" "${LOGS}/g3-after.fp" "${LOGS}/g7-after.fp"
}

# 장비 로컬 지킬 목록 — 지울 목록의 MCP 하나 · 회사 workspace 와 이름이 같은 스킬 하나 · 지울 경로 하나를 harness-keep 에 적으면
# go --check 의 「지울 것」 에서 빠지고 go --apply 뒤에도 남는다 (적용 뒤 점검이 남은 것을 실패로 보지 않는다)
scenarioG8() {
    local home="${W}/home"
    local keptMcp="exa"
    local keptSkill="team-deploy"
    local keptPath="${home}/.claude/skills/excalidraw-skill"
    local section="지울 것 — "
    local name path id plugin=""

    ensureSnap old-merged
    restoreSnap old-merged
    # 회사 workspace 의 원격을 받아 둔다 — 같은 이름 스킬 (team-deploy) 을 사전 점검이 원격 기본 브랜치에서 본다
    sbGit -C "${home}/code/workspace" fetch -q origin
    # 주석 · 빈 줄 · 앞뒤 공백 · ~ · 끝의 / 를 섞어 적는다
    printf '# 이 장비에서 남길 것\n\n  %s   # MCP\n%s\n~/.claude/skills/%s/\n' "${keptMcp}" "${keptSkill}" "$(basename "${keptPath}")" \
        >"${home}/.config/claude/harness-keep"
    fetchScript master

    for id in "${REMOVE_PLUGINS[@]}"; do
        hasUserInstall "${id}" >/dev/null 2>&1 || continue
        plugin=${id}
        break
    done

    runGo go-check-keep - --check
    checkRc "go --check (harness-keep 있음)" 0
    check "요약: 맨 앞 절이 지울 것" reportFirstSectionIs "${section}"

    if [[ -n "${plugin}" ]]; then
        check "지울 것: 플러그인 ${plugin}" reportSectionHas "${section}" "    ${plugin}"
    else
        record note "밑바탕에 사용자 범위로 깔린 걷어낼 플러그인이 없다 — 지울 것의 플러그인 확인을 건너뜀"
    fi

    for name in "${REMOVE_MCP[@]}"; do
        if [[ "${name}" == "${keptMcp}" ]]; then
            check "지울 것: 지킨 MCP ${name} 빠짐" reportSectionLacks "${section}" "    ${name}"
            continue
        fi

        check "지울 것: MCP ${name}" reportSectionHas "${section}" "    ${name}"
    done

    for path in "${REMOVE_PATHS[@]}"; do
        [[ -e "${path}" || -L "${path}" ]] || continue

        if [[ "${path}" == "${keptPath}" ]]; then
            check "지울 것: 지킨 경로 빠짐" reportSectionLacks "${section}" "    ~/${path#"${home}"/}"
            continue
        fi

        check "지울 것: 경로 ~/${path#"${home}"/}" reportSectionHas "${section}" "    ~/${path#"${home}"/}"
    done

    check "지울 것: 지킨 스킬 빠짐" reportSectionLacks "${section}" "    ${keptSkill}"
    check "지울 것: 끝에 harness-keep 안내" reportSectionHas "${section}" "  남기려면 ~/.config/claude/harness-keep 에 이름을 한 줄씩 적는다"
    check "사전 점검: 지킨 MCP 를 그대로 둠" reportHas "[그대로 둠] 사용자 범위 MCP ${keptMcp} — harness-keep 이 지킴"
    check "사전 점검: 지킨 스킬을 그대로 둠" reportHas "[그대로 둠] 사용자 스킬 ${keptSkill} — harness-keep 이 지킴"
    check "사전 점검: 지킨 경로를 그대로 둠" reportHas "[그대로 둠] 경로 ~/.claude/skills/$(basename "${keptPath}") — harness-keep 이 지킴"
    check "요약: 대상 커밋 (점검만)" reportHas "- 대상 커밋: 적용하지 않음 — 이 장비는 지금 dotfiles "

    runGo go-apply-keep - --apply
    checkRc "go --apply (harness-keep 있음) — 적용 뒤 점검 통과" 0
    noteKnownDefects
    check "적용 뒤 점검이 지킨 것을 남았다고 보지 않음" bash -c '! grep -qE "걷어낼 MCP 가 남았다|지울 경로가 남았다" "$1"' bash "${LAST_LOG}"
    check "요약: 적용 완료" reportHas "- 결과: 적용 완료"
    check "요약: 적용한 커밋 (dotfiles master)" reportHas "- 적용한 커밋: dotfiles master "
    check "지킨 MCP 남음: ${keptMcp}" isMcpPresent "${keptMcp}"
    check "지킨 스킬 남음: ${keptSkill}" test -f "${home}/.claude/skills/${keptSkill}/SKILL.md"
    check "회사 workspace 에 같은 이름 스킬이 생김 (받았는데도 지킴)" test -f "${home}/code/workspace/.claude/skills/${keptSkill}/SKILL.md"
    check "지킨 경로 남음: ~/${keptPath#"${home}"/}" test -e "${keptPath}"

    for name in "${REMOVE_MCP[@]}"; do
        [[ "${name}" != "${keptMcp}" ]] || continue
        check "걷어낸 MCP: ${name}" bash -c '! jq -e --arg name "$1" "(.mcpServers // {}) | has(\$name)" "$2"' bash "${name}" "${home}/.claude/.claude.json"
    done

    for path in "${REMOVE_PATHS[@]}"; do
        [[ "${path}" != "${keptPath}" ]] || continue
        check "지운 경로: ${path#"${home}"/}" bash -c '[[ ! -e "$1" && ! -L "$1" ]]' bash "${path}"
    done

    checkCommon ""
    checkMerged
}

#--------------------------------------------------------------------------
# 시나리오 돌리기 · 스냅샷 의존
#--------------------------------------------------------------------------

ensureOld() {
    hasSnap old || buildOldBase
}

ensureSnap() {
    hasSnap "$1" && return 0

    case "$1" in
        n1-after) runScenario N1 ;;
        n2-after) runScenario N2 ;;
        old) ensureOld ;;
        o1-after) runScenario O1 ;;
        o2-after) runScenario O2 ;;
        o3-after) runScenario O3 ;;
        old-merged) ensureOld; makeMerged old old-merged ;;
        base-merged) makeMerged base base-merged ;;
        o2-merged) ensureSnap o2-after; makeRefApplied o2-after o2-merged ;;
        m2-after) runScenario M2 ;;
        g3-after) runScenario G3 ;;
        *) die "모르는 스냅샷: $1" ;;
    esac

    hasSnap "$1" || die "스냅샷을 만들지 못했다: $1"
}

# 지금 세계의 calls.log 를 시나리오 이름을 붙여 모으고 비운다
flushCalls() {
    [[ -f "${W}/calls.log" ]] || return 0
    awk -v name="${SC:-밑바탕}" '{ print name "\t" $0 }' "${W}/calls.log" >>"${ROOT}/calls-all.log"
    : >"${W}/calls.log"
}

runScenario() {
    local name=$1
    local rc=0

    [[ ! -f "${ROOT}/done-${name}" ]] || return 0
    : >"${ROOT}/done-${name}"
    say "== ${name} ($(date +%H:%M:%S))"
    set +e
    (
        set -e
        SC=${name}
        "scenario${name}"
        flushCalls
    )
    rc=$?
    set -e

    if (( rc != 0 )); then
        SC=${name} record fail "시나리오가 중간에 멈춤 (rc ${rc})"
        SC=${name} flushCalls
    fi
}

scenariosOf() {
    case "$1" in
        N) echo "N0 N1 N2 N3 N4" ;;
        O) echo "O1 O2 O3 O4 O5 O6" ;;
        M) echo "M1 M2 M3 M4 M5 M6 M7" ;;
        G) echo "G1 G2 G3 G4 G5 G6 G7 G8" ;;
        all) echo "N0 N1 N2 N3 N4 O1 O2 O3 O4 O5 O6 M1 M2 M3 M4 M5 M6 M7 G1 G2 G3 G4 G5 G6 G7 G8" ;;
    esac
}

#--------------------------------------------------------------------------
# 요약
#--------------------------------------------------------------------------

printResults() {
    local name rcs oks fails notes failed=0

    say ""
    say "## 결과"
    say ""
    say "| 시나리오 | rc | 확인 | 어긋난 것 · 메모 |"
    say "|---|---|---|---|"

    for name in $(cut -f1 "${RESULTS}" | awk '!seen[$0]++'); do
        rcs=$(awk -F'\t' -v n="${name}" '$1 == n && $2 == "rc" { printf "%s%s", sep, $3; sep = " · " }' "${RESULTS}")
        oks=$(awk -F'\t' -v n="${name}" '$1 == n && $2 == "ok"' "${RESULTS}" | wc -l | tr -d ' ')
        fails=$(awk -F'\t' -v n="${name}" '$1 == n && $2 == "fail"' "${RESULTS}" | wc -l | tr -d ' ')
        notes=$(awk -F'\t' -v n="${name}" '$1 == n && ($2 == "fail" || $2 == "note") { printf "%s%s%s", sep, ($2 == "note" ? "(메모) " : ""), $3; sep = "<br>" }' "${RESULTS}")
        (( fails == 0 )) || failed=1
        say "| ${name} | ${rcs:--} | 통과 ${oks} · 실패 ${fails} | ${notes} |"
    done

    return "${failed}"
}

printCalls() {
    say ""
    say "## calls.log 요약 (가짜 명령 · 일부러 실패시킨 claude 호출)"
    awk -F'\t' '{ split($4, words, " "); print $3 " " words[1] }' "${ROOT}/calls-all.log" | sort | uniq -c | sort -rn | sed 's/^/  /'
    say "  예상 밖 내려받기 (curl · wget): $(awk -F'\t' '$3 == "curl" || $3 == "wget"' "${ROOT}/calls-all.log" | wc -l | tr -d ' ')건"
}

#--------------------------------------------------------------------------
# main
#--------------------------------------------------------------------------

checkRepoClean() {
    local dirty

    dirty=$(readGit -C "${REPO}" status --porcelain || echo "(status 실패)")
    [[ -z "${dirty}" ]] || die "저장소에 커밋하지 않은 변경이 있습니다 (시험에 안 들어감) — 커밋한 뒤 다시:
${dirty}"
    HEAD_SHA=$(readGit -C "${REPO}" rev-parse HEAD)
}

detectYes() {
    if grep -q -- '--yes' "${HR_SOURCE}"; then
        YES_ARGS=(--yes)
        return 0
    fi

    say "  스크립트가 --yes 를 모른다 — 빼고 부른다"
    fact "harness-reset.sh 가 --yes 를 모름 → 틀이 빼고 부름"
}

main() {
    local name realBefore realAfter status=0

    parseArgs "$@"
    [[ "$(uname -s)" == Darwin ]] || die "macOS 전용입니다"
    checkRepoClean
    makeRoot
    trap onExit EXIT
    trap 'exit 130' INT TERM
    say "시험 루트: ${ROOT} · 시험할 HEAD: ${HEAD_SHA:0:9}"

    realBefore="${ROOT}/real-fp.before"
    realAfter="${ROOT}/real-fp.after"
    takeRealFingerprint "${realBefore}"

    makeBin
    loadGitEnv
    loadArrays
    detectYes
    writeStateFingerprint
    writeProbe
    writeOldBase
    writeMerge
    writeRefApplied
    writeAutoUpdate
    writeM6Observe

    buildBase
    probeMarketplace

    if [[ -n "${ONLY}" ]]; then
        runScenario "${ONLY}"
    else
        for name in $(scenariosOf "${SUITE}"); do
            runScenario "${name}"
        done
    fi

    SC=""
    printResults || status=1
    printCalls

    takeRealFingerprint "${realAfter}"
    say ""
    say "## 실제 장비 지문 (시작 · 끝, 키체인 항목 이름 목록은 뺌 — 승인 창 없이 읽는 방법이 없음)"

    if cmp -s "${realBefore}" "${realAfter}"; then
        say "  같음 ($(grep -c '^##' "${realBefore}")개 항목)"
    else
        say "  다름:"
        diff "${realBefore}" "${realAfter}" | sed 's/^/    /' || true
        status=1
    fi

    say ""
    say "## 확인된 사실"
    cat "${ROOT}/facts.txt"

    if [[ -f "${ROOT}/m6-report.txt" ]]; then
        say ""
        say "## M6 관찰 (${ROOT}/m6-report.txt)"
        cat "${ROOT}/m6-report.txt"
    fi

    say ""
    say "로그: ${LOGS}"
    FINISHED=1
    exit "${status}"
}

main "$@"

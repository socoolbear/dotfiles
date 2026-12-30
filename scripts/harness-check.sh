#!/usr/bin/env bash
#
# 하네스 저장소 (cc-marketplace) 의 전체 점검을 정한 주기마다 이 장비에서 돌리는 예약 작업 (launchd: com.socoolbear.harness-check).
#
# 점검 · 보고서 · 메일만 한다. 아무것도 고치지 않고, 사용자의 체크아웃도 건드리지 않는다 (실행마다 새로 clone 한다).
# 점검 항목의 원본은 그 저장소의 checks.md 「전체 점검 항목」 표다. 여기에 옮겨 적지 않고 실행할 때 읽는다.
#
# 켜기 — 기본은 꺼짐이다. launchd 작업은 make sync 를 한 모든 장비에 걸리지만, 켜짐 파일이 있는 장비에서만 일한다.
#   harness-check --enable [--every N]   이 장비에서 켠다 (한 대에서만 켠다). N 은 주기 (7~90일, 처음은 30). 이미 켜져 있으면 --every 로 주기만 바꾼다
#   harness-check --disable   끈다
#   harness-check --force     시각 · 주기 · 실패 횟수와 상관없이 지금 돌린다 (make harness-check). 꺼져 있거나 잠겨 있으면 돌지 않는다
#   harness-check --open      보고서를 열고 안 본 지적 표시를 지운다 (메뉴 막대의 「보고서 열기」)
#   harness-check --report    보고서를 출력하고 안 본 지적 표시를 지운다 (make harness-check-report)
#   harness-check             예약 실행이 부르는 꼴
#
# 주기 — launchd 는 평일마다 부르고, 마지막으로 끝난 날에서 주기가 지나지 않았으면 바로 넘긴다. 그날 잠자거나 꺼져 있었으면 다음 평일에 돈다.
# 평일 09~19시가 아니면 넘긴다 (깨어난 직후 밀린 예약이 밤 · 주말에 뜨는 경우).
#
# 모델은 두 번 읽는다. 둘 다 파일 읽기 도구만 있고 자기 폴더 밖은 읽지 못한다:
#   저장소 읽기      새 clone + 스크립트가 모은 재료 (health.sh 출력 · 커밋 목록 · 사용 집계 · 플러그인 켜짐 여부)
#   CHANGELOG 읽기   Claude Code CHANGELOG 의 추가 줄 + 플러그인 이름 · 설명. 외부 글은 여기서만 읽고, 결과는 번호뿐이다 (자유 글 없음)
#
# 메일은 새 지적이 있을 때, CHANGELOG 읽기가 두 주기 이어 실패했을 때, 세 번 실패했을 때만 보낸다 (scripts/send-mail.sh).
# 세 번 실패하면 세 번째 실패에서 주기만큼 (길어도 30일) 쉬고 다시 한다.
# 메일에는 고정 문구 · 판정 이름 · 플러그인 이름 · 저장소 안 경로만 넣는다. 모델이 쓴 글은 로컬 보고서에만 있다.
#
# 상태 폴더 ~/.local/state/harness-check/ (폴더 700 · 파일 600):
#   report.md · report.json   마지막 보고서
#   last-success              마지막으로 끝난 시각        enabled-at        켠 시각
#   failures                  센 실패의 시각과 횟수       gave-up           세 번 실패했거나 python3 가 없음 (성공하면 지움)
#   last-failure              마지막 실패의 시각 · 이유 · 할 일 (탭으로 나눔, 메뉴 막대가 읽는다. 성공하면 지움)
#   skipped-busy              손으로 돌렸는데 다른 예약 작업이 도는 중이라 시작하지 못한 시각 (메뉴 막대가 한 시간만 보인다. 점검을 시작하면 지움)
#   seen.json                 이미 알린 지적              unread            아직 안 본 지적 (한 줄에 하나, 보고서를 열면 지움)
#   changelog-failed          CHANGELOG 읽기 실패를 마지막으로 센 시각과 이어진 횟수
#   last-changelog            CHANGELOG 를 마지막으로 읽은 시각. 첫 읽기부터 실패했으면 그때 보려던 범위의 시작 (다음에 며칠 치를 볼지 여기서 센다)
#   pending-mail · mail-failed   보내지 못한 메일 · 이유 (다음 평일에 보내기만 다시 하고, 보내면 지운다)
#   lock/ · work/             잠금 · 작업 폴더 (실행마다 비운다)
# 메뉴 막대 (swiftbar/dotfiles.5m.sh) 의 하네스 점검 부분은 이 파일들만 읽는다. 켜짐 파일 ~/.config/dotfiles/harness-check 의 내용이 주기 (일수) 다.
#
# 시험용 환경 변수 (앞에 HARNESS_CHECK_ 를 붙인다): NOW (epoch 초) · REPO_URL · CHANGELOG_URL · CLAUDE · PGREP · OPEN · READ_SECONDS

set -euo pipefail
umask 077

readonly STATE_DIR="${HOME:-}/.local/state/harness-check"
readonly WORK="${STATE_DIR}/work"
readonly LOCK="${STATE_DIR}/lock"
readonly LOCK_MAX_SECONDS=$((2 * 3600))
readonly PENDING_MAIL="${STATE_DIR}/pending-mail"
readonly MAIL_FAILED_FLAG="${STATE_DIR}/mail-failed"
readonly REPORT="${STATE_DIR}/report.md"
readonly UNREAD="${STATE_DIR}/unread"
readonly GAVE_UP="${STATE_DIR}/gave-up"
readonly LAST_FAILURE="${STATE_DIR}/last-failure"
readonly SKIPPED_BUSY="${STATE_DIR}/skipped-busy"
readonly ENABLED_AT="${STATE_DIR}/enabled-at"
readonly ENABLED_FLAG="${HOME:-}/.config/dotfiles/harness-check"
readonly AUTO_UPDATE_LOCK="${HOME:-}/.local/state/dotfiles-update/lock"
readonly LOG="${HOME:-}/Library/Logs/harness-check.log"
readonly MAX_LOG_BYTES=$((1024 * 1024))
readonly DEFAULT_PERIOD=30
readonly MIN_PERIOD=7
readonly MAX_PERIOD=90
readonly NO_PYTHON="python3 명령 없음"
readonly SWIFTBAR_PLUGIN="dotfiles"

readonly REPO_URL="${HARNESS_CHECK_REPO_URL:-https://github.com/socoolbear/cc-marketplace}"
readonly CHANGELOG_URL="${HARNESS_CHECK_CHANGELOG_URL:-https://github.com/anthropics/claude-code}"
readonly CLAUDE_BIN="${HARNESS_CHECK_CLAUDE:-claude}"
readonly PGREP_BIN="${HARNESS_CHECK_PGREP:-pgrep}"
readonly OPEN_BIN="${HARNESS_CHECK_OPEN:-/usr/bin/open}"
readonly NOW="${HARNESS_CHECK_NOW:-$(date +%s)}"

readonly TOTAL_SECONDS=$((35 * 60))
readonly CLONE_SECONDS=180
readonly HEALTH_SECONDS=120
readonly REPO_READ_SECONDS="${HARNESS_CHECK_READ_SECONDS:-900}"
readonly CHANGELOG_READ_SECONDS="${HARNESS_CHECK_READ_SECONDS:-600}"
readonly REPO_READ_DOLLARS=10   # 2026-12 첫 실행이 $4.98 이었고, 읽어야 하는 결정 기록이 계속 는다
readonly CHANGELOG_READ_DOLLARS=2
readonly READ_TOOLS="Read,Grep,Glob"

# 사용자의 git 설정 (주소 바꾸기 · 키체인 로그인 · 훅 틀) 을 끊고 돌린다. 공개 저장소라 인증이 필요 없다
readonly CLEAN_GIT=(env GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0)

# launchd 로 뜨면 "bash <경로>/dotfiles-machine-check", 손으로 돌리면 "bash <경로>/machine-check-scheduled.sh" 로 보인다
readonly MACHINE_CHECK_PATTERN='^([^ ]*/)?bash [^ ]*/(dotfiles-machine-check|machine-check-scheduled\.sh)( |$)'

HELPER=""
PERIOD=${DEFAULT_PERIOD}
CHECK_RUNNING=0   # 점검을 시작해 아직 결과를 적지 못했으면 1 — 도중에 죽어도 실패로 남긴다

log() {
    printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" >>"${LOG}"
}

# 로그에 남기고 손으로 돌린 사람에게도 보인다
report() {
    log "$1"
    echo "$1"
}

rotateLog() {
    [[ -f "${LOG}" ]] || return 0

    local size
    size=$(wc -c <"${LOG}" | tr -d ' ')

    if (( size > MAX_LOG_BYTES )); then
        mv -f "${LOG}" "${LOG}.1"
    fi
}

# 작업 폴더를 통째로 지우므로 홈 경로부터 확인한다
requireSafeHome() {
    if [[ -z "${HOME:-}" || "${HOME}" == "/" || "${HOME}" != /* || ! -d "${HOME}" ]]; then
        echo "ERROR: HOME 이 비었거나 안전하지 않습니다 (${HOME:-빈 값}) — 아무것도 하지 않습니다" >&2
        exit 1
    fi
}

# 인자: 초, 명령... — timeout 이 없는 장비는 perl alarm 으로, 그것도 없으면 제한 없이 돌린다
runLimited() {
    local seconds=$1
    shift

    if command -v timeout >/dev/null 2>&1; then
        timeout -k 10 "${seconds}" "$@"
    elif command -v perl >/dev/null 2>&1; then
        perl -e 'alarm shift; exec @ARGV' "${seconds}" "$@"
    else
        "$@"
    fi
}

# 인자: 이 단계의 상한 (초). 전체 상한에서 남은 시간을 넘지 않는 값을 출력한다
limitSeconds() {
    local left=$(( TOTAL_SECONDS - SECONDS ))

    (( left > 1 )) || left=1

    if (( $1 < left )); then
        echo "$1"
    else
        echo "${left}"
    fi
}

# 인자: 보조 스크립트의 하위 명령과 인자
helper() {
    python3 -I -X utf8 "${HELPER}" "$@"
}

# 메뉴 막대 항목을 바로 다시 그린다 (SwiftBar 가 떠 있을 때만 — 아니면 5분 주기에 맡긴다)
# 인자: 프레임 (선택) — 도는 "점검 중" 아이콘의 몇 번째 그림인지. 플러그인이 환경 변수 FRAME 으로 받는다
# pgrep 에 -a 가 있어야 한다: 기본은 자기 조상을 빼고 찾아서, 메뉴로 SwiftBar 가 띄운 실행에서는 SwiftBar 를 못 찾는다
refreshMenuBar() {
    local frame=${1:-}

    "${PGREP_BIN}" -aqx SwiftBar || return 0

    "${OPEN_BIN}" -g "swiftbar://refreshplugin?name=${SWIFTBAR_PLUGIN}${frame:+&FRAME=${frame}}" >/dev/null 2>&1 || true
}

# 점검이 도는 동안 메뉴 막대의 "점검 중" 아이콘을 돌린다 (scripts/dotfiles-auto-update.sh 와 같은 방법 — 바꾸면 거기도 바꾼다).
# 도중에 자동 갱신이 시작되면 그쪽이 아이콘을 돌리므로 쉰다
animateMenuBar() {
    local frame=0

    while kill -0 "$$" 2>/dev/null; do
        isLockAlive "${AUTO_UPDATE_LOCK}" || refreshMenuBar "${frame}"
        frame=$(((frame + 1) % 4))
        sleep 0.25
    done

    refreshMenuBar
}

#--------------------------------------------------------------------------
# 주기 — 켜짐 파일의 내용이 일수다
#--------------------------------------------------------------------------

# 인자: 글. 7~90 의 10진 정수인가 (앞에 0 이 붙은 것은 아니다)
isPeriod() {
    [[ "$1" =~ ^[1-9][0-9]?$ ]] && (( $1 >= MIN_PERIOD && $1 <= MAX_PERIOD ))
}

# 비었거나 범위를 벗어났으면 기본값으로 읽는다
readPeriod() {
    local days
    days=$(cat "${ENABLED_FLAG}" 2>/dev/null || true)

    if isPeriod "${days}"; then
        echo "${days}"
    else
        echo "${DEFAULT_PERIOD}"
    fi
}

#--------------------------------------------------------------------------
# 잠금
#--------------------------------------------------------------------------

# 인자: 잠금 폴더. 잡고 있는 프로세스가 살아 있는가
isLockAlive() {
    local holder
    holder=$(cat "$1/pid" 2>/dev/null || true)

    [[ -n "${holder}" ]] && kill -0 "${holder}" 2>/dev/null
}

# 우리 잠금이 2시간을 넘겼는가 (전체 상한이 35분이라 정상 실행은 넘지 않는다)
isLockExpired() {
    local started
    started=$(cat "${LOCK}/started" 2>/dev/null || true)

    [[ "${started}" =~ ^[0-9]+$ ]] && (( $(date +%s) - started > LOCK_MAX_SECONDS ))
}

acquireLock() {
    if ! mkdir "${LOCK}" 2>/dev/null; then
        if isLockAlive "${LOCK}" && ! isLockExpired; then
            return 1
        fi

        log "잠금: 죽었거나 2시간이 넘은 실행의 잠금을 치움"
        rm -rf "${LOCK}"
        mkdir "${LOCK}" 2>/dev/null || return 1
    fi

    echo $$ >"${LOCK}/pid"
    date +%s >"${LOCK}/started"
}

releaseLock() {
    [[ "$(cat "${LOCK}/pid" 2>/dev/null || true)" == "$$" ]] || return 0

    rm -rf "${LOCK}"
}

# 다시 그리기는 잠금을 푼 뒤에 한다 — 메뉴 막대가 잠금으로 도는 중인지 본다
onExit() {
    if (( CHECK_RUNNING == 1 )); then
        CHECK_RUNNING=0
        recordFailure unknown || true
    fi

    releaseLock
    refreshMenuBar
}

# 주간 장비 점검에는 잠금이 없어 프로세스로 본다. -a 가 없으면 macOS 의 pgrep 은 자기 조상을 빼고 찾는다.
# UTF-8 환경에서는 글자가 깨진 인자를 가진 프로세스 하나 때문에 pgrep 이 오류로 끝나므로 바이트로 견주게 한다 (LC_ALL=C)
isMachineCheckRunning() {
    LC_ALL=C "${PGREP_BIN}" -u "$(id -u)" -a -f "${MACHINE_CHECK_PATTERN}" >/dev/null 2>&1
}

#--------------------------------------------------------------------------
# 메일 — 보낼 글은 보조 스크립트가 pending-mail 에 먼저 적어 둔다 (첫 줄이 제목)
#--------------------------------------------------------------------------

# 인자: 저장소. 보낼 메일이 있으면 보낸다. 못 보내면 표시를 남기고 다음 평일에 다시 보낸다
sendPendingMail() {
    [[ -f "${PENDING_MAIL}" ]] || return 0

    local subject body reason
    subject=$(head -n 1 "${PENDING_MAIL}")
    body=$(tail -n +2 "${PENDING_MAIL}")

    if reason=$(SEND_MAIL_CLAUDE="${CLAUDE_BIN}" bash "$1/scripts/send-mail.sh" "${subject}" <<<"${body}"); then
        rm -f "${PENDING_MAIL}" "${MAIL_FAILED_FLAG}"
        report "메일: 보냄"
        return 0
    fi

    printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M')" "${reason}" >"${MAIL_FAILED_FLAG}"
    report "메일: 실패 (${reason}) — 다음 평일에 보내기만 다시 함"
}

#--------------------------------------------------------------------------
# 실패 — 이유는 보조 스크립트의 고정 문구로 나눈다
#--------------------------------------------------------------------------

# 인자: 실패 이름. 실패에 더하고, 세 번째면 메일 글과 gave-up 표시를 만든다
recordFailure() {
    CHECK_RUNNING=0
    report "점검: 실패 — $(helper record-failure "${STATE_DIR}" "${NOW}" "${PERIOD}" "$1")"
}

# 인자: 실패 이름. 네트워크가 없어서 난 실패는 이유만 남기고 횟수에 넣지 않는다
failCheck() {
    if ! helper reachable "${REPO_URL}"; then
        recordFailure network
        return 0
    fi

    recordFailure "$1"
}

# python3 가 없으면 보조 스크립트를 못 쓰므로 셸이 직접 남긴다 (장비 점검이 gave-up 을, 메뉴 막대가 last-failure 를 읽는다)
recordMissingPython() {
    report "점검: 실패 — ${NO_PYTHON}"
    printf '%s\n' "${NO_PYTHON}" >"${GAVE_UP}"
    printf '%s\t%s\t%s\n' "${NOW}" "${NO_PYTHON}" "python3 를 깔거나 PATH 를 확인합니다." >"${LAST_FAILURE}"
}

# python3 가 돌아왔으면 그 표시를 치운다 — 주기가 남아 있으면 점검이 돌지 않아 다음 성공까지 남는다
clearMissingPython() {
    [[ "$(cat "${GAVE_UP}" 2>/dev/null || true)" == "${NO_PYTHON}" ]] || return 0

    rm -f "${GAVE_UP}" "${LAST_FAILURE}"
}

#--------------------------------------------------------------------------
# 점검
#--------------------------------------------------------------------------

# 작업 폴더를 비우고 새로 만든다. 지우는 것은 이 고정 경로 하나뿐이다
resetWork() {
    rm -rf "${HOME}/.local/state/harness-check/work"
    mkdir -p "${WORK}/bin" "${WORK}/out" "${WORK}/repo-read/materials" "${WORK}/changelog-read"
}

# clone 안의 health.sh 를 돌려 재료로 남긴다. 끝까지 돌지 못하면 파일을 두지 않는다 (보고서에 확인 불가로 적힌다)
collectHealth() {
    local output="${WORK}/repo-read/materials/health.txt"
    local exitCode=0

    (cd "${WORK}/repo-read/repo" && runLimited "$(limitSeconds "${HEALTH_SECONDS}")" "${CLEAN_GIT[@]}" bash scripts/health.sh) \
        >"${output}" 2>>"${LOG}" </dev/null || exitCode=$?

    # 지적이 있으면 1 로 끝나므로, 끝줄 (FAIL n건) 이 나왔는지로 끝까지 돌았는지 본다
    if ! grep -qE '^FAIL [0-9]+' "${output}"; then
        rm -f "${output}"
        log "재료: health.sh 를 끝까지 돌리지 못함 (exit ${exitCode})"
    fi
}

# 인자: 주소, 받을 폴더, git clone 옵션...
cloneFresh() {
    local url=$1
    local target=$2
    shift 2

    runLimited "$(limitSeconds "${CLONE_SECONDS}")" "${CLEAN_GIT[@]}" git clone --quiet "$@" "${url}" "${target}" </dev/null >>"${LOG}" 2>&1
}

# 인자: 읽기 이름 (repo · changelog), 비용 상한 (달러), 시간 상한 (초).
# 작업 폴더의 <이름>-read 에서 모델을 돌리고 결과를 출력한다 — ok 또는 실패 이름
runRead() {
    local name=$1
    local dollars=$2
    local seconds=$3
    local exitCode=0

    if ! command -v "${CLAUDE_BIN}" >/dev/null 2>&1; then
        echo "command"
        return 0
    fi

    (cd "${WORK}/${name}-read" && runLimited "$(limitSeconds "${seconds}")" "${CLAUDE_BIN}" -p \
        --model opus \
        --restricted \
        --safe-mode \
        --strict-mcp-config \
        --tools "${READ_TOOLS}" \
        --permission-mode dontAsk \
        --allowedTools "${READ_TOOLS}" \
        --no-session-persistence \
        --max-budget-usd "${dollars}" \
        --output-format json \
        --json-schema "$(cat "${WORK}/out/${name}.schema.json")" \
        <"${WORK}/out/${name}.prompt.txt" >"${WORK}/out/${name}.json" 2>>"${LOG}") || exitCode=$?

    helper check-result "${WORK}" "${name}" "${exitCode}" 2>>"${LOG}" || echo "unknown"
}

# CHANGELOG 를 받아 읽고 결과를 출력한다 — ok · none (볼 줄이 없음) · 실패 이름
readChangelog() {
    local since prepared

    since=$(helper changelog-since "${WORK}" "${NOW}" 2>>"${LOG}") || { echo "unknown"; return 0; }
    cloneFresh "${CHANGELOG_URL}" "${WORK}/changelog-clone" --filter=blob:none --no-checkout --shallow-since="${since}" || { echo "clone"; return 0; }

    # 여기서도 필요한 blob 을 더 받으므로 시간 상한을 둔다
    prepared=$(runLimited "$(limitSeconds "${CLONE_SECONDS}")" "${CLEAN_GIT[@]}" \
        python3 -I -X utf8 "${HELPER}" prepare-changelog "${WORK}" "${NOW}" 2>>"${LOG}") || { echo "clone"; return 0; }

    if [[ "${prepared}" == "none" ]]; then
        echo "none"
        return 0
    fi

    runRead changelog "${CHANGELOG_READ_DOLLARS}" "${CHANGELOG_READ_SECONDS}"
}

# 점검 한 번. 끝까지 가면 보고서 · 완료 표시 · (필요하면) 보낼 메일을 남긴다
runCheck() {
    local exitCode=0
    local repoOutcome changelogOutcome

    CHECK_RUNNING=1
    rm -f "${SKIPPED_BUSY}"
    report "점검: 시작"
    animateMenuBar >/dev/null 2>&1 &   # 메뉴 막대에 "점검 중" 을 바로 띄우고 아이콘을 돌린다

    if ! cloneFresh "${REPO_URL}" "${WORK}/repo-read/repo"; then
        failCheck clone
        return 0
    fi

    collectHealth
    "${CLEAN_GIT[@]}" python3 -I -X utf8 "${HELPER}" prepare-repo "${WORK}" "${HOME}" "${NOW}" "${PERIOD}" 2>>"${LOG}" || exitCode=$?

    if (( exitCode == 3 )); then
        failCheck table
        return 0
    elif (( exitCode != 0 )); then
        failCheck unknown
        return 0
    fi

    log "저장소 읽기: 시작"
    repoOutcome=$(runRead repo "${REPO_READ_DOLLARS}" "${REPO_READ_SECONDS}")

    if [[ "${repoOutcome}" != "ok" ]]; then
        failCheck "${repoOutcome}"
        return 0
    fi

    log "CHANGELOG 읽기: 시작"
    changelogOutcome=$(readChangelog)
    log "CHANGELOG 읽기: ${changelogOutcome}"

    if ! helper finish "${WORK}" "${STATE_DIR}" "${NOW}" "${PERIOD}" "${changelogOutcome}" "${SECONDS}" >"${WORK}/out/summary.txt" 2>>"${LOG}"; then
        failCheck unknown
        return 0
    fi

    CHECK_RUNNING=0
    report "점검: 끝 — $(cat "${WORK}/out/summary.txt")"
}

#--------------------------------------------------------------------------
# 명령
#--------------------------------------------------------------------------

# 인자: 주기 (빈 값이면 지금 주기, 꺼져 있었으면 기본값)
enable() {
    local period=${1:-$(readPeriod)}
    local next

    mkdir -p "$(dirname "${ENABLED_FLAG}")" "${STATE_DIR}"
    chmod 700 "${STATE_DIR}"

    # 이미 켜져 있으면 켠 시각을 그대로 둔다 (오래 안 돌았는지를 장비 점검이 이 시각으로 센다)
    if [[ ! -f "${ENABLED_FLAG}" || ! -f "${ENABLED_AT}" ]]; then
        printf '%s\n' "${NOW}" >"${ENABLED_AT}"
    fi

    printf '%s\n' "${period}" >"${ENABLED_FLAG}"
    next=$(helper next-date "${STATE_DIR}" "${NOW}" "${period}" 2>/dev/null) || next=""   # python3 가 없어도 켜지게 한다
    echo "켜져 있습니다. 주기: ${period}일${next:+ · 다음 점검: ${next}쯤} (평일 15:30, 예약 작업은 make sync 가 겁니다). 지금 돌리기: make harness-check"
    refreshMenuBar
}

# 인자: --enable 뒤의 인자들
enableWithOptions() {
    if (( $# == 0 )); then
        enable ""
        return 0
    fi

    [[ "$1" == "--every" ]] && (( $# <= 2 )) || usage

    if ! isPeriod "${2:-}"; then
        echo "주기는 ${MIN_PERIOD}~${MAX_PERIOD}일의 정수여야 합니다 (받은 값: '${2:-}'). 아무것도 바꾸지 않았습니다." >&2
        exit 2
    fi

    enable "$2"
}

disable() {
    rm -f "${ENABLED_FLAG}" "${ENABLED_AT}"
    echo "껐습니다. 지난 보고서와 기록은 그대로 둡니다."
    refreshMenuBar
}

# 인자: 보고서를 보이는 명령... 보였으면 안 본 지적 표시를 지운다. 꺼진 장비에서도 지난 보고서는 볼 수 있다
showReport() {
    if [[ ! -f "${REPORT}" ]]; then
        echo "아직 보고서가 없습니다."
        return 0
    fi

    if ! "$@" "${REPORT}"; then
        echo "보고서를 열지 못했습니다: ${REPORT}" >&2
        return 1
    fi

    rm -f "${UNREAD}"
    refreshMenuBar
}

usage() {
    echo "사용법: harness-check [--enable [--every 일수] | --disable | --force | --open | --report]" >&2
    exit 2
}

# ~/.local/bin 의 링크를 따라가 저장소 위치를 찾는다 (dotfiles 를 ~/.dotfiles 밖에 둔 장비도 맞게)
findDotfiles() {
    local scriptPath="${BASH_SOURCE[0]}"

    if [[ -L "${scriptPath}" ]]; then
        scriptPath=$(readlink "${scriptPath}")
    fi

    (cd "$(dirname "${scriptPath}")/.." && pwd)
}

# 인자: 도는 중인 작업, force 또는 빈 값. 손으로 돌렸으면 메뉴 막대에도 이유를 남긴다 (누른 사람은 로그를 보지 않는다)
skipBusy() {
    if [[ -z "$2" ]]; then
        report "넘김: $1 도는 중 — 다음 평일에 다시"
        return 0
    fi

    printf '%s\n' "${NOW}" >"${SKIPPED_BUSY}"
    report "넘김: $1 도는 중 — 잠시 뒤 다시 돌리기"
}

# 인자: 저장소, force 또는 빈 값. 잠금을 잡은 뒤의 일
runLocked() {
    local dotfiles=$1
    local force=$2
    local decision

    sendPendingMail "${dotfiles}"
    decision=$(helper decide "${STATE_DIR}" "${NOW}" "${PERIOD}" "${force}")

    case "${decision}" in
        run) ;;
        waiting)
            report "넘김: 주기 (${PERIOD}일) 가 되지 않음 — 다음 점검 $(helper next-date "${STATE_DIR}" "${NOW}" "${PERIOD}")쯤"
            return 0
            ;;
        exhausted)
            report "넘김: 세 번 실패해 쉬는 중 (지금 다시: make harness-check)"
            return 0
            ;;
        *)
            report "넘김: 평일 09~19시가 아님"
            return 0
            ;;
    esac

    if isLockAlive "${AUTO_UPDATE_LOCK}"; then
        skipBusy "dotfiles 자동 갱신이" "${force}"
        return 0
    fi

    if isMachineCheckRunning; then
        skipBusy "주간 장비 점검이" "${force}"
        return 0
    fi

    # 점검이 끝날 때까지 맥이 잠들지 않게 한다
    if [[ -x /usr/bin/caffeinate ]]; then
        /usr/bin/caffeinate -i -w $$ >/dev/null 2>&1 &
    fi

    resetWork
    cp "${HELPER}" "${WORK}/bin/harness-check.py"
    HELPER="${WORK}/bin/harness-check.py"   # 도는 동안 저장소가 갱신돼도 같은 판을 쓴다

    runCheck
    sendPendingMail "${dotfiles}"
}

main() {
    local force=""

    requireSafeHome
    export PATH="${HOME}/.local/share/mise/shims:/opt/homebrew/bin:/usr/local/bin:${PATH}"

    local dotfiles
    dotfiles=$(findDotfiles)
    HELPER="${dotfiles}/scripts/harness-check.py"

    if [[ "${1:-}" == "--enable" ]]; then
        shift
        enableWithOptions "$@"
        return 0
    fi

    (( $# <= 1 )) || usage

    case "${1:-}" in
        --disable) disable; return 0 ;;
        --open) showReport "${OPEN_BIN}" -t; return $? ;;
        --report) showReport cat; return $? ;;
        --force) force="force" ;;
        "") ;;
        *) usage ;;
    esac

    if [[ ! -f "${ENABLED_FLAG}" ]]; then
        echo "이 장비에서는 꺼져 있습니다 (켜기: harness-check --enable)."
        return 0
    fi

    mkdir -p "${STATE_DIR}" "$(dirname "${LOG}")"
    chmod 700 "${STATE_DIR}"
    PERIOD=$(readPeriod)
    rotateLog

    if ! command -v python3 >/dev/null 2>&1; then
        recordMissingPython
        refreshMenuBar
        return 0
    fi

    clearMissingPython

    # 밤 · 주말에는 못 보낸 메일도 다시 보내지 않는다
    if [[ "$(helper decide "${STATE_DIR}" "${NOW}" "${PERIOD}" "${force}")" == "closed" ]]; then
        report "넘김: 평일 09~19시가 아님"
        return 0
    fi

    if ! acquireLock; then
        report "넘김: 이미 도는 중"
        return 0
    fi

    trap onExit EXIT
    runLocked "${dotfiles}" "${force}"
}

main "$@"; exit $?

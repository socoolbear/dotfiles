#!/usr/bin/env bash
#
# 이 장비의 상태 점검 (dotfiles-doctor 의 machine.sh + doctor.sh --device-only) 을 주 1회 돌리는 예약 작업 (launchd: com.socoolbear.dotfiles-machine-check).
#
# 고치기 (2026-11-23 사용자 결정) — machine.sh 는 읽기 전용으로 두고, 그 출력에서 아래 고정 문구를 찾았을 때만 여기서 고친다.
# 모델 없이 결과가 정해져 있고, 사용자 데이터 · 비밀값 · 설정을 바꾸지 않고, 다시 돌려도 같은 것만 넣는다 (나머지는 알리기만):
#   - dotfiles 의 launchd 작업이 등록되지 않음 → scripts/launchd-agents.sh sync (make sync 의 launchd 단계만 — 실행 중인 작업은 그 스크립트가 건너뛴다)
#   - dotfiles 자동 갱신이 며칠째 돌지 않음   → dotfiles-auto-update 한 번 (그 스크립트의 안전 조건 · 잠금을 그대로 탄다)
# 고친 것이 있으면 machine.sh 만 다시 돌리고, 다시 돌린 결과에 그 문구가 없으면 "고친 것", 남았으면 "직접 확인이 필요한 것" 으로 메일에 적는다.
# 끄기: DOTFILES_MACHINE_CHECK_FIX=0 (점검 · 메일만). 손으로 돌리는 make machine-check 도 같은 동작이다 (고치는 범위가 make sync · 자동 갱신과 같다).
#
# 점검 항목 (공유 계약):
#   - machine.sh — 장비 상태 점검 (플러그인 정합 · 예약 작업 · 비밀값 사본 · 비대화형 셸 node 등)
#   - doctor.sh --device-only — 장비 의존 항목만 (링크 매핑 · 끊긴 링크 · settings.json 훅 스크립트 · Claude Code 버전)
#   - 설치된 harness-rebuild analyze --usage --json — 진단 데이터로만 보고서에 붙인다.
#     휴리스틱 (미사용 후보 · 짧은 description 등) 은 [FAIL]/[WARN] · 메일 트리거로 올리지 않는다.
#     상태 폴더를 ~/.local/state/dotfiles-machine-check/harness-rebuild 로 분리해 수동 analyze 결과를 덮지 않는다.
#     설치 플러그인 · 스크립트가 없으면 status "missing", 실행 실패는 "error" 로 보고서에 남기고 계속 간다.
#
# 점검 출력은 로그에 남기고, 고친 것이 있거나 machine · doctor 의 FAIL · WARN 이 1건 이상일 때만 메일 한 통을 보낸다 (macOS 알림은 띄우지 않는다 — 2026-11-21 사용자 결정).
# 메일은 "고친 것 / 직접 확인이 필요한 것" 두 묶음이다. 자동 갱신과 함께 쓰는 scripts/send-mail.sh (claude -p + claude.ai 의 Gmail 커넥터) 로 보낸다.
# 받는 주소는 git config user.email 이고, 로그 · 저장소에 적지 않는다.
# 점검 항목 줄에는 서버 이름 · 경로가 섞일 수 있어 메일에는 건수 · 항목이 나온 영역 제목 (machine.sh · doctor.sh 의 고정 문구 + [machine] · [doctor] 접두사) · 고친 것의 고정 문구만 넣는다.
#
# 보고서: ~/.local/state/dotfiles-machine-check/{report.json,report.md,last-run} (디렉토리 700 · 파일 600).
#   report.json 골격: {"schemaVersion":1,"generatedAt":"...","host":"...","quick":false,
#     "sources":{"machine":{"exit":0,"fail":0,"warn":0},"doctor":{"exit":0,"fail":0,"warn":0},"analyze":{"status":"ok|missing|error","planPath":"..."}},
#     "summary":{"fail":0,"warn":0}}
#   비밀값 · 토큰은 넣지 않는다 (각 점검 스크립트의 마스킹 규칙을 그대로 따른다).
#
# 발송에 실패하면 다른 알림 없이 로그에 남기고 실패 표시 파일을 둔다. 다음 machine.sh 가 그 파일을 WARN 으로 낸다.
# 다음 발송이 성공하면 파일을 지운다.
#
# launchd 는 PATH 가 /usr/bin:/bin:/usr/sbin:/sbin 뿐이라 Homebrew · mise 의 명령 (claude · npm · node · jq) 을 못 찾는다.
# 그래서 여기서 PATH 를 채운다. 그래도 없는 명령은 machine.sh 가 WARN 으로 낸다.
#
# 즉시 실행: dotfiles-machine-check (make machine-check)
# 메일만 시험: dotfiles-machine-check --test-mail (두 묶음 본문의 예를 "(시험)" 제목으로 — 점검 · 고치기는 하지 않음)

set -euo pipefail

readonly LOG="${HOME}/Library/Logs/dotfiles-machine-check.log"
readonly MAX_LOG_BYTES=$((1024 * 1024))
readonly STATE_DIR="${HOME}/.local/state/dotfiles-machine-check"
readonly REPORT_JSON="${STATE_DIR}/report.json"
readonly REPORT_MD="${STATE_DIR}/report.md"
readonly LAST_RUN="${STATE_DIR}/last-run"
readonly MAIL_FAILED_FLAG="${STATE_DIR}/mail-failed"
readonly ANALYZE_STATE_DIR="${STATE_DIR}/harness-rebuild"
readonly ANALYZE_PLUGIN="harness-rebuild@socoolbear-cc-marketplace"
readonly CLAUDE_BIN="${MACHINE_CHECK_CLAUDE:-claude}"   # 실패 경로 시험용으로 바꿀 수 있다
readonly FIX_ENABLED="${DOTFILES_MACHINE_CHECK_FIX:-1}"
readonly FIX_NAMES="launchd auto-update"   # 이 순서로 고친다 — 자동 갱신 작업이 빠졌으면 다시 건 뒤에 갱신을 돌린다
readonly CLAUDE_DIR="${CLAUDE_CONFIG_DIR:-${HOME}/.claude}"
readonly INSTALLED_PLUGINS="${CLAUDE_DIR}/plugins/installed_plugins.json"

MACHINE_OUTPUT=""
MACHINE_EXIT=0
DOCTOR_OUTPUT=""
DOCTOR_EXIT=0
ANALYZE_STATUS="missing"
ANALYZE_PLAN_PATH=""
ANALYZE_OUT_FILE=""
COMBINED_OUTPUT=""
TOTAL_FAIL=0
TOTAL_WARN=0
MACHINE_FAIL=0
MACHINE_WARN=0
DOCTOR_FAIL=0
DOCTOR_WARN=0

log() {
    printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" >>"${LOG}"
}

fileSize() {
    stat -f%z "$1" 2>/dev/null || stat -c%s "$1" 2>/dev/null || wc -c <"$1" | tr -d ' '
}

rotateLog() {
    [[ -f "${LOG}" ]] || return 0

    local size
    size=$(fileSize "${LOG}")

    if (( size > MAX_LOG_BYTES )); then
        mv -f "${LOG}" "${LOG}.1"
    fi
}

ensureStateDir() {
    mkdir -p "${STATE_DIR}"
    chmod 700 "${STATE_DIR}"
}

markMailFailed() {
    local reason=$1

    ensureStateDir
    printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M')" "${reason}" >"${MAIL_FAILED_FLAG}"
    chmod 600 "${MAIL_FAILED_FLAG}"
    log "메일: 실패 (${reason})"
}

# 인자: 저장소, 제목, 본문. 자동 갱신과 함께 쓰는 scripts/send-mail.sh 로 보낸다. 못 보냈으면 이유를 출력하고 1
sendMail() {
    SEND_MAIL_CLAUDE="${CLAUDE_BIN}" bash "$1/scripts/send-mail.sh" "$2" <<<"$3"
}

# 인자: 점검 출력 (절 제목은 [machine] · [doctor] 접두사가 붙어 있음). FAIL · WARN 이 나온 영역 제목을 쉼표로 잇는다
listProblemAreas() {
    awk '
        /^## / { area = substr($0, 4); next }
        /^\[(FAIL|WARN)\]/ && area != "" && !(area in seen) { seen[area] = 1; areas = areas (areas == "" ? "" : ", ") area }
        END { print areas }
    ' <<<"$1"
}

machineName() {
    scutil --get LocalHostName 2>/dev/null || hostname -s 2>/dev/null || hostname 2>/dev/null || printf 'unknown'
}

#--------------------------------------------------------------------------
# 고치기 — 이름마다 찾는 문구 (machine.sh 출력의 고정 문구) · 고치는 명령 · 메일에 넣는 고정 문구
#--------------------------------------------------------------------------

# 인자: 고칠 것 이름. machine.sh 출력에서 찾는 문구 (grep -E). 고친 뒤 다시 돌린 점검에 이 문구가 없으면 고친 것이다
fixPattern() {
    case "$1" in
        (launchd) printf '%s' '^\[FAIL\] launchd 작업이 등록되지 않음: ' ;;
        (auto-update) printf '%s' '^\[WARN\] dotfiles 자동 갱신: [0-9]+일 넘게 돌지 않음' ;;
    esac
}

# 인자: 고칠 것 이름. 고쳤을 때 메일에 넣는 한 줄
fixedText() {
    case "$1" in
        (launchd) printf '%s' "등록되지 않은 dotfiles 예약 작업을 다시 걸었습니다 (make sync 의 launchd 단계)" ;;
        (auto-update) printf '%s' "며칠째 돌지 않은 dotfiles 자동 갱신을 한 번 돌렸습니다 (결과: make auto-update-log)" ;;
    esac
}

# 인자: 고칠 것 이름. 고치려 했지만 남았을 때 메일에 넣는 한 줄
leftText() {
    case "$1" in
        (launchd) printf '%s' "등록되지 않은 dotfiles 예약 작업 — 다시 걸었지만 여전히 등록되지 않음 (make sync)" ;;
        (auto-update) printf '%s' "며칠째 돌지 않은 dotfiles 자동 갱신 — 한 번 돌렸지만 그대로임 (make auto-update-log)" ;;
    esac
}

# 인자: 저장소, 고칠 것 이름. 출력은 로그로 보낸다
runFix() {
    case "$2" in
        (launchd) bash "$1/scripts/launchd-agents.sh" sync ;;
        (auto-update) bash "$1/scripts/dotfiles-auto-update.sh" ;;
    esac
}

# 인자: 저장소, 점검 출력. 찾는 문구가 나온 것을 고치고, 고치려 한 이름을 한 줄에 하나씩 출력한다
runFixes() {
    local dotfiles=$1
    local output=$2
    local name exitCode

    for name in ${FIX_NAMES}; do
        grep -qE "$(fixPattern "${name}")" <<<"${output}" || continue

        log "고치기: ${name} 시작"
        exitCode=0
        runFix "${dotfiles}" "${name}" >>"${LOG}" 2>&1 || exitCode=$?
        log "고치기: ${name} 끝 (exit ${exitCode})"
        printf '%s\n' "${name}"
    done
}

#--------------------------------------------------------------------------
# 점검 실행 · analyze 진단
#--------------------------------------------------------------------------

# 인자: 저장소. machine.sh 를 돌려 출력을 로그에 남기고 전역에 담는다
runMachineCheck() {
    local exitCode=0
    MACHINE_OUTPUT=$(DOTFILES="$1" bash "$1/.claude/skills/dotfiles-doctor/scripts/machine.sh" 2>&1) || exitCode=$?
    printf '%s\n' "${MACHINE_OUTPUT}" >>"${LOG}"
    MACHINE_EXIT=${exitCode}
}

# 인자: 저장소. doctor.sh --device-only 를 돌려 출력을 로그에 남기고 전역에 담는다
runDoctorCheck() {
    local exitCode=0
    DOCTOR_OUTPUT=$(DOTFILES="$1" bash "$1/.claude/skills/dotfiles-doctor/scripts/doctor.sh" --device-only 2>&1) || exitCode=$?
    printf '%s\n' "${DOCTOR_OUTPUT}" >>"${LOG}"
    DOCTOR_EXIT=${exitCode}
}

# installed_plugins.json 에서 harness-rebuild 설치 경로의 analyze 스크립트를 찾는다. 없으면 1
analyzeScript() {
    [[ -f "${INSTALLED_PLUGINS}" ]] || return 1
    command -v jq >/dev/null 2>&1 || return 1

    local installPath script
    installPath=$(jq -r --arg id "${ANALYZE_PLUGIN}" '
        (.plugins[$id] // []) as $entries
        | ([ $entries[] | select((.scope // "user") == "user") ] | last) as $user
        | (($user // ($entries | .[-1])) // null) | .installPath // empty
    ' "${INSTALLED_PLUGINS}" 2>/dev/null || true)

    [[ -n "${installPath}" ]] || return 1
    script="${installPath}/skills/harness-rebuild/scripts/harness-rebuild.sh"
    [[ -f "${script}" ]] || return 1
    printf '%s\n' "${script}"
}

# analyze 출력 임시 파일을 지운다 (실패 · 중단 시 남기지 않는다)
cleanupAnalyzeOutput() {
    [[ -n "${ANALYZE_OUT_FILE}" ]] || return 0

    rm -f -- "${ANALYZE_OUT_FILE}"
    ANALYZE_OUT_FILE=""
}

# 설치된 harness-rebuild analyze --usage --json 을 진단 데이터로만 돌린다. 실패 · 없음은 보고서에 남기고 계속한다
runAnalyze() {
    local script exitCode=0

    ANALYZE_STATUS="missing"
    ANALYZE_PLAN_PATH=""

    if ! script=$(analyzeScript); then
        log "analyze: 설치된 ${ANALYZE_PLUGIN} 없음 (missing) — 건너뜀"
        return 0
    fi

    mkdir -p "${ANALYZE_STATE_DIR}"
    chmod 700 "${ANALYZE_STATE_DIR}"
    if ! ANALYZE_OUT_FILE=$(mktemp "${STATE_DIR}/analyze.out.XXXXXX"); then
        ANALYZE_STATUS="error"
        ANALYZE_OUT_FILE=""
        log "analyze: 임시 파일을 만들지 못함 (mktemp)"
        return 0
    fi

    trap cleanupAnalyzeOutput EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM

    HARNESS_REBUILD_STATE_DIR="${ANALYZE_STATE_DIR}" bash "${script}" analyze --usage --json >"${ANALYZE_OUT_FILE}" 2>>"${LOG}" || exitCode=$?

    if (( exitCode == 0 )); then
        ANALYZE_STATUS="ok"
        if [[ -f "${ANALYZE_STATE_DIR}/plan.json" ]]; then
            ANALYZE_PLAN_PATH="${ANALYZE_STATE_DIR}/plan.json"
        fi
        log "analyze: 성공 (plan: ${ANALYZE_PLAN_PATH:-없음})"
    else
        ANALYZE_STATUS="error"
        log "analyze: 실행 실패 (exit ${exitCode})"
    fi

    cleanupAnalyzeOutput
    trap - EXIT HUP INT TERM
}

# plan.json 의 skillUsage 요약 한 줄 (진단 참고용 — FAIL/WARN 아님). 없으면 빈 값
analyzeDiagnosticLine() {
    [[ -n "${ANALYZE_PLAN_PATH}" && -f "${ANALYZE_PLAN_PATH}" ]] || return 0
    command -v jq >/dev/null 2>&1 || return 0

    jq -r '
        if (.skillUsage // null) == null then empty
        else
            "안 씀 후보 플러그인 \((.skillUsage.unusedPlugins // []) | length)개 · 스킬 \((.skillUsage.unusedSkills // []) | length)개 · 호출 \((.skillUsage.invocationTotal // 0))회"
        end' "${ANALYZE_PLAN_PATH}" 2>/dev/null || true
}

# 인자: 점검 출력, 접두사. '## ' 절 제목에 접두사를 붙여 합친 출력에서 절 목록이 섞이지 않게 한다
prefixAreas() {
    local output=$1
    local prefix=$2
    [[ -n "${output}" ]] || return 0

    awk -v prefix="${prefix}" '/^## / { print "## " prefix " " substr($0, 4); next } { print }' <<<"${output}"
}

countStatusLines() {
    local status=$1
    local output=$2
    grep -c "^\[${status}\]" <<<"${output}" || true
}

combineOutputs() {
    local machinePrefixed doctorPrefixed

    machinePrefixed=$(prefixAreas "${MACHINE_OUTPUT}" "[machine]")
    doctorPrefixed=$(prefixAreas "${DOCTOR_OUTPUT}" "[doctor]")

    COMBINED_OUTPUT="${machinePrefixed}"
    if [[ -n "${doctorPrefixed}" ]]; then
        COMBINED_OUTPUT+=$'\n'"${doctorPrefixed}"
    fi

    MACHINE_FAIL=$(countStatusLines FAIL "${MACHINE_OUTPUT}")
    MACHINE_WARN=$(countStatusLines WARN "${MACHINE_OUTPUT}")
    DOCTOR_FAIL=$(countStatusLines FAIL "${DOCTOR_OUTPUT}")
    DOCTOR_WARN=$(countStatusLines WARN "${DOCTOR_OUTPUT}")
    TOTAL_FAIL=$(( MACHINE_FAIL + DOCTOR_FAIL ))
    TOTAL_WARN=$(( MACHINE_WARN + DOCTOR_WARN ))
}

#--------------------------------------------------------------------------
# 보고서 (report.json · report.md · last-run)
#--------------------------------------------------------------------------

writeReport() {
    local generatedAt host diagnostic tmp

    ensureStateDir
    generatedAt=$(date -u '+%Y-%m-%dT%H:%M:%SZ')
    host=$(machineName)

    tmp="${REPORT_JSON}.tmp.$$"
    jq -n \
        --arg generatedAt "${generatedAt}" \
        --arg host "${host}" \
        --argjson machineExit "${MACHINE_EXIT}" \
        --argjson machineFail "${MACHINE_FAIL}" \
        --argjson machineWarn "${MACHINE_WARN}" \
        --argjson doctorExit "${DOCTOR_EXIT}" \
        --argjson doctorFail "${DOCTOR_FAIL}" \
        --argjson doctorWarn "${DOCTOR_WARN}" \
        --arg analyzeStatus "${ANALYZE_STATUS}" \
        --arg analyzePlanPath "${ANALYZE_PLAN_PATH}" \
        --argjson totalFail "${TOTAL_FAIL}" \
        --argjson totalWarn "${TOTAL_WARN}" \
        '{
            schemaVersion: 1,
            generatedAt: $generatedAt,
            host: $host,
            quick: false,
            sources: {
                machine: {exit: $machineExit, fail: $machineFail, warn: $machineWarn},
                doctor: {exit: $doctorExit, fail: $doctorFail, warn: $doctorWarn},
                analyze: {status: $analyzeStatus, planPath: $analyzePlanPath}
            },
            summary: {fail: $totalFail, warn: $totalWarn}
        }' >"${tmp}"
    chmod 600 "${tmp}"
    mv -f "${tmp}" "${REPORT_JSON}"

    tmp="${REPORT_MD}.tmp.$$"
    {
        printf '# dotfiles 장비 점검 보고서\n\n'
        printf -- '- 생성 시각: %s\n' "${generatedAt}"
        printf -- '- 장비: %s\n' "${host}"
        printf -- '- 요약: FAIL %s건 · WARN %s건 (analyze 는 진단 데이터로만 포함)\n\n' "${TOTAL_FAIL}" "${TOTAL_WARN}"
        if [[ -n "${COMBINED_OUTPUT}" ]]; then
            printf '%s\n\n' "${COMBINED_OUTPUT}"
        fi
        printf '## [analyze] harness-rebuild analyze 진단\n\n'
        printf -- '- 상태: %s\n' "${ANALYZE_STATUS}"
        if [[ -n "${ANALYZE_PLAN_PATH}" ]]; then
            printf -- '- plan: %s\n' "${ANALYZE_PLAN_PATH}"
        fi
        diagnostic=$(analyzeDiagnosticLine || true)
        [[ -z "${diagnostic}" ]] || printf -- '- skillUsage (참고): %s\n' "${diagnostic}"
        printf '%s\n' '- 이 절의 내용은 진단 데이터이며 FAIL/WARN · 메일 트리거에 넣지 않는다.'
    } >"${tmp}"
    chmod 600 "${tmp}"
    mv -f "${tmp}" "${REPORT_MD}"

    printf '%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" >"${LAST_RUN}"
    chmod 600 "${LAST_RUN}"
}

#--------------------------------------------------------------------------
# 메일
#--------------------------------------------------------------------------

# 인자: 장비 이름, 고친 건수, 고친 것 줄들, FAIL 건수, WARN 건수, 직접 확인할 것 줄들. 메일 본문을 출력한다
mailBody() {
    printf '%s\n' \
        "$1 의 주 1회 장비 점검 결과입니다 ($(date '+%Y-%m-%d %H:%M'))." \
        "" \
        "고친 것 ($2건)" \
        "${3:-- 없음}" \
        "" \
        "직접 확인이 필요한 것 (FAIL $4건 · WARN $5건)" \
        "${6:-- 없음}" \
        "" \
        "자세한 내용: make machine-check-log" \
        "직접 확인: Claude Code 에서 \"dotfiles 점검해줘\" (dotfiles-doctor)"
}

# 인자: 저장소, 고치려 한 이름 목록 (줄마다 하나), 마지막 결합 점검 출력 ([machine]/[doctor] 접두사 절 제목).
# 고친 것이 있거나 FAIL · WARN 이 1건 이상이면 메일을 보내고 결과를 로그 · 실패 표시 파일에 남긴다
mailResult() {
    local dotfiles=$1
    local attempted=$2
    local output=$3
    local failCount warnCount
    failCount=$(countStatusLines FAIL "${output}")
    warnCount=$(countStatusLines WARN "${output}")

    local name fixedLines="" leftLines="" fixedCount=0

    for name in ${attempted}; do
        if grep -qE "$(fixPattern "${name}")" <<<"${output}"; then
            leftLines+="- 고치려 했지만 남음: $(leftText "${name}")"$'\n'
        else
            fixedLines+="- $(fixedText "${name}")"$'\n'
            fixedCount=$(( fixedCount + 1 ))
        fi
    done

    if (( fixedCount + failCount + warnCount == 0 )); then
        log "메일: 보내지 않음 (고친 것 · FAIL · WARN 없음)"
        return 0
    fi

    local areas
    areas=$(listProblemAreas "${output}")
    (( failCount + warnCount == 0 )) || leftLines+="- 항목이 나온 영역: ${areas}"$'\n'
    fixedLines=${fixedLines%$'\n'}
    leftLines=${leftLines%$'\n'}

    local machine subject body
    machine=$(machineName)
    subject="dotfiles 장비 점검: 고친 것 ${fixedCount} · 직접 확인 $(( failCount + warnCount ))건 (${machine})"
    body=$(mailBody "${machine}" "${fixedCount}" "${fixedLines}" "${failCount}" "${warnCount}" "${leftLines}")

    local reason
    if reason=$(sendMail "${dotfiles}" "${subject}" "${body}"); then
        rm -f "${MAIL_FAILED_FLAG}"
        log "메일: 보냄 (고친 것 ${fixedCount}건)"
    else
        markMailFailed "${reason}"
    fi
}

# ~/.local/bin 의 링크를 따라가 저장소 위치를 찾는다 (dotfiles 를 ~/.dotfiles 밖에 둔 장비도 맞게)
findDotfiles() {
    local scriptPath="${BASH_SOURCE[0]}"

    if [[ -L "${scriptPath}" ]]; then
        scriptPath=$(readlink "${scriptPath}")
    fi

    (cd "$(dirname "${scriptPath}")/.." && pwd)
}

main() {
    mkdir -p "$(dirname "${LOG}")" "${STATE_DIR}"
    chmod 700 "${STATE_DIR}"
    export PATH="${HOME}/.local/share/mise/shims:/opt/homebrew/bin:/usr/local/bin:${PATH}"

    local dotfiles
    dotfiles=$(findDotfiles)

    if [[ "${1:-}" == "--test-mail" ]]; then
        local reason
        local machine body
        machine=$(machineName)
        body=$(printf '%s\n\n' "시험 메일입니다 — 아래는 꼴을 보이려는 예이고 실제 점검 결과가 아닙니다."
            mailBody "${machine}" 1 "- $(fixedText launchd)" 0 1 "- 항목이 나온 영역: 6. 비밀값 사본 (예)")

        if reason=$(sendMail "${dotfiles}" "dotfiles 장비 점검 (시험): 고친 것 1 · 직접 확인 1건 (${machine})" "${body}"); then
            log "메일 시험: 보냄"
            echo "시험 메일을 보냈습니다 (점검은 돌리지 않음, 실패 표시 파일은 건드리지 않음)."
        else
            log "메일 시험: 실패 (${reason})"
            echo "시험 메일을 보내지 못했습니다: ${reason}"
        fi
        return 0
    fi

    rotateLog

    local machineScript="${dotfiles}/.claude/skills/dotfiles-doctor/scripts/machine.sh"
    local doctorScript="${dotfiles}/.claude/skills/dotfiles-doctor/scripts/doctor.sh"

    if [[ ! -f "${machineScript}" ]]; then
        log "!!! 점검 스크립트 없음: ${machineScript} — 중단"
        markMailFailed "점검 스크립트를 찾지 못함"
        return 0
    fi

    # 점검이 끝날 때까지 맥이 잠들지 않게 한다 (깨어난 직후 실행되면 곧 다시 잠들 수 있다)
    if [[ -x /usr/bin/caffeinate ]]; then
        /usr/bin/caffeinate -i -w $$ &
    fi

    log "===== 시작 ====="

    local attempted=""
    runMachineCheck "${dotfiles}"

    if [[ "${FIX_ENABLED}" == "0" ]]; then
        log "고치기: 꺼짐 (DOTFILES_MACHINE_CHECK_FIX=0)"
    else
        attempted=$(runFixes "${dotfiles}" "${MACHINE_OUTPUT}")
    fi

    if [[ -n "${attempted}" ]]; then
        log "고친 뒤 machine.sh 만 다시 돌림"
        runMachineCheck "${dotfiles}"
    fi

    if [[ -f "${doctorScript}" ]]; then
        runDoctorCheck "${dotfiles}"
    else
        log "!!! doctor 스크립트 없음: ${doctorScript} — doctor 점검 건너뜀"
        DOCTOR_OUTPUT=""
        DOCTOR_EXIT=127
    fi

    runAnalyze
    combineOutputs

    log "결과: FAIL ${TOTAL_FAIL}건 · WARN ${TOTAL_WARN}건 · 고치려 한 것: $(paste -sd ' ' - <<<"${attempted:-없음}")"
    writeReport
    mailResult "${dotfiles}" "${attempted}" "${COMBINED_OUTPUT}"
    log "===== 완료 ====="
}

main "$@"

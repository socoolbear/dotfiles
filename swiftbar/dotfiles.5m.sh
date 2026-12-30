#!/bin/bash
#
# SwiftBar 플러그인 — dotfiles 자동 갱신 (scripts/dotfiles-auto-update.sh) 과 하네스 점검 (scripts/harness-check.sh) 의 상태를 보이고 메뉴로 다룬다.
# 파일명 규칙이 곧 설정이다: <이름>.<갱신주기>.<확장자> — 5m = 5 분마다 재실행 (두 스크립트가 시작 · 끝 등에 바로 다시 그려 달라고도 한다).
#
# 상태 파일만 읽는다 (네트워크 · git · python 호출 없음). 자동 갱신이 도는 동안에는 0.5초마다 다시 그리므로 빨라야 한다.
#
# 업데이트 부분: 갱신 스크립트가 있는 장비에서 늘 보인다. 대상마다 상태 파일의 메뉴 줄 ("<대상>: <짧은 상태>") 을, 플러그인 아래에는 갱신한 마켓플레이스를 보인다.
#   문제 (직접 확인 필요 · 실패, 하루 넘게 이어진 "받아오지 못함", 3일 넘게 돌지 않은 자동 갱신) 만 주황색이고, 그 줄의 하위 메뉴에 상세 · 시작 시각 · 이번 실행의 오류 문장을 둔다.
# 하네스 점검 부분: 켜짐 파일이 있으면 상태와 메뉴를 보인다. 없으면 업데이트 부분과 점검 명령이 있는 장비에서만 「꺼짐」 과 켜기를 보인다.
#   로그인이 풀리면 메일도 못 나가므로 (같은 claude 를 쓴다) 실패의 이유와 할 일을 여기서 보인다.
# 두 부분이 모두 없으면 아무것도 출력하지 않는다 — SwiftBar 는 빈 출력이면 메뉴 막대에 항목을 두지 않는다.
#
# 제목: 도는 중이면 진행 표시, 아니면 업데이트 문제 수 + 안 본 지적 수 (0 이면 아이콘만). 어느 쪽이든 문제가 있으면 주황색.
# 어떤 문구가 와도 메뉴가 화면 폭을 넘지 않게 MAX_CHARS (업데이트의 대상 줄은 TARGET_MAX_CHARS) 글자에서 자른다.
#
# 환경 변수: FRAME (0~7, 갱신 스크립트가 넘기는 진행 표시의 칸) · DOTFILES_MENU_NOW (시험용, epoch 초)
#
# <swiftbar.hideAbout>true</swiftbar.hideAbout>
# <swiftbar.hideRunInTerminal>true</swiftbar.hideRunInTerminal>
# <swiftbar.hideSwiftBar>true</swiftbar.hideSwiftBar>

export PATH=/usr/bin:/bin:/usr/sbin
export LC_ALL=en_US.UTF-8   # 한글을 바이트가 아니라 글자 단위로 자르게

UPDATER="${HOME}/.local/bin/dotfiles-auto-update"
UPDATE_STATE_DIR="${HOME}/.local/state/dotfiles-update"
UPDATE_STATUS="${UPDATE_STATE_DIR}/status"
UPDATE_MARKETPLACES="${UPDATE_STATE_DIR}/marketplaces"
UPDATE_LOCK="${UPDATE_STATE_DIR}/lock"
UPDATE_LOG="${HOME}/Library/Logs/dotfiles-auto-update.log"
UNREACHABLE_GRACE_SECONDS=$((24 * 3600))
STALE_SECONDS=$((3 * 24 * 3600))

ENABLED_FLAG="${HOME}/.config/dotfiles/harness-check"
STATE_DIR="${HOME}/.local/state/harness-check"
LOG="${HOME}/Library/Logs/harness-check.log"
CHECKER="${HOME}/.local/bin/harness-check"
LOCK_MAX_SECONDS=$((2 * 3600))
GRACE_DAYS=10
MAX_FAILURES=3
MAX_REST_DAYS=30

ICON=checklist
MAX_CHARS=60
TARGET_MAX_CHARS=40
TEXT_COLOR="color=#1d1d1f,#f5f5f7"   # 색을 주지 않으면 누를 수 없는 줄이라 흐려서 읽히지 않는다 (밝은 화면, 어두운 화면)
SEPARATOR=$'\x1f'   # 빈 칸이 있어도 read 가 칸을 합치지 않게 탭 대신 쓴다

NOW="${DOTFILES_MENU_NOW:-$(date +%s)}"

UPDATE_LINES=()
UPDATE_PROBLEMS=0
UPDATE_RUNNING_SINCE=""
CHECK_LINES=()
PROBLEMS=()   # 하네스 점검의 문제 — 주황 줄과 그 아래 회색 줄
RUNNING_SINCE=""
UNREAD=0

# 인자: 문구, 글자 수 (없으면 MAX_CHARS) — 글자 수에서 자르고 SwiftBar 가 설정으로 읽는 | 와 줄을 나누는 제어 문자를 바꿔 출력한다
fitLine() {
    local text=${1//[[:cntrl:]]/ }
    local limit=${2:-${MAX_CHARS}}

    (( ${#text} <= limit )) || text="${text:0:$((limit - 1))}…"

    echo "${text//|/·}"
}

# 인자: 글. 셈에 써도 되는 epoch 초인가 (0 으로 시작하면 bash 가 8진수로 읽는다)
isEpoch() {
    [[ "$1" =~ ^[1-9][0-9]{0,10}$ ]]
}

#--------------------------------------------------------------------------
# 업데이트
#--------------------------------------------------------------------------

# 인자: 대상 — 마지막 실행에서 그 대상이 남긴 오류 문장 (상태 줄 "<대상>: <상태> —" 은 빼고, git 의 긴 머리말은 줄인다)
# 로그가 1MB 까지 커지므로 바이트로 읽는다 (글자로 읽으면 몇 배 느리다). 자르는 자리는 모두 ASCII 다
lastError() {
    LC_ALL=C awk -v prefix="$1: " '
        / ===== 시작 =====$/ { found = ""; next }
        {
            text = substr($0, 21)
            if (index(text, prefix) != 1) next
            text = substr(text, length(prefix) + 1)
            if (text ~ /^(latest|updated|manual|failed|skipped|unreachable) — /) next
            found = text
        }
        END { print found }
    ' "${UPDATE_LOG}" 2>/dev/null | sed -E "s/fatal: //; s/unable to access '[^']*': //"
}

# 상태 파일을 "<종류> <대상> <메뉴 줄> <상세> <시작 epoch>" 로 바꾼다. 종류: normal · problem · last_run (메뉴 줄 자리에 실행 epoch)
# 메뉴 줄 칸 ($5) 이 없는 줄 (옛 판이 적은 줄) 은 "<대상>: <상세>" 로 쓴다
readUpdateStatus() {
    awk -F'\t' -v OFS="${SEPARATOR}" -v now="${NOW}" -v grace="${UNREACHABLE_GRACE_SECONDS}" -v stale="${STALE_SECONDS}" '
        $1 == "last_run" {
            if (now - $3 > stale) print "problem", "", sprintf("자동 갱신: %d일째 돌지 않음", (now - $3) / 86400), "", ""
            print "last_run", "", $3, "", ""
            next
        }
        length($1) == 0 { next }
        { kind = "normal"; line = (length($5) > 0 ? $5 : $1 ": " $3) }
        $2 == "manual" || $2 == "failed" { kind = "problem" }
        $2 == "unreachable" && now - $4 > grace { kind = "problem"; line = line " (하루 넘게)" }
        { print kind, $1, line, $3, $4 }
    ' "${UPDATE_STATUS}"
}

# 인자: 대상, 메뉴 줄, 상세, 시작 epoch
addUpdateProblem() {
    local target=$1
    local detail=$3
    local since=$4
    local error part
    UPDATE_PROBLEMS=$((UPDATE_PROBLEMS + 1))

    if [[ -z "${target}" ]]; then
        UPDATE_LINES+=("$(fitLine "$2" "${TARGET_MAX_CHARS}") | color=orange")
        return 0
    fi

    # 동작이 없는 줄은 SwiftBar 가 메뉴를 고쳐 그릴 때 누를 수 없게 만들어 하위 메뉴가 열리지 않는다
    UPDATE_LINES+=("$(fitLine "$2" "${TARGET_MAX_CHARS}") | color=orange refresh=true")

    # 상세는 " — " 앞뒤 (무엇 · 할 일) 를 줄로 나눠 보인다
    if [[ -n "${detail}" ]]; then
        while IFS= read -r part; do
            UPDATE_LINES+=("--$(fitLine "${part}") | ${TEXT_COLOR}")
        done <<<"${detail// — /$'\n'}"
    fi

    if isEpoch "${since}"; then
        UPDATE_LINES+=("--시작: $(date -r "${since}" '+%-m월 %-d일 %H:%M') | color=gray")
    fi

    error=$(lastError "${target}")

    if [[ -n "${error}" ]]; then
        UPDATE_LINES+=("--오류: $(fitLine "${error}") | color=gray")
    fi

    # Brewfile 표시는 사람이 make update 를 했거나 넘기기로 했을 때 지운다 (다음 자동 갱신도 깔렸는지 다시 본다)
    if [[ "${target}" == "brewfile" ]]; then
        UPDATE_LINES+=("-----")
        UPDATE_LINES+=("--확인함 (표시 지우기) | bash=${UPDATER} param1=--dismiss param2=brewfile terminal=false refresh=true")
    fi
}

# 플러그인 줄 아래에 갱신한 마켓플레이스마다 한 줄. 옛 판이 남긴 상태에는 이 기록이 없다. 문제 수는 플러그인 줄에서만 센다
addMarketplaces() {
    local name state

    [[ -f "${UPDATE_MARKETPLACES}" ]] || return 0

    while IFS=$'\t' read -r name state; do
        case "${state}" in
            latest) UPDATE_LINES+=("  $(fitLine "${name}" "${TARGET_MAX_CHARS}"): 최신 | trim=false ${TEXT_COLOR}") ;;
            failed) UPDATE_LINES+=("  $(fitLine "${name}" "${TARGET_MAX_CHARS}"): 갱신 실패 | trim=false color=orange") ;;
        esac
    done <"${UPDATE_MARKETPLACES}"
}

# 자동 갱신이 도는 중이면 "HH:MM" 을 출력한다 — 잠금의 pid 가 살아 있으면 그 잠금을 만든 시각
updateRunningSince() {
    local holder
    holder=$(cat "${UPDATE_LOCK}/pid" 2>/dev/null)

    [[ "${holder}" =~ ^[1-9][0-9]*$ ]] || return 0
    kill -0 "${holder}" 2>/dev/null || return 0

    stat -f '%Sm' -t '%H:%M' "${UPDATE_LOCK}"
}

collectUpdate() {
    local lastRun="아직 확인한 적 없음"
    local kind target line detail since
    UPDATE_RUNNING_SINCE=$(updateRunningSince)
    UPDATE_LINES+=("업데이트 | size=11 ${TEXT_COLOR}")

    if [[ -f "${UPDATE_STATUS}" ]]; then
        while IFS="${SEPARATOR}" read -r kind target line detail since; do
            case "${kind}" in
                last_run) ! isEpoch "${line}" || lastRun="마지막 확인: $(date -r "${line}" '+%-m월 %-d일 %H:%M')" ;;
                problem) addUpdateProblem "${target}" "${line}" "${detail}" "${since}" ;;
                normal) UPDATE_LINES+=("$(fitLine "${line}" "${TARGET_MAX_CHARS}") | ${TEXT_COLOR}") ;;
            esac

            [[ "${target}" != "plugins" ]] || addMarketplaces
        done < <(readUpdateStatus)
    fi

    UPDATE_LINES+=("${lastRun} | color=gray")

    if [[ -n "${UPDATE_RUNNING_SINCE}" ]]; then
        UPDATE_LINES+=("갱신 중… (${UPDATE_RUNNING_SINCE} 시작 — 끝나면 이 메뉴가 바뀜) | color=gray")
    else
        UPDATE_LINES+=("지금 업데이트 | bash=${UPDATER} terminal=false refresh=true")
    fi

    UPDATE_LINES+=("로그 열기 | bash=/usr/bin/open param1=-t param2=${UPDATE_LOG} terminal=false")
}

#--------------------------------------------------------------------------
# 하네스 점검
#--------------------------------------------------------------------------

# 인자: 상태 파일 이름. 첫 칸의 epoch 초를 출력한다. 없거나 깨졌으면 빈 글
readEpoch() {
    local epoch=""

    [[ ! -f "${STATE_DIR}/$1" ]] || read -r epoch _ <"${STATE_DIR}/$1"

    if isEpoch "${epoch}"; then
        echo "${epoch}"
    fi
}

# 인자: epoch 초, 더할 날수. 그 날짜를 YYYYMMDD 로
dateAfter() {
    date -r "$1" -v+"$2"d +%Y%m%d
}

# 인자: YYYYMMDD. "1월 28일" 꼴로
formatDay() {
    date -j -f %Y%m%d "$1" '+%-m월 %-d일'
}

# 켜짐 파일의 내용이 주기 (일수) 다. 비었거나 7~90 의 정수가 아니면 30
readPeriod() {
    local days
    days=$(cat "${ENABLED_FLAG}" 2>/dev/null)

    if [[ "${days}" =~ ^[1-9][0-9]?$ ]] && (( days >= 7 && days <= 90 )); then
        echo "${days}"
    else
        echo 30
    fi
}

# 점검이 도는 중이면 "HH:MM" 을 출력한다. 2시간이 넘은 잠금은 점검 스크립트처럼 죽은 것으로 본다 (pid 가 다른 프로세스에 다시 쓰였을 수 있다)
runningSince() {
    local holder started
    holder=$(cat "${STATE_DIR}/lock/pid" 2>/dev/null)
    started=$(readEpoch lock/started)

    [[ "${holder}" =~ ^[1-9][0-9]*$ && -n "${started}" ]] || return 0
    (( NOW - started <= LOCK_MAX_SECONDS )) || return 0
    kill -0 "${holder}" 2>/dev/null || return 0

    date -r "${started}" +%H:%M
}

# 저절로 도는 다음 날짜 (YYYYMMDD). scripts/harness-check.py 의 next_date 와 같은 셈이다 — 바꾸면 거기도 바꾼다
nextDate() {
    local next=${TODAY}
    local weekday

    # 오늘 예약 시각 (15:30) 이 지났으면 내일부터
    if (( 10#$(date -r "${NOW}" +%H%M) > 1530 )); then
        next=$(dateAfter "${NOW}" 1)
    fi

    (( DUE <= next )) || next=${DUE}
    (( ${RESUME:-0} <= next )) || next=${RESUME}

    # 주말이면 월요일로
    weekday=$(date -j -f %Y%m%d "${next}" +%u)

    if (( weekday >= 6 )); then
        next=$(date -j -v+"$((8 - weekday))"d -f %Y%m%d "${next}" +%Y%m%d)
    fi

    echo "${next}"
}

# 상태 파일에서 주기 · 마지막 점검 · 안 본 지적 · 이어진 실패를 읽는다
readCheckState() {
    local lastCounted="" failureCount="" restEnd
    TODAY=$(date -r "${NOW}" +%Y%m%d)
    PERIOD=$(readPeriod)
    LAST_SUCCESS=$(readEpoch last-success)
    DUE=0   # 주기가 지나 점검할 때가 되는 날 (YYYYMMDD). 끝난 적이 없으면 이미 됐다
    [[ -z "${LAST_SUCCESS}" ]] || DUE=$(dateAfter "${LAST_SUCCESS}" "${PERIOD}")
    RUNNING_SINCE=$(runningSince)
    UNREAD=$(grep -c . "${STATE_DIR}/unread" 2>/dev/null)
    UNREAD=${UNREAD:-0}

    # 이어진 실패 횟수와, 세 번 실패해 쉬는 중이면 다시 도는 날 (마지막으로 센 실패에서 주기만큼, 길어도 30일). 그날이 지난 기록은 세지 않는다
    FAILURES=0
    RESUME=""
    [[ ! -f "${STATE_DIR}/failures" ]] || read -r lastCounted failureCount <"${STATE_DIR}/failures"

    if isEpoch "${lastCounted}" && [[ "${failureCount}" =~ ^[1-9][0-9]{0,3}$ ]]; then
        restEnd=$(dateAfter "${lastCounted}" $((PERIOD < MAX_REST_DAYS ? PERIOD : MAX_REST_DAYS)))

        (( restEnd <= TODAY )) || FAILURES=${failureCount}
        (( FAILURES < MAX_FAILURES )) || RESUME=${restEnd}
    fi
}

collectCheckProblems() {
    local failedAt="" reason="" advice="" when skippedAt since staleDays
    [[ ! -f "${STATE_DIR}/last-failure" ]] || IFS=$'\t' read -r failedAt reason advice <"${STATE_DIR}/last-failure"

    # 하루가 지난 실패는 점검할 때가 됐을 때만 띄운다 — 주기 중간에 손으로 돌려 실패한 표시가 다음 점검까지 남지 않게
    if isEpoch "${failedAt}" && (( NOW - failedAt < 86400 || DUE <= TODAY )); then
        when=$(date -r "${failedAt}" '+%-m월 %-d일 %H:%M')
        [[ "$(date -r "${failedAt}" +%Y%m%d)" != "${TODAY}" ]] || when="오늘 $(date -r "${failedAt}" +%H:%M)"

        # 네트워크와 python3 없음은 횟수에 넣지 않는 실패다
        if [[ "${reason}" != "네트워크에 닿지 않음" && "${reason}" != "python3 명령 없음" ]]; then
            (( FAILURES == 0 )) || when="${when}, ${FAILURES}번째 실패"
            [[ -z "${RESUME}" ]] || when="${when} · 쉬는 중 ($(formatDay "${RESUME}")부터 다시)"
        fi

        PROBLEMS+=("$(fitLine "${reason:-알 수 없는 오류}") | color=orange")
        [[ -z "${advice}" ]] || PROBLEMS+=("$(fitLine "${advice}") | color=gray")
        PROBLEMS+=("${when} | color=gray")
    fi

    # 방금 「지금 점검하기」 를 눌렀는데 시작하지 못한 이유. 한 시간이 지나면 다시 누르면 되므로 치운다
    skippedAt=$(readEpoch skipped-busy)

    if [[ -n "${skippedAt}" ]] && (( NOW - skippedAt < 3600 )); then
        PROBLEMS+=("다른 예약 작업이 도는 중이라 시작하지 못함 | color=orange")
        PROBLEMS+=("잠시 뒤 「지금 점검하기」 를 다시 누릅니다. | color=gray")
    fi

    if [[ -f "${STATE_DIR}/mail-failed" ]]; then
        PROBLEMS+=("메일을 보내지 못함 (다음 평일에 다시 보냄) | color=orange")
    fi

    # 켠 뒤로 또는 마지막으로 끝난 뒤로 며칠째인가 (장비 점검 machine.sh 의 WARN 과 같은 기준)
    since=$(readEpoch enabled-at)
    since=${since:-0}
    (( ${LAST_SUCCESS:-0} <= since )) || since=${LAST_SUCCESS}
    staleDays=$(((NOW - since) / 86400))

    if (( since > 0 && staleDays > PERIOD + GRACE_DAYS )); then
        PROBLEMS+=("${staleDays}일째 끝난 점검 없음 | color=orange")
    fi
}

collectCheck() {
    local lastRun="아직 점검한 적 없음"
    local choices=(7 14 30 90)
    local days checked
    readCheckState
    collectCheckProblems
    CHECK_LINES+=("하네스 점검 | size=11 ${TEXT_COLOR}")

    if (( UNREAD > 0 )); then
        CHECK_LINES+=("새 지적 ${UNREAD}건 | ${TEXT_COLOR}")
    else
        CHECK_LINES+=("새 지적 없음 | ${TEXT_COLOR}")
    fi

    [[ -z "${LAST_SUCCESS}" ]] || lastRun="마지막 점검: $(date -r "${LAST_SUCCESS}" '+%-m월 %-d일 %H:%M')"
    CHECK_LINES+=("${lastRun} · 다음: $(formatDay "$(nextDate)")쯤 | color=gray")

    if (( ${#PROBLEMS[@]} > 0 )); then
        CHECK_LINES+=("${PROBLEMS[@]}")
    fi

    if [[ -f "${STATE_DIR}/report.md" ]]; then
        CHECK_LINES+=("보고서 열기 | bash=${CHECKER} param1=--open terminal=false refresh=true")
    else
        CHECK_LINES+=("보고서 열기 (아직 없음) | color=gray")
    fi

    if [[ -n "${RUNNING_SINCE}" ]]; then
        CHECK_LINES+=("점검 중… (${RUNNING_SINCE} 시작) | color=gray")
    else
        CHECK_LINES+=("지금 점검하기 (약 3분, \$3~6) | bash=${CHECKER} param1=--force terminal=false refresh=true")
    fi

    # 동작이 없는 줄은 SwiftBar 가 메뉴를 고쳐 그릴 때 누를 수 없게 만들어 하위 메뉴가 열리지 않는다
    CHECK_LINES+=("주기: ${PERIOD}일 | refresh=true")

    # 명령으로 정한 다른 주기도 체크로 보인다
    if [[ " ${choices[*]} " != *" ${PERIOD} "* ]]; then
        choices=("${PERIOD}" "${choices[@]}")
    fi

    for days in "${choices[@]}"; do
        checked=""
        (( days != PERIOD )) || checked=" checked=true"
        CHECK_LINES+=("--${days}일 | bash=${CHECKER} param1=--enable param2=--every param3=${days} terminal=false refresh=true${checked}")
    done

    CHECK_LINES+=("로그 열기 | bash=/usr/bin/open param1=-t param2=${LOG} terminal=false")
    CHECK_LINES+=("이 장비에서 끄기 | bash=${CHECKER} param1=--disable terminal=false refresh=true")
}

# 꺼진 장비 — 상태 파일은 읽지 않는다 (남아 있는 지적 · 실패 · 잠금이 제목의 숫자와 색을 바꾸지 않게)
collectDisabledCheck() {
    CHECK_LINES+=("하네스 점검 | size=11 ${TEXT_COLOR}")
    CHECK_LINES+=("꺼짐 | color=gray")
    CHECK_LINES+=("이 장비에서 켜기 | bash=${CHECKER} param1=--enable terminal=false refresh=true")
}

#--------------------------------------------------------------------------

printTitle() {
    local count=$((UPDATE_PROBLEMS + UNREAD))
    local fills=(0.125 0.25 0.375 0.5 0.625 0.75 0.875 1)
    local frame=7
    local color=""

    if [[ -n "${UPDATE_RUNNING_SINCE}" ]]; then
        # 갱신 스크립트가 0.5초마다 FRAME (0~7) 을 넘겨 다시 그리게 한다 — 진행 표시의 칸을 하나씩 더 채워 아이콘이 도는 것처럼 보인다
        [[ ! "${FRAME:-}" =~ ^[0-7]$ ]] || frame=${FRAME}
        echo "갱신 중… | sfimage=progress.indicator sfvalue=${fills[frame]}"
        return 0
    fi

    if [[ -n "${RUNNING_SINCE}" ]]; then
        echo "점검 중… | sfimage=progress.indicator"
        return 0
    fi

    (( UPDATE_PROBLEMS == 0 && ${#PROBLEMS[@]} == 0 )) || color=" sfcolor=orange"

    if (( count > 0 )); then
        echo "${count} | sfimage=${ICON}${color}"
    else
        echo ":${ICON}:${color:+ |${color}}"
    fi
}

[[ ! -x "${UPDATER}" ]] || collectUpdate

# 꺼짐만으로는 메뉴 막대에 항목을 만들지 않는다 — 업데이트 부분이 있을 때만 덧붙인다
if [[ -f "${ENABLED_FLAG}" ]]; then
    collectCheck
elif [[ -x "${CHECKER}" ]] && (( ${#UPDATE_LINES[@]} > 0 )); then
    collectDisabledCheck
fi

(( ${#UPDATE_LINES[@]} + ${#CHECK_LINES[@]} > 0 )) || exit 0

printTitle

if (( ${#UPDATE_LINES[@]} > 0 )); then
    echo "---"
    printf '%s\n' "${UPDATE_LINES[@]}"
fi

if (( ${#CHECK_LINES[@]} > 0 )); then
    echo "---"
    printf '%s\n' "${CHECK_LINES[@]}"
fi

#!/bin/bash
#
# SwiftBar 플러그인 — 잠자기 방지 (scripts/sleepguard-toggle.sh), dotfiles 자동 갱신 (scripts/dotfiles-auto-update.sh),
# 하네스 점검 (scripts/harness-check.sh) 의 상태를 메뉴 막대 항목 하나로 보이고 메뉴로 다룬다.
# 파일명 규칙이 곧 설정이다: <이름>.<갱신주기>.<확장자> — 5s = 5 초마다 재실행 (자동 갱신 · 점검 스크립트가 시작 · 끝 등에 바로 다시 그려 달라고도 한다).
#   이 주기가 시간을 정해 켠 잠자기 방지의 타이머이기도 하다. 이름을 바꾸면 SwiftBar 가 새 항목으로 보아 메뉴 막대의 자리가 바뀐다.
#
# 상태 파일과 pmset 만 읽는다 (네트워크 · git · python 호출 없음). 5초마다, 자동 갱신 · 점검이 도는 동안에는 0.25초마다 다시 그리므로 빨라야 한다.
#
# 메뉴: 부분마다 상태 한 줄과 동작 하나만 두고 나머지는 맨 아래 「더 보기」 에 넣는다.
#   글자색의 뜻 — 밝은 글자: 누르면 동작하거나 펼쳐짐. 회색: 상태만 보임. 빨간색: 손볼 문제 (펼치면 이유와 할 일).
# 잠자기 방지: 늘 보인다. 조회는 권한이 필요 없고, 변경 (root) 과 만료 해제는 ~/.local/bin/sleepguard 가 맡는다.
# 업데이트: 갱신 스크립트가 있는 장비에서 늘 보인다. 새 버전 확인 (1시간마다의 --check) 의 결과를 상태 줄로, 대상 · 마켓플레이스별 상태는 「더 보기」 에 보인다.
#   문제 (직접 확인 필요 · 실패, 하루 넘게 이어진 "받아오지 못함", 3일 넘게 돌지 않은 자동 갱신) 가 있으면 상태 줄 대신 문제마다 빨간 줄이다.
#   새 버전이 있는 것은 문제가 아니라 (매일 11:00 에 저절로 받는다) 제목에 화살표 배지만 붙인다.
# 하네스 점검: 켜짐 파일이 있으면 보인다. 없으면 「더 보기」 에 켜기만 둔다.
#   로그인이 풀리면 메일도 못 나가므로 (같은 claude 를 쓴다) 실패의 이유와 할 일을 여기서 보인다.
#
# 제목: 그림 하나 — 잠자기 방지 (켜졌으면 주황색 커피잔, 꺼졌으면 회색 달) 에 작은 배지를 하나만 붙인다. 글자는 없다.
#   배지는 도는 중 (위에서 아래로 흐르는 화살표) > 문제 (빨간 느낌표) > 안 본 지적 (빨간 동그라미 안의 건수) > 새 버전 (멈춘 아래 화살표) > 없음 순서다.
# 어떤 문구가 와도 메뉴가 화면 폭을 넘지 않게 MAX_CHARS (업데이트의 대상 줄은 TARGET_MAX_CHARS) 글자에서 자른다.
#
# 환경 변수: FRAME (0~7, 자동 갱신 · 점검 스크립트가 도는 동안 넘기는 진행 표시의 차례) · DOTFILES_MENU_NOW (시험용, epoch 초) · SLEEPGUARD_PMSET (시험용)
#
# <swiftbar.hideAbout>true</swiftbar.hideAbout>
# <swiftbar.hideRunInTerminal>true</swiftbar.hideRunInTerminal>
# <swiftbar.hideSwiftBar>true</swiftbar.hideSwiftBar>
# <swiftbar.hideDisablePlugin>true</swiftbar.hideDisablePlugin>
#   (끄면 시간을 정해 켠 잠자기 방지가 저절로 풀리지 않는다)

export PATH=/usr/bin:/bin:/usr/sbin
export LC_ALL=en_US.UTF-8   # 한글을 바이트가 아니라 글자 단위로 자르게

SLEEPGUARD="${HOME}/.local/bin/sleepguard"
PMSET="${SLEEPGUARD_PMSET:-/usr/bin/pmset}"

# 시간이 다 된 잠자기 방지는 여기서만 풀린다 — 아래에서 무엇이 잘못돼도 불리게 맨 먼저 한다 (안 풀리면 노트북이 가방 안에서 깨어 있다).
# 도는 중의 빠른 다시 그리기는 5초 주기를 미루므로 그때도 한 바퀴에 한 번 (첫 프레임, 1초마다) 은 부른다
if [[ -x "${SLEEPGUARD}" && ! "${FRAME:-}" =~ ^[1-7]$ ]]; then
    "${SLEEPGUARD}" tick
fi

. "${BASH_SOURCE[0]%/*}/.menu-icons.sh"   # ON_* · OFF_* — scripts/menu-icons.swift 가 미리 그린 그림 (base64)

UPDATER="${HOME}/.local/bin/dotfiles-auto-update"
UPDATE_STATE_DIR="${HOME}/.local/state/dotfiles-update"
UPDATE_STATUS="${UPDATE_STATE_DIR}/status"
UPDATE_MARKETPLACES="${UPDATE_STATE_DIR}/marketplaces"
UPDATE_AVAILABLE="${UPDATE_STATE_DIR}/available"
UPDATE_LOCK="${UPDATE_STATE_DIR}/lock"
UPDATE_LOG="${HOME}/Library/Logs/dotfiles-auto-update.log"
UNREACHABLE_GRACE_SECONDS=$((24 * 3600))
STALE_SECONDS=$((3 * 24 * 3600))
AVAILABLE_MAX_SECONDS=$((3 * 3600))

ENABLED_FLAG="${HOME}/.config/dotfiles/harness-check"
STATE_DIR="${HOME}/.local/state/harness-check"
LOG="${HOME}/Library/Logs/harness-check.log"
CHECKER="${HOME}/.local/bin/harness-check"
LOCK_MAX_SECONDS=$((2 * 3600))
GRACE_DAYS=10
MAX_FAILURES=3
MAX_REST_DAYS=30

MAX_CHARS=60
TARGET_MAX_CHARS=40
# 밝은 화면, 어두운 화면. 색을 주지 않은 줄은 동작이 있으면 밝고, 없으면 SwiftBar 가 못 누르게 해 읽기 어렵게 흐려진다
GRAY="color=#6e6e73,#a1a1a6"
RED="color=#d70015,#ff6b62"
SEPARATOR=$'\x1f'   # 빈 칸이 있어도 read 가 칸을 합치지 않게 탭 대신 쓴다

NOW="${DOTFILES_MENU_NOW:-$(date +%s)}"
TODAY=$(date -r "${NOW}" +%Y%m%d)

SLEEP_LINES=()
SLEEP_DISABLED=0
SLEEPGUARD_MISSING=0
UPDATE_LINES=()     # 첫 단계의 업데이트 부분
UPDATE_DETAILS=()   # 「더 보기」 의 업데이트 부분
UPDATE_PROBLEMS=0
UPDATE_RUNNING_SINCE=""
# 새 버전 확인의 결과 — new · none · unknown (결과가 없거나 낡았으면 모두 unknown)
DOTFILES_AVAILABLE=unknown
PLUGINS_AVAILABLE=unknown
TASKSPACE_AVAILABLE=unknown   # new 는 워크스페이스에 업데이트 반영이 남음. 쓸 결과에 줄이 없으면 (워크스페이스 없는 장비 · 옛 판) 빈 글
MARKET_STATES=()   # "<마켓플레이스>\t<상태>"
NEW_PLUGINS=()     # "<마켓플레이스>\t<플러그인>"
CHECKED_AT="아직 없음"
UPDATED_AT="아직 없음"
CHECK_LINES=()     # 첫 단계의 하네스 점검 부분
CHECK_DETAILS=()   # 「더 보기」 의 하네스 점검 부분
PROBLEMS=()        # 하네스 점검의 문제 — 빨간 줄과 그 하위 메뉴
RUNNING_SINCE=""
UNREAD=0

# 인자: 문구, 글자 수 (없으면 MAX_CHARS) — 글자 수에서 자르고 SwiftBar 가 설정으로 읽는 | 와 줄을 나누는 제어 문자를 바꿔 출력한다
fitLine() {
    local text=${1//[[:cntrl:]]/ }
    local limit=${2:-${MAX_CHARS}}

    text=${text//갱신/업데이트}   # 상태 파일의 문구 (메일 · 로그에도 쓴다) 를 메뉴의 말로

    (( ${#text} <= limit )) || text="${text:0:$((limit - 1))}…"

    echo "${text//|/·}"
}

# 인자: 글. 셈에 써도 되는 epoch 초인가 (0 으로 시작하면 bash 가 8진수로 읽는다)
isEpoch() {
    [[ "$1" =~ ^[1-9][0-9]{0,10}$ ]]
}

# 인자: epoch 초. 오늘이면 "11:00", 아니면 "12월 29일 11:00"
formatTime() {
    local stamp
    stamp=$(date -r "$1" '+%Y%m%d %-m월 %-d일 %H:%M')

    if [[ "${stamp%% *}" == "${TODAY}" ]]; then
        echo "${stamp##* }"
    else
        echo "${stamp#* }"
    fi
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

# 상태 파일을 "<종류> <대상> <메뉴 줄> <상세> <시작 epoch>" 로 바꾼다. 종류: latest · normal · problem · last_run (메뉴 줄 자리에 실행 epoch)
# 메뉴 줄 칸 ($5) 이 없는 줄 (옛 판이 적은 줄) 은 "<대상>: <상세>" 로 쓴다
readUpdateStatus() {
    awk -F'\t' -v OFS="${SEPARATOR}" -v now="${NOW}" -v grace="${UNREACHABLE_GRACE_SECONDS}" -v stale="${STALE_SECONDS}" '
        $1 == "last_run" {
            if (now - $3 > stale) print "problem", "", sprintf("자동 업데이트: %d일째 돌지 않음", (now - $3) / 86400), "", ""
            print "last_run", "", $3, "", ""
            next
        }
        length($1) == 0 { next }
        { kind = "normal"; line = (length($5) > 0 ? $5 : $1 ": " $3) }
        $2 == "latest" { kind = "latest" }
        $2 == "manual" || $2 == "failed" { kind = "problem" }
        $2 == "unreachable" && now - $4 > grace { kind = "problem"; line = line " (하루 넘게)" }
        { print kind, $1, line, $3, $4 }
    ' "${UPDATE_STATUS}"
}

# 인자: 상태 (new · unknown). 그 상태인 대상이 하나라도 있는가
hasAvailability() {
    [[ " ${DOTFILES_AVAILABLE} ${PLUGINS_AVAILABLE} ${TASKSPACE_AVAILABLE} " == *" $1 "* ]]
}

# 새 버전 확인의 결과를 읽는다. 3시간 넘게 지났거나 마지막 갱신보다 앞선 결과는 시각만 보이고 쓰지 않는다
readAvailable() {
    local checkedAt="" lastRunAt kind name state

    [[ -f "${UPDATE_AVAILABLE}" ]] || return 0

    IFS=$'\t' read -r kind checkedAt <"${UPDATE_AVAILABLE}"

    [[ "${kind}" == "checked" ]] && isEpoch "${checkedAt}" || return 0

    CHECKED_AT=$(formatTime "${checkedAt}")
    lastRunAt=$(awk -F'\t' '$1 == "last_run" { print $3 }' "${UPDATE_STATUS}" 2>/dev/null)
    isEpoch "${lastRunAt}" || lastRunAt=0

    if (( NOW - checkedAt > AVAILABLE_MAX_SECONDS || checkedAt < lastRunAt )); then
        CHECKED_AT+=" (오래됨)"
        return 0
    fi

    TASKSPACE_AVAILABLE=""

    while IFS=$'\t' read -r kind name state; do
        case "${kind}" in
            dotfiles) DOTFILES_AVAILABLE=${name} ;;
            plugins) PLUGINS_AVAILABLE=${name} ;;
            taskspace) TASKSPACE_AVAILABLE=${name} ;;
            marketplace) MARKET_STATES+=("${name}"$'\t'"${state}") ;;
            plugin) NEW_PLUGINS+=("${name}"$'\t'"${state}") ;;
        esac
    done <"${UPDATE_AVAILABLE}"

    if hasAvailability unknown || [[ "${MARKET_STATES[*]}" == *$'\tunknown'* ]]; then
        CHECKED_AT+=" (확인 못한 것 있음)"
    fi
}

# 인자: 마켓플레이스. 새 버전 확인의 상태를 출력한다
marketAvailability() {
    local entry

    for entry in "${MARKET_STATES[@]}"; do
        if [[ "${entry%$'\t'*}" == "$1" ]]; then
            echo "${entry##*$'\t'}"
            return 0
        fi
    done

    echo unknown
}

# 문제가 아닌 대상의 짧은 상태를 출력한다. 인자: 종류 (latest · normal · problem), 대상, 메뉴 줄
targetLine() {
    local available="" newText="새 버전 있음"

    case "$2" in
        dotfiles) available=${DOTFILES_AVAILABLE} ;;
        plugins) available=${PLUGINS_AVAILABLE} ;;
        taskspace)
            available=${TASKSPACE_AVAILABLE}
            newText="반영할 것 있음"
            ;;
    esac

    if [[ "$1" != "problem" && "${available}" == "new" ]]; then
        echo "${3%%: *}: ${newText}"
    elif [[ "$1" == "latest" && "${available}" == "unknown" ]]; then
        # 업데이트 때는 최신이었어도 지금 확인하지 못했으면 최신이라고 하지 않는다
        echo "${3%%: *}: 확인 못함"
    else
        echo "$3"
    fi
}

# 「더 보기」 의 대상 한 줄. 플러그인은 마켓플레이스 줄이 대신하므로 최신이 아닐 때만 따로 보인다. 인자: 종류, 대상, 메뉴 줄
addTarget() {
    local hasMarkets=0
    [[ "$2" != "plugins" ]] || addMarketplaces

    if (( hasMarkets )) && [[ "$1" == "latest" ]]; then
        return 0
    fi

    UPDATE_DETAILS+=("--$(fitLine "$(targetLine "$@")" "${TARGET_MAX_CHARS}") | ${GRAY}")
}

# 인자: 대상, 메뉴 줄, 상세, 시작 epoch
addUpdateProblem() {
    local target=$1
    local detail=$3
    local since=$4
    local error part
    UPDATE_PROBLEMS=$((UPDATE_PROBLEMS + 1))

    # 동작이 없는 줄은 SwiftBar 가 메뉴를 고쳐 그릴 때 누를 수 없게 만들어 하위 메뉴가 열리지 않는다
    UPDATE_LINES+=("$(fitLine "$2" "${TARGET_MAX_CHARS}") | ${RED} refresh=true")

    # 상세는 " — " 앞뒤 (무엇 · 할 일) 를 줄로 나눠 보인다
    if [[ -n "${detail}" ]]; then
        while IFS= read -r part; do
            UPDATE_LINES+=("--$(fitLine "${part}") | ${GRAY}")
        done <<<"${detail// — /$'\n'}"
    fi

    if isEpoch "${since}"; then
        UPDATE_LINES+=("--시작: $(date -r "${since}" '+%-m월 %-d일 %H:%M') | ${GRAY}")
    fi

    # 자동 갱신 자체가 돌지 않은 문제에는 대상도 상세도 없다
    if [[ -z "${target}" ]]; then
        UPDATE_LINES+=("--「지금 업데이트」 를 누르거나 업데이트 로그를 봅니다. | ${GRAY}")
        return 0
    fi

    error=$(lastError "${target}")

    if [[ -n "${error}" ]]; then
        UPDATE_LINES+=("--오류: $(fitLine "${error}") | ${GRAY}")
    fi

    # Brewfile 표시는 사람이 make update 를 했거나 넘기기로 했을 때 지운다 (다음 자동 갱신도 깔렸는지 다시 본다)
    if [[ "${target}" == "brewfile" ]]; then
        UPDATE_LINES+=("-----")
        UPDATE_LINES+=("--확인함 (표시 지우기) | bash=${UPDATER} param1=--dismiss param2=brewfile terminal=false refresh=true")
    fi
}

# 인자: 마켓플레이스, 마지막 업데이트의 결과 (latest · failed · 없음). 새 버전이 있으면 그 플러그인 이름을 하위 메뉴에 둔다
addMarketplace() {
    local label state="확인 못함" color="${GRAY}" names=() entry
    label=$(fitLine "$1" "${TARGET_MAX_CHARS}")

    for entry in "${NEW_PLUGINS[@]}"; do
        [[ "${entry%$'\t'*}" != "$1" ]] || names+=("----$(fitLine "${entry##*$'\t'}") | ${GRAY}")
    done

    [[ "$(marketAvailability "$1")" != "none" ]] || state="최신"

    if (( ${#names[@]} > 0 )); then
        state="새 버전 ${#names[@]}개"
        color="refresh=true"
    fi

    [[ "$2" != "failed" ]] || state="업데이트 실패"

    UPDATE_DETAILS+=("--${label}: ${state} | ${color}")
    (( ${#names[@]} == 0 )) || UPDATE_DETAILS+=("${names[@]}")
}

# 마켓플레이스마다 한 줄 — 마지막에 업데이트한 것과, 그 뒤에 더해져 새 버전 확인에만 있는 것. 한 줄이라도 있으면 hasMarkets 를 1 로 한다
addMarketplaces() {
    local name state entry seen=$'\t'

    if [[ -f "${UPDATE_MARKETPLACES}" ]]; then
        while IFS=$'\t' read -r name state; do
            [[ -n "${name}" ]] || continue
            addMarketplace "${name}" "${state}"
            seen+="${name}"$'\t'
        done <"${UPDATE_MARKETPLACES}"
    fi

    for entry in "${MARKET_STATES[@]}"; do
        name=${entry%$'\t'*}
        [[ "${seen}" != *$'\t'"${name}"$'\t'* ]] || continue
        addMarketplace "${name}" ""
        seen+="${name}"$'\t'
    done

    [[ "${seen}" == $'\t' ]] || hasMarkets=1
}

# 자동 갱신이 도는 중이면 "HH:MM" 을 출력한다 — 잠금의 pid 가 살아 있으면 그 잠금을 만든 시각
updateRunningSince() {
    local holder
    holder=$(cat "${UPDATE_LOCK}/pid" 2>/dev/null)

    [[ "${holder}" =~ ^[1-9][0-9]*$ ]] || return 0
    kill -0 "${holder}" 2>/dev/null || return 0

    stat -f '%Sm' -t '%H:%M' "${UPDATE_LOCK}"
}

# 새 버전 확인의 결과 한 구절. 하나라도 확인하지 못했으면 최신이라고 하지 않는다
availableText() {
    local count=${#NEW_PLUGINS[@]}

    [[ "${DOTFILES_AVAILABLE}" != "new" ]] || count=$((count + 1))
    [[ "${TASKSPACE_AVAILABLE}" != "new" ]] || count=$((count + 1))

    if (( count > 0 )); then
        echo "새 버전 ${count}개"
    elif ! hasAvailability unknown && [[ "${DOTFILES_AVAILABLE}" == "none" && "${PLUGINS_AVAILABLE}" == "none" ]]; then
        echo "최신"
    else
        echo "확인 못함"
    fi
}

collectUpdate() {
    local updateButton="지금 업데이트 | bash=${UPDATER} terminal=false refresh=true"
    local kind target line detail since available hasTaskspace=0
    UPDATE_RUNNING_SINCE=$(updateRunningSince)
    readAvailable
    available=$(availableText)

    if [[ -f "${UPDATE_STATUS}" ]]; then
        while IFS="${SEPARATOR}" read -r kind target line detail since; do
            if [[ "${kind}" == "last_run" ]]; then
                ! isEpoch "${line}" || UPDATED_AT=$(formatTime "${line}")
                continue
            fi

            [[ "${kind}" != "problem" ]] || addUpdateProblem "${target}" "${line}" "${detail}" "${since}"
            [[ "${target}" != "taskspace" ]] || hasTaskspace=1
            [[ -z "${target}" ]] || addTarget "${kind}" "${target}" "${line}"
        done < <(readUpdateStatus)
    fi

    # 아직 갱신이 taskspace 를 적은 적이 없어도 새 버전에 센 것은 보인다
    if (( ! hasTaskspace )) && [[ "${TASKSPACE_AVAILABLE}" == "new" ]]; then
        addTarget normal taskspace "taskspace: 반영할 것 있음"
    fi

    UPDATE_DETAILS+=("--확인 ${CHECKED_AT} · 업데이트 ${UPDATED_AT} | ${GRAY}")

    if [[ -n "${UPDATE_RUNNING_SINCE}" ]]; then
        UPDATE_LINES=("업데이트 중… (${UPDATE_RUNNING_SINCE} 시작) | ${GRAY}")
    elif (( UPDATE_PROBLEMS > 0 )); then
        UPDATE_LINES+=("${updateButton}")
    elif [[ "${available}" == "새 버전 "* ]]; then
        UPDATE_LINES=("업데이트: ${available} | ${GRAY}" "${updateButton}")
    else
        UPDATE_LINES=("업데이트: ${available} | ${GRAY}" "새 버전 확인 | bash=${UPDATER} param1=--check terminal=false refresh=true")
        UPDATE_DETAILS+=("--${updateButton}")
    fi

    UPDATE_DETAILS+=("--업데이트 로그 열기 | bash=/usr/bin/open param1=-t param2=${UPDATE_LOG} terminal=false")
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

# 인자: 문제, 하위 메뉴에 둘 줄 (할 일 · 때)...
addCheckProblem() {
    local detail
    PROBLEMS+=("$(fitLine "하네스 점검: $1") | ${RED} refresh=true")
    shift

    for detail in "$@"; do
        [[ -z "${detail}" ]] || PROBLEMS+=("--$(fitLine "${detail}") | ${GRAY}")
    done
}

collectCheckProblems() {
    local failedAt="" reason="" advice="" when skippedAt since staleDays
    [[ ! -f "${STATE_DIR}/last-failure" ]] || IFS=$'\t' read -r failedAt reason advice <"${STATE_DIR}/last-failure"

    # 하루가 지난 실패는 점검할 때가 됐을 때만 띄운다 — 주기 중간에 손으로 돌려 실패한 표시가 다음 점검까지 남지 않게
    if isEpoch "${failedAt}" && (( NOW - failedAt < 86400 || DUE <= TODAY )); then
        when=$(formatTime "${failedAt}")
        [[ "${when}" == *" "* ]] || when="오늘 ${when}"

        # 네트워크와 python3 없음은 횟수에 넣지 않는 실패다
        if [[ "${reason}" != "네트워크에 닿지 않음" && "${reason}" != "python3 명령 없음" ]]; then
            (( FAILURES == 0 )) || when="${when}, ${FAILURES}번째 실패"
            [[ -z "${RESUME}" ]] || when="${when} · 쉬는 중 ($(formatDay "${RESUME}")부터 다시)"
        fi

        addCheckProblem "${reason:-알 수 없는 오류}" "${advice}" "${when}"
    fi

    # 방금 「지금 점검하기」 를 눌렀는데 시작하지 못한 이유. 한 시간이 지나면 다시 누르면 되므로 치운다
    skippedAt=$(readEpoch skipped-busy)

    if [[ -n "${skippedAt}" ]] && (( NOW - skippedAt < 3600 )); then
        addCheckProblem "다른 예약 작업이 도는 중이라 시작하지 못함" "잠시 뒤 「지금 점검하기」 를 다시 누릅니다."
    fi

    if [[ -f "${STATE_DIR}/mail-failed" ]]; then
        addCheckProblem "메일을 보내지 못함" "다음 평일에 다시 보냅니다."
    fi

    # 켠 뒤로 또는 마지막으로 끝난 뒤로 며칠째인가 (장비 점검 machine.sh 의 WARN 과 같은 기준)
    since=$(readEpoch enabled-at)
    since=${since:-0}
    (( ${LAST_SUCCESS:-0} <= since )) || since=${LAST_SUCCESS}
    staleDays=$(((NOW - since) / 86400))

    if (( since > 0 && staleDays > PERIOD + GRACE_DAYS )); then
        addCheckProblem "${staleDays}일째 끝난 점검 없음" "「더 보기」 의 「지금 점검하기」 를 누릅니다."
    fi
}

collectCheck() {
    local item="bash=${CHECKER}"
    local lastRun="아직 점검한 적 없음"
    local unread="새 지적 없음"
    local choices=(7 14 30 90)
    local days checked
    readCheckState
    collectCheckProblems
    (( UNREAD == 0 )) || unread="새 지적 ${UNREAD}건"

    if [[ -n "${RUNNING_SINCE}" ]]; then
        CHECK_LINES+=("하네스 점검 중… (${RUNNING_SINCE} 시작) | ${GRAY}")
    else
        (( ${#PROBLEMS[@]} == 0 )) || CHECK_LINES+=("${PROBLEMS[@]}")
        # 안 본 지적은 문제가 있어도 보인다 — 제목에는 문제 배지만 떠서 여기 없으면 알 수 없다
        (( ${#PROBLEMS[@]} > 0 && UNREAD == 0 )) || CHECK_LINES+=("하네스 점검: ${unread} | ${GRAY}")
    fi

    if [[ -f "${STATE_DIR}/report.md" ]]; then
        CHECK_LINES+=("보고서 열기 | ${item} param1=--open terminal=false refresh=true")
    fi

    [[ -z "${LAST_SUCCESS}" ]] || lastRun="마지막 점검 $(date -r "${LAST_SUCCESS}" '+%-m월 %-d일')"
    CHECK_DETAILS+=("--${lastRun} · 다음 $(formatDay "$(nextDate)")쯤 | ${GRAY}")

    if [[ -z "${RUNNING_SINCE}" ]]; then
        CHECK_DETAILS+=("--지금 점검하기 (약 3분, \$3~6) | ${item} param1=--force terminal=false refresh=true")
    fi

    CHECK_DETAILS+=("--점검 주기: ${PERIOD}일 | refresh=true")

    # 명령으로 정한 다른 주기도 체크로 보인다
    if [[ " ${choices[*]} " != *" ${PERIOD} "* ]]; then
        choices=("${PERIOD}" "${choices[@]}")
    fi

    for days in "${choices[@]}"; do
        checked=""
        (( days != PERIOD )) || checked=" checked=true"
        CHECK_DETAILS+=("----${days}일 | ${item} param1=--enable param2=--every param3=${days} terminal=false refresh=true${checked}")
    done

    CHECK_DETAILS+=("--점검 로그 열기 | bash=/usr/bin/open param1=-t param2=${LOG} terminal=false")
    CHECK_DETAILS+=("--이 장비에서 점검 끄기 | ${item} param1=--disable terminal=false refresh=true")
}

#--------------------------------------------------------------------------
# 잠자기 방지
#--------------------------------------------------------------------------

isSleepDisabled() {
    [[ "$("${PMSET}" -g)" =~ SleepDisabled[[:space:]]+1 ]]
}

collectSleepguard() {
    local item="bash=${SLEEPGUARD}"

    ! isSleepDisabled || SLEEP_DISABLED=1

    if [[ ! -x "${SLEEPGUARD}" ]]; then
        SLEEPGUARD_MISSING=1
        SLEEP_LINES+=("잠자기 방지: sleepguard 미설치 | ${RED} refresh=true")
        SLEEP_LINES+=("--make sync && make sleepguard | ${GRAY}")
        return 0
    fi

    if (( SLEEP_DISABLED )); then
        SLEEP_LINES+=("잠자기 방지: 켜짐 ($("${SLEEPGUARD}" remaining)) | ${GRAY}")
        SLEEP_LINES+=("끄기 | ${item} param1=off terminal=false refresh=true")
        return 0
    fi

    SLEEP_LINES+=("잠자기 방지: 꺼짐 | ${GRAY}")
    SLEEP_LINES+=("켜기 | refresh=true")
    SLEEP_LINES+=("--1시간 | ${item} param1=on param2=60 terminal=false refresh=true")
    SLEEP_LINES+=("--4시간 | ${item} param1=on param2=240 terminal=false refresh=true")
    SLEEP_LINES+=("--무제한 | ${item} param1=on terminal=false refresh=true")
}

#--------------------------------------------------------------------------

# 배지는 하나만 — 도는 중 > 문제 > 안 본 지적 > 새 버전 > 없음
selectBadge() {
    if [[ -n "${UPDATE_RUNNING_SINCE}${RUNNING_SINCE}" ]]; then
        echo running
    elif (( UPDATE_PROBLEMS + ${#PROBLEMS[@]} + SLEEPGUARD_MISSING > 0 )); then
        echo problem
    elif (( UNREAD > 0 )); then
        echo unread
    elif hasAvailability new; then
        echo new
    else
        echo none
    fi
}

# 화살표 그림은 "밝은 막대용,어두운 막대용" 두 장이고 SwiftBar 가 메뉴 막대의 밝기에 맞춰 고른다
printTitle() {
    local frame=0
    local icon="${OFF_ICON}" problemIcon="${OFF_PROBLEM_ICON}" newIcon="${OFF_NEW_ICON}"
    local countIcons=("${OFF_COUNT_ICONS[@]}") arrowIcons=("${OFF_ARROW_ICONS[@]}")

    if (( SLEEP_DISABLED )); then
        icon="${ON_ICON}"
        problemIcon="${ON_PROBLEM_ICON}"
        newIcon="${ON_NEW_ICON}"
        countIcons=("${ON_COUNT_ICONS[@]}")
        arrowIcons=("${ON_ARROW_ICONS[@]}")
    fi

    case "$(selectBadge)" in
        running)
            [[ ! "${FRAME:-}" =~ ^[0-7]$ ]] || frame=$((FRAME % ${#arrowIcons[@]}))
            icon="${arrowIcons[frame]}"
            ;;
        problem) icon="${problemIcon}" ;;
        unread) icon="${countIcons[UNREAD < ${#countIcons[@]} ? UNREAD - 1 : ${#countIcons[@]} - 1]}" ;;
        new) icon="${newIcon}" ;;
    esac

    echo "| image=${icon}"
}

# 인자: 줄... — 구분선과 함께 출력한다. 줄이 없으면 아무것도 출력하지 않는다
printSection() {
    (( $# > 0 )) || return 0

    printf '%s\n' "---" "$@"
}

collectSleepguard
[[ ! -x "${UPDATER}" ]] || collectUpdate

# 꺼진 장비의 상태 파일은 읽지 않는다 (남아 있는 지적 · 실패 · 잠금이 제목의 배지를 바꾸지 않게)
if [[ -f "${ENABLED_FLAG}" ]]; then
    collectCheck
elif [[ -x "${CHECKER}" ]]; then
    CHECK_DETAILS+=("--이 장비에서 점검 켜기 | bash=${CHECKER} param1=--enable terminal=false refresh=true")
fi

printTitle
printSection "${SLEEP_LINES[@]}"
printSection "${UPDATE_LINES[@]}"
printSection "${CHECK_LINES[@]}"

if (( ${#UPDATE_DETAILS[@]} + ${#CHECK_DETAILS[@]} > 0 )); then
    printSection "더 보기 | refresh=true" "${UPDATE_DETAILS[@]}"
    (( ${#UPDATE_DETAILS[@]} == 0 || ${#CHECK_DETAILS[@]} == 0 )) || echo "-----"
    (( ${#CHECK_DETAILS[@]} == 0 )) || printf '%s\n' "${CHECK_DETAILS[@]}"
fi

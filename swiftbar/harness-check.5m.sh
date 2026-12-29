#!/bin/bash
#
# SwiftBar 플러그인 — 하네스 점검 (scripts/harness-check.sh) 의 상태를 보이고 메뉴로 다룬다.
# 파일명 규칙이 곧 설정이다: <이름>.<갱신주기>.<확장자> — 5m = 5 분마다 재실행 (점검의 시작 · 끝과 켜기 · 끄기 뒤에는 그 스크립트가 바로 다시 그려 달라고도 한다).
#
# 상태 파일만 읽는다 (네트워크 · git · python 호출 없음). 켜짐 파일이 없는 장비에서는 아무것도 출력하지 않는다 —
# SwiftBar 는 빈 출력이면 메뉴 막대에 항목을 두지 않는다.
#
# 제목: 도는 중이면 진행 표시, 안 본 지적이 있으면 그 수, 없으면 아이콘만. 실패했거나 오래 돌지 않았으면 주황색.
# 로그인이 풀리면 메일도 못 나가므로 (같은 claude 를 쓴다) 실패의 이유와 할 일을 여기서 보인다.
# 어떤 문구가 와도 메뉴가 화면 폭을 넘지 않게 MAX_CHARS 글자에서 자른다.
#
# 시험용 환경 변수: HARNESS_CHECK_NOW (epoch 초)
#
# <swiftbar.hideAbout>true</swiftbar.hideAbout>
# <swiftbar.hideRunInTerminal>true</swiftbar.hideRunInTerminal>
# <swiftbar.hideSwiftBar>true</swiftbar.hideSwiftBar>

export PATH=/usr/bin:/bin:/usr/sbin
export LC_ALL=en_US.UTF-8   # 한글을 바이트가 아니라 글자 단위로 자르게

ENABLED_FLAG="${HOME}/.config/dotfiles/harness-check"
STATE_DIR="${HOME}/.local/state/harness-check"
LOG="${HOME}/Library/Logs/harness-check.log"
CHECKER="${HOME}/.local/bin/harness-check"
LOCK_MAX_SECONDS=$((2 * 3600))
GRACE_DAYS=10
MAX_FAILURES=3
MAX_REST_DAYS=30
MAX_CHARS=60

[[ -f "${ENABLED_FLAG}" ]] || exit 0

NOW="${HARNESS_CHECK_NOW:-$(date +%s)}"
TODAY=$(date -r "${NOW}" +%Y%m%d)

# 인자: 문구 — 글자 수에서 자르고 SwiftBar 가 설정으로 읽는 | 와 줄을 나누는 제어 문자를 바꿔 출력한다
fitLine() {
    local text=${1//[[:cntrl:]]/ }

    (( ${#text} <= MAX_CHARS )) || text="${text:0:$((MAX_CHARS - 1))}…"

    echo "${text//|/·}"
}

# 인자: 글. 셈에 써도 되는 epoch 초인가 (0 으로 시작하면 bash 가 8진수로 읽는다)
isEpoch() {
    [[ "$1" =~ ^[1-9][0-9]{0,10}$ ]]
}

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
lastCounted=""
failureCount=""
[[ ! -f "${STATE_DIR}/failures" ]] || read -r lastCounted failureCount <"${STATE_DIR}/failures"

if isEpoch "${lastCounted}" && [[ "${failureCount}" =~ ^[1-9][0-9]{0,3}$ ]]; then
    restEnd=$(dateAfter "${lastCounted}" $((PERIOD < MAX_REST_DAYS ? PERIOD : MAX_REST_DAYS)))

    (( restEnd <= TODAY )) || FAILURES=${failureCount}
    (( FAILURES < MAX_FAILURES )) || RESUME=${restEnd}
fi

# 띄울 문제 — 주황 줄과 그 아래 회색 줄
PROBLEMS=()

failedAt=""
reason=""
advice=""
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

# 제목
if [[ -n "${RUNNING_SINCE}" ]]; then
    echo "점검 중… | sfimage=progress.indicator"
elif (( ${#PROBLEMS[@]} > 0 && UNREAD > 0 )); then
    echo "${UNREAD} | sfimage=checklist sfcolor=orange"
elif (( ${#PROBLEMS[@]} > 0 )); then
    echo ":checklist: | sfcolor=orange"
elif (( UNREAD > 0 )); then
    echo "${UNREAD} | sfimage=checklist"
else
    echo ":checklist:"
fi

echo "---"

if (( UNREAD > 0 )); then
    echo "새 지적 ${UNREAD}건 | color=#1d1d1f,#f5f5f7"   # 색을 주지 않으면 누를 수 없는 줄이라 흐려서 읽히지 않는다 (밝은 화면, 어두운 화면)
else
    echo "새 지적 없음"
fi

lastRun="아직 점검한 적 없음"
[[ -z "${LAST_SUCCESS}" ]] || lastRun="마지막 점검: $(date -r "${LAST_SUCCESS}" '+%-m월 %-d일 %H:%M')"
echo "${lastRun} · 다음: $(formatDay "$(nextDate)")쯤 | color=gray"

if (( ${#PROBLEMS[@]} > 0 )); then
    echo "---"
    printf '%s\n' "${PROBLEMS[@]}"
fi

echo "---"

if [[ -f "${STATE_DIR}/report.md" ]]; then
    echo "보고서 열기 | bash=${CHECKER} param1=--open terminal=false refresh=true"
else
    echo "보고서 열기 (아직 없음) | color=gray"
fi

if [[ -n "${RUNNING_SINCE}" ]]; then
    echo "점검 중… (${RUNNING_SINCE} 시작) | color=gray"
else
    echo "지금 점검하기 (약 3분, \$3~6) | bash=${CHECKER} param1=--force terminal=false refresh=true"
fi

# 동작이 없는 줄은 SwiftBar 가 메뉴를 고쳐 그릴 때 누를 수 없게 만들어 하위 메뉴가 열리지 않는다
echo "주기: ${PERIOD}일 | refresh=true"
CHOICES=(7 14 30 90)

# 명령으로 정한 다른 주기도 체크로 보인다
if [[ " ${CHOICES[*]} " != *" ${PERIOD} "* ]]; then
    CHOICES=("${PERIOD}" "${CHOICES[@]}")
fi

for days in "${CHOICES[@]}"; do
    checked=""
    (( days != PERIOD )) || checked=" checked=true"
    echo "--${days}일 | bash=${CHECKER} param1=--enable param2=--every param3=${days} terminal=false refresh=true${checked}"
done

echo "---"
echo "로그 열기 | bash=/usr/bin/open param1=-t param2=${LOG} terminal=false"
echo "이 장비에서 끄기 | bash=${CHECKER} param1=--disable terminal=false refresh=true"

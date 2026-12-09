#!/usr/bin/env bash
# claude-notify.sh 시험 — 판정 · 본문 다듬기 · 중복 · 기록을 확인한다.
# 실행: bash claude/scripts/claude-notify.test.sh   (훅과 같은 macOS 기본 bash 로 돌리려면 NOTIFY_BASH=/bin/bash)
#
# 실제 알림을 띄우지 않는다: 보내기는 CLAUDE_NOTIFY_SINK 파일로, 상태 폴더는 CLAUDE_NOTIFY_STATE_DIR 로 임시 폴더에 돌린다.
# tmux 를 부르지 않는다: TMUX · TMUX_PANE 을 비우고 세션 이름은 입력 cwd 의 마지막 폴더 (notify-test) 로 확인한다.
# 시각은 CLAUDE_NOTIFY_NOW 로 고정해 중복 · 되풀이 간격을 확인한다.
set -uo pipefail

SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/claude-notify.sh"
NOTIFY_BASH=$(command -v "${NOTIFY_BASH:-bash}")
WORK=$(mktemp -d "${TMPDIR:-/tmp}/claude-notify-test.XXXXXX")
readonly TAB=$'\t'
readonly LABEL="notify-test"
readonly CWD="/work/${LABEL}"
readonly BASE_NOW=1800000000

trap 'rm -rf "${WORK}"' EXIT

passed=0
failed=0
stateDir=""
sinkFile=""
status=0
stdout=""
logAdded=0
sinkAdded=0
lastLog=""
lastSink=""

# 경우마다 상태 폴더 · 알림 파일을 새로 쓴다 (중복 시험은 부르지 않고 이어서 돌린다)
resetState() {
  stateDir="${WORK}/state-$((passed + failed))"
  sinkFile="${WORK}/sink-$((passed + failed))"
  rm -rf "${stateDir}" "${sinkFile}"
}

countLines() {
  if [[ -f "$1" ]]; then
    wc -l < "$1" | tr -d ' '
    return 0
  fi

  echo 0
}

# runNotify <event> <입력> [환경 변수=값 ...]
runNotify() {
  local event="$1"
  local input="$2"
  local logBefore=""
  local sinkBefore=""

  shift 2
  logBefore=$(countLines "${stateDir}/log")
  sinkBefore=$(countLines "${sinkFile}")

  stdout=$(printf '%s' "${input}" | env -u TMUX -u TMUX_PANE -u CHILD_SESSION_MAIN -u CLAUDE_NOTIFY_DONE -u CLAUDE_NOTIFY_LABEL \
    -u CLAUDE_NOTIFY_REPEAT_MIN -u XDG_STATE_HOME \
    CLAUDE_NOTIFY_SINK="${sinkFile}" CLAUDE_NOTIFY_STATE_DIR="${stateDir}" CLAUDE_NOTIFY_NOW="${BASE_NOW}" "$@" \
    "${NOTIFY_BASH}" "${SCRIPT}" "${event}")
  status=$?
  logAdded=$(( $(countLines "${stateDir}/log") - logBefore ))
  sinkAdded=$(( $(countLines "${sinkFile}") - sinkBefore ))
  lastLog=$(tail -n 1 "${stateDir}/log" 2>/dev/null)
  lastSink=$(tail -n 1 "${sinkFile}" 2>/dev/null)
}

pass() {
  passed=$((passed + 1))
  echo "ok    $1"
}

fail() {
  failed=$((failed + 1))
  echo "FAIL  $1 — $2"
  echo "        log : ${lastLog}"
  echo "        sink: ${lastSink}"
}

# expectResult <이름> <send|skip> <이유> [본문에 들어 있어야 할 글]
expectResult() {
  local name="$1"
  local action="$2"
  local reason="$3"
  local expectedText="${4:-}"
  local loggedAction=""
  local loggedReason=""

  loggedAction=$(printf '%s' "${lastLog}" | cut -f5)
  loggedReason=$(printf '%s' "${lastLog}" | cut -f6)

  if [[ "${status}" != "0" ]]; then
    fail "${name}" "exit ${status}"
    return 0
  fi

  if [[ -n "${stdout}" ]]; then
    fail "${name}" "stdout 에 출력이 있음: ${stdout}"
    return 0
  fi

  if [[ "${logAdded}" != "1" ]]; then
    fail "${name}" "log 가 ${logAdded}줄 늘었음 (1줄이어야 함)"
    return 0
  fi

  if [[ "${loggedAction}" != "${action}" || "${loggedReason}" != "${reason}" ]]; then
    fail "${name}" "판정 ${loggedAction}/${loggedReason} (기대 ${action}/${reason})"
    return 0
  fi

  if [[ "${action}" == "skip" && "${sinkAdded}" != "0" ]]; then
    fail "${name}" "skip 인데 알림이 나감"
    return 0
  fi

  if [[ "${action}" == "send" && "${sinkAdded}" != "1" ]]; then
    fail "${name}" "send 인데 알림이 ${sinkAdded}개"
    return 0
  fi

  if [[ "${action}" == "send" && -n "${expectedText}" && "${lastSink}" != *"${expectedText}"* ]]; then
    fail "${name}" "본문에 '${expectedText}' 가 없음"
    return 0
  fi

  pass "${name}"
}

# stopInput <마지막 답> [session_id] [덧붙일 jq 식]
stopInput() {
  jq -nc --arg message "$1" --arg sessionId "${2:-s1}" --arg cwd "${CWD}" \
    "{session_id: \$sessionId, cwd: \$cwd, last_assistant_message: \$message} ${3:-}"
}

# tailLines <지금> <사용자 몫> <다음> — 꼬리표 세 줄
tailLines() {
  printf '**지금**: %s\n**사용자 몫**: %s\n**다음**: %s' "$1" "$2" "$3"
}

notificationInput() {
  jq -nc --arg type "$1" --arg message "${2:-}" --arg sessionId "${3:-s1}" --arg cwd "${CWD}" \
    '{session_id: $sessionId, cwd: $cwd, message: $message} + (if $type == "" then {} else {notification_type: $type} end)'
}

# --- stop: 사용자 몫 꼬리표 ---

resetState
runNotify stop "$(stopInput "$(printf '구현했습니다.\n\n%s' "$(tailLines '끝' '없음' '없음')")")"
expectResult "1 stop · 사용자 몫 없음 → skip done" skip "done"

resetState
runNotify stop "$(stopInput "$(printf '정리했습니다.\n\n%s' "$(tailLines '설계' '[⑥ 범위] 완료 알림을 둘지 — 추천은 끔' '없음')")")"
expectResult "2 stop · 사용자 몫 값 → send owed (세션 이름 · 값)" send owed "Claude Code${TAB}${LABEL} · 사용자 몫: [⑥ 범위] 완료 알림을 둘지 — 추천은 끔"

resetState
runNotify stop "$(stopInput "$(printf '정리했습니다.\n\n**지금**: 설계\n**사용자 몫**:\n- [⑥ 범위] 첫 항목 — 추천 A\n- [③ 글] 둘째 항목\n**다음**: 없음')")"
expectResult "3 stop · 여러 줄 불릿 → send, 첫 항목만" send owed "사용자 몫: [⑥ 범위] 첫 항목 — 추천 A"

if [[ "${lastSink}" == *"둘째 항목"* ]]; then
  fail "3 stop · 둘째 항목이 본문에 없음" "둘째 항목이 들어감"
else
  pass "3 stop · 둘째 항목이 본문에 없음"
fi

resetState
runNotify stop "$(stopInput "$(tailLines '대기' '[대기] 앞 턴의 ⑥ 질문' '[대기] 답')")"
expectResult "4 stop · [대기] (기록 없음) → send owed" send owed "사용자 몫: [대기] 앞 턴의 ⑥ 질문"

resetState
runNotify stop "$(stopInput "$(tailLines '설계' '[⑥ 범위] 값' '없음' | sed 's/^/- /')")"
expectResult "꼬리표 앞 '- ' 도 꼬리표" send owed "사용자 몫: [⑥ 범위] 값"

resetState
runNotify stop "$(stopInput "$(printf '끝.\n\n- **사용자 몫**： 없음.\n**다음**: 없음')")"
expectResult "전각 콜론 · '없음.' → skip done" skip "done"

# --- stop: 꼬리표 없는 질문 · 요청 ---

resetState
runNotify stop "$(stopInput "$(printf '두 안을 비교했습니다.\n\n어느 쪽으로 할까요?')")"
expectResult "5 stop · 꼬리표 없이 '할까요?' → send question" send question "${LABEL} · 어느 쪽으로 할까요?"

resetState
runNotify stop "$(stopInput "$(printf '초안을 만들었습니다.\n배포 계획을 승인해 주세요.')")"
expectResult "6 stop · 꼬리표 없이 '승인해 주세요.' → send question" send question "배포 계획을 승인해 주세요."

resetState
runNotify stop "$(stopInput "$(printf '파일을 고쳤습니다.\n\n시험이 통과했습니다.')")"
expectResult "7 stop · 꼬리표 없는 평서문 → skip done" skip "done"

resetState
runNotify stop "$(stopInput "$(printf '첫 단계를 끝냈습니다.\n\n계속할까요?\n\n%s' "$(tailLines '1단계' '없음' '없음')")")"
expectResult "8 stop · 사용자 몫 없음 + 앞 줄 '계속할까요?' → send question" send question "계속할까요?"

resetState
runNotify stop "$(stopInput "$(printf '정리했습니다.\n\n제가 부탁드릴 것은 하나입니다. 담당자 답이 오면 알려 주세요.\n\n%s' "$(tailLines '대기' '없음' '없음')")")"
expectResult "8 stop · 사용자 몫 없음 + 앞 줄 부탁 말투 → send question" send question "담당자 답이 오면 알려 주세요."

resetState
runNotify stop "$(stopInput "$(printf '두 안을 비교했습니다.\n어느 쪽으로 할까요?\n추천은 가 입니다.\n\n%s' "$(tailLines '설계' '없음' '없음')")")"
expectResult "8 stop · 사용자 몫 없음 + 앞 두 줄 중 앞 줄이 질문 → send, 앞 줄이 내용" send question "${LABEL} · 어느 쪽으로 할까요?"

resetState
runNotify stop "$(stopInput "$(printf '시험이 통과했습니다.\n승인받은 조건대로 병합했습니다.\n\n%s' "$(tailLines '끝' '없음' '없음')")")"
expectResult "8 stop · 사용자 몫 없음 + '승인받은' 평서문 → skip done (좁은 부탁 말투)" skip "done"

resetState
# shellcheck disable=SC2016
runNotify stop "$(stopInput "$(printf '```\nwhat?\n```\n\n%s' "$(tailLines '끝' '없음' '없음')")")"
expectResult "8b stop · 코드 블록 울타리는 글 줄이 아님 (앞 줄 'what?' → question)" send question "what?"

resetState
runNotify stop "$(stopInput '')"
expectResult "빈 마지막 답 → skip done" skip "done"

resetState
runNotify stop "$(jq -nc --arg cwd "${CWD}" '{session_id: "s1", cwd: $cwd}')"
expectResult "마지막 답 필드 없음 → skip done" skip "done"

# --- stop: 서브에이전트 ---

resetState
runNotify stop "$(stopInput '어느 쪽으로 할까요?' s1 '+ {agent_id: "a123"}')"
expectResult "9 stop · agent_id 있음 → skip agent" skip agent

# --- stop: 중복 · 되풀이 ---

owedMessage=$(printf '정리.\n\n%s' "$(tailLines '설계' '[⑥ 범위] 완료 알림을 둘지' '없음')")
waitingMessage=$(tailLines '대기' '[대기] 앞 턴의 ⑥ 질문' '[대기] 답')
otherMessage=$(tailLines '설계' '[⑤ 구조] 기록 위치를 바꿀지' '없음')

resetState
runNotify stop "$(stopInput "${owedMessage}")"
expectResult "10 stop · 사용자 몫 처음 → send owed" send owed
runNotify stop "$(stopInput "${owedMessage}")"
expectResult "10 stop · 같은 사용자 몫 바로 다시 → skip dup" skip dup
runNotify stop "$(stopInput "${owedMessage}" s2)"
expectResult "10 stop · 다른 세션 ID → send owed" send owed
runNotify stop "$(stopInput "${owedMessage}")" CLAUDE_NOTIFY_NOW=$((BASE_NOW + 59 * 60))
expectResult "되풀이 · 같은 사용자 몫 59분 뒤 → skip dup" skip dup
runNotify stop "$(stopInput "${owedMessage}")" CLAUDE_NOTIFY_NOW=$((BASE_NOW + 61 * 60))
expectResult "되풀이 · 같은 사용자 몫 61분 뒤 → send owed-remind" send owed-remind "사용자 몫: [⑥ 범위] 완료 알림을 둘지"
runNotify stop "$(stopInput "${owedMessage}")" CLAUDE_NOTIFY_NOW=$((BASE_NOW + 70 * 60))
expectResult "되풀이 · 다시 알린 뒤 9분 → skip dup (간격은 마지막 알림부터)" skip dup
runNotify stop "$(stopInput "${waitingMessage}")" CLAUDE_NOTIFY_NOW=$((BASE_NOW + 71 * 60))
expectResult "되풀이 · 사용자 몫 알림 직후 [대기] → skip dup" skip dup
runNotify stop "$(stopInput "${otherMessage}")" CLAUDE_NOTIFY_NOW=$((BASE_NOW + 72 * 60))
expectResult "되풀이 · 다른 사용자 몫 → 바로 send owed" send owed "사용자 몫: [⑤ 구조] 기록 위치를 바꿀지"
runNotify stop "$(stopInput "${waitingMessage}")" CLAUDE_NOTIFY_NOW=$((BASE_NOW + 133 * 60))
expectResult "되풀이 · [대기] 가 61분 이어짐 → send owed-remind" send owed-remind "[대기]"
runNotify stop "$(stopInput "${otherMessage}")" CLAUDE_NOTIFY_NOW=$((BASE_NOW + 134 * 60))
expectResult "되풀이 · [대기] 알림 뒤 같은 사용자 몫 → skip dup" skip dup

resetState
runNotify stop "$(stopInput "${owedMessage}")"
runNotify stop "$(stopInput "${owedMessage}")" CLAUDE_NOTIFY_REPEAT_MIN=5 CLAUDE_NOTIFY_NOW=$((BASE_NOW + 6 * 60))
expectResult "되풀이 · CLAUDE_NOTIFY_REPEAT_MIN=5 이면 6분 뒤 → send owed-remind" send owed-remind

resetState
runNotify stop "$(stopInput '어느 쪽으로 할까요?')"
expectResult "질문 처음 → send question" send question
runNotify stop "$(stopInput '어느 쪽으로 할까요?')" CLAUDE_NOTIFY_NOW=$((BASE_NOW + 9 * 60))
expectResult "같은 질문 9분 뒤 → skip dup" skip dup
runNotify stop "$(stopInput '어느 쪽으로 할까요?')" CLAUDE_NOTIFY_NOW=$((BASE_NOW + 11 * 60))
expectResult "같은 질문 11분 뒤 → send question" send question

# --- stop: 완료 알림 설정 ---

doneMessage=$(printf '끝냈습니다.\n\n%s' "$(tailLines '끝' '없음' '없음')")
waitingNextMessage=$(printf '띄웠습니다.\n\n%s' "$(tailLines 'CI 대기' '없음' '[대기] CI 가 끝나야 — 결과 확인')")
runningTasks='+ {background_tasks: [{id: "b1", type: "shell", status: "running"}]}'

resetState
runNotify stop "$(stopInput "${doneMessage}")" CLAUDE_NOTIFY_DONE=main
expectResult "11 done=main · 메인 + 다음 없음 + 백그라운드 없음 → send done-main" send done-main "${LABEL} · 작업 완료"
runNotify stop "$(stopInput "${doneMessage}")" CLAUDE_NOTIFY_DONE=main CHILD_SESSION_MAIN=task-001
expectResult "11 done=main · 하위 세션 (CHILD_SESSION_MAIN) → skip done" skip "done"
runNotify stop "$(stopInput "${waitingNextMessage}")" CLAUDE_NOTIFY_DONE=main
expectResult "11 done=main · 다음 [대기] → skip done" skip "done"
runNotify stop "$(stopInput "${doneMessage}" s1 "${runningTasks}")" CLAUDE_NOTIFY_DONE=main
expectResult "11 done=main · running 백그라운드 → skip done" skip "done"
runNotify stop "$(stopInput "${doneMessage}" s1 '+ {background_tasks: [{id: "b1", type: "shell", status: "completed"}]}')" CLAUDE_NOTIFY_DONE=main
expectResult "11 done=main · 끝난 백그라운드만 → send done-main" send done-main
runNotify stop "$(stopInput '평서문 답입니다.')" CLAUDE_NOTIFY_DONE=main
expectResult "11 done=main · 다음 꼬리표 없음 → skip done" skip "done"

resetState
runNotify stop "$(stopInput "${waitingNextMessage}" s1 "${runningTasks}")" CLAUDE_NOTIFY_DONE=always
expectResult "12 done=always → send done-always" send done-always "작업 완료"

# --- ask ---

askOne=$(jq -nc '{session_id: "s1", cwd: "/work/notify-test", tool_name: "AskUserQuestion",
  tool_input: {questions: [{question: "좋아하는 색을 골라주세요.", header: "색", options: []}]}}')
askTwo=$(jq -nc '{session_id: "s1", cwd: "/work/notify-test", tool_name: "AskUserQuestion", agent_id: "a1",
  tool_input: {questions: [{question: "첫 질문?"}, {question: "둘째 질문?"}, {question: "셋째 질문?"}]}}')
planInput=$(jq -nc '{session_id: "s1", cwd: "/work/notify-test", tool_name: "ExitPlanMode", tool_input: {plan: "계획"}}')

resetState
runNotify ask "${askOne}"
expectResult "13 ask · 질문 1개 → send ask" send ask "${LABEL} · 질문: 좋아하는 색을 골라주세요."
runNotify ask "${askTwo}"
expectResult "13 ask · 질문 3개 (agent_id 있어도) → send '외 2개'" send ask "질문: 첫 질문? 외 2개"
runNotify ask "${planInput}"
expectResult "13 ask · ExitPlanMode → send ask" send ask "계획 승인 대기"

# --- notification ---

resetState
runNotify notification "$(notificationInput permission_prompt 'Claude needs your permission')"
expectResult "14 notification · permission_prompt 단독 → send needs-input" send needs-input "확인 필요 — Claude needs your permission"

resetState
runNotify ask "${askOne}"
runNotify notification "$(notificationInput permission_prompt 'Claude needs your permission')" CLAUDE_NOTIFY_NOW=$((BASE_NOW + 6))
expectResult "14 notification · ask 6초 뒤 permission_prompt → skip dup" skip dup
runNotify notification "$(notificationInput permission_prompt 'Claude needs your permission' s2)" CLAUDE_NOTIFY_NOW=$((BASE_NOW + 6))
expectResult "14 notification · 다른 세션의 permission_prompt → send" send needs-input
runNotify notification "$(notificationInput permission_prompt 'Claude needs your permission')" CLAUDE_NOTIFY_NOW=$((BASE_NOW + 25))
expectResult "14 notification · ask 25초 뒤 permission_prompt → send" send needs-input

resetState
runNotify notification "$(notificationInput idle_prompt 'Claude is waiting for your input')"
expectResult "15 notification · idle_prompt → skip info" skip info
runNotify notification "$(notificationInput auth_success 'Login successful')"
expectResult "15 notification · auth_success → skip info" skip info

resetState
runNotify notification "$(notificationInput elicitation_dialog 'MCP server asks')"
expectResult "16 notification · elicitation_dialog → send" send needs-input "확인 필요 — MCP server asks"
runNotify notification "$(notificationInput brand_new_type '')"
expectResult "16 notification · 모르는 종류 (message 빔) → send, 종류를 본문에" send needs-input "확인 필요 — brand_new_type"
runNotify notification "$(notificationInput '' '')"
expectResult "16 notification · 종류 없음 → send '확인 필요'" send needs-input "${LABEL} · 확인 필요"

# --- stop-failure ---

resetState
runNotify stop-failure "$(jq -nc '{session_id: "s1", cwd: "/work/notify-test", error: "rate_limit"}')"
expectResult "17 stop-failure · rate_limit → send '사용 한도'" send failure "오류로 멈춤 — 사용 한도"
runNotify stop-failure "$(jq -nc '{session_id: "s1", cwd: "/work/notify-test", error: "weird_error"}')"
expectResult "17 stop-failure · 모르는 값 → 값 그대로" send failure "오류로 멈춤 — weird_error"
runNotify stop-failure "$(jq -nc '{session_id: "s1", cwd: "/work/notify-test"}')"
expectResult "17 stop-failure · error 없음 → '알 수 없는 오류'" send failure "오류로 멈춤 — 알 수 없는 오류"

# --- 깨진 입력 ---

resetState
runNotify stop 'not json {'
expectResult "18 깨진 입력 · stop → 옛 문구 '작업 완료'" send fallback "작업 완료"
runNotify notification ''
expectResult "18 빈 입력 · notification → 옛 문구 '확인 필요'" send fallback "확인 필요"
runNotify stop '[1, 2]'
expectResult "18 객체가 아닌 JSON → 옛 문구" send fallback "작업 완료"
# jq 만 빠진 PATH — 스크립트가 쓰는 나머지 명령은 링크로 둔다
noJqBin="${WORK}/bin-without-jq"
mkdir -p "${noJqBin}"

for tool in cat date mkdir wc tr tail mv find; do
  ln -s "$(command -v "${tool}")" "${noJqBin}/${tool}"
done

runNotify stop 'not json' PATH="${noJqBin}"
expectResult "18 jq 없음 → 옛 문구, exit 0" send fallback "작업 완료"
runNotify notification "$(notificationInput permission_prompt 'x')" PATH="${noJqBin}"
expectResult "18 jq 없음 · notification → 옛 문구 '확인 필요'" send fallback "확인 필요"

# --- 본문 다듬기 ---

longText=""

for _ in $(seq 1 150); do
  longText="${longText}가"
done

# shellcheck disable=SC2016
messyMessage=$(printf '첫 줄; `코드` **굵게**\n둘째\033]777;x\a 줄    %s' "${longText}")

resetState
runNotify notification "$(notificationInput permission_prompt "${messyMessage}")" LC_ALL=C
expectResult "19 다듬기 · LC_ALL=C 로 send" send needs-input "${LABEL} · 확인 필요 — 첫 줄, 코드 굵게 둘째 ]777,x 줄 가가"
sinkBody="${lastSink#*"${TAB}"}"
contentPart="${sinkBody#"${LABEL} · "}"

if [[ "${sinkBody}" == *";"* || "${sinkBody}" == *'`'* || "${sinkBody}" == *"**"* || "${sinkBody}" == *$'\033'* || "${sinkBody}" == *$'\a'* ]]; then
  fail "19 다듬기 · ; · 백틱 · ** · ESC · BEL 없음" "남아 있음"
else
  pass "19 다듬기 · ; · 백틱 · ** · ESC · BEL 없음"
fi

contentLength=$(printf '%s' "${contentPart}" | jq -Rr 'length')
contentEnd=$(printf '%s' "${contentPart}" | jq -Rr '.[-1:]')

if [[ "${contentLength}" == "121" && "${contentEnd}" == "…" ]]; then
  pass "19 다듬기 · 내용 120자에서 자르고 '…'"
else
  fail "19 다듬기 · 내용 120자에서 자르고 '…'" "길이 ${contentLength}, 끝 '${contentEnd}'"
fi

if iconv -f UTF-8 -t UTF-8 "${sinkFile}" >/dev/null 2>&1 && iconv -f UTF-8 -t UTF-8 "${stateDir}/log" >/dev/null 2>&1; then
  pass "19 다듬기 · 알림 · log 가 온전한 UTF-8 (LC_ALL=C)"
else
  fail "19 다듬기 · 알림 · log 가 온전한 UTF-8 (LC_ALL=C)" "iconv 실패"
fi

# --- 기록 ---

resetState
runNotify stop "$(stopInput "$(tailLines '끝' '없음' '없음')")"
logColumns=$(printf '%s' "${lastLog}" | awk -F '\t' '{print NF}')
logTime=$(printf '%s' "${lastLog}" | cut -f1)
expectedTime=$(date -r "${BASE_NOW}" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || date -d "@${BASE_NOW}" '+%Y-%m-%d %H:%M:%S')

if [[ "${logColumns}" == "7" && "${logTime}" == "${expectedTime}" ]] && [[ "$(printf '%s' "${lastLog}" | cut -f2-4)" == "${LABEL}${TAB}-${TAB}stop" ]]; then
  pass "20 log · 7칸 (시각은 CLAUDE_NOTIFY_NOW · 세션 이름 · pane · event)"
else
  fail "20 log · 7칸 (시각은 CLAUDE_NOTIFY_NOW · 세션 이름 · pane · event)" "칸 ${logColumns}, 시각 ${logTime}"
fi

resetState
mkdir -p "${stateDir}"

for i in $(seq 1 2000); do
  echo "old ${i}"
done > "${stateDir}/log"

runNotify stop "$(stopInput '평서문.')"
keptLines=$(countLines "${stateDir}/log")

if [[ "${keptLines}" == "1000" && "$(tail -n 1 "${stateDir}/log" | cut -f6)" == "done" ]]; then
  pass "20 log · 2000줄을 넘으면 뒤 1000줄만 남김"
else
  fail "20 log · 2000줄을 넘으면 뒤 1000줄만 남김" "${keptLines}줄"
fi

resetState
runNotify stop "$(stopInput '어느 쪽으로 할까요?' s1)" CLAUDE_NOTIFY_LABEL='✳ 덮어쓴 이름'
expectResult "세션 이름 · CLAUDE_NOTIFY_LABEL 은 그대로 쓴다" send question "✳ 덮어쓴 이름 · 어느 쪽으로 할까요?"

echo
echo "통과 ${passed} · 실패 ${failed}"

[[ "${failed}" == "0" ]]

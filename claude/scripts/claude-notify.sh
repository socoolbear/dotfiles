#!/usr/bin/env bash
# Claude Code 훅 → 사용자가 할 일이 있을 때만 터미널 알림 (OSC 777) 을 보낸다.
# 사용: bash ~/.claude/scripts/claude-notify.sh <stop|ask|notification|stop-failure>  (훅 입력 JSON 은 stdin)
#
# 판정 (위에서부터 처음 맞는 것 — 표는 claude/Readme.md 「알림」)
#   stop          서브에이전트 · 팀원이면 거름. 마지막 답의 「사용자 몫」 꼬리표 값이 「없음」 이 아니면 보냄 (owed).
#                 꼬리표가 「없음」 인데 그 앞 마지막 두 글 줄에 ? 로 끝나는 줄 · 부탁 말투 (FAVOR_PATTERN) 가 있거나,
#                 꼬리표 없이 마지막 두 글 줄에 ? · 요청 말투 (REQUEST_PATTERN) 가 있으면 보냄 (question).
#                 그 밖은 완료 알림 설정 CLAUDE_NOTIFY_DONE (never 기본 · main · always) 을 따른다.
#                 같은 사용자 몫 (또는 [대기] 로 시작하는 값) 은 턴마다 되풀이되므로 마지막 사용자 몫 알림에서
#                 CLAUDE_NOTIFY_REPEAT_MIN 분이 지났을 때만 다시 보낸다 (owed-remind). 같은 질문 본문은 10분 안이면 거름
#   ask           AskUserQuestion · ExitPlanMode — 늘 보냄
#   notification  정보성 종류 (INFO_NOTIFICATION_TYPES) 만 거르고 나머지는 전부 보냄. 질문 창 직후의 권한 알림은 중복으로 거름
#   stop-failure  늘 보냄
# 놓치는 것이 더 큰 문제라 애매하거나 판단에 실패하면 보낸다 (jq 없음 · 입력 해석 실패 → 옛 문구 "작업 완료" · "확인 필요").
#
# 환경 변수
#   CLAUDE_NOTIFY_DONE        할 일 없이 끝난 턴의 알림: never (기본) | main | always
#   CLAUDE_NOTIFY_REPEAT_MIN  같은 사용자 몫을 다시 알리는 간격 (분, 기본 60)
#   CLAUDE_NOTIFY_STATE_DIR   판정 기록 · 상태 폴더 (기본 ${XDG_STATE_HOME:-$HOME/.local/state}/claude-notify)
#   CLAUDE_NOTIFY_SINK        시험용 — 있으면 tty 대신 이 파일에 "제목<TAB>본문" 한 줄을 덧붙인다
#   CLAUDE_NOTIFY_LABEL       시험용 — 세션 이름을 덮어쓴다 (tmux 를 부르지 않는다)
#   CLAUDE_NOTIFY_NOW         시험 · 재생용 — 지금 시각 (epoch 초) 을 덮어쓴다 (판정 · 중복 판정 기록 · log 시각)
#
# 상태 폴더
#   log                판정마다 한 줄: 시각 · 세션 이름 · pane · event · send/skip · 이유 · 본문 (TAB 구분). 거른 것도 남긴다
# 중복 판정 폴더 — ${TMPDIR:-/tmp}/claude-notify-last (CLAUDE_NOTIFY_STATE_DIR 을 줬으면 그 아래 last/).
# 한 시간짜리 상태라 임시 폴더에 두고 지우는 일은 OS 에 맡긴다 (스크립트는 파일을 지우지 않는다)
#   <session_id>       그 세션의 중복 판정용 두 줄 (TAB 구분)
#                        sent <이유> <epoch> <본문>   — 마지막으로 보낸 것
#                        owed <epoch> <사용자 몫 글>  — 마지막으로 알린 사용자 몫 (owed · owed-remind 때 시각을 고친다)
#
# stdout 에는 아무것도 쓰지 않는다 (Stop 훅의 stdout 은 Claude Code 가 해석한다). 모든 실패는 exit 0 으로 흡수한다.
# 글자 수로 자르기 · 정규식은 jq 안에서 한다 — LC_ALL=C 의 bash 는 한글을 바이트로 다룬다.
set -uo pipefail

trap 'exit 0' EXIT
exec 1>/dev/null

event="${1:-}"

readonly TITLE="Claude Code"
# 마지막 글 줄의 요청 말투 (꼬리표 없는 답에서 질문으로 본다)
readonly REQUEST_PATTERN='주세요|주십시오|부탁|할까요|될까요|드릴까요|볼까요|원하시면|말씀해|골라|선택해|승인'
# 「사용자 몫: 없음」 꼬리표 앞 두 글 줄의 부탁 말투 — 위보다 좁게 ("승인받은 조건대로" 같은 평서문에 걸리지 않게)
readonly FAVOR_PATTERN='주세요|주십시오|부탁드'
# 알리지 않는 Notification 종류 — 여기 없는 종류 (새로 생긴 것 포함) 는 전부 보낸다
readonly INFO_NOTIFICATION_TYPES='idle_prompt auth_success elicitation_complete elicitation_response agent_completed quota_auto_resume_fired'
readonly MAX_CONTENT_LENGTH=120
# 같은 질문 본문을 다시 보내지 않는 시간 · 질문 창 뒤 권한 알림을 거르는 시간 (초)
readonly SAME_BODY_WINDOW=600
readonly AFTER_ASK_WINDOW=20
readonly DEFAULT_REPEAT_MINUTES=60
readonly LOG_MAX_LINES=2000
readonly LOG_KEEP_LINES=1000

stateDir="${CLAUDE_NOTIFY_STATE_DIR:-${XDG_STATE_HOME:-${HOME}/.local/state}/claude-notify}"
pane="${TMUX_PANE:--}"

tmuxCmd() {
  command tmux "$@" 2>/dev/null
}

# tmux 안이면 pane 제목 · 창 이름을 읽어 둔다 (세션 이름 후보 — 장식 글자 떼기는 jq 가 한다)
paneTitle=""
windowName=""

if [[ -z "${CLAUDE_NOTIFY_LABEL:-}" && -n "${TMUX_PANE:-}" ]]; then
  paneTitle=$(tmuxCmd display -p -t "${TMUX_PANE}" '#{pane_title}')
  windowName=$(tmuxCmd display -p -t "${TMUX_PANE}" '#{window_name}')
fi

input=$(cat 2>/dev/null)

# 판정 — 입력을 문자열로 받아 jq 안에서 해석한다 (해석 실패도 jq 가 옛 문구로 바꾼다)
# 출력: action · reason · dupRule · sessionId · owedKey · waiting · label · body 를 \u001f 로 잇는다 (다듬은 값에는 제어 문자가 없다)
#   dupRule: owed (사용자 몫 되풀이) | body (같은 본문) | ask (질문 창 직후의 권한 알림) | 없음
#   owedKey: 사용자 몫 첫 항목을 다듬은 글, waiting: 그 값이 [대기] 로 시작하면 1
# shellcheck disable=SC2016
readonly DECIDE_PROGRAM='
def clean: gsub("[[:cntrl:]]"; " ") | gsub(";"; ",") | gsub("\\*\\*|`"; "") | gsub("\\s+"; " ") | sub("^ "; "") | sub(" $"; "");
def cut: if length > $maxLength then .[0:$maxLength] + "…" else . end;
def trim: sub("^\\s+"; "") | sub("\\s+$"; "");
def tagPattern($name): "^\\s*(?:[-*]\\s+)?(?:\\*\\*)?\\s*" + $name + "\\s*(?:\\*\\*)?\\s*[:：]\\s*(?:\\*\\*)?";
def anyTagPattern: tagPattern("(?:지금|사용자\\s*몫|다음)");
def isTag: test(anyTagPattern);
def isTextLine: (test("^\\s*$") or test("^\\s*(?:```|~~~)") or isTag) | not;
def lastIndexOf($lines; $pattern): [range($lines | length) | select($lines[.] | test($pattern))] | last;
# 꼬리표 값의 항목들: 같은 줄의 나머지 + 다음 꼬리표 줄 전까지의 줄 (불릿 기호는 뗀다)
def tagItems($lines; $index; $pattern):
  ($lines[$index + 1:]) as $rest
  | ([range($rest | length) | select($rest[.] | isTag)] | first // ($rest | length)) as $stop
  | [($lines[$index] | sub($pattern; "")), $rest[:$stop][]]
  | map(trim | sub("^(?:[-*+]|\\d+[.)])\\s+"; "") | select(. != ""));
def isNone: (.[0] // "") | gsub("[*`_~]"; "") | trim | (. == "" or startswith("없음"));
def endsWithQuestion: sub("[\\s*`_]+$"; "") | test("[?？]$");
def hasRunningTask: [.background_tasks[]? | select(.status == "running")] | length > 0;

def decideDone($lines; $fallbackContent):
  if $doneMode == "always" then {action: "send", reason: "done-always", content: "작업 완료"}
  elif $doneMode != "main" then {action: "skip", reason: "done", content: $fallbackContent}
  else
    lastIndexOf($lines; tagPattern("다음")) as $nextIndex
    | if $childMain == "" and $nextIndex != null and (tagItems($lines; $nextIndex; tagPattern("다음")) | isNone) and (hasRunningTask | not)
      then {action: "send", reason: "done-main", content: "작업 완료"}
      else {action: "skip", reason: "done", content: $fallbackContent}
      end
  end;

def decideStop:
  ((.last_assistant_message // "") | if type == "string" then . else "" end | gsub("\r"; "") | split("\n")) as $lines
  | ([$lines[] | select(isTextLine)]) as $textLines
  | ($textLines | last // "") as $lastText
  | lastIndexOf($lines; tagPattern("사용자\\s*몫")) as $owedIndex
  | if (.agent_id // "") != "" then {action: "skip", reason: "agent", content: $lastText}
    elif $owedIndex != null then
      tagItems($lines; $owedIndex; tagPattern("사용자\\s*몫")) as $items
      | ([$lines[:$owedIndex][] | select(isTextLine)][-2:]) as $beforeTagLines
      | ($beforeTagLines | last // "") as $beforeTag
      | ([$beforeTagLines[] | select(endsWithQuestion or test($favorPattern))] | last) as $askingBeforeTag
      | if ($items | isNone | not) then
          {action: "send", reason: "owed", content: ("사용자 몫: " + $items[0]), dupRule: "owed",
           owedKey: ($items[0] | clean), waiting: ($items[0] | gsub("[*`_~]"; "") | trim | startswith("[대기]"))}
        elif $askingBeforeTag != null then {action: "send", reason: "question", content: $askingBeforeTag}
        else decideDone($lines; $beforeTag)
        end
    else
      ([$textLines[-2:][] | select(test("[?？]") or test($requestPattern))] | last) as $asking
      | if $asking != null then {action: "send", reason: "question", content: $asking}
        else decideDone($lines; $lastText)
        end
    end
  | if .reason == "question" then . + {dupRule: "body"} else . end;

def decideAsk:
  if .tool_name == "AskUserQuestion" then
    ([.tool_input.questions[]?] | length) as $count
    | {action: "send", reason: "ask",
       content: ("질문: " + (.tool_input.questions[0].question // "" | tostring) + (if $count > 1 then " 외 \($count - 1)개" else "" end))}
  elif .tool_name == "ExitPlanMode" then {action: "send", reason: "ask", content: "계획 승인 대기"}
  else {action: "send", reason: "ask", content: ("확인 필요 — " + (.tool_name // "" | tostring))}
  end;

def decideNotification:
  (.notification_type // "" | tostring) as $type
  | (.message // "" | tostring) as $message
  | if $type != "" and ($infoTypes | split(" ") | index($type)) != null then {action: "skip", reason: "info", content: $message}
    else {action: "send", reason: "needs-input",
          content: (if $message != "" then "확인 필요 — " + $message elif $type != "" then "확인 필요 — " + $type else "확인 필요" end),
          dupRule: (if $type == "permission_prompt" then "ask" else "" end)}
    end;

def decideFailure:
  {rate_limit: "사용 한도", billing_error: "결제 · 크레딧", authentication_failed: "로그인 필요",
   server_error: "서버 오류", max_output_tokens: "출력 길이 한도"} as $labels
  | (.error // "" | tostring) as $error
  | {action: "send", reason: "failure",
     content: ("오류로 멈춤 — " + ($labels[$error] // (if $error == "" then "알 수 없는 오류" else $error end)))};

def fallbackContent: if $event == "stop" then "작업 완료" else "확인 필요" end;

def labelOf($in):
  [$labelOverride, ($paneTitle | sub("^[^\\p{L}\\p{N}\\s]+\\s+"; "")), $windowName,
   ($in.cwd // "" | tostring | sub("/+$"; "") | split("/") | last // ""), $pwdName, "Claude"]
  | map(clean) | map(select(. != "")) | first;

(try fromjson catch null) as $in
| labelOf(if ($in | type) == "object" then $in else {} end) as $label
| (if ($in | type) != "object" then {action: "send", reason: "fallback", content: fallbackContent}
   elif $event == "stop" then $in | decideStop
   elif $event == "ask" then $in | decideAsk
   elif $event == "notification" then $in | decideNotification
   elif $event == "stop-failure" then $in | decideFailure
   else {action: "send", reason: "unknown-event", content: fallbackContent}
   end) as $decision
| ($decision.content // "" | tostring | clean | cut) as $content
| [$decision.action, $decision.reason, ($decision.dupRule // ""),
   ($in | if type == "object" then .session_id // "" | tostring | gsub("[^A-Za-z0-9_-]"; "") else "" end),
   ($decision.owedKey // ""), (if $decision.waiting then "1" else "" end),
   $label, (if $content == "" then $label else $label + " · " + $content end)]
| join("\u001f")
'

decided=""

if command -v jq >/dev/null 2>&1; then
  decided=$(printf '%s' "${input}" | jq -Rrs \
    --arg event "${event}" \
    --arg doneMode "${CLAUDE_NOTIFY_DONE:-never}" \
    --arg childMain "${CHILD_SESSION_MAIN:-}" \
    --arg requestPattern "${REQUEST_PATTERN}" \
    --arg favorPattern "${FAVOR_PATTERN}" \
    --arg infoTypes "${INFO_NOTIFICATION_TYPES}" \
    --argjson maxLength "${MAX_CONTENT_LENGTH}" \
    --arg labelOverride "${CLAUDE_NOTIFY_LABEL:-}" \
    --arg paneTitle "${paneTitle}" \
    --arg windowName "${windowName}" \
    --arg pwdName "${PWD##*/}" \
    "${DECIDE_PROGRAM}" 2>/dev/null)
fi

action=""
reason=""
dupRule=""
sessionId=""
owedKey=""
waiting=""
label=""
body=""

if [[ -n "${decided}" ]]; then
  IFS=$'\x1f' read -r action reason dupRule sessionId owedKey waiting label body <<< "${decided}"
fi

# jq 가 없거나 실패했으면 옛 문구로 보낸다 (세션 이름은 다듬지 않은 값에서 제어 문자 · ; 만 바꾼다)
if [[ -z "${action}" ]]; then
  action="send"
  reason="fallback"
  label="${CLAUDE_NOTIFY_LABEL:-${paneTitle:-${windowName:-${PWD##*/}}}}"
  label="${label//[[:cntrl:]]/ }"
  label="${label//;/,}"
  label="${label:-Claude}"
  content="확인 필요"

  if [[ "${event}" == "stop" ]]; then
    content="작업 완료"
  fi

  body="${label} · ${content}"
fi

tmpRoot="${TMPDIR:-/tmp}"
lastDir="${tmpRoot%/}/claude-notify-last"

if [[ -n "${CLAUDE_NOTIFY_STATE_DIR:-}" ]]; then
  lastDir="${stateDir}/last"
fi
lastFile=""

if [[ -n "${sessionId}" ]]; then
  lastFile="${lastDir}/${sessionId}"
fi

now="${CLAUDE_NOTIFY_NOW:-}"

if [[ ! "${now}" =~ ^[0-9]+$ ]]; then
  now=$(date '+%s')
fi

repeatMinutes="${CLAUDE_NOTIFY_REPEAT_MIN:-${DEFAULT_REPEAT_MINUTES}}"

if [[ ! "${repeatMinutes}" =~ ^[0-9]+$ ]]; then
  repeatMinutes="${DEFAULT_REPEAT_MINUTES}"
fi

# 중복 판정 파일 (<session_id>) 의 두 줄 — 마지막으로 보낸 것 (sent) · 마지막으로 알린 사용자 몫 (owed)
sentReason=""
sentEpoch=""
sentBody=""
owedEpoch=""
owedText=""

readLast() {
  local kind=""
  local first=""
  local second=""
  local rest=""

  [[ -n "${lastFile}" && -f "${lastFile}" ]] || return 0

  while IFS=$'\t' read -r kind first second rest; do
    case "${kind}" in
      sent)
        sentReason="${first}"
        sentEpoch="${second}"
        sentBody="${rest}"
        ;;
      owed)
        owedEpoch="${first}"
        owedText="${second}"
        ;;
    esac
  done < "${lastFile}" 2>/dev/null

  [[ "${sentEpoch}" =~ ^[0-9]+$ ]] || sentEpoch=""
  [[ "${owedEpoch}" =~ ^[0-9]+$ ]] || owedEpoch=""
}

# 사용자 몫 되풀이 판정: 새 값은 바로, 같은 값 · [대기] 는 마지막 사용자 몫 알림에서 간격이 지났을 때만 보낸다
decideOwedRepeat() {
  [[ -n "${owedEpoch}" ]] || return 0
  [[ -z "${waiting}" && "${owedKey}" != "${owedText}" ]] && return 0

  if (( now - owedEpoch > repeatMinutes * 60 )); then
    reason="owed-remind"
    return 0
  fi

  action="skip"
  reason="dup"
}

# 같은 세션이 방금 보낸 것과 겹치면 참 (같은 질문 본문 · 질문 창 직후의 권한 알림)
isDuplicate() {
  [[ -n "${sentEpoch}" ]] || return 1

  case "${dupRule}" in
    body)
      [[ "${sentBody}" == "${body}" ]] && (( now - sentEpoch < SAME_BODY_WINDOW ))
      ;;
    ask)
      [[ "${sentReason}" == "ask" ]] && (( now - sentEpoch < AFTER_ASK_WINDOW ))
      ;;
    *)
      return 1
      ;;
  esac
}

sendNotice() {
  local tty="/dev/tty"

  if [[ -n "${CLAUDE_NOTIFY_SINK:-}" ]]; then
    printf '%s\t%s\n' "${TITLE}" "${body}" >> "${CLAUDE_NOTIFY_SINK}" 2>/dev/null
    return 0
  fi

  if [[ -n "${TMUX:-}" ]]; then
    tty=$(tmuxCmd display -p '#{client_tty}')
  fi

  [[ -n "${tty}" ]] || return 0

  { printf '\033]777;notify;%s;%s\a' "${TITLE}" "${body}" > "${tty}"; } 2>/dev/null
}

rememberSent() {
  local owedLineText="${owedText}"
  local owedLineEpoch="${owedEpoch}"

  [[ -n "${lastFile}" ]] || return 0

  case "${reason}" in
    owed)
      owedLineText="${owedKey}"
      owedLineEpoch="${now}"
      ;;
    owed-remind)
      owedLineEpoch="${now}"
      ;;
  esac

  mkdir -p "${lastDir}" 2>/dev/null || return 0

  {
    printf 'sent\t%s\t%s\t%s\n' "${reason}" "${now}" "${body}"

    if [[ -n "${owedLineEpoch}" ]]; then
      printf 'owed\t%s\t%s\n' "${owedLineEpoch}" "${owedLineText}"
    fi
  } > "${lastFile}" 2>/dev/null
}

formatTime() {
  date -r "${now}" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || date -d "@${now}" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || date '+%Y-%m-%d %H:%M:%S'
}

# 판정 기록을 남기고, 길어지면 뒤쪽만 남긴다
writeLog() {
  local logFile="${stateDir}/log"
  local lineCount=""

  mkdir -p "${stateDir}" 2>/dev/null || return 0
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$(formatTime)" "${label}" "${pane}" "${event}" "${action}" "${reason}" "${body}" >> "${logFile}" 2>/dev/null

  lineCount=$(wc -l < "${logFile}" 2>/dev/null | tr -d ' ')
  [[ "${lineCount}" =~ ^[0-9]+$ ]] || return 0
  (( lineCount > LOG_MAX_LINES )) || return 0

  tail -n "${LOG_KEEP_LINES}" "${logFile}" > "${logFile}.tmp" 2>/dev/null && mv -f "${logFile}.tmp" "${logFile}" 2>/dev/null
}

readLast

if [[ "${action}" == "send" && "${dupRule}" == "owed" ]]; then
  decideOwedRepeat
fi

if [[ "${action}" == "send" ]] && isDuplicate; then
  action="skip"
  reason="dup"
fi

if [[ "${action}" == "send" ]]; then
  sendNotice
  rememberSent
fi

writeLog

exit 0

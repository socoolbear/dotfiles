#!/usr/bin/env bash
# Claude Code SessionStart 훅 → 이 세션의 PATH 에서 node 가 도는지 본다. 막지 않고 알리기만 한다.
# 훅은 claude 프로세스의 PATH 로 /bin/sh 에서 돈다. Slack 봇 · 터미널 앱이 비대화형 셸 (`zsh -c` · `zsh -lc`) 로 띄운 세션처럼
# PATH 에 node 가 없으면, node 로 도는 안전 훅 (cc-safety-net) 이 `node: command not found` (127) 로 끝나고
# Claude Code 는 이것을 막지 않는 오류로 보고 검사 없이 통과시킨다. zsh/zshenv 의 mise shims 가 이것을 막고, 이 훅은 재발을 알린다.
#
# node 를 못 찾으면 stdout 에 JSON 한 줄 (systemMessage — 사용자에게, additionalContext — 모델에게). 찾으면 아무것도 출력하지 않는다.
# node · jq 없이 bash 만 쓴다 (node 가 없는 환경이 곧 이 훅이 알릴 상황이다). 세션을 막지 않게 늘 exit 0.
set -uo pipefail

node --version >/dev/null 2>&1 && exit 0

# JSON 문자열 안에 넣을 수 있게 \ · " · 제어 문자를 이스케이프한다
jsonEscape() {
  local text="$1"

  text="${text//\\/\\\\}"
  text="${text//\"/\\\"}"
  text="${text//$'\t'/\\t}"
  text="${text//$'\n'/\\n}"
  text="${text//$'\r'/\\r}"
  printf '%s' "${text//[$'\001'-$'\037']/ }"
}

# PATH 앞 네 칸만 보인다 (긴 PATH 로 알림이 넘치지 않게)
pathHead=$(printf '%s' "${PATH:-}" | cut -d: -f1-4)
userMessage="⚠️ 이 세션의 PATH 에서 node 를 찾지 못했습니다 — node 로 도는 안전 훅 (cc-safety-net) 이 검사 없이 지나갑니다. 대화형 셸에서 세션을 다시 여세요. PATH=${pathHead}"
modelContext="이 세션의 PATH 에서 node 를 찾지 못해 node 로 도는 안전 훅 (cc-safety-net, 파괴적 명령 차단) 이 검사 없이 지나간다. 첫 답에서 사용자에게 이 사실을 알리고 대화형 셸에서 세션을 다시 열라고 안내하라. 그때까지 파괴적 명령 (rm -rf · git reset --hard · force push 등) 은 실행 전에 사용자 확인을 받는다. PATH 앞부분: ${pathHead}"

printf '{"systemMessage": "%s", "hookSpecificOutput": {"hookEventName": "SessionStart", "additionalContext": "%s"}}\n' \
  "$(jsonEscape "${userMessage}")" "$(jsonEscape "${modelContext}")"
exit 0

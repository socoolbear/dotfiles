#!/usr/bin/env bash
# git 필터 — claude/settings.json 의 비공개 항목을 저장소에 넣지 않고 이 장비에만 남긴다.
#   clean  (커밋·add 때): 비공개 항목을 빼고 넘긴다. 뺀 항목은 이 장비의 보관 파일에 적는다.
#   smudge (pull·checkout 때): 저장소 내용에 보관 파일의 비공개 항목을 다시 합친다.
#   restore (사람이 직접): 충돌을 푼 작업 파일에 보관 파일의 비공개 항목을 다시 합친다.
# 외부 도구 (setup 명령 등) 가 settings.json 에 직접 넣는 회사 전용 훅·권한 규칙을 공개 저장소에 올리지 않으려는 것.
# smudge 가 없으면 다른 장비에서 settings.json 을 고쳐 push 한 뒤 pull 할 때 이 장비의 비공개 항목이 지워진다.
#
# 뺄 낱말 목록: ~/.config/claude/settings-private-patterns (한 줄에 하나, # 은 주석). 비공개 파일이라 이 저장소에 두지 않는다.
# 낱말이 든 hooks 묶음 (그 묶음의 command 중 하나라도) 과 permissions.allow·ask·deny 항목이 대상이다.
# 보관 파일: ~/.local/state/claude-settings-private/private.json. 낱말 목록이 없으면 두 방향 모두 그대로 넘긴다.
# 충돌: smudge 가 실패하면 git 이 작업 파일을 지운 채 멈추므로, 합치지 못하는 내용은 그대로 넘기고 그 사실을 표시 파일 (git 폴더의 claude-private-pending) 에 남긴다.
#   표시가 있는 동안 clean 은 작업 파일에 없는 비공개 항목도 보관 파일에서 지우지 않는다. 작업 파일에 모두 돌아오면 표시를 지운다.
#   smudge 성공으로는 표시를 지우지 않는다 — git mergetool · archive 도 작업 파일과 무관하게 smudge 를 부른다.
# 연결: Makefile sync 가 filter.claude-private 를 설정하고 .gitattributes 가 claude/settings.json 에 건다.
set -euo pipefail

MODE="${1:?clean, smudge 또는 restore}"
PATTERNS_FILE="${XDG_CONFIG_HOME:-${HOME}/.config}/claude/settings-private-patterns"
STASH_DIR="${XDG_STATE_HOME:-${HOME}/.local/state}/claude-settings-private"
STASH_FILE="${STASH_DIR}/private.json"

warn() {
  printf 'claude/settings.json: %s\n' "$@" >&2
}

# git 은 필터를 작업 폴더 맨 위에서 부른다. worktree 마다 작업 파일이 따로라 표시도 worktree 의 git 폴더에 둔다
pendingFile() {
  git rev-parse --git-path claude-private-pending
}

# 표준 입력이 JSON 객체 하나인가
isSettings() {
  jq -es 'length == 1 and (.[0] | type == "object")' > /dev/null 2>&1
}

# 표준 입력의 설정에 보관 파일의 비공개 항목 중 없는 것을 더한다
mergeStash() {
  jq --indent 2 --slurpfile stash "${STASH_FILE}" '
    $stash[0] as $private
    | reduce ($private.hooks // {} | to_entries[]) as $event (.;
        .hooks[$event.key] = ((.hooks[$event.key] // []) as $groups | $groups + [ $event.value[] | select(. as $group | $groups | index([$group]) | not) ]))
    | reduce ($private.permissions // {} | to_entries[]) as $kind (.;
        .permissions[$kind.key] = ((.permissions[$kind.key] // []) as $rules | $rules + [ $kind.value[] | select(. as $rule | $rules | index([$rule]) | not) ]))
  '
}

isStashReadable() {
  mergeStash <<< '{}' > /dev/null 2>&1
}

# 인자: 설정 내용. 보관 파일의 비공개 항목이 모두 들어 있는가
hasAllPrivate() {
  local merged

  merged=$(mergeStash <<< "${1}" 2> /dev/null) || return 1
  [[ "$(jq -S . <<< "${merged}")" == "$(jq -S . <<< "${1}")" ]]
}

cleanSettings() {
  local input
  local patterns
  local pending
  local private

  input=$(cat)

  if ! isSettings <<< "${input}"; then
    warn "JSON 으로 읽지 못해 git 에 넣지 않는다. 충돌 표시 (<<<<<<< ======= >>>>>>>) 가 남았으면 먼저 푼다."
    exit 1
  fi

  patterns=$(grep -v '^[[:space:]]*\(#\|$\)' "${PATTERNS_FILE}" | jq -R . | jq -sc .)
  private=$(jq --argjson patterns "${patterns}" '
    def private: . as $text | any($patterns[]; . as $pattern | $text | contains($pattern));
    {
      hooks: ((.hooks // {}) | with_entries(.value |= [ .[] | select(any(.hooks[]?; (.command // "") | private)) ]) | with_entries(select((.value | length) > 0))),
      permissions: ((.permissions // {}) | with_entries(select(.key | IN("allow", "ask", "deny"))) | with_entries(.value |= [ .[] | select(private) ]) | with_entries(select((.value | length) > 0)))
    }
  ' <<< "${input}")

  pending=$(pendingFile)

  if [[ -f "${STASH_FILE}" ]] && ! isStashReadable; then
    mv -f "${STASH_FILE}" "${STASH_FILE}.broken"
    warn "비공개 항목 보관 파일이 깨져 ${STASH_FILE}.broken 으로 옮기고 새로 만든다."
  fi

  if [[ -f "${pending}" && -f "${STASH_FILE}" ]] && ! hasAllPrivate "${input}"; then
    private=$(mergeStash <<< "${private}")
    warn "충돌 때 빠진 비공개 항목이 작업 파일에 아직 없다 (보관 파일에는 그대로 있다)." \
      "되살리기: bash '${PWD}/scripts/claude-settings-clean.sh' restore (일부러 지운 것이면 되살린 뒤 다시 지운다)"
  else
    rm -f "${pending}"
  fi

  mkdir -p "${STASH_DIR}"
  printf '%s\n' "${private}" > "${STASH_FILE}.tmp"
  mv "${STASH_FILE}.tmp" "${STASH_FILE}"

  jq --indent 2 --argjson patterns "${patterns}" '
    def private: . as $text | any($patterns[]; . as $pattern | $text | contains($pattern));

    (if (.hooks | type) == "object" then
      .hooks |= with_entries(
        .value as $groups
        | .value |= [ .[] | select(any(.hooks[]?; (.command // "") | private) | not) ]
        | select((.value | length) > 0 or ($groups | length) == 0)
      )
    else . end)
    | (if (.permissions | type) == "object" then
      .permissions |= with_entries(
        if (.key | IN("allow", "ask", "deny")) and (.value | type) == "array" then
          .value as $rules
          | .value |= [ .[] | select(private | not) ]
          | select((.value | length) > 0 or ($rules | length) == 0)
        else . end
      )
    else . end)
  ' <<< "${input}"
}

# 인자: 넘길 내용, 알릴 말 (한 줄에 하나)
passThrough() {
  local content="${1}"

  shift
  warn "$@"
  { : > "$(pendingFile)"; } 2> /dev/null || warn "충돌 표시 파일을 만들지 못했다 — git add 전에 restore 를 먼저 한다."
  printf '%s' "${content}"
}

smudgeSettings() {
  local input
  local merged

  # 그대로 넘길 때 끝의 줄바꿈까지 지키려고 글자 하나를 붙였다 뗀다
  input=$(cat; printf x)
  input="${input%x}"

  if ! isSettings <<< "${input}"; then
    passThrough "${input}" \
      "충돌 표시가 있거나 JSON 이 아니라 비공개 항목을 합치지 않고 그대로 두었다." \
      "지금은 안전 훅 · 권한 설정이 읽히지 않는다. 다 풀 때까지 새 Claude 세션을 열지 않는다." \
      "할 일: 1) 파일의 충돌 표시를 푼다 2) bash '${PWD}/scripts/claude-settings-clean.sh' restore 3) git add 뒤 rebase · merge 를 잇는다"
    return
  fi

  if [[ ! -f "${STASH_FILE}" ]]; then
    printf '%s' "${input}"
    return
  fi

  if ! merged=$(mergeStash <<< "${input}" 2> /dev/null); then
    passThrough "${input}" \
      "비공개 항목을 합치지 못해 저장소 내용만 두었다. 보관 파일이 깨졌는지 본다: ${STASH_FILE}" \
      "고친 뒤: bash '${PWD}/scripts/claude-settings-clean.sh' restore"
    return
  fi

  printf '%s\n' "${merged}"
}

restoreSettings() {
  local settings="claude/settings.json"
  local merged

  cd "$(dirname "${BASH_SOURCE[0]}")/.."

  if ! isSettings < "${settings}"; then
    warn "JSON 으로 읽지 못한다. 충돌 표시를 먼저 푼 뒤 다시 실행한다."
    exit 1
  fi

  if [[ ! -f "${STASH_FILE}" ]]; then
    warn "보관 파일이 없어 되살릴 비공개 항목이 없다."
    return
  fi

  if ! merged=$(mergeStash < "${settings}" 2> /dev/null); then
    warn "비공개 항목을 합치지 못했다. 보관 파일이 깨졌는지 본다: ${STASH_FILE}"
    exit 1
  fi

  printf '%s\n' "${merged}" > "${settings}"
  rm -f "$(pendingFile)"

  # 이미 add 한 뒤면 크기만 달라져 status 에 바뀐 것으로 남는다 — 내용이 같을 때만 색인을 맞춘다 (충돌 중이면 diff 가 있어 넘어간다)
  if git diff --quiet -- "${settings}"; then
    git add -- "${settings}"
  fi

  echo "비공개 항목을 claude/settings.json 에 되살렸다."
}

if [[ "${MODE}" != restore && ! -f "${PATTERNS_FILE}" ]]; then
  exec cat
fi

case "${MODE}" in
  clean) cleanSettings ;;
  smudge) smudgeSettings ;;
  restore) restoreSettings ;;
  *) echo "알 수 없는 모드: ${MODE}" >&2; exit 2 ;;
esac

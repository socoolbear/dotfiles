#!/usr/bin/env bash
# MCP 서버 실행기: 비밀 값을 1Password(op://...) 또는 macOS 키체인에서 꺼내 환경 변수 하나로 넘기고 서버 명령을 실행한다.
# 설정 파일 (~/.claude.json) 에 비밀번호를 평문으로 두지 않으려는 것이다. 읽기 전용 여부는 서버 쪽 설정이 정한다.
# 사용: mcp-secret-env <환경 변수 이름> <op://금고/항목/필드 | 키체인 항목명> -- <서버 명령> [인자...]   (MCP 등록 — op:// 는 지연 시작 프록시를 거친다)
#       mcp-secret-env --run <환경 변수 이름> <op://… | 키체인 항목명> -- <명령> [인자...]   (명령줄 스크립트 — 프록시 없이 바로 실행, 겹쳐 쓸 수 있다)
#       mcp-secret-env --warm   (미리 갱신 대상 op:// 참조를 사본이 있어도 모두 다시 읽어 보관한다 — 터미널에서만, 1p-warmup 이 부른다. 첫 참조가 실패하면 멈춘다)
#       mcp-secret-env --warm-needed   (미리 갱신이 필요한지 종료 코드로 알린다 — 0 필요, 10 불필요, 그 밖은 확인 실패. 표준 출력은 이유 한 줄. op 를 부르지 않고 값을 읽지 않는다 — auth-refresh sso 가 부른다)
#       mcp-secret-env --status  (보관된 사본의 참조 이름과 남은 보관 시간, 사본이 없는 미리 갱신 대상 — 값은 보이지 않는다)
#       mcp-secret-env --sweep   (보관 시간이 지난 키체인 사본을 지우고, 미리 갱신 대상 사본의 만료가 24시간 안이면 하루 한 번 알린다 — launchd 가 1시간마다 부른다)
#       --op-read <참조> <forceRefresh> <failuresBefore> 는 내부용 (잠금 안에서 op 를 부르고 값을 표준 출력으로 돌려준다)
# 미리 갱신 대상: ~/.claude.json 의 mcp-secret-env 등록에 든 op:// 인자 전부 + ~/.config/mcp-secret-env/refs (한 줄에 참조 하나, 빈 줄 · # 주석 허용)
# 시험: bash scripts/tests/mcp-secret-env.test.sh (가짜 op · security · osascript 로만 돈다)
set -euo pipefail

# op:// 로 꺼낸 값은 로그인 키체인에 7일 보관해 다시 쓴다 (2026-12-09 사용자 결정 — 운영 조회용 포함 전부, 미리 갱신은 1p-warmup).
# 터미널 없는 프로세스 (Claude 의 Bash 호출 등) 는 op 를 부를 때마다 1Password 승인 창이 새로 뜨기 때문이다 — 사본이 있는 동안은 뜨지 않고, 없으면 첫 호출 때 한 번 뜬다.
# 키체인에는 만료 기능이 없어, 지난 사본은 --sweep (launchd 1시간마다) 이 지운다. 장비가 켜져 있으면 사본은 길어야 7일 1시간 남는다.
# 되돌리려면 이 값을 28800 (8시간) 으로.
# 보관 항목의 서비스 이름은 "mcp-secret-env <op:// 참조>", 값은 base64 한 줄, 주석 (-j) 은 "<저장 시각> base64".
# security -w 는 출력 가능한 ASCII 가 아닌 값을 16진수로 바꿔 내보내 원래 값을 돌려받지 못하기 때문이다.
# 주석이 저장 시각뿐인 옛 형식 사본은 값을 그대로 쓰되, 16진수 글자만 · 짝수 길이면 바뀐 것인지 가릴 수 없어 쓰지 않는다.
# 특수 문자 (" \ 줄바꿈 · ASCII 밖 글자) 가 든 참조는 보관하지 않는다 (서비스 이름으로 security -i 명령 줄에 들어간다).
# 1Password 쪽 값을 바꾸거나 접근을 끊었으면 --warm 으로 다시 읽거나 security delete-generic-password -s "<그 이름>" 으로 지운다 — --warm 이 실패한 참조의 옛 사본은 원래 만료까지 쓰인다
CACHE_SECONDS=604800
CACHE_PREFIX="mcp-secret-env "
EXPIRY_NOTICE_SECONDS=86400
# --warm-needed 는 남은 보관 시간이 이보다 짧으면 갱신이 필요하다고 본다
WARM_AHEAD_SECONDS=172800
# 오류 (1 · 2 · 127 등) 와 섞이지 않게 "불필요" 에 따로 둔 종료 코드
WARM_NOT_NEEDED_EXIT=10
# security 가 항목을 찾지 못했을 때의 종료 코드
KEYCHAIN_NOT_FOUND_EXIT=44
# 잠금 · 실패 횟수 · 알린 날짜는 세션마다 다를 수 있는 TMPDIR 이 아니라 사용자 상태 폴더에 둔다
STATE_DIR="${XDG_STATE_HOME:-${HOME}/.local/state}/mcp-secret-env"
# 예전 mkdir 잠금이 남긴 op.lock 폴더와 부딪히지 않게 다른 이름을 쓴다
OP_LOCK="${STATE_DIR}/op.lockfile"
OP_FAILURES="${STATE_DIR}/op-failures"
NOTIFIED_ON="${STATE_DIR}/expiry-notified-on"
OP_READ_MODE="--op-read"
# 줄이 길면 앞사람들의 승인 시간 (각 60초 뒤 스스로 취소) 이 합쳐진다 — 넘기면 잠금 없이 진행한다 (영영 멈추지 않게)
LOCK_WAIT_SECONDS="${MCP_SECRET_ENV_LOCK_WAIT_SECONDS:-300}"
LOCK_TIMEOUT_EXIT=75
CLAUDE_JSON="${MCP_SECRET_ENV_CLAUDE_JSON:-${HOME}/.claude.json}"
REFS_FILE="${XDG_CONFIG_HOME:-${HOME}/.config}/mcp-secret-env/refs"

secretValue=""

# 범위 비교가 로캘에 흔들리지 않게 C 로캘의 하위 셸에서 본다
isPrintableAscii() {
  (
    LC_ALL=C
    [[ "${1}" != *[!\ -~]* ]]
  )
}

isValidEnvName() {
  (
    LC_ALL=C
    [[ "${1}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]
  )
}

# 참조는 서비스 이름으로 security -i 명령 줄에 들어간다 — 따옴표 · 역슬래시 · 줄바꿈은 명령을 깨고,
# ASCII 가 아닌 서비스 이름은 dump-keychain 이 16진수로 내보내 정리가 찾지 못한다
isCacheableRef() {
  local ref="${1}"

  if ! isPrintableAscii "${ref}"; then
    return 1
  fi

  [[ "${ref}" != *[\"\\]* ]]
}

# 속성만 읽는다 (-w 를 주지 않음)
cacheAttributes() {
  security find-generic-password -s "${1}" 2>/dev/null
}

# 주석은 "<저장 시각>" (옛 형식) 이거나 "<저장 시각> base64"
cacheSavedAt() {
  local attributes

  attributes="$(cacheAttributes "${1}")" || return 1

  sed -n 's/.*"icmt"<blob>="\([0-9]*\)\( base64\)\{0,1\}".*/\1/p' <<< "${attributes}"
}

isBase64Cache() {
  local attributes

  attributes="$(cacheAttributes "${1}")" || return 1

  grep -q '"icmt"<blob>="[0-9]* base64"' <<< "${attributes}"
}

# security -w 가 바꿔 내보낸 16진수와 원래 값을 가릴 수 없는 꼴
looksLikeHexDump() {
  local text="${1}"

  [[ "${text}" =~ ^[0-9A-Fa-f]+$ ]] && (( ${#text} % 2 == 0 ))
}

# 줄바꿈이 섞여 나오는 구현 (GNU base64 는 76자마다 끊음) 을 대비해 한 줄로 만든다
encodeBase64() {
  printf '%s' "${1}" | base64 | tr -d '\n'
}

# 풀기는 두 구현 공통 꼴 (-d). 글자 · 길이가 base64 가 아니면 풀지 않는다 (잘린 값은 오류 없이 엉뚱하게 풀릴 수 있다)
decodeBase64() {
  local encoded="${1}"

  if [[ ! "${encoded}" =~ ^[A-Za-z0-9+/]+={0,2}$ ]] || (( ${#encoded} % 4 != 0 )); then
    return 1
  fi

  printf '%s' "${encoded}" | base64 -d 2>/dev/null
}

# 저장 시각이 숫자 1~12자리이고 지금보다 앞일 때만 나이를 낸다 — 미래 · 넘치는 숫자 · 깨진 주석은 실패
cacheAge() {
  local savedAt="${1}"
  local now="${2}"
  local age

  if [[ ! "${savedAt}" =~ ^[0-9]{1,12}$ ]]; then
    return 1
  fi

  age=$(( now - 10#${savedAt} ))

  if (( age < 0 )); then
    return 1
  fi

  printf '%s\n' "${age}"
}

isFreshCache() {
  local service="${1}"
  local savedAt age

  savedAt="$(cacheSavedAt "${service}")" || return 1
  age="$(cacheAge "${savedAt}" "$(date +%s)")" || return 1

  (( age < CACHE_SECONDS ))
}

isSavedSince() {
  local service="${1}"
  local since="${2}"
  local savedAt

  savedAt="$(cacheSavedAt "${service}")" || return 1
  cacheAge "${savedAt}" "$(date +%s)" >/dev/null || return 1

  (( 10#${savedAt} >= since ))
}

# dump-keychain 은 비밀값 없이 속성만 내보낸다 (-d 를 주지 않음)
listCachedServices() {
  { security dump-keychain 2>/dev/null || true; } \
    | sed -n "s/.*\"svce\"<blob>=\"\(${CACHE_PREFIX}op:[^\"]*\)\".*/\1/p" \
    | sort -u
}

sweepExpiredCaches() {
  local service

  listCachedServices | while IFS= read -r service; do
    if ! isFreshCache "${service}"; then
      security delete-generic-password -s "${service}" >/dev/null 2>&1 || true
    fi
  done
}

# 미리 갱신 대상의 사본만 본다 — --run 으로 한 번 쓴 참조나 지운 등록의 사본은 1p-warmup 으로 갱신되지 않아 알림이 사라지지 않는다
earliestWarmCacheExpiry() {
  local ref savedAt age expiry now
  local earliest=""

  now="$(date +%s)"

  while IFS= read -r ref <&3; do
    savedAt="$(cacheSavedAt "${CACHE_PREFIX}${ref}")" || continue
    age="$(cacheAge "${savedAt}" "${now}")" || continue

    if (( age >= CACHE_SECONDS )); then
      continue
    fi

    expiry=$(( now - age + CACHE_SECONDS ))

    if [[ -z "${earliest}" ]] || (( expiry < earliest )); then
      earliest="${expiry}"
    fi
  done 3< <(listWarmRefs 2>/dev/null)

  if [[ -n "${earliest}" ]]; then
    printf '%s\n' "${earliest}"
  fi
}

# 알림 글에는 값도 참조 이름도 넣지 않는다. 알리기에 실패해도 정리는 성공으로 끝내고, 다음 정리 때 다시 알린다
notifyIfExpiringSoon() {
  local expiry today

  expiry="$(earliestWarmCacheExpiry)"
  today="$(date +%F)"

  if [[ -z "${expiry}" ]] || (( expiry - $(date +%s) >= EXPIRY_NOTICE_SECONDS )); then
    return 0
  fi

  if [[ "$(cat "${NOTIFIED_ON}" 2>/dev/null || true)" == "${today}" ]]; then
    return 0
  fi

  if osascript -e 'display notification "24시간 안에 만료돼요. 터미널에서 1p-warmup 을 한 번 실행하세요" with title "1Password 값 보관 만료 임박"' >/dev/null 2>&1; then
    mkdir -p "${STATE_DIR}"
    printf '%s\n' "${today}" > "${NOTIFIED_ON}"
  fi
}

readOpFailureCount() {
  local count

  count="$(cat "${OP_FAILURES}" 2>/dev/null)" || count=0

  if [[ ! "${count}" =~ ^[0-9]+$ ]]; then
    count=0
  fi

  printf '%s\n' "${count}"
}

recordOpFailure() {
  local count

  count="$(readOpFailureCount)"
  mkdir -p "${STATE_DIR}"
  printf '%s\n' "$(( count + 1 ))" > "${OP_FAILURES}"
}

# 새 형식은 base64 를 풀고, 옛 형식은 그대로 쓰되 security 가 16진수로 바꿨을 수 있는 꼴은 버린다 (1Password 에서 다시 읽어 새 형식으로 덮는다)
readCachedValue() {
  local service="${1}"
  local stored

  stored="$(security find-generic-password -s "${service}" -w 2>/dev/null)" || return 1

  if isBase64Cache "${service}"; then
    decodeBase64 "${stored}"
    return
  fi

  if looksLikeHexDump "${stored}"; then
    return 1
  fi

  printf '%s' "${stored}"
}

# 신선도는 쓰기 직전에 본다 — 지난 사본은 지워지기 전이어도 쓰지 않는다. 값을 읽는 것은 이 길뿐이다 (정리 · 상태는 속성만 본다)
readFreshCache() {
  local service="${1}"
  local value

  if ! isFreshCache "${service}"; then
    return 1
  fi

  value="$(readCachedValue "${service}")" || return 1

  if [[ -z "${value}" ]]; then
    return 1
  fi

  secretValue="${value}"
}

# 값은 명령줄 인자가 아니라 security -i 의 표준 입력으로 넘긴다 (ps 에 보이지 않게). base64 글자에는 " · \ 가 없어 따로 이스케이프하지 않는다.
# add-generic-password -w 를 값 없이 쓰면 터미널이 붙은 프로세스 (Claude 세션이 띄운 MCP 서버) 에서 표준 입력이 아니라 터미널에 입력을 묻고 멈춘다
saveCache() {
  local service="${1}"
  local value="${2}"
  local encoded

  encoded="$(encodeBase64 "${value}")" || return 0
  printf 'add-generic-password -U -s "%s" -a "%s" -j "%s base64" -w "%s"\n' "${service}" "${USER}" "$(date +%s)" "${encoded}" \
    | security -i >/dev/null 2>&1 || true
}

# security -i 는 실패해도 0 으로 끝날 수 있어 저장 시각을 다시 읽어 확인한다
storeCache() {
  local ref="${1}"
  local value="${2}"
  local service="${CACHE_PREFIX}${ref}"
  local requestedAt

  if ! isCacheableRef "${ref}"; then
    echo "${0##*/}: 이 참조는 보관하지 않습니다 (참조에 따옴표 · 역슬래시 · 줄바꿈 · ASCII 밖 글자) — ${ref}" >&2
    return 0
  fi

  requestedAt="$(date +%s)"
  saveCache "${service}" "${value}"

  if ! isSavedSince "${service}" "${requestedAt}"; then
    echo "${0##*/}: 값을 키체인에 보관하지 못했습니다 — ${ref} (다음 호출 때 1Password 를 다시 부릅니다)" >&2
  fi
}

# 내부 모드 (--op-read) 의 본체 — 공용 잠금 안에서 돈다. 꺼낸 값은 표준 출력으로만 돌려준다 (인자 · 파일에 남기지 않게)
readOpSecretLocked() {
  local ref="${1}"
  local forceRefresh="${2}"
  local failuresBefore="${3}"
  local value

  # 기다리는 동안 앞 호출이 저장했을 수 있다
  if [[ "${forceRefresh}" != 1 ]] && readFreshCache "${CACHE_PREFIX}${ref}"; then
    printf '%s' "${secretValue}"
    return 0
  fi

  # 잠금 요청 직전에 읽은 횟수다 — 기다리지 않은 호출은 그 사이 늘 틈이 없다
  if (( $(readOpFailureCount) > failuresBefore )); then
    echo "${0##*/}: 기다리는 동안 앞선 1Password 호출이 실패해 다시 묻지 않고 끝냅니다 (${ref})" >&2
    return 1
  fi

  # 승인을 취소해 op 가 실패하거나 빈 값이면 보관하지 않고 실패로 끝낸다
  if ! value="$(op read "${ref}")"; then
    recordOpFailure
    return 1
  fi

  if [[ -z "${value}" ]]; then
    echo "${0##*/}: ${ref} 의 값이 비어 있습니다" >&2
    recordOpFailure
    return 1
  fi

  storeCache "${ref}" "${value}"
  printf '%s' "${value}"
}

runOpRead() {
  "${BASH}" "${0}" "${OP_READ_MODE}" "$@"
}

# op 호출은 커널 잠금 (lockf) 하나로 줄 세운다 — 쥔 쪽이 kill -9 로 죽어도 저절로 풀린다. lockf 가 없으면 잠금 없이
runOpReadInLine() {
  local exitCode=0

  if ! command -v lockf >/dev/null 2>&1; then
    runOpRead "$@"
    return
  fi

  mkdir -p "${STATE_DIR}"
  lockf -s -k -t "${LOCK_WAIT_SECONDS}" "${OP_LOCK}" "${BASH}" "${0}" "${OP_READ_MODE}" "$@" || exitCode=$?

  if (( exitCode != LOCK_TIMEOUT_EXIT )); then
    return "${exitCode}"
  fi

  echo "${0##*/}: 1Password 호출 잠금이 ${LOCK_WAIT_SECONDS}초 동안 풀리지 않아 잠금 없이 진행합니다" >&2
  runOpRead "$@"
}

# 꺼낸 값은 secretValue 에 담는다. forceRefresh 가 1 이면 사본을 보지 않고 다시 읽는다 (--warm).
# 여러 세션이 같은 값을 동시에 처음 꺼낼 때 인증 창이 겹치지 않게 op 는 잠금 안의 내부 모드가 부른다
readOpSecret() {
  local ref="${1}"
  local forceRefresh="${2:-0}"
  local failuresBefore value
  local exitCode=0

  if [[ "${forceRefresh}" != 1 ]] && readFreshCache "${CACHE_PREFIX}${ref}"; then
    return 0
  fi

  failuresBefore="$(readOpFailureCount)"
  value="$(runOpReadInLine "${ref}" "${forceRefresh}" "${failuresBefore}")" || exitCode=$?

  if (( exitCode == 0 )); then
    secretValue="${value}"
    return 0
  fi

  # 내부 모드의 실패는 1 뿐이다 — 그 밖의 코드는 lockf 자신이 잠금을 잡지 못한 것
  if (( exitCode != 1 )); then
    echo "${0##*/}: 1Password 호출 잠금을 잡지 못했습니다 (lockf 종료 ${exitCode}) — ${ref}" >&2
  fi

  return 1
}

readSecret() {
  if [[ "${1}" == op://* ]]; then
    readOpSecret "${1}"
  else
    secretValue="$(security find-generic-password -s "${1}" -w)"
  fi
}

# ~/.claude.json 의 맨 위와 프로젝트별 mcpServers 가운데 mcp-secret-env 로 실행하는 것의 op:// 인자 (두 겹으로 감싼 것 포함). 읽지 못하면 실패한다
readRegisteredRefs() {
  if [[ ! -f "${CLAUDE_JSON}" ]]; then
    return 0
  fi

  jq -r '
    [.mcpServers, (.projects // {} | .[]? | objects | .mcpServers)]
    | .[] | objects | .[] | objects
    | ([.command] + (.args // [])) | map(strings)
    | select(any(.[]; contains("mcp-secret-env")))
    | .[] | select(startswith("op://"))
  ' "${CLAUDE_JSON}" 2>/dev/null
}

listRegisteredRefs() {
  readRegisteredRefs \
    || echo "${0##*/}: ${CLAUDE_JSON} 을 읽지 못해 그 안의 참조는 건너뜁니다" >&2
}

listRefsFileRefs() {
  local line
  local lineNumber=0

  if [[ ! -f "${REFS_FILE}" ]]; then
    return 0
  fi

  while IFS= read -r line || [[ -n "${line}" ]]; do
    lineNumber=$(( lineNumber + 1 ))
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"

    if [[ -z "${line}" || "${line}" == \#* ]]; then
      continue
    fi

    # 줄 내용은 내지 않는다 — 참조 자리에 값을 잘못 적었을 수 있다
    if [[ "${line}" != op://* ]]; then
      echo "${0##*/}: ${REFS_FILE} 의 ${lineNumber}번째 줄이 op:// 로 시작하지 않아 건너뜁니다" >&2
      continue
    fi

    printf '%s\n' "${line}"
  done < "${REFS_FILE}"
}

listWarmRefs() {
  {
    listRegisteredRefs
    listRefsFileRefs
  } | awk 'NF && !seen[$0]++'
}

# 1Password CLI 인증은 터미널 칸 단위다 — 터미널이 아니면 참조마다 인증 창이 떠서 아예 읽지 않는다.
# 첫 참조가 실패하면 (인증 취소 · 잘못된 참조) 나머지마다 창을 다시 띄우지 않게 멈추고, 한 번 성공한 뒤의 실패는 건너뛰고 모아 알린다.
# 보관하지 않는 참조 (특수 문자) 는 "보관 안 함" 으로 따로 표시하고 실패로 세지 않는다.
# op 가 표준 입력 (터미널) 을 쓸 수 있게 목록은 3번으로 읽는다
warmCaches() {
  local refs ref total startedAt
  local attempted=0
  local opWorked=0
  local failed=""

  if [[ ! -t 0 ]]; then
    echo "${0##*/}: 터미널에서 실행하세요 — 터미널이 아니면 참조마다 인증 창이 뜹니다" >&2
    return 2
  fi

  refs="$(listWarmRefs)"

  if [[ -z "${refs}" ]]; then
    echo "미리 읽을 op:// 참조가 없습니다 (${CLAUDE_JSON} 의 mcp-secret-env 등록 · ${REFS_FILE})"
    return 0
  fi

  total="$(printf '%s\n' "${refs}" | wc -l | tr -d ' ')"

  while IFS= read -r ref <&3; do
    attempted=$(( attempted + 1 ))
    startedAt="$(date +%s)"

    if ! readOpSecret "${ref}" 1; then
      echo "실패       ${ref}"

      if (( opWorked == 0 )); then
        echo "${0##*/}: 인증이 취소됐거나 첫 참조가 잘못됐습니다 — 나머지 $(( total - attempted ))개는 시도하지 않았습니다" >&2
        return 1
      fi

      failed="${failed}  ${ref}"$'\n'
      continue
    fi

    opWorked=1

    if ! isCacheableRef "${ref}"; then
      echo "보관 안 함 ${ref}"
    elif isSavedSince "${CACHE_PREFIX}${ref}" "${startedAt}"; then
      echo "보관 갱신  ${ref}"
    else
      echo "실패       ${ref}"
      failed="${failed}  ${ref}"$'\n'
    fi
  done 3<<< "${refs}"

  secretValue=""

  if [[ -n "${failed}" ]]; then
    printf '보관하지 못한 참조 (옛 사본이 있으면 원래 만료까지 쓰인다):\n%s' "${failed}" >&2
    return 1
  fi
}

# 미리 갱신 대상 가운데 하나라도 사본이 없거나 · 저장 시각이 이상하거나 · 만료됐거나 · 곧 만료되면 0, 모두 넉넉하면 WARM_NOT_NEEDED_EXIT, 확인하지 못하면 1.
# 속성만 본다 (op 를 부르지 않고 값도 읽지 않음). 보관하지 않는 참조는 갱신해도 사본이 생기지 않아 세지 않는다
checkWarmNeeded() {
  local refs ref service savedAt age now exitCode

  # listWarmRefs 는 읽지 못한 등록을 건너뛰므로, "대상 없음" 으로 잘못 읽지 않게 먼저 본다
  if ! readRegisteredRefs >/dev/null; then
    echo "${0##*/}: ${CLAUDE_JSON} 을 읽지 못해 갱신이 필요한지 확인하지 못했습니다" >&2
    return 1
  fi

  if ! refs="$(listWarmRefs)"; then
    echo "${0##*/}: 미리 갱신 대상을 읽지 못해 갱신이 필요한지 확인하지 못했습니다" >&2
    return 1
  fi

  now="$(date +%s)"

  while IFS= read -r ref <&3; do
    if [[ -z "${ref}" ]] || ! isCacheableRef "${ref}"; then
      continue
    fi

    service="${CACHE_PREFIX}${ref}"
    exitCode=0
    cacheAttributes "${service}" >/dev/null || exitCode=$?

    if (( exitCode == KEYCHAIN_NOT_FOUND_EXIT )); then
      echo "보관 사본이 없는 값이 있음"
      return 0
    fi

    if (( exitCode != 0 )); then
      echo "${0##*/}: 키체인을 읽지 못해 갱신이 필요한지 확인하지 못했습니다 (security 종료 ${exitCode})" >&2
      return 1
    fi

    savedAt="$(cacheSavedAt "${service}")" || savedAt=""

    if ! age="$(cacheAge "${savedAt}" "${now}")"; then
      echo "저장 시각이 이상한 보관 사본이 있음"
      return 0
    fi

    if (( CACHE_SECONDS - age < WARM_AHEAD_SECONDS )); then
      echo "만료됐거나 $(( WARM_AHEAD_SECONDS / 3600 ))시간 안에 만료되는 보관 사본이 있음"
      return 0
    fi
  done 3<<< "${refs}"

  echo "$(( WARM_AHEAD_SECONDS / 3600 ))시간 안에 만료되는 보관 사본 없음"
  return "${WARM_NOT_NEEDED_EXIT}"
}

# 인자: epoch 초. GNU date (-d) 와 BSD date (-r) 어느 쪽에서도 같은 표시
formatEpoch() {
  local epoch="${1}"

  date -d "@${epoch}" '+%Y-%m-%d %H:%M' 2>/dev/null || date -r "${epoch}" '+%Y-%m-%d %H:%M' 2>/dev/null
}

describeExpiry() {
  local savedAt="${1}"
  local now="${2}"
  local age remaining

  if [[ -z "${savedAt}" ]]; then
    echo "저장 시각 모름 — 다음 정리 때 지움"
    return 0
  fi

  if ! age="$(cacheAge "${savedAt}" "${now}")"; then
    echo "저장 시각 이상 — 다음 정리 때 지움"
    return 0
  fi

  remaining=$(( CACHE_SECONDS - age ))

  if (( remaining <= 0 )); then
    echo "만료됨 — 다음 정리 때 지움"
    return 0
  fi

  echo "남은 $(( remaining / 86400 ))일 $(( remaining % 86400 / 3600 ))시간 $(( remaining % 3600 / 60 ))분 · 만료 $(formatEpoch "$(( now + remaining ))")"
}

showStatus() {
  local now cached service savedAt ref

  now="$(date +%s)"
  cached="$(listCachedServices)"

  echo "보관된 1Password 값 (보관 $(( CACHE_SECONDS / 86400 ))일 · 이름만 보이고 값은 보이지 않음)"

  while IFS= read -r service <&3; do
    if [[ -z "${service}" ]]; then
      continue
    fi

    savedAt="$(cacheSavedAt "${service}")" || savedAt=""
    echo "  ${service#"${CACHE_PREFIX}"}  $(describeExpiry "${savedAt}" "${now}")"
  done 3<<< "${cached}"

  while IFS= read -r ref <&3; do
    if ! grep -qxF "${CACHE_PREFIX}${ref}" <<< "${cached}"; then
      echo "  ${ref}  사본 없음"
    fi
  done 3< <(listWarmRefs)
}

# op:// 참조는 지연 시작 프록시를 거친다 — 세션이 뜰 때가 아니라 첫 쿼리 때 1Password 를 부른다 (2026-11-19 사용자 결정).
# --run 과 프록시가 띄운 실행기 (MCP_LAZY_CHILD) 는 건너뛴다
needsLazyProxy() {
  local ref="${1}"

  if [[ "${ref}" != op://* || "${runDirect}" == 1 ]]; then
    return 1
  fi

  [[ -z "${MCP_LAZY_CHILD:-}" ]]
}

printUsage() {
  echo "사용: ${0##*/} <환경 변수 이름> <op://… | 키체인 항목명> -- <서버 명령> [인자...]   (MCP 등록)" >&2
  echo "      ${0##*/} --run <환경 변수 이름> <op://… | 키체인 항목명> -- <명령> [인자...]   (명령줄 — 지연 시작 프록시 없이)" >&2
  echo "      ${0##*/} --warm    미리 갱신 대상을 모두 다시 읽어 보관 (터미널에서만)" >&2
  echo "      ${0##*/} --warm-needed   미리 갱신이 필요한지 확인 (종료 코드 0 필요 · ${WARM_NOT_NEEDED_EXIT} 불필요 · 그 밖은 확인 실패)" >&2
  echo "      ${0##*/} --status   보관된 사본과 남은 보관 시간" >&2
  echo "      ${0##*/} --sweep    지난 사본 정리 · 만료 임박 알림" >&2
}

if [[ "${1:-}" == "${OP_READ_MODE}" ]]; then
  # lockf 의 종료 코드 (75 상한 초과 등) 와 섞이지 않게 실패는 모두 1 로 낸다
  trap 'exitCode=$?; trap - EXIT; if (( exitCode != 0 )); then exit 1; fi' EXIT
  readOpSecretLocked "${2:?}" "${3:?}" "${4:?}"
  exit 0
fi

if [[ "${1:-}" == "--sweep" ]]; then
  sweepExpiredCaches
  notifyIfExpiringSoon
  exit 0
fi

if [[ "${1:-}" == "--warm" ]]; then
  warmCaches
  exit 0
fi

if [[ "${1:-}" == "--warm-needed" ]]; then
  checkWarmNeeded
  exit 0
fi

if [[ "${1:-}" == "--status" ]]; then
  showStatus
  exit 0
fi

# 프록시는 MCP 첫 요청을 받아야 명령을 띄워, MCP 서버가 아닌 명령은 --run 으로 프록시를 건너뛴다.
# MCP_LAZY_CHILD 는 프록시가 실행기에 주는 내부 표시라 --run 이 명령 환경에 새로 심지 않는다
runDirect=0

if [[ "${1:-}" == "--run" ]]; then
  runDirect=1
  shift
fi

if [[ $# -lt 4 || "${3:-}" != "--" ]]; then
  printUsage
  exit 2
fi

envName="${1:?환경 변수 이름이 필요합니다}"
secretRef="${2:?op:// 참조 또는 키체인 항목명이 필요합니다}"

# 이름이 잘못되면 export 가 값을 담은 오류를 낸다 — 값을 읽기 전에 막는다 (이름도 내지 않는다: 자리를 바꿔 적었을 수 있다)
if ! isValidEnvName "${envName}"; then
  echo "${0##*/}: 환경 변수 이름이 잘못됐습니다 — 영문자 · 숫자 · _ 만 쓰고 숫자로 시작할 수 없습니다" >&2
  printUsage
  exit 2
fi

if needsLazyProxy "${secretRef}"; then
  exec "${HOME}/.local/bin/mcp-lazy" "${0##*/} ${secretRef} ${*:4}" -- "${0}" "$@"
fi

readSecret "${secretRef}"

export "${envName}=${secretValue}"

exec "${@:4}"

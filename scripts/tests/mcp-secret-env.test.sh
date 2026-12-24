#!/usr/bin/env bash
# mcp-secret-env.sh 시험 — 가짜 op · security · osascript 를 PATH 맨 앞에 두고, HOME · 상태 · 설정 폴더를 임시 폴더로 돌려 돈다.
# 실제 1Password · 로그인 키체인 · 알림 센터는 건드리지 않는다. 잠금은 실제 /usr/bin/lockf 로 돈다. 모두 통과하면 0, 하나라도 어긋나면 1.
# 사용: bash scripts/tests/mcp-secret-env.test.sh   (TEST_BASH 로 시험할 bash 를 바꾼다 — 기본은 launchd 가 쓰는 /bin/bash)
set -euo pipefail

SCRIPT="$(cd "$(dirname "${0}")/.." && pwd)/mcp-secret-env.sh"
TEST_BASH="${TEST_BASH:-/bin/bash}"
WEEK=604800
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/mcp-secret-env-test.XXXXXX")"
FAKE="${ROOT}/fake"
LOGS="${ROOT}/logs"
OUT="${ROOT}/out"
STATE="${ROOT}/state/mcp-secret-env"
LOCK_FILE="${STATE}/op.lockfile"
# macOS 의 BSD lockf — Linux CI 에는 없다. 없으면 잠금을 쓰는 절은 건너뛴다 (macOS 시험은 그대로 돈다)
LOCKF_BIN="/usr/bin/lockf"
HAVE_LOCKF=0
[[ -x "${LOCKF_BIN}" ]] && HAVE_LOCKF=1
BASE_PATH="${ROOT}/bin:/usr/bin:/bin:/usr/sbin:/sbin"

passCount=0
failCount=0
blockerPids=""
extraEnv=()

killAll() {
  local pid

  for pid in ${1}; do
    kill -9 "${pid}" 2>/dev/null || true
  done
}

cleanUp() {
  if [[ -f "${FAKE}/op-pids" ]]; then
    xargs kill 2>/dev/null < "${FAKE}/op-pids" || true
  fi

  killAll "${blockerPids}"
  rm -rf "${ROOT}"
}

trap cleanUp EXIT

#--------------------------------------------------------------------------
# 가짜 도구
#--------------------------------------------------------------------------
mkdir -p "${ROOT}/bin" "${ROOT}/home" "${LOGS}" "${OUT}"

# 가짜 op: 호출을 세고, op-sleep 초만큼 자고, op-fail · op-fail-refs · op-empty 에 따라 실패하거나 빈 값을 낸다
cat > "${ROOT}/bin/op" <<'EOF'
#!/bin/bash
set -euo pipefail
printf '%s\n' "$*" >> "${FAKE_LOGS}/op-argv.log"

if [[ "${1:-}" != "read" ]]; then
  exit 2
fi

ref="${2}"
echo "$$" >> "${FAKE_DIR}/op-pids"
echo "${ref}" >> "${FAKE_DIR}/op-calls"
ticks=$(( $(cat "${FAKE_DIR}/op-sleep" 2>/dev/null || echo 0) * 10 ))

for (( i = 0; i < ticks; i++ )); do
  sleep 0.1
done

if [[ -f "${FAKE_DIR}/op-fail" ]] || grep -qxF "${ref}" "${FAKE_DIR}/op-fail-refs" 2>/dev/null; then
  echo "[ERROR] authorization prompt dismissed" >&2
  exit 1
fi

if [[ -f "${FAKE_DIR}/op-empty" ]]; then
  echo
  exit 0
fi

case "${ref}" in
  *special*) printf '%s\n' 'S3CRET-q"b\s' ;;
  *multiline*) printf '%s\n' 'S3CRET-line1' 'S3CRET-line2 "add-generic-password -s x"' ;;
  *hangul*) printf '%s\n' 'S3CRET-한글값' ;;
  *) printf 'S3CRET-%s\n' "$(printf '%s' "${ref}" | cksum | cut -d' ' -f1)" ;;
esac
EOF

# 가짜 security: 키체인 항목을 폴더 하나씩으로 흉내 낸다 (service · account · icmt · value). 인자는 모두 기록한다.
# -i 로 받은 명령은 이름만 security-stdin.log 에 남긴다 (값은 남기지 않음). security-add-fail 이 있으면 -i 는 아무것도 저장하지 않고 실패하고, security-find-fail 이 있으면 찾기가 "없음" (44) 이 아닌 코드로 실패한다
cat > "${ROOT}/bin/security" <<'EOF'
#!/bin/bash
set -euo pipefail
store="${FAKE_DIR}/keychain"
mkdir -p "${store}"
printf '%s\n' "$*" >> "${FAKE_LOGS}/security-argv.log"

keyOf() {
  printf '%s' "${1}" | od -An -tx1 | tr -d ' \n'
}

notFound() {
  echo "security: SecKeychainSearchCopyNext: The specified item could not be found in the keychain." >&2
  exit 44
}

printAttributes() {
  local dir="${1}"

  printf 'keychain: "/fake/login.keychain-db"\nversion: 512\nclass: "genp"\nattributes:\n'
  printf '    "acct"<blob>="%s"\n' "$(cat "${dir}/account")"
  printf '    "icmt"<blob>="%s"\n' "$(cat "${dir}/icmt")"
  printf '    "svce"<blob>="%s"\n' "$(cat "${dir}/service")"
}

runCommand() {
  local command="${1}"
  local service="" account="" comment="" value="" wantValue=0 dir item
  shift

  while (( $# > 0 )); do
    case "${1}" in
      -s) service="${2}"; shift 2 ;;
      -a) account="${2}"; shift 2 ;;
      -j) comment="${2}"; shift 2 ;;
      -w)
        if (( $# > 1 )); then
          value="${2}"
          shift 2
        else
          wantValue=1
          shift
        fi
        ;;
      *) shift ;;
    esac
  done

  dir="${store}/$(keyOf "${service}")"

  case "${command}" in
    find-generic-password)
      [[ ! -f "${FAKE_DIR}/security-find-fail" ]] || exit 36
      [[ -d "${dir}" ]] || notFound

      # 실제 security 처럼 출력 가능한 ASCII 가 아닌 값 (줄바꿈 포함) 은 16진수 (소문자) 로 바꿔 내보낸다
      if (( wantValue )) && [[ "$(LC_ALL=C tr -d ' -~' < "${dir}/value" | wc -c | tr -d ' ')" != 0 ]]; then
        od -An -tx1 < "${dir}/value" | tr -d ' \n'
        echo
      elif (( wantValue )); then
        cat "${dir}/value"
        echo
      else
        printAttributes "${dir}"
      fi
      ;;
    add-generic-password)
      mkdir -p "${dir}"
      printf '%s' "${service}" > "${dir}/service"
      printf '%s' "${account}" > "${dir}/account"
      printf '%s' "${comment}" > "${dir}/icmt"
      printf '%s' "${value}" > "${dir}/value"
      ;;
    delete-generic-password)
      [[ -d "${dir}" ]] || notFound
      rm -rf "${dir}"
      ;;
    dump-keychain)
      for item in "${store}"/*; do
        if [[ -d "${item}" ]]; then
          printAttributes "${item}"
        fi
      done
      ;;
    *)
      exit 2
      ;;
  esac
}

# security -i 의 한 줄을 셸처럼 나눈다 (큰따옴표 안의 \ 는 다음 글자를 그대로)
splitLine() {
  local line="${1}"
  local token="" inQuote=0 escaped=0 hasToken=0 i char

  tokens=()

  for (( i = 0; i < ${#line}; i++ )); do
    char="${line:i:1}"

    if (( escaped )); then
      token="${token}${char}"
      escaped=0
    elif (( inQuote )); then
      case "${char}" in
        \\) escaped=1 ;;
        \") inQuote=0 ;;
        *) token="${token}${char}" ;;
      esac
    elif [[ "${char}" == '"' ]]; then
      inQuote=1
      hasToken=1
    elif [[ "${char}" == ' ' ]]; then
      if (( hasToken )); then
        tokens+=("${token}")
        token=""
        hasToken=0
      fi
    else
      token="${token}${char}"
      hasToken=1
    fi
  done

  if (( hasToken )); then
    tokens+=("${token}")
  fi
}

if [[ "${1:-}" == "-i" ]]; then
  if [[ -f "${FAKE_DIR}/security-add-fail" ]]; then
    cat > /dev/null
    exit 1
  fi

  while IFS= read -r line; do
    splitLine "${line}"
    printf '%s\n' "${tokens[0]:-}" >> "${FAKE_LOGS}/security-stdin.log"
    runCommand "${tokens[@]}"
  done
  exit 0
fi

runCommand "$@"
EOF

cat > "${ROOT}/bin/osascript" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "${FAKE_LOGS}/osascript.log"

if [[ -f "${FAKE_DIR}/osascript-fail" ]]; then
  exit 1
fi
EOF

# 가짜 지연 시작 프록시: 불린 것만 기록하고 실패한다. 실행기는 ~/.local/bin/mcp-lazy 를 부르므로 그 자리에도 둔다
cat > "${ROOT}/bin/mcp-lazy" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "${FAKE_LOGS}/mcp-lazy.log"
exit 99
EOF

mkdir -p "${ROOT}/home/.local/bin"
cp "${ROOT}/bin/mcp-lazy" "${ROOT}/home/.local/bin/mcp-lazy"

# 겹쳐 쓴 꼴 (-- mcp-secret-env --run …) 이 PATH 에서 찾는 실행기 — 시험 대상 스크립트를 그대로 부른다
cat > "${ROOT}/bin/mcp-secret-env" <<EOF
#!/bin/bash
exec "${TEST_BASH}" "${SCRIPT}" "\$@"
EOF

chmod +x "${ROOT}/bin/op" "${ROOT}/bin/security" "${ROOT}/bin/osascript" "${ROOT}/bin/mcp-lazy" \
  "${ROOT}/home/.local/bin/mcp-lazy" "${ROOT}/bin/mcp-secret-env"

# lockf 만 빠진 /usr/bin — lockf 가 없는 장비를 흉내 낸다
NO_LOCKF_BIN="${ROOT}/usr-bin-without-lockf"
mkdir -p "${NO_LOCKF_BIN}"

for tool in /usr/bin/*; do
  if [[ "${tool##*/}" != lockf ]]; then
    ln -s "${tool}" "${NO_LOCKF_BIN}/${tool##*/}"
  fi
done

#--------------------------------------------------------------------------
# 도우미
#--------------------------------------------------------------------------
baseEnv=(
  HOME="${ROOT}/home" USER=tester PATH="${BASE_PATH}"
  XDG_STATE_HOME="${ROOT}/state" XDG_CONFIG_HOME="${ROOT}/config"
  MCP_SECRET_ENV_CLAUDE_JSON="${ROOT}/claude.json"
  FAKE_DIR="${FAKE}" FAKE_LOGS="${LOGS}"
)

# extraEnv 에 넣은 VAR=값 은 기본 환경 뒤에 붙어 덮어쓴다
runScript() {
  env -i "${baseEnv[@]}" MCP_LAZY_CHILD=1 ${extraEnv[@]+"${extraEnv[@]}"} "${TEST_BASH}" "${SCRIPT}" "$@"
}

# 사람이 명령줄에서 부르는 것처럼 MCP_LAZY_CHILD 없이
runScriptDirect() {
  env -i "${baseEnv[@]}" ${extraEnv[@]+"${extraEnv[@]}"} "${TEST_BASH}" "${SCRIPT}" "$@"
}

# 터미널 (pty) 을 붙여 돈다 — 표준 출력과 오류 출력이 한데 섞여 나오고, \r 과 표준 입력 끝 표시 (^D) 는 지운다
runScriptTty() {
  if [[ "$(uname -s)" == "Darwin" ]]; then
    script -q /dev/null /usr/bin/env -i "${baseEnv[@]}" MCP_LAZY_CHILD=1 "${TEST_BASH}" "${SCRIPT}" "$@" < /dev/null \
      | tr -d '\r\004' | sed 's/\^D//g'
    return
  fi

  # util-linux script (Linux CI): -c 명령 문자열 · -e 종료 코드 전달
  local tty_command
  printf -v tty_command '%q ' /usr/bin/env -i "${baseEnv[@]}" MCP_LAZY_CHILD=1 "${TEST_BASH}" "${SCRIPT}" "$@"
  script -q -e -c "${tty_command}" /dev/null < /dev/null \
    | tr -d '\r\004' | sed 's/\^D//g'
}

runFake() {
  env FAKE_DIR="${FAKE}" FAKE_LOGS="${LOGS}" "${ROOT}/bin/${1}" "${@:2}"
}

fakeValue() {
  case "${1}" in
    *special*) printf '%s' 'S3CRET-q"b\s' ;;
    *multiline*) printf '%s\n%s' 'S3CRET-line1' 'S3CRET-line2 "add-generic-password -s x"' ;;
    *hangul*) printf '%s' 'S3CRET-한글값' ;;
    *) printf 'S3CRET-%s' "$(printf '%s' "${1}" | cksum | cut -d' ' -f1)" ;;
  esac
}

resetWorld() {
  rm -rf "${FAKE}" "${ROOT}/state" "${ROOT}/config" "${ROOT}/claude.json"
  mkdir -p "${FAKE}/keychain"
}

writeRefsFile() {
  mkdir -p "${ROOT}/config/mcp-secret-env"
  printf '%s\n' "$@" > "${ROOT}/config/mcp-secret-env/refs"
}

# 주석 (-j) 을 그대로 받는다 — 저장 시각만 주면 옛 형식 사본 (값을 그대로 보관) 이 된다
putCache() {
  local ref="${1}"
  local value="${2}"
  local comment="${3}"

  printf 'add-generic-password -U -s "%s" -a "tester" -j "%s" -w "%s"\n' "mcp-secret-env ${ref}" "${comment}" "${value}" \
    | runFake security -i
}

# 실행기가 지금 쓰는 형식 (값은 base64, 주석은 "<저장 시각> base64")
putCacheBase64() {
  putCache "${1}" "$(printf '%s' "${2}" | base64 | tr -d '\n')" "${3} base64"
}

# 가짜 키체인에 실제로 든 값 그대로 (16진수로 바꾸지 않음)
cachedRaw() {
  local dir

  dir="${FAKE}/keychain/$(printf '%s' "mcp-secret-env ${1}" | od -An -tx1 | tr -d ' \n')"

  [[ -f "${dir}/value" ]] && cat "${dir}/value"
}

cachedComment() {
  runFake security find-generic-password -s "mcp-secret-env ${1}" 2>/dev/null \
    | sed -n 's/.*"icmt"<blob>="\([^"]*\)".*/\1/p'
}

# 새 형식이면 base64 를 풀어서
cachedValue() {
  if [[ "$(cachedComment "${1}")" == *" base64" ]]; then
    cachedRaw "${1}" | base64 -d
    return
  fi

  cachedRaw "${1}"
}

cachedSavedAt() {
  cachedComment "${1}" | sed -n 's/^\([0-9]*\).*/\1/p'
}

hasCache() {
  runFake security find-generic-password -s "mcp-secret-env ${1}" >/dev/null 2>&1
}

lacksCache() {
  ! hasCache "${1}"
}

looksHex() {
  [[ "${1}" =~ ^[0-9a-f]+$ ]] && (( ${#1} % 2 == 0 ))
}

keychainEmpty() {
  [[ -z "$(ls "${FAKE}/keychain")" ]]
}

opCalls() {
  lineCount "${FAKE}/op-calls"
}

lineCount() {
  if [[ ! -f "${1}" ]]; then
    echo 0
    return
  fi

  wc -l < "${1}" | tr -d ' '
}

waitForOpCalls() {
  local wanted="${1}"
  local i

  for (( i = 0; i < 100; i++ )); do
    if (( $(opCalls) >= wanted )); then
      return 0
    fi

    sleep 0.1
  done

  return 1
}

# 잠금 파일이 있고 지금 다른 프로세스가 쥐고 있음 (lockf -t 0 이 75 로 끝남)
lockHeld() {
  local exitCode=0

  [[ -f "${LOCK_FILE}" ]] || return 1
  "${LOCKF_BIN}" -s -k -t 0 "${LOCK_FILE}" /usr/bin/true || exitCode=$?

  (( exitCode == 75 ))
}

waitForLockHeld() {
  local i

  for (( i = 0; i < 50; i++ )); do
    if lockHeld; then
      return 0
    fi

    sleep 0.1
  done

  return 1
}

# 잠금 파일이 있고 (op 를 잠금 안에서 불렀다) 지금은 아무도 쥐고 있지 않음
lockReleased() {
  (( HAVE_LOCKF )) || return 0
  [[ -f "${LOCK_FILE}" ]] && "${LOCKF_BIN}" -s -k -t 0 "${LOCK_FILE}" /usr/bin/true
}

descendantPids() {
  local child

  for child in $(pgrep -P "${1}" || true); do
    echo "${child}"
    descendantPids "${child}"
  done
}

treeHasLockf() {
  local pid

  for pid in ${1}; do
    if [[ "$(ps -o comm= -p "${pid}" 2>/dev/null)" == *lockf ]]; then
      return 0
    fi
  done

  return 1
}

lacksLockfOnPath() {
  ! env -i PATH="${1}" /bin/bash -c 'command -v lockf' >/dev/null 2>&1
}

pass() {
  passCount=$(( passCount + 1 ))
  echo "  ok    ${1}"
}

fail() {
  failCount=$(( failCount + 1 ))
  echo "  FAIL  ${1}"
}

assertEq() {
  local name="${1}"
  local expected="${2}"
  local actual="${3}"

  if [[ "${expected}" == "${actual}" ]]; then
    pass "${name}"
    return
  fi

  fail "${name} (기대: ${expected} / 실제: ${actual})"
}

assertTrue() {
  local name="${1}"
  shift

  if "$@"; then
    pass "${name}"
    return
  fi

  fail "${name}"
}

assertNoSecret() {
  local name="${1}"
  local file="${2}"

  if [[ ! -f "${file}" ]]; then
    fail "${name} — 확인할 출력이 없음: ${file}"
    return
  fi

  if ! grep -q 'S3CRET' "${file}"; then
    pass "${name}"
    return
  fi

  fail "${name} — 값이 보임: ${file}"
}

fileContains() {
  grep -qF -- "${2}" "${1}"
}

# 대상 파일이 없으면 실패한다 (없는 파일로 통과하지 않게)
fileLacks() {
  [[ -f "${1}" ]] && ! grep -qF -- "${2}" "${1}"
}

#--------------------------------------------------------------------------
# 1. 신선한 사본은 op 없이, 7일이 지난 사본은 버리고 op 로
#--------------------------------------------------------------------------
echo "1. 7일 보관 경계"
resetWorld
now="$(date +%s)"
ref="op://Vault/fresh/password"
putCache "${ref}" "S3CRET-cached" $(( now - WEEK + 60 ))
runScript V "${ref}" -- /bin/sh -c 'printf "%s" "$V" > "$0"' "${OUT}/fresh"
assertEq "7일 안의 사본: op 호출 없음" 0 "$(opCalls)"
assertEq "7일 안의 사본: 사본 값을 넘김" "S3CRET-cached" "$(cat "${OUT}/fresh")"

ref="op://Vault/stale/password"
putCache "${ref}" "S3CRET-old" $(( now - WEEK - 1 ))
runScript V "${ref}" -- /bin/sh -c 'printf "%s" "$V" > "$0"' "${OUT}/stale"
assertEq "7일 지난 사본: op 한 번 호출" 1 "$(opCalls)"
assertEq "7일 지난 사본: 새 값을 넘김" "$(fakeValue "${ref}")" "$(cat "${OUT}/stale")"
assertEq "7일 지난 사본: 새 값으로 다시 보관" "$(fakeValue "${ref}")" "$(cachedValue "${ref}")"
assertTrue "7일 지난 사본: 보관 시각 갱신" test "$(cachedSavedAt "${ref}")" -ge "${now}"
assertTrue "끝난 뒤 잠금이 풀려 있음" lockReleased

#--------------------------------------------------------------------------
# 1b. 저장 시각이 이상한 사본 (미래 · 넘치는 숫자) 은 쓰지 않고 정리가 지움
#--------------------------------------------------------------------------
echo "1b. 저장 시각 이상"
resetWorld
now="$(date +%s)"
futureRef="op://Vault/future/password"
hugeRef="op://Vault/huge/password"
putCache "${futureRef}" "S3CRET-future" $(( now + 3600 ))
putCache "${hugeRef}" "S3CRET-huge" 12345678901234567890
runScript --status > "${OUT}/status-odd.out" 2>&1
assertTrue "--status: 미래 시각은 이상으로 표시" fileContains "${OUT}/status-odd.out" "${futureRef}  저장 시각 이상 — 다음 정리 때 지움"
assertTrue "--status: 20자리 시각은 이상으로 표시" fileContains "${OUT}/status-odd.out" "${hugeRef}  저장 시각 이상 — 다음 정리 때 지움"
runScript V "${futureRef}" -- /bin/sh -c 'printf "%s" "$V" > "$0"' "${OUT}/future"
runScript V "${hugeRef}" -- /bin/sh -c 'printf "%s" "$V" > "$0"' "${OUT}/huge"
assertEq "미래 · 20자리 사본은 쓰지 않고 op 를 부름" 2 "$(opCalls)"
assertEq "미래 시각 사본 대신 새 값" "$(fakeValue "${futureRef}")" "$(cat "${OUT}/future")"
assertEq "20자리 시각 사본 대신 새 값" "$(fakeValue "${hugeRef}")" "$(cat "${OUT}/huge")"
assertTrue "새 값의 보관 시각은 지금" test "$(cachedSavedAt "${futureRef}")" -le "$(date +%s)"

resetWorld
putCache "${futureRef}" "S3CRET-future" $(( now + 3600 ))
putCache "${hugeRef}" "S3CRET-huge" 12345678901234567890
runScript --sweep > "${OUT}/sweep-odd.out" 2>&1
assertTrue "정리가 미래 시각 사본을 지움" lacksCache "${futureRef}"
assertTrue "정리가 20자리 시각 사본을 지움" lacksCache "${hugeRef}"

#--------------------------------------------------------------------------
# 2. 동시에 다섯이 같은 참조를 처음 꺼내도 op 는 한 번
#--------------------------------------------------------------------------
echo "2. 동시 호출 줄 세우기"
if (( HAVE_LOCKF )); then
resetWorld
ref="op://Vault/shared/password"
echo 2 > "${FAKE}/op-sleep"
pids=""

for i in 1 2 3 4 5; do
  runScript V "${ref}" -- /bin/sh -c 'printf "%s" "$V" > "$0"' "${OUT}/concurrent-${i}" &
  pids="${pids} $!"
done

failedRuns=0

for pid in ${pids}; do
  wait "${pid}" || failedRuns=$(( failedRuns + 1 ))
done

assertEq "다섯 호출 모두 성공" 0 "${failedRuns}"
assertEq "op 호출은 한 번" 1 "$(opCalls)"
sameValues=0

for i in 1 2 3 4 5; do
  if [[ "$(cat "${OUT}/concurrent-${i}" 2>/dev/null)" == "$(fakeValue "${ref}")" ]]; then
    sameValues=$(( sameValues + 1 ))
  fi
done

assertEq "다섯 모두 같은 값을 받음" 5 "${sameValues}"
assertTrue "끝난 뒤 잠금이 풀려 있음" lockReleased
else
  echo "  skip  lockf 없음 (Linux) — 동시 호출 줄 세우기 건너뜀"
fi

#--------------------------------------------------------------------------
# 3. 잠금을 쥔 쪽이 kill -9 로 죽으면 잠금이 저절로 풀려 다음 호출이 곧바로 op 를 부름
#--------------------------------------------------------------------------
echo "3. 쥔 쪽이 kill -9 로 죽음"
if (( HAVE_LOCKF )); then
resetWorld
ref="op://Vault/killed/password"
echo 30 > "${FAKE}/op-sleep"
runScript V "${ref}" -- /bin/sh -c 'printf "%s" "$V" > "$0"' "${OUT}/killed" 2>/dev/null &
holderJob=$!
assertTrue "쥔 쪽이 op 를 불러 자는 중" waitForOpCalls 1
assertTrue "쥔 쪽이 잠금을 쥐고 있음" lockHeld
holderTree="$(descendantPids "${holderJob}")"
assertTrue "쥔 쪽 아래에 lockf 가 돈다" treeHasLockf "${holderTree}"
killAll "${holderTree}"
wait "${holderJob}" 2>/dev/null || true
echo 0 > "${FAKE}/op-sleep"
started="$(date +%s)"
rc=0
runScript V "${ref}" -- /bin/sh -c 'printf "%s" "$V" > "$0"' "${OUT}/after-kill" || rc=$?
elapsed=$(( $(date +%s) - started ))
assertEq "다음 호출 성공" 0 "${rc}"
assertEq "다음 호출이 값을 받음" "$(fakeValue "${ref}")" "$(cat "${OUT}/after-kill" 2>/dev/null)"
assertEq "다음 호출이 op 를 부름 (누적 2번)" 2 "$(opCalls)"
assertTrue "다음 호출이 곧바로 끝남 (${elapsed}초)" test "${elapsed}" -lt 10
assertTrue "끝난 뒤 잠금이 풀려 있음" lockReleased
else
  echo "  skip  lockf 없음 (Linux) — kill -9 뒤 잠금 해제 건너뜀"
fi

#--------------------------------------------------------------------------
# 4. 쥔 쪽의 op 가 실패하면 기다리던 호출은 op 없이 같이 실패, 그 뒤 새 호출은 op 를 부름
#--------------------------------------------------------------------------
echo "4. 실패 전파"
if (( HAVE_LOCKF )); then
resetWorld
ref="op://Vault/cancelled/password"
echo 2 > "${FAKE}/op-sleep"
touch "${FAKE}/op-fail"
runScript V "${ref}" -- /bin/sh -c 'printf "%s" "$V" > "$0"' "${OUT}/holder" 2> "${OUT}/holder.err" &
holderJob=$!
assertTrue "쥔 쪽이 op 를 불러 자는 중" waitForOpCalls 1
waiterPids=""

for i in 1 2 3; do
  runScript V "${ref}" -- /bin/sh -c 'printf "%s" "$V" > "$0"' "${OUT}/waiter-${i}" 2> "${OUT}/waiter-${i}.err" &
  waiterPids="${waiterPids} $!"
done

holderRc=0
wait "${holderJob}" || holderRc=$?
failedWaiters=0

for pid in ${waiterPids}; do
  wait "${pid}" || failedWaiters=$(( failedWaiters + 1 ))
done

assertTrue "쥔 쪽은 실패로 끝남" test "${holderRc}" -ne 0
assertEq "기다리던 셋 모두 실패" 3 "${failedWaiters}"
assertEq "op 호출은 쥔 쪽 한 번뿐" 1 "$(opCalls)"
assertTrue "기다리던 호출이 이유를 알림" fileContains "${OUT}/waiter-1.err" "기다리는 동안 앞선 1Password 호출이 실패해 다시 묻지 않고 끝냅니다"
assertTrue "실패하면 보관하지 않음" keychainEmpty
rm -f "${FAKE}/op-fail"
echo 0 > "${FAKE}/op-sleep"
rc=0
runScript V "${ref}" -- /bin/sh -c 'printf "%s" "$V" > "$0"' "${OUT}/retry" || rc=$?
assertEq "그 뒤 새 호출은 op 를 부름 (누적 2번)" 2 "$(opCalls)"
assertEq "그 뒤 새 호출은 성공" "$(fakeValue "${ref}")" "$(cat "${OUT}/retry" 2>/dev/null)"
assertTrue "끝난 뒤 잠금이 풀려 있음" lockReleased
else
  echo "  skip  lockf 없음 (Linux) — 실패 전파 건너뜀"
fi

#--------------------------------------------------------------------------
# 4b. 잠금이 상한 동안 풀리지 않으면 경고 뒤 잠금 없이 진행
#--------------------------------------------------------------------------
echo "4b. 잠금 기다림 상한"
if (( HAVE_LOCKF )); then
resetWorld
ref="op://Vault/blocked/password"
mkdir -p "${STATE}"
"${LOCKF_BIN}" -k "${LOCK_FILE}" /bin/sleep 30 &
blockerJob=$!
assertTrue "다른 프로세스가 잠금을 쥠" waitForLockHeld
blockerPids="${blockerJob} $(descendantPids "${blockerJob}")"
extraEnv=(MCP_SECRET_ENV_LOCK_WAIT_SECONDS=1)
started="$(date +%s)"
rc=0
runScript V "${ref}" -- /bin/sh -c 'printf "%s" "$V" > "$0"' "${OUT}/blocked" 2> "${OUT}/blocked.err" || rc=$?
elapsed=$(( $(date +%s) - started ))
extraEnv=()
assertEq "상한 초과: 성공" 0 "${rc}"
assertEq "상한 초과: 값을 받음" "$(fakeValue "${ref}")" "$(cat "${OUT}/blocked" 2>/dev/null)"
assertEq "상한 초과: op 한 번" 1 "$(opCalls)"
assertTrue "상한 초과: 경고" fileContains "${OUT}/blocked.err" "1초 동안 풀리지 않아 잠금 없이 진행합니다"
assertTrue "상한 초과: 막은 잠금 (30초) 보다 먼저 끝남 (${elapsed}초)" test "${elapsed}" -lt 10
killAll "${blockerPids}"
wait "${blockerJob}" 2>/dev/null || true
blockerPids=""
else
  echo "  skip  lockf 없음 (Linux) — 잠금 기다림 상한 건너뜀"
fi

#--------------------------------------------------------------------------
# 4c. lockf 가 없는 장비 — 잠금 없이 진행
#--------------------------------------------------------------------------
echo "4c. lockf 없음"
resetWorld
ref="op://Vault/nolockf/password"
noLockfPath="${ROOT}/bin:${NO_LOCKF_BIN}:/bin:/usr/sbin:/sbin"
assertTrue "가짜 PATH 에 lockf 가 없음" lacksLockfOnPath "${noLockfPath}"
extraEnv=(PATH="${noLockfPath}")
rc=0
runScript V "${ref}" -- /bin/sh -c 'printf "%s" "$V" > "$0"' "${OUT}/nolockf" 2> "${OUT}/nolockf.err" || rc=$?
extraEnv=()
assertEq "lockf 없음: 성공" 0 "${rc}"
assertEq "lockf 없음: 값을 받음" "$(fakeValue "${ref}")" "$(cat "${OUT}/nolockf" 2>/dev/null)"
assertEq "lockf 없음: 보관" "$(fakeValue "${ref}")" "$(cachedValue "${ref}")"
assertTrue "lockf 없음: 잠금 파일을 만들지 않음" test ! -e "${LOCK_FILE}"
assertTrue "lockf 없음: 경고 없음" test ! -s "${OUT}/nolockf.err"

#--------------------------------------------------------------------------
# 5. op 실패 · 빈 값은 보관하지 않음
#--------------------------------------------------------------------------
echo "5. 실패 · 빈 값"
resetWorld
ref="op://Vault/broken/password"
touch "${FAKE}/op-fail"
rc=0
runScript V "${ref}" -- /bin/sh -c 'exit 0' 2>/dev/null || rc=$?
assertTrue "op 실패: 실패로 끝남" test "${rc}" -ne 0
assertTrue "op 실패: 보관하지 않음" lacksCache "${ref}"
rm -f "${FAKE}/op-fail"
touch "${FAKE}/op-empty"
rc=0
runScript V "${ref}" -- /bin/sh -c 'exit 0' 2> "${OUT}/empty.err" || rc=$?
assertTrue "빈 값: 실패로 끝남" test "${rc}" -ne 0
assertTrue "빈 값: 보관하지 않음" lacksCache "${ref}"
assertTrue "빈 값: 이유를 알림" fileContains "${OUT}/empty.err" "의 값이 비어 있습니다"
assertTrue "끝난 뒤 잠금이 풀려 있음" lockReleased

#--------------------------------------------------------------------------
# 5b. 따옴표 · 역슬래시가 든 참조는 보관하지 않고 값만 온전히 넘김
#--------------------------------------------------------------------------
echo "5b. 보관하지 않는 참조"
resetWorld
checkUncached() {
  local label="${1}"
  local ref="${2}"
  local name="${3}"
  local addsBefore rc=0

  addsBefore="$(lineCount "${LOGS}/security-stdin.log")"
  runScript V "${ref}" -- /bin/sh -c 'printf "%s" "$V" > "$0"' "${OUT}/${name}" 2> "${OUT}/${name}.err" || rc=$?
  assertEq "${label}: 성공" 0 "${rc}"
  assertEq "${label}: 값을 온전히 넘김" "$(fakeValue "${ref}")" "$(cat "${OUT}/${name}" 2>/dev/null)"
  assertEq "${label}: security 에 add 명령이 가지 않음" "${addsBefore}" "$(lineCount "${LOGS}/security-stdin.log")"
  assertTrue "${label}: 보관하지 않음" lacksCache "${ref}"
  assertTrue "${label}: 이유를 알림" fileContains "${OUT}/${name}.err" "이 참조는 보관하지 않습니다"
  assertNoSecret "${label}: 오류 출력에 값 없음" "${OUT}/${name}.err"
}
checkUncached "따옴표가 든 참조" 'op://Vault/quo"te/password' quote
checkUncached "역슬래시가 든 참조" 'op://Vault/back\slash/password' backslash
callsBefore="$(opCalls)"
runScript V 'op://Vault/quo"te/password' -- /bin/sh -c 'exit 0' 2>/dev/null
assertEq "보관하지 않은 참조는 다음에 op 를 다시 부름" $(( callsBefore + 1 )) "$(opCalls)"

#--------------------------------------------------------------------------
# 5e. 값은 base64 로 보관 — 한글 · 여러 줄 · 따옴표와 역슬래시 값도 사본에서 원래 값 그대로
#--------------------------------------------------------------------------
echo "5e. base64 보관"
resetWorld
checkRoundTrip() {
  local label="${1}"
  local ref="${2}"
  local name="${3}"
  local callsBefore

  callsBefore="$(opCalls)"
  fakeValue "${ref}" > "${OUT}/${name}.expected"
  runScript V "${ref}" -- /bin/sh -c 'printf "%s" "$V" > "$0"' "${OUT}/${name}-1" 2> "${OUT}/${name}.err"
  runScript V "${ref}" -- /bin/sh -c 'printf "%s" "$V" > "$0"' "${OUT}/${name}-2" 2>> "${OUT}/${name}.err"
  assertTrue "${label}: 처음 값이 바이트까지 같음" cmp -s "${OUT}/${name}.expected" "${OUT}/${name}-1"
  assertTrue "${label}: 사본에서 읽은 값이 바이트까지 같음" cmp -s "${OUT}/${name}.expected" "${OUT}/${name}-2"
  assertEq "${label}: op 는 한 번" $(( callsBefore + 1 )) "$(opCalls)"
  assertTrue "${label}: 주석에 형식 표시" grep -qE '^[0-9]+ base64$' <<< "$(cachedComment "${ref}")"
  assertEq "${label}: 키체인에는 base64 한 줄만 (원래 값이 실리지 않음)" "$(fakeValue "${ref}" | base64 | tr -d '\n')" "$(cachedRaw "${ref}")"
  assertTrue "${label}: 오류 출력 없음" test ! -s "${OUT}/${name}.err"
}

# 이 장비에 있는 UTF-8 로캘 이름 — ko_KR 을 먼저, 없으면 (Linux CI) C, 그다음 아무 UTF-8. 하나도 없으면 빈 줄
# 없는 로캘을 주면 bash 가 경고를 내 "오류 출력 없음" 이 어긋난다. Linux 는 이름을 utf8 로 적는다
findUtf8Locale() {
  local installed pattern

  installed="$(locale -a 2>/dev/null || true)"

  for pattern in 'ko_KR\.utf-?8' 'C\.utf-?8' '.+\.utf-?8'; do
    if grep -m 1 -ixE "${pattern}" <<< "${installed}"; then
      return
    fi
  done

  echo ""
}

checkRoundTrip "한글 값" "op://Vault/hangul/password" hangul
checkRoundTrip "여러 줄 값" "op://Vault/multiline/password" multiline
checkRoundTrip "따옴표 · 역슬래시 값" "op://Vault/special/b64" special-b64
utf8Locale="$(findUtf8Locale)"
if [[ -n "${utf8Locale}" ]]; then
  extraEnv=(LANG="${utf8Locale}" LC_ALL="${utf8Locale}")
  checkRoundTrip "한글 값 (UTF-8 로캘 ${utf8Locale})" "op://Vault/hangul/utf8" hangul-utf8
  extraEnv=()
else
  echo "  skip  UTF-8 로캘 없음 — 한글 값 (UTF-8 로캘) 건너뜀"
fi

now="$(date +%s)"
ref="op://Vault/fresh64/password"
putCacheBase64 "${ref}" "S3CRET-새형식" $(( now - 100 ))
callsBefore="$(opCalls)"
runScript V "${ref}" -- /bin/sh -c 'printf "%s" "$V" > "$0"' "${OUT}/fresh64"
assertEq "새 형식 사본: op 없이 풀어서 씀" "${callsBefore}" "$(opCalls)"
assertEq "새 형식 사본: 원래 값" "S3CRET-새형식" "$(cat "${OUT}/fresh64")"

ref="op://Vault/legacy/plain"
putCache "${ref}" "S3CRET-legacy" $(( now - 100 ))
runScript V "${ref}" -- /bin/sh -c 'printf "%s" "$V" > "$0"' "${OUT}/legacy-plain"
assertEq "옛 형식 평범한 값: op 없이 그대로 씀" "${callsBefore}" "$(opCalls)"
assertEq "옛 형식 평범한 값: 원래 값" "S3CRET-legacy" "$(cat "${OUT}/legacy-plain")"

ref="op://Vault/legacy/oddhex"
putCache "${ref}" "abcde" $(( now - 100 ))
runScript V "${ref}" -- /bin/sh -c 'printf "%s" "$V" > "$0"' "${OUT}/legacy-oddhex"
assertEq "옛 형식 홀수 길이 16진수 꼴: op 없이 그대로 씀" "${callsBefore}" "$(opCalls)"
assertEq "옛 형식 홀수 길이 16진수 꼴: 원래 값" "abcde" "$(cat "${OUT}/legacy-oddhex")"

# 예전 실행기가 한글 값을 그대로 넣은 사본 — security -w 가 16진수로 바꿔 내보낸다
ref="op://Vault/legacy/hangul"
putCache "${ref}" "S3CRET-옛한글" $(( now - 100 ))
assertTrue "(대조) 가짜 security 가 옛 한글 값을 16진수로 내보냄" looksHex "$(runFake security find-generic-password -s "mcp-secret-env ${ref}" -w)"
runScript V "${ref}" -- /bin/sh -c 'printf "%s" "$V" > "$0"' "${OUT}/legacy-hex"
assertEq "옛 형식 16진수 꼴: 쓰지 않고 op 를 부름" $(( callsBefore + 1 )) "$(opCalls)"
assertEq "옛 형식 16진수 꼴: 1Password 값을 넘김" "$(fakeValue "${ref}")" "$(cat "${OUT}/legacy-hex")"
assertTrue "옛 형식 16진수 꼴: 새 형식으로 덮어씀" grep -qE '^[0-9]+ base64$' <<< "$(cachedComment "${ref}")"
assertEq "옛 형식 16진수 꼴: 덮어쓴 값" "$(fakeValue "${ref}")" "$(cachedValue "${ref}")"

ref="op://Vault/broken64/password"
putCache "${ref}" '!!!broken' "$(( now - 100 )) base64"
callsBefore="$(opCalls)"
runScript V "${ref}" -- /bin/sh -c 'printf "%s" "$V" > "$0"' "${OUT}/broken64"
assertEq "base64 표시인데 값이 깨짐: op 를 부름" $(( callsBefore + 1 )) "$(opCalls)"
assertEq "base64 표시인데 값이 깨짐: 1Password 값을 넘김" "$(fakeValue "${ref}")" "$(cat "${OUT}/broken64")"

ref="op://Vault/truncated64/password"
putCache "${ref}" "YWJ" "$(( now - 100 )) base64"
runScript V "${ref}" -- /bin/sh -c 'printf "%s" "$V" > "$0"' "${OUT}/truncated64"
assertEq "base64 표시인데 길이가 잘림: op 를 부름" $(( callsBefore + 2 )) "$(opCalls)"
assertEq "base64 표시인데 길이가 잘림: 1Password 값을 넘김" "$(fakeValue "${ref}")" "$(cat "${OUT}/truncated64")"

#--------------------------------------------------------------------------
# 5c. 키체인 저장이 실패하면 알리고 값은 그대로 넘김
#--------------------------------------------------------------------------
echo "5c. 저장 실패"
resetWorld
ref="op://Vault/savefail/password"
putCache "${ref}" "S3CRET-old" $(( $(date +%s) - WEEK - 1 ))
oldSavedAt="$(cachedSavedAt "${ref}")"
touch "${FAKE}/security-add-fail"
rc=0
runScript V "${ref}" -- /bin/sh -c 'printf "%s" "$V" > "$0"' "${OUT}/savefail" 2> "${OUT}/savefail.err" || rc=$?
assertEq "저장 실패: 성공" 0 "${rc}"
assertEq "저장 실패: 새 값을 넘김" "$(fakeValue "${ref}")" "$(cat "${OUT}/savefail" 2>/dev/null)"
assertEq "저장 실패: 옛 사본 그대로" "${oldSavedAt}" "$(cachedSavedAt "${ref}")"
assertTrue "저장 실패: 알림" fileContains "${OUT}/savefail.err" "값을 키체인에 보관하지 못했습니다"
assertNoSecret "저장 실패: 오류 출력에 값 없음" "${OUT}/savefail.err"
rm -f "${FAKE}/security-add-fail"

#--------------------------------------------------------------------------
# 5d. 환경 변수 이름이 잘못되면 값을 읽기 전에 사용법 오류
#--------------------------------------------------------------------------
echo "5d. 환경 변수 이름 검사"
resetWorld
ref="op://Vault/badname/password"
putCache "${ref}" "S3CRET-badname" $(( $(date +%s) - 100 ))
securityBefore="$(lineCount "${LOGS}/security-argv.log")"

for name in PG-PASSWORD 1PASS; do
  rc=0
  runScript "${name}" "${ref}" -- /bin/sh -c 'exit 0' > "${OUT}/badname-${name}.out" 2> "${OUT}/badname-${name}.err" || rc=$?
  assertEq "${name}: 2 로 끝남" 2 "${rc}"
  assertTrue "${name}: 이유를 알림" fileContains "${OUT}/badname-${name}.err" "환경 변수 이름이 잘못됐습니다"
  assertNoSecret "${name}: 오류 출력에 값 없음" "${OUT}/badname-${name}.err"
done

rm -f "${LOGS}/mcp-lazy.log"
rc=0
runScriptDirect PG-PASSWORD "${ref}" -- /bin/sh -c 'exit 0' 2>/dev/null || rc=$?
assertEq "프록시를 거칠 꼴도 2 로 끝남" 2 "${rc}"
assertEq "프록시를 부르지 않음" 0 "$(lineCount "${LOGS}/mcp-lazy.log")"
assertEq "op 호출 없음" 0 "$(opCalls)"
assertEq "키체인 호출 없음" "${securityBefore}" "$(lineCount "${LOGS}/security-argv.log")"

#--------------------------------------------------------------------------
# 6. --warm (터미널): 두 겹 등록 · refs 파일 · 신선해도 다시 읽기 · 성공 뒤의 실패는 건너뛰고 나머지 보관
#--------------------------------------------------------------------------
echo "6. --warm"
resetWorld
now="$(date +%s)"
pgRef="op://Vault/pg/password"
userRef="op://Vault/mysql/username"
passwordRef="op://Vault/mysql/password"
cliRef="op://Vault/cli/token"
runRef="op://Vault/api/token"
multiRef="op://Vault/multiline/key"
hangulRef="op://Vault/hangul/key"
quoteRef='op://Vault/quo"te/key'
cat > "${ROOT}/claude.json" <<EOF
{
  "mcpServers": {
    "pg": {"type": "stdio", "command": "mcp-secret-env", "args": ["PG_PASSWORD", "${pgRef}", "--", "npx", "-y", "dbhub"]},
    "other": {"type": "stdio", "command": "other-runner", "args": ["op://Vault/ignored/secret"]},
    "runner": {"type": "stdio", "command": "/Users/tester/.local/bin/mcp-secret-env", "args": ["--run", "API_TOKEN", "${runRef}", "--", "node", "x.js"]}
  },
  "projects": {
    "/work/app": {
      "mcpServers": {
        "mysql": {
          "type": "stdio",
          "command": "/Users/tester/.local/bin/mcp-secret-env",
          "args": ["MYSQL_USER", "${userRef}", "--", "/Users/tester/.local/bin/mcp-secret-env", "MYSQL_PASSWORD", "${passwordRef}", "--", "npx", "-y", "dbhub"]
        }
      }
    },
    "/work/empty": {"allowedTools": []}
  }
}
EOF
writeRefsFile "# 명령줄 DB 스크립트가 쓰는 참조" "" "  ${cliRef}" "${pgRef}" "S3CRET-typo" "${multiRef}" "${hangulRef}" "${quoteRef}"
putCache "${pgRef}" "S3CRET-old" $(( now - 100 ))
echo "${userRef}" > "${FAKE}/op-fail-refs"
rc=0
runScriptTty --warm > "${OUT}/warm.out" || rc=$?
assertEq "성공 뒤 하나 실패하면 1 로 끝남" 1 "${rc}"
assertEq "op 호출은 중복 없이 여덟" 8 "$(opCalls)"
assertEq "신선한 사본도 다시 읽음" "$(fakeValue "${pgRef}")" "$(cachedValue "${pgRef}")"
assertTrue "두 겹 등록의 안쪽 참조 보관 (실패 뒤에도 계속)" test "$(cachedValue "${passwordRef}")" = "$(fakeValue "${passwordRef}")"
assertTrue "--run 이 섞인 등록의 참조 보관" test "$(cachedValue "${runRef}")" = "$(fakeValue "${runRef}")"
assertTrue "refs 파일의 참조 보관" test "$(cachedValue "${cliRef}")" = "$(fakeValue "${cliRef}")"
assertTrue "실패한 바깥 참조는 보관하지 않음" lacksCache "${userRef}"
assertTrue "mcp-secret-env 가 아닌 등록의 참조는 읽지 않음" fileLacks "${LOGS}/op-argv.log" "op://Vault/ignored/secret"
assertTrue "실패한 참조를 모아 알림" fileContains "${OUT}/warm.out" "보관하지 못한 참조"
assertTrue "실패 줄에 참조 이름" fileContains "${OUT}/warm.out" "실패       ${userRef}"
assertTrue "보관 갱신 줄" fileContains "${OUT}/warm.out" "보관 갱신  ${pgRef}"
assertTrue "여러 줄 값도 보관 갱신" fileContains "${OUT}/warm.out" "보관 갱신  ${multiRef}"
assertTrue "ASCII 밖 값도 보관 갱신" fileContains "${OUT}/warm.out" "보관 갱신  ${hangulRef}"
assertEq "ASCII 밖 값: 사본이 원래 값" "$(fakeValue "${hangulRef}")" "$(cachedValue "${hangulRef}")"
assertTrue "특수 문자 참조는 보관 안 함으로 표시" fileContains "${OUT}/warm.out" "보관 안 함 ${quoteRef}"
assertTrue "보관 안 함은 실패 목록에 없음" fileLacks "${OUT}/warm.out" "  ${quoteRef}"
assertTrue "특수 문자 참조는 보관하지 않음" lacksCache "${quoteRef}"
assertTrue "op:// 가 아닌 refs 줄은 줄 번호만 알림" fileContains "${OUT}/warm.out" "5번째 줄이 op:// 로 시작하지 않아"
assertTrue "끝난 뒤 잠금이 풀려 있음" lockReleased

#--------------------------------------------------------------------------
# 6b. --status
#--------------------------------------------------------------------------
echo "6b. --status"
putCache "op://Vault/expired/password" "S3CRET-expired" $(( now - WEEK - 10 ))
runScript --status > "${OUT}/status.out" 2> "${OUT}/status.err"
assertTrue "보관된 참조와 남은 시간" grep -qE "^  ${pgRef}  남은 (6일 23시간|7일 0시간) [0-9]+분 · 만료 [0-9-]+ [0-9:]+$" "${OUT}/status.out"
assertTrue "지난 사본은 만료됨" fileContains "${OUT}/status.out" "op://Vault/expired/password  만료됨"
assertTrue "사본 없는 미리 갱신 대상" fileContains "${OUT}/status.out" "${userRef}  사본 없음"

#--------------------------------------------------------------------------
# 6c. --warm: 터미널이 아니면 아무것도 읽지 않고 거절
#--------------------------------------------------------------------------
echo "6c. --warm 터미널 아님"
securityBefore="$(lineCount "${LOGS}/security-argv.log")"
callsBefore="$(opCalls)"
rc=0
runScript --warm < /dev/null > "${OUT}/warm-notty.out" 2> "${OUT}/warm-notty.err" || rc=$?
assertEq "2 로 끝남" 2 "${rc}"
assertEq "op 호출 없음" "${callsBefore}" "$(opCalls)"
assertEq "키체인 호출 없음" "${securityBefore}" "$(lineCount "${LOGS}/security-argv.log")"
assertTrue "터미널에서 실행하라고 알림" fileContains "${OUT}/warm-notty.err" "터미널에서 실행하세요 — 터미널이 아니면 참조마다 인증 창이 뜹니다"

#--------------------------------------------------------------------------
# 6d. --warm: 첫 참조가 실패하면 멈춤
#--------------------------------------------------------------------------
echo "6d. --warm 첫 참조 실패"
resetWorld
writeRefsFile "op://Vault/first/password" "op://Vault/second/password" "op://Vault/third/password"
echo "op://Vault/first/password" > "${FAKE}/op-fail-refs"
rc=0
runScriptTty --warm > "${OUT}/warm-first.out" || rc=$?
assertEq "1 로 끝남" 1 "${rc}"
assertEq "op 는 첫 참조 한 번뿐" 1 "$(opCalls)"
assertTrue "나머지를 시도하지 않았다고 알림" fileContains "${OUT}/warm-first.out" "인증이 취소됐거나 첫 참조가 잘못됐습니다 — 나머지 2개는 시도하지 않았습니다"
assertTrue "나머지는 보관하지 않음" keychainEmpty

#--------------------------------------------------------------------------
# 6e. --warm: 키체인 저장이 실패하면 그 참조를 실패로 셈
#--------------------------------------------------------------------------
echo "6e. --warm 저장 실패"
resetWorld
writeRefsFile "op://Vault/one/password" "op://Vault/two/password"
touch "${FAKE}/security-add-fail"
rc=0
runScriptTty --warm > "${OUT}/warm-savefail.out" || rc=$?
assertEq "1 로 끝남" 1 "${rc}"
assertEq "op 는 두 참조 모두 부름" 2 "$(opCalls)"
assertTrue "보관 갱신을 찍지 않음" fileLacks "${OUT}/warm-savefail.out" "보관 갱신"
assertTrue "실패 줄" fileContains "${OUT}/warm-savefail.out" "실패       op://Vault/two/password"
assertTrue "실패한 참조를 모아 알림" fileContains "${OUT}/warm-savefail.out" "보관하지 못한 참조"
rm -f "${FAKE}/security-add-fail"

#--------------------------------------------------------------------------
# 6f. --warm: 참조가 하나도 없음
#--------------------------------------------------------------------------
echo "6f. --warm 대상 없음"
resetWorld
rc=0
runScriptTty --warm > "${OUT}/warm-empty.out" || rc=$?
assertEq "0 으로 끝남" 0 "${rc}"
assertTrue "없다고 알림" fileContains "${OUT}/warm-empty.out" "미리 읽을 op:// 참조가 없습니다"
assertEq "op 호출 없음" 0 "$(opCalls)"

#--------------------------------------------------------------------------
# 6g. --warm-needed: 0 필요 · 10 불필요 · 1 확인 실패, op 를 부르지 않고 값을 읽지 않음
#--------------------------------------------------------------------------
echo "6g. --warm-needed"
rm -f "${OUT}/warm-needed.out"
valueReadsBefore="$(grep -c -- ' -w$' "${LOGS}/security-argv.log" || true)"
opLinesBefore="$(lineCount "${LOGS}/op-argv.log")"
freshRef="op://Vault/fresh/password"
checkRef="op://Vault/check/password"
aheadAge=$(( WEEK - 2 * 86400 ))

# 넉넉한 사본 하나와 살펴볼 참조 하나를 대상으로 둔다
resetWarmNeeded() {
  resetWorld
  now="$(date +%s)"
  writeRefsFile "${freshRef}" "${checkRef}"
  putCacheBase64 "${freshRef}" "S3CRET-fresh" $(( now - 100 ))
}

assertWarmNeeded() {
  local name="${1}"
  local expected="${2}"
  local exitCode=0

  runScript --warm-needed < /dev/null >> "${OUT}/warm-needed.out" 2>&1 || exitCode=$?
  assertEq "${name}" "${expected}" "${exitCode}"
}

resetWarmNeeded
assertWarmNeeded "사본 없음: 필요" 0
putCacheBase64 "${checkRef}" "S3CRET-check" $(( now - WEEK - 10 ))
assertWarmNeeded "만료된 사본: 필요" 0
putCacheBase64 "${checkRef}" "S3CRET-check" $(( now - aheadAge - 60 ))
assertWarmNeeded "48시간 안에 만료: 필요" 0
putCacheBase64 "${checkRef}" "S3CRET-check" $(( now - aheadAge + 60 ))
assertWarmNeeded "48시간 넘게 남음: 불필요" 10
putCache "${checkRef}" "S3CRET-check" $(( now - 100 ))
assertWarmNeeded "옛 형식 사본도 넉넉하면 불필요" 10
putCacheBase64 "${checkRef}" "S3CRET-check" $(( now + 3600 ))
assertWarmNeeded "저장 시각이 미래: 필요" 0
putCache "${checkRef}" "S3CRET-check" 12345678901234567890
assertWarmNeeded "저장 시각이 넘치는 숫자: 필요" 0
putCache "${checkRef}" "S3CRET-check" "broken"
assertWarmNeeded "저장 시각이 숫자가 아님: 필요" 0

resetWarmNeeded
writeRefsFile "${freshRef}" 'op://Vault/quo"te/key' "op://Vault/한글/key"
assertWarmNeeded "보관하지 않는 참조는 세지 않음: 불필요" 10
writeRefsFile 'op://Vault/quo"te/key'
assertWarmNeeded "보관하지 않는 참조뿐: 불필요" 10
writeRefsFile "${freshRef}"
putCacheBase64 "op://Vault/one-off/password" "S3CRET-one-off" $(( now - WEEK - 10 ))
assertWarmNeeded "대상이 아닌 사본의 만료는 세지 않음: 불필요" 10
printf '{"mcpServers":{"pg":{"command":"mcp-secret-env","args":["V","%s","--","x"]}}}\n' "${checkRef}" > "${ROOT}/claude.json"
assertWarmNeeded "등록에만 있는 참조의 사본 없음: 필요" 0

resetWorld
assertWarmNeeded "대상 0개: 불필요" 10

resetWarmNeeded
writeRefsFile "${freshRef}"
printf '{broken' > "${ROOT}/claude.json"
assertWarmNeeded "등록 파일이 깨짐: 확인 실패" 1
rm -f "${ROOT}/claude.json"
touch "${FAKE}/security-find-fail"
assertWarmNeeded "키체인을 읽지 못함: 확인 실패" 1

if [[ "$(id -u)" != 0 ]]; then
  resetWarmNeeded
  chmod 000 "${ROOT}/config/mcp-secret-env/refs"
  assertWarmNeeded "refs 파일을 읽지 못함: 확인 실패" 1
  chmod 600 "${ROOT}/config/mcp-secret-env/refs"
fi

assertEq "op 호출 없음" "${opLinesBefore}" "$(lineCount "${LOGS}/op-argv.log")"
assertEq "값을 읽지 않음 (-w 없음)" "${valueReadsBefore}" "$(grep -c -- ' -w$' "${LOGS}/security-argv.log" || true)"

#--------------------------------------------------------------------------
# 8. 만료 전 알림 — 미리 갱신 대상의 사본만 본다 (7 의 sweep 출력도 여기서 모은다)
#--------------------------------------------------------------------------
echo "8. 만료 전 알림"
resetWorld
rm -f "${LOGS}/osascript.log"
now="$(date +%s)"
writeRefsFile "op://Vault/soon/password" "op://Vault/later/password"
putCacheBase64 "op://Vault/soon/password" "S3CRET-soon" $(( now - WEEK + 3600 ))
putCache "op://Vault/later/password" "S3CRET-later" $(( now - 100 ))
putCache "op://Vault/gone/password" "S3CRET-gone" $(( now - WEEK - 10 ))
putCacheBase64 "op://Vault/gone64/password" "S3CRET-gone64" $(( now - WEEK - 10 ))
putCache "op://Vault/hexlike/password" "c3b3" $(( now - 100 ))
securityValueReadsBefore="$(grep -c -- ' -w$' "${LOGS}/security-argv.log" || true)"
rc=0
runScript --sweep > "${OUT}/sweep.out" 2>&1 || rc=$?
assertEq "sweep 성공" 0 "${rc}"
assertTrue "지난 사본은 지움" lacksCache "op://Vault/gone/password"
assertTrue "지난 새 형식 사본도 지움" lacksCache "op://Vault/gone64/password"
assertTrue "남은 사본은 둠 (새 형식)" hasCache "op://Vault/soon/password"
assertTrue "16진수 꼴 옛 사본도 만료 전이면 둠 (값을 읽지 않음)" hasCache "op://Vault/hexlike/password"
assertEq "sweep 은 값을 읽지 않음 (-w 없음)" "${securityValueReadsBefore}" "$(grep -c -- ' -w$' "${LOGS}/security-argv.log" || true)"
assertEq "만료가 24시간 안이면 한 번 알림" 1 "$(lineCount "${LOGS}/osascript.log")"
runScript --sweep >> "${OUT}/sweep.out" 2>&1
assertEq "같은 날 다시 sweep 해도 또 알리지 않음" 1 "$(lineCount "${LOGS}/osascript.log")"
assertTrue "알림 글에 참조 이름 없음" fileLacks "${LOGS}/osascript.log" "op://"
assertTrue "알림 제목" fileContains "${LOGS}/osascript.log" "1Password 값 보관 만료 임박"

resetWorld
rm -f "${LOGS}/osascript.log"
writeRefsFile "op://Vault/later/password"
putCache "op://Vault/later/password" "S3CRET-later" $(( now - WEEK + 2 * 86400 ))
runScript --sweep >> "${OUT}/sweep.out" 2>&1
assertEq "만료가 24시간 밖이면 알리지 않음" 0 "$(lineCount "${LOGS}/osascript.log")"

resetWorld
rm -f "${LOGS}/osascript.log"
writeRefsFile "op://Vault/target/password"
putCache "op://Vault/target/password" "S3CRET-target" $(( now - 100 ))
putCache "op://Vault/one-off/password" "S3CRET-one-off" $(( now - WEEK + 3600 ))
runScript --sweep >> "${OUT}/sweep.out" 2>&1
assertTrue "대상이 아닌 사본은 남겨 둠 (만료 전)" hasCache "op://Vault/one-off/password"
assertEq "대상이 아닌 사본만 24시간 안 만료면 알리지 않음" 0 "$(lineCount "${LOGS}/osascript.log")"

resetWorld
rm -f "${LOGS}/osascript.log"
writeRefsFile "op://Vault/soon/password"
putCache "op://Vault/soon/password" "S3CRET-soon" $(( now - WEEK + 3600 ))
touch "${FAKE}/osascript-fail"
rc=0
runScript --sweep >> "${OUT}/sweep.out" 2>&1 || rc=$?
assertEq "osascript 가 실패해도 sweep 은 성공" 0 "${rc}"
assertEq "osascript 를 부름" 1 "$(lineCount "${LOGS}/osascript.log")"
assertTrue "알리지 못한 날은 기록하지 않음 (다음 정리 때 다시)" test ! -f "${STATE}/expiry-notified-on"

#--------------------------------------------------------------------------
# 9. 원래 동작 회귀: 환경 변수로 넘기기 · 두 겹 · 키체인 항목명 · 특수 문자 값의 보관 왕복
#--------------------------------------------------------------------------
echo "9. 원래 동작 회귀"
resetWorld
ref="op://Vault/plain/password"
runScript PG_PASSWORD "${ref}" -- /bin/sh -c 'printf "%s" "$PG_PASSWORD" > "$0"' "${OUT}/plain"
assertEq "op:// 값을 환경 변수로 넘김" "$(fakeValue "${ref}")" "$(cat "${OUT}/plain")"

userRef="op://Vault/db/username"
passwordRef="op://Vault/db/password"
runScript MYSQL_USER "${userRef}" -- "${TEST_BASH}" "${SCRIPT}" MYSQL_PASSWORD "${passwordRef}" -- \
  /bin/sh -c 'printf "%s|%s" "$MYSQL_USER" "$MYSQL_PASSWORD" > "$0"' "${OUT}/double"
assertEq "두 겹으로 감싼 꼴" "$(fakeValue "${userRef}")|$(fakeValue "${passwordRef}")" "$(cat "${OUT}/double")"

printf 'add-generic-password -U -s "%s" -a "tester" -j "" -w "%s"\n' "plain-keychain-item" "S3CRET-keychain" | runFake security -i
runScript TOKEN plain-keychain-item -- /bin/sh -c 'printf "%s" "$TOKEN" > "$0"' "${OUT}/keychain"
assertEq "키체인 항목명을 그대로 꺼냄" "S3CRET-keychain" "$(cat "${OUT}/keychain")"

ref="op://Vault/special/password"
callsBefore="$(opCalls)"
runScript V "${ref}" -- /bin/sh -c 'printf "%s" "$V" > "$0"' "${OUT}/special-1"
runScript V "${ref}" -- /bin/sh -c 'printf "%s" "$V" > "$0"' "${OUT}/special-2"
assertEq "따옴표 · 역슬래시 값: 처음" "$(fakeValue "${ref}")" "$(cat "${OUT}/special-1")"
assertEq "따옴표 · 역슬래시 값: 보관본에서" "$(fakeValue "${ref}")" "$(cat "${OUT}/special-2")"
assertEq "따옴표 · 역슬래시 값: op 는 한 번" $(( callsBefore + 1 )) "$(opCalls)"

rc=0
runScript V "${ref}" > /dev/null 2> "${OUT}/usage.err" || rc=$?
assertEq "잘못된 인자는 2 로 끝남" 2 "${rc}"
assertTrue "잘못된 인자에 사용법" fileContains "${OUT}/usage.err" "--warm"
assertTrue "사용법에 내부 모드는 없음" fileLacks "${OUT}/usage.err" "--op-read"

#--------------------------------------------------------------------------
# 10. --run: 명령줄 스크립트용 — 지연 시작 프록시 없이 바로 실행
#--------------------------------------------------------------------------
echo "10. --run"
resetWorld
rm -f "${LOGS}/mcp-lazy.log"
ref="op://Vault/run/token"
rc=0
runScriptDirect TOKEN "${ref}" -- /bin/sh -c 'exit 0' 2>/dev/null || rc=$?
assertEq "(대조) --run 없이 부르면 프록시를 거침" 99 "${rc}"
assertEq "(대조) 가짜 프록시가 불림" 1 "$(lineCount "${LOGS}/mcp-lazy.log")"
rm -f "${LOGS}/mcp-lazy.log"
rc=0
runScriptDirect --run TOKEN "${ref}" -- \
  /bin/sh -c 'printf "%s" "$TOKEN" > "$0"; printf "%s" "${MCP_LAZY_CHILD:-없음}" > "$1"; printf "%s\n" "$0" "$@" > "$2"; echo "명령 출력"' \
  "${OUT}/run" "${OUT}/run-lazy-flag" "${OUT}/run-argv" > "${OUT}/run.out" 2> "${OUT}/run.err" || rc=$?
assertEq "--run: 성공" 0 "${rc}"
assertEq "--run: 명령에 값을 넘김" "$(fakeValue "${ref}")" "$(cat "${OUT}/run" 2>/dev/null)"
assertEq "--run: 프록시를 부르지 않음" 0 "$(lineCount "${LOGS}/mcp-lazy.log")"
assertEq "--run: 명령 환경에 MCP_LAZY_CHILD 를 심지 않음" "없음" "$(cat "${OUT}/run-lazy-flag" 2>/dev/null)"
assertEq "--run: 값을 보관" "$(fakeValue "${ref}")" "$(cachedValue "${ref}")"
assertTrue "--run: 끝난 뒤 잠금이 풀려 있음" lockReleased

userRef="op://Vault/run/username"
passwordRef="op://Vault/run/password"
runScriptDirect --run DB_USER "${userRef}" -- mcp-secret-env --run DB_PASSWORD "${passwordRef}" -- \
  /bin/sh -c 'printf "%s|%s" "$DB_USER" "$DB_PASSWORD" > "$0"' "${OUT}/run-double" > "${OUT}/run-double.out" 2>&1 || true
assertEq "--run 겹쳐 쓴 꼴" "$(fakeValue "${userRef}")|$(fakeValue "${passwordRef}")" "$(cat "${OUT}/run-double" 2>/dev/null)"
assertEq "--run 겹쳐 쓴 꼴: 프록시를 부르지 않음" 0 "$(lineCount "${LOGS}/mcp-lazy.log")"

ref="op://Vault/run/cached"
putCache "${ref}" "S3CRET-run-cached" $(( $(date +%s) - 100 ))
callsBefore="$(opCalls)"
runScriptDirect --run TOKEN "${ref}" -- /bin/sh -c 'printf "%s" "$TOKEN" > "$0"' "${OUT}/run-cached" || true
assertEq "--run: 신선한 사본이면 op 를 부르지 않음" "${callsBefore}" "$(opCalls)"
assertEq "--run: 사본 값을 넘김" "S3CRET-run-cached" "$(cat "${OUT}/run-cached" 2>/dev/null)"

rc=0
runScriptDirect --run TOKEN "${ref}" > /dev/null 2> "${OUT}/run-usage.err" || rc=$?
assertEq "--run: 인자가 모자라면 2" 2 "${rc}"
assertTrue "--run: 인자가 모자라면 사용법" fileContains "${OUT}/run-usage.err" "--run <환경 변수 이름>"
rc=0
runScriptDirect --run TOKEN "${ref}" -- > /dev/null 2>&1 || rc=$?
assertEq "--run: 명령이 없으면 2" 2 "${rc}"
assertEq "--run: 잘못된 인자에서도 프록시를 부르지 않음" 0 "$(lineCount "${LOGS}/mcp-lazy.log")"

#--------------------------------------------------------------------------
# 7. 값이 출력 · 알림 · 프로세스 인자 어디에도 없음
#--------------------------------------------------------------------------
echo "7. 값 노출 없음"
assertNoSecret "--warm 출력" "${OUT}/warm.out"
assertNoSecret "--warm 첫 참조 실패 출력" "${OUT}/warm-first.out"
assertNoSecret "--warm 저장 실패 출력" "${OUT}/warm-savefail.out"
assertNoSecret "--warm 터미널 아님 오류 출력" "${OUT}/warm-notty.err"
assertNoSecret "--warm-needed 출력" "${OUT}/warm-needed.out"
assertNoSecret "--status 표준 출력" "${OUT}/status.out"
assertNoSecret "--status 오류 출력" "${OUT}/status.err"
assertNoSecret "--status 저장 시각 이상" "${OUT}/status-odd.out"
assertNoSecret "--sweep 출력" "${OUT}/sweep.out"
if (( HAVE_LOCKF )); then
  assertNoSecret "실패 전파 오류 출력" "${OUT}/waiter-1.err"
  assertNoSecret "상한 초과 오류 출력" "${OUT}/blocked.err"
else
  echo "  skip  lockf 없음 (Linux) — 실패 전파 · 상한 초과 오류 출력 건너뜀"
fi
assertNoSecret "--run 명령의 표준 출력" "${OUT}/run.out"
assertNoSecret "--run 명령의 오류 출력" "${OUT}/run.err"
assertNoSecret "--run 명령이 받은 인자" "${OUT}/run-argv"
assertNoSecret "--run 겹쳐 쓴 꼴의 출력" "${OUT}/run-double.out"
assertNoSecret "osascript 인자" "${LOGS}/osascript.log"
assertNoSecret "op 인자 (전체 시험)" "${LOGS}/op-argv.log"
# 시험 도우미가 직접 넣은 항목 (putCache) 은 -i 로 넣었으므로 인자 기록에 값이 없어야 한다
assertNoSecret "security 인자 (전체 시험)" "${LOGS}/security-argv.log"
assertTrue "security 에 값을 -w 인자로 넘긴 적 없음" fileLacks "${LOGS}/security-argv.log" "add-generic-password"
assertTrue "security -i 로 add 외의 명령이 간 적 없음 (값이 명령 줄을 깨지 않음)" fileLacks "${LOGS}/security-stdin.log" "S3CRET"
assertEq "security -i 로 간 명령은 모두 add" 0 "$(grep -vcx 'add-generic-password' "${LOGS}/security-stdin.log" || true)"

echo
echo "통과 ${passCount} · 실패 ${failCount}"

if (( failCount > 0 )); then
  exit 1
fi

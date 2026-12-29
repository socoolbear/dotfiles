#!/usr/bin/env bash
# auth-refresh 시험 — 가짜 1p-warmup · mcp-secret-env · aws · argocd · gom · curl · nc · open 을 PATH 맨 앞에 두고, HOME 을 임시 폴더로 돌려 돈다.
# 실제 브라우저 · 로그인 · AWS · ArgoCD · MCP 서버는 건드리지 않는다. 모두 통과하면 0, 하나라도 어긋나면 1.
# 사용: bash scripts/tests/auth-refresh.test.sh
set -euo pipefail

SCRIPT="$(cd "$(dirname "${0}")/../.." && pwd)/zsh/auth-refresh.zsh"
ORIG_PATH="${PATH}"
# 임시 HOME 을 주면 python3 의 사용자 site-packages (PyYAML 이 깔린 곳) 가 HOME 아래라 보이지 않는다 — 원래 HOME 기준 경로를 넘긴다
PYTHON_SITE="$(python3 -c 'import site; print(site.getusersitepackages())' 2>/dev/null || true)"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/auth-refresh-test.XXXXXX")"
BIN="${ROOT}/bin"
HOME_DIR="${ROOT}/home"
OUT="${ROOT}/out"
CALLS="${ROOT}/calls.log"
LOCAL_CONFIG="${HOME_DIR}/.config/zsh/auth-refresh.local.zsh"
AWS_CONFIG="${HOME_DIR}/.aws/config"
ARGOCD_CONFIG="${HOME_DIR}/.config/argocd/config"
GOM_WHOAMI="${HOME_DIR}/.gom/whoami.json"
MCP_CACHE="${HOME_DIR}/.claude/mcp-needs-auth-cache.json"
CURL_RESPONSE="${HOME_DIR}/.curl-response"
CURL_ARGS="${HOME_DIR}/curl.args"
CLEAN_BIN="${ROOT}/clean-bin"
TEST_PATH="${BIN}:${ORIG_PATH}"

passCount=0
failCount=0

cleanUp() {
  rm -rf "${ROOT}"
}

trap cleanUp EXIT

#--------------------------------------------------------------------------
# 가짜 도구 — 부른 인자를 CALLS 에 한 줄씩 남긴다
#--------------------------------------------------------------------------
mkdir -p "${BIN}" "${OUT}"

writeStub() {
  local name="${1}"

  cat > "${BIN}/${name}" <<EOF
#!/bin/bash
set -euo pipefail
printf '%s' "${name}" >> "${CALLS}"
for arg in "\$@"; do printf ' %s' "\${arg}" >> "${CALLS}"; done
printf '\n' >> "${CALLS}"
exit 0
EOF
  chmod +x "${BIN}/${name}"
}

for stub in aws argocd open; do
  writeStub "${stub}"
done

cat > "${BIN}/1p-warmup" <<EOF
#!/bin/bash
set -euo pipefail
echo "1p-warmup" >> "${CALLS}"
[[ ! -f "\${HOME}/.warmup-fail" ]]
EOF
chmod +x "${BIN}/1p-warmup"

# 종료 코드는 ~/.warm-needed-exit 에서 읽는다 (0 갱신 필요 · 10 불필요 · 그 밖 확인 실패, 파일이 없으면 10)
cat > "${BIN}/mcp-secret-env" <<EOF
#!/bin/bash
set -euo pipefail
echo "mcp-secret-env \$*" >> "${CALLS}"
echo "가짜 이유"
exit "\$(cat "\${HOME}/.warm-needed-exit" 2>/dev/null || echo 10)"
EOF
chmod +x "${BIN}/mcp-secret-env"

cat > "${BIN}/gom" <<EOF
#!/bin/bash
set -euo pipefail
printf '%s' "gom" >> "${CALLS}"
for arg in "\$@"; do printf ' %s' "\${arg}" >> "${CALLS}"; done
printf '\n' >> "${CALLS}"
if [[ "\${1:-}" == "auth" && "\${2:-}" == "whoami" ]]; then
  cat "\${HOME}/.gom/whoami.json" 2>/dev/null || true
  exit 0
fi
if [[ "\${1:-}" == "init" ]]; then
  [[ -f "\${HOME}/.gom/init-fail" ]] && exit 1
  exit 0
fi
exit 0
EOF
chmod +x "${BIN}/gom"

cat > "${BIN}/curl" <<EOF
#!/bin/bash
set -euo pipefail
printf '%s' "curl" >> "${CALLS}"
for arg in "\$@"; do printf ' %s' "\${arg}" >> "${CALLS}"; done
printf '\n' >> "${CALLS}"
printf '%s\n' "\$@" > "\${HOME}/curl.args"
cat "\${HOME}/.curl-response" 2>/dev/null || true
if [[ -f "\${HOME}/.curl-fail" ]]; then
  exit 1
fi
exit 0
EOF
chmod +x "${BIN}/curl"

# 서버 접속 확인 — ~/.nc-fail 에 남은 횟수만큼 실패하고 (파일이 없으면 닿음), ~/.nc-hang 이 있으면 응답 없이 멈춘다. 부른 인자는 ~/nc.args 에만 남긴다
cat > "${BIN}/nc" <<EOF
#!/bin/bash
set -euo pipefail
echo "\$*" >> "\${HOME}/nc.args"
[[ -e "\${HOME}/.nc-hang" ]] && exec sleep 15
left="\$(cat "\${HOME}/.nc-fail" 2>/dev/null || echo 0)"
(( left == 0 )) && exit 0
echo "\$(( left - 1 ))" > "\${HOME}/.nc-fail"
exit 1
EOF
chmod +x "${BIN}/nc"

#--------------------------------------------------------------------------
# 설정 · 토큰 도우미
#--------------------------------------------------------------------------
writeAwsToken() {
  local expiresAt="${1}"
  local tokenFile

  tokenFile="${HOME_DIR}/.aws/sso/cache/$(printf '%s' "sso-test" | shasum | cut -c1-40).json"
  mkdir -p "$(dirname "${tokenFile}")"
  printf '{"expiresAt":"%s"}\n' "${expiresAt}" > "${tokenFile}"
}

makeJwt() {
  python3 - "$1" <<'PY'
import base64, json, sys

def enc(obj):
    raw = json.dumps(obj, separators=(',', ':')).encode()
    return base64.urlsafe_b64encode(raw).rstrip(b'=').decode()

print(enc({'alg': 'none'}) + '.' + enc({'exp': int(sys.argv[1])}) + '.sig')
PY
}

writeArgocdToken() {
  local exp="${1}"
  local token

  token="$(makeJwt "${exp}")"
  mkdir -p "$(dirname "${ARGOCD_CONFIG}")"
  cat > "${ARGOCD_CONFIG}" <<EOF
contexts:
- name: argo-a
  server: https://argo-a.example.invalid
  user: argo-a
current-context: argo-a
users:
- name: argo-a
  auth-token: ${token}
- name: argo-unused
  auth-token: ${token}
EOF
}

writeLocalUrls() {
  local url="${1}"

  mkdir -p "$(dirname "${LOCAL_CONFIG}")"
  cat > "${LOCAL_CONFIG}" <<EOF
AUTH_REFRESH_URLS=("${url}")
AUTH_REFRESH_ALIASES=(okta:browser)
EOF
}

writeLocalMcpServer() {
  local entry="${1}"

  cat >> "${LOCAL_CONFIG}" <<EOF
AUTH_REFRESH_MCP_SERVERS=("${entry}")
EOF
}

writeGomToken() {
  local expiresAt="${1}"

  mkdir -p "$(dirname "${GOM_WHOAMI}")"
  printf '{"expires_at":%s}\n' "${expiresAt}" > "${GOM_WHOAMI}"
}

writeAwsConfig() {
  mkdir -p "$(dirname "${AWS_CONFIG}")"
  cat > "${AWS_CONFIG}" <<'EOF'
[profile test]
sso_session = sso-test
[sso-session sso-test]
sso_start_url = https://example.invalid/start
EOF
}

resetWorld() {
  rm -rf "${HOME_DIR}"
  rm -f "${CALLS}"
  mkdir -p "${HOME_DIR}"
  writeAwsConfig
  writeLocalUrls "https://example.invalid/sso"
}

useValidTokens() {
  writeAwsToken "2099-01-01T00:00:00Z"
  writeArgocdToken $(( $(date +%s) + 86400 ))
  writeGomToken "$(( $(date +%s) + 86400 )).5"
}

useExpiredTokens() {
  writeAwsToken "2000-01-01T00:00:00Z"
  writeArgocdToken $(( $(date +%s) - 3600 ))
  writeGomToken $(( $(date +%s) - 3600 ))
}

useWarmNeededExit() {
  printf '%s\n' "${1}" > "${HOME_DIR}/.warm-needed-exit"
}

clearCalls() {
  rm -f "${CALLS}"
}

runAuth() {
  local rc=0
  local -a pythonEnv=()
  [[ -n "${PYTHON_SITE}" ]] && pythonEnv=(PYTHONPATH="${PYTHON_SITE}")

  env -i HOME="${HOME_DIR}" PATH="${TEST_PATH}" ${pythonEnv[@]+"${pythonEnv[@]}"} \
    zsh -f -c 'source "$0"; auth-refresh "$@"' "${SCRIPT}" "$@" \
    > "${OUT}/stdout" 2> "${OUT}/stderr" || rc=$?

  return "${rc}"
}

# 가짜 터미널 안에서 돌린다. $1 은 재시도 물음마다 차례로 넣을 글자 (Enter = \r, Ctrl-C = \x03), 나머지는 auth-refresh 인자
# AUTH_PROMPT 를 주면 재시도 물음 대신 그 글이 나올 때 넣는다
runAuthTty() {
  local rc=0
  AUTH_KEYS="${1}" AUTH_PROMPT="${AUTH_PROMPT:-건너뛰기: }" AUTH_HOME="${HOME_DIR}" AUTH_PATH="${TEST_PATH}" AUTH_SITE="${PYTHON_SITE}" \
    python3 - "${SCRIPT}" "${@:2}" > "${OUT}/stdout" 2> "${OUT}/stderr" <<'PY' || rc=$?
import os, pty, select, sys, time

keys = os.environ['AUTH_KEYS'].encode().decode('unicode_escape').encode()
env = {'HOME': os.environ['AUTH_HOME'], 'PATH': os.environ['AUTH_PATH'], 'PYTHONPATH': os.environ['AUTH_SITE']}
pid, fd = pty.fork()
if pid == 0:
    os.execvpe('zsh', ['zsh', '-f', '-c', 'source "$0"; auth-refresh "$@"', *sys.argv[1:]], env)
prompt, seen, sent, deadline = os.environ['AUTH_PROMPT'].encode(), b'', 0, time.time() + 20
while time.time() < deadline:
    if not select.select([fd], [], [], 0.2)[0]:
        continue
    try:
        data = os.read(fd, 4096)
    except OSError:
        break
    if not data:
        break
    seen += data
    while seen.count(prompt) > sent and sent < len(keys):
        time.sleep(0.2)
        os.write(fd, keys[sent:sent + 1])
        if keys[sent:sent + 1] == b's':
            os.write(fd, b'\r')
        sent += 1
else:
    os.kill(pid, 9)
sys.stdout.buffer.write(seen.replace(b'\r\n', b'\n'))
sys.exit(os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1]) & 255)
PY
  return "${rc}"
}

callCount() {
  if [[ ! -f "${CALLS}" ]]; then
    echo 0
    return
  fi

  wc -l < "${CALLS}" | tr -d ' '
}

called() {
  [[ -f "${CALLS}" ]] && grep -qxF -- "${1}" "${CALLS}"
}

#--------------------------------------------------------------------------
# 단언
#--------------------------------------------------------------------------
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

fileContains() {
  grep -qF -- "${2}" "${1}"
}

#--------------------------------------------------------------------------
# 1. 인자 없음 — 전부 (유효한 토큰은 건너뜀)
#--------------------------------------------------------------------------
echo "1. 인자 없음"
resetWorld
useValidTokens
rc=0
runAuth || rc=$?
assertEq "인자 없음: 성공" 0 "${rc}"
assertEq "인자 없음: 1p-warmup · gom whoami · open 만 부름" \
  "$(printf '1p-warmup\ngom auth whoami\nopen https://example.invalid/sso')" "$(cat "${CALLS}")"
assertTrue "인자 없음: 1Password 성공 줄" fileContains "${OUT}/stdout" "1Password 값 미리 갱신: 성공"
assertTrue "인자 없음: AWS 건너뜀 줄" fileContains "${OUT}/stdout" "AWS SSO 로그인: 건너뜀 (토큰이 아직 유효)"
assertTrue "인자 없음: ArgoCD 건너뜀 줄" fileContains "${OUT}/stdout" "ArgoCD 로그인 (https://argo-a.example.invalid): 건너뜀 (토큰이 아직 유효)"
assertTrue "인자 없음: gom 건너뜀 줄" fileContains "${OUT}/stdout" "gom 로그인: 건너뜀 (토큰이 아직 유효)"
assertTrue "인자 없음: MCP 건너뜀 줄" fileContains "${OUT}/stdout" "MCP 연결: 건너뜀 (로컬 설정에 AUTH_REFRESH_MCP_SERVERS 없음)"
assertTrue "인자 없음: 브라우저 줄" fileContains "${OUT}/stdout" "브라우저 페이지 열기: 브라우저 열음 (로그인은 브라우저에서)"

#--------------------------------------------------------------------------
# 2. sso — 1Password 확인 뒤 만료된 토큰이면 aws → argocd → gom → open 순차
#--------------------------------------------------------------------------
echo "2. sso"
resetWorld
useExpiredTokens
rc=0
runAuth sso || rc=$?
assertEq "sso: 성공" 0 "${rc}"
assertEq "sso: 1Password 확인 → aws → argocd → gom → open 순서" \
  "$(printf 'mcp-secret-env --warm-needed\naws sso login --sso-session sso-test\nargocd login https://argo-a.example.invalid --sso\ngom auth whoami\ngom init\nopen https://example.invalid/sso')" \
  "$(cat "${CALLS}")"
assertTrue "sso: 1Password 건너뜀과 이유 줄" fileContains "${OUT}/stdout" "1Password 값 미리 갱신: 건너뜀 (가짜 이유)"
assertTrue "sso: AWS 성공 줄" fileContains "${OUT}/stdout" "AWS SSO 로그인: 성공"
assertTrue "sso: ArgoCD 성공 줄" fileContains "${OUT}/stdout" "ArgoCD 로그인 (https://argo-a.example.invalid): 성공"
assertTrue "sso: gom 성공 줄" fileContains "${OUT}/stdout" "gom 로그인: 성공"

#--------------------------------------------------------------------------
# 3. -f sso — 토큰이 유효해도 다시 로그인
#--------------------------------------------------------------------------
echo "3. -f sso"
resetWorld
useValidTokens
rc=0
runAuth -f sso || rc=$?
assertEq "-f sso: 성공" 0 "${rc}"
assertEq "-f sso: 유효해도 1p-warmup · aws · argocd · gom (확인은 안 함)" \
  "$(printf '1p-warmup\naws sso login --sso-session sso-test\nargocd login https://argo-a.example.invalid --sso\ngom auth whoami\ngom init\nopen https://example.invalid/sso')" \
  "$(cat "${CALLS}")"
assertTrue "-f sso: 유효해도 gom init 호출" called "gom init"

#--------------------------------------------------------------------------
# 4. 단계 선택 — 고른 단계만 부르고 결과 줄도 그 단계만
#--------------------------------------------------------------------------
echo "4. 단계 선택"
resetWorld
useExpiredTokens
rc=0
runAuth aws || rc=$?
assertEq "aws: 성공" 0 "${rc}"
assertEq "aws: aws 만 부름" "aws sso login --sso-session sso-test" "$(cat "${CALLS}")"
assertTrue "aws: 다른 단계 줄 없음" bash -c '! grep -q "ArgoCD\|브라우저\|1Password" "$0"' "${OUT}/stdout"

resetWorld
useExpiredTokens
rc=0
runAuth argocd || rc=$?
assertEq "argocd: 성공" 0 "${rc}"
assertEq "argocd: argocd 만 부름" "argocd login https://argo-a.example.invalid --sso" "$(cat "${CALLS}")"

resetWorld
useExpiredTokens
rc=0
runAuth browser || rc=$?
assertEq "browser: 성공" 0 "${rc}"
assertEq "browser: open 만 부름" "open https://example.invalid/sso" "$(cat "${CALLS}")"

resetWorld
useExpiredTokens
rc=0
runAuth 1p || rc=$?
assertEq "1p: 성공" 0 "${rc}"
assertEq "1p: 1p-warmup 만 부름" "1p-warmup" "$(cat "${CALLS}")"

resetWorld
useExpiredTokens
rc=0
runAuth okta || rc=$?
assertEq "okta 별칭: 성공" 0 "${rc}"
assertEq "okta 별칭: browser 로 이어 open만 부름" "open https://example.invalid/sso" "$(cat "${CALLS}")"

resetWorld
useExpiredTokens
rc=0
runAuth aws argocd || rc=$?
assertEq "aws argocd: 성공" 0 "${rc}"
assertEq "aws argocd: 두 단계만 부름" \
  "$(printf 'aws sso login --sso-session sso-test\nargocd login https://argo-a.example.invalid --sso')" \
  "$(cat "${CALLS}")"

#--------------------------------------------------------------------------
# 5. 모르는 인자
#--------------------------------------------------------------------------
echo "5. 모르는 인자"
resetWorld
useValidTokens
rc=0
runAuth bogus || rc=$?
assertEq "모르는 인자: exit 2" 2 "${rc}"
assertTrue "모르는 인자: 안내" fileContains "${OUT}/stderr" "모르는 인자 'bogus'"
assertEq "모르는 인자: 아무 단계도 부르지 않음" 0 "$(callCount)"

#--------------------------------------------------------------------------
# 6. 토큰 만료 · 유효 · 로컬 설정 없음
#--------------------------------------------------------------------------
echo "6. 토큰과 로컬 설정"
resetWorld
useValidTokens
rc=0
runAuth sso || rc=$?
assertEq "유효 토큰: aws · argocd 를 부르지 않음" \
  "$(printf 'mcp-secret-env --warm-needed\ngom auth whoami\nopen https://example.invalid/sso')" "$(cat "${CALLS}")"
assertTrue "유효 토큰: AWS 건너뜀" fileContains "${OUT}/stdout" "AWS SSO 로그인: 건너뜀 (토큰이 아직 유효)"
assertTrue "유효 토큰: ArgoCD 건너뜀" fileContains "${OUT}/stdout" "ArgoCD 로그인 (https://argo-a.example.invalid): 건너뜀 (토큰이 아직 유효)"

resetWorld
useExpiredTokens
writeAwsToken "2099-01-01T00:00:00Z"
rc=0
runAuth sso || rc=$?
assertTrue "AWS 유효 · ArgoCD 만료: aws 는 호출 안 함" bash -c '! grep -qxF "aws sso login --sso-session sso-test" "$0"' "${CALLS}"
assertTrue "AWS 유효 · ArgoCD 만료: argocd 는 호출" called "argocd login https://argo-a.example.invalid --sso"

resetWorld
useExpiredTokens
writeArgocdToken $(( $(date +%s) + 86400 ))
rc=0
runAuth sso || rc=$?
assertTrue "AWS 만료 · ArgoCD 유효: aws 는 호출" called "aws sso login --sso-session sso-test"
assertTrue "AWS 만료 · ArgoCD 유효: argocd 는 호출 안 함" bash -c '! grep -qxF "argocd login https://argo-a.example.invalid --sso" "$0"' "${CALLS}"

resetWorld
rm -f "${LOCAL_CONFIG}"
rc=0
runAuth browser || rc=$?
assertEq "로컬 설정 없음: 브라우저 단계는 건너뜀 (성공)" 0 "${rc}"
assertEq "로컬 설정 없음: open 을 부르지 않음" 0 "$(callCount)"
assertTrue "로컬 설정 없음: 안내 줄" fileContains "${OUT}/stdout" "브라우저 페이지 열기: 건너뜀 (로컬 설정에 AUTH_REFRESH_URLS 없음)"

#--------------------------------------------------------------------------
# 7. gom — 유효하면 건너뜀, 만료·없음·-f 면 init, 명령 없으면 실패
#--------------------------------------------------------------------------
echo "7. gom"
resetWorld
useValidTokens
rc=0
runAuth gom || rc=$?
assertEq "gom 유효: 성공" 0 "${rc}"
assertEq "gom 유효: whoami 만 부름" "gom auth whoami" "$(cat "${CALLS}")"
assertTrue "gom 유효: 건너뜀 줄" fileContains "${OUT}/stdout" "gom 로그인: 건너뜀 (토큰이 아직 유효)"

resetWorld
writeGomToken "$(( $(date +%s) + 86400 )).999"
rc=0
runAuth gom || rc=$?
assertEq "gom 소수점 expires_at 유효: 성공" 0 "${rc}"
assertTrue "gom 소수점 expires_at 유효: init 안 부름" bash -c '! grep -qxF "gom init" "$0"' "${CALLS}"
assertTrue "gom 소수점 expires_at 유효: 건너뜀 줄" fileContains "${OUT}/stdout" "gom 로그인: 건너뜀 (토큰이 아직 유효)"

resetWorld
useExpiredTokens
rc=0
runAuth gom || rc=$?
assertEq "gom 만료: 성공" 0 "${rc}"
assertEq "gom 만료: whoami → init" "$(printf 'gom auth whoami\ngom init')" "$(cat "${CALLS}")"
assertTrue "gom 만료: 성공 줄" fileContains "${OUT}/stdout" "gom 로그인: 성공"

resetWorld
rc=0
runAuth gom || rc=$?
assertEq "gom 값 없음: 성공" 0 "${rc}"
assertTrue "gom 값 없음: init 부름" called "gom init"
assertTrue "gom 값 없음: 성공 줄" fileContains "${OUT}/stdout" "gom 로그인: 성공"

resetWorld
useExpiredTokens
mkdir -p "${HOME_DIR}/.gom"
touch "${HOME_DIR}/.gom/init-fail"
rc=0
runAuth gom || rc=$?
assertEq "gom init 실패: exit 1" 1 "${rc}"
assertTrue "gom init 실패: 실패 줄" fileContains "${OUT}/stdout" "gom 로그인: 실패"

resetWorld
useValidTokens
mkdir -p "${CLEAN_BIN}"
ln -sf "$(command -v zsh)" "${CLEAN_BIN}/zsh"
SAVED_TEST_PATH="${TEST_PATH}"
TEST_PATH="${CLEAN_BIN}"
rc=0
runAuth gom || rc=$?
TEST_PATH="${SAVED_TEST_PATH}"
assertEq "gom 명령 없음: exit 1" 1 "${rc}"
assertTrue "gom 명령 없음: 실패 줄" fileContains "${OUT}/stdout" "gom 로그인: 실패 (gom 명령 없음)"

#--------------------------------------------------------------------------
# 8. mcp — 응답 확인과 needs-auth 캐시 정리
#--------------------------------------------------------------------------
echo "8. mcp"
resetWorld
rc=0
runAuth mcp || rc=$?
assertEq "mcp 설정 없음: 성공" 0 "${rc}"
assertTrue "mcp 설정 없음: 건너뜀 줄" fileContains "${OUT}/stdout" "MCP 연결: 건너뜀 (로컬 설정에 AUTH_REFRESH_MCP_SERVERS 없음)"
assertEq "mcp 설정 없음: curl 안 부름" 0 "$(callCount)"

resetWorld
writeLocalMcpServer "mcp-a=https://mcp-a.example.invalid/mcp"
printf 'data: {"jsonrpc":"2.0","id":1,"result":{"serverInfo":{"name":"test"}}}\n\n' > "${CURL_RESPONSE}"
mkdir -p "$(dirname "${MCP_CACHE}")"
cat > "${MCP_CACHE}" <<'EOF'
{
  "mcp-a": {"needsAuth": true},
  "keep-me": {"needsAuth": true}
}
EOF
rc=0
runAuth mcp || rc=$?
assertEq "mcp 정상: 성공" 0 "${rc}"
assertTrue "mcp 정상: 성공 + 캐시 정리 줄" fileContains "${OUT}/stdout" "MCP 연결 (mcp-a): 성공 (needs-auth 캐시 정리)"
assertTrue "mcp 정상: curl 호출 URL" fileContains "${CURL_ARGS}" "https://mcp-a.example.invalid/mcp"
assertTrue "mcp 정상: initialize 본문" fileContains "${CURL_ARGS}" '"method":"initialize"'
assertTrue "mcp 정상: Accept 헤더" fileContains "${CURL_ARGS}" "Accept: application/json, text/event-stream"
assertTrue "mcp 정상: 캐시에서 mcp-a 만 제거" python3 -c 'import json, sys; data = json.load(open(sys.argv[1])); assert list(data) == ["keep-me"]' "${MCP_CACHE}"

resetWorld
writeLocalMcpServer "mcp-a=https://mcp-a.example.invalid/mcp"
printf '{"jsonrpc":"2.0","id":1,"result":{}}\n' > "${CURL_RESPONSE}"
mkdir -p "$(dirname "${MCP_CACHE}")"
printf '{"other": {}}\n' > "${MCP_CACHE}"
rc=0
runAuth mcp || rc=$?
assertEq "mcp 키 없음: 성공" 0 "${rc}"
assertTrue "mcp 키 없음: 성공 줄" fileContains "${OUT}/stdout" "MCP 연결 (mcp-a): 성공"
assertTrue "mcp 키 없음: 캐시 문구 없음" bash -c '! grep -qF "needs-auth 캐시 정리" "$0"' "${OUT}/stdout"

resetWorld
writeLocalMcpServer "mcp-a=https://mcp-a.example.invalid/mcp"
printf '{"jsonrpc":"2.0","id":1,"error":{"code":-32601,"message":"method not found"}}\n' > "${CURL_RESPONSE}"
rc=0
runAuth mcp || rc=$?
assertEq "mcp result 없음: exit 1" 1 "${rc}"
assertTrue "mcp result 없음: 실패 줄" fileContains "${OUT}/stdout" "MCP 연결 (mcp-a): 실패"

resetWorld
writeLocalMcpServer "mcp-a=https://mcp-a.example.invalid/mcp"
printf '{"jsonrpc":"2.0","id":1,"result":{}}\n' > "${CURL_RESPONSE}"
touch "${HOME_DIR}/.curl-fail"
rc=0
runAuth mcp || rc=$?
assertEq "mcp curl 실패: exit 1" 1 "${rc}"
assertTrue "mcp curl 실패: 실패 줄" fileContains "${OUT}/stdout" "MCP 연결 (mcp-a): 실패"

#--------------------------------------------------------------------------
# 9. sso 의 1Password — 필요할 때만 먼저 갱신, 확인 실패는 보이고 나머지는 계속
#--------------------------------------------------------------------------
echo "9. sso 의 1Password"
loginCalls="$(printf 'aws sso login --sso-session sso-test\nargocd login https://argo-a.example.invalid --sso\ngom auth whoami\ngom init\nopen https://example.invalid/sso')"

resetWorld
useExpiredTokens
useWarmNeededExit 0
rc=0
runAuth sso || rc=$?
assertEq "갱신 필요: 성공" 0 "${rc}"
assertEq "갱신 필요: 1p-warmup 을 다른 로그인보다 먼저 부름" \
  "$(printf 'mcp-secret-env --warm-needed\n1p-warmup\n%s' "${loginCalls}")" "$(cat "${CALLS}")"
assertTrue "갱신 필요: 성공 줄" fileContains "${OUT}/stdout" "1Password 값 미리 갱신: 성공"

resetWorld
useExpiredTokens
useWarmNeededExit 0
touch "${HOME_DIR}/.warmup-fail"
rc=0
runAuth sso || rc=$?
assertEq "갱신 실패: exit 1" 1 "${rc}"
assertEq "갱신 실패: 나머지 단계는 계속" \
  "$(printf 'mcp-secret-env --warm-needed\n1p-warmup\n%s' "${loginCalls}")" "$(cat "${CALLS}")"
assertTrue "갱신 실패: 실패 줄" fileContains "${OUT}/stdout" "1Password 값 미리 갱신: 실패"

# 1 은 확인 오류, 2 는 --warm-needed 를 모르는 옛 실행기의 사용법 오류
for warmExit in 1 2; do
  resetWorld
  useExpiredTokens
  useWarmNeededExit "${warmExit}"
  rc=0
  runAuth sso || rc=$?
  assertEq "확인 실패 (${warmExit}): exit 1" 1 "${rc}"
  assertEq "확인 실패 (${warmExit}): 1p-warmup 없이 나머지 단계는 계속" \
    "$(printf 'mcp-secret-env --warm-needed\n%s' "${loginCalls}")" "$(cat "${CALLS}")"
  assertTrue "확인 실패 (${warmExit}): 실패 줄" fileContains "${OUT}/stdout" \
    "1Password 값 미리 갱신: 실패 (갱신이 필요한지 확인 못 함 — mcp-secret-env --warm-needed 종료 ${warmExit})"
done

# 장비에 깔린 진짜 mcp-secret-env 가 잡히지 않게, 필요한 도구만 모은 폴더와 시스템 폴더만 PATH 에 둔다
NO_MCP_BIN="${ROOT}/no-mcp-bin"
mkdir -p "${NO_MCP_BIN}"
for tool in 1p-warmup aws argocd gom curl nc open; do
  ln -s "${BIN}/${tool}" "${NO_MCP_BIN}/${tool}"
done
for tool in zsh jq python3; do
  printf '#!/bin/bash\nexec "%s" "$@"\n' "$(command -v "${tool}")" > "${NO_MCP_BIN}/${tool}"
  chmod +x "${NO_MCP_BIN}/${tool}"
done
resetWorld
useExpiredTokens
SAVED_TEST_PATH="${TEST_PATH}"
TEST_PATH="${NO_MCP_BIN}:/usr/bin:/bin"
rc=0
runAuth sso || rc=$?
TEST_PATH="${SAVED_TEST_PATH}"
assertEq "확인 명령 없음: exit 1" 1 "${rc}"
assertEq "확인 명령 없음: 나머지 단계는 계속" "${loginCalls}" "$(cat "${CALLS}")"
assertTrue "확인 명령 없음: 실패 줄" fileContains "${OUT}/stdout" \
  "1Password 값 미리 갱신: 실패 (갱신이 필요한지 확인 못 함 — mcp-secret-env 명령 없음)"

# 불필요 (10) 여도 늘 부르는 쪽이 이긴다 — 순서와 무관하고 한 번만 부른다
for args in "sso 1p" "1p sso" "sso all" "all" "sso -f"; do
  resetWorld
  useValidTokens
  read -r -a argList <<< "${args}"
  rc=0
  runAuth "${argList[@]}" || rc=$?
  assertEq "${args}: 성공" 0 "${rc}"
  assertEq "${args}: 1p-warmup 을 맨 먼저 부름" "1p-warmup" "$(head -1 "${CALLS}")"
  assertEq "${args}: 1p-warmup 은 한 번" 1 "$(grep -cx "1p-warmup" "${CALLS}")"
  assertTrue "${args}: 확인은 부르지 않음" bash -c '! grep -q "mcp-secret-env" "$0"' "${CALLS}"
done

# 개별 단계는 갱신이 필요해도 (-f 여도) 1Password 를 건드리지 않는다
for args in "aws" "aws argocd gom mcp browser" "-f aws"; do
  resetWorld
  useExpiredTokens
  useWarmNeededExit 0
  read -r -a argList <<< "${args}"
  rc=0
  runAuth "${argList[@]}" || rc=$?
  assertEq "${args}: 성공" 0 "${rc}"
  assertTrue "${args}: 1Password 를 건드리지 않음" bash -c '! grep -q "mcp-secret-env\|1p-warmup" "$0"' "${CALLS}"
  assertTrue "${args}: 1Password 줄 없음" bash -c '! grep -q "1Password" "$0"' "${OUT}/stdout"
done

#--------------------------------------------------------------------------
# 10. ArgoCD 서버에 닿지 않음 (VPN 끊김) — 안내하고 재시도를 묻는다
#--------------------------------------------------------------------------
echo "10. ArgoCD 서버 접속"
argocdLogin="argocd login https://argo-a.example.invalid --sso"
unreachableLine="ArgoCD 로그인 (https://argo-a.example.invalid): 실패 (서버에 닿지 않음"

resetWorld
useExpiredTokens
echo 9 > "${HOME_DIR}/.nc-fail"
rc=0
runAuth argocd gom || rc=$?
assertEq "터미널 아님: exit 1" 1 "${rc}"
assertEq "터미널 아님: 묻지 않고 argocd 없이 다음 단계로" "$(printf 'gom auth whoami\ngom init')" "$(cat "${CALLS}")"
assertTrue "터미널 아님: VPN 안내" fileContains "${OUT}/stderr" "VPN 이 끊겼을 수 있습니다"
assertTrue "터미널 아님: 실패 줄" fileContains "${OUT}/stdout" "${unreachableLine}"
assertEq "접속 확인: 주소에서 호스트와 포트를 읽음" "-z -G 2 argo-a.example.invalid 443" "$(cat "${HOME_DIR}/nc.args")"

resetWorld
useExpiredTokens
echo 2 > "${HOME_DIR}/.nc-fail"
rc=0
runAuthTty '\r\r' argocd || rc=$?
assertEq "Enter 두 번 뒤 연결됨: 성공" 0 "${rc}"
assertEq "Enter 두 번 뒤 연결됨: argocd 로그인" "${argocdLogin}" "$(cat "${CALLS}")"
assertEq "Enter 두 번 뒤 연결됨: 두 번 물음" 2 "$(grep -c "Enter = 다시 시도" "${OUT}/stdout")"

for key in 's' '\x03'; do
  resetWorld
  useExpiredTokens
  echo 9 > "${HOME_DIR}/.nc-fail"
  rc=0
  runAuthTty "${key}" argocd gom || rc=$?
  assertEq "건너뛰기 (${key}): exit 1" 1 "${rc}"
  assertEq "건너뛰기 (${key}): argocd 없이 다음 단계로" "$(printf 'gom auth whoami\ngom init')" "$(cat "${CALLS}")"
  assertTrue "건너뛰기 (${key}): 실패 줄" fileContains "${OUT}/stdout" "${unreachableLine}"
done

resetWorld
useExpiredTokens
touch "${HOME_DIR}/.nc-hang"
rc=0
SECONDS=0
runAuth argocd || rc=$?
elapsed="${SECONDS}"
assertEq "응답 없음: exit 1" 1 "${rc}"
assertTrue "응답 없음: 5초쯤에 끊음 (${elapsed}초)" test "${elapsed}" -ge 4 -a "${elapsed}" -le 8
assertTrue "응답 없음: 확인 중 안내" fileContains "${OUT}/stderr" "접속 확인 중"

resetWorld
useExpiredTokens
touch "${HOME_DIR}/.nc-hang"
rc=0
SECONDS=0
AUTH_PROMPT="최대 5초)" runAuthTty '\x03' argocd gom || rc=$?
elapsed="${SECONDS}"
assertEq "확인 중 Ctrl-C: exit 1" 1 "${rc}"
assertEq "확인 중 Ctrl-C: argocd 없이 다음 단계로" "$(printf 'gom auth whoami\ngom init')" "$(cat "${CALLS}")"
assertTrue "확인 중 Ctrl-C: 바로 멈춤 (${elapsed}초)" test "${elapsed}" -le 3

resetWorld
useValidTokens
echo 9 > "${HOME_DIR}/.nc-fail"
rc=0
runAuth argocd || rc=$?
assertEq "토큰 유효: 닿지 않아도 성공" 0 "${rc}"
assertTrue "토큰 유효: 접속 확인 안 함" test ! -e "${HOME_DIR}/nc.args"

echo
echo "통과 ${passCount} · 실패 ${failCount}"

if (( failCount > 0 )); then
  exit 1
fi

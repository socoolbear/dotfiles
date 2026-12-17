#!/usr/bin/env bash
# auth-refresh 시험 — 가짜 1p-warmup · aws · argocd · open 을 PATH 맨 앞에 두고, HOME 을 임시 폴더로 돌려 돈다.
# 실제 브라우저 · 로그인 · AWS · ArgoCD 는 건드리지 않는다. 모두 통과하면 0, 하나라도 어긋나면 1.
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

for stub in 1p-warmup aws argocd open; do
  writeStub "${stub}"
done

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
}

useExpiredTokens() {
  writeAwsToken "2000-01-01T00:00:00Z"
  writeArgocdToken $(( $(date +%s) - 3600 ))
}

clearCalls() {
  rm -f "${CALLS}"
}

runAuth() {
  local rc=0
  local -a pythonEnv=()
  [[ -n "${PYTHON_SITE}" ]] && pythonEnv=(PYTHONPATH="${PYTHON_SITE}")

  env -i HOME="${HOME_DIR}" PATH="${BIN}:${ORIG_PATH}" ${pythonEnv[@]+"${pythonEnv[@]}"} \
    zsh -f -c 'source "$0"; auth-refresh "$@"' "${SCRIPT}" "$@" \
    > "${OUT}/stdout" 2> "${OUT}/stderr" || rc=$?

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
assertEq "인자 없음: 1p-warmup 과 open 만 부름" \
  "$(printf '1p-warmup\nopen https://example.invalid/sso')" "$(cat "${CALLS}")"
assertTrue "인자 없음: 1Password 성공 줄" fileContains "${OUT}/stdout" "1Password 값 미리 갱신: 성공"
assertTrue "인자 없음: AWS 건너뜀 줄" fileContains "${OUT}/stdout" "AWS SSO 로그인: 건너뜀 (토큰이 아직 유효)"
assertTrue "인자 없음: ArgoCD 건너뜀 줄" fileContains "${OUT}/stdout" "ArgoCD 로그인 (https://argo-a.example.invalid): 건너뜀 (토큰이 아직 유효)"
assertTrue "인자 없음: 브라우저 줄" fileContains "${OUT}/stdout" "브라우저 페이지 열기: 브라우저 열음 (로그인은 브라우저에서)"

#--------------------------------------------------------------------------
# 2. sso — 만료된 토큰이면 aws → argocd → open 순차, 1p 없음
#--------------------------------------------------------------------------
echo "2. sso"
resetWorld
useExpiredTokens
rc=0
runAuth sso || rc=$?
assertEq "sso: 성공" 0 "${rc}"
assertEq "sso: aws → argocd → open 순서" \
  "$(printf 'aws sso login --sso-session sso-test\nargocd login https://argo-a.example.invalid --sso\nopen https://example.invalid/sso')" \
  "$(cat "${CALLS}")"
assertTrue "sso: 1Password 줄 없음" bash -c '! grep -q "1Password" "$0"' "${OUT}/stdout"
assertTrue "sso: AWS 성공 줄" fileContains "${OUT}/stdout" "AWS SSO 로그인: 성공"
assertTrue "sso: ArgoCD 성공 줄" fileContains "${OUT}/stdout" "ArgoCD 로그인 (https://argo-a.example.invalid): 성공"

#--------------------------------------------------------------------------
# 3. -f sso — 토큰이 유효해도 다시 로그인
#--------------------------------------------------------------------------
echo "3. -f sso"
resetWorld
useValidTokens
rc=0
runAuth -f sso || rc=$?
assertEq "-f sso: 성공" 0 "${rc}"
assertEq "-f sso: 유효해도 aws · argocd 로그인" \
  "$(printf 'aws sso login --sso-session sso-test\nargocd login https://argo-a.example.invalid --sso\nopen https://example.invalid/sso')" \
  "$(cat "${CALLS}")"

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
assertEq "유효 토큰: aws · argocd 를 부르지 않음" "open https://example.invalid/sso" "$(cat "${CALLS}")"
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

echo
echo "통과 ${passCount} · 실패 ${failCount}"

if (( failCount > 0 )); then
  exit 1
fi

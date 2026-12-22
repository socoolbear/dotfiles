#!/usr/bin/env bash
# cc-safety-net-policy.sh 시험 — 임시 HOME 으로 설치 기록과 정책 파일 경로를 돌려 돈다.
# 실제 ~/.cc-safety-net · ~/.claude 는 건드리지 않는다. 모두 통과하면 0, 하나라도 어긋나면 1.
# 사용: bash scripts/tests/cc-safety-net-policy.test.sh
set -euo pipefail

SCRIPT="$(cd "$(dirname "$0")/.." && pwd)/cc-safety-net-policy.sh"
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/cc-safety-net-policy-test.XXXXXX")"
HOME_DIR="${ROOT}/home"
OUT="${ROOT}/out"
POLICY="${HOME_DIR}/.cc-safety-net/policy.json"
EXPECTED_POLICY='{"version": 1, "secret_protection": {"enabled": false}, "destructive_command_protection": {"overrides": {"git.push-delete": "off", "git.branch-force-delete": "off"}}}'

passCount=0
failCount=0

cleanUp() {
  rm -rf "${ROOT}"
}

trap cleanUp EXIT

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

fileMode() {
  # GNU stat 의 -f 는 파일 시스템 정보를 출력한 뒤 실패해 값에 섞이므로 -c 를 먼저 부른다
  stat -c '%a' "${1}" 2>/dev/null || stat -f '%Lp' "${1}"
}

#--------------------------------------------------------------------------
# 세계 · 가짜 설치 기록
#--------------------------------------------------------------------------
resetWorld() {
  rm -rf "${HOME_DIR}" "${OUT}"
  mkdir -p "${HOME_DIR}" "${OUT}"
}

writeInstalled() {
  local version=$1
  local sha=${2:-}
  local file="${HOME_DIR}/.claude/plugins/installed_plugins.json"

  mkdir -p "$(dirname "${file}")"
  jq -n --arg version "${version}" --arg sha "${sha}" '
    {
      version: 2,
      plugins: {
        "cc-safety-net@cc-marketplace": [
          {scope: "user", version: $version}
          + (if $sha != "" then {gitCommitSha: $sha} else {} end)
        ]
      }
    }' > "${file}"
}

runPolicy() {
  local rc=0

  env -i HOME="${HOME_DIR}" PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
    bash "${SCRIPT}" "$@" >"${OUT}/stdout" 2>"${OUT}/stderr" || rc=$?
  return "${rc}"
}

#--------------------------------------------------------------------------
# 1. 검토한 판 · 커밋이 맞으면 정책 파일을 만든다
#--------------------------------------------------------------------------
echo "1. 정책 파일 생성"
resetWorld
writeInstalled "2.9.2" "53ea55a3aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
rc=0
runPolicy || rc=$?
assertEq "생성: 성공" 0 "${rc}"
assertTrue "생성: 정책 파일 있음" test -f "${POLICY}"
assertEq "생성: 내용" "$(printf '%s' "${EXPECTED_POLICY}" | jq -S .)" "$(jq -S . "${POLICY}")"
assertEq "생성: 폴더 700" "700" "$(fileMode "$(dirname "${POLICY}")")"
assertEq "생성: 파일 600" "600" "$(fileMode "${POLICY}")"
assertTrue "생성: 안내" fileContains "${OUT}/stdout" "cc-safety-net 정책 파일을 만듦"

#--------------------------------------------------------------------------
# 2. dry-run — 파일을 만들지 않는다
#--------------------------------------------------------------------------
echo "2. dry-run"
resetWorld
writeInstalled "2.9.2" "53ea55a3aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
rc=0
runPolicy --dry-run || rc=$?
assertEq "dry-run: 성공" 0 "${rc}"
assertTrue "dry-run: 정책 파일 없음" test ! -e "${POLICY}"
assertTrue "dry-run: 만들 것 안내" fileContains "${OUT}/stdout" "[dry] 정책 파일 만들기: ${POLICY}"

resetWorld
writeInstalled "2.9.3" "53ea55a3"
rc=0
runPolicy --dry-run || rc=$?
assertEq "dry-run 미검토 판: 성공" 0 "${rc}"
assertTrue "dry-run 미검토 판: 정책 파일 없음" test ! -e "${POLICY}"
assertTrue "dry-run 미검토 판: 조건부 안내" fileContains "${OUT}/stdout" "(설치 뒤 cc-safety-net 이 검토한 판"

#--------------------------------------------------------------------------
# 3. 검토한 판 · 커밋이 아니면 만들지 않는다
#--------------------------------------------------------------------------
echo "3. 검토하지 않은 판 · 커밋"
resetWorld
writeInstalled "2.9.3" "53ea55a3"
rc=0
runPolicy || rc=$?
assertEq "미검토 판: 성공 (경고만)" 0 "${rc}"
assertTrue "미검토 판: 정책 파일 없음" test ! -e "${POLICY}"
assertTrue "미검토 판: 경고" fileContains "${OUT}/stdout" "2.9.3"

resetWorld
writeInstalled "2.9.2" "deadbeef00000000000000000000000000000000"
rc=0
runPolicy || rc=$?
assertEq "커밋 불일치: 성공 (경고만)" 0 "${rc}"
assertTrue "커밋 불일치: 정책 파일 없음" test ! -e "${POLICY}"
assertTrue "커밋 불일치: 경고" fileContains "${OUT}/stdout" "검토한 커밋"

resetWorld
writeInstalled "2.8.1"
rc=0
runPolicy || rc=$?
assertEq "커밋 목록 없는 검토 판: 성공" 0 "${rc}"
assertTrue "커밋 목록 없는 검토 판: 정책 파일 있음" test -f "${POLICY}"

resetWorld
writeInstalled "2.9.1" ""
rc=0
runPolicy || rc=$?
assertEq "검토 판 2.9.1: 성공" 0 "${rc}"
assertTrue "검토 판 2.9.1: 정책 파일 있음" test -f "${POLICY}"

#--------------------------------------------------------------------------
# 4. 기존 파일 보호
#--------------------------------------------------------------------------
echo "4. 기존 파일 보호"
resetWorld
writeInstalled "2.9.2" "53ea55a3"
mkdir -p "$(dirname "${POLICY}")"
printf '%s\n' '{"version": 1}' > "${POLICY}"
rc=0
runPolicy || rc=$?
assertEq "기존 파일 일부: 성공" 0 "${rc}"
assertEq "기존 파일 일부: 덮어쓰지 않음" '{"version": 1}' "$(cat "${POLICY}")"
assertTrue "기존 파일 일부: 빠진 규칙 안내" fileContains "${OUT}/stdout" 'git.push-delete'
assertTrue "기존 파일 일부: 두 번째 규칙 안내" fileContains "${OUT}/stdout" 'git.branch-force-delete'

resetWorld
writeInstalled "2.9.2" "53ea55a3"
mkdir -p "$(dirname "${POLICY}")"
printf '%s\n' "${EXPECTED_POLICY}" > "${POLICY}"
rc=0
runPolicy || rc=$?
assertEq "기존 파일 완전: 성공" 0 "${rc}"
assertTrue "기존 파일 완전: 덮어쓰지 않음" bash -c '[[ "$(cat "$0")" == "$1" ]]' "${POLICY}" "${EXPECTED_POLICY}"
assertTrue "기존 파일 완전: 빠진 규칙 경고 없음" bash -c '! grep -qF "브랜치 삭제 규칙 끄기가 없다" "$0"' "${OUT}/stdout"

#--------------------------------------------------------------------------
# 5. 링크는 건드리지 않는다
#--------------------------------------------------------------------------
echo "5. 링크 보호"
resetWorld
writeInstalled "2.9.2" "53ea55a3"
mkdir -p "${ROOT}/linked"
printf '%s\n' 'keep' > "${ROOT}/linked/policy.json"
mkdir -p "$(dirname "${POLICY}")"
ln -s "${ROOT}/linked/policy.json" "${POLICY}"
rc=0
runPolicy || rc=$?
assertEq "링크: 성공 (경고만)" 0 "${rc}"
assertTrue "링크: 링크 유지" test -L "${POLICY}"
assertEq "링크: 대상 내용 유지" "keep" "$(cat "${ROOT}/linked/policy.json")"
assertTrue "링크: 경고" fileContains "${OUT}/stdout" "링크라 두었다"

#--------------------------------------------------------------------------
# 6. 도움말 · 잘못된 인자
#--------------------------------------------------------------------------
echo "6. 도움말 · 인자"
resetWorld
rc=0
runPolicy --help || rc=$?
assertEq "도움말: 성공" 0 "${rc}"
assertTrue "도움말: 안내" fileContains "${OUT}/stdout" "cc-safety-net-policy.sh"

rc=0
runPolicy --bogus || rc=$?
assertEq "잘못된 인자: exit 2" 2 "${rc}"

#--------------------------------------------------------------------------
# 7. make sync 가 부른다
#--------------------------------------------------------------------------
echo "7. make sync 연결"
assertTrue "Makefile sync 가 정책 스크립트를 부름" fileContains "${REPO}/Makefile" "scripts/cc-safety-net-policy.sh"

echo
echo "통과 ${passCount} · 실패 ${failCount}"

if (( failCount > 0 )); then
  exit 1
fi

#!/usr/bin/env bash
# harness-post-checks.sh 시험 — 가짜 machine.sh · doctor.sh · make 로 격리 HOME 에서 분기를 확인한다.
# 실제 장비 점검 · make sync 는 돌리지 않는다. 모두 통과하면 0, 하나라도 어긋나면 1.
# 사용: bash scripts/tests/harness-post-checks.test.sh
set -euo pipefail

SCRIPT="$(cd "$(dirname "$0")/.." && pwd)/harness-post-checks.sh"
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/harness-post-checks-test.XXXXXX")"
HOME_DIR="${ROOT}/home"
OUT="${ROOT}/out"
BIN="${ROOT}/bin"
FAKE_DIR="${ROOT}/fake"
FAKE_LOG="${ROOT}/fake.log"
DOTFILES_DIR="${ROOT}/dotfiles"
PUBLIC_BIN="/usr/bin:/bin:/usr/sbin:/sbin"

DOTFILES_OVERRIDE="${DOTFILES_DIR}"
FAKE_MACHINE_RC="0"
FAKE_DOCTOR_RC="0"
FAKE_MAKE_RC="0"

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

fileNotContains() {
  ! grep -qF -- "${2}" "${1}"
}

logContent() {
  if [[ -f "${1}" ]]; then
    cat "${1}"
  fi
}

logLines() {
  if [[ -f "${1}" ]]; then
    wc -l < "${1}" | tr -d ' '
  else
    echo 0
  fi
}

#--------------------------------------------------------------------------
# 가짜 도구 · 점검 스크립트
#--------------------------------------------------------------------------
mkdir -p "${BIN}"

cat > "${BIN}/make" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
{
  printf 'make'
  for arg in "$@"; do printf ' %s' "${arg}"; done
  printf '\n'
} >> "${FAKE_LOG}"
exit "${FAKE_MAKE_RC:-0}"
EOF
chmod +x "${BIN}/make"

writeDoctorScripts() {
  local doctor_dir="${DOTFILES_DIR}/.claude/skills/dotfiles-doctor/scripts"

  mkdir -p "${doctor_dir}"
  cat > "${doctor_dir}/machine.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf 'machine MACHINE_HOME=%s DOTFILES=%s\n' "${MACHINE_HOME:-}" "${DOTFILES:-}" >> "${FAKE_LOG}"
count=0
[[ -f "${FAKE_DIR}/machine-count" ]] && count=$(cat "${FAKE_DIR}/machine-count")
count=$(( count + 1 ))
printf '%s\n' "${count}" > "${FAKE_DIR}/machine-count"
if [[ -f "${FAKE_DIR}/machine-out-${count}" ]]; then
  cat "${FAKE_DIR}/machine-out-${count}"
elif [[ -f "${FAKE_DIR}/machine-out" ]]; then
  cat "${FAKE_DIR}/machine-out"
fi
exit "${FAKE_MACHINE_RC:-0}"
EOF
  cat > "${doctor_dir}/doctor.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf 'doctor DOTFILES=%s args=%s\n' "${DOTFILES:-}" "$*" >> "${FAKE_LOG}"
[[ -f "${FAKE_DIR}/doctor-out" ]] && cat "${FAKE_DIR}/doctor-out"
exit "${FAKE_DOCTOR_RC:-0}"
EOF
  chmod +x "${doctor_dir}/machine.sh" "${doctor_dir}/doctor.sh"
}

resetWorld() {
  rm -rf "${HOME_DIR}" "${OUT}" "${FAKE_DIR}" "${FAKE_LOG}" "${DOTFILES_DIR}"
  mkdir -p "${HOME_DIR}" "${OUT}" "${FAKE_DIR}"
  DOTFILES_OVERRIDE="${DOTFILES_DIR}"
  FAKE_MACHINE_RC="0"
  FAKE_DOCTOR_RC="0"
  FAKE_MAKE_RC="0"
  writeDoctorScripts
}

runChecks() {
  local rc=0

  env -i \
    HOME="${HOME_DIR}" \
    PATH="${BIN}:${PUBLIC_BIN}" \
    DOTFILES="${DOTFILES_OVERRIDE}" \
    FAKE_DIR="${FAKE_DIR}" \
    FAKE_LOG="${FAKE_LOG}" \
    FAKE_MACHINE_RC="${FAKE_MACHINE_RC}" \
    FAKE_DOCTOR_RC="${FAKE_DOCTOR_RC}" \
    FAKE_MAKE_RC="${FAKE_MAKE_RC}" \
    bash "${SCRIPT}" "$@" >"${OUT}/stdout" 2>"${OUT}/stderr" || rc=$?

  return "${rc}"
}

#--------------------------------------------------------------------------
# 1. FAIL · WARN 필터 (짧은 PATH FAIL 포함) · 점검 실패도 exit 0
#--------------------------------------------------------------------------
echo "1. FAIL · WARN 필터"
resetWorld
FAKE_MACHINE_RC="1"
FAKE_DOCTOR_RC="1"
cat > "${FAKE_DIR}/machine-out" <<'EOF'
[INFO] 판단 재료
[WARN] 장비 경고 하나
[FAIL] 장비 실패 하나
[FAIL] 짧은 PATH 의 zsh -c 에서 node 를 못 찾음
EOF
cat > "${FAKE_DIR}/doctor-out" <<'EOF'
## 1. 첫 절
[INFO] dotfiles 정보
[WARN] dotfiles 경고
[FAIL] dotfiles 실패
EOF
rc=0
runChecks || rc=$?
assertEq "필터: 점검 실패에도 exit 0" 0 "${rc}"
assertTrue "필터: 장비 WARN" fileContains "${OUT}/stdout" "! 장비 점검: [WARN] 장비 경고 하나"
assertTrue "필터: 장비 FAIL" fileContains "${OUT}/stdout" "! 장비 점검: [FAIL] 장비 실패 하나"
assertTrue "필터: 짧은 PATH FAIL" fileContains "${OUT}/stdout" "! 장비 점검: [FAIL] 짧은 PATH 의 zsh -c 에서 node 를 못 찾음"
assertTrue "필터: dotfiles WARN" fileContains "${OUT}/stdout" "! dotfiles 점검: [WARN] dotfiles 경고"
assertTrue "필터: dotfiles FAIL" fileContains "${OUT}/stdout" "! dotfiles 점검: [FAIL] dotfiles 실패"
assertTrue "필터: INFO 줄 숨김" bash -c '! grep -qF "[INFO]" "$0"' "${OUT}/stdout"
assertTrue "필터: machine 에 MACHINE_HOME · DOTFILES" fileContains "${FAKE_LOG}" "machine MACHINE_HOME=${HOME_DIR} DOTFILES=${DOTFILES_DIR}"
assertTrue "필터: doctor 에 DOTFILES" fileContains "${FAKE_LOG}" "doctor DOTFILES=${DOTFILES_DIR}"
assertTrue "필터: make 를 부르지 않음" bash -c '! grep -qF "make" "$0"' "${FAKE_LOG}"

#--------------------------------------------------------------------------
# 2. launchd 미등록 — make sync 한 번 · 다시 점검
#--------------------------------------------------------------------------
echo "2. launchd 미등록"
resetWorld
cat > "${FAKE_DIR}/machine-out-1" <<'EOF'
[WARN] launchd 작업이 등록되지 않음: 예약 작업
EOF
cat > "${FAKE_DIR}/machine-out-2" <<'EOF'
[WARN] 다시 점검 경고
EOF
printf '%s\n' '[INFO] doctor 정보' > "${FAKE_DIR}/doctor-out"
rc=0
runChecks || rc=$?
assertEq "launchd: 성공" 0 "${rc}"
assertEq "launchd: machine 두 번" 2 "$(grep -cF 'machine MACHINE_HOME=' "${FAKE_LOG}")"
assertEq "launchd: doctor 한 번" 1 "$(grep -cF 'doctor DOTFILES=' "${FAKE_LOG}")"
assertTrue "launchd: make sync 한 번" fileContains "${FAKE_LOG}" "make -C ${DOTFILES_DIR} sync"
assertTrue "launchd: 다시 점검한 경고" fileContains "${OUT}/stdout" "! 장비 점검: [WARN] 다시 점검 경고"
assertTrue "launchd: 다시 돌린 안내" fileContains "${OUT}/stdout" "make sync 를 한 번 더 돌린다"
assertTrue "launchd: doctor FAIL·WARN 없음" fileContains "${OUT}/stdout" "dotfiles 점검: FAIL · WARN 없음"

#--------------------------------------------------------------------------
# 3. make sync 실패 — 경고로만 · exit 0
#--------------------------------------------------------------------------
echo "3. make sync 실패"
resetWorld
FAKE_MAKE_RC="1"
cat > "${FAKE_DIR}/machine-out-1" <<'EOF'
[WARN] launchd 작업이 등록되지 않음: 예약 작업
EOF
cat > "${FAKE_DIR}/machine-out-2" <<'EOF'
[WARN] 남은 경고
EOF
rc=0
runChecks || rc=$?
assertEq "make 실패: exit 0" 0 "${rc}"
assertTrue "make 실패: 경고" fileContains "${OUT}/stdout" "make -C ${DOTFILES_DIR} sync 실패"
assertTrue "make 실패: 다시 점검" fileContains "${OUT}/stdout" "! 장비 점검: [WARN] 남은 경고"

#--------------------------------------------------------------------------
# 4. 점검 스크립트 없음 — 경고 · exit 0
#--------------------------------------------------------------------------
echo "4. 점검 스크립트 없음"
resetWorld
rm -rf "${DOTFILES_DIR}/.claude"
rc=0
runChecks || rc=$?
assertEq "스크립트 없음: exit 0" 0 "${rc}"
assertTrue "스크립트 없음: 경고" fileContains "${OUT}/stdout" "점검 스크립트가 없어 점검을 건너뜀"
assertTrue "스크립트 없음: 아무것도 부르지 않음" bash -c '[[ ! -f "$0" ]]' "${FAKE_LOG}"

#--------------------------------------------------------------------------
# 5. FAIL · WARN 없음
#--------------------------------------------------------------------------
echo "5. FAIL · WARN 없음"
resetWorld
printf '%s\n' '[INFO] 장비 정보' > "${FAKE_DIR}/machine-out"
printf '%s\n' '[INFO] dotfiles 정보' > "${FAKE_DIR}/doctor-out"
rc=0
runChecks || rc=$?
assertEq "없음: exit 0" 0 "${rc}"
assertTrue "없음: 장비" fileContains "${OUT}/stdout" "장비 점검: FAIL · WARN 없음"
assertTrue "없음: dotfiles" fileContains "${OUT}/stdout" "dotfiles 점검: FAIL · WARN 없음"
assertTrue "없음: 경고 줄 없음" bash -c '! grep -qF "  ! " "$0"' "${OUT}/stdout"

#--------------------------------------------------------------------------
# 6. --dry-run · 기본 DOTFILES 경로
#--------------------------------------------------------------------------
echo "6. --dry-run"
resetWorld
rc=0
runChecks --dry-run || rc=$?
assertEq "dry-run: exit 0" 0 "${rc}"
assertTrue "dry-run: 장비 점검 계획" fileContains "${OUT}/stdout" "[dry] 장비 점검: MACHINE_HOME=${HOME_DIR} DOTFILES=${DOTFILES_DIR}"
assertTrue "dry-run: dotfiles 점검 계획" fileContains "${OUT}/stdout" "[dry] dotfiles 점검: DOTFILES=${DOTFILES_DIR}"
assertTrue "dry-run: 실행 안 함" bash -c '[[ ! -f "$0" ]]' "${FAKE_LOG}"

DOTFILES_OVERRIDE=""
rc=0
runChecks --dry-run || rc=$?
assertEq "dry-run 기본 경로: exit 0" 0 "${rc}"
assertTrue "dry-run 기본 경로: 스크립트 위치 기준 DOTFILES" fileContains "${OUT}/stdout" "${REPO}/.claude/skills/dotfiles-doctor/scripts/machine.sh"

#--------------------------------------------------------------------------
# 7. 도움말 · 잘못된 인자
#--------------------------------------------------------------------------
echo "7. 도움말 · 인자"
resetWorld
rc=0
runChecks --help || rc=$?
assertEq "도움말: exit 0" 0 "${rc}"
assertTrue "도움말: 안내" fileContains "${OUT}/stdout" "harness-post-checks.sh"

rc=0
runChecks --bogus || rc=$?
assertEq "잘못된 인자: exit 2" 2 "${rc}"

echo
echo "통과 ${passCount} · 실패 ${failCount}"

if (( failCount > 0 )); then
  exit 1
fi

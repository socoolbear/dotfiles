#!/usr/bin/env bash
# machine-check-scheduled.sh 시험 — 가짜 machine.sh · doctor.sh · harness-rebuild analyze · claude 로 격리 HOME 에서 분기를 확인한다.
# 실제 장비 점검 · Gmail · harness-rebuild 는 부르지 않는다. doctor.sh --device-only 검증도 포함한다.
# 모두 통과하면 0, 하나라도 어긋나면 1. 사용: bash scripts/tests/machine-check-scheduled.test.sh
set -euo pipefail

SCRIPT="$(cd "$(dirname "$0")/.." && pwd)/machine-check-scheduled.sh"
SEND_MAIL_SRC="$(cd "$(dirname "$0")/.." && pwd)/send-mail.sh"
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
DOCTOR_SRC="${REPO}/.claude/skills/dotfiles-doctor/scripts/doctor.sh"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/machine-check-scheduled-test.XXXXXX")"
HOME_DIR="${ROOT}/home"
OUT="${ROOT}/out"
BIN="${ROOT}/bin"
FAKE_DIR="${ROOT}/fake"
FAKE_LOG="${ROOT}/fake.log"
DOTFILES_DIR="${ROOT}/dotfiles"
DOCTOR_DOTFILES="${ROOT}/doctor-dotfiles"
DOCTOR_HOME="${ROOT}/doctor-home"
DOCTOR_BIN="${ROOT}/doctor-bin"
PUBLIC_BIN="/usr/bin:/bin:/usr/sbin:/sbin"
JQ_BIN="$(command -v jq 2>/dev/null || true)"
JQ_DIR="${JQ_BIN:+$(dirname "${JQ_BIN}")}"
TEST_PATH="${BIN}:${JQ_DIR:+${JQ_DIR}:}${PUBLIC_BIN}"
DOCTOR_PATH="${DOCTOR_BIN}:${JQ_DIR:+${JQ_DIR}:}${PUBLIC_BIN}"

STATE_DIR="${HOME_DIR}/.local/state/dotfiles-machine-check"
REPORT_JSON="${STATE_DIR}/report.json"
REPORT_MD="${STATE_DIR}/report.md"
LAST_RUN="${STATE_DIR}/last-run"
MAIL_FAILED="${STATE_DIR}/mail-failed"
ANALYZE_STATE_DIR="${STATE_DIR}/harness-rebuild"
LOG="${HOME_DIR}/Library/Logs/dotfiles-machine-check.log"
HARNESS_PLUGIN_DIR="${HOME_DIR}/.claude/plugins/cache/socoolbear-cc-marketplace/harness-rebuild/0.3.0"
ANALYZE_SCRIPT="${HARNESS_PLUGIN_DIR}/skills/harness-rebuild/scripts/harness-rebuild.sh"

FAKE_CLAUDE_RC=0
FAKE_MACHINE_RC=0
FAKE_DOCTOR_RC=0
FAKE_ANALYZE_RC=0
DOTFILES_MACHINE_CHECK_FIX=1
EXTRA_ENV=()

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

fileMode() {
  # GNU stat 의 -f 는 파일 시스템 정보를 출력한 뒤 실패해 값에 섞이므로 -c 를 먼저 부른다
  stat -c '%a' "${1}" 2>/dev/null || stat -f '%Lp' "${1}"
}

jsonCheck() {
  local file="${1}"
  local filter="${2}"

  jq -e "${filter}" "${file}" >/dev/null 2>&1
}

countInLog() {
  grep -cF -- "${1}" "${FAKE_LOG}" 2>/dev/null || true
}

promptContains() {
  fileContains "${FAKE_DIR}/claude-prompt.log" "${1}"
}

#--------------------------------------------------------------------------
# 가짜 도구 · 가짜 저장소
#--------------------------------------------------------------------------
mkdir -p "${BIN}" "${DOCTOR_BIN}"

cat > "${BIN}/git" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf 'git %s\n' "$*" >> "${FAKE_LOG}"
if [[ "$*" == *"--get user.email"* ]]; then
  printf '%s\n' "test@example.invalid"
fi
exit 0
EOF
chmod +x "${BIN}/git"

# send-mail.sh 의 stream-json 결과 (보내기 도구 tool_use · 성공 tool_result) 를 흉내 낸다
cat > "${BIN}/claude" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
{
  printf 'claude'
  for arg in "$@"; do printf ' %s' "${arg}"; done
  printf '\n'
} >> "${FAKE_LOG}"
cat >> "${FAKE_DIR}/claude-prompt.log"
if [[ "${FAKE_CLAUDE_RC:-0}" != "0" ]]; then
  printf '%s\n' '{"type":"result","subtype":"error"}'
  exit "${FAKE_CLAUDE_RC}"
fi
cat <<'JSON'
{"type":"assistant","message":{"content":[{"type":"tool_use","id":"toolu_test","name":"mcp__claude_ai_Gmail__send_message","input":{}}]}}
{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"toolu_test","is_error":false,"content":"{\"id\":\"msg-test-1\"}"}]}}
{"type":"result","subtype":"success"}
JSON
EOF
chmod +x "${BIN}/claude"

cat > "${DOCTOR_BIN}/claude" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' '0.0.0-test'
EOF
chmod +x "${DOCTOR_BIN}/claude"

writeDotfiles() {
  rm -rf "${DOTFILES_DIR}"
  mkdir -p "${DOTFILES_DIR}/scripts" "${DOTFILES_DIR}/.claude/skills/dotfiles-doctor/scripts"
  cp "${SCRIPT}" "${DOTFILES_DIR}/scripts/machine-check-scheduled.sh"
  cp "${SEND_MAIL_SRC}" "${DOTFILES_DIR}/scripts/send-mail.sh"

  cat > "${DOTFILES_DIR}/scripts/launchd-agents.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf 'launchd-agents %s\n' "$*" >> "${FAKE_LOG}"
exit 0
EOF
  cat > "${DOTFILES_DIR}/scripts/dotfiles-auto-update.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf 'auto-update %s\n' "$*" >> "${FAKE_LOG}"
exit 0
EOF
  cat > "${DOTFILES_DIR}/.claude/skills/dotfiles-doctor/scripts/machine.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf 'machine args=%s DOTFILES=%s\n' "$*" "${DOTFILES:-}" >> "${FAKE_LOG}"
count=0
[[ -f "${FAKE_DIR}/machine-count" ]] && count=$(cat "${FAKE_DIR}/machine-count")
count=$(( count + 1 ))
printf '%s\n' "${count}" > "${FAKE_DIR}/machine-count"
if [[ -f "${FAKE_DIR}/machine-out-${count}" ]]; then
  cat "${FAKE_DIR}/machine-out-${count}"
elif [[ -f "${FAKE_DIR}/machine-out" ]]; then
  cat "${FAKE_DIR}/machine-out"
fi
if [[ -f "${FAKE_DIR}/machine-rc-${count}" ]]; then
  exit "$(cat "${FAKE_DIR}/machine-rc-${count}")"
fi
exit "${FAKE_MACHINE_RC:-0}"
EOF
  cat > "${DOTFILES_DIR}/.claude/skills/dotfiles-doctor/scripts/doctor.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf 'doctor args=%s DOTFILES=%s\n' "$*" "${DOTFILES:-}" >> "${FAKE_LOG}"
[[ -f "${FAKE_DIR}/doctor-out" ]] && cat "${FAKE_DIR}/doctor-out"
exit "${FAKE_DOCTOR_RC:-0}"
EOF
  chmod +x "${DOTFILES_DIR}/scripts/launchd-agents.sh" "${DOTFILES_DIR}/scripts/dotfiles-auto-update.sh" \
    "${DOTFILES_DIR}/.claude/skills/dotfiles-doctor/scripts/machine.sh" \
    "${DOTFILES_DIR}/.claude/skills/dotfiles-doctor/scripts/doctor.sh"
}

# 가짜 harness-rebuild analyze — installed_plugins.json 과 설치본 스크립트를 만든다 (시험 안에서만 부른다)
writeAnalyzePlugin() {
  local plan_json=${1:-'{"skillUsage":{"status":"ok","unusedPlugins":[{"id":"unused-plugin"}],"unusedSkills":[{"name":"unused-skill","source":"x"}],"invocationTotal":7}}'}

  mkdir -p "$(dirname "${ANALYZE_SCRIPT}")" "$(dirname "${HOME_DIR}/.claude/plugins/installed_plugins.json")"
  cat > "${ANALYZE_SCRIPT}" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'analyze args=%s state=%s HOME=%s\n' "\$*" "\${HARNESS_REBUILD_STATE_DIR:-}" "\${HOME:-}" >> "\${FAKE_LOG}"
if [[ "\${FAKE_ANALYZE_RC:-0}" != "0" ]]; then
  exit "\${FAKE_ANALYZE_RC}"
fi
for out in "\${HOME}/.local/state/dotfiles-machine-check"/analyze.out.*; do
  [[ -f "\${out}" ]] || continue
  printf 'analyze out mode=%s\n' "\$(stat -c '%a' "\${out}" 2>/dev/null || stat -f '%Lp' "\${out}")" >> "\${FAKE_LOG}"
done
mkdir -p "\${HARNESS_REBUILD_STATE_DIR:?}"
printf '%s\n' '${plan_json}' > "\${HARNESS_REBUILD_STATE_DIR}/plan.json"
cat "\${HARNESS_REBUILD_STATE_DIR}/plan.json"
EOF
  chmod +x "${ANALYZE_SCRIPT}"
  cat > "${HOME_DIR}/.claude/plugins/installed_plugins.json" <<EOF
{"version": 2, "plugins": {"harness-rebuild@socoolbear-cc-marketplace": [{"scope": "user", "version": "0.3.0", "installPath": "${HARNESS_PLUGIN_DIR}"}]}}
EOF
}

resetWorld() {
  rm -rf "${HOME_DIR}" "${OUT}" "${FAKE_DIR}" "${FAKE_LOG}"
  mkdir -p "${HOME_DIR}" "${OUT}" "${FAKE_DIR}"
  # machine-check 가 PATH 앞에 Homebrew 경로를 더하므로 real git 이 먼저 잡힐 수 있다 — 가짜 HOME 의 git 설정에 주소를 둔다
  printf '[user]\n\temail = test@example.invalid\n' > "${HOME_DIR}/.gitconfig"
  writeDotfiles
  cat > "${FAKE_DIR}/machine-out" <<'EOF'
## 1. 장비 절
[INFO] 장비 정보
EOF
  cat > "${FAKE_DIR}/doctor-out" <<'EOF'
## 1. 닥터 절
[INFO] dotfiles 정보
EOF
  FAKE_CLAUDE_RC=0
  FAKE_MACHINE_RC=0
  FAKE_DOCTOR_RC=0
  FAKE_ANALYZE_RC=0
  DOTFILES_MACHINE_CHECK_FIX=1
  EXTRA_ENV=()
}

runCheck() {
  local rc=0
  local -a envArgs=(
    HOME="${HOME_DIR}"
    PATH="${TEST_PATH}"
    FAKE_DIR="${FAKE_DIR}"
    FAKE_LOG="${FAKE_LOG}"
    MACHINE_CHECK_CLAUDE="${BIN}/claude"
    FAKE_CLAUDE_RC="${FAKE_CLAUDE_RC}"
    FAKE_MACHINE_RC="${FAKE_MACHINE_RC}"
    FAKE_DOCTOR_RC="${FAKE_DOCTOR_RC}"
    FAKE_ANALYZE_RC="${FAKE_ANALYZE_RC}"
    DOTFILES_MACHINE_CHECK_FIX="${DOTFILES_MACHINE_CHECK_FIX}"
  )

  env -i "${envArgs[@]}" ${EXTRA_ENV[@]+"${EXTRA_ENV[@]}"} \
    bash "${DOTFILES_DIR}/scripts/machine-check-scheduled.sh" "$@" >"${OUT}/stdout" 2>"${OUT}/stderr" || rc=$?
  return "${rc}"
}

#--------------------------------------------------------------------------
# doctor.sh --device-only 시험용 가짜 저장소 · 집
#--------------------------------------------------------------------------
writeDoctorFixture() {
  rm -rf "${DOCTOR_DOTFILES}" "${DOCTOR_HOME}"
  mkdir -p "${DOCTOR_DOTFILES}/zsh" "${DOCTOR_DOTFILES}/claude/scripts" \
    "${DOCTOR_DOTFILES}/docs" "${DOCTOR_DOTFILES}/.claude/skills/broken" \
    "${DOCTOR_DOTFILES}/.claude/skills/dotfiles-doctor/scripts" \
    "${DOCTOR_HOME}/.claude" "${ROOT}/git-home"

  cat > "${DOCTOR_DOTFILES}/Makefile" <<'EOF'
LINKS_SINGLE := zsh/zshrc:.zshrc claude/settings.json:.claude/settings.json
LINKS_DIR := claude/scripts:.claude/scripts
ALFRED_WORKFLOWS_DIR := $(HOME)/.alfred-workflows
EOF
  printf '%s\n' 'echo zsh' > "${DOCTOR_DOTFILES}/zsh/zshrc"
  cat > "${DOCTOR_DOTFILES}/claude/settings.json" <<'EOF'
{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"bash ~/.claude/scripts/statusline-command.sh"}]}]}}
EOF
  printf '%s\n' '#!/usr/bin/env bash' 'echo ok' > "${DOCTOR_DOTFILES}/claude/scripts/statusline-command.sh"
  # --device-only 에서 실행하면 안 되는 절이 잡아낼 깨진 것들
  printf '%s\n' 'if then' > "${DOCTOR_DOTFILES}/bad.sh"
  printf '%s\n' '`missing/nope.md`' > "${DOCTOR_DOTFILES}/docs/bad.md"
  printf '%s\n' '# frontmatter 없음' > "${DOCTOR_DOTFILES}/.claude/skills/broken/SKILL.md"
  cp "${DOCTOR_SRC}" "${DOCTOR_DOTFILES}/.claude/skills/dotfiles-doctor/scripts/doctor.sh"

  env HOME="${ROOT}/git-home" GIT_CONFIG_NOSYSTEM=1 git -C "${DOCTOR_DOTFILES}" init -q
  env HOME="${ROOT}/git-home" GIT_CONFIG_NOSYSTEM=1 git -C "${DOCTOR_DOTFILES}" add -A

  ln -s "${DOCTOR_DOTFILES}/zsh/zshrc" "${DOCTOR_HOME}/.zshrc"
  ln -s "${DOCTOR_DOTFILES}/claude/settings.json" "${DOCTOR_HOME}/.claude/settings.json"
  ln -s "${DOCTOR_DOTFILES}/claude/scripts" "${DOCTOR_HOME}/.claude/scripts"
}

runDoctor() {
  local rc=0

  env -i HOME="${DOCTOR_HOME}" PATH="${DOCTOR_PATH}" DOTFILES="${DOCTOR_DOTFILES}" \
    bash "${DOCTOR_DOTFILES}/.claude/skills/dotfiles-doctor/scripts/doctor.sh" "$@" \
    >"${OUT}/doctor-stdout" 2>"${OUT}/doctor-stderr" || rc=$?
  return "${rc}"
}

#--------------------------------------------------------------------------
# 1. 깨끗한 실행 — 보고서 · 권한 · 로그 · analyze 진단 · 메일 미발송
#--------------------------------------------------------------------------
echo "1. 깨끗한 실행과 보고서"
resetWorld
writeAnalyzePlugin
rc=0
runCheck || rc=$?
assertEq "깨끗함: exit 0" 0 "${rc}"
assertEq "깨끗함: machine.sh 한 번" 1 "$(countInLog 'machine args=')"
assertEq "깨끗함: doctor.sh --device-only 한 번" 1 "$(countInLog 'doctor args=--device-only ')"
assertEq "깨끗함: analyze 인자" 1 "$(countInLog 'analyze args=analyze --usage --json state=')"
assertTrue "깨끗함: analyze 상태 폴더 분리" fileContains "${FAKE_LOG}" "state=${ANALYZE_STATE_DIR} "
assertTrue "깨끗함: report.json 있음" test -f "${REPORT_JSON}"
assertTrue "깨끗함: report.md 있음" test -f "${REPORT_MD}"
assertTrue "깨끗함: last-run 있음" test -f "${LAST_RUN}"
assertTrue "깨끗함: report.json 내용 있음" test -s "${REPORT_JSON}"
assertTrue "깨끗함: last-run 내용 있음" test -s "${LAST_RUN}"
assertEq "깨끗함: 상태 디렉토리 700" "700" "$(fileMode "${STATE_DIR}")"
assertEq "깨끗함: analyze 상태 디렉토리 700" "700" "$(fileMode "${ANALYZE_STATE_DIR}")"
assertEq "깨끗함: report.json 600" "600" "$(fileMode "${REPORT_JSON}")"
assertEq "깨끗함: report.md 600" "600" "$(fileMode "${REPORT_MD}")"
assertEq "깨끗함: last-run 600" "600" "$(fileMode "${LAST_RUN}")"
assertTrue "깨끗함: analyze 임시 출력 600" fileContains "${FAKE_LOG}" "analyze out mode=600"
assertTrue "스키마: schemaVersion 1" jsonCheck "${REPORT_JSON}" '.schemaVersion == 1'
assertTrue "스키마: generatedAt 있음" jsonCheck "${REPORT_JSON}" '(.generatedAt | type == "string") and (.generatedAt | length > 0)'
assertTrue "스키마: host 있음" jsonCheck "${REPORT_JSON}" '(.host | type == "string") and (.host | length > 0)'
assertTrue "스키마: quick false" jsonCheck "${REPORT_JSON}" '.quick == false'
assertTrue "스키마: machine exit/fail/warn" jsonCheck "${REPORT_JSON}" '.sources.machine == {"exit": 0, "fail": 0, "warn": 0}'
assertTrue "스키마: doctor exit/fail/warn" jsonCheck "${REPORT_JSON}" '.sources.doctor == {"exit": 0, "fail": 0, "warn": 0}'
assertTrue "스키마: analyze ok" jsonCheck "${REPORT_JSON}" '.sources.analyze.status == "ok"'
assertEq "스키마: analyze planPath" "${ANALYZE_STATE_DIR}/plan.json" "$(jq -r '.sources.analyze.planPath' "${REPORT_JSON}")"
assertTrue "스키마: summary 0" jsonCheck "${REPORT_JSON}" '.summary == {"fail": 0, "warn": 0}'
assertTrue "보고서 md: machine 절 접두사" fileContains "${REPORT_MD}" "## [machine] 1. 장비 절"
assertTrue "보고서 md: doctor 절 접두사" fileContains "${REPORT_MD}" "## [doctor] 1. 닥터 절"
assertTrue "보고서 md: analyze 진단 절" fileContains "${REPORT_MD}" "## [analyze] harness-rebuild analyze 진단"
assertTrue "보고서 md: analyze 상태 ok" fileContains "${REPORT_MD}" "- 상태: ok"
assertTrue "보고서 md: analyze plan 경로" fileContains "${REPORT_MD}" "${ANALYZE_STATE_DIR}/plan.json"
assertTrue "보고서 md: skillUsage 참고" fileContains "${REPORT_MD}" "안 씀 후보 플러그인 1개"
assertTrue "로그: 시작" fileContains "${LOG}" "===== 시작 ====="
assertTrue "로그: 결과" fileContains "${LOG}" "결과: FAIL 0건 · WARN 0건"
assertTrue "로그: 완료" fileContains "${LOG}" "===== 완료 ====="
assertTrue "로그: analyze 성공" fileContains "${LOG}" "analyze: 성공"
assertEq "결과 없음: 메일 보내지 않음 (claude 호출 없음)" 0 "$(countInLog 'claude ')"
assertTrue "결과 없음: 프롬프트 없음" test ! -s "${FAKE_DIR}/claude-prompt.log"

#--------------------------------------------------------------------------
# 2. FAIL · WARN 집계 · 절 접두사 · 메일 발송 · analyze 휴리스틱은 트리거 아님
#--------------------------------------------------------------------------
echo "2. FAIL · WARN · 메일 발송"
resetWorld
writeAnalyzePlugin
cat > "${FAKE_DIR}/machine-out" <<'EOF'
## 1. 같은 이름
[INFO] 장비 정보
[WARN] 장비 경고 하나
EOF
cat > "${FAKE_DIR}/doctor-out" <<'EOF'
## 1. 같은 이름
[FAIL] 닥터 실패 하나
EOF
FAKE_MACHINE_RC=1
FAKE_DOCTOR_RC=1
rc=0
runCheck || rc=$?
assertEq "신고 있음: exit 0" 0 "${rc}"
assertTrue "신고 있음: machine exit/fail/warn" jsonCheck "${REPORT_JSON}" '.sources.machine == {"exit": 1, "fail": 0, "warn": 1}'
assertTrue "신고 있음: doctor exit/fail/warn" jsonCheck "${REPORT_JSON}" '.sources.doctor == {"exit": 1, "fail": 1, "warn": 0}'
assertTrue "신고 있음: summary fail/warn" jsonCheck "${REPORT_JSON}" '.summary == {"fail": 1, "warn": 1}'
assertTrue "신고 있음: analyze ok (휴리스틱은 집계 밖)" jsonCheck "${REPORT_JSON}" '.sources.analyze.status == "ok"'
assertTrue "보고서 md: machine 접두사 절" fileContains "${REPORT_MD}" "## [machine] 1. 같은 이름"
assertTrue "보고서 md: doctor 접두사 절" fileContains "${REPORT_MD}" "## [doctor] 1. 같은 이름"
assertEq "신고 있음: claude 한 번" 1 "$(countInLog 'claude ')"
assertTrue "메일: 제목 · 건수" promptContains "직접 확인 2건"
assertTrue "메일: 영역에 두 접두사 절" promptContains "[machine] 1. 같은 이름, [doctor] 1. 같은 이름"
assertTrue "메일: FAIL · WARN 건수" promptContains "FAIL 1건 · WARN 1건"
assertTrue "메일: analyze 휴리스틱은 본문에 없음" fileNotContains "${FAKE_DIR}/claude-prompt.log" "unused-plugin"
assertTrue "로그: 메일 보냄" fileContains "${LOG}" "메일: 보냄 (고친 것 0건)"

#--------------------------------------------------------------------------
# 3. analyze 설치본 없음 (missing) fallback
#--------------------------------------------------------------------------
echo "3. analyze 없음"
resetWorld
rc=0
runCheck || rc=$?
assertEq "analyze 없음: exit 0" 0 "${rc}"
assertTrue "analyze 없음: status missing" jsonCheck "${REPORT_JSON}" '.sources.analyze == {"status": "missing", "planPath": ""}'
assertTrue "analyze 없음: summary 0" jsonCheck "${REPORT_JSON}" '.summary == {"fail": 0, "warn": 0}'
assertTrue "analyze 없음: 보고서 md 상태" fileContains "${REPORT_MD}" "- 상태: missing"
assertTrue "analyze 없음: 로그" fileContains "${LOG}" "analyze: 설치된 harness-rebuild@socoolbear-cc-marketplace 없음 (missing)"
assertEq "analyze 없음: 메일 보내지 않음" 0 "$(countInLog 'claude ')"

resetWorld
mkdir -p "${HOME_DIR}/.claude/plugins"
cat > "${HOME_DIR}/.claude/plugins/installed_plugins.json" <<EOF
{"version": 2, "plugins": {"harness-rebuild@socoolbear-cc-marketplace": [{"scope": "user", "version": "0.3.0", "installPath": "${HARNESS_PLUGIN_DIR}"}]}}
EOF
rc=0
runCheck || rc=$?
assertEq "analyze 스크립트 없음: exit 0" 0 "${rc}"
assertTrue "analyze 스크립트 없음: status missing" jsonCheck "${REPORT_JSON}" '.sources.analyze.status == "missing"'
assertEq "analyze 스크립트 없음: analyze 호출 안 함" 0 "$(countInLog 'analyze args=')"

#--------------------------------------------------------------------------
# 4. analyze 실행 실패 (error) — 계속 진행 · 메일 트리거 아님
#--------------------------------------------------------------------------
echo "4. analyze 오류"
resetWorld
writeAnalyzePlugin
FAKE_ANALYZE_RC=2
rc=0
runCheck || rc=$?
assertEq "analyze 오류: exit 0" 0 "${rc}"
assertTrue "analyze 오류: status error" jsonCheck "${REPORT_JSON}" '.sources.analyze == {"status": "error", "planPath": ""}'
assertTrue "analyze 오류: summary 0" jsonCheck "${REPORT_JSON}" '.summary == {"fail": 0, "warn": 0}'
assertTrue "analyze 오류: 보고서 md 상태" fileContains "${REPORT_MD}" "- 상태: error"
assertTrue "analyze 오류: 로그" fileContains "${LOG}" "analyze: 실행 실패 (exit 2)"
assertEq "analyze 오류: 메일 보내지 않음" 0 "$(countInLog 'claude ')"
assertTrue "analyze 오류: machine·doctor 는 계속 돎" test "$(countInLog 'doctor args=--device-only ')" = 1
assertEq "analyze 오류: 임시 출력 남지 않음" 0 "$(find "${STATE_DIR}" -maxdepth 1 -name 'analyze.out.*' 2>/dev/null | wc -l | tr -d ' ')"

#--------------------------------------------------------------------------
# 5. 자동 수리 → machine.sh 만 다시 실행 · doctor · analyze 는 한 번
#--------------------------------------------------------------------------
echo "5. 자동 수리 뒤 재실행"
resetWorld
writeAnalyzePlugin
cat > "${FAKE_DIR}/machine-out-1" <<'EOF'
## 4. 예약 작업
[FAIL] launchd 작업이 등록되지 않음: 예약 작업
EOF
printf '%s\n' '1' > "${FAKE_DIR}/machine-rc-1"
cat > "${FAKE_DIR}/machine-out-2" <<'EOF'
## 4. 예약 작업
[INFO] 모두 정상
EOF
printf '%s\n' '0' > "${FAKE_DIR}/machine-rc-2"
rc=0
runCheck || rc=$?
assertEq "수리: exit 0" 0 "${rc}"
assertEq "수리: machine.sh 두 번" 2 "$(countInLog 'machine args=')"
assertEq "수리: doctor.sh 한 번" 1 "$(countInLog 'doctor args=--device-only ')"
assertEq "수리: analyze 한 번" 1 "$(countInLog 'analyze args=analyze --usage --json ')"
assertEq "수리: launchd-agents.sh sync 한 번" 1 "$(countInLog 'launchd-agents sync')"
assertTrue "수리: report machine 은 마지막 결과" jsonCheck "${REPORT_JSON}" '.sources.machine == {"exit": 0, "fail": 0, "warn": 0}'
assertTrue "수리: report summary 0" jsonCheck "${REPORT_JSON}" '.summary == {"fail": 0, "warn": 0}'
assertTrue "수리: 로그에 machine 만 재실행" fileContains "${LOG}" "고친 뒤 machine.sh 만 다시 돌림"
assertEq "수리: 고친 것 메일 한 번" 1 "$(countInLog 'claude ')"
assertTrue "수리: 메일 고친 것 1건" promptContains "고친 것 (1건)"
assertTrue "수리: 메일 고친 문구" promptContains "등록되지 않은 dotfiles 예약 작업을 다시 걸었습니다"

#--------------------------------------------------------------------------
# 6. 메일 실패 → mail-failed 파일 (600) 남기고 계속
#--------------------------------------------------------------------------
echo "6. 메일 실패"
resetWorld
printf '%s\n' '[WARN] 경고 하나' > "${FAKE_DIR}/machine-out"
FAKE_CLAUDE_RC=1
rc=0
runCheck || rc=$?
assertEq "메일 실패: exit 0" 0 "${rc}"
assertTrue "메일 실패: mail-failed 있음" test -f "${MAIL_FAILED}"
assertEq "메일 실패: mail-failed 600" "600" "$(fileMode "${MAIL_FAILED}")"
assertTrue "메일 실패: 사유 기록" fileContains "${MAIL_FAILED}" "보내기 도구의 성공 결과 없음"
assertTrue "메일 실패: 로그" fileContains "${LOG}" "메일: 실패 ("
assertTrue "메일 실패: 보고서는 남음" test -f "${REPORT_JSON}"

#--------------------------------------------------------------------------
# 7. --test-mail — 점검을 돌리지 않고 메일만 · 실패 표시 파일 유지
#--------------------------------------------------------------------------
echo "7. --test-mail"
resetWorld
writeAnalyzePlugin
mkdir -p "${STATE_DIR}"
printf '%s\n' 'keep' > "${MAIL_FAILED}"
rc=0
runCheck --test-mail || rc=$?
assertEq "시험 메일: exit 0" 0 "${rc}"
assertEq "시험 메일: claude 한 번" 1 "$(countInLog 'claude ')"
assertTrue "시험 메일: 제목에 (시험)" promptContains "dotfiles 장비 점검 (시험)"
assertTrue "시험 메일: 안내 출력" fileContains "${OUT}/stdout" "시험 메일을 보냈습니다"
assertTrue "시험 메일: 로그" fileContains "${LOG}" "메일 시험: 보냄"
assertEq "시험 메일: machine 을 부르지 않음" 0 "$(countInLog 'machine args=')"
assertEq "시험 메일: doctor 를 부르지 않음" 0 "$(countInLog 'doctor args=')"
assertEq "시험 메일: analyze 를 부르지 않음" 0 "$(countInLog 'analyze args=')"
assertEq "시험 메일: mail-failed 유지" "keep" "$(cat "${MAIL_FAILED}")"

#--------------------------------------------------------------------------
# 8. 로그 1MB 회전
#--------------------------------------------------------------------------
echo "8. 로그 회전"
resetWorld
mkdir -p "$(dirname "${LOG}")"
awk 'BEGIN { for (i = 0; i < 1200000; i++) printf "x" }' > "${LOG}"
rc=0
runCheck || rc=$?
assertEq "로그 회전: exit 0" 0 "${rc}"
assertTrue "로그 회전: .1 남음" test -f "${LOG}.1"
assertTrue "로그 회전: 새 로그 생김" test -f "${LOG}"
assertTrue "로그 회전: 새 로그는 작음" test "$(wc -c < "${LOG}" | tr -d ' ')" -lt 100000
assertTrue "로그 회전: 옛 로그 보존" test "$(wc -c < "${LOG}.1" | tr -d ' ')" -gt 1000000

#--------------------------------------------------------------------------
# 9. doctor.sh --device-only
#--------------------------------------------------------------------------
echo "9. doctor.sh --device-only"
writeDoctorFixture
rc=0
runDoctor --device-only || rc=$?
assertEq "device-only 깨끗함: exit 0" 0 "${rc}"
assertTrue "device-only: FAIL 0건" fileContains "${OUT}/doctor-stdout" "FAIL 0건"
assertTrue "device-only: §1 실행" fileContains "${OUT}/doctor-stdout" "## 1. Makefile 링크 매핑"
assertTrue "device-only: §2 실행" fileContains "${OUT}/doctor-stdout" "## 2. 끊긴 심볼릭 링크"
assertTrue "device-only: §4 실행" fileContains "${OUT}/doctor-stdout" "## 4. Claude 훅 스크립트"
assertTrue "device-only: §6 실행 (Claude Code 버전)" fileContains "${OUT}/doctor-stdout" "현재 Claude Code: 0.0.0-test"
assertTrue "device-only: §3 건너뜀" fileContains "${OUT}/doctor-stdout" "저장소 문법 — --device-only 에서 건너뜀"
assertTrue "device-only: §5 건너뜀" fileContains "${OUT}/doctor-stdout" "문서 속 경로 — --device-only 에서 건너뜀"
assertTrue "device-only: §5-1 건너뜀" fileContains "${OUT}/doctor-stdout" "정의 파일 frontmatter — --device-only 에서 건너뜀"
assertTrue "device-only: §7 건너뜀" fileContains "${OUT}/doctor-stdout" "저장소 구성 — --device-only 에서 건너뜀"
assertTrue "device-only: §8 건너뜀" fileContains "${OUT}/doctor-stdout" "민감 정보 (gitleaks · 금지어 · 개인정보 형식) — --device-only 에서 건너뜀"
assertTrue "device-only: 깨진 bash 문법을 보지 않음" fileNotContains "${OUT}/doctor-stdout" "bash 문법 오류"
assertTrue "device-only: 깨진 frontmatter 를 보지 않음" fileNotContains "${OUT}/doctor-stdout" "frontmatter 없음"
assertTrue "device-only: make -n sync 를 보지 않음" fileNotContains "${OUT}/doctor-stdout" "make -n sync 실패"
assertTrue "device-only: gitleaks 경고를 보지 않음" bash -c '! grep -qE "^\[(FAIL|WARN)\] gitleaks" "$0"' "${OUT}/doctor-stdout"
assertTrue "device-only: WARN 없음" bash -c '! grep -q "^\[WARN\]" "$0"' "${OUT}/doctor-stdout"

writeDoctorFixture
rm -f "${DOCTOR_HOME}/.zshrc"
rc=0
runDoctor --device-only || rc=$?
assertEq "device-only 링크 없음: exit 0 (WARN)" 0 "${rc}"
assertTrue "device-only 링크 없음: WARN" fileContains "${OUT}/doctor-stdout" "[WARN] 링크 아님: ~/.zshrc"

writeDoctorFixture
mkdir -p "${DOCTOR_HOME}/.claude/skills"
ln -s "${DOCTOR_DOTFILES}/missing-target" "${DOCTOR_HOME}/.claude/skills/broken"
rc=0
runDoctor --device-only || rc=$?
assertEq "device-only 끊긴 링크: exit 1" 1 "${rc}"
assertTrue "device-only 끊긴 링크: FAIL" fileContains "${OUT}/doctor-stdout" "[FAIL] 끊긴 링크: ~/.claude/skills/broken"

writeDoctorFixture
cat > "${DOCTOR_DOTFILES}/claude/settings.json" <<'EOF'
{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"bash ~/.claude/scripts/missing-hook.sh"}]}]}}
EOF
rc=0
runDoctor --device-only || rc=$?
assertEq "device-only 훅 스크립트 없음: exit 1" 1 "${rc}"
assertTrue "device-only 훅 스크립트 없음: FAIL" fileContains "${OUT}/doctor-stdout" "settings.json 이 없는 스크립트를 부름: ~/.claude/scripts/missing-hook.sh"

writeDoctorFixture
touch "${DOCTOR_HOME}/.claude/AGENTS.md"
rc=0
runDoctor --device-only || rc=$?
assertEq "device-only AGENTS.md 있음: exit 1" 1 "${rc}"
assertTrue "device-only AGENTS.md 있음: FAIL" fileContains "${OUT}/doctor-stdout" "~/.claude/AGENTS.md 가 있음"

writeDoctorFixture
rc=0
runDoctor --repo-only --device-only || rc=$?
assertEq "doctor 인자 충돌: exit 2" 2 "${rc}"
assertTrue "doctor 인자 충돌: 안내" bash -c 'grep -q "함께 쓸 수 없습니다" "$0"' "${OUT}/doctor-stderr"

rc=0
runDoctor --bogus || rc=$?
assertEq "doctor 잘못된 인자: exit 2" 2 "${rc}"

rc=0
runDoctor --help || rc=$?
assertEq "doctor 도움말: exit 0" 0 "${rc}"
assertTrue "doctor 도움말: 안내" fileContains "${OUT}/doctor-stdout" "사용: doctor.sh"

echo
echo "통과 ${passCount} · 실패 ${failCount}"

if (( failCount > 0 )); then
  exit 1
fi

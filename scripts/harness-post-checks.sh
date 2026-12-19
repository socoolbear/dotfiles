#!/usr/bin/env bash
#
# harness-rebuild 후처리 — 적용 뒤 장비 점검 (machine.sh) 과 dotfiles 점검 (doctor.sh) 을 돌려
# FAIL · WARN 줄만 경고로 보낸다. 점검 실패는 경고로만 하고 exit 0.
# machine.sh 가 launchd 예약 작업 미등록을 알리면 make -C <dotfiles> sync 를 한 번 돌린 뒤 다시 본다.
#
# 사용:
#   harness-post-checks.sh [--dry-run]
#
# dotfiles 경로는 이 스크립트 위치의 상위 폴더다 (DOTFILES 환경 변수로 바꿀 수 있다).
# harness-rebuild.json 의 checks 에 넣어 부른다:
#   bash $HOME/.dotfiles/scripts/harness-post-checks.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
DOTFILES="${DOTFILES:-$(cd "${SCRIPT_DIR}/.." && pwd -P)}"
DOCTOR_DIR="${DOTFILES}/.claude/skills/dotfiles-doctor/scripts"

DRY_RUN=""

usage() {
    cat <<'EOF'
harness-rebuild 후처리 — machine.sh · doctor.sh 점검 결과의 FAIL · WARN 줄만 경고로 낸다.

  harness-post-checks.sh              점검 실행
  harness-post-checks.sh --dry-run    아무것도 실행하지 않고 할 일만 출력
  harness-post-checks.sh -h | --help  이 도움말

점검 스크립트가 없거나 FAIL · WARN 이 있어도 경고로만 알리고 exit 0.
launchd 작업이 등록되지 않았다는 출력이 있으면 make -C <dotfiles> sync 를 한 번 더 돌린 뒤 다시 점검한다.
EOF
}

say() {
    printf '%s\n' "$*"
}

warn() {
    printf '  ! %s\n' "$*"
}

runMachineScript() {
    MACHINE_HOME="${HOME}" DOTFILES="${DOTFILES}" bash "${DOCTOR_DIR}/machine.sh" </dev/null 2>&1 || true
}

runDoctorScript() {
    DOTFILES="${DOTFILES}" bash "${DOCTOR_DIR}/doctor.sh" </dev/null 2>&1 || true
}

runMakeSync() {
    local status=0

    if [[ -n "${DRY_RUN}" ]]; then
        say "  [dry] make -C ${DOTFILES} sync"
        return 0
    fi

    say "  \$ make -C ${DOTFILES} sync"
    make -C "${DOTFILES}" sync || status=$?
    (( status == 0 )) || warn "make -C ${DOTFILES} sync 실패 (exit ${status}) — 예약 작업 등록을 직접 확인"
}

# 인자: 이름, 점검 출력 — [FAIL] · [WARN] 줄만 경고로 낸다. 없으면 없다고 알린다
reportCheckOutput() {
    local name=$1
    local output=$2
    local line
    local found=""

    while IFS= read -r line; do
        case "${line}" in
            "[FAIL] "* | "[WARN] "*)
                found=1
                warn "${name}: ${line}"
                ;;
        esac
    done <<<"${output}"

    [[ -n "${found}" ]] || say "  ${name}: FAIL · WARN 없음"
}

runPostChecks() {
    local machine

    if [[ -n "${DRY_RUN}" ]]; then
        say "  [dry] 장비 점검: MACHINE_HOME=${HOME} DOTFILES=${DOTFILES} bash ${DOCTOR_DIR}/machine.sh"
        say "  [dry] dotfiles 점검: DOTFILES=${DOTFILES} bash ${DOCTOR_DIR}/doctor.sh"
        say "  [dry] (FAIL · WARN 은 경고로 전한다)"
        return 0
    fi

    if [[ ! -f "${DOCTOR_DIR}/machine.sh" || ! -f "${DOCTOR_DIR}/doctor.sh" ]]; then
        warn "점검 스크립트가 없어 점검을 건너뜀: ${DOCTOR_DIR}"
        return 0
    fi

    machine=$(runMachineScript)

    if grep -qF "launchd 작업이 등록되지 않음" <<<"${machine}"; then
        say "  장비 점검: 예약 작업이 등록되지 않음 — make sync 를 한 번 더 돌린다"
        runMakeSync
        machine=$(runMachineScript)
    fi

    reportCheckOutput "장비 점검" "${machine}"
    reportCheckOutput "dotfiles 점검" "$(runDoctorScript)"
}

parseArgs() {
    while (( $# > 0 )); do
        case "$1" in
            --dry-run) DRY_RUN=1 ;;
            -h | --help)
                usage
                exit 0
                ;;
            *)
                usage >&2
                exit 2
                ;;
        esac
        shift
    done
}

main() {
    parseArgs "$@"
    runPostChecks
}

main "$@"

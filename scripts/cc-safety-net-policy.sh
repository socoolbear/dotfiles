#!/usr/bin/env bash
#
# cc-safety-net 정책 파일 (~/.cc-safety-net/policy.json) — 비밀 파일 보호 끄기 ·
# 원격 브랜치 삭제 · 로컬 브랜치 강제 삭제 규칙 끄기.
#
# 없을 때만, 깔린 cc-safety-net 이 검토한 판일 때만 만든다 (claude/Readme.md).
# 링크면 (끊긴 것 포함) 건드리지 않고 알린다 — dotfiles 변경에 따라 정책이 바뀌지 않게 실파일로 둔다.
# 판 · 커밋이 검토한 것과 다르면 형식이 바뀌었을 수 있어 만들지 않는다.
# 이미 있는 파일은 덮어쓰지 않고, 브랜치 삭제 규칙 끄기가 없으면 그 규칙을 짚어 직접 더하라고 알린다.
#
# 사용:
#   cc-safety-net-policy.sh [--dry-run]
#
# make sync 가 플러그인 설치 뒤 부른다. harness-rebuild.json 의 post_apply 에 넣어 직접 불러도 된다.
# 시험용으로 HOME · CLAUDE_CONFIG_DIR 로 설치 기록과 정책 파일 경로를 바꿀 수 있다.

set -euo pipefail

readonly SAFETY_NET="cc-safety-net@cc-marketplace"
# 검토한 판은 빈칸으로 나눠 적는다 — 먼저 깐 장비는 자동 갱신을 꺼 둬 옛 판에 머물고, 새로 등록하는 장비는 그때의 최신 판이 깔린다
readonly SAFETY_NET_REVIEWED="2.8.1 2.9.1 2.9.2"
# 판=검토한 upstream plugin 브랜치 커밋 앞부분 — 적힌 판은 깔린 커밋 (installed_plugins.json 의 gitCommitSha) 까지 맞아야 정책 파일을 만든다.
# 이 목록을 두기 전에 검토한 판 (2.8.1 · 2.9.1) 은 판만 본다
readonly SAFETY_NET_REVIEWED_COMMITS="2.9.2=53ea55a3"
readonly SAFETY_NET_POLICY="${HOME}/.cc-safety-net/policy.json"
readonly SAFETY_NET_POLICY_JSON='{"version": 1, "secret_protection": {"enabled": false}, "destructive_command_protection": {"overrides": {"git.push-delete": "off", "git.branch-force-delete": "off"}}}'
readonly CLAUDE_DIR="${CLAUDE_CONFIG_DIR:-${HOME}/.claude}"
readonly INSTALLED="${CLAUDE_DIR}/plugins/installed_plugins.json"

DRY_RUN=""

usage() {
    cat <<'EOF'
cc-safety-net 정책 파일 (~/.cc-safety-net/policy.json) 을 없을 때만, 깔린 판이 검토한 판일 때만 만든다.

  cc-safety-net-policy.sh              정책 파일 확인 · 만들기
  cc-safety-net-policy.sh --dry-run    상태를 바꾸지 않고 할 일만 출력
  cc-safety-net-policy.sh -h | --help  이 도움말
EOF
}

say() {
    printf '%s\n' "$*"
}

warn() {
    printf '  ! %s\n' "$*"
}

die() {
    printf '  x %s\n' "$*" >&2
    exit 1
}

# 사용자 범위 설치 기록의 값 (scope 없는 옛 기록은 사용자 범위)
installedField() {
    [[ -f "${INSTALLED}" ]] || return 0
    jq -r --arg id "$1" --arg field "$2" '
        [.plugins[$id][]? | select((.scope // "user") == "user")] | last
        | (.[$field]? // empty)' "${INSTALLED}"
}

# 인자: 판 — 검토한 판 가운데 하나인가
isSafetyNetReviewed() {
    [[ -n "$1" && " ${SAFETY_NET_REVIEWED} " == *" $1 "* ]]
}

# 인자: 판 · 깔린 커밋 — SAFETY_NET_REVIEWED_COMMITS 에 그 판이 있으면 커밋이 검토한 커밋으로 시작하는가 (없으면 참)
isSafetyNetCommitReviewed() {
    local entry

    for entry in ${SAFETY_NET_REVIEWED_COMMITS}; do
        [[ "${entry%%=*}" == "$1" ]] || continue
        [[ "$2" == "${entry#*=}"* ]] && return 0
        return 1
    done

    return 0
}

# 이미 있는 정책 파일에 SAFETY_NET_POLICY_JSON 이 끄는 규칙 가운데 꺼져 있지 않은 것이 있으면 그 규칙을 짚어 직접 더하라고 알린다
warnMissingPolicyOverrides() {
    local rule missing=""

    for rule in $(jq -r '.destructive_command_protection.overrides | keys_unsorted[]' <<<"${SAFETY_NET_POLICY_JSON}"); do
        jq -e --arg rule "${rule}" '.destructive_command_protection.overrides[$rule] == "off"' "${SAFETY_NET_POLICY}" >/dev/null 2>&1 \
            || missing+="${missing:+, }\"${rule}\": \"off\""
    done

    [[ -z "${missing}" ]] || warn "${SAFETY_NET_POLICY} 에 브랜치 삭제 규칙 끄기가 없다 — destructive_command_protection.overrides 에 직접 더할 것: ${missing} (claude/Readme.md)"
}

ensureSafetyNetPolicy() {
    local dir version commit

    if ! command -v jq >/dev/null 2>&1; then
        say "  jq 가 없어 cc-safety-net 정책 파일 확인을 건너뜁니다"
        return 0
    fi

    dir=$(dirname "${SAFETY_NET_POLICY}")

    if [[ -L "${SAFETY_NET_POLICY}" ]]; then
        warn "${SAFETY_NET_POLICY} 가 링크라 두었다 — 링크로 두지 않는다 (dotfiles 변경에 따라 정책이 바뀌지 않게). 실파일로 바꿀 것 (claude/Readme.md)"
        return 0
    fi

    if [[ -e "${SAFETY_NET_POLICY}" ]]; then
        say "  cc-safety-net 정책 파일이 이미 있음 — 그대로 둔다"
        warnMissingPolicyOverrides
        return 0
    fi

    version=$(installedField "${SAFETY_NET}" version)

    if [[ -n "${DRY_RUN}" ]] && ! isSafetyNetReviewed "${version}"; then
        say "  [dry] (설치 뒤 cc-safety-net 이 검토한 판 ${SAFETY_NET_REVIEWED} 가운데 하나면) 정책 파일 만들기: ${SAFETY_NET_POLICY} (폴더 700 · 파일 600)"
        return 0
    fi

    if ! isSafetyNetReviewed "${version}"; then
        warn "cc-safety-net 이 ${version:-설치 기록 없음} 이라 (검토한 판 ${SAFETY_NET_REVIEWED}) 정책 파일을 만들지 않았다 — 정책 파일 형식을 확인해 직접 ${SAFETY_NET_POLICY} (claude/Readme.md)"
        return 0
    fi

    commit=$(installedField "${SAFETY_NET}" gitCommitSha)

    if ! isSafetyNetCommitReviewed "${version}" "${commit}"; then
        warn "cc-safety-net ${version} 의 깔린 커밋 ${commit:0:8} 이 검토한 커밋 (${SAFETY_NET_REVIEWED_COMMITS}) 과 달라 정책 파일을 만들지 않았다 — 그 커밋을 같은 기준으로 본 뒤 직접 ${SAFETY_NET_POLICY} (claude/Readme.md)"
        return 0
    fi

    if [[ -n "${DRY_RUN}" ]]; then
        say "  [dry] 정책 파일 만들기: ${SAFETY_NET_POLICY} (폴더 700 · 파일 600)"
        return 0
    fi

    [[ -d "${dir}" ]] || mkdir -m 700 "${dir}"
    [[ -L "${dir}" ]] || chmod 700 "${dir}"
    (umask 077 && printf '%s\n' "${SAFETY_NET_POLICY_JSON}" >"${SAFETY_NET_POLICY}")
    chmod 600 "${SAFETY_NET_POLICY}"
    say "  cc-safety-net 정책 파일을 만듦 (비밀 파일 보호 끔 · 원격 브랜치 삭제 · 로컬 브랜치 강제 삭제 규칙 끔): ${SAFETY_NET_POLICY}"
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
    ensureSafetyNetPolicy
}

main "$@"

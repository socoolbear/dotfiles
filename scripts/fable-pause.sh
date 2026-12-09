#!/usr/bin/env bash
#
# Fable 쉼 스위치 — Fable 사용량이 바닥나 재충전을 기다리는 동안 새로 띄우는 세션을 Opus 로 돌린다.
# make sync 가 ~/.local/bin/fable 로 링크한다.
#
# 스위치 파일 (첫 줄: 쉼이 끝나는 epoch 초, 둘째 줄: 켠 쪽 manual|auto) 을 읽는 쪽:
#   - zsh/zshrc 의 claude 함수 (_claudeMainModel=fable 일 때 대화형 새 세션의 --model fable → opus)
#   - cc-marketplace sessions spawn.sh (--model fable 자식 → opus) · taskspace task-intake (fable 을 준 태스크 세션 → opus)
#   - cc-marketplace workstyle StopFailure 훅 (Fable 세션이 한도 오류로 멈추면 자동으로 켬)
#   - claude/scripts/statusline-command.sh (쉼 표시)
# 경로는 CLAUDE_FABLE_PAUSE_FILE 로 덮는다. 지난 시각 · 깨진 파일은 꺼짐으로 본다 (지우지 않아도 된다).
#
# 사용법:
#   fable off [기간]   # 기간: 5h · 90m · 1h30m · 2d · 14:30 (다음 그 시각). 생략하면 5h
#   fable on           # 쉼을 끝낸다
#   fable status       # 지금 상태

set -euo pipefail

readonly PAUSE_FILE="${CLAUDE_FABLE_PAUSE_FILE:-${XDG_STATE_HOME:-${HOME}/.local/state}/claude/fable-paused-until}"
readonly DEFAULT_DURATION="5h"

usage() {
    echo "사용: fable off [기간 — 5h · 90m · 1h30m · 2d · 14:30, 기본 ${DEFAULT_DURATION}] | fable on | fable status" >&2
}

# 쉼이 켜져 있으면 끝나는 epoch 초를 출력하고 0, 아니면 1
pausedUntil() {
    local until=""

    [[ -r "${PAUSE_FILE}" ]] || return 1
    { IFS= read -r until || [[ -n "${until}" ]]; } < "${PAUSE_FILE}" || return 1
    [[ "${until}" =~ ^[0-9]+$ ]] || return 1
    (( until > $(date +%s) )) || return 1
    echo "${until}"
}

pausedSource() {
    sed -n 2p "${PAUSE_FILE}" 2>/dev/null || true
}

# 기간 문자열 → 끝나는 epoch 초
parseUntil() {
    local spec=$1 now total=0 rest number unit

    now=$(date +%s)

    if [[ "${spec}" =~ ^([0-9]{1,2}):([0-9]{2})$ ]]; then
        local target
        target=$(date -j -f "%H:%M:%S" "${spec}:00" +%s 2>/dev/null) || return 1
        (( target <= now )) && target=$(( target + 86400 ))
        echo "${target}"
        return 0
    fi

    [[ "${spec}" =~ ^[0-9]+$ ]] && spec="${spec}m"
    [[ "${spec}" =~ ^([0-9]+[dhms])+$ ]] || return 1

    rest="${spec}"
    while [[ "${rest}" =~ ^([0-9]+)([dhms])(.*)$ ]]; do
        number=${BASH_REMATCH[1]}
        unit=${BASH_REMATCH[2]}
        rest=${BASH_REMATCH[3]}

        case "${unit}" in
            d) total=$(( total + number * 86400 )) ;;
            h) total=$(( total + number * 3600 )) ;;
            m) total=$(( total + number * 60 )) ;;
            s) total=$(( total + number )) ;;
        esac
    done

    (( total > 0 )) || return 1
    echo $(( now + total ))
}

formatRemaining() {
    local seconds=$1
    local hours=$(( seconds / 3600 )) mins=$(( (seconds % 3600 + 59) / 60 ))

    if (( mins == 60 )); then
        hours=$(( hours + 1 ))
        mins=0
    fi

    if (( hours > 0 )); then
        echo "${hours}h${mins}m"
    else
        echo "${mins}m"
    fi
}

printStatus() {
    local until source

    if until=$(pausedUntil); then
        source=$(pausedSource)
        echo "Fable 쉼: 켜짐 — $(date -r "${until}" '+%m-%d %H:%M') 까지 (남은 $(formatRemaining $(( until - $(date +%s) ))))${source:+ · ${source}} — 새 세션 · 하위 세션 · Fable 서브에이전트는 Opus"
    else
        echo "Fable 쉼: 꺼짐 — 새 세션은 원래 모델 (대화형 메인 · 태스크 세션 · 해석형 하위 세션은 Fable)"
    fi
}

cmd="${1:-status}"

case "${cmd}" in
    off)
        spec="${2:-${DEFAULT_DURATION}}"
        if ! until=$(parseUntil "${spec}"); then
            echo "기간을 읽지 못했습니다: ${spec}" >&2
            usage
            exit 2
        fi

        mkdir -p "$(dirname "${PAUSE_FILE}")"
        tmp="${PAUSE_FILE}.tmp.$$"
        printf '%s\nmanual\n' "${until}" > "${tmp}"
        mv -f "${tmp}" "${PAUSE_FILE}"
        printStatus
        echo "이미 떠 있는 Fable 세션은 그 세션에서 /model opus 로 바꿉니다"
        ;;
    on)
        rm -f "${PAUSE_FILE}"
        printStatus
        ;;
    status)
        printStatus
        ;;
    -h | --help | help)
        usage
        ;;
    *)
        usage
        exit 2
        ;;
esac

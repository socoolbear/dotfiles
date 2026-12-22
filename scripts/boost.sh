#!/usr/bin/env bash
#
# boost 스위치 — 켜 둔 동안 Claude 세션이 판단이 드는 일을 Fable 로 맡긴다. 사용자가 직접 켜고 끈다.
# make sync 가 ~/.local/bin/boost 로 링크한다.
#
# 스위치 파일 (첫 줄: 끝나는 epoch 초, 둘째 줄: 켠 쪽 manual) 을 읽는 쪽:
#   - cc-marketplace workstyle 훅 (열린 세션에 켜짐 · 꺼짐을 알림)
#   - claude/scripts/statusline-command.sh (boost 표시)
# 경로는 CLAUDE_BOOST_FILE 로 덮는다. 지난 시각 · 깨진 파일은 꺼짐으로 본다 (지우지 않아도 된다).
# Fable 쉼 (fable off — scripts/fable-pause.sh) 이 함께 켜져 있으면 쉼이 먼저고,
# DeepSeek 모드 (ds on — scripts/deepseek-toggle.sh) 가 켜져 있으면 쉼보다도 먼저다.
#
# 사용법:
#   boost on [기한]    # 기한: 24h · 90m · 1h30m · 2d · 14:30 (다음 그 시각) · 2027-01-04T09:00 · 2027-01-04 (그날 00:00). 생략하면 24h
#   boost off          # 끈다
#   boost [status]     # 지금 상태

set -euo pipefail

readonly BOOST_FILE="${CLAUDE_BOOST_FILE:-${XDG_STATE_HOME:-${HOME}/.local/state}/claude/boost-until}"
readonly PAUSE_FILE="${CLAUDE_FABLE_PAUSE_FILE:-${XDG_STATE_HOME:-${HOME}/.local/state}/claude/fable-paused-until}"
readonly DEEPSEEK_FILE="${XDG_STATE_HOME:-${HOME}/.local/state}/claude/use-deepseek"
readonly DEFAULT_DURATION="24h"

# 이 스크립트 (~/.local/bin 의 링크) 의 원본이 있는 폴더 — 링크를 끝까지 따라간다
findScriptDir() {
    local scriptPath="${BASH_SOURCE[0]}" linkTarget

    while [[ -L "${scriptPath}" ]]; do
        linkTarget=$(readlink "${scriptPath}")
        [[ "${linkTarget}" == /* ]] || linkTarget="$(dirname "${scriptPath}")/${linkTarget}"
        scriptPath="${linkTarget}"
    done

    (cd "$(dirname "${scriptPath}")" && pwd -P)
}

SCRIPT_DIR=$(findScriptDir)
readonly SCRIPT_DIR

# parseUntil · formatRemaining
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/switch-time.sh"

usage() {
    echo "사용: boost on [기한 — 24h · 90m · 1h30m · 2d · 14:30 · 2027-01-04T09:00 · 2027-01-04, 기본 ${DEFAULT_DURATION}] | boost off | boost [status]" >&2
}

# 인자: 스위치 파일. 켜져 있으면 끝나는 epoch 초를 출력하고 0, 아니면 1
activeUntil() {
    local switchFile=$1 until=""

    [[ -r "${switchFile}" ]] || return 1
    { IFS= read -r until || [[ -n "${until}" ]]; } < "${switchFile}" || return 1
    [[ "${until}" =~ ^[0-9]+$ ]] || return 1
    (( until > $(date +%s) )) || return 1
    echo "${until}"
}

# 날짜 (2027-01-04 · 2027-01-04T09:00) → epoch 초
parseDate() {
    local spec=$1 target

    [[ "${spec}" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] && spec="${spec}T00:00"
    [[ "${spec}" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}$ ]] || return 1

    target=$(date -j -f "%Y-%m-%dT%H:%M:%S" "${spec}:00" +%s 2>/dev/null) || return 1

    # date 는 없는 날짜 (02-30) 를 다음 달로 넘긴다 — 되돌려 찍어 같은지 본다
    [[ "$(date -r "${target}" '+%Y-%m-%dT%H:%M')" == "${spec}" ]] || return 1

    echo "${target}"
}

# 기한 문자열 → 끝나는 epoch 초
parseDeadline() {
    local spec=$1

    if [[ "${spec}" == *-* ]]; then
        parseDate "${spec}"
        return
    fi

    parseUntil "${spec}"
}

# epoch 초 → 날짜 · 시각. 올해가 아니면 연도도 붙인다
formatUntil() {
    local until=$1 format='+%m-%d %H:%M'

    [[ "$(date -r "${until}" +%Y)" == "$(date +%Y)" ]] || format='+%Y-%m-%d %H:%M'
    date -r "${until}" "${format}"
}

printStatus() {
    local until pausedUntil

    if ! until=$(activeUntil "${BOOST_FILE}"); then
        echo "boost: 꺼짐 — 세션은 원래 모델 규칙을 따름"
        return
    fi

    echo "boost: 켜짐 — $(formatUntil "${until}") 까지 (남은 $(formatRemaining $(( until - $(date +%s) )))) — 판단이 드는 일을 Fable 로 맡김"

    if [[ -f "${DEEPSEEK_FILE}" ]]; then
        echo "DeepSeek 모드가 먼저라 지금은 적용되지 않음 — ds off 하면 다시 적용"
        return
    fi

    if pausedUntil=$(activeUntil "${PAUSE_FILE}"); then
        echo "Fable 쉼이 먼저라 지금은 Opus — 쉼은 $(formatUntil "${pausedUntil}") 까지"
    fi
}

cmd="${1:-status}"

case "${cmd}" in
    on)
        if (( $# > 2 )); then
            echo "기한은 하나만 받습니다 (날짜와 시각은 T 로 잇습니다): ${*:2}" >&2
            usage
            exit 2
        fi

        spec="${2:-${DEFAULT_DURATION}}"
        if ! until=$(parseDeadline "${spec}"); then
            echo "기한을 읽지 못했습니다: ${spec}" >&2
            usage
            exit 2
        fi

        if (( until <= $(date +%s) )); then
            echo "이미 지난 기한입니다: ${spec}" >&2
            usage
            exit 2
        fi

        mkdir -p "$(dirname "${BOOST_FILE}")"
        tmp="${BOOST_FILE}.tmp.$$"
        printf '%s\nmanual\n' "${until}" > "${tmp}"
        mv -f "${tmp}" "${BOOST_FILE}"
        printStatus
        echo "열린 세션은 다음 메시지부터 따릅니다"
        ;;
    off)
        rm -f "${BOOST_FILE}"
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

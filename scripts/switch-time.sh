#!/usr/bin/env bash
#
# 기한이 있는 스위치가 함께 쓰는 시각 함수 — Fable 쉼 (fable-pause.sh) 과 boost (boost.sh) 가 source 로 읽는다.
# 직접 실행하지 않는다. macOS 기본 bash 3.2 와 BSD date 로 돈다.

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

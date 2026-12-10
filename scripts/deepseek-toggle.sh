#!/usr/bin/env bash
# Claude Code DeepSeek 스위치 (dotfiles: scripts/deepseek-toggle.sh — fable 스위치와 같은 패턴)
# 사용법:
#   ds on       DeepSeek 모드 켜기 (메인 + 자식 세션 모두 적용)
#   ds off      DeepSeek 모드 끄기 (즉시 기존 Max 20x 로 원복)
#   ds status   현재 상태 확인
#   ds set-key  DeepSeek API 키 안전 입력 (화면에 표시되지 않음)
set -euo pipefail

SWITCH_FILE="${XDG_STATE_HOME:-${HOME}/.local/state}/claude/use-deepseek"
DEEPSEEK_SETTINGS="${XDG_CONFIG_HOME:-${HOME}/.config}/claude/deepseek.json"

key_configured() {
    [[ -f "${DEEPSEEK_SETTINGS}" ]] || return 1
    local token
    token="$(jq -r '.env.ANTHROPIC_AUTH_TOKEN // empty' "${DEEPSEEK_SETTINGS}" 2>/dev/null || true)"
    [[ -n "${token}" && "${token}" != "<DEEPSEEK_API_KEY>" ]]
}

print_status() {
    local mode="꺼짐 (기존 Claude Max 20x 사용)"
    if [[ -f "${SWITCH_FILE}" ]]; then
        mode="켜짐 (메인 + 자식 세션 모두 DeepSeek 사용)"
    fi

    local key_state="미설정 ('ds set-key' 실행 필요)"
    if key_configured; then
        key_state="설정됨 (${DEEPSEEK_SETTINGS})"
    fi

    local resolved
    resolved="$(command -v claude 2>/dev/null || echo "없음")"

    echo "DeepSeek 모드: ${mode}"
    echo "API 키:        ${key_state}"
    echo "claude 경로:   ${resolved}"
}

cmd="${1:-status}"
case "${cmd}" in
    on)
        mkdir -p "$(dirname "${SWITCH_FILE}")"
        date '+%Y-%m-%d %H:%M:%S' > "${SWITCH_FILE}"
        print_status
        if ! key_configured; then
            echo ""
            echo "안내: 먼저 'ds set-key' 로 DeepSeek API 키를 입력해 주세요."
        fi
        ;;
    off)
        rm -f "${SWITCH_FILE}"
        print_status
        ;;
    status)
        print_status
        ;;
    set-key)
        if [[ ! -f "${DEEPSEEK_SETTINGS}" ]]; then
            echo "오류: ${DEEPSEEK_SETTINGS} 파일이 없습니다." >&2
            exit 1
        fi
        printf 'DeepSeek API Key 입력 (화면에 표시되지 않습니다): ' >&2
        IFS= read -rs api_key
        echo "" >&2
        if [[ -z "${api_key}" ]]; then
            echo "취소됨: 빈 값입니다." >&2
            exit 1
        fi
        tmp="$(mktemp "${DEEPSEEK_SETTINGS}.tmp.XXXXXX")"
        chmod 600 "${tmp}"
        jq --arg k "${api_key}" '.env.ANTHROPIC_AUTH_TOKEN = $k' "${DEEPSEEK_SETTINGS}" > "${tmp}"
        mv -f "${tmp}" "${DEEPSEEK_SETTINGS}"
        chmod 600 "${DEEPSEEK_SETTINGS}"
        unset api_key
        echo "API 키 저장 완료 (${DEEPSEEK_SETTINGS}, 권한 600)"
        ;;
    -h|--help|help)
        echo "사용법: ds on | ds off | ds status | ds set-key"
        ;;
    *)
        echo "알 수 없는 명령: ${cmd}" >&2
        echo "사용법: ds on | ds off | ds status | ds set-key" >&2
        exit 2
        ;;
esac

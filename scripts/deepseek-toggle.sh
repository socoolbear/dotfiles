#!/usr/bin/env bash
# Claude Code DeepSeek 스위치 (dotfiles: scripts/deepseek-toggle.sh — fable 스위치와 같은 패턴)
# 사용법:
#   ds on                              DeepSeek 모드 켜기 (메인 + 자식 세션 모두 적용)
#   ds off                             DeepSeek 모드 끄기 (즉시 기존 Max 20x 로 원복)
#   ds status                          현재 상태 확인
#   ds set-key [deepseek|openrouter]   프로바이더 선택 · API 키를 macOS 키체인에 저장 · deepseek.json 생성/갱신
set -euo pipefail

SWITCH_FILE="${XDG_STATE_HOME:-${HOME}/.local/state}/claude/use-deepseek"
DEEPSEEK_SETTINGS="${XDG_CONFIG_HOME:-${HOME}/.config}/claude/deepseek.json"

# API 키는 deepseek.json 이 아니라 macOS 키체인에 둔다 — Claude Code 가 apiKeyHelper 로 실행할 때마다 꺼낸다
readonly KEYCHAIN_SERVICE="claude-deepseek-api-key"
readonly API_KEY_HELPER="security find-generic-password -s ${KEYCHAIN_SERVICE} -w"

readonly DEEPSEEK_BASE_URL="https://api.deepseek.com/anthropic"
readonly DEEPSEEK_FLASH_MODEL="deepseek-flash"

readonly OPENROUTER_BASE_URL="https://openrouter.ai/api"
readonly OPENROUTER_FLASH_MODEL="deepseek/deepseek-v4.1-flash-1017"

key_configured() {
    security find-generic-password -s "${KEYCHAIN_SERVICE}" >/dev/null 2>&1
}

current_base_url() {
    [[ -f "${DEEPSEEK_SETTINGS}" ]] || return 0
    jq -r '.env.ANTHROPIC_BASE_URL // empty' "${DEEPSEEK_SETTINGS}" 2>/dev/null || true
}

provider_label() {
    local base_url="${1:-}"
    case "${base_url}" in
        *openrouter.ai*)
            echo "OpenRouter (${base_url})"
            ;;
        *api.deepseek.com*)
            echo "DeepSeek 공식 (${base_url})"
            ;;
        "")
            echo "미설정"
            ;;
        *)
            echo "직접 지정 (${base_url})"
            ;;
    esac
}

print_status() {
    local mode="꺼짐 (기존 Claude Max 20x 사용)"
    if [[ -f "${SWITCH_FILE}" ]]; then
        mode="켜짐 (메인 + 자식 세션 모두 DeepSeek 사용)"
    fi

    local base_url provider_state
    base_url="$(current_base_url)"
    provider_state="$(provider_label "${base_url}")"

    local key_state="미설정 ('ds set-key' 실행 필요)"
    if key_configured; then
        key_state="설정됨 (macOS 키체인: ${KEYCHAIN_SERVICE})"
    fi

    local resolved
    resolved="$(command -v claude 2>/dev/null || echo "없음")"

    echo "DeepSeek 모드: ${mode}"
    echo "프로바이더:    ${provider_state}"
    echo "API 키:        ${key_state}"
    echo "claude 경로:   ${resolved}"
}

choose_provider() {
    local arg="${1:-}"
    local default_choice="1"
    local base_url choice

    if [[ -n "${arg}" ]]; then
        case "${arg}" in
            1|deepseek)
                echo "deepseek"
                return 0
                ;;
            2|openrouter)
                echo "openrouter"
                return 0
                ;;
            *)
                echo "오류: 지원하지 않는 프로바이더입니다: ${arg} (deepseek | openrouter)" >&2
                return 2
                ;;
        esac
    fi

    base_url="$(current_base_url)"
    if [[ "${base_url}" == *openrouter.ai* ]]; then
        default_choice="2"
    fi

    {
        echo "프로바이더 선택:"
        echo "  1) DeepSeek 공식 (${DEEPSEEK_BASE_URL})"
        echo "  2) OpenRouter    (${OPENROUTER_BASE_URL})"
        printf '선택 [1/2, 기본: %s]: ' "${default_choice}"
    } >&2

    IFS= read -r choice || true
    choice="${choice:-${default_choice}}"

    case "${choice}" in
        1|deepseek)
            echo "deepseek"
            ;;
        2|openrouter)
            echo "openrouter"
            ;;
        *)
            echo "취소됨: 1 또는 2를 선택해 주세요." >&2
            return 1
            ;;
    esac
}

confirm_key_prefix() {
    local provider="$1"
    local api_key="$2"
    local warn="" answer=""

    if [[ "${provider}" == "deepseek" && "${api_key}" == sk-or-* ]]; then
        warn="경고: 입력한 키가 'sk-or-' 로 시작합니다 (OpenRouter 키 형식)."
    elif [[ "${provider}" == "openrouter" && "${api_key}" != sk-or-* ]]; then
        warn="경고: OpenRouter 키는 보통 'sk-or-' 로 시작합니다."
    fi

    if [[ -n "${warn}" ]]; then
        echo "${warn}" >&2
        printf '그대로 저장할까요? [y/N]: ' >&2
        IFS= read -r answer || true
        case "${answer}" in
            y|Y) ;;
            *)
                echo "취소됨." >&2
                return 1
                ;;
        esac
    fi
}

run_set_key() {
    local provider_arg="${1:-}"
    local provider base_url flash_model flash_model_1m provider_name
    local api_key tmp src_json

    if ! command -v jq >/dev/null 2>&1; then
        echo "오류: jq 가 필요합니다." >&2
        exit 1
    fi

    provider="$(choose_provider "${provider_arg}")" || exit $?

    case "${provider}" in
        deepseek)
            base_url="${DEEPSEEK_BASE_URL}"
            flash_model="${DEEPSEEK_FLASH_MODEL}"
            flash_model_1m="${DEEPSEEK_FLASH_MODEL}[1m]"
            provider_name="DeepSeek 공식"
            ;;
        openrouter)
            base_url="${OPENROUTER_BASE_URL}"
            flash_model="${OPENROUTER_FLASH_MODEL}"
            flash_model_1m="${OPENROUTER_FLASH_MODEL}[1m]"
            provider_name="OpenRouter"
            ;;
    esac

    printf '%s API Key 입력 (화면에 표시되지 않습니다): ' "${provider_name}" >&2
    IFS= read -rs api_key || true
    echo "" >&2

    if [[ -z "${api_key}" ]]; then
        echo "취소됨: 빈 값입니다." >&2
        exit 1
    fi

    if ! confirm_key_prefix "${provider}" "${api_key}"; then
        unset api_key
        exit 1
    fi

    if ! security add-generic-password -U -a "${USER}" -s "${KEYCHAIN_SERVICE}" -w "${api_key}"; then
        unset api_key
        echo "오류: macOS 키체인에 API 키를 저장하지 못했습니다." >&2
        exit 1
    fi
    unset api_key

    mkdir -p "$(dirname "${DEEPSEEK_SETTINGS}")"

    src_json="{}"
    if [[ -f "${DEEPSEEK_SETTINGS}" ]] && jq empty "${DEEPSEEK_SETTINGS}" >/dev/null 2>&1; then
        src_json="$(cat "${DEEPSEEK_SETTINGS}")"
    fi

    tmp="$(mktemp "${DEEPSEEK_SETTINGS}.tmp.XXXXXX")"
    chmod 600 "${tmp}"

    jq \
        --arg baseUrl "${base_url}" \
        --arg apiKeyHelper "${API_KEY_HELPER}" \
        --arg flash "${flash_model}" \
        --arg flash1m "${flash_model_1m}" '
        .model = $flash1m
        | .env = (.env // {})
        | .env.ANTHROPIC_BASE_URL = $baseUrl
        | .apiKeyHelper = $apiKeyHelper
        | del(.env.ANTHROPIC_AUTH_TOKEN)
        | .env.ANTHROPIC_API_KEY = ""
        | .env.API_TIMEOUT_MS = (.env.API_TIMEOUT_MS // "600000")
        | .env.ANTHROPIC_MODEL = $flash1m
        | .env.ANTHROPIC_DEFAULT_OPUS_MODEL = $flash1m
        | .env.ANTHROPIC_DEFAULT_SONNET_MODEL = $flash1m
        | .env.ANTHROPIC_DEFAULT_HAIKU_MODEL = $flash
        | .env.CLAUDE_CODE_SUBAGENT_MODEL = $flash
        | .env.ENABLE_TOOL_SEARCH = "false"
        | .env.CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC = "1"
    ' <<<"${src_json}" >"${tmp}"

    mv -f "${tmp}" "${DEEPSEEK_SETTINGS}"
    chmod 600 "${DEEPSEEK_SETTINGS}"

    echo "저장 완료: ${provider_name} · 모델 ${flash_model} (키: macOS 키체인 ${KEYCHAIN_SERVICE}, 설정: ${DEEPSEEK_SETTINGS})"
}

cmd="${1:-status}"
case "${cmd}" in
    on)
        mkdir -p "$(dirname "${SWITCH_FILE}")"
        date '+%Y-%m-%d %H:%M:%S' > "${SWITCH_FILE}"
        print_status
        if ! key_configured; then
            echo ""
            echo "안내: 먼저 'ds set-key' 로 API 키를 입력해 주세요."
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
        run_set_key "${2:-}"
        ;;
    -h|--help|help)
        echo "사용법: ds on | ds off | ds status | ds set-key [deepseek|openrouter]"
        ;;
    *)
        echo "알 수 없는 명령: ${cmd}" >&2
        echo "사용법: ds on | ds off | ds status | ds set-key [deepseek|openrouter]" >&2
        exit 2
        ;;
esac

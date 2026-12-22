#!/usr/bin/env bash
# Claude Code DeepSeek 전환 래퍼 (dotfiles: scripts/claude-deepseek-wrapper.sh)
# ~/.local/state/claude/use-deepseek 스위치 파일이 있거나 CLAUDE_USE_DEEPSEEK=1 이면
# 호출자가 준 --settings 들과 ~/.config/claude/deepseek.json 을 재귀 병합해 하나의 --settings 로
# 메인 · 자식 세션 모두 DeepSeek API 로 연결한다 (호출자의 permissions·hooks 를 살린다).
# 되돌리기: ds off
# 완전 제거: claude/deepseek.md 「완전 제거」 참고
set -euo pipefail

SWITCH_FILE="${XDG_STATE_HOME:-${HOME}/.local/state}/claude/use-deepseek"
DEEPSEEK_SETTINGS="${XDG_CONFIG_HOME:-${HOME}/.config}/claude/deepseek.json"
KEYCHAIN_SERVICE="claude-deepseek-api-key"

# 래퍼 자신(~/.local/bin/claude)이 있는 디렉토리를 제외한 PATH 에서 진짜 claude 를 찾는다.
# command -v claude 가 래퍼 자신을 다시 잡는 재귀를 막고, 다른 장비(x86 Mac 은 /usr/local/bin)에서도 돌게 한다.
find_real_claude() {
    local self_dir path_entries entry resolved
    self_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"

    IFS=':' read -r -a path_entries <<< "${PATH}"
    for entry in "${path_entries[@]}"; do
        resolved="$(cd "${entry}" 2>/dev/null && pwd -P)" || continue
        [[ "${resolved}" != "${self_dir}" ]] || continue
        if [[ -x "${resolved}/claude" ]]; then
            printf '%s\n' "${resolved}/claude"
            return 0
        fi
    done

    for entry in /opt/homebrew/bin/claude /usr/local/bin/claude /usr/bin/claude; do
        if [[ -x "${entry}" ]]; then
            printf '%s\n' "${entry}"
            return 0
        fi
    done

    return 1
}

# 호출자 --settings 값들 (인라인 JSON 또는 파일 경로) 과 deepseek.json 을 재귀 병합한 임시 파일 경로를 돌려준다.
# 병합 결과를 argv 에 넣으면 어댑터 오류 로그가 argv 를 그대로 찍어 API 토큰이 샌다 — mktemp 파일 (기본 600) 로 넘긴다.
# 키가 겹치면 deepseek 우선 — 호출자 설정들을 먼저, deepseek.json 을 마지막에 둔다.
merge_settings() {
    local caller_values=("$@")
    local stream merged value

    stream="$(mktemp "${TMPDIR:-/tmp}/claude-deepseek-settings.stream.XXXXXX")" || return 1
    merged="$(mktemp "${TMPDIR:-/tmp}/claude-deepseek-settings.XXXXXX")" || { rm -f "${stream}"; return 1; }

    for value in "${caller_values[@]}"; do
        if [[ "${value}" == \{* ]]; then
            printf '%s\n' "${value}" >> "${stream}"
        elif [[ -f "${value}" ]]; then
            cat -- "${value}" >> "${stream}"
        else
            echo "오류: --settings 값이 JSON 도 파일도 아닙니다: ${value}" >&2
            rm -f "${stream}" "${merged}"
            return 1
        fi
    done

    cat -- "${DEEPSEEK_SETTINGS}" >> "${stream}"

    if ! jq -c -s 'reduce .[] as $x ({}; . * $x)' "${stream}" > "${merged}"; then
        echo "오류: --settings 병합에 실패했습니다. 보호 설정 (permissions·hooks) 이 빠진 채 실행하지 않습니다." >&2
        rm -f "${stream}" "${merged}"
        return 1
    fi

    rm -f "${stream}"
    printf '%s\n' "${merged}"
}

REAL_CLAUDE="$(find_real_claude)"

if [[ -z "${REAL_CLAUDE}" || ! -x "${REAL_CLAUDE}" ]]; then
    echo "실제 claude 바이너리를 찾을 수 없습니다 (래퍼 자신을 제외한 PATH 를 탐색했습니다)" >&2
    exit 127
fi

use_deepseek=0
if [[ "${CLAUDE_USE_DEEPSEEK:-0}" == "1" || -f "${SWITCH_FILE}" ]]; then
    use_deepseek=1
fi

if [[ "${CLAUDE_USE_DEEPSEEK:-}" == "0" || "${use_deepseek}" -eq 0 ]]; then
    exec "${REAL_CLAUDE}" "$@"
fi

# 하위 명령 · 도움말 · 버전은 그대로 통과 (plugin update, auth, mcp 등 보호)
if [[ $# -gt 0 ]]; then
    case "$1" in
        accept-program|agents|attach|auth|auto-mode|config|doctor|gateway|import|install|logs|mcp|plugin|plugins|purge|respawn|rm|setup-token|stop|kill|ultrareview|update|upgrade|-v|--version|-h|--help)
            exec "${REAL_CLAUDE}" "$@"
            ;;
    esac
fi

# 예약 메일 발송 (scripts/send-mail.sh — claude.ai Gmail 커넥터) 은 그대로 원본 통과
for arg in "$@"; do
    case "${arg}" in
        *mcp__claude_ai_Gmail*)
            exec "${REAL_CLAUDE}" "$@"
            ;;
        --)
            break
            ;;
    esac
done

if [[ ! -f "${DEEPSEEK_SETTINGS}" ]]; then
    echo "경고: ${DEEPSEEK_SETTINGS} 가 없어 원래 Claude 로 실행합니다" >&2
    exec "${REAL_CLAUDE}" "$@"
fi

# API 키는 macOS 키체인에만 둔다 — deepseek.json 의 apiKeyHelper 가 Claude Code 안에서 키체인을 읽는다.
# 키를 환경 변수로 넘기면 restart-sessions 가 ANTHROPIC_* 를 다시 열 명령 · 계획 파일에 옮겨 적어 키가 샌다
if jq -e '.env.ANTHROPIC_AUTH_TOKEN // empty | length > 0' "${DEEPSEEK_SETTINGS}" >/dev/null 2>&1; then
    echo "오류: ${DEEPSEEK_SETTINGS} 에 API 키가 평문으로 남아 있습니다." >&2
    echo "  'ds set-key' 로 키를 키체인에 다시 넣어 주세요 (설정 파일의 키는 지워집니다)." >&2
    exit 1
fi

if ! security find-generic-password -s "${KEYCHAIN_SERVICE}" >/dev/null 2>&1; then
    echo "오류: macOS 키체인에 DeepSeek API 키 (서비스 이름 ${KEYCHAIN_SERVICE}) 가 없습니다." >&2
    echo "  'ds set-key' 로 키를 넣어 주세요. 키체인이 잠겨 있으면 잠금을 푼 뒤 다시 실행해 주세요." >&2
    exit 1
fi

if ! jq -e '.apiKeyHelper // empty | length > 0' "${DEEPSEEK_SETTINGS}" >/dev/null 2>&1; then
    echo "오류: ${DEEPSEEK_SETTINGS} 에 apiKeyHelper 가 없어 키체인의 키를 쓸 수 없습니다." >&2
    echo "  'ds set-key' 로 설정 파일을 다시 만들어 주세요." >&2
    exit 1
fi

# exec 뒤에는 파일을 지울 수 없으므로 하루 지난 병합 파일만 치운다
find "${TMPDIR:-/tmp}" -maxdepth 1 -name 'claude-deepseek-settings.*' -mtime +1 -delete 2>/dev/null || true

# 호출자의 --settings 를 빼내고 (병합해서 맨 앞 --settings 하나로 다시 넣는다), 자식 세션 (spawn.sh) 등이
# --model fable 을 넘기면 DeepSeek 이 모르는 모델이므로 opus 로 치환 (opus 가 가리킬 실제 모델은 deepseek.json 의 매핑을 따른다)
args=("$@")
caller_settings=()
final_args=()
expect_model_val=0
past_double_dash=0
index=0

while [[ ${index} -lt ${#args[@]} ]]; do
    arg="${args[index]}"
    index=$((index + 1))

    if [[ "${past_double_dash}" -eq 1 ]]; then
        final_args+=("${arg}")
        continue
    fi

    if [[ "${expect_model_val}" -eq 1 ]]; then
        if [[ "${arg}" == *fable* ]]; then
            final_args+=("opus")
        else
            final_args+=("${arg}")
        fi
        expect_model_val=0
        continue
    fi

    case "${arg}" in
        --)
            past_double_dash=1
            final_args+=("${arg}")
            ;;
        --settings)
            if [[ ${index} -lt ${#args[@]} ]]; then
                caller_settings+=("${args[index]}")
                index=$((index + 1))
            else
                echo "오류: --settings 뒤에 값이 없습니다" >&2
                exit 1
            fi
            ;;
        --settings=*)
            caller_settings+=("${arg#--settings=}")
            ;;
        --model)
            expect_model_val=1
            final_args+=("${arg}")
            ;;
        --model=*fable*)
            final_args+=("--model=opus")
            ;;
        *)
            final_args+=("${arg}")
            ;;
    esac
done

if [[ ${#caller_settings[@]} -eq 0 ]]; then
    settings_arg="${DEEPSEEK_SETTINGS}"
else
    settings_arg="$(merge_settings ${caller_settings[@]+"${caller_settings[@]}"})" || exit 1
fi

# --settings 는 프로그램 이름 바로 뒤에 한 번만 — subcommand 뒤로 가면 `unknown option '--settings'` 가 난다
exec "${REAL_CLAUDE}" --settings "${settings_arg}" ${final_args[@]+"${final_args[@]}"}

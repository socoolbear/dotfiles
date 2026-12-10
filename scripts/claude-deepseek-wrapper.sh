#!/usr/bin/env bash
# Claude Code DeepSeek 전환 래퍼 (dotfiles: scripts/claude-deepseek-wrapper.sh)
# ~/.local/state/claude/use-deepseek 스위치 파일이 있거나 CLAUDE_USE_DEEPSEEK=1 이면
# --settings ~/.config/claude/deepseek.json 을 덧붙여 메인 · 자식 세션 모두 DeepSeek API 로 연결한다.
# 되돌리기: ds off
# 완전 제거: claude/deepseek.md 「완전 제거」 참고
set -euo pipefail

SWITCH_FILE="${XDG_STATE_HOME:-${HOME}/.local/state}/claude/use-deepseek"
DEEPSEEK_SETTINGS="${XDG_CONFIG_HOME:-${HOME}/.config}/claude/deepseek.json"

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

if grep -q '"<DEEPSEEK_API_KEY>"' "${DEEPSEEK_SETTINGS}" 2>/dev/null; then
    echo "오류: ${DEEPSEEK_SETTINGS} 에 DeepSeek API 키가 아직 설정되지 않았습니다." >&2
    echo "  'ds set-key' 로 키를 입력하거나, 파일을 직접 편집해 주세요." >&2
    exit 1
fi

# 자식 세션 (spawn.sh) 등이 --model fable 을 넘기면 DeepSeek 이 모르는 모델이므로 opus (→ deepseek-v4-pro[1m]) 로 치환
# --settings 는 첫 지시(--) 앞에 넣어 옵션으로 인식되고, 이전 --settings 보다 뒤에 오게 한다
before_args=()
after_args=()
expect_model_val=0
past_double_dash=0

for arg in "$@"; do
    if [[ "${past_double_dash}" -eq 1 ]]; then
        after_args+=("${arg}")
        continue
    fi
    if [[ "${expect_model_val}" -eq 1 ]]; then
        if [[ "${arg}" == *fable* ]]; then
            before_args+=("opus")
        else
            before_args+=("${arg}")
        fi
        expect_model_val=0
        continue
    fi
    case "${arg}" in
        --)
            past_double_dash=1
            after_args+=("${arg}")
            ;;
        --model)
            expect_model_val=1
            before_args+=("${arg}")
            ;;
        --model=*fable*)
            before_args+=("--model=opus")
            ;;
        *)
            before_args+=("${arg}")
            ;;
    esac
done

exec "${REAL_CLAUDE}" ${before_args[@]+"${before_args[@]}"} --settings "${DEEPSEEK_SETTINGS}" ${after_args[@]+"${after_args[@]}"}

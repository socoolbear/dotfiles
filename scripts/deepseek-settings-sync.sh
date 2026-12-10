#!/usr/bin/env bash
#
# make sync 가 부른다 — DeepSeek 모델 매핑을 저장소 값으로 맞춘다.
#
# 매핑 값의 소유자는 이 스크립트다. 장비의 ~/.config/claude/deepseek.json 에서 매핑 키만 다시 쓰고
# API 키·엔드포인트·타임아웃 등 다른 값은 그대로 둔다. 바뀐 것이 없으면 아무것도 출력하지 않는다.
#
# deepseek.json 이 없으면 (DeepSeek 를 안 쓰는 장비) 조용히 건너뛴다.
# jq 가 없으면 안내 한 줄을 출력하고 넘어간다 (make sync 를 실패시키지 않는다).

set -euo pipefail

readonly SETTINGS="${XDG_CONFIG_HOME:-${HOME}/.config}/claude/deepseek.json"

syncMapping() {
  local tmp

  tmp="$(mktemp "${SETTINGS}.tmp.XXXXXX")"
  chmod 600 "${tmp}"

  if ! jq '
    .model = "deepseek-flash[1m]"
    | .env.ANTHROPIC_MODEL = "deepseek-flash[1m]"
    | .env.ANTHROPIC_DEFAULT_OPUS_MODEL = "deepseek-flash[1m]"
    | .env.ANTHROPIC_DEFAULT_SONNET_MODEL = "deepseek-flash[1m]"
    | .env.ANTHROPIC_DEFAULT_HAIKU_MODEL = "deepseek-flash"
    | .env.CLAUDE_CODE_SUBAGENT_MODEL = "deepseek-flash"
  ' "${SETTINGS}" >"${tmp}"; then
    rm -f "${tmp}"
    echo "==> deepseek.json 을 읽지 못해 DeepSeek 모델 매핑 적용을 건너뜁니다 (${SETTINGS})"
    return 0
  fi

  if cmp -s "${tmp}" "${SETTINGS}"; then
    rm -f "${tmp}"
    return 0
  fi

  mv -f "${tmp}" "${SETTINGS}"
  chmod 600 "${SETTINGS}"
  echo "==> DeepSeek 모델 매핑 적용 (전부 deepseek-flash)"
}

main() {
  if [[ ! -f "${SETTINGS}" ]]; then
    return 0
  fi

  if ! command -v jq >/dev/null 2>&1; then
    echo "==> jq 가 없어 DeepSeek 모델 매핑 적용을 건너뜁니다 — jq 설치 뒤 make sync 를 다시 실행하세요"
    return 0
  fi

  syncMapping
}

main "$@"

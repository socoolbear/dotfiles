#!/usr/bin/env bash
set -euo pipefail

input=$(cat)

# 변수 초기화 (set -u 대응)
model="" used_pct="" vim_mode="" cost_usd="" duration_ms=""
lines_added="" lines_removed="" total_in="" total_out=""
cache_read="" input_tokens="" exceeds_200k="" agent_name=""
current_dir="" project_dir=""

# 단일 jq 호출로 모든 필드 추출
eval "$(echo "${input}" | jq -r '
  @sh "model=\(.model.display_name // empty)",
  @sh "used_pct=\(.context_window.used_percentage // empty)",
  @sh "vim_mode=\(.vim.mode // empty)",
  @sh "cost_usd=\(.cost.total_cost_usd // empty)",
  @sh "duration_ms=\(.cost.total_duration_ms // empty)",
  @sh "lines_added=\(.cost.total_lines_added // empty)",
  @sh "lines_removed=\(.cost.total_lines_removed // empty)",
  @sh "total_in=\(.context_window.total_input_tokens // empty)",
  @sh "total_out=\(.context_window.total_output_tokens // empty)",
  @sh "cache_read=\(.context_window.current_usage.cache_read_input_tokens // empty)",
  @sh "input_tokens=\(.context_window.current_usage.input_tokens // empty)",
  @sh "exceeds_200k=\(.exceeds_200k_tokens // empty)",
  @sh "agent_name=\(.agent.name // empty)",
  @sh "current_dir=\(.workspace.current_dir // .cwd // empty)",
  @sh "project_dir=\(.workspace.project_dir // empty)"
')"

# --- ANSI 색상 ---
RESET=$'\033[0m'
RED=$'\033[31m'
GREEN=$'\033[32m'
YELLOW=$'\033[33m'
CYAN=$'\033[36m'
MAGENTA=$'\033[35m'

# --- 헬퍼 함수 ---

# 토큰 K/M 축약: 1500 → 1.5k, 1500000 → 1.5M
format_tokens() {
  local n="${1:-0}"

  if [[ "${n}" -ge 1000000 ]]; then
    awk "BEGIN { printf \"%.1fM\", ${n} / 1000000 }"
  elif [[ "${n}" -ge 1000 ]]; then
    awk "BEGIN { printf \"%.1fk\", ${n} / 1000 }"
  else
    echo "${n}"
  fi
}

# ms → 시간 표시: 60000 → 1m, 3600000 → 1h0m
format_duration() {
  local ms="${1:-0}"
  local total_sec=$(( ms / 1000 ))
  local hours=$(( total_sec / 3600 ))
  local mins=$(( (total_sec % 3600) / 60 ))

  if [[ "${hours}" -gt 0 ]]; then
    echo "${hours}h${mins}m"
  else
    echo "${mins}m"
  fi
}

# 프로그레스 바: 45 → [████░░░░░░] (10칸)
progress_bar() {
  local pct="${1:-0}"
  local pct_int=${pct%.*}
  local filled=$(( pct_int / 10 ))
  local empty=$(( 10 - filled ))
  local bar=""

  for (( i = 0; i < filled; i++ )); do
    bar+="█"
  done

  for (( i = 0; i < empty; i++ )); do
    bar+="░"
  done

  echo "[${bar}]"
}

# --- 각 요소 렌더링 ---
parts=()

# 1. 세션 건강 인디케이터
health="🟢"
if [[ -n "${cost_usd}" ]]; then
  cost_int=$(awk "BEGIN { printf \"%d\", ${cost_usd} }")

  if [[ "${cost_int}" -ge 5 ]]; then
    health="🔴"
  elif [[ "${cost_int}" -ge 2 ]]; then
    health="🟡"
  fi
fi

if [[ -n "${duration_ms}" ]]; then
  dur_min=$(( duration_ms / 60000 ))

  if [[ "${dur_min}" -ge 120 ]]; then
    health="🔴"
  elif [[ "${dur_min}" -ge 60 && "${health}" != "🔴" ]]; then
    health="🟡"
  fi
fi

if [[ -n "${used_pct}" ]]; then
  ctx_int=${used_pct%.*}

  if [[ "${ctx_int}" -ge 85 ]]; then
    health="🔴"
  elif [[ "${ctx_int}" -ge 70 && "${health}" != "🔴" ]]; then
    health="🟡"
  fi
fi

parts+=("${health}")

# 2. 200k 초과 경고
if [[ "${exceeds_200k}" == "true" ]]; then
  parts+=("${RED}[!200k]${RESET}")
fi

# 3. 컨텍스트 프로그레스 바
if [[ -n "${used_pct}" ]]; then
  ctx_int=${used_pct%.*}
  bar=$(progress_bar "${ctx_int}")

  if [[ "${ctx_int}" -ge 80 ]]; then
    ctx_color="${RED}"
  elif [[ "${ctx_int}" -ge 50 ]]; then
    ctx_color="${YELLOW}"
  else
    ctx_color="${GREEN}"
  fi

  parts+=("${ctx_color}${bar}${ctx_int}%${RESET}")
fi

# 4. 세션 비용
if [[ -n "${cost_usd}" ]]; then
  cost_fmt=$(awk "BEGIN { printf \"%.2f\", ${cost_usd} }")
  parts+=("\$${cost_fmt}")
fi

# 5. 시간당 비용 (duration 60초 이상일 때만)
if [[ -n "${cost_usd}" && -n "${duration_ms}" ]]; then
  if [[ "${duration_ms}" -ge 60000 ]]; then
    hourly=$(awk "BEGIN { printf \"%.0f\", ${cost_usd} / (${duration_ms} / 3600000) }")
    parts+=("(\$${hourly}/h)")
  fi
fi

# 6. 현재 토큰 (입력: 컨텍스트 전체, 출력: 마지막 응답)
if [[ -n "${total_in}" || -n "${total_out}" ]]; then
  in_fmt=$(format_tokens "${total_in:-0}")
  out_fmt=$(format_tokens "${total_out:-0}")

  parts+=("in:${in_fmt} out:${out_fmt}")
fi

# 7. 캐시 히트율
if [[ -n "${cache_read}" && -n "${input_tokens}" ]]; then
  cache_total=$(( cache_read + input_tokens ))

  if [[ "${cache_total}" -gt 0 ]]; then
    cache_pct=$(awk "BEGIN { printf \"%.0f\", ${cache_read} / ${cache_total} * 100 }")
    parts+=("cache:${cache_pct}%")
  fi
fi

# 8. 코드 변경량
if [[ -n "${lines_added}" || -n "${lines_removed}" ]]; then
  change=""

  if [[ -n "${lines_added}" && "${lines_added}" != "0" ]]; then
    change+="${GREEN}+${lines_added}${RESET}"
  fi

  if [[ -n "${lines_removed}" && "${lines_removed}" != "0" ]]; then
    [[ -n "${change}" ]] && change+="/"
    change+="${RED}-${lines_removed}${RESET}"
  fi

  if [[ -n "${change}" ]]; then
    parts+=("${change}")
  fi
fi

# 9. 세션 경과 시간
if [[ -n "${duration_ms}" ]]; then
  dur_fmt=$(format_duration "${duration_ms}")
  parts+=("${dur_fmt}")
fi

# 10. 에이전트 이름 (agent 모드일 때만)
if [[ -n "${agent_name}" ]]; then
  parts+=("${CYAN}[${agent_name}]${RESET}")
fi

# 11. Vim 모드 (vim 활성일 때만)
if [[ -n "${vim_mode}" ]]; then
  parts+=("${MAGENTA}[${vim_mode}]${RESET}")
fi

# 12. 모델명
if [[ -n "${model}" ]]; then
  parts+=("${YELLOW}${model}${RESET}")
fi

# 12-1. DeepSeek 모드 (ds on — scripts/deepseek-toggle.sh) 가 켜져 있으면 그 표시만. Fable 쉼 · boost 보다 먼저다.
# 아니고 Fable 쉼 (fable off — scripts/fable-pause.sh) 이 켜져 있으면 끝나는 시각. 새 세션이 Opus 로 뜨는 동안임을 알린다
fable_pause_file="${CLAUDE_FABLE_PAUSE_FILE:-${XDG_STATE_HOME:-${HOME}/.local/state}/claude/fable-paused-until}"
fable_paused_until=""
deepseek_file="${XDG_STATE_HOME:-${HOME}/.local/state}/claude/use-deepseek"

if [[ -r "${fable_pause_file}" ]]; then
  { IFS= read -r fable_paused_until || true; } < "${fable_pause_file}" 2>/dev/null || true
fi

if [[ -f "${deepseek_file}" ]]; then
  parts+=("${YELLOW}DeepSeek모드${RESET}")
elif [[ "${fable_paused_until}" =~ ^[0-9]+$ ]] && (( fable_paused_until > $(date +%s) )); then
  parts+=("${YELLOW}Fable쉼~$(date -r "${fable_paused_until}" '+%H:%M')${RESET}")
else
  # 12-2. boost (boost on — scripts/boost.sh) 가 켜져 있으면 끝나는 날짜 · 시각. DeepSeek 모드와 쉼이 먼저라 둘 다 꺼져 있을 때만 보인다
  boost_file="${CLAUDE_BOOST_FILE:-${XDG_STATE_HOME:-${HOME}/.local/state}/claude/boost-until}"
  boost_until=""

  if [[ -r "${boost_file}" ]]; then
    { IFS= read -r boost_until || true; } < "${boost_file}" 2>/dev/null || true
  fi

  if [[ "${boost_until}" =~ ^[0-9]+$ ]] && (( boost_until > $(date +%s) )); then
    parts+=("${YELLOW}boost~$(date -r "${boost_until}" '+%m-%d %H:%M')${RESET}")
  fi
fi

# 13. 세션 링크 — 세션을 띄운 쪽이 넣은 STATUSLINE_LINK_URL 이 먼저고, 없으면 세션 폴더에서 위로 올라가며 처음 만난
# .statusline-link 파일의 첫 줄을 쓴다 (taskspace 가 태스크 폴더에 써 둔다). 환경 변수는 세션을 손으로 다시 열면 빠지므로
# 파일이 있어야 다시 연 세션 · 그 세션이 띄운 하위 세션에도 링크가 남는다
# 표시 문자열은 URL 의 마지막 경로 (…/browse/PROJ-123 → PROJ-123). OSC 8 하이퍼링크라 Cmd+클릭으로 연다
find_link_file() {
  local start_dir dir depth

  for start_dir in "$@"; do
    dir="${start_dir}"
    depth=0

    while [[ "${dir}" == /*/* && "${dir}" != "${HOME}" && "${depth}" -lt 8 ]]; do
      if [[ -f "${dir}/.statusline-link" ]]; then
        printf '%s' "${dir}/.statusline-link"
        return 0
      fi

      dir="${dir%/*}"
      depth=$((depth + 1))
    done
  done

  return 0
}

link_url="${STATUSLINE_LINK_URL:-}"

if [[ -z "${link_url}" ]]; then
  link_file=$(find_link_file "${current_dir}" "${project_dir}")

  if [[ -n "${link_file}" ]]; then
    IFS= read -r link_url < "${link_file}" || true
  fi

  # 파일 값은 저장소에서 오므로 http(s) 주소 꼴만 받는다 (공백 · 제어 문자가 터미널로 나가지 않게)
  if [[ ! "${link_url}" =~ ^https?://[[:graph:]]+$ ]]; then
    link_url=""
  fi
fi

if [[ -n "${link_url}" ]]; then
  link_label="${link_url%/}"
  link_label="${link_label##*/}"

  parts+=($'\033]8;;'"${link_url}"$'\033\\'"${CYAN}${link_label}${RESET}"$'\033]8;;\033\\')
fi

# --- 최종 출력 ---
# ANSI reset 으로 Claude Code dim 스타일 재정의
output=$'\033[0m'

for (( i = 0; i < ${#parts[@]}; i++ )); do
  if [[ "${i}" -gt 0 ]]; then
    output+=" "
  fi

  output+="${parts[${i}]}"
done

# 공백을 non-breaking space 로 치환
nbsp=$'\xC2\xA0'
output="${output// /${nbsp}}"

printf '%s' "${output}"

# Claude Code DeepSeek API 전환 가이드

> 작성일: 2026-12-10
> 적용 대상: 이 장비 — 스크립트·문서는 `~/.dotfiles`(공개 저장소)에서 버전 관리, 설정 json 은 로컬 전용, API 키는 macOS 키체인

---

## 1. 배경 및 설계 원칙

Anthropic Claude Max 20x 토큰이 소진된 동안 **메인 세션(`cc`·`cct`), 내장 서브에이전트, `sessions:child-session` 자식 세션까지 모두 DeepSeek API로 전환**하고, 토큰이 초기화되면 **명령 한 번으로 즉시 원복**하기 위한 구성입니다.

### 기존 설정 파일을 건드리지 않은 이유
- `~/.claude/settings.json`, `~/.zshrc`, `~/.zshenv`가 모두 `~/.dotfiles` 심볼릭 링크입니다. 이 파일들은 여전히 건드리지 않습니다.
  - 링크된 설정 파일을 제자리에서 직접 수정하면 `~/.dotfiles`에 미커밋 변경이 생겨 매일 11:00 `dotfiles-auto-update`가 멈추고 메뉴 막대(`↓N`)·메일 경고가 발생합니다. 이 문제는 **링크된 설정 파일을 제자리 수정할 때만** 생기므로, 스크립트·문서를 저장소가 소유(새 파일로 추가)하는 것은 무해합니다. 이 구성은 기존 링크를 건드리지 않고 `~/.dotfiles`에 새 파일만 추가합니다.
- API 키는 파일에 두지 않고 **macOS 키체인 (서비스 이름 `claude-deepseek-api-key`)** 에만 둡니다 (2026-12-14 부터). `deepseek.json` 의 `apiKeyHelper` (`security find-generic-password -s claude-deepseek-api-key -w`) 를 Claude Code 가 실행할 때마다 불러 키를 받으므로, 키가 설정 파일 · 병합 임시 파일 · 프로세스 환경 변수 (restart-sessions 가 `ANTHROPIC_*` 를 다시 열 명령에 옮겨 적는다) 어디에도 남지 않습니다. 설정 json 은 로컬(`~/.config/claude/`)에만 둡니다.
- 주 1회 장비 점검·자동 갱신·하네스 월간 점검의 `scripts/send-mail.sh`가 `claude -p`(claude.ai Gmail 커넥터)를 호출합니다.
  - 전역 `settings.json`을 DeepSeek으로 바꾸면 예약 메일 발송이 깨집니다.
- `apiKeyHelper` + `ANTHROPIC_API_KEY=""` 오버레이는 저장된 `claude.ai` Max 20x 로그인을 지우지 않고 해당 실행만 DeepSeek 키로 전환하므로 `/logout`이 필요 없습니다.

---

## 2. 파일 위치

| 경로 | 권한 | 저장 위치 | 역할 |
|------|------|-----------|------|
| `~/.dotfiles/scripts/claude-deepseek-wrapper.sh` | `755` | `~/.dotfiles` (버전 관리) | `PATH` 앞단 래퍼 — 진짜 claude 를 `exec` 로 치환, 스위치가 켜져 있으면 호출자 `--settings` 와 deepseek 설정을 병합해 주입 |
| `~/.dotfiles/scripts/deepseek-toggle.sh` | `755` | `~/.dotfiles` (버전 관리) | DeepSeek 모드 토글·상태·프로바이더/키 설정 CLI (`ds`) |
| `~/.dotfiles/claude/deepseek.md` | `644` | `~/.dotfiles` (버전 관리) | 본 참고 문서 |
| `~/.local/bin/claude` | 심볼릭 링크 | 로컬 | `~/.dotfiles/scripts/claude-deepseek-wrapper.sh` 를 가리킴 |
| `~/.local/bin/ds` | 심볼릭 링크 | 로컬 | `~/.dotfiles/scripts/deepseek-toggle.sh` 를 가리킴 |
| `~/.config/claude/deepseek.json` | `600` | **로컬 전용 (저장소 밖)** | DeepSeek Anthropic 호환 엔드포인트, 키체인을 읽는 `apiKeyHelper`, 타임아웃, 모델 매핑 오버레이 (키 값은 없음) |
| `~/.local/state/claude/use-deepseek` | 자동 생성/삭제 | 로컬 | `ds on` 시 생성, `ds off` 시 삭제되는 스위치 파일 |

스크립트·문서는 `~/.dotfiles` 저장소에 두어 백업·버전 관리하고, `deepseek.json` 은 저장소 밖 로컬, API 키는 macOS 키체인에 둡니다. `~/.local/bin/claude`·`~/.local/bin/ds` 는 저장소 스크립트를 가리키는 심볼릭 링크입니다.

새 장비에서는 `ds set-key` (또는 `ds set-key deepseek` / `ds set-key openrouter`) 를 실행하면 API 키는 macOS 키체인에 저장되고, 프로바이더에 맞는 엔드포인트 · 모델 매핑 · `apiKeyHelper` 로 `~/.config/claude/deepseek.json` (권한 `600`) 이 자동 생성·갱신됩니다. 예전처럼 `env.ANTHROPIC_AUTH_TOKEN` 에 키가 남은 파일은 `ds set-key` 를 다시 실행하면 키가 지워집니다.

---

## 3. 동작 원리

1. **메인·자식 세션 일괄 적용**
   - 이 장비의 `PATH`에서 `~/.local/bin`이 다른 claude 설치 위치보다 앞에 있으므로, 대화형 `cc`·`cct`뿐 아니라 `sessions:child-session`의 `spawn.sh`가 새 tmux pane/Herdr 터미널에서 실행하는 `claude`도 자동으로 `~/.local/bin/claude`를 거칩니다.
   - 스위치 파일(`~/.local/state/claude/use-deepseek`)이 있거나 `CLAUDE_USE_DEEPSEEK=1`이면 **호출자가 준 `--settings` 값들(인라인 JSON·파일 경로)과 `~/.config/claude/deepseek.json` 을 jq 로 재귀 병합**해 하나의 `--settings` 로 **프로그램 이름 바로 뒤에** 넘깁니다. 호출자의 `permissions`·`hooks` (예: 봇의 비밀 파일 deny) 가 살아남고 DeepSeek 의 `env`·`model` 이 얹힙니다 — 키가 겹치면 deepseek 우선. 병합 결과는 argv 에 넣지 않고 `mktemp` 파일(`600`) 로 넘깁니다 (어댑터 오류 로그가 argv 를 그대로 찍어 API 토큰이 샐 수 있음). 호출자 `--settings` 가 없으면 `deepseek.json` 경로 하나만 넘기고, 병합이 실패하면 보호 설정 없이 실행하지 않고 오류로 끝냅니다. 첫 지시(`--`) 뒤 인자는 건드리지 않습니다.
   - 래퍼는 `command -v` 재귀를 피하기 위해 자기 자신(`~/.local/bin/claude`)이 있는 디렉토리를 제외한 `PATH`에서 진짜 claude 를 먼저 찾고, 못 찾으면 `/opt/homebrew/bin`·`/usr/local/bin`·`/usr/bin` 순서로 확인해 `exec` 로 치환합니다 (`/opt/homebrew/bin` 하드코딩 제거 — x86 Mac 은 `/usr/local/bin`). `exec` 치환이므로 `spawn.sh`의 부모 PID 탐색(`find_parent_claude_pid`)과 권한 플래그 상속이 그대로 동작합니다.

2. **모델 매핑 및 `--model fable` 자동 치환**
   - `deepseek.json` 매핑:

     | Claude 별칭 / 용도 | DeepSeek 공식 | OpenRouter |
     |--------------------|---------------|------------|
     | 기본 (`model` · `ANTHROPIC_MODEL` — `claude -p` · SDK) | `deepseek-flash[1m]` | `deepseek/deepseek-v4.1-flash-1017[1m]` |
     | `opus` (`ANTHROPIC_DEFAULT_OPUS_MODEL` — 메인 `cc`·`cct` · 하위 세션 · 깊은 조사) | `deepseek-flash[1m]` | `deepseek/deepseek-v4.1-flash-1017[1m]` |
     | `fable` (자식 세션 등이 `--model fable` 전달 시) | 래퍼가 `opus`로 자동 치환 → `deepseek-flash[1m]` | `deepseek/deepseek-v4.1-flash-1017[1m]` |
     | `sonnet` (`ANTHROPIC_DEFAULT_SONNET_MODEL`) | `deepseek-flash[1m]` | `deepseek/deepseek-v4.1-flash-1017[1m]` |
     | `haiku` (`ANTHROPIC_DEFAULT_HAIKU_MODEL`) | `deepseek-flash` | `deepseek/deepseek-v4.1-flash-1017` |
     | 내장 서브에이전트 (`CLAUDE_CODE_SUBAGENT_MODEL`) | `deepseek-flash` | `deepseek/deepseek-v4.1-flash-1017` |

     `deepseek-v4-pro` 는 기본 매핑에서 빠진다 (느려서) — 쓰려면 `deepseek.json` 의 `opus` 값을 바꾸거나 `scripts/deepseek-toggle.sh` 기본값을 고친다. 깊은 사고는 `fable` → `agy -p`(Gemini) 로 나간다.

3. **예외 통과 및 호환성 설정**
   - **Tool Search 비활성화 (`ENABLE_TOOL_SEARCH: "false"`)**: Claude Code 2.1.286+의 Tool Search는 `tool_definition` 블록을 보내는데, DeepSeek Anthropic 호환 API는 `tool_reference`만 인식해 `422 unknown variant tool_definition` 오류가 납니다. `deepseek.json`에서 이를 꺼서 도구를 처음부터 직접 로드하도록 설정했습니다.
   - **하위 명령·버전·도움말** (`auth`, `plugin`, `plugins`, `mcp`, `doctor`, `update`, `upgrade`, `-v`, `-h` 등): DeepSeek 설정을 붙이지 않고 원본 `claude`로 그대로 통과 → 매일 자동 플러그인 갱신·인증 확인 무영향.
   - **예약 메일 발송** (`scripts/send-mail.sh`의 `mcp__claude_ai_Gmail` 포함 호출): 그대로 원본 `claude` 통과 → 장비 점검·자동 갱신·하네스 월간 점검 메일 발송 무영향.
   - **API 키 가드**: 키체인에 키가 없거나 (잠김 포함), `deepseek.json` 에 `apiKeyHelper` 가 없거나, 평문 `ANTHROPIC_AUTH_TOKEN` 이 남아 있으면 실행 전 안내 메시지를 출력하고 종료합니다.

4. **하네스 분기** — 스위치(`~/.local/state/claude/use-deepseek`)가 켜져 있으면 workstyle `core.md` 의 모델 이름을 아래로 읽는다: `fable` → `agy -p '<프롬프트>'`(Gemini 4 Neon, DeepSeek 이 fable 을 모른다), 그 밖(`opus` · `sonnet` · `haiku` · 서브에이전트 기본) → 모두 `deepseek-flash`, `fable off/on`(Fable 쉼) → 무효. `boost` 도 적용되지 않는다 (`boost` 상태와 status line 의 `DeepSeek모드` 표시에 드러난다).

---

## 4. 사용법

### 최초 1회: 프로바이더 · API 키 등록 및 켜기
```zsh
# 1. 프로바이더 선택 (1: DeepSeek 공식 / 2: OpenRouter) + API 키 안전 입력
#    deepseek.json 이 없어도 자동 생성되며, 권한 600 유지 · 셸/atuin 히스토리에 남지 않음
ds set-key
# 인자로 바로 지정도 가능: ds set-key deepseek | ds set-key openrouter

# 2. DeepSeek 모드 켜기 (메인 + 자식 세션 모두 적용)
ds on

# (이미 열려 있던 셸에서 경로 캐시 갱신이 필요할 때)
rehash
```

### 상태 확인 및 실행
```zsh
ds status
```
평소처럼 `cc` 또는 `cct`를 실행한 뒤, 세션 안에서 `/status`를 입력해 아래를 확인합니다.
- API Base URL: `https://api.deepseek.com/anthropic` (DeepSeek 공식) 또는 `https://openrouter.ai/api` (OpenRouter)
- 인증: `apiKeyHelper` (macOS 키체인)

### 단발성 실행 (`ds off` 상태에서 한 번만 쓰기)
```zsh
CLAUDE_USE_DEEPSEEK=1 cc
```
반대로 `ds on` 상태에서 한 번만 원래 Claude를 쓰려면:
```zsh
CLAUDE_USE_DEEPSEEK=0 cc
```

---

## 5. 토큰 초기화 후 복귀 및 완전 제거

### 즉시 복귀 (토큰 리셋 시)
```zsh
ds off
```
실행 즉시 메인(`cc`·`cct`)과 자식 세션 모두 원래 Max 20x 계정으로 돌아옵니다.

### 완전 제거 (이 구성 자체를 치울 때)
```zsh
rm -f ~/.local/bin/claude ~/.local/bin/ds ~/.config/claude/deepseek.json ~/.local/state/claude/use-deepseek
security delete-generic-password -s claude-deepseek-api-key
git -C ~/.dotfiles rm scripts/claude-deepseek-wrapper.sh scripts/deepseek-toggle.sh claude/deepseek.md
rehash
```
`~/.claude/settings.json`, `~/.zshrc` 등 기존 설정 링크는 수정하지 않았으므로, 위 파일들을 지우고 저장소에서 스크립트·문서를 삭제해 커밋하면 세팅 전 상태로 완전히 돌아갑니다.

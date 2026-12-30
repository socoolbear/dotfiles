# 프로젝트 구조 및 심볼릭 링크 매핑

## 디렉토리 개요

| 디렉토리 | 설명 | 대상 경로 | 자동 링크 |
|----------|------|-----------|-----------|
| `zsh/` | Zsh 설정 (oh-my-zsh) · 인증 갱신 묶음 (`auth-refresh`) 일반 틀 | `~/.zshrc`, `~/.zshenv`, `~/.config/zsh/auth-refresh.zsh` | ✅ |
| `vim/` | Vim/GVim 설정 | `~/.vimrc`, `~/.gvimrc` | ✅ |
| `idea/` | IdeaVim (JetBrains IDE) | `~/.ideavimrc` | ✅ |
| `tmux/` | Tmux 설정 (oh-my-tmux) | `~/.config/tmux/` | ✅ |
| `ghostty/` | Ghostty 터미널 | `~/.config/ghostty/` | ✅ |
| `karabiner/` | 키보드 리맵핑 | `~/.config/karabiner/` | ✅ |
| `swiftbar/` | SwiftBar 메뉴바 플러그인 (잠자기 방지 토글 · 자동 갱신 · 하네스 점검을 한 항목으로 — 점검이 꺼진 장비에서는 켜기만) | `~/.swiftbar-plugins/` | ✅ |
| `claude/` | Claude Code 글로벌 설정 | `~/.claude/` | ✅ (부분) |
| `mise/` | mise 글로벌 도구 매니페스트 (node, go 등) | `~/.config/mise/config.toml` | ✅ |
| `atuin/` | atuin 셸 기록 검색 설정 (기본값과 다른 것만) | `~/.config/atuin/config.toml` | ✅ |
| `npm/` | 글로벌 NPM 패키지 매니페스트 (`make npm` 이 사용) | — | ❌ (repo 내부 참조) |
| `git/` | Git 설정 (alias / delta / include) | `~/.gitconfig`, `~/.gitignore_global` | ✅ |
| `launchd/` | launchd 예약 작업의 틀 (Homebrew 예약 갱신 · 주 1회 장비 점검 · 자동 갱신 · 1시간마다 새 업데이트 확인 · 하네스 점검 · 1시간마다 키체인 비밀값 사본 정리와 만료 임박 알림) | `~/Library/LaunchAgents/` 에 생성 *(심링크 아님 — `make sync` 가 `@HOME@` 을 채워 만든다, `docs/architecture.md` 「launchd 예약 작업 등록」)* | ✅ (생성) |
| `scripts/` | Makefile / launchd / MCP 설정이 호출하는 유틸 스크립트, 손으로 돌리는 도구 (`harness-rebuild` 부트스트랩 · `cc-safety-net-policy.sh` · `harness-post-checks.sh` · `workspace-refresh.sh` · `claude-usage-scan.py` — Claude 사용량 집계 참고 도구, 주기·정책 검사 아님), 스크립트 시험 (`tests/` — `make test` 와 CI `check.yml` 이 돌린다, 가짜 명령으로만 돈다) | `~/.local/bin/` (일부) | ✅ (부분) |
| `mcp/` | MCP 서버 설정 파일 (dbhub 읽기 전용 설정) | `~/.config/dbhub/` | ✅ |
| `macos/` | macOS 시스템 기본값 스크립트 (`defaults.sh`, `make macos` 가 실행) | — | ❌ (스크립트 직접 실행) |
| `docs/` | 저장소 문서 (목록은 `AGENTS.md` 상세 가이드 표) | — | ❌ (문서 전용) |
| `.claude/` | 프로젝트 로컬 Claude 설정 | 로컬 전용 | — |
| `.github/` | GitHub Actions — 저장소 점검 (`check.yml` 이 `doctor.sh --repo-only` 와 스크립트 시험 `scripts/tests/*.test.sh` 를 push · PR · 주 1회 실행) | — | ❌ (GitHub 가 실행) |

## 심볼릭 링크 매핑 — 단일 파일

| Source | Target |
|--------|--------|
| `zsh/zshrc` | `~/.zshrc` |
| `zsh/zshenv` | `~/.zshenv` |
| `zsh/auth-refresh.zsh` | `~/.config/zsh/auth-refresh.zsh` *(아침 인증 묶음 일반 틀 — 장비별 URL · 별칭은 저장소 밖 `~/.config/zsh/auth-refresh.local.zsh`, `docs/auth-refresh.md`)* |
| `vim/vimrc` | `~/.vimrc` |
| `vim/gvimrc` | `~/.gvimrc` |
| `idea/ideavimrc` | `~/.ideavimrc` |
| `git/gitconfig` | `~/.gitconfig` |
| `git/gitignore_global` | `~/.gitignore_global` |
| `tmux/tmux.conf.local` | `~/.config/tmux/tmux.conf.local` |
| `claude/settings.json` | `~/.claude/settings.json` |
| `mise/config.toml` | `~/.config/mise/config.toml` |
| `atuin/config.toml` | `~/.config/atuin/config.toml` |
| `scripts/brew-scheduled-update.sh` | `~/.local/bin/brew-scheduled-update` |
| `scripts/machine-check-scheduled.sh` | `~/.local/bin/dotfiles-machine-check` *(주 1회 장비 점검 — launchd 가 부른다. `machine.sh` · `doctor.sh --device-only` · 설치된 `harness-rebuild analyze` 진단을 돌려 `~/.local/state/dotfiles-machine-check/` 에 보고서를 남긴다)* |
| `scripts/dotfiles-auto-update.sh` | `~/.local/bin/dotfiles-auto-update` *(매일 자동 갱신 — launchd 와 메뉴 막대의 "지금 업데이트" 가 부른다. `--check` 는 받지 않고 새 업데이트가 있는지만 보며 launchd 가 1시간마다 부른다)* |
| `scripts/harness-check.sh` | `~/.local/bin/harness-check` *(하네스 점검 — launchd 가 평일마다 부르고 켠 장비에서만 정한 주기마다 돈다. 옆의 `harness-check.py` 를 보조로 쓰고 `~/.local/state/harness-check/` 에 보고서를 남긴다)* |
| `scripts/sleepguard-toggle.sh` | `~/.local/bin/sleepguard` |
| `scripts/fable-pause.sh` | `~/.local/bin/fable` (Fable 쉼 스위치 — `fable off [기간]` · `on` · `status`) |
| `scripts/boost.sh` | `~/.local/bin/boost` (boost 스위치 — `boost on [기한]` · `off` · `status`) |
| `scripts/mcp-lazy.mjs` | `~/.local/bin/mcp-lazy` *(지연 시작 MCP 프록시 — `op://` 참조를 쓰는 아래 `mcp-secret-env` 가 거친다)* |
| `scripts/mcp-secret-env.sh` | `~/.local/bin/mcp-secret-env` *(비밀 값을 1Password · 키체인에서 꺼내 환경 변수 하나로 넘기고 MCP 서버를 실행 — 시험 DB MCP 와 운영 조회용 PostgreSQL · MySQL MCP 가 쓴다. 1Password 에서 꺼낸 값은 키체인에 7일 보관해 사본이 있는 동안 승인 창을 띄우지 않고 (동시에 꺼내도 `op` 호출은 `lockf` 잠금으로 한 줄로 세워 창이 겹치지 않음, 값은 base64 로 보관), 지난 사본은 launchd 가 1시간마다 `--sweep` 으로 지우며 미리 갱신 대상의 만료가 24시간 안이면 하루 한 번 알린다. `--run` 은 명령줄 스크립트용 (지연 시작 프록시 없이 바로 실행), `--warm` 은 미리 갱신 (`1p-warmup` 이 부름), `--status` 는 남은 보관 시간 — `docs/secrets.md`)* |
| `mcp/dbhub-pg-readonly.toml` | `~/.config/dbhub/pg-readonly.toml` *(dbhub PostgreSQL MCP 의 읽기 전용 설정 — 접속 정보는 `~/.claude.json` 의 env 로 받는다)* |
| `mcp/dbhub-mysql-readonly.toml` | `~/.config/dbhub/mysql-readonly.toml` *(dbhub MySQL MCP 의 읽기 전용 설정 — 운영 조회용 MySQL MCP 가 쓴다. 접속 정보는 `~/.claude.json` 의 env 로 받는다)* |

> `launchd/*.plist` 는 링크하지 않고 `make sync` (`scripts/launchd-agents.sh`) 가 `~/Library/LaunchAgents/` 에 같은 이름으로 만든다.
>
> 전역 규칙 · 슬래시 명령 · 스킬 · 에이전트는 dotfiles 가 링크하지 않는다 — cc-marketplace 플러그인이 싣고, 전역 규칙은 workstyle 플러그인의 세션 시작 훅이 `~/.claude/rules/workstyle/` 로 복사한다. 옛 하네스가 걸던 `~/.claude/CLAUDE.md` · `~/.claude/docs` · `~/.codex/AGENTS.md` 링크는 dotfiles · 옛 규칙 폴더를 가리킬 때만, `~/.codex/AGENTS.override.md` 는 옛 sync 의 표시가 있을 때만 `make sync` 가 지운다.

## 심볼릭 링크 매핑 — 디렉토리

| Source | Target |
|--------|--------|
| `ghostty/` | `~/.config/ghostty/` |
| `karabiner/` | `~/.config/karabiner/` |
| `swiftbar/` | `~/.swiftbar-plugins/` |
| `claude/scripts/` | `~/.claude/scripts/` |
| `alfred/workflows/*/` | `~/Library/Application Support/Alfred/Alfred.alfredpreferences/workflows/<name>` *(와일드카드 자동 발견, 디렉토리 단위)* |

> `claude/mods/*/` (Claude Code mod) 는 링크하지 않고 `claude/settings.json` 의 `env.CLAUDE_CODE_PLUGIN_DIRS` 가 저장소 경로를 직접 가리킵니다 (tmux 로 바로 띄운 세션처럼 zshrc 를 거치지 않는 세션에도 적용).
>
> `alfred/workflows/*/` 는 Makefile 의 `ALFRED_WORKFLOWS` 와일드카드가 자동 발견합니다. Alfred 환경설정 폴더가 없으면 (미설치) 건너뛰고, 새로 만든 링크는 Alfred 가 켜져 있을 때 `reload workflow` 로 즉시 등록합니다.

## Git 설정과 호스트 로컬 설정

`git/gitconfig` 는 `[include] path = ~/.gitconfig_local` 을 가지고 있습니다. 호스트별 `user.email`, `includeIf` 등은 `~/.gitconfig_local` (저장소 외부) 에 두면 자동 로드됩니다.

기존 `~/.gitconfig` 가 실파일인 채로 `make sync` 를 실행하면 안전장치가 발동해 마이그레이션 안내 후 중단합니다:

```bash
mv ~/.gitconfig ~/.gitconfig_local
make sync
```

## .claude 디렉토리 구조 (프로젝트 로컬)

```
.claude/
├── plan/                   # 작업 계획서 (claude/settings.json 의 plansDirectory, 계획 모드에서 자동 생성)
├── skills/                 # 프로젝트 로컬 skill (dotfiles-doctor)
└── settings.local.json     # 프로젝트 로컬 설정 (gitignore)
```

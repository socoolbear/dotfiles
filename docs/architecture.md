# 아키텍처

## Makefile 기반 관리

- **단일 파일**: `[ -L ... ] || ln -sf` 패턴으로 멱등 심볼릭 링크
- **디렉토리**: `rm -rf` 후 `ln -sf` 패턴으로 전체 교체
- **프레임워크**: oh-my-zsh, oh-my-tmux 자동 설치
- **launchd 예약 작업**: 심링크가 아니라 생성 — 아래 「launchd 예약 작업 등록」

## launchd 예약 작업 등록 (생성 · 자동 정리)

`launchd/*.plist` 는 **틀**입니다. `make sync` 가 부르는 `scripts/launchd-agents.sh sync` 가 틀의 `@HOME@` 을 그 장비의 홈 경로로 채워 `~/Library/LaunchAgents/` 에 plist 를 만들고, 내용이 바뀌었으면 `bootout` → `bootstrap` 으로 다시 겁니다 (내용이 같으면 파일을 다시 쓰지 않고, 걸려 있지 않을 때만 겁니다 — 멱등). `launchd/` 에 있는 틀이 곧 등록 목록입니다.

- **왜 생성인가** — 시스템 설정 > 일반 > 로그인 항목 및 확장 프로그램 의 백그라운드 항목 이름은 plist 가 실행하는 파일 (`ProgramArguments` 첫 칸) 의 끝 이름입니다 (`sfltool dumpbtm` 의 `Name` · `Executable Path` 로 확인, 심링크는 풀지 않음). plist 는 `$HOME` 을 풀지 못해 예전에는 `/bin/bash -c 'exec "$HOME/.local/bin/…"'` 를 거쳤고, 그래서 셋 다 "bash" 로 떴습니다. 지금은 `~/.local/bin/<작업 이름>` 을 직접 불러 `brew-scheduled-update` · `dotfiles-machine-check` · `dotfiles-auto-update` (매일의 갱신과 1시간마다의 새 업데이트 확인이 같은 이름) · `harness-check` · `mcp-secret-env` (키체인 비밀값 사본 정리 · 만료 임박 알림 — `docs/secrets.md` 「1Password 인증 창 줄이기」) 로 뜹니다. 저장소에는 틀만 있고 절대 경로가 든 plist 는 장비에만 있습니다
- **표식** — 만든 plist 의 둘째 줄에 `<!-- dotfiles-generated: … -->` 주석을 넣습니다. 자동 정리 · `make clean` 은 이 표식이 있거나 이 저장소의 `launchd/` 를 가리키는 링크인 것만 지웁니다
- **자동 정리** — 라벨이 `com.socoolbear.` 로 시작하고 틀이 없는 plist 가운데 ① 이 저장소의 `launchd/` 를 가리키는 끊긴 심링크 (생성 방식 이전에 걸었던 작업을 저장소에서 지운 경우) ② 표식이 든 파일 은 `bootout` 하고 지웁니다. 치운 것은 `==> launchd: <라벨>: 내리고 plist 를 치움 (사유)` 로 출력돼 손으로 돌린 `make sync` 는 터미널에, 자동 갱신이 부른 것은 `~/Library/Logs/dotfiles-auto-update.log` 에 남습니다. 둘 다 아니면 (다른 저장소 · 앱이 깐 것, 표식 없는 파일) 건드리지 않습니다 — 실행 파일이 없는 남의 예약 작업은 장비 점검 (`machine.sh` §4) 이 WARN 으로 알리기만 합니다
- **지우는 경로** — 폴더 (`$HOME/Library/LaunchAgents`) 와 접두사 (`com.socoolbear.`) 는 고정 문자열이고, 지우는 대상은 그 폴더의 `com.socoolbear.*.plist` 글롭에 걸린 파일 하나씩입니다 (`rm -f`, `-r` 없음). `HOME` 이 비었거나 `/` · 상대 경로 · 없는 폴더면 아무것도 하지 않고 멈춥니다
- **실행 중인 작업은 내리지 않음** — 실행 중인 작업을 `bootout` 하면 launchd 가 죽입니다 (Homebrew 갱신의 `brew upgrade` · 자동 갱신이 중간에 끊김). 그래서 `launchctl print` 의 맨 위 `state = running` 인 작업, 자동 갱신이 부른 `make sync` (`DOTFILES_AUTO_UPDATE_RUNNING=1`) 의 자동 갱신 작업, launchd 가 띄운 프로세스 (`XPC_SERVICE_NAME` = 그 라벨) 의 자기 라벨은 다시 걸지도 치우지도 않습니다. 예약 설정이 바뀌었는데 실행 중이라 건너뛰면 `==> launchd: <라벨>: … 다음 make sync 때 다시 걸림` 을 출력하고 놓인 plist 도 바꾸지 않아, 틀과 계속 달라 다음 `make sync` 가 다시 시도합니다 (치우기 · `make clean` 도 같음)
- **로그인 항목 목록의 줄** — 작업을 내리고 plist 를 지우면 백그라운드 항목 DB 의 그 줄도 1분 안쪽에 빠집니다 (2026-11-21 시험). 실행 파일만 바꿔 다시 걸면 같은 줄의 이름이 바뀝니다. 그래도 남은 줄은 그 화면에서 스위치를 끕니다 — `sfltool resetbtm` 은 모든 앱의 항목을 초기화하므로 쓰지 않습니다
- **되돌리기** — 예전 방식으로 돌아가려면 이 변경 커밋을 되돌리고 `make sync` (생성된 파일은 그대로 두고 심링크를 걸지 않으므로 먼저 `make clean` 또는 `scripts/launchd-agents.sh clean`)
- **새 작업 추가** — `launchd/com.socoolbear.<이름>.plist` 틀을 만들고 (`ProgramArguments` 첫 칸 `@HOME@/.local/bin/<이름>`, 실행 파일은 `LINKS_SINGLE` 로 `~/.local/bin/` 에 링크) `make sync`. 지우면 다음 `make sync` 가 내리고 치웁니다

## Homebrew 예약 갱신 (launchd)

Homebrew 갱신을 **정해진 시각에만** 수행합니다. 작업 중인 `brew` 명령이 자동 갱신에 붙잡히거나, 로그인할 때마다 갱신이 시작되는 일을 없애기 위한 구성입니다.

- `zsh/zshrc` 의 `HOMEBREW_NO_AUTO_UPDATE=1` — brew 명령이 스스로 갱신하지 않음 (기존 `HOMEBREW_AUTO_UPDATE_SECS` 대체)
- `claude/settings.json` 의 `env.CLAUDE_CODE_PACKAGE_MANAGER_AUTO_UPDATE=1` — Claude Code (`claude-code@latest` cask) 가 세션 안에서 스스로 `brew upgrade` 하고 「✓ Update installed via homebrew · restart to apply」 를 띄움. 이 안내를 보고 세션을 다시 시작할지 정하므로 끄지 않는다 (2026-12-02 사용자 결정 — `DISABLE_AUTOUPDATER` 로 끄던 3cf7ef7 을 되돌림). 04:30 예약 작업의 `brew upgrade --cask` 는 그대로 함께 돈다
- `launchd/com.socoolbear.brew-scheduled-update.plist` — **예약 시각 매일 04:30** (`StartCalendarInterval`), `RunAtLoad` 는 꺼둠
- `scripts/brew-scheduled-update.sh` — `brew update` → `brew upgrade --formula` → `brew upgrade --cask` → `brew cleanup --prune=30`. 한 단계가 실패해도 다음 단계는 돌고, 두 upgrade 는 실패하면 60초 뒤 한 번 더 시도합니다

### 사람 없는 새벽 실행에 맞춘 처리

| 문제 | 처리 |
|------|------|
| launchd 가 맥이 잠깐 깬 상태 (darkwake) 에서 작업을 띄우고, 맥이 수십 초 안에 다시 잠들어 다운로드가 실패함 | 스크립트가 끝날 때까지 `caffeinate -i -w <pid>` 로 잠자기를 막음 |
| pkg 설치기를 쓰는 cask (`corretto@25` · `session-manager-plugin` 등) 는 sudo 비밀번호가 필요해 늘 실패함 | 예약 실행에서는 건너뛰고, 로그에 `손으로 올릴 것 (sudo 필요): brew upgrade --cask …` 를 남김 |
| 실패해도 로그에만 남아 모름 | 실패한 단계가 있거나 손으로 올릴 cask 가 있으면 macOS 알림을 띄움. 로그 끝에 `결과:` 줄이 있음 |

### 지연 실행 처리

launchd 는 예약 시각에 맥이 잠들어 있었으면 **깨어난 직후** 작업을 실행합니다. 이때 실제 실행 시각이 예약 시각과 크게 어긋날 수 있어, 스크립트가 실행 시각을 스스로 검사합니다.

| 실행 시점 | 동작 |
|------|------|
| 실행 허용 구간 (03:00~08:00) 안 | 실행 |
| 허용 구간 밖의 지연 실행 | 건너뛰고 다음 예약 대기 |
| 마지막 실행 후 7 일 초과 (`OVERDUE_DAYS`) | 허용 구간 무시하고 1 회 실행 — 갱신이 무한정 밀리는 것 방지 |
| 실행 기록이 아예 없을 때 (최초 등록 직후) | 기록만 초기화하고 다음 예약으로 넘김 — 등록하자마자 대규모 업그레이드 방지 |

허용 구간은 스크립트의 `RUN_WINDOW_START` / `RUN_WINDOW_END` 로 정합니다. **예약 시각(plist)을 바꾸면 이 구간도 함께 옮겨야** 정상 실행이 건너뛰어지지 않습니다.

### 운영

- 상태 파일: `~/.local/state/brew-scheduled-update/last-run` (마지막 실행 시각)
- 로그: `~/Library/Logs/brew-scheduled-update.log` (1MB 초과 시 `.1` 로 1 회 로테이션)
- 예약을 기다리지 않고 즉시 실행 / 로그 확인: `make brew-scheduled-update`, `make brew-scheduled-update-log`
- 등록은 `make sync` 가 틀로 plist 를 만들어 `launchctl bootout` → `bootstrap` 으로 다시 겁니다 (멱등, 위 「launchd 예약 작업 등록」). `make clean` 은 `bootout` 후 plist 를 치웁니다.
- 등록 상태 확인: `launchctl print gui/$(id -u)/com.socoolbear.brew-scheduled-update`
- 알림은 `terminal-notifier` (Brewfile) 로 띄워 누르면 로그가 열립니다. terminal-notifier 가 없거나 시스템 설정 > 알림 에서 허용되지 않았으면 (exit 3) `osascript` 로 띄우고, 이 알림은 누르면 스크립트 편집기가 열리므로 본문의 로그 명령을 씁니다

> 과거에 쓰던 `brew autoupdate` (homebrew/autoupdate 탭) 는 로그인 시 + 24시간 간격이라 실행 시각을 지정할 수 없어 제거했습니다. 새 장비에서 실수로 다시 깔았다면 `brew autoupdate delete` 로 지우세요.

## 주 1회 장비 점검 (launchd)

dotfiles-doctor 의 장비 상태 점검 (`.claude/skills/dotfiles-doctor/scripts/machine.sh` — MCP 평문 비밀값 · 폐기된 MCP 패키지 · 플러그인 정합 · 예약 작업 · 가드 기록 · 비밀값 사본 · 비대화형 셸의 node), 장비 의존 항목만 보는 `doctor.sh --device-only` (링크 매핑 · 끊긴 링크 · settings.json 훅 스크립트 · Claude Code 버전), 설치된 `harness-rebuild` 의 `analyze --usage --json` 진단을 주 1회 자동으로 돌리고, `machine.sh` 결과에서 정해진 두 가지는 바로 고칩니다. 홈 폴더를 보는 점검이라 GitHub Actions 같은 원격에서는 못 합니다.

- `launchd/com.socoolbear.dotfiles-machine-check.plist` — **매주 월요일 14:00**. 새벽 예약은 darkwake 에서 떠 곧 다시 잠들고 네트워크가 없을 수 있어 사람이 쓰는 평일 낮으로 잡았습니다. 그 시각에 잠들어 있었으면 깨어난 직후 한 번 돌고, 언제 돌아도 되는 점검이라 시각을 거르지 않습니다
- `scripts/machine-check-scheduled.sh` (`~/.local/bin/dotfiles-machine-check`) — launchd 의 짧은 PATH 에 Homebrew · mise 경로를 더하고, 링크를 따라 저장소 위치를 찾아 `machine.sh` → 고치기 → `machine.sh` 만 다시(고쳤을 때) → `doctor.sh --device-only` → `harness-rebuild analyze --usage --json`(진단만) 순으로 돕니다. 전체 출력은 로그에, **고친 것이 있거나 machine · doctor 의 FAIL · WARN 이 1건 이상일 때만 메일 한 통**을 보냅니다 (macOS 알림은 띄우지 않음). analyze 의 휴리스틱 (미사용 후보 · 짧은 description 등) 은 진단 데이터로만 보고서에 들어가고 FAIL · WARN · 메일 트리거가 아닙니다. analyze 는 `installed_plugins.json` 에서 `harness-rebuild@socoolbear-cc-marketplace` 의 `installPath` 를 찾아 실행하며 상태 폴더를 `~/.local/state/dotfiles-machine-check/harness-rebuild/` 로 분리해 수동 analyze 결과를 덮지 않습니다 (설치본이 없으면 `status: "missing"`, 실행 실패는 `status: "error"` 로 남기고 계속). 메일은 자동 갱신과 함께 쓰는 `scripts/send-mail.sh` 로 보냅니다 — `claude -p` (모델 haiku, 도구는 Gmail 보내기 하나만 허용) 가 claude.ai 의 Gmail 커넥터로 `git config user.email` 에게 보내고 (`~/.claude.json` 의 로컬 MCP 서버는 실행 때마다 그 명령으로 만든 차단 목록 `deniedMcpServers` 로 띄우지 않음 — `--strict-mcp-config` 는 Gmail 커넥터까지 뺀다), 받는 주소는 로그 · 저장소에 남기지 않습니다. 제목은 `dotfiles 장비 점검: 고친 것 N · 직접 확인 M건 (<장비 이름>)` 이고, 본문은 "고친 것 / 직접 확인이 필요한 것" 두 묶음의 고정 문구 — 고친 것의 한 줄 설명, 고치려 했지만 남은 것, FAIL · WARN 건수와 항목이 나온 영역 제목 (`machine.sh` · `doctor.sh` 의 `## ` 줄에 `[machine]` · `[doctor]` 접두사를 붙여 충돌을 막음), `make machine-check-log` 안내뿐이고, 항목 줄은 서버 이름 · 경로가 섞일 수 있어 넣지 않습니다. 제목에 장비 이름 (`scutil --get LocalHostName`) 이 들어갑니다. 한 번 보내는 데 약 10초 · $0.01. 성공은 모델의 답이 아니라 보내기 도구가 돌려준 메시지 id 로 판정하고 로그에 `메일: 보냄 / 실패 (이유)` 를 남깁니다
- **보고서** — `~/.local/state/dotfiles-machine-check/{report.json,report.md,last-run}` (디렉토리 `700` · 파일 `600`). `report.json` 은 `schemaVersion` · `generatedAt` · `host` · `quick` · `sources.{machine,doctor,analyze}` · `summary` 골격이고 비밀값 · 토큰은 넣지 않습니다. `report.md` 는 `[machine]` · `[doctor]` 접두사 절과 `[analyze]` 진단 절을 담습니다
- **시험** — `make test` 가 `scripts/tests/*.test.sh` 를 전부 돌리고, GitHub Actions `check.yml` 도 같은 시험을 loop 로 실행합니다 (모두 가짜 HOME · 가짜 명령 — 실제 Gmail · 장비 설정은 건드리지 않음). `doctor.sh --repo-only` 는 저장소 점검, `doctor.sh --device-only` 는 장비 점검이 씁니다
- **고치기** (2026-11-23 사용자 결정 — "점검 후 대응까지 해 주고 그 결과를 메일로") — `machine.sh` 는 읽기 전용으로 두고 (dotfiles-doctor 스킬 · CI 가 그 전제로 부른다), 예약 점검 스크립트가 그 출력에서 고정 문구를 찾았을 때만 고칩니다. 넣는 조건: 모델 없이 결과가 정해져 있다 · 사용자 데이터 · 비밀값 · 설정을 바꾸지 않는다 · 실패해도 지금보다 나빠지지 않는다 · 다시 돌려도 같다
  - `launchd 작업이 등록되지 않음` (dotfiles 의 작업) → `scripts/launchd-agents.sh sync` — `make sync` 의 launchd 단계만 돌립니다 (심링크 · 플러그인 설치는 하지 않음). 실행 중인 작업은 그 스크립트가 건너뜁니다
  - `dotfiles 자동 갱신: N일 넘게 돌지 않음` → `dotfiles-auto-update` 한 번 — 매일 작업이 할 일을 한 번 더 하는 것이라 그 스크립트의 안전 조건 (미커밋 없음 · 기본 브랜치 · ff · 원격 점검 성공) 과 잠금을 그대로 탑니다
  - 고친 것이 있으면 점검을 다시 돌려, 그 문구가 사라졌으면 "고친 것", 남았으면 "직접 확인이 필요한 것" 에 "고치려 했지만 남음" 으로 적습니다. 찾는 문구는 `machine.sh` 와 예약 점검 스크립트의 `fixPattern` 이 맞물려 있습니다 (바꾸면 둘 다)
  - 고치지 않고 알리기만 하는 것: 나머지 전부 — 명령 없음 (설치 필요), MCP 평문 비밀값 · 폐기된 MCP 패키지 (`~/.claude.json`), 켜 뒀는데 설치 안 된 플러그인 (무인 실행이 새 플러그인을 들이지 않기로 함 — `make sync`), 마켓플레이스 · `enabledPlugins` 불일치 (저장소 커밋 필요), 주인 없는 플러그인 캐시 (얻는 것이 디스크 공간뿐이고 Claude Code 가 지울 몫 — 폴더 통째 삭제 위험에 비해 이득이 적음), Homebrew 예약 갱신 실패 (결과가 정해져 있지 않음), 자동 갱신의 직접 확인 필요 · 실패 (매일 이미 다시 돎), 남의 예약 작업, 가드 기록, 비밀값 사본, 비대화형 셸의 node (`zsh/zshenv` 확인 — 받지 않은 dotfiles 면 자동 갱신이 풀어 준다)
  - 손으로 돌리는 `make machine-check` 도 같은 동작입니다 (고치는 범위가 `make sync` · 자동 갱신과 같다). 고치기 없이 점검만: `DOTFILES_MACHINE_CHECK_FIX=0 make machine-check` (예약 실행에서 끄려면 저장소의 틀 `launchd/com.socoolbear.dotfiles-machine-check.plist` 에 `EnvironmentVariables` 로 같은 값을 넣고 `make sync`). 아무것도 고치지 않고 보기만: dotfiles-doctor 스킬 또는 `bash .claude/skills/dotfiles-doctor/scripts/machine.sh`
- 발송에 실패하면 (claude 없음 · 로그인 · 커넥터 끊김 · 시간 초과 180초 · 받는 주소 없음) 다른 알림 없이 `~/.local/state/dotfiles-machine-check/mail-failed` 에 시각과 이유를 남기고 끝냅니다 (exit 0). 다음 `machine.sh` 가 이 파일을 WARN 으로 냅니다. 다음 발송이 성공하면 지워집니다
- 없는 것은 실패로 치지 않습니다: 네트워크가 없으면 npm 폐기 표시는 INFO 로 건너뛰고, 가드 기록 · MCP 설정이 없으면 그 항목을 건너뜁니다. 반대로 점검에 쓰는 명령 (`jq` · `git` · `npm` · `node`) 을 못 찾으면 WARN 입니다 — 조용히 0건이 되지 않게
- 로그: `~/Library/Logs/dotfiles-machine-check.log` (1MB 초과 시 `.1` 로 1 회 로테이션). 즉시 실행 / 로그 확인 / 메일 시험: `make machine-check`, `make machine-check-log`, `dotfiles-machine-check --test-mail` (두 묶음 본문의 예를 제목에 "(시험)" 을 붙여 보냄 — 점검 · 고치기는 하지 않고 실패 표시 파일도 건드리지 않음)
- 등록 · 해제는 Homebrew 예약과 같이 `make sync` (plist 생성 · `bootout` → `bootstrap`) · `make clean` (`bootout` · plist 삭제). 끄려면 `launchctl bootout gui/$(id -u)/com.socoolbear.dotfiles-machine-check` (다음 `make sync` 때 다시 등록됩니다). 점검은 두고 메일만 받지 않으려면 Gmail 에서 제목 `dotfiles 장비 점검` 을 거르는 필터를 겁니다

## 자동 갱신 (launchd + 메뉴 막대)

dotfiles · Claude 플러그인을 Claude 세션과 별개로 하루 1회 받습니다. **안전할 때만 조용히 받고, 못 받았을 때만 메뉴 막대에 빨간 배지가 붙습니다** — 평소 상태도 메뉴에서 볼 수 있습니다.

- `launchd/com.socoolbear.dotfiles-auto-update.plist` — **매일 11:00**. 장비 점검과 같은 이유 (새벽 darkwake 는 곧 다시 잠들고 네트워크가 없을 수 있음) 로 사람이 쓰는 오전으로 잡았고, 받은 변경이 그날 세션부터 쓰입니다. 잠들어 있었으면 깨어난 직후 한 번 돕니다
- `scripts/dotfiles-auto-update.sh` (`~/.local/bin/dotfiles-auto-update`) 의 대상:
  1. **dotfiles** — `git fetch` 뒤 조건이 맞으면 `git merge --ff-only` 하고 `make sync`. `make sync` 가 실패하면 실패로 적고 다음 실행 때 다시 돌립니다. Brewfile 이 바뀌었으면 설치하지 않고 "make update 필요" 로만 적습니다 (다음 실행이 `brew bundle check` 로 다시 보고, 다 깔렸으면 지움)
  2. **Claude 플러그인** — 세션 시작 때의 자동 갱신과 같은 범위: `autoUpdate` 가 켜진 마켓플레이스 (값이 없으면 공식 마켓플레이스만) 를 `claude plugin marketplace update` 하고 그 마켓플레이스의 켜 둔 플러그인을 `claude plugin update` 합니다. 새 명령 승인을 요구하는 플러그인은 `-y` 로 넘기지 않고 직접 확인 필요로 둡니다. 실패는 `--json` 결과의 `failureCode` 로 나눕니다 — 켜져 있지만 설치되지 않은 플러그인 (`not_installed`) 은 "설치 안 됨" 으로 따로 세고 `make sync` 를 안내합니다 (설치는 `make sync` 의 몫이라 무인 실행이 새 플러그인의 훅 · 명령을 들이지 않음). 나머지는 "갱신 실패" 와 이유 (시간 초과 · 새 명령 승인 필요 · `failureCode`) 입니다. `claude plugin` 이 `settings.json` 키 순서를 바꾸면 내용이 같을 때 원래 글로 되돌립니다
  3. **taskspace 워크스페이스** — 플러그인을 받은 뒤, 설치된 taskspace 플러그인의 `taskspace.sh check` (읽기 전용) 에 업데이트 반영이 남았다고 나온 워크스페이스에서만 `taskspace.sh upgrade` 를 부릅니다 (파일을 옮기고 커밋 · push 까지 함). 워크스페이스는 `~/code` 바로 아래와 그 아래 한 단계에서 찾고 (`DOTFILES_AUTO_UPDATE_TASKSPACE_PARENT` 로 바꿈, worktree 는 뺌), 여럿을 묶은 저장소면 그 꼭대기에서 한 번만 부릅니다. 플러그인이나 워크스페이스가 없는 장비에는 이 대상이 없습니다
     - 매일 11:00 실행도 upgrade 합니다. 위의 받기와 달리 그 저장소의 평소 git 설정 (SSH 원격 · 커밋 서명) 을 그대로 쓰므로 1Password 승인 창이 뜰 수 있습니다. 서명을 끄거나 우회하지 않고, 승인이 없으면 저장소마다 10분 뒤 upgrade 와 그것이 부른 git · ssh · 서명 프로그램을 함께 끝냅니다
     - 실패 · 시간 초과 · 끝났는데 남음은 직접 확인 필요로 적습니다. 파일은 고쳤지만 커밋 · push 를 못 했으면 `check` 에는 남은 것이 없다고 나오므로, 성공하지 못한 워크스페이스를 `~/.local/state/dotfiles-update/taskspace-pending` 에 적어 두고 다음 실행이 upgrade 를 다시 불러 끝냅니다
- **받는 조건 (셋 다)**: 미커밋 · 미추적 변경이 없다 / 기본 브랜치에 있다 / 원격보다 앞선 커밋이 없다. 하나라도 어긋나면 fetch 만 하고 작업 트리는 건드리지 않습니다 (reset · stash · clean 을 쓰지 않음). 받기 전 커밋은 로그에 남기고 되돌리기는 사람이 합니다 (`git reset --keep <커밋>`)
- **원격 점검이 성공한 커밋만 받습니다** — 깨진 커밋 (예: `zshrc` 문법 오류) 이 모든 장비의 셸을 한꺼번에 깨뜨리지 않게, 받을 커밋이 있으면 받기 전에 그 원격 커밋의 GitHub Actions 결과를 인증 없는 API (`GET /repos/{owner}/{repo}/actions/runs?head_sha=<커밋>`, 대상마다 1회 — 시간당 60회 한도 안) 로 봅니다. check-runs API 는 실행 계기 (event) 를 주지 않아 Actions runs 를 씁니다. 예약 실행 (schedule) 은 빼고 workflow 마다 최신 실행을 봅니다 (workflow 이름을 박지 않음 — dotfiles 는 `check`)
  - 전부 `success` · `skipped` · `neutral` → 받음. 하나라도 실패 (`failure` · `cancelled` · `timed_out` 등) → 직접 확인 필요 (작업 트리는 그대로, 고친 커밋을 push 하면 다음 실행 때 받음)
  - 도는 중 · 아직 실행 없음, 확인 못함 (네트워크 · API 한도 403/429 · 응답 꼴 이상 · `curl`/`jq` 없음) → 받지 않고 "받아오지 못함" — 원격 미도달과 같이 메뉴 막대는 하루 넘게 이어질 때만 문제로 띄웁니다
  - 그 커밋에 `.github/workflows/*.yml` 이 없으면 확인 없이 받고, GitHub 가 아닌 원격은 직접 확인 필요
  - 끄기: `DOTFILES_AUTO_UPDATE_CI_GATE=0 dotfiles-auto-update` (그 실행만). 한계: `paths` 조건으로 실행이 없는 커밋은 "실행 없음" 으로 기다리다 하루 뒤 메뉴 막대에 뜸 (지금 dotfiles 의 workflow 에는 `paths` 조건이 없음). GitHub Actions 밖의 점검 (다른 앱의 check · commit status) 은 보지 않음
- **스스로를 갱신합니다.** dotfiles 를 받으면 새 판을 `exec` 로 다시 불러 나머지 단계를 새 판이 하고, 끝줄은 `main "$@"; exit $?` 한 줄이라 바뀐 파일의 뒷부분을 읽지 않습니다
- **`make sync` 가 자기 작업을 죽이지 않게** — 실행 중인 launchd 작업을 `bootout` 하면 launchd 가 그 작업을 죽입니다. 그래서 자동 갱신이 부른 `make sync` (`DOTFILES_AUTO_UPDATE_RUNNING=1`) 는 이 작업을 다시 걸지 않고 등록이 없을 때만 겁니다. 예약 설정 (plist) 의 변경은 다음에 손으로 `make sync` 할 때 반영됩니다
- **1Password 승인 창이 뜨지 않게** — GitHub 의 SSH 원격 (`git@github.com:` · `ssh://git@github.com/`) 은 HTTPS 로 바꿔 받습니다 (`GIT_CONFIG_*` 환경 변수, 저장소 설정은 그대로). 받기만 하므로 공개 저장소는 인증이 필요 없습니다. 그래도 SSH 로 남는 원격 (다른 호스트 · ssh 설정의 별칭) 은 받지 않고 직접 확인 필요로 둡니다. taskspace 워크스페이스 반영만 예외입니다 (위 3번)
- **상태 파일** `~/.local/state/dotfiles-update/status` — 대상마다 `최신 / 받음 / 직접 확인 필요 / 실패 / 받아오지 못함 / 건너뜀`, 상세 한 줄, 그 상태가 시작된 시각, 메뉴 줄 (`<대상>: <짧은 상태>` — 예: `플러그인: 설치 안 됨 6개`, `dotfiles: 미커밋 변경 있음`), 마지막 실행 시각. 상세에는 스크립트가 고른 문구만 넣고 명령의 오류 문장 · 브랜치 이름 · 받을 커밋 수는 로그에만 남깁니다. `make auto-update-log` 가 메뉴 줄과 상세를 보여 줍니다. 없는 것 (claude) 은 건너뜀, 없는 명령 (`git` · `make` · `jq`) 은 실패입니다. 갱신한 마켓플레이스마다의 결과는 옆의 `marketplaces` 에 `<이름>\t<latest · failed>` 로 적습니다 — 마켓플레이스 자체나 거기 속한 플러그인 하나라도 갱신에 실패하면 `failed` 이고 ("설치 안 됨" 은 갱신 실패가 아님), 플러그인 갱신을 시작하지 못했으면 지웁니다. 메뉴 막대에 보이기만 하고 문제 수 · 메일 · 장비 점검의 기준에는 넣지 않습니다
- **새 업데이트 확인** (`dotfiles-auto-update --check`, `launchd/com.socoolbear.dotfiles-update-check.plist` — 1시간마다와 등록 · 로그인 직후) — 받지 않고 원격에 새 것이 있는지만 보아 `~/.local/state/dotfiles-update/available` 에 적습니다. 작업 트리 · 플러그인 · `status` · `notified` 를 바꾸지 않고, 메일을 보내지 않고, 잠금을 쓰지 않습니다. 갱신이 도는 중이면 건너뛰고, 확인하는 동안 갱신이 시작됐거나 끝났으면 결과를 버립니다. 갱신도 끝에서 같은 확인을 한 번 합니다 (실패해도 갱신은 성공)
  - dotfiles — `git ls-remote` 로 읽은 원격 기본 브랜치의 커밋이 `HEAD` 에 들어 있지 않으면 새 것. 원격 점검 (GitHub Actions) 결과는 보지 않으므로, 새 것이 있어도 점검이 성공하기 전에는 받지 않습니다
  - 플러그인 — 갱신과 같은 범위. 마켓플레이스마다 원격 `HEAD` 커밋의 플러그인 목록 (.claude-plugin/marketplace.json) 을 raw.githubusercontent.com 에서 읽어 `installed_plugins.json` 과 견줍니다: 항목에 `version` 이 있으면 `version`, 없고 `source.sha` 가 있으면 그 커밋, 저장소 안 경로 플러그인이면 마켓플레이스 커밋 (커밋은 앞 12자). 설치되지 않은 플러그인은 세지 않습니다 (갱신의 "설치 안 됨" 이 맡음). GitHub 가 아닌 마켓플레이스는 확인 못함입니다
  - 기준값 `~/.local/state/dotfiles-update/baseline` — 갱신이 성공한 플러그인마다 그때 로컬 마켓플레이스 목록의 값. 커밋이 달라도 플러그인 자신의 `version` 이 같으면 `claude plugin update` 가 `up_to_date` 로 끝내 설치된 값이 바뀌지 않으므로, 원격 값이 기준값과 같으면 새 것으로 보지 않습니다. 다음 갱신 전까지는 그런 커밋도 새 것으로 보일 수 있습니다
  - taskspace — 갱신과 같은 워크스페이스의 `check` 에 업데이트 반영이 남았는지만 봅니다 (upgrade 하지 않음). 플러그인이나 워크스페이스가 없으면 줄을 적지 않습니다
  - 네트워크 실패 · 응답 이상은 "없음" 이 아니라 `unknown` (확인 못함) 으로 적고, 이유는 로그에 `새 업데이트 확인: …` 으로 남깁니다
- **메뉴 막대** `swiftbar/sleepguard.5s.sh` — 잠자기 방지 ([setup.md](setup.md#잠자기-방지-sleepguard)) · 자동 갱신 · 하네스 점검 (아래 절) 이 한 항목을 씁니다. 상태 파일과 `pmset` 만 읽고 (네트워크 · git · python 없음) 5초마다 다시 그립니다. 그 5초 주기가 시간을 정해 켠 잠자기 방지의 타이머이므로, 무엇보다 먼저 `sleepguard tick` 을 부릅니다. SwiftBar 는 항목의 자리를 파일 경로로 기억하므로 파일 이름을 바꾸지 않습니다
  - 제목: 그림 하나입니다. 잠자기 방지 (켜짐은 주황색 커피잔, 꺼짐은 회색 달) 에 작은 배지를 하나만 붙입니다 — 도는 중 (위에서 아래로 흐르는 화살표) > 문제 (빨간 느낌표) > 안 본 지적 (빨간 동그라미 안의 건수, 10건부터 `9+`) > 새 버전 (멈춘 아래 화살표) > 없음 순서. 오른쪽 아래에 겹치고, 화살표는 제 모양의 윤곽만큼만 커피잔 · 달을 파냅니다
  - 그림: SF Symbol 에 없는 조합이라 `scripts/menu-icons.swift` 로 미리 그려 `swiftbar/.menu-icons.sh` 에 base64 로 둡니다 (메뉴는 읽기만 함. 이름이 점으로 시작해야 SwiftBar 가 플러그인으로 실행하지 않음). 모양을 바꾸면 `swift scripts/menu-icons.swift > swiftbar/.menu-icons.sh` 로 다시 만듭니다. 커피잔 · 달의 크기 · 색 · 세로 자리는 SwiftBar 의 문구 안 심볼 (`:cup.and.saucer.fill:` · `:moon.zzz:`) 과 같습니다. 화살표는 밝은 · 어두운 메뉴 막대용 두 장이고, 배경 그림만 바뀌어 막대의 밝기가 달라지면 메뉴 내용이 다음에 바뀔 때 맞춰집니다
  - 글자색: 밝은 글자는 누르면 동작하거나 펼쳐지고, 회색은 상태만 보이며, 빨간색은 손볼 문제입니다 (하위 메뉴에 상세 · 시작 시각 · 마지막 실행의 오류 문장 · Brewfile 표시의 「확인함」). 동작이 없는 줄에 하위 메뉴를 두면 다시 그릴 때 눌리지 않게 되므로 `refresh=true` 를 붙입니다
  - 업데이트 부분 (갱신 스크립트가 있는 장비): `업데이트: 새 버전 N개 / 최신 / 확인 못함` 과 단추 하나 — 새 버전이나 문제가 있으면 「지금 업데이트」 (같은 조건 — 미커밋 변경은 덮지 않음), 아니면 「새 버전 확인」 (`--check`). 문제가 있으면 상태 줄 대신 문제마다 빨간 줄입니다. 문제로 세는 것: 직접 확인 필요 · 실패, 24시간 넘게 이어진 "받아오지 못함" (깨어난 직후 · 오프라인은 「더 보기」 에만 보임), 3일 넘게 돌지 않은 자동 갱신. 결과가 없거나 3시간 넘게 지났거나 마지막 갱신보다 앞서면 확인 못함으로 봅니다
  - 「더 보기」: dotfiles · 마켓플레이스별 상태 (새 버전이 있는 플러그인 이름은 그 줄의 하위 메뉴) · taskspace (반영이 남았으면 `반영할 것 있음` 이고 새 버전 하나로 셈), 확인 · 업데이트 시각, 「지금 업데이트」 (첫 단계에 없을 때), 로그, 그 아래 하네스 점검의 나머지. 상태 파일의 "갱신" 은 메뉴에서 "업데이트" 로 바꿔 보입니다
  - 도는 중 (잠금의 pid 가 살아 있음): 상태 줄이 `업데이트 중… (HH:MM 시작)` 이 되고 단추가 없어집니다. 갱신 스크립트가 도는 동안 0.25초마다 (프레임 번호를 넘겨) 그리고 잠금을 풀 때 메뉴 막대를 다시 그리게 합니다. 흐르는 화살표는 네 장면을 차례로 바꾼 것입니다 (위에서 옅게 나타나 내려오며 또렷해지고 아래에서 옅어짐. 파낸 자리는 멈춘 화살표의 자리에 고정해 커피잔 · 달은 흔들리지 않음). 이 다시 그리기가 5초 주기를 계속 미루므로 첫 프레임마다 (1초에 한 번) `tick` 을 부릅니다. 갱신이 강제로 죽어도 돌리던 반복이 멈추며 한 번 더 그려 표시를 거두고, 그 반복까지 함께 죽으면 5초 주기가 거둡니다. 하네스 점검이 도는 동안도 같은 방법입니다. SwiftBar 가 있는지는 `pgrep -a` 로 봅니다 (`-a` 가 없으면 조상을 빼고 찾아, 메뉴 단추로 SwiftBar 가 띄운 실행에서는 SwiftBar 를 못 찾고 다시 그리기를 건너뜁니다)
  - 항목이 보이지 않으면 macOS 메뉴 막대의 넘침 구역 (`«` 단추) 을 펼쳐 봅니다 — macOS 가 이 항목의 자리를 접힌 구역에 저장해 두면 떠도 보이지 않습니다. 떠 있을 때 Cmd 를 누른 채 `«` 오른쪽으로 한 번 끌어 두면 그 자리가 저장됩니다 (그래서 새로 생긴 상태는 메일로도 한 번 보냅니다)
- **메일** — 확인할 것 (메뉴 막대에 뜨는 것과 같은 기준) 이 **새로 생겼을 때만** 한 통 보냅니다 (`scripts/send-mail.sh`, 장비 점검과 같은 것). 제목 `dotfiles 자동 갱신: 확인할 것 N건 (<장비 이름>)`, 본문은 대상마다 메뉴 줄과 상세 (실패한 플러그인 이름과 이유), 할 일 (`make auto-update-log` · `make auto-update` · `make sync`). 보낸 것은 `~/.local/state/dotfiles-update/notified` 에 대상 · 상태 · 상세로 적어 두고, 같은 상태가 이어지는 동안은 다시 보내지 않습니다. 상세가 바뀌면 (실패한 플러그인이 달라짐 · 새 원격 커밋의 점검 실패) 새로 생긴 것으로 보고, 풀린 것만으로는 보내지 않습니다. 못 보냈으면 `~/.local/state/dotfiles-update/mail-failed` 를 두고 다음 실행 때 다시 보냅니다 — 그동안 `machine.sh` 가 WARN 을 냅니다. 시험: `dotfiles-auto-update --test-mail` (제목에 "(시험)", 갱신 · notified · 실패 표시는 건드리지 않음). 끄기: `DOTFILES_AUTO_UPDATE_MAIL=0`
- **장비 점검** (`machine.sh` §4) — 자동 갱신이 3일 넘게 돌지 않았거나 직접 확인 필요 · 실패 · 받아오지 못함이 3일 넘게 이어지면 WARN (주 1회 메일), 그보다 짧으면 INFO, 상태 파일이 없으면 INFO
- 잠금 (`~/.local/state/dotfiles-update/lock`) 으로 실행이 겹치지 않습니다. 로그: `~/Library/Logs/dotfiles-auto-update.log` (1MB 초과 시 `.1` 로 로테이션)
- 등록 · 해제는 다른 예약과 같이 `make sync` · `make clean`. 끄려면 `launchctl bootout gui/$(id -u)/com.socoolbear.dotfiles-auto-update` (새 업데이트 확인은 `…/com.socoolbear.dotfiles-update-check`, 다음 `make sync` 때 다시 등록됩니다)

저장소 안에서 끝나는 점검 (`doctor.sh --repo-only`) 은 GitHub Actions `.github/workflows/check.yml` 이 push · PR · 주 1회 (월 09:00 KST) 돌립니다. 끄려면 GitHub 저장소의 Actions 탭에서 그 workflow 를 Disable 합니다.

## 하네스 점검 (launchd + 메뉴 막대)

공개 저장소 `cc-marketplace` 의 전체 점검을 한 장비에서 정한 주기 (7~90일, 처음은 30일) 마다 돌립니다. **점검 · 보고서 · 메일만 합니다** — 아무것도 고치지 않고, 사용자의 체크아웃을 건드리지 않습니다 (실행마다 새로 clone). 점검 항목의 원본은 그 저장소의 `harness-improve` 플러그인에 있는 `checks.md` 「전체 점검 항목」 표이고, dotfiles 에 옮겨 적지 않습니다.

- **켜기 · 끄기** — 기본은 꺼짐입니다. 예약은 `make sync` 를 한 모든 장비에 걸리지만 켜짐 파일 (`~/.config/dotfiles/harness-check`) 이 있는 장비에서만 일합니다. 켜기 `harness-check --enable`, 끄기 `harness-check --disable`. 메뉴 막대에서도 켜고 끕니다. 같은 메일이 겹치지 않게 한 대에서만 켭니다
- **주기** — `harness-check --enable --every <일수>` 로 정하고 (7~90 의 정수, 벗어나면 거절), 이미 켜져 있으면 주기만 바뀝니다. 일수 없이 `--enable` 만 하면 처음은 30일, 켜져 있으면 지금 주기 그대로입니다. 켜짐 파일의 내용이 그 일수이고, 비었거나 범위 밖이면 30일로 봅니다. 마지막으로 끝난 날에서 이 일수가 지난 뒤 첫 평일에 돕니다 (시각이 아니라 날짜로 셈 — 15:33 에 끝난 점검이 다음번에 하루 밀리지 않게)
- **손으로** — 지금 돌리기 `make harness-check` (시각 · 주기 · 실패 횟수를 보지 않음. 꺼져 있거나 다른 실행이 도는 중이면 돌지 않음), 로그 `make harness-check-log`, 마지막 보고서 `make harness-check-report` (출력하면 메뉴 막대의 숫자도 지워짐)
- `launchd/com.socoolbear.harness-check.plist` — **평일 (월~금) 15:30**. 장비 점검 (월 14:00) · 자동 갱신 (매일 11:00) 과 겹치지 않는 낮입니다. 평일마다 불러 주기가 되지 않았으면 바로 넘기므로, 돌 날에 잠자거나 꺼져 있었으면 다음 평일에 돕니다. 밀린 예약이 밤 · 주말에 깨어나며 뜨면 (평일 09~19시가 아니면) 넘깁니다. 자동 갱신이나 장비 점검이 도는 중일 때도 다음 평일로 넘깁니다 (장비 점검에는 잠금이 없어 `pgrep -a` 로 프로세스를 봄)
- `scripts/harness-check.sh` (`~/.local/bin/harness-check`) 가 순서 · 잠금 · 모델 실행 · 메일을, `scripts/harness-check.py` 가 표 읽기 · 재료 · 결과 검증 · 중복 판정 · 보고서를 맡습니다. 순서:
  1. **재료** (모델 없음) — 새 clone, 그 안의 `health.sh` 출력, 플러그인마다 최근 커밋 목록, 주간 장비 점검이 남긴 사용 집계 (10일 안의 것에서 이 저장소의 플러그인 · 스킬 이름과 횟수만), 플러그인 켜짐 여부, 장비 점검의 건수. 없는 것은 보고서의 「확인 불가」 에 적힙니다
  2. **저장소 읽기** — clone 과 재료만 있는 폴더에서 Opus 가 읽습니다 (15분 · $10 까지. 첫 실행은 $4.98)
  3. **CHANGELOG 읽기** — 다른 실행 · 다른 폴더입니다 (10분 · $2 까지). Claude Code CHANGELOG 에서 플러그인마다 마지막 커밋 뒤에 추가되고 이름이 든 줄과, 최근에 추가된 줄을 봅니다 (전부 넣으면 오래 안 고친 플러그인 때문에 1MB 를 넘음). 최근은 CHANGELOG 를 마지막으로 읽은 날부터 (적어도 35일, 읽은 적이 없으면 35일과 주기 중 긴 쪽) 에 5일을 더한 만큼이라, 늦게 돌았거나 읽기만 실패한 회차의 줄도 다음에 봅니다. 외부 글은 여기서만 읽고 결과는 플러그인 · 항목 번호 · 줄 번호뿐입니다
  4. **걸러내기** (모델 없음) — 실재하지 않는 플러그인 · 항목 번호 · CHANGELOG 줄 번호와 저장소에 없는 경로를 빼고 (저장소 파일의 줄 번호가 틀리면 줄을 짚지 않은 것으로 봄. 플러그인 폴더 안의 없는 파일은 "시험이 없다" 같은 지적이라 있는 상위 폴더로 남김), 이미 알린 지적을 가릅니다
- **모델의 권한** — 두 읽기 모두 `--restricted --safe-mode --strict-mcp-config` 에 도구는 `Read` · `Grep` · `Glob` 뿐입니다. 쓰기 · 명령 · 네트워크 도구가 없고 자기 폴더 밖을 읽지 못합니다. 결과는 JSON 형식 (`--json-schema`) 으로만 받습니다
- **보고서** — `~/.local/state/harness-check/report.md` · `report.json`. 지적마다 판정 · 플러그인 · 경로 · 근거 · 추천과, 새 세션에 그대로 붙일 한 줄이 있습니다. 새 지적과 이미 알린 지적을 나누고, 확인하지 못한 신호와 단계별 시간 · 비용을 적습니다. 지적은 모델이 찾은 후보라 처리할 때 근거를 다시 봅니다
- **메일** — 새 지적이 있을 때, CHANGELOG 읽기가 두 주기 이어 실패했을 때 (그 뒤로도 두 번마다. 같은 주기에 여러 번 돌려도 한 번으로 셈), 세 번 실패했을 때만 한 통입니다 (`scripts/send-mail.sh`, 장비 점검과 같은 것). 고정 문구 · 판정 이름 · 플러그인 이름 · 저장소 안 경로와 보고서를 읽는 명령 한 줄만 넣고, 모델이 쓴 근거 · 추천은 넣지 않습니다. 새 지적이 없으면 보내지 않고 로그에만 남깁니다
- **같은 지적은 다시 알리지 않습니다** — 판정 · 플러그인 · 경로가 같으면 같은 지적입니다. 파일을 가리키면 짚은 줄이 바뀌거나 없어졌을 때 (줄을 짚지 않았으면 그 파일이 바뀌었을 때), 폴더를 가리키거나 경로가 없으면 파일이 더해지거나 빠졌을 때만 다시 알립니다. 한 파일에 여러 건이 쌓이는 결정 기록 (`docs/evolution`) 과 CHANGELOG 는 짚은 줄의 글이 다르면 다른 지적으로 보고 (결정 기록인데 줄을 짚지 않았으면 파일로 봄), 없는 파일을 짚은 지적은 그 파일 이름으로 갈라 한 번만 알립니다. **남는 한계** — 이미 알린 경로를 모델에게 보여 같은 후보에 같은 경로를 쓰게 하지만, 모델이 같은 문제의 판정 · 플러그인 · 경로를 전과 다르게 적거나, 결정 기록 · CHANGELOG · 바뀐 파일에서 줄을 다르게 짚거나 빼면 다시 알릴 수 있습니다. 거꾸로 이미 알린 대상에서 판정이 같은 다른 문제를 찾으면 메일이 가지 않을 수 있습니다: 파일이 바뀌지 않았거나, 줄 번호가 빠졌거나, 이미 알린 줄이거나, 폴더를 짚었거나 경로가 없는 지적 (들어 있는 파일의 이름이 그대로일 때). 이때는 메일 없이 보고서의 「이미 알린 지적」 에만 실립니다. 시간이 지났다고 다시 알리지는 않습니다
- **실패** — 이유를 로그인 · 한도 · 시간 초과 · 결과 형식 · clone · 표 읽기 · 명령 없음 · 알 수 없음으로 나눠 로그에 남기고 다음 평일에 다시 합니다. 세 번째 실패에서 메일을 보내고 그날부터 주기만큼 (길어도 30일) 쉰 뒤 처음부터 다시 셉니다. 쉬는 동안 손으로 돌려 또 실패해도 쉬는 날은 늘지 않습니다. 네트워크에 닿지 않은 것은 횟수에 넣지 않고, 먼저 센 실패가 없을 때만 이유를 남깁니다. `python3` 가 없으면 메일 글도 만들 수 없어 `gave-up` · `last-failure` 만 남기고 장비 점검과 메뉴 막대가 알립니다 (`python3` 가 돌아오면 다음 평일에 지움). CHANGELOG 읽기만 실패하면 나머지 결과는 살리고 "CHANGELOG 확인 불가" 로 적습니다. 로그인이 풀리면 메일도 못 보내므로 (같은 `claude` 를 씀) 메뉴 막대와 장비 점검의 WARN 으로 봅니다
- **메뉴 막대** `swiftbar/sleepguard.5s.sh` 의 하네스 점검 부분 — 꺼진 장비에서는 「더 보기」 에 「이 장비에서 점검 켜기」 (`--enable`) 만 보이고, 남아 있는 상태 파일은 제목의 배지에 넣지 않습니다. 아래는 켠 장비의 모양입니다
  - 제목 (위 「자동 갱신」 과 함께 씀): 아직 안 본 지적의 건수, 문제가 있으면 빨간 느낌표, 도는 중 (잠금의 pid 가 살아 있고 2시간이 안 됨) 이면 흐르는 화살표
  - 첫 단계: `하네스 점검: 새 지적 없음 / N건` (도는 중이면 `하네스 점검 중… (HH:MM 시작)`) 과 「보고서 열기」 (`--open` — 누르면 건수 배지가 사라짐. 보고서가 없으면 뺌)
  - 「더 보기」: 마지막 점검과 다음 날짜, 「지금 점검하기」 (`--force` — 도는 중에는 뺌), 「점검 주기」 (7 · 14 · 30 · 90일, 명령으로 정한 다른 값도 체크로 보임), 「점검 로그 열기」, 「이 장비에서 점검 끄기」
  - 문제: 마지막 실패의 이유 (하위 메뉴에 할 일 · 때 · 횟수 · 쉬는 날), 「지금 점검하기」 를 눌렀는데 다른 예약 작업이 도는 중이라 시작하지 못함 (한 시간만), 메일을 보내지 못함, 주기 + 10일 넘게 끝난 점검 없음. 상태 줄 대신 문제마다 빨간 줄이고, 안 본 지적이 있으면 상태 줄도 함께 보입니다. 하루가 지난 실패는 점검할 때가 됐을 때만 띄웁니다 — 주기 중간에 손으로 돌려 실패한 표시가 다음 점검까지 남지 않게
  - 5초마다 다시 그리고, 점검의 시작 · 끝과 켜기 · 끄기 · 보고서 열기 뒤에는 스크립트가 바로 다시 그리게 합니다. 항목이 안 보이면 위 「자동 갱신」 의 메뉴 막대처럼 넘침 구역 (`«`) 을 펼쳐 봅니다
- **상태 파일** `~/.local/state/harness-check/` (폴더 `700` · 파일 `600`):

  | 파일 | 뜻 |
  |---|---|
  | `last-success` · `enabled-at` | 마지막으로 끝난 시각 · 켠 시각 |
  | `failures` · `gave-up` | 센 실패의 시각과 횟수 (네 번째부터는 시각을 바꾸지 않음) · 세 번 실패했거나 `python3` 가 없어 멈춤 (성공하면 지움) |
  | `last-failure` | 마지막 실패의 시각 · 이유 · 할 일 (탭으로 나눔). 메뉴 막대가 읽고, 성공하면 지움 |
  | `skipped-busy` | 손으로 돌렸는데 다른 예약 작업이 도는 중이라 시작하지 못한 시각. 메뉴 막대가 한 시간만 보이고, 점검을 시작하면 지움 |
  | `unread` | 아직 안 본 지적 (한 줄에 하나). 보고서를 열거나 출력하면 지움 |
  | `seen.json` | 이미 알린 지적. 지우면 다음 점검에서 모두 새 지적이 됨 |
  | `changelog-failed` · `last-changelog` | CHANGELOG 읽기 실패를 마지막으로 센 시각과 이어진 횟수 (성공하면 지움) · 마지막으로 읽은 시각 (첫 읽기부터 실패했으면 그때 보려던 범위의 시작) |
  | `pending-mail` · `mail-failed` | 못 보낸 메일 · 이유. 다음 평일에 보내기만 다시 하고, 보내면 둘 다 지움 |
  | `lock/` · `work/` | 잠금 (죽었거나 2시간이 넘으면 치움) · 작업 폴더 (실행마다 비움) |

- **장비 점검** (`machine.sh` §4) — 켠 장비에서 `gave-up` 이나 `mail-failed` 가 있거나, 주기 + 10일 넘게 끝난 적이 없거나 (켠 시각과 마지막 성공 가운데 늦은 쪽부터), 켠 기록은 있는데 켜짐 파일이 사라졌으면 WARN 입니다. 이름을 바꾸기 전의 켜짐 파일만 남은 장비에서는 새로 켜는 명령을 알립니다
- 로그: `~/Library/Logs/harness-check.log` (1MB 초과 시 `.1` 로 로테이션). 등록 · 해제는 다른 예약과 같이 `make sync` · `make clean`

## oh-my-tmux 주의사항

- `tmux.conf` 는 oh-my-tmux 가 관리 (수정 금지)
- `tmux.conf.local` 만 커스터마이징
- 위치: `~/.config/tmux/` (XDG 표준)

## claude/ 하위 구성

- `claude/settings.json` — Claude Code 글로벌 설정 (hooks, 권한, 환경변수)
- `claude/settings.json` 의 비공개 항목 — 외부 도구가 넣은 훅 · 권한을 git 필터 (`scripts/claude-settings-clean.sh`, 연결은 `make sync`) 가 커밋에서 빼고 장비의 보관 파일에 두었다가 받을 때 다시 합친다. merge · rebase 충돌이 나면 이 파일이 JSON 이 아니게 되어 안전 훅 · 권한이 읽히지 않으니, 풀 때까지 새 Claude 세션을 열지 않는다. 푸는 순서: 충돌 표시를 푼다 → `bash ~/.dotfiles/scripts/claude-settings-clean.sh restore` (비공개 항목을 되살림) → `git add claude/settings.json` → `git rebase --continue` (merge 면 `git commit`). 충돌 표시가 남아 있는 동안 `git add` · `git diff` 는 일부러 실패한다
- 전역 규칙 (언어 · 일하는 방식 · 코딩 스타일) 은 workstyle 플러그인 (socoolbear/cc-marketplace 의 `plugins/workstyle/rules/`) 에 있다. 플러그인의 세션 시작 훅이 `~/.claude/rules/workstyle/` 로 복사하고, Claude Code 가 그 폴더를 사용자 규칙으로 싣는다. dotfiles 는 전역 지시 파일 (`~/.claude/CLAUDE.md`) 을 두지 않는다
- `claude/scripts/` — 설정이 부르는 장비 접착 스크립트 (`statusline-command.sh` — status line, `tmux-claude-state.sh` — tmux 창 목록의 작업 상태 표시, `claude-notify.sh` — 사용자가 할 일이 있을 때만 보내는 터미널 알림 (판정 표는 `claude/Readme.md` 「알림」), `hook-env-check.sh` — 세션 PATH 에 node 가 없으면 경고. node 로 도는 안전 훅이 없는 node 때문에 검사 없이 지나가지 않게 `zsh/zshenv` 의 mise shims · 이 경고 · 장비 점검 §7 로 지킨다 — `claude/Readme.md` 「파괴적 명령 가드」). 에이전트 · 스킬은 플러그인이 맡는다
- 플러그인 — `settings.json` 의 `enabledPlugins` 가 곧 설치 목록이다 (끄는 대신 키째 뺀다). `make sync` 가 `scripts/claude-plugins-sync.sh` 로 빠진 플러그인을 설치하고 `scripts/cc-safety-net-policy.sh` 로 `~/.cc-safety-net/policy.json` 을 확인 · 생성한다. 팀 기능은 `env.CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS` 로 켜서 어떤 방법으로 띄운 세션에서나 쓸 수 있다
- 하네스 재구성 — cc-marketplace 의 `harness-rebuild` 플러그인이 설정을 백업 (`~/backup_dotfiles/harness-rebuild-*`) 하고 최초 설치 상태로 되돌린 뒤 분석 · 재설치 · 검증 · 되돌리기를 하며 상태를 `~/.local/state/harness-rebuild/` 에 남긴다. 원하는 상태는 `settings.json` · `machine.json` · `harness-keep` · `~/.config/claude/harness-rebuild.json` 에서 읽고 `sync_command` (기본 `make -C ~/.dotfiles sync`) 로 dotfiles 를 맞춘다. 새 장비 · 쓰던 장비 모두 dotfiles 의 `scripts/harness-rebuild` 부트스트랩이 마켓플레이스를 등록하고 플러그인을 설치한 뒤 임시 사본을 실행한다. 장비 후처리는 `checks` · `post_apply` 에 넣어 부르는 `scripts/harness-post-checks.sh` (`machine.sh` · `doctor.sh` FAIL · WARN 요약, launchd 미등록이면 `make sync` 후 재점검) 와 `scripts/workspace-refresh.sh` (기본 브랜치 ff-only pull · taskspace 읽기 점검) 가 맡는다 (`docs/setup.md` 「Claude」). 옛 `~/.local/state/harness-reset/` 은 기록으로 남긴다

## `make backup` 의 한계

`make backup` 은 호스트 로컬 데이터 (`~/.gitconfig_local`, `~/.private-exports`, doctor 금지어 목록 `~/.config/dotfiles/sensitive-words`) 와 zsh, vim, idea, tmux, git, ghostty, karabiner, mise, atuin, claude-notify 설정만 백업합니다. 다음은 백업 대상이 아니므로 필요시 직접 처리:

- `~/.claude/` (settings.json 등)

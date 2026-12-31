# 새 장비 셋업 가이드

자동화되지 않는 사전 준비 + 후속 셋업 작업. 패키지 설치 자체는 `make brew` / `make brew-apps` 가 처리합니다.

## 사전 준비

### Homebrew

```shell
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
```

### 패키지 / 앱 (Brewfile)

코어 CLI 도구는 `Brewfile`, GUI 앱은 `Brewfile.apps` 로 분리되어 선언되어 있습니다.

```shell
make brew         # 코어 도구 (formula + tap)
make brew-apps    # GUI 앱 (cask + mas) — 새 장비에서만 선택적으로 실행
```

`Brewfile.apps` 의 GUI 앱은 활성/주석 두 가지로 관리됩니다 — 평소 쓰는 앱은 주석 해제 상태로 자동 설치, 머신별 선택 앱은 주석 처리해두고 필요할 때만 풉니다.

> **Mac App Store 앱 (KakaoTalk, RunCat 등) 은 수동 설치를 권장합니다.** mas-cli 는 Big Sur+ 에서 "이미 다운받은 적 있는 앱" 의 install 에 실패합니다 (Apple private API 제한). App Store 에서 직접 다운로드하세요.

다른 Nerd Font 가 필요하면 [getnf](https://github.com/ronniedroid/getnf) 사용.

### SSH

- **권장**: 1Password SSH agent 활성화 → 키는 1Password 가 관리, dotfiles 에는 `~/.ssh/config` 만 두면 충분
- **대안**: `ssh-keygen -t ed25519 -C "socoolbear"` → 공개키를 GitHub SSH key 에 등록

### 작업 디렉토리

```shell
mkdir -p ~/code ~/.local/bin
```

### Zsh + oh-my-zsh

`make sync` 시 자동 설치되며, 다음 플러그인을 함께 설치합니다.

- `zsh-autosuggestions`
- `zsh-syntax-highlighting`

### 터미널

- Ghostty + Nerd Font (JetBrainsMono 권장)
- SSH 원격 tmux 256색 이슈: `~/.ssh/config` 에 `SetEnv TERM=xterm` 추가

## 셋업 작업

### Shell

- 시크릿 환경 변수: `cp zsh/private.export.example ~/.private-exports` 후 토큰 입력 (NTFY/EXA/GitHub 등). zshrc 가 자동 로드합니다.
- doctor 금지어 목록: 기존 장비의 `~/.config/dotfiles/sensitive-words` (공개 저장소에 들어가면 안 되는 회사·사람 이름, 한 줄에 정규식 하나) 를 옮겨 둡니다. 저장소에 적으면 그 자체로 노출이라 저장소 밖에 둡니다.
- doctor MCP 평문 예외 목록: MCP 설정에 평문이어도 되는 값이 있으면 (로컬 docker 기본 비밀번호 등) `~/.config/dotfiles/mcp-plaintext-allow` 에 `서버:키` 를 한 줄씩 적습니다 (권한 600). 없으면 `machine.sh` 가 그 값을 FAIL 로 올립니다. 서버 이름이 회사 이름을 담을 수 있어 저장소 밖에 둡니다.
- `~/.zsh_history` 마이그레이션은 [migration.md 의 zsh history 섹션](migration.md#zsh-history-동기화-옵션-비교) 참조 (atuin 권장).
- **atuin login** (sync 사용 시): `atuin login -u <username>` → 비밀번호 + sync key 입력. 이어서 `atuin sync` 로 기존 히스토리 가져오기. sync key 는 기존 머신에서 `atuin key` 로 확인.

### Git

- `~/.gitconfig` 는 dotfiles 의 `git/gitconfig` 로 자동 심링크됩니다 (alias / delta / `[include]`).
- 호스트별 user.email / `includeIf` 는 `~/.gitconfig_local` 에 작성:

  ```
  [user]
      name = socoolbear
      email = socoolbear@gmail.com

  [includeIf "gitdir:~/code/work/"]
      path = ~/.config/git/work.gitconfig
  ```

- 기존 `~/.gitconfig` 가 실파일이면 `make sync` 가 마이그레이션 안내 후 중단합니다:
  `mv ~/.gitconfig ~/.gitconfig_local && make sync`
- 디렉토리별로 다른 GitHub 계정을 쓰려면 [github-accounts.md](github-accounts.md) 참조.
- dotfiles `git/gitconfig` 는 `[commit] gpgsign = true` 를 설정합니다. 이 머신에 GPG 키가 없으면 `~/.gitconfig_local` 에 다음을 추가해 끄세요:

  ```
  [commit]
      gpgsign = false
  ```

### mise

`make sync` / `make mise` 가 `mise trust ~/.dotfiles/mise/config.toml` 을 자동 실행합니다 (mise 는 새 config 를 untrusted 로 간주해서 셸 시작 시마다 에러를 띄움). 수동으로 해결해야 할 경우:

```shell
mise trust ~/.dotfiles/mise/config.toml
```

### 앱별 설정

- **Alfred 5**: 플러그인 / Workflow 설정
  - 시스템 설정 → 키보드 단축키 → 서비스 → 텍스트 → Spotlight 검색 보기 → option+cmd+space 로 변경
  - Alfred 단축키 cmd+space 로 변경
  - features > clipboard history > shift+cmd+v 로 변경 및 기타 체크박스 활성
  - **Workflow 설치**: `.alfredworkflow` 파일을 더블클릭하면 Alfred 가 import 다이얼로그 표시
    - **DeepL Translate**: [alexanderwillner/deepl-translate](https://alfred.app/workflows/alexanderwillner/deepl-translate/) 다운로드 → DeepL API key 등록
  - **dotfiles 워크플로우** (`alfred/workflows/*`): Alfred 를 한 번 실행한 뒤 `make sync` 하면 자동 등록
    - Alfred GUI 로 dotfiles 워크플로우를 편집하면 심링크를 따라 dotfiles 의 `info.plist` 가 바로 바뀝니다 → `git diff` 확인 후 커밋
    - Alfred 자체 환경설정 동기화 폴더 (iCloud/Dropbox) 를 쓰는 장비에서는 자동 등록이 안 됩니다 (Makefile 은 기본 경로만 봄)
- **Obsidian**: vault 설정
- **JetBrains**:
  - 터미널 폰트 (JetBrains Mono 13pt)
  - Claude Code plugin: `claude --dangerously-skip-permissions`
  - IdeaVim plugin
  - `cmd + shift + A` 충돌 해결: 설정 → 키보드 단축키 → 서비스 → 텍스트 → "터미널에서 man 페이지 인덱스 검색" off
  - `cmd + esc` 안 눌리는 문제 해결: 설정 → 키보드 단축키 → 미션 컨트롤 → "게임 오버레이" off
- **Claude Code**:
  - 장비 점검 메일: 주 1회 장비 점검 (launchd, 월요일 14:00) 은 `machine.sh` · `doctor.sh --device-only` · 설치된 `harness-rebuild analyze` 진단을 돌리고, 결과를 `claude -p` 로 claude.ai 의 Gmail 커넥터를 써서 `git config user.email` 에게 보냅니다 (analyze 결과는 진단 데이터로만 보고서에 넣고 메일 트리거 아님). 장비마다 Claude Code 로그인 (claude.ai 계정) 과 claude.ai 설정의 Gmail 커넥터 연결이 필요하고, 확인은 `dotfiles-machine-check --test-mail` (시험 메일 한 통). 없으면 메일 대신 다음 점검에 "메일 발송 실패" 가 뜹니다. 점검 보고서는 `~/.local/state/dotfiles-machine-check/{report.json,report.md,last-run}` (디렉토리 700 · 파일 600) 에 남습니다. 스크립트 시험은 `make test` (`scripts/tests/*.test.sh`, CI `check.yml` 도 실행)
  - 예약 작업 (Homebrew 예약 갱신 · 장비 점검 · 자동 갱신 · 하네스 점검) 은 `make sync` 가 그 장비의 홈 경로로 plist 를 만들어 겁니다 (따로 할 일 없음). 시스템 설정 > 일반 > 로그인 항목 및 확장 프로그램 에 작업 이름으로 뜨고, 처음 걸 때 macOS 가 "백그라운드 항목 추가됨" 알림을 띄울 수 있습니다
  - 자동 갱신 (launchd 매일 11:00): `make sync` 가 등록하고, 없는 것 (claude · SwiftBar) 은 건너뜁니다. 메뉴 막대 표시는 SwiftBar 가 있어야 보이고 (`make sleepguard` 가 플러그인 폴더를 지정), 없으면 주 1회 장비 점검 메일로만 알립니다. `~/code` 아래에 taskspace 워크스페이스가 있으면 플러그인 업데이트의 반영 (커밋 · push) 까지 하므로 그때 1Password 승인 창이 뜰 수 있습니다. 등록 직후 `make auto-update` 로 한 번 돌려 `make auto-update-log` 로 확인합니다
  - 하네스 점검 (launchd 평일 15:30): 등록은 모든 장비에 되지만 기본은 꺼짐이라 아무 일도 하지 않습니다. **한 대에서만** `harness-check --enable` 이나 메뉴 막대의 「더 보기」 → 「이 장비에서 점검 켜기」 로 켭니다 (30일마다. 다른 주기는 `--every <일수>`, 7~90일). 켜면 상태와 주기 · 지금 점검하기가 업데이트와 같은 메뉴 막대 항목에 뜹니다 (SwiftBar 가 있을 때. 꺼져 있으면 켜기만). 장비를 바꿀 때는 옛 장비에서 `harness-check --disable` (메뉴의 「이 장비에서 점검 끄기」) 을 먼저 합니다 (`docs/architecture.md` 「하네스 점검」)
  - 브라우저 MCP 는 aside: aside 앱 (dotfiles 밖) 을 먼저 설치하고 `aside` 명령이 PATH 에 잡히는지 (`command -v aside`) 확인한 뒤 `claude mcp add -s user aside -- aside mcp`
- **ngrok**: `ngrok config add-authtoken <token>` 으로 인증 (`~/.config/ngrok/ngrok.yml` 생성). 토큰은 [dashboard.ngrok.com](https://dashboard.ngrok.com/get-started/your-authtoken) 에서 확인
- **BetterDisplay**: 첫 실행 시 화면 녹화 권한 요청 승인 (시스템 설정 → 개인정보 보호 및 보안 → 화면 녹화). Pro 라이선스 키 있으면 메뉴바 아이콘 → Settings → License 에서 입력
- **VS Code / Cursor**: dotfiles 외부 항목
  - `~/Library/Application Support/Code/User/settings.json`
  - `~/Library/Application Support/Code/User/keybindings.json`
  - 확장: `code --list-extensions > extensions.txt`

### Claude

`make sync` 가 `~/.claude/` 하위 (settings.json, scripts) 를 심링크합니다. 전역 규칙은 workstyle 플러그인의 것이라 dotfiles 가 걸지 않습니다 — 플러그인을 설치하면 세션 시작 훅이 `~/.claude/rules/workstyle/` 로 복사하고, 그다음 세션부터 실립니다. 에이전트 · 스킬은 dotfiles 가 아니라 플러그인 (`enabledPlugins`) 이 싣습니다. dotfiles 를 깔 수 없는 장비와 조직 정책 (필요한 플러그인 선언) 은 비공개 워크스페이스 repo 의 `SETUP.md` 를 따릅니다.

하네스 재구성 (`harness-rebuild`): cc-marketplace 플러그인 `harness-rebuild@socoolbear-cc-marketplace` 가 기존 설정을 백업하고 Claude Code 를 최초 설치 상태로 되돌린 뒤 백업을 분석해 필요한 것만 다시 설치 · 복원 · 검증하고 되돌리기 archive 를 남깁니다. 쓰던 장비 · 새 장비(`make fresh` 뒤) 모두 아래 두 줄을 차례로 칩니다 — 먼저 `--check` 로 분석 결과를 보고, 괜찮으면 `--apply` 로 적용합니다. 저장소를 먼저 받지 않으므로 `~/.dotfiles` 가 어느 브랜치 · 커밋이든 같은 명령입니다.

```shell
# 1. 분석만 — 아무것도 바꾸지 않는다
curl -fsSL https://raw.githubusercontent.com/socoolbear/dotfiles/master/scripts/harness-rebuild | bash -s -- --check
# 2. 계획을 보여 주고 확인받은 뒤 적용 (터미널에서 묻는다 — 터미널이 아니면 계획만 보여 준다)
curl -fsSL https://raw.githubusercontent.com/socoolbear/dotfiles/master/scripts/harness-rebuild | bash -s -- --apply
```

- Claude Code 에서는 세션에 시키지 않고 사용자가 프롬프트에 `!` 를 붙여 칩니다 — 세션의 Bash 도구로 치면 안전 훅 (cc-safety-net `analysis.dynamic-shell-source`) 이 내려받은 스크립트 실행을 막습니다 (파이프 · 파일로 받아 실행 모두). `!` 로 친 출력은 대화에 그대로 들어오므로 끝의 요약을 세션이 바로 읽습니다
- 부트스트랩 (`scripts/harness-rebuild`) 이 하는 일: `claude plugin marketplace add https://github.com/socoolbear/cc-marketplace.git --scope user` 로 마켓플레이스 등록 → `claude plugin install harness-rebuild@socoolbear-cc-marketplace --scope user` 로 플러그인 설치 → 설치된 플러그인의 `skills/harness-rebuild/scripts/` 폴더(`harness-rebuild.sh` · `lib/`)를 임시 폴더로 복사해 그 안의 `harness-rebuild.sh` 를 실행. 플러그인을 다시 설치하거나 걷어내도 실행 중인 사본이 사라지지 않습니다
- 인자: 없음 · `--check` 는 `analyze` (읽기만). `--apply` 는 `apply --dry-run` 으로 계획을 보여 주고 터미널에서 확인받은 뒤 `apply --yes` 를 실행합니다 (터미널이 아니면 계획만 보여 주고 적용하지 않습니다). `analyze` · `backup` · `apply [--dry-run] [--yes] [--archive FILE]` · `rollback ARCHIVE [--dry-run] [--yes]` 와 `--config FILE` · `--archive FILE` · `--dry-run` · `--yes` 는 플러그인에 그대로 전달합니다. `--help` 로 도움말을 봅니다
- 이미 받은 저장소에서 직접: `bash ~/.dotfiles/scripts/harness-rebuild --check` · `bash ~/.dotfiles/scripts/harness-rebuild --apply` · `bash ~/.dotfiles/scripts/harness-rebuild rollback <archive>` (`bash ~/.dotfiles/scripts/harness-rebuild --help`)
- 결과 · 상태 · 백업: 보고서 · 계획 · 로그는 `~/.local/state/harness-rebuild/`, 백업 archive 는 `~/backup_dotfiles/harness-rebuild-<날짜>-<시각>-<장비>.tar.gz` 에 남습니다. 옛 `~/.local/state/harness-reset/` 은 옛 기록으로 남겨 두고 새 동작은 읽지 않습니다. 되돌리기는 `rollback <archive>` 로 하고 `--dry-run` 으로 먼저 확인합니다
- 장비별 설정 `~/.config/claude/harness-rebuild.json` (장비 로컬, dotfiles 밖 — 비공개 workspace 경로를 여기 적는다. 없으면 기본값):

  ```json
  {
    "dotfiles_dir": "~/.dotfiles",
    "sync_command": "make -C {dotfiles_dir} sync",
    "workspace_dirs": ["~/code/personal"],
    "keep_plugins": [],
    "keep_marketplaces": [],
    "keep_skills": [],
    "keep_mcp": [],
    "drop_mcp": [],
    "drop_skills": [],
    "post_apply": "",
    "checks": [
      "bash $HOME/.dotfiles/scripts/harness-post-checks.sh",
      "bash $HOME/.dotfiles/scripts/workspace-refresh.sh $HOME/code/personal"
    ]
  }
  ```

  `sync_command` 는 apply 마지막에 부르는 dotfiles 동기화 명령입니다 (기본 `make -C {dotfiles_dir} sync` — `make sync` 가 심링크 · 플러그인 설치 · cc-safety-net 정책 파일 생성을 합니다). `post_apply` 는 적용 뒤 부를 명령 (문자열), `checks` 는 적용 뒤 검증 명령 목록 (배열) 입니다. 장비 점검은 `checks` 에 `bash $HOME/.dotfiles/scripts/harness-post-checks.sh` 를 넣습니다 — `machine.sh` · `doctor.sh` 를 돌려 FAIL · WARN 줄만 경고로 알리고, launchd 예약 작업 미등록이 보이면 `make -C $HOME/.dotfiles sync` 를 한 번 더 돌린 뒤 다시 점검합니다. workspace 후처리는 `bash $HOME/.dotfiles/scripts/workspace-refresh.sh <dir>...` (예: `$HOME/code/personal` — 여러 폴더를 넘길 수 있습니다) 를 `checks` 또는 `post_apply` 에 넣습니다 — 기본 브랜치에 있을 때만 `git pull --ff-only` 하고, 그 루트와 바로 아래 폴더의 taskspace 워크스페이스를 설치된 taskspace 플러그인으로 읽기만 점검해 남은 것을 경고로 알립니다. 두 스크립트 모두 점검 실패를 경고로만 알리고 exit 0 이라 `checks` 에 넣어도 적용을 멈추지 않습니다. `sync_command` 를 바꾸면 `make sync` 가 하는 cc-safety-net 정책 확인을 `post_apply` 에 `bash $HOME/.dotfiles/scripts/cc-safety-net-policy.sh` 로 넣습니다. `workspace_dirs` 는 분석 입력으로만 읽고 변형하지 않습니다. 장비별로 지킬 것 · 버릴 것은 여기의 `keep_*` · `drop_*` 와 `~/.config/claude/harness-keep` · `~/.config/claude/machine.json` · dotfiles `claude/settings.json` 을 함께 읽어 정합니다
- `~/.config/claude/harness-keep` 은 장비 로컬 지킬 목록입니다 (한 줄에 이름 하나, `#` 뒤는 주석, 빈 줄 · 앞뒤 공백 무시). 모든 지울 목록 (플러그인 · 마켓플레이스 · MCP · 스킬 · 경로 · 링크) 에서 빠집니다 — 플러그인은 `이름@마켓플레이스` (그 마켓플레이스도 함께 지킴), 경로는 `~/…`, 스킬은 이름. 파일이 없으면 지키는 것 없이 갑니다. `~/.config/claude/machine.json` 의 `enabledPlugins` · `extraKnownMarketplaces` 와 dotfiles `claude/settings.json` 의 `enabledPlugins` · `extraKnownMarketplaces` 도 지킬 목록 · 원하는 상태로 읽습니다

`make sync` 는 끝에서 `scripts/claude-plugins-sync.sh` 를 불러 공용 `settings.json` 에서 켠 플러그인 중 이 장비에 없는 것을 설치하고, `scripts/cc-safety-net-policy.sh` 로 `~/.cc-safety-net/policy.json` 을 확인 · 생성합니다 (`claude` · `jq` 가 없으면 건너뛰고 안내 — 설치 뒤 `make sync` 를 다시 실행).

plugin 관리는 `/plugin` 명령어로 일원화 — 변경사항은 committed `settings.json` 에 자동 기록되어 모든 장비에 동기화됩니다. 설정이 필요한 plugin 을 켜 두면 설정하지 않은 장비에서 MCP 연결 실패가 매 세션 나므로, 장비마다 다른 plugin (예: 회사 장비의 datadog) 은 공용 목록에 넣지 않고 `~/.config/claude/machine.json` 에서 켭니다 — `/plugin` 으로 켜면 공용 `settings.json` 이 바뀝니다. 자세한 사용법은 `claude/Readme.md`. `~/.claude/settings.local.json` 은 사용자 수준에서 읽히지 않습니다.

프로젝트 로컬 skill (`.claude/skills/`, dotfiles repo 안에서만 트리거):

- `dotfiles-doctor` — 민감 정보 · 끊긴 링크 · Makefile 매핑 · 문법을 `doctor.sh` 로 점검해 FAIL 을 고칩니다. 이 장비의 상태 (MCP 평문 비밀값 · 폐기된 MCP 패키지 · 플러그인 정합 · 예약 작업 · 비밀값 사본 · 비대화형 셸의 node) 는 `machine.sh` 로 점검해 보고만 합니다. "dotfiles 점검", "doctor" 같은 표현으로 트리거됩니다.

### 잠자기 방지 (sleepguard)

뚜껑을 닫아도 (clamshell) 맥이 잠들지 않게 하는 메뉴바 토글입니다. SwiftBar 플러그인 `swiftbar/sleepguard.5s.sh` 로 동작하고, 자동 갱신 · 하네스 점검도 같은 항목에 보입니다 ([메뉴의 모양](architecture.md#자동-갱신-launchd--메뉴-막대)). 켜져 있으면 주황색 커피잔, 꺼져 있으면 회색 달이고, 오른쪽 아래의 작은 배지는 자동 갱신 · 점검의 것입니다.

```shell
make brew-apps     # SwiftBar 설치 (cask "swiftbar")
make sync          # 플러그인 + ~/.local/bin/sleepguard 심링크
make sleepguard    # sudoers 룰 등록 + SwiftBar 플러그인 폴더 지정 (관리자 비밀번호 1회)
```

`caffeinate` 는 sudo 없이 되지만 clamshell 을 막지 못합니다. 그래서 `pmset -a disablesleep` 이 필요하고, 그래서 root 권한이 필요합니다. `make sleepguard` 가 `/etc/sudoers.d/pmset-sleep` 에 **해당 두 명령만** NOPASSWD 로 허용하는 룰을 만듭니다 (와일드카드 없음, `visudo -cf` 검증 통과 후에만 설치).

> `make sleepguard` 는 비밀번호를 묻기 때문에 `fresh` / `sync` 에 포함되지 않습니다. 새 장비에서 1 회만 실행하세요.

메뉴바 아이콘의 「켜기」 에서 **1시간 / 4시간 / 무제한** 중 골라 켭니다. `SleepDisabled` 는 재부팅해도 유지되므로, 켠 채 잊고 배터리 상태로 가방에 넣으면 발열·방전 위험이 있습니다. 그래서 시간을 지정해 켜면 플러그인의 5 초 폴링이 만료를 확인해 스스로 해제합니다.

수동 원복과 룰 제거:

```shell
sudo pmset -a disablesleep 0        # 지금 즉시 해제
sudo rm /etc/sudoers.d/pmset-sleep  # NOPASSWD 룰 제거 (make clean 은 건드리지 않음)
```

SwiftBar 첫 실행 시 플러그인 폴더를 물으면 `~/.swiftbar-plugins` 를 지정하세요 (`make sleepguard` 가 `defaults` 로도 지정하지만, 앱이 먼저 뜬 경우 재시작이 필요합니다).

SwiftBar 메뉴의 "Disable Plugin" 으로 끄면 항목이 메뉴 막대에서 사라져 다시 켤 메뉴가 없고, **시간을 정해 켠 잠자기 방지도 저절로 풀리지 않습니다**. 되살리려면 `defaults delete com.ameba.SwiftBar DisabledPlugins && killall SwiftBar; open -a SwiftBar` (끈 항목 전부 되살림). 새로 추가한 플러그인이 안 보일 때도 SwiftBar 를 다시 켜면 읽습니다.

## 선택 사항

- **macOS 시스템 기본값**: `make macos` 가 처리 (`macos/defaults.sh`)
- **oh-my-zsh agnoster 테마**: [멀티라인 설정 gist](https://gist.github.com/socoolbear/d59447cfaffc24ee914e27fe3019cd81)
- **Karabiner-Elements**: `Brewfile.apps` 에 포함 (`make brew-apps` 가 설치). 설정은 `karabiner/` 가 자동 심링크

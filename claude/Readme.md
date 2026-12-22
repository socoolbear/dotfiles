# claude/ 메모

## MCP
- MCP 서버는 `claude mcp add -s user` 로 등록한다 (저장 위치는 `~/.claude.json` — dotfiles 관리 밖).
  `~/.mcp.json` 은 **상위 디렉토리 프로젝트 설정** 으로 동작해서 `$HOME` 밖 (외장 볼륨 등) 에서는 서버가 하나도 안 뜨고,
  프로젝트마다 승인 프롬프트도 뜨므로 쓰지 않는다 (2026-10-09 사용자 결정).
- `server-filesystem` 은 넣지 않는다. Claude Code 는 MCP roots 를 지원해서
  **CLI 인자로 준 디렉토리를 세션 launch 디렉토리로 치환**해 버리므로 인자가 무의미하고,
  내장 도구와 범위가 겹친다. 특정 디렉토리를 열려면 `--add-dir` / `additionalDirectories`.
- DB MCP 의 비밀 값은 `mcp-secret-env` 가 1Password 에서 꺼내 키체인에 7일 보관한다 (2026-12-09 사용자 결정 — 주 1회 `1p-warmup` 으로 미리 갱신, 남은 시간은 `mcp-secret-env --status`).
  되돌리려면 `scripts/mcp-secret-env.sh` 의 `CACHE_SECONDS` 를 `28800` (8시간) 으로. 자세한 것은 [docs/secrets.md](../docs/secrets.md) 「1Password 인증 창 줄이기」.

## 모델 — 기본 Opus, Fable 은 반박 검토 · 깊은 조사만 (2026-12-22 사용자 결정)
- 대화형 메인 세션은 Opus 로 확정 (2026-12-22 — 12-09 부터의 한 주 시험을 비교 측정 없이 닫음. Opus 5.6 이 코딩 · 에이전트 벤치마크에서 Fable 5.2 를 앞서고 공식 안내도 대부분 Opus 5.6 으로 시작). 원인 분석 · 설계 검토 · 해석이 어려운 계획도 Opus. Fable 은 계획 검증의 반박 검토와 몇 시간 걸리는 여러 단계의 깊은 조사에만 쓴다 (전역 규칙). Opus 가 놓친 원인 · 설계 결함을 Fable 이 잡은 일이 나오면 그 종류를 Fable 로 되돌린다
- Fable 메인이 필요하면 `claude --model fable` (`cc --model fable` · `cct … --model fable` 도 같다 — 함수는 `--model` 이 있으면 손대지 않는다). 기본을 Fable 로 되돌리려면 `zsh/zshrc` 의 `_claudeMainModel=fable` 과 taskspace task-intake 의 `session-model.sh` 기본값
- `settings.json` 의 `"model": "opus"` 는 그대로 둔다 — `claude -p` · SDK 세션 (봇 · 스크립트) 이 이 값을 쓴다
- 대화형으로 여는 세션만 `zsh/zshrc` 의 `claude` 함수가 `--model <_claudeMainModel>` (지금 `opus`) 을 붙인다 (`cc` · `cct` 도 거친다). `--model` · `-p` · 하위 명령 · 버전 · 도움말 · 재개 (`--resume` · `-c` — 저장된 모델을 따른다) · `--bg` · 터미널이 아닌 입출력에는 붙이지 않는다. 함수를 거치지 않으려면 `command claude`
- tmux `new-window` 처럼 `.zshrc` 를 읽지 않는 셸로 띄우는 명령에는 `--model` 을 직접 쓴다 (taskspace task-intake · sessions child-session 의 `spawn.sh --model`)
- 서브에이전트 · 팀원 (2026-12-07 사용자 결정): `env.CLAUDE_CODE_SUBAGENT_MODEL=opus` — Fable 세션이 띄우는 서브에이전트 · 팀원이 모델을 물려받지 않고 Opus 로 뜬다. 에이전트 정의 · 호출에 모델을 준 것은 그대로 따른다
- effort: 사용자 settings 의 최상위 `effortLevel` 은 최신 모델에서 무시된다 (공식 문서 model-config). 모델별로 `modelSettings."<모델 ID>".effortLevel` 에 둔다
- Fable 쉼 (2026-12-06): Fable 이 바닥나 재충전을 기다리는 동안 `fable off [기간 — 5h · 90m · 14:30, 기본 5h]` → Fable 로 띄우려던 새 세션 (`_claudeMainModel=fable` 인 대화형 세션 · `fable` 을 준 task-intake 태스크 세션 · `spawn.sh --model fable` 자식) 이 Opus 로 뜨고 status line 에 `Fable쉼~HH:MM`. `fable on` 으로 끝내고 `fable status` 로 본다. 스위치는 `${XDG_STATE_HOME:-~/.local/state}/claude/fable-paused-until` (첫 줄 끝나는 epoch 초, `CLAUDE_FABLE_PAUSE_FILE` 로 덮음) 하나이고, workstyle 플러그인의 StopFailure 훅이 Fable 세션의 한도 오류 때 5시간으로 자동으로 켠다. 떠 있는 Fable 세션은 그 세션에서 `/model opus`. `fallbackModel` 은 사용량 한도에는 전환하지 않는다 (공식 문서 model-config)
- boost (2026-12-22): 켜 둔 동안 Claude 세션이 판단이 드는 일을 Fable 로 맡긴다. 사용자가 직접 켜고 끈다 — `boost on [기한 — 24h · 90m · 1h30m · 2d · 14:30 · 2027-01-04T09:00 · 2027-01-04 (그날 00:00), 기본 24h]`, `boost off`, `boost` (상태). 켜져 있으면 status line 에 `boost~MM-DD HH:MM`, 열린 세션은 다음 메시지부터 따른다. Fable 쉼이 함께 켜져 있으면 쉼이 먼저라 Opus 로 돌고 status line 에도 쉼만 보인다. DeepSeek 모드 (`ds on`) 는 둘보다 먼저라 켜 둔 동안 boost 는 적용되지 않고, `boost` 상태가 그렇게 알리며 status line 에는 `DeepSeek모드` 만 보인다. 스위치는 `${XDG_STATE_HOME:-~/.local/state}/claude/boost-until` (첫 줄 끝나는 epoch 초, 둘째 줄 `manual`, `CLAUDE_BOOST_FILE` 로 덮음) 하나이고, 이 파일을 읽어 세션에 알리는 것은 workstyle 플러그인의 훅이다

## 새 장비에서 따로 옮길 것
- `~/.config/claude/machine.json` — 장비별 Claude 설정 (dotfiles 관리 밖). `cc`·`cct` (`zsh/zshrc` 의 `claudeTeam`) 가 이 파일이 있으면 `--settings` 로 덧붙인다
  - 만들기: `mkdir -p ~/.config/claude` 후 JSON 작성. `--settings` 는 명령줄 설정이라 사용자·프로젝트 설정보다 우선하고, `enabledPlugins` 는 키 단위로 덮인다 (2.1.310 시험)
  - 회사 장비 예: `{"enabledPlugins": {"datadog@claude-plugins-official": true}}` — datadog 은 공용 목록에 넣지 않고 쓰는 장비에서만 켠다 (2026-10-25 사용자 결정). `/plugin` 으로 켜면 공용 `settings.json` (심링크) 이 바뀌므로 machine.json 으로만 켠다
  - `claude` 를 직접 띄우거나 IDE 에서 띄우면 적용되지 않는다. `~/.claude/settings.local.json` 은 사용자 수준에서 읽히지 않으므로 쓰지 않는다 (2.1.310 시험)
  - 하네스 재구성: `harness-rebuild` 플러그인의 `apply` 는 여기서 켠 플러그인 (`enabledPlugins` 가 `true`) 과 선언한 마켓플레이스 (`extraKnownMarketplaces`, 켠 플러그인의 마켓플레이스 포함) 를 지울 목록에서 뺀다 — 이 장비에만 둘 플러그인은 여기 적는다. datadog 처럼 지울 목록과 겹치면 여기가 이긴다. MCP · 스킬 · 경로까지 지키려면 `~/.config/claude/harness-keep` (이 플러그인이 읽는 장비 로컬 지킬 목록 — 한 줄에 이름 하나, 모든 지울 목록에서 뺀다) 또는 `~/.config/claude/harness-rebuild.json` 의 `keep_*` · `drop_*` 에 적는다 (`docs/setup.md` 「Claude」)

## 점검과 시험
- 주 1회 장비 점검 (launchd 월요일 14:00, `scripts/machine-check-scheduled.sh`) 은 `machine.sh` → 고치기(고치면 `machine.sh` 만 재실행) → `doctor.sh --device-only` → 설치된 `harness-rebuild analyze --usage --json` 진단 순으로 돈다. analyze 의 휴리스틱은 진단 데이터로만 보고서에 들어가고 메일 트리거가 아니다
- 보고서: `~/.local/state/dotfiles-machine-check/{report.json,report.md,last-run}` (디렉토리 700 · 파일 600). 메일 발송 실패 표시는 같은 폴더의 `mail-failed`. 로그: `~/Library/Logs/dotfiles-machine-check.log` (`make machine-check-log`)
- 저장소 점검은 CI `check.yml` 이 `doctor.sh --repo-only` 와 스크립트 시험 (`scripts/tests/*.test.sh`) 을 push · PR · 주 1회 돌린다. 로컬 시험은 `make test` (모두 가짜 HOME · 가짜 명령 — 실제 Gmail · 장비 설정은 건드리지 않음)

## 파괴적 명령 가드 — cc-safety-net 시험 (2026-11-21 ~ 11-28)
- 권한 확인 없이 뜨는 세션에서 `rm -rf` · `git reset --hard` · force push · `git clean -f` · `git branch -D` · `git checkout --` · `find -delete` · `curl | bash` 를 PreToolUse 훅으로 막는다. 플러그인 `cc-safety-net@cc-marketplace` (kenryu42/cc-marketplace, 검토한 판에 머물게 `autoUpdate: false` — 검토한 판은 v2.8.1 · v2.9.1 · v2.9.2. 먼저 깐 장비는 2.8.1 에 머물고, 2026-12-07 ~ 08 에 새로 등록한 장비는 2.9.1, 12-08 뒤에 새로 등록한 장비는 2.9.2 가 깔린다). 임시 폴더 아래 `rm -rf`, `--force-with-lease`, `git worktree remove` (--force 없이) 는 통과한다
- 고른 이유: destructive_command_guard 는 라이선스가 Anthropic 과 그 대리인의 실행·분석을 금지하고, 설치 스크립트가 바이너리를 받아 `settings.json` · `.zshrc` 를 고친다. cc-safety-net 은 MIT, 의존성 없는 node 번들이고 네트워크를 쓰지 않으며, 훅이 쓰는 파일은 `~/.cc-safety-net/` 뿐이다. 분석 중 오류가 나면 막는다 (fail-closed)
- node 가 PATH 에 있어야 돈다 — 훅은 `node …cc-safety-net.js` 를 claude 프로세스의 PATH 로 `/bin/sh` 에서 부른다. Slack 봇 · 터미널 앱이 짧은 PATH (launchd 의 `/usr/bin:/bin:/usr/sbin:/sbin`) 의 비대화형 셸 (`zsh -c` · `zsh -lc`) 로 띄운 세션은 node 가 없어 훅이 `node: command not found` (127) 로 끝나고, Claude Code 는 이것을 막지 않는 오류로 보고 검사 없이 통과시킨다 (2026-12-05 확인 — 위 fail-closed 는 node 가 돈 뒤의 이야기다). 세 겹으로 지킨다
  - `zsh/zshenv` 가 mise shims 를 PATH 앞에 넣는다 — node 는 zshrc 의 `mise activate` 로만 들어와 비대화형 셸에는 없었다. mise 문서는 로그인 프로필의 `mise activate --shims` 를 권하지만 `zsh -c` 는 프로필을 읽지 않아 모든 zsh 가 읽는 zshenv 에 둔다 (mise 를 부르지 않고 폴더만 봄). 대화형 셸은 `mise activate` 가 실제 설치 폴더를 그 앞에 둬 그대로다
  - 세션 시작 훅 `claude/scripts/hook-env-check.sh` 가 훅과 같은 PATH 에서 `node --version` 이 실패하면 경고를 띄우고 모델에게 첫 답에서 알리게 한다 (막지는 않음)
  - 장비 점검 (`machine.sh` §7) 이 짧은 PATH 의 `zsh -c` · `zsh -lc` 에서 node 를 못 찾으면 FAIL
- 비밀 파일 보호와 원격 브랜치 삭제 · 로컬 브랜치 강제 삭제 규칙은 끈다 — `~/.cc-safety-net/policy.json` 에 `{"version": 1, "secret_protection": {"enabled": false}, "destructive_command_protection": {"overrides": {"git.push-delete": "off", "git.branch-force-delete": "off"}}}`. 켜 두면 `.env` 읽기·수정 (`op inject` 포함) 이 막힌다. 정책 파일은 링크로 두지 않고 dotfiles 밖 로컬 파일로 둔다 (dotfiles 변경에 따라 정책이 바뀌지 않게 — 2.9.x 가드는 링크를 따라 읽는다)
  - `git.push-delete` · `git.branch-force-delete` 끄기: 사용자가 승인한 원격 브랜치 삭제 (`git push --delete` 등) 와 로컬 브랜치 강제 삭제 (`git branch -D`) 를 세션이 직접 하게 한다 (2026-12-09 사용자 결정). 그 장비의 모든 세션 · 저장소에서 원격 브랜치 · 태그 삭제와 로컬 브랜치 강제 삭제가 막히지 않는다 — force push (`git.push-force`) · 작업 폴더 밖 재귀 삭제는 그대로 막히고, 삭제에 사용자 승인이 필요하다는 것은 전역 규칙이 맡는다. 되돌리려면 그 항목을 지운다
  - 먼저 정책 파일을 만든 장비는 `scripts/cc-safety-net-policy.sh` (`make sync` 끝이 부르고 `harness-rebuild` apply 도 `sync_command` 로 `make sync` 를 부른다) 가 덮어쓰지 않고, 두 항목 가운데 없는 것이 있으면 그 항목을 짚어 직접 더하라고 경고한다
- 새 장비 · 쓰던 장비: `make sync` 는 마켓플레이스를 등록하지 않고, 끝에서 `scripts/cc-safety-net-policy.sh` 로 위 `policy.json` 을 확인 · 생성한다 (없을 때만, 깔린 판이 검토한 판일 때만 — 폴더 700 · 파일 600). 판이 다르거나, 커밋을 적어 둔 판 (2.9.2 — upstream `plugin` 브랜치 `53ea55a3`) 의 깔린 커밋 (`installed_plugins.json` 의 `gitCommitSha`) 이 다르거나, 정책 파일이 링크면 만들지 않고 경고하니 그때만 손으로. `make fresh` 뒤에는 하네스 재구성 부트스트랩 `scripts/harness-rebuild` 를 쓴다 — 먼저 `curl -fsSL https://raw.githubusercontent.com/socoolbear/dotfiles/master/scripts/harness-rebuild | bash -s -- --check` 로 분석 결과를 보고 (남길 것은 `~/.config/claude/harness-keep` · `~/.config/claude/harness-rebuild.json` · `~/.config/claude/machine.json` 에 적음), 괜찮으면 같은 줄의 `--apply` (`apply --dry-run` 으로 계획을 보여 주고 터미널에서 한 번 묻는다 — 터미널이 아니면 계획만. Claude Code 프롬프트에서는 `!` 를 붙여 친다 — 세션의 Bash 도구로는 안전 훅이 막는다. 절차는 `docs/setup.md` 「Claude」) 가 마켓플레이스 등록 · `harness-rebuild@socoolbear-cc-marketplace` 플러그인 설치 · 설치된 플러그인 실행을 한다. 부트스트랩은 상시 남고, 결과 · 계획은 `~/.local/state/harness-rebuild/`, 백업은 `~/backup_dotfiles/harness-rebuild-*.tar.gz`, 되돌리기는 `rollback <archive>` 로 한다. 옛 `~/.local/state/harness-reset/` 은 기록으로 남겨 둔다
- v2.9.1 검토 (2026-12-07, 두 판의 설치 사본과 원본 저장소 태그 사이 소스를 읽어 비교 — 실행 검증 아님): 삭제 · git 파괴 명령 · 우회 감지 규칙과 정책 파일 형식은 그대로, 네트워크 호출 없음, Claude Code 에서 새로 막는 것 없음 (추가분은 다른 도구 · PowerShell · Linux 전용). 약해진 곳은 비밀 파일 보호 단계 안의 두 군데 (표준 모드에서 한 줄 인터프리터 코드 속 맨 단어, 리스트로 넘긴 실행 인자 밖의 문자열) 뿐이고 위 정책 파일로 그 단계를 끄므로 닿지 않는다 — 비밀 파일 보호를 다시 켤 때는 이 둘을 먼저 볼 것. 더 새 판이 깔린 장비는 `scripts/cc-safety-net-policy.sh` 가 정책 파일을 만들지 않고 알리니, 그 판을 같은 기준으로 본 뒤 스크립트의 검토한 판에 더한다
- v2.9.2 검토 (2026-12-09, upstream `plugin` 브랜치 `53ea55a3`): 정책 파일 위치 · 형식 · 훅 진입은 그대로. 약해진 곳: `node -e` · `python3 -c` 한 줄 코드 안에서 이름만 나온 스크립트 파일을 열어 검사하지 않는다 (한 줄 코드에 직접 적힌 파괴 명령은 그대로 막힘, upstream RR-16). 풀린 제한: 1 MiB 넘는 입력도 검사한다 (전체 8 MiB 제한은 남음). `scripts/cc-safety-net-policy.sh` 는 이 판에 한해 깔린 커밋까지 맞을 때만 정책 파일을 만든다 (`SAFETY_NET_REVIEWED_COMMITS`)
- 알려진 문제 (v2.8.1): 현재 폴더·저장소 루트에 대한 `rm -rf` 는 `rm.git-metadata` 로 판정되지만 메시지를 만들다 오류가 나서 화면에는 `analysis.failed-closed` 로 보인다 (막히는 결과는 맞고, 기록에는 원래 규칙이 남는다)
- 기록: `~/.cc-safety-net/logs/<cwd>/<YYYY-MM>/<UTC 날짜>-<세션>.jsonl` 에 Bash 판정이 허용·차단 모두 남는다 (비밀 값 가림, 30일 보관, 로컬만)
- 11-28 판단: 아래로 차단 목록을 뽑아 한 건씩 "평소 하려던 일을 막았는가 (잘못 막음)" 를 본다. 잘못 막은 건이 규칙 하나에 몰리면 그 규칙만 끄고 (`policy.json` 의 `destructive_command_protection.overrides` 에 `"<규칙>": "off"`), 여러 규칙에 걸쳐 주에 3건을 넘거나 막혀서 일이 멈춘 적이 있으면 뺀다
  ```bash
  jq -r 'select(.decision=="deny" and .ts>="2026-11-20T23:00" and (.cwd // "" | test("/scratchpad/") | not)) | [.ts[0:16], .ruleId, .cwd, .command[0:80]] | @tsv' ~/.cc-safety-net/logs/*/*/*.jsonl
  ```
- 끄기: `settings.json` 의 `"cc-safety-net@cc-marketplace"` 를 `false` 로 바꾼다 (새 세션부터). 완전히 빼려면 그 줄과 `extraKnownMarketplaces.cc-marketplace` 를 지우고 `claude plugin uninstall cc-safety-net@cc-marketplace` · `claude plugin marketplace remove cc-marketplace` (둘 다 `settings.json` 을 다시 쓰니 뒤에 diff 확인), `rm -rf ~/.cc-safety-net`

## 알림
- 세션 열댓 개가 턴마다 "작업 완료" · "확인 필요" 를 보내 알림이 쏟아지던 것을, 사용자가 무언가 해야 할 때만 보내게 바꿨다 (2026-12-09). 훅 넷 (`Stop` · `Notification` · `StopFailure` · `PreToolUse` 의 `AskUserQuestion|ExitPlanMode`) 이 `scripts/claude-notify.sh <stop|notification|stop-failure|ask>` 를 부르고, 스크립트가 훅 입력으로 알릴지 정해 터미널 알림 (OSC 777, Ghostty) 을 보낸다
- 본문 꼴: `<세션 이름> · <내용>`. 세션 이름은 tmux 안이면 pane 제목에서 앞의 장식 글자 (`✳ ` 등) 를 뗀 것 (비면 창 이름), 밖이면 작업 폴더 이름. 내용은 120자에서 자른다
- 놓치는 것이 더 큰 문제라 애매하거나 판단에 실패하면 보낸다 — jq 가 없거나 입력을 해석하지 못하면 옛 문구 ("작업 완료" · "확인 필요") 로 보낸다

| 언제 | 알림 | 이유 코드 |
|---|---|---|
| 턴 끝 — 서브에이전트 · 팀원 | 안 보냄 | `agent` |
| 턴 끝 — 마지막 답의 `**사용자 몫**:` 값이 `없음` 이 아님 (`[대기] …` 포함) | `사용자 몫: <첫 항목>` | `owed` · `owed-remind` |
| 턴 끝 — 사용자 몫이 `없음` 인데 꼬리표 앞 마지막 두 줄에 `?` 로 끝나는 줄이나 부탁 말투 (`주세요` · `주십시오` · `부탁드`) 가 있음 | 맞은 줄 (둘 다 맞으면 뒤 줄) | `question` |
| 턴 끝 — 꼬리표가 없고 마지막 두 줄에 `?` 나 요청 말투 (`주세요` · `할까요` · `승인` 등) | 그 줄 | `question` |
| 턴 끝 — 그 밖 (할 일 없이 끝남) | 완료 알림 설정을 따름 (기본 안 보냄) | `done` · `done-main` · `done-always` |
| 질문 창 (`AskUserQuestion`) · 계획 승인 (`ExitPlanMode`) — 서브에이전트 것도 | `질문: <첫 질문>` · `계획 승인 대기` | `ask` |
| 권한 창 등 `Notification` | `확인 필요 — <message>` | `needs-input` |
| `Notification` 중 정보성 (`idle_prompt` · `auth_success` · `elicitation_complete` · `elicitation_response` · `agent_completed` · `quota_auto_resume_fired`) | 안 보냄 — 이 목록 밖의 종류 (새로 생긴 것 포함) 는 전부 보낸다 | `info` |
| 오류로 멈춤 (`StopFailure`) | `오류로 멈춤 — <사용 한도 · 결제 · 크레딧 · 로그인 필요 · 서버 오류 · 출력 길이 한도 · error 값>` | `failure` |

- 되풀이 거르기 (`dup`): 같은 사용자 몫은 턴마다 되풀이되므로 새 값 (처음이거나 마지막으로 알린 것과 다름) 만 바로 보내고, 같은 값이거나 `[대기]` 로 시작하는 값은 마지막 사용자 몫 알림에서 60분 넘게 지났을 때만 다시 보낸다 (`owed-remind`). 같은 질문 본문은 10분 안이면, 질문 창 뒤 20초 안에 오는 권한 알림 (질문 창이면 약 6초 뒤 한 번 더 온다) 은 거른다
- 설정 (환경 변수 — `settings.json` 의 `env` 에는 아직 넣지 않았다)
  - `CLAUDE_NOTIFY_DONE` — 할 일 없이 끝난 턴: `never` (기본, 안 보냄) · `main` (메인 세션이 일을 다 끝냈을 때만 "작업 완료": 하위 세션이 아니고 (`CHILD_SESSION_MAIN` 이 빔), `**다음**:` 값이 `없음` 이고, 실행 중인 백그라운드 작업이 없을 때) · `always` (턴마다 "작업 완료" — 옛 동작)
  - `CLAUDE_NOTIFY_REPEAT_MIN` — 같은 사용자 몫을 다시 알리는 간격 (분, 기본 60)
  - `CLAUDE_NOTIFY_STATE_DIR` — 판정 기록 · 상태 폴더 (기본 `~/.local/state/claude-notify`)
  - 시험용: `CLAUDE_NOTIFY_SINK=<파일>` (알림 대신 파일에 한 줄), `CLAUDE_NOTIFY_LABEL` (세션 이름 덮어쓰기), `CLAUDE_NOTIFY_NOW=<epoch 초>` (지금 시각 덮어쓰기)
- 판정 기록: `~/.local/state/claude-notify/log` 에 판정마다 한 줄 (시각 · 세션 이름 · pane · event · `send`/`skip` · 이유 코드 · 본문, TAB 구분). 거른 것도 남으므로 놓친 알림은 여기서 찾는다 — 예: `awk -F '\t' '$5 == "skip"' ~/.local/state/claude-notify/log | tail`. 2000줄을 넘으면 뒤 1000줄만 남긴다. 세션별 중복 판정 상태는 임시 폴더 `${TMPDIR:-/tmp}/claude-notify-last/<session_id>` 에 둔다 (한 시간짜리 상태라 OS 가 치우게 두고 스크립트는 파일을 지우지 않는다. `CLAUDE_NOTIFY_STATE_DIR` 을 줬으면 그 아래 `last/`)
- 시험: `bash claude/scripts/claude-notify.test.sh` (훅과 같은 macOS 기본 bash 로는 `NOTIFY_BASH=/bin/bash /bin/bash claude/scripts/claude-notify.test.sh`). 알림을 띄우지 않고 tmux 를 부르지 않는다

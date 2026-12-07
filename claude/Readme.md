# claude/ 메모

## MCP
- MCP 서버는 `claude mcp add -s user` 로 등록한다 (저장 위치는 `~/.claude.json` — dotfiles 관리 밖).
  `~/.mcp.json` 은 **상위 디렉토리 프로젝트 설정** 으로 동작해서 `$HOME` 밖 (외장 볼륨 등) 에서는 서버가 하나도 안 뜨고,
  프로젝트마다 승인 프롬프트도 뜨므로 쓰지 않는다 (2026-10-09 사용자 결정).
- `server-filesystem` 은 넣지 않는다. Claude Code 는 MCP roots 를 지원해서
  **CLI 인자로 준 디렉토리를 세션 launch 디렉토리로 치환**해 버리므로 인자가 무의미하고,
  내장 도구와 범위가 겹친다. 특정 디렉토리를 열려면 `--add-dir` / `additionalDirectories`.

## 모델 — 해석은 Fable · 실행은 Opus (2026-12-05 사용자 결정)
- `settings.json` 의 `"model": "opus"` 는 그대로 둔다 — `claude -p` · SDK 세션 (봇 · 스크립트) 이 이 값을 쓴다
- 대화형으로 여는 세션만 `zsh/zshrc` 의 `claude` 함수가 `--model fable` 을 붙인다 (`cc` · `cct` 도 거친다). `--model` · `-p` · 하위 명령 · 버전 · 도움말 · 재개 (`--resume` · `-c` — 저장된 모델을 따른다) · `--bg` · 터미널이 아닌 입출력에는 붙이지 않는다. 함수를 거치지 않으려면 `command claude`
- tmux `new-window` 처럼 `.zshrc` 를 읽지 않는 셸로 띄우는 명령에는 `--model` 을 직접 쓴다 (taskspace task-intake · sessions child-session 의 `spawn.sh --model`)
- 서브에이전트 · 팀원 (2026-12-07 사용자 결정): `env.CLAUDE_CODE_SUBAGENT_MODEL=opus` — Fable 메인이 띄우는 서브에이전트 · 팀원이 모델을 물려받지 않고 Opus 로 뜬다. 에이전트 정의 · 호출에 모델을 준 것은 그대로 따른다
- effort: 사용자 settings 의 최상위 `effortLevel` 은 최신 모델에서 무시된다 (공식 문서 model-config). 모델별로 `modelSettings."<모델 ID>".effortLevel` 에 둔다
- Fable 쉼 (2026-12-06): Fable 이 바닥나 재충전을 기다리는 동안 `fable off [기간 — 5h · 90m · 14:30, 기본 5h]` → 새 대화형 세션 · task-intake 태스크 세션 · `spawn.sh --model fable` 자식이 Opus 로 뜨고 status line 에 `Fable쉼~HH:MM`. `fable on` 으로 끝내고 `fable status` 로 본다. 스위치는 `${XDG_STATE_HOME:-~/.local/state}/claude/fable-paused-until` (첫 줄 끝나는 epoch 초, `CLAUDE_FABLE_PAUSE_FILE` 로 덮음) 하나이고, workstyle 플러그인의 StopFailure 훅이 Fable 세션의 한도 오류 때 5시간으로 자동으로 켠다. 떠 있는 Fable 세션은 그 세션에서 `/model opus`. `fallbackModel` 은 사용량 한도에는 전환하지 않는다 (공식 문서 model-config)

## 새 장비에서 따로 옮길 것
- `~/.config/claude/machine.json` — 장비별 Claude 설정 (dotfiles 관리 밖). `cc`·`cct` (`zsh/zshrc` 의 `claudeTeam`) 가 이 파일이 있으면 `--settings` 로 덧붙인다
  - 만들기: `mkdir -p ~/.config/claude` 후 JSON 작성. `--settings` 는 명령줄 설정이라 사용자·프로젝트 설정보다 우선하고, `enabledPlugins` 는 키 단위로 덮인다 (2.1.310 시험)
  - 회사 장비 예: `{"enabledPlugins": {"datadog@claude-plugins-official": true}}` — datadog 은 공용 목록에 넣지 않고 쓰는 장비에서만 켠다 (2026-10-25 사용자 결정). `/plugin` 으로 켜면 공용 `settings.json` (심링크) 이 바뀌므로 machine.json 으로만 켠다
  - `claude` 를 직접 띄우거나 IDE 에서 띄우면 적용되지 않는다. `~/.claude/settings.local.json` 은 사용자 수준에서 읽히지 않으므로 쓰지 않는다 (2.1.310 시험)

## 파괴적 명령 가드 — cc-safety-net 시험 (2026-11-21 ~ 11-28)
- 권한 확인 없이 뜨는 세션에서 `rm -rf` · `git reset --hard` · force push · `git clean -f` · `git branch -D` · `git checkout --` · `find -delete` · `curl | bash` 를 PreToolUse 훅으로 막는다. 플러그인 `cc-safety-net@cc-marketplace` (kenryu42/cc-marketplace, 검토한 판에 머물게 `autoUpdate: false` — 검토한 판은 v2.8.1 과 v2.9.1. 먼저 깐 장비는 2.8.1 에 머물고, 2026-12-07 뒤에 새로 등록한 장비는 그때의 최신 판 2.9.1 이 깔린다). 임시 폴더 아래 `rm -rf`, `--force-with-lease`, `git worktree remove` (--force 없이) 는 통과한다
- 고른 이유: destructive_command_guard 는 라이선스가 Anthropic 과 그 대리인의 실행·분석을 금지하고, 설치 스크립트가 바이너리를 받아 `settings.json` · `.zshrc` 를 고친다. cc-safety-net 은 MIT, 의존성 없는 node 번들이고 네트워크를 쓰지 않으며, 훅이 쓰는 파일은 `~/.cc-safety-net/` 뿐이다. 분석 중 오류가 나면 막는다 (fail-closed)
- node 가 PATH 에 있어야 돈다 — 훅은 `node …cc-safety-net.js` 를 claude 프로세스의 PATH 로 `/bin/sh` 에서 부른다. Slack 봇 · 터미널 앱이 짧은 PATH (launchd 의 `/usr/bin:/bin:/usr/sbin:/sbin`) 의 비대화형 셸 (`zsh -c` · `zsh -lc`) 로 띄운 세션은 node 가 없어 훅이 `node: command not found` (127) 로 끝나고, Claude Code 는 이것을 막지 않는 오류로 보고 검사 없이 통과시킨다 (2026-12-05 확인 — 위 fail-closed 는 node 가 돈 뒤의 이야기다). 세 겹으로 지킨다
  - `zsh/zshenv` 가 mise shims 를 PATH 앞에 넣는다 — node 는 zshrc 의 `mise activate` 로만 들어와 비대화형 셸에는 없었다. mise 문서는 로그인 프로필의 `mise activate --shims` 를 권하지만 `zsh -c` 는 프로필을 읽지 않아 모든 zsh 가 읽는 zshenv 에 둔다 (mise 를 부르지 않고 폴더만 봄). 대화형 셸은 `mise activate` 가 실제 설치 폴더를 그 앞에 둬 그대로다
  - 세션 시작 훅 `claude/scripts/hook-env-check.sh` 가 훅과 같은 PATH 에서 `node --version` 이 실패하면 경고를 띄우고 모델에게 첫 답에서 알리게 한다 (막지는 않음)
  - 장비 점검 (`machine.sh` §7) 이 짧은 PATH 의 `zsh -c` · `zsh -lc` 에서 node 를 못 찾으면 FAIL
- 비밀 파일 보호는 끈다 — `~/.cc-safety-net/policy.json` 에 `{"version": 1, "secret_protection": {"enabled": false}}`. 켜 두면 `.env` 읽기·수정 (`op inject` 포함) 이 막힌다. 가드가 심링크 정책 파일을 거부해 dotfiles 밖 로컬 파일로 둔다
- 새 장비: `make sync` 는 마켓플레이스를 등록하지 않는다. `make fresh` 뒤 `scripts/harness-reset.sh apply` 가 `settings.json` 에 선언된 마켓플레이스 등록 · 설치와 위 `policy.json` 작성 (없을 때만, 깔린 판이 검토한 판일 때만 — 폴더 700 · 파일 600) 을 한다 (`settings.json` 은 떠 두었다 되돌려 손볼 것 없음). 판이 다르거나 정책 파일이 링크면 만들지 않고 경고하니 그때만 손으로
- v2.9.1 검토 (2026-12-07, 두 판의 설치 사본과 원본 저장소 태그 사이 소스를 읽어 비교 — 실행 검증 아님): 삭제 · git 파괴 명령 · 우회 감지 규칙과 정책 파일 형식은 그대로, 네트워크 호출 없음, Claude Code 에서 새로 막는 것 없음 (추가분은 다른 도구 · PowerShell · Linux 전용). 약해진 곳은 비밀 파일 보호 단계 안의 두 군데 (표준 모드에서 한 줄 인터프리터 코드 속 맨 단어, 리스트로 넘긴 실행 인자 밖의 문자열) 뿐이고 위 정책 파일로 그 단계를 끄므로 닿지 않는다 — 비밀 파일 보호를 다시 켤 때는 이 둘을 먼저 볼 것. 더 새 판이 깔린 장비는 `harness-reset.sh` 가 정책 파일을 만들지 않고 알리니, 그 판을 같은 기준으로 본 뒤 스크립트의 검토한 판에 더한다
- 알려진 문제 (v2.8.1): 현재 폴더·저장소 루트에 대한 `rm -rf` 는 `rm.git-metadata` 로 판정되지만 메시지를 만들다 오류가 나서 화면에는 `analysis.failed-closed` 로 보인다 (막히는 결과는 맞고, 기록에는 원래 규칙이 남는다)
- 기록: `~/.cc-safety-net/logs/<cwd>/<YYYY-MM>/<UTC 날짜>-<세션>.jsonl` 에 Bash 판정이 허용·차단 모두 남는다 (비밀 값 가림, 30일 보관, 로컬만)
- 11-28 판단: 아래로 차단 목록을 뽑아 한 건씩 "평소 하려던 일을 막았는가 (잘못 막음)" 를 본다. 잘못 막은 건이 규칙 하나에 몰리면 그 규칙만 끄고 (`policy.json` 의 `destructive_command_protection.overrides` 에 `"<규칙>": "off"`), 여러 규칙에 걸쳐 주에 3건을 넘거나 막혀서 일이 멈춘 적이 있으면 뺀다
  ```bash
  jq -r 'select(.decision=="deny" and .ts>="2026-11-20T23:00" and (.cwd // "" | test("/scratchpad/") | not)) | [.ts[0:16], .ruleId, .cwd, .command[0:80]] | @tsv' ~/.cc-safety-net/logs/*/*/*.jsonl
  ```
- 끄기: `settings.json` 의 `"cc-safety-net@cc-marketplace"` 를 `false` 로 바꾼다 (새 세션부터). 완전히 빼려면 그 줄과 `extraKnownMarketplaces.cc-marketplace` 를 지우고 `claude plugin uninstall cc-safety-net@cc-marketplace` · `claude plugin marketplace remove cc-marketplace` (둘 다 `settings.json` 을 다시 쓰니 뒤에 diff 확인), `rm -rf ~/.cc-safety-net`

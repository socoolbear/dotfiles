---
name: dotfiles-doctor
description: dotfiles 저장소를 점검하고 고친다 — `scripts/doctor.sh` 로 공개 저장소의 민감 정보 (비밀키 · 개인정보 · 회사/사람 이름) · 끊긴 링크 · Makefile 매핑 · 문법 · 문서 속 경로를 보고 FAIL 을 고쳐 커밋 · push 한다. 이 장비의 상태 (`scripts/machine.sh` — MCP 평문 비밀값 · 폐기된 MCP 패키지 · 플러그인 정합 · 예약 작업 · 가드 기록 · 비밀값 사본 · 비대화형 셸의 node, `doctor.sh --device-only` — 링크 · 끊긴 링크 · 훅 스크립트 · Claude Code 버전) 는 돌려서 보고만 한다. "dotfiles 점검", "doctor", "장비 점검 메일이 왔어" 같은 요청에 사용한다.
---

# dotfiles doctor

## 저장소 점검 — 고친다

1. `git status --porcelain` 을 먼저 본다. 미커밋 변경이 있으면 고치기만 하고 커밋은 하지 않는다 (사람의 작업과 섞이지 않게)
2. `bash ~/.dotfiles/.claude/skills/dotfiles-doctor/scripts/doctor.sh` (읽기 전용) 를 돌린다
3. `[FAIL]` 은 고친다. 민감 정보는 값을 자리표시자로 바꾸고, 비밀키면 무효화가 필요하다고 보고에 적는다. git 이력에만 남은 것은 고치지 않고 (이력 재작성 · force push) 커밋과 권장 조치만 보고한다
4. `[WARN]` 은 확인해서 보고만 한다. `[INFO]` 는 판단 재료다
5. `make sync` 두 번 (멱등) 과 `doctor.sh` 재실행으로 FAIL 이 사라졌는지 본 뒤, 고친 파일만 이름으로 스테이징해 커밋하고 push 한다

`doctor.sh --repo-only` (저장소 안에서 끝나는 점검) 는 GitHub Actions (`.github/workflows/check.yml`) 가 push · PR · 주 1회 돌린다. `doctor.sh --device-only` 는 장비 의존 항목만 돈다 (1절 링크 매핑 · 2절 끊긴 링크 · 4절 settings.json 훅 스크립트 · 6절 Claude Code 버전 — 3 · 5 · 5-1 · 7 · 8절은 건너뜀).
스크립트 시험은 `make test` (`scripts/tests/*.test.sh` — 가짜 HOME · 가짜 명령으로만 돈다. CI `check.yml` 도 같은 시험을 돌린다).

## 장비 점검 — 보고만

- `bash ~/.dotfiles/.claude/skills/dotfiles-doctor/scripts/machine.sh` (읽기 전용) 를 돌려 FAIL · WARN 을 보고한다. 저장소 밖 상태라 세션에서는 고치지 않는다. 원인이 저장소 파일에 있으면 (예: `claude/settings.json` 의 `enabledPlugins`) 그 파일은 위 절차로 고친다
- 출력의 MCP 서버 이름 · 남의 예약 작업 라벨은 커밋 메시지 · 저장소 문서에 옮기지 않는다
- 예약 실행: launchd 가 주 1회 (월 14:00) `scripts/machine-check-scheduled.sh` 로 `machine.sh` · `doctor.sh --device-only` · 설치된 `harness-rebuild analyze --usage --json` 진단을 돌리고, 정해진 두 가지 (dotfiles 예약 작업 등록 · 며칠째 돌지 않은 자동 갱신 다시 돌리기) 만 스스로 고친 뒤 (고치면 `machine.sh` 만 재실행) 결과를 메일로 보낸다. analyze 휴리스틱은 진단 데이터로만 보고서에 넣고 메일 트리거가 아니다. 보고서 `~/.local/state/dotfiles-machine-check/{report.json,report.md,last-run}`, 로그 `make machine-check-log`, 지금 다시 `make machine-check`
- 자동 갱신 (매일 11:00, `scripts/dotfiles-auto-update.sh`) 의 상태는 `make auto-update-log` 로 본다. 범위 · 이유는 `docs/architecture.md`
- 하네스 월간 점검 (평일 15:30, 켠 장비에서만 한 달에 한 번, `scripts/harness-monthly-check.sh`) 의 WARN 은 `make harness-check-log` 로 까닭을 본다. 켜기 · 끄기 · 상태 파일은 `docs/architecture.md` 「하네스 월간 점검」

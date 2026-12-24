# 프로젝트별 `.env` 관리 (1Password CLI)

```shell
brew install 1password-cli
op signin
```

## 새 환경 파일 등록

```shell
op item create --vault="my-vault" --category="Secure Note" \
  --title="myproject-env" \
  ENV_CONTENT="$(cat .env)"
```

## 기존 환경 파일 가져오기

```shell
op item get "myproject-env" --vault="my-vault" --format json --reveal \
  | jq -r '.fields[] | select(.label=="ENV_CONTENT") | .value' > .env
```

## 환경 파일 갱신

```shell
op item edit "myproject-env" --vault="my-vault" \
  ENV_CONTENT="$(cat .env)"
```

## 1Password 인증 창 줄이기

DB MCP 도구 (시험 DB · 운영 조회용 PostgreSQL · MySQL) 는 `~/.claude.json` 에 비밀번호 대신 `mcp-secret-env <환경 변수> <op:// 참조> -- <서버 명령>` 으로 등록돼, 첫 쿼리 때 1Password 에서 값을 꺼냅니다 (`scripts/mcp-secret-env.sh`).

1. **값은 키체인에 7일 보관** — 꺼낸 값은 로그인 키체인에 7일 보관하고 (항목 이름 `mcp-secret-env <op:// 참조>`), 사본이 있는 동안은 1Password 를 부르지 않아 인증 창이 뜨지 않습니다 (사본이 없으면 첫 호출 때 한 번 뜹니다). 여러 세션이 같은 값을 동시에 처음 꺼내도 `op` 호출은 커널 잠금 (`lockf`, 상태 폴더의 `op.lockfile`) 하나로 줄 세워 인증 창이 하나만 뜨고, 앞 호출의 `op` 가 실패하면 (인증 취소 · 잘못된 참조 · 빈 값 등 무엇이든) 기다리던 호출도 창을 다시 띄우지 않고 같이 실패합니다. 잠금을 쥔 호출이 죽으면 잠금은 저절로 풀리고, 300초 넘게 풀리지 않으면 경고 한 줄 뒤 잠금 없이 진행합니다. 지난 사본은 launchd 가 1시간마다 지우므로 (`mcp-secret-env --sweep`) 장비가 켜져 있으면 사본은 길어야 7일 1시간 남습니다. 미리 갱신 대상 (아래 2) 사본의 만료가 24시간 안이면 알림 센터로 하루 한 번 알립니다 (값 · 참조 이름은 넣지 않음).
   - **보관 형식** — 값은 base64 한 줄로 바꿔 넣고, 항목 주석에 `<저장 시각> base64` 를 적어 형식을 표시합니다. `security find-generic-password -w` 가 출력 가능한 ASCII 가 아닌 값 (한글 · 줄바꿈 등) 을 16진수로 바꿔 내보내 원래 값을 돌려받지 못하기 때문입니다. 그래서 여러 줄 · 특수 문자 값도 원래 값 그대로 보관됩니다.
   - **옛 형식 사본** — 주석이 저장 시각뿐인 사본 (값을 그대로 넣은 것) 은 값을 그대로 쓰되, 값이 16진수 글자만이고 짝수 길이면 `security` 가 바꾼 것인지 가릴 수 없어 쓰지 않고 1Password 에서 다시 읽어 새 형식으로 덮어씁니다. base64 표시가 있는데 풀리지 않는 사본도 쓰지 않습니다.
   - **보관하지 않는 참조** — `"` · `\` · 줄바꿈 · ASCII 가 아닌 글자가 든 참조는 보관하지 않습니다 (항목 이름으로 키체인 명령 줄에 들어가 명령이 깨지거나 정리가 찾지 못함). 값은 그대로 명령에 넘기고 오류 출력에 "이 참조는 보관하지 않습니다" 한 줄을 남기며, 그런 참조는 부를 때마다 인증 창이 뜹니다.
   - 키체인 저장이 실패하면 오류 출력에 한 줄 남기고 값은 그대로 넘깁니다 (다음 호출 때 다시 1Password 를 부름). 저장 시각이 미래이거나 깨진 사본은 쓰지 않고 다음 정리 때 지웁니다.
2. **주 1회 터미널에서 `1p-warmup`** — SSH · 커밋 서명 승인 뒤 `mcp-secret-env --warm` 이 미리 갱신 대상을 사본이 남아 있어도 모두 다시 읽어 보관합니다. 1Password CLI 인증은 터미널 칸 단위라 Touch ID 한 번으로 전부 갱신됩니다. `--warm` 은 터미널에서만 돕니다 (터미널이 아니면 참조마다 인증 창이 떠서 아무것도 읽지 않고 거절). 처음 시도한 참조가 실패하면 (인증 취소 · 잘못된 참조) 나머지는 시도하지 않고 멈추고, 한 번 성공한 뒤의 실패는 건너뛰고 끝에 모아 알립니다. 보관하지 않는 참조는 "보관 안 함" 으로 따로 표시하고 실패로 세지 않습니다. `--warm` 이 "실패" 로 낸 참조의 옛 사본은 원래 만료까지 남아 쓰입니다 — 1Password 에서 값을 바꾸거나 접근을 끊어서 실패한 것이면 아래 4 처럼 지웁니다.
   - `auth-refresh sso` 도 필요할 때 `1p-warmup` 을 부릅니다. `mcp-secret-env --warm-needed` 가 미리 갱신 대상 가운데 사본이 없거나 · 만료됐거나 · 저장 시각이 이상하거나 · 48시간 안에 만료되는 것이 있는지 보고 종료 코드로 알립니다 (`0` 필요, `10` 불필요, 그 밖은 확인 실패). 1Password 를 부르지 않고 값도 읽지 않으며, 보관하지 않는 참조는 세지 않고 대상이 없으면 불필요입니다 (`docs/auth-refresh.md`).
   - 미리 갱신 대상은 `~/.claude.json` 의 `mcp-secret-env` 등록 (맨 위와 프로젝트별, 두 겹으로 감싼 것 포함) 에 든 `op://` 참조 전부와 `~/.config/mcp-secret-env/refs` 의 참조입니다. 저장소 안 `.mcp.json` 의 등록은 잡히지 않으니 그 참조는 refs 파일에 적습니다. 남은 보관 시간은 `mcp-secret-env --status` 로 봅니다 (값은 보이지 않음).
3. **스크립트에서 값이 필요하면** — `op read` 를 직접 부르지 말고 `mcp-secret-env --run` 으로 감쌉니다. 값이 화면에 찍히지 않고 환경 변수로만 넘어가며, 7일 보관 사본이 있으면 인증 창이 뜨지 않습니다. `--run` 은 MCP 등록용 지연 시작 프록시를 거치지 않고 명령을 바로 실행하고 (`--run` 없이 부르면 MCP 첫 요청을 기다리며 명령이 시작되지 않음), 값이 여럿이면 겹쳐 씁니다:

   ```shell
   mcp-secret-env --run PGPASSWORD "op://<금고>/<항목>/password" -- psql -h <호스트> -U <사용자> <DB>
   mcp-secret-env --run DB_USER "op://<금고>/<항목>/username" -- mcp-secret-env --run DB_PASSWORD "op://<금고>/<항목>/password" -- <명령>
   ```

   그런 참조를 미리 갱신 대상에 넣으려면 `~/.config/mcp-secret-env/refs` 에 한 줄에 하나씩 적습니다 (빈 줄 · `#` 주석 허용, `op://` 로 시작하지 않는 줄은 줄 번호만 알리고 건너뜀).
4. **1Password 에서 값을 바꾸거나 접근을 끊었으면** — 그 값의 사본을 지웁니다 (다음 사용 때 다시 꺼냄): `security delete-generic-password -s "mcp-secret-env <op:// 참조>"`. 값만 바꾼 것이면 `1p-warmup` 으로 전부 다시 읽어도 됩니다 (그 참조가 "보관 갱신" 으로 나와야 바뀐 값이 보관된 것).
5. **되돌리기** — 보관 시간을 8시간으로: `scripts/mcp-secret-env.sh` 의 `CACHE_SECONDS=604800` 을 `28800` 으로 바꿉니다 (`~/.local/bin/mcp-secret-env` 가 이 파일을 가리켜 바로 적용되고, 8시간이 지난 사본은 쓰이지 않으며 다음 정리 때 지워짐). 이때는 사본이 늘 48시간 안에 만료되므로 `auth-refresh sso` 가 매번 `1p-warmup` 을 부릅니다. 사본을 지금 모두 없애려면:

   ```shell
   security dump-keychain | sed -n 's/.*"svce"<blob>="\(mcp-secret-env op:[^"]*\)".*/\1/p' | sort -u \
     | while IFS= read -r service; do security delete-generic-password -s "${service}" >/dev/null; done
   ```
6. **1Password 쪽 설정으로는 안 되는 이유** — CLI 의 앱 연동 인증은 터미널 칸 단위로, 10분 동안 쓰지 않으면 끝나고 길어야 12시간이며 이를 바꾸는 설정이 없습니다 ([1Password CLI app integration security](https://www.1password.dev/cli/app-integration-security/)). 터미널이 없는 MCP 서버는 호출마다 새 인증이 필요해 보관 사본으로 줄입니다.

시험: `bash scripts/tests/mcp-secret-env.test.sh` — 가짜 `op` · `security` · `osascript` 와 임시 폴더로만 돌아 실제 1Password · 키체인 · 알림을 건드리지 않습니다 (잠금은 실제 `/usr/bin/lockf`, `--warm` 은 `script` 로 붙인 가짜 터미널). `TEST_BASH=/opt/homebrew/bin/bash` 로 다른 bash 에서도 돌립니다.

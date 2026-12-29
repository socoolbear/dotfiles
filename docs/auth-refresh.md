# 아침 인증 묶음 (auth-refresh)

1Password · AWS SSO · ArgoCD · gom CLI · HTTP MCP 엔드포인트 · 브라우저 페이지를 한 번에 갱신·점검하는 zsh 함수입니다.
일반 틀은 저장소에 두고, 장비마다 다른 값 (URL · 단계 별칭 · MCP 서버) 은 저장소 밖 로컬 파일에서 읽습니다.

## 구조

| 파일 | 역할 |
|------|------|
| `zsh/auth-refresh.zsh` | 일반 틀 — `make sync` 가 `~/.config/zsh/auth-refresh.zsh` 로 링크하고 `zsh/zshrc` 가 읽는다 |
| `~/.config/zsh/auth-refresh.local.zsh` | 장비별 설정 (저장소 밖, 권한 `600`) — 없으면 브라우저 · mcp 단계는 건너뛴다 |
| `scripts/tests/auth-refresh.test.sh` | 가짜 명령 · 임시 HOME 으로만 도는 시험 |

## 사용법

```text
auth-refresh                 전부 (1p · sso = aws + argocd + gom + mcp + browser)
auth-refresh sso             로그인 단계를 한 번에 (필요하면 1p → aws → argocd → gom → mcp → browser)
auth-refresh -f              토큰이 살아 있어도 다시 로그인한다 (sso -f 는 1p 도 늘 부른다)
auth-refresh aws argocd      고른 단계만 (all | sso | 1p | aws | argocd | gom | mcp | browser)
```

- 기본 순서는 `1p → aws → argocd → gom → mcp → browser` 입니다. 결과는 단계마다 성공 · 건너뜀 · 실패 한 줄로 모아 마지막에 출력합니다.
- `sso` 는 1Password 보관 사본이 없거나 48시간 안에 만료될 때만 `1p` 를 맨 먼저 부릅니다. 인자 없음 · `all` · `1p` 는 늘 부르고, `sso 1p` 처럼 함께 주면 늘 부르는 쪽을 따릅니다. `aws` 같은 개별 단계만 고르면 1Password 를 건드리지 않습니다.
- `-f` 는 토큰 확인을 건너뛰고 AWS · ArgoCD · gom 로그인을 다시 합니다. `sso -f` 는 1Password 확인도 건너뛰고 `1p` 를 부릅니다.
- 모르는 인자는 안내를 내고 종료 코드 `2` 로 끝납니다.
- 기본 단계 이름은 `browser` 입니다. 예전에 쓰던 이름을 이어 쓰려면 로컬 설정의 `AUTH_REFRESH_ALIASES` 에 `예전이름:browser` 를 넣습니다. 그러면 `auth-refresh <예전이름>` 이 `browser` 단계로 동작합니다.

## 단계별 동작

### 1p — 1Password 승인 워밍업

`1p-warmup` (`zsh/zshrc`) 을 부릅니다. 1Password CLI 승인 · 키체인 사본 갱신은 `docs/secrets.md` 를 봅니다.

`sso` 묶음에서는 먼저 `mcp-secret-env --warm-needed` 로 확인합니다 (1Password 를 부르지 않아 인증 창이 뜨지 않음).

| 종료 코드 | 뜻 | `sso` 의 동작 |
|------|------|------|
| `0` | 갱신 필요 | `1p-warmup` 을 다른 로그인보다 먼저 부름 |
| `10` | 불필요 | 부르지 않고 결과 줄에 `건너뜀 (이유)` |
| 그 밖 · 명령 없음 | 확인 실패 | 부르지 않고 결과 줄에 `실패 (이유)`, 나머지 단계는 계속하고 종료 코드 1 |

### aws — AWS SSO

1. `~/.aws/config` (또는 `AWS_CONFIG_FILE`) 의 첫 `[sso-session <이름>]` 절에서 세션 이름을 읽습니다.
2. 토큰 캐시는 `~/.aws/sso/cache/<세션 이름의 SHA-1>.json` 이고, 그 안의 `expiresAt` (UTC `YYYY-MM-DDTHH:MM:SSZ` 문자열) 을 지금 UTC 시각과 글자 비교합니다.
3. 토큰이 유효하면 건너뛰고, 만료됐거나 없으면 `aws sso login --sso-session <이름>` 을 실행합니다.

### argocd — ArgoCD 토큰 확인 · SSO 로그인

1. `~/.config/argocd/config` (또는 `ARGOCD_CONFIG_DIR` 아래 `config`) 를 읽습니다.
2. 각 컨텍스트마다 `contexts[].name` 으로 `users[].name` 을 찾고, 그 사용자의 `auth-token` (JWT) 가운데 둘째 조각 (payload) 을 base64url 로 풀어 `exp` (Unix epoch 초) 를 읽습니다.
3. `exp` 가 지금 + 300초보다 크면 유효로 보고 건너뜁니다. 아니면 로그인합니다.
4. 로그인 전에 서버에 닿는지 `nc` 로 확인합니다 (서버 하나에 모두 합쳐 5초까지, 확인하는 동안 한 줄로 알림). 닿으면 `argocd login <contexts[].server> --sso` 를 실행합니다. 닿지 않으면 VPN 이 끊겼을 수 있다고 알리고 묻습니다 — VPN 을 연결한 뒤 Enter 는 다시 시도, `s` · Ctrl-C 는 건너뛰기입니다 (확인하는 동안의 Ctrl-C 도 같습니다). 건너뛴 서버는 실패로 세고, 남은 서버는 묻지 않고 확인만 합니다. 터미널이 아니면 묻지 않고 실패로 셉니다.
5. 컨텍스트마다 결과 줄을 하나씩 출력합니다. `argocd` 명령이 없거나 설정 파일이 없으면 실패로 셉니다.
6. 이 읽기는 `python3` 와 PyYAML (`import yaml`) 이 있어야 합니다. 없으면 설정을 못 읽어 컨텍스트가 0개가 되고 실패로 끝납니다.

### gom — gom CLI 로그인

1. `gom auth whoami` 의 `expires_at` (Unix epoch 초, 소수점 이하가 있을 수 있음) 을 정수 부분만 읽어 지금 + 300초와 비교합니다.
2. 유효하면 건너뛰고, 만료됐거나 값이 없거나 `-f` 면 `gom init` 을 실행합니다. `gom init` 은 Google OAuth 브라우저를 열고 최대 2분 기다려 `~/.gom/config.json` 을 씁니다 (성공 exit 0, 실패 exit 1).
3. `gom` 명령이 없으면 실패로 셉니다.

### mcp — HTTP MCP 엔드포인트 확인 · needs-auth 캐시 정리

로컬 설정의 `AUTH_REFRESH_MCP_SERVERS` 배열에 적은 서버 (`이름=URL`) 마다 JSON-RPC `initialize` 요청을 보내 응답에 `"result"` 가 있는지 봅니다. 인증 없이 연결만 확인합니다.

1. `curl -sS -m 10 -X POST <URL>` 에 `Content-Type: application/json` · `Accept: application/json, text/event-stream` 헤더와 `initialize` 본문 (protocolVersion `2025-06-18`) 을 보냅니다. 응답은 일반 JSON 이나 SSE (`event: message` / `data: {...}`) 모두 됩니다.
2. 응답 본문에 `"result"` 가 있으면 성공, 없거나 curl 이 실패하면 실패로 셉니다.
3. 성공했고 `~/.claude/mcp-needs-auth-cache.json` 에 그 이름의 키가 있으면 그 키를 지웁니다 (python3 로 JSON 을 읽고 다시 씁니다; 오류가 나면 조용히 넘깁니다). 지웠으면 결과 줄에 ` (needs-auth 캐시 정리)` 를 붙입니다.
4. `AUTH_REFRESH_MCP_SERVERS` 가 없거나 비어 있으면 건너뜁니다 (실패 아님).

이유: 인증이 필요 없는 MCP 서버가 예전 OAuth 실패로 Claude Code 의 needs-auth 캐시에 남으면 「needs sign-in」 으로 보이며 연결을 건너뜁니다. 아침마다 응답을 확인하고 낡은 캐시를 지웁니다.

### browser — 브라우저 페이지 열기

로컬 설정의 `AUTH_REFRESH_URLS` 배열을 순서대로 `open <URL>` 로 엽니다. 열기만 하고 로그인은 하지 않습니다. 브라우저에서 사람이 로그인해야 합니다. 그래서 맨 마지막에 둡니다. 로컬 설정이나 URL 이 없으면 건너뛰고 안내를 출력합니다 (실패로 세지 않음).

## 인증 지속시간은 서버 정책

AWS SSO 세션 길이 · ArgoCD 토큰 유효기간은 서버 (SSO 제공자 · ArgoCD 설정) 정책이라 클라이언트에서 늘릴 수 없습니다. 이 함수는 토큰의 만료 시각만 로컬 캐시 (AWS) · JWT payload (ArgoCD) 에서 읽어, 만료됐을 때만 다시 로그인합니다. 지속시간을 늘리려면 서버 쪽 정책을 바꿔야 합니다. 1Password CLI 승인은 앱 연동 정책상 길어야 12시간이고 10분 동안 안 쓰면 끝나므로, 키체인 7일 사본 (`mcp-secret-env`) 으로 줄입니다 (`docs/secrets.md`).

## 장비별 로컬 설정

`~/.config/zsh/auth-refresh.local.zsh` **(저장소 밖, 권한 600)**:

```bash
# 이 장비에서 열 브라우저 페이지 — 여러 개면 순서대로 연다
AUTH_REFRESH_URLS=(
    "https://example.invalid/sso"
)

# (선택) 예전 단계 이름을 유지하는 별칭 — "예전이름:browser" 꼴
AUTH_REFRESH_ALIASES=(portal:browser)

# (선택) HTTP MCP 서버 점검 (이름=URL) — 응답이 정상이고 Claude Code needs-auth 캐시에 같은 이름이 있으면 캐시를 지운다
AUTH_REFRESH_MCP_SERVERS=(
    "example-mcp=https://example.invalid/mcp"
)
```

```bash
chmod 600 ~/.config/zsh/auth-refresh.local.zsh
```

- 회사 이름 · 사내 도메인 · 실제 URL 은 이 파일에만 둡니다. 저장소 파일과 문서에는 적지 않습니다.
- 로컬 설정은 셸을 새로 열 때 `zsh/auth-refresh.zsh` 가 읽습니다.

## 다른 장비에서 세팅하기

1. dotfiles 를 받고 `make sync` 를 실행합니다 — `~/.config/zsh/auth-refresh.zsh` 링크와 `~/.zshrc` 의 source 가 적용됩니다.
2. 필요한 CLI 를 준비합니다:
   - AWS CLI v2 와 `~/.aws/config` 의 `[sso-session <이름>]` 절 (SSO 시작 주소 · 리전)
   - ArgoCD CLI 와 `~/.config/argocd/config` (로그인한 컨텍스트들)
   - `gom` CLI 와 `~/.gom/config.json` (`gom init` 으로 로그인)
   - `curl` (mcp 단계) · `python3` 와 PyYAML (`import yaml`, argocd 단계 · mcp 캐시 정리)
   - 1Password CLI 와 `1p-warmup` · `sso` 의 확인이 쓰는 `mcp-secret-env` (`docs/secrets.md`)
   - macOS 의 `open`
3. 로컬 설정 파일을 만들고 `chmod 600` 합니다 (위 템플릿). URL 을 비워 두면 브라우저 단계는 건너뜁니다. 예전 단계 이름을 쓰고 있으면 `AUTH_REFRESH_ALIASES` 에 적습니다. 점검할 HTTP MCP 서버가 있으면 `AUTH_REFRESH_MCP_SERVERS` 에 `이름=URL` 로 적습니다.
4. 새 셸에서 `auth-refresh sso` 로 확인합니다. 토큰이 유효하고 1Password 보관 사본이 넉넉히 남았으면 건너뛰기 결과만 나오고 로그인 창이 뜨지 않습니다.

## 시험

```bash
bash scripts/tests/auth-refresh.test.sh
```

가짜 `1p-warmup` · `mcp-secret-env` · `aws` · `argocd` · `gom` · `curl` · `nc` · `open` 을 PATH 맨 앞에 두고 임시 HOME 에 가짜 `~/.aws/config` · SSO 토큰 캐시 · argocd 설정 · `~/.gom/whoami.json` · curl 응답 · `~/.claude/mcp-needs-auth-cache.json` 을 만들어 돕니다. 실제 브라우저 · 로그인 · AWS · ArgoCD · MCP 서버는 건드리지 않습니다. 인자 없음, `sso`, `-f sso`, `sso` 의 1Password 갱신 필요 · 불필요 · 확인 실패 · 명령 없음, 단계 선택, 별칭, 모르는 인자, 토큰 만료 · 유효 건너뜀, gom 토큰 유효 · 만료 · `-f` · 명령 없음, mcp 응답 정상 · needs-auth 캐시 정리 · `result` 없음 · 로컬 설정 없음 건너뛰기, 로컬 설정 없음의 브라우저 건너뛰기, ArgoCD 서버에 닿지 않을 때의 안내 · 재시도 · 건너뛰기 (가짜 터미널) · 5초 제한을 봅니다.

## 알려진 함정

- **VPN 이 끊기면 `argocd login` 은 말없이 멈춤** — 서버에 연결된 뒤에야 브라우저를 열므로, 닿지 않으면 아무 출력 없이 오래 기다립니다. 바로 앞의 AWS 로그인이 멈춘 것처럼 보입니다. 그래서 로그인 전에 접속을 먼저 확인합니다.
- **ArgoCD SSO 포트 8085** — `argocd login --sso` 는 브라우저에서 돌아올 콜백을 `localhost:8085` 에 엽니다. 다른 프로그램이 8085 를 쓰고 있으면 로그인이 멈추거나 실패합니다. 브라우저 로그인을 마치기 전에 포트를 비웁니다.
- **gom `init` 은 고정 포트와 타임아웃** — `gom init` 은 `localhost:9876` 고정 포트에서 OAuth 콜백을 받고 Google OAuth 브라우저를 엽니다. 최대 2분 기다리며 `~/.gom/config.json` 을 씁니다. 9876 이 사용 중이거나 그 시간 안에 브라우저 로그인을 마치지 않으면 실패합니다.
- **mcp 단계는 인증 없이 연결만 확인** — `initialize` 요청에 인증 정보를 보내지 않고 응답에 `"result"` 가 있는지만 봅니다. 인증이 필요한 서버는 실패로 나올 수 있고, needs-auth 캐시 정리는 응답이 성공했을 때만 합니다.
- **ArgoCD 컨텍스트마다 토큰이 따로** — 운영 · 개발 서버가 컨텍스트로 나뉘어 있으면 컨텍스트마다 토큰이 있고 각각 만료 시각을 봅니다. 하나만 만료되면 그 서버만 로그인합니다. 결과 줄에서 `(서버)` 로 어느 서버인지 구분합니다.
- **ArgoCD 사용자 이름과 컨텍스트 이름** — `contexts[].name` 과 같은 이름의 `users[]` 항목에서 `auth-token` 을 찾습니다. 이름이 다르면 만료 시각을 알 수 없어 매번 로그인합니다.
- **AWS 토큰 캐시 파일 이름** — 세션 이름을 그대로 쓰지 않고 SHA-1 (40자) 로 찾습니다. `~/.aws/config` 의 첫 `[sso-session]` 절을 씁니다. 절이 여러 개면 첫 것만 봅니다.
- **AWS `expiresAt` 비교** — UTC 고정 꼴 문자열이라 글자 비교로 충분합니다. 시각 형식이 다르면 유효 판정이 틀어질 수 있습니다.
- **로컬 설정 권한** — URL · 별칭 · MCP 서버 파일에 사내 주소가 들어가므로 `600` 으로 둡니다. 저장소에는 예시 값 (`https://example.invalid/...`) 만 씁니다.
- **브라우저 단계는 열기만** — `open` 은 페이지를 띄울 뿐 로그인을 대신하지 않습니다. SSO 로그인 자체도 브라우저에서 사람이 마쳐야 합니다.
- **실패 기준** — 1p (`sso` 의 갱신 필요 확인 포함) · aws · argocd · gom · mcp 단계 실패는 종료 코드 1, 모르는 인자는 2 입니다. 로컬 설정 없는 브라우저 · mcp 건너뜀은 실패가 아닙니다.

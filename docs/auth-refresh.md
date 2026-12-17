# 아침 인증 묶음 (auth-refresh)

1Password · AWS SSO · ArgoCD · 브라우저 페이지를 한 번에 갱신하는 zsh 함수입니다.
일반 틀은 저장소에 두고, 장비마다 다른 값 (URL · 단계 별칭) 은 저장소 밖 로컬 파일에서 읽습니다.

## 구조

| 파일 | 역할 |
|------|------|
| `zsh/auth-refresh.zsh` | 일반 틀 — `make sync` 가 `~/.config/zsh/auth-refresh.zsh` 로 링크하고 `zsh/zshrc` 가 읽는다 |
| `~/.config/zsh/auth-refresh.local.zsh` | 장비별 설정 (저장소 밖, 권한 `600`) — 없으면 브라우저 단계는 건너뛴다 |
| `scripts/tests/auth-refresh.test.sh` | 가짜 명령 · 임시 HOME 으로만 도는 시험 |

## 사용법

```text
auth-refresh                 전부 (1p · sso = aws + argocd + browser)
auth-refresh sso             로그인 단계만 한 번에 (aws → argocd → browser)
auth-refresh -f              토큰이 살아 있어도 다시 로그인한다
auth-refresh aws argocd      고른 단계만 (all | sso | 1p | aws | argocd | browser)
```

- 기본 순서는 `1p → aws → argocd → browser` 입니다. 결과는 단계마다 성공 · 건너뜀 · 실패 한 줄로 모아 마지막에 출력합니다.
- `-f` 는 `1p` 를 다시 부르지는 않고 (원래 매번 돕니다) 토큰 확인을 건너뛰고 AWS · ArgoCD 로그인을 다시 합니다.
- 모르는 인자는 안내를 내고 종료 코드 `2` 로 끝납니다.
- 기본 단계 이름은 `browser` 입니다. 예전에 쓰던 이름을 이어 쓰려면 로컬 설정의 `AUTH_REFRESH_ALIASES` 에 `예전이름:browser` 를 넣습니다. 그러면 `auth-refresh <예전이름>` 이 `browser` 단계로 동작합니다.

## 단계별 동작

### 1p — 1Password 승인 워밍업

`1p-warmup` (`zsh/zshrc`) 을 부릅니다. 1Password CLI 승인 · 키체인 사본 갱신은 `docs/secrets.md` 를 봅니다.

### aws — AWS SSO

1. `~/.aws/config` (또는 `AWS_CONFIG_FILE`) 의 첫 `[sso-session <이름>]` 절에서 세션 이름을 읽습니다.
2. 토큰 캐시는 `~/.aws/sso/cache/<세션 이름의 SHA-1>.json` 이고, 그 안의 `expiresAt` (UTC `YYYY-MM-DDTHH:MM:SSZ` 문자열) 을 지금 UTC 시각과 글자 비교합니다.
3. 토큰이 유효하면 건너뛰고, 만료됐거나 없으면 `aws sso login --sso-session <이름>` 을 실행합니다.

### argocd — ArgoCD 토큰 확인 · SSO 로그인

1. `~/.config/argocd/config` (또는 `ARGOCD_CONFIG_DIR` 아래 `config`) 를 읽습니다.
2. 각 컨텍스트마다 `contexts[].name` 으로 `users[].name` 을 찾고, 그 사용자의 `auth-token` (JWT) 가운데 둘째 조각 (payload) 을 base64url 로 풀어 `exp` (Unix epoch 초) 를 읽습니다.
3. `exp` 가 지금 + 300초보다 크면 유효로 보고 건너뜁니다. 아니면 `argocd login <contexts[].server> --sso` 를 실행합니다.
4. 컨텍스트마다 결과 줄을 하나씩 출력합니다. `argocd` 명령이 없거나 설정 파일이 없으면 실패로 셉니다.
5. 이 읽기는 `python3` 와 PyYAML (`import yaml`) 이 있어야 합니다. 없으면 설정을 못 읽어 컨텍스트가 0개가 되고 실패로 끝납니다.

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
   - `python3` 와 PyYAML (`import yaml`)
   - 1Password CLI 와 `1p-warmup` 이 쓰는 `mcp-secret-env` (`docs/secrets.md`)
   - macOS 의 `open`
3. 로컬 설정 파일을 만들고 `chmod 600` 합니다 (위 템플릿). URL 을 비워 두면 브라우저 단계는 건너뜁니다. 예전 단계 이름을 쓰고 있으면 `AUTH_REFRESH_ALIASES` 에 적습니다.
4. 새 셸에서 `auth-refresh sso` 로 확인합니다. 토큰이 유효하면 건너뛰기 결과만 나오고 로그인 창이 뜨지 않습니다.

## 시험

```bash
bash scripts/tests/auth-refresh.test.sh
```

가짜 `1p-warmup` · `aws` · `argocd` · `open` 을 PATH 맨 앞에 두고 임시 HOME 에 가짜 `~/.aws/config` · SSO 토큰 캐시 · argocd 설정을 만들어 돕니다. 실제 브라우저 · 로그인 · AWS · ArgoCD 는 건드리지 않습니다. 인자 없음, `sso`, `-f sso`, 단계 선택, 별칭, 모르는 인자, 토큰 만료 · 유효 건너뜀, 로컬 설정 없음의 브라우저 건너뛰기를 봅니다.

## 알려진 함정

- **ArgoCD SSO 포트 8085** — `argocd login --sso` 는 브라우저에서 돌아올 콜백을 `localhost:8085` 에 엽니다. 다른 프로그램이 8085 를 쓰고 있으면 로그인이 멈추거나 실패합니다. 브라우저 로그인을 마치기 전에 포트를 비웁니다.
- **ArgoCD 컨텍스트마다 토큰이 따로** — 운영 · 개발 서버가 컨텍스트로 나뉘어 있으면 컨텍스트마다 토큰이 있고 각각 만료 시각을 봅니다. 하나만 만료되면 그 서버만 로그인합니다. 결과 줄에서 `(서버)` 로 어느 서버인지 구분합니다.
- **ArgoCD 사용자 이름과 컨텍스트 이름** — `contexts[].name` 과 같은 이름의 `users[]` 항목에서 `auth-token` 을 찾습니다. 이름이 다르면 만료 시각을 알 수 없어 매번 로그인합니다.
- **AWS 토큰 캐시 파일 이름** — 세션 이름을 그대로 쓰지 않고 SHA-1 (40자) 로 찾습니다. `~/.aws/config` 의 첫 `[sso-session]` 절을 씁니다. 절이 여러 개면 첫 것만 봅니다.
- **AWS `expiresAt` 비교** — UTC 고정 꼴 문자열이라 글자 비교로 충분합니다. 시각 형식이 다르면 유효 판정이 틀어질 수 있습니다.
- **로컬 설정 권한** — URL · 별칭 파일에 사내 주소가 들어가므로 `600` 으로 둡니다. 저장소에는 예시 값 (`https://example.invalid/...`) 만 씁니다.
- **브라우저 단계는 열기만** — `open` 은 페이지를 띄울 뿐 로그인을 대신하지 않습니다. SSO 로그인 자체도 브라우저에서 사람이 마쳐야 합니다.
- **실패 기준** — 1p · aws · argocd 단계 실패는 종료 코드 1, 모르는 인자는 2 입니다. 로컬 설정 없는 브라우저 건너뜀은 실패가 아닙니다.

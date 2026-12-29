# 아침 인증 묶음을 한 번에 갱신하는 일반 틀.
# 1Password 값을 미리 갱신한 뒤 (1p-warmup — sso 묶음은 필요할 때만, mcp-secret-env --warm-needed 로 확인), AWS SSO · ArgoCD · gom 토큰이 만료됐을 때만 로그인하고
# HTTP MCP 서버 응답을 확인해 낡은 needs-auth 캐시를 지우고,
# 로컬 설정에 적은 페이지를 기본 브라우저로 연다.
# SSO 세션 이름은 ~/.aws/config 의 [sso-session …] 절에서 읽는다 (여기에 적지 않는다).
# ArgoCD 서버 목록은 argocd 설정 (~/.config/argocd/config) 의 컨텍스트에서 읽는다.
#   auth-refresh                 전부 (1p · sso = aws + argocd + gom + mcp + browser)
#   auth-refresh sso             로그인 단계를 한 번에 (aws · argocd · gom · mcp · browser). 1Password 보관 사본이 없거나 48시간 안에 만료되면 1p 를 먼저 부른다
#   auth-refresh -f              토큰이 살아 있어도 다시 로그인한다 (sso -f 는 1p 도 늘 부른다)
#   auth-refresh aws argocd      고른 단계만 (all | sso | 1p | aws | argocd | gom | mcp | browser)
# 장비별 값 (URL · 단계 별칭 · MCP 서버) 은 저장소 밖 ~/.config/zsh/auth-refresh.local.zsh 에서 읽는다:
#   AUTH_REFRESH_URLS=("https://example.invalid/…")
#   AUTH_REFRESH_ALIASES=(portal:browser)   # 예전 단계 이름을 browser 로 이어 준다
#   AUTH_REFRESH_MCP_SERVERS=("example-mcp=https://example.invalid/mcp")   # HTTP MCP 엔드포인트 점검 (이름=URL)
# 시험: bash scripts/tests/auth-refresh.test.sh (가짜 명령 · 임시 HOME 으로만 돈다)

# 서버에 5초 안에 닿는지 본다. 주소는 host · host:port · https://host 꼴을 받고, 포트가 없으면 443
# nc 의 -G 는 IP 주소 하나마다 따로 세므로, 이름 풀이와 모든 주소를 합친 5초는 perl 의 alarm 으로 끊는다
_auth-refresh-reachable() {
    local address="${1#*://}"
    address="${address%%/*}"
    local port=443
    [[ "${address}" == *:* ]] && port="${address##*:}"
    # 하위 셸은 alarm 으로 끝났다는 셸의 알림이 화면에 나오지 않게 한다
    ( perl -e 'alarm 5; exec @ARGV or exit 1' nc -z -G 2 "${address%%:*}" "${port}" </dev/null ) >/dev/null 2>&1
}

# 닿을 때까지 VPN 확인을 안내하고 재시도를 묻는다. 닿으면 0, 건너뛰거나 (s · Ctrl-C) 물을 수 없으면 1
#   $1 서버, $2 물어도 되는지 (1 이면 묻는다)
_auth-refresh-wait-reachable() {
    local answer checkExit
    while true; do
        echo "ArgoCD 서버 접속 확인 중 (${1}, 최대 5초)" >&2
        checkExit=0
        _auth-refresh-reachable "${1}" || checkExit=$?
        (( checkExit == 0 )) && return 0
        # 130 은 확인하는 동안 누른 Ctrl-C
        (( checkExit == 130 )) && return 1

        echo "⚠️  ${1} 에 닿지 않습니다 — VPN 이 끊겼을 수 있습니다." >&2
        (( ${2} )) || return 1
        printf '   VPN 을 연결한 뒤 Enter = 다시 시도, s = 건너뛰기: ' >&2
        # 부르는 쪽의 표준 입력은 서버 목록이라 터미널에서 직접 읽는다
        # auth-refresh 의 trap ':' 아래에서는 read 가 Ctrl-C 뒤에도 계속 기다리므로, trap 을 푼 하위 셸에서 읽는다
        if ! answer="$(trap - INT; read -r answer </dev/tty && printf '%s' "${answer}")"; then
            echo >&2
            return 1
        fi
        [[ "${answer}" == [sS]* ]] && return 1
    done
}

auth-refresh() {
    setopt localoptions localtraps
    # Ctrl-C 는 돌고 있는 단계만 끊고 다음 단계와 결과 줄까지 간다
    trap ':' INT

    local forceLogin=0 steps=0
    local do1p=0 check1p=0 doAws=0 doArgocd=0 doGom=0 doMcp=0 doBrowser=0
    local arg aliasEntry
    local -a aliasList
    (( ${+AUTH_REFRESH_ALIASES} )) && aliasList=("${AUTH_REFRESH_ALIASES[@]}")

    for arg in "$@"; do
        for aliasEntry in "${aliasList[@]}"; do
            [[ -n "${aliasEntry}" && "${aliasEntry%%:*}" == "${arg}" ]] && arg="${aliasEntry#*:}"
        done

        case "${arg}" in
            -f) forceLogin=1 ;;
            all) steps=$((steps + 1)); do1p=1; doAws=1; doArgocd=1; doGom=1; doMcp=1; doBrowser=1 ;;
            sso) steps=$((steps + 1)); check1p=1; doAws=1; doArgocd=1; doGom=1; doMcp=1; doBrowser=1 ;;
            1p) steps=$((steps + 1)); do1p=1 ;;
            aws) steps=$((steps + 1)); doAws=1 ;;
            argocd) steps=$((steps + 1)); doArgocd=1 ;;
            gom) steps=$((steps + 1)); doGom=1 ;;
            mcp) steps=$((steps + 1)); doMcp=1 ;;
            browser) steps=$((steps + 1)); doBrowser=1 ;;
            *)
                echo "auth-refresh: 모르는 인자 '${arg}' — auth-refresh [-f] [all|sso|1p|aws|argocd|gom|mcp|browser …]" >&2
                return 2
                ;;
        esac
    done
    (( steps == 0 )) && do1p=1 doAws=1 doArgocd=1 doGom=1 doMcp=1 doBrowser=1

    # 늘 부르는 쪽 (1p · all · 인자 없음) 과 -f 가 sso 의 확인보다 앞선다
    (( check1p && forceLogin )) && do1p=1
    (( do1p )) && check1p=0

    local failed=0
    local warmReason warmExit=0
    local onePassword="실패" sso="실패" gomResult="실패" browser="실패"
    local ssoSession tokenFile expiresAt now
    local argocdFailed=0 argocdConfig result argocdDump
    local canAsk=0
    [[ -t 0 && -t 1 ]] && canAsk=1
    local -a argocdLines
    local gomExpires mcpEntry mcpName mcpUrl mcpBody mcpCurlOk mcpCache mcpResult
    local -a mcpServers mcpLines
    local -a browserUrls
    local url

    if (( check1p )); then
        # 종료 코드 0 은 갱신 필요, 10 은 불필요. 그 밖은 확인 실패라 불필요로 읽지 않는다
        if ! command -v mcp-secret-env >/dev/null 2>&1; then
            onePassword="실패 (갱신이 필요한지 확인 못 함 — mcp-secret-env 명령 없음)"
            failed=1
        else
            warmReason="$(mcp-secret-env --warm-needed)" || warmExit=$?
            case "${warmExit}" in
                0) do1p=1 ;;
                10) onePassword="건너뜀 (${warmReason})" ;;
                *)
                    onePassword="실패 (갱신이 필요한지 확인 못 함 — mcp-secret-env --warm-needed 종료 ${warmExit})"
                    failed=1
                    ;;
            esac
        fi
    fi

    if (( do1p )); then
        if 1p-warmup; then
            onePassword="성공"
        else
            failed=1
        fi
    fi

    if (( doAws )); then
        ssoSession="$(awk -F'[][ ]+' '/^\[sso-session /{print $3; exit}' "${AWS_CONFIG_FILE:-${HOME}/.aws/config}" 2>/dev/null)"

        if [[ -z "${ssoSession}" ]]; then
            sso="실패 (~/.aws/config 에 sso-session 절이 없음)"
        else
            # 토큰 캐시 파일 이름은 세션 이름의 SHA-1 이다. 만료 시각만 읽는다 (같은 꼴의 UTC 문자열이라 글자 비교로 충분)
            tokenFile="${HOME}/.aws/sso/cache/$(printf '%s' "${ssoSession}" | shasum | cut -c1-40).json"
            expiresAt="$(jq -r '.expiresAt // empty' "${tokenFile}" 2>/dev/null)"
            now="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"

            if (( ! forceLogin )) && [[ -n "${expiresAt}" && "${expiresAt}" > "${now}" ]]; then
                sso="건너뜀 (토큰이 아직 유효)"
            elif aws sso login --sso-session "${ssoSession}"; then
                sso="성공"
            fi
        fi
        [[ "${sso}" == 실패* ]] && failed=1
    fi

    if (( doArgocd )); then
        # ArgoCD: 설정된 컨텍스트(서버)마다 토큰 JWT 의 만료 시각을 로컬 설정에서 읽어, 만료됐을 때만 --sso 로그인한다
        argocdConfig="${ARGOCD_CONFIG_DIR:-${HOME}/.config/argocd}/config"
        if command -v argocd >/dev/null 2>&1 && [[ -f "${argocdConfig}" ]]; then
            argocdDump="$(python3 - "${argocdConfig}" <<'PY' 2>/dev/null
import base64, json, sys
try:
    import yaml
    d = yaml.safe_load(open(sys.argv[1])) or {}
except Exception:
    sys.exit(0)
exps = {}
for u in d.get('users') or []:
    parts = (u.get('auth-token') or '').split('.')
    if len(parts) == 3:
        try:
            pad = parts[1] + '=' * (-len(parts[1]) % 4)
            exps[u.get('name')] = json.loads(base64.urlsafe_b64decode(pad)).get('exp', '')
        except Exception:
            pass
for c in d.get('contexts') or []:
    print(f"{c.get('server', '')}\t{exps.get(c.get('name'), '')}")
PY
)"
            while IFS=$'\t' read -r ctx expiresAt; do
                [[ -z "${ctx}" ]] && continue
                now="$(date '+%s')"
                if (( ! forceLogin )) && [[ "${expiresAt}" =~ ^[0-9]+$ ]] && (( expiresAt > now + 300 )); then
                    result="건너뜀 (토큰이 아직 유효)"
                elif ! _auth-refresh-wait-reachable "${ctx}" "${canAsk}"; then
                    # argocd 는 서버에 닿지 않으면 아무 말 없이 오래 멈추므로 부르지 않는다
                    result="실패 (서버에 닿지 않음 — VPN 연결 뒤 auth-refresh argocd)"
                    argocdFailed=1
                    # 한 번 건너뛰면 남은 서버는 묻지 않고 확인만 한다
                    canAsk=0
                elif argocd login "${ctx}" --sso; then
                    result="성공"
                else
                    result="실패"
                    argocdFailed=1
                fi
                argocdLines+=("  ArgoCD 로그인 (${ctx}): ${result}")
            done <<< "${argocdDump}"
            [[ ${#argocdLines} -eq 0 ]] && argocdFailed=1
        else
            argocdLines+=("  ArgoCD 로그인: 실패 (argocd 또는 설정 없음)")
            argocdFailed=1
        fi
        (( argocdFailed )) && failed=1
    fi

    if (( doGom )); then
        # gom: expires_at (Unix epoch 초, 소수점 이하 있을 수 있음) 의 정수 부분을 지금 + 300초와 비교한다
        if ! command -v gom >/dev/null 2>&1; then
            gomResult="실패 (gom 명령 없음)"
        else
            gomExpires="$(gom auth whoami 2>/dev/null | jq -r '.expires_at // empty' 2>/dev/null)"
            gomExpires="${gomExpires%%.*}"
            now="$(date '+%s')"
            if (( ! forceLogin )) && [[ "${gomExpires}" =~ ^[0-9]+$ ]] && (( gomExpires > now + 300 )); then
                gomResult="건너뜀 (토큰이 아직 유효)"
            elif gom init; then
                gomResult="성공"
            else
                gomResult="실패"
            fi
        fi
        [[ "${gomResult}" == 실패* ]] && failed=1
    fi

    if (( doMcp )); then
        # HTTP MCP 서버 (이름=URL) 마다 initialize 요청을 보내 응답에 result 가 있는지 본다. 인증은 하지 않는다
        (( ${+AUTH_REFRESH_MCP_SERVERS} )) && mcpServers=("${AUTH_REFRESH_MCP_SERVERS[@]}")
        if (( ${#mcpServers[@]} == 0 )); then
            mcpLines+=("  MCP 연결: 건너뜀 (로컬 설정에 AUTH_REFRESH_MCP_SERVERS 없음)")
        else
            mcpCache="${HOME}/.claude/mcp-needs-auth-cache.json"
            for mcpEntry in "${mcpServers[@]}"; do
                mcpName="${mcpEntry%%=*}"
                mcpUrl="${mcpEntry#*=}"
                if mcpBody="$(curl -sS -m 10 -X POST "${mcpUrl}" \
                    -H 'Content-Type: application/json' \
                    -H 'Accept: application/json, text/event-stream' \
                    -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"auth-refresh","version":"1"}}}')"; then
                    mcpCurlOk=1
                else
                    mcpCurlOk=0
                fi
                if (( mcpCurlOk )) && [[ "${mcpBody}" == *'"result"'* ]]; then
                    mcpResult="성공"
                    # 낡은 needs-auth 캐시 키가 있으면 지운다 (오류는 조용히 넘김)
                    if [[ -f "${mcpCache}" ]] && python3 - "${mcpCache}" "${mcpName}" 2>/dev/null <<'PY'
import json, sys

path, name = sys.argv[1], sys.argv[2]
try:
    with open(path, encoding='utf-8') as cache_file:
        data = json.load(cache_file)
except Exception:
    sys.exit(1)
if not isinstance(data, dict) or name not in data:
    sys.exit(1)
del data[name]
try:
    with open(path, 'w', encoding='utf-8') as cache_file:
        json.dump(data, cache_file, indent=2)
        cache_file.write('\n')
except Exception:
    sys.exit(1)
PY
                    then
                        mcpResult="성공 (needs-auth 캐시 정리)"
                    fi
                else
                    mcpResult="실패"
                    failed=1
                fi
                mcpLines+=("  MCP 연결 (${mcpName}): ${mcpResult}")
            done
        fi
    fi

    if (( doBrowser )); then
        # 브라우저 페이지는 열기만 한다 (로그인은 브라우저에서 사람이 한다). 사람이 하는 일이라 맨 끝에 둔다
        (( ${+AUTH_REFRESH_URLS} )) && browserUrls=("${AUTH_REFRESH_URLS[@]}")
        if (( ${#browserUrls[@]} == 0 )); then
            browser="건너뜀 (로컬 설정에 AUTH_REFRESH_URLS 없음)"
        else
            browser="브라우저 열음 (로그인은 브라우저에서)"
            for url in "${browserUrls[@]}"; do
                if ! open "${url}"; then
                    browser="실패"
                    failed=1
                    break
                fi
            done
        fi
    fi

    echo
    echo "아침 인증 결과"
    (( do1p || check1p )) && echo "  1Password 값 미리 갱신: ${onePassword}"
    (( doAws )) && echo "  AWS SSO 로그인: ${sso}"
    (( doArgocd )) && printf '%s\n' "${argocdLines[@]}"
    (( doGom )) && echo "  gom 로그인: ${gomResult}"
    (( doMcp )) && printf '%s\n' "${mcpLines[@]}"
    (( doBrowser )) && echo "  브라우저 페이지 열기: ${browser}"

    (( failed == 0 ))
}

# 장비별 로컬 설정 (저장소 밖) — URL · 단계 별칭 · MCP 서버. 없으면 브라우저 · mcp 단계는 건너뛴다
if [[ -r "${HOME}/.config/zsh/auth-refresh.local.zsh" ]]; then
    source "${HOME}/.config/zsh/auth-refresh.local.zsh"
fi

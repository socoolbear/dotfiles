# 아침 인증 묶음을 한 번에 갱신하는 일반 틀.
# 1Password 값을 미리 갱신한 뒤 (1p-warmup), AWS SSO 와 ArgoCD 토큰이 만료됐을 때만 로그인하고
# 로컬 설정에 적은 페이지를 기본 브라우저로 연다.
# SSO 세션 이름은 ~/.aws/config 의 [sso-session …] 절에서 읽는다 (여기에 적지 않는다).
# ArgoCD 서버 목록은 argocd 설정 (~/.config/argocd/config) 의 컨텍스트에서 읽는다.
#   auth-refresh                 전부 (1p · sso = aws + argocd + browser)
#   auth-refresh sso             만료가 빠른 로그인만 한 번에 (aws · argocd · browser)
#   auth-refresh -f              토큰이 살아 있어도 다시 로그인한다
#   auth-refresh aws argocd      고른 단계만 (all | sso | 1p | aws | argocd | browser)
# 장비별 값 (URL · 단계 별칭) 은 저장소 밖 ~/.config/zsh/auth-refresh.local.zsh 에서 읽는다:
#   AUTH_REFRESH_URLS=("https://example.invalid/…")
#   AUTH_REFRESH_ALIASES=(portal:browser)   # 예전 단계 이름을 browser 로 이어 준다
# 시험: bash scripts/tests/auth-refresh.test.sh (가짜 명령 · 임시 HOME 으로만 돈다)

auth-refresh() {
    setopt localoptions localtraps
    # Ctrl-C 는 돌고 있는 단계만 끊고 다음 단계와 결과 줄까지 간다
    trap ':' INT

    local forceLogin=0 steps=0
    local do1p=0 doAws=0 doArgocd=0 doBrowser=0
    local arg aliasEntry
    local -a aliasList
    (( ${+AUTH_REFRESH_ALIASES} )) && aliasList=("${AUTH_REFRESH_ALIASES[@]}")

    for arg in "$@"; do
        for aliasEntry in "${aliasList[@]}"; do
            [[ -n "${aliasEntry}" && "${aliasEntry%%:*}" == "${arg}" ]] && arg="${aliasEntry#*:}"
        done

        case "${arg}" in
            -f) forceLogin=1 ;;
            all) steps=$((steps + 1)); do1p=1; doAws=1; doArgocd=1; doBrowser=1 ;;
            sso) steps=$((steps + 1)); doAws=1; doArgocd=1; doBrowser=1 ;;
            1p) steps=$((steps + 1)); do1p=1 ;;
            aws) steps=$((steps + 1)); doAws=1 ;;
            argocd) steps=$((steps + 1)); doArgocd=1 ;;
            browser) steps=$((steps + 1)); doBrowser=1 ;;
            *)
                echo "auth-refresh: 모르는 인자 '${arg}' — auth-refresh [-f] [all|sso|1p|aws|argocd|browser …]" >&2
                return 2
                ;;
        esac
    done
    (( steps == 0 )) && do1p=1 doAws=1 doArgocd=1 doBrowser=1

    local failed=0
    local onePassword="실패" sso="실패" browser="실패"
    local ssoSession tokenFile expiresAt now
    local argocdFailed=0 argocdConfig result argocdDump
    local -a argocdLines
    local -a browserUrls
    local url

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
    (( do1p )) && echo "  1Password 값 미리 갱신: ${onePassword}"
    (( doAws )) && echo "  AWS SSO 로그인: ${sso}"
    (( doArgocd )) && printf '%s\n' "${argocdLines[@]}"
    (( doBrowser )) && echo "  브라우저 페이지 열기: ${browser}"

    (( failed == 0 ))
}

# 장비별 로컬 설정 (저장소 밖) — URL · 단계 별칭. 없으면 브라우저 단계는 건너뛴다
if [[ -r "${HOME}/.config/zsh/auth-refresh.local.zsh" ]]; then
    source "${HOME}/.config/zsh/auth-refresh.local.zsh"
fi

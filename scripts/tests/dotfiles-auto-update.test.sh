#!/usr/bin/env bash
# dotfiles-auto-update.sh 시험 — 가짜 claude · 격리 HOME 으로 마켓플레이스마다의 결과 기록과 새 업데이트 확인 (--check) · taskspace 워크스페이스 반영을 본다.
# 원격은 임시 폴더의 git 저장소, curl 은 거기서 파일을 꺼내 주는 가짜다 (네트워크 없음). 갱신 스크립트는 임시 dotfiles 저장소에 복사해 돌린다.
# 저장소 받기는 "명령 없음" 경로로 건너뛰고 메일은 끈다. 실제 claude · taskspace.sh · SwiftBar · launchctl 은 부르지 않는다.
# 모두 통과하면 0, 하나라도 어긋나면 1. 사용: bash scripts/tests/dotfiles-auto-update.test.sh
set -euo pipefail

REPO="$(cd "$(dirname "$0")/../.." && pwd)"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/dotfiles-auto-update-test.XXXXXX")"
HOME_DIR="${ROOT}/home"
FAKE_BIN="${HOME_DIR}/.local/bin"   # 갱신 스크립트가 PATH 맨 앞에 두는 폴더
STATE="${HOME_DIR}/.local/state/dotfiles-update"
JQ_BIN="$(command -v jq)"
DOTFILES="${ROOT}/dotfiles"
REMOTES="${ROOT}/remotes"   # https://github.com/ 대신 읽는 곳

BETA_SHA="$(printf 'b%.0s' {1..40})"

passCount=0
failCount=0

cleanUp() {
  rm -rf "${ROOT}"
}

trap cleanUp EXIT

assertEq() {
  if [[ "${2}" == "${3}" ]]; then
    passCount=$(( passCount + 1 ))
    echo "  ok    ${1}"
    return
  fi

  failCount=$(( failCount + 1 ))
  echo "  FAIL  ${1} (기대: ${2} / 실제: ${3})"
}

# 인자: 저장소, 커밋 메시지. 모든 변경을 커밋한다
commitAll() {
  git -C "${1}" add -A
  git -C "${1}" -c user.name=test -c user.email=test@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null \
    commit -q --allow-empty -m "${2}"
}

# 인자: 원격 저장소 이름, 플러그인 목록 (JSON 배열)
publishMarketplace() {
  local repo="${REMOTES}/me/${1}.git"

  [[ -d "${repo}" ]] || git init -q "${repo}"
  mkdir -p "${repo}/.claude-plugin"
  printf '{"plugins":%s}\n' "${2}" > "${repo}/.claude-plugin/marketplace.json"
  commitAll "${repo}" "목록"
}

remoteHead() {
  git -C "${REMOTES}/me/${1}.git" rev-parse HEAD
}

# alpha 는 version, beta 는 source.sha, gamma 는 마켓플레이스 커밋으로 견준다. epsilon 은 켜져 있지만 설치되지 않았다
resetRemotes() {
  rm -rf "${REMOTES}" "${DOTFILES}"
  mkdir -p "${REMOTES}/me"
  git init -q "${REMOTES}/me/dotfiles.git"
  mkdir "${REMOTES}/me/dotfiles.git/scripts"
  cp "${REPO}/scripts/dotfiles-auto-update.sh" "${REMOTES}/me/dotfiles.git/scripts/"
  commitAll "${REMOTES}/me/dotfiles.git" "처음"
  git clone -q "${REMOTES}/me/dotfiles.git" "${DOTFILES}"
  git -C "${DOTFILES}" remote set-url origin https://github.com/me/dotfiles.git

  publishMarketplace first '[{"name":"alpha","version":"1.0.0","source":"./alpha"},{"name":"epsilon","version":"9.0.0","source":"./epsilon"}]'
  publishMarketplace second "[{\"name\":\"beta\",\"source\":{\"source\":\"url\",\"url\":\"https://example.invalid/b.git\",\"sha\":\"${BETA_SHA}\"}},{\"name\":\"gamma\",\"source\":\"./gamma\"}]"
}

resetWorld() {
  rm -rf "${HOME_DIR}"
  resetRemotes
  mkdir -p "${FAKE_BIN}" "${HOME_DIR}/.claude/plugins" "${STATE}"
  printf '[url "file://%s/"]\n\tinsteadOf = https://github.com/\n' "${REMOTES}" > "${HOME_DIR}/.gitconfig"
  jq -n --arg remotes "${REMOTES}/me" '{
    "first-market": {autoUpdate: true, source: {source: "github", repo: "me/first"}, installLocation: "\($remotes)/first.git"},
    "second-market": {autoUpdate: true, source: {source: "git", url: "https://github.com/me/second.git"}, installLocation: "\($remotes)/second.git"},
    "off-market": {autoUpdate: false, source: {source: "github", repo: "me/off"}}
  }' > "${HOME_DIR}/.claude/plugins/known_marketplaces.json"
  jq -n --arg beta "${BETA_SHA}" --arg gamma "$(remoteHead second)" '{plugins: {
    "alpha@first-market": [{scope: "user", version: "1.0.0", gitCommitSha: "0"}],
    "beta@second-market": [{scope: "user", version: "0.1.0", gitCommitSha: $beta}],
    "gamma@second-market": [{scope: "user", version: $gamma[0:12], gitCommitSha: $gamma}],
    "delta@off-market": [{scope: "user", version: "0.0.1", gitCommitSha: "0"}]
  }}' > "${HOME_DIR}/.claude/plugins/installed_plugins.json"
  echo '{"enabledPlugins":{"alpha@first-market":true,"beta@second-market":true,"gamma@second-market":true,"delta@off-market":true,"epsilon@first-market":true}}' \
    > "${HOME_DIR}/.claude/settings.json"

  # fail-<대상> 파일이 있으면 그 갱신이 실패한다. 내용이 failureCode 다
  cat > "${FAKE_BIN}/claude" <<'EOS'
#!/usr/bin/env bash
target="${3}"
[[ ! -f "${HOME}/during-update" ]] || bash "${HOME}/during-update"
[[ "${2}" != marketplace ]] || target="${4}"
if [[ -f "${HOME}/fail-${target}" ]]; then
  printf '{"failureCode":"%s"}\n' "$(cat "${HOME}/fail-${target}")"
  exit 1
fi
echo '{"updateOutcome":"up_to_date"}'
EOS
  # 가짜 curl — raw.githubusercontent.com 의 파일을 원격 저장소의 그 커밋에서 꺼낸다. curl-exit · curl-code 파일로 실패를 흉내 내고,
  # during-check 파일이 있으면 확인하는 도중에 그것을 돌린다
  cat > "${FAKE_BIN}/curl" <<EOS
#!/usr/bin/env bash
[[ ! -f "\${HOME}/during-check" ]] || bash "\${HOME}/during-check"
[[ ! -f "\${HOME}/curl-exit" ]] || exit "\$(cat "\${HOME}/curl-exit")"
while (( \$# > 1 )); do
  [[ "\${1}" != -o ]] || output="\${2}"
  shift
done
IFS=/ read -r _ _ _ owner name commit path <<<"\${1}"
git -C "${REMOTES}/\${owner}/\${name}.git" show "\${commit}:\${path}" > "\${output}" || exit 22
printf '%s' "\$(cat "\${HOME}/curl-code" 2>/dev/null || echo 200)"
EOS
  # SwiftBar 가 없는 것으로 보여 다시 그리기를 막는다
  printf '#!/usr/bin/env bash\nexit 1\n' > "${FAKE_BIN}/pgrep"
  chmod +x "${FAKE_BIN}"/*
}

# 새 업데이트 확인만
runCheck() {
  env -i HOME="${HOME_DIR}" PATH="/usr/bin:/bin:/usr/sbin:/sbin:$(dirname "${JQ_BIN}")" \
    /bin/bash "${DOTFILES}/scripts/dotfiles-auto-update.sh" --check > "${ROOT}/stdout" 2>&1
}

# 확인 시각을 뺀 결과를 한 줄로
available() {
  grep -v '^checked' "${STATE}/available" | tr '\t\n' '= '
}

# 확인이 바꾸면 안 되는 것들의 지금 모습
untouched() {
  git -C "${DOTFILES}" rev-parse HEAD
  git -C "${DOTFILES}" status --porcelain --ignored
  git -C "${DOTFILES}" for-each-ref
  find "${HOME_DIR}/.claude" "${STATE}" -type f ! -name available -exec cksum {} + | sort
}

runUpdate() {
  env -i HOME="${HOME_DIR}" PATH="/usr/bin:/bin:/usr/sbin:/sbin:$(dirname "${JQ_BIN}")" \
    DOTFILES_AUTO_UPDATE_MAIL=0 DOTFILES_AUTO_UPDATE_REQUIRE=no-such-command "$@" \
    /bin/bash "${DOTFILES}/scripts/dotfiles-auto-update.sh" > "${ROOT}/stdout" 2>&1
}

marketplaces() {
  tr '\t\n' '= ' < "${STATE}/marketplaces"
}

pluginsStatus() {
  awk -F'\t' '$1 == "plugins" { print $2 " / " $5 }' "${STATE}/status"
}

echo "1. 마켓플레이스마다의 결과"
resetWorld
runUpdate
assertEq "모두 성공: 갱신 대상만, 모두 latest" "first-market=latest second-market=latest " "$(marketplaces)"
assertEq "모두 성공: 플러그인 상태" "latest / 플러그인: 최신" "$(pluginsStatus)"

resetWorld
echo network_error > "${HOME_DIR}/fail-beta@second-market"
runUpdate
assertEq "플러그인 하나 실패: 그 마켓플레이스만 failed" "first-market=latest second-market=failed " "$(marketplaces)"
assertEq "플러그인 하나 실패: 플러그인 상태는 전과 같음" "manual / 플러그인: 갱신 실패 1개" "$(pluginsStatus)"

resetWorld
echo any > "${HOME_DIR}/fail-first-market"
runUpdate
assertEq "마켓플레이스 자체 실패: failed" "first-market=failed second-market=latest " "$(marketplaces)"
assertEq "마켓플레이스 자체 실패: 플러그인 상태는 전과 같음" "latest / 플러그인: 최신" "$(pluginsStatus)"

resetWorld
echo not_installed > "${HOME_DIR}/fail-alpha@first-market"
runUpdate
assertEq "설치 안 됨: 갱신 실패가 아님" "first-market=latest second-market=latest " "$(marketplaces)"
assertEq "설치 안 됨: 플러그인 상태" "manual / 플러그인: 설치 안 됨 1개" "$(pluginsStatus)"

resetWorld
printf 'first-market\tlatest\n' > "${STATE}/marketplaces"
runUpdate DOTFILES_AUTO_UPDATE_CLAUDE=no-such-claude
assertEq "claude 없음: 지난 기록을 치움" "없음" "$([[ -e "${STATE}/marketplaces" ]] || echo 없음)"
assertEq "claude 없음: 플러그인 상태" "skipped / 플러그인: claude 명령 없음" "$(pluginsStatus)"

ALL_NONE="dotfiles=none plugins=none marketplace=first-market=none marketplace=second-market=none "

echo "2. 새 업데이트 확인"
resetWorld
printf 'dotfiles\tlatest\t최신\t1\tdotfiles: 최신\nlast_run\t표시용\t100\n' > "${STATE}/status"
echo "보낸 것" > "${STATE}/notified"
before="$(untouched)"
runCheck
assertEq "새 것 없음 (설치 안 된 epsilon 은 세지 않음)" "${ALL_NONE}" "$(available)"
assertEq "확인한 시각" "예" "$([[ "$(head -n 1 "${STATE}/available")" =~ ^checked$'\t'[1-9][0-9]{9}$ ]] && echo 예)"
assertEq "출력 없음" "" "$(cat "${ROOT}/stdout")"

commitAll "${REMOTES}/me/dotfiles.git" "새 커밋"
publishMarketplace first '[{"name":"alpha","version":"1.1.0","source":"./alpha"}]'
newBeta="$(printf 'c%.0s' {1..40})"
publishMarketplace second "[{\"name\":\"beta\",\"source\":{\"source\":\"url\",\"url\":\"https://example.invalid/b.git\",\"sha\":\"${newBeta}\"}},{\"name\":\"gamma\",\"source\":\"./gamma\"}]"
runCheck
assertEq "새 것 있음: version · source.sha · 마켓플레이스 커밋" \
  "dotfiles=new plugins=new marketplace=first-market=new plugin=first-market=alpha marketplace=second-market=new plugin=second-market=beta plugin=second-market=gamma " \
  "$(available)"
assertEq "작업 트리 · 플러그인 폴더 · status · notified 를 바꾸지 않음" "${before}" "$(untouched)"
assertEq "잠금 · 임시 파일을 남기지 않음" "available notified status " "$(find "${STATE}" -mindepth 1 -exec basename {} \; | sort | tr '\n' ' ')"

git -C "${DOTFILES}" -c user.name=test -c user.email=test@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null \
  commit -q --allow-empty -m "push 안 한 커밋"
git -C "${REMOTES}/me/dotfiles.git" reset -q --hard HEAD~1
runCheck
assertEq "원격보다 앞선 dotfiles: 새 것 없음" "dotfiles=none" "$(available | cut -d' ' -f1)"

echo "3. 확인 못함"
resetWorld
echo 28 > "${HOME_DIR}/curl-exit"
runCheck
assertEq "목록에 닿지 못함: 없음이 아니라 확인 못함" \
  "dotfiles=none plugins=unknown marketplace=first-market=unknown marketplace=second-market=unknown " "$(available)"
rm "${HOME_DIR}/curl-exit"
echo 404 > "${HOME_DIR}/curl-code"
runCheck
assertEq "목록 응답 404: 확인 못함" "plugins=unknown" "$(available | cut -d' ' -f2)"
rm "${HOME_DIR}/curl-code"
mv "${REMOTES}/me/dotfiles.git" "${REMOTES}/me/gone"
mv "${REMOTES}/me/first.git" "${REMOTES}/me/gone-first"
runCheck
assertEq "원격에 닿지 못한 것만 확인 못함" \
  "dotfiles=unknown plugins=unknown marketplace=first-market=unknown marketplace=second-market=none " "$(available)"

resetWorld
git -C "${DOTFILES}" remote set-url origin git@example.invalid:me/dotfiles.git
runCheck
assertEq "SSH 로 남는 원격: 부르지 않고 확인 못함" "dotfiles=unknown" "$(available | cut -d' ' -f1)"

echo "4. 갱신과 겹칠 때"
resetWorld
echo "전 결과" > "${STATE}/available"
mkdir "${STATE}/lock"
echo "$$" > "${STATE}/lock/pid"
runCheck
assertEq "갱신이 도는 중: 건너뜀" "전 결과" "$(cat "${STATE}/available")"
assertEq "갱신이 도는 중: 남의 잠금을 그대로 둠" "$$" "$(cat "${STATE}/lock/pid")"

rm -r "${STATE}/lock"
echo "mkdir -p '${STATE}/lock'; echo $$ > '${STATE}/lock/pid'" > "${HOME_DIR}/during-check"
runCheck
assertEq "확인 도중 갱신이 시작됨: 덮지 않음" "전 결과" "$(cat "${STATE}/available")"

rm -r "${STATE}/lock"
printf "printf 'last_run\\\\t표시용\\\\t200\\\\n' > '%s'\n" "${STATE}/status" > "${HOME_DIR}/during-check"
runCheck
assertEq "확인 도중 갱신이 끝남: 덮지 않음" "전 결과" "$(cat "${STATE}/available")"
assertEq "확인 도중 갱신이 끝남: 임시 파일 없음" "" "$(find "${STATE}" -name 'available.tmp*')"

echo "5. 갱신 뒤의 확인 · 기준값"
resetWorld
publishMarketplace second "$(jq -c .plugins "${REMOTES}/me/second.git/.claude-plugin/marketplace.json")"
runCheck
assertEq "마켓플레이스 커밋만 바뀜: 갱신 전에는 새 것" "plugin=second-market=gamma" "$(available | cut -d' ' -f5)"
runUpdate
assertEq "claude 가 up_to_date 로 끝낸 뒤: 새 것 없음" "${ALL_NONE}" "$(available)"
publishMarketplace second "$(jq -c .plugins "${REMOTES}/me/second.git/.claude-plugin/marketplace.json")"
runCheck
assertEq "그 뒤 또 바뀜: 다시 새 것" "plugin=second-market=gamma" "$(available | cut -d' ' -f5)"

echo network_error > "${HOME_DIR}/fail-gamma@second-market"
runUpdate
assertEq "갱신에 실패한 플러그인: 새 것으로 남음" "plugin=second-market=gamma" "$(available | cut -d' ' -f5)"

echo 28 > "${HOME_DIR}/curl-exit"
rm "${HOME_DIR}/fail-gamma@second-market"
runUpdate && updateExit=0 || updateExit=$?
assertEq "갱신 뒤의 확인이 실패해도 갱신은 성공" "0 latest / 플러그인: 최신" "${updateExit} $(pluginsStatus)"
assertEq "갱신 뒤의 확인 실패: 확인 못함" "plugins=unknown" "$(available | cut -d' ' -f2)"
assertEq "갱신이 끝까지 감" 1 "$(tail -n 1 "${HOME_DIR}/Library/Logs/dotfiles-auto-update.log" | grep -c '===== 완료 =====')"

# 인자: 판. 부른 것을 적는 가짜 taskspace 플러그인을 설치된 것으로 적는다.
# 폴더의 left 파일은 반영이 남음, notice 는 다른 안내, broken 은 check 실패, mode 는 upgrade 가 하는 일이다
installTaskspace() {
  local root="${HOME_DIR}/plugins/taskspace/${1}"
  local installed="${HOME_DIR}/.claude/plugins/installed_plugins.json"

  mkdir -p "${root}/skills/taskspace/scripts"
  cat > "${root}/skills/taskspace/scripts/taskspace.sh" <<EOS
#!/usr/bin/env bash
if [[ "\${1}" == check ]]; then
  [[ ! -f broken ]] || exit 1
  [[ ! -f notice ]] || echo "taskspace 워크스페이스 (x) 가 요구하는 것 중 이 장비에 없는 것이 있습니다"
  [[ ! -f left ]] || echo "taskspace 워크스페이스 (x) 에 플러그인 업데이트 반영이 남아 있습니다: 사유."
  exit 0
fi
echo "${1} \${1} \${PWD##*/}" >> "\${HOME}/calls"
env > "\${HOME}/upgrade-env"
case "\$(cat mode 2>/dev/null)" in
  fail) echo "❌ 원격을 확인하지 못했습니다"; exit 1 ;;
  uncommitted) rm -f left; echo "❌ 커밋 실패"; exit 1 ;;
  noop) exit 0 ;;
  hang) rm -f left; sleep 300 & echo "\${!}" > "\${HOME}/hang-pid"; wait ;;
  *) rm -f left ;;
esac
EOS
  jq --arg root "${root}" '.plugins["taskspace@socoolbear-cc-marketplace"] = [{scope: "user", installPath: $root}]' \
    "${installed}" > "${installed}.new"
  mv "${installed}.new" "${installed}"
}

# 홀로인 워크스페이스 solo 와, 워크스페이스 둘을 묶은 저장소 bundle. other 는 워크스페이스가 아니다
resetTaskspaces() {
  resetWorld
  installTaskspace v1
  mkdir -p "${HOME_DIR}/code/solo/tasks" "${HOME_DIR}/code/other/tasks" "${HOME_DIR}/code/bundle"/{one,two}/{tasks,.bares}
  touch "${HOME_DIR}/code/solo/repos.txt"
  git init -q "${HOME_DIR}/code/solo"
  git init -q "${HOME_DIR}/code/bundle"
}

calls() {
  paste -sd ',' "${HOME_DIR}/calls" 2>/dev/null || true
}

taskspaceStatus() {
  awk -F'\t' '$1 == "taskspace" { print $2 " / " $5 " / " $3 }' "${STATE}/status"
}

taskspaceAvailable() {
  awk -F'\t' '$1 == "taskspace" { print $2 }' "${STATE}/available"
}

RETRY_HINT="「지금 업데이트」 를 다시 누르거나 그 워크스페이스의 세션에서 taskspace upgrade"

echo "6. taskspace 워크스페이스 반영"
resetTaskspaces
touch "${HOME_DIR}/code/solo/notice"
runUpdate
assertEq "다른 안내만 있음: upgrade 를 부르지 않음" "" "$(calls)"
assertEq "남은 것 없음: 최신" "latest / taskspace: 최신 / 최신" "$(taskspaceStatus)"
assertEq "남은 것 없음: 확인 결과" none "$(taskspaceAvailable)"

touch "${HOME_DIR}/code/solo/left" "${HOME_DIR}/code/bundle/left"
before="$(untouched)"
runCheck
assertEq "--check: 남은 것이 있음만" new "$(taskspaceAvailable)"
assertEq "--check: upgrade 를 부르지 않고 상태도 그대로" "${before}" "$(untouched)$(calls)"

runUpdate TASKSPACE_ROOT=/elsewhere
assertEq "갱신 (인자 없음): 저장소마다 꼭대기에서 한 번" "v1 upgrade bundle,v1 upgrade solo" "$(calls)"
assertEq "갱신: 상태" "updated / taskspace: 반영함 2곳 / 반영함: bundle, solo" "$(taskspaceStatus)"
assertEq "갱신 뒤의 확인: 남은 것 없음" none "$(taskspaceAvailable)"
assertEq "upgrade 의 환경: git 설정 · TASKSPACE_ROOT 를 빼고 입력 창만 막음" "GIT_TERMINAL_PROMPT=0" \
  "$(grep -E '^(GIT_|TASKSPACE_)' "${HOME_DIR}/upgrade-env")"
runUpdate
assertEq "다음 갱신: 다시 부르지 않고 최신" "2 latest / taskspace: 최신 / 최신" "$(grep -c . "${HOME_DIR}/calls") $(taskspaceStatus)"

resetTaskspaces
touch "${HOME_DIR}/code/solo/left"
declare -f installTaskspace > "${ROOT}/install-taskspace"
printf '. "%s"\nHOME_DIR="%s"\ninstallTaskspace v2\n' "${ROOT}/install-taskspace" "${HOME_DIR}" > "${HOME_DIR}/during-update"
runUpdate
assertEq "갱신이 새 판을 받음: 새 판으로 upgrade" "v2 upgrade solo" "$(calls)"

echo "7. taskspace 반영 실패 · 이어서 하기"
resetTaskspaces
touch "${HOME_DIR}/code/solo/left" "${HOME_DIR}/code/bundle/left"
echo fail > "${HOME_DIR}/code/bundle/mode"
runUpdate
assertEq "하나 실패: 나머지는 반영하고 어디인지 적음" \
  "manual / taskspace: 반영 실패 1곳 / 반영 실패: bundle (upgrade 실패, exit 1) — ${RETRY_HINT}" "$(taskspaceStatus)"
assertEq "하나 실패: 확인 결과" new "$(taskspaceAvailable)"
assertEq "하나 실패: 이유는 로그에" 1 "$(grep -c 'taskspace: bundle — ❌ 원격을 확인하지 못했습니다' "${HOME_DIR}/Library/Logs/dotfiles-auto-update.log")"

echo noop > "${HOME_DIR}/code/bundle/mode"
runUpdate
assertEq "종료 0 인데 남음: 실패" \
  "manual / taskspace: 반영 실패 1곳 / 반영 실패: bundle (upgrade 뒤에도 남음) — ${RETRY_HINT}" "$(taskspaceStatus)"

touch "${HOME_DIR}/code/solo/broken"
rm "${HOME_DIR}/code/bundle/mode"
runUpdate
assertEq "check 실패: 확인 못함" \
  "manual / taskspace: 반영 실패 1곳 / 반영 실패: solo (확인 못함) — ${RETRY_HINT}" "$(taskspaceStatus)"
assertEq "check 실패: 확인 결과" unknown "$(taskspaceAvailable)"

resetTaskspaces
touch "${HOME_DIR}/code/solo/left"
echo uncommitted > "${HOME_DIR}/code/solo/mode"
runUpdate
assertEq "커밋 실패 (check 에는 남은 것 없음): 실패로 적음" "manual none" "$(taskspaceStatus | cut -d' ' -f1) $(taskspaceAvailable)"
runUpdate
assertEq "커밋이 또 실패: 최신으로 바뀌지 않음" "manual" "$(taskspaceStatus | cut -d' ' -f1)"
rm "${HOME_DIR}/code/solo/mode"
runUpdate
assertEq "다음 갱신: 다시 불러 끝냄" "3 updated" "$(grep -c . "${HOME_DIR}/calls") $(taskspaceStatus | cut -d' ' -f1)"
runUpdate
assertEq "끝난 뒤: 더 부르지 않음" "3 latest" "$(grep -c . "${HOME_DIR}/calls") $(taskspaceStatus | cut -d' ' -f1)"

resetTaskspaces
touch "${HOME_DIR}/code/solo/left"
echo hang > "${HOME_DIR}/code/solo/mode"
runUpdate DOTFILES_AUTO_UPDATE_TASKSPACE_TIMEOUT=1
assertEq "승인을 기다리다 시간 초과: 실패로 적음" \
  "manual / taskspace: 반영 실패 1곳 / 반영 실패: solo (시간 초과 1초) — ${RETRY_HINT}" "$(taskspaceStatus)"
assertEq "시간 초과: upgrade 가 부른 프로세스도 끝남" "끝남" "$(kill -0 "$(cat "${HOME_DIR}/hang-pid")" 2>/dev/null || echo 끝남)"
rm "${HOME_DIR}/code/solo/mode"
runUpdate
assertEq "시간 초과 뒤 다음 갱신: 다시 불러 끝냄" "2 updated" "$(grep -c . "${HOME_DIR}/calls") $(taskspaceStatus | cut -d' ' -f1)"

echo "8. taskspace 가 없는 장비 · 찾는 폴더"
rm -r "${HOME_DIR}/plugins"
runUpdate
assertEq "플러그인 없음: 있던 줄을 지우고 확인 결과에도 없음" "" "$(taskspaceStatus)$(taskspaceAvailable)"

resetTaskspaces
mv "${HOME_DIR}/code" "${HOME_DIR}/moved"
touch "${HOME_DIR}/moved/solo/left"
runUpdate
assertEq "워크스페이스 없음: 줄이 없음" "" "$(taskspaceStatus)$(taskspaceAvailable)"
runUpdate DOTFILES_AUTO_UPDATE_TASKSPACE_PARENT="${HOME_DIR}/moved"
assertEq "찾는 폴더를 바꿈" "v1 upgrade solo" "$(calls)"

resetTaskspaces
mv "${HOME_DIR}/code/solo/.git" "${HOME_DIR}/solo.git"
echo "gitdir: ${HOME_DIR}/solo.git" > "${HOME_DIR}/code/solo/.git"
touch "${HOME_DIR}/code/solo/left"
runUpdate
assertEq "worktree: 부르지 않음" "" "$(calls)"

echo
echo "통과 ${passCount} · 실패 ${failCount}"

if (( failCount > 0 )); then
  exit 1
fi

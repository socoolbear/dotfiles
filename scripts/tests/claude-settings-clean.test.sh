#!/usr/bin/env bash
# claude-settings-clean.sh 시험 — 임시 저장소 둘 (원격 · 장비) 에서 같은 자리를 고쳐 merge · rebase 충돌을 낸다.
# 임시 HOME · XDG 폴더만 쓰고 비공개 낱말은 지어낸 것이다. 실제 보관 파일 · 낱말 목록은 읽지 않는다.
# 모두 통과하면 0, 하나라도 어긋나면 1. 사용: bash scripts/tests/claude-settings-clean.test.sh
set -euo pipefail

SCRIPT="$(cd "$(dirname "$0")/.." && pwd)/claude-settings-clean.sh"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/claude-settings-clean-test.XXXXXX")"
REMOTE="${ROOT}/remote"
DEVICE="${ROOT}/device"
OUT="${ROOT}/out"
SETTINGS="${DEVICE}/claude/settings.json"
STASH="${ROOT}/state/claude-settings-private/private.json"
PATTERNS="${ROOT}/config/claude/settings-private-patterns"
PENDING="${DEVICE}/.git/claude-private-pending"
SECRET="acme-internal"

# 부른 쪽의 git 설정 · 저장소 (훅 안에서 부를 때) 가 섞이지 않게 한다
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
export HOME="${ROOT}/home" XDG_STATE_HOME="${ROOT}/state" XDG_CONFIG_HOME="${ROOT}/config"
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="${ROOT}/gitconfig" GIT_EDITOR=true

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

# 인자: 이름, 기대 (yes · no), 명령...
assertRun() {
  local name="${1}"
  local expected="${2}"
  local actual=yes

  shift 2
  "$@" > "${OUT}" 2>&1 || actual=no
  assertEq "${name}" "${expected}" "${actual}"
}

device() {
  git -C "${DEVICE}" "$@"
}

fileHas() {
  grep -qF -- "${2}" "${1}"
}

countPrivate() {
  grep -cF -- "${SECRET}" "${1}" 2> /dev/null || true
}

# 저장소의 모든 객체 (닿지 않는 것 포함) 에서 비공개 낱말을 찾는다
countLeaks() {
  git -C "${DEVICE}" cat-file --batch-all-objects --batch | grep -acF -- "${SECRET}" || true
}

# 인자: 파일, jq 식
editJson() {
  local edited

  edited=$(jq --indent 2 "${2}" "${1}")
  printf '%s\n' "${edited}" > "${1}"
}

restoreSettings() {
  bash "${DEVICE}/scripts/claude-settings-clean.sh" restore
}

# 충돌 표시에서 이 장비 · 원격 중 아래쪽 내용만 남긴다 — 사람이 편집기로 푸는 것을 흉내 낸다
resolveConflict() {
  local resolved

  resolved=$(sed -e '/^<<<<<<< /,/^=======$/d' -e '/^>>>>>>> /d' "${SETTINGS}")
  printf '%s\n' "${resolved}" > "${SETTINGS}"
}

# 원격 저장소와, 비공개 훅 · 권한이 든 장비 저장소를 만든다
resetWorld() {
  rm -rf "${REMOTE}" "${DEVICE}" "${ROOT}/state" "${ROOT}/config"
  mkdir -p "${HOME}" "$(dirname "${PATTERNS}")"
  printf '# 주석\n%s\n' "${SECRET}" > "${PATTERNS}"
  git config --file "${GIT_CONFIG_GLOBAL}" user.name test
  git config --file "${GIT_CONFIG_GLOBAL}" user.email test@example.invalid
  git config --file "${GIT_CONFIG_GLOBAL}" init.defaultBranch main
  git config --file "${GIT_CONFIG_GLOBAL}" rerere.enabled true   # git/gitconfig 와 같게

  git init -q "${REMOTE}"
  mkdir -p "${REMOTE}/claude" "${REMOTE}/scripts"
  cp "${SCRIPT}" "${REMOTE}/scripts/"
  echo 'claude/settings.json filter=claude-private' > "${REMOTE}/.gitattributes"
  jq -n --indent 2 '{model: "opus", cleanup: 30, permissions: {allow: ["Bash(ls:*)"]}, hooks: {Stop: [{hooks: [{type: "command", command: "echo public"}]}]}}' \
    > "${REMOTE}/claude/settings.json"
  git -C "${REMOTE}" add -A
  git -C "${REMOTE}" commit -qm "처음"

  git clone -q "${REMOTE}" "${DEVICE}"
  device config filter.claude-private.clean "bash '${DEVICE}/scripts/claude-settings-clean.sh' clean"
  device config filter.claude-private.smudge "bash '${DEVICE}/scripts/claude-settings-clean.sh' smudge"
  device config filter.claude-private.required true
  editJson "${SETTINGS}" ".permissions.allow += [\"Bash(${SECRET}:*)\"] | .hooks.Stop += [{hooks: [{type: \"command\", command: \"${SECRET} notify\"}]}]"
  device add claude/settings.json
}

# 원격과 장비가 같은 줄 (cleanup) 을 다르게 고쳐 커밋한다
divergeWorld() {
  resetWorld
  editJson "${REMOTE}/claude/settings.json" '.cleanup = 60'
  git -C "${REMOTE}" commit -qam "원격"
  editJson "${SETTINGS}" '.cleanup = 90'
  device commit -qam "장비"
  device fetch -q
}

# 인자: rebase · merge
makeConflict() {
  divergeWorld
  assertRun "${1}: 충돌로 멈춘다" no device "${1}" origin/main
  cp "${OUT}" "${ROOT}/conflict-message"
}

# 인자: rebase · merge
continueOperation() {
  if [[ "${1}" == rebase ]]; then
    device rebase --continue
    return
  fi

  device commit -qm "합침"
}

#--------------------------------------------------------------------------
# 1. 충돌 — 파일이 남고, 풀고 되살리면 비공개 항목이 돌아오고, 객체로 새지 않는다
#--------------------------------------------------------------------------
for operation in rebase merge; do
  echo "1. ${operation} 충돌"
  makeConflict "${operation}"
  assertRun "${operation}: 작업 파일이 남는다" yes test -s "${SETTINGS}"
  assertRun "${operation}: 충돌 표시가 있다" yes fileHas "${SETTINGS}" "<<<<<<<"
  assertRun "${operation}: 새 세션을 열지 말라고 알린다" yes fileHas "${ROOT}/conflict-message" "새 Claude 세션을 열지 않는다"
  assertEq "${operation}: status 가 충돌로 보인다" "UU claude/settings.json" "$(device status --porcelain 2> /dev/null)"
  assertRun "${operation}: 충돌 표시가 남으면 add 실패" no device add claude/settings.json
  assertRun "${operation}: 충돌 표시가 남으면 commit -a 실패" no device commit -qam "충돌 채로"
  assertRun "${operation}: 충돌 표시가 남으면 restore 실패" no restoreSettings
  assertEq "${operation}: 보관 파일 그대로" 2 "$(countPrivate "${STASH}")"
  [[ -f "${SETTINGS}" ]] || continue

  resolveConflict
  assertRun "${operation}: restore" yes restoreSettings
  assertEq "${operation}: restore 는 add 하지 않는다" "UU claude/settings.json" "$(device status --porcelain)"
  assertEq "${operation}: 비공개 항목이 작업 파일에 돌아옴" 2 "$(countPrivate "${SETTINGS}")"
  assertRun "${operation}: add" yes device add claude/settings.json
  assertRun "${operation}: 이어서 마친다" yes continueOperation "${operation}"
  assertEq "${operation}: 끝난 뒤 깨끗하다" "" "$(device status --porcelain)"
  assertEq "${operation}: 작업 파일의 비공개 항목" 2 "$(countPrivate "${SETTINGS}")"
  assertEq "${operation}: 보관 파일의 비공개 항목" 2 "$(countPrivate "${STASH}")"
  assertRun "${operation}: 대기 표시가 지워진다" no test -e "${PENDING}"
  assertEq "${operation}: 객체에 비공개 항목 없음" 0 "$(countLeaks)"

  echo "2. ${operation} 충돌 — restore 를 잊고 add"
  makeConflict "${operation}"
  resolveConflict
  assertRun "${operation}: add" yes device add claude/settings.json
  cp "${OUT}" "${ROOT}/add-message"
  assertRun "${operation}: 되살리는 명령을 알린다" yes fileHas "${ROOT}/add-message" "restore"
  assertEq "${operation}: 보관 파일을 비우지 않는다" 2 "$(countPrivate "${STASH}")"
  assertRun "${operation}: 이어서 마친다" yes continueOperation "${operation}"
  assertRun "${operation}: 나중에 restore" yes restoreSettings
  assertEq "${operation}: 비공개 항목이 돌아옴" 2 "$(countPrivate "${SETTINGS}")"
  assertEq "${operation}: 깨끗하다" "" "$(device status --porcelain)"
  assertEq "${operation}: 객체에 비공개 항목 없음" 0 "$(countLeaks)"

  echo "3. ${operation} 충돌 — 그만두기"
  makeConflict "${operation}"
  assertRun "${operation}: --abort" yes device "${operation}" --abort
  assertEq "${operation}: 비공개 항목이 작업 파일에 돌아옴" 2 "$(countPrivate "${SETTINGS}")"
  assertEq "${operation}: 깨끗하다" "" "$(device status --porcelain)"
done

#--------------------------------------------------------------------------
# 4. 충돌 중 다른 smudge (mergetool · 한쪽 고르기) 가 보관 파일의 보호를 풀지 않는다
#--------------------------------------------------------------------------
echo "4. 충돌 중 다른 smudge"
makeConflict merge
assertRun "stage 꺼내기" yes device checkout-index --temp --stage=2 claude/settings.json
resolveConflict
assertRun "add" yes device add claude/settings.json
assertEq "보관 파일을 비우지 않는다" 2 "$(countPrivate "${STASH}")"

makeConflict merge
assertRun "한쪽 고르기" yes device checkout --theirs claude/settings.json
assertEq "한쪽 고르기: 비공개 항목이 작업 파일에 있다" 2 "$(countPrivate "${SETTINGS}")"
assertRun "한쪽 고르기: add" yes device add claude/settings.json
assertRun "한쪽 고르기: 대기 표시가 지워진다" no test -e "${PENDING}"

echo "5. stash pop 충돌"
resetWorld
editJson "${SETTINGS}" '.cleanup = 90'
assertRun "stash" yes device stash
editJson "${SETTINGS}" '.cleanup = 60'
device commit -qam "장비"
assertRun "pop: 충돌로 멈춘다" no device stash pop
assertRun "pop: 충돌 표시가 있다" yes fileHas "${SETTINGS}" "<<<<<<<"
resolveConflict
assertRun "pop: restore" yes restoreSettings
assertEq "pop: 비공개 항목이 돌아옴" 2 "$(countPrivate "${SETTINGS}")"
assertEq "pop: 객체에 비공개 항목 없음" 0 "$(countLeaks)"

#--------------------------------------------------------------------------
# 6. 보관 파일 · 낱말 목록이 이상해도 파일이 사라지지 않는다
#--------------------------------------------------------------------------
echo "6. 보관 파일이 깨짐 · 없음"
resetWorld
echo '{"hooks": broken' > "${STASH}"
rm "${SETTINGS}"
assertRun "깨진 보관 파일: checkout" yes device checkout -- claude/settings.json
assertRun "깨진 보관 파일: 작업 파일이 JSON" yes jq -e '.cleanup == 30' "${SETTINGS}"
touch "${SETTINGS}"
assertRun "깨진 보관 파일: add" yes device add claude/settings.json
assertRun "깨진 보관 파일: 사본을 남긴다" yes fileHas "${STASH}.broken" "broken"

divergeWorld
rm "${STASH}"
assertRun "없는 보관 파일: 충돌로 멈춘다" no device rebase origin/main
assertRun "없는 보관 파일: 충돌 표시가 있다" yes fileHas "${SETTINGS}" "<<<<<<<"

resetWorld
echo '# 낱말 없음' > "${PATTERNS}"
rm "${SETTINGS}"
assertRun "낱말 없는 목록: checkout" yes device checkout -- claude/settings.json
assertEq "낱말 없는 목록: 비공개 항목이 작업 파일에 있다" 2 "$(countPrivate "${SETTINGS}")"

#--------------------------------------------------------------------------
# 7. 평소 동작
#--------------------------------------------------------------------------
echo "7. 평소 동작"
resetWorld
assertEq "비공개 항목만 있으면 status 깨끗" "" "$(device status --porcelain)"
assertEq "비공개 항목만 있으면 diff 없음" "" "$(device diff)"
editJson "${SETTINGS}" '.cleanup = 45'
assertRun "diff: 공개 변경이 보인다" yes bash -c "git -C '${DEVICE}' diff | grep -q 'cleanup.*45'"
assertEq "diff: 비공개 항목이 안 보인다" 0 "$(device diff | countPrivate -)"
assertRun "stash" yes device stash
assertEq "stash: 비공개 항목이 남는다" 2 "$(countPrivate "${SETTINGS}")"
assertRun "stash pop" yes device stash pop
assertRun "stash pop: 변경이 돌아온다" yes jq -e '.cleanup == 45' "${SETTINGS}"
device commit -qam "장비"
assertRun "checkout 옛 커밋" yes device checkout -q HEAD~1
assertEq "checkout: 비공개 항목이 남는다" 2 "$(countPrivate "${SETTINGS}")"
device checkout -q main
editJson "${SETTINGS}" ".permissions.allow |= map(select(contains(\"${SECRET}\") | not))"
device add claude/settings.json
assertEq "일부러 지운 항목은 보관 파일에서도 지워진다" 1 "$(countPrivate "${STASH}")"
editJson "${SETTINGS}" ".hooks.Stop |= .[:1]"
device add claude/settings.json
assertEq "모두 지우면 보관 파일도 빈다" 0 "$(countPrivate "${STASH}")"
assertEq "객체에 비공개 항목 없음" 0 "$(countLeaks)"

echo
echo "통과 ${passCount} · 실패 ${failCount}"

if (( failCount > 0 )); then
  exit 1
fi

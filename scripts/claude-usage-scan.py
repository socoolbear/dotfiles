"""최근 N 일 transcript 에서 스킬·명령·에이전트·도구·MCP·훅 사용량을 센다.

하네스 (플러그인 · 훅 · 규칙) 를 정리할 때 무엇을 실제로 쓰는지 보려고 손으로 돌린다 (Makefile 에 걸지 않음).
주기·정책 검사 아님 (참고 도구) — 주 1회 장비 점검이 부르는 것은 설치된 harness-rebuild 의 analyze 다.
사용: python3 scripts/claude-usage-scan.py <일수> <결과 파일.md>
결과에는 프로젝트 폴더 이름이 들어가므로 저장소에 커밋하지 않는다.
"""
import json
import os
import re
import sys
import time
from collections import Counter, defaultdict

ROOT = os.path.expanduser("~/.claude/projects")
DAYS = int(sys.argv[1]) if len(sys.argv) > 1 else 30
OUT = sys.argv[2]
since = time.time() - DAYS * 86400

skills = Counter()
skill_sessions = defaultdict(set)
commands = Counter()
agents = Counter()
tools = Counter()
mcp = Counter()
hook_block = Counter()
hook_context = Counter()
hook_tool_error = Counter()
sessions = set()
main_sessions = set()
projects = Counter()

CMD_RE = re.compile(r"<command-name>/?([^<]+)</command-name>")
TAG_RE = re.compile(r"^\s*(\[[^\]]{1,30}\])")


def tag_of(text):
    match = TAG_RE.match(text or "")
    return match.group(1) if match else (text or "").strip()[:40].replace("\n", " ")


def scan(path, session):
    with open(path, "r", errors="replace") as handle:
        for line in handle:
            if '"tool_use"' not in line and '"attachment"' not in line and "command-name" not in line and '"is_error":true' not in line:
                continue
            try:
                record = json.loads(line)
            except ValueError:
                continue
            attachment = record.get("attachment")
            if attachment:
                kind = attachment.get("type")
                if kind == "hook_blocking_error":
                    err = attachment.get("blockingError") or {}
                    text = err.get("blockingError") if isinstance(err, dict) else str(err)
                    hook_block[(attachment.get("hookName", "?"), tag_of(text))] += 1
                elif kind == "hook_additional_context":
                    for text in attachment.get("content") or []:
                        hook_context[tag_of(text)] += 1
                continue
            message = record.get("message") or {}
            content = message.get("content")
            if isinstance(content, str):
                if record.get("type") == "user":
                    for name in CMD_RE.findall(content):
                        commands[name.strip()] += 1
                continue
            if not isinstance(content, list):
                continue
            for block in content:
                if not isinstance(block, dict):
                    continue
                if block.get("type") == "text" and record.get("type") == "user":
                    for name in CMD_RE.findall(block.get("text", "")):
                        commands[name.strip()] += 1
                if block.get("type") == "tool_result" and block.get("is_error"):
                    body = block.get("content")
                    if isinstance(body, list):
                        body = " ".join(part.get("text", "") for part in body if isinstance(part, dict))
                    body = str(body or "")
                    if "hook" in body.lower()[:200]:
                        hook_tool_error[tag_of(re.sub(r"^.*?hook error:?\s*", "", body[:300], flags=re.I))] += 1
                if block.get("type") != "tool_use":
                    continue
                name = block.get("name", "?")
                tool_input = block.get("input") or {}
                tools[name] += 1
                if name.startswith("mcp__"):
                    mcp[name.split("__")[1]] += 1
                if name == "Skill":
                    skill = tool_input.get("skill", "?")
                    skills[skill] += 1
                    skill_sessions[skill].add(session)
                if name in ("Agent", "Task"):
                    agents[tool_input.get("subagent_type") or "(default)"] += 1


for project in os.listdir(ROOT):
    base = os.path.join(ROOT, project)
    if not os.path.isdir(base):
        continue
    for dirpath, _, files in os.walk(base):
        for file in files:
            if not file.endswith(".jsonl"):
                continue
            path = os.path.join(dirpath, file)
            if os.path.getmtime(path) < since:
                continue
            session = file[:-6]
            sessions.add(session)
            if "subagents" not in dirpath:
                main_sessions.add(session)
                projects[project] += 1
            scan(path, session)


def section(title, counter, limit=80):
    lines = [f"\n## {title}"]
    for key, count in counter.most_common(limit):
        lines.append(f"{count:6d}  {key}")
    return "\n".join(lines)


report = [f"# 사용 기록 ({DAYS}일) — 메인 세션 {len(main_sessions)}개, 전체 transcript {len(sessions)}개"]
report.append(section("스킬 (Skill 도구 호출 · 세션 수)", Counter({f"{k}  (세션 {len(skill_sessions[k])})": v for k, v in skills.items()})))
report.append(section("슬래시 명령 (사용자 입력)", commands))
report.append(section("에이전트 subagent_type", agents))
report.append(section("MCP 서버별 호출", mcp))
report.append(section("도구 (MCP 제외)", Counter({k: v for k, v in tools.items() if not k.startswith("mcp__")}), 60))
report.append(section("훅 차단 (hookName, 머리말)", Counter({f"{k[0]} {k[1]}": v for k, v in hook_block.items()})))
report.append(section("훅 추가 컨텍스트 (머리말)", hook_context, 60))
report.append(section("도구 호출이 훅에 막힌 오류 (머리말)", hook_tool_error, 40))
report.append(section("프로젝트별 메인 세션", projects, 40))
with open(OUT, "w") as handle:
    handle.write("\n".join(report) + "\n")
print(OUT)

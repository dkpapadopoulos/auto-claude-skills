#!/usr/bin/env python3
"""fake_claude.py - a scripted stand-in for `claude -p` in the runner cells (#412 follow-up, Part B).

It accepts and ignores every flag, and replays the trace named by FAKE_CLAUDE_TRACE: a JSON list of
steps, or {"attempts": [steps, steps, ...]}, where attempt N (0-based, counted across processes in the
file FAKE_CLAUDE_COUNTER) plays attempts[N] and the last one repeats. Steps, in order:

  "init"                                 emit a system/init event
  {"a": msg_id, "tool": [id, name, input], "usage": {...}}
                                         emit an assistant event holding one tool_use block
  {"a": msg_id, "text": "..."}           emit an assistant event holding one text block
  {"a": msg_id, "error": "..."}          emit an assistant event carrying an API error field
  {"r": tool_use_id, "err": bool}        emit a user event holding one tool_result
  {"obs": [tool, tool_use_id], "write": relpath, "commit": bool, "err": bool, "fail": bool}
                                         optionally write relpath and/or commit in the cwd, then feed
                                         the real observer ($UPTAKE_OBSERVER_SH) a PostToolUse payload
                                         (with "fail": a PostToolUseFailure payload, as for a failed tool)
  {"result": {...}}                      emit a result event (fields merged over a success result)
  {"raw": obj}                           emit obj as is
  {"sleep": seconds}                     sleep
  "spawn_sleeper"                        start `sleep 3138` as a child (the kill must reach it)
  "routing" | {"routing": text, "event": name}
                                         append to $HOME/.claude/projects/x/y.jsonl the transcript line
                                         Claude Code writes for a hook's additionalContext: an
                                         attachment of type hook_additional_context, hookEvent `event`
                                         (default UserPromptSubmit), content [text] (default a stub block
                                         beginning SKILL ACTIVATION)
  {"exit": code}                         exit now

Side files: FAKE_CLAUDE_PID (append own pid), FAKE_CLAUDE_ARGV (append argv as a JSON line),
FAKE_CLAUDE_ENV_DUMP (append {"keys": [...sorted env keys], "HOME": ..., "cwd": ...}). Values other
than HOME are never written. Python 3 standard library only.
"""
import json
import os
import subprocess
import sys
import time

ROUTING = "SKILL ACTIVATION (1 skills | DESIGN phase)\n\nfake routing block\n"
USAGE = {"input_tokens": 10, "cache_creation_input_tokens": 0, "cache_read_input_tokens": 0, "output_tokens": 5}


def _append(var, line):
    p = os.environ.get(var)
    if p:
        with open(p, "a", encoding="utf-8") as f:
            f.write(line + "\n")


def _emit(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()


def _attempt():
    p = os.environ.get("FAKE_CLAUDE_COUNTER")
    if not p:
        return 0
    try:
        with open(p, encoding="utf-8") as f:
            n = int(f.read().strip() or "0")
    except (OSError, ValueError):
        n = 0
    with open(p, "w", encoding="utf-8") as f:
        f.write("%d\n" % (n + 1))
    return n


def _observe(step):
    tool, tuid = step["obs"]
    cwd = os.getcwd()
    if step.get("write"):
        path = os.path.join(cwd, step["write"])
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "a", encoding="utf-8") as f:
            f.write("x\n")
    if step.get("commit"):
        subprocess.run(["git", "add", "-A"], cwd=cwd, check=False, stdout=subprocess.DEVNULL)
        subprocess.run(["git", "-c", "user.name=s", "-c", "user.email=s@s", "-c", "commit.gpgsign=false",
                        "commit", "-q", "-m", "subject"], cwd=cwd, check=False, stdout=subprocess.DEVNULL)
    sh = os.environ.get("UPTAKE_OBSERVER_SH")
    if not sh:
        return
    payload = {"session_id": "fake", "cwd": cwd, "hook_event_name": "PostToolUse", "tool_name": tool,
               "tool_input": {}, "tool_response": {"is_error": bool(step.get("err"))}, "tool_use_id": tuid}
    if step.get("fail"):
        payload = {"session_id": "fake", "cwd": cwd, "hook_event_name": "PostToolUseFailure", "tool_name": tool,
                   "tool_input": {}, "tool_use_id": tuid, "error": "Exit code 1", "is_interrupt": False}
    subprocess.run(["bash", sh], input=json.dumps(payload).encode("utf-8"), check=False)


def _routing(step):
    text = ROUTING if step == "routing" else step.get("routing", ROUTING)
    event = "UserPromptSubmit" if step == "routing" else step.get("event", "UserPromptSubmit")
    d = os.path.join(os.environ["HOME"], ".claude", "projects", "x")
    os.makedirs(d, exist_ok=True)
    line = {"type": "attachment", "attachment": {"type": "hook_additional_context", "content": [text],
                                                 "hookName": event, "hookEvent": event, "toolUseID": "u"},
            "uuid": "a1", "sessionId": "fake"}
    with open(os.path.join(d, "y.jsonl"), "a", encoding="utf-8") as f:
        f.write(json.dumps(line) + "\n")


def main():
    _append("FAKE_CLAUDE_PID", str(os.getpid()))
    _append("FAKE_CLAUDE_ARGV", json.dumps(sys.argv[1:]))
    _append("FAKE_CLAUDE_ENV_DUMP", json.dumps({"keys": sorted(os.environ), "HOME": os.environ.get("HOME"),
                                                "cwd": os.getcwd()}))
    with open(os.environ["FAKE_CLAUDE_TRACE"], encoding="utf-8") as f:
        trace = json.load(f)
    n = _attempt()
    if isinstance(trace, dict):
        att = trace["attempts"]
        trace = att[min(n, len(att) - 1)]
    for step in trace:
        if step == "init":
            _emit({"type": "system", "subtype": "init", "session_id": "fake", "model": "claude-opus-5-5"})
        elif step == "routing" or (isinstance(step, dict) and "routing" in step):
            _routing(step)
        elif step == "spawn_sleeper":
            subprocess.Popen(["sleep", "3138"], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                             stderr=subprocess.DEVNULL)
        elif "a" in step:
            if "tool" in step:
                tid, name, inp = step["tool"]
                content = [{"type": "tool_use", "id": tid, "name": name, "input": inp}]
            else:
                content = [{"type": "text", "text": step.get("text", "")}]
            ev = {"type": "assistant", "message": {"id": step["a"], "type": "message", "role": "assistant",
                                                   "content": content, "usage": step.get("usage", USAGE)},
                  "parent_tool_use_id": step.get("parent"), "session_id": "fake"}
            if "error" in step:
                ev["error"] = step["error"]
            _emit(ev)
        elif "r" in step:
            _emit({"type": "user", "message": {"role": "user", "content": [
                {"type": "tool_result", "tool_use_id": step["r"], "is_error": bool(step.get("err")),
                 "content": "ok"}]}, "parent_tool_use_id": None, "session_id": "fake"})
        elif "obs" in step:
            _observe(step)
        elif "result" in step:
            ev = {"type": "result", "subtype": "success", "is_error": False, "total_cost_usd": 0.01}
            ev.update(step["result"])
            _emit(ev)
        elif "raw" in step:
            _emit(step["raw"])
        elif "sleep" in step:
            time.sleep(step["sleep"])
        elif "exit" in step:
            sys.exit(step["exit"])
    return 0


if __name__ == "__main__":
    sys.exit(main())

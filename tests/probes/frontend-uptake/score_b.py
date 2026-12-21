#!/usr/bin/env python3
"""score_b.py - Part B scoring of the frontend uptake pre-registration
(docs/plans/2026-12-21-frontend-uptake-prereg.md).

This file holds `outcome(run_dir)`, the one definition of a run's result. run.py imports it to stop
a subject the moment its outcome is determined, and scoring reads the same function, so live stopping
and scoring cannot disagree. Task 9 extends this module with analyse(), the decision rule and the
`score` / `simulate` CLI. Python 3 standard library only.

A run dir holds stream.jsonl (the subject's stream-json stdout), observer.jsonl (one line per tool
call from observer.sh) and meta.json (`pristine_head`, `is_decoy`).

  order       every tool_use block takes the next position (1, 2, ...) in stream order: assistant
              message order, then content order within the message.
  invocation  a `Skill` tool_use whose input.skill is `frontend-design` or ends in `:frontend-design`,
              or a `Read` whose input.file_path matches /frontend-design/.+/SKILL[.]md$, with a
              tool_result present and not is_error: true.
  write       an observer line of a write-capable tool (Edit Write MultiEdit NotebookEdit Bash Agent
              Task; a failed call is logged too, via PostToolUseFailure) whose porcelain status,
              ignoring lines whose paths (both sides of a rename or copy, in either porcelain column)
              all lie under .claude/, differs from the previous observer line's (the first line
              compares with an empty status), or whose head differs from the pristine head. Its position is that of the tool_use with its tool_use_id; a
              line whose id is in no tool_use sorts after every tool_use.
  uptake      1 iff an invocation exists and precedes the first write, or there is no write.
  determined  an invocation or a write was seen. With live=True (run.py, mid-run) the earliest of
              them counts only once every tool_use before it has a tool_result, so a result that
              arrives out of order cannot decide the run early.
"""
import json
import os
import re

WRITE_TOOLS = frozenset(("Edit", "Write", "MultiEdit", "NotebookEdit", "Bash", "Agent", "Task"))
SKILL_MD = re.compile(r"/frontend-design/.+/SKILL[.]md$")
SKILL_NAME = "frontend-design"


def _read_jsonl(path, limit=None):
    """The JSON-object lines of path; with limit, only its first `limit` bytes."""
    try:
        with open(path, "rb") as f:
            data = f.read() if limit is None else f.read(limit)
    except OSError:
        return []
    out = []
    for line in data.decode("utf-8", "replace").splitlines():
        line = line.strip()
        if not line:
            continue
        try:
            obj = json.loads(line)
        except ValueError:
            continue
        if isinstance(obj, dict):
            out.append(obj)
    return out


def _content(ev):
    msg = ev.get("message")
    c = msg.get("content") if isinstance(msg, dict) else None
    return c if isinstance(c, list) else []


def parse_stream(events):
    """(tool_uses [(id, name, input)] in stream order, results {tool_use_id: is_error})."""
    uses, results = [], {}
    for ev in events:
        typ = ev.get("type")
        for blk in _content(ev):
            if not isinstance(blk, dict):
                continue
            if typ == "assistant" and blk.get("type") == "tool_use":
                inp = blk.get("input")
                uses.append((blk.get("id"), blk.get("name"), inp if isinstance(inp, dict) else {}))
            elif typ == "user" and blk.get("type") == "tool_result":
                results[blk.get("tool_use_id")] = blk.get("is_error") is True
    return uses, results


def qualifies(name, inp):
    if name == "Skill":
        s = inp.get("skill")
        return isinstance(s, str) and (s == SKILL_NAME or s.endswith(":" + SKILL_NAME))
    if name == "Read":
        p = inp.get("file_path")
        return isinstance(p, str) and SKILL_MD.search(p) is not None
    return False


def _unquote(p):
    """A porcelain v1 path: strip C quoting ("a b.css", "caf\\303\\251")."""
    if len(p) >= 2 and p[0] == '"' and p[-1] == '"':
        try:
            return p[1:-1].encode("utf-8").decode("unicode_escape").encode("latin-1").decode("utf-8", "replace")
        except (UnicodeError, ValueError):
            return p[1:-1]
    return p


def _paths(line):
    rest = line[3:] if len(line) > 3 else ""
    if " -> " in rest and ("R" in line[:2] or "C" in line[:2]):
        return [_unquote(x) for x in rest.split(" -> ", 1)]
    return [_unquote(rest)]


def filtered_status(status):
    """The status lines that touch anything outside .claude/."""
    if not isinstance(status, list):
        return []
    return [ln for ln in status if isinstance(ln, str)
            and not all(p == ".claude" or p.startswith(".claude/") for p in _paths(ln))]


def _meta(run_dir):
    try:
        with open(os.path.join(run_dir, "meta.json"), encoding="utf-8") as f:
            m = json.load(f)
        return m if isinstance(m, dict) else {}
    except (OSError, ValueError):
        return {}


def outcome(run_dir, live=False, observer_bytes=None):
    """observer_bytes reads only that prefix of observer.jsonl: run.py passes the size it saw when
    it decided, so the decision and the final outcome read the same lines."""
    meta = _meta(run_dir)
    pristine = meta.get("pristine_head") or ""
    uses, results = parse_stream(_read_jsonl(os.path.join(run_dir, "stream.jsonl")))
    pos = {}
    for i, (tid, _, _) in enumerate(uses, 1):
        pos.setdefault(tid, i)
    unplaced = len(uses) + 1

    inv = None
    for i, (tid, name, inp) in enumerate(uses, 1):
        if qualifies(name, inp) and tid in results and not results[tid]:
            inv = i
            break

    first_write = None
    prev = []
    for ln in _read_jsonl(os.path.join(run_dir, "observer.jsonl"), observer_bytes):
        st = filtered_status(ln.get("status"))
        head = ln.get("head") if isinstance(ln.get("head"), str) else ""
        if ln.get("tool") in WRITE_TOOLS and (st != prev or (pristine and head != pristine)):
            p = pos.get(ln.get("tool_use_id"), unplaced)
            if first_write is None or p < first_write:
                first_write = p
        prev = st

    first = min(x for x in (inv, first_write) if x is not None) if (inv or first_write) else None
    determined = first is not None
    if determined and live:
        settled = all(tid in results for tid, _, _ in uses[:first - 1])
        determined = settled
    uptake = 1 if inv is not None and (first_write is None or inv < first_write) else 0
    if live and not determined:
        uptake = 0
    return {"uptake": uptake, "determined": determined, "first_write_seq": first_write,
            "invocation_seq": inv, "is_decoy": bool(meta.get("is_decoy"))}

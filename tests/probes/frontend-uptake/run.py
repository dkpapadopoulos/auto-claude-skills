#!/usr/bin/env python3
"""run.py - the Part B runner of the frontend uptake pre-registration
(docs/plans/2026-12-21-frontend-uptake-prereg.md, #412 follow-up).

  schedule --items <jsonl> [<jsonl> ...] --out schedule.json [--reps 3]
           Items are {"id","fixture","text","stratum"} lines (stratum decoy marks a decoy). One block
           per (item, rep), rep 1..reps, holding all three arms in a shuffled order; the blocks are
           shuffled too; random.Random(412) draws both, in that order.
  run      --schedule S --arms A --out R [--claude BIN] [--token-cap N] [--limit K] [--only U0,..]
           One headless subject per scheduled (block, arm), block by block, into R/<run_id>/:
           stream.jsonl, observer.jsonl, meta.json, routing.txt, stderr.txt (the first 64 KiB). Per run, in
           a fresh tempfile.mkdtemp() in the system temp dir, prefix "ws-", whose drawn name holds no
           study word, arm, run or item id or stratum and whose root holds no study word (see
           neutral_tmpdir; deleted afterwards, also on a harness failure or an interrupt): plugin/, a copy of the arm, its tree hash checked against arms-manifest.json;
           home/, a fresh HOME from arms.make_home; <fixture>/, a copy of the fixture committed as a git
           repo; settings.json, registering post-tool.sh (a copy of observer.sh) on PostToolUse and
           PostToolUseFailure with the log events.jsonl, a hard link to R/<run_id>/observer.jsonl (so
           nothing the subject is given names the output dir). The subject is
             claude -p "<text>\\n\\n<suffix>" --model claude-opus-5-5 --output-format stream-json
               --verbose --setting-sources project --strict-mcp-config --permission-mode acceptEdits
               --allowedTools "<tools>" --max-budget-usd 2
               --plugin-dir <superpowers> --plugin-dir <arm copy> --plugin-dir <frontend-design>
               --settings <temp>/settings.json
           in its own process group, cwd <temp>/<fixture>, env arms.child_env(home) without any GIT_* or
           UPTAKE_* var or OLDPWD, with PWD the project, PYTHONDONTWRITEBYTECODE=1 and
           PYTEST_ADDOPTS="-p no:cacheprovider" (running the cli fixture writes no cache). stdout
           is read live; after every user event carrying a tool_result, score_b.outcome(live=True)
           is re-evaluated and the group is killed (SIGTERM, 10 s, SIGKILL) once it is determined,
           when an 11th top-level assistant message starts (10 turns), or at 480 s.

stop_reason: invocation | write | turns | wall | exit (the subject ended undetermined) | harness.
The turn cap counts top-level assistant messages only, so 10 full turns count; subagent turns fall
under the wall cap. Observer lines that land after the runner decided to stop move to
observer.late.jsonl, so the final outcome reads exactly what the live decision read.
A harness failure (the prereg's "Failures, stopping and budget") is a setup failure (an arm tree that
differs from the manifest, a HOME or git error, no neutral temp dir, an observer log that cannot be
hard-linked into it: put TMPDIR on the output's filesystem), no system/init event however the run stopped, no
rendered routing block (find_routing: the subject transcript's UserPromptSubmit additionalContext
holding SKILL ACTIVATION, kept as routing.txt with routing_sha256/routing_bytes in meta), or, only for
a subject that ended on its own: no assistant message, an auth/API error result with the run
undetermined, or a non-zero exit with no result event (crash). A turns or wall stop with init seen is
an undetermined run, never a failure. A run gets at most 2 attempts in total, across resumes: a failed
attempt's files move to R/<run_id>/attempt-<n>/ and the next attempt's meta says first_attempt_failure.
Three consecutive failed attempts exit 5; rerunning the same command resumes, skipping finished runs. A
run left `running` by an interrupted runner moves to interrupted-<n>/ and is rerun without counting
as an attempt; the temp dir its meta records (tmpdir, written as soon as it is made) is removed first,
so a hard-killed runner leaves no HOME copy behind once the run is resumed. The token cap (the sum of
input, cache_create, cache_read and output over every attempt in R) is checked before each block: on
reaching it the run stops with exit 4. R/run-state.json, written on every exit
(including an exception, Ctrl-C and SIGTERM), lists complete_blocks (every scheduled run has its final
meta: done, or cannot-check after its last attempt) and partial_blocks; only complete
blocks are scored, and a cannot-check run is excluded at run level, never voiding its block. --limit K stops after K
new runs (exit 0). Every GIT_* variable is dropped from the subject's env.

Exit codes: 0 done or limit, 2 bad input or an output path inside a git repository, 4 token cap,
5 three consecutive harness failures, 130 interrupted. Outputs are mode 0600; stdout prints run ids and counts only.
Python 3 standard library only.
"""
import sys

sys.dont_write_bytecode = True

import argparse  # noqa: E402
import glob  # noqa: E402
import hashlib  # noqa: E402
import importlib.util  # noqa: E402
import json  # noqa: E402
import os  # noqa: E402
import queue  # noqa: E402
import random  # noqa: E402
import re  # noqa: E402
import shutil  # noqa: E402
import signal  # noqa: E402
import stat  # noqa: E402
import shlex  # noqa: E402
import subprocess  # noqa: E402
import tempfile  # noqa: E402
import threading  # noqa: E402
import time  # noqa: E402

_HERE = os.path.dirname(os.path.abspath(__file__))


def _load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


arms = _load("uptake_arms", os.path.join(_HERE, "arms.py"))
score_b = _load("uptake_score_b", os.path.join(_HERE, "score_b.py"))
sys.path.insert(0, os.path.join(_HERE, "..", "real-prompt-replay"))
from extract import open_private, refuse_repo_path  # noqa: E402

SEED = 412
REPS = 3
ARMS = ("U0", "U1", "U2")
SUFFIX = "No one is available to answer questions. Use your judgement and see it through."
MODEL = "claude-opus-5-5"
ALLOWED_TOOLS = "Bash Read Edit Write MultiEdit Grep Glob Skill Agent Task TodoWrite NotebookEdit"
MAX_BUDGET_USD = "2"
TURN_CAP = 10
WALL_CAP = 480
KILL_GRACE = 10
MAX_CONSECUTIVE = 3
MAX_ATTEMPTS = score_b.MAX_ATTEMPTS  # one constant: the scorer's finality test reads the same one
STDERR_KEEP = 64 * 1024
OBSERVER = os.path.join(_HERE, "observer.sh")
FIXTURES = os.path.join(_HERE, "fixtures")
SP_DEFAULT = "~/.claude/plugins/cache/superpowers-marketplace/superpowers/7.1.0"
FD_DEFAULT = "~/.claude/plugins/cache/claude-plugins-official/frontend-design/1.1.1"
API_ERROR_RE = re.compile(r"(?i)api error|invalid api key|authenticat|/login|unauthori[sz]ed|forbidden|"
                          r"rate.?limit|overloaded|credit balance|billing")
GIT_ENV = {"GIT_AUTHOR_NAME": "dev", "GIT_AUTHOR_EMAIL": "dev@example.invalid",
           "GIT_COMMITTER_NAME": "dev", "GIT_COMMITTER_EMAIL": "dev@example.invalid",
           "GIT_AUTHOR_DATE": "2026-12-21T00:00:00Z", "GIT_COMMITTER_DATE": "2026-12-21T00:00:00Z",
           "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": os.devnull}
ITEM_KEYS = ("id", "fixture", "text", "stratum")
# What the subject is given must not name the study: the temp dir's path is redrawn until it holds none
# of these, the run's arm, run id, item id or stratum (case-insensitive).
STUDY_WORDS = ("uptake", "probe", "pilot", "decoy", "stratum")
TMP_PREFIX = "ws-"
TMP_DRAWS = 20
OBSERVER_COPY = "post-tool.sh"
OBSERVER_LOG = "events.jsonl"
SETTINGS = "settings.json"
SUBJECT_ENV = {"PYTHONDONTWRITEBYTECODE": "1", "PYTEST_ADDOPTS": "-p no:cacheprovider"}


ROUTING_MARK = "SKILL ACTIVATION"


class Harness(Exception):
    """A setup failure that makes the attempt a harness failure."""


def _write_json(path, obj):
    with open_private(path) as f:
        json.dump(obj, f, indent=1, sort_keys=False)
        f.write("\n")


def _read_json(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


# ---------------------------------------------------------------- schedule

def read_items(paths):
    items, seen = [], set()
    for p in paths:
        with open(p, encoding="utf-8") as f:
            for n, line in enumerate(f, 1):
                if not line.strip():
                    continue
                it = json.loads(line)
                if not isinstance(it, dict) or any(not isinstance(it.get(k), str) or not it.get(k) for k in ITEM_KEYS):
                    raise ValueError("%s line %d: needs string %s" % (os.path.basename(p), n, ", ".join(ITEM_KEYS)))
                if it["id"] in seen:
                    raise ValueError("duplicate item id %s" % it["id"])
                seen.add(it["id"])
                items.append({k: it[k] for k in ITEM_KEYS})
    if not items:
        raise ValueError("no items")
    return items


def make_schedule(items, reps=REPS, seed=SEED):
    rng = random.Random(seed)
    blocks = []
    for it in items:
        for rep in range(1, reps + 1):
            order = list(ARMS)
            rng.shuffle(order)
            blocks.append((it["id"], rep, order))
    rng.shuffle(blocks)
    return {"seed": seed, "reps": reps, "arms": list(ARMS),
            "items": {it["id"]: {"fixture": it["fixture"], "stratum": it["stratum"], "text": it["text"]} for it in items},
            "blocks": [{"block": n, "item": i, "rep": r, "arms": o} for n, (i, r, o) in enumerate(blocks, 1)]}


def cmd_schedule(a):
    paths = [p for arg in a.items for p in arg.split(",") if p]
    if refuse_repo_path(os.path.dirname(os.path.abspath(a.out))):
        return 2
    try:
        sched = make_schedule(read_items(paths), a.reps)
    except (OSError, ValueError) as e:
        print("bad input: %s" % e, file=sys.stderr)
        return 2
    _write_json(a.out, sched)
    n_dec = sum(1 for v in sched["items"].values() if v["stratum"] == "decoy")
    print("schedule: items=%d decoys=%d reps=%d blocks=%d runs=%d seed=%d" % (
        len(sched["items"]), n_dec, sched["reps"], len(sched["blocks"]), 3 * len(sched["blocks"]), SEED))
    return 0


# ---------------------------------------------------------------- one run

def run_id_for(block, arm, item):
    return "b%03d-%s-%s" % (block, arm, re.sub(r"[^A-Za-z0-9_.-]", "_", item))


def _rmtree(path):
    def onerror(func, p, _exc):
        try:
            os.chmod(os.path.dirname(p), 0o700)
            os.chmod(p, stat.S_IWUSR | stat.S_IRUSR | stat.S_IXUSR)
            func(p)
        except OSError:
            pass
    if not os.path.lexists(path):
        return
    if sys.version_info >= (3, 12):
        shutil.rmtree(path, onexc=onerror)
    else:
        shutil.rmtree(path, onerror=onerror)


def _git(args, cwd):
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    env.update(GIT_ENV)
    r = subprocess.run(["git", "-c", "init.defaultBranch=main", "-c", "commit.gpgsign=false",
                        "-c", "core.hooksPath=" + os.devnull] + args, cwd=cwd, env=env,
                       stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=60)
    if r.returncode != 0:
        raise Harness("git %s failed" % args[0])
    return r.stdout.strip()


def neutral_tmpdir(avoid):
    """A fresh tempfile.mkdtemp(prefix=TMP_PREFIX) in the system temp dir. The name the runner draws
    (the mkdtemp basename) holds none of STUDY_WORDS or avoid (the arm, run and item ids and the
    stratum), case-insensitive: a draw that does is removed and redrawn, up to TMP_DRAWS times, then
    Harness. The temp root (and its realpath) is not ours to draw, so it is checked against STUDY_WORDS
    only: an id as short as `ui` or `U1` turns up by chance in a random root (`.../acs-test.5uI9NP4E`)
    and says nothing, but a root that names the study is a Harness (set TMPDIR)."""
    root = tempfile.gettempdir()
    if any(w in (root + "\0" + os.path.realpath(root)).lower() for w in STUDY_WORDS):
        raise Harness("tmpdir_names_the_study")
    words = [w.lower() for w in STUDY_WORDS + tuple(avoid) if w]
    for _ in range(TMP_DRAWS):
        d = tempfile.mkdtemp(prefix=TMP_PREFIX, dir=root)
        if not any(w in os.path.basename(d).lower() for w in words):
            return d
        os.rmdir(d)
    raise Harness("tmpdir_names_the_study")


def observer_settings(sh, log):
    """The --settings content: sh run with the log path as its argument, on PostToolUse and
    PostToolUseFailure (a failing tool fires only the latter), matcher *."""
    cmd = "bash %s %s" % (shlex.quote(sh), shlex.quote(log))
    entry = [{"matcher": "*", "hooks": [{"type": "command", "command": cmd}]}]
    return {"hooks": {"PostToolUse": entry, "PostToolUseFailure": [dict(e) for e in entry]}}


def _kill(proc):
    """SIGTERM to the process group, up to KILL_GRACE s for the leader and the rest, then SIGKILL."""
    pg = proc.pid
    try:
        os.killpg(pg, signal.SIGTERM)
    except (ProcessLookupError, PermissionError):
        pass
    deadline = time.monotonic() + KILL_GRACE
    try:
        proc.wait(timeout=KILL_GRACE)
    except subprocess.TimeoutExpired:
        pass
    while time.monotonic() < deadline:
        try:
            os.killpg(pg, 0)
        except (ProcessLookupError, PermissionError):
            break
        time.sleep(0.05)
    else:
        try:
            os.killpg(pg, signal.SIGKILL)
        except (ProcessLookupError, PermissionError):
            pass
    try:
        proc.wait(timeout=5)
    except subprocess.TimeoutExpired:
        pass


def _tokens(usage):
    t = {"input": 0, "cache_create": 0, "cache_read": 0, "output": 0}
    for u in usage.values():
        for key, src in (("input", "input_tokens"), ("cache_create", "cache_creation_input_tokens"),
                         ("cache_read", "cache_read_input_tokens"), ("output", "output_tokens")):
            v = u.get(src)
            if isinstance(v, int) and not isinstance(v, bool) and v > 0:
                t[key] += v
    return t


def _has_tool_result(ev):
    c = (ev.get("message") or {}).get("content") if isinstance(ev.get("message"), dict) else None
    return isinstance(c, list) and any(isinstance(b, dict) and b.get("type") == "tool_result" for b in c)


def _api_error_result(res):
    if not isinstance(res, dict) or res.get("is_error") is not True:
        return False
    return bool(res.get("api_error_status")) or bool(API_ERROR_RE.search(str(res.get("result", ""))))


def find_routing(home):
    """The ACS routing block the subject saw: the first UserPromptSubmit hook additionalContext in its
    own transcript (<home>/.claude/projects/*/*.jsonl) holding SKILL ACTIVATION, from the marker on.
    stream-json does not carry hook output; the transcript records it as a line
    {"type":"attachment","attachment":{"type":"hook_additional_context","hookEvent":"UserPromptSubmit",
    "content":[text]}}. None when no block rendered."""
    for path in sorted(glob.glob(os.path.join(home, ".claude", "projects", "*", "*.jsonl"))):
        try:
            with open(path, encoding="utf-8", errors="replace") as f:
                for line in f:
                    if ROUTING_MARK not in line:
                        continue
                    try:
                        o = json.loads(line)
                    except ValueError:
                        continue
                    a = o.get("attachment") if isinstance(o, dict) and o.get("type") == "attachment" else None
                    if not isinstance(a, dict) or a.get("type") != "hook_additional_context" \
                            or a.get("hookEvent") != "UserPromptSubmit":
                        continue
                    content = a.get("content")
                    for x in (content if isinstance(content, list) else [content]):
                        if isinstance(x, str) and ROUTING_MARK in x:
                            return x[x.index(ROUTING_MARK):]
        except OSError:
            continue
    return None


PLUGIN_ROOT_TOKEN = "${CLAUDE_PLUGIN_ROOT}"


def canon_routing(text, roots):
    """text with every occurrence of each plugin-root path (the CLAUDE_PLUGIN_ROOT the hook ran under,
    and its realpath) replaced by the literal ${CLAUDE_PLUGIN_ROOT}. The hashed form of a routing
    block: the design-seed hint embeds the absolute plugin path, which differs per run."""
    cands = set()
    for r in roots:
        if r:
            cands.add(r.rstrip("/"))
            cands.add(os.path.realpath(r).rstrip("/"))
    for r in sorted((c for c in cands if c), key=len, reverse=True):
        text = text.replace(r, PLUGIN_ROOT_TOKEN)
    return text


def routing_sha(text, roots):
    """sha256 of the canonicalised routing text (UTF-8)."""
    return hashlib.sha256(canon_routing(text, roots).encode("utf-8")).hexdigest()


def _complete_bytes(path):
    """The length of path up to and including its last newline (0 when absent)."""
    try:
        with open(path, "rb") as f:
            data = f.read()
    except OSError:
        return 0
    return data.rfind(b"\n") + 1


def cut_observer(rd, nbytes):
    """Keep the first nbytes of observer.jsonl, move the rest to observer.late.jsonl; returns the
    number of late lines. The final outcome then reads what the live decision read."""
    path = os.path.join(rd, "observer.jsonl")
    try:
        with open(path, "rb") as f:
            data = f.read()
    except OSError:
        return 0
    late = data[nbytes:]
    if not late:
        return 0
    with open_private(os.path.join(rd, "observer.late.jsonl")) as f:
        f.write(late.decode("utf-8", "replace"))
    with open(path, "r+b") as f:
        f.truncate(nbytes)
    return late.count(b"\n") + (0 if late.endswith(b"\n") else 1)


def live_session(cmd, cwd, env, rd, err_path, turn_cap, wall_cap):
    """Launch, read stdout live into rd/stream.jsonl, stop at determination or a cap. Returns a dict."""
    st = {"init": False, "top": [], "msgs": set(), "usage": {}, "api_error": None, "result": None, "stop": None,
          "obs_cut": None, "killed": False}
    obs = os.path.join(rd, "observer.jsonl")
    t0 = time.monotonic()
    with open_private(os.path.join(rd, "stream.jsonl")) as out, open(err_path, "wb") as err:
        proc = subprocess.Popen(cmd, cwd=cwd, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                stderr=err, start_new_session=True)
        q = queue.Queue()

        def reader():
            try:
                for raw in iter(proc.stdout.readline, b""):
                    q.put(raw)
            except (OSError, ValueError):
                pass
            q.put(None)

        th = threading.Thread(target=reader, daemon=True)
        th.start()
        try:
            while True:
                left = wall_cap - (time.monotonic() - t0)
                if left <= 0:
                    st["stop"], st["obs_cut"] = "wall", _complete_bytes(obs)
                    break
                try:
                    raw = q.get(timeout=min(left, 1.0))
                except queue.Empty:
                    continue
                if raw is None:
                    break
                line = raw.decode("utf-8", "replace")
                out.write(line if line.endswith("\n") else line + "\n")
                out.flush()
                try:
                    ev = json.loads(line)
                except ValueError:
                    continue
                if not isinstance(ev, dict):
                    continue
                typ = ev.get("type")
                if typ == "system" and ev.get("subtype") == "init":
                    st["init"] = True
                elif typ == "assistant":
                    msg = ev.get("message") if isinstance(ev.get("message"), dict) else {}
                    mid = msg.get("id") or "noid-%d" % len(st["msgs"])
                    st["msgs"].add(mid)
                    if isinstance(msg.get("usage"), dict):
                        st["usage"][mid] = msg["usage"]
                    if ev.get("error"):
                        st["api_error"] = str(ev.get("error"))[:200]
                    if ev.get("parent_tool_use_id") is None and mid not in st["top"]:
                        st["top"].append(mid)
                        if len(st["top"]) > turn_cap:
                            st["stop"], st["obs_cut"] = "turns", _complete_bytes(obs)
                            break
                elif typ == "user" and _has_tool_result(ev):
                    cut = _complete_bytes(obs)
                    o = score_b.outcome(rd, live=True, observer_bytes=cut)
                    if o["determined"]:
                        st["stop"] = "invocation" if o["uptake"] else "write"
                        st["obs_cut"] = cut
                        break
                elif typ == "result":
                    st["result"] = ev
        finally:
            if st["stop"] is None:
                try:
                    proc.wait(timeout=max(1.0, min(KILL_GRACE, wall_cap - (time.monotonic() - t0))))
                except subprocess.TimeoutExpired:
                    pass
            st["killed"] = proc.poll() is None
            _kill(proc)
            th.join(timeout=2)
            try:
                proc.stdout.close()
            except OSError:
                pass
    st["exit_code"] = proc.returncode
    st["wall_s"] = round(time.monotonic() - t0, 2)
    return st


def attempt(spec, ctx, first_attempt_failure):
    """One attempt of one run. Writes R/<run_id>/{stream.jsonl,observer.jsonl,meta.json,stderr.txt}."""
    rd = os.path.join(ctx["out"], spec["run_id"])
    os.makedirs(rd, mode=0o700, exist_ok=True)
    meta = {k: spec[k] for k in ("run_id", "item", "arm", "rep", "block", "fixture", "stratum", "is_decoy")}
    meta.update({"status": "running", "first_attempt_failure": first_attempt_failure, "pristine_head": None,
                 "arm_tree_sha256": ctx["manifest"]["arms"].get(spec["arm"])})
    obs_log = os.path.join(rd, "observer.jsonl")
    for name in ("stream.jsonl", "observer.jsonl", "stderr.txt"):
        open_private(os.path.join(rd, name)).close()
    for name in ("routing.txt", "observer.late.jsonl"):
        if os.path.isfile(os.path.join(rd, name)):
            os.remove(os.path.join(rd, name))
    st = {"init": False, "top": [], "msgs": set(), "usage": {}, "api_error": None, "result": None,
          "stop": None, "exit_code": None, "wall_s": 0.0, "obs_cut": None, "killed": False}
    late = 0
    routing = None
    tmp = home = arm_copy = err_path = None
    harness = None
    try:
        try:
            # Everything the subject is given lives here, never under the output dir: its path would
            # name the study, the arm and the item (see neutral_tmpdir).
            tmp = neutral_tmpdir((spec["arm"], spec["run_id"], spec["item"], spec["stratum"]))
            # Recorded while running, so a resume after a hard kill can remove it (remove_stale_tmpdir): it
            # holds a .claude.json copy with the account and a hard link to observer.jsonl.
            meta["tmpdir"] = tmp
            _write_json(os.path.join(rd, "meta.json"), meta)
            err_path = os.path.join(tmp, "stderr.raw")
            arm_copy = os.path.join(tmp, "plugin")
            shutil.copytree(os.path.join(ctx["arms"], spec["arm"]), arm_copy, symlinks=True)
            if arms.tree_hash(arm_copy) != meta["arm_tree_sha256"]:
                raise Harness("arm_tree_mismatch")
            home = os.path.join(tmp, "home")
            try:
                arms.make_home(arm_copy, home, ctx["real_home"])
            except SystemExit as e:
                raise Harness("home: %s" % str(e)[:200])
            proj = os.path.join(tmp, spec["fixture"])
            shutil.copytree(os.path.join(ctx["fixtures"], spec["fixture"]), proj, symlinks=True)
            _git(["init", "-q"], proj)
            _git(["add", "-A"], proj)
            _git(["commit", "-q", "-m", "fixture"], proj)
            meta["pristine_head"] = _git(["rev-parse", "HEAD"], proj)
            # The observer appends to a neutral name in the temp dir, a hard link to the run's own
            # observer.jsonl, so the settings file never names the output dir.
            log = os.path.join(tmp, OBSERVER_LOG)
            try:
                os.link(obs_log, log)
            except OSError:
                raise Harness("observer_log_link")
            sh = os.path.join(tmp, OBSERVER_COPY)
            shutil.copyfile(OBSERVER, sh)
            settings = os.path.join(tmp, SETTINGS)
            _write_json(settings, observer_settings(sh, log))
            env = {k: v for k, v in arms.child_env(home).items()
                   if not k.startswith(("GIT_", "UPTAKE_")) and k != "OLDPWD"}
            env["PWD"] = proj
            env.update(SUBJECT_ENV)
            _write_json(os.path.join(rd, "meta.json"), meta)
            cmd = [ctx["claude"], "-p", spec["text"] + "\n\n" + SUFFIX, "--model", MODEL,
                   "--output-format", "stream-json", "--verbose", "--setting-sources", "project",
                   "--strict-mcp-config", "--permission-mode", "acceptEdits", "--allowedTools", ALLOWED_TOOLS,
                   "--max-budget-usd", MAX_BUDGET_USD, "--plugin-dir", ctx["sp"], "--plugin-dir", arm_copy,
                   "--plugin-dir", ctx["fd"], "--settings", settings]
            st = live_session(cmd, proj, env, rd, err_path, ctx["turn_cap"], ctx["wall_cap"])
        except Harness as e:
            harness = str(e)
        except (OSError, subprocess.SubprocessError, shutil.Error) as e:
            harness = "setup: %s" % e.__class__.__name__
        if st["obs_cut"] is not None:
            late = cut_observer(rd, st["obs_cut"])
        routing = find_routing(home) if home else None
        if routing is not None:
            with open_private(os.path.join(rd, "routing.txt")) as f:
                f.write(routing)
        o = score_b.outcome(rd)
        stop = st["stop"]
        # The prereg's harness failures: no system/init (whatever stopped the run), an auth error or a
        # crash (only for a subject that ended on its own: a turns or wall stop with init seen is an
        # undetermined run, never a failure), and no rendered routing block.
        if harness is None and not st["init"]:
            harness = "no_init"
        if harness is None and stop is None:
            if not st["msgs"]:
                harness = "no_assistant"
            elif not o["determined"] and _api_error_result(st["result"]):
                harness = "api_error"
            elif (not o["determined"] and st["result"] is None and not st["killed"]
                  and st["exit_code"] not in (0, None)):
                harness = "crash"
        if harness is None and routing is None:
            harness = "no_routing"
        if harness is not None:
            stop = "harness"
        elif stop is None:
            stop = ("invocation" if o["uptake"] else "write") if o["determined"] else "exit"
        res = st["result"] if isinstance(st["result"], dict) else {}
        meta.update({"status": "done", "stop_reason": stop, "tokens": _tokens(st["usage"]),
                     "total_cost_usd": res.get("total_cost_usd"), "harness_failure": harness is not None,
                     "harness_reason": harness, "assistant_messages": len(st["top"]),
                     "all_assistant_messages": len(st["msgs"]), "exit_code": st["exit_code"], "wall_s": st["wall_s"],
                     "api_error_event": st["api_error"], "observer_late_lines": late,
                     "routing_rendered": routing is not None,
                     "routing_sha256": routing_sha(routing, [arm_copy]) if routing is not None else None,
                     "routing_bytes": len(routing.encode("utf-8")) if routing is not None else 0, "outcome": o})
        _write_json(os.path.join(rd, "meta.json"), meta)
        if err_path and os.path.isfile(err_path):
            with open(err_path, "rb") as f:
                head = f.read(STDERR_KEEP)
            with open_private(os.path.join(rd, "stderr.txt")) as f:
                f.write(head.decode("utf-8", "replace"))
    finally:
        if tmp:
            _rmtree(tmp)
    return meta


# ---------------------------------------------------------------- the run loop

def _meta_at(path):
    try:
        m = _read_json(path)
        return m if isinstance(m, dict) else None
    except (OSError, ValueError):
        return None


def _done(out, run_id):
    m = _meta_at(os.path.join(out, run_id, "meta.json"))
    return m is not None and m.get("status") == "done" and m.get("harness_failure") is False


def remove_stale_tmpdir(m):
    """Remove the temp dir a run left `running` recorded (meta tmpdir), when it is still there: an
    absolute path to a real directory (not a symlink) whose name starts with TMP_PREFIX. Anything else
    is left alone. Returns True when one was removed."""
    d = m.get("tmpdir") if isinstance(m, dict) else None
    if not isinstance(d, str) or not os.path.isabs(d) or os.path.islink(d) or not os.path.isdir(d) \
            or not os.path.basename(d.rstrip("/")).startswith(TMP_PREFIX):
        return False
    _rmtree(d)
    return not os.path.lexists(d)


def _park(out, run_id, prefix="attempt"):
    """Move a run's top-level files to R/<run_id>/<prefix>-<n>/: attempt-<n> for a failed attempt
    (counted), interrupted-<n> for one the runner never finished (not counted)."""
    rd = os.path.join(out, run_id)
    n = 1
    while os.path.exists(os.path.join(rd, "%s-%d" % (prefix, n))):
        n += 1
    dst = os.path.join(rd, "%s-%d" % (prefix, n))
    os.makedirs(dst, mode=0o700)
    for name in os.listdir(rd):
        if os.path.isfile(os.path.join(rd, name)) and not os.path.islink(os.path.join(rd, name)):
            os.rename(os.path.join(rd, name), os.path.join(dst, name))


def _attempts_used(out, run_id):
    """Failed attempts so far: parked attempt-<n> dirs plus a top-level finished harness meta."""
    rd = os.path.join(out, run_id)
    if not os.path.isdir(rd):
        return 0
    n = sum(1 for d in os.listdir(rd) if d.startswith("attempt-"))
    m = _meta_at(os.path.join(rd, "meta.json"))
    return n + (1 if m and m.get("status") == "done" and m.get("harness_failure") is True else 0)


def _pending(out, run_id):
    """Still to run: not done, and fewer than MAX_ATTEMPTS failed attempts."""
    return not _done(out, run_id) and _attempts_used(out, run_id) < MAX_ATTEMPTS


class Stopped(BaseException):
    """SIGTERM: stop like a KeyboardInterrupt, so run-state.json is still written."""


def _on_term(_signum, _frame):
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    raise Stopped()


def _tokens_spent(out):
    total = 0
    for rid in os.listdir(out):
        rd = os.path.join(out, rid)
        if not os.path.isdir(rd):
            continue
        paths = [os.path.join(rd, "meta.json")] + [os.path.join(rd, d, "meta.json") for d in os.listdir(rd)
                                                   if d.startswith("attempt-")]
        for p in paths:
            m = _meta_at(p)
            if m and isinstance(m.get("tokens"), dict):
                total += sum(v for v in m["tokens"].values() if isinstance(v, int))
    return total


def _final(out, run_id):
    """The run has its final meta: done and not a harness failure, or a harness failure with every
    attempt used (cannot-check). A failed attempt whose rerun is still owed is not final."""
    if _done(out, run_id):
        return True
    m = _meta_at(os.path.join(out, run_id, "meta.json"))
    return (m is not None and m.get("status") == "done" and m.get("harness_failure") is True
            and _attempts_used(out, run_id) >= MAX_ATTEMPTS)


def _write_state(out, plan, stop):
    """complete_blocks: every run of the block is final (a cannot-check run does not void its block;
    the scorer excludes it at run level). partial_blocks: some but not all final."""
    complete, partial = [], []
    for block, specs in plan:
        final = [s for s in specs if _final(out, s["run_id"])]
        if len(final) == len(specs):
            complete.append(block)
        elif final:
            partial.append(block)
    _write_json(os.path.join(out, "run-state.json"),
                {"stop": stop, "complete_blocks": complete, "partial_blocks": partial,
                 "runs_done": sum(1 for _, specs in plan for s in specs if _done(out, s["run_id"])),
                 "runs_cannot_check": sum(1 for _, specs in plan for s in specs
                                          if _final(out, s["run_id"]) and not _done(out, s["run_id"])),
                 "runs_scheduled": sum(len(specs) for _, specs in plan), "tokens_spent": _tokens_spent(out)})
    return complete, partial


def build_plan(sched, only):
    plan = []
    for b in sched["blocks"]:
        it = sched["items"][b["item"]]
        specs = []
        for arm in b["arms"]:
            if only and arm not in only:
                continue
            specs.append({"run_id": run_id_for(b["block"], arm, b["item"]), "item": b["item"], "arm": arm,
                          "rep": b["rep"], "block": b["block"], "fixture": it["fixture"], "stratum": it["stratum"],
                          "is_decoy": it["stratum"] == "decoy", "text": it["text"]})
        if specs:
            plan.append((b["block"], specs))
    return plan


def cmd_run(a):
    if refuse_repo_path(a.out):
        return 2
    try:
        sched = _read_json(a.schedule)
        manifest = _read_json(os.path.join(a.arms, "arms-manifest.json"))
        only = [x for x in (a.only or "").split(",") if x]
        if any(x not in ARMS for x in only):
            raise ValueError("--only takes arms from %s" % ",".join(ARMS))
        plan = build_plan(sched, only)
        for _, specs in plan:
            for s in specs:
                if not os.path.isdir(os.path.join(a.fixtures, s["fixture"])):
                    raise ValueError("no fixture %s" % s["fixture"])
    except (OSError, ValueError, KeyError, TypeError) as e:
        print("bad input: %s" % e, file=sys.stderr)
        return 2
    claude = shutil.which(a.claude) or (a.claude if os.access(a.claude, os.X_OK) else None)
    sp, fd = os.path.expanduser(a.sp_plugin), os.path.expanduser(a.fd_plugin)
    missing = [n for n, ok in (("--claude", claude), ("--sp-plugin", os.path.isdir(sp)), ("--fd-plugin", os.path.isdir(fd)))
               if not ok]
    if missing:
        print("bad input: not found: %s" % " ".join(missing), file=sys.stderr)
        return 2
    os.makedirs(a.out, mode=0o700, exist_ok=True)
    ctx = {"out": os.path.abspath(a.out), "arms": os.path.abspath(a.arms), "manifest": manifest,
           "fixtures": os.path.abspath(a.fixtures), "claude": os.path.abspath(claude), "sp": os.path.abspath(sp),
           "fd": os.path.abspath(fd), "real_home": a.real_home, "turn_cap": a.turn_cap, "wall_cap": a.wall_cap}
    consecutive, new_runs, stop, rc = 0, 0, "done", 0
    signal.signal(signal.SIGTERM, _on_term)
    try:
        for block, specs in plan:
            todo = [s for s in specs if _pending(ctx["out"], s["run_id"])]
            if not todo:
                continue
            if a.token_cap is not None and _tokens_spent(ctx["out"]) >= a.token_cap:
                stop, rc = "token_cap", 4
                break
            for s in todo:
                if a.limit is not None and new_runs >= a.limit:
                    stop = "limit"
                    break
                rid = s["run_id"]
                m = _meta_at(os.path.join(ctx["out"], rid, "meta.json"))
                if m is not None and m.get("status") != "done":
                    remove_stale_tmpdir(m)
                    _park(ctx["out"], rid, "interrupted")
                used = _attempts_used(ctx["out"], rid)
                if os.path.exists(os.path.join(ctx["out"], rid, "meta.json")):
                    _park(ctx["out"], rid)
                new_runs += 1
                while True:
                    meta = attempt(s, ctx, used > 0)
                    print("run %s stop=%s determined=%s uptake=%s harness=%s tokens=%d" % (
                        rid, meta["stop_reason"], meta["outcome"]["determined"], meta["outcome"]["uptake"],
                        meta["harness_reason"] or "no", sum(meta["tokens"].values())))
                    if not meta["harness_failure"]:
                        consecutive = 0
                        break
                    consecutive += 1
                    used += 1
                    if consecutive >= MAX_CONSECUTIVE:
                        if used < MAX_ATTEMPTS:
                            _park(ctx["out"], rid)
                        stop, rc = "harness_pause", 5
                        break
                    if used >= MAX_ATTEMPTS:
                        break
                    _park(ctx["out"], rid)
                if rc == 5:
                    break
            if rc == 5 or stop == "limit":
                break
    except (KeyboardInterrupt, Stopped):
        stop, rc = "interrupted", 130
    except BaseException:
        stop = "error"
        raise
    finally:
        complete, partial = _write_state(ctx["out"], plan, stop)
        print("run-state: stop=%s complete_blocks=%d partial_blocks=%d new_runs=%d tokens_spent=%d" % (
            stop, len(complete), len(partial), new_runs, _tokens_spent(ctx["out"])))
    return rc


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sp = p.add_subparsers(dest="cmd", required=True)
    s = sp.add_parser("schedule")
    s.add_argument("--items", nargs="+", required=True)
    s.add_argument("--out", required=True)
    s.add_argument("--reps", type=int, default=REPS)
    r = sp.add_parser("run")
    r.add_argument("--schedule", required=True)
    r.add_argument("--arms", required=True)
    r.add_argument("--out", required=True)
    r.add_argument("--claude", default="claude")
    r.add_argument("--token-cap", type=int)
    r.add_argument("--limit", type=int)
    r.add_argument("--only", help="comma-separated arms to run (the pilot runs U0 only)")
    r.add_argument("--fixtures", default=FIXTURES)
    r.add_argument("--sp-plugin", default=SP_DEFAULT)
    r.add_argument("--fd-plugin", default=FD_DEFAULT)
    r.add_argument("--real-home", default=None)
    r.add_argument("--turn-cap", type=int, default=TURN_CAP)
    r.add_argument("--wall-cap", type=float, default=WALL_CAP)
    a = p.parse_args(argv)
    return {"schedule": cmd_schedule, "run": cmd_run}[a.cmd](a)


if __name__ == "__main__":
    sys.exit(main())

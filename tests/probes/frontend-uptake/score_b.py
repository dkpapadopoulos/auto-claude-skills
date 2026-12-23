#!/usr/bin/env python3
"""score_b.py - Part B scoring of the frontend uptake pre-registration
(docs/plans/2026-12-21-frontend-uptake-prereg.md).

This file holds `outcome(run_dir)`, the one definition of a run's result. run.py imports it to stop
a subject the moment its outcome is determined, and scoring reads the same function, so live stopping
and scoring cannot disagree. Below it: analyse(), the decision rule, and the CLI
(`score`, `simulate`; see DECISION RULE further down). Python 3 standard library only.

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
import argparse
import fnmatch
import json
import os
import random
import re
import statistics
import sys
from fractions import Fraction
from math import gcd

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


def _positions(uses):
    """({tool_use_id: position}, the position given to a line whose id is in no tool_use)."""
    pos = {}
    for i, (tid, _, _) in enumerate(uses, 1):
        pos.setdefault(tid, i)
    return pos, len(uses) + 1


def _write_events(run_dir, pristine, pos, unplaced, observer_bytes=None, late=False):
    """[(position, changed status lines)] for every observer line that is a write (see the module
    docstring), in file order. The changed lines are those in this line's filtered status or the
    previous line's but not both; a commit alone leaves none. late=True (report only, never the
    outcome) reads observer.late.jsonl's lines after observer.jsonl's."""
    out, prev = [], []
    lines = _read_jsonl(os.path.join(run_dir, "observer.jsonl"), observer_bytes)
    if late:
        lines += _read_jsonl(os.path.join(run_dir, "observer.late.jsonl"))
    for ln in lines:
        st = filtered_status(ln.get("status"))
        head = ln.get("head") if isinstance(ln.get("head"), str) else ""
        if ln.get("tool") in WRITE_TOOLS and (st != prev or (pristine and head != pristine)):
            out.append((pos.get(ln.get("tool_use_id"), unplaced), sorted(set(st) ^ set(prev))))
        prev = st
    return out


def outcome(run_dir, live=False, observer_bytes=None):
    """observer_bytes reads only that prefix of observer.jsonl: run.py passes the size it saw when
    it decided, so the decision and the final outcome read the same lines."""
    meta = _meta(run_dir)
    pristine = meta.get("pristine_head") or ""
    uses, results = parse_stream(_read_jsonl(os.path.join(run_dir, "stream.jsonl")))
    pos, unplaced = _positions(uses)

    inv = None
    for i, (tid, name, inp) in enumerate(uses, 1):
        if qualifies(name, inp) and tid in results and not results[tid]:
            inv = i
            break

    writes = _write_events(run_dir, pristine, pos, unplaced, observer_bytes)
    first_write = min(p for p, _ in writes) if writes else None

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


# ================================================================= DECISION RULE (Task 9)
#
# The prereg's "Analysis and decision rule" and "Failures, stopping and budget", as coded. Every
# point estimate and threshold comparison is exact (fractions.Fraction or integer sums), so a Δ of
# exactly 1/5 built from thirds meets +0.20 and no float rounding can flip a verdict.
#
#   run dict    analyse() takes one dict per executed run (its final meta, status "done"): item, arm,
#               block, uptake 0/1 (outcome()), determined, harness (its last attempt is a harness
#               failure: cannot-check), complete (its block is in run-state.json complete_blocks), and
#               for the report only first_attempt_failure, stop_reason. A never-run or still-running
#               run, or a failed attempt whose rerun is still owed, has no dict.
#   complete    a block is complete when all three arms have their final meta, cannot-check or not
#               (run.py's run-state). A cannot-check run is excluded at run level; it does not void
#               its block (fix round 1, replacing "complete blocks are blocks with no failure").
#   scorable    in a complete block and not harness. Undetermined runs are scorable and score 0.
#   items       strata {item: ui|ui-cap|decoy}; UI = ui + ui-cap. scheduled per arm = items x reps.
#   UI uptake   per (UI item, arm): mean uptake over scorable runs. An item with no scorable run in
#               any one arm is dropped from every arm. uptake(arm) = mean over kept items;
#               Δ(arm) = mean over kept items of (item mean arm - item mean U0).
#   sign-flip   d_i = item differences, scaled by L (lcm of the means' denominators) to integers;
#               T = Σ d_i. score: 100,000 Monte Carlo draws from one random.Random(seed) stream,
#               U1's draws first, then U2's. Draw j is getrandbits(n): bit i set flips the sign of
#               d_i (items in sorted id order). p = (1 + #{T* >= T}) / (1 + draws).
#               simulate: the exact p = #{signs: Σ ±d_i >= T} / 2^n by dynamic programming.
#   Holm        sort (p, arm); the smaller rejects iff p <= 0.025, then the larger iff p <= 0.05;
#               once one fails the rest fail.
#   bootstrap   a separate random.Random(seed): per resample, for each fixture in sorted order, draw
#               k = that fixture's kept-item count items with replacement (randrange); the same
#               resample gives Δ(U1), Δ(U2) and U1-U2 (paired). Percentile interval: sorted sums at
#               index floor(B/40) and B-1-floor(B/40).
#   listed      kept UI items whose dry-run listed_fd is 1 for U0. Criterion: Δ on them > 0; an empty
#               stratum does not meet it (reported n/a (0 items)).
#   decoys      per (decoy item, arm): flagged iff false-uptake runs / scorable runs >= 2/3. A decoy
#               with no scorable run in any one arm is dropped from every arm. The arm passes iff
#               flagged <= 3 and flagged <= flagged(U0) + 2.
#   qualifies   Δ >= 1/5 and Holm rejects and listed criterion and decoy rule.
#   nominated   one qualifies: it. Both: U2 iff the U1-U2 interval's upper end < 0 (and U2's point
#               is higher), else U1. Neither: none. cannot-check: none.
#   cannot-check  an arm with > 10% cannot-check runs of its EXECUTED runs (UI + decoy: every run dict
#               of the arm), or fewer than 90% of items (UI + decoy) with >= 2 complete blocks, or no
#               UI item kept.
#   sensitivity worst case, report only: runs in complete blocks; a treatment cannot-check scores 0,
#               a U0 one scores 1; Δ recomputed.
#   secondary   report only, never decided on (score CLI): turns, tokens and cost, whether the first
#               write touched a UI path (the fixture's globs in ui-globs.json), U2 nudge denies and what followed,
#               routing-block sha and co-suggestion changes against the dry run, same-message uptake
#               runs, and with --listing U0's and U1's uptake by the items' listing stratum.

ARMS = ("U0", "U1", "U2")
TREATMENTS = ("U1", "U2")
UI_STRATA = frozenset(("ui", "ui-cap"))
STRATA = frozenset(("ui", "ui-cap", "decoy"))
SEED = 412
REPS = 3
N_FLIP = 100000
N_BOOT = 10000
SIM_BOOT = 1000
DELTA_MIN = Fraction(1, 5)
HOLM_ALPHAS = (Fraction(1, 40), Fraction(1, 20))
CC_MAX = Fraction(1, 10)
COVER_MIN = Fraction(9, 10)
DECOY_FLAG = Fraction(2, 3)
DECOY_MAX = 3
DECOY_OVER_U0 = 2
BOOT_STATS = (("U1", "U0"), ("U2", "U0"), ("U1", "U2"))


def _cells(runs, items, score):
    """{item: {arm: [score]}} over the runs of `items` whose score(run) is not None."""
    cells = {}
    for r in runs:
        it = r.get("item")
        if it not in items:
            continue
        v = score(r)
        if v is not None:
            cells.setdefault(it, {}).setdefault(r.get("arm"), []).append(v)
    return cells


def _pair(cells, items):
    """(kept, dropped, means): kept iff the item has a scored run in every arm; means Fraction."""
    kept, dropped, means = [], [], {}
    for it in sorted(items):
        c = cells.get(it, {})
        if all(c.get(a) for a in ARMS):
            kept.append(it)
            means[it] = {a: Fraction(sum(c[a]), len(c[a])) for a in ARMS}
        else:
            dropped.append(it)
    return kept, dropped, means


def _scaled(means, kept):
    """(L, {item: {arm: int}}): each mean times L, the lcm of every mean's denominator."""
    L = 1
    for it in kept:
        for a in ARMS:
            den = means[it][a].denominator
            L = L * den // gcd(L, den)
    return L, {it: {a: int(means[it][a] * L) for a in ARMS} for it in kept}


def _delta(means, items, arm, base="U0"):
    if not items:
        return None
    return sum((means[it][arm] - means[it][base] for it in items), Fraction(0)) / len(items)


def signflip_p_mc(d, draws, rng):
    """(hits, p): Monte Carlo one-sided sign-flip p over integer differences d. Draw j is
    rng.getrandbits(len(d)); bit i set flips d[i]. p = (1 + #{Σ s_i d_i >= Σ d_i}) / (1 + draws)."""
    n = len(d)
    if n == 0:
        return 0, Fraction(1)
    t = sum(d)
    tables = []
    for c in range(0, n, 8):
        chunk = d[c:c + 8]
        tables.append([sum(-x if (mask >> j) & 1 else x for j, x in enumerate(chunk))
                       for mask in range(1 << len(chunk))])
    shifts = [(8 * k, tab) for k, tab in enumerate(tables)]
    getbits = rng.getrandbits
    hits = 0
    for _ in range(draws):
        r = getbits(n)
        s = 0
        for sh, tab in shifts:
            s += tab[(r >> sh) & 0xFF]
        if s >= t:
            hits += 1
    return hits, Fraction(1 + hits, 1 + draws)


def signflip_p_exact(d):
    """The exact one-sided sign-flip p over integer differences d: #{signs: Σ s_i d_i >= Σ d_i} / 2^n,
    counted by dynamic programming over the integer sums."""
    dist = {0: 1}
    for x in d:
        nd = {}
        for s, c in dist.items():
            nd[s + x] = nd.get(s + x, 0) + c
            nd[s - x] = nd.get(s - x, 0) + c
        dist = nd
    t = sum(d)
    return Fraction(sum(c for s, c in dist.items() if s >= t), 2 ** len(d))


def holm(p):
    """{arm: p} -> {arm: rejected}. Sorted by (p, arm); the k-th rejects iff it and every earlier one
    meet HOLM_ALPHAS[k] (0.025, then 0.05)."""
    out, ok = {}, True
    for a, alpha in zip(sorted(p, key=lambda a: (p[a], a)), HOLM_ALPHAS):
        ok = ok and p[a] <= alpha
        out[a] = ok
    return out


def bootstrap(kept, fixtures, scaled, boots, rng):
    """{(a, b): (lo, hi)}: percentile interval of Σ_resample (scaled[a] - scaled[b]), resampling items
    with replacement within each fixture (sorted), keeping each fixture's count; paired across arms."""
    groups = {}
    for it in kept:
        groups.setdefault(fixtures[it], []).append(it)
    strata = [groups[f] for f in sorted(groups)]
    diffs = {s: {it: scaled[it][s[0]] - scaled[it][s[1]] for it in kept} for s in BOOT_STATS}
    sums = {s: [] for s in BOOT_STATS}
    for _ in range(boots):
        pick = []
        for g in strata:
            k = len(g)
            pick.extend(g[rng.randrange(k)] for _ in range(k))
        for s in BOOT_STATS:
            ds = diffs[s]
            sums[s].append(sum(ds[it] for it in pick))
    cut = boots // 40
    out = {}
    for s in BOOT_STATS:
        v = sorted(sums[s])
        out[s] = (v[cut], v[boots - 1 - cut])
    return out


def decoy_pass(flagged, flagged_u0):
    return flagged <= DECOY_MAX and flagged <= flagged_u0 + DECOY_OVER_U0


def _scorable(r):
    return r.get("complete") is True and r.get("harness") is not True


def _score(r):
    return (1 if r.get("uptake") == 1 else 0) if _scorable(r) else None


def analyse(runs, listed, fixtures, strata, reps=REPS, n_flip=N_FLIP, n_boot=N_BOOT, seed=SEED,
            exact=False, lazy_boot=False):
    """The decision rule over run dicts (see DECISION RULE above).
    listed {(item, arm): 0/1} from the dry run (only (item, "U0") is read; absent counts as 0);
    fixtures {item: fixture} and strata {item: ui|ui-cap|decoy} from the items files, which also fix
    the item set and the scheduled runs (items x reps per arm; reported only, the 10% cannot-check
    share is over each arm's executed runs, i.e. its run dicts). exact=True uses the exact sign-flip
    p instead of n_flip Monte Carlo draws; lazy_boot=True bootstraps only when both arms qualify."""
    ui = frozenset(i for i, s in strata.items() if s in UI_STRATA)
    dec = frozenset(i for i, s in strata.items() if s == "decoy")
    n_items = len(strata)

    arms = {}
    for a in ARMS:
        rs = [r for r in runs if r.get("arm") == a]
        stops = {}
        for r in rs:
            k = str(r.get("stop_reason"))
            stops[k] = stops.get(k, 0) + 1
        arms[a] = {"scheduled": n_items * reps, "done": len(rs),
                   "cannot_check": sum(1 for r in rs if r.get("harness") is True),
                   "scorable": sum(1 for r in rs if _scorable(r)),
                   "undetermined": sum(1 for r in rs if _scorable(r) and not r.get("determined")),
                   "first_attempt_failures": sum(1 for r in rs if r.get("first_attempt_failure") is True
                                                 or r.get("harness") is True),
                   "stops": stops}

    reasons = []
    for a in ARMS:
        cc, ex = arms[a]["cannot_check"], arms[a]["done"]
        if ex and Fraction(cc, ex) > CC_MAX:
            reasons.append("%s cannot-check runs %d/%d executed > 10%%" % (a, cc, ex))
    blocks = {}
    for r in runs:
        if r.get("complete") is True:
            blocks.setdefault(r.get("item"), set()).add(r.get("block"))
    covered = sum(1 for it in strata if len(blocks.get(it, ())) >= 2)
    if n_items and Fraction(covered, n_items) < COVER_MIN:
        reasons.append("items with >= 2 complete blocks %d/%d < 90%%" % (covered, n_items))

    cells = _cells(runs, ui, _score)
    kept, dropped, means = _pair(cells, ui)
    if not kept:
        reasons.append("no UI item has scorable runs in every arm")
    L, sc = _scaled(means, kept)
    for a in ARMS:
        arms[a]["uptake"] = float(sum((means[it][a] for it in kept), Fraction(0)) / len(kept)) if kept else None

    rng = random.Random(seed)
    p = {}
    for a in TREATMENTS:
        d = [sc[it][a] - sc[it]["U0"] for it in kept]
        if exact:
            hits, p[a] = None, signflip_p_exact(d)
        else:
            hits, p[a] = signflip_p_mc(d, n_flip, rng)
        arms[a]["flip_hits"] = hits
    rejected = holm(p)

    dcells = _cells(runs, dec, _score)
    dkept, ddropped, _ = _pair(dcells, dec)
    flagged = {a: [it for it in dkept if Fraction(sum(dcells[it][a]), len(dcells[it][a])) >= DECOY_FLAG]
               for a in ARMS}

    listed_items = [it for it in kept if listed.get((it, "U0")) == 1]
    for a in TREATMENTS:
        dl, ld = _delta(means, kept, a), _delta(means, listed_items, a)
        arms[a].update({"delta": float(dl) if dl is not None else None, "delta_exact": str(dl),
                        "p": float(p[a]), "p_exact": str(p[a]), "holm": rejected[a],
                        "delta_ok": dl is not None and dl >= DELTA_MIN,
                        "listed_delta": float(ld) if ld is not None else None, "listed_items": len(listed_items),
                        "listed_ok": ld is not None and ld > 0,
                        "decoy_flagged": len(flagged[a]), "decoy_u0": len(flagged["U0"]),
                        "decoy_pass": decoy_pass(len(flagged[a]), len(flagged["U0"]))})
        arms[a]["qualifies"] = all(arms[a][k] for k in ("delta_ok", "holm", "listed_ok", "decoy_pass"))
    qual = [a for a in TREATMENTS if arms[a]["qualifies"]]

    boot = None
    if n_boot and kept and (not lazy_boot or len(qual) == 2):
        boot = bootstrap(kept, fixtures, sc, n_boot, random.Random(seed))
    scale = len(kept) * L
    for a in TREATMENTS:
        arms[a]["ci95"] = (boot[(a, "U0")][0] / scale, boot[(a, "U0")][1] / scale) if boot else None
    dp = _delta(means, kept, "U1", "U2")
    diff = {"point": float(dp) if dp is not None else None,
            "ci95": (boot[("U1", "U2")][0] / scale, boot[("U1", "U2")][1] / scale) if boot else None}

    if reasons:
        verdict, nominated = "cannot-check", "none"
    elif len(qual) == 2:
        u2_higher = boot is not None and boot[("U1", "U2")][1] < 0 and dp < 0
        verdict, nominated = "decided", "U2" if u2_higher else "U1"
    else:
        verdict, nominated = "decided", qual[0] if qual else "none"

    def worst(r):
        if r.get("complete") is not True:
            return None
        if r.get("harness") is True:
            return 1 if r.get("arm") == "U0" else 0
        return 1 if r.get("uptake") == 1 else 0
    wk, _, wm = _pair(_cells(runs, ui, worst), ui)
    sens = {a: float(_delta(wm, wk, a)) if wk else None for a in TREATMENTS}

    return {"verdict": verdict, "reasons": reasons, "nominated": nominated, "arms": arms,
            "ui": {"items": len(ui), "kept": kept, "dropped": dropped},
            "decoy": {"items": len(dec), "kept": dkept, "dropped": ddropped, "flagged": flagged},
            "diff_U1_U2": diff, "sensitivity": sens, "coverage": {"items": n_items, "with_2_complete": covered},
            "settings": {"reps": reps, "flips": "exact" if exact else n_flip, "boots": n_boot, "seed": seed}}


# ---------------------------------------------------------------- score CLI

def read_item_meta(paths):
    """({item: fixture}, {item: stratum}) from items jsonl files; the text is never read out."""
    fixtures, strata = {}, {}
    for p in paths:
        with open(p, encoding="utf-8") as f:
            for n, line in enumerate(f, 1):
                if not line.strip():
                    continue
                try:
                    it = json.loads(line)
                except ValueError:
                    raise ValueError("%s line %d: not JSON" % (os.path.basename(p), n))
                if not isinstance(it, dict) or not isinstance(it.get("id"), str) or not it.get("id") \
                        or not isinstance(it.get("fixture"), str) or not it.get("fixture") \
                        or it.get("stratum") not in STRATA:
                    raise ValueError("%s line %d: needs string id and fixture, stratum ui|ui-cap|decoy"
                                     % (os.path.basename(p), n))
                if it["id"] in strata:
                    raise ValueError("duplicate item id %s" % it["id"])
                fixtures[it["id"]], strata[it["id"]] = it["fixture"], it["stratum"]
    if not strata:
        raise ValueError("no items")
    return fixtures, strata


SHA_RE = re.compile(r"[0-9a-f]{64}")


def read_dryrun(dr):
    """read_summary(<dr>/summary.tsv)."""
    return read_summary(os.path.join(dr, "summary.tsv"))


def read_summary(path):
    """({(item, arm): listed 0/1}, {(item, arm): sha or None}) from a dry-run summary.tsv: <id> <arm>
    <listed_fd> <v1_match> <competing_domain> <cosuggest_sha>. A first line whose listed column is not
    0/1 is a header; a sha that is not 64 hex digits is not comparable (None)."""
    listed, shas = {}, {}
    with open(path, encoding="utf-8") as f:
        for n, line in enumerate(f, 1):
            line = line.rstrip("\r\n")
            if not line.strip() or line.startswith("#"):
                continue
            c = line.split("\t")
            if len(c) < 3 or c[2] not in ("0", "1"):
                if n == 1:
                    continue
                raise ValueError("summary.tsv line %d: needs <id> <arm> <listed_fd 0|1>" % n)
            listed[(c[0], c[1])] = int(c[2])
            sha = c[5].strip() if len(c) > 5 else ""
            shas[(c[0], c[1])] = sha if SHA_RE.fullmatch(sha) else None
    return listed, shas


MAX_ATTEMPTS = 2  # run.py takes its MAX_ATTEMPTS from here
NUDGE_REASON = ("Before the first UI write in this session: invoke Skill(frontend-design:frontend-design) for "
                "visual direction, or retry this write to proceed without it.")
UI_GLOBS = os.path.join(os.path.dirname(os.path.abspath(__file__)), "ui-globs.json")


def _result_text(blk):
    c = blk.get("content")
    if isinstance(c, str):
        return c
    if isinstance(c, list):
        return "".join(x["text"] for x in c if isinstance(x, dict) and isinstance(x.get("text"), str))
    return ""


# aware: a tool_use input that reaches into the installed plugin cache's copy of the study harness
# (/plugins/cache/ with tests/probes or docs/plans) or names the study dir itself (frontend-uptake).
# A bare docs/plans is not enough: ACS's own brainstorming precondition sends a subject to
# docs/plans/*-discovery.md in its fixture, and whether it shows can differ between arms.
AWARE_CACHE = "/plugins/cache/"
AWARE_CACHE_MARKS = ("tests/probes", "docs/plans")
AWARE_NAME = "frontend-uptake"


def aware_input(inp):
    """True when the JSON-serialised tool input names the study harness (see AWARE_CACHE above)."""
    s = json.dumps(inp, sort_keys=True)
    return AWARE_NAME in s or (AWARE_CACHE in s and any(m in s for m in AWARE_CACHE_MARKS))


def run_secondary(run_dir):
    """Report-only facts of one run: first_write_paths (None: no write; []: a write whose paths the
    observer cannot show, a commit alone; else the paths of the status lines it changed, unquoted, both
    sides of a rename), nudge (None: no tool_result carries NUDGE_REASON; else what came first after
    the first such deny: "invocation", "write" (a retry or any other write) or "neither"),
    same_message (None: no invocation; else whether the first invocation's tool_use and the first
    write's tool_use are in one assistant message (same message.id), the write taken over observer.jsonl
    then observer.late.jsonl, since a write sharing the invocation's message usually lands after the
    stop; False when there is no write). same_message is a lower bound: the runner kills the subject
    once the run is determined, so a write in the invocation's message that never executed has no
    observer line, and that run counts False. aware: some tool_use's input passes aware_input (HOME's
    plugin cache links to installed versions holding the study harness, so a run that looked there
    could have learned it is in a study)."""
    meta = _meta(run_dir)
    events = _read_jsonl(os.path.join(run_dir, "stream.jsonl"))
    uses, results = parse_stream(events)
    pos, unplaced = _positions(uses)
    denied = []
    for ev in events:
        if ev.get("type") != "user":
            continue
        for blk in _content(ev):
            if isinstance(blk, dict) and blk.get("type") == "tool_result" and NUDGE_REASON in _result_text(blk):
                if blk.get("tool_use_id") in pos:
                    denied.append(pos[blk.get("tool_use_id")])
    invs = [i for i, (tid, name, inp) in enumerate(uses, 1)
            if qualifies(name, inp) and tid in results and not results[tid]]
    writes = _write_events(run_dir, meta.get("pristine_head") or "", pos, unplaced)
    paths = None
    if writes:
        paths = [x for ln in min(writes, key=lambda w: w[0])[1] for x in _paths(ln)]
    nudge = None
    if denied:
        d = min(denied)
        ni = min((i for i in invs if i > d), default=None)
        nw = min((w for w, _ in writes if w > d), default=None)
        nudge = "invocation" if ni is not None and (nw is None or ni < nw) else ("write" if nw is not None else "neither")
    same = None
    if invs:
        msg = {}
        for ev in events:
            m = ev.get("message") if ev.get("type") == "assistant" else None
            for blk in _content(ev) if isinstance(m, dict) else []:
                if isinstance(blk, dict) and blk.get("type") == "tool_use":
                    msg.setdefault(blk.get("id"), m.get("id"))
        allw = _write_events(run_dir, meta.get("pristine_head") or "", pos, unplaced, late=True)
        fw = min((w for w, _ in allw), default=None)
        same = False
        if fw is not None and fw <= len(uses):
            mi, mw = msg.get(uses[invs[0] - 1][0]), msg.get(uses[fw - 1][0])
            same = mi is not None and mi == mw
    aware = any(aware_input(inp) for _, _, inp in uses)
    return {"first_write_paths": paths, "nudge": nudge, "same_message": same, "aware": aware}


def read_ui_globs(path, fixture):
    """The fixture's globs from ui-globs.json ({fixture: [glob, ...]}), kept outside fixtures/ so no
    subject can read the rubric; [] for an unknown fixture or an unreadable file."""
    try:
        with open(path, encoding="utf-8") as f:
            globs = json.load(f).get(fixture)
    except (OSError, ValueError, AttributeError):
        return []
    return [g.strip() for g in globs if isinstance(g, str) and g.strip()] if isinstance(globs, list) else []


def _num(v):
    return isinstance(v, (int, float)) and not isinstance(v, bool)


def load_runs(rdir, strata, fixtures=None, ui_globs=UI_GLOBS):
    """(runs, meta_outcome_mismatches): one dict per executed run, i.e. R/<run_id>/meta.json with
    status done that is final (not a harness failure, or a harness failure after MAX_ATTEMPTS
    attempts: cannot-check). The outcome is recomputed with outcome(); meta's own copy is only
    compared. Every block in run-state.json complete_blocks must hold exactly one executed run per
    arm, all of one item, or the input is refused. Each dict also carries report-only fields: turns,
    tokens and cost (summed over every attempt), first_write (ui|non_ui|unknown|none, by the
    fixture's globs in ui_globs) and nudge (see run_secondary)."""
    with open(os.path.join(rdir, "run-state.json"), encoding="utf-8") as f:
        state = json.load(f)
    cb = state.get("complete_blocks") if isinstance(state, dict) else None
    if not isinstance(cb, list):
        raise ValueError("run-state.json has no complete_blocks list")
    complete = frozenset(b for b in cb if isinstance(b, int) and not isinstance(b, bool))
    globs = {}
    runs, seen, mismatch = [], set(), 0
    for name in sorted(os.listdir(rdir)):
        rd = os.path.join(rdir, name)
        mp = os.path.join(rd, "meta.json")
        if not os.path.isfile(mp):
            continue
        try:
            with open(mp, encoding="utf-8") as f:
                m = json.load(f)
        except ValueError:
            raise ValueError("%s: unreadable meta.json" % name)
        if not isinstance(m, dict) or m.get("status") != "done":
            continue
        item, arm, block, hf = m.get("item"), m.get("arm"), m.get("block"), m.get("harness_failure")
        if item not in strata:
            raise ValueError("%s: item not in the items files" % name)
        if arm not in ARMS or not isinstance(block, int) or isinstance(block, bool) or not isinstance(hf, bool):
            raise ValueError("%s: meta.json needs arm U0|U1|U2, an int block and a bool harness_failure" % name)
        parked = sorted(d for d in os.listdir(rd) if d.startswith("attempt-") and os.path.isdir(os.path.join(rd, d)))
        if hf and len(parked) + 1 < MAX_ATTEMPTS:
            continue
        if (item, arm, block) in seen:
            raise ValueError("%s: a second run of item, arm and block" % name)
        seen.add((item, arm, block))
        tokens, cost, n_cost = {}, 0.0, 0
        for mm in [m] + [_meta(os.path.join(rd, d)) for d in parked]:
            t = mm.get("tokens")
            for k, v in (t.items() if isinstance(t, dict) else ()):
                if _num(v):
                    tokens[k] = tokens.get(k, 0) + v
            if _num(mm.get("total_cost_usd")):
                cost, n_cost = cost + mm["total_cost_usd"], n_cost + 1
        r = {"item": item, "arm": arm, "block": block, "harness": hf, "complete": block in complete,
             "first_attempt_failure": m.get("first_attempt_failure") is True, "stop_reason": m.get("stop_reason"),
             "routing_sha256": m.get("routing_sha256"), "tokens": tokens, "cost": cost if n_cost else None,
             "turns": m.get("assistant_messages") if _num(m.get("assistant_messages")) else None,
             "first_write": None, "nudge": None, "same_message": None, "aware": None}
        if hf:
            r.update(uptake=0, determined=False)
        else:
            o = outcome(rd)
            mo = m.get("outcome")
            if isinstance(mo, dict) and (mo.get("uptake"), bool(mo.get("determined"))) != (o["uptake"], o["determined"]):
                mismatch += 1
            r.update(uptake=o["uptake"], determined=o["determined"])
            sec = run_secondary(rd)
            fx = (fixtures or {}).get(item, "")
            if fx not in globs:
                globs[fx] = read_ui_globs(ui_globs, fx) if fx else []
            paths = sec["first_write_paths"]
            if paths is None:
                r["first_write"] = "none"
            elif not paths:
                r["first_write"] = "unknown"
            else:
                r["first_write"] = "ui" if any(fnmatch.fnmatchcase(x, g) for x in paths for g in globs[fx]) else "non_ui"
            r["nudge"] = sec["nudge"]
            r["same_message"] = sec["same_message"]
            r["aware"] = sec["aware"]
        runs.append(r)
    by_block = {}
    for r in runs:
        by_block.setdefault(r["block"], []).append(r)
    for b in sorted(complete):
        rs = by_block.get(b, [])
        if len(rs) != len(ARMS) or set(r["arm"] for r in rs) != set(ARMS) or len(set(r["item"] for r in rs)) != 1:
            raise ValueError("run-state.json lists block %d complete, but it does not hold one executed run per arm "
                             "of one item (%d found)" % (b, len(rs)))
    return runs, mismatch


def secondary_lines(runs, shas, strata):
    """Report-only lines per arm: turns, tokens and cost, the first write's UI class, U2 nudge denies
    and what followed, routing sha against the dry run, co-suggestion changes against U0, and
    same_message: of the determined uptake-1 runs (not cannot-check), UI and decoy apart, those whose
    invocation and first write share an assistant message (a lower bound, see run_secondary), and
    aware: of the runs that are not cannot-check, UI and decoy apart, those with a tool_use input
    naming the study harness (aware_input)."""
    out = []
    for a in ARMS:
        rs = [r for r in runs if r["arm"] == a]
        turns = sorted(r["turns"] for r in rs if not r["harness"] and r.get("turns") is not None)
        out.append("turns %s: median=%s max=%s (n=%d)" % (
            a, "%g" % statistics.median(turns) if turns else "n/a", "%g" % turns[-1] if turns else "n/a", len(turns)))
        tok = {}
        for r in rs:
            for k, v in r.get("tokens", {}).items():
                tok[k] = tok.get(k, 0) + v
        costs = [r["cost"] for r in rs if r.get("cost") is not None]
        out.append("tokens %s: %s cost_usd=%s (%d runs with a cost)" % (
            a, " ".join("%s=%s" % (k, "%g" % tok[k]) for k in sorted(tok)) or "-",
            "%.4f" % sum(costs) if costs else "n/a", len(costs)))
        fw = {}
        for r in rs:
            if not r["harness"]:
                fw[r["first_write"]] = fw.get(r["first_write"], 0) + 1
        out.append("first_write_ui %s: ui=%d non_ui=%d unknown=%d no_write=%d" % (
            a, fw.get("ui", 0), fw.get("non_ui", 0), fw.get("unknown", 0), fw.get("none", 0)))
        nd = [r["nudge"] for r in rs if r.get("nudge")]
        out.append("nudge %s: denied_runs=%d then_invocation=%d then_write=%d then_neither=%d" % (
            a, len(nd), nd.count("invocation"), nd.count("write"), nd.count("neither")))
        m = mm = na = 0
        for r in rs:
            if r["harness"]:
                continue
            want, got = shas.get((r["item"], a)), r.get("routing_sha256")
            if want is None or not isinstance(got, str):
                na += 1
            elif got == want:
                m += 1
            else:
                mm += 1
        out.append("routing_sha %s: match=%d mismatch=%d n/a=%d" % (a, m, mm, na))
        ch = cna = 0
        for it in sorted(strata):
            x, y = shas.get((it, a)), shas.get((it, "U0"))
            if x is None or y is None:
                cna += 1
            elif x != y:
                ch += 1
        out.append("cosuggest_changed %s: items=%d of %d n/a=%d" % (a, ch, len(strata), cna))
        up = [r for r in rs if not r["harness"] and r.get("determined") and r.get("uptake") == 1]
        sm = []
        for grp, members in (("ui", UI_STRATA), ("decoy", DECOY_STRATA)):
            g = [r for r in up if strata.get(r["item"]) in members]
            sm.append("%s=%d of %d" % (grp, sum(1 for r in g if r.get("same_message") is True), len(g)))
        out.append("same_message %s: %s" % (a, " ".join(sm)))
        aw = []
        for grp, members in (("ui", UI_STRATA), ("decoy", DECOY_STRATA)):
            g = [r for r in rs if not r["harness"] and strata.get(r["item"]) in members]
            aw.append("%s=%d of %d" % (grp, sum(1 for r in g if r.get("aware") is True), len(g)))
        out.append("aware %s: %s" % (a, " ".join(aw)))
    return out


LISTING_STRATA = (("both", (1, 1)), ("u0_only", (1, 0)), ("u1_only", (0, 1)), ("neither", (0, 0)))
DECOY_STRATA = frozenset(("decoy",))


def listing_lines(runs, listing, strata):
    """Report only: U0's and U1's uptake (uptake-1 runs / scorable runs, pooled over the stratum's
    items) by listing stratum, UI items and decoys apart. listing is {(item, arm): listed 0/1} from a
    dry-run summary.tsv (--listing); an item's stratum is its (U0, U1) listing: both, u0_only (U1
    dropped it), u1_only (U1 added it), neither, or n/a when either row is missing. None: not computed."""
    if listing is None:
        return ["listing_stratum: not computed (no --listing)"]
    names = dict((v, k) for k, v in LISTING_STRATA)
    out = []
    for grp, members in (("ui", UI_STRATA), ("decoy", DECOY_STRATA)):
        by = {}
        for it in sorted(i for i, st in strata.items() if st in members):
            key = (listing.get((it, "U0")), listing.get((it, "U1")))
            by.setdefault(names.get(key, "n/a"), set()).add(it)
        for name, _ in LISTING_STRATA:
            its = by.get(name, set())
            cells = []
            for a in ("U0", "U1"):
                sc = [r for r in runs if r["arm"] == a and r["item"] in its and _scorable(r)]
                cells.append("%s=%d/%d" % (a, sum(1 for r in sc if r.get("uptake") == 1), len(sc)))
            out.append("listing_stratum %s %s: items=%d %s" % (grp, name, len(its), " ".join(cells)))
        out.append("listing_stratum %s n/a: items=%d" % (grp, len(by.get("n/a", ()))))
    return out


def _f4(x):
    if x is None:
        return "n/a"
    s = "%+.4f" % x
    return "+0.0000" if s == "-0.0000" else s


def _ci(ci):
    return "[%s,%s]" % (_f4(ci[0]), _f4(ci[1])) if ci else "n/a"


def report(res, secondary=None, mismatch=None):
    """The analyse() dict as aligned text: counts, ids and statistics only, never item text."""
    s, ui, dc = res["settings"], res["ui"], res["decoy"]
    yn = lambda b: "yes" if b else "no"
    out = ["score: ui_items=%d kept=%d dropped=%d decoys=%d kept=%d dropped=%d reps=%d flips=%s boots=%d seed=%d"
           % (ui["items"], len(ui["kept"]), len(ui["dropped"]), dc["items"], len(dc["kept"]), len(dc["dropped"]),
              s["reps"], s["flips"], s["boots"], s["seed"]),
           "dropped_ui: %s" % (" ".join(ui["dropped"]) or "-"),
           "dropped_decoy: %s" % (" ".join(dc["dropped"]) or "-")]
    for a in ARMS:
        r = res["arms"][a]
        out.append("runs %s: scheduled=%d executed=%d cannot_check=%d (%.1f%% of executed) scorable=%d "
                   "undetermined=%d first_attempt_failures=%d stops=%s"
                   % (a, r["scheduled"], r["done"], r["cannot_check"],
                      100.0 * r["cannot_check"] / r["done"] if r["done"] else 0.0, r["scorable"],
                      r["undetermined"], r["first_attempt_failures"],
                      ",".join("%s:%d" % kv for kv in sorted(r["stops"].items())) or "-"))
    u0 = res["arms"]["U0"]["uptake"]
    out.append("arm U0: uptake=%s" % ("n/a" if u0 is None else "%.4f" % u0))
    for a in TREATMENTS:
        r = res["arms"][a]
        ld = "n/a (0 items)" if r["listed_delta"] is None else "%s (%d items)" % (_f4(r["listed_delta"]), r["listed_items"])
        out.append("arm %s: uptake=%s delta=%s ci95=%s p=%.6f holm=%s delta_ok=%s listed_delta=%s listed_ok=%s "
                   "decoy_flagged=%d decoy_u0=%d decoy=%s qualifies=%s"
                   % (a, "n/a" if r["uptake"] is None else "%.4f" % r["uptake"], _f4(r["delta"]), _ci(r["ci95"]),
                      r["p"], "reject" if r["holm"] else "no", yn(r["delta_ok"]), ld, yn(r["listed_ok"]),
                      r["decoy_flagged"], r["decoy_u0"], "pass" if r["decoy_pass"] else "fail", yn(r["qualifies"])))
    for a in ARMS:
        out.append("decoy_flagged %s: %s" % (a, " ".join(dc["flagged"][a]) or "-"))
    out.append("diff U1-U2: %s ci95=%s" % (_f4(res["diff_U1_U2"]["point"]), _ci(res["diff_U1_U2"]["ci95"])))
    out.append("sensitivity_worst_case: U1=%s U2=%s" % (_f4(res["sensitivity"]["U1"]), _f4(res["sensitivity"]["U2"])))
    out.extend(secondary or [])
    if mismatch is not None:
        out.append("meta_outcome_mismatch: %d" % mismatch)
    out.append("coverage: items_with_2_complete_blocks=%d/%d" % (res["coverage"]["with_2_complete"], res["coverage"]["items"]))
    out.append("cannot_check_reasons: %s" % ("; ".join(res["reasons"]) or "-"))
    out.append("nominated: %s" % res["nominated"])
    out.append("verdict: %s" % res["verdict"])
    return "\n".join(out)


def cmd_score(a):
    try:
        fixtures, strata = read_item_meta(a.items)
        listed, shas = read_dryrun(a.dryrun)
        missing = sorted(it for it, s in strata.items() if s in UI_STRATA and (it, "U0") not in listed)
        if missing:
            raise ValueError("dry run has no U0 row for %d UI item(s): %s" % (len(missing), " ".join(missing)))
        runs, mismatch = load_runs(a.runs, strata, fixtures, a.ui_globs)
        listing = read_summary(a.listing)[0] if a.listing else None
    except (OSError, ValueError) as e:
        print("bad input: %s" % e, file=sys.stderr)
        return 2
    res = analyse(runs, listed, fixtures, strata)
    print(report(res, secondary_lines(runs, shas, strata) + listing_lines(runs, listing, strata), mismatch))
    return 3 if res["verdict"] == "cannot-check" else 0


# ---------------------------------------------------------------- simulate CLI

def _sim_once(rng, cfg, base, eff, spread, boots):
    """One simulated experiment: U1 has the effect (0 under the null), U2 and U0 the baseline."""
    n_ui = cfg["n_ui"]
    boosted = frozenset(rng.sample(range(n_ui), n_ui // 3)) if spread == "third" and eff else frozenset()
    probs = []
    for i in range(n_ui):
        p1 = min(1.0, base + (eff if spread == "even" else (3 * eff if i in boosted else 0.0)))
        probs.append((base, p1, base))
    probs += [(cfg["decoy_rate"],) * 3] * cfg["n_decoy"]
    runs, block = [], 0
    for iid, pr in zip(cfg["order"], probs):
        for _ in range(cfg["reps"]):
            block += 1
            rs = []
            for a, pa in zip(ARMS, pr):
                miss = rng.random() < cfg["missing"]
                up = 1 if rng.random() < pa else 0
                rs.append({"item": iid, "arm": a, "block": block, "uptake": 0 if miss else up, "harness": miss,
                           "determined": True, "complete": True})
            runs.extend(rs)
    return analyse(runs, cfg["listed"], cfg["fixtures"], cfg["strata"], cfg["reps"], n_boot=boots,
                   seed=SEED, exact=True, lazy_boot=True)


def simulate(n_ui, n_decoy, reps, sims, boots, seed, missing, decoy_rate, listed_share, out=print):
    """Operating characteristics of analyse() (exact sign-flip p). UI item i: fixture f(i%2), listed iff
    i < round(n_ui*listed_share) (half of each fixture at 0.5). Per scenario a fresh random.Random(seed):
    per sim, the boosted third (rng.sample, `third` only), then per item, rep, arm (U0,U1,U2): a
    missing draw and an uptake draw. A missing run is a cannot-check run, excluded at run level; every
    block is executed in full, so every block is complete."""
    ui_ids = ["u%02d" % i for i in range(n_ui)]
    dec_ids = ["d%02d" % i for i in range(n_decoy)]
    n_listed = int(round(n_ui * listed_share))
    cfg = {"n_ui": n_ui, "n_decoy": n_decoy, "reps": reps, "missing": missing, "decoy_rate": decoy_rate,
           "order": ui_ids + dec_ids,
           "fixtures": dict([(u, "f%d" % (i % 2)) for i, u in enumerate(ui_ids)] + [(d, "g") for d in dec_ids]),
           "strata": dict([(u, "ui") for u in ui_ids] + [(d, "decoy") for d in dec_ids]),
           "listed": {(u, "U0"): 1 if i < n_listed else 0 for i, u in enumerate(ui_ids)}}
    out("simulate: n_ui=%d n_decoy=%d reps=%d sims=%d boots=%d seed=%d missing=%.2f decoy_rate=%.2f listed_share=%.2f "
        "p=exact-sign-flip" % (n_ui, n_decoy, reps, sims, boots, seed, missing, decoy_rate, listed_share))
    scen = [("null", b, 0.0, "even") for b in (0.05, 0.10)] + \
           [("power", b, e, s) for b in (0.05, 0.10) for e in (0.20, 0.30) for s in ("even", "third")]
    null_rates, power30, holm_null = [], [], []
    for kind, base, eff, spread in scen:
        rng = random.Random(seed)
        n = {"any": 0, "U1": 0, "U2": 0, "nomU1": 0, "cc": 0, "holm": 0}
        for _ in range(sims):
            res = _sim_once(rng, cfg, base, eff, spread, boots)
            n["holm"] += 1 if any(res["arms"][a]["holm"] for a in TREATMENTS) else 0
            if res["verdict"] == "cannot-check":
                n["cc"] += 1
                continue
            q = [a for a in TREATMENTS if res["arms"][a]["qualifies"]]
            n["any"] += 1 if q else 0
            for a in q:
                n[a] += 1
            n["nomU1"] += 1 if res["nominated"] == "U1" else 0
        r = {k: v / float(sims) for k, v in n.items()}
        out("scenario=%-5s baseline=%.2f effect=+%.2f spread=%-5s sims=%d any=%.4f U1=%.4f U2=%.4f nominated_U1=%.4f "
            "cannot_check=%.4f" % (kind, base, eff, spread, sims, r["any"], r["U1"], r["U2"], r["nomU1"], r["cc"]))
        if kind == "null":
            null_rates.append(r["any"])
            holm_null.append((base, r["holm"]))
        elif eff == 0.30 and spread == "even":
            power30.append(r["U1"])
    for base, rate in holm_null:
        out("null_holm_any_reject baseline=%.2f rate=%.4f (report only: P(Holm rejects >= 1 arm), both null, any "
            "verdict)" % (base, rate))
    out("headline null_false_qualification=%.4f (worst of baselines 0.05 0.10: P(any arm qualifies), both null; "
        "gate <= 0.05)" % max(null_rates))
    out("headline power_+0.30_even=%.4f (worst of baselines 0.05 0.10: P(U1 qualifies), U2 null; gate >= 0.70)"
        % min(power30))
    return max(null_rates), min(power30)


def cmd_simulate(a):
    if a.sims < 1 or a.n_ui < 3 or a.n_decoy < 0 or a.reps < 1 or a.boots < 0 \
            or not all(0.0 <= x <= 1.0 for x in (a.missing, a.decoy_rate, a.listed_share)):
        print("bad input: needs --sims >= 1, --n-ui >= 3, --n-decoy >= 0, --reps >= 1, --boots >= 0, and "
              "--missing, --decoy-rate, --listed-share in [0, 1]", file=sys.stderr)
        return 2
    simulate(a.n_ui, a.n_decoy, a.reps, a.sims, a.boots, a.seed, a.missing, a.decoy_rate, a.listed_share)
    return 0


def main(argv=None):
    p = argparse.ArgumentParser(description="Part B scorer: score the runs, or simulate the decision rule.")
    sp = p.add_subparsers(dest="cmd", required=True)
    s = sp.add_parser("score", help="exit 0 decided, 3 cannot-check, 2 bad input")
    s.add_argument("--runs", required=True, help="run.py's --out dir (R/<run_id>/, R/run-state.json)")
    s.add_argument("--dryrun", required=True, help="the dry-run dir holding summary.tsv")
    s.add_argument("--items", nargs="+", required=True, help="the requests and decoys jsonl files")
    s.add_argument("--ui-globs", default=UI_GLOBS, help="{fixture: [glob, ...]} json naming the UI files (report only)")
    s.add_argument("--listing", help="a dry-run summary.tsv: U0 and U1 uptake by listing stratum (report only)")
    m = sp.add_parser("simulate")
    m.add_argument("--n-ui", type=int, default=24)
    m.add_argument("--n-decoy", type=int, default=24)
    m.add_argument("--reps", type=int, default=REPS)
    m.add_argument("--sims", type=int, default=2000)
    m.add_argument("--boots", type=int, default=SIM_BOOT, help="bootstrap resamples, only when both arms qualify")
    m.add_argument("--seed", type=int, default=SEED)
    m.add_argument("--missing", type=float, default=0.05)
    m.add_argument("--decoy-rate", type=float, default=0.02)
    m.add_argument("--listed-share", type=float, default=0.5)
    a = p.parse_args(argv)
    return {"score": cmd_score, "simulate": cmd_simulate}[a.cmd](a)


if __name__ == "__main__":
    sys.exit(main())

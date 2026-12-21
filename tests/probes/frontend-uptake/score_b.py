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
import json
import os
import random
import re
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


# ================================================================= DECISION RULE (Task 9)
#
# The prereg's "Analysis and decision rule" and "Failures, stopping and budget", as coded. Every
# point estimate and threshold comparison is exact (fractions.Fraction or integer sums), so a Δ of
# exactly 1/5 built from thirds meets +0.20 and no float rounding can flip a verdict.
#
#   run dict    analyse() takes one dict per finished run (meta status "done"): item, arm, block,
#               uptake 0/1 (outcome()), determined, harness (its final attempt is a harness failure:
#               cannot-check), complete (its block is in run-state.json complete_blocks), and for the
#               report only first_attempt_failure, stop_reason. A never-run or still-running run has
#               no dict.
#   scorable    complete and not harness. Undetermined runs are scorable and score 0.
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
#   cannot-check  an arm with > 10% cannot-check runs (of its scheduled runs, UI + decoy), or fewer
#               than 90% of items (UI + decoy) with >= 2 complete blocks, or no UI item kept.
#   sensitivity worst case, report only: runs in blocks where every arm finished (done or
#               cannot-check); a treatment cannot-check scores 0, a U0 one scores 1; Δ recomputed.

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
    the item set and the scheduled runs (items x reps per arm). exact=True uses the exact sign-flip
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
        cc, sch = arms[a]["cannot_check"], arms[a]["scheduled"]
        if sch and Fraction(cc, sch) > CC_MAX:
            reasons.append("%s cannot-check runs %d/%d > 10%%" % (a, cc, sch))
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

    present = {}
    for r in runs:
        present.setdefault((r.get("item"), r.get("block")), set()).add(r.get("arm"))
    settled = frozenset(k for k, v in present.items() if v >= set(ARMS))

    def worst(r):
        if (r.get("item"), r.get("block")) not in settled:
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
    """({(item, arm): listed 0/1}, {(item, arm): sha or None}) from <dr>/summary.tsv: <id> <arm>
    <listed_fd> <v1_match> <competing_domain> <cosuggest_sha>. A first line whose listed column is not
    0/1 is a header; a sha that is not 64 hex digits is not comparable (None)."""
    listed, shas = {}, {}
    with open(os.path.join(dr, "summary.tsv"), encoding="utf-8") as f:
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


def load_runs(rdir, strata):
    """(runs, meta_outcome_mismatches): one dict per R/<run_id>/meta.json with status done. The
    outcome is recomputed with outcome(); meta's own copy is only compared."""
    with open(os.path.join(rdir, "run-state.json"), encoding="utf-8") as f:
        state = json.load(f)
    cb = state.get("complete_blocks") if isinstance(state, dict) else None
    if not isinstance(cb, list):
        raise ValueError("run-state.json has no complete_blocks list")
    complete = frozenset(b for b in cb if isinstance(b, int) and not isinstance(b, bool))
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
        if (item, arm, block) in seen:
            raise ValueError("%s: a second run of item, arm and block" % name)
        seen.add((item, arm, block))
        if hf:
            o = {"uptake": 0, "determined": False}
        else:
            o = outcome(rd)
            mo = m.get("outcome")
            if isinstance(mo, dict) and (mo.get("uptake"), bool(mo.get("determined"))) != (o["uptake"], o["determined"]):
                mismatch += 1
        runs.append({"item": item, "arm": arm, "block": block, "uptake": o["uptake"], "determined": o["determined"],
                     "harness": hf, "complete": block in complete and not hf,
                     "first_attempt_failure": m.get("first_attempt_failure") is True,
                     "stop_reason": m.get("stop_reason"), "routing_sha256": m.get("routing_sha256")})
    return runs, mismatch


def _f4(x):
    if x is None:
        return "n/a"
    s = "%+.4f" % x
    return "+0.0000" if s == "-0.0000" else s


def _ci(ci):
    return "[%s,%s]" % (_f4(ci[0]), _f4(ci[1])) if ci else "n/a"


def report(res, routing=None, mismatch=None):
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
        out.append("runs %s: scheduled=%d done=%d cannot_check=%d (%.1f%%) scorable=%d undetermined=%d "
                   "first_attempt_failures=%d stops=%s"
                   % (a, r["scheduled"], r["done"], r["cannot_check"],
                      100.0 * r["cannot_check"] / r["scheduled"] if r["scheduled"] else 0.0, r["scorable"],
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
    for a in ARMS:
        if routing is not None:
            out.append("routing_sha %s: match=%d mismatch=%d n/a=%d" % ((a,) + routing[a]))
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
        runs, mismatch = load_runs(a.runs, strata)
    except (OSError, ValueError) as e:
        print("bad input: %s" % e, file=sys.stderr)
        return 2
    res = analyse(runs, listed, fixtures, strata)
    routing = {}
    for arm in ARMS:
        m = mm = na = 0
        for r in runs:
            if r["arm"] != arm or r["harness"]:
                continue
            want, got = shas.get((r["item"], arm)), r.get("routing_sha256")
            if want is None or not isinstance(got, str):
                na += 1
            elif got == want:
                m += 1
            else:
                mm += 1
        routing[arm] = (m, mm, na)
    print(report(res, routing, mismatch))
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
                           "determined": True})
            ok = not any(r["harness"] for r in rs)
            for r in rs:
                r["complete"] = ok
            runs.extend(rs)
    return analyse(runs, cfg["listed"], cfg["fixtures"], cfg["strata"], cfg["reps"], n_boot=boots,
                   seed=SEED, exact=True, lazy_boot=True)


def simulate(n_ui, n_decoy, reps, sims, boots, seed, missing, decoy_rate, listed_share, out=print):
    """Operating characteristics of analyse() (exact sign-flip p). UI item i: fixture f(i%2), listed iff
    i < round(n_ui*listed_share) (half of each fixture at 0.5). Per scenario a fresh random.Random(seed):
    per sim, the boosted third (rng.sample, `third` only), then per item, rep, arm (U0,U1,U2): a
    missing draw (cannot-check, which leaves the block incomplete) and an uptake draw."""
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
    null_rates, power30 = [], []
    for kind, base, eff, spread in scen:
        rng = random.Random(seed)
        n = {"any": 0, "U1": 0, "U2": 0, "nomU1": 0, "cc": 0}
        for _ in range(sims):
            res = _sim_once(rng, cfg, base, eff, spread, boots)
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
        elif eff == 0.30 and spread == "even":
            power30.append(r["U1"])
    out("headline null_false_qualification=%.4f (worst of baselines 0.05 0.10: P(any arm qualifies), both null; "
        "gate <= 0.05)" % max(null_rates))
    out("headline power_+0.30_even=%.4f (worst of baselines 0.05 0.10: P(U1 qualifies), U2 null; gate >= 0.70)"
        % min(power30))
    return max(null_rates), min(power30)


def cmd_simulate(a):
    if a.sims < 1 or a.n_ui < 3 or a.n_decoy < 0 or a.reps < 1 or a.boots < 0:
        print("bad input: --sims >= 1, --n-ui >= 3, --reps >= 1", file=sys.stderr)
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

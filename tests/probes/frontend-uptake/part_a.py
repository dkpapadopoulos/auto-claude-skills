#!/usr/bin/env python3
"""Part A scorer of the frontend uptake pre-registration
(docs/plans/2026-12-21-frontend-uptake-prereg.md): do the narrower V1 triggers ship?

It sits on the #412 instruments: a draw dir from tests/probes/hint-exposure/draw.py, replays from
q1.sh (<draw>/replay-<route>-<V>/hits.tsv), and label TSVs from label.py (<id><TAB>UI|NOT).

  subset     --draw-dir D --out-dir S
             Keep only the rows V0 matches on frontend-design or design-seed (each id once) as
             S/rows.jsonl and S/prompts.jsonl, plus S/membership.tsv `<id> <route> <V0> <V1>`
             (one line per row and route where V0 or V1 matched). Label only S.
  worksheet  --sub-dir S --labels L1 L2 --out W
             `<id><TAB><prompt>` for the rows where L1 and L2 disagree (or either is MALFORMED or
             FAILED), for the owner to label. Holds prompt text: mode 0600, never inside a repo.
  score      --sub-dir S --labels L1 L2 [--owner O]
             One line per route:
             route=<r> ui_v0=<n> lost=<k> loss_ub=<x> dprec=<+-x> verdict=pass|fail|cannot-check
             UI rows resolve as in score.py (L1/L2 agreement, else the owner). lost = UI rows V0
             matches and V1 does not; loss_ub = the one-sided 95% Clopper-Pearson upper bound on
             lost/ui_v0; dprec = precision(V1) - precision(V0) over the sub-dir rows each matches.
             pass iff dprec > 0 and loss_ub <= 0.15; ui_v0 < 20 is cannot-check.

Exit codes: 0 every route decided, 3 a route cannot-check or a row is unresolved, 2 bad input,
a weight other than 1, or an output path inside a git repository. Prints counts only.
"""
import sys

sys.dont_write_bytecode = True

import argparse  # noqa: E402
import importlib.util  # noqa: E402
import json  # noqa: E402
import math  # noqa: E402
import os  # noqa: E402
import re  # noqa: E402

_HERE = os.path.dirname(os.path.abspath(__file__))
_HINT = os.path.join(_HERE, "..", "hint-exposure")


def _load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


# score.py also puts real-prompt-replay on sys.path, which gives open_private and refuse_repo_path.
_score = _load("hint_exposure_score", os.path.join(_HINT, "score.py"))
read_tsv, resolve, read_hits = _score.read_tsv, _score.resolve, _score.read_hits
from extract import open_private, refuse_repo_path  # noqa: E402

ROUTES = ("frontend-design", "design-seed")
MIN_UI_V0 = 20
LOSS_BOUND = 0.15


def cp_upper(k, n, alpha=0.05):
    """One-sided Clopper-Pearson upper bound: the p where P(X <= k | n, p) = alpha."""
    if n <= 0 or k >= n:
        return 1.0

    def cdf(p):
        return sum(math.comb(n, i) * p ** i * (1 - p) ** (n - i) for i in range(k + 1))

    lo, hi = 0.0, 1.0
    for _ in range(100):
        mid = (lo + hi) / 2
        if cdf(mid) > alpha:
            lo = mid
        else:
            hi = mid
    return (lo + hi) / 2


def _read_jsonl(path):
    with open(path, encoding="utf-8") as f:
        return [line for line in f if line.strip()]


def cmd_subset(a):
    if refuse_repo_path(a.out_dir):
        return 2
    try:
        raw_rows = _read_jsonl(os.path.join(a.draw_dir, "rows.jsonl"))
        raw_prompts = _read_jsonl(os.path.join(a.draw_dir, "prompts.jsonl"))
        if len(raw_rows) != len(raw_prompts):
            raise ValueError("rows.jsonl and prompts.jsonl differ in length")
        n = len(raw_rows)
        hits = {(r, v): read_hits(os.path.join(a.draw_dir, "replay-%s-%s" % (r, v), "hits.tsv"), n)
                for r in ROUTES for v in ("V0", "V1")}
    except (OSError, ValueError) as e:
        print("bad input: %s" % e, file=sys.stderr)
        return 2
    keep = [i for i in range(n) if any(hits[(r, "V0")][i] for r in ROUTES)]
    os.makedirs(a.out_dir, exist_ok=True)
    with open_private(os.path.join(a.out_dir, "rows.jsonl")) as f:
        for i in keep:
            f.write(raw_rows[i].rstrip("\n") + "\n")
    with open_private(os.path.join(a.out_dir, "prompts.jsonl")) as f:
        for i in keep:
            f.write(raw_prompts[i].rstrip("\n") + "\n")
    with open_private(os.path.join(a.out_dir, "membership.tsv")) as f:
        for i in keep:
            rid = json.loads(raw_rows[i])["id"]
            for r in ROUTES:
                v0, v1 = hits[(r, "V0")][i], hits[(r, "V1")][i]
                if v0 or v1:
                    f.write("%s\t%s\t%d\t%d\n" % (rid, r, v0, v1))
    print("subset: %d of %d rows kept" % (len(keep), n))
    return 0


def _load_sub(a):
    with open(os.path.join(a.sub_dir, "rows.jsonl"), encoding="utf-8") as f:
        rows = [json.loads(line) for line in f if line.strip()]
    return rows, read_tsv(a.labels[0]), read_tsv(a.labels[1])


def cmd_worksheet(a):
    if refuse_repo_path(os.path.dirname(os.path.abspath(a.out))):
        return 2
    try:
        rows, l1, l2 = _load_sub(a)
    except (OSError, ValueError) as e:
        print("bad input: %s" % e, file=sys.stderr)
        return 2
    n = 0
    with open_private(a.out) as f:
        for r in sorted(rows, key=lambda r: r["id"]):
            x, y = l1.get(r["id"]), l2.get(r["id"])
            if not (x == y and x in _score.LABELS):
                f.write("%s\t%s\n" % (r["id"], re.sub(r"[\t\r\n]+", " ", r["prompt"])))
                n += 1
    print("worksheet: %d rows for the owner" % n)
    return 0


def cmd_score(a):
    try:
        rows, l1, l2 = _load_sub(a)
        owner = read_tsv(a.owner)
        member = {}
        with open(os.path.join(a.sub_dir, "membership.tsv"), encoding="utf-8") as f:
            for line in f:
                p = line.rstrip("\n").split("\t")
                if len(p) == 4:
                    member[(p[0], p[1])] = (int(p[2]), int(p[3]))
    except (OSError, ValueError) as e:
        print("bad input: %s" % e, file=sys.stderr)
        return 2
    if any(float(r.get("weight", 1)) != 1 for r in rows):
        print("bad input: a row has a weight other than 1 (Part A needs a full draw)", file=sys.stderr)
        return 2
    labels, agreed, by_owner, unresolved = resolve(rows, l1, l2, owner)
    print("labels: rows %d agreed %d owner-resolved %d unresolved %d" % (len(rows), agreed, by_owner, unresolved))
    rc = 3 if unresolved else 0
    for route in ROUTES:
        ids = [r["id"] for r in rows if (r["id"], route) in member]
        ui = [i for i in ids if labels.get(i) == "UI"]
        ui_v0 = sum(1 for i in ui if member[(i, route)][0])
        lost = sum(1 for i in ui if member[(i, route)][0] and not member[(i, route)][1])
        m0 = [i for i in ids if member[(i, route)][0]]
        m1 = [i for i in ids if member[(i, route)][1]]
        ub = cp_upper(lost, ui_v0)
        if unresolved or ui_v0 < MIN_UI_V0 or not m0 or not m1:
            verdict, dprec = "cannot-check", None
        else:
            p0 = sum(1 for i in m0 if labels[i] == "UI") / len(m0)
            p1 = sum(1 for i in m1 if labels[i] == "UI") / len(m1)
            dprec = round(p1 - p0, 12)
            verdict = "pass" if dprec > 0 and ub <= LOSS_BOUND else "fail"
        if verdict == "cannot-check":
            rc = 3
        print("route=%s ui_v0=%d lost=%d loss_ub=%.3f dprec=%s verdict=%s" % (
            route, ui_v0, lost, ub, "n/a" if dprec is None else "%+.3f" % dprec, verdict))
    return rc


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("subset")
    s.add_argument("--draw-dir", required=True)
    s.add_argument("--out-dir", required=True)
    w = sub.add_parser("worksheet")
    w.add_argument("--sub-dir", required=True)
    w.add_argument("--labels", nargs=2, required=True, metavar=("L1", "L2"))
    w.add_argument("--out", required=True)
    c = sub.add_parser("score")
    c.add_argument("--sub-dir", required=True)
    c.add_argument("--labels", nargs=2, required=True, metavar=("L1", "L2"))
    c.add_argument("--owner")
    a = ap.parse_args()
    return {"subset": cmd_subset, "worksheet": cmd_worksheet, "score": cmd_score}[a.cmd](a)


if __name__ == "__main__":
    sys.exit(main())

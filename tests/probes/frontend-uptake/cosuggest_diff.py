#!/usr/bin/env python3
"""cosuggest_diff.py - report-only: which skills did one arm displace or add, per item (#412 follow-up).

    cosuggest_diff.py --dryrun <dir> --base U0 --arm U1

Reads <dir>/<arm>/<id>.txt for every id present in both arms and takes the skill names from the routing
block's skill lines, `<name> -> Skill(`. Prints, per item, `id<TAB>displaced=<names or ->TAB>added=<names or ->`
and a summary line. Skill names and ids only, never block text, and nothing is written to disk.
score_b.py's `cosuggest_changed` compares whole blocks, so it is every item for U1 by construction; this is
the skill-level diff the prereg asked for.
"""
import argparse
import os
import re
import sys

SKILL_LINE = re.compile(r"^\s*(?:[A-Za-z][A-Za-z ]*:\s*)?([A-Za-z0-9_.:\-]+) -> Skill\(")


def skills_of(path):
    names = []
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            m = SKILL_LINE.match(line)
            if m and m.group(1) not in names:
                names.append(m.group(1))
    return names


def ids_in(d):
    return {n[:-4] for n in os.listdir(d) if n.endswith(".txt")} if os.path.isdir(d) else set()


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--dryrun", required=True)
    ap.add_argument("--base", default="U0")
    ap.add_argument("--arm", required=True)
    a = ap.parse_args(argv)
    bd, ad = os.path.join(a.dryrun, a.base), os.path.join(a.dryrun, a.arm)
    if not (os.path.isdir(bd) and os.path.isdir(ad)):
        print("cosuggest_diff: missing arm directory under %s" % a.dryrun, file=sys.stderr)
        return 2
    both = sorted(ids_in(bd) & ids_in(ad))
    skipped = len(ids_in(bd) ^ ids_in(ad))
    changed = disp_t = add_t = 0
    for i in both:
        b, x = skills_of(os.path.join(bd, i + ".txt")), skills_of(os.path.join(ad, i + ".txt"))
        disp = [s for s in b if s not in x]
        add = [s for s in x if s not in b]
        changed += bool(disp or add)
        disp_t += len(disp)
        add_t += len(add)
        print("%s\tdisplaced=%s\tadded=%s" % (i, ",".join(disp) or "-", ",".join(add) or "-"))
    print("items=%d with_change=%d displaced_total=%d added_total=%d skipped=%d"
          % (len(both), changed, disp_t, add_t, skipped))
    return 0


if __name__ == "__main__":
    sys.exit(main())

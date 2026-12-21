#!/usr/bin/env python3
"""arms.py - the three plugin-copy arms of the frontend uptake test (#412), and their isolated HOMEs.

  build  --acs <plugin-dir> --out <arms-dir> --triggers-from <cfg.json>
  check  --arms <arms-dir> [--real-cache <cache.json> --homes <homes-dir>]
  homes  --arms <arms-dir> --out <homes-dir> [--real-home <dir>]

U0 is a byte copy of the plugin (except the frontend-design and design-seed `triggers`, set
from --triggers-from). U1 adds role/required_when to the frontend-design skill entry. U2 adds
hooks/uptake-nudge.sh and a PreToolUse entry in hooks/hooks.json. Python 3 standard library only.
"""
import argparse
import hashlib
import json
import os
import shutil
import stat
import subprocess
import sys

NAMES = ("frontend-design", "design-seed")
TRIG_REL = "config/default-triggers.json"
HOOKS_REL = "hooks/hooks.json"
NUDGE_REL = "hooks/uptake-nudge.sh"
NUDGE_SRC = os.path.join(os.path.dirname(os.path.abspath(__file__)), "nudge.sh")
U1_ROLE = "required"
U1_WHEN = "the turn creates or changes what a person sees on a screen"
U2_MATCHER = "Edit|Write|MultiEdit|NotebookEdit"
U2_CMD = '"${CLAUDE_PLUGIN_ROOT}/hooks/uptake-nudge.sh"'
DECLARED = {"U0": [], "U1": [TRIG_REL], "U2": [HOOKS_REL, NUDGE_REL]}
ARMS = ("U0", "U1", "U2")


def _load(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def _dump(path, obj):
    with open(path, "w", encoding="utf-8") as f:
        json.dump(obj, f, indent=2, ensure_ascii=False)
        f.write("\n")


def entries(cfg):
    """Every dict named frontend-design / design-seed in skills[] and methodology_hints[]."""
    for sect in ("skills", "methodology_hints"):
        for e in cfg.get(sect) or []:
            if isinstance(e, dict) and e.get("name") in NAMES:
                yield sect, e


def tree_files(root):
    out = []
    for dp, dn, fn in os.walk(root):
        dn[:] = [d for d in dn if d != ".git"]
        for f in fn:
            out.append(os.path.relpath(os.path.join(dp, f), root))
    return sorted(out)


def file_sig(path):
    """Content sha256 plus the executable bit; a symlink is its target string."""
    if os.path.islink(path):
        return "L:" + os.readlink(path)
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest() + (":x" if os.stat(path).st_mode & stat.S_IXUSR else ":-")


def tree_sigs(root):
    return {r: file_sig(os.path.join(root, r)) for r in tree_files(root)}


def tree_hash(root):
    h = hashlib.sha256()
    for r, s in sorted(tree_sigs(root).items()):
        h.update(r.encode("utf-8") + b"\0" + s.encode("utf-8") + b"\n")
    return h.hexdigest()


def diff_from(base, other):
    a, b = tree_sigs(base), tree_sigs(other)
    return sorted(r for r in set(a) | set(b) if a.get(r) != b.get(r))


def set_triggers(arm, src_cfg):
    path = os.path.join(arm, TRIG_REL)
    cfg = _load(path)
    want = {}
    for _, e in entries(src_cfg):
        want[e["name"]] = e.get("triggers")
    seen = set()
    changed = False
    for _, e in entries(cfg):
        seen.add(e["name"])
        if e["name"] in want and e.get("triggers") != want[e["name"]]:
            e["triggers"] = want[e["name"]]
            changed = True
    missing = [n for n in NAMES if n not in seen]
    if missing:
        raise SystemExit("arms.py: entries not found in the plugin config: " + ",".join(missing))
    if changed:
        _dump(path, cfg)


def patch_u1(arm):
    path = os.path.join(arm, TRIG_REL)
    cfg = _load(path)
    n = 0
    for sect, e in entries(cfg):
        if sect == "skills" and e["name"] == "frontend-design":
            e["role"] = U1_ROLE
            e["required_when"] = U1_WHEN
            n += 1
    if n != 1:
        raise SystemExit("arms.py: expected one frontend-design skill entry, found %d" % n)
    _dump(path, cfg)


def patch_u2(arm):
    dst = os.path.join(arm, NUDGE_REL)
    shutil.copyfile(NUDGE_SRC, dst)
    os.chmod(dst, 0o755)
    path = os.path.join(arm, HOOKS_REL)
    cfg = _load(path)
    cfg["hooks"].setdefault("PreToolUse", []).append(
        {"matcher": U2_MATCHER, "hooks": [{"type": "command", "command": U2_CMD}]})
    _dump(path, cfg)


def cmd_build(a):
    src_cfg = _load(a.triggers_from)
    os.makedirs(a.out, exist_ok=True)
    man = {"arms": {}, "declared": DECLARED, "differs_from_U0": {}}
    for arm in ARMS:
        d = os.path.join(a.out, arm)
        if os.path.exists(d):
            shutil.rmtree(d)
        shutil.copytree(a.acs, d, symlinks=True, ignore=shutil.ignore_patterns(".git"))
        set_triggers(d, src_cfg)
        if arm == "U1":
            patch_u1(d)
        if arm == "U2":
            patch_u2(d)
    for arm in ARMS:
        d = os.path.join(a.out, arm)
        man["arms"][arm] = tree_hash(d)
        man["differs_from_U0"][arm] = diff_from(os.path.join(a.out, "U0"), d)
    _dump(os.path.join(a.out, "arms-manifest.json"), man)
    for arm in ARMS:
        print("%s tree=%s differs=%d" % (arm, man["arms"][arm][:16], len(man["differs_from_U0"][arm])))
    return 0


def registry_avail(path):
    reg = _load(path)
    return {s["name"]: bool(s.get("available")) for s in reg.get("skills", []) if isinstance(s, dict) and "name" in s}


def compare_registries(label, got, real):
    bad = []
    for n in sorted(set(got) | set(real)):
        if n not in got or n not in real or got[n] != real[n]:
            bad.append(n)
    if bad:
        print("check: %s differs from the real cache on %d skills: %s" % (label, len(bad), " ".join(bad)))
    return not bad


def cmd_check(a):
    ok = True
    man = _load(os.path.join(a.arms, "arms-manifest.json"))
    base = os.path.join(a.arms, "U0")
    for arm in ARMS:
        d = os.path.join(a.arms, arm)
        if tree_hash(d) != man["arms"].get(arm):
            print("check: %s tree hash differs from the manifest" % arm)
            ok = False
        diff = diff_from(base, d)
        extra = sorted(set(diff) - set(man["declared"].get(arm, [])))
        if extra:
            print("check: %s differs from U0 outside the declared files: %s" % (arm, " ".join(extra)))
            ok = False
        if diff != man["differs_from_U0"].get(arm):
            print("check: %s diff list differs from the manifest" % arm)
            ok = False
    if a.homes:
        real = registry_avail(a.real_cache) if a.real_cache else None
        first = None
        for arm in ARMS:
            p = os.path.join(a.homes, arm, ".claude", ".skill-registry-cache.json")
            if not os.path.isfile(p):
                print("check: %s has no registry" % arm)
                ok = False
                continue
            got = registry_avail(p)
            if first is None:
                first = (arm, got)
            elif set(got) != set(first[1]):
                print("check: %s skill set differs from %s" % (arm, first[0]))
                ok = False
            if real is not None and not compare_registries(arm, got, real):
                ok = False
            print("check: %s skills=%d available=%d" % (arm, len(got), sum(got.values())))
    print("check: %s" % ("ok" if ok else "FAIL"))
    return 0 if ok else 1


def strip_mcp(cfg):
    cfg.pop("mcpServers", None)
    for p in (cfg.get("projects") or {}).values():
        if isinstance(p, dict):
            p.pop("mcpServers", None)
    return cfg


def _kill_home_procs(home):
    try:
        ps = subprocess.run(["ps", "-axo", "pid=,command="], capture_output=True, text=True).stdout
    except OSError:
        return
    for line in ps.splitlines():
        pid, _, cmd = line.strip().partition(" ")
        if home in cmd and pid.isdigit() and int(pid) != os.getpid():
            try:
                os.kill(int(pid), 15)
            except OSError:
                pass


def make_home(arm_dir, home_dir, real_home=None):
    """A fresh isolated HOME for the arm at arm_dir; returns the registry path."""
    real_home = real_home or os.path.expanduser("~")
    arm_dir, home_dir, real_home = (os.path.abspath(x) for x in (arm_dir, home_dir, real_home))
    if os.path.exists(home_dir):
        shutil.rmtree(home_dir)
    os.makedirs(os.path.join(home_dir, ".claude"))
    os.symlink(os.path.join(real_home, "Library"), os.path.join(home_dir, "Library"))
    cj = os.path.join(real_home, ".claude.json")
    if os.path.isfile(cj):
        out = os.path.join(home_dir, ".claude.json")
        fd = os.open(out, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(strip_mcp(_load(cj)), f)
        os.chmod(out, 0o600)
    # What session-start-hook.sh reads to decide availability: plugins/ (installed_plugins.json and
    # the cache dirs), skills/ (user skills), skill-config.json (overrides). Read-only symlinks.
    for name in ("plugins", "skills", "skill-config.json"):
        t = os.path.join(real_home, ".claude", name)
        if os.path.exists(t):
            os.symlink(t, os.path.join(home_dir, ".claude", name))
    env = {k: v for k, v in os.environ.items() if not k.startswith("CLAUDE")}
    env.update({
        "HOME": home_dir, "CLAUDE_PLUGIN_ROOT": arm_dir, "PUSH_GATE_CAPTURE_DISABLE": "1",
        "IMPLEMENT_SHADOW_LOG": os.path.join(home_dir, ".claude", ".implement-shadow.jsonl"),
        "REVIEW_SHADOW_LOG": os.path.join(home_dir, ".claude", ".review-shadow.jsonl"),
        "VERIFY_SHADOW_LOG": os.path.join(home_dir, ".claude", ".verify-shadow.jsonl"),
    })
    # The hook regenerates config/fallback-registry.json inside the plugin root; put it back so the
    # arm stays the tree the manifest describes.
    fb = os.path.join(arm_dir, "config", "fallback-registry.json")
    fb_before = open(fb, "rb").read() if os.path.isfile(fb) else None
    before = tree_hash(arm_dir)
    try:
        with open(os.devnull, "rb") as nul:
            subprocess.run(["bash", os.path.join(arm_dir, "hooks", "session-start-hook.sh")], stdin=nul,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, env=env, cwd=home_dir, timeout=120)
    finally:
        _kill_home_procs(home_dir)
        if fb_before is not None:
            with open(fb, "wb") as f:
                f.write(fb_before)
        elif os.path.isfile(fb):
            os.remove(fb)
    if tree_hash(arm_dir) != before:
        raise SystemExit("arms.py: the session-start hook changed the arm tree: " + arm_dir)
    return os.path.join(home_dir, ".claude", ".skill-registry-cache.json")


def cmd_homes(a):
    rc = 0
    os.makedirs(a.out, exist_ok=True)
    for arm in ARMS:
        reg = make_home(os.path.join(a.arms, arm), os.path.join(a.out, arm), a.real_home)
        if os.path.isfile(reg):
            av = registry_avail(reg)
            print("%s skills=%d available=%d" % (arm, len(av), sum(av.values())))
        else:
            print("%s no registry built" % arm)
            rc = 1
    return rc


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__)
    sp = p.add_subparsers(dest="cmd", required=True)
    b = sp.add_parser("build")
    b.add_argument("--acs", required=True)
    b.add_argument("--out", required=True)
    b.add_argument("--triggers-from", required=True)
    c = sp.add_parser("check")
    c.add_argument("--arms", required=True)
    c.add_argument("--real-cache")
    c.add_argument("--homes")
    h = sp.add_parser("homes")
    h.add_argument("--arms", required=True)
    h.add_argument("--out", required=True)
    h.add_argument("--real-home")
    a = p.parse_args(argv)
    return {"build": cmd_build, "check": cmd_check, "homes": cmd_homes}[a.cmd](a)


if __name__ == "__main__":
    sys.exit(main())

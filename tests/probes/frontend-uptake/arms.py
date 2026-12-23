#!/usr/bin/env python3
"""arms.py - the three plugin-copy arms of the frontend uptake test (#412), and their isolated HOMEs.

  build  --acs <plugin-dir> --out <arms-dir> --triggers-from <cfg.json>
  check  --arms <arms-dir> [--real-cache <cache.json> --homes <homes-dir>]
  homes  --arms <arms-dir> --out <homes-dir> [--real-home <dir>]

U0 is a byte copy of the plugin (except the frontend-design and design-seed `triggers`, set
from --triggers-from, and the top-level docs/plans/, which no arm gets: it is gitignored, so a real
install lacks it, and a local one holds an earlier study's pre-registration). U1 adds role/required_when to the frontend-design skill entry. U2 adds
hooks/ui-write-nudge.sh (a copy of nudge.sh) and a PreToolUse entry in hooks/hooks.json. Python 3 standard library only.
"""
import argparse
import hashlib
import json
import os
import shutil
import signal
import stat
import subprocess
import sys

NAMES = ("frontend-design", "design-seed")
TRIG_REL = "config/default-triggers.json"
HOOKS_REL = "hooks/hooks.json"
NUDGE_REL = "hooks/ui-write-nudge.sh"
NUDGE_SRC = os.path.join(os.path.dirname(os.path.abspath(__file__)), "nudge.sh")
U1_ROLE = "required"
U1_WHEN = "the turn creates or changes what a person sees on a screen"
U2_MATCHER = "Edit|Write|MultiEdit|NotebookEdit"
U2_CMD = '"${CLAUDE_PLUGIN_ROOT}/hooks/ui-write-nudge.sh"'
# Top-level paths no arm copy gets; source comparisons skip them (see the module docstring).
EXCLUDED = ("docs/plans",)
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


def excluded(rel):
    return any(rel == x or rel.startswith(x + "/") for x in EXCLUDED)


def diff_from(base, other, skip_excluded=False):
    """Relpaths whose signature differs; skip_excluded drops EXCLUDED paths on both sides (for a
    comparison with the source plugin, which may hold them; an arm holding one fails `check` itself)."""
    a, b = tree_sigs(base), tree_sigs(other)
    return sorted(r for r in set(a) | set(b) if a.get(r) != b.get(r) and not (skip_excluded and excluded(r)))


def copy_ignore(src_root):
    """shutil.copytree ignore: .git at any depth, and EXCLUDED paths relative to src_root."""
    src_root = os.path.abspath(src_root)

    def ignore(d, names):
        rel = os.path.relpath(os.path.abspath(d), src_root)
        rel = "" if rel == "." else rel
        return {n for n in names if n == ".git" or excluded(os.path.join(rel, n) if rel else n)}
    return ignore


def validate_source(cfg):
    """Both entries, each with a list-typed triggers; else exit 2."""
    for sect, name in (("skills", "frontend-design"), ("methodology_hints", "design-seed")):
        found = [e for e in (cfg.get(sect) or []) if isinstance(e, dict) and e.get("name") == name]
        if not found or not isinstance(found[0].get("triggers"), list):
            sys.stderr.write("arms.py: --triggers-from needs %s[] entry %s with a list-typed triggers\n" % (sect, name))
            raise SystemExit(2)


def plugin_version(root):
    for rel in (".claude-plugin/plugin.json", "package.json"):
        try:
            v = _load(os.path.join(root, rel)).get("version")
        except (OSError, ValueError):
            continue
        if v:
            return str(v)
    return None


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
    validate_source(src_cfg)
    os.makedirs(a.out, exist_ok=True)
    man = {"arms": {}, "declared": DECLARED, "differs_from_U0": {}, "differs_from_source": {},
           "source": {"path": os.path.abspath(a.acs), "version": plugin_version(a.acs), "tree_sha256": tree_hash(a.acs)}}
    for arm in ARMS:
        d = os.path.join(a.out, arm)
        if os.path.exists(d):
            shutil.rmtree(d)
        shutil.copytree(a.acs, d, symlinks=True, ignore=copy_ignore(a.acs))
        set_triggers(d, src_cfg)
        if arm == "U1":
            patch_u1(d)
        if arm == "U2":
            patch_u2(d)
    for arm in ARMS:
        d = os.path.join(a.out, arm)
        man["arms"][arm] = tree_hash(d)
        man["differs_from_U0"][arm] = diff_from(os.path.join(a.out, "U0"), d)
        man["differs_from_source"][arm] = diff_from(a.acs, d, skip_excluded=True)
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
    if a.homes and not a.real_cache:
        sys.stderr.write("arms.py: check --homes needs --real-cache\n")
        return 2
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
        held = [x for x in EXCLUDED if os.path.lexists(os.path.join(d, x))]
        if held:
            print("check: %s holds %s, which no arm may" % (arm, " ".join(held)))
            ok = False
    src = man.get("source", {}).get("path")
    if src and os.path.isdir(src):
        extra = sorted(set(diff_from(src, base, skip_excluded=True)) - {TRIG_REL})
        if extra:
            print("check: U0 differs from the source plugin outside %s: %s" % (TRIG_REL, " ".join(extra)))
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


def child_env(home, base_env=None):
    """The env for the session-start hook here and for Task 8's subjects: no CLAUDE* var,
    HOME=home, push-gate capture off, shadow logs inside the home, and PATH without any directory
    holding a `cozempic` (the hook would background `cozempic init`, which writes settings later)."""
    base = dict(os.environ if base_env is None else base_env)
    env = {k: v for k, v in base.items() if not k.startswith("CLAUDE")}
    env["HOME"] = home
    env["PUSH_GATE_CAPTURE_DISABLE"] = "1"
    for var, name in (("IMPLEMENT_SHADOW_LOG", ".implement-shadow.jsonl"), ("REVIEW_SHADOW_LOG", ".review-shadow.jsonl"),
                      ("VERIFY_SHADOW_LOG", ".verify-shadow.jsonl")):
        env[var] = os.path.join(home, ".claude", name)
    keep = [d for d in env.get("PATH", "").split(os.pathsep) if d and not os.access(os.path.join(d, "cozempic"), os.X_OK)]
    env["PATH"] = os.pathsep.join(keep)
    return env


def cozempic_visible(env, home):
    """The hook's own search (PATH, $HOME/.local/bin, $HOME/Library/Python/*/bin) under env."""
    import glob
    dirs = [d for d in env.get("PATH", "").split(os.pathsep) if d]
    dirs += [os.path.join(home, ".local", "bin")] + sorted(glob.glob(os.path.join(home, "Library", "Python", "*", "bin")))
    return [d for d in dirs if os.access(os.path.join(d, "cozempic"), os.X_OK)]


def _expose_plugins(real_claude, home_claude):
    """plugins/ is a REAL dir (the hook's manifest fixer rewrites files under cache/): top-level files
    are copied, cache/ is a real dir of per-marketplace symlinks. Nothing the hook reads is a symlink
    to a directory it could write into through its own path."""
    rp = os.path.join(real_claude, "plugins")
    if not os.path.isdir(rp):
        return
    hp = os.path.join(home_claude, "plugins")
    os.makedirs(os.path.join(hp, "cache"))
    for n in os.listdir(rp):
        f = os.path.join(rp, n)
        if os.path.isfile(f):
            shutil.copyfile(f, os.path.join(hp, n))
    rc = os.path.join(rp, "cache")
    if os.path.isdir(rc):
        for n in sorted(os.listdir(rc)):
            os.symlink(os.path.join(rc, n), os.path.join(hp, "cache", n))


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
        # projects maps every project path the owner has opened (some name the study); the subject's
        # cwd is a fresh temp dir no entry could match, so nothing it needs is lost.
        cfg = strip_mcp(_load(cj))
        cfg.pop("projects", None)
        out = os.path.join(home_dir, ".claude.json")
        fd = os.open(out, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(cfg, f)
        os.chmod(out, 0o600)
    # What session-start-hook.sh reads to decide availability: plugins/ (installed_plugins.json and the
    # cache dirs), skills/ (user skills), skill-config.json (overrides).
    rc = os.path.join(real_home, ".claude")
    hc = os.path.join(home_dir, ".claude")
    _expose_plugins(rc, hc)
    if os.path.isdir(os.path.join(rc, "skills")):
        os.makedirs(os.path.join(hc, "skills"))
        for n in sorted(os.listdir(os.path.join(rc, "skills"))):
            os.symlink(os.path.join(rc, "skills", n), os.path.join(hc, "skills", n))
    if os.path.isfile(os.path.join(rc, "skill-config.json")):
        shutil.copyfile(os.path.join(rc, "skill-config.json"), os.path.join(hc, "skill-config.json"))
    env = child_env(home_dir)
    env["CLAUDE_PLUGIN_ROOT"] = arm_dir
    seen = cozempic_visible(env, home_dir)
    if seen:
        raise SystemExit("arms.py: cozempic is reachable from the arm HOME via %s; the hook would start a "
                         "detached `cozempic init`. Remove it from those directories." % " ".join(seen))
    # The hook regenerates config/fallback-registry.json inside the plugin root; put it back so the
    # arm stays the tree the manifest describes.
    fb = os.path.join(arm_dir, "config", "fallback-registry.json")
    fb_before = open(fb, "rb").read() if os.path.isfile(fb) else None
    before = tree_hash(arm_dir)
    errp = os.path.join(home_dir, ".session-start.stderr")
    rc_hook = None
    proc = None
    try:
        with open(os.devnull, "rb") as nul, open(errp, "wb") as err:
            proc = subprocess.Popen(["bash", os.path.join(arm_dir, "hooks", "session-start-hook.sh")], stdin=nul,
                                    stdout=subprocess.DEVNULL, stderr=err, env=env, cwd=home_dir,
                                    start_new_session=True)
            try:
                rc_hook = proc.wait(timeout=120)
            except subprocess.TimeoutExpired:
                rc_hook = "timeout"
    finally:
        if proc is not None:
            try:
                os.killpg(proc.pid, signal.SIGTERM)
            except (ProcessLookupError, PermissionError):
                pass
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                pass
        if fb_before is not None:
            with open(fb, "wb") as f:
                f.write(fb_before)
        elif os.path.isfile(fb):
            os.remove(fb)
    if tree_hash(arm_dir) != before:
        raise SystemExit("arms.py: the session-start hook changed the arm tree: " + arm_dir)
    make_home.last_status = rc_hook
    return os.path.join(home_dir, ".claude", ".skill-registry-cache.json")


def cmd_homes(a):
    rc = 0
    os.makedirs(a.out, exist_ok=True)
    for arm in ARMS:
        reg = make_home(os.path.join(a.arms, arm), os.path.join(a.out, arm), a.real_home)
        if os.path.isfile(reg):
            av = registry_avail(reg)
            print("%s hook_exit=%s skills=%d available=%d" % (arm, getattr(make_home, "last_status", None), len(av), sum(av.values())))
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

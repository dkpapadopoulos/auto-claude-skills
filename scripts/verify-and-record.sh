#!/bin/bash
# verify-and-record.sh — deterministic verification-verdict writer.
#
# Runs the target repo's declared gate (.verify.yml, substrate: local) and
# writes ~/.claude/.skill-project-verified-<token> from ITS OWN measured exit
# codes and gate-gaming-check output. The model invokes this script during
# the project-verification skill but never authors the verdict content —
# measured provenance, and the write is not the model self-certifying.
#
# HONEST BY CONSTRUCTION: failures (non-zero exit) go to failed[], unrunnable
# commands (exit 127) to could_not_verify[], an unrunnable gate-gaming check
# is recorded as unverified, and the recorded sha is the HEAD the gate actually
# ran against (a run that straddles a commit covers no single commit and says
# so, issue #181) — nothing is asserted, only measured. This is NOT
# a trust boundary (the artifact stays shell-writable; external CI is the
# boundary, per the skill's own disclaimer) — it is provenance + ergonomics.
#
# Exit code: 0 = a verdict was RECORDED (even an all-failing one — recording
# is this script's job); non-zero = could not measure or write (no .verify.yml
# AND no explicit commands, non-local substrate, no git repo, jq missing, write
# failure) OR the explicit arguments were REFUSED. The refusals are, e.g.: a
# declared .verify.yml is present, an unknown flag, a flag given with no value,
# --run with no preceding --name, a --name with no --run, a name that is empty /
# duplicated / contains a comma, newline or US, or a command that is empty,
# whitespace-only, multiline or contains US. Treat that list as illustrative --
# any refusal exits non-zero and prints its own reason. Callers must read the
# printed verdict summary, never treat exit 0 as "gates passed".
#
# Bash 3.2.

set -u

# Plugin root: env, else this script's parent dir (scripts/ -> repo root).
PLUGIN_ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"

# --- Explicit-commands mode (#295) -------------------------------------------
# This script does two separable jobs: decide WHICH commands are the gate, and
# RUN them while recording what actually happened. It used to refuse both
# together whenever .verify.yml was absent, so project-verification's SKILL.md
# had the MODEL hand-author the verdict JSON instead — and a hand-authored
# record states what the model believed, not what executed.
#
# Explicit mode separates them: the caller (after the discovery ladder's own
# disambiguation, which may involve the user) says which commands constitute the
# gate; this script executes them and records measured exit codes.
#
# It deliberately does NOT infer a gate from manifests. "A declared tool" is not
# "a declared gate": a package script `"test": "echo ok"` would manufacture a
# clean verdict, and creating verdicts where none was intended CHANGES GATE
# OUTCOMES even though no predicate moves (routing-governance newly passes).
# Selection stays with the caller; only measurement moves here.
EXPLICIT_PAIRS=""
# Release mode (#462 slice 5): --release --policy-base <sha> runs the gate that
# .verify.yml declares AT THAT BASE COMMIT (never the PR's edited copy) against
# the working tree, and writes only a version 2 release record that deploy-gate
# evaluates. It does not write the per-session verdict the push gate reads.
RELEASE=false
POLICY_BASE=""
_SEEN_NAMES=""
_EXPLICIT_USED=false
_x_name=""
# Validation lives where the value ARRIVES, not where it is consumed. An earlier
# cut validated the name in the --run branch, so a trailing `--name ""` was never
# checked at all and its declared check silently vanished.
_x_validate_name() {
    [ -n "$1" ] || { echo "verify-and-record: name may not be empty" >&2; return 1; }
    # A name with no non-space character would be written as a passed entry the
    # gate's reader refuses (verdict_is_clean wants a NAME, #295), and verifying
    # again would write the same record.
    case "$1" in
        *[![:space:]]*) : ;;
        *) echo "verify-and-record: name may not be blank" >&2; return 1 ;;
    esac
    # A name is a KEY in the record: it is comma-split at serialization, and the
    # pair transport is read LINE-wise. A newline therefore splits one declared
    # check across two records, in one of two shapes — measured, and only the
    # second is a false clean: "a\nb" yields could_not_verify=[a] failed=[b] (a
    # CORRUPT record), while a BARE newline leaves both records nameless, so the
    # execution loop skips both, the command never runs, and the empty arrays
    # satisfied verdict_is_clean as it then was (since #295 an empty `passed` is
    # not clean; the record would still be wrong). Refuse both; do not try to
    # repair either.
    case "$1" in
        *,*|*$'\x1f'*|*$'\n'*)
            echo "verify-and-record: name may not contain ',', a newline, or US" >&2; return 1 ;;
    esac
    # NOTE the unquoted $'\x1f' operands: $'..' is NOT expanded inside double
    # quotes, so "$'\x1f'${_SEEN_NAMES}" compares against a literal dollar-quote
    # and never matches. A duplicate name yields a repeated array entry that no
    # reader can attribute back to a command.
    case $'\x1f'"${_SEEN_NAMES}" in
        *$'\x1f'"$1"$'\x1f'*) echo "verify-and-record: duplicate name '$1'" >&2; return 1 ;;
    esac
    return 0
}
while [ $# -gt 0 ]; do
    case "$1" in
        --name)
            _EXPLICIT_USED=true
            [ $# -ge 2 ] || { echo "verify-and-record: --name needs a value" >&2; exit 1; }
            # A pending name with no --run would record a check that never ran.
            [ -z "$_x_name" ] || { echo "verify-and-record: --name '${_x_name}' has no --run" >&2; exit 1; }
            _x_validate_name "$2" || exit 1
            _x_name="$2"
            _SEEN_NAMES="${_SEEN_NAMES}${2}"$'\x1f'
            shift 2 ;;
        --run)
            _EXPLICIT_USED=true
            [ $# -ge 2 ] || { echo "verify-and-record: --run needs a value" >&2; exit 1; }
            [ -n "$_x_name" ] || { echo "verify-and-record: --run without a preceding --name" >&2; exit 1; }
            # $'..' rather than $(printf '\n'): command substitution STRIPS
            # trailing newlines, so a ${2%%$(...)*} guard matches everything and
            # refuses every command. Same idiom the execution loop uses.
            case "$2" in *$'\x1f'*) echo "verify-and-record: run may not contain US" >&2; exit 1 ;; esac
            case "$2" in *$'\n'*) echo "verify-and-record: run may not span lines" >&2; exit 1 ;; esac
            # This REPLACES the old `[ -n "$2" ]`, it does not join it: `-n` was
            # always meant to answer "did the caller supply a command", and it is
            # simply the wrong test for that — a stray space passes it while
            # `eval " "` exits 0, recording PASS having executed nothing. So the
            # justification is that the empty-argument check was buggy, not that
            # we validate command content; there is no slope to slide down.
            #
            # CEILING, deliberate: "executes nothing" is strictly wider than
            # "whitespace only". Measured under bash 3.2, `eval "# npm test"` and
            # `eval ":"` both exit 0 — and a commented-out command is the LIKELIER
            # accident, a caller pasting a line they had disabled. Neither is
            # refused: rejecting `#` means parsing shell intent, and `:` may be
            # genuinely meant. A command that runs but checks nothing is the
            # caller's completeness obligation, which nothing here can adjudicate.
            case "$2" in
                *[![:space:]]*) : ;;
                *) echo "verify-and-record: run may not be empty or whitespace-only" >&2; exit 1 ;;
            esac
            EXPLICIT_PAIRS="${EXPLICIT_PAIRS}${_x_name}"$'\x1f'"$2
"
            _x_name=""; shift 2 ;;
        --release) RELEASE=true; shift ;;
        --policy-base)
            [ $# -ge 2 ] || { echo "verify-and-record: release: --policy-base needs the base commit SHA" >&2; exit 1; }
            POLICY_BASE="$2"; shift 2 ;;
        *) echo "verify-and-record: unknown argument '$1'" >&2; exit 1 ;;
    esac
done
[ -z "$_x_name" ] || { echo "verify-and-record: --name '${_x_name}' has no --run" >&2; exit 1; }

ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "verify-and-record: not a git repo" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "verify-and-record: jq required to write the verdict" >&2; exit 1; }
VY="${ROOT}/.verify.yml"

# _rel_status — the paths `git status` reports with untracked files that are not
# ignored (release mode's clean-tree rule: tracked AND non-ignored untracked, at
# start and end). Non-zero when git status itself fails, so a failed read is
# never taken for a clean tree. -z for the reason given at _WD_PATHS below.
_rel_status() {
    local raw
    raw="$(git -C "$ROOT" status --porcelain -z --untracked-files=normal 2>/dev/null | tr '\0' '\n'; exit "${PIPESTATUS[0]}")" || return 1
    printf '%s\n' "$raw" | awk '
        skip { skip = 0; next }
        NF { st = substr($0, 1, 2); if (st ~ /[RC]/) skip = 1; print substr($0, 4) }'
}
REL_VY=""
if [ "$RELEASE" = "true" ] || [ -n "$POLICY_BASE" ]; then
    _rel_fail() { echo "verify-and-record: release: $*" >&2; exit 1; }
    [ "$RELEASE" = "true" ] || _rel_fail "--policy-base is only for a release run: --release --policy-base <base tip SHA>"
    [ -n "$POLICY_BASE" ] || _rel_fail "--release needs --policy-base <the base branch tip SHA that deploy-gate printed>"
    case "$POLICY_BASE" in *[!0-9a-f]*|"") _rel_fail "--policy-base must be a full 40-character commit SHA" ;; esac
    [ "${#POLICY_BASE}" -eq 40 ] || _rel_fail "--policy-base must be a full 40-character commit SHA"
    [ "$_EXPLICIT_USED" = "true" ] && _rel_fail "explicit --name/--run commands cannot produce release evidence; the release gate is the one .verify.yml declares at the base"
    git -C "$ROOT" cat-file -e "${POLICY_BASE}^{commit}" 2>/dev/null \
        || _rel_fail "base commit ${POLICY_BASE} is not in this clone; fetch the base branch (git fetch origin <branch>) and run again"
    _rel_regular() {
        case "$(git -C "$ROOT" ls-tree "$POLICY_BASE" -- "$1" 2>/dev/null)" in
            "100644 blob"*|"100755 blob"*) return 0 ;;
        esac
        return 1
    }
    _rel_regular .verify.yml || _rel_fail ".verify.yml at the base ${POLICY_BASE} is missing or not a regular file; the release gate is the one declared there"
    _rel_regular .release-policy.yml || _rel_fail "the base ${POLICY_BASE} has no .release-policy.yml (as a regular file); release evidence is for a repository whose base declares verification.mode: local"
    REL_VY_BLOB="$(git -C "$ROOT" rev-parse --verify --quiet "${POLICY_BASE}:.verify.yml" 2>/dev/null)" || _rel_fail "could not read .verify.yml at the base ${POLICY_BASE}"
    REL_RP_BLOB="$(git -C "$ROOT" rev-parse --verify --quiet "${POLICY_BASE}:.release-policy.yml" 2>/dev/null)" || _rel_fail "could not read .release-policy.yml at the base ${POLICY_BASE}"
    git -C "$ROOT" rev-parse --verify --quiet HEAD >/dev/null 2>&1 || _rel_fail "HEAD does not resolve to a commit"
    # A base at or after HEAD makes the gate-gaming diff (merge base ... HEAD) empty,
    # which would read as clean whatever the branch did to its tests.
    git -C "$ROOT" merge-base --is-ancestor HEAD "$POLICY_BASE" 2>/dev/null \
        && _rel_fail "--policy-base ${POLICY_BASE} is HEAD or contains it; it must be the base branch tip that deploy-gate printed (its release-policy: line)"
    REL_VY="$(mktemp "${TMPDIR:-/tmp}/verify-and-record-base.XXXXXX")" || _rel_fail "could not create a temporary file"
    trap 'rm -f "${REL_VY:-}"' EXIT
    git -C "$ROOT" show "${POLICY_BASE}:.verify.yml" > "$REL_VY" 2>/dev/null || _rel_fail "could not read .verify.yml at the base ${POLICY_BASE}"
    [ "$(awk -F': *' '$1=="substrate"{print $2; exit}' "$REL_VY")" = "local" ] \
        || _rel_fail ".verify.yml at the base ${POLICY_BASE} does not declare substrate: local"
    grep -qE '^[[:space:]]*-[[:space:]]*name:' "$REL_VY" || _rel_fail ".verify.yml at the base ${POLICY_BASE} declares no command"
    # The record carries the passed/failed lists as comma-joined text, so a name with
    # a comma could never be shown to pass: refuse before the gate runs (#462).
    _REL_COMMA="$(awk '/^[[:space:]]*-[[:space:]]*name:/ { sub(/^[[:space:]]*-[[:space:]]*name:[[:space:]]*/, ""); if (index($0, ",")) { print; exit } }' "$REL_VY")"
    [ -z "$_REL_COMMA" ] || _rel_fail "the command ${_REL_COMMA} declared in .verify.yml at the base ${POLICY_BASE} has a comma in its name, which a release record cannot carry; rename it on the base branch"
    _REL_DIRTY="$(_rel_status)" || _rel_fail "git status failed, so the tree cannot be shown clean"
    [ -z "$_REL_DIRTY" ] || _rel_fail "the working tree is not clean (tracked changes, or untracked files that are not ignored): $(printf '%s' "$_REL_DIRTY" | head -10 | tr '\n' ' ')- commit or remove them, or add them to .gitignore, then run again"
    REL_STARTED="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    VY="$REL_VY"
fi

DISCOVERY="verify-yml"
if [ "$_EXPLICIT_USED" = "true" ]; then
    # A declared gate is the repo's contract and outranks anything a caller
    # passes. Allowing explicit args to win would turn this mode into a way to
    # substitute a narrower check for the declaration.
    { [ -e "$VY" ] || [ -L "$VY" ]; } && { echo "verify-and-record: .verify.yml exists — it is the declared gate; explicit --name/--run refused" >&2; exit 1; }
    [ -n "$EXPLICIT_PAIRS" ] || { echo "verify-and-record: no commands given" >&2; exit 1; }
    DISCOVERY="explicit"
else
    [ -f "$VY" ] || { echo "verify-and-record: no .verify.yml — refusing to guess the gate (see project-verification discovery ladder)" >&2; exit 1; }
fi

if [ "$DISCOVERY" = "verify-yml" ]; then
    SUBSTRATE="$(awk -F': *' '$1=="substrate"{print $2; exit}' "$VY")"
    [ "$SUBSTRATE" = "local" ] || { echo "verify-and-record: unsupported substrate '${SUBSTRATE:-none}' — only 'local' runs here" >&2; exit 1; }
fi

# Parse "- name: X" / "run: CMD" pairs. A declared name whose run: is missing
# (typo'd key) is emitted with an EMPTY run so the loop records it in
# could_not_verify[] — a declared-but-never-run check must never silently
# vanish from the verdict (that would under-gate toward a false clean).
if [ "$DISCOVERY" = "explicit" ]; then
    PAIRS="$EXPLICIT_PAIRS"
else
PAIRS="$(awk '
    /^[[:space:]]*-[[:space:]]*name:/ {
        if (n != "") printf "%s\x1f\n", n
        sub(/^[[:space:]]*-[[:space:]]*name:[[:space:]]*/,""); n=$0; next
    }
    /^[[:space:]]*run:/ { sub(/^[[:space:]]*run:[[:space:]]*/,""); if (n != "") { printf "%s\x1f%s\n", n, $0; n="" } }
    END { if (n != "") printf "%s\x1f\n", n }
' "$VY")"
fi
if [ -z "$PAIRS" ]; then
    if [ "$DISCOVERY" = "explicit" ]; then
        echo "verify-and-record: no commands given" >&2
    else
        echo "verify-and-record: no commands declared in .verify.yml" >&2
    fi
    exit 1
fi

# Capture the session token BEFORE running the gate (issue #122). This repo's
# suite runs ~16 minutes (measured 943s at c2ae84f); a concurrent session prompting in that window rebinds
# the shared last-writer-wins singleton (~/.claude/.skill-session-token), and a
# post-run read would bind the verdict to the SIBLING's token — the writer would
# then measure PASS but the push gate, reading the own-token file, would still
# deny.
#
# Precedence, highest first:
#   1. SKILL_SESSION_TOKEN — the explicit override contract (issue #122; e.g.
#      the invoking skill's hook-payload token, per #51 payload-first).
#   2. THIS conversation's own token, derived from CLAUDE_CODE_SESSION_ID and
#      trusted only when a transcript for it exists (issue #156, shared with
#      phase_attest via session-token.sh). Capturing the singleton alone was
#      not enough: it is last-writer-wins ACROSS sessions, so a concurrent
#      session stamping it before this run binds the verdict to a FOREIGN
#      token. The push gate then finds nothing under its own token and can only
#      be rescued by the cross-token bridge, which is EXACT-HEAD only — so the
#      own-token ancestor acceptance that routing-governance relies on is
#      silently lost, and one further commit turns a designed accept into a
#      deny (measured live during PR #154: the singleton rotated through three
#      foreign sessions in one conversation).
#   3. The singleton — unchanged pre-fix behaviour, and the degradation path
#      when the lib is unavailable or the session id is stale/unsafe/absent.
TOKEN="${SKILL_SESSION_TOKEN:-}"
if [ -z "$TOKEN" ] && [ -f "${PLUGIN_ROOT}/hooks/lib/session-token.sh" ]; then
    # shellcheck source=../hooks/lib/session-token.sh
    . "${PLUGIN_ROOT}/hooks/lib/session-token.sh" 2>/dev/null || true
    command -v resolve_own_session_token >/dev/null 2>&1 && TOKEN="$(resolve_own_session_token)"
fi
[ -n "$TOKEN" ] || TOKEN="$(cat "${HOME}/.claude/.skill-session-token" 2>/dev/null || echo default)"

# Capture the commit under test BEFORE the gate loop (issue #181) — same window
# and same hazard as the token above. This repo's suite runs 10+ minutes and
# running it in the background while continuing to work is the normal pattern,
# so a post-run read silently adopts any commit made meanwhile: the verdict then
# names a tree no gate ever executed against, and verdict.sh's HEAD-or-ancestor
# acceptance treats that commit as covered. Observed live while shipping #180.
# sha was the ONE field in this record measured at a different time from
# everything it describes.
# --verify --quiet (#430): a bare `rev-parse HEAD` prints the word HEAD on stdout
# before failing when HEAD does not resolve (no commits yet, or an unborn
# branch), so the fallback APPENDED and the recorded sha was
# "HEAD<newline>unknown".
SHA_BEFORE="$(git -C "$ROOT" rev-parse --verify --quiet HEAD 2>/dev/null || echo unknown)"

# worktree_dirty — ADVISORY ONLY, never deny-wired. A clean sha on a dirty tree
# has the same "tested something else" problem and the record should say so, but
# verifying uncommitted work and committing afterwards is a supported workflow;
# promoting it to could_not_verify[] would false-block routine pushes. Tracked
# modifications only: gate commands routinely leave untracked build/test
# artifacts, which would make this near-constantly true and the signal worthless.
# The BOOLEAN is not enough for the reader (#274). "Measured on a dirty tree"
# is only actionable if the advisory can name WHICH paths were uncommitted at
# measurement time — otherwise the reader is told to distrust a verdict with no
# way to judge whether the difference mattered. Captured at gate START, the same
# instant as the sha, so the record describes one moment and not three.
# Bounded: a large dirty tree would otherwise put an unbounded list into a state
# file the guard reads on every push. The count is recorded separately so a
# truncated list never reads as the whole list.
# `-z`, not plain --porcelain. Without it git applies C-STYLE QUOTING to any
# path that is not plain ASCII: measured, a dirty tree of seven files recorded
# "back\\slash.txt", "quote\"name.txt" and "unicode-\303\274.txt" — the last
# one octal-escaped past recognition. The advisory exists so a reader can judge
# whether the uncommitted paths matter to what they are pushing, and a name
# they cannot match against the one they know does not serve that.
#
# `-z` also renders a rename as two records (new path, then old) instead of one
# "old -> new" line, so the count is entries and not a path pair masquerading
# as one path. The awk skips the second record of an R/C entry.
#
# Ceiling, stated rather than hidden: `tr` splits on NUL, so a path containing
# a literal newline is reported as two entries. That OVER-reports, which for an
# advisory is the safe direction, and no other representation survives bash 3.2
# without a NUL-capable read.
_WD_PATHS="$(git -C "$ROOT" status --porcelain -z --untracked-files=no 2>/dev/null \
    | tr '\0' '\n' \
    | awk '
        skip { skip = 0; next }
        {
            st = substr($0, 1, 2)
            if (st ~ /[RC]/) skip = 1
            print substr($0, 4)
        }')"
if [ -n "${_WD_PATHS}" ]; then
    WORKTREE_DIRTY=true
else
    WORKTREE_DIRTY=false
fi
WORKTREE_DIRTY_COUNT="$(printf '%s' "${_WD_PATHS}" | grep -c . || :)"
_WD_PATHS_CAPPED="$(printf '%s\n' "${_WD_PATHS}" | head -20)"

PASSED=""; FAILED=""; CNV=""; CMDS=""
LOG="$(mktemp "${TMPDIR:-/tmp}/verify-and-record.XXXXXX")" || exit 1
trap 'rm -f "$LOG" "${REL_VY:-}"' EXIT

# Note: fail_fast in .verify.yml is deliberately unhonored — every command
# runs and is recorded, so a later failure is never hidden by an earlier one.
# 127 detection catches a missing top-level command; a missing command inside
# a pipeline is masked by the shell (no pipefail), same as CI/manual runs.
while IFS=$'\x1f' read -r name run; do
    [ -n "$name" ] || continue
    if [ -z "$run" ]; then
        CNV="${CNV}${CNV:+,}${name}"; echo "gate ${name}: NO run: DECLARED (could not verify)"
        continue
    fi
    CMDS="${CMDS}${CMDS:+ && }${run}"
    # stdin nulled: suites block on a socket-inherited stdin (repo gotcha).
    # set +u: the gate command runs as it would in CI/manual shells — the
    # script's own strictness must not fail a command that tolerates unset
    # optional env vars.
    ( cd "$ROOT" && set +u && eval "$run" ) </dev/null >>"$LOG" 2>&1
    rc=$?
    if [ "$rc" -eq 0 ]; then
        PASSED="${PASSED}${PASSED:+,}${name}";  echo "gate ${name}: PASS (exit 0)"
    elif [ "$rc" -eq 127 ]; then
        CNV="${CNV}${CNV:+,}${name}";           echo "gate ${name}: COULD NOT RUN (exit 127)"
    else
        FAILED="${FAILED}${FAILED:+,}${name}";  echo "gate ${name}: FAIL (exit ${rc})"
    fi
done <<EOF
$PAIRS
EOF

# Gate-gaming check: checker resolved from the PLUGIN root (target repos
# don't vendor it); diff base resolved via the guard's own _routing_base
# (verdict.sh) — MAINLINE-first, never the branch's own upstream first (an
# @{u}-first base collapses to ~HEAD on a pushed branch and under-scopes the
# check). Until #374 that was true only where origin/HEAD was set: without it
# the upstream outranked `main`. Now the upstream is the last candidate, so the
# collapse remains only in a repo with none of the mainline names (#295 F16,
# open for that case). Anything unresolvable — lib missing, no mainline ref, git diff
# itself failing — is unverified, never assumed clean; only a diff that was
# actually COMPUTED (even if empty) reaches the checker.
GG_STATUS="unverified"
GGC="${PLUGIN_ROOT}/skills/project-verification/scripts/gate-gaming-check.sh"
BASE=""
if [ -f "${PLUGIN_ROOT}/hooks/lib/verdict.sh" ]; then
    # shellcheck source=/dev/null
    . "${PLUGIN_ROOT}/hooks/lib/verdict.sh" 2>/dev/null || true
    command -v _routing_base >/dev/null 2>&1 && BASE="$(_routing_base "$ROOT" 2>/dev/null)" || BASE=""
fi
# A release run is measured against the policy base it names, not the mainline guess.
if [ "$RELEASE" = "true" ]; then
    BASE="$(git -C "$ROOT" merge-base "$POLICY_BASE" HEAD 2>/dev/null)" || BASE=""
fi

# WHICH files the checker is shown (#332). The checker is a text match, so it
# reports a skip marker wherever one is written — including inside a string in
# an evidence bundle under docs/, or in the prose of a spec. The name glob below
# selects all of those ('*spec*' alone matches every file under openspec/), and
# because `suspect` fails verdict_is_clean, one such line denied every agent
# push of a routing branch with a remedy that could never succeed.
#
# A repository may therefore DECLARE the paths its gate actually runs:
#
#     gate_gaming_paths:
#       - tests/
#
# Four rules, each of which closes a way the declaration could weaken the check:
#
# 1. It is read from the MERGE-BASE, never from the branch or the working tree,
#    so editing it on a branch does not change what that branch is judged by.
#    This holds against a FIXED base and no further: the base is resolved from
#    local refs (_routing_base), and whoever can move those can choose the base.
#    That was already true of the diff itself.
# 2. A branch that CHANGES the declaration cannot read clean: a `clean` result
#    becomes `suspect` (an unverified one stays unverified), unless every path
#    declared at the base is still declared. Without this, narrowing the scope
#    in one change and skipping tests in the next would read clean twice.
#    Adding a first declaration counts as a change: it replaces the name glob.
#    The exempt case is recorded as "widened", which means only that no base
#    path was lost — a reorder or a dropped duplicate gets the same label.
# 3. A declaration at the base that cannot be applied leaves the check
#    UNVERIFIED. It does not fall back to the name glob: the glob can be
#    NARROWER than what was declared (a declared `checks/validate.sh` has no
#    "test" in its path), so falling back would read clean over a file the
#    repository asked to have checked.
# 4. `.verify.yml` itself is always in scope, declared or not.
#
# Limit, stated rather than hidden: a declaration is a claim that these paths
# cover what the gate runs. Nothing here can check that claim. A marker in a
# test file outside the declared paths is not seen — including a NEW file a
# branch adds elsewhere and calls from an existing test.
#
# Prints "none" (no declaration), "bad <reason>", or "ok" followed by one path
# per line. Reads a .verify.yml on stdin. Entries are plain unquoted paths or
# globs; pathspec magic (a leading ':'), absolute paths and '..' are refused.
# It recognises this one key and its list. It is not a YAML validator.
_gg_declared_scope() {
    awk '
        { sub(/\r$/, "") }
        /^gate_gaming_paths:/ {
            if (seen) bad = "declared more than once"
            seen = 1; inlist = 1
            rest = $0; sub(/^gate_gaming_paths:[ \t]*/, "", rest)
            if (rest != "" && rest !~ /^#/ && bad == "") bad = "only a block list is supported"
            next
        }
        inlist && /^[ \t]*(#.*)?$/ { next }
        inlist && /^[ \t]+-[ \t]+[^ \t]/ {
            p = $0; sub(/^[ \t]+-[ \t]+/, "", p); sub(/[ \t]+$/, "", p)
            if (p !~ "^[A-Za-z0-9._/*-]+$" || p ~ "^[-/]" || p ~ "(^|/)[.][.](/|$)") {
                if (bad == "") bad = "unsupported entry: " p
            } else paths[++n] = p
            next
        }
        inlist && /^[ \t]/ { if (bad == "") bad = "malformed list"; next }
        inlist { inlist = 0 }
        END {
            if (!seen) { print "none"; exit }
            if (bad == "" && n == 0) bad = "no entries"
            if (bad != "") { print "bad " bad; exit }
            print "ok"
            for (i = 1; i <= n; i++) print paths[i]
        }
    '
}
# _gg_scope_at <rev> — the declaration as <rev> carries it, each entry checked
# against <rev>'s OWN tree. Same three outputs as the parser.
# A .verify.yml that is not a regular file at <rev> declares nothing: `git show`
# of a symlink prints the link's TARGET TEXT, and that text must never be read
# as a declaration.
# An entry that matches no file is refused: honoured, it would leave the
# checker reading `.verify.yml` alone and reporting clean for every change.
_gg_scope_at() {
    local rev="$1" decl empty p
    case "$(git -C "$ROOT" ls-tree "$rev" -- .verify.yml 2>/dev/null)" in
        "100644 blob"*|"100755 blob"*) ;;
        *) echo "none"; return 0 ;;
    esac
    decl="$(git -C "$ROOT" show "${rev}:.verify.yml" 2>/dev/null | _gg_declared_scope)"
    case "$decl" in
        ok*) ;;
        "") echo "bad the declaration could not be parsed"; return 0 ;;
        *) printf '%s\n' "$decl"; return 0 ;;
    esac
    # The empty tree: diffing it against <rev> lists <rev>'s files under ordinary
    # pathspec rules, which is how each entry is used when the diff is taken.
    empty="$(git -C "$ROOT" hash-object -t tree /dev/null 2>/dev/null)"
    [ -n "$empty" ] || { echo "bad the tree could not be listed"; return 0; }
    while IFS= read -r p; do
        [ -n "$p" ] || continue
        if [ -z "$(git -C "$ROOT" diff --name-only "$empty" "$rev" -- "$p" 2>/dev/null | head -1)" ]; then
            echo "bad matches no file: ${p}"; return 0
        fi
    done <<EOF
$(printf '%s\n' "$decl" | sed 1d)
EOF
    printf '%s\n' "$decl"
}
# "unverified" until a scope is actually applied: a check that did not run had
# no scope, and recording the default for it would describe a diff nobody read.
GG_SCOPE="unverified"
GG_SCOPE_CHANGE="none"
GG_PATHS_REC=""
GG_PATHS=("*test*" "*spec*" ".verify.yml")
# What the checker flagged, for the reader of a `suspect` verdict. Without it the only
# thing a later deny can say is "not clean", and the one remedy on offer (run it again)
# cannot work: the check re-reads the same diff. At most ten lines of 200 characters, with
# control characters removed; the full output is printed below when the check runs.
GG_HITS=""
if [ -n "$BASE" ] && [ -f "$GGC" ]; then
    _gg_base="$(_gg_scope_at "$BASE")"
    _gg_head="$(_gg_scope_at HEAD)"
    _gg_run=true
    case "$_gg_base" in
        ok*)
            _gg_paths=()
            while IFS= read -r _p; do
                [ -n "$_p" ] || continue
                _gg_paths+=("$_p")
            done <<EOF
$(printf '%s\n' "$_gg_base" | sed 1d)
EOF
            if [ "${#_gg_paths[@]}" -gt 0 ]; then
                GG_PATHS=("${_gg_paths[@]}" ".verify.yml")
                GG_SCOPE="declared"
                echo "gate-gaming scope: gate_gaming_paths as declared at the base ${BASE}"
            else
                GG_SCOPE="unusable"; _gg_run=false
                echo "gate-gaming scope: UNUSABLE — gate_gaming_paths at the base ${BASE} listed no path. The check did not run."
            fi
            ;;
        bad*)
            GG_SCOPE="unusable"; _gg_run=false
            echo "gate-gaming scope: UNUSABLE — gate_gaming_paths at the base ${BASE} cannot be applied (${_gg_base#bad }). The check did not run; the declaration has to be fixed on the mainline."
            ;;
        *)
            GG_SCOPE="default"
            echo "gate-gaming scope: the default name glob (no gate_gaming_paths at the base)"
            ;;
    esac
    if [ "$_gg_run" = "true" ]; then
        GG_PATHS_REC="$(printf '%s\n' "${GG_PATHS[@]}")"
        # Canonical a/-b/ prefixes pinned: the checker's file tracker parses diff
        # headers, and a user diff.mnemonicPrefix/noprefix gitconfig would change
        # them per-machine (the checker also tolerates variant prefixes — belt AND
        # suspenders, this is gate evidence).
        if DIFF="$(git -C "$ROOT" -c diff.mnemonicPrefix=false -c diff.noprefix=false diff "$BASE"...HEAD -- "${GG_PATHS[@]}" 2>/dev/null)"; then
            GG="$(printf '%s' "$DIFF" | bash "$GGC" 2>/dev/null)"
            case "$GG" in clean) GG_STATUS="clean" ;; suspect*) GG_STATUS="suspect" ;; esac
            if [ "$GG_STATUS" = "suspect" ]; then
                GG_HITS="$(printf '%s\n' "$GG" | sed -n 's/^> //p' | tr -d '\000-\010\013-\037' | cut -c1-200 | head -10)"
                echo "gate-gaming: SUSPECT. Flagged in this branch's diff (re-running cannot clear it; the diff has to change):"
                printf '%s\n' "$GG" | sed -n 's/^> /  /p' | tr -d '\000-\010\013-\037' | cut -c1-200
            fi
        fi
    fi
    # Rule 2: the declaration as COMMITTED on this branch against the base's.
    # What is compared is the validated LIST of entries (not the files they
    # match), each side validated against its own tree — so a branch that keeps
    # the text but deletes every file behind an entry also counts as a change.
    if [ "$_gg_head" != "$_gg_base" ]; then
        GG_SCOPE_CHANGE="changed"
        case "$_gg_base" in ok*)
            case "$_gg_head" in ok*)
                _gg_lost=""
                while IFS= read -r _p; do
                    [ -n "$_p" ] || continue
                    printf '%s\n' "$_gg_head" | sed 1d | grep -qxF -- "$_p" || _gg_lost="${_gg_lost}${_gg_lost:+ }${_p}"
                done <<EOF
$(printf '%s\n' "$_gg_base" | sed 1d)
EOF
                [ -n "$_gg_lost" ] || GG_SCOPE_CHANGE="widened"
            ;; esac
        ;; esac
        if [ "$GG_SCOPE_CHANGE" = "changed" ]; then
            echo "gate-gaming: this branch changes gate_gaming_paths (base: $(printf '%s' "$_gg_base" | tr '\n' ' '); branch: $(printf '%s' "$_gg_head" | tr '\n' ' ')). That changes what later branches are checked against, so it is recorded as suspect; a person has to review it."
            [ "$GG_STATUS" = "clean" ] && GG_STATUS="suspect"
            GG_HITS="${GG_HITS}${GG_HITS:+
}this branch changes gate_gaming_paths in .verify.yml (the declaration of which paths this check reads)"
        else
            echo "gate-gaming: this branch adds paths to gate_gaming_paths and removes none."
        fi
    fi
fi
[ "$GG_STATUS" = "unverified" ] && CNV="${CNV}${CNV:+,}gate-gaming-check"

# A commit landing while the gate ran means the run covers NO single commit, so
# neither sha is honest — record it as unverifiable rather than picking one
# (issue #181). Same fail-toward-not-clean posture as an unrunnable gate-gaming
# check: verdict_is_clean requires could_not_verify[] empty, so a straddled run
# stops satisfying routing-governance instead of silently claiming a result for
# an untested tree. The recorded sha stays the PRE-gate one — the commit whose
# tree the gate actually began measuring.
#
# HEAD-sha-only by design: a status-based straddle predicate would fire on every
# gate that writes a build artifact, converting a rare true signal into noise.
SHA="$SHA_BEFORE"
SHA_AFTER="$(git -C "$ROOT" rev-parse --verify --quiet HEAD 2>/dev/null || echo unknown)"
if [ "$SHA_BEFORE" != "$SHA_AFTER" ]; then
    CNV="${CNV}${CNV:+,}gate-run-straddled-commit"
    echo "gate run STRADDLED a commit: ${SHA_BEFORE} -> ${SHA_AFTER} — the run covers no single commit (recorded as could-not-verify; re-run against the settled HEAD)"
fi
TS="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
EXCERPT="$(tail -c 600 "$LOG" 2>/dev/null | tr -d '\000-\010\013-\037' | tr '\n' ' ')"
OUT="${HOME}/.claude/.skill-project-verified-${TOKEN}"

# test_delta (advisory): does a material source change carry a test change?
# docs = docs/**, openspec/**, *.md; test files = TOP-LEVEL tests/<name>.sh only
# (a case glob like tests/*.sh crosses '/', so nested fixtures such as
# tests/fixtures/routing/mock.sh would wrongly count as "the test" — the
# tests/*/* arm below is checked FIRST and swallows anything nested).
#
# Diff range: the branch's mainline base, NOT HEAD~1 alone (a single-commit
# window undercounts a multi-commit feature branch). Reuse the mainline
# merge-base ($BASE) the gate-gaming check already computed above when
# available; otherwise re-derive it directly; otherwise HEAD~1; otherwise
# the root commit's own file list.
_TD_BASE="$BASE"
[ -n "$_TD_BASE" ] || _TD_BASE="$(git -C "$ROOT" merge-base origin/main HEAD 2>/dev/null)"
[ -n "$_TD_BASE" ] || _TD_BASE="$(git -C "$ROOT" merge-base main HEAD 2>/dev/null)"
# --verify --quiet for the reason given at SHA_BEFORE: without it a root commit
# yields the text "HEAD~1" and the fallback below never runs (#430).
[ -n "$_TD_BASE" ] || _TD_BASE="$(git -C "$ROOT" rev-parse --verify --quiet HEAD~1 2>/dev/null)"
if [ -n "$_TD_BASE" ]; then
    _TD_FILES="$(git -C "$ROOT" diff --name-only "$_TD_BASE"..HEAD 2>/dev/null)"
else
    _TD_FILES="$(git -C "$ROOT" show --name-only --format= HEAD 2>/dev/null)"
fi
_TD_SRC=0; _TD_TEST=0
while IFS= read -r _f; do
    [ -n "$_f" ] || continue
    case "$_f" in
        docs/*|openspec/*|*.md) continue ;;              # docs: ignored
        tests/*/*) continue ;;                            # nested test scaffolding: ignored (neither material nor test)
        tests/*.sh) _TD_TEST=1; continue ;;                # top-level test file: TEST change
        tests/*) continue ;;                               # other tests/ direct children: ignored, never material
        *) _TD_SRC=1 ;;                                    # everything else non-docs: MATERIAL SOURCE
    esac
done <<EOF
$_TD_FILES
EOF
if [ "$_TD_SRC" -eq 0 ]; then TEST_DELTA="n/a"
elif [ "$_TD_TEST" -eq 1 ]; then TEST_DELTA="covered"
else TEST_DELTA="missing"; fi

if [ "$RELEASE" = "true" ]; then
    # The record deploy-gate reads, keyed by the candidate commit. Whether it is
    # eligible is decided there; this records what was measured.
    if _REL_END="$(_rel_status)"; then
        if [ -z "$_REL_END" ]; then _REL_CLEAN_END=true; else _REL_CLEAN_END=false; fi
    else
        _REL_CLEAN_END=false; _REL_END="(git status failed at the end of the run)"
    fi
    _REL_DECL="$(printf '%s\n' "$PAIRS" | awk -F'\037' '$1 != "" { print $1 }')"
    REL_OUT="${HOME}/.claude/.skill-release-evidence-${SHA_BEFORE}.json"
    jq -n --arg cand "$SHA_BEFORE" --arg after "$SHA_AFTER" --arg base "$POLICY_BASE" \
          --arg vyb "$REL_VY_BLOB" --arg rpb "$REL_RP_BLOB" --arg decl "$_REL_DECL" \
          --arg p "$PASSED" --arg f "$FAILED" --arg c "$CNV" --arg gg "$GG_STATUS" \
          --arg ce "$_REL_CLEAN_END" --arg dp "$(printf '%s\n' "$_REL_END" | head -20)" \
          --arg st "$REL_STARTED" --arg fin "$TS" '
      def csv($s): if $s == "" then [] else ($s | split(",")) end;
      def lines($s): [$s | split("\n")[] | select(. != "")];
      {schema_version: 2, purpose: "release", writer: "verify-and-record.sh",
       coverage: "full_declared_gate", discovery_source: "verify-yml", substrate: "local",
       candidate_sha: $cand, head_after: $after, policy_base_sha: $base,
       verify_yml_blob: $vyb, release_policy_blob: $rpb,
       declared: lines($decl), passed: csv($p), failed: csv($f), could_not_verify: csv($c),
       gate_gaming_status: $gg,
       tree_clean_start: true, tree_clean_end: ($ce == "true"), dirty_end_paths: lines($dp),
       started_at: $st, finished_at: $fin}
    ' > "${REL_OUT}.tmp.$$" || { rm -f "${REL_OUT}.tmp.$$"; echo "verify-and-record: release record write failed" >&2; exit 1; }
    mv "${REL_OUT}.tmp.$$" "$REL_OUT" || { rm -f "${REL_OUT}.tmp.$$"; echo "verify-and-record: release record write failed" >&2; exit 1; }
    echo "release record written: ${REL_OUT}"
    jq -c '{declared,passed,failed,could_not_verify,gate_gaming_status,tree_clean_end,candidate_sha,policy_base_sha}' "$REL_OUT"
    exit 0
fi

jq -n --arg sha "$SHA" --arg ts "$TS" --arg ex "$EXCERPT" --arg cmd "$CMDS" --arg disc "$DISCOVERY" \
      --arg p "$PASSED" --arg f "$FAILED" --arg c "$CNV" --arg gg "$GG_STATUS" --arg td "$TEST_DELTA" \
      --arg wd "$WORKTREE_DIRTY" --arg wdp "$_WD_PATHS_CAPPED" --arg wdn "$WORKTREE_DIRTY_COUNT" \
      --arg ggs "$GG_SCOPE" --arg ggp "$GG_PATHS_REC" --arg ggc "$GG_SCOPE_CHANGE" --arg ggh "$GG_HITS" '
  def csv($s): if $s == "" then [] else ($s | split(",")) end;
  def lines($s): [$s | split("\n")[] | select(. != "")];
  {substrate:"local", discovery_source:$disc,
   passed:csv($p), failed:csv($f), could_not_verify:csv($c),
   gate_gaming_status:$gg, gate_gaming_scope:$ggs, gate_gaming_paths:lines($ggp),
   gate_gaming_scope_change:$ggc, gate_gaming_hits:lines($ggh),
   coverage_adequacy_status:"unverified",
   test_delta:$td, worktree_dirty:($wd == "true"),
   dirty_paths:lines($wdp), dirty_path_count:($wdn | tonumber? // 0),
   sha:$sha, command:$cmd, output_excerpt:$ex, ts:$ts,
   writer:"verify-and-record.sh"}
' > "${OUT}.tmp.$$" || { rm -f "${OUT}.tmp.$$"; echo "verify-and-record: verdict write failed" >&2; exit 1; }
mv "${OUT}.tmp.$$" "$OUT" || { rm -f "${OUT}.tmp.$$"; echo "verify-and-record: verdict write failed" >&2; exit 1; }

echo "verdict written: $OUT"
jq -c '{passed,failed,could_not_verify,gate_gaming_status,test_delta,worktree_dirty,sha}' "$OUT"

# Name the receipt command, LAST, and only when it would render: the reader
# refuses a dirty-tree verdict and one whose sha is not HEAD (a straddled run),
# and a named command that refuses is a remedy nobody can use. A failing verdict
# on a clean tree is named too; its receipt is headed FAIL. Single-quoted with
# ' escaped, because this line is pasted and a plugin path is not ours to trust
# (.claude/rules/remedy-reachability.md).
# The sha test also covers a repo with no commits, where both reads are the same
# non-sha text and compare equal.
_RCPT_SHA_OK=false
case "$SHA_BEFORE" in ''|*[!0-9a-f]*) : ;; *) [ "${#SHA_BEFORE}" -ge 40 ] && _RCPT_SHA_OK=true ;; esac
if [ "$WORKTREE_DIRTY" != "true" ] && [ "$_RCPT_SHA_OK" = "true" ] && [ "$SHA_BEFORE" = "$SHA_AFTER" ] \
   && [ -f "${PLUGIN_ROOT}/scripts/verify-receipt.sh" ]; then
    _RCPT_Q="$(printf '%s' "${PLUGIN_ROOT}/scripts/verify-receipt.sh" | sed "s/'/'\\\\''/g")"
    printf "receipt for a PR description: bash '%s'\n" "$_RCPT_Q"
fi

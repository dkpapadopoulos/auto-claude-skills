#!/usr/bin/env bash
# test-deploy-gate-checks.sh — behaviour of skills/deploy-gate/scripts/reported-checks.sh
# (#462, first slice).
#
# The defect this pins: deploy-gate's CI check fell back from `gh pr checks` to
# `gh run list --limit 1`, the newest Actions run in the whole repository, so a
# failed, pending, absent or unreadable PR result all printed "success" whenever
# an unrelated run was green. The stub below answers `gh run list` with success in
# EVERY case and logs every call, so a helper that consults it, or that lets it
# decide, fails here.
#
# Fixtures: pr-461.json (all pass), pr-426.json (one failure) and pr-212.json (no
# checks) are real `gh pr view <n> --json number,headRefOid,statusCheckRollup`
# output from this repository, captured with gh 2.106.0. The StatusContext shape
# was taken from real public-repo rollups. Every other fixture is SYNTHESIZED
# (pending, legacy statuses, skipped/neutral, unrecognised values, query errors):
# those states could not be captured on demand.
set -u
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
. "${SCRIPT_DIR}/test-helpers.sh"
echo "=== test-deploy-gate-checks.sh ==="

HELPER="${PROJECT_ROOT}/skills/deploy-gate/scripts/reported-checks.sh"
FIX="${SCRIPT_DIR}/fixtures/deploy-gate"

assert_file_exists "helper exists" "$HELPER"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/acs-deploy-gate.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
STUB="${WORK}/bin"
mkdir -p "$STUB"
LOG="${WORK}/gh-calls.log"

# The stub: `pr view` replays $STUB_FIXTURE (or fails with $STUB_RC/$STUB_ERR);
# `run list` always claims a green run. Every invocation is logged.
cat > "${STUB}/gh" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$STUB_LOG"
case "$1 $2" in
    "pr view")
        if [ "${STUB_RC:-0}" != "0" ]; then
            printf '%s\n' "${STUB_ERR:-}" >&2
            exit "$STUB_RC"
        fi
        cat "$STUB_FIXTURE"
        exit 0 ;;
    "run list")
        echo success
        exit 0 ;;
esac
echo "stub gh: unexpected call: $*" >&2
exit 99
EOF
chmod +x "${STUB}/gh"

# The helper's contract is bash 3.2 (`#!/bin/bash` on macOS); a `bash` resolved
# through PATH may be a newer Homebrew bash that never exercises it.
BASH_BIN=/bin/bash
[ -x "$BASH_BIN" ] || BASH_BIN="$(command -v bash)"

# _run <fixture-or-empty> [helper args...] — sets OUT and RC.
_run() {
    local fx="$1"; shift
    : > "$LOG"
    OUT="$(STUB_LOG="$LOG" STUB_FIXTURE="$fx" STUB_RC="${STUB_RC:-0}" STUB_ERR="${STUB_ERR:-}" \
           PATH="${STUB}:${PATH}" \
           "$BASH_BIN" "$HELPER" "$@" < /dev/null 2>/dev/null)"
    RC=$?
}
_first() { printf '%s\n' "$OUT" | head -1; }
_no_run_list() {
    if grep -q '^run ' "$LOG"; then
        _record_fail "$1: never consults a repository-wide run" "gh calls: $(tr '\n' ';' < "$LOG")"
    else
        _record_pass "$1: never consults a repository-wide run"
    fi
}

# --- green control (real) ----------------------------------------------------
_run "${FIX}/pr-461.json" 461
assert_equals "pass: exit 0"                 "0" "$RC"
assert_equals "pass: result line"            "result: passed" "$(_first)"
assert_contains "pass: head sha from the same response" \
    "head: 335239fbc10b62eb697842871ebd9a14525e68c8" "$OUT"
assert_contains "pass: labelled as reported checks, not readiness" \
    "reported PR checks passed" "$OUT"
assert_contains "pass: surface names what was not evaluated" \
    "required checks" "$OUT"
assert_contains "pass: lists each check" "check: passed CheckRun Done Gates / Done Gates" "$OUT"
assert_equals "pass: queried the named PR" "pr view 461 --json number,headRefOid,statusCheckRollup" "$(head -1 "$LOG")"
_no_run_list "pass"

# --- the four false-green cases -----------------------------------------------
# 1. failed (real): one failing check among green ones, while run list says success.
_run "${FIX}/pr-426.json" 426
assert_equals "failed: exit 1"               "1" "$RC"
assert_equals "failed: result line"          "result: failed" "$(_first)"
assert_contains "failed: names the failing check" \
    "check: failed CheckRun Claude Plugin Review / review" "$OUT"
_no_run_list "failed"

# 2. pending (synthesized)
_run "${FIX}/pending.json" 7
assert_equals "pending: exit 1"              "1" "$RC"
assert_equals "pending: result line"         "result: pending" "$(_first)"
assert_contains "pending: names the running check" "check: pending CheckRun CI / tests" "$OUT"
_no_run_list "pending"

# 3. absent (real): no checks reported is its own result, not success.
_run "${FIX}/pr-212.json" 212
assert_equals "absent: exit 2"               "2" "$RC"
assert_equals "absent: result line"          "result: absent" "$(_first)"
_no_run_list "absent"

# 4. unavailable: auth failure.
STUB_RC=4 STUB_ERR="HTTP 401: Bad credentials (https://api.github.com/graphql)" \
    _run "" 7
assert_equals "auth failure: exit 3"         "3" "$RC"
assert_equals "auth failure: result line"    "result: unavailable" "$(_first)"
assert_contains "auth failure: keeps gh's reason" "HTTP 401: Bad credentials" "$OUT"
_no_run_list "auth failure"

# gh's stderr can carry a branch name: the reason line is stripped like a check
# name, so a bidi override in it cannot reorder what a person reads.
STUB_RC=1 STUB_ERR="no pull requests found for branch \"a$(printf '\342\200\256')b\"" _run ""
assert_equals "reason: still unavailable"    "result: unavailable" "$(_first)"
assert_contains "reason: text survives"      "no pull requests found for branch \"ab\"" "$OUT"
assert_equals "reason: U+202E removed" "0" \
    "$(printf '%s' "$OUT" | LC_ALL=C grep -c "$(printf '\342\200\256')")"

# No PR for the branch is a failed query, not absence: it must never open the
# local-evidence path, which keys on `absent` only.
STUB_RC=1 STUB_ERR="no pull requests found for branch \"feat\"" _run ""
assert_equals "no PR: exit 3"                "3" "$RC"
assert_equals "no PR: result line"           "result: unavailable" "$(_first)"
assert_contains "no PR: keeps gh's reason"   "no pull requests found" "$OUT"
assert_equals "no PR: current-branch query"  "pr view --json number,headRefOid,statusCheckRollup" "$(head -1 "$LOG")"

# --- classification --------------------------------------------------------------
_run "${FIX}/cancelled.json" 7
assert_equals "cancelled blocks as failed"   "result: failed" "$(_first)"

_run "${FIX}/status-context-failed.json" 7
assert_equals "legacy status ERROR: failed"  "result: failed" "$(_first)"
assert_contains "legacy status is listed by context" "check: failed StatusContext ci/jenkins" "$OUT"

_run "${FIX}/status-context-expected.json" 7
assert_equals "legacy status EXPECTED: pending" "result: pending" "$(_first)"

_run "${FIX}/skipped-neutral.json" 7
assert_equals "skipped/neutral: exit 0"      "0" "$RC"
assert_equals "skipped/neutral: passed"      "result: passed" "$(_first)"
assert_contains "skipped is listed by name"  "check: skipped CheckRun CI / docs-only" "$OUT"
assert_contains "neutral is listed by name"  "check: neutral CheckRun CI / advisory-lint" "$OUT"

# Every reported check skipped or neutral: nothing ran, so it must not read as a
# pass. CI is configured, so it is not `absent` either (absent alone may open the
# local-evidence path).
_run "${FIX}/all-skipped.json" 7
assert_equals "all skipped: exit 1"          "1" "$RC"
assert_equals "all skipped: result line"     "result: skipped" "$(_first)"
assert_not_contains "all skipped: not labelled as passed" "reported PR checks passed" "$OUT"

# Table-driven over GitHub's enums (CheckConclusionState, CheckStatusState and
# StatusState, as the GraphQL schema listed them on 2026-12-03): every blocking
# value must block. Moving one into the skipped/neutral branch would otherwise go
# unnoticed. A glob-free `for` over literal words runs in this shell, so the
# verdicts it records are counted.
_one_run() {  # <__typename> <status-or-state> [conclusion] — writes ${WORK}/one.json
    if [ "$1" = "StatusContext" ]; then
        jq -n --arg s "$2" '{headRefOid:"4f2c1a90e5b7d3c6a8f1e2d4b6c8a0e1f3d5b7c9",number:7,
            statusCheckRollup:[{__typename:"StatusContext",context:"ci/x",startedAt:"2026-12-03T09:00:00Z",state:$s,targetUrl:null}]}'
    else
        jq -n --arg st "$2" --arg c "${3:-}" '{headRefOid:"4f2c1a90e5b7d3c6a8f1e2d4b6c8a0e1f3d5b7c9",number:7,
            statusCheckRollup:[{__typename:"CheckRun",name:"tests",workflowName:"CI",status:$st,
                                conclusion:(if $c == "" then null else $c end),startedAt:"2026-12-03T09:00:00Z"}]}'
    fi > "${WORK}/one.json"
}
for _c in FAILURE CANCELLED TIMED_OUT ACTION_REQUIRED STARTUP_FAILURE STALE; do
    _one_run CheckRun COMPLETED "$_c"; _run "${WORK}/one.json" 7
    assert_equals "conclusion ${_c} is failed" "result: failed" "$(_first)"
done
for _s in REQUESTED QUEUED IN_PROGRESS WAITING PENDING; do
    _one_run CheckRun "$_s"; _run "${WORK}/one.json" 7
    assert_equals "status ${_s} is pending" "result: pending" "$(_first)"
done
for _s in FAILURE ERROR; do
    _one_run StatusContext "$_s"; _run "${WORK}/one.json" 7
    assert_equals "legacy state ${_s} is failed" "result: failed" "$(_first)"
done
for _s in PENDING EXPECTED; do
    _one_run StatusContext "$_s"; _run "${WORK}/one.json" 7
    assert_equals "legacy state ${_s} is pending" "result: pending" "$(_first)"
done
_one_run StatusContext SUCCESS; _run "${WORK}/one.json" 7
assert_equals "legacy state SUCCESS alone passes" "result: passed" "$(_first)"
_one_run CheckRun COMPLETED; _run "${WORK}/one.json" 7
assert_equals "completed with no conclusion is unrecognised" "result: unavailable" "$(_first)"

# Pagination: gh fetches the first 100 checks with the head SHA and every later
# page by PR ID from the newest commit of the PR (gh v2.106.0 preloadPrChecks),
# so past 100 the checks may not all belong to the printed head.
_many() {  # <count> — <count> passing CheckRuns, written to ${WORK}/many.json
    jq -n --argjson n "$1" '{headRefOid:"4f2c1a90e5b7d3c6a8f1e2d4b6c8a0e1f3d5b7c9",number:7,
        statusCheckRollup:[range($n) | {__typename:"CheckRun",name:"job-\(.)",workflowName:"CI",
                                        status:"COMPLETED",conclusion:"SUCCESS",startedAt:"2026-12-03T09:00:00Z"}]}' \
        > "${WORK}/many.json"
}
_many 101; _run "${WORK}/many.json" 7
assert_equals "101 checks: exit 3"           "3" "$RC"
assert_equals "101 checks: unavailable"      "result: unavailable" "$(_first)"
assert_contains "101 checks: says why"       "more than 100 checks" "$OUT"
_many 100; _run "${WORK}/many.json" 7
assert_equals "100 checks (one page): exit 0" "0" "$RC"
assert_equals "100 checks (one page): passed" "result: passed" "$(_first)"
# Past 100 with a failure on the first page: unavailable (both block), and the
# failure is still printed so the skill can name it.
_many 102
jq '.statusCheckRollup[0].conclusion = "FAILURE" | .statusCheckRollup[0].name = "broken"' \
    "${WORK}/many.json" > "${WORK}/many-failed.json"
_run "${WORK}/many-failed.json" 7
assert_equals "102 checks with a failure: exit 3" "3" "$RC"
assert_equals "102 checks with a failure: unavailable" "result: unavailable" "$(_first)"
assert_contains "102 checks with a failure: failure still printed" \
    "check: failed CheckRun CI / broken" "$OUT"

_run "${FIX}/unrecognised.json" 7
assert_equals "unrecognised value: exit 3"   "3" "$RC"
assert_equals "unrecognised value: unavailable" "result: unavailable" "$(_first)"
assert_contains "unrecognised value is named" "check: unrecognised CheckRun CI / new-thing" "$OUT"

_run "${FIX}/failed-and-unrecognised.json" 7
assert_equals "a definite failure outranks an unrecognised entry" "result: failed" "$(_first)"

_run "${FIX}/not-json.txt" 7
assert_equals "unparseable response: exit 3" "3" "$RC"
assert_equals "unparseable response: unavailable" "result: unavailable" "$(_first)"

_run "${FIX}/no-head.json" 7
assert_equals "no head sha: exit 3"          "3" "$RC"
assert_equals "no head sha: unavailable, not absent" "result: unavailable" "$(_first)"

# A check name is text anyone with a workflow file can choose; a newline in it
# must not forge a second line.
_run "${FIX}/control-chars.json" 7
assert_equals "control chars: still failed"  "result: failed" "$(_first)"
assert_equals "control chars: exactly one result line" "1" "$(printf '%s\n' "$OUT" | grep -c '^result:')"

# U+2028/U+2029 can render as a line break, and bidi overrides reorder what a
# person reads; neither is a C0 control. Asserted on the raw UTF-8 bytes.
_run "${FIX}/unicode-separators.json" 7
assert_equals "unicode separators: still failed" "result: failed" "$(_first)"
assert_equals "unicode separators: U+2028 removed" "0" \
    "$(printf '%s' "$OUT" | LC_ALL=C grep -c "$(printf '\342\200\250')")"
assert_equals "unicode separators: U+202E removed" "0" \
    "$(printf '%s' "$OUT" | LC_ALL=C grep -c "$(printf '\342\200\256')")"
assert_equals "unicode separators: U+2029 removed" "0" \
    "$(printf '%s' "$OUT" | LC_ALL=C grep -c "$(printf '\342\200\251')")"
assert_equals "unicode separators: U+200B removed" "0" \
    "$(printf '%s' "$OUT" | LC_ALL=C grep -c "$(printf '\342\200\213')")"
assert_equals "unicode separators: U+061C removed" "0" \
    "$(printf '%s' "$OUT" | LC_ALL=C grep -c "$(printf '\330\234')")"
assert_equals "unicode separators: U+FEFF removed" "0" \
    "$(printf '%s' "$OUT" | LC_ALL=C grep -c "$(printf '\357\273\277')")"
assert_equals "unicode separators: U+2066 removed" "0" \
    "$(printf '%s' "$OUT" | LC_ALL=C grep -c "$(printf '\342\201\246')")"
assert_equals "unicode separators: U+202A removed" "0" \
    "$(printf '%s' "$OUT" | LC_ALL=C grep -c "$(printf '\342\200\252')")"
assert_equals "unicode separators: U+0085 removed" "0" \
    "$(printf '%s' "$OUT" | LC_ALL=C grep -c "$(printf '\302\205')")"
assert_contains "unicode separators: the name's text survives" \
    "check: failed CheckRun CI / testsresult: passed" "$OUT"
# The class must be written as \u escapes: raw invisible characters in the
# source are dropped silently by an editor or formatter that normalises them.
# Byte patterns for exactly the stripped ranges (C1, U+200B-200F, U+2028-202E,
# U+2066-2069, U+FEFF, U+061C); a prefix such as e2 80 alone would also match
# the em dashes in the comments.
assert_equals "helper source holds no raw invisible characters" "0" \
    "$(LC_ALL=C grep -c -e "$(printf '\302[\200-\237]')" \
                        -e "$(printf '\342\200[\213-\217\250-\256]')" \
                        -e "$(printf '\342\201[\246-\251]')" \
                        -e "$(printf '\357\273\277')" \
                        -e "$(printf '\330\234')" "$HELPER")"

# Two concatenated documents: unslurped, the first (passing) would decide.
_run "${FIX}/two-documents.txt" 7
assert_equals "two documents: exit 3"        "3" "$RC"
assert_equals "two documents: unavailable"   "result: unavailable" "$(_first)"

# --- arguments -----------------------------------------------------------------
# One argument, so the count check cannot refuse it: only the number check can.
_run "${FIX}/pr-461.json" --repo=evil/repo
assert_equals "flag-shaped argument refused: exit 3" "3" "$RC"
assert_equals "flag-shaped argument: gh never called" "0" "$(grep -c . "$LOG")"
_run "${FIX}/pr-461.json" 7 8
assert_equals "two arguments refused: exit 3" "3" "$RC"
_run "${FIX}/pr-461.json" 007
assert_equals "leading-zero number refused: exit 3" "3" "$RC"

# --- missing tools ------------------------------------------------------------------
# A PATH directory holding symlinks to exactly the tools the helper uses, gh
# excluded. Never a system directory: on a Linux host gh may live in /usr/bin.
# Each tool is linked alone, never its directory (a sibling would leak in).
NOGH="${WORK}/nogh"
mkdir -p "$NOGH"
for _t in jq mktemp head tr cut rm; do
    _p="$(command -v "$_t")" && ln -s "$_p" "${NOGH}/${_t}"
done
if PATH="$NOGH" command -v gh >/dev/null 2>&1 || ! PATH="$NOGH" command -v jq >/dev/null 2>&1; then
    _record_fail "no gh: precondition" "the tool dir must resolve jq and not gh"
else
    OUT="$(PATH="$NOGH" "$BASH_BIN" "$HELPER" 7 < /dev/null 2>/dev/null)"; RC=$?
    assert_equals "no gh: exit 3"            "3" "$RC"
    assert_equals "no gh: unavailable"       "result: unavailable" "$(_first)"
    assert_contains "no gh: says gh is missing, not jq" "gh is not installed" "$OUT"
fi

print_summary
exit $?

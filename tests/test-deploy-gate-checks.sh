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

# _run <fixture-or-empty> [helper args...] — sets OUT and RC.
_run() {
    local fx="$1"; shift
    : > "$LOG"
    OUT="$(STUB_LOG="$LOG" STUB_FIXTURE="$fx" STUB_RC="${STUB_RC:-0}" STUB_ERR="${STUB_ERR:-}" \
           PATH="${STUB}:${PATH}" \
           bash "$HELPER" "$@" < /dev/null 2>/dev/null)"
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

# --- arguments -----------------------------------------------------------------
_run "${FIX}/pr-461.json" --repo evil/repo
assert_equals "non-numeric argument refused: exit 3" "3" "$RC"
assert_equals "non-numeric argument: gh never called" "0" "$(grep -c . "$LOG")"
_run "${FIX}/pr-461.json" 7 8
assert_equals "two arguments refused: exit 3" "3" "$RC"
_run "${FIX}/pr-461.json" 007
assert_equals "leading-zero number refused: exit 3" "3" "$RC"

# --- missing tools ------------------------------------------------------------------
# A PATH holding only the stub-less system dirs: gh must be unresolvable there, or
# this cell tests nothing (macOS and CI runners both ship jq in /usr/bin).
if PATH="/usr/bin:/bin" command -v gh >/dev/null 2>&1; then
    _record_fail "no gh: precondition" "gh resolves on /usr/bin:/bin; cell would be vacuous"
else
    OUT="$(PATH="/usr/bin:/bin" bash "$HELPER" 7 < /dev/null 2>/dev/null)"; RC=$?
    assert_equals "no gh: exit 3"            "3" "$RC"
    assert_equals "no gh: unavailable"       "result: unavailable" "$(_first)"
fi

print_summary
exit $?

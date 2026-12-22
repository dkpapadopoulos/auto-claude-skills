#!/usr/bin/env bash
# test-suite-timing.sh — per-file wall time in tests/run-tests.sh.
#
# WHY. The full suite is the local push gate (.verify.yml) and took ~40 min at
# 221 files (2026-12-14), against ~13 min at ~120 files, so the time per file
# roughly doubled as the file count grew. The runner recorded no per-file time,
# so nobody could say whether a few files dominate (fix them) or the cost is
# spread evenly (run files concurrently). The runner now prints each file's
# wall seconds as it finishes, and a "Slowest files" block before its summary.
#
# WHAT MUST NOT MOVE. The tail of the log is read by other code:
# scripts/assert-suite-complete.sh needs the "  Files run:" frame and the
# completion line as the LAST line, and a verdict's short output excerpt
# must keep the "Failed:" line (run-tests.sh says so where it prints it). So
# the new block goes BEFORE the summary frame, and this file pins that order on
# real runner output for both a passing and a failing run.
#
# METHOD. As in tests/test-suite-completion.sh, the REAL runner is copied and
# driven over synthetic test files; no runner output is typed out by hand.
#
# Bash 3.2 compatible (macOS default).

set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
RUNNER="${SCRIPT_DIR}/run-tests.sh"
CHECKER="${PROJECT_ROOT}/scripts/assert-suite-complete.sh"

# shellcheck source=tests/test-helpers.sh
. "${SCRIPT_DIR}/test-helpers.sh"

echo "=== test-suite-timing.sh ==="
echo ""

WORK="$(mktemp -d "${TMPDIR:-/tmp}/acs-suite-timing.XXXXXXXX")" || WORK=""
if [ -z "${WORK}" ] || [ ! -d "${WORK}" ]; then
    echo "FATAL: could not create a temp dir; refusing to run" >&2
    exit 1
fi
cleanup() { chmod -R u+rwX "${WORK}" 2>/dev/null; rm -rf "${WORK}"; }
trap cleanup EXIT

# mk_suite <dir> <with_failure:0|1> — three instant passing files, one that
# sleeps 2 s, and optionally one failing file.
mk_suite() {
    local dir="$1" with_fail="$2" i
    mkdir -p "${dir}"
    cp "${RUNNER}" "${dir}/run-tests.sh"
    for i in 1 2 3; do
        printf 'echo "  PASS: fast %s"\nexit 0\n' "${i}" > "${dir}/test-fast-${i}.sh"
    done
    printf 'sleep 2\necho "  PASS: slow"\nexit 0\n' > "${dir}/test-slow.sh"
    if [ "${with_fail}" = 1 ]; then
        printf 'echo "  FAIL: synthetic"\nexit 1\n' > "${dir}/test-zz-fail.sh"
    fi
}

PASS_DIR="${WORK}/pass/tests"
FAIL_DIR="${WORK}/fail/tests"
mk_suite "${PASS_DIR}" 0
mk_suite "${FAIL_DIR}" 1
LOG_PASS="${WORK}/pass.log"
LOG_FAIL="${WORK}/fail.log"
bash "${PASS_DIR}/run-tests.sh" > "${LOG_PASS}" 2>&1; RC_PASS=$?
bash "${FAIL_DIR}/run-tests.sh" > "${LOG_FAIL}" 2>&1; RC_FAIL=$?

# line_of <log> <fixed string> — first line number holding it, or 0.
line_of() {
    local n
    n="$(grep -n -F -- "$2" "$1" 2>/dev/null | head -1 | cut -d: -f1)"
    printf '%s' "${n:-0}"
}

# ---------------------------------------------------------------------------
# 1. Each file's time is printed as it finishes
# ---------------------------------------------------------------------------
echo "--- per-file time ---"
for f in test-fast-1.sh test-fast-2.sh test-fast-3.sh test-slow.sh; do
    if grep -q -E "^--- Time: ${f} [0-9]+s ---\$" "${LOG_PASS}"; then
        _record_pass "the runner prints the wall time of ${f}"
    else
        _record_fail "the runner prints the wall time of ${f}" \
            "no '--- Time: ${f} <N>s ---' line in the log"
    fi
done
SLOW_SECS="$(sed -n 's/^--- Time: test-slow\.sh \([0-9][0-9]*\)s ---$/\1/p' "${LOG_PASS}" | head -1)"
if [ -n "${SLOW_SECS}" ] && [ "${SLOW_SECS}" -ge 1 ]; then
    _record_pass "a file that sleeps 2 s is timed at 1 s or more (got ${SLOW_SECS})"
else
    _record_fail "a file that sleeps 2 s is timed at 1 s or more" "got '${SLOW_SECS}'"
fi
assert_equals "a failing file is timed too" "1" \
    "$(grep -c -E '^--- Time: test-zz-fail\.sh [0-9]+s ---$' "${LOG_FAIL}" | tr -d ' ')"

# ---------------------------------------------------------------------------
# 2. The slowest-files block ranks the slow file first
# ---------------------------------------------------------------------------
echo ""
echo "--- slowest-files block ---"
HDR="$(line_of "${LOG_PASS}" 'Slowest files (wall seconds):')"
if [ "${HDR}" -gt 0 ]; then
    _record_pass "the passing run prints a slowest-files block"
    FIRST="$(sed -n "$((HDR + 1))p" "${LOG_PASS}")"
    assert_contains "the slow file is ranked first" "test-slow.sh" "${FIRST}"
else
    _record_fail "the passing run prints a slowest-files block" "no header line"
    _record_fail "the slow file is ranked first" "no block to read"
fi
assert_contains "the block states the total wall time over the files run" \
    "Total wall time:" "$(cat "${LOG_PASS}")"
if grep -q -E '^  Total wall time: [0-9]+s over 4 files$' "${LOG_PASS}"; then
    _record_pass "the total line counts the files run (4)"
else
    _record_fail "the total line counts the files run (4)" \
        "$(grep -F 'Total wall time' "${LOG_PASS}" || echo '<no line>')"
fi
assert_contains "the failing run prints the block as well" \
    "Slowest files (wall seconds):" "$(cat "${LOG_FAIL}")"

# ---------------------------------------------------------------------------
# 3. The tail other code reads is unchanged
# ---------------------------------------------------------------------------
echo ""
echo "--- the log's tail keeps its order ---"
FRAME="$(line_of "${LOG_PASS}" '  Files run:    ')"
if [ "${HDR}" -gt 0 ] && [ "${FRAME}" -gt "${HDR}" ]; then
    _record_pass "the block comes before the summary frame"
else
    _record_fail "the block comes before the summary frame" "block line ${HDR}, frame line ${FRAME}"
fi
# The sentinel itself is asserted only through the checker below, which
# requires it to be the single, well-formed last line: test-suite-completion.sh
# allows no other test file to spell the sentinel out (a forgery guard).
assert_equals "the failing run's second-to-last line is still the Failed: line" \
    "Failed: test-zz-fail.sh" "$(tail -n 2 "${LOG_FAIL}" | head -1)"
assert_equals "the completion checker still reads the passing log as complete + pass" \
    "0" "$(bash "${CHECKER}" "${LOG_PASS}" >/dev/null 2>&1; printf '%s' "$?")"
assert_equals "the completion checker still reads the failing log as complete + failed" \
    "2" "$(bash "${CHECKER}" "${LOG_FAIL}" >/dev/null 2>&1; printf '%s' "$?")"
assert_equals "the passing run still exits 0" "0" "${RC_PASS}"
assert_equals "the failing run still exits 1" "1" "${RC_FAIL}"

print_summary

#!/usr/bin/env bash
# test-suite-timing.sh — per-file wall time in tests/run-tests.sh.
#
# WHY. The full suite is the local push gate (.verify.yml), and its run time
# grew faster than its file count: ~13 min at ~120 files, ~40 min at 221
# (2026-12-14), about 6.5 s a file then and 10.9 s now. The runner recorded no
# per-file time, so nobody could say whether a few files dominate (fix them)
# or the cost is spread evenly (run files concurrently). The runner now prints
# each file's wall seconds when that file is done, and a "Slowest files" block
# before its summary.
#
# WHAT MUST NOT MOVE. The tail of the log is read by other code:
# scripts/assert-suite-complete.sh needs the "  Files run:" frame and the
# completion line as the LAST line, and a verdict's short output excerpt must
# keep the "Failed:" line (run-tests.sh says so where it prints it). So the new
# block goes BEFORE the summary frame, and this file pins that order on real
# runner output for both a passing and a failing run.
#
# WHY "WHEN THAT FILE IS DONE" IS ASSERTED, not just "somewhere in the log":
# the point of a per-file line is that a reaped or stopped run keeps it. A
# runner that printed every Time line at the end would pass a presence check
# and lose all of them on exactly the runs they are for (caught in review by a
# deferred-print mutant that passed every presence cell).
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

# The passing suite: one file that sleeps 2 s and 16 instant ones, so 17 files
# overflow the 15-row block. The slow file's name sorts FIRST, so even a tie
# under heavy load (an instant file taking 2 s) keeps it in the first row.
# The failing suite has no slow file: nothing about speed is asserted there.
PASS_DIR="${WORK}/pass/tests"
FAIL_DIR="${WORK}/fail/tests"
mkdir -p "${PASS_DIR}" "${FAIL_DIR}"
cp "${RUNNER}" "${PASS_DIR}/run-tests.sh"
cp "${RUNNER}" "${FAIL_DIR}/run-tests.sh"
printf 'sleep 2\necho "  PASS: slow"\nexit 0\n' > "${PASS_DIR}/test-a-slow.sh"
for i in 01 02 03 04 05 06 07 08 09 10 11 12 13 14 15 16; do
    printf 'echo "  PASS: fast %s"\nexit 0\n' "${i}" > "${PASS_DIR}/test-fast-${i}.sh"
done
printf 'echo "  PASS: fast"\nexit 0\n' > "${FAIL_DIR}/test-fast-01.sh"
printf 'echo "  FAIL: synthetic"\nexit 1\n' > "${FAIL_DIR}/test-zz-fail.sh"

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
HDR="$(line_of "${LOG_PASS}" 'Slowest files (wall seconds):')"

# ---------------------------------------------------------------------------
# 1. Each file's time is printed when that file is done
# ---------------------------------------------------------------------------
echo "--- per-file time, in place ---"
# Walk the runner's own "--- Running:" lines in order; each file's Time line
# must fall after its own Running line and before the next file's (or, for the
# last file, before the slowest-files block).
RUN_LINES="${WORK}/running.lines"
grep -n -E '^--- Running: .* ---$' "${LOG_PASS}" > "${RUN_LINES}"
assert_equals "the passing run started all 17 files" "17" \
    "$(wc -l < "${RUN_LINES}" | tr -d ' ')"
IN_PLACE=0
MISPLACED=""
NEXT_BOUND=""
# Read bottom-up so each file knows where the next one starts.
while IFS= read -r entry; do
    start="${entry%%:*}"
    fname="$(printf '%s' "${entry#*:}" | sed -e 's/^--- Running: //' -e 's/ ---$//')"
    bound="${NEXT_BOUND:-${HDR}}"
    tline="$(grep -n -E "^--- Time: ${fname} [0-9]+s ---\$" "${LOG_PASS}" | head -1 | cut -d: -f1)"
    if [ -n "${tline}" ] && [ "${tline}" -gt "${start}" ] && [ "${bound}" -gt 0 ] && [ "${tline}" -lt "${bound}" ]; then
        IN_PLACE=$((IN_PLACE + 1))
    else
        MISPLACED="${MISPLACED} ${fname}(running=${start},time=${tline:-none},bound=${bound})"
    fi
    NEXT_BOUND="${start}"
done < <(sort -t: -k1,1nr "${RUN_LINES}")
if [ "${IN_PLACE}" -eq 17 ]; then
    _record_pass "every file's Time line closes that file's own output (17 of 17)"
else
    _record_fail "every file's Time line closes that file's own output (17 of 17)" \
        "${IN_PLACE} in place; misplaced:${MISPLACED}"
fi
SLOW_SECS="$(sed -n 's/^--- Time: test-a-slow\.sh \([0-9][0-9]*\)s ---$/\1/p' "${LOG_PASS}" | head -1)"
if [ -n "${SLOW_SECS}" ] && [ "${SLOW_SECS}" -ge 1 ]; then
    _record_pass "a file that sleeps 2 s is timed at 1 s or more (got ${SLOW_SECS})"
else
    _record_fail "a file that sleeps 2 s is timed at 1 s or more" "got '${SLOW_SECS}'"
fi
assert_equals "a failing file is timed too" "1" \
    "$(grep -c -E '^--- Time: test-zz-fail\.sh [0-9]+s ---$' "${LOG_FAIL}" | tr -d ' ')"

# ---------------------------------------------------------------------------
# 2. The slowest-files block
# ---------------------------------------------------------------------------
echo ""
echo "--- slowest-files block ---"
TOTAL_LINE="$(line_of "${LOG_PASS}" '  Total wall time: ')"
if [ "${HDR}" -gt 0 ] && [ "${TOTAL_LINE}" -gt "${HDR}" ]; then
    _record_pass "the passing run prints a slowest-files block ending in a total"
    ROWS="${WORK}/rows"
    sed -n "$((HDR + 1)),$((TOTAL_LINE - 1))p" "${LOG_PASS}" > "${ROWS}"
    assert_equals "the block lists at most 15 files (17 ran)" "15" \
        "$(wc -l < "${ROWS}" | tr -d ' ')"
    assert_contains "the slow file is ranked first" "test-a-slow.sh" "$(head -n 1 "${ROWS}")"
    if awk '{sub(/s$/, "", $1); print $1}' "${ROWS}" | sort -c -n -r 2>/dev/null; then
        _record_pass "the rows are in descending order of seconds"
    else
        _record_fail "the rows are in descending order of seconds" "$(cat "${ROWS}")"
    fi
else
    _record_fail "the passing run prints a slowest-files block ending in a total" \
        "header line ${HDR}, total line ${TOTAL_LINE}"
fi
TOTAL_SECS="$(sed -n 's/^  Total wall time: \([0-9][0-9]*\)s over 17 files$/\1/p' "${LOG_PASS}" | head -1)"
if [ -n "${TOTAL_SECS}" ]; then
    _record_pass "the total line counts the files run (17)"
else
    _record_fail "the total line counts the files run (17)" \
        "$(grep -F 'Total wall time' "${LOG_PASS}" || echo '<no line>')"
fi
# The run includes a file that sleeps 2 s and ends with an instant one, so a
# total that measured only the last file (or nothing) reads below the slow
# file's own time.
if [ -n "${TOTAL_SECS}" ] && [ -n "${SLOW_SECS}" ] && [ "${TOTAL_SECS}" -ge "${SLOW_SECS}" ]; then
    _record_pass "the total covers the whole run, not one file (${TOTAL_SECS}s >= ${SLOW_SECS}s)"
else
    _record_fail "the total covers the whole run, not one file" \
        "total '${TOTAL_SECS}' vs slow file '${SLOW_SECS}'"
fi
assert_contains "the failing run prints the block as well" \
    "Slowest files (wall seconds):" "$(cat "${LOG_FAIL}")"

# ---------------------------------------------------------------------------
# 3. The tail other code reads is unchanged
# ---------------------------------------------------------------------------
echo ""
echo "--- the log's tail keeps its order ---"
FRAME="$(line_of "${LOG_PASS}" '  Files run:    ')"
if [ "${HDR}" -gt 0 ] && [ "${FRAME}" -gt "${TOTAL_LINE}" ]; then
    _record_pass "the block comes before the summary frame"
else
    _record_fail "the block comes before the summary frame" "block line ${HDR}, frame line ${FRAME}"
fi
# The completion line itself is asserted only through the checker below, which
# requires it to be the single, well-formed last line: test-suite-completion.sh
# allows no other test file to spell it out (a forgery guard).
assert_equals "the failing run's second-to-last line is still the Failed: line" \
    "Failed: test-zz-fail.sh" "$(tail -n 2 "${LOG_FAIL}" | head -1)"
assert_equals "the completion checker still reads the passing log as complete + pass" \
    "0" "$(bash "${CHECKER}" "${LOG_PASS}" >/dev/null 2>&1; printf '%s' "$?")"
assert_equals "the completion checker still reads the failing log as complete + failed" \
    "2" "$(bash "${CHECKER}" "${LOG_FAIL}" >/dev/null 2>&1; printf '%s' "$?")"
assert_equals "the passing run still exits 0" "0" "${RC_PASS}"
assert_equals "the failing run still exits 1" "1" "${RC_FAIL}"

print_summary

#!/usr/bin/env bash
# test-axe-overlay-validity.sh — runs the runtime-validation axe overlay snippet,
# extracted verbatim from references/a11y-overlay.md, against stub `axe` and `curl` binaries, and
# asserts it has three outcomes: findings, clean, or COULD NOT CHECK. A failed
# run, an error page, or an empty, malformed or rule-less report must never read
# as clean (before this test the snippet printed nothing for an empty report and
# scanned an HTTP 500 page as if it were the app).
#
# Fixtures follow axe-core's documented result object (`--stdout` prints "the
# entire result object" as an array, one entry per URL, with `passes` and
# `violations` arrays). They are NOT captured from a real @axe-core/cli run:
# no axe was installed where this was written. Replace them with captured bytes
# when one is.
#
# The snippet runs in the model's shell (zsh on macOS), so each case runs under
# bash and, when present, zsh. SKILL_FILE may be overridden to run the test
# against another revision of the skill.
set -u
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
. "${SCRIPT_DIR}/test-helpers.sh"

echo "=== test-axe-overlay-validity.sh ==="

SKILL_FILE="${SKILL_FILE:-${PROJECT_ROOT}/skills/runtime-validation/references/a11y-overlay.md}"
T="$(mktemp -d)"
trap 'rm -rf "${T}"' EXIT

# The overlay: from the AXE_BIN assignment to the closing `fi` of its if-block.
awk '/^AXE_BIN=/{on=1} on{print} on && /^fi$/{exit}' "${SKILL_FILE}" > "${T}/snippet.sh"
_lines="$(wc -l < "${T}/snippet.sh" | tr -d ' ')"
if [ "${_lines}" -ge 5 ]; then
    _record_pass "snippet extracted (${_lines} lines)"
else
    _record_fail "snippet extracted" "got ${_lines} lines from ${SKILL_FILE}"
fi

mkdir -p "${T}/bin" "${T}/fx" "${T}/cwd"
cat > "${T}/bin/axe" <<'EOF'
#!/bin/sh
: > "${AXE_CALLED}"
[ -f "${AXE_FIXTURE}" ] && cat "${AXE_FIXTURE}"
[ -n "${AXE_STDERR:-}" ] && printf '%s\n' "${AXE_STDERR}" >&2
exit "${STUB_AXE_RC:-0}"
EOF
cat > "${T}/bin/curl" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" > "${CURL_ARGS}"
printf '%s' "${CURL_CODE}"
EOF
chmod +x "${T}/bin/axe" "${T}/bin/curl"
# A PATH with curl but no axe, for the not-installed branch.
mkdir -p "${T}/bin-noaxe" && cp "${T}/bin/curl" "${T}/bin-noaxe/curl"

printf '%s' '[{"url":"http://localhost:3000/","passes":[{"id":"html-has-lang"},{"id":"document-title"}],"violations":[],"incomplete":[],"inapplicable":[]}]' > "${T}/fx/clean.json"
printf '%s' '[{"url":"http://localhost:3000/","passes":[{"id":"html-has-lang"}],"violations":[{"id":"color-contrast","impact":"serious","description":"low contrast","nodes":[{"target":["#cta"]}]}],"incomplete":[],"inapplicable":[]}]' > "${T}/fx/findings.json"
: > "${T}/fx/empty.json"
printf '%s' '<html><body>Internal Server Error</body></html>' > "${T}/fx/malformed.json"
printf '%s' '[{"url":"http://localhost:3000/","passes":[{"id":"x"}]}]' > "${T}/fx/missing-key.json"
printf '%s' '[{"url":"http://localhost:3000/","passes":[],"violations":[],"incomplete":[],"inapplicable":[]}]' > "${T}/fx/rule-less.json"
printf '%s' '[]' > "${T}/fx/empty-array.json"
# A violation without nodes: the shape check passes, the projection fails.
printf '%s' '[{"url":"u","passes":[{"id":"a"}],"violations":[{"id":"x"}]}]' > "${T}/fx/no-nodes.json"
# Two reports in one stream: jq without -s would accept the first.
cat "${T}/fx/clean.json" "${T}/fx/findings.json" > "${T}/fx/two-reports.json"
# A valid report followed by garbage: jq prints the report before it errors.
{ cat "${T}/fx/clean.json"; printf ' BROKEN'; } > "${T}/fx/trailing-garbage.json"

# _run <shell> <fixture> <http-code> <axe-rc> → output in ${T}/out, call marker in ${T}/called
_run() {
    rm -f "${T}/called"
    ( cd "${T}/cwd" && PATH="${T}/bin:${PATH}" PORT=3000 AXE_FIXTURE="${T}/fx/$2" \
        CURL_CODE="$3" STUB_AXE_RC="$4" AXE_CALLED="${T}/called" CURL_ARGS="${T}/curl-args" \
        "$1" "${T}/snippet.sh" ) > "${T}/out" 2>&1
}

_case() {
    local sh="$1" name="$2" fx="$3" code="$4" rc="$5" want="$6" called="$7"
    _run "${sh}" "${fx}" "${code}" "${rc}"
    local out; out="$(cat "${T}/out")"
    case "${want}" in
        clean)    assert_contains "${sh}: ${name} reads clean" '"axe": "clean"' "${out}"
                  assert_not_contains "${sh}: ${name} is not could-not-check" "COULD NOT CHECK" "${out}" ;;
        findings) assert_contains "${sh}: ${name} reads findings" '"axe": "findings"' "${out}"
                  assert_contains "${sh}: ${name} names the violation" 'color-contrast' "${out}" ;;
        cnc)      assert_contains "${sh}: ${name} reads COULD NOT CHECK" "COULD NOT CHECK" "${out}"
                  assert_not_contains "${sh}: ${name} never reads clean" '"clean"' "${out}"
                  # axe never ran, so there is no raw output to label.
                  [ "${called}" = yes ] || assert_not_contains "${sh}: ${name} prints no empty raw-output header" "raw output" "${out}" ;;
    esac
    if [ "${called}" = yes ]; then
        assert_file_exists "${sh}: ${name} ran axe" "${T}/called"
    elif [ -f "${T}/called" ]; then
        _record_fail "${sh}: ${name} did not run axe" "axe ran on HTTP ${code}"
    else
        _record_pass "${sh}: ${name} did not run axe"
    fi
}

_shells="bash"
command -v zsh >/dev/null 2>&1 && _shells="bash zsh"
for _sh in ${_shells}; do
    #       shell  name                     fixture             http rc want     axe-ran
    _case "${_sh}" "valid zero-findings"    clean.json          200  0  clean    yes
    _case "${_sh}" "valid with a violation" findings.json       200  0  findings yes
    _case "${_sh}" "empty report"           empty.json          200  0  cnc      yes
    _case "${_sh}" "axe exits non-zero"     empty.json          200  1  cnc      yes
    _case "${_sh}" "malformed report"       malformed.json      200  0  cnc      yes
    _case "${_sh}" "missing violations key" missing-key.json    200  0  cnc      yes
    _case "${_sh}" "no rule evaluated"      rule-less.json      200  0  cnc      yes
    _case "${_sh}" "empty result array"     empty-array.json    200  0  cnc      yes
    _case "${_sh}" "HTTP 500 error page"    clean.json          500  0  cnc      no
    _case "${_sh}" "dev server unreachable" clean.json          000  0  cnc      no
    # axe exits 0 unless given --exit, so a non-zero exit is a failed run even with a report.
    _case "${_sh}" "non-zero exit, valid report" clean.json     200  2  cnc      yes
    _case "${_sh}" "two reports in one stream" two-reports.json 200  0  cnc      yes
    _case "${_sh}" "report then garbage"   trailing-garbage.json 200  0  cnc      yes
    _case "${_sh}" "violation without nodes" no-nodes.json      200  0  cnc      yes
    # A failed run shows axe's own words (a chromedriver mismatch prints its fix).
    ( cd "${T}/cwd" && PATH="${T}/bin:${PATH}" PORT=3000 AXE_FIXTURE="${T}/fx/empty.json" CURL_CODE=200 \
        STUB_AXE_RC=2 AXE_STDERR="session not created: ChromeDriver only supports Chrome version 140" \
        AXE_CALLED="${T}/called" CURL_ARGS="${T}/curl-args" "${_sh}" "${T}/snippet.sh" ) > "${T}/out" 2>&1
    assert_contains "${_sh}: a failed run shows axe's error" "ChromeDriver only supports" "$(cat "${T}/out")"
    assert_contains "${_sh}: a failed run names axe's exit" "axe exit 2" "$(cat "${T}/out")"
    # A root that redirects (to /login, /en) is judged by where it lands, as axe's browser does.
    assert_contains "${_sh}: the HTTP probe follows redirects" "-sL" "$(cat "${T}/curl-args" 2>/dev/null)"
    assert_contains "${_sh}: the HTTP probe has a time limit" "--max-time" "$(cat "${T}/curl-args" 2>/dev/null)"
    # Not installed: no axe anywhere on PATH, so the overlay says it skipped and never reads clean.
    _shpath="$(command -v "${_sh}")"
    rm -f "${T}/called"
    ( cd "${T}/cwd" && PATH="${T}/bin-noaxe:/usr/bin:/bin" PORT=3000 CURL_CODE=200 \
        CURL_ARGS="${T}/curl-args" "${_shpath}" "${T}/snippet.sh" ) > "${T}/out" 2>&1
    assert_contains "${_sh}: no axe installed says the overlay skipped" \
        "axe: not installed; a11y not checked (overlay skipped)" "$(cat "${T}/out")"
    assert_not_contains "${_sh}: no axe installed never reads clean" '"clean"' "$(cat "${T}/out")"
done

echo ""
echo "  Total: ${TESTS_RUN}  Passed: ${TESTS_PASSED}  Failed: ${TESTS_FAILED}"
[ "${TESTS_FAILED}" -eq 0 ] || exit 1
exit 0

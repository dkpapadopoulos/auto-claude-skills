#!/usr/bin/env bash
# test-image-generation-content.sh — guards the load-bearing contract of
# skills/image-generation/SKILL.md (openspec/changes/archive/2026-12-15-image-generation-skill, requirement 2):
# images go through scripts/gemini-image.sh and never through a hand-rolled `agy` call; the
# prompt carries no repository code; the file is viewed before a match is claimed; an
# unavailable `agy` is reported with its fix and never replaced by another generator.
#
# The documented invocation is EXECUTED, not just matched: the fenced line is lifted from
# the SKILL.md, its placeholders filled, and run under bash and zsh with no `agy` on PATH,
# so a quoting or path error in the line the model copies fails here. The real `agy` is
# never run: PATH holds only a jq symlink and the system dirs, and the cell refuses to run
# if `agy` resolves on that PATH.
set -u
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
. "${SCRIPT_DIR}/test-helpers.sh"
echo "=== test-image-generation-content.sh ==="

SKILL="${PROJECT_ROOT}/skills/image-generation/SKILL.md"
assert_file_exists "image-generation SKILL.md exists" "${SKILL}"
skill="$(cat "${SKILL}" 2>/dev/null)"

# --- frontmatter: the description says WHEN, never the workflow ---------------
desc="$(sed -n 's/^description: //p' "${SKILL}" 2>/dev/null | head -n 1)"
assert_contains "frontmatter name field" "name: image-generation" "${skill}"
case "${desc}" in
    "Use when "*) _record_pass "description starts with 'Use when'" ;;
    *) _record_fail "description starts with 'Use when'" "got: ${desc}" ;;
esac
assert_not_contains "description does not name the script (no workflow summary)" "gemini-image.sh" "${desc}"
assert_not_contains "description does not describe checking the result" "view" "${desc}"

# --- the one way in ------------------------------------------------------------
assert_contains "invokes the script through the plugin root" \
    "bash '<PLUGIN_ROOT>/scripts/gemini-image.sh'" "${skill}"
assert_contains "hard rule: never call agy directly" "never call \`agy\` yourself" "${skill}"
direct_agy="$(grep -nE '^[[:space:]]*(~/[^ ]*/)?agy[[:space:]]+-' "${SKILL}" 2>/dev/null || true)"
assert_equals "no line runs agy with flags (the baseline's hand-rolled call)" "" "${direct_agy}"
assert_not_contains "no accept-edits mode anywhere" "accept-edits" "${skill}"

# --- what leaves the machine ---------------------------------------------------
assert_contains "data rule" "never paste repository code" "${skill}"
assert_contains "the prompt sent is shown to the user" "prompt sent:" "${skill}"

# --- checking the result -------------------------------------------------------
assert_contains "views the file before claiming a match" "View the file before you say it matches" "${skill}"
assert_contains "offers one regeneration" "offer one regeneration" "${skill}"
view_ln="$(grep -n 'View the file before you say it matches' "${SKILL}" 2>/dev/null | head -n 1 | cut -d: -f1)"
report_ln="$(grep -n '^5\. \*\*Report' "${SKILL}" 2>/dev/null | head -n 1 | cut -d: -f1)"
if [ -n "${view_ln}" ] && [ -n "${report_ln}" ] && [ "${view_ln}" -lt "${report_ln}" ]; then
    _record_pass "the view step comes before the report step"
else
    _record_fail "the view step comes before the report step" "view=${view_ln:-none} report=${report_ln:-none}"
fi

# --- unavailable ---------------------------------------------------------------
assert_contains "signed-out fix" "agy login" "${skill}"
assert_contains "install line" "curl -fsSL https://antigravity.google/cli/install.sh | bash" "${skill}"
assert_contains "exit 13 handled" "Exit 13, \`agy\` not installed" "${skill}"
assert_contains "exit 11 handled" "Exit 11, not signed in" "${skill}"
assert_contains "no other generator is substituted" "never substitute another image generator" "${skill}"

# --- long runs and usage errors (task review I1, R2) ------------------------------
# A foreground call capped below the script's own timeout loses the result, so the run and
# the timeout retry go to the background, and the retry's --timeout fits under a 10-minute cap.
assert_contains "runs in the background when the shell tool can" "run_in_background: true" "${skill}"
assert_contains "fallback: a timeout above the script's --timeout" "timeout above the script's \`--timeout\`" "${skill}"
assert_contains "timeout retry passes --timeout 9m" "\`--timeout 9m\`" "${skill}"
assert_contains "timeout retry also runs in the background" "Retry once, in the background as in step 3" "${skill}"
assert_not_contains "no fixed foreground timeout" "360000" "${skill}"
assert_not_contains "no retry timeout that cannot fit a 10-minute cap" "--timeout 10m" "${skill}"
assert_contains "usage errors: act on the script's own error line" "Show the script's error line and act on what it names" "${skill}"

# --- the documented line runs in zsh and bash -----------------------------------
T="$(mktemp -d "${TMPDIR:-/tmp}/img-skill.XXXXXX")" || exit 1
trap 'rm -rf "${T}"' EXIT
mkdir -p "${T}/jqd" "${T}/w" "${T}/h"
ln -sf "$(command -v jq)" "${T}/jqd/jq"
P_NOAGY="${T}/jqd:/usr/bin:/bin"

line="$(awk '/^[[:space:]]*```/{f=!f; next} f && /scripts\/gemini-image\.sh/' "${SKILL}" 2>/dev/null | head -n 1 | sed 's/^[[:space:]]*//')"
if [ -z "${line}" ]; then
    _record_fail "a fenced invocation of gemini-image.sh exists" "no fenced line names scripts/gemini-image.sh"
elif PATH="${P_NOAGY}" command -v agy >/dev/null 2>&1; then
    _record_fail "documented line executes" "agy resolves on the sandbox PATH; refusing to run it"
else
    _record_pass "a fenced invocation of gemini-image.sh exists"
    filled="$(printf '%s' "${line}" | sed -e "s|<PLUGIN_ROOT>|${PROJECT_ROOT}|" \
        -e "s|<prompt>|a flat lighthouse icon, the team'\\\\''s colours|" -e "s|<path>|${T}/w/out.png|")"
    for sh in bash zsh; do
        shbin="$(command -v "${sh}" 2>/dev/null)"
        if [ -z "${shbin}" ]; then
            echo "  NOTE: ${sh} not installed; the ${sh} leg of the documented-line cell is SKIPPED"
            continue
        fi
        out="$(cd "${T}/w" && PATH="${P_NOAGY}" HOME="${T}/h" "${shbin}" -c "${filled}" 2>&1 < /dev/null)"; rc=$?
        assert_equals "documented line under ${sh}: agy missing exits 13" "13" "${rc}"
        assert_contains "documented line under ${sh}: install line reaches the user" "antigravity.google/cli/install.sh" "${out}"
        assert_not_contains "documented line under ${sh}: no usage error" "usage:" "${out}"
    done
fi

print_summary

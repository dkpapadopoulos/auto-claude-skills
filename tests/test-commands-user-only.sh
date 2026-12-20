#!/usr/bin/env bash
# test-commands-user-only.sh — every commands/*.md is a command the user types,
# never one the model starts on its own: /setup installs plugins, /investigate
# duplicates the model-invocable incident-analysis skill, and /skill-explain is
# a debugging view. Each carries `disable-model-invocation: true` in its
# frontmatter (commands take the skill frontmatter fields; Claude Code docs,
# "Frontmatter fields by file"). A new command that the model should start
# belongs in skills/, so this pins every file, with a floor so an empty glob
# cannot pass.
set -u
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
. "${SCRIPT_DIR}/test-helpers.sh"

echo "=== test-commands-user-only.sh ==="

_n=0
for _f in "${PROJECT_ROOT}"/commands/*.md; do
    [ -f "${_f}" ] || continue
    _n=$((_n + 1))
    _name="$(basename "${_f}")"
    # The frontmatter: line 1 is `---`, up to the next `---`.
    # An unclosed block is not frontmatter, so it yields nothing rather than the whole body.
    _fm="$(awk 'NR==1 && $0!="---"{exit} NR>1 && $0=="---"{closed=1; exit} NR>1{b = b $0 "\n"} END{if (closed) printf "%s", b}' "${_f}")"
    # Whole-line matches: a commented `# disable-model-invocation: true` sets nothing.
    if printf '%s\n' "${_fm}" | grep -q '^description: '; then
        _record_pass "${_name}: has frontmatter with a description"
    else
        _record_fail "${_name}: has frontmatter with a description" "no top-level description: line"
    fi
    if printf '%s\n' "${_fm}" | grep -qx 'disable-model-invocation: true'; then
        _record_pass "${_name}: is user-only"
    else
        _record_fail "${_name}: is user-only" "no top-level 'disable-model-invocation: true' line"
    fi
done
if [ "${_n}" -ge 3 ]; then
    _record_pass "commands/ holds at least the three known commands (${_n})"
else
    _record_fail "commands/ holds at least the three known commands" "found ${_n}"
fi

echo ""
echo "  Total: ${TESTS_RUN}  Passed: ${TESTS_PASSED}  Failed: ${TESTS_FAILED}"
[ "${TESTS_FAILED}" -eq 0 ] || exit 1
exit 0

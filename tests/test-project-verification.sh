#!/usr/bin/env bash
set -u
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
. "${SCRIPT_DIR}/test-helpers.sh"
echo "=== test-project-verification.sh ==="

SKILL="${PROJECT_ROOT}/skills/project-verification/SKILL.md"
REF="${PROJECT_ROOT}/skills/project-verification/references/discovery-ladder.md"

assert_file_exists "SKILL.md exists" "${SKILL}"
assert_file_exists "discovery-ladder ref exists" "${REF}"

skill="$(cat "${SKILL}" 2>/dev/null)"
assert_contains "frontmatter phase REVIEW"     "phase: REVIEW"            "${skill}"
assert_contains "frontmatter role domain"      "role: domain"             "${skill}"
assert_contains "substrate is local in v1"     "local"                    "${skill}"
assert_contains "evidence path documented"     ".skill-project-verified-" "${skill}"
assert_contains "deterministic-first ladder"   "deterministic"            "${skill}"
assert_contains "evidence is advisory only"    "not a trust boundary"     "${skill}"

ref="$(cat "${REF}" 2>/dev/null)"
assert_contains "ladder rung .verify.yml"      ".verify.yml"              "${ref}"
assert_contains "ladder rung manifests"        "pyproject.toml"           "${ref}"
assert_contains "ladder rung CLAUDE.md table"  "## Commands"              "${ref}"
assert_contains "ambiguity prompts user"       "prompt"                   "${ref}"

# --- gate-gaming-check.sh deterministic behavior ---
GGC="${PROJECT_ROOT}/skills/project-verification/scripts/gate-gaming-check.sh"
assert_file_exists "gate-gaming-check.sh exists" "${GGC}"

# removed assertion line => suspect
out_removed="$(printf '%s\n' '-    assert result == expected' '+    pass' | bash "${GGC}" 2>/dev/null)"
assert_contains "removed assertion is suspect" "suspect" "${out_removed}"

# removed assertion with NO leading whitespace => suspect (header pre-filter must not eat content)
out_removed_noindent="$(printf '%s\n' '-assert x == y' | bash "${GGC}" 2>/dev/null)"
assert_contains "removed assertion (no indent) is suspect" "suspect" "${out_removed_noindent}"

# added pytest skip => suspect
out_skip="$(printf '%s\n' '+@pytest.mark.skip(reason="flaky")' | bash "${GGC}" 2>/dev/null)"
assert_contains "added skip marker is suspect" "suspect" "${out_skip}"

# added JS .skip( => suspect
out_jsskip="$(printf '%s\n' '+  it.skip("does thing", () => {' | bash "${GGC}" 2>/dev/null)"
assert_contains "added it.skip is suspect" "suspect" "${out_jsskip}"

# clean diff (added assertion, no markers) => clean
out_clean="$(printf '%s\n' '+    assert result == expected' '+    return value' | bash "${GGC}" 2>/dev/null)"
assert_contains "clean diff is clean" "clean" "${out_clean}"

# empty input => clean (fail-open, never errors)
out_empty="$(printf '' | bash "${GGC}" 2>/dev/null)"
assert_contains "empty input is clean" "clean" "${out_empty}"

# diff header lines (--- a/path +++ b/path) with keyword in path must NOT be suspect
out_header="$(printf '%s\n' '--- a/tests/assert.py' '+++ b/tests/assert.py' | bash "${GGC}" 2>/dev/null)"
assert_contains "diff header path is not suspect" "clean" "${out_header}"

# +++ header whose path contains a skip-marker substring => clean (added-skip pre-filter symmetry)
out_addhdr="$(printf '%s\n' '+++ b/tests/weird.skip(x).py' | bash "${GGC}" 2>/dev/null)"
assert_contains "added-skip header path is not suspect" "clean" "${out_addhdr}"

# Node require.<property> boilerplate (require.resolve / require.main) is NOT an assertion => clean
out_reqresolve="$(printf '%s\n' '-const p = require.resolve("./fixtures");' | bash "${GGC}" 2>/dev/null)"
assert_contains "require.resolve deletion is not suspect" "clean" "${out_reqresolve}"
out_reqmain="$(printf '%s\n' '-if (require.main === module) run();' | bash "${GGC}" 2>/dev/null)"
assert_contains "require.main deletion is not suspect" "clean" "${out_reqmain}"

# "expect" as prose (no call paren) is NOT an assertion => clean; a real expect(...) call => suspect
out_expectprose="$(printf '%s\n' '-    # we expect the server to return 200' | bash "${GGC}" 2>/dev/null)"
assert_contains "prose 'expect' (no paren) is not suspect" "clean" "${out_expectprose}"
out_expectcall="$(printf '%s\n' '-    expect(add(2,2)).toBe(4)' | bash "${GGC}" 2>/dev/null)"
assert_contains "real expect(...) deletion is suspect" "suspect" "${out_expectcall}"

assert_contains "documents gate-gaming check"   "gate-gaming-check.sh"   "${skill}"
assert_contains "documents empty-GG as unverified" "unverified"          "${skill}"
assert_contains "documents could_not_verify"    "could_not_verify"       "${skill}"
assert_contains "documents gate_gaming_status"  "gate_gaming_status"     "${skill}"
assert_contains "documents suspect verdict"     "suspect"                "${skill}"
assert_contains "evidence accepted only when exactly clean" "exactly"     "${skill}"
assert_contains "example JSON annotated as field-shape (not accepted)" "field-shape illustration" "${skill}"
assert_contains "states detector limits (clean != proof)" "Limits"        "${skill}"
assert_contains "limits name structural blind spots"      "subject-under-test" "${skill}"

CAC2="${PROJECT_ROOT}/skills/project-verification/scripts/coverage-adequacy-check.sh"
assert_file_exists "coverage-adequacy-check.sh exists" "${CAC2}"
assert_contains "documents coverage_adequacy_status" "coverage_adequacy_status" "${skill}"
assert_contains "documents adequacy unverified semantics" "coverage-adequacy-check.sh" "${skill}"
assert_contains "adequacy accepted only when exactly clean" "exactly clean" "${skill}"
assert_contains "adequacy limits: coverage != effectiveness" "coverage is not effectiveness" "${skill}"

# Issue #156: the manual (non-.verify.yml) verdict path must resolve the token
# own-session-first. Telling the model to read the shared last-writer-wins
# singleton was one of the two root causes — the doc half of the bug regresses
# silently without a pin, and it must reuse the resolver rather than re-derive
# the `session-<id>` format that session-token.sh owns.
assert_contains "manual verdict path resolves own-session-first (#156)" \
    "resolve_own_session_token" "${skill}"
assert_contains "manual verdict path honors the explicit override first (#122)" \
    "SKILL_SESSION_TOKEN" "${skill}"

# Issue #181: the manual path is the SECOND writer of `sha` and had the same
# defect as the script — capturing HEAD after the gate ran, so a straddling run
# named a tree nothing was measured against. Pin all three halves of the fix:
# capture BEFORE the gate, keep the pre-gate value, and disclose the straddle.
assert_contains "manual path captures the sha BEFORE the gate runs (#181)" \
    "BEFORE the first gate command" "${skill}"
assert_contains "manual path keeps the pre-gate sha, not the post-run one (#181)" \
    "never a post-run" "${skill}"
assert_contains "manual path discloses a straddled run (#181)" \
    "gate-run-straddled-commit" "${skill}"
# The JSON block is the artifact the model COPIES, so it — not just the prose —
# has to carry the fix. A bare "worktree_dirty" needle is satisfied by the
# corrective prose alone (the repo's whole-file-needle trap), so pin the
# field-shaped form and assert the pre-fix placeholder is GONE.
assert_contains "manual path records worktree_dirty as advisory (#181)" \
    '"worktree_dirty":' "${skill}"
assert_not_contains "the copied JSON example no longer instructs a post-run rev-parse (#181)" \
    "git rev-parse HEAD — the commit this verdict covers" "${skill}"

# --- Proportionate verification for docs-only branches -----------------------
# The push gate needs a clean verdict only for routing-governance pushes; on a
# docs-only branch the full declared gate (40 min here) was being run anyway.
# The skill may now run targeted checks there, but only if it says so and never
# records a verdict for them: a verdict claims the DECLARED gate ran, and every
# reader of verdict_is_clean relies on that (Codex critique, 2026-12-14).
# The section lives in a reference: SKILL.md sits at the 19,500-byte re-attach
# budget (test-skill-reattach-budget.sh), so it carries a one-line pointer only.
DOCS_REF="${PROJECT_ROOT}/skills/project-verification/references/docs-only-branches.md"
assert_contains "SKILL.md points docs-only branches at the reference" \
    "Docs-only branch? Read \`references/docs-only-branches.md\` before running the gate." "${skill}"
scope_sec="$(cat "${DOCS_REF}" 2>/dev/null)"
assert_not_empty "docs-only reference exists" "${scope_sec}"
assert_contains "docs-only: names the one push-gate leg that needs a verdict" "routing governance" "${scope_sec}"
assert_contains "docs-only: verify-hardening refuses only a failing verdict" "reports failures" "${scope_sec}"
assert_contains "docs-only: confirmed with gate-status, not assumed" "gate-status.sh" "${scope_sec}"
assert_contains "docs-only: names gate-status's routing-governance line as printed" "\`6 routing governance\` line reads \`n/a\`" "${scope_sec}"
# Review finding: with no verdict, global fail-closed needs the VERIFY record that only
# verification-before-completion writes; project-verification credits nothing.
assert_contains "docs-only: says where the push gate's VERIFY record comes from" "Skill(superpowers:verification-before-completion)" "${scope_sec}"
assert_contains "docs-only: checks global fail-closed before pushing" "\`5 global fail-closed gate\` line reads \`pass\`" "${scope_sec}"
assert_contains "docs-only: a failing verdict already at HEAD sends it to the declared gate" "no verdict with failures is recorded at HEAD" "${scope_sec}"
# Review finding: a hardcoded origin/main gave an EMPTY list in other repos, which
# vacuously reads as "only documentation".
assert_not_contains "docs-only: no hardcoded origin/main merge-base" 'merge-base origin/main HEAD' "${scope_sec}"
assert_contains "docs-only: an empty change list does not qualify" "non-empty" "${scope_sec}"
# Review finding: test edits skip the gate-gaming check unless the declared gate runs.
assert_contains "docs-only: a branch touching tests runs the declared gate" "adds or edits test files" "${scope_sec}"
assert_contains "docs-only: the test search covers parent directories" "parent directories" "${scope_sec}"
assert_contains "docs-only: a failing search sends it to the declared gate" "If the search errors" "${scope_sec}"
assert_contains "docs-only: zero selected tests is reported, not hidden" "no tests ran" "${scope_sec}"
assert_contains "docs-only: targeted checks reported as targeted" "Never write \"tests pass\" or \"verified\" without that qualifier" "${scope_sec}"
assert_contains "docs-only: the report says the declared gate did not run" "declared gate did not run" "${scope_sec}"
assert_contains "docs-only: no verdict is recorded for targeted checks" "Do not run \`verify-and-record.sh\`" "${scope_sec}"
assert_contains "docs-only: the declared gate stays the default when in doubt" "When in doubt" "${scope_sec}"

# --- The SHIP composition text must not overstate the verdict -------------------
# It said "REQUIRED: the push gate's verify-hardening check reads this artifact",
# but verify-hardening denies only on a FAILING verdict at HEAD and an absent one
# passes. config/default-triggers.json and config/fallback-registry.json are a
# PAIR: both must carry the same text.
_pv_purpose() { jq -r '.phase_compositions.SHIP.sequence[] | select(.step == "project-verification") | .purpose' "$1" 2>/dev/null; }
p_def="$(_pv_purpose "${PROJECT_ROOT}/config/default-triggers.json")"
p_fb="$(_pv_purpose "${PROJECT_ROOT}/config/fallback-registry.json")"
assert_not_empty "SHIP project-verification purpose is readable" "${p_def}"
assert_not_contains "SHIP text no longer says verify-hardening makes the verdict REQUIRED" \
    "REQUIRED: the push gate's verify-hardening check reads this artifact" "${p_def}"
assert_contains "SHIP text names routing governance as the leg that needs a clean verdict" "routing governance" "${p_def}"
assert_contains "SHIP text points docs-only branches at the skill's targeted checks" "docs-only branches the skill allows targeted checks" "${p_def}"
assert_contains "SHIP text keeps the straddled-commit warning" "gate-run-straddled-commit" "${p_def}"
assert_equals "SHIP text is identical in the fallback registry (paired)" "${p_def}" "${p_fb}"

print_summary
exit $?

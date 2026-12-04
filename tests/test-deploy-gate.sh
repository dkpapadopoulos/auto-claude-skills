#!/usr/bin/env bash
set -u
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$SCRIPT_DIR/test-helpers.sh"

section() {
    echo ""
    echo "--- $1 ---"
}

SKILL="$PROJECT_ROOT/skills/deploy-gate/SKILL.md"

section "Deploy Gate Skill Content"

# Frontmatter checks
assert_file_exists "SKILL.md exists" "$SKILL"
content="$(cat "$SKILL")"

assert_contains "has name field" "name: deploy-gate" "$content"
assert_contains "has role domain" "role: domain" "$content"
assert_contains "has phase SHIP" "phase: SHIP" "$content"
assert_contains "has priority 19" "priority: 19" "$content"
assert_contains "precedes openspec-ship" "openspec-ship" "$content"
assert_contains "requires verification" "verification-before-completion" "$content"

# Content checks
assert_contains "has CI status check" "CI Status" "$content"
assert_contains "has WIP check" "WIP" "$content"
assert_contains "has deploy-checklist.yml override" ".deploy-checklist.yml" "$content"
assert_contains "has output table" "Deploy Gate Results" "$content"
assert_not_contains "no kubectl reference" "kubectl" "$content"

section "deploy-gate CI check fails closed on absent CI"
assert_contains "deploy-gate treats absent CI as non-pass" "absent" "$content"
assert_contains "deploy-gate accepts local verification evidence" ".skill-project-verified-" "$content"

# #462: the CI check is the helper, whose behaviour tests/test-deploy-gate-checks.sh
# pins. These cells pin only that the skill calls it and no longer carries the
# repository-wide fallback that turned every non-green result into "success".
section "deploy-gate CI check reads the PR's own reported checks (#462)"
assert_contains "CI check calls the helper" \
    "<PLUGIN_ROOT>/skills/deploy-gate/scripts/reported-checks.sh" "$content"
assert_not_contains "no repository-wide latest-run fallback" "gh run list --limit" "$content"
assert_not_contains "no --fail-fast without --watch" "gh pr checks --fail-fast" "$content"
assert_contains "pass is labelled as reported checks, not readiness" \
    "reported PR checks passed" "$content"
assert_contains "local evidence follows absent only" \
    "only when the script exited 2 (\`absent\`)" "$content"
assert_contains "unavailable never opens the local path" "it never opens the local path" "$content"
assert_contains "absent opens the local path only without hosted CI" \
    "AND the repository has no hosted CI configured" "$content"
assert_contains "all-skipped blocks" "\`failed\`, \`missing\`, \`unconfigured\`, \`pending\` or \`skipped\`" "$content"
assert_contains "an exit-code override never opens the local path" \
    "never opens the local-verification path" "$content"
# A reported-checks pass is PARTIAL and never becomes a release GO while required
# checks are unevaluated (#462): one green reported check next to a required
# check that never reported must not read as release green.
assert_contains "skill never reports GO in this version" "**This version never reports GO.**" "$content"
assert_contains "exit 0 is PARTIAL, not PASS" "| 0 | \`passed\` | PARTIAL" "$content"
assert_contains "example result is readiness unverified" "**Result: release readiness unverified**" "$content"
assert_not_contains "example result is not PASS" "**Result: PASS**" "$content"
assert_not_contains "verification no longer gates a GO" "Before reporting GO" "$content"
# Any spelling of a GO verdict line, not only the old exact strings.
_go_lines="$(printf '%s\n' "$content" | grep -inE 'result[^a-z]*[: ]+[^a-z]*go([^a-z]|$)|verdict[^a-z]*[: ]+[^a-z]*go([^a-z]|$)|report(ing)? \*?\*?"?go"?\*?\*?([^a-z]|$)' \
    | grep -viE 'never (report(s)?|be) .?go|not go|must not be go' || true)"
assert_equals "no line reports a GO verdict" "" "$_go_lines"
assert_contains "checks are read by commit SHA" "reads every page of its head commit's checks by that commit's SHA" "$content"
assert_contains "a moved head or base means run again" "If the head or base moved, run the script again." "$content"
assert_not_contains "the 100-check limit is gone" "more than 100 checks" "$content"
assert_contains "missing is a blocking result" "| 1 | \`failed\`, \`missing\`, \`unconfigured\`, \`pending\` or \`skipped\` |" "$content"
# Fourth slice (#462): the release policy, and no vacuous pass.
assert_contains "nothing required is not a pass" "**no release-check policy configured** that this viewer can see" "$content"
assert_contains "unconfigured is never reported as a pass" "never report it as a pass" "$content"
assert_contains "policy read from the base branch tip" "The script reads it from the **base branch tip**" "$content"
assert_contains "a PR copy of the policy is not applied" "the base copy still applies" "$content"
assert_contains "declared checks never replace GitHub's" "never in place of them" "$content"
assert_contains "local mode is refused for now" "\`local\` is refused until local release evidence is evaluated" "$content"
assert_contains "the policy file never opens the local path" "the file never opens the local path below" "$content"
assert_contains "no PR is pr_required" "reports \`unavailable\` with the reason \`pr_required\`" "$content"
assert_contains "failed discovery is not no policy" "Discovery that could not complete is never \"no policy\"." "$content"
assert_contains "required lines are head evidence" "Read the \`required:\` lines as **head evidence**" "$content"
assert_contains "source unknown is not any source" "it is not \"any source\"" "$content"
assert_contains "none discovered is not proof" "it does not prove that no checks are required" "$content"
assert_contains "name-only evidence is labelled" "its passing evidence reads \`passed-by-name\`: say so when you report it" "$content"
assert_contains "required workflows make no-checks missing" "a head with no checks is \`missing\`, never \`absent\`" "$content"
assert_contains "description no longer promises green CI" \
    "to check the PR's reported CI checks" "$content"
assert_contains "no-PR behaviour is stated" \
    "Without a pull request the script reports \`unavailable\`" "$content"

# The override example gates on gh's buckets: plain `gh pr checks` exits 0 with a
# cancelled check or with every check skipped (gh 2.106.0).
assert_contains "override example gates on buckets" \
    "gh pr checks --json bucket --jq '[.[].bucket] | any(. == \"pass\") and all(. == \"pass\" or . == \"skipping\")'" "$content"
assert_not_contains "override example does not gate on plain gh pr checks" \
    "command: gh pr checks"$'\n' "$content"

section "deploy-gate local verification tightened acceptance"
assert_contains "CI fail-closed retained"                  "absent ≠ green"     "$content"
assert_contains "acceptance needs could_not_verify empty"  "could_not_verify"   "$content"
assert_contains "acceptance rejects suspect"               "gate_gaming_status" "$content"
assert_contains "acceptance requires exactly clean"        "exactly \`clean\`"  "$content"
assert_contains "acceptance rejects unverified"            "unverified"         "$content"

section "deploy-gate coverage_adequacy_status parity"
assert_contains "documents coverage_adequacy_status"          "coverage_adequacy_status" "$content"
assert_contains "suspect coverage_adequacy_status blocks"     "coverage_adequacy_status\` is **not \`suspect\`**" "$content"
assert_contains "unverified/absent coverage does not block"   "unverified\` or an absent \`coverage_adequacy_status\` does NOT block" "$content"

print_summary
exit $?

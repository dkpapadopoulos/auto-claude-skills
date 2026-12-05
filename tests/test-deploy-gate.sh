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

section "deploy-gate CI check fails closed when no checks are reported"
assert_contains "no checks is not a pass" "no checks ≠ green" "$content"
assert_not_contains "the push gate's verdict is not named as release evidence" ".skill-project-verified-<token>" "$content"
assert_contains "the push gate's verdict is refused as release evidence" \
    "Never accept the push gate's per-session verification verdict as release evidence" "$content"

# #462: the CI check is the helper, whose behaviour tests/test-deploy-gate-checks.sh
# pins. These cells pin only that the skill calls it and no longer carries the
# repository-wide fallback that turned every non-green result into "success".
section "deploy-gate CI check reads the PR's own reported checks (#462)"
assert_contains "CI check calls the helper" \
    "<PLUGIN_ROOT>/skills/deploy-gate/scripts/reported-checks.sh" "$content"
assert_not_contains "no repository-wide latest-run fallback" "gh run list --limit" "$content"
assert_not_contains "no --fail-fast without --watch" "gh pr checks --fail-fast" "$content"
assert_contains "pass is labelled as configured release evidence" \
    "configured release evidence satisfied" "$content"
assert_contains "a pass is not deployment authorization" "an evidence report, not deployment authorization" "$content"
assert_not_contains "no local path keyed on exit 2" "only when the script exited 2" "$content"
assert_contains "unavailable is never improved by local evidence" "Local evidence never improves it." "$content"
assert_not_contains "no agent judgment about hosted CI" "no hosted CI configured, you MAY accept" "$content"
assert_contains "all-skipped blocks" "\`failed\`, \`missing\`, \`unconfigured\`, \`pending\` or \`skipped\`" "$content"
assert_contains "only the helper judges policy, missing contexts and local evidence" \
    "only it reads the base-pinned release policy, reports required or declared contexts that are missing, and judges local release evidence" "$content"
# A reported-checks pass is PARTIAL and never becomes a release GO while required
# checks are unevaluated (#462): one green reported check next to a required
# check that never reported must not read as release green.
assert_contains "skill never reports GO" "This skill never reports GO." "$content"
assert_contains "exit 0 is configured release evidence" "| 0 | \`passed\` | PASS as **\"configured release evidence satisfied\"**" "$content"
assert_contains "example result is configured release evidence" "**Result: configured release evidence satisfied**" "$content"
assert_not_contains "the old cap is gone" "release readiness unverified" "$content"
assert_not_contains "example result is not PASS" "**Result: PASS**" "$content"
assert_not_contains "verification no longer gates a GO" "Before reporting GO" "$content"
# Any spelling of a GO verdict line, not only the old exact strings.
_go_lines="$(printf '%s\n' "$content" | grep -inE 'result[^a-z]*[: ]+[^a-z]*go([^a-z]|$)|verdict[^a-z]*[: ]+[^a-z]*go([^a-z]|$)|report(ing)? \*?\*?"?go"?\*?\*?([^a-z]|$)' \
    | grep -viE 'never (report(s)?|be) .?go|not go|must not be go' || true)"
assert_equals "no line reports a GO verdict" "" "$_go_lines"
assert_contains "checks are read by commit SHA" "reads every page of its head commit's checks by that commit's SHA" "$content"
assert_contains "a moved head or base means run again" "If the head, base or merge commit moved, or mergeability remained UNKNOWN, run the script again." "$content"
# Sixth slice (#462): the test merge commit can only block.
assert_contains "the merge commit can only block" "**The test merge commit: it can only block.**" "$content"
assert_contains "a merge pass never stands in for the head" "A pass there never stands in for the head's evidence" "$content"
assert_contains "policy-only contexts keep head scope" "a context declared only in \`.release-policy.yml\` is judged on the head alone" "$content"
assert_not_contains "the old disclaimer is gone" "statuses on the test merge commit are not evaluated" "$content"
assert_not_contains "the 100-check limit is gone" "more than 100 checks" "$content"
assert_contains "missing is a blocking result" "| 1 | \`failed\`, \`missing\`, \`unconfigured\`, \`pending\` or \`skipped\` |" "$content"
# Fourth slice (#462): the release policy, and no vacuous pass.
assert_contains "nothing required is not a pass" "**no release-check policy configured** that this viewer can see" "$content"
assert_contains "unconfigured is never reported as a pass" "never report it as a pass" "$content"
assert_contains "policy read from the base branch tip" "The script reads it from the **base branch tip**" "$content"
assert_contains "a PR copy of the policy is not applied" "the base copy still applies" "$content"
assert_contains "declared checks never replace GitHub's" "never in place of them" "$content"
assert_contains "verification modes" "\`verification.mode\` is \`hosted\` (the default) or \`local\`" "$content"
assert_contains "local mode only adds" "This only adds a requirement, the local gate" "$content"
assert_contains "no PR is pr_required" "reports \`unavailable\` with the reason \`pr_required\`" "$content"
assert_contains "failed discovery is not no policy" "Discovery that could not complete is never \"no policy\"." "$content"
assert_contains "required lines are head evidence" "Read the \`required:\` lines as **head evidence**" "$content"
assert_contains "source unknown is not any source" "it is not \"any source\"" "$content"
assert_contains "none discovered is not proof" "it does not prove that no checks are required" "$content"
assert_contains "name-only evidence is labelled" "its passing evidence reads \`passed-by-name\`: say so when you report it" "$content"
assert_contains "required workflows make no-checks missing" "a head with no checks is \`missing\`, never \`unconfigured\`" "$content"
assert_contains "unconfigured explains how to opt in" "or opt in to local release evidence with \`verification.mode: local\`" "$content"
assert_contains "description no longer promises green CI" \
    "to check the PR's reported CI checks" "$content"
assert_contains "no-PR behaviour is stated" \
    "Without a pull request the script reports \`unavailable\`" "$content"

# A project checklist adds checks; it never replaces the CI check (review of #470:
# `gh pr checks` in the override evaluated neither the release policy nor missing
# contexts, and replaced the helper).
override="$(printf '%s\n' "$content" | sed -n '/^## Project-Local Override/,/^## Output/p')"
assert_contains "override section found" "## Project-Local Override" "$override"
assert_contains "a project checklist adds checks" "read it and run its checks in addition to the defaults above" "$override"
assert_contains "it never replaces the CI check" "It never replaces check 1" "$override"
assert_not_contains "no instead-of wording" "instead of the defaults" "$override"
override_yaml="$(printf '%s\n' "$override" | sed -n '/^```yaml/,/^```$/p')"
assert_contains "override example found" "required:" "$override_yaml"
assert_not_contains "no CI command in the override example" "gh pr checks" "$override_yaml"
assert_not_contains "no run list in the override example" "gh run list" "$override_yaml"
assert_not_contains "no gh call at all in the override example" "gh " "$override_yaml"

section "deploy-gate local release evidence (#462 slice 5)"
assert_contains "the writer flag is named" "verify-and-record.sh --release --policy-base" "$content"
# #462 hardening: the writer can refuse at once and write nothing, so waiting for
# the record file could wait forever; the agent waits for the run to exit instead.
assert_not_contains "no wait on the record file"  "wait until the record file is rewritten" "$content"
assert_contains "wait for the run to exit"        "Wait for that run to exit, never for the record file" "$content"
assert_contains "a non-zero exit stops"           "Any other exit is a refusal or a failed run: report its output and stop." "$content"
assert_contains "comma names are refused"         "A command name in \`.verify.yml\` must not contain a comma" "$content"
assert_contains "shallow clones are named"        "In a shallow clone" "$content"
assert_contains "consistency, not authenticity"   "evidence consistency, not authenticity" "$content"
assert_contains "untracked artifacts remedy"      "add them to .gitignore" "$content"
assert_contains "report local lines verbatim"     "Report the \`local-gate:\` and \`local-gate-reason:\` lines verbatim" "$content"
assert_contains "hosted results are not improved" "never improved by local evidence" "$content"
assert_contains "the wrong checkout gets no writer run" "never run the writer anywhere else" "$content"
assert_not_contains "v1 acceptance rules are gone" "coverage_adequacy_status" "$content"
pv="$(cat "${PROJECT_ROOT}/skills/project-verification/SKILL.md")"
assert_not_contains "project-verification: deploy-gate no longer reads its verdict" \
    "deploy-gate may read it as local verification of record" "$pv"
assert_contains "project-verification: points to the release run" "verify-and-record.sh' --release --policy-base <base tip SHA>" "$pv"

print_summary
exit $?

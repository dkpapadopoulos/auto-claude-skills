#!/usr/bin/env bash
# test-agent-team-execution-content.sh — guards agent-team-execution's load-bearing
# contract: role structure, shared contracts, and the deadlock-prevention / red-flags
# safety sections that keep parallel specialist agents from colliding.
set -u
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
. "${SCRIPT_DIR}/test-helpers.sh"
echo "=== test-agent-team-execution-content.sh ==="

SKILL="${PROJECT_ROOT}/skills/agent-team-execution/SKILL.md"
assert_file_exists "agent-team-execution SKILL.md exists" "${SKILL}"
skill="$(cat "${SKILL}" 2>/dev/null)"

assert_contains "frontmatter name field"       "name: agent-team-execution" "${skill}"
assert_contains "mode selection present"       "## Mode Selection"          "${skill}"
assert_contains "roles present"                "## Roles"                   "${skill}"
assert_contains "shared contracts present"     "## Shared Contracts"        "${skill}"
assert_contains "deadlock-prevention present"  "## Deadlock Prevention"     "${skill}"
assert_contains "red flags present"            "## Red Flags"               "${skill}"

# A silent specialist is inspected before its task is reassigned. An agent can go
# idle without reporting, and reassigning on silence alone redoes whatever it had
# already finished. Every place that states the stall rule must carry the step:
# the Communication bullet and the Deadlock Prevention row, and the lead prompt's
# Stall Escalation list, which is the text the lead actually runs from.
stall_bullet="$(grep -F -- '- **Stall:**' "${SKILL}" || true)"
crash_row="$(grep -F -- '| Crashed specialist |' "${SKILL}" || true)"
assert_contains "stall bullet inspects before reassigning"   "before reassigning" "${stall_bullet}"
assert_contains "stall bullet names what to inspect"         "git diff"           "${stall_bullet}"
assert_contains "crashed-specialist row inspects first"      "inspects"           "${crash_row}"
assert_contains "crashed-specialist row reassigns remainder" "unfinished"         "${crash_row}"

LEAD="${PROJECT_ROOT}/skills/agent-team-execution/lead-prompt.md"
assert_file_exists "lead-prompt.md exists" "${LEAD}"
escalation="$(sed -n '/^### Stall Escalation/,/^---/p' "${LEAD}" 2>/dev/null)"
assert_contains "lead escalation inspects before replacing"   "git diff"        "${escalation}"
assert_contains "lead escalation replaces the remainder only" "only what is unfinished" "${escalation}"
# The silent specialist is shut down before a replacement gets its files, and the
# replacement (not the lead) submits to the Reviewer: the Reviewer sends REJECTED to
# the submitting specialist, so a lead-submitted task that fails review has no owner.
assert_contains "lead escalation shuts the silent specialist down first" "shutdown_request" "${escalation}"
assert_contains "replacement submits to the Reviewer itself"            "submits the whole task to the Reviewer itself" "${escalation}"
assert_not_contains "lead escalation no longer reassigns the same assignments" "with same assignments" "${escalation}"

print_summary

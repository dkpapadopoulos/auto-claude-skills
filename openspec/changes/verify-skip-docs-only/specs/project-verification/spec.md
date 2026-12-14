# project-verification: proportionate verification

## ADDED Requirements

### Requirement: A documentation-only branch is an exception to running the declared gate

This requirement is an exception to "Discover and run the repo's declared gate locally", which otherwise applies unchanged. The `project-verification` skill MAY direct the agent to run targeted checks instead of the declared gate on a branch whose changes, listed against its mainline, are non-empty and contain only documentation, after `gate-status.sh` shows routing governance does not apply and no verdict with failures is recorded at HEAD. A branch that adds or edits test files MUST run the declared gate, because the gate-gaming check runs only with it.

The skill MUST state that only routing governance requires a clean verdict, that verify-hardening refuses only a verdict reporting failures at HEAD, and that the push gate's VERIFY requirement is met by `verification-before-completion`, not by this skill. A targeted run MUST be reported as targeted, MUST say when no tests ran, MUST state that the declared gate did not run, and MUST NOT produce a verdict. The declared gate MUST remain the default when the condition is in doubt, when the test search fails, or when the user asks for it.

#### Scenario: The skill offers the exception with its conditions
- **GIVEN** `skills/project-verification/SKILL.md` and the reference it points docs-only branches to, `references/docs-only-branches.md`
- **WHEN** that reference is read
- **THEN** it names routing governance and gate-status's `6 routing governance` line, requires a non-empty documentation-only change list, sends a branch that adds or edits test files to the declared gate, says the VERIFY requirement comes from `verification-before-completion`, requires the report to say the declared gate did not run or that no tests ran, forbids running `verify-and-record.sh` for targeted commands, and keeps the declared gate as the default when in doubt

#### Scenario: The SHIP step does not overstate the verdict
- **GIVEN** the SHIP composition's `project-verification` step in `config/default-triggers.json`
- **WHEN** its purpose text is read
- **THEN** it does not say verify-hardening makes the verdict required, it names routing governance as the leg that needs a clean verdict, it points docs-only branches at the skill's targeted checks, and `config/fallback-registry.json` carries the identical text

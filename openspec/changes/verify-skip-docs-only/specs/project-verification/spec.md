# project-verification: proportionate verification

## ADDED Requirements

### Requirement: Docs-only branches may use targeted checks that are reported as targeted

The `project-verification` skill MUST state that only routing governance requires a clean verdict, and that verify-hardening refuses only a verdict reporting failures. It MAY direct the agent to run targeted checks instead of the declared gate on a branch whose diff contains only documentation and test files, but only after `gate-status.sh` shows routing governance does not apply. A targeted run MUST be reported as targeted, MUST state that the declared gate did not run, and MUST NOT produce a verdict. The declared gate MUST remain the default when the condition is in doubt or the user asks for it.

#### Scenario: The skill offers the targeted path with its conditions
- **GIVEN** `skills/project-verification/SKILL.md`
- **WHEN** its "Docs-only branches" section is read
- **THEN** it names routing governance, says verify-hardening refuses only a verdict that reports failures, requires confirmation with `gate-status.sh`, requires the report to say the declared gate did not run, forbids running `verify-and-record.sh` for targeted commands, and keeps the declared gate as the default when in doubt

#### Scenario: The SHIP step does not overstate the verdict
- **GIVEN** the SHIP composition's `project-verification` step in `config/default-triggers.json`
- **WHEN** its purpose text is read
- **THEN** it does not say verify-hardening makes the verdict required, it names routing governance as the leg that needs a clean verdict, and `config/fallback-registry.json` carries the identical text

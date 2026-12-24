## MODIFIED Requirements

### Requirement: Per-Skill Iteration Cap With Role-Allowlist Invariant

Trigger blocks in `config/default-triggers.json` MAY declare an optional `max_iterations: N` field. The activation hook (`hooks/skill-activation-hook.sh::_score_skills`) MUST honor this cap by skipping a matched skill when its prior-completion count in the session's composition state is ≥ N. The cap MUST be honored ONLY for skills with `role: domain` or `role: required`. Skills with `role: process` or `role: workflow` MUST NEVER be capped, regardless of any `max_iterations` value in their trigger block. This role-allowlist invariant MUST be hardcoded in the activation hook (not config-driven) so that override files cannot silently widen it.

#### Scenario: Domain skill at cap is skipped

- **GIVEN** a skill with `role: domain` and `max_iterations: 1` (such as `agent-team-review`)
- **AND** the session composition state lists the skill once in `.completed`
- **WHEN** a subsequent prompt matches the skill's trigger
- **THEN** the activation hook MUST skip the skill (no entry in `RESULTS`)
- **AND** under `SKILL_EXPLAIN=1` MUST emit `[max-iter] skipping <skill> (<count> of <cap>)` to stderr

#### Scenario: Required skill at cap is skipped

- **GIVEN** a skill with `role: required` and `max_iterations: 1`
- **AND** the session composition state lists the skill once in `.completed`
- **WHEN** a subsequent prompt matches the skill's trigger
- **THEN** the activation hook MUST skip the skill

#### Scenario: Process skill bypasses cap regardless of config

- **GIVEN** a skill with `role: process` and `max_iterations: 1` (deliberate misconfiguration)
- **AND** the session composition state lists the skill once in `.completed`
- **WHEN** a subsequent prompt matches the skill's trigger
- **THEN** the activation hook MUST NOT skip the skill (role-allowlist invariant)
- **AND** the skill MUST appear normally in `RESULTS`

#### Scenario: Workflow skill bypasses cap regardless of config

- **GIVEN** a skill with `role: workflow` (such as `verification-before-completion`, `openspec-ship`, or `finishing-a-development-branch`) and `max_iterations: 1`
- **WHEN** a subsequent prompt matches the skill's trigger after prior completion
- **THEN** the activation hook MUST NOT skip the skill

#### Scenario: Sessionless invocation never caps

- **GIVEN** the activation hook runs without `_SESSION_TOKEN` set (test or dry run)
- **WHEN** any skill with `max_iterations` is matched
- **THEN** the cap check MUST be bypassed (no composition state to consult)

#### Scenario: Missing composition state file fails open

- **GIVEN** `_SESSION_TOKEN` is set but the composition state file does not exist
- **WHEN** a domain or required skill with `max_iterations` is matched
- **THEN** the cap check MUST be bypassed (no count available)
- **AND** the skill MUST be allowed to fire

#### Scenario: Push gate is independent of iteration cap

- **GIVEN** the iteration cap has skipped one or more advisory lenses on the current branch
- **WHEN** the contributor attempts `git push`
- **THEN** the push gate (`hooks/openspec-guard.sh`) MUST evaluate composition state independently
- **AND** the cap-skip event MUST NOT cause the push gate to allow an incomplete SHIP composition


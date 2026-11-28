## MODIFIED Requirements

### Requirement: Discover and run the repo's declared gate locally

The `project-verification` skill MUST discover the repository's declared test/lint/type gate using a deterministic-first ladder — (1) `.verify.yml`, (2) manifest-standard targets, (3) a bounded classifier over the `CLAUDE.md` `## Commands` table, (4) prompt the user — and MUST run the discovered command(s) on the local device. It MUST NOT require the user to author per-project config in the common case where a `.verify.yml` is absent but a declared gate is deterministically resolvable. When discovery is ambiguous (0 or ≥2 candidates survive the classifier) it MUST surface the candidates and offer to write `.verify.yml`, and MUST NOT silently guess.

#### Scenario: Declared gate discovered from CLAUDE.md and run locally with no per-project config
- **GIVEN** a repository whose `CLAUDE.md` `## Commands` table declares test, lint, and type commands and which has no `.verify.yml`
- **WHEN** the skill runs
- **THEN** it MUST execute the declared commands locally
- **AND** it MUST produce a structured result containing `substrate`, `passed`, `failed`, `command`, and `output_excerpt`
- **AND** it MUST NOT require any per-project configuration file to be authored first

#### Scenario: Ambiguous command table prompts instead of guessing
- **GIVEN** a `CLAUDE.md` `## Commands` table in which zero rows, or two or more rows, survive the classifier (for example two rows that each describe a full test run)
- **WHEN** the skill runs
- **THEN** the skill MUST present the candidate commands to the user
- **AND** it MUST offer to persist the chosen command(s) to `.verify.yml`
- **AND** it MUST NOT execute an unconfirmed guess

#### Scenario: A single surviving row is used without asking
- **GIVEN** a `CLAUDE.md` `## Commands` table that lists one full-suite command alongside non-gate peers the classifier excludes (a syntax check and a debug invocation)
- **WHEN** the classifier leaves exactly one surviving row
- **THEN** the skill MUST use that row as the gate
- **AND** it MUST NOT ask the user to choose between it and the excluded rows

#### Scenario: `.verify.yml` overrides discovery
- **GIVEN** a repository containing a `.verify.yml` with `substrate: local` and a `commands` list
- **WHEN** the skill runs
- **THEN** it MUST use the `.verify.yml` commands verbatim
- **AND** it MUST NOT consult the lower ladder rungs


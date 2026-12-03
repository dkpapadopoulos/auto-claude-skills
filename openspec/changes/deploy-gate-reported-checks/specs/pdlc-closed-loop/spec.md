## MODIFIED Requirements

### Requirement: deploy-gate fails closed on absent or broken CI

The `deploy-gate` CI check MUST classify the checks GitHub reports on the pull request's head commit, read together with the PR's head SHA from a single response, as passed, failed, pending, absent or unavailable, and MUST treat every result other than passed as a FAILURE. It MUST NOT consult a repository-wide run list (such as `gh run list`) or any run not reported on that pull request, and MUST NOT take a verdict from an exit code that does not distinguish these results. Absent (no checks reported) MUST NOT be read as "nothing blocking → ship". Unavailable (the query failed, or the response was unreadable or held a value the check does not recognise) MUST be reported with its reason and MUST NOT be treated as absent. Skipped and neutral checks MUST NOT block and MUST be named. A pass MUST be reported as "reported PR checks passed" and MUST NOT be presented as release readiness, because required checks that never reported and statuses on the test merge commit are not evaluated. This is the design's only model-independent hard signal and MUST key on the external CI result rather than on any artifact the gated agent can write.

#### Scenario: Zero CI checks fails the gate
- **GIVEN** a pull request on which GitHub reports no checks
- **WHEN** the deploy-gate CI check runs
- **THEN** the check MUST report FAIL with an explicit "absent ≠ green" message
- **AND** deploy-gate MUST NOT proceed to `openspec-ship`

#### Scenario: Zero-step CI job fails the gate
- **GIVEN** a check that concluded almost immediately having executed zero steps (e.g. a billing-blocked runner), reported with a non-success conclusion such as failure or startup failure
- **WHEN** the deploy-gate CI check runs
- **THEN** the check MUST report FAIL rather than reading the run as a pass

#### Scenario: A failed PR check is not masked by an unrelated green run
- **GIVEN** a pull request with one failed check among passing ones
- **AND** a newer successful Actions run in the repository for another branch or commit
- **WHEN** the deploy-gate CI check runs
- **THEN** the check MUST report FAIL and name the failed check
- **AND** it MUST NOT consult the repository-wide run

#### Scenario: A pending check blocks
- **GIVEN** a pull request with a check that has not finished
- **WHEN** the deploy-gate CI check runs
- **THEN** the check MUST report FAIL and name the unfinished check

#### Scenario: A failed query is unavailable, not absent
- **GIVEN** the check query fails (authentication, network, rate limit, or no pull request for the branch)
- **WHEN** the deploy-gate CI check runs
- **THEN** the check MUST report FAIL as unavailable with the query's reason
- **AND** it MUST NOT be treated as absent

#### Scenario: A pass is labelled as reported checks
- **GIVEN** every reported check passed, some of them skipped or neutral
- **WHEN** the deploy-gate CI check runs
- **THEN** the check MUST report "reported PR checks passed" with the head SHA and name the skipped and neutral checks
- **AND** it MUST NOT present the result as release readiness

### Requirement: deploy-gate accepts a fresh local verification as the verification of record

When the deploy-gate CI check's result is absent (no checks reported), and only then, the check MUST be able to accept a fresh `~/.claude/.skill-project-verified-<token>` evidence artifact with no entries in `failed` as the local verification of record, recording that verification occurred on substrate `local`. An unavailable result MUST NOT open this path: a hosted CI outage or a failed query is not the absence of CI. This acceptance is for surfacing local-vs-hosted provenance to the human; it MUST NOT be presented as a non-bypassable enforcement gate, since the artifact is model-writable.

#### Scenario: Local verification evidence surfaces when CI is absent
- **GIVEN** the CI check's result is absent AND a fresh `~/.claude/.skill-project-verified-<token>` exists with an empty `failed` list
- **WHEN** the deploy-gate CI check runs
- **THEN** the gate MUST report the verification as performed on substrate `local` with provenance noted
- **AND** the gate MUST still surface that hosted CI was absent rather than claiming hosted-CI green

#### Scenario: An unavailable result does not open the local path
- **GIVEN** the CI check's result is unavailable AND a fresh, clean `~/.claude/.skill-project-verified-<token>` exists
- **WHEN** the deploy-gate CI check runs
- **THEN** the gate MUST report FAIL with the query's reason
- **AND** it MUST NOT accept the local evidence in place of the hosted result

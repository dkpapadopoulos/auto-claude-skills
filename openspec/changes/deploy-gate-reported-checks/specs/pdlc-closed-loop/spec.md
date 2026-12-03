## MODIFIED Requirements

### Requirement: deploy-gate fails closed on absent or broken CI

The `deploy-gate` CI check MUST classify the checks GitHub reports on the pull request's head commit, read together with the PR's head SHA from a single response, as passed, failed, pending, skipped, absent or unavailable, and MUST treat every result other than passed as a FAILURE. It MUST NOT consult a repository-wide run list (such as `gh run list`) or any run not reported on that pull request, and MUST NOT take a pass from an exit code that can be zero while a check has failed. Absent (no checks reported) MUST NOT be read as "nothing blocking → ship". Unavailable (the query failed, there was no pull request, more than 100 checks were reported, or the response was unreadable or held a value the check does not recognise) MUST be reported with its reason and MUST NOT be treated as absent. More than 100 checks is unavailable because the GitHub CLI reads every page after the first from the newest commit of the pull request, so those checks may not belong to the head SHA read with the first page. Skipped and neutral checks MUST NOT block when at least one check succeeded, and MUST be named; when every reported check was skipped or neutral, nothing ran, and the result MUST be skipped, which blocks and is not absent. A run that reports success having executed zero steps cannot be told from a real success through the reported checks, and this check does not detect it. A pass MUST be reported as "reported PR checks passed" and MUST NOT be presented as release readiness, because required checks that never reported and statuses on the test merge commit are not evaluated: while they are not evaluated, the overall deploy-gate result MUST be at most "release readiness unverified" and MUST NOT be GO. This is the design's only model-independent hard signal and MUST key on the external CI result rather than on any artifact the gated agent can write.

#### Scenario: Zero CI checks fails the gate
- **GIVEN** a pull request on which GitHub reports no checks
- **WHEN** the deploy-gate CI check runs
- **THEN** the check MUST report FAIL with an explicit "absent ≠ green" message
- **AND** deploy-gate MUST NOT proceed to `openspec-ship`

#### Scenario: Zero-step CI job fails the gate
- **GIVEN** a check that concluded almost immediately having executed zero steps (e.g. a billing-blocked runner), which GitHub reports with a non-success conclusion such as failure or startup failure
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
- **GIVEN** at least one reported check succeeded and the rest were skipped or neutral
- **WHEN** the deploy-gate CI check runs
- **THEN** the check MUST report "reported PR checks passed" with the head SHA and name the skipped and neutral checks
- **AND** it MUST NOT present the result as release readiness
- **AND** the overall deploy-gate result MUST be "release readiness unverified", never GO

#### Scenario: More than 100 checks is unavailable
- **GIVEN** a pull request with more than 100 reported checks, all passing
- **WHEN** the deploy-gate CI check runs
- **THEN** the check MUST report FAIL as unavailable, saying the later pages may belong to a newer commit

#### Scenario: Every check skipped is not a pass
- **GIVEN** a pull request whose every reported check was skipped or neutral
- **WHEN** the deploy-gate CI check runs
- **THEN** the check MUST report FAIL because nothing ran
- **AND** it MUST NOT treat the result as absent

### Requirement: deploy-gate accepts a fresh local verification as the verification of record

When no hosted CI is configured, shown by the CI check's result being absent (no checks reported) and by the repository having no CI that reports to GitHub, and only then, the check MUST be able to accept a fresh `~/.claude/.skill-project-verified-<token>` evidence artifact with no entries in `failed` as the local verification of record, recording that verification occurred on substrate `local`. An unavailable result MUST NOT open this path: a hosted CI outage or a failed query is not the absence of CI. Neither does an absent result where CI is configured but has not reported yet (just after a push, a path-filtered workflow, a run awaiting approval). This acceptance is for surfacing local-vs-hosted provenance to the human; it MUST NOT be presented as a non-bypassable enforcement gate, since the artifact is model-writable.

#### Scenario: Local verification evidence surfaces when CI is absent
- **GIVEN** no hosted CI is configured, so the CI check's result is absent, AND a fresh `~/.claude/.skill-project-verified-<token>` exists with an empty `failed` list
- **WHEN** the deploy-gate CI check runs
- **THEN** the gate MUST report the verification as performed on substrate `local` with provenance noted
- **AND** the gate MUST still surface that hosted CI was absent rather than claiming hosted-CI green

#### Scenario: An unavailable result does not open the local path
- **GIVEN** the CI check's result is unavailable AND a fresh, clean `~/.claude/.skill-project-verified-<token>` exists
- **WHEN** the deploy-gate CI check runs
- **THEN** the gate MUST report FAIL with the query's reason
- **AND** it MUST NOT accept the local evidence in place of the hosted result

#### Scenario: Configured CI that has not reported yet does not open the local path
- **GIVEN** the repository has hosted CI configured AND the CI check's result is absent because no check has reported yet
- **WHEN** the deploy-gate CI check runs
- **THEN** the gate MUST report FAIL and say to wait for the checks
- **AND** it MUST NOT accept local evidence in place of the hosted result

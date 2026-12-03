## MODIFIED Requirements

### Requirement: deploy-gate fails closed on absent or broken CI

The `deploy-gate` CI check MUST classify the checks GitHub reports on the pull request's head commit, reading every page of them by that commit's SHA, as passed, failed, pending, skipped, absent or unavailable, and MUST treat every result other than passed as a FAILURE. It MUST NOT consult a repository-wide run list (such as `gh run list`) or any run not reported on that pull request, and MUST NOT take a pass from an exit code that can be zero while a check has failed. Absent (no checks reported) MUST NOT be read as "nothing blocking → ship". The check MUST resolve the pull request once, keep its host, owner, repository and number, and read every page of checks from that repository by the head SHA, so no page can belong to another commit. Unavailable (the query failed, there was no pull request, the commit could not be read, the pages were inconsistent, the head moved during the read, more than 2,000 checks were reported, or the response was unreadable or held a value the check does not recognise) MUST be reported with its reason and MUST NOT be treated as absent. Pages are inconsistent when any page carries errors or a different commit, the total count changes between pages or differs from the number collected, a node ID repeats, a page that advertises more has no well-formed new cursor or no nodes, or any page after the first comes back empty. A check list that exists but holds no checks is unavailable, not absent, because checks may simply not have reported yet; only a commit with no check list at all is absent. The read is not an atomic snapshot: check runs can change state while it runs, and the check MUST NOT claim otherwise. Skipped and neutral checks MUST NOT block when at least one check succeeded, and MUST be named; when every reported check was skipped or neutral, nothing ran, and the result MUST be skipped, which blocks and is not absent. A run that reports success having executed zero steps cannot be told from a real success through the reported checks, and this check does not detect it. A pass MUST be reported as "reported PR checks passed" and MUST NOT be presented as release readiness, because required checks that never reported and statuses on the test merge commit are not evaluated: while they are not evaluated, the overall deploy-gate result MUST be at most "release readiness unverified" and MUST NOT be GO. This is the design's only model-independent hard signal and MUST key on the external CI result rather than on any artifact the gated agent can write.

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

#### Scenario: Checks beyond the first page are read from the same commit
- **GIVEN** a pull request whose head commit has more than 100 reported checks, all passing
- **WHEN** the deploy-gate CI check runs
- **THEN** every page MUST be requested by the head SHA
- **AND** the check MUST report "reported PR checks passed" for that SHA

#### Scenario: Inconsistent pages are unavailable
- **GIVEN** a read whose pages disagree on the total count, repeat a node ID, repeat or malform a cursor, or include an empty page after the first
- **WHEN** the deploy-gate CI check runs
- **THEN** the check MUST report FAIL as unavailable with the reason

#### Scenario: More than 2,000 checks is unavailable
- **GIVEN** a head commit whose checks need more than 20 pages of 100
- **WHEN** the deploy-gate CI check runs
- **THEN** the check MUST stop after 20 pages and report FAIL as unavailable, stating the count GitHub reported

#### Scenario: A check list with no checks is not absence
- **GIVEN** a head commit whose check list exists but holds no checks
- **WHEN** the deploy-gate CI check runs
- **THEN** the check MUST report FAIL as unavailable
- **AND** it MUST NOT be treated as absent

#### Scenario: A commit that cannot be read is unavailable
- **GIVEN** the commit query returns no data, an error, or an object that is not the head commit
- **WHEN** the deploy-gate CI check runs
- **THEN** the check MUST report FAIL as unavailable
- **AND** it MUST NOT be treated as absent

#### Scenario: A head that moved during the read is unavailable
- **GIVEN** the pull request's head changes between resolving the pull request and the end of the read
- **WHEN** the deploy-gate CI check runs
- **THEN** the check MUST report FAIL as unavailable, naming both SHAs

#### Scenario: Every check skipped is not a pass
- **GIVEN** a pull request whose every reported check was skipped or neutral
- **WHEN** the deploy-gate CI check runs
- **THEN** the check MUST report FAIL because nothing ran
- **AND** it MUST NOT treat the result as absent

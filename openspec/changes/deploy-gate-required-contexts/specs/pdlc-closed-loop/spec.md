## MODIFIED Requirements

### Requirement: deploy-gate fails closed on absent or broken CI

The `deploy-gate` CI check MUST classify the checks GitHub reports on the pull request's head commit, reading every page of them by that commit's SHA, as passed, failed, pending, skipped, missing, absent or unavailable, and MUST treat every result other than passed as a FAILURE. Missing means a required context discovered for the base branch has no eligible evidence on the head commit (see the required-context requirement). It MUST NOT consult a repository-wide run list (such as `gh run list`) or any run not reported on that pull request, and MUST NOT take a pass from an exit code that can be zero while a check has failed. Absent (no checks reported and no required context discovered) MUST NOT be read as "nothing blocking → ship"; when required contexts were discovered and nothing reported, the result is missing, not absent. The check MUST resolve the pull request once, keep its host, owner, repository and number, and read every page of checks from that repository by the head SHA, so no page can belong to another commit. Unavailable (the query failed, there was no pull request, the commit could not be read, the pages were inconsistent, the head moved during the read, more than 2,000 checks were reported, or the response was unreadable or held a value the check does not recognise) MUST be reported with its reason and MUST NOT be treated as absent. Pages are inconsistent when any page carries errors or a different commit, the total count changes between pages or differs from the number collected, a node ID repeats, a page that advertises more has no well-formed new cursor or no nodes, or any page after the first comes back empty. A check list that exists but holds no checks is unavailable, not absent, because checks may simply not have reported yet; only a commit with no check list at all is absent. The read is not an atomic snapshot: check runs can change state while it runs, and the check MUST NOT claim otherwise. Skipped and neutral checks MUST NOT block when at least one check succeeded, and MUST be named; when every reported check was skipped or neutral, nothing ran, and the result MUST be skipped, which blocks and is not absent. A run that reports success having executed zero steps cannot be told from a real success through the reported checks, and this check does not detect it. A pass MUST be reported as "reported PR checks passed" and MUST NOT be presented as release readiness, because how GitHub itself evaluates required checks and statuses on the test merge commit are not evaluated: while they are not evaluated, the overall deploy-gate result MUST be at most "release readiness unverified" and MUST NOT be GO. This is the design's only model-independent hard signal and MUST key on the external CI result rather than on any artifact the gated agent can write.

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

## ADDED Requirements

### Requirement: deploy-gate inventories required contexts and reports head evidence for them

The `deploy-gate` CI check MUST discover the required status-check contexts configured for the pull request's base branch and report, for each, the evidence on the head commit. It MUST read rulesets through the branch-rules endpoint (all applicable active rules, including organization rules) and classic branch protection through the base ref: the full classic rule with its app constraints when the viewer can read it, otherwise only the context names the viewer is shown. It MUST confirm the base branch exists, and MUST re-read the base branch with the head at the end, reporting unavailable if the pull request was retargeted.

Each requirement MUST carry its source constraint: any source, a specific app, or unknown (a classic context known only by name). A context known only by name MUST NOT be reported as accepting any source: it is matched by name, its source is not checked, and passing evidence for it MUST be reported as passed-by-name, saying that the source was not checked. A requirement is matched against check runs by exact name and against commit statuses by context compared without case. For an app-constrained requirement only check runs from that app count; a commit status cannot be attributed to an app and MUST be reported as source-unverified, and only check runs from another app MUST be reported as source-mismatch. Per requirement the evidence is passed (all counted evidence succeeded, was skipped or neutral), passed-by-name, failed, pending, missing, source-mismatch, source-unverified or unknown; an unrecognised state MUST never count as passed. The wording MUST be head evidence, not that GitHub's requirement is met, because event eligibility, the latest suite per workflow and test-merge-commit evidence are not evaluated.

The overall result MUST put a known failure first, then unavailable (including source-unverified, unknown evidence and any policy read that failed), then missing (including source-mismatch), then pending; a missing required context is not hidden by unrelated running checks. When no required context is discovered, the check MUST say so together with how much of the policy it could see, and MUST NOT claim that none is configured when classic protection was visible only as names or not at all. Merge-queue, required-workflow and code-scanning rules MUST be reported as present and not evaluated, and a required-workflow or code-scanning rule means checks are expected: a head with no checks MUST then be missing, not absent. The overall release verdict stays at most "release readiness unverified".

#### Scenario: A required context with no evidence is missing
- **GIVEN** a base branch whose ruleset requires a context that no check on the head commit reports
- **WHEN** the deploy-gate CI check runs
- **THEN** the context MUST be reported missing and the result MUST be missing, even while other checks are pending

#### Scenario: A context known only by name does not accept any source
- **GIVEN** classic protection visible to the viewer only as context names
- **WHEN** the deploy-gate CI check runs
- **THEN** each requirement MUST be reported with an unknown source, not as any source
- **AND** passing evidence for it MUST be reported as passed-by-name, stating that its source was not checked

#### Scenario: An app-pinned context is met only by that app's check run
- **GIVEN** a ruleset that pins a context to one app
- **WHEN** the head reports that context only from another app, or only as a commit status
- **THEN** the check MUST report source-mismatch or source-unverified respectively, and MUST NOT report the context as passed

#### Scenario: No required context discovered is not proof that none is configured
- **GIVEN** no ruleset requires a context and classic protection is not readable by the viewer
- **WHEN** the deploy-gate CI check runs
- **THEN** the check MUST report that no required context was discovered and how much of the policy it could see

#### Scenario: A base branch that does not exist or was retargeted is unavailable
- **GIVEN** the base branch cannot be found, or the pull request's base changes during the read
- **WHEN** the deploy-gate CI check runs
- **THEN** the check MUST report FAIL as unavailable

#### Scenario: Merge queue, required workflows and code scanning are reported, not evaluated
- **GIVEN** a base branch with a merge-queue, required-workflow or code-scanning rule
- **WHEN** the deploy-gate CI check runs
- **THEN** the check MUST report the rule as present and not evaluated

#### Scenario: A required-workflow rule with nothing reported is missing
- **GIVEN** a base branch with a required-workflow or code-scanning rule and a head commit with no checks
- **WHEN** the deploy-gate CI check runs
- **THEN** the result MUST be missing, not absent

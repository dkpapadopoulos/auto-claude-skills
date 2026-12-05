## MODIFIED Requirements

### Requirement: deploy-gate fails closed on absent or broken CI

The `deploy-gate` CI check MUST classify the checks GitHub reports on the pull request's head commit, reading every page of them by that commit's SHA, as passed, failed, pending, skipped, missing, unconfigured or unavailable, and MUST treat every result other than passed as a FAILURE. Missing means a required context discovered for the base branch has no eligible evidence on the head commit (see the required-context requirement), and so does a context declared in the release policy (see the release-policy requirement). Unconfigured replaces a pass when no context is required or declared: no release-check policy that the check can see requires anything it evaluates. A required-workflow or code-scanning rule alone is reported but not evaluated, so it cannot make a pass either. Passed therefore needs at least one required or declared context; an empty set MUST NOT pass vacuously. It MUST NOT consult a repository-wide run list (such as `gh run list`) or any run not reported on that pull request, and MUST NOT take a pass from an exit code that can be zero while a check has failed. No checks reported, with no required context discovered and none declared in the release policy, MUST NOT be read as "nothing blocking → ship": the result is unconfigured, and its reason MUST say that checks may not have reported yet. When required contexts were discovered or declared and nothing reported, the result is missing. A repository that declares local verification has a declared requirement, the local gate, so this case is then decided by it (see the local-evidence requirement). The check MUST resolve the pull request once, keep its host, owner, repository and number, and read every page of checks from that repository by the head SHA, so no page can belong to another commit. Unavailable (the query failed, there was no pull request, the commit could not be read, the pages were inconsistent, the head moved during the read, more than 2,000 checks were reported, the response was unreadable or held a value the check does not recognise, or the release policy could not be read or is invalid) MUST be reported with its reason and MUST NOT be treated as unconfigured. Pages are inconsistent when any page carries errors or a different commit, the total count changes between pages or differs from the number collected, a node ID repeats, a page that advertises more has no well-formed new cursor or no nodes, or any page after the first comes back empty. A check list that exists but holds no checks is unavailable, because checks may simply not have reported yet; only a commit with no check list at all counts as having no checks reported. The read is not an atomic snapshot: check runs can change state while it runs, and the check MUST NOT claim otherwise. Skipped and neutral checks MUST NOT block when at least one check succeeded, and MUST be named; when every reported check was skipped or neutral, nothing ran, and the result MUST be skipped, which blocks. In local mode with no hosted context required or declared, such checks are neutral instead, because the local gate is the evidence that something ran (see the local-evidence requirement). A run that reports success having executed zero steps cannot be told from a real success through the reported checks, and this check does not detect it. A pass MUST be reported as "configured release evidence satisfied", naming the candidate (head) SHA, the test merge commit SHA when one was read, and the base branch with the policy tip SHA, and MUST be presented as an evidence report, not deployment authorization. Evidence on the test merge commit can only block (see the required-context requirement), and the pass MUST say so, describing the agreement with GitHub as measured (github.com, any-source ruleset requirements, loose mode, 2026-12-05), not as GitHub's general rule. Event eligibility and the latest suite per workflow are not evaluated, and the pass MUST say so; the word GO MUST NOT be used. The hosted part MUST key on the external CI result rather than on any artifact the gated agent can write; local evidence, when a repository opts in, only adds a requirement and never stands in for a hosted one. A project-local checklist (`.deploy-checklist.yml`) MAY add checks around this one but MUST NOT replace it or substitute another CI command, because no other command evaluates the release policy, missing contexts or local evidence.

#### Scenario: Zero CI checks fails the gate
- **GIVEN** a pull request on which GitHub reports no checks
- **WHEN** the deploy-gate CI check runs
- **THEN** the check MUST report FAIL as unconfigured, saying that no checks are reported, that they may not have reported yet, and that this is not a pass
- **AND** deploy-gate MUST NOT proceed to `openspec-ship`

#### Scenario: A project checklist does not replace the CI check
- **GIVEN** a repository with a `.deploy-checklist.yml`
- **WHEN** deploy-gate runs
- **THEN** the CI check MUST still be the release-evidence helper, and the project's checks MUST run in addition to it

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

#### Scenario: A failed query is unavailable, not unconfigured
- **GIVEN** the check query fails (authentication, network, rate limit, or no pull request for the branch)
- **WHEN** the deploy-gate CI check runs
- **THEN** the check MUST report FAIL as unavailable with the query's reason
- **AND** it MUST NOT be treated as unconfigured

#### Scenario: A pass is labelled as configured release evidence
- **GIVEN** at least one reported check succeeded and the rest were skipped or neutral
- **AND** a required or declared context has passing head evidence
- **WHEN** the deploy-gate CI check runs
- **THEN** the check MUST report "configured release evidence satisfied" with the head SHA, the base branch and the policy tip SHA, and name the skipped and neutral checks
- **AND** it MUST say that this is an evidence report, not deployment authorization, and name what is not evaluated
- **AND** it MUST NOT use the word GO

#### Scenario: Checks beyond the first page are read from the same commit
- **GIVEN** a pull request whose head commit has more than 100 reported checks, all passing
- **AND** a required or declared context among them
- **WHEN** the deploy-gate CI check runs
- **THEN** every page MUST be requested by the head SHA
- **AND** the check MUST report a pass for that SHA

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
- **AND** it MUST NOT be treated as having no checks reported

#### Scenario: A commit that cannot be read is unavailable
- **GIVEN** the commit query returns no data, an error, or an object that is not the head commit
- **WHEN** the deploy-gate CI check runs
- **THEN** the check MUST report FAIL as unavailable
- **AND** it MUST NOT be treated as unconfigured

#### Scenario: A head that moved during the read is unavailable
- **GIVEN** the pull request's head changes between resolving the pull request and the end of the read
- **WHEN** the deploy-gate CI check runs
- **THEN** the check MUST report FAIL as unavailable, naming both SHAs

#### Scenario: Every check skipped is not a pass
- **GIVEN** a pull request in hosted mode whose every reported check was skipped or neutral
- **WHEN** the deploy-gate CI check runs
- **THEN** the check MUST report FAIL because nothing ran
- **AND** it MUST NOT treat the result as passed or unconfigured

### Requirement: deploy-gate inventories required contexts and reports head evidence for them

The `deploy-gate` CI check MUST discover the required status-check contexts configured for the pull request's base branch and report, for each, the evidence on the head commit. It MUST read rulesets through the branch-rules endpoint (all applicable active rules, including organization rules) and classic branch protection through the base ref: the full classic rule with its app constraints when the viewer can read it, otherwise only the context names the viewer is shown. It MUST confirm the base branch exists, and MUST re-read the base branch with the head at the end, reporting unavailable if the pull request was retargeted.

Each requirement MUST carry its source constraint: any source, a specific app, or unknown (a classic context known only by name). A context known only by name MUST NOT be reported as accepting any source: it is matched by name, its source is not checked, and passing evidence for it MUST be reported as passed-by-name, saying that the source was not checked. A requirement is matched against check runs by exact name and against commit statuses by context compared without case. For an app-constrained requirement only check runs from that app count; a commit status cannot be attributed to an app and MUST be reported as source-unverified, and only check runs from another app MUST be reported as source-mismatch. Per requirement the evidence is passed (all counted evidence succeeded, was skipped or neutral), passed-by-name, failed, pending, missing, source-mismatch, source-unverified or unknown; an unrecognised state MUST never count as passed. The wording MUST be observed evidence, not that GitHub's requirement is met, because event eligibility and the latest suite per workflow are not evaluated.

When a ruleset or classic protection requires at least one context, the check MUST also read the pull request's test merge commit: the merge commit GitHub currently exposes for the pull request (its potential merge commit), through the same host, owner, repository and number, with its mergeability and parents. It MUST read every page of that commit's checks by its SHA with the same validation as the head's. When no context is required by a ruleset or classic protection, it MUST NOT read the test merge commit, and MUST say so. Evidence on the test merge commit can only block (block-only): for each requirement discovered from GitHub, the evidence on the test merge commit that matches the requirement's name, by the same matching rules and source constraint, MUST block when it is failed or pending, and MUST NOT change the requirement's head evidence when it passed. A requirement MUST NOT pass on evidence from the test merge commit alone; when the head has no eligible evidence it is missing, and the check MUST say that evidence on the test merge commit is not accepted in its place. For an app-pinned requirement, same-named evidence on the test merge commit from no matching app (another app's check run, or a status) MUST be reported as undetermined, which is unavailable. A requirement declared only in the release policy MUST be judged on the head alone. A requirement with evidence on the test merge commit MUST report that evidence's state. Checks on the test merge commit that match no requirement discovered from GitHub MUST be listed as information and MUST NOT block; any failed or pending check reported on the head still blocks. A test merge commit whose base parent is not the base tip that was read MUST be reported as currently exposed by GitHub and built on an older base, and MUST NOT block by itself. A pull request with no test merge commit because it conflicts with the base, or because it is not open, is judged on the head, and the reason MUST be reported. Mergeability that remains UNKNOWN after a bounded number of reads, a test merge commit whose parents are not exactly the base parent and the head, or whose checks cannot be read consistently, and a test merge commit, mergeability or pull request state that changed during the read MUST be unavailable, ranked after a known failure so that they never hide it. The check MUST NOT use GitHub's per-context `isRequired` flag as the authority, because it was measured to disagree with the evaluation on the case of a status context.

The overall result MUST put a known failure first, then unavailable (including source-unverified, unknown evidence and any policy read that failed), then missing (including source-mismatch), then pending; a missing required context is not hidden by unrelated running checks. When no required context is discovered, the check MUST say so together with how much of the policy it could see, and MUST NOT claim that none is configured when classic protection was visible only as names or not at all. Merge-queue, required-workflow and code-scanning rules MUST be reported as present and not evaluated, and a required-workflow or code-scanning rule means checks are expected: a head with no checks MUST then be missing, not unconfigured. A pass is reported as configured release evidence, as the CI requirement says.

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
- **THEN** the result MUST be missing, not unconfigured


#### Scenario: A failure on the test merge commit blocks a green head
- **GIVEN** a ruleset that requires a context, a head on which it passed, and the test merge commit on which it failed or is pending
- **WHEN** the deploy-gate CI check runs
- **THEN** the result MUST be failed or pending, not passed, and the requirement MUST report the test merge commit's state

#### Scenario: A pass on the test merge commit does not cover the head
- **GIVEN** a test merge commit on which a required context passed
- **WHEN** the head's evidence for that context, or for another required context, is missing, failed or pending
- **THEN** the result MUST block on the head's evidence

#### Scenario: Unrequired checks on the test merge commit are information only
- **GIVEN** a head on which every required context passed, and a failed check on the test merge commit that matches no required context
- **WHEN** the deploy-gate CI check runs
- **THEN** the failed check MUST be listed as information and MUST NOT block

#### Scenario: Requirements met only on the test merge commit are missing
- **GIVEN** a head with no reported checks and a test merge commit on which every required context passed
- **WHEN** the deploy-gate CI check runs
- **THEN** the result MUST be missing, saying that evidence on the test merge commit is not accepted in place of the head's

#### Scenario: A pinned context with only foreign evidence on the test merge commit is undetermined
- **GIVEN** a requirement pinned to one app that passed on the head, and a test merge commit that reports that name only from another app or only as a commit status
- **WHEN** the deploy-gate CI check runs
- **THEN** the requirement's merge evidence MUST be undetermined and the result unavailable

#### Scenario: A release-policy context keeps head scope
- **GIVEN** a context declared only in the release policy, passed on the head and failed on the test merge commit
- **WHEN** the deploy-gate CI check runs
- **THEN** the failure on the test merge commit MUST be listed as information and MUST NOT block

#### Scenario: Without a context required by GitHub the test merge commit is not read
- **GIVEN** a base branch with no ruleset or classic context required
- **WHEN** the deploy-gate CI check runs
- **THEN** the test merge commit MUST NOT be read, and the check MUST say so

#### Scenario: A stale test merge commit is reported, not blocked
- **GIVEN** a test merge commit whose base parent is not the base tip that was read
- **WHEN** the deploy-gate CI check runs
- **THEN** the check MUST report that GitHub currently exposes a test merge commit built on an older base, and MUST still evaluate it

#### Scenario: A test merge commit problem does not hide a failure
- **GIVEN** a failed check on the head, and mergeability that remains UNKNOWN or a test merge commit whose second parent is not the head
- **WHEN** the deploy-gate CI check runs
- **THEN** the result MUST be failed, and the problem with the test merge commit MUST be reported

#### Scenario: A test merge commit that changes during the read is unavailable
- **GIVEN** a test merge commit whose oid, or a pull request whose mergeability, differs between the first read and the final re-read
- **WHEN** the deploy-gate CI check runs
- **THEN** the check MUST report unavailable and say to read the checks again

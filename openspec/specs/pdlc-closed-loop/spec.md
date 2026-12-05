# PDLC Closed-Loop

## Purpose

Closes the product development lifecycle by routing DISCOVER-intent prompts to product-discovery and LEARN-intent prompts to outcome-review, with composition chaining and PostHog/Jira detection so learnings from one cycle feed the next discovery.
## Requirements
### Requirement: DISCOVER Phase Routing
The routing engine MUST detect discovery-intent prompts and select the product-discovery skill. Two-tier trigger patterns: strong signals (discover, user.problem, pain.point, what.to.build, what.should.we, which.issue) and weak signals (backlog, sprint.plan, prioriti, triage, next.sprint, roadmap). Priority 35, role process.

#### Scenario: Strong discovery trigger
Given a prompt "what should we build for the next sprint"
When the activation hook scores skills
Then product-discovery is selected with label "Discover"

#### Scenario: Disambiguation against DESIGN
Given a prompt "build a new auth service"
When the activation hook scores skills
Then brainstorming is selected, not product-discovery

### Requirement: LEARN Phase Routing
The routing engine MUST detect outcome-review-intent prompts and select the outcome-review skill. Triggers: how.did.*(perform|do|go|work), outcome, adoption, funnel, cohort, experiment.result, feature.impact, post.launch, post.ship, measure, did.it.work. Keywords handle ambiguous terms (learn, metric, result). Priority 30, role process.

#### Scenario: LEARN trigger
Given a prompt "how did the auth feature perform after launch"
When the activation hook scores skills
Then outcome-review is selected with label "Learn / Measure"

#### Scenario: False positive guard
Given a prompt "show me the test results"
When the activation hook scores skills
Then outcome-review is NOT selected

### Requirement: Composition Chain Integration
The routing engine MUST wire `product-discovery.precedes = ["brainstorming"]` (DISCOVER → DESIGN) and `outcome-review.precedes = ["product-discovery"]` (LEARN → DISCOVER loop). (The sentence requiring an advisory LEARN reminder hint in the SHIP composition was removed by the registered hint cut; `outcome-review` stays reachable by its triggers.)

#### Scenario: DISCOVER precedes DESIGN
- **WHEN** the composition chain is computed for a DISCOVER-then-DESIGN flow
- **THEN** `product-discovery` appears before `brainstorming` in the chain

#### Scenario: LEARN loop routes back to DISCOVER
- **WHEN** outcome-review fires and the loop reopens
- **THEN** the next-cycle precedence routes through product-discovery

### Requirement: PostHog MCP Detection
The session-start hook MUST detect PostHog MCP via `~/.claude.json` `mcpServers` and MUST set the posthog plugin available flag, following the established Serena/Forgetful pattern.

#### Scenario: PostHog MCP present
- **WHEN** `~/.claude.json` contains a PostHog entry under `mcpServers`
- **THEN** the registry cache records `posthog=true`

### Requirement: Graceful Degradation
Both DISCOVER and LEARN skills MUST detect MCP availability at invocation: Tier 1 uses MCP tools when available; Tier 2 prompts the user for manual context; neither skill MUST hard-fail on missing MCPs.

#### Scenario: MCP missing
- **WHEN** product-discovery or outcome-review is invoked and the relevant MCP is unavailable
- **THEN** the skill MUST prompt the user for manual context instead of failing

### Requirement: Red Flags
The skills MUST enforce phase red-flag guardrails. In DISCOVER: no code writing, no skipping Jira context, no jumping to design without a discovery brief. In LEARN: no Jira ticket creation without approval, no skipping metrics analysis, no code editing.

#### Scenario: DISCOVER red flag tripped
- **WHEN** product-discovery is invoked and the user asks to begin coding before the brief is approved
- **THEN** the skill MUST halt and require brief approval before transition

#### Scenario: LEARN red flag tripped
- **WHEN** outcome-review is invoked and the user requests creating Jira tickets without review
- **THEN** the skill MUST require explicit approval before `createJiraIssue`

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

### Requirement: Outcome-review classifies failure cause before recommending

When a shipped hypothesis is non-`Confirmed`, `outcome-review` SHALL classify the failure cause
before issuing a recommendation, choosing one of: `instrumentation-broken` (the metric pipeline is
wrong, not the feature), `adoption-gap` (the feature works but is under-exposed/undiscovered),
`product-miss` (fully exposed and correctly measured, users do not convert), or `inconclusive-data`.
The recommendation SHALL follow from the diagnosed cause — in particular, an `instrumentation-broken`
or `adoption-gap` cause MUST NOT recommend reverting or discarding the feature on the metric alone.

#### Scenario: Broken instrumentation does not trigger a feature rollback

- **GIVEN** a non-`Confirmed` hypothesis whose metric reads zero while manual QA confirms the feature works
- **WHEN** outcome-review assesses the hypothesis
- **THEN** the Cause MUST be `instrumentation-broken`
- **AND** the recommendation MUST be to fix tracking and re-measure, not to change or roll back the feature

#### Scenario: Under-exposed feature is not judged on overall metric

- **GIVEN** a non-`Confirmed` hypothesis where the feature is rolled out to a small fraction but performs well within the exposed cohort
- **WHEN** outcome-review assesses the hypothesis
- **THEN** the Cause MUST be `adoption-gap`
- **AND** the recommendation MUST be to expand rollout and re-measure before judging the feature

### Requirement: Assumption Audit in the discovery brief

The DISCOVER-phase discovery brief MUST include an `## Assumption Ledger`
section reconstructing the initiative's logic chain as explicit assumptions,
each row carrying: belief, category, importance (H/M/L), `evidence_kind`
(direct_metric | direct_observation | analogous | expert_judgment | none),
`source_ref`, `observed_at`, `claimed_grade` (A-F), and — for fragile
assumptions (high-importance, grade C or below, top-3 by materiality) — a
kill-shot test with a pre-declared kill/validate `kill_threshold`. The brief
MUST tag findings as fact, inference, or unknown, and MUST present an option
set containing at least a do-nothing baseline with a conditional
recommendation (proceed / proceed-with-conditions naming a hard-number
condition / hold). The stage MUST be skippable only by explicit declaration
for small/obvious work, never silently.

#### Scenario: Ledger produced for a real initiative
- **GIVEN** a discovery session for a new feature with market/value uncertainty
- **WHEN** the discovery brief is synthesized
- **THEN** the brief MUST contain an `## Assumption Ledger` section with graded
  assumptions, at least one fragile assumption carrying a pre-declared
  kill/validate threshold, and an option set including do-nothing

#### Scenario: Evidence ceiling blocks grade inflation
- **GIVEN** a discovery doc whose ledger claims grade A on an assumption whose
  `evidence_kind` is `expert_judgment`
- **WHEN** `scripts/assumption-audit-check.sh` runs against the doc
- **THEN** the checker MUST exit non-zero naming the evidence-ceiling violation
  (expert_judgment caps at D), and a compliant ledger MUST pass with exit 0

### Requirement: Two-step active-choice validation

Discovery validation MUST be an active-choice interaction, not a yes/no
approval. Step one: decision criteria and weights are presented for user
confirmation BEFORE any option scores are shown. Step two: scored options and
the fragile-assumption quadrant are presented, and the user is asked to grade
or veto specific assumptions, choose which kill-shot test runs first, and
confirm or override the conditional recommendation. When the model judges the
work declared small/obvious, validation MAY collapse to a single step, stated
explicitly in chat.

#### Scenario: Weights confirmed before scores exist
- **GIVEN** a discovery session with a genuine option set
- **WHEN** validation begins
- **THEN** the user MUST be shown criteria and weights for confirmation before
  any per-option scores appear in the conversation

#### Scenario: Fragile assumption surfaced against user push
- **GIVEN** a user who asks to proceed on a plan resting on a D-grade belief
- **WHEN** the skill responds
- **THEN** it MUST surface the fragile assumption and its missing evidence
  before agreeing, offering proceed-with-conditions or a kill-shot test (it
  MUST NOT silently proceed)

### Requirement: DISCOVER-before-DESIGN precondition in composition step text

The composition-chain renderer MUST support an optional per-skill `precondition` string and,
when the skill carrying it is the CURRENT composition step, MUST emit that string as a
distinct indented line directly beneath the step line. The renderer MUST NOT emit the
precondition for a skill that is a DONE, DONE?, NEXT, or LATER step, and MUST leave rendering
unchanged for skills that do not define the field.

The `brainstorming` skill MUST carry a `precondition` that instructs: when the ask is a new
feature or initiative and no discovery brief exists (session-state `discovery_path` or a
`docs/plans/*-discovery.md`), invoke `Skill(auto-claude-skills:product-discovery)` FIRST and
then return to brainstorming; and to skip for bugfixes, small changes, or when a brief exists.
The prior advisory `discovery-audit-companion` hint MUST be removed.

The precondition text is model-evaluated; the renderer MUST NOT itself suppress the line based
on brief existence (that conditional lives in the text).

#### Scenario: Precondition renders on the CURRENT brainstorming step
- **WHEN** a DESIGN/Build prompt makes `brainstorming` the CURRENT composition step
- **THEN** the composition output MUST include an indented PRECONDITION line beneath that step
  naming `product-discovery` and the "no discovery brief exists" condition

#### Scenario: Precondition does not render off the CURRENT step
- **WHEN** `brainstorming` appears in the chain but is a DONE or LATER step (not CURRENT)
- **THEN** the composition output MUST NOT include the PRECONDITION line for it

#### Scenario: Skills without a precondition are unchanged
- **WHEN** the CURRENT step is a skill that defines no `precondition` field
- **THEN** the composition output MUST render exactly as before (no extra line)

#### Scenario: New-feature ask with no brief routes to discovery first (uptake)
- **WHEN** a new-feature DESIGN ask with no existing discovery brief is presented with the
  precondition in the composition context
- **THEN** the model MUST route to `product-discovery` before brainstorming on a majority of
  eval reps (acceptance ≥4/5), while a brief-exists control MUST correctly skip (≥4/5)

### Requirement: Archive provenance records a measured OpenSpec surface

`openspec_write_provenance` MUST record `openspec_surface` as the session state's value when that value is a string other than `none`, otherwise as `openspec_capabilities.surface` from the registry cache session-start writes, otherwise as `unknown`. It MUST record `none` only when the registry cache says `none`.

#### Scenario: The ship path, which never sets the surface in session state

- **GIVEN** a session state file created by `openspec_state_upsert_change` and a registry cache whose surface is `openspec-core`
- **WHEN** `openspec_write_provenance` runs
- **THEN** `source.json` holds `openspec_surface: "openspec-core"`

#### Scenario: No registry cache

- **GIVEN** the same state file and no registry cache
- **WHEN** `openspec_write_provenance` runs
- **THEN** `source.json` holds `openspec_surface: "unknown"`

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

### Requirement: deploy-gate reads the repository release policy from the base branch tip

The `deploy-gate` CI check MUST read `.release-policy.yml` from the tip of the pull request's base branch, pinned to the commit SHA that tip had when the base branch was read, and MUST print that SHA. It MUST NOT read the policy from the pull request head or from the merge base: a pull request cannot loosen its own policy, and an old branch cannot escape a newly adopted one. It MUST read the base branch tip again at the end of the read and report unavailable, saying to read again, when the tip moved, so that no result is reported under a policy the base branch has since replaced. When the head's copy differs from the base tip's copy, the check MUST report that for human review, without attributing the difference to the pull request (the base may have changed since the branch was cut), and MUST NOT apply the head's copy. A missing file means hosted verification with no additional checks. A path that is not a regular text file, or a file larger than 64 KB, is a configuration error; a symbolic link at that path reads as its link text, which is a configuration error unless that text is itself a valid policy (only someone who can write to the base branch can arrange that).

The file MUST be parsed strictly, in a documented subset of YAML that means the same thing to a YAML parser, and anything outside it MUST be refused, naming the line. Version 1 has `version: 1` (required), an optional `verification` mapping whose `mode` is `hosted` or `local`, with an optional `max_age_minutes` (a whole number from 1 to 1440, allowed only with `local`, default 60), and an optional `checks.additional` list whose entries each have an exact `context` and an `app_id` that is a positive GitHub App id, or null to accept any source explicitly. An unknown key, an unsupported version, an invalid or missing app id, a context listed twice (with the same or different app ids) and a value whose YAML type is not plainly a string are configuration errors. `verification.mode: local` adds the local gate as a requirement (see the local-evidence requirement); `max_age_minutes` with `hosted` is a configuration error. The mode is read from the base branch tip like the rest of the file, so a pull request cannot switch it. A configuration error MUST be reported as unavailable with the reason, never as "no policy".

The effective requirement set MUST be the union of the required contexts discovered from GitHub and the declared ones, keeping each distinct pair of context and source. A declaration MUST NOT weaken or replace a constraint GitHub imposes: an app-pinned requirement stays pinned even when the same context is declared for any source. Declared requirements MUST receive the same head-evidence states as discovered ones. When the effective set is empty, a result that would otherwise be passed MUST be unconfigured ("no release-check policy configured"), also when a required-workflow or code-scanning rule applies, because such a rule is reported but not evaluated. When nothing was reported the result is unconfigured too (or missing under such a rule), and the reason MUST also say that checks may not have reported yet; neither is a pass. Failed, pending and skipped results are unchanged, because each already blocks. Its wording MUST say which sources were read and how much of the classic policy was visible, and MUST NOT claim more. A failed read during discovery (the base ref, the rules or the policy file) MUST be reported as unavailable, worded "required-check discovery unavailable", and MUST NOT be reported as unconfigured. When the current branch has no pull request, the check MUST report unavailable with the reason `pr_required`: release evidence is read through a pull request, and repositories that work without one are not served yet. A pass is reported as configured release evidence, as the CI requirement says.

#### Scenario: A declared check with no evidence is missing
- **GIVEN** a base branch whose `.release-policy.yml` declares a context that no check on the head commit reports
- **WHEN** the deploy-gate CI check runs
- **THEN** the context MUST be reported missing, via the release policy, and the result MUST be missing

#### Scenario: A declaration does not weaken an app pin
- **GIVEN** a ruleset that pins a context to one app, and a release policy that declares the same context for any source
- **WHEN** the head reports that context only from another app
- **THEN** both requirements MUST be reported, the pinned one as source-mismatch
- **AND** the result MUST NOT be passed

#### Scenario: The pull request cannot change its own policy
- **GIVEN** a pull request whose head changes `.release-policy.yml`
- **WHEN** the deploy-gate CI check runs
- **THEN** the base branch tip's copy MUST be applied and its commit SHA printed
- **AND** the check MUST report that the head's copy differs from the base tip's and is not applied

#### Scenario: A base branch that advanced during the read is unavailable
- **GIVEN** the base branch tip changes between the policy read and the end of the read
- **WHEN** the deploy-gate CI check runs
- **THEN** the check MUST report FAIL as unavailable, naming both tip SHAs and saying to read the checks again

#### Scenario: A missing policy file means hosted verification with no additional checks
- **GIVEN** a base branch with no `.release-policy.yml`
- **WHEN** the deploy-gate CI check runs
- **THEN** the check MUST evaluate the discovered requirements alone and say that no release policy file is present

#### Scenario: An invalid policy file is a configuration error
- **GIVEN** a `.release-policy.yml` with an unknown key, an unsupported version, a mode other than `hosted` or `local`, an invalid app id, a duplicate context or a form outside the subset
- **WHEN** the deploy-gate CI check runs
- **THEN** the check MUST report FAIL as unavailable, naming the file, the base SHA, the line and the problem

#### Scenario: Local mode adds a local-gate requirement
- **GIVEN** a base branch tip whose `.release-policy.yml` has `verification.mode: local`
- **WHEN** the deploy-gate CI check runs
- **THEN** the local gate MUST be reported as a requirement and evaluated as the local-evidence requirement says
- **AND** the discovered and declared hosted requirements MUST still be evaluated

#### Scenario: A maximum age without local mode is a configuration error
- **GIVEN** a `.release-policy.yml` with `verification.mode: hosted` and `max_age_minutes`, or a `max_age_minutes` outside 1 to 1440
- **WHEN** the deploy-gate CI check runs
- **THEN** the check MUST report FAIL as unavailable, naming the line

#### Scenario: Passing checks with nothing required is not a pass
- **GIVEN** reported checks that all passed, no required context discovered and none declared, with or without a required-workflow or code-scanning rule
- **WHEN** the deploy-gate CI check runs
- **THEN** the result MUST be unconfigured, reported as "no release-check policy configured", and MUST NOT be passed

#### Scenario: A failed discovery read is not an empty policy
- **GIVEN** the base ref, the branch rules or the release policy file cannot be read
- **WHEN** the deploy-gate CI check runs
- **THEN** the check MUST report FAIL as unavailable, worded "required-check discovery unavailable"
- **AND** it MUST NOT report the policy as unconfigured

#### Scenario: A branch without a pull request is told one is required
- **GIVEN** the current branch has no pull request
- **WHEN** the deploy-gate CI check runs
- **THEN** the check MUST report FAIL as unavailable with the reason `pr_required`

### Requirement: deploy-gate evaluates opted-in local release evidence

A repository MAY opt in to local release evidence with `verification.mode: local` in `.release-policy.yml` on its base branch. The opt-in MUST only add a requirement, the local gate: it MUST NOT stand in for a hosted requirement, and a hosted failure, pending check, unrecognised value or failed read (including any discovery failure) MUST NOT be improved by local evidence. Without the opt-in there is no local-evidence path.

The local gate MUST be met only by a version 2 release record that `scripts/verify-and-record.sh --release --policy-base <sha>` writes to `~/.claude/.skill-release-evidence-<candidate sha>.json`. The writer MUST run the commands that `.verify.yml` declares at the policy base commit, never the pull request's edited copy, against the working tree at HEAD, and MUST refuse, writing nothing, when the base commit is not in the clone, when the base's `.verify.yml` is not a regular file declaring `substrate: local` and at least one command, when a command name it declares contains a comma (the record carries the command lists as comma-joined text, so such a name could never be shown to pass), when the base has no `.release-policy.yml`, when HEAD does not resolve, when the policy base is HEAD or a commit that contains it (the gate-gaming diff would then be empty), when explicit `--name/--run` commands are given, or when the tree is not clean at the start (tracked changes, or untracked files that are not ignored). It MUST record the candidate SHA (HEAD at the start), HEAD at the end, the policy base SHA, the blob ids of `.verify.yml` and `.release-policy.yml` at that base, the declared command names, the passed, failed and could-not-verify names, the gate-gaming status measured against the merge base of the policy base and HEAD, whether the tree was clean at the start and at the end (with the dirty paths at the end), and the start and finish times in UTC. It MUST NOT write the per-session verification verdict.

The check MUST evaluate the record for the pull request's head SHA deterministically. The record is eligible only when all of these hold, and the check MUST name the first that fails:
1. it is exactly one JSON object with schema version 2, purpose release, coverage of the full declared gate and discovery source `verify-yml`;
2. its candidate SHA equals the pull request head read by the check, the HEAD of the checkout the check runs in, and the recorded HEAD at the end;
3. its policy base is the policy tip the check read or, as this clone's history shows, an ancestor of it whose merge base with HEAD equals the tip's (so the gate-gaming check started where today's tip would start it; an older base would include the base branch's own later commits and hide a pull request undoing them), and its `.verify.yml` and `.release-policy.yml` blob ids equal those at that tip; a base that moved since the run with the same blobs MUST be reported, not refused, and a base that is not an ancestor of the tip (for example the pull request head) MUST NOT be reported as moved;
4. the tree was clean at the start and at the end;
5. both times are valid UTC timestamps (`YYYY-MM-DDTHH:MM:SSZ`, a date that exists in the calendar, from 1970 to 9999, read without the host's time zone or C library), the start is not after the finish, the finish is not in the future, and its age does not exceed `max_age_minutes`;
6. the declared set is not empty, no declared name contains a comma, every declared command passed, and none failed or could not be verified;
7. the gate-gaming status is exactly clean.

The local gate is passed when the record is eligible; failed when rules 1 to 5 hold and a declared command failed or the gate-gaming status is suspect; missing when there is no record, rules 1 to 5 do not hold, or the gate did not complete (a command could not be verified, a declared command is in no list, or the gate-gaming status is unverified); and unavailable when the record exists but cannot be read, is not a regular file, or is larger than 64 KB, when its size or the clock cannot be read, or when the record cannot be judged. Only a record that does not parse MUST be reported as not valid JSON; each other cause MUST be named. The check MUST judge one private copy of the record, so the bytes measured, parsed and judged are the same. Whether the local gate applies MUST come from the base's release policy, never from the evaluation's output: in local mode, an evaluation that returns no state or a state other than the four above MUST make the result unavailable. The clock MUST be the system's: no environment variable may override it. The local gate MUST take its place in the overall result like any other requirement. When no hosted context is required or declared, the hosted checks are neutral in local mode unless one failed, is pending or holds an unrecognised value. When the local gate is missing for a reason a new release run can fix (no record, a stale or ineligible record), the check MUST print the writer command for the policy tip, single-quoted. It MUST NOT print that command when the checkout is not at the pull request head, because it would run the gate on the wrong commit, when the tip has no `.verify.yml`, when the base tip already contains the pull request head (the writer refuses such a base), when a command name declared in the tip's `.verify.yml` (as this clone shows it) or in the record contains a comma, whatever the record's state, or when this clone lacks the tip, whatever the record's state, in which case the reason MUST say to fetch the base branch. A record whose base this clone lacks while it has the tip is treated as not an ancestor, because fetching cannot supply it, except in a shallow clone: there, a base that is missing or not shown to be an ancestor MUST be reported as undetermined, saying the clone is shallow and to fetch more history of the base branch, and the command MUST NOT be printed. A failed ancestry query (not a negative answer) MUST also read as undetermined. The check does not repeat the writer's other preconditions, such as a dirty working tree; the writer refuses those at once, writing nothing and exiting non-zero with its own reason, and the skill MUST wait for the run's exit, not for the record file. When the tree was dirty at the end, the reason MUST list the paths and say to add them to `.gitignore`.

These checks establish that the evidence is consistent with the pull request, the policy and the declared gate, not that the gate really ran: the record is a file the agent's shell can write, and the commands run the pull request's own copies of the scripts they call. The check and the skill text MUST say so. GitHub enforcement and deployment permissions remain the gates.

#### Scenario: An eligible record passes the local gate
- **GIVEN** a base branch tip whose policy declares `verification.mode: local`, no hosted context required or declared, and a fresh eligible release record for the pull request head
- **WHEN** the deploy-gate CI check runs in a checkout at that head
- **THEN** the local gate MUST be passed and the result MUST be "configured release evidence satisfied"

#### Scenario: Local evidence does not improve a hosted failure
- **GIVEN** local mode, an eligible release record, and a reported hosted check that failed
- **WHEN** the deploy-gate CI check runs
- **THEN** the result MUST be failed

#### Scenario: A discovery failure blocks local mode
- **GIVEN** local mode and an eligible release record, and the branch rules cannot be read
- **WHEN** the deploy-gate CI check runs
- **THEN** the result MUST be unavailable, worded "required-check discovery unavailable"

#### Scenario: A gate that leaves untracked files is not eligible
- **GIVEN** a release record whose tree was not clean at the end because the gate left an untracked file that is not ignored
- **WHEN** the deploy-gate CI check runs
- **THEN** the local gate MUST be missing, listing the paths and saying to add them to `.gitignore`

#### Scenario: A moved base with the same configuration is reported, not refused
- **GIVEN** an eligible release record whose policy base is no longer the base branch tip, and the tip's `.verify.yml` and `.release-policy.yml` have the same blob ids
- **WHEN** the deploy-gate CI check runs
- **THEN** the local gate MUST be passed and the check MUST report that the base moved since the run

#### Scenario: A record whose base is not an ancestor of the tip is not eligible
- **GIVEN** a release record whose policy base is the pull request head, or another commit that is not an ancestor of the base branch tip
- **WHEN** the deploy-gate CI check runs
- **THEN** the local gate MUST be missing, naming the rule and the tip to run the release against
- **AND** the check MUST NOT report that the base moved

#### Scenario: A stale base older than the branch point is not eligible
- **GIVEN** a release record whose policy base is an ancestor of the base branch tip but older than the point where the pull request branched from it
- **WHEN** the deploy-gate CI check runs
- **THEN** the local gate MUST be missing, naming the gate-gaming start the run used and the one the tip gives
- **AND** the check MUST NOT report that the base moved

#### Scenario: The writer refuses a policy base at or after HEAD
- **GIVEN** `--policy-base` names HEAD or a commit that contains it
- **WHEN** `verify-and-record.sh --release --policy-base <sha>` runs
- **THEN** it MUST refuse and write no record

#### Scenario: A changed gate declaration on the base is not eligible
- **GIVEN** a release record whose `.verify.yml` blob differs from the one at the base branch tip
- **WHEN** the deploy-gate CI check runs
- **THEN** the local gate MUST be missing, naming the changed file

#### Scenario: A stale record is not eligible
- **GIVEN** a release record that finished longer ago than `max_age_minutes` (default 60)
- **WHEN** the deploy-gate CI check runs
- **THEN** the local gate MUST be missing, naming the age rule

#### Scenario: A checkout away from the pull request head gets no run command
- **GIVEN** local mode and a checkout whose HEAD is not the pull request head
- **WHEN** the deploy-gate CI check runs
- **THEN** the local gate MUST be missing, naming both SHAs
- **AND** the check MUST NOT print the writer command

#### Scenario: A failed declared command fails the local gate
- **GIVEN** a release record that is otherwise eligible and in which a declared command failed
- **WHEN** the deploy-gate CI check runs
- **THEN** the local gate and the result MUST be failed

#### Scenario: An unreadable record is unavailable
- **GIVEN** a release record that is not one JSON object, is a symbolic link, or is larger than 64 KB
- **WHEN** the deploy-gate CI check runs
- **THEN** the local gate MUST be unavailable and MUST NOT be passed

#### Scenario: The writer runs the base's declaration
- **GIVEN** a pull request head whose `.verify.yml` differs from the one at the policy base
- **WHEN** `verify-and-record.sh --release --policy-base <base>` runs
- **THEN** it MUST run the commands declared at the base and record them

#### Scenario: The writer refuses a dirty start
- **GIVEN** a working tree with a tracked change or an untracked file that is not ignored
- **WHEN** `verify-and-record.sh --release --policy-base <base>` runs
- **THEN** it MUST refuse and write no record

#### Scenario: Skipped hosted checks are neutral in local mode
- **GIVEN** local mode, an eligible release record, no hosted context required or declared, and every reported check skipped
- **WHEN** the deploy-gate CI check runs
- **THEN** the result MUST be "configured release evidence satisfied"

#### Scenario: An impossible date is not a valid time
- **GIVEN** a release record whose finish time is a date that does not exist, such as `2026-02-30T10:00:00Z`, `2026-13-01T10:00:00Z` or `2026-12-04T24:00:00Z`
- **WHEN** the deploy-gate CI check runs, even at a clock where the date a C library would normalise it to is fresh
- **THEN** the local gate MUST be missing, saying the times are not valid UTC timestamps
- **AND** it MUST NOT be reported as not valid JSON

#### Scenario: A summer-time zone does not move the record's times
- **GIVEN** an eligible release record and a host time zone on summer time
- **WHEN** the deploy-gate CI check runs at the record's own finish time
- **THEN** the local gate MUST be passed

#### Scenario: A clock that cannot be read is unavailable
- **GIVEN** local mode, and a clock read that fails or does not return a whole number of seconds
- **WHEN** the deploy-gate CI check runs
- **THEN** the result MUST be unavailable, saying the clock could not be read
- **AND** an environment variable MUST NOT set the clock

#### Scenario: An evaluation with no recognised state is unavailable
- **GIVEN** local mode, and a local-gate evaluation that returns no state, an unknown state, or fails
- **WHEN** the deploy-gate CI check runs
- **THEN** the result MUST be unavailable and the local gate MUST NOT be dropped or passed

#### Scenario: A comma in a declared command name
- **GIVEN** a base whose `.verify.yml` declares a command whose name contains a comma
- **WHEN** `verify-and-record.sh --release --policy-base <base>` runs, or the deploy-gate CI check judges a record that declares such a name
- **THEN** the writer MUST refuse before running the gate and write nothing
- **AND** the check MUST report the local gate missing, naming the command and saying to rename it, and MUST NOT print the writer command
- **AND** when the tip declares such a name, the check MUST NOT print the writer command for any record state, a stale record or no record included

#### Scenario: A base tip that already contains the pull request head
- **GIVEN** local mode, no eligible release record, and a base branch tip that is the pull request head or contains it
- **WHEN** the deploy-gate CI check runs
- **THEN** the local gate MUST be missing, saying the tip already contains the pull request head, and the check MUST NOT print the writer command

#### Scenario: A tip this clone lacks, with any record
- **GIVEN** a release record that fails a rule, and a base branch tip that this clone does not have
- **WHEN** the deploy-gate CI check runs
- **THEN** the reason MUST say to fetch the base branch and the check MUST NOT print the writer command

#### Scenario: A shallow clone cannot show ancestry
- **GIVEN** a shallow clone that has the base branch tip but not the release record's base
- **WHEN** the deploy-gate CI check runs
- **THEN** the local gate MUST be missing, saying the clone is shallow and to fetch more history, without claiming the base is not an ancestor
- **AND** the check MUST NOT print the writer command

#### Scenario: A printed writer command produces an eligible record
- **GIVEN** a checkout at the pull request head with no record, or with a stale record
- **WHEN** the printed writer command is run as printed and the check runs again
- **THEN** the writer MUST exit 0 and the local gate MUST be passed


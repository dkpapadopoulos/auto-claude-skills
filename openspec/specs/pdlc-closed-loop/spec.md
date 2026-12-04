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

The `deploy-gate` CI check MUST classify the checks GitHub reports on the pull request's head commit, reading every page of them by that commit's SHA, as passed, failed, pending, skipped, missing, unconfigured, absent or unavailable, and MUST treat every result other than passed as a FAILURE. Missing means a required context discovered for the base branch has no eligible evidence on the head commit (see the required-context requirement), and so does a context declared in the release policy (see the release-policy requirement). Unconfigured replaces a pass when no context is required or declared: no release-check policy that the check can see requires anything it evaluates. A required-workflow or code-scanning rule alone is reported but not evaluated, so it cannot make a pass either. Passed therefore needs at least one required or declared context; an empty set MUST NOT pass vacuously. It MUST NOT consult a repository-wide run list (such as `gh run list`) or any run not reported on that pull request, and MUST NOT take a pass from an exit code that can be zero while a check has failed. Absent (no checks reported, no required context discovered and none declared in the release policy) MUST NOT be read as "nothing blocking → ship"; when required contexts were discovered or declared and nothing reported, the result is missing, not absent. The check MUST resolve the pull request once, keep its host, owner, repository and number, and read every page of checks from that repository by the head SHA, so no page can belong to another commit. Unavailable (the query failed, there was no pull request, the commit could not be read, the pages were inconsistent, the head moved during the read, more than 2,000 checks were reported, the response was unreadable or held a value the check does not recognise, or the release policy could not be read or is invalid) MUST be reported with its reason and MUST NOT be treated as absent. Pages are inconsistent when any page carries errors or a different commit, the total count changes between pages or differs from the number collected, a node ID repeats, a page that advertises more has no well-formed new cursor or no nodes, or any page after the first comes back empty. A check list that exists but holds no checks is unavailable, not absent, because checks may simply not have reported yet; only a commit with no check list at all is absent. The read is not an atomic snapshot: check runs can change state while it runs, and the check MUST NOT claim otherwise. Skipped and neutral checks MUST NOT block when at least one check succeeded, and MUST be named; when every reported check was skipped or neutral, nothing ran, and the result MUST be skipped, which blocks and is not absent. A run that reports success having executed zero steps cannot be told from a real success through the reported checks, and this check does not detect it. A pass MUST be reported as "reported PR checks passed" and MUST NOT be presented as release readiness, because how GitHub itself evaluates required checks and statuses on the test merge commit are not evaluated: while they are not evaluated, the overall deploy-gate result MUST be at most "release readiness unverified" and MUST NOT be GO. This is the design's only model-independent hard signal and MUST key on the external CI result rather than on any artifact the gated agent can write.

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
- **AND** a required or declared context has passing head evidence
- **WHEN** the deploy-gate CI check runs
- **THEN** the check MUST report "reported PR checks passed" with the head SHA and name the skipped and neutral checks
- **AND** it MUST NOT present the result as release readiness
- **AND** the overall deploy-gate result MUST be "release readiness unverified", never GO

#### Scenario: Checks beyond the first page are read from the same commit
- **GIVEN** a pull request whose head commit has more than 100 reported checks, all passing
- **AND** a required or declared context among them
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

### Requirement: deploy-gate reads the repository release policy from the base branch tip

The `deploy-gate` CI check MUST read `.release-policy.yml` from the tip of the pull request's base branch, pinned to the commit SHA that tip had when the base branch was read, and MUST print that SHA. It MUST NOT read the policy from the pull request head or from the merge base: a pull request cannot loosen its own policy, and an old branch cannot escape a newly adopted one. When the head's copy differs from the base tip's copy, the check MUST report that for human review, without attributing the difference to the pull request (the base may have changed since the branch was cut), and MUST NOT apply the head's copy. A missing file means hosted verification with no additional checks. A path that is not a regular text file, or a file larger than 64 KB, is a configuration error; a symbolic link at that path reads as its link text, which is a configuration error unless that text is itself a valid policy (only someone who can write to the base branch can arrange that).

The file MUST be parsed strictly, in a documented subset of YAML that means the same thing to a YAML parser, and anything outside it MUST be refused, naming the line. Version 1 has `version: 1` (required), an optional `verification` mapping whose `mode` is `hosted`, and an optional `checks.additional` list whose entries each have an exact `context` and an `app_id` that is a positive GitHub App id, or null to accept any source explicitly. An unknown key, an unsupported version, an invalid or missing app id, a context listed twice (with the same or different app ids) and a value whose YAML type is not plainly a string are configuration errors. `verification.mode: local` MUST be a configuration error until local release evidence is evaluated, and MUST NOT open any local-evidence path. A configuration error MUST be reported as unavailable with the reason, never as "no policy".

The effective requirement set MUST be the union of the required contexts discovered from GitHub and the declared ones, keeping each distinct pair of context and source. A declaration MUST NOT weaken or replace a constraint GitHub imposes: an app-pinned requirement stays pinned even when the same context is declared for any source. Declared requirements MUST receive the same head-evidence states as discovered ones. When the effective set is empty, a result that would otherwise be passed MUST be unconfigured ("no release-check policy configured"), also when a required-workflow or code-scanning rule applies, because such a rule is reported but not evaluated. When nothing was reported the result stays absent (or missing under such a rule), and the reason MUST also say that no release-check policy is configured; neither is a pass. Failed, pending and skipped results are unchanged, because each already blocks. Its wording MUST say which sources were read and how much of the classic policy was visible, and MUST NOT claim more. A failed read during discovery (the base ref, the rules or the policy file) MUST be reported as unavailable, worded "required-check discovery unavailable", and MUST NOT be reported as unconfigured. When the current branch has no pull request, the check MUST report unavailable with the reason `pr_required`: release evidence is read through a pull request, and repositories that work without one are not served yet. The overall release verdict stays at most "release readiness unverified".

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

#### Scenario: A missing policy file means hosted verification with no additional checks
- **GIVEN** a base branch with no `.release-policy.yml`
- **WHEN** the deploy-gate CI check runs
- **THEN** the check MUST evaluate the discovered requirements alone and say that no release policy file is present

#### Scenario: An invalid policy file is a configuration error
- **GIVEN** a `.release-policy.yml` with an unknown key, an unsupported version, an invalid app id, a duplicate context or a form outside the subset
- **WHEN** the deploy-gate CI check runs
- **THEN** the check MUST report FAIL as unavailable, naming the file, the base SHA, the line and the problem

#### Scenario: Local verification mode is refused for now
- **GIVEN** a `.release-policy.yml` with `verification.mode: local`
- **WHEN** the deploy-gate CI check runs
- **THEN** the check MUST report FAIL as unavailable, saying local release evidence is not evaluated yet
- **AND** it MUST NOT accept local evidence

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


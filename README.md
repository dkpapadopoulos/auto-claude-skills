# auto-claude-skills

A [Claude Code](https://code.claude.com) plugin that reads each prompt you type and, when it looks like development work, tells Claude which installed skills to use and in what order. It sits on top of [superpowers](https://github.com/obra/superpowers) and your other skill plugins: it routes to their skills, it does not replace them.

Around that routing it does three more things: it ships [skills of its own](#bundled-skills) for the parts of the lifecycle other plugins leave uncovered (discovery, multi-model consultation, security scanning, incident analysis, ship checks, outcome review), it refuses an agent-run `git push` or merge until a review and a verification run are on record for the branch, and it carries workflow state across context compaction so a long session resumes at the step it was on.

## What It Does to a Session

A prompt-submit hook scores your prompt against trigger patterns. If nothing matches and no workflow is in progress, it adds nothing. If something matches, it adds one block of text to Claude's context for that prompt. Once a prompt has started a workflow, later prompts in that session, even "ok", get the current step repeated until the workflow finishes. For a prompt that asks for a new feature, the block starts like this (trimmed):

```
SKILL ACTIVATION (1 skills | Build New)

Process: brainstorming -> Skill(superpowers:brainstorming)
HALT if any Red Flag is true:
- Editing implementation files before invoking Skill(superpowers:brainstorming)
Composition: DESIGN -> PLAN -> IMPLEMENT -> REVIEW -> SHIP -> SHIP -> SHIP
  [CURRENT] Step 1: Skill(superpowers:brainstorming)
  [NEXT] Step 2: Skill(superpowers:writing-plans)
  ...
Evaluate: **Phase: [DESIGN]** | brainstorming MUST INVOKE
```

Run `/skill-explain "your prompt"` to see how any prompt is scored and what would be added for it.

**What it costs.** The hook takes about 170 ms per prompt (median, measured 2026-10-12). A routed prompt adds between 0.5 and 6 KB of text depending on the phase (about 3.7 KB for a new-feature prompt; measured 2026-11-16, after the per-phase hints were removed). Session start takes about 1.6 s with twelve plugins installed, and also adds context of its own. These are measurements on one machine, not guarantees.

**What can block you.** Almost everything above is text Claude reads, not a block: "HALT" is an instruction to the model. The hard blocks apply only to tool calls the agent makes, never to your own terminal. The ones you will meet by default are:

- An agent-run `git push` or `gh pr merge` is refused unless both a code review and a verification run are recorded for the branch. [docs/enforcement-map.md](docs/enforcement-map.md) lists each push gate and its remedy, and `bash scripts/gate-status.sh` shows what would be refused on your current branch. To bypass, push from your own terminal or start Claude Code with `ACSM_SKIP_PUSH_GATE=1`.
- An agent-run `gh` issue or pull-request post is refused when its body reproduces text from your private Claude memory files.
- Sending a prompt to another vendor's model (`panel` and `second-opinion` can consult Codex or Gemini) is refused until you have approved that exact package in a question Claude asks you. Set `consultation.egress_consent` to `"warn"` in `~/.claude/skill-config.json` to turn the approval check off. Image generation (`image-generation`) is different: it sends only the image prompt to Google, with no approval step, after a Gitleaks secret scan when Gitleaks is installed.
- Invoking a skill out of sequence produces a warning. It is a block only in this plugin's own repository, or when you set `phase_enforcement.skill_sequencing` to `deny` in `~/.claude/skill-config.json`.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/diagrams/push-gate-dark.svg">
  <img alt="The push gate as a top-to-bottom checklist. An agent's git push or gh pr merge first checks whether ACSM_SKIP_PUSH_GATE=1 was set at launch; if so nothing is checked. Then, in order: commit and push in one command (push only), a review or verification step skipped in the active workflow, checks failed at this commit (only while the active workflow includes verification), a review or a verification missing for the branch (both are needed), and routing files unverified (push only, this plugin's own repository). The first yes refuses the call with its fix; all no means this gate allows it. Your own terminal never reaches the gate, and a gate that cannot run (no jq or library) lets the call through with a warning." src="docs/diagrams/push-gate-light.svg">
</picture>

*An agent push or merge stops at the first check that fails, and Claude is told the reason and the fix. Fixing one refusal can reveal the next. "Allowed" means this gate let the call run, not that GitHub accepted it.*

**How to turn it down.** Disable a skill's routing with `"overrides": {"<skill>": {"enabled": false}}` in `~/.claude/skill-config.json` (see [Configuration](#configuration)). This does not turn off the push gate. Remove the plugin with `/plugin uninstall auto-claude-skills@acsm`.

**Without superpowers.** Routing only selects installed skills, so no superpowers skill is mandated when it is absent, though review guidance may still name them. The push gate still applies: without superpowers its review and verification steps cannot be satisfied, so agent pushes are refused until you install it or use a bypass.

## Why This Exists

AI accelerates every phase of the lifecycle, but speed exposes three problems:

- **Skill sprawl.** Dozens of installed skills, and remembering which to invoke is the user's job. Useful skills go unused.
- **Skipped discipline.** Review, failing tests, ship verification, and as-built docs are easy to skip when the model feels confident. Small features ship without review; completion claims go unverified.
- **Lost intent.** Design decisions live in chat transcripts, not committed specs. When work resumes in a later session or by a teammate, the *why* is gone and AI-assisted work drifts from intent.

The plugin addresses these by routing skills on intent, gating the skipped transitions, and committing design intent to versioned specs when spec-driven mode is on.

## What It Does

The plugin turns a loose collection of skills, hooks, and integrations into a phase-aware delivery system.

- **Prompt routing by intent.** Each prompt is scored against trigger patterns and matched to relevant skills. Prompts that match nothing produce no output — no noise on non-development work.

- **Phase-aware PDLC orchestration.** PDLC is the product development lifecycle, from discovery through learning. The plugin infers a likely phase and composes the relevant skills, sequences, and hints across the delivery lifecycle:

  | Phase | Baseline path | Optional enhancers |
  |-------|---------------|-------------------|
  | DISCOVER | Pulls Jira/Confluence context, synthesizes a discovery brief before design | Context-stack lookups for prior decisions and specs |
  | DESIGN | Activates brainstorming, explores requirements before coding | `design-debate`, `feature-dev`, `frontend-design` when installed and appropriate |
  | PLAN | Structures implementation into discrete tasks with dependency ordering | Context lookups for APIs, blast radius, and past decisions |
  | IMPLEMENT | Drives the execution-plan/TDD workflow; tells Claude to stop if implementation is written before a failing test | `agent-team-execution` for independent tasks, security guidance when installed |
  | REVIEW | Routes into `requesting-code-review` plus security scanning | `agent-team-review`, PR toolkit specialists, runtime validation, and drift checks when applicable |
  | SHIP | Routes through verification, `openspec-ship`, and branch completion | Commit/PR automation and memory consolidation when installed |
  | LEARN | Routes to `outcome-review` for metrics and follow-up work | `alert-hygiene`, `capture-knowledge`, `improvement-miner`; PostHog and Jira follow-through when installed |
  | DEBUG | Overrides the current phase with structured debugging or incident investigation | `incident-analysis`, `incident-trend-analyzer`, and observability context |

- **Guardrails that support agentic work.** Phase-specific red flags, required sequences, and selective hard gates for high-risk cases like unverified pushes — most enforcement is in-session guidance, not blocking.

- **Optional enrichment from companion tools.** When integrations like Jira, GitHub, Context7, Serena, or GCP Observability are installed, the routing engine injects phase-appropriate context to use them.

- **Versioned intent, not ephemeral chat.** In spec-driven mode, design proposals and as-built specs live in `openspec/changes/`. Hypothesis artifacts, plan files, and team checkpoints are saved to disk so later skills, next sessions, and teammates pick up from the same intent.

## Example Prompts

**"design a secure frontend component"** → DESIGN phase. Activates brainstorming to explore requirements before coding. When `design-debate` is installed and the prompt warrants multi-agent exploration, it can also enter structured debate; `frontend-design` is offered for UI-specific patterns when installed. The block also tells Claude to check existing specs and past decisions before proposing an approach.

**"debug this login bug"** → DEBUG phase. Activates systematic-debugging (structured root-cause analysis). TDD is injected as a mandatory parallel — reproduce with a failing test before fixing. If GCP Observability is installed, context hints toward runtime logs.

**"pods are crashlooping in production"** → DEBUG phase. Activates systematic-debugging and offers incident-analysis, which inventories available infrastructure, classifies the failure against 7 bundled playbooks (bad-release, dependency failure, infra failure, node exhaustion, and others), runs a structured investigation with completeness gates, and generates a canonical postmortem with impact quantification. Routing keys on the symptom words (crash loop, outage, postmortem, latency spike, connection failure and similar); `/investigate` starts incident-analysis directly whatever the wording.

**"our alerts keep flapping"** → LEARN phase. Offers alert-hygiene to pull GCP alert policies and incident history, cluster flapping patterns, and produce a confidence-grouped report with prescriptive next actions.

**"ship this feature"** → SHIP phase. Activates a sequence starting with verification-before-completion (evidence before assertions), then openspec-ship (as-built documentation), through to finishing-a-development-branch (merge/PR/cleanup options).

## End-to-End Example

One feature flowing through all seven phases, showing what the plugin injects at each step. The first prompt starts the workflow; after that the step shown follows which skills have actually been invoked, not the wording of each prompt, so the prompts from step 3 on are illustrative:

1. **DISCOVER** — *"pull Jira ticket ABC-123 and draft a discovery brief"*
   `product-discovery` activates. Pulls the ticket, synthesizes the problem, and records a hypothesis artifact to reconcile later.

2. **DESIGN** — *"let's design the approach"*
   `brainstorming` runs clarifying questions, captures scope and out-of-scope, and writes `docs/plans/YYYY-MM-DD-<slug>-design.md` with acceptance scenarios before planning begins.

3. **PLAN** — *"break this into tasks"*
   `writing-plans` structures the work; the plan requires user confirmation before execution.

4. **IMPLEMENT** — *"start on task 1"*
   Execution-plan workflow runs. TDD is injected as a parallel — writing implementation before a failing test triggers a halt.

5. **REVIEW** — *"review this before I push"*
   `requesting-code-review` dispatches the code-reviewer subagent with the diff range and plan reference. `security-scanner` runs deterministic checks. For changes touching 3+ files or crossing module boundaries, `agent-team-review` adds parallel specialist reviewers.

6. **SHIP** — *"ship it"*
   `verification-before-completion` blocks ship claims without runner output. `openspec-ship` generates as-built docs that reconcile the DISCOVER hypothesis. `finishing-a-development-branch` presents merge/PR/keep options.

7. **LEARN** — *"check adoption after a week"*
   `outcome-review` queries PostHog/Jira, reconciles actual outcome against the DISCOVER hypothesis, and files follow-up work.

Artifacts from earlier phases stay readable throughout — the plan referenced in REVIEW is the file written in PLAN; the hypothesis reconciled in LEARN is the one recorded in DISCOVER.

## How It Works

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/diagrams/how-it-works-dark.svg">
  <img alt="How the hooks, local state and Claude fit together. Session start writes the skill registry; the prompt hook reads it, reads and updates session state, and adds guidance to Claude's context. After compaction, the current step is re-injected. Claude's Skill and Agent calls trigger recording hooks, which mark steps done in session state and record to the per-branch ledger. Claude runs the verification skill, which writes a verdict. Before a tool call, the pre-tool guards read session state, the branch ledger and the verdict, and allow or deny the call." src="docs/diagrams/how-it-works-light.svg">
</picture>

*Hooks add guidance to Claude's context and record progress in local files under `~/.claude`; only the pre-tool guards can refuse a call, and they read those files, not the text Claude was shown. Not drawn: navigation nudges, cross-vendor consent checks, agent-team checkpoints and the optional context pruner. The diagrams' sources are in [docs/diagrams/](docs/diagrams/README.md).*

1. **SessionStart** builds a cached skill registry by merging default triggers, skills discovered from installed plugins, and any user overrides from `~/.claude/skill-config.json`. Also recovers state from interrupted sessions after compaction.
2. **UserPromptSubmit** scores the prompt against trigger patterns — word-boundary matches score higher than substrings, and skill priority, name similarity, and keyword hits all contribute. The engine selects at most 1 process skill, 2 domain skills, and 1 workflow skill.
3. **Phase composition** layers in requirements appropriate to the detected phase: mandatory TDD during implementation, red-flag halts for unverified completion claims, multi-step sequencing during ship.
4. **Guard hooks** run on other lifecycle events:
   - *Before a tool call:* the push gate and the SHIP-phase advisories on Bash commands, the memory-text check on `gh` posts, the skill-sequence check, the approval check for cross-vendor consultation, and nudges toward Serena or LSP symbol navigation when a text search is standing in for one.
   - *After a tool call:* recording which skills were invoked and which reviewer subagents were dispatched and returned. This is the evidence the push gate reads.
   - *Around compaction and session end:* saving workflow state before compaction, restoring it afterwards, checkpointing agent-team state, sending an idle teammate that still owns tasks back to work, and prompting for learning consolidation at stop.

## Install

**Prerequisites:**
- [Claude Code](https://code.claude.com) CLI
- `jq` — `brew install jq` (macOS) or `apt install jq` (Linux)

**Minimal install:**

```
/plugin marketplace add dkpapadopoulos/auto-claude-skills-marketplace
/plugin install auto-claude-skills@acsm
```

**Full experience:**

```
/setup
```

`/setup` walks you through installing companion plugins, skills, and MCP integrations. After setup, each session start shows what's active:

```
SessionStart: 28 skills active (12 of 12 plugins). Setup complete
```

The plugin works without every companion integration — it discovers what's installed and routes accordingly. More tools installed means richer context at each phase.

## Updating

Claude Code does not auto-update plugins from third-party marketplaces unless you turn it on, so an install stays on the version it was installed at until you update it.

**Update now** (from a shell):

```
claude plugin marketplace update acsm
claude plugin update auto-claude-skills@acsm
```

The first command refreshes the marketplace catalogue, the second installs the newest version it offers. Start a new session to load it: the skill registry is built at session start.

**Update automatically:** run `/plugin`, open the **Marketplaces** tab, select `acsm` and turn auto-update on. Claude Code then refreshes the marketplace and updates the plugin in the background during interactive sessions; a session that is already running keeps the version it started with.

**For a team**, pre-register the marketplace with auto-update on in a shared `settings.json`:

```json
{
  "extraKnownMarketplaces": {
    "acsm": {
      "source": { "source": "github", "repo": "dkpapadopoulos/auto-claude-skills-marketplace" },
      "autoUpdate": true
    }
  }
}
```

`DISABLE_AUTOUPDATER=1`, `DISABLE_UPDATES=1` or `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1` also turns plugin auto-update off, unless `FORCE_AUTOUPDATE_PLUGINS=1` is set. See [Keep plugins updated](https://code.claude.com/docs/en/plugins/install#keep-plugins-updated) in the Claude Code docs. Release notes are in [CHANGELOG.md](CHANGELOG.md).

## Bundled Skills

This plugin ships 27 skills that phase composition selects automatically. All but `unified-context-stack` (which registers as a plugin) are listed in `config/default-triggers.json` and discoverable at session start. Invoke one explicitly when the routing hasn't picked it up yet.

Three slash commands come with them: `/setup` (install companions and integrations), `/skill-explain "<prompt>"` (show how a prompt is scored), and `/investigate "<service and symptoms>"` (start `incident-analysis` directly).

| Phase | Skill | Purpose |
|-------|-------|---------|
| DISCOVER | [product-discovery](skills/product-discovery/SKILL.md) | Pulls Jira/Confluence context and synthesizes a discovery brief with structured hypothesis fields |
| DESIGN | [design-debate](skills/design-debate/SKILL.md) | Multi-Agent Debate for complex designs — architect + critic + pragmatist with convergence |
| DESIGN | [prototype-lab](skills/prototype-lab/SKILL.md) | Produces 3 thin comparable variants of a proposed design with a mandatory human validation plan |
| DESIGN | [agent-safety-review](skills/agent-safety-review/SKILL.md) | Evaluates autonomous-agent designs for the lethal trifecta (private data + untrusted input + outbound action) |
| DESIGN | [skill-scaffold](skills/skill-scaffold/SKILL.md) | Emits repo-native seed files (SKILL.md skeleton, routing entry, test snippets) when creating new skills |
| PLAN | [second-opinion](skills/second-opinion/SKILL.md) | ONE other model's view — independent opinion (your prior answer withheld) or critique (deliberately included) |
| PLAN | [panel](skills/panel/SKILL.md) | Independent perspectives from SEVERAL models (default: the strongest available Claude model plus each opted-in provider that is available, Codex unless you opt in to Gemini) — single round, verbatim attributed delivery |
| PLAN | [synthesize](skills/synthesize/SKILL.md) | Disagreement-preserving merge of panel output — composition-only |
| PLAN | [image-generation](skills/image-generation/SKILL.md) | Generates one image (icon, illustration, hero) with Gemini through your own `agy` sign-in, locked down; sends only the secret-scanned prompt, and the result is viewed before it is called a match |
| IMPLEMENT | [agent-team-execution](skills/agent-team-execution/SKILL.md) | Executes plans with 3+ independent file-disjoint tasks via parallel specialist agents with shared contracts |
| IMPLEMENT | [batch-scripting](skills/batch-scripting/SKILL.md) | Bulk file operations using `claude -p` with manifest, dry-run, and log-based retry |
| IMPLEMENT | [authorial-judgment](skills/authorial-judgment/SKILL.md) | Editorial pass on a draft the reader will judge the writer by — essays, posts, talks, product copy, letters, outreach emails; not for README/API docs, specs or code |
| REVIEW | [agent-team-review](skills/agent-team-review/SKILL.md) | Multi-perspective parallel code review (security, quality, spec compliance, adversarial governance) |
| REVIEW | [security-scanner](skills/security-scanner/SKILL.md) | STRIDE threat-model pre-pass, then whichever of Semgrep/Opengrep (SAST), Trivy (vulnerabilities) and Gitleaks (secrets) are installed, with a self-healing fix loop |
| REVIEW | [runtime-validation](skills/runtime-validation/SKILL.md) | Proves a change through its real interfaces — browser E2E, API smoke, CLI checks, plus a11y, Lighthouse perf and visual-regression audits, degrading with the tools installed |
| REVIEW | [implementation-drift-check](skills/implementation-drift-check/SKILL.md) | Spec-drift detection, assumption surfacing, and coverage gap identification against Intent Truth |
| REVIEW | [project-verification](skills/project-verification/SKILL.md) | Discovers the repo's declared test/lint/type gate, runs it locally, and emits structured pass/fail evidence |
| REVIEW | [supply-chain-investigation](skills/supply-chain-investigation/SKILL.md) | Advisory-driven org-wide audit of a published supply-chain attack on a registry package |
| DEBUG | [incident-analysis](skills/incident-analysis/SKILL.md) | Tiered GCP log investigation with trace correlation, completeness gates, and canonical postmortem output |
| DEBUG | [incident-trend-analyzer](skills/incident-trend-analyzer/SKILL.md) | On-demand postmortem trend analysis — recurrence grouping, MTTR/MTTD from canonical postmortem corpus |
| SHIP | [openspec-ship](skills/openspec-ship/SKILL.md) | Creates retrospective OpenSpec change, validates, archives, updates changelog |
| SHIP | [deploy-gate](skills/deploy-gate/SKILL.md) | Pre-ship readiness report — the pull request's own reported CI checks, WIP commits, version and design artifacts, and what is still unverified |
| LEARN | [outcome-review](skills/outcome-review/SKILL.md) | Queries PostHog metrics, synthesizes outcome report with per-hypothesis validation, creates follow-up Jira work (gated) |
| LEARN | [alert-hygiene](skills/alert-hygiene/SKILL.md) | Clusters flapping alerts and produces a confidence-grouped report with prescriptive next actions |
| LEARN | [capture-knowledge](skills/capture-knowledge/SKILL.md) | Human-gated capture of a durable team fact into `.claude/knowledge/`, with source-verify and secret-scan |
| LEARN | [improvement-miner](skills/improvement-miner/SKILL.md) | Sweeps eval baselines, gate-status and memory feedback into a ranked proposal report; approved items become GitHub issues |
| Cross-cutting | [unified-context-stack](skills/unified-context-stack/SKILL.md) | Tiered retrieval across External / Internal / Historical / Intent Truth with graceful degradation |

## Optional Integrations

Installed via `/setup` unless noted. The routing engine discovers these automatically and injects phase-appropriate context when they're present.

**Core workflow plugins** — superpowers (brainstorming, TDD, debugging, planning, code review), frontend-design, claude-md-management, claude-code-setup, pr-review-toolkit.

**MCP and context sources** — Context7 (library documentation), GitHub (PR and issue management), Serena (LSP-based symbol navigation), Forgetful Memory (cross-session architectural knowledge), Context Hub CLI (curated doc annotations), PostHog (adoption and experiment metrics for `outcome-review`).

**Phase enhancers** — commit-commands (structured commit/PR workflows), security-guidance (passive write-time guard), feature-dev (parallel exploration agents), hookify (custom behavior rules), skill-creator (skill benchmarking), the per-language `<language>-lsp` plugins (type and compile errors), cozempic (context protection — checkpoints team state before compaction, prunes sessions to stay within context limits).

**Standalone skills** — Anthropic's doc-coauthoring and webapp-testing, and optionally Vercel's web-design-guidelines and react-best-practices for frontend review.

**Command-line tools** — Opengrep or Semgrep, Trivy and Gitleaks for `security-scanner`, which runs whichever are installed; the OpenSpec CLI for `openspec-ship` and spec-driven mode; Codex or Gemini (through Google's `agy` CLI) as the second model for `panel` and `second-opinion`, and `agy` for `image-generation`; `gcloud` and `kubectl` for incident work.

**Agent teams** — `agent-team-execution`, `agent-team-review` and `design-debate` use Claude Code's experimental agent teams; `/setup` offers to set `CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS=1`.

**GCP Observability** — When the observability MCP is installed, incident-analysis and alert-hygiene gain direct log/trace/metric queries instead of falling back to gcloud CLI guidance.

**Org context hub** — if your organization keeps a curated context and specs repo, `/setup` can connect a local clone so sessions in this repo get an index of the parts scoped to it.

**Atlassian Rovo MCP** (formerly Atlassian MCP) — Jira, Confluence, and Compass connect via `/mcp` as a claude.ai managed integration at `https://mcp.atlassian.com/v1/mcp/authv2`. `/setup` includes a walkthrough that detects existing connections, warns on the legacy `/v1/mcp` endpoint, and offers a copy-paste defaults block. Skills prefer the Rovo cross-system `search` tool for unified Jira+Confluence discovery.

## Configuration

Optional. Create `~/.claude/skill-config.json` to customize routing behavior:

```json
{
  "overrides": {
    "brainstorming": { "triggers": ["+prototype", "-design"] },
    "security-scanner": { "enabled": false }
  },
  "custom_skills": [
    {
      "name": "my-conventions",
      "role": "domain",
      "invoke": "Skill(my-conventions)",
      "triggers": ["review", "refactor"],
      "description": "Team coding standards"
    }
  ]
}
```

Trigger syntax: `"+keyword"` adds, `"-keyword"` removes, `"keyword"` replaces all defaults.

Other keys in the same file:

| Key | Values | Effect |
|-----|--------|--------|
| `preset` | `standard` (same as none), `full`, `starter`, `spec-driven` | `starter` routes only to brainstorming, planning, debugging, code review, verification and branch finishing; `spec-driven` is [multi-user mode](#multi-user-mode-spec-driven) |
| `phase_enforcement.skill_sequencing` | `deny`, `warn`, `off` | What happens when a skill is invoked before an earlier step of the workflow has evidence. Default: `warn` (`deny` in this plugin's own repository) |
| `phase_enforcement.outbound` | `deny`, `warn`, `off` | Whether an agent push of workflow-covered work with no design or plan evidence is refused. Default: `warn`, which only records it |
| `consultation.egress_consent` | `enforce`, `warn` | Whether sending a package to another vendor's model needs your approval of that exact package. Default: `enforce` |

## Multi-User Mode (spec-driven)

For repos with ≥2 active developers, turn on **spec-driven mode**: design intent belongs in `openspec/changes/<feature>/` (visible to teammates via `git pull` once you commit it) instead of gitignored `docs/plans/`. The plugin does not check that it was written there. Every PR is validated by a GitHub Actions gate.

**30-second setup:**

1. **Enable the preset** in `~/.claude/skill-config.json`:
   ```json
   { "preset": "spec-driven" }
   ```

2. **Install the CI gate** — copy two files from this plugin's repo into your target repo:
   - `.github/workflows/openspec-validate.yml`
   - `scripts/validate-active-openspec-changes.sh`

   Or run `/setup` in Claude Code — it will offer to copy them for you.

3. **Commit and push:**
   ```bash
   git add .github/workflows/openspec-validate.yml scripts/validate-active-openspec-changes.sh
   git commit -m "ci: add OpenSpec Validate PR gate"
   ```

4. **Mark the check as Required** in GitHub Settings → Branches → Branch protection rules for `main`. Add `OpenSpec Validate` to the required status checks list.

Full setup guide and rollback steps: [docs/CI.md](docs/CI.md).

**Optional: per-capability review routing.** Copy `.github/CODEOWNERS.template` into your repo as `.github/CODEOWNERS` and replace the `@your-*-team` placeholders. Every PR that touches a capability's spec will auto-request review from that capability's owner.

**What changes:** design intent belongs in `openspec/changes/<feature>/proposal.md` + `design.md` + `specs/<cap>/spec.md` (committed) instead of `docs/plans/*.md` (gitignored). Each session is told so once, at start; `design-debate` writes its output there; and `openspec-ship` validates and syncs the existing change at SHIP time instead of creating from scratch. There is no per-prompt reminder during an ordinary DESIGN step, so if nobody wrote the change earlier it is created at SHIP and CI has nothing to validate until then. Task plans (`docs/plans/*-plan.md`) stay local in both modes.

**Without the CI gate installed:** session-start emits a one-line warning nudging you to run `/setup` or copy the workflow files manually.

## Diagnostics

```
/skill-explain "design a secure frontend component"
```

Shows trigger matches, scoring, role-cap filtering, and the context that would be injected.

| Variable | Effect |
|----------|--------|
| `SKILL_EXPLAIN=1` | Routing explanation with raw scores to stderr |
| `SKILL_VERBOSE=1` | Full output regardless of session depth |
| `ACS_STICKY_REPEAT=shadow\|trial\|suppress\|off` | Experiment (#333; stage A closed 2026-10-13 by amendment A4 with zero would-hide rows, see `tests/probes/routing-precision/README.md`). Inside a workflow, a bare reply such as "yes" re-displays the current step's `MUST INVOKE` block. `shadow` (default) displays as before and records (in `~/.claude/.sticky-repeat-shadow.d/`, no prompt text) what a "don't repeat a step already shown" rule would hide; `trial` hides it in half of sessions; `suppress` in all; `off` disables the rule and its record. Routing state and the push gate are identical in every mode |

## What It Is Not

- **Not IDE autocomplete.** It doesn't suggest code inline — it routes to skills and workflows that guide how you work.
- **Not a ticketing or backlog system.** It can pull context from Jira via MCP, but doesn't manage tickets.
- **Not a monitoring platform.** It investigates incidents and analyzes alert hygiene using your existing GCP infrastructure, but doesn't deploy alerting policies or run monitoring.

It orchestrates Claude Code's in-session workflow and points to external tools where relevant.

## Uninstalling

```
/plugin uninstall auto-claude-skills@acsm
```

---
name: deploy-gate
description: Use when preparing to ship or release — before pushing to production, promoting a build, or finalizing a branch — to check the PR's reported CI checks, WIP commits, and version and design artifacts, and report what is still unverified
role: domain
phase: SHIP
priority: 19
triggers:
  - "(deploy|release|promote|launch|go.live|readiness|pre.?deploy|ship.*prod)"
precedes:
  - openspec-ship
requires:
  - verification-before-completion
---

# Deploy Gate v0.1

A thin checklist-runner that checks deployment preconditions before shipping and reports what it could not verify. This skill checks preconditions — it does NOT execute deployments, manage rollbacks, or monitor rollouts.

## When This Activates

- Part of the SHIP phase composition chain
- Runs after `verification-before-completion` confirms code correctness
- Runs before `openspec-ship` generates documentation
- Can also be triggered explicitly: "check deployment readiness", "run deploy gate"

## Checklist

Run each check. Report pass/fail with evidence. Do not block on warnings — report them and let the human decide.

**This version never reports GO.** How GitHub itself evaluates required checks, statuses on the test merge commit and local release evidence are not evaluated yet (#462), so the best overall result is **"release readiness unverified"**: no check found a blocker, and the release decision stays with the human.

### Required Checks (must pass)

1. **CI Status: reported PR checks** (fail-closed: absent ≠ green)
   ```bash
   bash '<PLUGIN_ROOT>/skills/deploy-gate/scripts/reported-checks.sh' [<pr-number>]
   ```
   Omit the number to check the current branch's PR. The script resolves the PR once, reads every page of its head commit's checks by that commit's SHA, discovers the required contexts configured for the base branch (rulesets and classic protection), reads the repository release policy at the base branch tip (below), then checks that neither the head nor the base moved. It prints `result: <word>` first, then `pr:`, `head:`, `base:`, `surface:`, one `check:` line per check, a `policy:` line, a `release-policy:` line, a `release-policy-change:` line when the PR edits the policy, one `required:` line per requirement and a `required-head:` summary. Act on the exit status:

   | Exit | `result:` | Gate |
   |---|---|---|
   | 0 | `passed` | PARTIAL, reported as **"reported PR checks passed"** with the head SHA, plus the `required-head:` line. At least one context is required or declared, and each has passing head evidence. Not a release pass: statuses on the test merge commit and how GitHub itself evaluates required checks are not evaluated yet (#462), so the overall result can be at most "release readiness unverified". At least one check succeeded; skipped and neutral ones do not block; name them. |
   | 1 | `failed`, `missing`, `unconfigured`, `pending` or `skipped` | FAIL. Name each failed, cancelled, timed-out or unfinished check. `missing` means a required or declared context (a `required:` line) has no eligible evidence on the head commit, or only another app reported it (`source-mismatch`); name those contexts. `unconfigured` means the reported checks passed but no context is required or declared: **no release-check policy configured** that this viewer can see, or only a required-workflow or code-scanning rule, which is not evaluated. Say so and suggest a required check (a ruleset) or a `.release-policy.yml`; never report it as a pass. `skipped` means every reported check was skipped or neutral, so nothing ran. |
   | 2 | `absent` | FAIL: no checks are reported and nothing is required, so no release-check policy is configured either; absent ≠ green. Only this result may be followed by the local verification below. |
   | 3 | `unavailable` | FAIL with the printed `reason:` (`pr_required`: no PR for this branch; "required-check discovery unavailable": the base branch, its rules or its release policy could not be read; "release policy invalid": the file breaks the rules below, at the line named; auth, network, rate limit, a commit that could not be read, inconsistent pages, a head or base that moved during the read, more than 2,000 checks, a required context that cannot be attributed to the app it is pinned to (`source-unverified`), an unreadable or unrecognised response). If the head or base moved, run the script again. Discovery that could not complete is never "no policy". This is not absence: it never opens the local path. |

   Read the `required:` lines as **head evidence**, not as "GitHub would accept this". A context with `source unknown` comes from classic protection that this viewer sees only as names; it is not "any source". It is matched by name and its source is not checked, so its passing evidence reads `passed-by-name`: say so when you report it. If `required-head:` says `none discovered`, report it together with the `policy:` line's classic visibility; it does not prove that no checks are required. Merge-queue, required-workflow and code-scanning rules are reported as present and not evaluated; with a required-workflow or code-scanning rule, a head with no checks is `missing`, never `absent`. The script needs a gh whose `api` supports `--paginate --slurp` and a GitHub that serves the branch-rules endpoint; without either, every run is `unavailable`.

   **Release policy (`.release-policy.yml`).** A repository adds checks to what GitHub requires, or defines the set when GitHub requires none, in a committed `.release-policy.yml`:

   ```yaml
   version: 1
   checks:
     additional:
       - context: build          # the exact check or status name
         app_id: 15368           # only this GitHub App counts (15368 is GitHub Actions)
       - context: 'ci/circleci: test'
         app_id: null            # any source, stated explicitly
   ```

   The script reads it from the **base branch tip**, pinned to the commit SHA the `release-policy:` line prints. It is never read from the PR or the merge base. If the head commit's copy differs from the base tip's, the `release-policy-change:` line says so and the base copy still applies. The difference may come from the PR or from changes on the base since the branch was cut: report it for human review without blaming either, and do not treat the head's copy as policy. A missing file means hosted verification with no additional checks. Declared checks are added to GitHub's requirements, never in place of them: a context GitHub pins to an app stays pinned, and each is reported on its own `required:` line, `via release policy`. Parsing is strict, in a small YAML subset: block form only, with spaces, no tabs or anchors. A value that YAML could read as something other than text, such as `on`, `yes` or anything starting with a digit, must be quoted. Unknown keys, another `version`, an invalid or missing `app_id`, and a context listed twice are errors. `verification.mode: hosted` is accepted; `local` is refused until local release evidence is evaluated, and the file never opens the local path below.

   Never substitute `gh run list` or any other repository-wide run, and never take a pass from `gh pr checks --json`'s exit code, which is 0 even when a check has failed. The newest run in a repository can belong to another branch or commit, and an earlier version of this check fell back to it: a failed, pending, absent or unreadable PR result then printed `success`.

   **Local verification of record:** only when the script exited 2 (`absent`) AND the repository has no hosted CI configured, you MAY accept a local verification in its place. `absent` alone is not enough: checks that are configured but have not reported yet (just after a push, a path-filtered workflow, a run awaiting approval) also read as `absent`. Look for workflow files under `.github/workflows/` at the head commit and ask the user whether another CI reports to GitHub; if CI is configured, wait for it and run the script again instead. Without a pull request the script reports `unavailable` with the reason `pr_required`, so a repository that works without PRs has no local-evidence path in this version; #462 defers those repositories. Under those conditions you MAY accept a fresh `~/.claude/.skill-project-verified-<token>` evidence file as verification performed on substrate `local` ONLY when its `failed` list is empty, its `could_not_verify` list is empty, its `passed` list names at least one check, `gate_gaming_status` is **exactly `clean`**, AND `coverage_adequacy_status` is **not `suspect`**. Any other value for `gate_gaming_status` — `suspect` (a possibly-gamed gate), `unverified` (the gate-gaming check could not run), or the field **absent** — MUST NOT be accepted: require the positive `clean` assertion, because absence is not proof (just as a non-empty `could_not_verify`, a gate that could not run, is not).

   `coverage_adequacy_status` has a deliberately different acceptance rule than `gate_gaming_status`, in parity with `project-verification`'s own tri-state contract for the field. A `suspect` value (new code shipping below the changed-line coverage floor) BLOCKS acceptance the same way `gate_gaming_status: suspect` does — both are positive evidence of a problem, not mere absence of proof. But `unverified` or an absent `coverage_adequacy_status` does NOT block acceptance, unlike an absent `gate_gaming_status`. This asymmetry is intentional: `project-verification`'s adequacy check is itself fail-open by contract — `unverified` (no coverage tooling present, or an unparseable artifact) MUST NOT block there — so treating an absent or `unverified` field as a rejection here would silently re-impose a block the upstream check explicitly disclaims, penalizing repos that simply lack coverage tooling rather than repos with a demonstrated coverage gap.

   Since absence-of-failure is not proof-of-pass, when rejecting evidence surface the specific reason (which gates could not be verified, that gate-gaming was detected/unverified in the diff, or that `coverage_adequacy_status` was `suspect`) rather than only reporting that hosted CI was absent. Still surface that hosted CI was absent rather than claiming hosted-CI green. This evidence is advisory provenance, not a non-bypassable gate, and accepting it is PARTIAL too: the overall result stays "release readiness unverified".

2. **No WIP Commits**
   ```bash
   git log --oneline origin/main..HEAD | grep -iE '(wip|fixup|squash|todo|hack|tmp)'
   ```
   Gate: No WIP-pattern commits on the branch.

3. **Version/Changelog Updated** (if applicable)
   Check if `CHANGELOG.md`, `package.json`, or version file was modified in this branch.
   Gate: Soft — warn if no version change detected.

4. **Design Intent Exists**
   Run `bash '<PLUGIN_ROOT>/scripts/resolve-design-doc.sh' --slug <change-slug>`, where the slug is the change's folder name under `openspec/changes/` or the name the user gave. If you have neither, omit `--slug`; do not make one up from the branch name. It prints `<outcome> <source> <path> <count>`, tab-separated.
   Gate: Soft — warn on `stale` (a design doc was recorded and its file is gone). `resolved` passes. `absent` and `ambiguous` are informational: say which, without a warning, because most work has no design doc. Without `--slug`, `absent` means only that nothing was recorded; no file was searched for. On exit 3 report "could not check"; that is not a pass. On exit 2 the slug was refused and nothing was checked: run again with the right slug or without `--slug`.

### Advisory Checks (warn only)

5. **Branch Protection**
   ```bash
   gh api repos/{owner}/{repo}/branches/main/protection 2>/dev/null | jq '.required_status_checks'
   ```
   Report whether branch protection is configured.

6. **Dependent Services Notified**
   Prompt: "Does this change affect any downstream services or consumers? If yes, have they been notified?"
   This is a human checkpoint, not an automated check.

7. **Feature Flags**
   Prompt: "Is this change behind a feature flag? If yes, confirm the flag default is OFF."

## Project-Local Override

If `.deploy-checklist.yml` exists in the repo root, read it and use its checklist instead of the defaults above. A command gated on its exit code is pass/no-pass only: a non-zero exit is a FAIL, it cannot tell absent CI from a failed query, and it never opens the local-verification path, which follows only the helper's `absent` result. Format:

```yaml
required:
  - name: Reported PR checks passed
    # Gate on the buckets, not on gh's exit code: plain `gh pr checks` exits 0
    # with a cancelled check or with every check skipped. This prints `true` only
    # when at least one check passed and every other one passed or was skipped;
    # a failed query and "no checks" both print nothing. Never add a
    # `|| gh run list` fallback: the newest run in a repository can belong to
    # another commit.
    command: test "$(gh pr checks --json bucket --jq '[.[].bucket] | any(. == "pass") and all(. == "pass" or . == "skipping")')" = true
    gate: exit_code_zero
  - name: No WIP commits
    command: git log --oneline origin/main..HEAD | grep -iE '(wip|fixup|squash)'
    gate: exit_code_nonzero  # grep returns 1 when no match = good
advisory:
  - name: Migration reviewed
    prompt: "Have database migrations been reviewed by the DBA?"
```

## Output

Report as a structured checklist:

```markdown
## Deploy Gate Results

| # | Check | Status | Evidence |
|---|-------|--------|----------|
| 1 | CI Status | PARTIAL | Reported PR checks passed on PR #123, head `4f2c1a9` (3 passed, 1 skipped: `CI / docs-only`); required checks not evaluated |
| 2 | No WIP commits | PASS | 0 WIP-pattern commits found |
| 3 | Version updated | WARN | No version change detected |
| 4 | Design intent | PASS | `resolved` (docs-plans): docs/plans/2026-04-15-feature-design.md |
| 5 | Branch protection | INFO | Required status checks: [ci/build] |
| 6 | Dependent services | HUMAN | User confirmed: no downstream impact |
| 7 | Feature flags | SKIP | No feature flags in this change |

**Result: release readiness unverified** (0 failures, 2 warnings). Reported PR checks passed, but required checks were not evaluated (#462), so this is not GO. The release decision is the human's.
```

## Staged Rollout & Rollback Plan (advisory)

This gate checks preconditions; it does not execute the rollout. The human's
release decision is only meaningful against a **pre-agreed** rollout and rollback
plan. Before the human promotes, confirm they have these defined (surface them;
do not enforce):

**Progressive canary stages.** Ship to a small slice first, bake, then widen.
A typical ladder — adjust to traffic and risk:

| Stage | Traffic | Bake (target soak) | Advance when |
|-------|---------|-----------------|--------------|
| Canary | ~5% | long enough to cover peak + one full request mix | no trigger tripped |
| Early | ~25% | shorter than canary — request mix already characterized | no trigger tripped |
| Half | ~50% | shorter still | no trigger tripped |
| Full | 100% | monitor | stable |

**Rollback triggers (define BEFORE rollout, measured against the pre-deploy
baseline — not against zero):**
- **Error rate** — e.g. roll back if 5xx / error-event rate exceeds baseline by a
  pre-set margin (a relative bump, e.g. +0.5pp absolute or +50% relative, whichever
  the team picks) sustained over the bake window.
- **Latency** — e.g. roll back if p95 (and/or p99) exceeds the baseline by a pre-set
  margin sustained over the bake window. Use the same percentile the SLO is written in.
- **Saturation** — CPU/memory/connection-pool/queue-depth nearing limits at the
  current canary share (it will scale ~linearly as traffic widens).

**Rollback is the default, not the exception.** If a trigger trips, revert first and
diagnose after — do not "wait and see" while widening. Prefer a fast revert path
(redeploy previous image / flip the flag) over a forward-fix under load.

If any required check FAILS, report the failure clearly and stop. Do not proceed to openspec-ship. If none fails, report "release readiness unverified" (never GO in this version); openspec-ship may follow.

## Verification

Before reporting "release readiness unverified", confirm -- with evidence, not assumption. Never report GO: required checks are not evaluated in this version (#462).

- Every Required Check ran and its result was observed this session (CI status fetched with `reported-checks.sh`, not presumed green).
- No checklist item sits in an unknown state being treated as a pass. For CI, only `result: passed` clears the check, and only as PARTIAL; `absent` passes only through accepted local evidence, and `unavailable` never does.
- Version and design-artifact checks reference the actual files, not memory.
- On any required-check FAIL, the verdict is STOP -- openspec-ship is not invoked.

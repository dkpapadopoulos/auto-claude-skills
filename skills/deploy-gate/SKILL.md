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

**The best overall result is "configured release evidence satisfied"**, naming the candidate (the PR head) and the policy commit. It is an evidence report, not deployment authorization: how GitHub itself evaluates required checks (event eligibility, the latest suite per workflow) is not evaluated, evidence on the test merge commit can only block, never pass, and the release decision stays with the human. This skill never reports GO.

### Required Checks (must pass)

1. **CI Status: reported PR checks and the release policy** (fail-closed: no checks ≠ green)
   ```bash
   bash '<PLUGIN_ROOT>/skills/deploy-gate/scripts/reported-checks.sh' [<pr-number>]
   ```
   Omit the number to check the current branch's PR. The script resolves the PR once, reads every page of its head commit's checks by that commit's SHA, discovers the required contexts configured for the base branch (rulesets and classic protection), reads the repository release policy at the base branch tip (below), reads the PR's test merge commit when GitHub requires a context (below), then checks that neither the head, the base nor the merge commit moved. It prints `result: <word>` first, then `pr:`, `head:`, `base:`, `surface:`, one `check:` line per check, the `merge-commit` lines, a `policy:` line, a `release-policy:` line, a `release-policy-change:` line when the PR edits the policy, one `required:` line per requirement, a `required-head:` summary and, in local mode, the `local-gate` lines (below). Act on the exit status:

   | Exit | `result:` | Gate |
   |---|---|---|
   | 0 | `passed` | PASS as **"configured release evidence satisfied"**, with the candidate and policy SHAs from the `reason:` line, plus the `required-head:` line (and `local-gate:` in local mode). Every required or declared context has passing head evidence, and in local mode the local gate passed. Say that it is an evidence report, not deployment authorization, and name what the `reason:` line says is not evaluated. Skipped and neutral checks do not block; name them. |
   | 1 | `failed`, `missing`, `unconfigured`, `pending` or `skipped` | FAIL. Name each failed, cancelled, timed-out or unfinished check. `missing` means a required or declared context (a `required:` line) has no eligible evidence on the head commit, or only another app reported it (`source-mismatch`); name those contexts. `unconfigured` means no context is required or declared: **no release-check policy configured** that this viewer can see, or only a required-workflow or code-scanning rule, which is not evaluated. It is also the result when no checks are reported at all; they may not have reported yet, so wait and run the script again. Say so and suggest a required check (a ruleset), `checks.additional` in a `.release-policy.yml`, or opt in to local release evidence with `verification.mode: local` (below); never report it as a pass. `skipped` means every reported check was skipped or neutral, so nothing ran. In local mode `failed` and `missing` can come from the local gate: report its lines. |
   | 3 | `unavailable` | FAIL with the printed `reason:` (`pr_required`: no PR for this branch; "required-check discovery unavailable": the base branch, its rules or its release policy could not be read; "release policy invalid": the file breaks the rules below, at the line named; auth, network, rate limit, a commit that could not be read, inconsistent pages, a head or base that moved during the read, more than 2,000 checks, a required context that cannot be attributed to the app it is pinned to (`source-unverified`), an unreadable or unrecognised response, a test merge commit that could not be established or used). If the head, base or merge commit moved, or mergeability remained UNKNOWN, run the script again. Discovery that could not complete is never "no policy". Local evidence never improves it. |

   Read the `required:` lines as **head evidence**, not as "GitHub would accept this". A context with `source unknown` comes from classic protection that this viewer sees only as names; it is not "any source". It is matched by name and its source is not checked, so its passing evidence reads `passed-by-name`: say so when you report it. If `required-head:` says `none discovered`, report it together with the `policy:` line's classic visibility; it does not prove that no checks are required. Merge-queue, required-workflow and code-scanning rules are reported as present and not evaluated; with a required-workflow or code-scanning rule, a head with no checks is `missing`, never `unconfigured`. The script needs a gh whose `api` supports `--paginate --slurp` and a GitHub that serves the branch-rules endpoint; without either, every run is `unavailable`.

   **The test merge commit: it can only block.** When a ruleset or classic protection requires a context, the script also reads the merge commit GitHub exposes for the PR (`merge-commit:`). A failed or pending result there for a GitHub-required context blocks, even when the head passed: GitHub was measured to block on it (github.com, any-source ruleset requirements, loose mode). A pass there never stands in for the head's evidence, and a context declared only in `.release-policy.yml` is judged on the head alone. A `required:` line ending `test merge commit: <state>` shows that evidence; `undetermined` means a pinned context has same-named evidence there from no matching app, which is `unavailable`. `merge-check:` lines marked `(not required: information only)` never block. Report a `merge-commit-stale:` line: the merge commit was built on an older base, and its evidence is for that combination. A conflicting or closed PR has no merge commit, and the head decides.

   **Release policy (`.release-policy.yml`).** A repository adds checks to what GitHub requires, or defines the set when GitHub requires none, in a committed `.release-policy.yml`:

   ```yaml
   version: 1
   verification:
     mode: hosted              # hosted (the default) or local (below)
   checks:
     additional:
       - context: build          # the exact check or status name
         app_id: 15368           # only this GitHub App counts (15368 is GitHub Actions)
       - context: 'ci/circleci: test'
         app_id: null            # any source, stated explicitly
   ```

   The script reads it from the **base branch tip**, pinned to the commit SHA the `release-policy:` line prints. It is never read from the PR or the merge base. If the head commit's copy differs from the base tip's, the `release-policy-change:` line says so and the base copy still applies. The difference may come from the PR or from changes on the base since the branch was cut: report it for human review without blaming either, and do not treat the head's copy as policy. A missing file means hosted verification with no additional checks. Declared checks are added to GitHub's requirements, never in place of them: a context GitHub pins to an app stays pinned, and each is reported on its own `required:` line, `via release policy`. Parsing is strict, in a small YAML subset: block form only, with spaces, no tabs or anchors. A value that YAML could read as something other than text, such as `on`, `yes` or anything starting with a digit, must be quoted. Unknown keys, another `version`, an invalid or missing `app_id`, and a context listed twice are errors. `verification.mode` is `hosted` (the default) or `local` (below); `max_age_minutes` is allowed only with `local`.

   Never substitute `gh run list` or any other repository-wide run, and never take a pass from `gh pr checks --json`'s exit code, which is 0 even when a check has failed. The newest run in a repository can belong to another branch or commit, and an earlier version of this check fell back to it: a failed, pending, absent or unreadable PR result then printed `success`.

   **Local release evidence (`verification.mode: local`).** A repository that also requires its declared local gate says so on the base branch:

   ```yaml
   version: 1
   verification:
     mode: local
     max_age_minutes: 60       # optional, 1 to 1440; how old a release record may be
   ```

   This only adds a requirement, the local gate. It never stands in for a hosted check: a hosted failure, a pending check and an `unavailable` result are never improved by local evidence. When nothing hosted is required or declared, the reported checks are neutral, unless one failed, is pending or holds a value the script does not recognise. The script judges `~/.claude/.skill-release-evidence-<PR head SHA>.json`, written by `verify-and-record.sh --release --policy-base <base tip SHA>`, by seven rules, and prints:
   - `local-gate: <state>`;
   - `local-gate-reason:`, the first rule that failed;
   - `local-gate-base-moved:` when the base has moved since the run but `.verify.yml` and `.release-policy.yml` are unchanged.

   When it prints `local-gate-run:`, there is no eligible record and this checkout is at the PR head. Run that exact line in the background, because the gate can take many minutes and calls over about two minutes are backgrounded. Wait for that run to exit, never for the record file: the writer can refuse at once and write nothing. If it exits 0 and printed `release record written:`, run the script again. Any other exit is a refusal or a failed run: report its output and stop. If the reason says to fetch the base branch, fetch it and run the script again first. In a shallow clone the script may be unable to show how the run's base relates to the tip; the reason then says so, and you fetch more history of the base branch before running the script again. If `local-gate-reason:` says this checkout is not at the PR head, check out the PR head and run the script again; never run the writer anywhere else.

   The writer runs the commands `.verify.yml` declares at the base, not the PR's copy. It refuses to start on a dirty tree, and it records whether the gate left files behind. A gate that leaves untracked files that are not ignored never produces eligible evidence: add them to .gitignore. A command name in `.verify.yml` must not contain a comma: the release record cannot carry it, so the writer refuses it and the script names it. Report the `local-gate:` and `local-gate-reason:` lines verbatim.

   These checks establish evidence consistency, not authenticity. The record is a file this machine wrote, and the commands run the PR's own copies of the scripts they call. GitHub enforcement and deployment permissions remain the gates. Never accept the push gate's per-session verification verdict as release evidence. Without a pull request the script reports `unavailable` with the reason `pr_required`, so a repository that works without PRs has no local-evidence path in this version; #462 defers those repositories.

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

If `.deploy-checklist.yml` exists in the repo root, read it and run its checks in addition to the defaults above. It never replaces check 1: the CI status always comes from `reported-checks.sh`, because only it reads the base-pinned release policy, reports required or declared contexts that are missing, and judges local release evidence. Do not put a CI check in the project checklist; `gh pr checks` and `gh run list` evaluate none of those. A command gated on its exit code is pass/no-pass only: a non-zero exit is a FAIL. Format:

```yaml
required:
  - name: No WIP commits
    command: git log --oneline origin/main..HEAD | grep -iE '(wip|fixup|squash)'
    gate: exit_code_nonzero  # grep returns 1 when no match = good
  - name: Migrations apply cleanly
    command: make migrate-check
    gate: exit_code_zero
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
| 1 | CI Status | PASS | Configured release evidence satisfied on PR #123: candidate `4f2c1a9`, policy `main` at `9e01b7c` (3 passed, 1 skipped: `CI / docs-only`) |
| 2 | No WIP commits | PASS | 0 WIP-pattern commits found |
| 3 | Version updated | WARN | No version change detected |
| 4 | Design intent | PASS | `resolved` (docs-plans): docs/plans/2026-04-15-feature-design.md |
| 5 | Branch protection | INFO | Required status checks: [ci/build] |
| 6 | Dependent services | HUMAN | User confirmed: no downstream impact |
| 7 | Feature flags | SKIP | No feature flags in this change |

**Result: configured release evidence satisfied** (0 failures, 2 warnings) for candidate `4f2c1a9` and policy `main` at `9e01b7c`. This is an evidence report, not deployment authorization: GitHub's own evaluation of required checks is not evaluated, and the test merge commit was read for blockers only. The release decision is the human's.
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

If any required check FAILS, report the failure clearly and stop. Do not proceed to openspec-ship. If none fails, report the CI result as the script's `reason:` line words it (never GO); openspec-ship may follow.

## Verification

Before reporting "configured release evidence satisfied", confirm -- with evidence, not assumption. Never report GO: this is an evidence report, not deployment authorization.

- Every Required Check ran and its result was observed this session (CI status fetched with `reported-checks.sh`, not presumed green).
- No checklist item sits in an unknown state being treated as a pass. For CI, only `result: passed` clears the check; `unconfigured` and `unavailable` never do, and local evidence counts only through the script's `local-gate: passed`.
- Version and design-artifact checks reference the actual files, not memory.
- On any required-check FAIL, the verdict is STOP -- openspec-ship is not invoked.

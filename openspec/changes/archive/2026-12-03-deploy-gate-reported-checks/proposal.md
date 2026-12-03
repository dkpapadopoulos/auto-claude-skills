# deploy-gate reads the pull request's own reported checks

Refs #462 (first slice; the issue stays open for the full readiness policy).

## Why

`deploy-gate`'s CI check ran `gh pr checks --fail-fast` and, on any non-zero exit, fell back to `gh run list --limit 1`: the newest Actions run in the whole repository, on any branch. With a stubbed `gh` whose PR checks were failed, pending, absent or unreadable (auth error) while an unrelated run was green, all four printed `CI conclusion: success`. The canonical requirement's "absent ≠ green" rule failed only when both commands came back empty, which never happens in a repository with any Actions history.

## What changes

- `skills/deploy-gate/scripts/reported-checks.sh` reads one `gh pr view --json number,headRefOid,statusCheckRollup` response, so the head SHA and the checks describe the same moment, and classifies Check Runs and legacy commit statuses into `passed` (0), `failed`/`pending`/`skipped` (1), `absent` (2) and `unavailable` (3). It never consults a repository-wide run.
- `gh pr view` rather than `gh pr checks --json`: measured on gh 2.106.0, the latter exits 0 when a check has failed, and exits 1 with empty stdout both for "no checks" and for a failed query, so absence could be told from an outage only by gh's error wording.
- **deploy-gate never reports GO in this version.** A reported-checks pass is PARTIAL and the best overall result is "release readiness unverified": one green reported check next to a required check that never reported must not read as release green.
- More than 100 checks is `unavailable`: gh v2.106.0 reads every page after the first by PR ID from the newest commit of the PR (`preloadPrChecks`, `commits(last: 1)`), so a push during pagination can mix commits under one head. Reading the rollup by commit SHA is part of the full policy.
- Skipped and neutral checks do not block and are named, provided at least one check succeeded. When every reported check was skipped or neutral nothing ran, and the result is `skipped`, which blocks and is not `absent`. A pass is reported as "reported PR checks passed", never as readiness.
- Local verification evidence may follow only an `absent` result in a repository with no hosted CI configured, never `unavailable`: an outage or auth failure is not the absence of CI, and neither is configured CI that has not reported yet, which also reads as `absent`. The canonical trigger was "no hosted CI is configured"; it is kept, and the absent result is added as a necessary condition. How "no CI configured" is established stays a judgement in the skill text (workflow files plus asking the user); a deterministic test is part of the full policy.
- Check names and the `reason:` line (gh's stderr can carry a branch name) pass through one shared strip before printing: control characters (C0, DEL, C1), Unicode line and paragraph separators, bidirectional marks and isolates, zero-width characters and the BOM. A response that is not exactly one JSON document is `unavailable`.
- The `.deploy-checklist.yml` example gates on `gh pr checks --json bucket` (at least one `pass`, every other `pass` or `skipping`) instead of `gh pr checks --fail-fast`: `--fail-fast` applies only with `--watch`, and plain `gh pr checks` exits 0 with a cancelled check or with every check skipped. The output example no longer shows a "last run".

## Behaviour change for local-only repositories

Without a pull request the helper reports `unavailable` (gh finds no PR), and `unavailable` never opens the local-evidence path. The old check fell through to an empty `gh run list` in a repository without CI, read that as absent, and could accept local evidence. A repository that works without PRs therefore loses the local-evidence path in this version. This follows the owner's scope (hosted verification stays PR-based in this slice); the supported no-PR behaviour belongs to #462's explicit local-only policy.

## Deliberate changes to canonical text

- **Zero-step runs.** The canonical requirement said a run that concluded with zero completed steps MUST fail closed. The reported checks carry no step count, so the requirement now covers only what GitHub reports with a non-success conclusion (failure, startup failure), which is classified as failed. A zero-step run that GitHub reports as success cannot be told from a real success here; the requirement says so rather than claiming coverage. The scenario is kept with that GIVEN.
- **Duplicate check names** are counted separately rather than keeping the newest per name, as #462 point 7 suggested. `gh pr checks` deduplicates by name, workflow and event, but `gh pr view`'s rollup carries no event, so merging by name and workflow could hide a failed push run behind a passing pull_request run. Counting each entry can only over-block.

## Not changed

Required-check completeness, pinned check sources, test-merge-commit statuses, the candidate when there is no PR, and release eligibility of local evidence (opt-in, exact candidate SHA, clean tree including untracked files, tiers). Those are the full policy in #462. The helper also does not compare the PR's head with local HEAD or check that the PR is open, so with no argument it can report on a merged or closed PR for the branch; candidate resolution is part of the full policy. The local-evidence acceptance rules are unchanged apart from the trigger.

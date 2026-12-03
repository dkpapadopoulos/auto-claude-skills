# deploy-gate reads the pull request's own reported checks

Refs #462 (first slice; the issue stays open for the full readiness policy).

## Why

`deploy-gate`'s CI check ran `gh pr checks --fail-fast` and, on any non-zero exit, fell back to `gh run list --limit 1`: the newest Actions run in the whole repository, on any branch. With a stubbed `gh` whose PR checks were failed, pending, absent or unreadable (auth error) while an unrelated run was green, all four printed `CI conclusion: success`. The canonical requirement's "absent ≠ green" rule failed only when both commands came back empty, which never happens in a repository with any Actions history.

## What changes

- `skills/deploy-gate/scripts/reported-checks.sh` reads one `gh pr view --json number,headRefOid,statusCheckRollup` response, so the head SHA and the checks describe the same moment, and classifies Check Runs and legacy commit statuses into `passed` (0), `failed`/`pending` (1), `absent` (2) and `unavailable` (3). It never consults a repository-wide run.
- `gh pr view` rather than `gh pr checks --json`: measured on gh 2.106.0, the latter exits 0 when a check has failed, and exits 1 with empty stdout both for "no checks" and for a failed query, so absence could be told from an outage only by gh's error wording.
- Skipped and neutral checks do not block and are named. A pass is reported as "reported PR checks passed", never as readiness.
- Local verification evidence may follow only an `absent` result, never `unavailable`: an outage or auth failure is not the absence of CI.
- The `.deploy-checklist.yml` example drops `--fail-fast` (it applies only with `--watch`), and the output example no longer shows a "last run".

## Not changed

Required-check completeness, pinned check sources, test-merge-commit statuses, the candidate when there is no PR, and release eligibility of local evidence (opt-in, exact candidate SHA, clean tree including untracked files, tiers). Those are the full policy in #462. The local-evidence acceptance rules are unchanged apart from the absent-only trigger.

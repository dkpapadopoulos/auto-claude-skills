# deploy-gate evaluates opted-in local release evidence

Refs #462 (fifth slice). The owner's decisions are in issue comment 7408754027 (2026-12-04); the design is in `design.md` next to this file.

## Why

Before this slice, a repository without hosted CI reached release through a judgment the agent made. The helper said `absent`, the agent looked for workflow files and asked the user, and then read the per-session verification verdict with field rules written in prose. Nothing deterministic decided it, and the verdict did not say which pull request head, gate declaration or policy it covered. The verdict cap, "release readiness unverified", was to stay until both the release policy (slice 4) and local evidence (this slice) had landed.

## What changes

- **Opt-in local mode.** `.release-policy.yml` on the base branch accepts `verification.mode: local`, with an optional `max_age_minutes` (1 to 1440, default 60). It adds one requirement, the local gate. It never stands in for a hosted requirement, and a hosted failure, pending check or failed read is never improved by local evidence.
- **A release run of the writer.** `scripts/verify-and-record.sh --release --policy-base <sha>` runs the commands declared in `.verify.yml` at the policy base, not the PR's edited copy. It refuses a dirty start and writes a version 2 record to `~/.claude/.skill-release-evidence-<candidate sha>.json`. The record names the candidate and base commits, the blob ids of both configuration files, every declared command and its outcome, the gate-gaming status, clean-tree flags at start and end, and UTC times. It does not touch the per-session verdict the push gate reads.
- **A deterministic check.** `reported-checks.sh` reads the base tip's `.verify.yml` blob id in its existing file query. In local mode it judges the record by seven rules, prints a `local-gate:` line with the first failing rule, and, when no record exists, prints the exact writer command to run. Configuration is bound by blob id, so a base that moved since the run with the same files is reported, not refused.
- **`absent` is retired.** With no checks reported and nothing required, the result is `unconfigured`, and the reason says the checks may not have reported yet. Exit 2 is no longer produced.
- **The cap is lifted.** A pass reads "configured release evidence satisfied", naming the candidate and policy commits. It is described as an evidence report, not deployment authorization, and the parts GitHub evaluates that this check does not (test merge commit, event eligibility, latest suite) are named.
- **The agent-judgment path is removed** from `skills/deploy-gate/SKILL.md`, and `skills/project-verification/SKILL.md` no longer says deploy-gate reads its verdict.

## Not changed

- Repositories without pull requests (still `pr_required`).
- The push gate, `hooks/lib/verdict.sh`, the per-session verdict and `verify-receipt.sh`.
- Statuses on the test merge commit are not read.

## Known limits

- The checks establish that the evidence is consistent, not that it is authentic: the record is a file the agent's shell can write.
- The commands come from the base, but they call the PR head's copies of the scripts they run. The gate-gaming check and human review are the defences.
- A gate that leaves an untracked, unignored file can never produce eligible evidence until that file is ignored. This is the owner's clean-tree rule, and the reason says so.

## Retired scenarios (archive note)

Applied by script with `openspec archive --skip-specs`, because the CLI cannot retire a scenario inside a MODIFIED requirement. Each retirement is deliberate:
- "A failed query is unavailable, not absent" is replaced by "A failed query is unavailable, not unconfigured" (`absent` is retired).
- "A pass is labelled as reported checks" is replaced by "A pass is labelled as configured release evidence" (the cap is lifted).
- "Local verification mode is refused for now" is replaced by "Local mode adds a local-gate requirement".
- The requirement "deploy-gate accepts a fresh local verification as the verification of record" is REMOVED, with its three scenarios. It is replaced by the ADDED requirement "deploy-gate evaluates opted-in local release evidence".

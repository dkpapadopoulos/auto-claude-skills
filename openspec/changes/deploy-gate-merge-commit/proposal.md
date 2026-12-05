# deploy-gate: evidence on the test merge commit

Refs #462. The sixth slice: the last criterion of #462, statuses on a pull request's test merge commit. The design is in `design.md` next to this file.

## Why

deploy-gate reads only the PR head. GitHub also looks at the test merge commit (`refs/pull/N/merge`). Measured on github.com on 2026-12-05 in a scratch repository whose ruleset requires `probe/a` and `probe/b`: a failing or pending status, or a failing check run, posted on the test merge commit BLOCKED a PR whose head was all green. deploy-gate reported that PR as passed. That is a false pass, rare but real: 0 of 61 open PRs sampled across 11 public repositories carried anything on the merge commit.

## What changes

- **The test merge commit is read.** The helper reads the PR's mergeability and the merge commit GitHub currently exposes (`potentialMergeCommit`), checks that its second parent is the head, and reads every page of its checks by its SHA, with the same validation as the head's.
- **Per required context, merge evidence takes precedence.** For a context GitHub requires (ruleset or classic protection), evidence on the merge commit with that name decides it, and the head decides otherwise. This is the selection model measured with any-source ruleset requirements in loose mode; it is not claimed as GitHub's general rule.
- **Release-policy contexts keep head scope.** A context declared only in `.release-policy.yml` is judged on the head. One that GitHub also requires must pass on both.
- **App-pinned contexts.** If the merge commit has evidence of a pinned context's name, but none from the pinned app, the context is `unavailable`. The selection rule for that case was not measured.
- **Other checks on the merge commit** are listed as information and never block.
- **Reported, not blocking:**
  - a stale merge commit, built on an older base tip, is reported prominently;
  - a conflicting PR has no merge commit, so the head decides and the conflict is reported.
- **Unavailable, after any definite failure:**
  - mergeability that stays UNKNOWN through a bounded retry;
  - an unexpected merge topology;
  - a merge commit whose second parent is not the head;
  - an unreadable merge commit;
  - a merge commit or mergeability that changed during the read.
- **Wording.** "Statuses on the test merge commit are not evaluated" is replaced by the measured selection model. The pass names both commits and says what is still not evaluated: event eligibility and the latest suite per workflow.

## Not changed

- The head is still the release candidate. Any failed or pending check reported on the head still blocks, even where GitHub would allow the merge (a head failure covered by a passing merge commit).
- Merge queue: still reported as present and not evaluated.
- The release-policy format, the local gate and the result order.

## Known limits

- Measured on github.com only, with one ruleset in loose mode. Not measured:
  - classic protection and strict (up-to-date) mode;
  - app-pinned contexts;
  - GitHub Enterprise Server.
- `isRequired(pullRequestNumber:)` disagreed with the evaluation on the case of a status context, so the helper does not use it.
- The report is a point-in-time read. Identity is checked again at the end; evidence can still change after the last read.

# Design: evidence on the test merge commit (#462, sixth slice)

## Intent

Close the false pass in which GitHub blocks a PR on evidence posted to its test merge commit, but deploy-gate reports `passed` because it reads only the head. The head stays the release candidate, and the result stays an evidence report.

## Measurements (github.com, 2026-12-05)

**Read-only survey:**
- 0 of 61 mergeable open PRs across 11 public repositories had any check or status on the test merge commit.
- Actions `pull_request` runs are filed under the head SHA (cli/cli#15233: 7 checks on the head, 0 on the merge commit).
- `potentialMergeCommit`, REST `merge_commit_sha` and `refs/pull/N/merge` agree.
- The merge commit's base parent was stale in 4 of 5 sampled PRs.

**Write experiment:** a public scratch repository, `dkpapadopoulos/acs-merge-status-probe`, created with the owner's consent.
- A ruleset requires `probe/a` and `probe/b`, any source, loose mode.
- One PR per case. The result is `mergeStateStatus` after two equal reads 20 s apart; REST `mergeable_state` agreed every time.
- Check runs on the merge commit were posted by an Actions job using `GITHUB_TOKEN`.

| Case | Head | Merge commit | GitHub |
|---|---|---|---|
| c0 | a fails, b passes | nothing | BLOCKED |
| c1 | a, b pass | nothing | CLEAN |
| c2 | a, b pass | a, b fail | BLOCKED |
| c3 | a, b fail | a, b pass | UNSTABLE (mergeable) |
| c4 | a fails, b passes | a passes | UNSTABLE |
| c5 | a, b pass | unrequired x fails | CLEAN |
| c6 | nothing | a, b pass | UNSTABLE |
| c7 | a, b pass | a fails | BLOCKED |
| c8 | a, b pass | a pending | BLOCKED |
| c9 | a, b pass | check run a fails | BLOCKED |
| c10 | a fails, b passes | check run a passes | UNSTABLE |
| d1 | a, b pass | status `PROBE/A` fails | BLOCKED (`isRequired` said false) |
| d2 | a, b pass | a fails; then the base moved | BLOCKED; merge commit not rebuilt after 5 min |
| e1 | a passes, b absent | a passes | BLOCKED |
| e2 | a passes, b fails | a passes | BLOCKED |
| e3 | a passes, b pending | a passes | BLOCKED |
| e4 | a, b pass | check run `PROBE/A` fails | CLEAN |
| e5 | a, b pass | check run a passes, status a fails | BLOCKED |

**What the cases show:**
- **Precedence is per context.** When the merge commit carries evidence for a required context, that evidence decides it: c2, c3, c7–c10. A context the merge commit does not carry is decided by the head: c4, e1–e3.
- **Unrequired merge-commit checks are ignored:** c5, e4.
- **Matching** follows the head's rules: statuses match without case (d1), check runs by exact name (e4).
- **Every matching item must pass** (e5).
- **A stale merge commit stays exposed.** After the base moved, GitHub kept exposing the old merge commit and the PR stayed BLOCKED (d2).

**Not measured:**
- classic protection, and strict (up-to-date) mode;
- app-pinned contexts, and a same-named check from another app on the merge commit;
- a conflicting PR, and how long mergeability stays UNKNOWN;
- GitHub Enterprise Server.

## Approaches

| | Approach | Verdict |
|---|---|---|
| A | Apply GitHub's documented rule as written ("a status on the test merge commit must pass") | Dropped. The documentation does not say whether it applies per context or per PR, or whether check runs count. |
| C | Read the merge commit, and let it only ever block (the owner's first "go with your calls") | Dropped. Codex: a stricter policy presented as GitHub's precedence. |
| D | Read both commits; on any disagreement or mixed coverage, `unavailable` | Superseded. D was the answer to not knowing the rule. The owner approved a write experiment (public scratch repository), and it measured the rule. |
| **M** | **The measured selection model, with Codex's scope limits** | **Taken** |

**Codex critique of M** (critique mode; the owner approved the package):

Taken:
- Contexts from `.release-policy.yml` keep head scope.
- A pinned context with only foreign-source evidence on the merge commit is `unavailable`.
- A stale merge commit is described as "currently exposed", not "evaluated".
- A merge-commit problem never hides a definite failure.
- Wording: a "measured selection model".
- The negative controls e1–e3 and the collisions e4–e5, run before coding.

Not taken:
- Retrying the whole observation after a parent mismatch. The head-moved path already says to read again; one rule for both.
- A per-requirement scope key in `.release-policy.yml`. Head scope is the safe default, and a scope key would change the policy format.

## Design

**Read the merge commit.** After the head pages are read, `reported-checks.sh` runs `MERGE_QUERY` by PR number. It reads `state`, `mergeable`, and `potentialMergeCommit { oid parents(first: 3) }`.
- While `mergeable` is `UNKNOWN`, it reads up to 3 times, with `sleep 2` between reads.
- Each outcome sets the merge state `MC` and never exits early:

| `MC` | When | Effect |
|---|---|---|
| `ok <oid>` | open, `MERGEABLE`, exactly two parents, second parent equal to the head | Its pages are read by its SHA with the head's page validator. A validation failure becomes `bad`. |
| `conflicting` | `CONFLICTING` | No merge commit; the head decides every context. |
| `closed` | the PR is not open | The head decides. |
| `unknown` | still `UNKNOWN` after the retries | Unavailable: "mergeability remained UNKNOWN". |
| `bad <why>` | any other shape: no merge commit while `MERGEABLE`, a parent count other than two, a second parent that is not the head, or an unreadable rollup | Unavailable. |

**The page reader becomes a function, `_read_pages <sha> <prefix>`.** It returns a reason instead of exiting, so the head and the merge commit share one validator. On the head, a reason is still `_unavailable` at once, as today.

**Selection, per requirement.** Matching is the head's rule: check runs by exact name, statuses by context without case. Let M be the merge commit's nodes that match the requirement.
- `MC` is not `ok`, M is empty, or the requirement is only declared in `.release-policy.yml`: the head's evidence is used.
- Any source, or source unknown: `evidence(M)` decides.
- Pinned to app N, and M includes a check run from app N: `evidence(M)` decides (it already counts only app N's runs).
- Pinned to app N, and M has nothing from app N: `undetermined`.
- Required by GitHub and declared in the policy: the worse of the selected evidence and the head evidence. The rank is failed, then unknown, source-unverified and undetermined, then missing and source-mismatch, then pending, then passed-by-name, then passed.
- Each `required:` line ends with `decided by merge commit` or `decided by head`.

**The merge commit's checks are printed:**
- one `merge-check: <outcome> <kind> <name>` line per check;
- a check that matches no GitHub requirement ends with `(not required: information only)` and never blocks.

**Result.** The head's `$reported` rules are unchanged: any failed or pending check on the head still blocks.
- `undetermined`, `MC` `unknown` and `MC` `bad` join the unavailable arm, which ranks after failed.
- c6, where the head reports nothing and every requirement is met on the merge commit, passes. The absent arm applies only when no requirement was met by merge-commit evidence.

**Lines:**
- `merge-commit: <oid> (base parent <p>)`, or `merge-commit: none (<why>)`.
- `merge-commit-stale:`, when the base parent is not the tip read in step 3: "GitHub currently exposes this test merge commit; its base parent `<p>` differs from the current base tip `<tip>`. Evidence on it is for that older combination."
- `surface:` and the pass reason describe the measured selection model.

**Re-check.** Step 5 runs `MERGE_QUERY` once more. A different `state`, `mergeable` or merge commit oid is unavailable: "the test merge commit changed during the read; read the checks again".

**Skill text and spec.** `SKILL.md` and the canonical requirements drop "statuses on the test merge commit are not evaluated" and state the model and its limits.

## Tests

Test-first, in `tests/test-deploy-gate-checks.sh`.
- The `gh` stub serves `MERGE_QUERY` and the merge commit's pages from fixtures.
- Each measured case (c0–c10, d1, e1–e5) becomes a cell whose expected result is the selection model's.
- c3, c4 and c10 stay `failed`, because the head failure blocks.
- Further cells: conflicting, closed, UNKNOWN with a `sleep` stub, a bad topology, a second parent that is not the head, a merge commit that moved during the read, a stale merge commit, a pinned context whose merge evidence comes only from another app, a policy-declared context, and a failure that must stay `failed` when the merge read is bad.

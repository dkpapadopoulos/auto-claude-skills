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
| D | Read both commits; on any disagreement or mixed coverage, `unavailable` | Superseded. D was the answer to not knowing the rule. The measurement shows GitHub blocks in these cases, so `failed` is the accurate result and D would turn known blocks into "cannot tell". |
| M | The measured selection model: per required context, merge evidence decides when present, the head otherwise | Not taken. With the head-failure rule kept, M differs from block-only in one case only, c6: it would let evidence that exists only on the test merge commit pass a requirement. See below. |
| **B** | **Block-only: the head is certified; evidence on the test merge commit can add blockers for GitHub-required contexts, and never passes one** | **Taken (owner, 2026-12-05)** |

**Why block-only over M.** Every blocking case agrees with the measurement (c2, c7–c9, d1, e5 block; c5, e4 do not). The only difference is c6, where M passes and block-only reports `missing`:
- **Merge commits are often stale.** 4 of 5 sampled had an older base parent. A pass there is evidence for an older combination, and c6 is the case that would lean on it alone.
- **The head is the release candidate.** Accepting merge-only evidence would certify the head on another tree's checks.
- **Asymmetric risk on what was not measured.** For classic protection, strict mode, app pins and GitHub Enterprise Server, a wrong extrapolation under block-only costs an explained `missing`, and under M a false pass.
- **Smaller.** No per-requirement selection, no "decided by" lines, no worse-of rule for policy contexts, no change to the absent arm.
- Codex's objection to the earlier "let it only block" option (C) was its framing as GitHub's precedence. Block-only is stated as deploy-gate's policy, and its blocking cases are the measured ones.

**Codex critique** (of M; critique mode, the owner approved the package). Taken into block-only:
- Contexts declared only in `.release-policy.yml` keep head scope: the merge commit is never consulted for them.
- A pinned context whose merge evidence comes from no matching app is `undetermined`, which is unavailable.
- A stale merge commit is described as "currently exposed", not "evaluated".
- A merge-commit problem never hides a definite failure.
- "Mergeability remained UNKNOWN", not a claimed cause.
- The negative controls e1–e3 and the collisions e4–e5 were run before coding.

Not taken:
- c6 passing. Block-only keeps the head as the only source of a pass, for the reasons above; this is a deliberate departure from Codex's answer (c).
- Retrying the whole observation after a parent mismatch. The head-moved path already says to read again; one rule for both.
- A per-requirement scope key in `.release-policy.yml`. Head scope is the safe default.

## Design

**When the merge commit is read.** Only when at least one context is required by a ruleset or by classic protection. With none, merge evidence could block nothing, so nothing is read and nothing new can go wrong: `merge-commit: not read (no context is required by a ruleset or classic protection)`.

**Read it.** After the rulesets (step 4), `MERGE_QUERY` reads the pull request by number through the resolved identity: `state`, `mergeable`, `headRefOid` and `potentialMergeCommit { oid parents(first: 3) { totalCount nodes { oid } } }`.
- While `mergeable` is `UNKNOWN`, it reads up to 3 times, with `sleep 2` between reads.
- A `headRefOid` other than the head is the head moving: unavailable at once, as today.
- Each other outcome sets the merge state `MC` and never exits early:

| `MC` | When | Effect |
|---|---|---|
| `ok` | open, `MERGEABLE`, a merge commit with exactly two parents, the second equal to the head | Its pages are read by its SHA with the head's validator. A validation failure becomes `bad`. |
| `conflicting` | `CONFLICTING` | No merge evidence; the head decides. Reported. |
| `closed` | the PR is not open | No merge evidence; the head decides. Reported. |
| `unknown` | still `UNKNOWN` after the retries | Unavailable: "mergeability remained UNKNOWN". |
| `bad` | no merge commit while `MERGEABLE`, a parent count other than two, a second parent that is not the head, unreadable pages, or a change found by the re-check | Unavailable. |

**The page reader becomes a function, `_read_pages <sha> <prefix> <what>`.** It returns a reason instead of exiting, so the head and the merge commit share one validator. On the head a reason is still `_unavailable` at once, with today's text.

**Merge blockers, per GitHub-required context.** A context counts as GitHub-required when a ruleset or classic protection names it, whether or not the release policy also declares it. Let M be the merge commit's nodes that match it by the head's rules (check runs by exact name, statuses by context without case). When `MC` is `ok` and M is not empty, `evidence(M)` is computed with the requirement's source constraint and mapped:
- `failed` → a merge blocker, `failed`;
- `pending` → a merge blocker, `pending`;
- `passed`, `passed-by-name` → no effect;
- anything else (`unknown`, `source-unverified`, `source-mismatch`) → `undetermined`, which is unavailable. For a pin, that is the measured gap: same-named evidence from no matching app.

The head's per-requirement evidence and `$reported` are unchanged, so a merge pass never upgrades a head result. The result arms take the merge states as one more input: `failed` joins the failed arm, `undetermined`, `MC` `unknown` and `MC` `bad` join the unavailable arm, and `pending` joins the pending arm. The order is unchanged: failed, unavailable, missing, pending.

**Lines:**
- `merge-commit: <oid> (base parent <p>, head <sha>)`, `merge-commit: none (<why>; the head decides)` for a conflicting or closed PR, `merge-commit: unavailable (<why>)`, or `merge-commit: not read (<why>)`.
- `merge-commit-stale: GitHub currently exposes this test merge commit; its base parent <p> differs from the base tip <tip> read for the policy. Its evidence is for that older combination.` Never blocks.
- One `merge-check: <outcome> <kind> <name>` line per merge-commit check; one matching no GitHub-required context ends `(not required: information only)`.
- A `required:` line whose context has merge evidence ends `; test merge commit: <failed|pending|passed|undetermined>`.
- The pass names both commits and says that evidence on the test merge commit can only block, as measured on github.com (any-source ruleset requirements, loose mode, 2026-12-05). A `missing` context that passed only on the merge commit says that such evidence is not accepted in place of the head's.

**Re-check.** Step 5 runs `MERGE_QUERY` once more when the first read ended `ok`, `conflicting` or `closed`. A different `state`, `mergeable` or merge commit oid sets `MC` to `bad` ("the test merge commit changed during the read; read the checks again") and drops its blockers, so a head failure still ranks first.

**Skill text and spec.** `SKILL.md` and the canonical requirements drop "statuses on the test merge commit are not evaluated" and state the block-only rule and its limits.

## Tests

Test-first, in `tests/test-deploy-gate-checks.sh`.
- The `gh` stub serves `MERGE_QUERY` and the merge commit's pages; merge page reads are logged apart from the head's, so existing head assertions keep their meaning. With no merge fixture, the stub serves an open, mergeable PR whose merge commit has no checks and whose base parent is the tip.
- The probe cases become cells from REAL captures of the scratch repository with the helper's own queries: c0–c10, d1, e1–e5. Expected: c2, c7, c9, d1, e5 failed; c8 pending; c0, c3, c4, c10, e2 failed (head); e3 pending (head); e1 missing; c6 missing; c1, c5, e4 passed.
- Synthesized cells: conflicting, closed, UNKNOWN through the retries (with a `sleep` stub), UNKNOWN then MERGEABLE, no merge commit while mergeable, three parents, a second parent that is not the head, inconsistent merge pages, a merge commit that changed during the read, a stale merge commit, a pinned context with only foreign merge evidence, a pinned context whose app failed on the merge commit, a policy-only context that fails on the merge commit (no effect), no GitHub requirement (nothing read), and a head failure with a bad merge read (still `failed`).
- A live run of the finished helper against the scratch repository's 18 PRs, compared with the table above.

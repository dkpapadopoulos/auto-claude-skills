# deploy-gate reads a pull request's checks by commit SHA

Refs #462 (second slice; the issue stays open for the full readiness policy).

## Why

The first slice (#464) read checks with one `gh pr view --json number,headRefOid,statusCheckRollup`. gh v2.106.0 fetches the first 100 checks in the same request as the head SHA, but every later page by PR node ID from whatever the PR's newest commit is at that moment (`preloadPrChecks`, `commits(last: 1)`). A push during pagination can therefore mix commits under one head. #464 made more than 100 checks `unavailable`, but if the later page comes back empty gh returns exactly the first 100, which read as a pass.

## What changes

- `skills/deploy-gate/scripts/reported-checks.sh` resolves the PR once (`gh pr view --json number,headRefOid,url`), keeps the full identity (host, owner, repository, PR number) from the PR URL, then reads `repository.object(oid: <head SHA>)` → `Commit.statusCheckRollup.contexts` page by page with `gh api graphql --hostname`, so every page names the same commit.
- Each page is validated, and any failure is `unavailable`:
  - no GraphQL errors, non-null `data` and a non-null object (an all-zeros SHA returned `{"data":null}` and an unknown SHA an object of null, both with exit 0);
  - a Commit whose oid equals the SHA;
  - the same `totalCount` on every page, and a collected count equal to it;
  - unique node IDs;
  - a non-empty cursor that has not been seen before whenever `hasNextPage` is true;
  - no empty page after the first, and no page that advertises more without nodes or a well-formed cursor;
  - a check list that exists but holds no checks is `unavailable`, not `absent`;
  - at most 20 pages (2,000 checks); past that, the reason states the count GitHub reported.
- A host with a port in the PR URL is refused before any page is read: `gh api --hostname` rejects any `:`.
- A null rollup on the first page is `absent`; a rollup that disappears on a later page is `unavailable`.
- After the last page the PR head is read again through the same identity; if it moved, the result is `unavailable` ("head moved during the read").
- The more-than-100 rule is removed: pagination no longer crosses commits.
- Classification, exit codes and output lines are unchanged. The `surface:` line says what is guaranteed: every page was read from the printed SHA, with consistency checks. It is not an atomic snapshot, because check runs can change state during the read.

## Not changed

Required-check completeness (`isRequired` cannot see a required check that never reported), pinned check sources (app identity), test-merge-commit statuses, the candidate when there is no PR, and local-evidence eligibility. Node IDs are queried because pagination validation needs them; `isRequired` and app identity are not added to the output until a slice uses them. The overall verdict stays at most "release readiness unverified".

## Design review

The design was critiqued by Codex (critique mode, read-only, package approved by the owner). Adopted from it: the narrower guarantee (same commit on every page, not a snapshot), the stricter page validation, keeping the head re-check without claiming it prevents a stale pass, binding the host as well as the repository, no deduplication, deferring `isRequired` and app identity, and a stub that asserts request arguments. Rejected: none.

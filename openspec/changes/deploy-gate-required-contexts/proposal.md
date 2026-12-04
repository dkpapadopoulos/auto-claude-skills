# deploy-gate inventories required contexts and reports head evidence for them

Refs #462 (third slice; the issue stays open for the full readiness policy).

## Why

Until now `deploy-gate` classified only the checks that reported on the head commit. A required check that never reported was invisible, so "reported PR checks passed" could sit next to a missing required check.

## What changes

- The pull request is resolved with its base branch. Required contexts are discovered from two sources:
  - **Rulesets** come from `repos/O/R/rules/branches/<base>`, every page. That covers all applicable active rules, including organization rules, each with a context and an optional app (`integration_id`).
  - **Classic protection** comes from the base ref. The full rule (`branchProtectionRule`, with `requiresStatusChecks` and app constraints) is used when the viewer can read it. Otherwise only the names in `refUpdateRule.requiredStatusCheckContexts` are used, which the viewer sees without admin rights.
- **Why both sources are needed** (measured):
  - `refUpdateRule` does not reflect rulesets: next.js, docs, TypeScript and uv have ruleset requirements while it is null.
  - The rules endpoint returns no rules, rather than an error, for a branch that does not exist. The GraphQL ref therefore also confirms the base exists.
- **Every requirement keeps its source constraint:** any, a specific app, or unknown (names only). Unknown is never reported as any. A name-only context is matched by name, its source is not checked, and passing evidence for it is `passed-by-name`. That was an owner decision on 2026-12-04, against two stricter options ("check runs pass, statuses block" and "never passes"). A strict rule would fail every classic-protected repository, such as cli/cli and vscode, for viewers without admin rights.
- **Matching:**
  - check runs match by exact name;
  - commit statuses match their context without case, as GitHub documents;
  - for an app-pinned requirement, only that app's check runs count;
  - a commit status is `source-unverified` (its creator is not proof of the app);
  - a run from another app is `source-mismatch`.
- **Per-requirement evidence:** passed (success, skipped or neutral), failed, pending, missing, source-mismatch, source-unverified or unknown. It is worded as head evidence, never as "met".
- **Headline order:** failed, then unavailable (including source-unverified, unknown evidence, a failed policy read, a missing base or a retargeted PR), then missing (including source-mismatch), then pending, skipped, absent, passed. `missing` is a new result word with exit 1. `absent` now also requires that no required context was discovered.
- **Rules reported as present but not evaluated:** merge-queue, required-workflow and code-scanning rules. None is reduced to job names. A required-workflow or code-scanning rule means checks are expected, so a head with no checks is `missing`, never `absent` (absent may open the local-evidence path).
- **Base re-check:** the base branch is read again with the head at the end; a retarget is `unavailable`.
- **Unchanged:** the verdict ceiling stays "release readiness unverified", because test-merge-commit statuses are still unread.

## Requirements and known limits

- **Environment:** this needs a gh whose `api` supports `--paginate --slurp`, and a GitHub that serves `repos/O/R/rules/branches/<branch>`. Without either, every run is `unavailable` (fail closed), and SKILL.md says so.
- **Unverified:** whether GraphQL returns `app: null` in `branchProtectionRule.requiredStatusChecks` for an app the viewer cannot see. If it does, an app-pinned classic requirement reads as "any source" for that viewer. This only applies to viewers who can read the full classic rule (admins).

## Not changed

Test-merge-commit statuses, a repository-declared release check set, the local-evidence opt-in, and app attribution of commit statuses. GitHub's full merge evaluator is not reimplemented: event eligibility and the latest suite per workflow are not modelled, which is why the output says head evidence.

## Design review

Codex critiqued the design (critique mode, read-only, package approved by the owner). Adopted:
- the narrower claim ("required-context inventory and head evidence", not "completeness");
- `unknown` as distinct from `any`;
- no "none configured" claim from incomplete visibility;
- coverage tracked separately from request success;
- `requiresStatusChecks` honoured;
- required workflows and merge queue detected as unevaluated;
- `source-mismatch` separated from `source-unverified` and `missing`;
- missing kept above pending;
- separate output fields;
- unknown states never passing;
- the base re-check;
- an implementation review (fresh Claude reviewer) then found that unknown was still evaluated as any, that `absent` survived a required-workflow rule, six untested validators, a pre-dedup count and unstripped base names in reasons. All are fixed, and the first by the owner decision above;
- the encoded branch;
- case-insensitive status contexts.

Not adopted: none.

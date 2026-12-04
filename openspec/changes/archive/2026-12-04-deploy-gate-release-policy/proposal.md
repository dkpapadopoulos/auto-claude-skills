# deploy-gate reads a repository release policy from the base branch tip

Refs #462 (fourth slice; the issue stays open for local release evidence, slice 5).

## Why

After the third slice, `deploy-gate` knew the required contexts GitHub discovers for the base branch, but a repository had no way to add checks to that set or to define it when GitHub requires none. A head whose checks all passed with nothing required still read as `passed`: a vacuous pass. The owner's decisions of 2026-12-04 on #462 settle where such a policy lives and how it combines with GitHub's.

## What changes

- **A new machine-parsed `.release-policy.yml`.** It is read from the base branch tip, pinned to that tip's commit SHA, which is printed. It is never read from the PR head or the merge base. The base ref query now returns the tip commit, and one GraphQL query reads the file at that commit and the head's copy by blob id. A head copy that differs is reported without blaming the PR (the base may have changed since the branch was cut), and not applied.
- **Strict parsing in a documented YAML subset**, by `skills/deploy-gate/scripts/release-policy.jq`, because a Bash 3.2 + jq helper has no YAML library. Everything outside the subset is refused with its line number. Schema version 1: `version`, `verification.mode` (only `hosted`; `local` is refused until slice 5), and `checks.additional: [{context, app_id|null}]`. Unknown keys, unsupported versions, invalid app ids and duplicate contexts are configuration errors, reported as `unavailable`.
- **The effective set is the union** of discovered and declared requirements. Each distinct (context, source) pair is kept, so a declaration never weakens an app pin. Declared requirements get the same head-evidence states, `via release policy`.
- **A new result, `unconfigured`** (exit 1, "no release-check policy configured"). It replaces a result that would otherwise be `passed` when no context was discovered or declared. A required-workflow or code-scanning rule alone is reported but not evaluated, so it no longer makes a pass either (third-slice behaviour changed, after review). `absent` keeps its meaning (nothing reported, nothing required) and exit 2, so the local-evidence path is unchanged until slice 5.
- **A branch without a pull request** gets the reason `pr_required` instead of gh's raw message. Repositories that work without pull requests stay unserved for now, and the output says so.
- **Discovery failures are worded "required-check discovery unavailable"** and stay `unavailable`, distinct from `unconfigured`.

## Not changed

- Local release evidence (`verification.mode: local`, record version 2) is slice 5.
- Test-merge-commit statuses are not read.
- The verdict ceiling stays "release readiness unverified".

## Design review

Codex was asked for a critique with an approved package, but the run ended at its usage limit before answering. An independent Claude reviewer then checked the commit. It fuzzed about 45,000 files against PyYAML and ruamel and found none that both sides accept with different meanings. It also replayed every jq call under jq 1.6, with identical output, and ran 31 mutants.

Adopted from the review:
- the change line no longer blames the PR for base-side changes;
- tests now pin every parser guard;
- self-location is safe under zsh;
- a required-workflow or code-scanning rule alone no longer passes;
- `---#c`, `<<` and `=` are refused;
- trailing spaces are accepted;
- the symlink wording is corrected.

Known limits:
- When the viewer sees no classic rule at all, `unconfigured` is worded "that this viewer can see"; GitHub's behaviour for read-only viewers is unverified.
- The policy file is read by `object(expression: "<tip sha>:.release-policy.yml")`. Whether GitHub could resolve a ref literally named like that SHA ahead of the SHA itself is unverified; only someone who can create refs could exploit it.
- A PR retargeted to a weaker base is judged by that base.

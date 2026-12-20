## Why
A scanner that could not run, scanned nothing, or produced a report the skill could not read used to look the same as a clean scan. Both trivy pipelines discarded trivy's exit status, an empty directory read as `count: 0`, OSV was judged by a package list that lists only vulnerable packages, and the axe overlay printed a clean-looking projection for an empty or error-page run. Separately, `/setup`, `/investigate` and `/skill-explain` could be invoked by the model, though each is a user action. Both came from the 2026-12-20 review of impeccable, gstack and agent-skills (the "do now" list).

## What Changes
- The trivy fs, trivy config and osv-scanner blocks move to `skills/security-scanner/references/dependency-scans.md`; the axe overlay moves to `skills/runtime-validation/references/a11y-overlay.md`. SKILL.md keeps the reading rules.
- Each block prints exactly one of: a projection, or `COULD NOT CHECK` plus the scanner's own error lines. It reaches the projection only when the scanner exited as expected, the report is one JSON value of the expected shape (each element type-checked), and the projection ran without error (`jq -e` into a variable).
- trivy runs with `--exit-code 0`; trivy fs prints `dependency_scan: clean | findings | NOT CHECKED (no dependency manifest found)`; a scan with no target is COULD NOT CHECK.
- osv-scanner runs with `--all-vulns` (needs 2.1.0 or later); its exit code and finding count must agree.
- axe runs only on an HTTP 2xx page, its exit code counts, and its result names the scanned URL.
- Reports write `<tool>: not checked (<reason>)` instead of `0 findings`.
- `commands/setup.md`, `investigate.md`, `skill-explain.md` gain `disable-model-invocation: true`; the push gate's backbone remedy tells the agent to ask the user to run `/setup`.

## Capabilities

### Modified Capabilities
- `security-scanner`: dependency scans report could-not-check, never a false clean.
- `runtime-validation`: the a11y overlay reports could-not-check, never a false clean.
- `auto-claude-skills`: user-action commands are not model-invocable.

## Impact
`skills/security-scanner/` (SKILL.md, new `references/dependency-scans.md`), `skills/runtime-validation/` (SKILL.md, new `references/a11y-overlay.md`, `references/report-template.md`), `commands/{setup,investigate,skill-explain}.md`, `hooks/openspec-guard.sh` (`_SETUP_HINT` text only). Tests: new `tests/test-axe-overlay-validity.sh`, `tests/test-commands-user-only.sh`; extended `tests/test-security-scanner.sh`, `tests/test-push-gate-backbone-advisory.sh`, `tests/test-validation-skill-content.sh`. No new dependencies.

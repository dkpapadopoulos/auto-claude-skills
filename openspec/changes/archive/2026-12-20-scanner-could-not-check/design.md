# Design: scanner could-not-check

## Architecture
Each scan block writes the scanner's stdout and stderr to temp files and keeps its exit code, then passes four checks in one `if` chain: the exit code is the one a completed scan gives (trivy 0 with `--exit-code 0`; osv 0 or 1; axe 0), `jq -se` finds exactly one JSON value of the expected shape with every element type-checked, the projection runs under `jq -e` into a variable (so a `select` that drops the output, or a jq error, fails the chain), and only then is the variable printed. Any failure prints `<tool>: COULD NOT CHECK (<cause>)` and an excerpt of stderr (trivy: FATAL/ERROR lines, else the last five; osv: the first five; axe: a labelled, capped excerpt, only when axe ran). The blocks live in `references/` files so SKILL.md stays under the 19,500-byte re-attach budget.

## Dependencies
None new. Behaviour was measured on trivy 0.77.0; osv-scanner flag and exit-code behaviour was read from its source (`cmd/osv-scanner/internal/helper/flags.go`, `pkg/osvscanner/osvscanner.go`, v2.1.0 to v2.8.0).

## Decisions & Trade-offs
- **Explicit status in the output, not only in prose.** The first version printed `dep_targets: []` and relied on a rule paragraph to call it "not checked"; reviewers judged `count: 0` the field a model would read. trivy fs now prints `dependency_scan`, and a scan with no target prints COULD NOT CHECK.
- **`--exit-code 0` over reading exit 1 as findings.** A repo's `trivy.yaml` (`exit-code: 1`) or `TRIVY_EXIT_CODE` made findings exit 1. Overriding it keeps "non-zero means the run failed" true.
- **`--all-vulns` and an exit/count agreement check.** Without the flag, osv-scanner exits 0 when every vulnerability is uncalled or unimportant yet lists them. With it the agreement check holds for real output; an older binary rejects the flag and fails closed with COULD NOT CHECK. Rejected: dropping the agreement check, which would let `exit 1, results: []` read as zero findings.
- **The push-gate remedy asks the user.** `/setup` is now user-only, so a remedy telling the agent to run it names an action the agent cannot take. Only that deny text changed; session-start texts addressed to the user were left alone.

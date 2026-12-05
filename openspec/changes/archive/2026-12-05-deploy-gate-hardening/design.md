# Design: deploy-gate hardening (#462, after slice 5)

## Intent

Close the eight minors PR #472 deferred, so the local gate's reasons are true, its clock cannot be set from outside, and every run line it prints is one the writer can act on. A small change: no new rule, state or record field.

## Approaches

The owner approved Claude's calls on 2026-12-05 ("go with your calls"). Codex then critiqued them, in critique mode with the owner's consent. Three calls changed as a result:

| Minor | First call | Final | Why it changed |
|---|---|---|---|
| 1, dates | round-trip check after `fromdateiso8601` | calendar arithmetic in jq | The jq 1.6 replay showed `fromdateiso8601` is an hour late on macOS in a summer-time zone. A round trip would only reject such a date for the wrong reason. Arithmetic needs no C library. |
| 5, comma | judge only, writer unchanged | writer refuses too | Codex: a judge-only fix knowingly wastes a whole gate run on a name the writer cannot carry. |
| 6, waiting | key on the `verify-and-record:` output prefix | wait for the run's exit status | Codex: a prefix is not a completion protocol; crashes and signals print nothing. |
| 7, shallow | append a hint to "not an ancestor" | report "undetermined" | Codex: a shallow clone cannot prove non-ancestry, so the reason must not claim it. |

Kept as first proposed: deriving local mode from the policy (2), removing `DEPLOY_GATE_NOW` with a `date` stub in tests (3), the run-line suppressions (8). Also taken from Codex: judge one captured copy of the record; check `date` and `wc` by exit status as well as output; a dated correction note in the archived design instead of a silent rewrite; after running a printed run line, also judge the new record and require `passed`.

Codex's suggestions not taken:

- A writer preflight mode shared with the reader. It is premature while the writer's instant refusals are clear and the skill now watches the exit.
- Making an unreadable HEAD `unavailable`. The spec deliberately calls it `missing` with no run line.

## Design

- `reported-checks.sh`, local block:
  - If the record is a regular file, it is copied once into the helper's temp directory, and size, parse, base read and judge all use that copy.
  - `wc` and `date` are each checked by exit status and by output shape. A failure writes `{state: unavailable}` with its own reason and skips the judge.
  - The record is parse-checked with `jq -s length`; failure is "not valid JSON". A later judge failure is "could not be judged".
  - It passes `shallow` (`git rev-parse --is-shallow-repository`) and `headintip` (`git merge-base --is-ancestor HEAD <tip>`, run only when the tip is present and HEAD is the PR head). The ancestry tests distinguish exit 1 (no) from other exits (undetermined).
  - After the judge, a state outside the four is replaced by `unavailable`, "the local gate returned no recognised state".
  - In the classifier, `$lm` comes from the policy mode, and the local-only pass arm tests `$lg.state == "passed"`.
  - `DEPLOY_GATE_NOW` is removed.
- `local-gate.jq`:
  - A `utc_epoch` function parses the strict shape. It requires a year of 1970 or later and a month and day that exist (leap years included), hours 0-23, minutes and seconds 0-59, and computes epoch seconds from days-from-civil.
  - A comma in a declared name is named before the pass/declared checks, with `show_run: false`.
  - A post-pass on `show_run` drops the line, and adds a reason, when the tip is absent, when the head is in the tip, or for a shallow undetermined base.
- `verify-and-record.sh --release`: refuses a base `.verify.yml` that declares a name containing a comma, before the clean-tree check.
- `SKILL.md`: the background run's exit decides; a comma rule; a shallow-clone sentence.

## Review of b212ef39 (Claude reviewer, fresh context)

Verdict "with fixes"; no path to a false pass or to a run line on the wrong commit. Taken:

- A comma name is now detected in the tip's own `.verify.yml` (`git show <tip>:.verify.yml`, with the writer's awk rule), so no run line is offered for any record state, or with no record. Before, only an otherwise eligible record reached the comma rule.
- The classifier's guard (`$lm` from the policy, `$lgbad`) is pinned by a cell that disables the shell normalisation in a copy. It has its own `reason:` line.
- The record is copied with `head -c 65537`, so a huge file is not copied whole before it is rejected.
- "Undetermined" outside a shallow clone (a failed ancestry query) no longer suggests `--unshallow`.
- New cells:
  - a shallow clone where the base is present but the history to the tip is cut;
  - the writer refusing a comma name before the gate runs, shown with a marker file.
- The time-zone cell says it guards only jq 1.6 on macOS.

Stated, not changed: a clock that cannot be read takes precedence over every other local reason (wrong checkout, symlink, size), because the state is `unavailable` either way. The failed-query (exit 2 or more) path is not exercised by a test.

## Tests

Test-first, in `tests/test-deploy-gate-checks.sh`, `tests/test-deploy-gate.sh` and `tests/test-verify-and-record.sh`. Records still come from the real writer, tampered where a cell needs a shape. Each new cell was seen red before its fix. The jq 1.6 replay runs both deploy-gate files on macOS (the official 1.6 binary, checksum-verified) and on Ubuntu 22.04 (its packaged 1.6).

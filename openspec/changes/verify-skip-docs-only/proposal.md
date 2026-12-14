# Docs-only branches may verify with targeted checks, and say so

## Why

On a docs-only branch an agent ran this repo's full declared gate (221 test files, about 40 minutes, measured 2026-12-14) although nothing it runs could change outcome and the push gate did not need it. Of the last 80 PRs merged to `main`, 41 touched only `docs/`, `openspec/` or markdown.

Two texts pushed toward the full run:

- The SHIP composition step said the verdict was "REQUIRED: the push gate's verify-hardening check reads this artifact". That overstates it: verify-hardening refuses only a verdict that reports failures at HEAD, and an absent verdict passes. Only routing governance needs a clean verdict.
- `project-verification` had no path for a branch whose changes the declared gate cannot test.

## What Changes

- `project-verification` gains a docs-only path (`references/docs-only-branches.md`, pointed to from SKILL.md, which is at its 19,500-byte re-attach budget): on a branch whose changes are only documentation, confirm with `gate-status.sh` that routing governance does not apply and no failing verdict sits at HEAD, run the tests that name a changed file or one of its directories, report them as targeted with an explicit "the declared gate did not run" (or "no tests ran"), and never record a verdict for them. A branch that touches test files runs the declared gate, because the gate-gaming check runs only with it. The section also says the push gate's VERIFY record comes from `verification-before-completion`, not from this skill.
- The SHIP step text in `config/default-triggers.json` and its pair `config/fallback-registry.json` states which push-gate leg needs a clean verdict.
- `tests/test-project-verification.sh` pins both.

No script, hook, verdict field or deny changes.

## Considered and rejected

A `.verify.yml` key letting a declared command be skipped when a branch changes only listed paths (read from the merge base, recorded as skipped). An independent Codex critique (2026-12-14) showed it would let a CLEAN verdict mean partial verification for every `verdict_is_clean` reader, bind the skip permission to a command NAME the branch can re-point, and rely on a "suspect" rule the gate does not enforce for non-routing pushes. See `design.md`.

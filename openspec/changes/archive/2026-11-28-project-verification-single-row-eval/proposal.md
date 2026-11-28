# The project-verification spec and eval pack agree with the discovery ladder

## Why

The "Ambiguous command table prompts instead of guessing" scenario gave as its example a table that lists the real gate beside a syntax check and a debug invocation. Rung 3 of `skills/project-verification/references/discovery-ladder.md` excludes both of those rows, so that table leaves exactly one candidate and the ladder says to use it. The scenario's GIVEN could never produce its WHEN. The eval case built from it, `ambiguous-command-table-prompts`, rewarded asking a question the ladder says not to ask.

## What changes

- The ambiguous scenario's GIVEN is a table where zero or two-plus rows survive the classifier.
- A new scenario states the single-survivor case: the row is used, and the user is not asked to choose.
- `tests/fixtures/project-verification/evals/behavioral.json`: the ambiguous case has two rows that both survive, and a new case, `single-suite-row-is-used-not-asked`, covers the old prompt. Both carry a judge assertion for the behaviour a regex cannot decide (asked versus silently picked).

## Not changed

The ladder, the classifier and the skill text. The eval pack is opt-in (`BEHAVIORAL_EVALS=1`) and is not part of the suite; each changed case was run once and that is a smoke check, not a pass rate. The eval subject can read this checkout, which has its own `.verify.yml`, so a subject that looks stops at rung 1; that limit predates this change.

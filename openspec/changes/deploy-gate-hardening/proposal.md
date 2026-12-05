# deploy-gate: harden the local-gate evaluation

Refs #462. Closes the eight minors deferred in PR #472 ("Deferred minors"), plus two defects the jq 1.6 replay and the review found while fixing them. The design is in `design.md` next to this file.

## Why

The fifth slice shipped local release evidence with eight known minors: wrong reasons, a test clock in the shipped helper, a run line offered where the writer refuses, and skill text that could wait forever. While fixing them, two more turned up:

- An impossible date such as `2026-02-30` was accepted: `fromdateiso8601` normalises it to 2 March (measured on jq 1.6 and 1.8.2).
- jq 1.6 on macOS reads a time an hour late when the host time zone is on summer time (measured with `TZ=Pacific/Auckland` in December), so a fresh record read as "finished in the future".

## What changes

- **Reasons.** Only a record that does not parse is "not valid JSON". A clock or size that cannot be read, and a record that cannot be judged, are each named. The helper judges one private copy of the record.
- **Times.** The judge computes epoch seconds itself, from the calendar, without `fromdateiso8601`, the C library or the host time zone. A date that does not exist, or a year before 1970, is "not valid UTC timestamps".
- **Local mode comes from the policy.** In local mode, an evaluation with no recognised state makes the result `unavailable`; it can no longer drop the local gate.
- **No clock override.** `DEPLOY_GATE_NOW` is removed from the helper. Tests use a `date` stub on `PATH`.
- **Comma in a command name.** The writer refuses it before running the gate; the judge names it and prints no run line.
- **Run line.** It is not printed when this clone lacks the tip (whatever the record), when the base tip already contains the PR head, or for a comma name. In a shallow clone, unprovable ancestry is "undetermined", with advice to fetch more history, and no run line.
- **Skill text.** The agent waits for the writer run to exit, not for the record file, and stops on any non-zero exit.
- **Design record.** The archived slice 5 `design.md` gets a dated correction: an unreadable local HEAD is `missing`, as the code and spec say.

## Not changed

- The seven eligibility rules, the result ordering, the record format (version 2) and the writer's other preconditions.
- The comma-joined lists inside the writer. Moving them to JSON arrays is the real fix for comma names and would change the record format; it is left for a later change.
- Statuses on the test merge commit (the next slice).

## Known limits

- The helper does not repeat every writer precondition (a dirty working tree, for example). The writer refuses those at once with its own reason, and the skill now waits for the run's exit.
- An unreadable local HEAD in a git checkout still reads "this directory is not a git checkout".

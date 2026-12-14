# Design: targeted verification on docs-only branches

## Decision

Guidance in the skill, not a mechanism. The push gate already does not require a verdict on a branch that routing governance does not cover (other legs accept the skill-invocation record), so the cost was behavioural: the skill offered one path, the full declared gate, and the SHIP text overstated why it was needed.

The skill's new section allows targeted checks when, and only when:

1. `gate-status.sh` reports routing governance as `n/a`, and the branch diff lists only documentation and test files;
2. the agent runs every test the branch adds or changes and every test naming a changed file;
3. the report names what ran and states that the declared gate did not run;
4. no verdict is written for the targeted run, because a verdict states the declared gate ran and `verdict_is_clean`'s readers rely on that.

The declared gate stays the default: when in doubt, when anything else changed, or when the user asks for it.

## Rejected: `skip_if_only_changed` in `.verify.yml`

Designed first, then dropped after an independent Codex critique:

- A verdict with the full suite skipped and a selector that can run zero tests would satisfy `verdict_is_clean` unchanged, so CLEAN would silently mean partial verification for every reader, including ancestor-verdict reuse.
- The skip permission (read from the merge base) attaches to a command NAME, while the `run:` comes from the branch: keep `name: tests`, change the command, and the old permission covers it.
- The "narrowing is suspect" rule would mark the adopting PR itself suspect, and a suspect verdict does not block a non-routing push, so it protected nothing it claimed to.
- A name-matching affected-tests selector misses helpers, globs and computed paths.

Making partial verification a first-class verdict state that readers must opt into is the sound version of a mechanism; it touches the push-gate library and is not justified by this problem.

## Risk accepted

"Docs-only" is the agent's judgment, checked by nothing. The full suite is not a CI check here, so a docs change that breaks a test the targeted step did not find reaches `main`, and every routing push is then refused until it is fixed (see `.claude/knowledge/one-red-test-blocks-every-routing-push.md`). Mitigations: the confirmation step, the "name a changed file" search, and the declared gate as the default.

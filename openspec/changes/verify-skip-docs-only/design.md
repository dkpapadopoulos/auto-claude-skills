# Design: targeted verification on docs-only branches

## Decision

Guidance in the skill, not a mechanism. The push gate already does not require a verdict on a branch that routing governance does not cover (global fail-closed accepts the `verification-before-completion` record as VERIFY evidence; `project-verification` itself credits nothing), so the cost was behavioural: the skill offered one path, the full declared gate, and the SHIP text overstated why it was needed.

The skill's new section allows targeted checks when, and only when:

1. gate-status's `6 routing governance` line reads `n/a`, no verdict with failures is recorded at HEAD, and the branch's changes against its mainline are non-empty and documentation only (a branch that touches test files runs the declared gate: the gate-gaming check runs only with it);
2. the agent runs the tests that name a changed path or one of its parent directories (a failed search means run the declared gate), plus `openspec validate --strict` for an OpenSpec change;
3. the report names what ran, or says no tests ran, and states that the declared gate did not run;
4. no verdict is written for the targeted run, because a verdict states the declared gate ran and `verdict_is_clean`'s readers rely on that; before pushing, gate-status's `5 global fail-closed gate` line must read `pass`.

The declared gate stays the default: when in doubt, or when the user asks for it.

A code review (2026-12-14) found the first wording led to a global fail-closed refusal (no VERIFY record), accepted an empty change list in repos whose mainline is not `origin/main`, and let test edits skip the gate-gaming check; all three are closed above and pinned in `tests/test-project-verification.sh`.

## Rejected: `skip_if_only_changed` in `.verify.yml`

Designed first, then dropped after an independent Codex critique:

- A verdict with the full suite skipped and a selector that can run zero tests would satisfy `verdict_is_clean` unchanged, so CLEAN would silently mean partial verification for every reader, including ancestor-verdict reuse.
- The skip permission (read from the merge base) attaches to a command NAME, while the `run:` comes from the branch: keep `name: tests`, change the command, and the old permission covers it.
- The "narrowing is suspect" rule would mark the adopting PR itself suspect, and a suspect verdict does not block a non-routing push, so it protected nothing it claimed to.
- A name-matching affected-tests selector misses helpers, globs and computed paths.

Making partial verification a first-class verdict state that readers must opt into is the sound version of a mechanism; it touches the push-gate library and is not justified by this problem.

## Risk accepted

"Docs-only" is the agent's judgment, checked by nothing. The full suite is not a CI check here, so a docs change that breaks a test the targeted step did not find reaches `main`, and every routing push is then refused until it is fixed (see `.claude/knowledge/one-red-test-blocks-every-routing-push.md`). Mitigations: the confirmation step, the "name a changed file" search, and the declared gate as the default.

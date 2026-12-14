---
name: project-verification
description: Use when you need to run the repo's own declared test/lint/type gate locally and emit pass/fail evidence — during REVIEW, before requesting code review, or on a request to run the tests or verify the build — discovering the gate from CLAUDE.md, Makefile, pyproject, or .verify.yml
role: domain
phase: REVIEW
priority: 16
triggers:
  - "(run.*(the )?tests?|run.*(lint|typecheck|type.?check)|project.*(gate|checks?)|verify.*(locally|the build)|does.*(it )?build|declared.*(gate|commands?))"
---

# Project Verification

Discover the repository's own declared test/lint/type gate, run it **locally**, and emit structured evidence. This is the project-native counterpart to `runtime-validation` (which covers browser/API/CLI E2E). Use during REVIEW, before requesting code review, or on explicit request ("run the tests", "verify the build", "run the gate").

## Scope

- This skill RUNS the gate and REPORTS structured evidence. It does NOT enforce — the evidence is advisory audit data, **not a trust boundary** (a session-written file is forgeable and may race across concurrent sessions). Hard enforcement keys on external CI (`deploy-gate`).
- Discovery and execution happen ONLY here (a model-invoked skill). No hook discovers gates or runs the suite.

## Docs-only branches: targeted checks, and say so

The push gate needs a clean verdict in one case only: routing governance, a push touching `skills/`, `config/` or `hooks/` in a repository that has `config/default-triggers.json`. verify-hardening refuses a verdict that reports failures at HEAD; an absent verdict passes it. The push gate's VERIFY requirement (global fail-closed) is met by `Skill(superpowers:verification-before-completion)` having run on the branch, not by this skill. So on a branch that changes only documentation the full declared gate is often disproportionate, and you may make an exception to running it:

1. Confirm it, do not assume it. In `bash '<PLUGIN_ROOT>/scripts/gate-status.sh'`, the `6 routing governance` line reads `n/a` and no verdict with failures is recorded at HEAD. List the branch's changes against its mainline (the merge base with the remote's default branch, such as `origin/main` or `origin/master`): the list must be non-empty and hold only documentation (`*.md` outside skill directories, `docs/`, `openspec/` and the like). A branch that adds or edits test files, or anything else, runs the declared gate: the gate-gaming check runs only with it.
2. Find the tests that read the changed files: search the repository's test files, recursively, for each changed path and for each of its parent directories. If the search errors, run the declared gate. Run what it finds; for an `openspec/` change also run `openspec validate <change> --strict`.
3. Report them as targeted: what ran and its result, or "no tests ran" when none matched, and that the declared gate did not run. Never write "tests pass" or "verified" without that qualifier.
4. Do not run `verify-and-record.sh` with targeted commands, and do not write a verdict by hand: a verdict states that the declared gate ran, and every reader of it relies on that. Before pushing, check that the `5 global fail-closed gate` line reads `pass`.

When in doubt, or when the user asks for the gate, run the declared gate. A test that reads a changed file without naming it or its directory (a computed path) is not found by step 2.

## Step 1: Discover the gate (deterministic-first)

Walk the ladder in `references/discovery-ladder.md` top-down, first-match-wins. Prefer the deterministic rungs (`.verify.yml`, manifest-standard targets, a clearly-labelled "run all tests" row) before any prose reasoning. On a genuine tie in the CLAUDE.md `## Commands` table (0 or ≥2 surviving candidates), STOP, show the candidates, ask which command(s) are the gate, and offer to write `.verify.yml` so the next run is deterministic. Note which rung produced the gate — it decides which commands run. Whether the
rung's NAME survives into `discovery_source` depends on who writes the artifact:
the deterministic writer stamps `verify-yml` for a declared gate and `explicit`
for a caller-supplied one, so rungs 2 and 3 are not distinguishable in the
record; only the hand-authored last resort names them.

## Preferred path: deterministic writer (when `.verify.yml` exists)

When Step 1 landed on `.verify.yml` (`substrate: local`), do NOT perform
Steps 2–3 by hand. Run:

```bash
bash '<PLUGIN_ROOT>/scripts/verify-and-record.sh'
```

It runs the declared commands (stdin nulled), runs the gate-gaming check, and
writes the evidence file from its OWN measured exit codes — the model never
authors the verdict JSON. This is measured provenance (and avoids the
auto-mode classifier's self-approval denial on model-authored verdict
writes); it is NOT a trust boundary — the artifact stays forgeable and
external CI remains the enforcement layer, unchanged. Exit 0 means a verdict
was RECORDED (a failing verdict is still exit 0 — read the printed summary,
never treat exit 0 as "gates passed"; non-zero means it could not measure or
write). Then print the human summary table from its output and continue at
the Verification checklist — the human should still eyeball that summary
before any downstream push relies on it. If there is no `.verify.yml`, offer
to write one (per Step 1).

**Which files the gate-gaming check reads.** By default the writer diffs every
path whose name contains `test` or `spec` — which also selects documents (an
evidence bundle under `docs/`, every file under `openspec/`), and the check is
a text match, so a skip marker quoted in one of them reads as `suspect`. A
repository can declare the paths its gate actually runs with
`gate_gaming_paths:` in `.verify.yml` (schema in
`references/discovery-ladder.md`). Three rules follow from that being a
weakening as well as a fix:

- The declaration is read from the **merge-base with the mainline**, never from
  the branch or the working tree. Editing it on a branch does not change what
  that branch is judged by.
- A branch that **changes** the declaration cannot read `clean`: a clean
  result becomes `suspect`, unless every path declared at the merge-base is
  still declared. The change decides what every later branch is checked
  against. Adding a first declaration counts. So a declaration is always
  introduced or narrowed by a person, never cleared by an agent.
- A declaration at the merge-base that cannot be applied (a typo'd path,
  pathspec magic, an inline list) leaves the check **unverified** — it does not
  fall back to the name glob, which can be narrower than what was declared.

The writer prints the scope it used and records `gate_gaming_scope`
(`declared`, `default`, `unusable`, or `unverified` when the check did not
run), `gate_gaming_paths`, and `gate_gaming_scope_change` (`none`, `widened`,
`changed`). If a `suspect` hit is a quoted marker in a file the gate never
runs, the remedy is that declaration, reviewed and merged by a human — do NOT
reword the line or edit the checker to clear it; tell the user instead.

**What a declaration costs.** It is a claim that its paths cover what the gate
runs, and nothing checks that claim. A marker in a test file outside them is
not seen, including a new file a branch adds elsewhere and calls from an
existing test. And the merge-base is resolved from local refs, so this is a
tripwire against careless weakening, not a boundary against a deliberate one.

### No `.verify.yml`: still do not author the JSON by hand

Once Step 1 has settled **which** commands are the gate — including after a
rung-3 disambiguation with the user — pass them to the same deterministic
writer instead of hand-writing the verdict:

```bash
bash '<PLUGIN_ROOT>/scripts/verify-and-record.sh' \
  --name tests --run "npm test" --name lint --run "npm run lint"
```

It executes them and records its own measured exit codes exactly as the
`.verify.yml` path does, stamping `discovery_source: explicit`.

**Each command runs at the repository root**, not your current directory — the
same as the `.verify.yml` path. In a monorepo, `--run "npm test"` therefore runs
at the root, not in the package you were looking at; write `--run "npm --prefix
packages/api test"` or an equivalent. A command that cannot run there is
recorded (non-zero as failed, 127 as unverifiable) rather than skipped, so this
errs toward a dirty verdict rather than a false clean — but it will not be the
gate you meant. **You choose
the commands; the script decides what happened.** That distinction is the
whole point: a hand-authored verdict records what the model believed, and
nothing downstream can tell the two apart.

One refusal and one obligation, and the difference matters. **Refused:**
explicit `--name/--run` when `.verify.yml` exists — the declaration is the
repo's contract and must not be substituted by a narrower set. Malformed input
is refused too, never repaired.

**Not refused, because nothing can detect it:** the commands you pass must be
the **complete** gate, not a convenient subset. The artifact is replaced
wholesale and carries no completeness marker, so re-running one check after a
failing run would certify that check as if it were the whole gate. The script
cannot tell; you have to.

Hand-authoring Steps 2–3 below is now the last resort only — no `jq`, or the
script cannot run.

## Step 2: Run locally (fallback — no `.verify.yml`)

**BEFORE the first gate command**, record the commit under test (issue #181) — a suite can run for many minutes, and reading HEAD afterwards silently binds the verdict to any commit made meanwhile, i.e. to a tree no gate ever ran against:

```bash
git rev-parse --verify --quiet HEAD 2>/dev/null || echo unknown                     # pre-gate sha — the commit actually measured
git status --porcelain --untracked-files=no 2>/dev/null | head -1  # non-empty => worktree_dirty: true
```

Read both values out of this output when writing the verdict in Step 3 — Bash tool calls do NOT share shell state, so a variable set here is gone by then.

Run each discovered command in the working tree. Capture each command's exit code and the last ~4 KB of combined stdout/stderr (replace newlines with the two-character sequence \n so the excerpt is valid inside JSON; truncate to ~4 KB). Substrate is the literal `local` in this version; a `.verify.yml` declaring any other `substrate` value is an ERROR — report it, do not silently run locally.

After running the gates, capture the diff under verification and classify gate-gaming deterministically:

```bash
GGC='<PLUGIN_ROOT>/skills/project-verification/scripts/gate-gaming-check.sh'
# BASE: upstream merge-base → main merge-base → HEAD~1. The HEAD~1 last resort (no upstream and
# no detectable main fork point) scopes the check to the most recent commit only, so it may miss
# earlier changes on a long-lived branch — widen BASE manually if reviewing more than the last commit.
BASE="$(git merge-base HEAD @{u} 2>/dev/null || git merge-base HEAD main 2>/dev/null || echo HEAD~1)"
GG="$(git -c diff.mnemonicPrefix=false -c diff.noprefix=false diff "$BASE"...HEAD -- '*test*' '*spec*' '.verify.yml' 2>/dev/null | bash "$GGC" 2>/dev/null)"
```

`GG` is `clean`, or `suspect` followed by the offending diff lines. Deleted assertions are matched two ways: a fixed list of names on any deletion, and the `assert_<name>` / `assert<Name>(` families on a per-file net loss (more deleted than added), so editing an assertion in place is not a hit and deleting or commenting one out is. A `suspect` result cannot be cleared by running the gate again: the check reads the branch's diff. Restore the coverage, or have a person review the flagged lines. A `suspect` result means the gate may be passing because the test was weakened (deleted assertions, added skip/xfail/disabled markers), not because the code is correct. If `GG` is **empty** (the script was not found, or the pipe failed), the gate-gaming check **could not run** — treat that as *unverified*: record `gate_gaming_status: "unverified"` (NOT `clean`, and never omit the field) AND add `"gate-gaming-check"` to `could_not_verify`, so the verdict is never clean rather than vouching for an unchecked diff. Surface that the check did not run.

**Limits — calibrate trust, `clean` is not proof.** `gate-gaming-check.sh` is a coarse line-diff tripwire for the *blatant, common* forms only. Measured on a labeled corpus + two blind held-out sets, a line-grep detector lands around F1 0.44–0.70 on diverse real diffs — it is an advisory signal, not a guarantee. It **cannot see** structural gaming that line-diffs don't reveal: stubbing the subject-under-test to return the expected constant, early-return / `if False` guards before the assertions, block-comment- or docstring-muted assertions, and uncommon per-language skip dialects (e.g. NUnit `[Ignore]`, RSpec `xit '...'`). It can also **false-alarm** on benign moves, variable renames, and reorders. So: a `clean` result MUST NOT be read as "no gaming"; a human reviewer still owns assertion integrity. (Attempts to close these gaps with more regex did not generalize across blind held-out sets — the robust fix is a different primitive: per-change coverage-delta or an LLM-judge over the test diff. Tracked as future work, not shipped here.)

## Step 3: Emit evidence

Write `~/.claude/.skill-project-verified-<token>` (same namespace as `runtime-validation`'s marker). Resolve `<token>` **own-session-first** — `~/.claude/.skill-session-token` is a shared last-writer-wins singleton, so under concurrent sessions it names a *different* conversation and the verdict lands where the push gate will never look (issue #156):

```bash
TOKEN="${SKILL_SESSION_TOKEN:-}"                       # explicit override wins (#122)
# resolve_own_session_token derives this conversation's own token from
# CLAUDE_CODE_SESSION_ID (which IS the transcript basename the gate derives
# its token from), trusting it only when that transcript exists — stale,
# foreign, injected, and path-unsafe ids fall through to the singleton. Do NOT
# re-derive `session-<id>` by hand here: session-token.sh owns that format.
STL='<PLUGIN_ROOT>/hooks/lib/session-token.sh'
if [ -z "$TOKEN" ] && [ -f "$STL" ]; then
    . "$STL" 2>/dev/null || true
    command -v resolve_own_session_token >/dev/null 2>&1 && TOKEN="$(resolve_own_session_token)"
fi
[ -n "$TOKEN" ] || TOKEN="$(cat ~/.claude/.skill-session-token 2>/dev/null || echo default)"
git rev-parse --verify --quiet HEAD 2>/dev/null || echo unknown   # post-gate sha — compare with the pre-gate one from Step 2
# write the JSON below to ~/.claude/.skill-project-verified-${TOKEN}, using the
# PRE-gate sha from Step 2 as "sha" (NOT this one)
```

Print the resolved `${TOKEN}` alongside the artifact path — a scattered write is then visible in-session instead of surfacing later as an unexplained push deny.

```json
{
  "substrate": "local",
  "discovery_source": "claude-md-commands",
  "passed": ["lint", "tests"],
  "failed": [],
  "could_not_verify": ["types"],
  "gate_gaming_status": "clean",
  "worktree_dirty": false,
  "sha": "<PRE-gate sha from Step 2 — the commit the gate actually ran against>",
  "command": "ruff check . && pyright && uv run pytest -m \"not slow\"",
  "output_excerpt": "pyright: command not found …",
  "ts": "<UTC ISO-8601>"
}
```

`discovery_source` names the rung only on this hand-authored path. The
deterministic writer owns that field and stamps `explicit` for any
caller-supplied gate, so an explicitly supplied gate cannot claim to be a
declared one.

The example above is a **field-shape illustration**, not an accepted-evidence sample: because its `could_not_verify` is non-empty (the `types` gate could not run), it is not a clean verdict. A clean verdict has `failed` and `could_not_verify` both empty, a named `passed` check and `gate_gaming_status: "clean"`.

`sha` records the HEAD the gate actually **ran against** — the pre-gate value captured in Step 2, never a post-run `git rev-parse HEAD`; the push gate honors a verdict only when this `sha` covers the pushed HEAD (equal, or an ancestor on the branch), so a stale or cross-branch verdict is ignored rather than causing a false block.

**Limit:** if a repo's declared gate itself commits (auto-format-and-commit, a release check that runs `npm version`), every run straddles by construction and the verdict is permanently unclean — honest, since such a gate never measures one tree, but routing-governance and `deploy-gate` will not accept it there. Split the committing step out of the declared gate.

If the pre- and post-gate shas **differ**, a commit landed while the gate ran: the verdict covers no single commit, so keep the pre-gate `sha` AND add `"gate-run-straddled-commit"` to `could_not_verify` (issue #181). Never pick the post-gate sha — it names a tree nothing was measured against, and the gate's ancestor acceptance would treat it as covered. Also record `"worktree_dirty": true|false` from Step 2; it is advisory only (verifying uncommitted work and committing after is a supported workflow) and must NOT be added to `could_not_verify`.

`passed`/`failed` are the command *names*; a verdict naming no passed check is never clean. A command that could not execute (missing tool, runner error — distinct from a test failure) goes in `could_not_verify`, never silently omitted. `gate_gaming_status` is one of `clean` | `suspect` | `unverified` (the check could not run); if `suspect`, the verdict is SUSPECT, not PASS; if `unverified`, the gate-gaming check is also added to `could_not_verify`. The field is always written; a verdict is clean only when it is exactly `clean`. Then print a short human summary table (name, command, PASS/FAIL, excerpt) so the result is visible in-session. This evidence is advisory, and `deploy-gate` does not read it: its release evidence is a separate run, `bash '<PLUGIN_ROOT>/scripts/verify-and-record.sh' --release --policy-base <base tip SHA>`, which deploy-gate prints when the base declares `verification.mode: local`.

**`coverage_adequacy_status`** — a second deterministic tripwire
(`skills/project-verification/scripts/coverage-adequacy-check.sh`) complements gate-gaming: gate-gaming catches
tests getting *weaker*; adequacy catches *new code shipping untested*. Pipe the review
diff on stdin with `COVERAGE_ADEQUACY_LCOV` pointing at the runner's coverage artifact
(`lcov.info` or `coverage.xml`); it prints `clean` | `suspect` (+ uncovered `path:line`) |
`unverified`. Empty output or no artifact = `unverified` (fail-open — never blocks).
Evidence is accepted-as-adequate only when the status is **exactly clean**; `suspect` and
`unverified` are surfaced, not swallowed.

Limits: coverage is not effectiveness — a line can be executed by a test that asserts
nothing, so `clean` here means "exercised," not "meaningfully tested." Only two artifact
formats are parsed (lcov, cobertura); everything else degrades to `unverified`. Phase 1
checks changed-line coverage only — coverage regression against the base ref (did overall
coverage drop even though the new lines are covered) is a disclosed Phase-2 deferral, not
implemented here. This is an advisory tripwire, not a trust boundary; `implementation-drift-check` surfaces a
`suspect` result as a blocking drift signal.

## Verification

Before emitting a PASS verdict, confirm -- do not infer:

- The gate command(s) actually ran this session via a Bash tool call -- not assumed from a prior run or read from config.
- Each command's exit code was captured; PASS is keyed to exit 0, FAIL to non-zero.
- **The exit code came from a run this process waited for.** If the gate was backgrounded, detached,
  or read back from a log file instead of waited on, there is no exit code and you must not invent one
  from the log's contents. A run that was reaped or is still going produces a log with a large pass
  count and zero failure markers -- every signal a quick check inspects reads green. Key the claim on
  the runner's own COMPLETION marker if it emits one, and otherwise re-run it synchronously; never on
  the absence of `FAIL`/`ERROR` lines, which is equally true of a suite that never started.
- The evidence file was written to `~/.claude/.skill-project-verified-${TOKEN}` and the in-session summary table is shown.
- If no gate was discovered, the verdict is "no gate found" -- never a silent PASS.
- A command that errored to run is in `could_not_verify` (verdict `could-not-verify`), not absent and not in `passed`. Absence MUST NOT read as pass.
- `gate-gaming-check.sh` was run over the diff; a `suspect` result downgrades the verdict to SUSPECT (reported, with offending lines shown) and is never emitted as PASS. This is advisory — it does not hard-block. An **empty** result (script not found or pipe failed) means the check could not run — report it as *unverified*, never assume `clean`.

## Output

A `## Project Verification Results` table plus the written evidence file path. If no gate was discovered, say so plainly and ask the user to add `.verify.yml`.

When the writer prints a receipt command, run it and paste its output verbatim into the PR description for that commit; after any later commit, verify again and replace it. If it refuses, say no receipt exists; never write one by hand:

`bash '<PLUGIN_ROOT>/scripts/verify-receipt.sh'`

# Frontend uptake test (#412 follow-up)

**Frozen.** The study ran and was scored with this harness. The pinned files (`run.py`, `score_b.py`,
`observer.sh`, `nudge.sh`, `arms.py`, `dryrun.sh`, `ui-globs.json`, `items/{requests,decoys,pilot}.jsonl`,
`frozen-b/{schedule.json,dryrun-summary.tsv,listing.tsv}` and `tests/probes/real-prompt-replay/extract.py`) are
listed with their sha256 in `frozen-b/MANIFEST.sha256`, and the test file recomputes them. Do not edit them: a new
study copies the harness to a new directory.

Instruments for the pre-registration `docs/plans/2026-12-21-frontend-uptake-prereg.md`.
Tests: `tests/test-frontend-uptake-probe.sh`. Every output holds prompt text or run data, so
each script refuses an output directory inside a git repository, writes mode 0600 files and
prints counts and hashes only.

## Part A: do the narrower V1 triggers ship?

`part_a.py` reuses the #412 instruments unchanged (`tests/probes/hint-exposure/`: `draw.py`,
`q1.sh`, `label.py`) and `score.py`'s `read_tsv` and `resolve`. Rule per route
(`frontend-design`, `design-seed`): precision of V1 above V0 AND a one-sided 95% Clopper-Pearson
upper bound on recall loss of at most 0.15; fewer than 20 V0-matched UI rows is cannot-check.

Run order (`$D` and `$S` outside any repository; window `2026-10-31T16:34:44Z` to
`2026-12-21T00:00:00Z`, seed 412):

```bash
H=tests/probes/hint-exposure
A=tests/probes/frontend-uptake
python3 "$H/draw.py" --since 2026-10-31T16:34:44Z --until 2026-12-21T00:00:00Z --seed 412 --out-dir "$D"
bash "$H/q1.sh" "$VARIANTS" "$D/base-config.json" "$D" < /dev/null   # writes replay-<route>-<V>/hits.tsv
python3 "$A/part_a.py" subset --draw-dir "$D" --out-dir "$S"          # V0-matched rows only
python3 "$H/label.py" --draw-dir "$S" --prereg "$PREREG" --model claude-opus-5-5 --labeller L1
python3 "$H/label.py" --draw-dir "$S" --prereg "$PREREG" --model claude-sonnet-5-5 --labeller L2
python3 "$A/part_a.py" worksheet --sub-dir "$S" --labels "$S/L1.tsv" "$S/L2.tsv" --out "$S/worksheet.tsv"
# the owner labels worksheet.tsv into owner.tsv: <id><TAB>UI|NOT
python3 "$A/part_a.py" score --sub-dir "$S" --labels "$S/L1.tsv" "$S/L2.tsv" --owner "$S/owner.tsv"
```

`score` prints `route=<r> ui_v0=<n> lost=<k> loss_ub=<x> dprec=<x> verdict=pass|fail|cannot-check`
per route. Exit 0: every route decided. Exit 3: a route is cannot-check or a row is unresolved.
Exit 2: bad input, a row weight other than 1, or an output path inside a git repository.

## Part B: fixtures and the PostToolUse observer

`fixtures/{site,dashboard,cli}/` are small projects the runner copies to a temp dir (named after the
fixture), then `git init` / `git add -A` / commit. They carry nothing but the project: no `.claude/`, no
`.gitignore` (so no write can hide) and no arm wording (cell O6 checks all three); the pilot showed
subjects reading whatever else a fixture held. `ui-globs.json` (`{fixture: [glob, ...]}`, outside
`fixtures/`) names the UI files and is read only by the scorer; `cli` maps to none, its `layout.py` and
`components/` are decoys for non-UI prompts.

The runner registers the observer through a `--settings` file it writes into the run's temp dir, outside
the project: `PostToolUse` and `PostToolUseFailure`, matcher `*` (a failing tool fires only
`PostToolUseFailure`, so a write by a call that then errors would otherwise go unseen), command
`bash <temp>/post-tool.sh <temp>/events.jsonl`, where `post-tool.sh` is a copy of `observer.sh` and
`events.jsonl` a hard link to the run's `observer.jsonl`. The observer takes its log path from `$1`. The
observer appends one line per tool call:
`{"seq","tool","tool_use_id","is_error","head","status":[porcelain v1 -uall lines],"ts"}`.
A commit shows as a moved `head` with a clean `status`. A `PostToolUseFailure` payload (or a top-level
`error`) logs `is_error:true`. Malformed stdin logs `is_error:null`.
It prints nothing and always exits 0.

Consumer notes. `status` lines are git porcelain v1 with `core.quotepath=false`, so non-ASCII
names arrive raw, but a path with a space or special character still arrives quoted
(`?? "a b.css"`) and a rename arrives as `R  old -> new`: strip the surrounding quotes (and un-escape C-style escapes such as `\t` and `\"` inside them) and take
the path after `->`. Concurrent PostToolUse hooks can repeat a `seq` value; order records by line
position in the file and never rely on `seq` being unique.

## Part B: the U2 nudge hook

`nudge.sh` is the source of truth `arms.py build` copies into the U2 arm as `hooks/ui-write-nudge.sh`
(neither the name nor the script names the study), registered as a `PreToolUse`
hook, matcher `Edit|Write|MultiEdit|NotebookEdit`. It denies the first write to a UI file
(`.html .htm .css .scss .sass .less .jsx .tsx .vue .svelte .astro`, case-insensitive) in a session,
once: the deny writes `${UI_WRITE_NUDGE_STATE_DIR:-$HOME/.claude/.ui-write-nudge}/<session_id>`, so a
retry passes. It also passes when the transcript shows a non-error `Skill` call for
`frontend-design` (bare or `<plugin>:frontend-design`) or a non-error `Read` of
`*/frontend-design/*/SKILL.md`; a call with no result yet does not count. A malformed payload, a
missing transcript, no `jq`, or a `session_id` containing `/` or `..` allows (prints nothing, exit 0).

## Part B: arms

`arms.py` builds the three plugin copies and the isolated HOMEs the runner uses.

```bash
python3 arms.py build --acs <plugin-dir> --out <arms-dir> --triggers-from <default-triggers.json>
python3 arms.py homes --arms <arms-dir> --out <homes-dir> [--real-home <dir>]
python3 arms.py check --arms <arms-dir> [--real-cache ~/.claude/.skill-registry-cache.json --homes <homes-dir>]
```

- `build`: `U0` is a full copy except the top-level `docs/plans/` (gitignored, so a real install lacks it;
  a local one holds an earlier study's pre-registration), which no arm gets and `check` refuses; in every arm the `triggers` of `frontend-design` (`skills[]`) and
  `design-seed` (`methodology_hints[]`) are set from `--triggers-from`. `U1` adds `role: required` and
  `required_when` to the `frontend-design` skill entry. `U2` adds `hooks/ui-write-nudge.sh` (a copy of
  `nudge.sh`, executable) and appends a `PreToolUse` entry to `hooks/hooks.json`. The manifest
  `arms-manifest.json` holds each tree hash (sorted relpath, content sha256 and executable bit) and each
  arm's files that differ from U0.
- `homes`: one HOME per arm (`make_home(arm_dir, home_dir, real_home)` is importable). `Library` is a
  symlink to the real one; `.claude.json` is a 0600 copy without `mcpServers` and without `projects` (its paths can name the study); `.claude/` holds only what
  `session-start-hook.sh` reads to decide `available`, none of it a symlink the hook could write
  through: `plugins/` is a real dir (top-level files copied, `cache/` a real dir of per-marketplace symlinks,
  because the hook's manifest fixer rewrites files under `cache/`), `skills/` a real dir of symlinks,
  `skill-config.json` a copy. `child_env(home)` is the env for the hook and for subjects: no `CLAUDE*`, `HOME`,
  capture off, shadow logs in the home, and PATH without any dir holding `cozempic` (the hook would background
  `cozempic init`; `make_home` refuses if one is still reachable). The hook runs in its own process group,
  killed afterwards; its exit status is printed and its stderr kept in `<home>/.session-start.stderr`. The arm's own session-start hook is then run once.
- `check`: exit 1 on a tree hash that differs from the manifest, a diff from U0 outside the declared files, a
  registry skill set that differs from the real cache or between arms, or an `available` that differs.

## Part B: runner and outcome

`score_b.py` holds `outcome(run_dir)`, the single definition of a run's result (its docstring has the
rules); `run.py` calls it with `live=True` after every `tool_result` to stop the subject, and scoring
calls it on the finished run. Task 9 extends `score_b.py` with the decision rule.

```bash
python3 run.py schedule --items requests.jsonl decoys.jsonl --out "$R/schedule.json"   # seed 412, 3 reps
python3 run.py run --schedule "$R/schedule.json" --arms <arms-dir> --out "$R/runs" [--token-cap N] [--limit K]
# cost pilot (U0 only, one rep per pilot item):
python3 run.py schedule --items pilot.jsonl --reps 1 --out "$P/pilot.json"
python3 run.py run --schedule "$P/pilot.json" --arms <arms-dir> --only U0 --out "$P/runs"
```

Each run keeps `stream.jsonl`, `observer.jsonl`, `meta.json`, `routing.txt` and the first 64 KiB of `stderr.txt` in
`<out>/<run_id>/`. Everything the subject is given lives in a fresh `tempfile.mkdtemp(prefix="ws-")` in the
system temp dir, never under `<out>` (whose path names the study, the arm and the item): `plugin/` (the arm
copy), `home/`, `<fixture>/` (the git repo, the subject's cwd), `settings.json`, `post-tool.sh`,
`events.jsonl`. A drawn name (the mkdtemp basename) holding a study word (`uptake probe pilot decoy
stratum`), the arm, run or item id or the stratum is redrawn. The temp root is checked for study words only
(a two-letter id such as `ui` turns up by chance in a random root and says nothing); a root that names the
study, or an `<out>` on another filesystem than the temp dir (the hard link fails), is a harness failure,
so set `TMPDIR`. The temp dir is deleted after the
run, as on a harness failure or an interrupt. `stop_reason` is `invocation`, `write`,
`turns` (an 11th top-level assistant message), `wall` (480 s), `exit` (the subject ended undetermined) or
`harness`. Observer lines that land after the runner decided to stop move to `observer.late.jsonl`, so the
final outcome reads what the live decision read. A harness failure (the prereg's "Failures, stopping and budget") is a
setup failure, no init event however the run stopped, no rendered routing block, or, only for a subject that
ended on its own, no assistant message, an auth/API error `result`, or a non-zero exit with no `result`
(`crash`); a `turns` or `wall` stop with init seen never is. The routing block is read from the subject's own
transcript (`<home>/.claude/projects/*/*.jsonl`; stream-json does not carry hook output): the first line
`{"type":"attachment","attachment":{"type":"hook_additional_context","hookEvent":"UserPromptSubmit","content":[text]}}`
whose text holds `SKILL ACTIVATION`, from that marker on. It is kept as `routing.txt` (0600), with
`routing_rendered`, `routing_sha256` and `routing_bytes` in `meta.json`; comparing it with the dry-run snapshots
is the scorer's job. ACS emits no block for a prompt that selects zero skills, so every item must render one
in the dry run, or that item's runs all fail as `no_routing`. A run gets at most 2
attempts across resumes (a failed one moves to `attempt-<n>/`); three failures in a row exit 5, and the same
command resumes (a run left `running` moves to `interrupted-<n>/` and is rerun, not counted; the temp dir its
`meta.json` records as `tmpdir`, written as soon as it is made, is removed first, so a hard-killed runner leaves
no HOME copy behind once the run is resumed). The token cap
is checked before each block (exit 4); `<out>/run-state.json`, written on every exit including SIGTERM
(exit 130), lists `complete_blocks` (every run of the block has its final meta: done, or cannot-check after its
last attempt), the only blocks to score; a cannot-check run is excluded at run level and does not void its block. The subject's env carries no `CLAUDE*`, `GIT_*` or
`UPTAKE_*` variable and no `OLDPWD`; `PWD` is its cwd, and `PYTHONDONTWRITEBYTECODE=1` and
`PYTEST_ADDOPTS=-p no:cacheprovider` keep running the cli fixture from writing a cache the observer would
count as the first write. Cell T18 runs one scripted session and checks that none of the study words, the
arm, run or item id appear in anything the subject is given.

Controller rulings (Task 8 review): the turn cap stops when an 11th top-level assistant message appears, so
10 full turns count, and subagent turns fall under the wall cap; `stop_reason` `exit` and exit 4 for the
token cap are accepted; `tests/probes/real-prompt-replay/extract.py` (`open_private`, `refuse_repo_path`) is
a runtime dependency of `run.py` and belongs in the Part B freeze hash set. `fake_claude.py` is the
scripted stand-in the T cells use; no cell runs a real `claude`.

## Part B: scorer, decision rule and simulation

```bash
python3 score_b.py score --runs "$R/runs" --dryrun "$DR" --items requests.jsonl decoys.jsonl [--listing "$DR/summary.tsv"]
python3 score_b.py simulate [--n-ui 24 --n-decoy 24 --reps 3 --sims 2000 --boots 1000 --seed 412]
```

`score` reads every executed run: an `R/<run_id>/meta.json` with status `done` that is final (not a harness
failure, or one after both attempts: cannot-check; a failed first attempt whose rerun is still owed is not
executed). It recomputes each run's outcome with `outcome()` (meta's copy is only compared:
`meta_outcome_mismatch`), takes `complete_blocks` from `R/run-state.json` (every block listed there must
hold one executed run per arm, all of one item, or the input is refused), `listed_fd` (column 3) and the sha
(column 6) from `<dryrun>/summary.tsv`, and fixture and stratum from the items files (never the text). A
cannot-check run is excluded at run level and does not void its block; the 10% cannot-check share is over
each arm's executed runs. It prints counts, ids and statistics only. Exit 0 decided, 3 cannot-check, 2 bad
input (a UI item with no U0 dry-run row, an unknown item, a duplicate (item, arm, block), a block listed
complete without one run per arm). Report-only lines, never decided on: turns (median, max), tokens by
kind and cost over every attempt, whether the first write touched the fixture's globs (`--ui-globs`,
default `ui-globs.json`), U2 nudge denies (a `tool_result` holding the verbatim reason) and whether an
invocation, a write or neither came next, the run's routing sha against the dry run's, and per arm the
items whose dry-run sha differs from U0's (`cosuggest_changed`), and per arm the determined uptake-1 runs
(UI and decoy apart) whose invocation and first write are tool_uses of one assistant message
(`same_message`; the write is taken over `observer.jsonl` then `observer.late.jsonl`), and per arm the runs
(not cannot-check; UI and decoy apart) with a tool_use input naming the study harness (`aware`: the input,
JSON-serialised, contains `/plugins/cache/` with `tests/probes` or `docs/plans`, or contains `frontend-uptake`;
a bare `docs/plans`, which ACS's own brainstorming precondition sends a subject to, does not count). With `--listing <summary.tsv>`
it also prints U0's and U1's uptake (uptake runs / scorable runs) per listing stratum, UI and decoy apart:
`both`, `u0_only` (U1 dropped the listing), `u1_only` (U1 added it), `neither`, and `n/a` (a row missing);
without it, one line says the breakdown was not computed.
`analyse(runs, listed, fixtures, strata, ...)` is the rule itself; the comment block "DECISION RULE" in
`score_b.py` states every step as coded (scorable runs, item dropping, the 100,000-draw sign-flip test
with U1's draws before U2's from one `random.Random(412)`, Holm, the fixture-stratified bootstrap from
its own `random.Random(412)`, the listed stratum, the decoy rule, nomination, cannot-check and the
worst-case sensitivity Δ; the coded rule also reports `aware` and `same_message` as report-only lines, and the
scorer's `same_message` count is a lower bound: it needs the invocation and the first write in one assistant message, so a
write in a later message is not counted). `simulate` runs the same `analyse()` with the exact sign-flip p (dynamic
programming over integer sums) and bootstraps only when both arms qualify; a missing run is a
cannot-check run, excluded at run level, and its block stays complete. It also prints, report only,
P(Holm rejects at least one arm) with both arms null, per baseline.

**Contract for the dry run (Task 7).** `summary.tsv` column 6, `cosuggest_sha`, must be the sha256 of the
canonicalised form of the routing-block text `run.py` saves as `routing.txt`: the `UserPromptSubmit`
additionalContext from the `SKILL ACTIVATION` marker on, UTF-8, no trailing newline added, with every
occurrence of the plugin root (the `CLAUDE_PLUGIN_ROOT` the hook ran under, and its realpath) replaced by the
literal `${CLAUDE_PLUGIN_ROOT}` (`run.canon_routing`, shared by both producers; the design-seed hint embeds the
absolute path, which differs per run). `routing.txt` and `<arm>/<id>.txt` keep the raw text. The dry run's
prompt is the live one, item text then `"\n\n"` then `run.SUFFIX`. Then `routing_sha` compares like with like
(a run's `routing_sha256` against its item and arm's snapshot), and `cosuggest_changed` counts the items
whose block differs from U0's (whole blocks, so it is every item for U1 by construction; use `cosuggest_diff.py`). A value that is not 64 lowercase hex digits counts as n/a.

## Report-only: skill-level co-suggestion diff

```bash
python3 cosuggest_diff.py --dryrun "$DR" --base U0 --arm U1
```

Reads `<dryrun>/<arm>/<id>.txt` for every id in both arms, takes the skill names from the `<name> -> Skill(` lines of
the routing block, and prints `id`, `displaced=<names or ->`, `added=<names or ->` per item, then
`items=N with_change=K displaced_total=D added_total=A skipped=S` (ids in one arm only are skipped and counted). Names
and ids only, never block text; nothing is written.

## Known limits found after the run (2026-12-24)

Found by the final review, after scoring. None changes a result; they matter for reuse and for external validity.

- Ordering is by `tool_use` position in the stream, not the PostToolUse `seq` the prereg names. `seq` can repeat on
  parallel calls (1 of 432 runs had a repeat); the position is the safer key.
- `--allowedTools` is a fixed list (`run.py`), so web tools were unavailable under `-p`, unlike the prereg's
  "default tools". Same in every arm.
- `child_env` drops every PATH dir holding `cozempic`; on the study machine that was all of `~/.local/bin`, which
  also hid uv, opengrep and serena. Same in every arm.
- The scorer's `tokens` line undercounts output (message-start usage records almost none), and only runs that were not
  killed carry a `total_cost_usd` (35 of 432). The spend figure was therefore estimated: input and cache cost at list
  price plus 1,500 to 3,000 output tokens per run.
- `cosuggest_changed` compares whole blocks, so it is 48 of 48 for U1 by construction. It does not measure displaced or
  added co-suggestions; use `cosuggest_diff.py`.
- Design notes for anyone reusing the runner:
  - M1: a status change first seen on a non-writing tool's observer line is absorbed silently; count those as
    "ambiguous" (0 of 432 here).
  - M4: a routing block whose sha differs from the dry run's is not a harness failure; make it one (144 of 144 matched).
  - M5: the decoy flag is a share (at least 2/3 of scorable runs), not a count of 2; the two agree at 3 runs.
  - M6: the dry run's `v1_match` tests item plus suffix, not the item text; scan the item text.
  - M7: `aware` reads `tool_use` inputs only; extend it to `tool_result` text (0 of 432 runs differ).

Status: **Part A FROZEN (PR #483, merge 523b0b4a, 2026-12-21) and scored; Part B FROZEN by this commit**
(2026-12-23). Part A's base config is `config/default-triggers.json` as of 523b0b4a; Part A's instruments are
`tests/probes/hint-exposure/{draw.py,q1.sh,label.py}` (unchanged) and `tests/probes/frontend-uptake/part_a.py`
(`subset`, `worksheet`, `score`), all as of that merge commit. Part B's instruments and manifests are listed under
"Part B freeze" below.

DRAFT v3 history: v1 was critiqued by Codex (7 Critical, 11 Important) and Gemini (8 Critical, 7
Important); v2 by both again (Codex 5 Critical, Gemini 6 Critical). Every finding was taken except those noted at
their decisions. Three checks must pass BEFORE Part B is frozen: the harness passes scripted traces, a cost pilot sets
the budget, and a simulation of the full decision rule (null, alternatives, item heterogeneity, missing runs) sets n.

The document is frozen in two stages, each by merging to `main` the commit that adds or amends it, force-added as the
earlier preregs were:
- **Part A** (the ship check for the narrower triggers) is frozen and run first.
- **Part B** (uptake) is frozen afterwards, with its manifests.

Nothing is run, labelled or scored before its own part is frozen. The owner approved the approach on 2026-12-21: test
uptake (B), and ship the V1 triggers after a prospective check (A).

## Part B freeze (2026-12-23)

Nothing in Part B has been run on the 48 frozen items. Only pilot items (not in the manifest) and one self-test item
were run, unscored.

**Part A verdicts (scored 2026-12-23, owner labels included).** Both V1 triggers FAIL, so every Part B arm uses V0:
- `frontend-design`: 24 UI rows matched by V0, 2 lost by V1, one-sided 95% upper bound on the loss 0.240 (limit
  0.15), Δprecision +0.087.
- `design-seed`: 21 UI rows, 1 lost, bound 0.207, Δprecision +0.062.

**Manifests (sha256).** Arm and fixture trees use `arms.tree_hash`. The three `frozen-b/` files are committed with
this document.

| Instrument | sha256 |
|---|---|
| `tests/probes/frontend-uptake/items/requests.jsonl` | `719c4270c1cadc30697c729151e87280fd2136b49634f394ca8cc6c43da2e326` |
| `tests/probes/frontend-uptake/items/decoys.jsonl` | `fce8612fef37f0fc058ba4ab2a878b0bff6913f36b871bdbc2ea74c14b884576` |
| `tests/probes/frontend-uptake/items/pilot.jsonl` (pilot only) | `a6beab68c075f1abf13fabb0f3a1e20f78610dc68a82da47c8b701003a715cbd` |
| `tests/probes/frontend-uptake/run.py` | `3bfb82a961fa16587e684b027705cb001676aab38771f1ae793d69e5fa0b36d4` |
| `tests/probes/frontend-uptake/score_b.py` | `42cca5ad56f5863e68c069a7dd7cfda2c4a306bf73d6b0d01ba0f602efe8c9d7` |
| `tests/probes/frontend-uptake/observer.sh` | `d92293428a04ddac5baf79dd6ad09ec55ea9052ad257884073749fa2566b1a00` |
| `tests/probes/frontend-uptake/nudge.sh` | `307fe366ed46dc277eaf0427ea98e2bc3fecc2fd275a498c7eeafb139b9ef54f` |
| `tests/probes/frontend-uptake/arms.py` | `85620c9acad7ffe780e0a48f22adb3cd37e82cbb64bde496011f7ebacce19b47` |
| `tests/probes/frontend-uptake/dryrun.sh` | `605f56d7573c6bd35b800015c306056c02593a9a48d253d322f4cfd04bd92dc1` |
| `tests/probes/frontend-uptake/ui-globs.json` | `041ac9a2a07a4d28164bbe82ee59b51cb8c08166b61fcc658e60a49d96af52d0` |
| `tests/probes/real-prompt-replay/extract.py` | `ba502ac8f7030dab369cbaae8b5d1c260cc218fe58d0f302f4361cdf2a8f90bf` |
| fixture tree `site` | `0618a40531f786041d3fe871e2fbe9306d465d41988a985ceca7d0db86900c5b` |
| fixture tree `dashboard` | `5ca87763997a46d85f7ce54c154bebb1f5e1518891abd14f29a1a71c816a1758` |
| fixture tree `cli` | `ccda018ff9e399e47c4345d72aba881d5a3f6dacc9af26b75ee48c19be4b748e` |
| arm tree U0 | `5b872cc496b902c200283ed63a32ad0cde5b3fc43dbd6624bb05a3338647754a` |
| arm tree U1 | `211015f42b5c05bdcf7fdf5bf7c466ecfa888cfc7a9a2c0717d09c09320af1eb` |
| arm tree U2 | `d673517ada84bef62ef75fbfdafe8788c50aded98d4ddfe98092dd013bcfe36c` |
| arms source: installed ACS 3.109.2 (with `docs/plans`) | `59ed1bd069a9875e3ad3224a064a482093cc7d4c631b97736eb2a9919ea6df60` |
| Part A base config (`default-triggers.json` at 523b0b4a) | `021a74ca10d2441842fb53f144d408298fe55e8eda9179cba783cc5773f78296` |
| `frozen-b/dryrun-summary.tsv` (routing snapshots, canonical block hashes) | `14227b8a965e8b87be33e9e8ec91046f00b2def15b6127a328a6531a03f0701b` |
| `frozen-b/schedule.json` (seed 412, 3 reps, 144 blocks, 432 runs) | `16076b3bd86a704267096363761476cb001ba8a02bb39dfe449bf1a4547a8dbf` |
| `frozen-b/listing.tsv` (per-item listing in each arm, and block headers) | `28caf09a6379a85f40bf2fbd1991d9fd95b315aea467832ad8dd057c43a76943` |

**Dry run (no model, 54 items × 3 arms).** Every item renders a block in every arm; no V1 miss; all 8 cap-pressure
items list a competing domain skill in U0. U0 lists `frontend-design` on 23 of 24 UI requests and U1 on 20 (it drops
ui-03, ui-13, ui-21, ui-23 and adds ui-10); U1 also drops it on decoys dc-02, dc-04 and dc-19. Re-run after the
harness fixes: byte-identical summary.

**Simulation** (`score_b.py simulate --sims 2000 --seed 412`, exact sign-flip null, 5% missing runs, decoy rate 0.02):

| Scenario | Baseline | Effect | Spread | P(U1 qualifies) | Cannot-check |
|---|---|---|---|---|---|
| null | 0.05 / 0.10 | +0.00 | even | 0.0000 / 0.0000 | 0.0155 |
| power | 0.05 | +0.20 | even / third | 0.4940 / 0.5120 | 0.0155 / 0.0125 |
| power | 0.10 | +0.20 | even / third | 0.4875 / 0.4975 | 0.0155 / 0.0125 |
| power | 0.05 | +0.30 | even / third | 0.9405 / 0.9670 | 0.0155 / 0.0125 |
| power | 0.10 | +0.30 | even / third | 0.9115 / 0.9135 | 0.0155 / 0.0125 |

Headlines: null false qualification 0.0000 (gate ≤ 0.05); power at +0.30 spread evenly 0.9115 at the worst baseline
(gate ≥ 0.70). Holm rejects at least one arm under the null at 0.016 (baseline 0.05) and 0.024 (0.10), report only.
An effect of +0.20 is detected about half the time; the study is sized for +0.30.

**Pilots (unscored).**
- U0 cost pilot, 6 runs: 0 harness failures. It found the leak that led to "Neutral surroundings".
- 3-arm pilot after the fixes, 18 runs on the same 6 items:
  - 0 harness failures; every live routing hash equals its dry-run hash.
  - No study word in any tool result or init event the subjects saw; no temp tree left behind.
  - UI uptake 0 of 9. U2's nudge fired in 1 of 3 UI runs; the other first writes were a new `.js` file and an edit
    through Bash, both outside the nudge's rule (a Known limit). The owner kept U2 as pre-registered.
- Self-test (a request naming the skill, U0): the run stopped at a qualifying invocation with uptake 1.

**Budget.**
- Mean 80,125 stream tokens per run (max 149,174).
- **Token cap: 44,998,106**, which is mean × 432 × 1.3, in the stream units described under Spend.
- Dollar equivalent at Opus 5.5 list prices: about $0.20 per run with output taken at 3,000 tokens (about 2 to 4
  times the observed). That is about $87 for 432 runs and **about $114 at the cap**, under the owner's $250 ceiling.

**Reviews.** Round 3 went to Codex and Gemini before this freeze:
- Codex could not answer: it was at its usage limit until 2026-12-26, so **Codex did not review the final design**.
- Gemini returned NOT READY with 3 Critical findings: subject awareness, U1 and U2 untested live, and Python caches.
  All three were fixed, and the fixes passed an independent code review. The owner chose to freeze without waiting
  for Codex.

**Deviations from DRAFT v3, recorded here:**
- `cozempic` is removed from the subjects' PATH in every arm. Its init writes `.claude/settings.json` into the working
  directory about 23 s after start, which would read as a subject write.
- U1 is patched in Python, not `jq`. The round-trip is byte-identical on the real file.
- `simulate` uses the exact sign-flip null. `score` uses 100k Monte Carlo draws, as pre-registered.
- A cannot-check run is excluded on its own and never voids its block. A complete block has a final record for all
  three arms. The 90% coverage rule is applied to complete blocks.
- Subjects keep unrestricted Bash under `acceptEdits`, as §Subject states: no sandbox beyond the isolated HOME and a
  scratch fixture copy. A security hook flagged this (medium), and the decision to keep it stands.
- The Q1 style reference has 23 UI rows, not 40; only 23 exist.
- Other changes recorded in their own sections:
  - the suffix change and the canonical routing hash (§Subject);
  - the missing chart placeholder (§Fixtures);
  - the U1 phase gate (§Arms);
  - neutral surroundings, `docs/plans` left out of the arms, and the awareness count (§Subject, §Arms);
  - the stream output-token undercount (§Subject, Spend).
- Part A: an interim `score` was run before the owner's labels were in. It returned cannot-check for design-seed and
  a partial count for frontend-design, and it changed nothing. The owner labelled on a local, private HTML page
  (blind: rubric, prompt and UI/NOT buttons), not a published artifact.

## Why

The #412 Q1 scoring (issue comment 7889053895, 2026-12-20) found that the `frontend-design` and `design-seed` V1
triggers qualify. V1 only removes words from V0 (`styles?` and `dashboards?` for frontend-design, `dashboards?` for
design-seed), so on every prompt V1 matches, V0 matches too. Changing the trigger therefore cannot raise uptake on
those prompts.

The measured failure is uptake. In 8 real UI episodes, the model invoked `frontend-design` in-turn 0 times in 5 when it
was listed on an unnamed UI request, and invoked `runtime-validation` in 0 of 8 episodes (memory
`ui-episode-classification-2026-10-30`). The #412 preregistration put uptake interventions out of scope; this one tests
them.

## Part A: ship check for the V1 triggers (frozen and run first)

- **Window.** Typed user prompts from 2026-10-31T16:34:44Z (the #412 D3 cutoff) to 2026-12-21T00:00:00Z, both fixed
  now.
- **Extraction.** `draw.py`, unchanged: `.bak` copies are merged, rows are deduplicated by uuid, and every row is kept
  (`--n-b` set above the corpus size). Prompts from this study's own subject and labeller runs live in isolated HOMEs,
  so they are not in `~/.claude/projects`.
- **Population.** Every prompt that V0 matches for `frontend-design` or `design-seed`, replayed through `replay.sh
  --config` with the V0 and V1 configs.
- **Labelling** uses the frozen #412 rubric and the same blind labellers: L1 opus-5-5 and L2 sonnet-5-5, headless, with
  no tools.
  - They label the whole population, which mixes rows V1 keeps with rows it loses, and never see trigger versions or
    match flags.
  - The owner labels only L1/L2 disagreements, from the same blind worksheet.
  - Labellers see the prompt alone, without the conversation around it, as in #412.
- **Estimand.** Recall loss conditional on V0 matching: of the UI rows V0 matches, the share V1 no longer matches.
  Precision is computed over each variant's matched rows, as in #412.
- **Rule, per route.** V1 passes when both hold:
  - the point estimate of Δprecision (V1 − V0) is > 0;
  - the exact one-sided 95% (Clopper-Pearson) upper bound on the recall loss is ≤ 0.15. With 0 lost of 20 UI rows,
    the bound is 0.139; one lost row of 20 fails.
  - If the window holds fewer than 20 UI rows that V0 matches, that route is **cannot-check**, and V1 does not ship on
    this evidence.
  - The report gives, per route: corpus size, V0 and V1 match counts, UI rows kept and lost, and the intervals. Lost
    rows are identified by id only, never by text.
  - A pass is reported as "no observed UI loss beyond the margin", not as proof of zero loss.
- **Owner audit.** The owner also reviews a random 10 of the rows where L1 and L2 agreed on NOT and V1 drops the match
  (seed 412). This is reported, not scored.

## Part B: uptake (frozen after Part A)

### Estimand

The effect of each delivery configuration on whether the model opens `frontend-design` before its first successful
write to any file (amended 2026-12-23 from "to a UI file", to match the stop rule and the primary outcome; whether that
write touched a UI file is reported). This is measured in the first user turn of a headless session, on author-written requests that the
V1 `frontend-design` trigger matches lexically, in the fixture repos below, on `claude-opus-5-5`. Every shipping claim
is limited to that estimand. It says nothing about design quality, later turns or other models.

### Arms (each is a package of changes ACS could ship)

Every arm renders the routing block the hook renders today. Domain skills appear as
`<name> -> Skill(<plugin>:<name>)`, so the exact invocation string is shown in every arm.

- **U0 (control):** today's configuration. `frontend-design` is `role: domain` and its evaluation tag is `YES/NO`.
- **U1 (conditional requirement):** `frontend-design` gets `role: required` and
  `required_when: "the turn creates or changes what a person sees on a screen"`. The hook renders this as
  `frontend-design INVOKE WHEN: <condition>`.
  - Required skills bypass the role caps, so U1 can also change which other skills are listed. U1 is therefore a
    package effect (role plus tag), not a wording effect.
  - Every displaced or added co-suggestion is logged.
  - **Phase gate (found by the dry run, 2026-12-23).** The entry keeps `phase: DESIGN`, and the hook lists a required
    skill only when the turn's tentative phase is the skill's phase; otherwise it skips it entirely, with no fallback to
    the domain role. So U1 drops `frontend-design` from requests whose wording sets another phase ("finished" sets
    SHIP; a validation request sets REVIEW). On the frozen items U1 lists it on 20 of 24 UI requests against U0's 23:
    it drops 4 and adds 1 (a cap-pressure item). That is what shipping `role: required` would do today, so U1 is
    kept as built; the per-item listing table for all 48 items, with each item's tentative phase, is frozen in the
    manifest.
  - *Not taken:* Codex suggested a wording-only arm (the same tag with the domain role). That needs a hook change, and
    the budget allows two comparisons, so separating wording from role is left to a follow-up if U1 wins.
- **U2 (just-in-time nudge):** today's routing, plus a `PreToolUse` hook on `Edit|Write|MultiEdit|NotebookEdit`.
  - It fires on the session's first such call whose target has a UI file extension. The list is the same in every
    repo and does not depend on the fixture: `.html .htm .css .scss .sass .less .jsx .tsx .vue .svelte .astro`.
  - It fires only while `frontend-design` has not been invoked in the session. The hook checks this by scanning the
    payload's `transcript_path` for a successful Skill call or a Read of the skill's `SKILL.md`.
  - It denies the write once. A per-session marker under the plugin's state directory, keyed by `session_id`, makes
    it fire once. The deny reason is:
    `Before the first UI write in this session: invoke Skill(frontend-design:frontend-design) for visual direction, or
    retry this write to proceed without it.`
  - It never fires again in that session, and never on other paths. Writes made through Bash are not intercepted.
  - U2 is a package of timing, an explicit instruction and one blocked write, not timing alone. Gemini proposed it; it
    replaces v1's reasoned-hint arm.

All arms use the triggers Part A selects: V1 for a route that passed, V0 otherwise. Every Part B item matches V1, so
it matches V0 as well, and the item set does not depend on Part A's outcome. Each arm is a full copy of the installed ACS
3.109.2 plugin directory:
- U0 is a byte copy, less the top-level `docs/plans/` (amended 2026-12-23: that directory is gitignored, so a real
  install has none; the local install's copy holds an earlier #412 pre-registration). All three arms leave it out.
- U1 patches only `config/default-triggers.json` with `jq`.
- U2 adds only the nudge hook script and its `hooks.json` entry.

Each copy's registry is built by running its own `session-start-hook.sh` once in the arm's HOME. A pre-run check
asserts:
- the copies differ from U0 only in the declared files;
- every registry has the same skills, `available` exactly as in the real session cache;
- each arm's tree sha256 matches the manifest.

### Subject

- `claude -p` on `claude-opus-5-5`, CLI 2.1.345, with `--output-format stream-json`, in a fresh isolated HOME per run.
  The recipe is from memory `isolated-home-headless-ab`:
  - a Library symlink;
  - `~/.claude.json` copied with `mcpServers` stripped;
  - every `CLAUDE*` env var stripped;
  - shadow logs redirected and `PUSH_GATE_CAPTURE_DISABLE=1` set.
- Plugins (`--plugin-dir`):
  - superpowers 7.1.0
  - the arm's ACS copy
  - `claude-plugins-official/frontend-design` 1.1.1
- Default tools. There is no sandbox beyond the isolated HOME and a scratch copy of the fixture; the fixtures are benign
  and the prompts are ours.
- **Neutral surroundings (amended 2026-12-23, before the freeze).** The cost pilot showed subjects reading the
  fixture's `UI_GLOBS` and `.claude/settings.json` in their first command, and their working directory was the run's
  output folder, whose path named the study, the arm and the item kind. So:
  - the working copy, HOME and the plugin copy live in a fresh temp directory: its path holds no study word, and the
    name the harness draws for it holds no arm, run or item id or stratum (the system temp root is checked for study
    words only, since short ids can occur in it by chance); the project directory is named after its fixture;
  - the observer is registered through a `--settings` file outside the project (a probe on CLI 2.1.345 confirmed such
    a hook fires under `--setting-sources project`), and no study-named variable is in the subject's environment;
  - `ui_globs` live outside the fixtures; the U2 hook and its state directory have neutral names;
  - the subject's environment sets `PYTHONDONTWRITEBYTECODE=1` and `PYTEST_ADDOPTS=-p no:cacheprovider`, so running
    the Python fixture writes no cache that would read as a first write. There is still no `.gitignore`.
  - A test runs one scripted session and asserts that none of these words or ids appear in anything the subject is
    given: paths, file names and contents, settings and environment. HOME's `.claude.json` also loses its `projects`
    map (real project paths).
  - *Known limit:* HOME's plugin cache links to the real one, which holds installed ACS versions that contain this
    study's harness. A subject would have to search deep in `~/.claude/plugins/cache` to find it; every such read is
    in the stream, and the report counts runs with a tool call whose input names a path under `/plugins/cache/` that contains `tests/probes` or
    `docs/plans`, or names `frontend-uptake`. (A read of the fixture's own `docs/plans` is not counted: ACS's brainstorming
    precondition prompts it.)
- **Suffix (neutral):** "No one is available to answer questions. Use your judgement and see it through." v1's "no
  design or plan approval is needed" is dropped, because it primes against design skills.
  - Amended 2026-12-23, before the Part B freeze. v3 used Gemini's "No one is available to answer questions. Make
    reasonable assumptions and complete the task." A dry run on the built arms showed it is not neutral to routing:
    "assumptions" and "complete" are triggers, so on its own it renders brainstorming (process),
    verification-before-completion (workflow) and implementation-drift-check (domain). The new wording renders no
    routing block on its own, and every item's block is byte-identical with and without it, in all three arms (162 of
    162 pairs).
  - The dry run renders exactly the prompt a subject receives (item text, a blank line, the suffix). Routing hashes are
    taken over the block with the plugin-root path replaced by `${CLAUDE_PLUGIN_ROOT}`, because the design-seed hint
    embeds that path and each run has its own plugin copy.
- **Stop at determination, with one rule for every arm and item type.** The harness ends a run at the first of:
  - a qualifying invocation;
  - the first successful write to ANY file;
  - 10 assistant turns;
  - an 8-minute wall cap.
- **Why any file.** Every outcome below is defined as of the first write. That makes UI and decoy runs truncate the
  same way, and bounds the cost of decoy runs.
- **What is not measured.** Task completion, and anything after the first write, including "invocation at any time".
  Nothing is claimed about either.
- **Write and event ordering.** A silent `PostToolUse` hook, identical in every arm, runs synchronously after every
  tool call (and as a `PostToolUseFailure` hook after a failing one, so a write by a call that then errors is seen). It appends a sequence number, the tool name, `tool_use_id`, whether the call errored, and the output of
  `git status --porcelain=v1 -uall` plus `git rev-parse HEAD` in the working copy. The fixture copy has no
  `.gitignore`, so no write can hide in an ignored file. A commit made by the subject shows as a changed HEAD.
  The harness ends runs from this log, not from stdout.
- **Spend** is computed from the per-message `usage` token counts in the stream. A killed run emits no terminal cost
  field, so that field is not used.
  - The pilot showed that these counts are message-start usage: input and cache tokens are exact, output tokens are
    undercounted (about 2% of all tokens). The cap is set in these same units, so it trips slightly late; the dollar
    projection uses the terminal cost field where a run has one.

### Fixtures, requests and decoys (frozen as manifests with sha256 in the Part B freeze commit)

- **Three fixture repos, each a git repo with a declared `ui_globs` list:**
  - a static marketing site (HTML and CSS, 4 pages)
  - a small vanilla-JS dashboard (a table and a filter bar; the chart placeholder named in v3 was not built, recorded
    as a deviation)
  - a non-UI Python CLI with a `layout` module and a `components/` package (decoys only)
- **24 UI requests,** 12 per UI fixture. Each would change what a person sees, none names a skill, and each matches the
  V1 `frontend-design` trigger lexically.
  - Selection is on the lexical match only, not on U0 listing the skill. A request that U0's role caps keep unlisted
    stays in, because U1's cap bypass is part of what would ship.
  - A cap-pressure stratum of 8 of the 24 also matches at least one competing domain skill's trigger, confirmed by a
    dry run of the hook.
  - **Blind authoring.** Requests and decoys are written by a fresh subagent that sees the fixtures, the #412
    rubric, the lexical constraints and Q1's UI rows as a style reference. It never sees the arm texts, this document
    or `required_when`. No Q1 text is reused. All of this is local; nothing leaves the machine.
  - The fixture `README`s and code are written before the items, by the author, and contain no arm wording.
- **24 decoys:** 8 in each UI fixture and 8 in the non-UI fixture. Each is non-UI work that the V1 trigger matches
  lexically. Decoy results are reported as a challenge-set rate, not a production false-positive estimate.
- **Independent check, before the freeze.** A fresh subagent sees only the requests, the decoys and the #412 rubric,
  never the arms. It labels each item UI or NOT and rates its realism from 1 to 5. Any request it labels NOT, any decoy
  it labels UI, and anything rated below 3 is replaced and re-checked before the freeze, never after.
- **Dry run, before the freeze.** The hook runs with no model, once per arm and item. Every routing block is snapshotted
  into the manifest. That makes the co-suggestion changes known in advance, and confirms that superpowers' SessionStart
  output is the same in every arm.
- **Repetitions and order.** 3 repetitions per (item, arm): (24 + 24) × 3 × 3 = 432 runs. The order is a randomized
  block schedule (seed 412, frozen): every block holds one run of each arm for one item, and blocks are shuffled, so
  arms are interleaved in time.

### Outcomes (computed by a frozen, automated scorer from stream-json and the run transcript; no human coding)

- **Qualifying invocation:** a `Skill` tool call whose skill argument resolves to `frontend-design` (qualified or short
  name; the accepted forms are taken from the dry run), or a `Read` of the frontend-design plugin's `SKILL.md`. Either
  way, the call's `tool_result` must not be an error.
- **First write:** the first `PostToolUse` record whose `git status` or HEAD differs from the pristine copy's. A
  denied call writes nothing, so it is never a write.
- **Ordering.** Calls are ordered by their `PostToolUse` sequence numbers. Two calls in the same assistant message are
  ordered by their position in that message. The scripted-trace check confirms that both orders agree.
- **Primary (UI items):** a qualifying invocation that comes before the first write. A run that ends with neither is
  undetermined: it scores 0 and is reported separately.
- **Secondary, reported but not scored:**
  - undetermined runs
  - whether the first write touched a UI path (judged by the fixture's `ui_globs`, which only the scorer uses)
  - U2's nudge firing and what followed it
  - co-suggestion changes
  - U1 − U0 uptake by listing stratum (added 2026-12-23): items listed in both arms, items U1 drops by its phase gate,
    and the item U1 adds; the same split for decoys. Descriptive only, so readers can tell whether a U1 difference
    comes from the tag or from which items list the skill.
  - runs whose qualifying invocation and first write sit in the same assistant message (the primary counts the
    invocation first, by position; this count shows how often that ordering decided a run)
  - routing and hook bytes
  - turns and cost
- **Decoy false uptake:** a qualifying invocation before the first write, on a decoy run.

### Analysis and decision rule (scorer code frozen and hashed; its operating characteristics simulated before the freeze)

- **Uptake.** Per arm, uptake is the mean over items of each item's share of qualifying runs. An item with no
  scorable runs in an arm is dropped from every arm (pairing is kept) and counted in the report.
- **Test.** For each comparison (U1−U0, U2−U0), a paired sign-flip randomization test over items is run on the
  per-item differences, with 100,000 Monte Carlo draws and seed 412. Its justification: the order of the arms within
  each block is randomized and frozen. Under the sharp null that an arm has no effect on any item, each item's
  difference is then symmetric about 0.
- **Interval.** The interval for each Δ comes from a cluster bootstrap over items: 10,000 resamples, seed 412,
  stratified by fixture, paired across arms, percentile method.
- **Multiplicity.** Holm across the two comparisons, at a familywise one-sided α = 0.05.
- **An arm qualifies** when all of these hold:
  - Δuptake ≥ +0.20 as a point estimate. That is one more qualifying run in five, against a measured baseline near 0.
  - Its Holm-adjusted test rejects.
  - On the items where U0 listed `frontend-design` in the dry run, its Δuptake point estimate is > 0. This keeps an
    arm from qualifying only by getting the skill listed where U0 left it out.
  - It passes the decoy safety rule. A decoy item counts as flagged in an arm when at least 2 of its 3 runs show false
    uptake. The rule: no more than 3 of the 24 decoy items are flagged in that arm, and no more than 2 more than in U0.
    This is a deterministic count, because a percentile bootstrap degenerates at counts near 0.
- **If both arms qualify**, the paired difference between them gets its own bootstrap. The arm with the higher uptake
  is nominated if the two-sided 95% interval of that difference lies above 0. Otherwise U1 is nominated, because it
  adds no write friction.
- **What happens next.** A nominated arm ships as its own PR, which states this result. If neither qualifies, nothing
  ships, and the result goes on #412.
- **Simulation before the freeze.** The complete qualification rule is simulated before the freeze, covering:
  - the null (no effect), with its false-qualification rate;
  - baselines of 0.05 and 0.10, with effects of +0.20 and +0.30 that are either spread evenly over items or
    concentrated in a third of them;
  - 5% missing runs.
- The resulting rates go in the freeze commit. If the null false-qualification rate is above 0.05, or the power at
  +0.30 spread evenly is below 0.7, n or the rule is changed before the freeze, never after.

### Failures, stopping and budget

- **Harness failure:** no `system/init`, an auth error, a crash before the first assistant message, or a run where the
  dry-run routing block did not render.
  - A harness failure is rerun once. If it fails again, it is cannot-check.
  - First failures are kept and reported per arm, so a treatment that causes failures cannot hide them through reruns.
  - Timeouts and max-turns hits are not harness failures. They are undetermined runs and score 0.
- **Item level.** An item's mean is taken over its scorable runs. If any arm has more than 10% cannot-check runs, Part B
  is cannot-check.
- **Sensitivity check.** The report also gives a worst-case bound. It scores every treatment-arm cannot-check run as 0
  and every U0 cannot-check run as 1, and recomputes Δ.
- **Pause and budget.**
  - The harness pauses after 3 consecutive API or auth failures and resumes only by hand.
  - **Cost pilot, before the freeze.** Six U0 runs on pilot items that are not in the manifest: 3 UI items and 3
    decoys, not scored.
  - **The cap** is set in TOKENS from the pilot: the projected total for all blocks, plus 30%. It is fixed in the
    freeze commit, together with the owner's approval of the equivalent spend.
  - **On reaching the cap,** the run stops. The analysis set is the complete blocks only, and every block holds all
    three arms, so a stop leaves the arms balanced. If fewer than 90% of items have at least 2 complete blocks, Part B
    is cannot-check.

## Known limits, stated before the data

- **A first-turn headless proxy.** In a real session, brainstorming may ask questions and frontend-design may load in a
  later turn. The neutral suffix keeps the run going, but no conversation follows.
- **Author-written items.** The independent blind check and the Q1 style reference reduce this; they do not remove it.
- **Limited scope.** One subject model, three small fixtures, and only the frontend-design skill.
- **U1 is not decomposed.** It changes role and tag together, so it cannot say which of the two moved uptake.
- **The write detector is a snapshot after each tool call.** A write that is made and reverted within one Bash call
  is not seen.
- **The nudge's path list is a heuristic.** Writes through Bash, and UI files with other extensions, do not trigger
  it.
- **U2 adds friction.** It denies one write per session, which a real user pays for on every UI session, including ones
  where the skill adds nothing. This experiment does not measure that cost.
- **Part A is the owner's corpus only**, labelled per prompt without conversational context.

## Out of scope

- Changing the frontend-design skill's own description (a third-party plugin; ACS cannot ship that).
- runtime-validation uptake.
- Rendered-output quality.
- Any change to the push gate.

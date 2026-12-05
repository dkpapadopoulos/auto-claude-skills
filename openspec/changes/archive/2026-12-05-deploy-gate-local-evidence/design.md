# Design: deploy-gate evaluates opted-in local release evidence

Refs #462 (fifth slice). Owner decisions: issue comment 7408754027 (2026-12-04), section 2 and "Next slices".

## Intent

Today a repository with no hosted CI reaches release through a judgment the agent makes: the helper says `absent`, the agent looks for workflow files and asks the user, then reads a session-written verification record with field rules spelled out in prose. Nothing deterministic decides any of it, and the record does not say which commit, which gate declaration or which policy it covered.

This slice replaces that judgment with a declared policy and a deterministic check. A repository opts in with `verification.mode: local` in `.release-policy.yml` on its base branch. That makes the declared local gate an additional requirement. The helper decides from a version 2 local release record whether that requirement is met, by rules it can state and test. With slices 4 and 5 both landed, the verdict cap is lifted: a positive result reads "configured release evidence satisfied", naming the candidate and policy commits.

**Evidence consistency, not authenticity.** The record is a file the agent's shell can write. The checks establish that a record is consistent with the PR, the policy and the declared gate; they do not establish that the gate really ran. GitHub enforcement and deployment permissions remain the gates. This is said in the skill text and the result wording.

## Goals

- `verification.mode: local` is accepted, with an optional `verification.max_age_minutes`.
- `scripts/verify-and-record.sh --release --policy-base <sha>` runs the gate declared in `.verify.yml` at that base commit and writes a version 2 release record bound to the candidate commit.
- `reported-checks.sh` evaluates that record deterministically in local mode and reports one `local-gate:` line with a state and reasons.
- The agent-judgment path in `skills/deploy-gate/SKILL.md` and the v1 acceptance rules (also referenced from `skills/project-verification/SKILL.md`) are removed.
- `absent` is retired: nothing reported and nothing required reads `unconfigured`.
- The cap "release readiness unverified" is replaced by "configured release evidence satisfied" for a passed result.

## Non-goals

- Repositories without pull requests (still `pr_required`).
- Proving the gate ran (authenticity), signing records, or any server-side attestation.
- Statuses on the test merge commit, event eligibility, latest-suite-per-workflow: still not evaluated, and the passed wording says so.
- Any change to the push gate, `hooks/lib/verdict.sh`, the per-session verdict file or `verify-receipt.sh`.

## Anti-goals (a failure even if it works)

- Local evidence ever standing in for a hosted requirement, or a hosted failure, outage or unreadable result being softened by local evidence. Local mode only adds.
- A PR able to choose its own gate: the commands run must be the base's declaration, never the PR's edited `.verify.yml`.
- Any eligibility decision left to the agent's reading of prose.
- A repository that never opted in silently getting a local path.

## Constraints

- Bash 3.2 and jq 1.6 (helper and writer). No YAML library; the parser stays the strict subset from slice 4.
- The suite in this repository takes about 15 minutes; the harness backgrounds any call over about 2 minutes, so the release run is a background run and the skill must say how to wait for it.
- The writer's existing measurement code (straddle detection, gate-gaming scope, exit-code classification) is reused, not duplicated.
- Release runs happen after the PR exists, so they never need to feed the push gate.

## Approaches considered

- **A. Version 2 fields in the per-session verdict file.** One file, but the helper would have to resolve which session wrote it, any later ordinary run on the same commit overwrites it, and the push gate's meaning (the PR's `.verify.yml`) and the release meaning (the base's) would share one record. Rejected.
- **B. Same writer, separate release record keyed by candidate commit (chosen).** `--release` reuses the writer and writes only `~/.claude/.skill-release-evidence-<candidate sha>.json`. The helper finds it from the PR head alone. The push-gate file is untouched.
- **C. A separate release writer.** Duplicates about 600 lines of edge cases already fixed in `verify-and-record.sh`. Rejected.
- **D. The helper runs the gate itself.** A 15-minute run inside deploy-gate, against harness backgrounding. Rejected.

Base-movement binding (owner chose option B of two, 2026-12-04): the record keeps the base commit it ran against, but eligibility is bound to the **configuration blobs**: `.release-policy.yml` and `.verify.yml` at today's base tip must have the same blob ids as at the recorded base. A moved base is reported, not refused. Option A (exact base commit) was rejected because any merge to the base would force a 15-minute re-run, while the tested code is the PR head either way.

## Design

### 1. Policy schema (release-policy.jq)

```yaml
version: 1
verification:
  mode: local              # hosted | local
  max_age_minutes: 60      # optional, local only; whole number 1-1440; default 60
checks:
  additional: []
```

- `mode: local` is accepted. `max_age_minutes` is allowed only with `mode: local` (with `hosted` it is a configuration error: it would read as a setting that does nothing). Out of range, not a whole number, or quoted: error.
- Output gains `max_age_minutes` (60 when omitted; null in hosted mode). The absent-file result stays hosted with no additional checks.

### 2. The writer: `verify-and-record.sh --release --policy-base <sha>`

- `--release` requires `--policy-base` (a full 40-hex SHA) and refuses `--name/--run`: explicit mode can never produce release evidence (`discovery_source` must be `verify-yml`).
- Preconditions, each a refusal (exit non-zero, nothing written, one line naming the fix):
  - the base commit exists locally (`git cat-file -e <sha>^{commit}`); otherwise "fetch the base branch";
  - `.verify.yml` at the base is a regular blob (mode 100644/100755, same test as `_gg_scope_at`) with `substrate: local` and at least one declared command;
  - `.release-policy.yml` at the base is a regular blob (the writer does not parse it; it records its blob id so the helper can bind to it);
  - HEAD resolves to a commit, and the policy base is not HEAD or a commit containing it (added after review: otherwise the gate-gaming diff from the merge base is empty and reads clean);
  - the tree is clean at start: `git status --porcelain -z --untracked-files=normal` is empty (tracked changes and untracked files that are not ignored).
- The commands are read from `git show <base>:.verify.yml` with the existing pair parser and run against the working tree (the PR head). Everything else (exit-code classification, straddle detection, gate-gaming check against the mainline merge-base) is the existing code path.
- After the run: the same status read again, untracked files included, gives `tree_clean_end`; HEAD again gives the straddle result. This is deliberately stricter than the per-session verdict, which ignores untracked files because gate commands routinely leave artifacts: the owner's rule is tracked AND non-ignored untracked files clean at start and end. A gate that leaves an unignored artifact can therefore never produce eligible evidence until that artifact is ignored; the helper's reason and the skill text say exactly that ("add these paths to .gitignore", listing `dirty_end_paths`).
- It writes only `~/.claude/.skill-release-evidence-<candidate sha>.json` (temp file then `mv`, mode as the existing verdict) and does NOT write the per-session verdict. It prints the path and a one-line summary.

Record, version 2:

```json
{"schema_version": 2, "purpose": "release", "writer": "verify-and-record.sh",
 "coverage": "full_declared_gate", "discovery_source": "verify-yml", "substrate": "local",
 "candidate_sha": "<HEAD at start>", "head_after": "<HEAD at end>",
 "policy_base_sha": "<--policy-base>",
 "verify_yml_blob": "<oid>", "release_policy_blob": "<oid>",
 "declared": ["names in base order"], "passed": [], "failed": [], "could_not_verify": [],
 "gate_gaming_status": "clean|suspect|unverified",
 "tree_clean_start": true, "tree_clean_end": true, "dirty_end_paths": [],
 "started_at": "YYYY-MM-DDTHH:MM:SSZ", "finished_at": "YYYY-MM-DDTHH:MM:SSZ"}
```

`dirty_end_paths` is bounded as `dirty_paths` is today. The record is keyed by commit only: two clones of the same repository at the same commit share it, which is correct because the binding checks below are against this PR's base, not the clone.

### 3. The helper: local mode in `reported-checks.sh`

- FILE_QUERY gains `verify: object(expression: "<tip>:.verify.yml") { __typename ... on Blob { oid } }` so both blob ids come from the pinned tip in the same read.
- After the head re-check, a TIP_QUERY reads the base branch tip again; a tip that moved is `unavailable` ("read the checks again"). Added after the owner's review of #470: the head re-check saw a retarget but not the same branch advancing, so a result could be reported under a policy the base had replaced. Lifting the cap made that matter.
- The project-local `.deploy-checklist.yml` adds checks around the helper and never replaces the CI check (same review): its old example called `gh pr checks`, which evaluates neither the release policy, missing contexts nor local evidence.
- In local mode, after the hosted classification, it evaluates `~/.claude/.skill-release-evidence-<PR head SHA>.json` and local HEAD (`git rev-parse --verify --quiet HEAD` in the working directory). Eligibility rules, all required, each failure named:
  1. the file exists and is one JSON object with `schema_version` 2, `purpose` release, `coverage` full_declared_gate, `discovery_source` verify-yml;
  2. `candidate_sha` == PR head (the SHA read at the start and re-checked at the end) == local HEAD == `head_after`. Local HEAD binds the evidence to the checkout the helper runs in: the remedy line runs the gate there, so it must be the PR head. When local HEAD differs (or the working directory is not a git checkout), the local gate is `missing` with the reason "this checkout is at <sha>, not the PR head <sha>; check out the PR head here and run again", and the `local-gate-run:` line is NOT printed, because it would run the gate on the wrong commit;
  3. `policy_base_sha` is the tip or, in this clone's history, an ancestor of it whose merge base with HEAD equals the tip's (second review: an ancestor older than the branch point puts the base's own later commits into the gate-gaming diff, so a PR could undo them unseen); missing otherwise, "fetch the base branch" only when the tip is not in the clone (a missing record base cannot be fetched and reads as not an ancestor), and `verify_yml_blob` == the tip's `.verify.yml` blob, `release_policy_blob` == the tip's policy blob; if `policy_base_sha` != tip, a line says the base moved since the run and the blobs still match;
  4. `tree_clean_start` and `tree_clean_end` are both true;
  5. `started_at` <= `finished_at` <= now, both valid UTC timestamps, and now − `finished_at` <= `max_age_minutes`;
  6. the declared set is non-empty and `passed` equals it as a set, with `failed` and `could_not_verify` empty;
  7. `gate_gaming_status` is exactly `clean`.
- Local gate states: `passed` (all rules hold); `failed` (rules 1-5 hold, and a declared command failed or gate-gaming is `suspect`: the record is valid evidence of a failure); `missing` (no record, or any of rules 1-5 fails, or the gate is incomplete: `could_not_verify` non-empty, a declared name absent from all lists, gate-gaming `unverified`); `unavailable` (the record exists but cannot be read, or local HEAD cannot be read).
  - **Correction (2026-12-05, `deploy-gate-hardening`):** as built and as specified, a local HEAD that cannot be read is `missing` ("this directory is not a git checkout"), with no run line, not `unavailable`. The sentence above is left as written; this note supersedes it.
- The local gate joins the result ordering as one more requirement: failed > unavailable > missing > pending > skipped > passed. Local mode makes the effective set non-empty, so `unconfigured` cannot occur in local mode. A hosted `failed`, `unavailable` (including any discovery failure) or `pending` is never improved by local evidence.
- The hosted half in local mode, when no hosted context is required or declared (the local-only repository this slice is for):
  - no checks reported: neutral; the local gate alone decides;
  - reported checks that all passed (some may be skipped): neutral;
  - every reported check skipped or neutral: neutral. In hosted mode this is `skipped` because nothing else ran; in local mode the local gate is the evidence that something ran, and the skipped checks are not required;
  - a reported check failed, pending, or of a type the script does not recognise: unchanged (`failed`, `pending`, `unavailable`). An unrequired check that fails still blocks, as today.
  When a hosted context IS required or declared, the hosted classification is exactly as in hosted mode and the local gate is one more requirement.
- New lines: `local-gate: <state> (record <path>, finished <ts>, base <sha>)` and, for anything but passed, `local-gate-reason: <first failing rule>`; for missing, also `local-gate-run: bash '<plugin>/scripts/verify-and-record.sh' --release --policy-base <tip>` (single-quoted, per `.claude/rules/remedy-reachability.md`), except for a wrong checkout, a tip with no `.verify.yml`, or a base this clone has not fetched. The skill waits for the record to be rewritten (its `finished_at` changes), since a stale record already exists. In hosted mode no local lines are printed.
- `absent` is retired: nothing reported and nothing required is `unconfigured` (exit 1), with a reason that also says checks may not have reported yet. Exit 2 is no longer produced. Exit codes: 0 passed, 1 failed/pending/skipped/missing/unconfigured, 3 unavailable.
- Passed reason: "configured release evidence satisfied: candidate <head sha>, policy <base> at <tip>" plus what is still not evaluated (test merge commit, event eligibility, latest suite) and "an evidence report, not deployment authorization".

### 4. Skill text

- `skills/deploy-gate/SKILL.md`: the cap paragraph becomes the new best result, "configured release evidence satisfied" (named commits; still not deployment authorization; GO is not used). The exit table drops `absent`. The "Local verification of record" paragraph and the two v1 acceptance paragraphs are replaced by: what `verification.mode: local` means, the record path, how to run the writer in the background with the printed `local-gate-run:` line and wait for the file (not the process), and re-run the helper. An `unconfigured` result tells the user how to opt in (the YAML) rather than looking for workflow files.
- `skills/project-verification/SKILL.md`: the sentences saying deploy-gate accepts the per-session verdict as local verification of record are replaced with a pointer to the release run.

### 5. Spec

`openspec/specs/pdlc-closed-loop/spec.md`: the CI requirement, the release-policy requirement and the required-contexts requirement are MODIFIED (each rewritten in full, because a MODIFIED block replaces the whole requirement: every scenario is kept or explicitly replaced); "deploy-gate accepts a fresh local verification as the verification of record" is REMOVED with a reason and replaced by an ADDED requirement for local release evidence. Written during planning, before implementation.

## Decided, and by whom

- Opt-in, additive, base-declared gate, record v2 fields, max age default 1 hour, consistency-not-authenticity, no-PR deferred, the cap replacement wording: owner (issue comment 7408754027).
- Blob binding instead of exact base commit: owner, 2026-12-04, in this session.
- Approach B (same writer, separate record keyed by candidate): my call; the user handed over the how.
- Retiring `absent`: my call, stated to the user, who said to go with my recommendations.

## Residual risk, stated rather than fixed

The commands are the base's declaration, but they run against the PR head, so the scripts they call (`bash tests/run-tests.sh`) are the PR's copies. A PR can change what the base-declared gate does. The defence is the existing gate-gaming check (deleted assertions, added skip markers) and human review of the PR; refusing every PR that touches a script the gate calls would block every PR that changes its tests. This is the owner's "evidence consistency, not authenticity" boundary, and the skill text, the spec and the passed wording say so.

## Tests and fixtures

`FILE_QUERY` gains the `verify:` field, so `tests/fixtures/deploy-gate/sha/FILE.graphql` and the six REAL `sha/<case>/file.json` responses are recaptured from GitHub with the new query, as slice 4 recaptured `policy.json`, keeping their stated provenance. Synthetic responses stay confined to the stub's generated cells. Release records in tests are written by the real writer wherever a cell can afford to run it (a one-command `.verify.yml` in a scratch repository), so the helper's reader is tested against the writer's bytes, not a hand-written record; hand-written records are used only for malformed and tampered cases.

## Left to the builder (my calls, marked)

- `max_age_minutes` as the key name and its 1-1440 range.
- Local-gate state mapping (which rule failure is `missing` vs `failed`), above.
- Age measured from `finished_at`.
- The writer refuses a dirty start rather than recording it (saves a 15-minute run that could never be eligible); a dirty end is recorded and judged by the helper.
- Release mode does not write the per-session verdict.
- Untracked files count at the end too (owner rule), with the `.gitignore` remedy.
- Local HEAD must equal the PR head, and the remedy line is withheld when it does not.
- The hosted half is neutral in local mode when nothing hosted is required, including an all-skipped head.
- The PR-copy-of-scripts risk is accepted and stated, not mechanised.
- Fixtures recaptured live, not synthesized.

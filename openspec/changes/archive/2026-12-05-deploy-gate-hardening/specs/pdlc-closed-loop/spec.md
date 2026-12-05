## MODIFIED Requirements

### Requirement: deploy-gate evaluates opted-in local release evidence

A repository MAY opt in to local release evidence with `verification.mode: local` in `.release-policy.yml` on its base branch. The opt-in MUST only add a requirement, the local gate: it MUST NOT stand in for a hosted requirement, and a hosted failure, pending check, unrecognised value or failed read (including any discovery failure) MUST NOT be improved by local evidence. Without the opt-in there is no local-evidence path.

The local gate MUST be met only by a version 2 release record that `scripts/verify-and-record.sh --release --policy-base <sha>` writes to `~/.claude/.skill-release-evidence-<candidate sha>.json`. The writer MUST run the commands that `.verify.yml` declares at the policy base commit, never the pull request's edited copy, against the working tree at HEAD, and MUST refuse, writing nothing, when the base commit is not in the clone, when the base's `.verify.yml` is not a regular file declaring `substrate: local` and at least one command, when a command name it declares contains a comma (the record carries the command lists as comma-joined text, so such a name could never be shown to pass), when the base has no `.release-policy.yml`, when HEAD does not resolve, when the policy base is HEAD or a commit that contains it (the gate-gaming diff would then be empty), when explicit `--name/--run` commands are given, or when the tree is not clean at the start (tracked changes, or untracked files that are not ignored). It MUST record the candidate SHA (HEAD at the start), HEAD at the end, the policy base SHA, the blob ids of `.verify.yml` and `.release-policy.yml` at that base, the declared command names, the passed, failed and could-not-verify names, the gate-gaming status measured against the merge base of the policy base and HEAD, whether the tree was clean at the start and at the end (with the dirty paths at the end), and the start and finish times in UTC. It MUST NOT write the per-session verification verdict.

The check MUST evaluate the record for the pull request's head SHA deterministically. The record is eligible only when all of these hold, and the check MUST name the first that fails:
1. it is exactly one JSON object with schema version 2, purpose release, coverage of the full declared gate and discovery source `verify-yml`;
2. its candidate SHA equals the pull request head read by the check, the HEAD of the checkout the check runs in, and the recorded HEAD at the end;
3. its policy base is the policy tip the check read or, as this clone's history shows, an ancestor of it whose merge base with HEAD equals the tip's (so the gate-gaming check started where today's tip would start it; an older base would include the base branch's own later commits and hide a pull request undoing them), and its `.verify.yml` and `.release-policy.yml` blob ids equal those at that tip; a base that moved since the run with the same blobs MUST be reported, not refused, and a base that is not an ancestor of the tip (for example the pull request head) MUST NOT be reported as moved;
4. the tree was clean at the start and at the end;
5. both times are valid UTC timestamps (`YYYY-MM-DDTHH:MM:SSZ`, a date that exists in the calendar, from 1970 to 9999, read without the host's time zone or C library), the start is not after the finish, the finish is not in the future, and its age does not exceed `max_age_minutes`;
6. the declared set is not empty, no declared name contains a comma, every declared command passed, and none failed or could not be verified;
7. the gate-gaming status is exactly clean.

The local gate is passed when the record is eligible; failed when rules 1 to 5 hold and a declared command failed or the gate-gaming status is suspect; missing when there is no record, rules 1 to 5 do not hold, or the gate did not complete (a command could not be verified, a declared command is in no list, or the gate-gaming status is unverified); and unavailable when the record exists but cannot be read, is not a regular file, or is larger than 64 KB, when its size or the clock cannot be read, or when the record cannot be judged. Only a record that does not parse MUST be reported as not valid JSON; each other cause MUST be named. The check MUST judge one private copy of the record, so the bytes measured, parsed and judged are the same. Whether the local gate applies MUST come from the base's release policy, never from the evaluation's output: in local mode, an evaluation that returns no state or a state other than the four above MUST make the result unavailable. The clock MUST be the system's: no environment variable may override it. The local gate MUST take its place in the overall result like any other requirement. When no hosted context is required or declared, the hosted checks are neutral in local mode unless one failed, is pending or holds an unrecognised value. When the local gate is missing for a reason a new release run can fix (no record, a stale or ineligible record), the check MUST print the writer command for the policy tip, single-quoted. It MUST NOT print that command when the checkout is not at the pull request head, because it would run the gate on the wrong commit, when the tip has no `.verify.yml`, when the base tip already contains the pull request head (the writer refuses such a base), when a command name declared in the tip's `.verify.yml` (as this clone shows it) or in the record contains a comma, whatever the record's state, or when this clone lacks the tip, whatever the record's state, in which case the reason MUST say to fetch the base branch. A record whose base this clone lacks while it has the tip is treated as not an ancestor, because fetching cannot supply it, except in a shallow clone: there, a base that is missing or not shown to be an ancestor MUST be reported as undetermined, saying the clone is shallow and to fetch more history of the base branch, and the command MUST NOT be printed. A failed ancestry query (not a negative answer) MUST also read as undetermined. The check does not repeat the writer's other preconditions, such as a dirty working tree; the writer refuses those at once, writing nothing and exiting non-zero with its own reason, and the skill MUST wait for the run's exit, not for the record file. When the tree was dirty at the end, the reason MUST list the paths and say to add them to `.gitignore`.

These checks establish that the evidence is consistent with the pull request, the policy and the declared gate, not that the gate really ran: the record is a file the agent's shell can write, and the commands run the pull request's own copies of the scripts they call. The check and the skill text MUST say so. GitHub enforcement and deployment permissions remain the gates.

#### Scenario: An eligible record passes the local gate
- **GIVEN** a base branch tip whose policy declares `verification.mode: local`, no hosted context required or declared, and a fresh eligible release record for the pull request head
- **WHEN** the deploy-gate CI check runs in a checkout at that head
- **THEN** the local gate MUST be passed and the result MUST be "configured release evidence satisfied"

#### Scenario: Local evidence does not improve a hosted failure
- **GIVEN** local mode, an eligible release record, and a reported hosted check that failed
- **WHEN** the deploy-gate CI check runs
- **THEN** the result MUST be failed

#### Scenario: A discovery failure blocks local mode
- **GIVEN** local mode and an eligible release record, and the branch rules cannot be read
- **WHEN** the deploy-gate CI check runs
- **THEN** the result MUST be unavailable, worded "required-check discovery unavailable"

#### Scenario: A gate that leaves untracked files is not eligible
- **GIVEN** a release record whose tree was not clean at the end because the gate left an untracked file that is not ignored
- **WHEN** the deploy-gate CI check runs
- **THEN** the local gate MUST be missing, listing the paths and saying to add them to `.gitignore`

#### Scenario: A moved base with the same configuration is reported, not refused
- **GIVEN** an eligible release record whose policy base is no longer the base branch tip, and the tip's `.verify.yml` and `.release-policy.yml` have the same blob ids
- **WHEN** the deploy-gate CI check runs
- **THEN** the local gate MUST be passed and the check MUST report that the base moved since the run

#### Scenario: A record whose base is not an ancestor of the tip is not eligible
- **GIVEN** a release record whose policy base is the pull request head, or another commit that is not an ancestor of the base branch tip
- **WHEN** the deploy-gate CI check runs
- **THEN** the local gate MUST be missing, naming the rule and the tip to run the release against
- **AND** the check MUST NOT report that the base moved

#### Scenario: A stale base older than the branch point is not eligible
- **GIVEN** a release record whose policy base is an ancestor of the base branch tip but older than the point where the pull request branched from it
- **WHEN** the deploy-gate CI check runs
- **THEN** the local gate MUST be missing, naming the gate-gaming start the run used and the one the tip gives
- **AND** the check MUST NOT report that the base moved

#### Scenario: The writer refuses a policy base at or after HEAD
- **GIVEN** `--policy-base` names HEAD or a commit that contains it
- **WHEN** `verify-and-record.sh --release --policy-base <sha>` runs
- **THEN** it MUST refuse and write no record

#### Scenario: A changed gate declaration on the base is not eligible
- **GIVEN** a release record whose `.verify.yml` blob differs from the one at the base branch tip
- **WHEN** the deploy-gate CI check runs
- **THEN** the local gate MUST be missing, naming the changed file

#### Scenario: A stale record is not eligible
- **GIVEN** a release record that finished longer ago than `max_age_minutes` (default 60)
- **WHEN** the deploy-gate CI check runs
- **THEN** the local gate MUST be missing, naming the age rule

#### Scenario: A checkout away from the pull request head gets no run command
- **GIVEN** local mode and a checkout whose HEAD is not the pull request head
- **WHEN** the deploy-gate CI check runs
- **THEN** the local gate MUST be missing, naming both SHAs
- **AND** the check MUST NOT print the writer command

#### Scenario: A failed declared command fails the local gate
- **GIVEN** a release record that is otherwise eligible and in which a declared command failed
- **WHEN** the deploy-gate CI check runs
- **THEN** the local gate and the result MUST be failed

#### Scenario: An unreadable record is unavailable
- **GIVEN** a release record that is not one JSON object, is a symbolic link, or is larger than 64 KB
- **WHEN** the deploy-gate CI check runs
- **THEN** the local gate MUST be unavailable and MUST NOT be passed

#### Scenario: The writer runs the base's declaration
- **GIVEN** a pull request head whose `.verify.yml` differs from the one at the policy base
- **WHEN** `verify-and-record.sh --release --policy-base <base>` runs
- **THEN** it MUST run the commands declared at the base and record them

#### Scenario: The writer refuses a dirty start
- **GIVEN** a working tree with a tracked change or an untracked file that is not ignored
- **WHEN** `verify-and-record.sh --release --policy-base <base>` runs
- **THEN** it MUST refuse and write no record

#### Scenario: Skipped hosted checks are neutral in local mode
- **GIVEN** local mode, an eligible release record, no hosted context required or declared, and every reported check skipped
- **WHEN** the deploy-gate CI check runs
- **THEN** the result MUST be "configured release evidence satisfied"

#### Scenario: An impossible date is not a valid time
- **GIVEN** a release record whose finish time is a date that does not exist, such as `2026-02-30T10:00:00Z`, `2026-13-01T10:00:00Z` or `2026-12-04T24:00:00Z`
- **WHEN** the deploy-gate CI check runs, even at a clock where the date a C library would normalise it to is fresh
- **THEN** the local gate MUST be missing, saying the times are not valid UTC timestamps
- **AND** it MUST NOT be reported as not valid JSON

#### Scenario: A summer-time zone does not move the record's times
- **GIVEN** an eligible release record and a host time zone on summer time
- **WHEN** the deploy-gate CI check runs at the record's own finish time
- **THEN** the local gate MUST be passed

#### Scenario: A clock that cannot be read is unavailable
- **GIVEN** local mode, and a clock read that fails or does not return a whole number of seconds
- **WHEN** the deploy-gate CI check runs
- **THEN** the result MUST be unavailable, saying the clock could not be read
- **AND** an environment variable MUST NOT set the clock

#### Scenario: An evaluation with no recognised state is unavailable
- **GIVEN** local mode, and a local-gate evaluation that returns no state, an unknown state, or fails
- **WHEN** the deploy-gate CI check runs
- **THEN** the result MUST be unavailable and the local gate MUST NOT be dropped or passed

#### Scenario: A comma in a declared command name
- **GIVEN** a base whose `.verify.yml` declares a command whose name contains a comma
- **WHEN** `verify-and-record.sh --release --policy-base <base>` runs, or the deploy-gate CI check judges a record that declares such a name
- **THEN** the writer MUST refuse before running the gate and write nothing
- **AND** the check MUST report the local gate missing, naming the command and saying to rename it, and MUST NOT print the writer command
- **AND** when the tip declares such a name, the check MUST NOT print the writer command for any record state, a stale record or no record included

#### Scenario: A base tip that already contains the pull request head
- **GIVEN** local mode, no eligible release record, and a base branch tip that is the pull request head or contains it
- **WHEN** the deploy-gate CI check runs
- **THEN** the local gate MUST be missing, saying the tip already contains the pull request head, and the check MUST NOT print the writer command

#### Scenario: A tip this clone lacks, with any record
- **GIVEN** a release record that fails a rule, and a base branch tip that this clone does not have
- **WHEN** the deploy-gate CI check runs
- **THEN** the reason MUST say to fetch the base branch and the check MUST NOT print the writer command

#### Scenario: A shallow clone cannot show ancestry
- **GIVEN** a shallow clone that has the base branch tip but not the release record's base
- **WHEN** the deploy-gate CI check runs
- **THEN** the local gate MUST be missing, saying the clone is shallow and to fetch more history, without claiming the base is not an ancestor
- **AND** the check MUST NOT print the writer command

#### Scenario: A printed writer command produces an eligible record
- **GIVEN** a checkout at the pull request head with no record, or with a stale record
- **WHEN** the printed writer command is run as printed and the check runs again
- **THEN** the writer MUST exit 0 and the local gate MUST be passed

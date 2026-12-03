#!/bin/bash
# reported-checks.sh — classify the checks GitHub has REPORTED on a pull
# request's head commit, for deploy-gate (#462, first slice).
#
# Reads ONE `gh pr view --json number,headRefOid,statusCheckRollup` response, so
# the head SHA and the checks describe the same moment. It never consults
# `gh run list` or any other repository-wide run: the newest run in a repository
# can belong to another branch or commit and says nothing about this PR. The
# previous inline check fell back to exactly that, and printed "success" for a
# failed, pending, absent or unreadable PR result whenever such a run was green.
#
# `gh pr view`, not `gh pr checks --json`: measured on gh 2.106.0, the latter
# exits 0 when a check has FAILED, and exits 1 with empty stdout both for "no
# checks reported" and for a failed query, so absence could be told from an
# outage only by matching gh's error wording. `gh pr view` returns an empty
# array for absence, and any non-zero exit is a failed query.
#
# SCOPE, stated rather than implied: this is the state of the checks REPORTED on
# the PR's head commit. It does not know which checks are required, so a
# required check that never reported is invisible here, and it does not read
# statuses on the test merge commit. A pass means "reported PR checks passed",
# never "ready to release".
#
# Usage: reported-checks.sh [<pr-number>]   (no argument: the current branch's PR)
#
# Exit status (stdout always starts with `result: <word>`):
#   0  passed       at least one reported check succeeded and none blocks;
#                   skipped and neutral ones are listed by name and do not block
#   1  failed       at least one check failed, was cancelled or timed out
#      pending      none failed and at least one has not finished
#      skipped      every reported check was skipped or neutral: nothing ran.
#                   CI is configured, so this is not `absent` and never opens
#                   the local-evidence path
#   2  absent       the PR has no reported checks
#   3  unavailable  could not determine: gh or jq missing, a bad argument, the
#                   query failed (auth, network, rate limit, no PR for this
#                   branch), or the response was unreadable or held a value this
#                   script does not recognise
# Then `pr:`, `head:`, `surface:`, one `check: <outcome> <kind> <name>` line per
# reported check, and `reason:` when there is one.
#
# More than 100 checks is `unavailable`. gh reads the first 100 in the same
# request as the head SHA, but fetches each further page by PR ID from the
# PR's NEWEST commit (`commits(last: 1)` in gh v2.106.0 preloadPrChecks), so
# a push during pagination can mix checks from two commits under one head.
# Reading the rollup by commit SHA is part of the full policy (#462).
#
# Duplicate check names are counted separately, never merged. gh's own
# `gh pr checks` keeps the newest entry per name, workflow and event, so the
# rollup can repeat a name; but its JSON carries no event, so merging by name and
# workflow here could hide a failed push run behind a passing pull_request run.
# Counting each entry can only over-block (an old failure next to a newer
# success), never pass a failure. Across 120 PRs in three repositories
# (2026-12-03) no rollup repeated a name.
#
# Bash 3.2.

_unavailable() {
    printf 'result: unavailable\n'
    printf 'reason: %s\n' "$1"
    exit 3
}

# A PR reference is a bare decimal number or nothing. Anything else could carry
# a flag (--repo) into the gh call.
PR=""
case $# in
    0) ;;
    1) case "$1" in
           [1-9]|[1-9][0-9]|[1-9][0-9][0-9]|[1-9][0-9][0-9][0-9]|[1-9][0-9][0-9][0-9][0-9]|[1-9][0-9][0-9][0-9][0-9][0-9]|[1-9][0-9][0-9][0-9][0-9][0-9][0-9]) PR="$1" ;;
           *) _unavailable "the argument must be a pull request number" ;;
       esac ;;
    *) _unavailable "takes at most one argument, a pull request number" ;;
esac

command -v gh >/dev/null 2>&1 || _unavailable "gh is not installed or not on PATH"
command -v jq >/dev/null 2>&1 || _unavailable "jq is not installed or not on PATH"

# One definition of what is stripped before anything gh returned is printed:
# control characters (C0, DEL, C1), Unicode line and paragraph separators,
# bidirectional marks and isolates, zero-width characters and the BOM. None can
# then forge a line or reorder one a person reads. Written as \u escapes:
# literal invisible characters would not survive an editor or a formatter.
JQ_STRIP='def strip: gsub("[[:cntrl:]\u0080-\u009f\u061c\u200b-\u200f\u2028-\u202e\u2066-\u2069\ufeff]"; "");'

ERRF="$(mktemp "${TMPDIR:-/tmp}/reported-checks.XXXXXX")" || _unavailable "could not create a temporary file"
trap 'rm -f "$ERRF"' EXIT

if [ -n "$PR" ]; then
    RESP="$(gh pr view "$PR" --json number,headRefOid,statusCheckRollup < /dev/null 2>"$ERRF")"
else
    RESP="$(gh pr view --json number,headRefOid,statusCheckRollup < /dev/null 2>"$ERRF")"
fi
GH_RC=$?
if [ "$GH_RC" -ne 0 ]; then
    # gh's stderr can carry a branch name or server text: strip it like a check name.
    MSG="$(head -1 "$ERRF" | jq -Rr "${JQ_STRIP} strip | .[0:200]" 2>/dev/null)"
    _unavailable "gh pr view exited ${GH_RC}: ${MSG:-no message}"
fi

# Everything below is one jq program: validate the response, classify each entry,
# aggregate. Check names are text anyone with a workflow file can choose, so
# before printing, `strip` (defined above, shared with the `reason:` line)
# removes them and `clean` caps their length. `-s` with a length check:
# unslurped, several concatenated documents would each print a report and the
# first would decide the exit status.
REPORT="$(printf '%s' "$RESP" | jq -rs "${JQ_STRIP}"'
  def clean: if type == "string" then strip | .[0:120] else "" end;
  def oneof($xs): . as $v | any($xs[]; . == $v);
  def outcome:
    if .__typename == "CheckRun" then
      if .status == "COMPLETED" then
        (.conclusion // "") as $c
        | if $c == "SUCCESS" then "passed"
          elif $c == "SKIPPED" then "skipped"
          elif $c == "NEUTRAL" then "neutral"
          elif ($c | oneof(["FAILURE","CANCELLED","TIMED_OUT","ACTION_REQUIRED","STARTUP_FAILURE","STALE"])) then "failed"
          else "unrecognised" end
      elif (.status // "" | oneof(["QUEUED","IN_PROGRESS","WAITING","PENDING","REQUESTED"])) then "pending"
      else "unrecognised" end
    elif .__typename == "StatusContext" then
      (.state // "") as $s
      | if $s == "SUCCESS" then "passed"
        elif ($s | oneof(["PENDING","EXPECTED"])) then "pending"
        elif ($s | oneof(["FAILURE","ERROR"])) then "failed"
        else "unrecognised" end
    else "unrecognised" end;
  def kind: if (.__typename | type) == "string" then (.__typename | clean) else "unknown" end;
  def check_name:
    if .__typename == "StatusContext" then (.context | clean)
    else ((.workflowName | clean) as $w | (.name | clean) as $n
          | if $w != "" then "\($w) / \($n)" else $n end) end;

  if length != 1 then error("not exactly one document") else .[0] end
  | if type != "object" then error("not an object") else . end
  | if ((.headRefOid | type) == "string" and (.headRefOid | test("\\A[0-9a-f]{40}\\z")))
       and ((.number | type) == "number")
       and ((.statusCheckRollup | type) == "array")
    then . else error("missing fields") end
  | [.statusCheckRollup[] | {o: outcome, k: kind, l: check_name}] as $checks
  | ($checks | map(.o)) as $os
  | (($checks | length) > 100) as $paged
  | (if ($checks | length) == 0 then "absent"
     elif $paged then "unavailable"
     elif ($os | index("failed")) then "failed"
     elif ($os | index("unrecognised")) then "unavailable"
     elif ($os | index("pending")) then "pending"
     elif ($os | index("passed")) then "passed"
     else "skipped" end) as $result
  | "result: \($result)",
    "pr: \(.number)",
    "head: \(.headRefOid)",
    "surface: checks reported on the head commit of PR #\(.number); required checks that never reported and statuses on the test merge commit are not evaluated",
    ($checks[] | "check: \(.o) \(.k) \(.l)"),
    (if $result == "passed" then "reason: reported PR checks passed (this is not release readiness)"
     elif $result == "absent" then "reason: no checks are reported on this PR; absent is not green"
     elif $result == "skipped" then "reason: every reported check was skipped or neutral, so nothing ran on this PR"
     elif $paged then "reason: more than 100 checks are reported; gh reads every page after the first from the newest commit of the PR, so they may not belong to the head above"
     elif $result == "unavailable" then "reason: a reported check has a type or value this script does not recognise"
     else empty end)
' 2>/dev/null)" || _unavailable "the gh response was not a pull request with a head SHA and a check list"
[ -n "$REPORT" ] || _unavailable "the gh response could not be read"

printf '%s\n' "$REPORT"
case "$(printf '%s\n' "$REPORT" | head -1)" in
    "result: passed")      exit 0 ;;
    "result: failed"|"result: pending"|"result: skipped") exit 1 ;;
    "result: absent")      exit 2 ;;
    *)                     exit 3 ;;
esac

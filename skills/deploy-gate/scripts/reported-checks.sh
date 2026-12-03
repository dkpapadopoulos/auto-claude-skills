#!/bin/bash
# reported-checks.sh — classify the checks GitHub has REPORTED on a pull
# request's head commit, for deploy-gate (#462).
#
# How it reads:
#   1. `gh pr view [<n>] --json number,headRefOid,url` resolves the pull request
#      once. The host, owner, repository and number are taken from its URL and
#      used for every later call, so nothing re-resolves through the current
#      branch or the default repository, and a GitHub Enterprise host is kept.
#   2. `gh api graphql` reads repository.object(oid: <head SHA>) ->
#      Commit.statusCheckRollup.contexts, 100 per page, EVERY page by that SHA.
#      `gh pr view --json statusCheckRollup` (the first slice, #464) was not
#      enough: gh v2.106.0 fetches pages after the first by PR ID from whatever is
#      the PR's newest commit at that moment (preloadPrChecks, commits(last: 1)),
#      so a push during the read could mix commits, and an empty later page made
#      a partial read of exactly 100 checks look complete.
#   3. Every page is validated and any inconsistency is `unavailable`: GraphQL
#      errors, no data or no object (an all-zeros SHA returned {"data":null}
#      and an unknown SHA an object of null, both with exit 0), an object that
#      is not the head commit, a check list that exists but holds no checks, a count that changes between pages or
#      differs from what was collected, a repeated node ID or cursor, a malformed
#      cursor, or an empty page after one that advertised more. At most 20 pages.
#   4. The PR head is read again through the same identity; if it moved, the
#      result is `unavailable`.
#
# What this guarantees: every page was read from the one commit printed as
# `head:`, and the pages were consistent with each other. What it does NOT: it is
# not an atomic snapshot (a check run can change state during the read, and the
# count can stay the same while membership changes), and the head can move right
# after the re-check. A release has to bind itself to the printed SHA on its own.
#
# It never consults `gh run list` or any other repository-wide run: the newest
# run in a repository can belong to another branch or commit. An earlier inline
# check fell back to exactly that, and printed "success" for a failed, pending,
# absent or unreadable PR result whenever such a run was green.
#
# SCOPE, stated rather than implied: the checks REPORTED on the PR's head commit.
# It does not know which checks are required, so a required check that never
# reported is invisible here, and it does not read statuses on the test merge
# commit. A pass means "reported PR checks passed", never "ready to release".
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
#   2  absent       the head commit has no reported checks
#   3  unavailable  could not determine: gh or jq missing, a bad argument, a
#                   failed query (auth, network, rate limit, no PR for this
#                   branch), a commit that could not be read, inconsistent pages,
#                   a head that moved during the read, more than 2,000 checks, or
#                   a value this script does not recognise
# Then `pr:`, `head:`, `surface:`, one `check: <outcome> <kind> <name>` line per
# reported check, and `reason:` when there is one.
#
# Check NAMES may repeat and are counted separately, never merged: a check run
# and a commit status with the same name are both required when that name is
# (GitHub's required-check documentation), and merging by name could hide a
# failure behind a pass. Node IDs, by contrast, must be unique; a repeated ID is
# an inconsistent read and `unavailable`.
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

# The query, also kept in tests/fixtures/deploy-gate/sha/QUERY.graphql, which the
# real fixtures were captured with; a test fails if the two differ.
QUERY='query($owner:String!,$name:String!,$oid:GitObjectID!,$after:String){
  repository(owner:$owner,name:$name){
    object(oid:$oid){
      __typename
      ... on Commit{
        oid
        statusCheckRollup{
          contexts(first:100,after:$after){
            totalCount
            pageInfo{hasNextPage endCursor}
            nodes{
              __typename
              ... on CheckRun{id name status conclusion checkSuite{workflowRun{workflow{name}}}}
              ... on StatusContext{id context state}
            }
          }
        }
      }
    }
  }
}
'

MAX_PAGES=20

TMPD="$(mktemp -d "${TMPDIR:-/tmp}/reported-checks.XXXXXX")" || _unavailable "could not create a temporary directory"
trap 'rm -rf "$TMPD"' EXIT
ERRF="${TMPD}/stderr"

# gh's stderr can carry a branch name or server text: strip it like a check name.
_gh_reason() {
    head -1 "$ERRF" 2>/dev/null | jq -Rr "${JQ_STRIP} strip | .[0:200]" 2>/dev/null
}

# --- 1. resolve the pull request once ----------------------------------------
if [ -n "$PR" ]; then
    gh pr view "$PR" --json number,headRefOid,url < /dev/null > "${TMPD}/prview.json" 2>"$ERRF"
else
    gh pr view --json number,headRefOid,url < /dev/null > "${TMPD}/prview.json" 2>"$ERRF"
fi
GH_RC=$?
if [ "$GH_RC" -ne 0 ]; then
    MSG="$(_gh_reason)"
    _unavailable "gh pr view exited ${GH_RC}: ${MSG:-no message}"
fi

# host owner name number sha, space-separated; every field is validated, so none
# holds a space. Empty when anything does not fit. A host with a port is not
# accepted: `gh api --hostname` rejects any `:` (gh v2.106.0), so such a read
# could never succeed.
IDENT="$(jq -rs '
  if length != 1 then empty else .[0] end
  | select(type == "object")
  | select((.number | type) == "number" and .number >= 1 and .number == (.number | floor))
  | select((.headRefOid | type) == "string" and (.headRefOid | test("\\A[0-9a-f]{40}\\z")))
  | select((.url | type) == "string")
  | . as $pr
  | ($pr.url | capture("\\Ahttps://(?<host>[A-Za-z0-9.-]+)/(?<owner>[A-Za-z0-9._-]+)/(?<name>[A-Za-z0-9._-]+)/pull/(?<num>[0-9]{1,10})\\z")) as $u
  | select(($u.num | tonumber) == $pr.number)
  | [$u.host, $u.owner, $u.name, ($pr.number | tostring), $pr.headRefOid] | join(" ")
' "${TMPD}/prview.json" 2>/dev/null)"
[ -n "$IDENT" ] || _unavailable "gh pr view did not return a pull request with a head SHA and a matching URL"
read -r HOST OWNER NAME NUM SHA <<EOF
$IDENT
EOF

# --- 2. read every page by the head SHA ----------------------------------------
PAGE=0
CURSOR=""
SEEN=" "
TOTAL=""
ABSENT=false
while :; do
    PAGE=$((PAGE + 1))
    F="${TMPD}/page-$(printf '%02d' "$PAGE").json"
    if [ -z "$CURSOR" ]; then
        gh api graphql --hostname "$HOST" -f owner="$OWNER" -f name="$NAME" -f oid="$SHA" \
            -f query="$QUERY" < /dev/null > "$F" 2>"$ERRF"
    else
        gh api graphql --hostname "$HOST" -f owner="$OWNER" -f name="$NAME" -f oid="$SHA" \
            -f after="$CURSOR" -f query="$QUERY" < /dev/null > "$F" 2>"$ERRF"
    fi
    GH_RC=$?
    if [ "$GH_RC" -ne 0 ]; then
        MSG="$(_gh_reason)"
        _unavailable "gh api graphql exited ${GH_RC} on page ${PAGE}: ${MSG:-no message}"
    fi

    # One line: "bad <why>", "absent", "more <total> <count> <cursor>" or
    # "last <total> <count>". A failure is carried as an object until printed, so
    # a page whose JSON is itself a string can never pass for a verdict.
    V="$(jq -rs --arg sha "$SHA" '
      def intish: type == "number" and . >= 0 and . == floor;
      (if length != 1 then {bad: "the response was not exactly one JSON document"} else {doc: .[0]} end)
      | if .bad then "bad \(.bad)" else .doc
        | if type != "object" then "bad the response was not a JSON object"
          elif ((.errors // []) | length) > 0 then "bad the response carried GraphQL errors"
          elif .data == null then "bad no data came back (unknown commit, or no access to it)"
          elif (.data | type) != "object" or .data.repository == null then "bad the repository could not be read"
          elif .data.repository.object == null then "bad the commit was not found"
          elif .data.repository.object.__typename != "Commit" then "bad the object for the head SHA is not a commit"
          elif .data.repository.object.oid != $sha then "bad the commit returned is not the head SHA"
          elif .data.repository.object.statusCheckRollup == null then "absent"
          else .data.repository.object.statusCheckRollup.contexts as $c
            | if ($c | type) != "object" then "bad the check list is missing"
              elif ($c.totalCount | intish | not) then "bad the check count is missing"
              elif ($c.nodes | type) != "array" then "bad the check list is not a list"
              elif $c.totalCount == 0 and ($c.nodes | length) == 0 then "bad a check list exists but holds no checks yet; run again once they report"
              elif ($c.pageInfo | type) != "object" or ($c.pageInfo.hasNextPage | type) != "boolean" then "bad the page information is missing"
              elif $c.pageInfo.hasNextPage then
                (if ($c.pageInfo.endCursor | type) != "string" then "bad the next-page cursor is missing"
                 elif ($c.pageInfo.endCursor | test("\\A[A-Za-z0-9+/=_-]{1,200}\\z") | not) then "bad the next-page cursor is malformed"
                 elif ($c.nodes | length) == 0 then "bad a page advertised more checks but held none"
                 else "more \($c.totalCount) \($c.nodes | length) \($c.pageInfo.endCursor)" end)
              else "last \($c.totalCount) \($c.nodes | length)" end
          end
        end
    ' "$F" 2>/dev/null)"
    case "$V" in
        "bad "*) _unavailable "page ${PAGE}: ${V#bad }" ;;
        absent)
            if [ "$PAGE" -eq 1 ]; then ABSENT=true; break; fi
            _unavailable "page ${PAGE}: the check list disappeared after page 1" ;;
        "more "*|"last "*) ;;
        *) _unavailable "page ${PAGE} could not be read" ;;
    esac
    read -r KIND PTOTAL PCOUNT PCURSOR <<EOF
$V
EOF
    if [ -z "$TOTAL" ]; then
        TOTAL="$PTOTAL"
    elif [ "$PTOTAL" != "$TOTAL" ]; then
        _unavailable "page ${PAGE}: the check count changed from ${TOTAL} to ${PTOTAL} during the read"
    fi
    if [ "$PAGE" -gt 1 ] && [ "$PCOUNT" = "0" ]; then
        _unavailable "page ${PAGE} came back empty after page $((PAGE - 1)) advertised more"
    fi
    [ "$KIND" = "more" ] || break
    if [ "$PAGE" -ge "$MAX_PAGES" ]; then
        _unavailable "GitHub reports ${TOTAL} checks, more than 2,000; reading stopped after ${MAX_PAGES} pages"
    fi
    case "$SEEN" in
        *" ${PCURSOR} "*) _unavailable "page ${PAGE} repeated an earlier cursor" ;;
    esac
    SEEN="${SEEN}${PCURSOR} "
    CURSOR="$PCURSOR"
done

# --- 3. the head, read again through the same identity ---------------------------
gh pr view "$NUM" --repo "${HOST}/${OWNER}/${NAME}" --json headRefOid < /dev/null > "${TMPD}/prview2.json" 2>"$ERRF"
GH_RC=$?
if [ "$GH_RC" -ne 0 ]; then
    MSG="$(_gh_reason)"
    _unavailable "the PR head could not be read again: gh pr view exited ${GH_RC}: ${MSG:-no message}"
fi
NOW="$(jq -rs 'if length == 1 and (.[0] | type) == "object" and (.[0].headRefOid | type) == "string"
                  and (.[0].headRefOid | test("\\A[0-9a-f]{40}\\z")) then .[0].headRefOid else empty end' \
        "${TMPD}/prview2.json" 2>/dev/null)"
[ -n "$NOW" ] || _unavailable "the PR head could not be read again"
[ "$NOW" = "$SHA" ] || _unavailable "the PR head moved during the read: ${SHA} -> ${NOW}; read the checks again for the new head"

# --- 4. classify -------------------------------------------------------------------
# Check names are text anyone with a workflow file can choose, so before printing,
# `strip` (defined above, shared with the `reason:` line) removes them and `clean`
# caps their length.
REPORT="$(jq -rs --arg sha "$SHA" --arg num "$NUM" --arg pages "$PAGE" --arg absent "$ABSENT" --arg total "${TOTAL:-0}" "${JQ_STRIP}"'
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
    else (((.checkSuite | objects | .workflowRun | objects | .workflow | objects | .name) // "") | clean) as $w
         | (.name | clean) as $n
         | if $w != "" then "\($w) / \($n)" else $n end end;

  [.[] | (.data.repository.object.statusCheckRollup.contexts.nodes // [])[]] as $nodes
  | ($nodes | map(.id)) as $ids
  | (if ($ids | all(type == "string" and length > 0)) | not then "a reported check has no node ID"
     elif ($ids | unique | length) != ($ids | length) then "a node ID appeared twice across pages"
     elif $absent != "true" and ($nodes | length) != ($total | tonumber) then "collected \($nodes | length) checks but GitHub reported \($total)"
     else "" end) as $inconsistent
  | [$nodes[] | {o: outcome, k: kind, l: check_name}] as $checks
  | ($checks | map(.o)) as $os
  | (if $inconsistent != "" then "unavailable"
     elif ($checks | length) == 0 then "absent"
     elif ($os | index("failed")) then "failed"
     elif ($os | index("unrecognised")) then "unavailable"
     elif ($os | index("pending")) then "pending"
     elif ($os | index("passed")) then "passed"
     else "skipped" end) as $result
  | "result: \($result)",
    "pr: \($num)",
    "head: \($sha)",
    "surface: checks reported for commit \($sha) of PR #\($num), read page by page by that commit SHA (\($pages) page(s)); not an atomic snapshot; required checks that never reported and statuses on the test merge commit are not evaluated",
    (if $inconsistent != "" then empty else ($checks[] | "check: \(.o) \(.k) \(.l)") end),
    (if $inconsistent != "" then "reason: the pages were inconsistent: \($inconsistent)"
     elif $result == "passed" then "reason: reported PR checks passed (this is not release readiness)"
     elif $result == "absent" then "reason: no checks are reported on this commit; absent is not green"
     elif $result == "skipped" then "reason: every reported check was skipped or neutral, so nothing ran on this commit"
     elif $result == "unavailable" then "reason: a reported check has a type or value this script does not recognise"
     else empty end)
' "${TMPD}"/page-*.json 2>/dev/null)" || _unavailable "the checks could not be classified"
[ -n "$REPORT" ] || _unavailable "the checks could not be classified"

printf '%s\n' "$REPORT"
case "$(printf '%s\n' "$REPORT" | head -1)" in
    "result: passed")      exit 0 ;;
    "result: failed"|"result: pending"|"result: skipped") exit 1 ;;
    "result: absent")      exit 2 ;;
    *)                     exit 3 ;;
esac

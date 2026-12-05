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
#   4. Required contexts for the base branch are discovered (third slice):
#      rulesets from `repos/O/R/rules/branches/<base>` (every page; all applicable
#      active rules, organization rules included), and classic protection from the
#      base ref: the full rule with its app constraints when the viewer can read
#      it (branchProtectionRule), otherwise only the context names the viewer is
#      shown (refUpdateRule). refUpdateRule does not reflect rulesets (measured on
#      next.js, docs, TypeScript and uv), so both are read. The rules endpoint
#      returns no rules, not an error, for a branch that does not exist, so the
#      GraphQL ref also confirms the base exists.
#   5. The repository release policy (fourth slice): `.release-policy.yml` at the
#      base branch TIP, pinned to the tip commit the base ref returned in step 4,
#      read with FILE_QUERY together with the head's copy (by blob id only). It is
#      never read from the PR head or the merge base, so a PR cannot change the
#      policy it is judged by; a head copy that differs is reported, not applied.
#      A missing file means hosted verification and no additional checks. The
#      file is parsed by release-policy.jq (next to this script) in a strict,
#      documented YAML subset; anything else is a configuration error.
#   6. The PR head and base are read again through the same identity; if either
#      moved, the result is `unavailable`.
#
# The requirements are the union of the contexts discovered in step 4 and those
# the release policy declares, one per distinct (context, source) pair, so a
# declaration never weakens or replaces a pin GitHub imposes. When no context is
# discovered or declared, a result that would otherwise be `passed` is
# `unconfigured`: an empty set never passes, and neither does a required-workflow
# or code-scanning rule alone, which is reported but not evaluated.
#
# Each required context keeps its source constraint: any source, one app, or
# unknown (a classic context known only by name, which is NOT any source). Check
# runs match by exact name, commit statuses by context without case. For an
# app-pinned context only that app's check runs count; a commit status, or a run
# with no app, cannot be attributed and is `source-unverified`; a run from another
# app is `source-mismatch`. A context known only by name is matched by name and
# its source is NOT checked: passing evidence for it is `passed-by-name` (owner
# decision 2026-12-04: a strict rule would fail every classic-protected repository
# for viewers without admin rights). Per context the head evidence is passed
# (success, skipped or neutral), passed-by-name, failed, pending, missing,
# source-mismatch, source-unverified or unknown. It is HEAD EVIDENCE, not "GitHub would accept it":
# event eligibility, the latest suite per workflow and test-merge-commit evidence
# are not modelled. Merge-queue and required-workflow rules are reported as present
# and not evaluated; a required-workflow or code-scanning rule means checks are
# expected, so a head with no checks is then `missing`, never `absent`.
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
# SCOPE, stated rather than implied: the checks REPORTED on the PR's head commit,
# and the head evidence for each required context discovered for the base branch.
# It does not reproduce how GitHub itself evaluates required checks, and it does
# not read statuses on the test merge commit. A pass means "reported PR checks
# passed", never "ready to release".
#
# Needs a gh whose `api` supports `--paginate --slurp`, and a GitHub that serves
# `repos/O/R/rules/branches/<branch>`; without either, every run is `unavailable`.
#
# Usage: reported-checks.sh [<pr-number>]   (no argument: the current branch's PR)
#
# Exit status (stdout always starts with `result: <word>`):
#   0  passed       at least one reported check succeeded and none blocks, and
#                   a context is required or declared, and every required
#                   context has passing head evidence; skipped and
#                   neutral ones are listed by name and do not block. A context
#                   known only by name (source unknown) passes as
#                   `passed-by-name`: its source is not checked
#   1  failed       at least one check failed, was cancelled or timed out
#      pending      none failed and at least one has not finished
#      skipped      every reported check was skipped or neutral: nothing ran
#      missing      a required context has no eligible evidence on the head
#                   commit (also: only another app reported it); a missing
#                   context is not hidden by unrelated running checks
#      unconfigured the result would be passed, but no context is required or
#                   declared: no release-check policy is configured that this
#                   viewer can see (a required-workflow or code-scanning rule
#                   alone is not evaluated, so it cannot make a pass either);
#                   also when no checks are reported and nothing is required
#                   (they may not have reported yet). Exit 2 (`absent`) was
#                   retired in the fifth slice
#   3  unavailable  could not determine: gh or jq missing, a bad argument, a
#                   failed query (auth, network, rate limit), no PR for this
#                   branch (reason `pr_required`), a commit that could not be
#                   read, inconsistent pages, a head or base that moved during
#                   the read, more than 2,000 checks, a base branch, rules or
#                   release policy that could not be read ("required-check
#                   discovery unavailable"), an invalid release policy ("release
#                   policy invalid"), a required context that cannot be
#                   attributed to its app, or a value this script does not
#                   recognise
# Then `pr:`, `head:`, `base:`, `surface:`, one `check: <outcome> <kind> <name>`
# line per reported check, `policy:` (sources read and how much was visible),
# `release-policy:` (the base tip SHA and what the file declares), a
# `release-policy-change:` line when the PR's copy differs, one
# `required: <evidence> <context> (<source>; via <sources>)` line per required
# context, `required-head:` (a summary), and `reason:` when there is one.
# Headline order: failed, unavailable, missing, then (when nothing is required)
# unconfigured, then pending, skipped, passed.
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
              ... on CheckRun{id name status conclusion checkSuite{app{databaseId} workflowRun{workflow{name}}}}
              ... on StatusContext{id context state}
            }
          }
        }
      }
    }
  }
}
'

# The final base-tip re-read, also kept in tests/fixtures/deploy-gate/sha/TIP.graphql.
TIP_QUERY='query($owner:String!,$name:String!,$tipref:String!){
  repository(owner:$owner,name:$name){
    ref(qualifiedName:$tipref){name target{__typename oid}}
  }
}
'

# The base-ref policy query, also kept in tests/fixtures/deploy-gate/sha/POLICY.graphql.
POLICY_QUERY='query($owner:String!,$name:String!,$ref:String!){
  repository(owner:$owner,name:$name){
    ref(qualifiedName:$ref){
      name
      target{__typename oid}
      refUpdateRule{requiredStatusCheckContexts}
      branchProtectionRule{requiresStatusChecks requiredStatusChecks{context app{databaseId}}}
    }
  }
}
'

# The release-policy file query, also kept in tests/fixtures/deploy-gate/sha/FILE.graphql.
# `commit` confirms the tip; `base` is the file at the tip; `head` is the PR copy
# (its blob id only, for the change report). Repository.object(expression:) is
# used rather than Commit.file(path:), which older GitHub Enterprise Servers may
# not serve; a symbolic link therefore reads as its link text and is refused by
# the parser.
FILE_QUERY='query($owner:String!,$name:String!,$oid:GitObjectID!,$at:String!,$pr:String!,$vy:String!){
  repository(owner:$owner,name:$name){
    commit:object(oid:$oid){__typename oid}
    base:object(expression:$at){__typename ... on Blob{oid byteSize isBinary isTruncated text}}
    head:object(expression:$pr){__typename oid}
    verify:object(expression:$vy){__typename ... on Blob{oid}}
  }
}
'

MAX_PAGES=20

# The parser lives next to this script. Locate it from the script's own path and
# nothing else: under zsh ${BASH_SOURCE[0]} is empty and dirname "" would be the
# current directory, where a checkout could plant its own parser. $0 is the path
# the shell opened and cannot come from the environment, so it wins when it holds
# a slash; BASH_SOURCE (which bash 3.2 does import from the environment) is used
# only for a bare name, where bash found the script on PATH. A bare name that
# remains means the current directory really holds this script.
case "$0" in
    */*) _SELF="$0" ;;
    *)   _SELF="${BASH_SOURCE:-$0}" ;;
esac
case "$_SELF" in
    */reported-checks.sh) RP_JQ="${_SELF%/*}/release-policy.jq" ;;
    reported-checks.sh)   RP_JQ="./release-policy.jq" ;;
    *) _unavailable "could not locate this script to find release-policy.jq; run it as: bash <path>/reported-checks.sh" ;;
esac
[ -r "$RP_JQ" ] || _unavailable "release-policy.jq is missing next to this script; reinstall the plugin"
LG_JQ="${RP_JQ%release-policy.jq}local-gate.jq"

TMPD="$(mktemp -d "${TMPDIR:-/tmp}/reported-checks.XXXXXX")" || _unavailable "could not create a temporary directory"
trap 'rm -rf "$TMPD"' EXIT
ERRF="${TMPD}/stderr"

# gh's stderr can carry a branch name or server text: strip it like a check name.
_gh_reason() {
    head -1 "$ERRF" 2>/dev/null | jq -Rr "${JQ_STRIP} strip | .[0:200]" 2>/dev/null
}

# --- 1. resolve the pull request once ----------------------------------------
if [ -n "$PR" ]; then
    gh pr view "$PR" --json number,headRefOid,url,baseRefName < /dev/null > "${TMPD}/prview.json" 2>"$ERRF"
else
    gh pr view --json number,headRefOid,url,baseRefName < /dev/null > "${TMPD}/prview.json" 2>"$ERRF"
fi
GH_RC=$?
if [ "$GH_RC" -ne 0 ]; then
    MSG="$(_gh_reason)"
    # Only gh's own "no pull requests found" for the current branch is pr_required;
    # an outage, or a named PR that cannot be read, keeps the plain reason.
    if [ -z "$PR" ] && grep -q 'no pull requests found' "$ERRF" 2>/dev/null; then
        _unavailable "pr_required: this branch has no pull request; release evidence is read through a pull request, and repositories that release without one are not served yet (gh: ${MSG:-no message})"
    fi
    _unavailable "gh pr view exited ${GH_RC}: ${MSG:-no message}"
fi

# host owner name number sha base, space-separated; every field is validated, so
# none holds a space (a git branch name cannot hold one either). Empty when anything does not fit. A host with a port is not
# accepted: `gh api --hostname` rejects any `:` (gh v2.106.0), so such a read
# could never succeed.
IDENT="$(jq -rs '
  if length != 1 then empty else .[0] end
  | select(type == "object")
  | select((.number | type) == "number" and .number >= 1 and .number == (.number | floor))
  | select((.headRefOid | type) == "string" and (.headRefOid | test("\\A[0-9a-f]{40}\\z")))
  | select((.url | type) == "string")
  | select((.baseRefName | type) == "string" and (.baseRefName | test("\\A[^[:cntrl:] ~^:?*\\[\\\\-][^[:cntrl:] ~^:?*\\[\\\\]{0,254}\\z")))
  | . as $pr
  | ($pr.url | capture("\\Ahttps://(?<host>[A-Za-z0-9.-]+)/(?<owner>[A-Za-z0-9._-]+)/(?<name>[A-Za-z0-9._-]+)/pull/(?<num>[0-9]{1,10})\\z")) as $u
  | select(($u.num | tonumber) == $pr.number)
  | [$u.host, $u.owner, $u.name, ($pr.number | tostring), $pr.headRefOid, $pr.baseRefName] | join(" ")
' "${TMPD}/prview.json" 2>/dev/null)"
[ -n "$IDENT" ] || _unavailable "gh pr view did not return a pull request with a head SHA, a base branch and a matching URL"
read -r HOST OWNER NAME NUM SHA BASE <<EOF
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

# --- 3. the base branch: classic protection and its tip, through its ref ----------
DISC="required-check discovery unavailable"
gh api graphql --hostname "$HOST" -f owner="$OWNER" -f name="$NAME" -f ref="refs/heads/${BASE}" \
    -f query="$POLICY_QUERY" < /dev/null > "${TMPD}/policy.json" 2>"$ERRF"
GH_RC=$?
if [ "$GH_RC" -ne 0 ]; then
    MSG="$(_gh_reason)"
    _unavailable "${DISC}: the base branch policy could not be read: gh api graphql exited ${GH_RC}: ${MSG:-no message}"
fi
V="$(jq -rs --arg base "$BASE" "${JQ_STRIP}"'
  def ctxs: type == "array" and all(.[]; type == "string");
  (if length != 1 then {bad: "the policy response was not exactly one JSON document"} else {doc: .[0]} end)
  | if .bad then "bad \(.bad)" else .doc
    | if type != "object" then "bad the policy response was not a JSON object"
      elif ((.errors // []) | length) > 0 then "bad the policy response carried GraphQL errors"
      elif (.data | type) != "object" or (.data.repository | type) != "object" then "bad the repository could not be read"
      elif .data.repository.ref == null then "bad the base branch \($base | strip | .[0:255]) was not found"
      else .data.repository.ref as $r
        | if $r.name != $base then "bad the base branch returned is not \($base | strip | .[0:255])"
          elif ($r.target | type) != "object" or $r.target.__typename != "Commit" or ($r.target.oid | type) != "string"
               or ($r.target.oid | test("\\A[0-9a-f]{40}\\z") | not) then "bad the base branch tip is not a commit"
          elif $r.refUpdateRule != null and ($r.refUpdateRule.requiredStatusCheckContexts | ctxs | not) then "bad the classic rule names are unreadable"
          elif $r.branchProtectionRule != null and (($r.branchProtectionRule.requiresStatusChecks | type) != "boolean"
               or ($r.branchProtectionRule.requiredStatusChecks | type) != "array"
               or ($r.branchProtectionRule.requiredStatusChecks | all(.[]; (.context | type) == "string"
                    and (.app == null or ((.app | type) == "object" and (.app.databaseId | type) == "number"))) | not)) then "bad the classic rule is unreadable"
          else "ok \($r.target.oid)" end
      end
    end
' "${TMPD}/policy.json" 2>/dev/null)"
case "$V" in
    "ok "*) TIP="${V#ok }" ;;
    "bad "*) _unavailable "${DISC}: base branch policy: ${V#bad }" ;;
    *) _unavailable "${DISC}: the base branch policy could not be read" ;;
esac

# --- 3b. the release policy, at the tip just read -----------------------------------
gh api graphql --hostname "$HOST" -f owner="$OWNER" -f name="$NAME" -f oid="$TIP" \
    -f at="${TIP}:.release-policy.yml" -f pr="${SHA}:.release-policy.yml" -f vy="${TIP}:.verify.yml" \
    -f query="$FILE_QUERY" < /dev/null > "${TMPD}/file.json" 2>"$ERRF"
GH_RC=$?
if [ "$GH_RC" -ne 0 ]; then
    MSG="$(_gh_reason)"
    _unavailable "${DISC}: the release policy could not be read: gh api graphql exited ${GH_RC}: ${MSG:-no message}"
fi
jq -s --arg tip "$TIP" "${JQ_STRIP} $(cat "$RP_JQ")" "${TMPD}/file.json" > "${TMPD}/relpol.json" 2>/dev/null \
    || _unavailable "${DISC}: the release policy could not be read"
V="$(jq -r --arg base "$BASE" --arg tip "$TIP" --arg disc "$DISC" "${JQ_STRIP}"'
  if (type == "object") and (.bad | type) == "string" then
    if .invalid then "bad release policy invalid: .release-policy.yml on \($base | strip | .[0:255]) at \($tip): \(.bad | strip | .[0:300])"
    else "bad \($disc): the release policy could not be read: \(.bad | strip | .[0:300])" end
  elif (type == "object") and (.present | type) == "boolean" and (.mode == "hosted" or .mode == "local") and (.additional | type) == "array" then "ok"
  else "bad \($disc): the release policy could not be read" end' "${TMPD}/relpol.json" 2>/dev/null)"
case "$V" in
    ok) ;;
    "bad "*) _unavailable "${V#bad }" ;;
    *) _unavailable "${DISC}: the release policy could not be read" ;;
esac

# --- 4. the base branch: rulesets, every page --------------------------------------
ENC_BASE="$(jq -rn --arg b "$BASE" '$b | @uri')"
gh api --hostname "$HOST" "repos/${OWNER}/${NAME}/rules/branches/${ENC_BASE}?per_page=100" --paginate --slurp \
    < /dev/null > "${TMPD}/rules.json" 2>"$ERRF"
GH_RC=$?
if [ "$GH_RC" -ne 0 ]; then
    MSG="$(_gh_reason)"
    _unavailable "${DISC}: the branch rules could not be read: gh api exited ${GH_RC}: ${MSG:-no message}"
fi
V="$(jq -rs '
  (if length != 1 then {bad: "the rules response was not exactly one JSON document"} else {doc: .[0]} end)
  | if .bad then "bad \(.bad)" else .doc
    | if type != "array" or (all(.[]; type == "array") | not) then "bad the rules response was not a list of pages"
      elif ([.[][]] | all(.[]; type == "object" and (.type | type) == "string") | not) then "bad a rule has no type"
      elif ([.[][] | select(.type == "required_status_checks")]
            | all(.[]; (.parameters.required_status_checks | type) == "array"
                  and all(.parameters.required_status_checks[]; (.context | type) == "string"
                       and (.integration_id == null or (.integration_id | type) == "number"))) | not) then "bad a required-status-checks rule is unreadable"
      else "ok" end
    end
' "${TMPD}/rules.json" 2>/dev/null)"
case "$V" in
    ok) ;;
    "bad "*) _unavailable "${DISC}: branch rules: ${V#bad }" ;;
    *) _unavailable "${DISC}: the branch rules could not be read" ;;
esac

# --- 5. the head and base, read again through the same identity ---------------------
gh pr view "$NUM" --repo "${HOST}/${OWNER}/${NAME}" --json headRefOid,baseRefName < /dev/null > "${TMPD}/prview2.json" 2>"$ERRF"
GH_RC=$?
if [ "$GH_RC" -ne 0 ]; then
    MSG="$(_gh_reason)"
    _unavailable "the PR head could not be read again: gh pr view exited ${GH_RC}: ${MSG:-no message}"
fi
# One JSON value carries both, so the comparison is on the raw names and only the
# printed copies are stripped.
NOW="$(jq -rs --arg base "$BASE" "${JQ_STRIP}"'
  if length == 1 and (.[0] | type) == "object" and (.[0].headRefOid | type) == "string"
     and (.[0].headRefOid | test("\\A[0-9a-f]{40}\\z")) and (.[0].baseRefName | type) == "string"
  then "\(.[0].headRefOid) \(if .[0].baseRefName == $base then "same" else "moved \($base | strip | .[0:255]) -> \(.[0].baseRefName | strip | .[0:255])" end)"
  else empty end' "${TMPD}/prview2.json" 2>/dev/null)"
[ -n "$NOW" ] || _unavailable "the PR head could not be read again"
NOW_SHA="${NOW%% *}"
NOW_REST="${NOW#* }"
[ "$NOW_SHA" = "$SHA" ] || _unavailable "the PR head moved during the read: ${SHA} -> ${NOW_SHA}; read the checks again for the new head"
case "$NOW_REST" in
    same) ;;
    moved\ *) _unavailable "the PR base changed during the read: ${NOW_REST#moved }; read the checks again" ;;
    *) _unavailable "the PR head could not be read again" ;;
esac
# The base branch's tip, read again (review of #470): the policy and the local
# record are bound to the tip read in step 3, and the head re-check above sees a
# retarget but not the same branch advancing. A moved tip means read again, so a
# result is never reported under a policy the base has since replaced.
gh api graphql --hostname "$HOST" -f owner="$OWNER" -f name="$NAME" -f tipref="refs/heads/${BASE}" \
    -f query="$TIP_QUERY" < /dev/null > "${TMPD}/tip.json" 2>"$ERRF"
GH_RC=$?
if [ "$GH_RC" -ne 0 ]; then
    MSG="$(_gh_reason)"
    _unavailable "the base branch tip could not be read again: gh api graphql exited ${GH_RC}: ${MSG:-no message}"
fi
V="$(jq -rs --arg base "$BASE" --arg tip "$TIP" "${JQ_STRIP}"'
  if length == 1 and (.[0] | type) == "object" and ((.[0].errors // []) | length) == 0
     and (.[0].data | type) == "object" and (.[0].data.repository | type) == "object"
     and (.[0].data.repository.ref | type) == "object" and .[0].data.repository.ref.name == $base
     and (.[0].data.repository.ref.target | type) == "object" and .[0].data.repository.ref.target.__typename == "Commit"
     and (.[0].data.repository.ref.target.oid | type) == "string"
     and (.[0].data.repository.ref.target.oid | test("\\A[0-9a-f]{40}\\z"))
  then .[0].data.repository.ref.target.oid as $now
    | if $now == $tip then "same" else "moved the base branch \($base | strip | .[0:255]) moved during the read: \($tip) -> \($now); read the checks again" end
  else empty end' "${TMPD}/tip.json" 2>/dev/null)"
case "$V" in
    same) ;;
    "moved "*) _unavailable "${V#moved }" ;;
    *) _unavailable "the base branch tip could not be read again" ;;
esac

# --- 5b. the local gate (fifth slice), only when the base declares mode: local ------
# The record is keyed by the PR head and judged by local-gate.jq. Its path, the
# checkout's HEAD and the clock are read here; every decision is made in jq.
printf '{"state":null}\n' > "${TMPD}/local.json"
LG_REC=""; LG_RUN=""
if [ "$(jq -r '.mode' "${TMPD}/relpol.json" 2>/dev/null)" = "local" ]; then
    [ -r "$LG_JQ" ] || _unavailable "local-gate.jq is missing next to this script; reinstall the plugin"
    LG_REC="${HOME}/.claude/.skill-release-evidence-${SHA}.json"
    # One private copy is measured, parsed and judged, so the bytes cannot change
    # between those steps. A step that cannot run is named here, and the judge is not
    # run (#462 hardening: every such failure used to read "not valid JSON").
    LG_COPY="${TMPD}/record.json"
    LG_FAIL=""
    if [ -L "$LG_REC" ]; then LG_KIND=symlink
    elif [ ! -e "$LG_REC" ]; then LG_KIND=none
    elif [ ! -f "$LG_REC" ]; then LG_KIND=notfile
    # At most one byte past the 64 KB limit is copied, so a huge file costs nothing.
    elif ! head -c 65537 "$LG_REC" > "$LG_COPY" 2>/dev/null; then LG_KIND=unread; LG_FAIL="the release record could not be copied for reading"
    elif ! LG_SIZE="$(wc -c < "$LG_COPY" 2>/dev/null)"; then LG_KIND=unread; LG_FAIL="the size of the release record could not be measured"
    else
        LG_SIZE="${LG_SIZE//[[:space:]]/}"
        case "$LG_SIZE" in
            ''|*[!0-9]*) LG_KIND=unread; LG_FAIL="the size of the release record could not be measured" ;;
            *) if [ "${#LG_SIZE}" -gt 9 ] || [ "$LG_SIZE" -gt 65536 ]; then LG_KIND=big; else LG_KIND=ok; fi ;;
        esac
    fi
    if [ -z "$LG_FAIL" ] && [ "$LG_KIND" = "ok" ] && ! jq -s 'length' "$LG_COPY" >/dev/null 2>&1; then
        LG_FAIL="the release record could not be read: it is not valid JSON"
    fi
    LG_LOCAL="$(git rev-parse --verify --quiet HEAD 2>/dev/null)" || LG_LOCAL=""
    # The system clock, checked by exit status and shape. No environment variable
    # sets it: tests put a date stub on PATH instead.
    LG_NOW="$(date -u +%s 2>/dev/null)" || LG_NOW=""
    case "$LG_NOW" in
        ''|*[!0-9]*) LG_FAIL="${LG_FAIL:-the clock could not be read}" ;;
        *) [ "${#LG_NOW}" -le 12 ] || LG_FAIL="${LG_FAIL:-the clock could not be read}" ;;
    esac
    LG_IN=/dev/null; [ "$LG_KIND" = "ok" ] && LG_IN="$LG_COPY"
    LG_SHALLOW="$(git rev-parse --is-shallow-repository 2>/dev/null)" || LG_SHALLOW=""
    # How the record's base relates to today's tip, from this clone's history: the
    # tip itself; an ancestor of it whose gate-gaming start (merge base with HEAD) is
    # the one the tip gives; stale (an ancestor older than the branch point: its
    # gate-gaming diff would include the base's own later commits); not an ancestor
    # (a missing base included: fetching cannot supply it); or unknown (the tip is
    # not in this clone, or a merge base could not be computed). Only an ancestor
    # reads as "moved". In a shallow clone a missing base or a negative answer may
    # only mean cut history, and a failed ancestry query (exit other than 1) answers
    # nothing: both are undetermined, never "not an ancestor".
    LG_TIPHERE=no
    [ -n "$LG_LOCAL" ] && git cat-file -e "${TIP}^{commit}" 2>/dev/null && LG_TIPHERE=yes
    # A tip that already contains the PR head: the writer refuses that base.
    LG_HEADINTIP=no
    [ "$LG_TIPHERE" = "yes" ] && [ "$LG_LOCAL" = "$SHA" ] && git merge-base --is-ancestor HEAD "$TIP" 2>/dev/null && LG_HEADINTIP=yes
    # A command name with a comma in the tip's .verify.yml, by the writer's own rule:
    # the writer refuses that declaration, so no run line is offered, whatever the record.
    LG_VYCOMMA=""
    [ "$LG_TIPHERE" = "yes" ] && LG_VYCOMMA="$(git show "${TIP}:.verify.yml" 2>/dev/null \
        | awk '/^[[:space:]]*-[[:space:]]*name:/ { sub(/^[[:space:]]*-[[:space:]]*name:[[:space:]]*/, ""); if (index($0, ",")) { print; exit } }')"
    LG_BASEREL=""; LG_MBREC=""; LG_MBTIP=""
    if [ -z "$LG_FAIL" ] && [ "$LG_KIND" = "ok" ]; then
        LG_PB="$(jq -rs 'if length == 1 and (.[0] | type) == "object" and (.[0].policy_base_sha | type) == "string"
                         and (.[0].policy_base_sha | test("\\A[0-9a-f]{40}\\z")) then .[0].policy_base_sha else "" end' "$LG_COPY" 2>/dev/null)" || LG_PB=""
        if [ -z "$LG_PB" ]; then :
        elif [ "$LG_PB" = "$TIP" ]; then LG_BASEREL=same
        elif [ "$LG_TIPHERE" != "yes" ]; then LG_BASEREL=unknown
        elif ! git cat-file -e "${LG_PB}^{commit}" 2>/dev/null; then
            if [ "$LG_SHALLOW" = "true" ]; then LG_BASEREL=undetermined; else LG_BASEREL=not; fi
        else
            git merge-base --is-ancestor "$LG_PB" "$TIP" 2>/dev/null; LG_ANC=$?
            if [ "$LG_ANC" -eq 1 ] && [ "$LG_SHALLOW" != "true" ]; then LG_BASEREL=not
            elif [ "$LG_ANC" -ne 0 ]; then LG_BASEREL=undetermined
            else
                LG_MBREC="$(git merge-base "$LG_PB" HEAD 2>/dev/null)" || LG_MBREC=""
                LG_MBTIP="$(git merge-base "$TIP" HEAD 2>/dev/null)" || LG_MBTIP=""
                if [ -z "$LG_MBREC" ] || [ -z "$LG_MBTIP" ]; then
                    if [ "$LG_SHALLOW" = "true" ]; then LG_BASEREL=undetermined; else LG_BASEREL=unknown; fi
                elif [ "$LG_MBREC" != "$LG_MBTIP" ]; then LG_BASEREL=stale
                else LG_BASEREL=ancestor
                fi
            fi
        fi
    fi
    if [ -n "$LG_FAIL" ]; then
        jq -cn --arg r "$LG_FAIL" '{state: "unavailable", reason: $r}' > "${TMPD}/local.json"
    else
        jq -cs --arg kind "$LG_KIND" --arg head "$SHA" --arg local "$LG_LOCAL" --arg tip "$TIP" --arg base "$BASE" --arg baserel "$LG_BASEREL" \
            --arg tiphere "$LG_TIPHERE" --arg headintip "$LG_HEADINTIP" --arg shallow "$LG_SHALLOW" --arg vycomma "$LG_VYCOMMA" \
            --arg mbrec "$LG_MBREC" --arg mbtip "$LG_MBTIP" \
            --arg vy "$(jq -r '.verify_blob // ""' "${TMPD}/relpol.json")" --arg rpb "$(jq -r '.blob // ""' "${TMPD}/relpol.json")" \
            --argjson max "$(jq -r '.max_age_minutes' "${TMPD}/relpol.json")" --argjson now "$LG_NOW" \
            "${JQ_STRIP} $(cat "$LG_JQ")" "$LG_IN" > "${TMPD}/local.json" 2>/dev/null \
            || jq -cn '{state: "unavailable", reason: "the release record could not be judged"}' > "${TMPD}/local.json"
    fi
    # Only the four states are a verdict; anything else (no state, an unknown one, a
    # stream of objects) is unavailable, so it can neither drop nor pass the gate.
    jq -se 'length == 1 and (.[0] | type) == "object"
            and (.[0].state == "passed" or .[0].state == "failed" or .[0].state == "missing" or .[0].state == "unavailable")' \
        "${TMPD}/local.json" >/dev/null 2>&1 \
        || jq -cn '{state: "unavailable", reason: "the local gate returned no recognised state"}' > "${TMPD}/local.json"
    # The command that writes the record, for the policy tip just read. The plugin
    # root is three directories above this script; single-quoted for pasting.
    LG_ROOT="$(cd "${RP_JQ%/*}/../../.." 2>/dev/null && pwd)" || LG_ROOT=""
    [ -n "$LG_ROOT" ] && LG_RUN="bash '$(printf '%s' "${LG_ROOT}/scripts/verify-and-record.sh" | sed "s/'/'\\\\''/g")' --release --policy-base ${TIP}"
fi

# --- 6. classify -------------------------------------------------------------------
# Check names are text anyone with a workflow file can choose, so before printing,
# `strip` (defined above, shared with the `reason:` line) removes them and `clean`
# caps their length.
REPORT="$(jq -rs --arg sha "$SHA" --arg num "$NUM" --arg base "$BASE" --arg pages "$PAGE" --arg absent "$ABSENT" --arg total "${TOTAL:-0}" \
    --arg tip "$TIP" --slurpfile relpol "${TMPD}/relpol.json" --slurpfile local "${TMPD}/local.json" \
    --arg lgrec "$LG_REC" --arg lgrun "$LG_RUN" \
    --slurpfile policy "${TMPD}/policy.json" --slurpfile rules "${TMPD}/rules.json" "${JQ_STRIP}"'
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
  def plural($n; $w): "\($n) \($w)\(if $n == 1 then "" else "s" end)";
  def appid: (.checkSuite | objects | .app | objects | .databaseId) // null;
  def lc: ascii_downcase;
  # Head evidence for one requirement {context, src} against all reported nodes.
  def evidence($nodes):
    . as $r
    | ($nodes | map(select(.__typename == "CheckRun" and .name == $r.context))) as $crs
    | ($nodes | map(select(.__typename == "StatusContext" and (.context | type) == "string"
                           and ((.context | lc) == ($r.context | lc))))) as $scs
    | (if ($r.src | startswith("app:")) then
         ($r.src | ltrimstr("app:") | tonumber) as $id
         | ($crs | map(select(appid == $id))) as $mine
         | if ($mine | length) > 0 then {counted: $mine}
           elif ($scs | length) > 0 or ($crs | any(.[]; appid == null)) then {state: "source-unverified"}
           elif ($crs | length) > 0 then {state: "source-mismatch"}
           else {state: "missing"} end
       else ($crs + $scs) as $c
         | if ($c | length) == 0 then {state: "missing"} else {counted: $c} end end)
    | if .state then .state
      else (.counted | map(outcome)) as $o
        | if ($o | index("failed")) then "failed"
          elif ($o | index("unrecognised")) then "unknown"
          elif ($o | index("pending")) then "pending"
          elif $r.src == "unknown" then "passed-by-name"
          else "passed" end end;
  def srctext: if . == "any" then "any source" elif . == "unknown" then "source unknown" else "app \(ltrimstr("app:"))" end;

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
     else "skipped" end) as $reported

  # Required contexts: rulesets, then classic (full rule when readable, else names).
  | ([$rules[0][][]]) as $rl
  | ($policy[0].data.repository.ref) as $ref
  | [$rl[] | select(.type == "required_status_checks") | .parameters.required_status_checks[]
     | {context, src: (if .integration_id == null then "any" else "app:\(.integration_id)" end), via: "ruleset"}]
    | unique_by([.context, .src]) as $rsreq
  | (if $ref.branchProtectionRule != null then
       (if $ref.branchProtectionRule.requiresStatusChecks then
          {reqs: [$ref.branchProtectionRule.requiredStatusChecks[]
                  | {context, src: (if .app == null then "any" else "app:\(.app.databaseId)" end), via: "classic"}],
           cov: "full (\(plural($ref.branchProtectionRule.requiredStatusChecks | length; "context")))"}
        else {reqs: [], cov: "full (status checks not required)"} end)
     elif $ref.refUpdateRule != null then
       {reqs: [$ref.refUpdateRule.requiredStatusCheckContexts[] | {context: ., src: "unknown", via: "classic-names"}],
        cov: "names only (\(plural($ref.refUpdateRule.requiredStatusCheckContexts | length; "context")), as shown to this viewer)"}
     else {reqs: [], cov: "none visible to this viewer"} end) as $classic
  # Declared in the release policy at the base tip: added, never merged into a
  # different source, so a declared any never relaxes a discovered pin.
  | ($relpol[0]) as $rp
  | [$rp.additional[] | {context, src: (if .app_id == null then "any" else "app:\(.app_id)" end), via: "release policy"}] as $dreq
  | [($rsreq + $classic.reqs + $dreq) | group_by([.context, .src])[]
     | {context: .[0].context, src: .[0].src, via: (map(.via) | unique | join(", "))}] as $reqs
  | [$reqs[] | . + {state: evidence($nodes)}] as $ev
  | ($ev | map(.state)) as $rs
  | ([$rl[] | select(.type == "merge_queue")] | length > 0) as $mq
  | ([$rl[] | select(.type == "workflows")] | length > 0) as $wf
  | ([$rl[] | select(.type == "code_scanning")] | length > 0) as $cs
  # A required-workflow or code-scanning rule alone is reported, not evaluated, so
  # it cannot make a pass either.
  | (($reqs | length) == 0) as $nothing
  # The local gate (fifth slice): one more requirement in local mode. When nothing
  # hosted is required, reported checks that passed, were skipped or are absent
  # are neutral; a failure, a pending check or an unrecognised value still blocks.
  # Whether the local gate counts is decided by the base policy, never by the output
  # of the judge (#462 hardening): in local mode a state outside the four is
  # unavailable. (No apostrophes here: this program is a single-quoted shell string.)
  | ($local[0]) as $lg
  | ($rp.mode == "local") as $lm
  | ($lm and (($lg.state // "") | oneof(["passed", "failed", "missing", "unavailable"]) | not)) as $lgbad
  | (if $inconsistent != "" then "unavailable"
     elif $reported == "failed" or ($rs | index("failed")) or $lg.state == "failed" then "failed"
     elif $reported == "unavailable" or ($rs | index("source-unverified")) or ($rs | index("unknown")) or $lg.state == "unavailable" or $lgbad then "unavailable"
     elif ($rs | index("missing")) or ($rs | index("source-mismatch")) or $lg.state == "missing" then "missing"
     elif $reported == "absent" and ($wf or $cs) then "missing"
     elif $lm and $nothing and $lg.state == "passed" and ($reported | oneof(["absent", "skipped", "passed"])) then "passed"
     elif $reported == "absent" then "unconfigured"
     elif $reported == "pending" or ($rs | index("pending")) then "pending"
     elif $reported == "passed" and $nothing then "unconfigured"
     else $reported end) as $result
  | (if $rp.present then "version 1, \(if $lm then "local verification (max age \($rp.max_age_minutes) minutes), " else "" end)\(plural($rp.additional | length; "additional check"))"
     else "no .release-policy.yml (hosted verification, no additional checks)" end) as $rptext
  | "no release-check policy configured that this viewer can see: no ruleset or classic context is required (classic policy \($classic.cov)), no required-workflow or code-scanning rule applies, and the release policy on \($base | clean) at \($tip) declares no check" as $nopolicy
  | ([["missing","source-mismatch","source-unverified","unknown","failed","pending"][] as $k
      | ($rs | map(select(. == $k)) | length) as $n | select($n > 0) | "\($n) \($k)"] | join(", ")) as $gaps
  | "result: \($result)",
    "pr: \($num)",
    "head: \($sha)",
    "base: \($base | clean)",
    "surface: checks reported for commit \($sha) of PR #\($num), read page by page by that commit SHA (\($pages) page(s)); not an atomic snapshot; how GitHub itself evaluates required checks (event eligibility, the latest suite per workflow) and statuses on the test merge commit are not evaluated",
    (if $inconsistent != "" then empty else ($checks[] | "check: \(.o) \(.k) \(.l)") end),
    "policy: base \($base | clean); rulesets: \(plural($rsreq | length; "required context")); classic: \($classic.cov); merge queue: \(if $mq then "present, not evaluated" else "none" end); required workflows: \(if $wf then "present, not evaluated" else "none" end); code scanning: \(if $cs then "present, not evaluated" else "none" end)",
    "release-policy: base \($base | clean) at \($tip): \($rptext)",
    (if $rp.head == "same" then empty
     else "release-policy-change: the head commit\(if $rp.head == "added" then " has a .release-policy.yml and the base tip has none" elif $rp.head == "removed" then " has no .release-policy.yml and the base tip has one" else " has a different .release-policy.yml from the base tip" end) (changed by the pull request, or on \($base | clean) since the branch was cut); only the copy on \($base | clean) at \($tip) applies" end),
    ($ev[] | "required: \(.state) \(.context | clean) (\(.src | srctext); via \(.via))"),
    (if ($ev | length) == 0 then "required-head: none discovered; classic policy \($classic.cov); release policy declares none"
     elif ($rs | all(. == "passed" or . == "passed-by-name")) then "required-head: all passed (\($ev | length) of \($ev | length)\(([$rs[] | select(. == "passed-by-name")] | length) as $k | if $k > 0 then "; \($k) by name only, source not checked" else "" end))"
     else "required-head: incomplete (\($gaps))" end),
    (if $lm then "local-gate: \($lg.state) (record \($lgrec), finished \($lg.finished_at // "none"), base \($lg.policy_base // "none"))" else empty end),
    (if $lm and $lg.state != "passed" then "local-gate-reason: \($lg.reason // "none" | strip | .[0:600])" else empty end),
    (if $lm and $lg.base_moved == true then "local-gate-base-moved: the record ran against \($lg.policy_base); \($base | clean) is now at \($tip) with the same .verify.yml and .release-policy.yml" else empty end),
    (if $lm and $lg.state == "missing" and $lg.show_run == true and $lgrun != "" then "local-gate-run: \($lgrun)" else empty end),
    (if $inconsistent != "" then "reason: the pages were inconsistent: \($inconsistent)"
     elif $result == "passed" then "reason: configured release evidence satisfied: candidate \($sha), policy \($base | clean) at \($tip); \(if ($ev | length) == 0 then "no hosted context required" else "every required context has passing head evidence\(if ($rs | index("passed-by-name")) then " (some by name only; their source is not checked)" else "" end)" end)\(if $lm then "; the local gate passed (evidence consistency, not authenticity: the record is a file this machine wrote)" else "" end). This is an evidence report, not deployment authorization: how GitHub itself evaluates required checks (event eligibility, the latest suite per workflow) and statuses on the test merge commit are not evaluated"
     elif $result == "unconfigured" and $reported == "absent" then "reason: no checks are reported on this commit (they may not have reported yet), and \($nopolicy); that is not a pass"
     elif $result == "unconfigured" and ($wf or $cs) then "reason: nothing this check can evaluate is required: a \(if $wf then "required-workflow" else "code-scanning" end) rule applies but is not evaluated, and no context is required or declared (release policy on \($base | clean) at \($tip)); declare the checks it produces in .release-policy.yml. Every reported check passed or was skipped, but that is not a pass"
     elif $result == "unconfigured" then "reason: \($nopolicy); every reported check passed or was skipped, but with nothing required that is not a pass"
     elif $result == "skipped" then "reason: every reported check was skipped or neutral, so nothing ran on this commit"
     elif $result == "missing" and (($rs | index("missing")) or ($rs | index("source-mismatch"))) then "reason: a required context has no eligible evidence on the head commit"
     elif $result == "missing" and $lg.state == "missing" then "reason: the local gate has no eligible release record (see local-gate-reason)"
     elif $result == "missing" then "reason: a required-workflow or code-scanning rule applies to the base branch, but nothing reported on the head commit"
     elif $result == "unavailable" and $reported == "unavailable" then "reason: a reported check has a type or value this script does not recognise"
     elif $result == "unavailable" and ($rs | index("source-unverified")) then "reason: a required context pinned to an app is reported only by a status or a run whose app cannot be established"
     elif $result == "unavailable" and $lgbad then "reason: the local gate returned no recognised state, so it cannot be dropped or passed"
     elif $result == "unavailable" and $lg.state == "unavailable" then "reason: the local release record could not be judged (see local-gate-reason)"
     elif $result == "unavailable" then "reason: a required context has a state this script does not recognise"
     elif $result == "failed" and $lg.state == "failed" and $reported != "failed" and (($rs | index("failed")) | not) then "reason: the local gate failed (see local-gate-reason)"
     else empty end)
' "${TMPD}"/page-*.json 2>/dev/null)" || _unavailable "the checks could not be classified"
[ -n "$REPORT" ] || _unavailable "the checks could not be classified"

printf '%s\n' "$REPORT"
case "$(printf '%s\n' "$REPORT" | head -1)" in
    "result: passed")      exit 0 ;;
    "result: failed"|"result: pending"|"result: skipped"|"result: missing"|"result: unconfigured") exit 1 ;;
    *)                     exit 3 ;;
esac

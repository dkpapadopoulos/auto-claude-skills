#!/usr/bin/env bash
# test-deploy-gate-checks.sh — behaviour of skills/deploy-gate/scripts/reported-checks.sh
# (#462: first slice #464, second slice reads checks by commit SHA, third slice
# inventories required contexts and reports head evidence for them).
#
# Two defects this pins:
# 1. deploy-gate's CI check fell back from `gh pr checks` to `gh run list --limit
#    1`, the newest Actions run in the whole repository, so a failed, pending,
#    absent or unreadable PR result printed "success" whenever an unrelated run
#    was green. The stub answers `gh run list` with success in EVERY case and
#    logs every call, so a helper that consults it fails here.
# 2. `gh pr view --json statusCheckRollup` fetches pages after the first by PR ID
#    from the newest commit of the PR (gh v2.106.0 preloadPrChecks), so a push
#    during pagination could mix commits. The helper now reads every page by the
#    head SHA with `gh api graphql`; the stub logs the host, owner, repository,
#    SHA and cursor of every page request, and cells assert them.
#
# Fixtures under fixtures/deploy-gate/sha/<case>/ are REAL, captured on
# 2026-12-04 with gh 2.106.0: `gh pr view <n> --json
# number,headRefOid,url,baseRefName`, every page of QUERY.graphql, the base ref's
# POLICY.graphql response, and `gh api repos/O/R/rules/branches/<base> --paginate
# --slurp`. Cases: pass, fail, absent (PRs 461, 426, 212 of this repository: no
# classic rule visible, no rulesets); fork (nodejs/node#67941: 63 check runs and
# 27 legacy statuses read through the base repository; a classic rule with no
# required contexts); classic (cli/cli#15213: classic protection visible only as
# three context names); ruleset (microsoft/TypeScript#65779: ruleset contexts
# pinned to apps, including license/cla from app 95686, and a merge queue). The node-level fixtures in
# fixtures/deploy-gate/*.json are SYNTHESIZED rollups (pending, legacy statuses,
# skipped/neutral, unrecognised values, forged names) and are converted below to
# single GraphQL pages; multi-page and malformed responses are synthesized too.
set -u
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
. "${SCRIPT_DIR}/test-helpers.sh"
echo "=== test-deploy-gate-checks.sh ==="

HELPER="${PROJECT_ROOT}/skills/deploy-gate/scripts/reported-checks.sh"
FIX="${SCRIPT_DIR}/fixtures/deploy-gate"
REAL="${FIX}/sha"

assert_file_exists "helper exists" "$HELPER"
assert_equals "fixture query is the helper's query" \
    "$(tr -d ' \n' < "${REAL}/QUERY.graphql")" \
    "$(sed -n "/^QUERY='/,/^'/p" "$HELPER" | sed '1s/^QUERY=.//;$d' | tr -d ' \n')"
assert_equals "fixture policy query is the helper's policy query" \
    "$(tr -d ' \n' < "${REAL}/POLICY.graphql")" \
    "$(sed -n "/^POLICY_QUERY='/,/^'/p" "$HELPER" | sed '1s/^POLICY_QUERY=.//;$d' | tr -d ' \n')"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/acs-deploy-gate.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
STUB="${WORK}/bin"
mkdir -p "$STUB"
LOG="${WORK}/gh-calls.log"

# The stub. STUB_CASE is a directory holding:
#   prview.json      the first `gh pr view` response
#   prview2.json     optional: the head re-check response (default prview.json)
#   page-first.json  the first GraphQL page; page-<cursor>.json for later ones
#   policy.json      optional: the base-ref policy response (default: the ref
#                    exists, no classic rule)
#   rules.json       optional: the branch-rules response (default: [[]])
# STUB_PR_RC/STUB_PR_ERR fail the first `pr view`, STUB_HEAD_RC/STUB_HEAD_ERR the
# re-check, STUB_GQL_RC/STUB_GQL_ERR every page query, STUB_POL_RC/STUB_POL_ERR the
# policy query, STUB_RULES_RC/STUB_RULES_ERR the rules call. `run list` always
# claims a green run.
cat > "${STUB}/gh" <<'EOF'
#!/bin/bash
case "$1 $2" in
    "pr view")
        case " $* " in
            *" --repo "*)
                printf 'pr-recheck %s\n' "$*" >> "$STUB_LOG"
                if [ "${STUB_HEAD_RC:-0}" != "0" ]; then printf '%s\n' "${STUB_HEAD_ERR:-}" >&2; exit "$STUB_HEAD_RC"; fi
                if [ -f "${STUB_CASE}/prview2.json" ]; then cat "${STUB_CASE}/prview2.json"; else cat "${STUB_CASE}/prview.json"; fi
                exit 0 ;;
        esac
        printf 'pr %s\n' "$*" >> "$STUB_LOG"
        if [ "${STUB_PR_RC:-0}" != "0" ]; then printf '%s\n' "${STUB_PR_ERR:-}" >&2; exit "$STUB_PR_RC"; fi
        cat "${STUB_CASE}/prview.json"
        exit 0 ;;
    "api graphql")
        shift 2
        host="-"; owner="-"; name="-"; oid="-"; after="-"; ref="-"
        while [ $# -gt 0 ]; do
            case "$1" in
                --hostname) host="$2"; shift 2 ;;
                -f|-F)
                    case "$2" in
                        owner=*) owner="${2#owner=}" ;;
                        name=*)  name="${2#name=}" ;;
                        oid=*)   oid="${2#oid=}" ;;
                        after=*) after="${2#after=}" ;;
                        ref=*)   ref="${2#ref=}" ;;
                    esac
                    shift 2 ;;
                *) shift ;;
            esac
        done
        if [ "$ref" != "-" ]; then
            printf 'policy host=%s owner=%s name=%s ref=%s\n' "$host" "$owner" "$name" "$ref" >> "$STUB_LOG"
            if [ "${STUB_POL_RC:-0}" != "0" ]; then printf '%s\n' "${STUB_POL_ERR:-}" >&2; exit "$STUB_POL_RC"; fi
            if [ -f "${STUB_CASE}/policy.json" ]; then cat "${STUB_CASE}/policy.json"
            else jq -n --arg r "${ref#refs/heads/}" '{data:{repository:{ref:{name:$r, refUpdateRule:null, branchProtectionRule:null}}}}'; fi
            exit 0
        fi
        printf 'gql host=%s owner=%s name=%s oid=%s after=%s\n' "$host" "$owner" "$name" "$oid" "$after" >> "$STUB_LOG"
        if [ "${STUB_GQL_RC:-0}" != "0" ]; then printf '%s\n' "${STUB_GQL_ERR:-}" >&2; exit "$STUB_GQL_RC"; fi
        if [ "$after" = "-" ]; then f="${STUB_CASE}/page-first.json"; else f="${STUB_CASE}/page-${after}.json"; fi
        [ -f "$f" ] || { echo "stub gh: no page for cursor ${after}" >&2; exit 98; }
        cat "$f"
        exit 0 ;;
    "api --hostname")
        printf 'rules host=%s path=%s args=%s\n' "$3" "$4" "${*:5}" >> "$STUB_LOG"
        if [ "${STUB_RULES_RC:-0}" != "0" ]; then printf '%s\n' "${STUB_RULES_ERR:-}" >&2; exit "$STUB_RULES_RC"; fi
        if [ -f "${STUB_CASE}/rules.json" ]; then cat "${STUB_CASE}/rules.json"; else echo '[[]]'; fi
        exit 0 ;;
    "run list")
        printf 'run %s\n' "$*" >> "$STUB_LOG"
        echo success
        exit 0 ;;
esac
printf 'unexpected %s\n' "$*" >> "$STUB_LOG"
echo "stub gh: unexpected call: $*" >&2
exit 99
EOF
chmod +x "${STUB}/gh"

# The helper's contract is bash 3.2 (`#!/bin/bash` on macOS); a `bash` resolved
# through PATH may be a newer Homebrew bash that never exercises it.
BASH_BIN=/bin/bash
[ -x "$BASH_BIN" ] || BASH_BIN="$(command -v bash)"

# _run <case-dir> [helper args...] — sets OUT and RC.
_run() {
    local c="$1"; shift
    : > "$LOG"
    OUT="$(STUB_LOG="$LOG" STUB_CASE="$c" \
           STUB_PR_RC="${STUB_PR_RC:-0}" STUB_PR_ERR="${STUB_PR_ERR:-}" \
           STUB_HEAD_RC="${STUB_HEAD_RC:-0}" STUB_HEAD_ERR="${STUB_HEAD_ERR:-}" \
           STUB_GQL_RC="${STUB_GQL_RC:-0}" STUB_GQL_ERR="${STUB_GQL_ERR:-}" \
           STUB_POL_RC="${STUB_POL_RC:-0}" STUB_POL_ERR="${STUB_POL_ERR:-}" \
           STUB_RULES_RC="${STUB_RULES_RC:-0}" STUB_RULES_ERR="${STUB_RULES_ERR:-}" \
           PATH="${STUB}:${PATH}" \
           "$BASH_BIN" "$HELPER" "$@" < /dev/null 2>/dev/null)"
    RC=$?
}
_first() { printf '%s\n' "$OUT" | head -1; }
_no_run_list() {
    if grep -q '^run ' "$LOG"; then
        _record_fail "$1: never consults a repository-wide run" "gh calls: $(tr '\n' ';' < "$LOG")"
    else
        _record_pass "$1: never consults a repository-wide run"
    fi
}
_gql_lines() { grep -c '^gql ' "$LOG"; }

SHA7=4f2c1a90e5b7d3c6a8f1e2d4b6c8a0e1f3d5b7c9

# _case_from_rollup <synthesized-rollup.json> <dir> [host] — one GraphQL page
# built from a synthesized node list in the old `gh pr view` shape
# ({headRefOid, number, statusCheckRollup:[...]}). CheckRun workflowName moves to
# checkSuite.workflowRun.workflow.name, as GraphQL returns it; every node gets a
# unique id. An empty list becomes a null rollup, as a real no-checks commit does.
_case_from_rollup() {
    local src="$1" dir="$2" host="${3:-github.com}"
    mkdir -p "$dir"
    jq --arg host "$host" '{number, headRefOid, baseRefName:"main", url:"https://\($host)/acme/widgets/pull/\(.number)"}' "$src" > "${dir}/prview.json"
    jq '{data:{repository:{object:{__typename:"Commit", oid:.headRefOid,
          statusCheckRollup:(if (.statusCheckRollup|length) == 0 then null else
            {contexts:{totalCount:(.statusCheckRollup|length),
                       pageInfo:{hasNextPage:false, endCursor:"END"},
                       nodes:[.statusCheckRollup | to_entries[] | .key as $i | .value
                              | if .__typename == "CheckRun" then
                                  {__typename, id:"N\($i)", name, status, conclusion,
                                   checkSuite:{app:(if .appId then {databaseId:.appId} else {databaseId:15368} end),
                                               workflowRun:(if .workflowName then {workflow:{name:.workflowName}} else null end)}}
                                elif .__typename == "StatusContext" then
                                  {__typename, id:"N\($i)", context, state}
                                else . + {id:"N\($i)"} end]}} end)}}}}' "$src" > "${dir}/page-first.json"
}

# _case_paged <dir> <count> [failing-index] — <count> passing CheckRuns over pages
# of 100 with cursors c1, c2, ...; one may be made to fail.
_case_paged() {
    local dir="$1" n="$2" fail="${3:--1}" p=0 start=0 cur next
    mkdir -p "$dir"
    printf '{"number":7,"headRefOid":"%s","baseRefName":"main","url":"https://github.com/acme/widgets/pull/7"}\n' "$SHA7" > "${dir}/prview.json"
    while [ "$start" -lt "$n" ] || [ "$p" -eq 0 ]; do
        p=$((p + 1))
        if [ "$p" -eq 1 ]; then cur="first"; else cur="c$((p - 1))"; fi
        next="c${p}"
        jq -n --argjson n "$n" --argjson s "$start" --argjson f "$fail" --arg sha "$SHA7" --arg next "$next" '
            ([$s + 100, $n] | min) as $e
            | {data:{repository:{object:{__typename:"Commit", oid:$sha, statusCheckRollup:{contexts:{
                totalCount:$n,
                pageInfo:{hasNextPage:($e < $n), endCursor:$next},
                nodes:[range($s; $e) | {__typename:"CheckRun", id:"R\(.)", name:"job-\(.)", status:"COMPLETED",
                        conclusion:(if . == $f then "FAILURE" else "SUCCESS" end),
                        checkSuite:{app:{databaseId:15368}, workflowRun:{workflow:{name:"CI"}}}}]}}}}}}' > "${dir}/page-${cur}.json"
        start=$((start + 100))
    done
}

# --- green control (real) ----------------------------------------------------
_run "${REAL}/pass" 461
assert_equals "pass: exit 0"                 "0" "$RC"
assert_equals "pass: result line"            "result: passed" "$(_first)"
assert_contains "pass: head sha"             "head: 335239fbc10b62eb697842871ebd9a14525e68c8" "$OUT"
assert_contains "pass: labelled as reported checks, not readiness" \
    "reported PR checks passed" "$OUT"
assert_contains "pass: surface says every page was read by the SHA" \
    "read page by page by that commit SHA" "$OUT"
assert_contains "pass: surface does not claim a snapshot" "not an atomic snapshot" "$OUT"
assert_contains "pass: surface names what was not evaluated" "required checks" "$OUT"
assert_contains "pass: lists each check" "check: passed CheckRun Done Gates / Done Gates" "$OUT"
assert_equals "pass: resolved the named PR" "pr view 461 --json number,headRefOid,url,baseRefName" "$(grep '^pr ' "$LOG" | head -1 | cut -c4-)"
assert_equals "pass: page read by host, repository and SHA" \
    "gql host=github.com owner=dkpapadopoulos name=auto-claude-skills oid=335239fbc10b62eb697842871ebd9a14525e68c8 after=-" \
    "$(grep '^gql ' "$LOG")"
assert_equals "pass: head re-checked through the same identity" \
    "pr-recheck pr view 461 --repo github.com/dkpapadopoulos/auto-claude-skills --json headRefOid,baseRefName" \
    "$(grep '^pr-recheck ' "$LOG")"
_no_run_list "pass"

# --- the four false-green cases -----------------------------------------------
# 1. failed (real): one failing check among green ones, while run list says success.
_run "${REAL}/fail" 426
assert_equals "failed: exit 1"               "1" "$RC"
assert_equals "failed: result line"          "result: failed" "$(_first)"
assert_contains "failed: names the failing check" \
    "check: failed CheckRun Claude Plugin Review / review" "$OUT"
_no_run_list "failed"

# 2. pending (synthesized)
_case_from_rollup "${FIX}/pending.json" "${WORK}/pending"
_run "${WORK}/pending" 7
assert_equals "pending: exit 1"              "1" "$RC"
assert_equals "pending: result line"         "result: pending" "$(_first)"
assert_contains "pending: names the running check" "check: pending CheckRun CI / tests" "$OUT"
_no_run_list "pending"

# 3. absent (real): a commit with no checks returns a null rollup.
_run "${REAL}/absent" 212
assert_equals "absent: exit 2"               "2" "$RC"
assert_equals "absent: result line"          "result: absent" "$(_first)"
_no_run_list "absent"

# 4. unavailable: auth failure on the first call.
STUB_PR_RC=4 STUB_PR_ERR="HTTP 401: Bad credentials (https://api.github.com/graphql)" \
    _run "${REAL}/pass" 7
assert_equals "auth failure: exit 3"         "3" "$RC"
assert_equals "auth failure: result line"    "result: unavailable" "$(_first)"
assert_contains "auth failure: keeps gh's reason" "HTTP 401: Bad credentials" "$OUT"
_no_run_list "auth failure"

# gh's stderr can carry a branch name: the reason line is stripped like a check
# name, so a bidi override in it cannot reorder what a person reads.
STUB_PR_RC=1 STUB_PR_ERR="no pull requests found for branch \"a$(printf '\342\200\256')b\"" _run "${REAL}/pass"
assert_equals "reason: still unavailable"    "result: unavailable" "$(_first)"
assert_contains "reason: text survives"      "no pull requests found for branch \"ab\"" "$OUT"
assert_equals "reason: U+202E removed" "0" \
    "$(printf '%s' "$OUT" | LC_ALL=C grep -c "$(printf '\342\200\256')")"

# No PR for the branch is a failed query, not absence: it must never open the
# local-evidence path, which keys on `absent` only.
STUB_PR_RC=1 STUB_PR_ERR="no pull requests found for branch \"feat\"" _run "${REAL}/pass"
assert_equals "no PR: exit 3"                "3" "$RC"
assert_equals "no PR: result line"           "result: unavailable" "$(_first)"
assert_contains "no PR: keeps gh's reason"   "no pull requests found" "$OUT"
assert_equals "no PR: current-branch query"  "pr view --json number,headRefOid,url,baseRefName" "$(grep '^pr ' "$LOG" | head -1 | cut -c4-)"
assert_equals "no PR: no page requested"     "0" "$(_gql_lines)"

# --- fork PR (real): read through the base repository ----------------------------
_run "${REAL}/fork" 67941
assert_equals "fork: page read from the base repository" \
    "gql host=github.com owner=nodejs name=node oid=db82f8419a284c4bec58750d227100b54c017bbc after=-" \
    "$(grep '^gql ' "$LOG")"
assert_equals "fork: every node classified (90 check lines)" "90" "$(printf '%s\n' "$OUT" | grep -c '^check: ')"
assert_contains "fork: legacy statuses classified" "StatusContext" "$OUT"
assert_not_contains "fork: nothing unrecognised" "check: unrecognised" "$OUT"

# --- read by SHA: pagination ------------------------------------------------------
# 101 checks: two pages, each requested by the same SHA, the second with the
# first page's cursor. #464 made this unavailable; it is now readable.
_case_paged "${WORK}/p101" 101
_run "${WORK}/p101" 7
assert_equals "101 checks: exit 0"           "0" "$RC"
assert_equals "101 checks: passed"           "result: passed" "$(_first)"
assert_equals "101 checks: 101 check lines"  "101" "$(printf '%s\n' "$OUT" | grep -c '^check: ')"
assert_equals "101 checks: two page requests" "2" "$(_gql_lines)"
assert_equals "101 checks: both pages by the head SHA" "2" "$(grep -c "^gql host=github.com owner=acme name=widgets oid=${SHA7} " "$LOG")"
assert_equals "101 checks: second page uses the first cursor" "1" "$(grep -c ' after=c1$' "$LOG")"

# A failure on the second page is seen (it would have been lost when gh read
# the later page from another commit).
_case_paged "${WORK}/p150f" 150 120
_run "${WORK}/p150f" 7
assert_equals "failure on page two: failed"  "result: failed" "$(_first)"
assert_contains "failure on page two: named" "check: failed CheckRun CI / job-120" "$OUT"

# Exactly 2,000 checks (20 pages) is readable; 2,001 needs a 21st page.
_case_paged "${WORK}/p2000" 2000
_run "${WORK}/p2000" 7
assert_equals "2,000 checks: passed"         "result: passed" "$(_first)"
assert_equals "2,000 checks: 20 pages"       "20" "$(_gql_lines)"
_case_paged "${WORK}/p2001" 2001
_run "${WORK}/p2001" 7
assert_equals "2,001 checks: exit 3"         "3" "$RC"
assert_equals "2,001 checks: unavailable"    "result: unavailable" "$(_first)"
assert_contains "2,001 checks: says why, with the count" "GitHub reports 2001 checks, more than 2,000" "$OUT"
assert_equals "2,001 checks: stops at 20 pages" "20" "$(_gql_lines)"

# The original bug's shape: page one advertises more, the next page is empty.
_case_paged "${WORK}/empty2" 150
jq '.data.repository.object.statusCheckRollup.contexts.nodes = [] | .data.repository.object.statusCheckRollup.contexts.pageInfo.hasNextPage = false' \
    "${WORK}/empty2/page-c1.json" > "${WORK}/x" && mv "${WORK}/x" "${WORK}/empty2/page-c1.json"
_run "${WORK}/empty2" 7
assert_equals "empty later page: exit 3"     "3" "$RC"
assert_equals "empty later page: unavailable" "result: unavailable" "$(_first)"

# Page one advertises more, the next page is empty, and totalCount agrees with
# what was collected: only the empty-page rule catches this (the count check
# cannot), so it is pinned on its own.
_case_paged "${WORK}/empty100" 150
jq '.data.repository.object.statusCheckRollup.contexts.totalCount = 100' "${WORK}/empty100/page-first.json" > "${WORK}/x" && mv "${WORK}/x" "${WORK}/empty100/page-first.json"
jq '.data.repository.object.statusCheckRollup.contexts |= (.totalCount = 100 | .nodes = [] | .pageInfo.hasNextPage = false)' \
    "${WORK}/empty100/page-c1.json" > "${WORK}/x" && mv "${WORK}/x" "${WORK}/empty100/page-c1.json"
_run "${WORK}/empty100" 7
assert_equals "empty later page with a matching count: unavailable" "result: unavailable" "$(_first)"
assert_contains "empty later page: says why" "came back empty" "$OUT"

# totalCount changes between pages.
_case_paged "${WORK}/count" 150
jq '.data.repository.object.statusCheckRollup.contexts.totalCount = 151' "${WORK}/count/page-c1.json" > "${WORK}/x" && mv "${WORK}/x" "${WORK}/count/page-c1.json"
_run "${WORK}/count" 7
assert_equals "total count changed: unavailable" "result: unavailable" "$(_first)"

# Collected count differs from totalCount on a single page.
_case_paged "${WORK}/short" 50
jq '.data.repository.object.statusCheckRollup.contexts.totalCount = 51' "${WORK}/short/page-first.json" > "${WORK}/x" && mv "${WORK}/x" "${WORK}/short/page-first.json"
_run "${WORK}/short" 7
assert_equals "collected fewer than total: unavailable" "result: unavailable" "$(_first)"

# A cursor seen before: the read would loop.
_case_paged "${WORK}/loop" 250
jq '.data.repository.object.statusCheckRollup.contexts.pageInfo.endCursor = "c1"' "${WORK}/loop/page-c1.json" > "${WORK}/x" && mv "${WORK}/x" "${WORK}/loop/page-c1.json"
_run "${WORK}/loop" 7
assert_equals "repeated cursor: unavailable" "result: unavailable" "$(_first)"
assert_equals "repeated cursor: stops reading" "2" "$(_gql_lines)"

# A node ID on two pages.
_case_paged "${WORK}/dup" 150
jq '.data.repository.object.statusCheckRollup.contexts.nodes[0].id = "R0"' "${WORK}/dup/page-c1.json" > "${WORK}/x" && mv "${WORK}/x" "${WORK}/dup/page-c1.json"
_run "${WORK}/dup" 7
assert_equals "duplicate node id: unavailable" "result: unavailable" "$(_first)"

# A cursor that is not a plain token is never passed on. (A dash-led one such as
# --hostname=x would be safe anyway: it travels inside the single argument
# after=<cursor>, never as an argument of its own.)
_case_paged "${WORK}/badcur" 150
jq '.data.repository.object.statusCheckRollup.contexts.pageInfo.endCursor = "bad cursor;x"' "${WORK}/badcur/page-first.json" > "${WORK}/x" && mv "${WORK}/x" "${WORK}/badcur/page-first.json"
_run "${WORK}/badcur" 7
assert_equals "malformed cursor: unavailable" "result: unavailable" "$(_first)"
assert_equals "malformed cursor: no second request" "1" "$(_gql_lines)"

# --- read by SHA: the commit itself ---------------------------------------------
# No data: an all-zeros SHA returned {"data":null} with exit 0 (measured, gh
# 2.106.0); an ordinary unknown SHA returns an object of null, covered below.
_case_paged "${WORK}/nodata" 10
printf '{"data":null}\n' > "${WORK}/nodata/page-first.json"
_run "${WORK}/nodata" 7
assert_equals "data null: exit 3"            "3" "$RC"
assert_equals "data null: unavailable, not absent" "result: unavailable" "$(_first)"

# GraphQL errors next to data (exit 0 here; gh itself exits 1 on errors).
_case_paged "${WORK}/errs" 10
jq '. + {errors:[{message:"something partial"}]}' "${WORK}/errs/page-first.json" > "${WORK}/x" && mv "${WORK}/x" "${WORK}/errs/page-first.json"
_run "${WORK}/errs" 7
assert_equals "errors beside data: unavailable" "result: unavailable" "$(_first)"

# gh exiting non-zero on the page query.
STUB_GQL_RC=1 STUB_GQL_ERR="gh: Something went wrong" _run "${REAL}/pass" 461
assert_equals "page query failed: unavailable" "result: unavailable" "$(_first)"
assert_contains "page query failed: keeps the reason" "Something went wrong" "$OUT"

# The object is missing, is not a Commit, or is another commit.
_case_paged "${WORK}/noobj" 10
jq '.data.repository.object = null' "${WORK}/noobj/page-first.json" > "${WORK}/x" && mv "${WORK}/x" "${WORK}/noobj/page-first.json"
_run "${WORK}/noobj" 7
assert_equals "missing object: unavailable"  "result: unavailable" "$(_first)"
_case_paged "${WORK}/tree" 10
jq '.data.repository.object = {__typename:"Tree"}' "${WORK}/tree/page-first.json" > "${WORK}/x" && mv "${WORK}/x" "${WORK}/tree/page-first.json"
_run "${WORK}/tree" 7
assert_equals "object not a commit: unavailable" "result: unavailable" "$(_first)"
_case_paged "${WORK}/other" 10
jq '.data.repository.object.oid = "0000000000000000000000000000000000000001"' "${WORK}/other/page-first.json" > "${WORK}/x" && mv "${WORK}/x" "${WORK}/other/page-first.json"
_run "${WORK}/other" 7
assert_equals "another commit: unavailable"  "result: unavailable" "$(_first)"

# The repository is not readable.
_case_paged "${WORK}/norepo" 10
jq '.data.repository = null' "${WORK}/norepo/page-first.json" > "${WORK}/x" && mv "${WORK}/x" "${WORK}/norepo/page-first.json"
_run "${WORK}/norepo" 7
assert_equals "repository null: unavailable" "result: unavailable" "$(_first)"

# Page one advertises more but holds nothing.
_case_paged "${WORK}/p1empty" 150
jq '.data.repository.object.statusCheckRollup.contexts.nodes = []' "${WORK}/p1empty/page-first.json" > "${WORK}/x" && mv "${WORK}/x" "${WORK}/p1empty/page-first.json"
_run "${WORK}/p1empty" 7
assert_equals "first page empty but advertising more: unavailable" "result: unavailable" "$(_first)"
assert_equals "first page empty: no second request" "1" "$(_gql_lines)"

# hasNextPage with no cursor.
_case_paged "${WORK}/nocur" 150
jq '.data.repository.object.statusCheckRollup.contexts.pageInfo.endCursor = null' "${WORK}/nocur/page-first.json" > "${WORK}/x" && mv "${WORK}/x" "${WORK}/nocur/page-first.json"
_run "${WORK}/nocur" 7
assert_equals "missing cursor: unavailable" "result: unavailable" "$(_first)"

# A check list that exists but holds no checks yet is not absence: absence opens
# the local-evidence path, and checks may simply not have reported.
_case_paged "${WORK}/zero" 10
jq '.data.repository.object.statusCheckRollup.contexts |= (.totalCount = 0 | .nodes = [])' "${WORK}/zero/page-first.json" > "${WORK}/x" && mv "${WORK}/x" "${WORK}/zero/page-first.json"
_run "${WORK}/zero" 7
assert_equals "empty check list: exit 3" "3" "$RC"
assert_equals "empty check list: unavailable, not absent" "result: unavailable" "$(_first)"

# A rollup that disappears on a later page is not absence.
_case_paged "${WORK}/gone" 150
jq '.data.repository.object.statusCheckRollup = null' "${WORK}/gone/page-c1.json" > "${WORK}/x" && mv "${WORK}/x" "${WORK}/gone/page-c1.json"
_run "${WORK}/gone" 7
assert_equals "rollup gone on page two: unavailable" "result: unavailable" "$(_first)"

# --- read by SHA: identity and the head re-check ---------------------------------
# A GitHub Enterprise host from the PR URL is used for every later call.
_case_from_rollup "${FIX}/pending.json" "${WORK}/ghes" ghe.example.com
_run "${WORK}/ghes" 7
assert_equals "enterprise host: page request uses it" "1" "$(grep -c '^gql host=ghe.example.com owner=acme name=widgets ' "$LOG")"
assert_equals "enterprise host: re-check uses it" "1" "$(grep -c '^pr-recheck pr view 7 --repo ghe.example.com/acme/widgets ' "$LOG")"

# The head moved between resolving the PR and the end of the read.
_case_paged "${WORK}/moved" 10
printf '{"headRefOid":"1111111111111111111111111111111111111111","baseRefName":"main"}\n' > "${WORK}/moved/prview2.json"
_run "${WORK}/moved" 7
assert_equals "head moved: exit 3"           "3" "$RC"
assert_equals "head moved: unavailable"      "result: unavailable" "$(_first)"
assert_contains "head moved: names both SHAs" "${SHA7} -> 1111111111111111111111111111111111111111" "$OUT"

# The re-check itself failing, or returning something unreadable.
STUB_HEAD_RC=1 STUB_HEAD_ERR="HTTP 502" _run "${REAL}/pass" 461
assert_equals "re-check failed: unavailable" "result: unavailable" "$(_first)"
_case_paged "${WORK}/badre" 10
printf 'not json\n' > "${WORK}/badre/prview2.json"
_run "${WORK}/badre" 7
assert_equals "re-check unreadable: unavailable" "result: unavailable" "$(_first)"

# A host with a port: gh api --hostname rejects any colon, so it is refused
# before any page is requested.
_case_paged "${WORK}/port" 10
printf '{"number":7,"headRefOid":"%s","baseRefName":"main","url":"https://ghe.example.com:8443/acme/widgets/pull/7"}\n' "$SHA7" > "${WORK}/port/prview.json"
_run "${WORK}/port" 7
assert_equals "host with a port: unavailable" "result: unavailable" "$(_first)"
assert_equals "host with a port: no page requested" "0" "$(_gql_lines)"

# A PR URL that does not match the PR is never used to build a request.
_case_paged "${WORK}/badurl" 10
printf '{"number":7,"headRefOid":"%s","baseRefName":"main","url":"https://github.com/acme/widgets/pull/8"}\n' "$SHA7" > "${WORK}/badurl/prview.json"
_run "${WORK}/badurl" 7
assert_equals "url for another PR: unavailable" "result: unavailable" "$(_first)"
assert_equals "url for another PR: no page requested" "0" "$(_gql_lines)"
printf '{"number":7,"headRefOid":"%s","baseRefName":"main","url":"https://github.com/acme/wid gets/pull/7"}\n' "$SHA7" > "${WORK}/badurl/prview.json"
_run "${WORK}/badurl" 7
assert_equals "malformed repository in url: unavailable" "result: unavailable" "$(_first)"
printf '{"number":7,"headRefOid":"","baseRefName":"main","url":"https://github.com/acme/widgets/pull/7"}\n' > "${WORK}/badurl/prview.json"
_run "${WORK}/badurl" 7
assert_equals "no head sha: unavailable, not absent" "result: unavailable" "$(_first)"
printf 'not json\n' > "${WORK}/badurl/prview.json"
_run "${WORK}/badurl" 7
assert_equals "unparseable pr view: unavailable" "result: unavailable" "$(_first)"
_case_paged "${WORK}/twodoc" 10
cat "${WORK}/twodoc/page-first.json" "${REAL}/fail/page-first.json" > "${WORK}/x" && mv "${WORK}/x" "${WORK}/twodoc/page-first.json"
_run "${WORK}/twodoc" 7
assert_equals "two documents in a page: unavailable" "result: unavailable" "$(_first)"

# --- classification --------------------------------------------------------------
_case_from_rollup "${FIX}/cancelled.json" "${WORK}/cancelled"
_run "${WORK}/cancelled" 7
assert_equals "cancelled blocks as failed"   "result: failed" "$(_first)"

_case_from_rollup "${FIX}/status-context-failed.json" "${WORK}/scf"
_run "${WORK}/scf" 7
assert_equals "legacy status ERROR: failed"  "result: failed" "$(_first)"
assert_contains "legacy status is listed by context" "check: failed StatusContext ci/jenkins" "$OUT"

_case_from_rollup "${FIX}/status-context-expected.json" "${WORK}/sce"
_run "${WORK}/sce" 7
assert_equals "legacy status EXPECTED: pending" "result: pending" "$(_first)"

_case_from_rollup "${FIX}/skipped-neutral.json" "${WORK}/skn"
_run "${WORK}/skn" 7
assert_equals "skipped/neutral: exit 0"      "0" "$RC"
assert_equals "skipped/neutral: passed"      "result: passed" "$(_first)"
assert_contains "skipped is listed by name"  "check: skipped CheckRun CI / docs-only" "$OUT"
assert_contains "neutral is listed by name"  "check: neutral CheckRun CI / advisory-lint" "$OUT"

# Every reported check skipped or neutral: nothing ran, so it must not read as a
# pass. CI is configured, so it is not `absent` either (absent alone may open the
# local-evidence path).
_case_from_rollup "${FIX}/all-skipped.json" "${WORK}/allsk"
_run "${WORK}/allsk" 7
assert_equals "all skipped: exit 1"          "1" "$RC"
assert_equals "all skipped: result line"     "result: skipped" "$(_first)"
assert_not_contains "all skipped: not labelled as passed" "reported PR checks passed" "$OUT"

# A check run with no workflow (an external app) is readable and labelled by name.
_case_paged "${WORK}/nowf" 1
jq '.data.repository.object.statusCheckRollup.contexts.nodes[0].checkSuite = null' "${WORK}/nowf/page-first.json" > "${WORK}/x" && mv "${WORK}/x" "${WORK}/nowf/page-first.json"
_run "${WORK}/nowf" 7
assert_equals "no workflow: passed"          "result: passed" "$(_first)"
assert_contains "no workflow: labelled by check name" "check: passed CheckRun job-0" "$OUT"

# Table-driven over GitHub's enums (CheckConclusionState, CheckStatusState and
# StatusState, as the GraphQL schema listed them on 2026-12-03): every blocking
# value must block. A glob-free `for` over literal words runs in this shell, so
# the verdicts it records are counted.
_one_run() {  # <__typename> <status-or-state> [conclusion] — writes ${WORK}/one/
    if [ "$1" = "StatusContext" ]; then
        jq -n --arg s "$2" --arg sha "$SHA7" '{headRefOid:$sha,number:7,
            statusCheckRollup:[{__typename:"StatusContext",context:"ci/x",state:$s}]}'
    else
        jq -n --arg st "$2" --arg c "${3:-}" --arg sha "$SHA7" '{headRefOid:$sha,number:7,
            statusCheckRollup:[{__typename:"CheckRun",name:"tests",workflowName:"CI",status:$st,
                                conclusion:(if $c == "" then null else $c end)}]}'
    fi > "${WORK}/one.json"
    rm -rf "${WORK}/one"; _case_from_rollup "${WORK}/one.json" "${WORK}/one"
}
for _c in FAILURE CANCELLED TIMED_OUT ACTION_REQUIRED STARTUP_FAILURE STALE; do
    _one_run CheckRun COMPLETED "$_c"; _run "${WORK}/one" 7
    assert_equals "conclusion ${_c} is failed" "result: failed" "$(_first)"
done
for _s in REQUESTED QUEUED IN_PROGRESS WAITING PENDING; do
    _one_run CheckRun "$_s"; _run "${WORK}/one" 7
    assert_equals "status ${_s} is pending" "result: pending" "$(_first)"
done
for _s in FAILURE ERROR; do
    _one_run StatusContext "$_s"; _run "${WORK}/one" 7
    assert_equals "legacy state ${_s} is failed" "result: failed" "$(_first)"
done
for _s in PENDING EXPECTED; do
    _one_run StatusContext "$_s"; _run "${WORK}/one" 7
    assert_equals "legacy state ${_s} is pending" "result: pending" "$(_first)"
done
_one_run StatusContext SUCCESS; _run "${WORK}/one" 7
assert_equals "legacy state SUCCESS alone passes" "result: passed" "$(_first)"
_one_run CheckRun COMPLETED; _run "${WORK}/one" 7
assert_equals "completed with no conclusion is unrecognised" "result: unavailable" "$(_first)"

_case_from_rollup "${FIX}/unrecognised.json" "${WORK}/unrec"
_run "${WORK}/unrec" 7
assert_equals "unrecognised value: exit 3"   "3" "$RC"
assert_equals "unrecognised value: unavailable" "result: unavailable" "$(_first)"
assert_contains "unrecognised value is named" "check: unrecognised CheckRun CI / new-thing" "$OUT"

_case_from_rollup "${FIX}/failed-and-unrecognised.json" "${WORK}/fandu"
_run "${WORK}/fandu" 7
assert_equals "a definite failure outranks an unrecognised entry" "result: failed" "$(_first)"

# A check name is text anyone with a workflow file can choose; a newline in it
# must not forge a second line.
_case_from_rollup "${FIX}/control-chars.json" "${WORK}/ctl"
_run "${WORK}/ctl" 7
assert_equals "control chars: still failed"  "result: failed" "$(_first)"
assert_equals "control chars: exactly one result line" "1" "$(printf '%s\n' "$OUT" | grep -c '^result:')"

# U+2028/U+2029 can render as a line break, and bidi overrides reorder what a
# person reads; neither is a C0 control. Asserted on the raw UTF-8 bytes.
_case_from_rollup "${FIX}/unicode-separators.json" "${WORK}/uni"
_run "${WORK}/uni" 7
assert_equals "unicode separators: still failed" "result: failed" "$(_first)"
assert_equals "unicode separators: U+2028 removed" "0" \
    "$(printf '%s' "$OUT" | LC_ALL=C grep -c "$(printf '\342\200\250')")"
assert_equals "unicode separators: U+202E removed" "0" \
    "$(printf '%s' "$OUT" | LC_ALL=C grep -c "$(printf '\342\200\256')")"
assert_equals "unicode separators: U+2029 removed" "0" \
    "$(printf '%s' "$OUT" | LC_ALL=C grep -c "$(printf '\342\200\251')")"
assert_equals "unicode separators: U+200B removed" "0" \
    "$(printf '%s' "$OUT" | LC_ALL=C grep -c "$(printf '\342\200\213')")"
assert_equals "unicode separators: U+061C removed" "0" \
    "$(printf '%s' "$OUT" | LC_ALL=C grep -c "$(printf '\330\234')")"
assert_equals "unicode separators: U+FEFF removed" "0" \
    "$(printf '%s' "$OUT" | LC_ALL=C grep -c "$(printf '\357\273\277')")"
assert_equals "unicode separators: U+2066 removed" "0" \
    "$(printf '%s' "$OUT" | LC_ALL=C grep -c "$(printf '\342\201\246')")"
assert_equals "unicode separators: U+202A removed" "0" \
    "$(printf '%s' "$OUT" | LC_ALL=C grep -c "$(printf '\342\200\252')")"
assert_equals "unicode separators: U+0085 removed" "0" \
    "$(printf '%s' "$OUT" | LC_ALL=C grep -c "$(printf '\302\205')")"
assert_contains "unicode separators: the name's text survives" \
    "check: failed CheckRun CI / testsresult: passed" "$OUT"
# The class must be written as \u escapes: raw invisible characters in the
# source are dropped silently by an editor or formatter that normalises them.
# Byte patterns for exactly the stripped ranges (C1, U+200B-200F, U+2028-202E,
# U+2066-2069, U+FEFF, U+061C); a prefix such as e2 80 alone would also match
# the em dashes in the comments.
assert_equals "helper source holds no raw invisible characters" "0" \
    "$(LC_ALL=C grep -c -e "$(printf '\302[\200-\237]')" \
                        -e "$(printf '\342\200[\213-\217\250-\256]')" \
                        -e "$(printf '\342\201[\246-\251]')" \
                        -e "$(printf '\357\273\277')" \
                        -e "$(printf '\330\234')" "$HELPER")"

# --- required contexts (third slice) ------------------------------------------------
# _pol <dir> <refUpdateRule-json> <branchProtectionRule-json> [ref-name] — policy.json
_pol() {
    jq -n --argjson rur "$2" --argjson bp "$3" --arg n "${4:-main}" \
        '{data:{repository:{ref:{name:$n, refUpdateRule:$rur, branchProtectionRule:$bp}}}}' > "$1/policy.json"
}
# _rules <dir> <json array of rules> — rules.json in the `--paginate --slurp` shape
_rules() { jq -n --argjson r "$2" '[$r]' > "$1/rules.json"; }
# _rsc <context> [integration_id] — one ruleset required_status_checks rule
_rsc() {
    if [ -n "${2:-}" ]; then jq -nc --arg c "$1" --argjson i "$2" '{type:"required_status_checks",parameters:{required_status_checks:[{context:$c,integration_id:$i}]}}'
    else jq -nc --arg c "$1" '{type:"required_status_checks",parameters:{required_status_checks:[{context:$c}]}}'; fi
}

# Real: no classic rule visible and no rulesets (this repository).
_run "${REAL}/pass" 461
assert_equals "no policy: still passed"      "result: passed" "$(_first)"
assert_contains "no policy: none discovered, with coverage" \
    "required-head: none discovered; classic policy none visible to this viewer" "$OUT"
assert_contains "no policy: policy line names the base" "policy: base main; rulesets: 0 required contexts" "$OUT"
assert_equals "no policy: base ref read" \
    "policy host=github.com owner=dkpapadopoulos name=auto-claude-skills ref=refs/heads/main" "$(grep '^policy ' "$LOG")"
assert_equals "no policy: rules read for the base, every page" \
    "rules host=github.com path=repos/dkpapadopoulos/auto-claude-skills/rules/branches/main?per_page=100 args=--paginate --slurp" \
    "$(grep '^rules ' "$LOG")"

# Real: a classic rule with no required contexts (nodejs/node).
_run "${REAL}/fork" 67941
assert_contains "classic rule without contexts: names only (0)" "classic: names only (0 contexts, as shown to this viewer)" "$OUT"
assert_contains "classic rule without contexts: none discovered" "required-head: none discovered" "$OUT"

# Real: classic protection visible only as names (cli/cli).
_run "${REAL}/classic" 15213
assert_equals "classic names: passed"        "result: passed" "$(_first)"
assert_contains "classic names: passed by name, source unknown, never any" \
    "required: passed-by-name build (ubuntu-latest) (source unknown; via classic-names)" "$OUT"
assert_not_contains "classic names: not reported as any source" "(any source; via classic-names)" "$OUT"
assert_contains "classic names: summary says the source is not checked" \
    "required-head: all passed (3 of 3; 3 by name only, source not checked)" "$OUT"
assert_contains "classic names: coverage"    "classic: names only (3 contexts, as shown to this viewer)" "$OUT"
assert_contains "classic names: base trunk"  "policy: base trunk;" "$OUT"

# Real: ruleset contexts pinned to apps, and a merge queue (TypeScript).
_run "${REAL}/ruleset" 65779
assert_equals "ruleset: passed"              "result: passed" "$(_first)"
assert_contains "ruleset: pinned app met by that app's check run" \
    "required: passed license/cla (app 95686; via ruleset)" "$OUT"
assert_contains "ruleset: Actions-pinned context" "required: passed required (app 15368; via ruleset)" "$OUT"
assert_contains "ruleset: merge queue reported, not evaluated" "merge queue: present, not evaluated" "$OUT"

# Synthesized: a required context nothing reports is missing, even while another
# check is still running (pending must not hide absent evidence).
_case_from_rollup "${FIX}/pending.json" "${WORK}/rq-missing"
_rules "${WORK}/rq-missing" "[$(_rsc deploy)]"
_run "${WORK}/rq-missing" 7
assert_equals "missing required: exit 1"     "1" "$RC"
assert_equals "missing required: beats pending" "result: missing" "$(_first)"
assert_contains "missing required: named"    "required: missing deploy (any source; via ruleset)" "$OUT"
assert_contains "missing required: summary keeps both" "required-head: incomplete (1 missing)" "$OUT"

# Nothing reported but a context is required: missing, not absent (absent alone
# may open the local-evidence path).
mkdir -p "${WORK}/rq-absent"; cp "${REAL}/absent/prview.json" "${REAL}/absent/page-first.json" "${WORK}/rq-absent/"
_pol "${WORK}/rq-absent" null null; _rules "${WORK}/rq-absent" "[$(_rsc tests)]"
_run "${WORK}/rq-absent" 212
assert_equals "nothing reported, context required: missing" "result: missing" "$(_first)"

# A required context that failed or is still running.
_case_from_rollup "${FIX}/skipped-neutral.json" "${WORK}/rq-fail"
jq '.data.repository.object.statusCheckRollup.contexts.nodes[0].conclusion = "FAILURE"' "${WORK}/rq-fail/page-first.json" > "${WORK}/x" && mv "${WORK}/x" "${WORK}/rq-fail/page-first.json"
_rules "${WORK}/rq-fail" "[$(_rsc tests)]"
_run "${WORK}/rq-fail" 7
assert_equals "required failed: failed"      "result: failed" "$(_first)"
assert_contains "required failed: named"     "required: failed tests (any source; via ruleset)" "$OUT"
_case_from_rollup "${FIX}/pending.json" "${WORK}/rq-pend"
_rules "${WORK}/rq-pend" "[$(_rsc tests)]"
_run "${WORK}/rq-pend" 7
assert_contains "required pending: named"    "required: pending tests (any source; via ruleset)" "$OUT"
assert_equals "required pending: pending"    "result: pending" "$(_first)"

# Skipped and neutral count as passing evidence for a required context, as GitHub
# treats them, while the reported-check result keeps its own meaning.
_case_from_rollup "${FIX}/skipped-neutral.json" "${WORK}/rq-skip"
_rules "${WORK}/rq-skip" "[$(_rsc docs-only)]"
_run "${WORK}/rq-skip" 7
assert_contains "required skipped: passing evidence" "required: passed docs-only (any source; via ruleset)" "$OUT"

# App pinning: another app's run is source-mismatch (blocks as missing); a status,
# or a run with no app, cannot be attributed and is source-unverified.
_case_from_rollup "${FIX}/skipped-neutral.json" "${WORK}/rq-mis"
_rules "${WORK}/rq-mis" "[$(_rsc tests 999)]"
_run "${WORK}/rq-mis" 7
assert_contains "pinned, other app: source-mismatch" "required: source-mismatch tests (app 999; via ruleset)" "$OUT"
assert_equals "pinned, other app: missing"   "result: missing" "$(_first)"
_case_from_rollup "${FIX}/skipped-neutral.json" "${WORK}/rq-unv"
_rules "${WORK}/rq-unv" "[$(_rsc EasyCLA 95686)]"
_run "${WORK}/rq-unv" 7
assert_contains "pinned, only a status: source-unverified" "required: source-unverified EasyCLA (app 95686; via ruleset)" "$OUT"
assert_equals "pinned, only a status: unavailable" "result: unavailable" "$(_first)"
_case_from_rollup "${FIX}/skipped-neutral.json" "${WORK}/rq-noapp"
jq '.data.repository.object.statusCheckRollup.contexts.nodes[0].checkSuite.app = null' "${WORK}/rq-noapp/page-first.json" > "${WORK}/x" && mv "${WORK}/x" "${WORK}/rq-noapp/page-first.json"
_rules "${WORK}/rq-noapp" "[$(_rsc tests 15368)]"
_run "${WORK}/rq-noapp" 7
assert_contains "pinned, run with no app: source-unverified" "required: source-unverified tests (app 15368; via ruleset)" "$OUT"

# Commit-status contexts compare without case, check-run names exactly.
_case_from_rollup "${FIX}/skipped-neutral.json" "${WORK}/rq-case"
_rules "${WORK}/rq-case" "[$(_rsc easycla),$(_rsc TESTS)]"
_run "${WORK}/rq-case" 7
assert_contains "status context matched without case" "required: passed easycla (any source; via ruleset)" "$OUT"
assert_contains "check-run name matched exactly" "required: missing TESTS (any source; via ruleset)" "$OUT"

# An unrecognised state on a required context never counts as passed.
_case_from_rollup "${FIX}/unrecognised.json" "${WORK}/rq-unk"
_rules "${WORK}/rq-unk" "[$(_rsc new-thing)]"
_run "${WORK}/rq-unk" 7
assert_contains "unrecognised required: unknown" "required: unknown new-thing (any source; via ruleset)" "$OUT"
assert_equals "unrecognised required: unavailable" "result: unavailable" "$(_first)"

# Full classic rule (readable by admins) is authoritative: its app constraint is
# kept, the names-only view is not added again, and requiresStatusChecks=false
# means no classic requirement.
_case_from_rollup "${FIX}/skipped-neutral.json" "${WORK}/rq-bp"
_pol "${WORK}/rq-bp" '{"requiredStatusCheckContexts":["tests"]}' '{"requiresStatusChecks":true,"requiredStatusChecks":[{"context":"tests","app":{"databaseId":15368}}]}'
_run "${WORK}/rq-bp" 7
assert_contains "full classic rule: app kept" "required: passed tests (app 15368; via classic)" "$OUT"
assert_not_contains "full classic rule: no names-only duplicate" "via classic-names" "$OUT"
assert_contains "full classic rule: coverage" "classic: full (1 context)" "$OUT"
_pol "${WORK}/rq-bp" '{"requiredStatusCheckContexts":[]}' '{"requiresStatusChecks":false,"requiredStatusChecks":[{"context":"tests","app":null}]}'
_run "${WORK}/rq-bp" 7
assert_contains "classic rule not requiring checks: none discovered" "required-head: none discovered" "$OUT"
_pol "${WORK}/rq-bp" null '{"requiresStatusChecks":true,"requiredStatusChecks":[{"context":"tests","app":null}]}'
_run "${WORK}/rq-bp" 7
assert_contains "classic app null: any source" "required: passed tests (any source; via classic)" "$OUT"

# Required workflows are reported, never reduced to job names.
_case_from_rollup "${FIX}/skipped-neutral.json" "${WORK}/rq-wf"
_rules "${WORK}/rq-wf" '[{"type":"workflows","parameters":{"workflows":[{"path":".github/workflows/x.yml","repository_id":1}]}}]'
_run "${WORK}/rq-wf" 7
assert_contains "required workflow: reported, not evaluated" "required workflows: present, not evaluated" "$OUT"

# The base branch: encoded in the rules path, confirmed to exist, re-checked.
_case_from_rollup "${FIX}/skipped-neutral.json" "${WORK}/rq-base"
jq '.baseRefName = "release/1.0"' "${WORK}/rq-base/prview.json" > "${WORK}/x" && mv "${WORK}/x" "${WORK}/rq-base/prview.json"
_run "${WORK}/rq-base" 7
assert_equals "base with a slash: rules path encoded" "1" "$(grep -c '^rules host=github.com path=repos/acme/widgets/rules/branches/release%2F1.0?per_page=100 ' "$LOG")"
assert_equals "base with a slash: ref qualified" "1" "$(grep -c 'ref=refs/heads/release/1.0$' "$LOG")"
_pol "${WORK}/rq-base" null null "release/1.0"
jq '.data.repository.ref = null' "${WORK}/rq-base/policy.json" > "${WORK}/x" && mv "${WORK}/x" "${WORK}/rq-base/policy.json"
_run "${WORK}/rq-base" 7
assert_equals "base branch not found: unavailable" "result: unavailable" "$(_first)"
assert_contains "base branch not found: says so" "base branch" "$OUT"
_case_from_rollup "${FIX}/skipped-neutral.json" "${WORK}/rq-retarget"
jq '{headRefOid, baseRefName:"develop"}' "${WORK}/rq-retarget/prview.json" > "${WORK}/rq-retarget/prview2.json"
_run "${WORK}/rq-retarget" 7
assert_equals "retargeted during the read: unavailable" "result: unavailable" "$(_first)"
assert_contains "retargeted: names both bases" "main -> develop" "$OUT"

# Policy reads that fail are unavailable: the requirements could not be read.
STUB_POL_RC=1 STUB_POL_ERR="gh: HTTP 502" _run "${REAL}/pass" 461
assert_equals "policy query failed: unavailable" "result: unavailable" "$(_first)"
STUB_RULES_RC=1 STUB_RULES_ERR="gh: HTTP 403" _run "${REAL}/pass" 461
assert_equals "rules call failed: unavailable" "result: unavailable" "$(_first)"
assert_contains "rules call failed: keeps the reason" "HTTP 403" "$OUT"
_case_from_rollup "${FIX}/skipped-neutral.json" "${WORK}/rq-badrules"
printf '{"message":"odd"}\n' > "${WORK}/rq-badrules/rules.json"
_run "${WORK}/rq-badrules" 7
assert_equals "rules not a list of pages: unavailable" "result: unavailable" "$(_first)"
_pol "${WORK}/rq-badrules" null null
jq '. + {errors:[{message:"partial"}]}' "${WORK}/rq-badrules/policy.json" > "${WORK}/x" && mv "${WORK}/x" "${WORK}/rq-badrules/policy.json"
echo '[[]]' > "${WORK}/rq-badrules/rules.json"
_run "${WORK}/rq-badrules" 7
assert_equals "policy with errors: unavailable" "result: unavailable" "$(_first)"

# Review round (9b7bc445). A context known only by name passes by name, with its
# source unchecked (owner decision 2026-12-04), even when only a status reports it.
_case_from_rollup "${FIX}/skipped-neutral.json" "${WORK}/rq-byname"
_pol "${WORK}/rq-byname" '{"requiredStatusCheckContexts":["EasyCLA"]}' null
_run "${WORK}/rq-byname" 7
assert_equals "name-only status: exit 0"     "0" "$RC"
assert_contains "name-only status: passed by name" "required: passed-by-name EasyCLA (source unknown; via classic-names)" "$OUT"
assert_contains "name-only status: reason says source not checked" "their source is not checked" "$OUT"

# A required-workflow or code-scanning rule means checks are expected: a head with
# no checks is then missing, never absent (absent may open the local path).
for _t in workflows code_scanning; do
    mkdir -p "${WORK}/rq-${_t}"; cp "${REAL}/absent/prview.json" "${REAL}/absent/page-first.json" "${WORK}/rq-${_t}/"
    _pol "${WORK}/rq-${_t}" null null; _rules "${WORK}/rq-${_t}" "[{\"type\":\"${_t}\",\"parameters\":{}}]"
    _run "${WORK}/rq-${_t}" 212
    assert_equals "${_t} rule, nothing reported: missing, not absent" "result: missing" "$(_first)"
done
assert_contains "code scanning: reported, not evaluated" "code scanning: present, not evaluated" "$OUT"

# The same context pinned to two apps is two requirements; one unmet one blocks.
_case_from_rollup "${FIX}/skipped-neutral.json" "${WORK}/rq-twoapps"
_rules "${WORK}/rq-twoapps" "[$(_rsc tests 15368),$(_rsc tests 999)]"
_run "${WORK}/rq-twoapps" 7
assert_contains "two apps: the met one"      "required: passed tests (app 15368; via ruleset)" "$OUT"
assert_contains "two apps: the unmet one"    "required: source-mismatch tests (app 999; via ruleset)" "$OUT"
assert_equals "two apps: missing"            "result: missing" "$(_first)"

# The same pinned context from two rulesets is counted once.
_case_from_rollup "${FIX}/skipped-neutral.json" "${WORK}/rq-dup"
_rules "${WORK}/rq-dup" "[$(_rsc tests 15368),$(_rsc tests 15368)]"
_run "${WORK}/rq-dup" 7
assert_contains "duplicate ruleset context: counted once" "rulesets: 1 required context;" "$OUT"
assert_equals "duplicate ruleset context: one line" "1" "$(printf '%s\n' "$OUT" | grep -c '^required: ')"

# Validators: each malformed policy or rules shape is unavailable.
_case_from_rollup "${FIX}/skipped-neutral.json" "${WORK}/rq-val"
_pol "${WORK}/rq-val" null null "other"
_run "${WORK}/rq-val" 7
assert_equals "policy for another branch: unavailable" "result: unavailable" "$(_first)"
_pol "${WORK}/rq-val" '{"requiredStatusCheckContexts":[1]}' null
_run "${WORK}/rq-val" 7
assert_equals "classic names not strings: unavailable" "result: unavailable" "$(_first)"
assert_contains "classic names not strings: the validator says why" "classic rule names are unreadable" "$OUT"
_pol "${WORK}/rq-val" null '{"requiresStatusChecks":true,"requiredStatusChecks":[{"context":"tests","app":{"databaseId":"x"}}]}'
_run "${WORK}/rq-val" 7
assert_equals "classic app id not a number: unavailable" "result: unavailable" "$(_first)"
assert_contains "classic app id not a number: the validator says why" "the classic rule is unreadable" "$OUT"
_pol "${WORK}/rq-val" null null
echo '[[{"parameters":{}}]]' > "${WORK}/rq-val/rules.json"
_run "${WORK}/rq-val" 7
assert_equals "rule without a type: unavailable" "result: unavailable" "$(_first)"
_rules "${WORK}/rq-val" '[{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"tests","integration_id":"x"}]}}]'
_run "${WORK}/rq-val" 7
assert_equals "integration_id not a number: unavailable" "result: unavailable" "$(_first)"
assert_contains "integration_id not a number: the validator says why" "a required-status-checks rule is unreadable" "$OUT"

# A base name with a bidi override is stripped wherever it is printed.
_case_from_rollup "${FIX}/skipped-neutral.json" "${WORK}/rq-bidi"
jq --arg b "rel$(printf '\342\200\256')ease" '.baseRefName = $b' "${WORK}/rq-bidi/prview.json" > "${WORK}/x" && mv "${WORK}/x" "${WORK}/rq-bidi/prview.json"
_pol "${WORK}/rq-bidi" null null "elsewhere"
_run "${WORK}/rq-bidi" 7
assert_equals "bidi base: unavailable"       "result: unavailable" "$(_first)"
assert_equals "bidi base: U+202E stripped from the reason" "0" \
    "$(printf '%s' "$OUT" | LC_ALL=C grep -c "$(printf '\342\200\256')")"

# --- arguments -----------------------------------------------------------------
# One argument, so the count check cannot refuse it: only the number check can.
_run "${REAL}/pass" --repo=evil/repo
assert_equals "flag-shaped argument refused: exit 3" "3" "$RC"
assert_equals "flag-shaped argument: gh never called" "0" "$(grep -c . "$LOG")"
_run "${REAL}/pass" 7 8
assert_equals "two arguments refused: exit 3" "3" "$RC"
_run "${REAL}/pass" 007
assert_equals "leading-zero number refused: exit 3" "3" "$RC"

# --- missing tools ------------------------------------------------------------------
# A PATH directory holding symlinks to exactly the tools the helper uses, gh
# excluded. Never a system directory: on a Linux host gh may live in /usr/bin.
# Each tool is linked alone, never its directory (a sibling would leak in).
NOGH="${WORK}/nogh"
mkdir -p "$NOGH"
for _t in jq mktemp head tr cut rm; do
    _p="$(command -v "$_t")" && ln -s "$_p" "${NOGH}/${_t}"
done
if PATH="$NOGH" command -v gh >/dev/null 2>&1 || ! PATH="$NOGH" command -v jq >/dev/null 2>&1; then
    _record_fail "no gh: precondition" "the tool dir must resolve jq and not gh"
else
    OUT="$(PATH="$NOGH" "$BASH_BIN" "$HELPER" 7 < /dev/null 2>/dev/null)"; RC=$?
    assert_equals "no gh: exit 3"            "3" "$RC"
    assert_equals "no gh: unavailable"       "result: unavailable" "$(_first)"
    assert_contains "no gh: says gh is missing, not jq" "gh is not installed" "$OUT"
fi

print_summary
exit $?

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
#
# Fourth slice (.release-policy.yml): each real case also holds file.json, the
# real FILE.graphql response for that repository (captured 2026-12-04; none of
# them has the file), and policy.json was recaptured with the base tip commit
# (identical to the earlier capture apart from that field). Fifth slice: every
# file.json and blob-envelope.json was recaptured on 2026-12-04 with the verify
# field added to FILE.graphql (identical apart from that field; this repository's
# tip has a .verify.yml, the three outside repositories have none). blob-envelope.json is
# a real response for a file that exists (this repository's .verify.yml);
# `_relpol` puts a synthesized policy text into it.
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
assert_equals "fixture tip query is the helper's tip query" \
    "$(tr -d ' \n' < "${REAL}/TIP.graphql")" \
    "$(sed -n "/^TIP_QUERY='/,/^'/p" "$HELPER" | sed '1s/^TIP_QUERY=.//;$d' | tr -d ' \n')"
assert_equals "fixture file query is the helper's file query" \
    "$(tr -d ' \n' < "${REAL}/FILE.graphql")" \
    "$(sed -n "/^FILE_QUERY='/,/^'/p" "$HELPER" | sed '1s/^FILE_QUERY=.//;$d' | tr -d ' \n')"
assert_equals "fixture merge query is the helper's merge query" \
    "$(tr -d ' \n' < "${REAL}/MERGE.graphql")" \
    "$(sed -n "/^MERGE_QUERY='/,/^'/p" "$HELPER" | sed '1s/^MERGE_QUERY=.//;$d' | tr -d ' \n')"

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
#   file.json        optional: the release-policy file response (default: the
#                    base tip has no .release-policy.yml, nor has the head)
#   tip.json         optional: the final base-tip re-read (default: the tip of
#                    policy.json, else STUB_TIP, in the shape of the real
#                    tip-envelope.json, which a cell pins)
# STUB_PR_RC/STUB_PR_ERR fail the first `pr view`, STUB_HEAD_RC/STUB_HEAD_ERR the
# re-check, STUB_GQL_RC/STUB_GQL_ERR every page query, STUB_POL_RC/STUB_POL_ERR the
# policy query, STUB_FILE_RC/STUB_FILE_ERR the release-policy file query,
# STUB_RULES_RC/STUB_RULES_ERR the rules call. The default base tip is STUB_TIP.
# `run list` always claims a green run.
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
        host="-"; owner="-"; name="-"; oid="-"; after="-"; ref="-"; at="-"; prx="-"; vy="-"; tipref="-"; num="-"
        while [ $# -gt 0 ]; do
            case "$1" in
                --hostname) host="$2"; shift 2 ;;
                -f|-F)
                    case "$2" in
                        num=*)   num="${2#num=}" ;;
                        owner=*) owner="${2#owner=}" ;;
                        name=*)  name="${2#name=}" ;;
                        oid=*)   oid="${2#oid=}" ;;
                        after=*) after="${2#after=}" ;;
                        ref=*)   ref="${2#ref=}" ;;
                        at=*)    at="${2#at=}" ;;
                        pr=*)    prx="${2#pr=}" ;;
                        vy=*)    vy="${2#vy=}" ;;
                        tipref=*) tipref="${2#tipref=}" ;;
                    esac
                    shift 2 ;;
                *) shift ;;
            esac
        done
        if [ "$tipref" != "-" ]; then
            printf 'tip host=%s owner=%s name=%s ref=%s\n' "$host" "$owner" "$name" "$tipref" >> "$STUB_LOG"
            if [ "${STUB_TIPQ_RC:-0}" != "0" ]; then printf '%s\n' "${STUB_TIPQ_ERR:-}" >&2; exit "$STUB_TIPQ_RC"; fi
            if [ -f "${STUB_CASE}/tip.json" ]; then cat "${STUB_CASE}/tip.json"; exit 0; fi
            if [ -f "${STUB_CASE}/policy.json" ]; then t="$(jq -r '.data.repository.ref.target.oid' "${STUB_CASE}/policy.json")"; else t="$STUB_TIP"; fi
            jq -n --arg t "$t" --arg n "${tipref#refs/heads/}" '{data:{repository:{ref:{name:$n, target:{__typename:"Commit", oid:$t}}}}}'
            exit 0
        fi
        if [ "$at" != "-" ]; then
            printf 'file host=%s owner=%s name=%s oid=%s at=%s pr=%s vy=%s\n' "$host" "$owner" "$name" "$oid" "$at" "$prx" "$vy" >> "$STUB_LOG"
            if [ "${STUB_FILE_RC:-0}" != "0" ]; then printf '%s\n' "${STUB_FILE_ERR:-}" >&2; exit "$STUB_FILE_RC"; fi
            if [ -f "${STUB_CASE}/file.json" ]; then cat "${STUB_CASE}/file.json"
            else jq -n --arg o "$oid" '{data:{repository:{commit:{__typename:"Commit", oid:$o}, base:null, head:null, verify:null}}}'; fi
            exit 0
        fi
        if [ "$ref" != "-" ]; then
            printf 'policy host=%s owner=%s name=%s ref=%s\n' "$host" "$owner" "$name" "$ref" >> "$STUB_LOG"
            if [ "${STUB_POL_RC:-0}" != "0" ]; then printf '%s\n' "${STUB_POL_ERR:-}" >&2; exit "$STUB_POL_RC"; fi
            if [ -f "${STUB_CASE}/policy.json" ]; then cat "${STUB_CASE}/policy.json"
            else jq -n --arg r "${ref#refs/heads/}" --arg tip "$STUB_TIP" '{data:{repository:{ref:{name:$r, target:{__typename:"Commit", oid:$tip}, refUpdateRule:null, branchProtectionRule:null}}}}'; fi
            exit 0
        fi
        if [ "$num" != "-" ]; then
            # The test merge commit query (sixth slice). Read k is served from
            # merge-<k>.json when the case has it, else merge.json, else a default:
            # open, mergeable, merge commit MERGE0 with parents [tip, head].
            k=$(( $(grep -c '^merge ' "$STUB_LOG") + 1 ))
            printf 'merge host=%s owner=%s name=%s num=%s\n' "$host" "$owner" "$name" "$num" >> "$STUB_LOG"
            if [ "${STUB_MERGE_RC:-0}" != "0" ]; then printf '%s\n' "${STUB_MERGE_ERR:-}" >&2; exit "$STUB_MERGE_RC"; fi
            if [ -f "${STUB_CASE}/merge-${k}.json" ]; then cat "${STUB_CASE}/merge-${k}.json"; exit 0; fi
            if [ -f "${STUB_CASE}/merge.json" ]; then cat "${STUB_CASE}/merge.json"; exit 0; fi
            if [ -f "${STUB_CASE}/policy.json" ]; then t="$(jq -r '.data.repository.ref.target.oid' "${STUB_CASE}/policy.json")"; else t="$STUB_TIP"; fi
            jq -n --arg t "$t" --arg h "$(jq -r '.headRefOid' "${STUB_CASE}/prview.json")" --arg m "$STUB_MERGE0" \
                '{data:{repository:{pullRequest:{state:"OPEN", mergeable:"MERGEABLE", headRefOid:$h,
                  potentialMergeCommit:{oid:$m, parents:{totalCount:2, nodes:[{oid:$t},{oid:$h}]}}}}}}'
            exit 0
        fi
        # A page for any commit other than the PR head is a test-merge-commit page:
        # logged as mgql, served from merge/page-*.json, default no checks at all.
        if [ "$oid" != "$(jq -r '.headRefOid' "${STUB_CASE}/prview.json" 2>/dev/null)" ]; then
            printf 'mgql host=%s owner=%s name=%s oid=%s after=%s\n' "$host" "$owner" "$name" "$oid" "$after" >> "$STUB_LOG"
            if [ "${STUB_MGQL_RC:-0}" != "0" ]; then printf '%s\n' "${STUB_MGQL_ERR:-}" >&2; exit "$STUB_MGQL_RC"; fi
            if [ "$after" = "-" ]; then f="${STUB_CASE}/merge/page-first.json"; else f="${STUB_CASE}/merge/page-${after}.json"; fi
            if [ -f "$f" ]; then cat "$f"; exit 0; fi
            [ "$after" = "-" ] || { echo "stub gh: no merge page for cursor ${after}" >&2; exit 98; }
            jq -n --arg o "$oid" '{data:{repository:{object:{__typename:"Commit", oid:$o, statusCheckRollup:null}}}}'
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

# date and wc stubs (#462 hardening). The helper reads the clock with `date -u +%s`
# and the record's size with `wc -c`. STUB_NOW fixes the clock for one run (it
# replaced the DEPLOY_GATE_NOW seam that shipped in the helper); STUB_DATE_RC makes
# date exit non-zero after printing; STUB_WC_FAIL makes wc print a size and fail.
# Anything else goes to the real tool, by the absolute path captured here.
_REAL_DATE="$(command -v date)"; _REAL_WC="$(command -v wc)"
cat > "${STUB}/date" <<EOF
#!/bin/bash
if [ -n "\${STUB_NOW:-}" ] && [ "\$*" = "-u +%s" ]; then printf '%s\n' "\$STUB_NOW"; exit "\${STUB_DATE_RC:-0}"; fi
exec '${_REAL_DATE}' "\$@"
EOF
cat > "${STUB}/wc" <<EOF
#!/bin/bash
if [ -n "\${STUB_WC_FAIL:-}" ]; then echo 10; exit 1; fi
exec '${_REAL_WC}' "\$@"
EOF
# sleep stub (sixth slice): the helper waits between mergeability reads; the stub
# logs the wait and returns at once.
cat > "${STUB}/sleep" <<'EOF'
#!/bin/bash
printf 'sleep %s\n' "$*" >> "${STUB_LOG:-/dev/null}"
exit 0
EOF
chmod +x "${STUB}/date" "${STUB}/wc" "${STUB}/sleep"

# The helper's contract is bash 3.2 (`#!/bin/bash` on macOS); a `bash` resolved
# through PATH may be a newer Homebrew bash that never exercises it.
BASH_BIN=/bin/bash
[ -x "$BASH_BIN" ] || BASH_BIN="$(command -v bash)"

# _run <case-dir> [helper args...] — sets OUT and RC. RUN_DIR (working directory),
# RUN_HOME and RUN_NOW (the date stub's fixed clock) are optional; HELPER may be
# overridden for one call (a mutant copy).
_run() {
    local c="$1"; shift
    : > "$LOG"
    OUT="$(cd "${RUN_DIR:-.}" && HOME="${RUN_HOME:-$HOME}" STUB_NOW="${RUN_NOW:-}" STUB_DATE_RC="${STUB_DATE_RC:-0}" \
           STUB_WC_FAIL="${STUB_WC_FAIL:-}" STUB_LOG="$LOG" STUB_CASE="$c" \
           STUB_PR_RC="${STUB_PR_RC:-0}" STUB_PR_ERR="${STUB_PR_ERR:-}" \
           STUB_HEAD_RC="${STUB_HEAD_RC:-0}" STUB_HEAD_ERR="${STUB_HEAD_ERR:-}" \
           STUB_GQL_RC="${STUB_GQL_RC:-0}" STUB_GQL_ERR="${STUB_GQL_ERR:-}" \
           STUB_POL_RC="${STUB_POL_RC:-0}" STUB_POL_ERR="${STUB_POL_ERR:-}" \
           STUB_RULES_RC="${STUB_RULES_RC:-0}" STUB_RULES_ERR="${STUB_RULES_ERR:-}" \
           STUB_FILE_RC="${STUB_FILE_RC:-0}" STUB_FILE_ERR="${STUB_FILE_ERR:-}" STUB_TIP="$TIP0" \
           STUB_TIPQ_RC="${STUB_TIPQ_RC:-0}" STUB_TIPQ_ERR="${STUB_TIPQ_ERR:-}" \
           STUB_MERGE0="$MERGE0" STUB_MERGE_RC="${STUB_MERGE_RC:-0}" STUB_MERGE_ERR="${STUB_MERGE_ERR:-}" \
           STUB_MGQL_RC="${STUB_MGQL_RC:-0}" STUB_MGQL_ERR="${STUB_MGQL_ERR:-}" \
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
TIP0=ba5eba11ba5eba11ba5eba11ba5eba11ba5eba11   # the stub's default base tip
MERGE0=3e4e3e4e3e4e3e4e3e4e3e4e3e4e3e4e3e4e3e4e  # the stub's default test merge commit

# _relpol <dir> <policy-text> [head] [verify] — file.json: <policy-text> as the base tip's
# .release-policy.yml, in the real envelope (blob-envelope.json). The tip comes
# from the case's policy.json when it has one, else TIP0. [head] is the head's
# copy: "same" (default), "none", or a blob id. [verify] is the tip's .verify.yml:
# "keep" (default: the envelope's real one), "none", or a blob id.
_relpol() {
    local dir="$1" txt="$2" head="${3:-same}" vy="${4:-keep}" tip blob
    mkdir -p "$dir"
    if [ -f "${dir}/policy.json" ]; then tip="$(jq -r '.data.repository.ref.target.oid' "${dir}/policy.json")"; else tip="$TIP0"; fi
    blob="$(printf '%s' "$txt" | git hash-object --stdin)"
    jq --arg t "$txt" --arg tip "$tip" --arg blob "$blob" --arg head "$head" --arg vy "$vy" '
        .data.repository.commit.oid = $tip
        | (if $vy == "keep" then . elif $vy == "none" then .data.repository.verify = null
           else .data.repository.verify = {__typename:"Blob", oid:$vy} end)
        | .data.repository.base |= (.text = $t | .oid = $blob | .byteSize = ($t | utf8bytelength))
        | .data.repository.head = (if $head == "same" then {__typename:"Blob", oid:$blob}
                                   elif $head == "none" then null
                                   else {__typename:"Blob", oid:$head} end)' \
        "${REAL}/blob-envelope.json" > "${dir}/file.json"
}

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

# --- green control (real checks, a declared release check) ----------------------
# Real PR 461 with a release policy that declares its Done Gates check (app 15368,
# GitHub Actions). Without a declared or required check the same PR is
# `unconfigured` (below): passed needs something to be required.
mkdir -p "${WORK}/green"; cp "${REAL}/pass/prview.json" "${REAL}/pass/page-first.json" "${REAL}/pass/policy.json" "${REAL}/pass/rules.json" "${WORK}/green/"
_relpol "${WORK}/green" $'version: 1\nchecks:\n  additional:\n    - context: Done Gates\n      app_id: 15368\n'
_run "${WORK}/green" 461
assert_equals "pass: exit 0"                 "0" "$RC"
assert_equals "pass: result line"            "result: passed" "$(_first)"
assert_contains "pass: head sha"             "head: 335239fbc10b62eb697842871ebd9a14525e68c8" "$OUT"
assert_contains "pass: labelled as configured release evidence" \
    "reason: configured release evidence satisfied: candidate 335239fbc10b62eb697842871ebd9a14525e68c8, policy main at 874a333fdc208920565f795258667e5b57158a1c" "$OUT"
assert_contains "pass: an evidence report, not authorization" "an evidence report, not deployment authorization" "$OUT"
assert_not_contains "pass: no GO" " GO" "$OUT"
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
assert_contains "pass: declared check has head evidence" \
    "required: passed Done Gates (app 15368; via release policy)" "$OUT"
assert_contains "pass: release policy read at the base tip" \
    "release-policy: base main at 874a333fdc208920565f795258667e5b57158a1c: version 1, 1 additional check" "$OUT"
assert_equals "pass: policy file read at the base tip, head copy by the head SHA" \
    "file host=github.com owner=dkpapadopoulos name=auto-claude-skills oid=874a333fdc208920565f795258667e5b57158a1c at=874a333fdc208920565f795258667e5b57158a1c:.release-policy.yml pr=335239fbc10b62eb697842871ebd9a14525e68c8:.release-policy.yml vy=874a333fdc208920565f795258667e5b57158a1c:.verify.yml" \
    "$(grep '^file ' "$LOG")"
assert_not_contains "pass: an unchanged policy is not reported as changed" "release-policy-change:" "$OUT"
_no_run_list "pass"

# 5. A vacuous pass (real): every check passed, but nothing is required or declared
# (this repository: no ruleset, no visible classic rule, no .release-policy.yml).
_run "${REAL}/pass" 461
assert_equals "nothing required: exit 1"     "1" "$RC"
assert_equals "nothing required: unconfigured, not passed" "result: unconfigured" "$(_first)"
assert_contains "nothing required: says so" "no release-check policy configured" "$OUT"
assert_contains "nothing required: says what it could see" "classic policy none visible to this viewer" "$OUT"
assert_not_contains "nothing required: not labelled as passed" "configured release evidence satisfied" "$OUT"
assert_contains "nothing required: no file at the base tip" \
    "release-policy: base main at 874a333fdc208920565f795258667e5b57158a1c: no .release-policy.yml (hosted verification, no additional checks)" "$OUT"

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

# 3. no checks (real): a commit with no checks returns a null rollup. With nothing
# required it is unconfigured (fifth slice: `absent` and exit 2 are retired).
_run "${REAL}/absent" 212
assert_equals "no checks: exit 1"            "1" "$RC"
assert_equals "no checks: unconfigured"      "result: unconfigured" "$(_first)"
assert_contains "no checks: may not have reported yet" \
    "reason: no checks are reported on this commit (they may not have reported yet), and no release-check policy configured" "$OUT"
_no_run_list "no checks"
assert_equals "the helper never prints result: absent" "0" "$(grep -c 'result: absent' "$HELPER")"
assert_equals "the helper never exits 2" "0" "$(grep -cE '\bexit 2\b' "$HELPER")"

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
# local path.
STUB_PR_RC=1 STUB_PR_ERR="no pull requests found for branch \"feat\"" _run "${REAL}/pass"
assert_equals "no PR: exit 3"                "3" "$RC"
assert_equals "no PR: result line"           "result: unavailable" "$(_first)"
assert_contains "no PR: keeps gh's reason"   "no pull requests found" "$OUT"
assert_contains "no PR: says a pull request is required" "reason: pr_required: " "$OUT"
assert_equals "no PR: no policy or file read" "0" "$(grep -c '^policy \|^file \|^tip ' "$LOG")"
assert_equals "no PR: current-branch query"  "pr view --json number,headRefOid,url,baseRefName" "$(grep '^pr ' "$LOG" | head -1 | cut -c4-)"
assert_equals "no PR: no page requested"     "0" "$(_gql_lines)"
# Any other failure of the current-branch lookup is not pr_required.
STUB_PR_RC=1 STUB_PR_ERR="HTTP 502: Bad Gateway" _run "${REAL}/pass"
assert_not_contains "PR lookup outage: not pr_required" "pr_required" "$OUT"
# A named PR that cannot be read is not pr_required either.
STUB_PR_RC=1 STUB_PR_ERR="no pull requests found for branch \"feat\"" _run "${REAL}/pass" 461
assert_not_contains "named PR: not pr_required" "pr_required" "$OUT"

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
_relpol "${WORK}/p101" $'version: 1\nchecks:\n  additional:\n    - context: job-100\n      app_id: null\n'
_run "${WORK}/p101" 7
assert_equals "101 checks: exit 0"           "0" "$RC"
assert_equals "101 checks: passed"           "result: passed" "$(_first)"
assert_equals "101 checks: 101 check lines"  "101" "$(printf '%s\n' "$OUT" | grep -c '^check: ')"
assert_equals "101 checks: two page requests" "2" "$(_gql_lines)"
assert_equals "101 checks: both pages by the head SHA" "2" "$(grep -c "^gql host=github.com owner=acme name=widgets oid=${SHA7} " "$LOG")"
assert_equals "101 checks: second page uses the first cursor" "1" "$(grep -c ' after=c1$' "$LOG")"
assert_contains "101 checks: a declared check on page two is found" "required: passed job-100 (any source; via release policy)" "$OUT"

# A failure on the second page is seen (it would have been lost when gh read
# the later page from another commit).
_case_paged "${WORK}/p150f" 150 120
_run "${WORK}/p150f" 7
assert_equals "failure on page two: failed"  "result: failed" "$(_first)"
assert_contains "failure on page two: named" "check: failed CheckRun CI / job-120" "$OUT"

# Exactly 2,000 checks (20 pages) is readable; 2,001 needs a 21st page.
_case_paged "${WORK}/p2000" 2000
_relpol "${WORK}/p2000" $'version: 1\nchecks:\n  additional:\n    - context: job-1999\n      app_id: null\n'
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
_relpol "${WORK}/skn" $'version: 1\nchecks:\n  additional:\n    - context: tests\n      app_id: null\n'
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
assert_not_contains "all skipped: not labelled as passed" "configured release evidence satisfied" "$OUT"

# A check run with no workflow (an external app) is readable and labelled by name.
_case_paged "${WORK}/nowf" 1
jq '.data.repository.object.statusCheckRollup.contexts.nodes[0].checkSuite = null' "${WORK}/nowf/page-first.json" > "${WORK}/x" && mv "${WORK}/x" "${WORK}/nowf/page-first.json"
_relpol "${WORK}/nowf" $'version: 1\nchecks:\n  additional:\n    - context: job-0\n      app_id: null\n'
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
_one_run StatusContext SUCCESS; _relpol "${WORK}/one" $'version: 1\nchecks:\n  additional:\n    - context: ci/x\n      app_id: null\n'; _run "${WORK}/one" 7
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
    jq -n --argjson rur "$2" --argjson bp "$3" --arg n "${4:-main}" --arg tip "$TIP0" \
        '{data:{repository:{ref:{name:$n, target:{__typename:"Commit", oid:$tip}, refUpdateRule:$rur, branchProtectionRule:$bp}}}}' > "$1/policy.json"
}
# _rules <dir> <json array of rules> — rules.json in the `--paginate --slurp` shape
_rules() { jq -n --argjson r "$2" '[$r]' > "$1/rules.json"; }
# _rsc <context> [integration_id] — one ruleset required_status_checks rule
_rsc() {
    if [ -n "${2:-}" ]; then jq -nc --arg c "$1" --argjson i "$2" '{type:"required_status_checks",parameters:{required_status_checks:[{context:$c,integration_id:$i}]}}'
    else jq -nc --arg c "$1" '{type:"required_status_checks",parameters:{required_status_checks:[{context:$c}]}}'; fi
}

# Real: no classic rule visible, no rulesets and no release policy (this repository).
_run "${REAL}/pass" 461
assert_equals "no policy: unconfigured"      "result: unconfigured" "$(_first)"
assert_contains "no policy: none discovered, with coverage" \
    "required-head: none discovered; classic policy none visible to this viewer; release policy declares none" "$OUT"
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
assert_equals "base with a slash: ref qualified" "1" "$(grep -c '^policy .*ref=refs/heads/release/1.0$' "$LOG")"
assert_equals "base with a slash: tip re-read qualified" "1" "$(grep -c '^tip .*ref=refs/heads/release/1.0$' "$LOG")"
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

# --- release policy (fourth slice): .release-policy.yml at the base tip --------------
# _decl <context> <app_id|null> [<context> <app_id|null> ...] — a version 1 policy text.
_decl() {
    local s='version: 1
checks:
  additional:
'
    while [ $# -ge 2 ]; do
        s="${s}    - context: '${1}'
      app_id: ${2}
"
        shift 2
    done
    printf '%s' "$s"
}

# A declared check that nothing reports is missing, even while another check runs.
_case_from_rollup "${FIX}/pending.json" "${WORK}/rp-missing"
_relpol "${WORK}/rp-missing" "$(_decl deploy null)"
_run "${WORK}/rp-missing" 7
assert_equals "declared, not reported: exit 1" "1" "$RC"
assert_equals "declared, not reported: missing" "result: missing" "$(_first)"
assert_contains "declared, not reported: named, via the release policy" \
    "required: missing deploy (any source; via release policy)" "$OUT"

# Declared and nothing reported at all: missing, not absent.
mkdir -p "${WORK}/rp-absent"; cp "${REAL}/absent/prview.json" "${REAL}/absent/page-first.json" "${WORK}/rp-absent/"
_relpol "${WORK}/rp-absent" "$(_decl tests null)"
_run "${WORK}/rp-absent" 212
assert_equals "declared, nothing reported: missing, not absent" "result: missing" "$(_first)"

# A declaration never weakens a pin: a ruleset pins tests to app 15368, the policy
# declares tests for any source, and only app 999 reports it. Both requirements
# are kept; the pinned one is source-mismatch, so the result is not passed.
_case_from_rollup "${FIX}/skipped-neutral.json" "${WORK}/rp-pin"
jq '.data.repository.object.statusCheckRollup.contexts.nodes[0].checkSuite.app.databaseId = 999' "${WORK}/rp-pin/page-first.json" > "${WORK}/x" && mv "${WORK}/x" "${WORK}/rp-pin/page-first.json"
_rules "${WORK}/rp-pin" "[$(_rsc tests 15368)]"
_relpol "${WORK}/rp-pin" "$(_decl tests null)"
_run "${WORK}/rp-pin" 7
assert_equals "declared any next to a pin: missing" "result: missing" "$(_first)"
assert_contains "declared any next to a pin: the pin is kept" "required: source-mismatch tests (app 15368; via ruleset)" "$OUT"
assert_contains "declared any next to a pin: the declaration is evaluated too" "required: passed tests (any source; via release policy)" "$OUT"

# The same context and source from both: one requirement, both sources named.
_case_from_rollup "${FIX}/skipped-neutral.json" "${WORK}/rp-both"
_rules "${WORK}/rp-both" "[$(_rsc tests 15368)]"
_relpol "${WORK}/rp-both" "$(_decl tests 15368)"
_run "${WORK}/rp-both" 7
assert_equals "declared and required alike: passed" "result: passed" "$(_first)"
assert_contains "declared and required alike: one line, both sources" "required: passed tests (app 15368; via release policy, ruleset)" "$OUT"
assert_equals "declared and required alike: counted once" "1" "$(printf '%s\n' "$OUT" | grep -c '^required: ')"

# A declared app pin is honoured: another app's run is source-mismatch.
_case_from_rollup "${FIX}/skipped-neutral.json" "${WORK}/rp-dpin"
_relpol "${WORK}/rp-dpin" "$(_decl tests 4242)"
_run "${WORK}/rp-dpin" 7
assert_equals "declared pin, other app: missing" "result: missing" "$(_first)"
assert_contains "declared pin, other app: source-mismatch" "required: source-mismatch tests (app 4242; via release policy)" "$OUT"

# A declared context matches a commit status without case.
_case_from_rollup "${FIX}/skipped-neutral.json" "${WORK}/rp-sc"
_relpol "${WORK}/rp-sc" "$(_decl 'easycla' null)"
_run "${WORK}/rp-sc" 7
assert_contains "declared status context: matched without case" "required: passed easycla (any source; via release policy)" "$OUT"

# An explicit empty list is a policy that declares nothing: still unconfigured.
_case_from_rollup "${FIX}/skipped-neutral.json" "${WORK}/rp-empty"
_relpol "${WORK}/rp-empty" 'version: 1
checks:
  additional: []
'
_run "${WORK}/rp-empty" 7
assert_equals "empty declared list: unconfigured" "result: unconfigured" "$(_first)"
assert_contains "empty declared list: policy line" "version 1, 0 additional checks" "$OUT"

# unconfigured replaces only a pass: failed, pending and skipped keep their meaning.
_case_from_rollup "${FIX}/pending.json" "${WORK}/rp-pend"
_run "${WORK}/rp-pend" 7
assert_equals "nothing required, a check pending: pending" "result: pending" "$(_first)"
_run "${WORK}/allsk" 7
assert_equals "nothing required, all skipped: skipped" "result: skipped" "$(_first)"
_run "${REAL}/fail" 426
assert_equals "nothing required, a check failed: failed" "result: failed" "$(_first)"

# Nothing reported and nothing required: unconfigured (fifth slice), saying that
# no release-check policy is configured.
_run "${REAL}/absent" 212
assert_equals "nothing reported, nothing required: unconfigured" "result: unconfigured" "$(_first)"
assert_contains "nothing reported: says no policy is configured" "no release-check policy configured" "$OUT"

# A required-workflow rule alone is reported, not evaluated, so it cannot make a
# pass (changed after review: the third slice let it pass).
_relpol "${WORK}/rq-wf" 'version: 1
'
_run "${WORK}/rq-wf" 7
assert_equals "workflows rule, nothing declared: unconfigured" "result: unconfigured" "$(_first)"
assert_contains "workflows rule, nothing declared: says why" \
    "nothing this check can evaluate is required: a required-workflow rule applies but is not evaluated" "$OUT"
_relpol "${WORK}/rq-wf" "$(_decl tests null)"
_run "${WORK}/rq-wf" 7
assert_equals "workflows rule and a declared check: passed" "result: passed" "$(_first)"

# The pull request cannot change its own policy: the base copy applies and the
# difference is reported, without blaming the PR (the base may have moved on).
_case_from_rollup "${FIX}/skipped-neutral.json" "${WORK}/rp-chg"
_relpol "${WORK}/rp-chg" "$(_decl tests null)" 0123456789abcdef0123456789abcdef01234567
_run "${WORK}/rp-chg" 7
assert_equals "PR changes the policy: the base copy applies" "result: passed" "$(_first)"
assert_contains "PR changes the policy: reported, not applied" \
    "release-policy-change: the head commit has a different .release-policy.yml from the base tip (changed by the pull request, or on main since the branch was cut); only the copy on main at ${TIP0} applies" "$OUT"
_relpol "${WORK}/rp-chg" "$(_decl tests null)" none
_run "${WORK}/rp-chg" 7
assert_contains "head without the policy: reported, not applied" "release-policy-change: the head commit has no .release-policy.yml and the base tip has one" "$OUT"
assert_equals "PR removes the policy: the base copy still applies" "result: passed" "$(_first)"
jq '.data.repository.base = null | .data.repository.head = {__typename:"Blob", oid:"0123456789abcdef0123456789abcdef01234567"}' "${WORK}/rp-chg/file.json" > "${WORK}/x" && mv "${WORK}/x" "${WORK}/rp-chg/file.json"
_run "${WORK}/rp-chg" 7
assert_contains "head with a policy the base lacks: reported, not applied" "release-policy-change: the head commit has a .release-policy.yml and the base tip has none" "$OUT"
assert_equals "PR adds a policy: not applied" "result: unconfigured" "$(_first)"

# Configuration errors are unavailable, naming the base, the tip and the line.
_case_from_rollup "${FIX}/skipped-neutral.json" "${WORK}/rp-bad"
while IFS='|' read -r _what _text _why; do
    _relpol "${WORK}/rp-bad" "$(printf -- "$_text")"
    _run "${WORK}/rp-bad" 7
    assert_equals "policy ${_what}: unavailable" "result: unavailable" "$(_first)"
    assert_contains "policy ${_what}: reason" "reason: release policy invalid: .release-policy.yml on main at ${TIP0}: ${_why}" "$OUT"
done <<'TABLE'
unknown key|version: 1\nreleases: []\n|line 2: unknown key releases
version 2|version: 2\n|line 1: unsupported version 2
quoted version|version: "1"\n|line 1: version must be the number 1
no version|checks:\n  additional: []\n|line 1: version is required
other mode|version: 1\nverification:\n  mode: cloud\n|line 3: verification.mode must be hosted or local
capital mode|version: 1\nverification:\n  mode: Local\n|line 3: verification.mode must be hosted or local
no mode|version: 1\nverification:\n  max_age_minutes: 60\n|line 2: verification needs mode: hosted or local
unknown verification key|version: 1\nverification:\n  mode: local\n  foo: 1\n|line 4: unknown key foo in verification
age with hosted|version: 1\nverification:\n  mode: hosted\n  max_age_minutes: 60\n|line 4: max_age_minutes applies only to mode: local
age 0|version: 1\nverification:\n  mode: local\n  max_age_minutes: 0\n|line 4: max_age_minutes must be a whole number of minutes from 1 to 1440
age 1441|version: 1\nverification:\n  mode: local\n  max_age_minutes: 1441\n|line 4: max_age_minutes must be a whole number of minutes from 1 to 1440
age quoted|version: 1\nverification:\n  mode: local\n  max_age_minutes: '60'\n|line 4: max_age_minutes must be a whole number of minutes from 1 to 1440
age null|version: 1\nverification:\n  mode: local\n  max_age_minutes: null\n|line 4: max_age_minutes must be a whole number of minutes from 1 to 1440
age fraction|version: 1\nverification:\n  mode: local\n  max_age_minutes: 60.5\n|line 4: quote this value: it starts like a number
age negative|version: 1\nverification:\n  mode: local\n  max_age_minutes: -1\n|line 4: quote this value: it starts like a number
app id 0|version: 1\nchecks:\n  additional:\n    - context: a\n      app_id: 0\n|line 5: app_id must be a positive whole number
app id text|version: 1\nchecks:\n  additional:\n    - context: a\n      app_id: x\n|line 5: app_id must be a positive whole number
no app id|version: 1\nchecks:\n  additional:\n    - context: a\n|line 4: a checks.additional entry needs app_id
duplicate|version: 1\nchecks:\n  additional:\n    - context: a\n      app_id: 1\n    - context: a\n      app_id: 2\n|line 6: context a is listed twice with different app_id values
tab|version: 1\nchecks:\n\tadditional: []\n|line 3: tabs are not allowed
flow|version: 1\nchecks: {additional: []}\n|line 2: this YAML form is not supported
boolean context|version: 1\nchecks:\n  additional:\n    - context: on\n      app_id: null\n|line 4: context must be a check name; quote it
empty file||line 1: the file is empty
backslash|version: 1\nchecks:\n  additional:\n    - context: "a\\x62"\n      app_id: null\n|line 4: backslash escapes are not supported
leading zero|version: 1\nchecks:\n  additional:\n    - context: a\n      app_id: 0123\n|line 5: quote this value: it starts like a number
tilde context|version: 1\nchecks:\n  additional:\n    - context: ~\n      app_id: null\n|line 4: context must be a check name; quote it
number context|version: 1\nchecks:\n  additional:\n    - context: 1.5\n      app_id: null\n|line 4: quote this value: it starts like a number
merge key context|version: 1\nchecks:\n  additional:\n    - context: <<\n      app_id: null\n|line 4: quote this value: YAML gives it a special meaning
value context|version: 1\nchecks:\n  additional:\n    - context: =\n      app_id: null\n|line 4: quote this value: YAML gives it a special meaning
colon space|version: 1\nchecks:\n  additional:\n    - context: ci: x\n      app_id: null\n|line 4: a value containing a colon followed by a space must be quoted
root key twice|version: 1\nversion: 1\n|line 2: version appears twice
nested key twice|version: 1\nchecks:\n  additional: []\n  additional: []\n|line 4: additional appears twice
item key twice|version: 1\nchecks:\n  additional:\n    - context: a\n      context: b\n      app_id: null\n|line 5: context appears twice in one list item
second document|version: 1\n---\n|line 2: only one document is allowed
document end|version: 1\n...\n|line 2: only one document is allowed
marker with comment|---#c\nversion: 1\n|line 1: this line is not in the supported form
edge space|version: 1\nchecks:\n  additional:\n    - context: \x27 a\x27\n      app_id: null\n|line 4: context must not start or end with a space
indented key|version: 1\n  extra: 1\n|line 2: unexpected indentation
unindented child|version: 1\nchecks:\nadditional: []\n|line 3: unknown key additional
misaligned item key|version: 1\nchecks:\n  additional:\n    - context: a\n     app_id: null\n|line 5: unexpected indentation
TABLE
_relpol "${WORK}/rp-bad" "$(printf 'version: 1\nchecks:\n  additional:\n    - context: %0201d\n      app_id: null\n' 0 | sed 's/context: 0/context: x/')"
_run "${WORK}/rp-bad" 7
assert_contains "policy context of 201 characters: refused" "line 4: context must be 1 to 200 characters" "$OUT"
_n=0; _txt='version: 1
checks:
  additional:
'
while [ "$_n" -lt 101 ]; do _txt="${_txt}    - context: c${_n}
      app_id: null
"; _n=$((_n + 1)); done
_relpol "${WORK}/rp-bad" "$_txt"
_run "${WORK}/rp-bad" 7
assert_contains "policy with 101 entries: refused" "checks.additional lists more than 100 checks" "$OUT"

# Local mode (fifth slice): accepted, with a maximum age that defaults to 60 minutes.
# _rpout <dir> — the parser's own output for <dir>/file.json, with the helper's strip.
RPJQ="${PROJECT_ROOT}/skills/deploy-gate/scripts/release-policy.jq"
_rpout() {
    jq -cs --arg tip "$TIP0" "$(sed -n "s/^JQ_STRIP='\(.*\)'\$/\1/p" "$HELPER") $(cat "$RPJQ")" "$1/file.json" 2>&1
}
_relpol "${WORK}/rp-local" "$(printf 'version: 1\nverification:\n  mode: local\n')"
assert_equals "local mode: accepted, default age 60" '{"mode":"local","max_age_minutes":60}' \
    "$(_rpout "${WORK}/rp-local" | jq -c '{mode, max_age_minutes}')"
_relpol "${WORK}/rp-local" "$(printf 'version: 1\nverification:\n  mode: local\n  max_age_minutes: 1440\n')"
assert_equals "local mode: max_age_minutes 1440" '{"mode":"local","max_age_minutes":1440}' \
    "$(_rpout "${WORK}/rp-local" | jq -c '{mode, max_age_minutes}')"
_relpol "${WORK}/rp-local" "$(printf 'version: 1\nverification:\n  mode: local\n  max_age_minutes: 1\n')"
assert_equals "local mode: max_age_minutes 1" '1' "$(_rpout "${WORK}/rp-local" | jq -c '.max_age_minutes')"
_relpol "${WORK}/rp-local" "$(printf 'version: 1\nverification:\n  mode: hosted\n')"
assert_equals "hosted mode: no age" '{"mode":"hosted","max_age_minutes":null}' \
    "$(_rpout "${WORK}/rp-local" | jq -c '{mode, max_age_minutes}')"
_relpol "${WORK}/rp-local" "$(printf 'version: 1\n')"
assert_equals "no verification key: hosted, no age" '{"mode":"hosted","max_age_minutes":null}' \
    "$(_rpout "${WORK}/rp-local" | jq -c '{mode, max_age_minutes}')"
rm -f "${WORK}/rp-local/file.json"; mkdir -p "${WORK}/rp-local"
jq -n --arg o "$TIP0" '{data:{repository:{commit:{__typename:"Commit", oid:$o}, base:null, head:null}}}' > "${WORK}/rp-local/file.json"
assert_equals "no policy file: hosted, no age" '{"mode":"hosted","max_age_minutes":null}' \
    "$(_rpout "${WORK}/rp-local" | jq -c '{mode, max_age_minutes}')"

# The base tip is read again at the end (review of #470): a base branch that
# advanced during the read could otherwise report evidence under a replaced policy.
_run "${REAL}/pass" 461
assert_equals "stub tip answer has the real response's shape (tip-envelope.json, captured 2026-12-04)" \
    "$(jq -c '[paths]' "${REAL}/tip-envelope.json")" \
    "$(STUB_LOG=/dev/null STUB_CASE="${REAL}/pass" PATH="${STUB}:${PATH}" gh api graphql -f tipref=refs/heads/main | jq -c '[paths]')"
assert_equals "tip re-read: once, for the base ref" \
    "tip host=github.com owner=dkpapadopoulos name=auto-claude-skills ref=refs/heads/main" "$(grep '^tip ' "$LOG")"
assert_equals "tip re-read: after the head re-check" "pr-recheck tip" "$(grep -oE '^(pr-recheck|tip) ' "$LOG" | tr -d ' ' | tr '\n' ' ' | sed 's/ $//')"
mkdir -p "${WORK}/tipmoved"; cp "${REAL}/pass/"*.json "${WORK}/tipmoved/"
_relpol "${WORK}/tipmoved" $'version: 1\nchecks:\n  additional:\n    - context: Done Gates\n      app_id: 15368\n'
jq '.data.repository.ref.target.oid = "0123456789abcdef0123456789abcdef01234567"' "${REAL}/tip-envelope.json" > "${WORK}/tipmoved/tip.json"
_run "${WORK}/tipmoved" 461
assert_equals "tip moved: unavailable" "result: unavailable" "$(_first)"
assert_contains "tip moved: says to read again" \
    "reason: the base branch main moved during the read: 874a333fdc208920565f795258667e5b57158a1c -> 0123456789abcdef0123456789abcdef01234567; read the checks again" "$OUT"
rm -f "${WORK}/tipmoved/tip.json"
_run "${WORK}/tipmoved" 461
assert_equals "tip unchanged: the same case passes" "result: passed" "$(_first)"
STUB_TIPQ_RC=1 STUB_TIPQ_ERR="HTTP 502" _run "${WORK}/tipmoved" 461
assert_equals "tip re-read failed: unavailable" "result: unavailable" "$(_first)"
assert_contains "tip re-read failed: reason" "reason: the base branch tip could not be read again: gh api graphql exited 1: HTTP 502" "$OUT"
for _tj in '{"data":{"repository":{"ref":null}}}' '{"errors":[{"message":"x"}],"data":null}' '{"data":{"repository":{"ref":{"name":"main","target":{"__typename":"Tree","oid":"0123456789abcdef0123456789abcdef01234567"}}}}}' '{"data":{"repository":{"ref":{"name":"other","target":{"__typename":"Commit","oid":"874a333fdc208920565f795258667e5b57158a1c"}}}}}' '[]'; do
    printf '%s\n' "$_tj" > "${WORK}/tipmoved/tip.json"
    _run "${WORK}/tipmoved" 461
    assert_equals "tip re-read unreadable (${_tj}): unavailable" "result: unavailable" "$(_first)"
    assert_contains "tip re-read unreadable (${_tj}): reason" "reason: the base branch tip could not be read again" "$OUT"
done
rm -f "${WORK}/tipmoved/tip.json"

# The base tip's .verify.yml blob id is read in the same query (fifth slice), and
# the parser passes it on: an id for a Blob, null for nothing, a Tree or a Commit.
_run "${REAL}/pass" 461
assert_contains "file query asks for the base tip's .verify.yml" \
    "vy=874a333fdc208920565f795258667e5b57158a1c:.verify.yml" "$(grep '^file ' "$LOG")"
_relpol "${WORK}/rp-vy" "$(printf 'version: 1\n')"
assert_equals "verify_blob: a Blob's id" '"6b8c19fa1789cfe0016224f765c0b801256f480d"' "$(_rpout "${WORK}/rp-vy" | jq -c '.verify_blob')"
for _vt in null '{"__typename":"Tree"}' '{"__typename":"Commit","oid":"0123456789abcdef0123456789abcdef01234567"}' '{"__typename":"Blob","oid":"x"}'; do
    jq --argjson v "$_vt" '.data.repository.verify = $v' "${WORK}/rp-vy/file.json" > "${WORK}/x" && mv "${WORK}/x" "${WORK}/rp-vy/file.json"
    assert_equals "verify_blob: null for ${_vt}" 'null' "$(_rpout "${WORK}/rp-vy" | jq -c '.verify_blob')"
done
jq '.data.repository.base = null' "${WORK}/rp-vy/file.json" > "${WORK}/x" && mv "${WORK}/x" "${WORK}/rp-vy/file.json"
jq '.data.repository.verify = {"__typename":"Blob","oid":"6b8c19fa1789cfe0016224f765c0b801256f480d"}' "${WORK}/rp-vy/file.json" > "${WORK}/x" && mv "${WORK}/x" "${WORK}/rp-vy/file.json"
assert_equals "verify_blob: read without a policy file too" '"6b8c19fa1789cfe0016224f765c0b801256f480d"' "$(_rpout "${WORK}/rp-vy" | jq -c '.verify_blob')"

# Trailing spaces are ignored, as YAML ignores them.
_case_from_rollup "${FIX}/skipped-neutral.json" "${WORK}/rp-trail"
_relpol "${WORK}/rp-trail" "$(printf 'version: 1 \nchecks:  \n  additional:\n    - context: tests  \n      app_id: null   \n')"
_run "${WORK}/rp-trail" 7
assert_equals "trailing spaces: accepted" "result: passed" "$(_first)"
assert_contains "trailing spaces: not part of the context" "required: passed tests (any source; via release policy)" "$OUT"

# The parser is found next to the script, never in the current directory: under
# zsh ${BASH_SOURCE[0]} is empty, and a checkout could plant its own parser.
mkdir -p "${WORK}/plant"
printf '{"present":true,"blob":"0123456789abcdef0123456789abcdef01234567","head":"same","mode":"hosted","additional":[]}\n' > "${WORK}/plant/release-policy.jq"
_relpol "${WORK}/rp-trail" "$(_decl deploy null)"
for _sh in /bin/bash zsh; do
    command -v "$_sh" >/dev/null 2>&1 || continue
    : > "$LOG"
    OUT="$(cd "${WORK}/plant" && STUB_LOG="$LOG" STUB_CASE="${WORK}/rp-trail" STUB_TIP="$TIP0" PATH="${STUB}:${PATH}" "$_sh" "$HELPER" 7 < /dev/null 2>/dev/null)"
    assert_contains "planted parser ignored under ${_sh}" "required: missing deploy (any source; via release policy)" "$OUT"
done
# BASH_SOURCE from the environment does not move it while $0 holds a path.
: > "$LOG"
OUT="$(cd "${WORK}/plant" && env BASH_SOURCE="${WORK}/plant/reported-checks.sh" STUB_LOG="$LOG" STUB_CASE="${WORK}/rp-trail" STUB_TIP="$TIP0" PATH="${STUB}:${PATH}" "$BASH_BIN" "$HELPER" 7 < /dev/null 2>/dev/null)"
assert_contains "BASH_SOURCE from the environment ignored" "required: missing deploy (any source; via release policy)" "$OUT"
# A copy under another name cannot locate its parser: it fails closed.
mkdir -p "${WORK}/renamed"; cp "$HELPER" "${WORK}/renamed/rc.sh"; cp "${WORK}/plant/release-policy.jq" "${WORK}/renamed/"
: > "$LOG"
OUT="$(cd "${WORK}/plant" && STUB_LOG="$LOG" STUB_CASE="${WORK}/rp-trail" STUB_TIP="$TIP0" PATH="${STUB}:${PATH}" "$BASH_BIN" "${WORK}/renamed/rc.sh" 7 < /dev/null 2>/dev/null)"
assert_equals "renamed copy: unavailable" "result: unavailable" "$(printf '%s\n' "$OUT" | head -1)"
assert_contains "renamed copy: says it could not locate itself" "could not locate this script" "$OUT"

_relpol "${WORK}/rp-bad" "$(printf 'version: 1\n# a\342\200\250checks:\n')"
_run "${WORK}/rp-bad" 7
assert_contains "policy line separator in a comment: refused" "line 2: control or invisible characters are not allowed" "$OUT"

# A path that is not a readable text file is a configuration error too.
_relpol "${WORK}/rp-bad" 'version: 1
'
cp "${WORK}/rp-bad/file.json" "${WORK}/rp-file.json"
while IFS='|' read -r _what _filter _why; do
    jq "$_filter" "${WORK}/rp-file.json" > "${WORK}/rp-bad/file.json"
    _run "${WORK}/rp-bad" 7
    assert_equals "policy file ${_what}: unavailable" "result: unavailable" "$(_first)"
    assert_contains "policy file ${_what}: reason" "$_why" "$OUT"
done <<'TABLE'
directory|.data.repository.base = {__typename:"Tree", oid:"0123456789abcdef0123456789abcdef01234567"}|the release policy path is not a file
submodule|.data.repository.base = {__typename:"Commit", oid:"0123456789abcdef0123456789abcdef01234567"}|the release policy path is not a file
binary|.data.repository.base.isBinary = true|the release policy file is not text
too large|.data.repository.base.byteSize = 65537|larger than 64 KB
truncated|.data.repository.base.isTruncated = true|could not be read in full
no text|.data.repository.base.text = null|could not be read in full
no blob id|.data.repository.base.oid = null|has no readable id
other commit|.data.repository.commit.oid = "0123456789abcdef0123456789abcdef01234567"|the base commit could not be read
no commit|.data.repository.commit = null|the base commit could not be read
errors|.errors = [{"message":"x"}]|carried GraphQL errors
no data|.data = null|the repository could not be read
TABLE
printf '%s\n%s\n' "$(cat "${WORK}/rp-file.json")" "$(cat "${WORK}/rp-file.json")" > "${WORK}/rp-bad/file.json"
_run "${WORK}/rp-bad" 7
assert_equals "policy file two documents: unavailable" "result: unavailable" "$(_first)"

# A symbolic link reads as its link text (measured on git/git RelNotes): refused.
_relpol "${WORK}/rp-bad" 'Documentation/RelNotes/2.98.0.adoc'
_run "${WORK}/rp-bad" 7
assert_contains "policy symlink: refused" "reason: release policy invalid: .release-policy.yml on main at ${TIP0}: line 1: this line is not in the supported form" "$OUT"

# Discovery reads that fail are "required-check discovery unavailable", never
# unconfigured.
_case_from_rollup "${FIX}/skipped-neutral.json" "${WORK}/rp-io"
STUB_FILE_RC=1 STUB_FILE_ERR="HTTP 502" _run "${WORK}/rp-io" 7
assert_equals "file query failed: unavailable" "result: unavailable" "$(_first)"
assert_contains "file query failed: discovery unavailable" "reason: required-check discovery unavailable: the release policy could not be read: gh api graphql exited 1: HTTP 502" "$OUT"
STUB_POL_RC=1 STUB_POL_ERR="HTTP 502" _run "${WORK}/rp-io" 7
assert_contains "base ref failed: discovery unavailable" "reason: required-check discovery unavailable: " "$OUT"
assert_equals "base ref failed: no file read" "0" "$(grep -c '^file ' "$LOG")"
STUB_RULES_RC=1 STUB_RULES_ERR="HTTP 502" _run "${WORK}/rp-io" 7
assert_contains "rules failed: discovery unavailable" "reason: required-check discovery unavailable: " "$OUT"
_pol "${WORK}/rp-io" null null
for _f in '.data.repository.ref.target = null' '.data.repository.ref.target.__typename = "Tag"' '.data.repository.ref.target.oid = "abc"'; do
    jq "$_f" "${WORK}/rp-io/policy.json" > "${WORK}/rp-io/p2.json"
    cp "${WORK}/rp-io/policy.json" "${WORK}/rp-io/p1.json"; mv "${WORK}/rp-io/p2.json" "${WORK}/rp-io/policy.json"
    _run "${WORK}/rp-io" 7
    assert_contains "base tip unreadable (${_f}): unavailable" "the base branch tip is not a commit" "$OUT"
    mv "${WORK}/rp-io/p1.json" "${WORK}/rp-io/policy.json"
done

# --- arguments -----------------------------------------------------------------
# One argument, so the count check cannot refuse it: only the number check can.
_run "${REAL}/pass" --repo=evil/repo
assert_equals "flag-shaped argument refused: exit 3" "3" "$RC"
assert_equals "flag-shaped argument: gh never called" "0" "$(grep -c . "$LOG")"
_run "${REAL}/pass" 7 8
assert_equals "two arguments refused: exit 3" "3" "$RC"
_run "${REAL}/pass" 007
assert_equals "leading-zero number refused: exit 3" "3" "$RC"

# --- local gate (fifth slice): verification.mode: local --------------------------------
# Records are written by the REAL writer in a scratch repository (base LGB with a
# .verify.yml and the policy, feature LGH), so the helper reads the writer's bytes.
# The stub case's PR head is LGH and its base tip LGB, and file.json carries LGB's
# blob ids. Tampered and malformed records are derived from a real one.
VAR="${PROJECT_ROOT}/scripts/verify-and-record.sh"
LGHOME="${WORK}/lghome"; mkdir -p "${LGHOME}/.claude"
LGPOL='version: 1
verification:
  mode: local
'
_lgrepo() {  # <dir> <run> — sets LGR, LGB, LGH
    rm -rf "$1"; mkdir -p "$1"
    ( cd "$1" && git init -q -b main . && git config user.email t@t && git config user.name t \
      && printf 'substrate: local\ncommands:\n  - name: tests\n    run: %s\n' "$2" > .verify.yml \
      && printf '%s' "$LGPOL" > .release-policy.yml && git add . && git commit -qm base \
      && git checkout -q -b feat && echo y > f.txt && git add f.txt && git commit -qm feat ) >/dev/null 2>&1
    LGR="$1"; LGB="$(git -C "$1" rev-parse main)"; LGH="$(git -C "$1" rev-parse HEAD)"
}
_lgrecord() { ( cd "$LGR" && HOME="$LGHOME" /bin/bash "$VAR" --release --policy-base "$LGB" ) >/dev/null 2>&1 < /dev/null; }
LGREC() { printf '%s' "${LGHOME}/.claude/.skill-release-evidence-${LGH}.json"; }
_lgcase() {  # <casedir> <rollup.json|none> — PR 7 at LGH, base main at LGB
    rm -rf "$1"; mkdir -p "$1"
    if [ "$2" = "none" ]; then
        cp "${REAL}/absent/prview.json" "${REAL}/absent/page-first.json" "$1/"
    else
        _case_from_rollup "$2" "$1"
    fi
    jq --arg h "$LGH" '.headRefOid = $h | .number = 7 | .url |= sub("/pull/[0-9]+$"; "/pull/7")' "$1/prview.json" > "$1/x" && mv "$1/x" "$1/prview.json"
    jq --arg h "$LGH" '.data.repository.object.oid = $h' "$1/page-first.json" > "$1/x" && mv "$1/x" "$1/page-first.json"
    jq -n --arg tip "$LGB" '{data:{repository:{ref:{name:"main", target:{__typename:"Commit", oid:$tip}, refUpdateRule:null, branchProtectionRule:null}}}}' > "$1/policy.json"
    _relpol "$1" "$LGPOL" same "$(git -C "$LGR" rev-parse "${LGB}:.verify.yml")"
}
_lrun() { RUN_DIR="${LGRUN_DIR:-$LGR}" RUN_HOME="$LGHOME" _run "$@"; }
_tamper() { jq "$1" "$(LGREC)" > "${WORK}/x" && mv "${WORK}/x" "$(LGREC)"; }
_lgline() { printf '%s\n' "$OUT" | grep "^$1" | head -1; }
# _exec_runline <label> <case> — run the printed local-gate-run: line as printed, in
# the checkout, then judge again (#462 hardening): a printed line must not be refused,
# and the record it writes must pass. Not refusing alone would not show that.
_exec_runline() {
    local _l _rc
    _l="$(_lgline 'local-gate-run:')"; _l="${_l#local-gate-run: }"
    if [ -z "$_l" ]; then _record_fail "run line works ($1)" "no local-gate-run: line was printed"; return; fi
    ( cd "$LGR" && HOME="$LGHOME" /bin/bash -c "$_l" ) > "${WORK}/rl.out" 2>&1 < /dev/null; _rc=$?
    assert_equals "run line works ($1): exit 0" "0" "$_rc"
    assert_contains "run line works ($1): the record is written" "release record written:" "$(cat "${WORK}/rl.out")"
    _lrun "$2" 7
    assert_equals "run line works ($1): the new record passes" "local-gate: passed" "$(_lgline 'local-gate:' | cut -d' ' -f1-2)"
}

_lgrepo "${WORK}/lg1" true
_lgrecord
assert_file_exists "local gate: the writer made a record" "$(LGREC)"
_lgcase "${WORK}/lgc-none" none
_lrun "${WORK}/lgc-none" 7
assert_equals "LG-pass-nochecks: exit 0" "0" "$RC"
assert_equals "LG-pass-nochecks: passed" "result: passed" "$(_first)"
assert_equals "LG-pass-nochecks: local gate line" \
    "local-gate: passed (record $(LGREC), finished $(jq -r .finished_at "$(LGREC)"), base ${LGB})" "$(_lgline 'local-gate:')"
assert_contains "LG-pass-nochecks: passed reason" \
    "reason: configured release evidence satisfied: candidate ${LGH}, policy main at ${LGB}" "$OUT"
assert_contains "LG-pass-nochecks: an evidence report, not authorization" "an evidence report, not deployment authorization" "$OUT"
assert_contains "LG-pass-nochecks: consistency, not authenticity" "evidence consistency, not authenticity" "$OUT"
assert_equals "LG-pass-nochecks: no reason or run line" "" "$(_lgline 'local-gate-reason:')$(_lgline 'local-gate-run:')"
assert_contains "LG: the release-policy line names local mode" "release-policy: base main at ${LGB}: version 1, local verification (max age 60 minutes), 0 additional checks" "$OUT"

_lgcase "${WORK}/lgc-pass" "${FIX}/skipped-neutral.json"
_lrun "${WORK}/lgc-pass" 7
assert_equals "LG-pass: passed with hosted checks passing and nothing required" "result: passed" "$(_first)"
_lgcase "${WORK}/lgc-sk" "${FIX}/all-skipped.json"
_lrun "${WORK}/lgc-sk" 7
assert_equals "LG-pass-skipped: all skipped is neutral in local mode" "result: passed" "$(_first)"
_lgcase "${WORK}/lgc-fail" "${FIX}/status-context-failed.json"
_lrun "${WORK}/lgc-fail" 7
assert_equals "LG-hosted-fail: a hosted failure is not improved" "result: failed" "$(_first)"
_lgcase "${WORK}/lgc-pend" "${FIX}/pending.json"
_lrun "${WORK}/lgc-pend" 7
assert_equals "LG-hosted-pending: pending is not improved" "result: pending" "$(_first)"
_lgcase "${WORK}/lgc-unrec" "${FIX}/unrecognised.json"
_lrun "${WORK}/lgc-unrec" 7
assert_equals "LG-hosted-unrecognised: unavailable" "result: unavailable" "$(_first)"
STUB_RULES_RC=1 STUB_RULES_ERR="HTTP 502" _lrun "${WORK}/lgc-none" 7
assert_equals "LG-disc-unavail: discovery failure blocks" "result: unavailable" "$(_first)"
assert_contains "LG-disc-unavail: worded as discovery" "required-check discovery unavailable" "$OUT"
assert_equals "LG-disc-unavail: no local gate line" "" "$(_lgline 'local-gate')"
# A required hosted context still has to pass: local evidence adds, never replaces.
_lgcase "${WORK}/lgc-req" none
_rules "${WORK}/lgc-req" "[$(_rsc tests)]"
_lrun "${WORK}/lgc-req" 7
assert_equals "LG-required-missing: a required context with no evidence stays missing" "result: missing" "$(_first)"
assert_contains "LG-required-missing: the local gate is still reported" "local-gate: passed" "$OUT"

# Hosted mode: the same record is ignored.
_lgcase "${WORK}/lgc-hosted" none
_relpol "${WORK}/lgc-hosted" "$(printf 'version: 1\n')" same "$(git -C "$LGR" rev-parse "${LGB}:.verify.yml")"
_lrun "${WORK}/lgc-hosted" 7
assert_equals "LG-hosted-mode: no local gate" "" "$(_lgline 'local-gate')"
assert_equals "LG-hosted-mode: decided by hosted checks alone" "result: unconfigured" "$(_first)"
# The mode is the base's: a head copy that says local does not turn it on.
_relpol "${WORK}/lgc-hosted" "$(printf 'version: 1\n')" 0123456789abcdef0123456789abcdef01234567 "$(git -C "$LGR" rev-parse "${LGB}:.verify.yml")"
_lrun "${WORK}/lgc-hosted" 7
assert_equals "LG-mode-from-base: a changed head copy turns nothing on" "" "$(_lgline 'local-gate')"

# No record: missing, with the writer command for the policy tip.
mv "$(LGREC)" "${WORK}/rec.saved"
_lrun "${WORK}/lgc-none" 7
assert_equals "LG-missing: exit 1" "1" "$RC"
assert_equals "LG-missing: missing" "result: missing" "$(_first)"
assert_equals "LG-missing: reason" "local-gate-reason: no release record for ${LGH}" "$(_lgline 'local-gate-reason:')"
assert_equals "LG-missing: run line" \
    "local-gate-run: bash '${PROJECT_ROOT}/scripts/verify-and-record.sh' --release --policy-base ${LGB}" "$(_lgline 'local-gate-run:')"
assert_contains "LG-missing: reason line" "reason: the local gate has no eligible release record" "$OUT"
_exec_runline "no record" "${WORK}/lgc-none"
mv "${WORK}/rec.saved" "$(LGREC)"

# The base tip already contains the PR head (merged or fast-forwarded): the writer
# refuses a policy base at or after HEAD, so no run line (#462 hardening).
mkdir -p "${WORK}/lgc-headtip"; cp "${WORK}/lgc-none/"*.json "${WORK}/lgc-headtip/"
jq --arg t "$LGH" '.data.repository.ref.target.oid = $t' "${WORK}/lgc-none/policy.json" > "${WORK}/lgc-headtip/policy.json"
_relpol "${WORK}/lgc-headtip" "$LGPOL" same "$(git -C "$LGR" rev-parse "${LGH}:.verify.yml")"
mv "$(LGREC)" "${WORK}/rec.saved"
_lrun "${WORK}/lgc-headtip" 7
assert_equals "LG-head-in-tip: missing" "result: missing" "$(_first)"
assert_contains "LG-head-in-tip: says the tip contains the PR head" "already contains the PR head" "$(_lgline 'local-gate-reason:')"
assert_equals "LG-head-in-tip: no run line" "" "$(_lgline 'local-gate-run:')"
mv "${WORK}/rec.saved" "$(LGREC)"

# The checkout must be at the PR head; otherwise no run line (it would test the wrong commit).
LGRUN_DIR="${WORK}" _lrun "${WORK}/lgc-none" 7
assert_equals "LG-nogit: missing" "result: missing" "$(_first)"
assert_contains "LG-nogit: says this is not a checkout" "local-gate-reason: this directory is not a git checkout" "$OUT"
assert_equals "LG-nogit: no run line" "" "$(_lgline 'local-gate-run:')"
( cd "$LGR" && git commit -q --allow-empty -m more ) >/dev/null 2>&1
_lrun "${WORK}/lgc-none" 7
assert_equals "LG-otherhead: missing" "result: missing" "$(_first)"
assert_contains "LG-otherhead: names both commits" \
    "local-gate-reason: this checkout is at $(git -C "$LGR" rev-parse HEAD), not the PR head ${LGH}; check out the PR head here and run again" "$OUT"
assert_equals "LG-otherhead: no run line" "" "$(_lgline 'local-gate-run:')"
( cd "$LGR" && git reset -q --hard "$LGH" ) >/dev/null 2>&1
mv "$(LGREC)" "${WORK}/rec.saved"
( cd "$LGR" && git commit -q --allow-empty -m more ) >/dev/null 2>&1
_lrun "${WORK}/lgc-none" 7
assert_equals "LG-otherhead without a record: still no run line" "" "$(_lgline 'local-gate-run:')"
( cd "$LGR" && git reset -q --hard "$LGH" ) >/dev/null 2>&1
mv "${WORK}/rec.saved" "$(LGREC)"
cp "$(LGREC)" "${WORK}/rec.good"
_restore() { cp "${WORK}/rec.good" "$(LGREC)"; }

# Configuration binding: the blobs at today's tip must match the run's, and the
# run's base must be today's tip or an ancestor of it (review fix: a policy base
# at the PR head made the gate-gaming diff empty and read as "base moved").
( cd "$LGR" && git checkout -q main && echo later > later.txt && git add later.txt && git commit -qm later && git checkout -q feat ) >/dev/null 2>&1
NEWTIP="$(git -C "$LGR" rev-parse main)"
mkdir -p "${WORK}/lgc-moved"; cp "${WORK}/lgc-none/"*.json "${WORK}/lgc-moved/"
jq --arg t "$NEWTIP" '.data.repository.ref.target.oid = $t' "${WORK}/lgc-none/policy.json" > "${WORK}/lgc-moved/policy.json"
_relpol "${WORK}/lgc-moved" "$LGPOL" same "$(git -C "$LGR" rev-parse "${LGB}:.verify.yml")"
_lrun "${WORK}/lgc-moved" 7
assert_equals "LG-base-moved: same blobs pass" "result: passed" "$(_first)"
assert_equals "LG-base-moved: reported" \
    "local-gate-base-moved: the record ran against ${LGB}; main is now at ${NEWTIP} with the same .verify.yml and .release-policy.yml" "$(_lgline 'local-gate-base-moved:')"
_relpol "${WORK}/lgc-moved" "$LGPOL" same 0123456789abcdef0123456789abcdef01234567
_lrun "${WORK}/lgc-moved" 7
assert_equals "LG-blob-verify: missing" "result: missing" "$(_first)"
assert_contains "LG-blob-verify: names .verify.yml" "local-gate-reason: .verify.yml on main at ${NEWTIP} is not the one the release run used" "$OUT"
assert_equals "LG-blob-verify: prints the run line for today's tip" \
    "local-gate-run: bash '${PROJECT_ROOT}/scripts/verify-and-record.sh' --release --policy-base ${NEWTIP}" "$(_lgline 'local-gate-run:')"
_relpol "${WORK}/lgc-moved" "$LGPOL" same none
_lrun "${WORK}/lgc-moved" 7
assert_contains "LG-blob-verify: no .verify.yml at the tip" "local-gate-reason: main at ${NEWTIP} has no .verify.yml" "$OUT"
assert_equals "LG-blob-verify: no .verify.yml, no run line (the writer would refuse)" "" "$(_lgline 'local-gate-run:')"
mv "$(LGREC)" "${WORK}/rec.saved"
_lrun "${WORK}/lgc-moved" 7
assert_contains "LG-no-verify-no-record: the real blocker is named first" "local-gate-reason: main at ${NEWTIP} has no .verify.yml" "$OUT"
assert_equals "LG-no-verify-no-record: no run line" "" "$(_lgline 'local-gate-run:')"
mv "${WORK}/rec.saved" "$(LGREC)"
_relpol "${WORK}/lgc-moved" "$(printf '%s  max_age_minutes: 60\n' "$LGPOL")" same "$(git -C "$LGR" rev-parse "${LGB}:.verify.yml")"
_lrun "${WORK}/lgc-moved" 7
assert_equals "LG-blob-policy: missing" "result: missing" "$(_first)"
assert_contains "LG-blob-policy: names .release-policy.yml" "local-gate-reason: .release-policy.yml on main at ${NEWTIP} is not the one the release run used" "$OUT"
# A tip this clone does not have cannot be shown to descend from the run's base.
FAKETIP=fedcba9876543210fedcba9876543210fedcba98
mkdir -p "${WORK}/lgc-fake"; cp "${WORK}/lgc-none/"*.json "${WORK}/lgc-fake/"
jq --arg t "$FAKETIP" '.data.repository.ref.target.oid = $t' "${WORK}/lgc-none/policy.json" > "${WORK}/lgc-fake/policy.json"
_relpol "${WORK}/lgc-fake" "$LGPOL" same "$(git -C "$LGR" rev-parse "${LGB}:.verify.yml")"
_lrun "${WORK}/lgc-fake" 7
assert_equals "LG-base-unknown: missing" "result: missing" "$(_first)"
assert_contains "LG-base-unknown: fetch the base" "local-gate-reason: main is at ${FAKETIP}, not the release run's base ${LGB}, and this clone cannot show that the run's base is an ancestor of it; fetch the base branch, then run deploy-gate again" "$OUT"
assert_equals "LG-base-unknown: no run line" "" "$(_lgline 'local-gate-run:')"
assert_equals "LG-base-unknown: no base-moved line" "" "$(_lgline 'local-gate-base-moved:')"
# Any record state, while this clone lacks the tip: the writer would refuse that
# tip, so no run line, and the reason says to fetch (#462 hardening).
_tamper '.schema_version = 1'
_lrun "${WORK}/lgc-fake" 7
assert_contains "LG-tip-absent-bad-record: names the record rule" "local-gate-reason: the release record is not a version 2 release record" "$OUT"
assert_contains "LG-tip-absent-bad-record: says to fetch" "this clone does not have main at ${FAKETIP}; fetch the base branch" "$(_lgline 'local-gate-reason:')"
assert_equals "LG-tip-absent-bad-record: no run line" "" "$(_lgline 'local-gate-run:')"
_restore
# A shallow clone cannot show ancestry: the run's base (the tip's parent here) was
# cut off, so "not an ancestor" would be a guess. It is reported as undetermined,
# with advice to fetch more history, and no run line (#462 hardening).
LGSH="${WORK}/lgsh"; rm -rf "$LGSH"
git clone -q --depth 1 --no-single-branch "file://${LGR}" "$LGSH" >/dev/null 2>&1 && git -C "$LGSH" checkout -q feat >/dev/null 2>&1
mkdir -p "${WORK}/lgc-shallow"; cp "${WORK}/lgc-none/"*.json "${WORK}/lgc-shallow/"
jq --arg t "$NEWTIP" '.data.repository.ref.target.oid = $t' "${WORK}/lgc-none/policy.json" > "${WORK}/lgc-shallow/policy.json"
_relpol "${WORK}/lgc-shallow" "$LGPOL" same "$(git -C "$LGR" rev-parse "${LGB}:.verify.yml")"
assert_equals "LG-shallow: precondition (shallow, at the PR head, without the run's base)" "true ${LGH} no" \
    "$(git -C "$LGSH" rev-parse --is-shallow-repository) $(git -C "$LGSH" rev-parse HEAD) $(git -C "$LGSH" cat-file -e "${LGB}^{commit}" 2>/dev/null && echo yes || echo no)"
LGRUN_DIR="$LGSH" _lrun "${WORK}/lgc-shallow" 7
assert_equals "LG-shallow: missing" "result: missing" "$(_first)"
assert_contains "LG-shallow: says the clone is shallow" "this clone is shallow" "$(_lgline 'local-gate-reason:')"
assert_not_contains "LG-shallow: does not claim non-ancestry" "is not an ancestor" "$(_lgline 'local-gate-reason:')"
assert_equals "LG-shallow: no run line" "" "$(_lgline 'local-gate-run:')"
# Shallow with the run's base present, but the history between it and the tip cut:
# git answers "not an ancestor" (exit 1), which a shallow clone cannot trust (review
# of b212ef39). The failed-query case (exit 2 or more) is not exercised here.
LGSH2="${WORK}/lgsh2"; rm -rf "$LGSH2"
git clone -q --depth 1 --branch main "file://${LGR}" "$LGSH2" >/dev/null 2>&1 \
    && git -C "$LGSH2" fetch -q --depth 2 origin feat:feat >/dev/null 2>&1 && git -C "$LGSH2" checkout -q feat >/dev/null 2>&1
git -C "$LGSH2" merge-base --is-ancestor "$LGB" "$NEWTIP" 2>/dev/null; _anc=$?
assert_equals "LG-shallow-cut: precondition (shallow, at the PR head, base present, git says not an ancestor)" "true ${LGH} yes 1" \
    "$(git -C "$LGSH2" rev-parse --is-shallow-repository) $(git -C "$LGSH2" rev-parse HEAD) $(git -C "$LGSH2" cat-file -e "${LGB}^{commit}" 2>/dev/null && echo yes || echo no) ${_anc}"
LGRUN_DIR="$LGSH2" _lrun "${WORK}/lgc-shallow" 7
assert_contains "LG-shallow-cut: says the clone is shallow" "this clone is shallow" "$(_lgline 'local-gate-reason:')"
assert_not_contains "LG-shallow-cut: does not claim non-ancestry" "is not an ancestor" "$(_lgline 'local-gate-reason:')"
assert_equals "LG-shallow-cut: no run line" "" "$(_lgline 'local-gate-run:')"
# A record whose base is the PR head (or any commit that is not an ancestor of the tip).
_tamper ".policy_base_sha = \"${LGH}\""
_lrun "${WORK}/lgc-none" 7
assert_equals "LG-base-not-ancestor: missing" "result: missing" "$(_first)"
assert_contains "LG-base-not-ancestor: names the rule" "local-gate-reason: the release record's base ${LGH} is not an ancestor of main at ${LGB}; run the release with --policy-base ${LGB}" "$OUT"
assert_equals "LG-base-not-ancestor: no base-moved line" "" "$(_lgline 'local-gate-base-moved:')"
assert_contains "LG-base-not-ancestor: prints the run line" "local-gate-run: bash '" "$OUT"
_restore

# A base that is an ancestor of the tip but older than the branch point (a stale
# local main) measures gate gaming over the base's own later commits, so a PR can
# undo what the base added and read clean (review of e682af5f). The record's
# gate-gaming start must be the one today's tip gives.
LGS="${WORK}/lgs"; rm -rf "$LGS"; mkdir -p "$LGS"
( cd "$LGS" && git init -q -b main . && git config user.email t@t && git config user.name t \
  && printf 'substrate: local\ncommands:\n  - name: tests\n    run: true\n' > .verify.yml \
  && printf '%s' "$LGPOL" > .release-policy.yml && mkdir -p tests && printf 'pass\n' > tests/a_test.py \
  && git add . && git commit -qm b0 \
  && printf 'assert foo == 1\n' > tests/a_test.py && git commit -qam "add assert" \
  && git checkout -q -b feat && printf 'pass\n' > tests/a_test.py && git commit -qam "drop assert" ) >/dev/null 2>&1
_SB0="$(git -C "$LGS" rev-parse main~1)"; _SA="$(git -C "$LGS" rev-parse main)"
_save_lg="$LGR $LGB $LGH"
LGR="$LGS"; LGB="$_SB0"; LGH="$(git -C "$LGS" rev-parse HEAD)"
_lgrecord
assert_equals "LG-base-stale: the stale-base record reads clean (the hazard)" "clean" "$(jq -r .gate_gaming_status "$(LGREC)")"
_lgcase "${WORK}/lgc-stale" none
jq --arg t "$_SA" '.data.repository.ref.target.oid = $t' "${WORK}/lgc-stale/policy.json" > "${WORK}/x" && mv "${WORK}/x" "${WORK}/lgc-stale/policy.json"
_relpol "${WORK}/lgc-stale" "$LGPOL" same "$(git -C "$LGS" rev-parse "${_SA}:.verify.yml")"
_lrun "${WORK}/lgc-stale" 7
assert_equals "LG-base-stale: missing, not passed" "result: missing" "$(_first)"
assert_contains "LG-base-stale: names the gate-gaming start" \
    "local-gate-reason: the release run measured gate gaming from ${_SB0}, but main at ${_SA} branches from this PR at ${_SA}; run the release with --policy-base ${_SA}" "$OUT"
assert_equals "LG-base-stale: no base-moved line" "" "$(_lgline 'local-gate-base-moved:')"
assert_contains "LG-base-stale: offers the run for today's tip" "--policy-base ${_SA}" "$(_lgline 'local-gate-run:')"
LGB="$_SA"; _lgrecord
_lrun "${WORK}/lgc-stale" 7
assert_equals "LG-base-stale control: the tip-based run catches the weakened test" "result: failed" "$(_first)"
set -- $_save_lg; LGR="$1"; LGB="$2"; LGH="$3"

# The run line depends on what this clone has: no record and a tip this clone has
# not fetched means fetch first (the writer would refuse); a record whose base is
# missing while the tip is present cannot be fixed by fetching, so run again.
_lrun "${WORK}/lgc-fake" 7 >/dev/null
mv "$(LGREC)" "${WORK}/rec.saved"
_lrun "${WORK}/lgc-fake" 7
assert_contains "LG-no-record-unfetched-tip: says to fetch" \
    "local-gate-reason: this clone does not have main at ${FAKETIP}; fetch the base branch, then run deploy-gate again" "$OUT"
assert_equals "LG-no-record-unfetched-tip: no run line" "" "$(_lgline 'local-gate-run:')"
mv "${WORK}/rec.saved" "$(LGREC)"
_tamper '.policy_base_sha = "0123456789abcdef0123456789abcdef01234567"'
_lrun "${WORK}/lgc-none" 7
assert_contains "LG-base-absent-tip-present: not an ancestor" \
    "local-gate-reason: the release record's base 0123456789abcdef0123456789abcdef01234567 is not an ancestor of main at ${LGB}" "$OUT"
assert_contains "LG-base-absent-tip-present: run line offered" "local-gate-run: bash '" "$OUT"
_restore

# Tree cleanliness at the end of the run.
_tamper '.tree_clean_end = false | .dirty_end_paths = ["build/out.bin", "cov.xml"]'
_lrun "${WORK}/lgc-none" 7
assert_equals "LG-dirty-end: missing" "result: missing" "$(_first)"
assert_contains "LG-dirty-end: gets the run line" "local-gate-run: bash '" "$OUT"
assert_contains "LG-dirty-end: lists paths and the remedy" \
    "local-gate-reason: the release run left the tree dirty: build/out.bin cov.xml; add them to .gitignore (or stop the gate leaving them), then run the release again" "$OUT"
_restore; _tamper '.tree_clean_start = false'
_lrun "${WORK}/lgc-none" 7
assert_contains "LG-dirty-start: missing" "local-gate-reason: the release run did not start from a clean tree" "$OUT"
_restore

# Timestamps.
# TZ=UTC: jq 1.6 on macOS converts an hour late in a summer-time zone, and the
# test's own clock arithmetic must not inherit the defect the helper no longer has.
FIN="$(TZ=UTC jq -r '.finished_at | fromdateiso8601' "$(LGREC)")"
RUN_NOW=$((FIN + 3600)) _lrun "${WORK}/lgc-none" 7
assert_equals "LG-ts-age: exactly 60 minutes passes" "result: passed" "$(_first)"
RUN_NOW=$((FIN + 3601)) _lrun "${WORK}/lgc-none" 7
assert_equals "LG-ts-age: 60 minutes and a second is missing" "result: missing" "$(_first)"
assert_contains "LG-ts-age: names the limit" "local-gate-reason: the release record is older than 60 minutes" "$OUT"
assert_equals "LG-ts-age: a stale record gets the run line" \
    "local-gate-run: bash '${PROJECT_ROOT}/scripts/verify-and-record.sh' --release --policy-base ${LGB}" "$(_lgline 'local-gate-run:')"
_exec_runline "stale record" "${WORK}/lgc-none"
_restore
mkdir -p "${WORK}/lgc-age"; cp "${WORK}/lgc-none/"*.json "${WORK}/lgc-age/"
_relpol "${WORK}/lgc-age" "$(printf '%s  max_age_minutes: 120\n' "$LGPOL")" same "$(git -C "$LGR" rev-parse "${LGB}:.verify.yml")"
_tamper --arg x x '.'
_tamper ".release_policy_blob = \"$(jq -r .data.repository.base.oid "${WORK}/lgc-age/file.json")\""
RUN_NOW=$((FIN + 5400)) _lrun "${WORK}/lgc-age" 7
assert_equals "LG-ts-age: max_age_minutes 120 allows 90 minutes" "result: passed" "$(_first)"
_restore
RUN_NOW=$((FIN - 1)) _lrun "${WORK}/lgc-none" 7
assert_contains "LG-ts-future: a finish in the future is refused" "local-gate-reason: the release record finished in the future" "$OUT"
_tamper '.started_at = "2099-01-01T00:00:00Z"'
_lrun "${WORK}/lgc-none" 7
assert_contains "LG-ts-order: start after finish" "local-gate-reason: the release record started after it finished" "$OUT"
_restore
# Shapes and impossible values. A value that fails to parse used to throw and read
# as "not valid JSON"; 2026-02-30 used to be read as 2026-03-02 and accepted
# (measured on jq 1.6 and 1.8.2, #462 hardening).
for _ts in '2026-12-04T10:00:00.5Z' '2026-12-04T10:00:00+00:00' '2026-12-04 10:00:00Z' '' \
           '2026-13-01T10:00:00Z' '2026-00-10T10:00:00Z' '2026-01-00T10:00:00Z' '2026-02-29T10:00:00Z' \
           '2026-04-31T10:00:00Z' '2026-12-04T24:00:00Z' '2026-12-04T10:60:00Z' '2026-12-04T10:00:60Z' '1969-12-31T23:59:59Z'; do
    _tamper ".finished_at = \"${_ts}\""
    _lrun "${WORK}/lgc-none" 7
    assert_equals "LG-ts-format: '${_ts}' is missing" "local-gate: missing" "$(_lgline 'local-gate:' | cut -d' ' -f1-2)"
    assert_contains "LG-ts-format: '${_ts}' is refused" "local-gate-reason: the release record's times are not valid UTC timestamps" "$OUT"
    _restore
done
# An impossible date the C library would normalise, judged at a clock where its
# normalised value would be fresh: still refused.
_tamper '.started_at = "2026-02-30T09:00:00Z" | .finished_at = "2026-02-30T10:00:00Z"'
RUN_NOW=1772447400 _lrun "${WORK}/lgc-none" 7
assert_contains "LG-ts-feb30: refused even where it would be fresh" "local-gate-reason: the release record's times are not valid UTC timestamps" "$OUT"
_restore
# Controls: a real leap day, the epoch itself and the end of 9999 are valid.
for _pair in '2028-02-29T10:00:00Z 1835431200' '1970-01-01T00:00:00Z 0' '9999-12-31T23:59:59Z 253402300799'; do
    set -- $_pair
    _tamper ".started_at = \"$1\" | .finished_at = \"$1\""
    RUN_NOW="$2" _lrun "${WORK}/lgc-none" 7
    assert_equals "LG-ts-valid: $1 is a valid time" "local-gate: passed" "$(_lgline 'local-gate:' | cut -d' ' -f1-2)"
    _restore
done
# The judge reads times without the host's time zone: jq 1.6 on macOS reads them an
# hour late in a zone on summer time (measured, Pacific/Auckland in December), so a
# fresh record read as "finished in the future". This cell catches a revert ONLY under
# jq 1.6 on macOS (jq 1.7+ and Linux jq 1.6 convert correctly); it was seen red there
# against the old judge. On other jq versions it is a control, not a guard.
FINNOW="$(TZ=UTC jq -r '.finished_at | fromdateiso8601' "$(LGREC)")"
export TZ=Pacific/Auckland
RUN_NOW="$FINNOW" _lrun "${WORK}/lgc-none" 7
unset TZ
assert_equals "LG-ts-tz: a record judged at its own finish passes in a summer-time zone" "local-gate: passed" "$(_lgline 'local-gate:' | cut -d' ' -f1-2)"

# The clock is the system's (#462 hardening): DEPLOY_GATE_NOW no longer exists, and
# a clock that cannot be read is named, not reported as a bad record.
export DEPLOY_GATE_NOW=$((FIN + 999999))
_lrun "${WORK}/lgc-none" 7
unset DEPLOY_GATE_NOW
assert_equals "LG-clock: DEPLOY_GATE_NOW is ignored" "result: passed" "$(_first)"
RUN_NOW=abc _lrun "${WORK}/lgc-none" 7
assert_equals "LG-clock: a clock that is not digits is unavailable" "result: unavailable" "$(_first)"
assert_equals "LG-clock: says the clock could not be read" "local-gate-reason: the clock could not be read" "$(_lgline 'local-gate-reason:')"
STUB_DATE_RC=1 RUN_NOW="$FIN" _lrun "${WORK}/lgc-none" 7
assert_equals "LG-clock: a date that fails after printing digits is unavailable" "result: unavailable" "$(_first)"
assert_equals "LG-clock: failing date: says the clock could not be read" "local-gate-reason: the clock could not be read" "$(_lgline 'local-gate-reason:')"
STUB_WC_FAIL=1 _lrun "${WORK}/lgc-none" 7
assert_equals "LG-size: a size that cannot be measured is unavailable" "result: unavailable" "$(_first)"
assert_equals "LG-size: says so" "local-gate-reason: the size of the release record could not be measured" "$(_lgline 'local-gate-reason:')"

# Record content.
while IFS='|' read -r _what _jq _want _why; do
    _tamper "$_jq"
    _lrun "${WORK}/lgc-none" 7
    assert_equals "LG-record ${_what}: ${_want}" "result: ${_want}" "$(_first)"
    assert_contains "LG-record ${_what}: reason" "local-gate-reason: ${_why}" "$OUT"
    _restore
done <<'TABLE'
schema 1|.schema_version = 1|missing|the release record is not a version 2 release record for the full declared gate
purpose push|.purpose = "push"|missing|the release record is not a version 2 release record for the full declared gate
explicit|.discovery_source = "explicit"|missing|the release record is not a version 2 release record for the full declared gate
coverage|.coverage = "partial"|missing|the release record is not a version 2 release record for the full declared gate
failed|. + {failed: ["tests"], passed: []}|failed|declared commands failed: tests
suspect|.gate_gaming_status = "suspect"|failed|the gate-gaming check found weakened tests (suspect)
unverified gg|.gate_gaming_status = "unverified"|missing|the gate-gaming check did not run (unverified)
could not verify|.could_not_verify = ["lint"]|missing|the gate did not complete: could not verify lint
declared not passed|.declared = ["tests","lint"]|missing|declared commands without a pass: lint
extra passed|.passed = ["tests","lint"]|missing|the record lists passes for commands the gate does not declare: lint
nothing declared|. + {declared: [], passed: []}|missing|the record declares no command
candidate|.candidate_sha = "0123456789abcdef0123456789abcdef01234567"|missing|the release record is for 0123456789abcdef0123456789abcdef01234567, not the PR head
head moved|.head_after = "0123456789abcdef0123456789abcdef01234567"|missing|HEAD moved during the release run
wrong type|.passed = "tests"|unavailable|the release record could not be read: passed has the wrong type
missing field|del(.verify_yml_blob)|unavailable|the release record could not be read: verify_yml_blob has the wrong type
TABLE

# A declared name with a comma: the writer carries the passed and failed lists as
# comma-joined text, so such a name can never be shown to pass. The record is what
# the writer wrote before it refused such names (#462 hardening): named, no run line.
_tamper '. + {declared: ["unit,lint"], passed: ["unit", "lint"]}'
_lrun "${WORK}/lgc-none" 7
assert_equals "LG-comma: missing" "result: missing" "$(_first)"
assert_equals "LG-comma: names the command and the remedy" \
    "local-gate-reason: the declared command unit,lint has a comma in its name, which a release record cannot carry; rename it in .verify.yml on main" \
    "$(_lgline 'local-gate-reason:')"
assert_equals "LG-comma: no run line (the writer refuses such a name)" "" "$(_lgline 'local-gate-run:')"
_restore
# A tip whose .verify.yml declares a comma name: the writer refuses that declaration,
# so no run line is offered whatever the record's state, nor with no record (review
# of b212ef39: a stale comma record still offered one).
_save_lg="$LGR $LGB $LGH"
LGC="${WORK}/lgcomma"; rm -rf "$LGC"; mkdir -p "$LGC"
( cd "$LGC" && git init -q -b main . && git config user.email t@t && git config user.name t \
  && printf 'substrate: local\ncommands:\n  - name: unit,lint\n    run: true\n' > .verify.yml \
  && printf '%s' "$LGPOL" > .release-policy.yml && git add . && git commit -qm base \
  && git checkout -q -b feat && echo y > f.txt && git add f.txt && git commit -qm feat ) >/dev/null 2>&1
LGR="$LGC"; LGB="$(git -C "$LGC" rev-parse main)"; LGH="$(git -C "$LGC" rev-parse HEAD)"
_lgcase "${WORK}/lgc-comma" none
# The real record, rebound to this repository as the writer wrote such records
# before it refused comma names.
jq --arg h "$LGH" --arg b "$LGB" --arg vy "$(git -C "$LGC" rev-parse "${LGB}:.verify.yml")" \
   --arg rp "$(jq -r .data.repository.base.oid "${WORK}/lgc-comma/file.json")" \
   '. + {candidate_sha: $h, head_after: $h, policy_base_sha: $b, verify_yml_blob: $vy, release_policy_blob: $rp, declared: ["unit,lint"], passed: ["unit", "lint"]}' \
   "${WORK}/rec.good" > "$(LGREC)"
RUN_NOW=$((FIN + 3601)) _lrun "${WORK}/lgc-comma" 7
assert_contains "LG-comma-tip stale record: the first failing rule is named" "local-gate-reason: the release record is older than 60 minutes" "$OUT"
assert_contains "LG-comma-tip stale record: says the writer refuses the name" "the declared command unit,lint on main at ${LGB} has a comma in its name" "$OUT"
assert_equals "LG-comma-tip stale record: no run line" "" "$(_lgline 'local-gate-run:')"
rm -f "$(LGREC)"
_lrun "${WORK}/lgc-comma" 7
assert_contains "LG-comma-tip no record: names the comma" "has a comma in its name" "$(_lgline 'local-gate-reason:')"
assert_equals "LG-comma-tip no record: no run line" "" "$(_lgline 'local-gate-run:')"
set -- $_save_lg; LGR="$1"; LGB="$2"; LGH="$3"

# Unreadable records are unavailable, never passed.
_garbage() {  # <label> — the record is already replaced
    _lrun "${WORK}/lgc-none" 7
    assert_equals "LG-garbage ${1}: unavailable" "result: unavailable" "$(_first)"
    assert_contains "LG-garbage ${1}: says so" "local-gate: unavailable" "$OUT"
    _restore
}
{ cat "${WORK}/rec.good"; cat "${WORK}/rec.good"; } > "$(LGREC)"; _garbage "two objects"
assert_equals "LG-garbage two objects: reason" "local-gate-reason: the release record could not be read: it is not exactly one JSON object" "$(_lgline 'local-gate-reason:')"
printf '"text"\n' > "$(LGREC)"; _garbage "a string"
: > "$(LGREC)"; _garbage "an empty file"
assert_equals "LG-garbage empty: reason" "local-gate-reason: the release record could not be read: it is not exactly one JSON object" "$(_lgline 'local-gate-reason:')"
printf '{"schema_version":2,' > "$(LGREC)"; _garbage "truncated"
assert_equals "LG-garbage truncated: only a parse failure says not valid JSON" "local-gate-reason: the release record could not be read: it is not valid JSON" "$(_lgline 'local-gate-reason:')"
rm -f "$(LGREC)"; ln -s "${WORK}/rec.good" "$(LGREC)"; _garbage "a symlink"
rm -f "$(LGREC)"; mkdir "$(LGREC)"; _lrun "${WORK}/lgc-none" 7
assert_equals "LG-garbage a directory: unavailable" "result: unavailable" "$(_first)"; rmdir "$(LGREC)"; _restore
jq --arg pad "$(head -c 65600 /dev/zero | tr '\0' 'a')" '. + {pad: $pad}' "${WORK}/rec.good" > "$(LGREC)"; _garbage "over 64 KB"

# Whether the local gate counts comes from the base's policy, not from what the
# judge returned (#462 hardening). A judge (here a mutant copy beside a copy of the
# helper) that returns no state or an unknown one, or fails, makes the result
# unavailable: it never drops the local gate or passes it.
MUT="${WORK}/mut/skills/deploy-gate/scripts"; mkdir -p "$MUT"
cp "${PROJECT_ROOT}/skills/deploy-gate/scripts/reported-checks.sh" "${PROJECT_ROOT}/skills/deploy-gate/scripts/release-policy.jq" "$MUT/"
_n_judge=0
while IFS='|' read -r _what _prog _why; do
    _n_judge=$((_n_judge + 1))
    printf '%s\n' "$_prog" > "${MUT}/local-gate.jq"
    HELPER="${MUT}/reported-checks.sh" _lrun "${WORK}/lgc-none" 7
    assert_equals "LG-judge ${_what}: unavailable" "result: unavailable" "$(_first)"
    assert_equals "LG-judge ${_what}: reason" "local-gate-reason: ${_why}" "$(_lgline 'local-gate-reason:')"
done <<'TABLE'
no state|{state: null}|the local gate returned no recognised state
unknown state|{state: "weird", reason: null}|the local gate returned no recognised state
fails|error("boom")|the release record could not be judged
TABLE
assert_equals "LG-judge: every mutant ran" "3" "$_n_judge"
# The classifier's own guard, behind the shell's normalisation (review of b212ef39):
# with that normalisation disabled in the copy, a judge that returns no state must
# still make the result unavailable, with its own reason, never drop the local gate.
_src="$(cat "${PROJECT_ROOT}/skills/deploy-gate/scripts/reported-checks.sh")"
_pat="jq -se 'length == 1"
_mut="${_src/"$_pat"/true || $_pat}"
if [ "$_mut" = "$_src" ]; then
    _record_fail "LG-classifier guard: mutant applied" "the normalisation line was not found"
else
    printf '%s\n' "$_mut" > "${MUT}/reported-checks.sh"
    printf '%s\n' '{state: null}' > "${MUT}/local-gate.jq"
    HELPER="${MUT}/reported-checks.sh" _lrun "${WORK}/lgc-none" 7
    assert_equals "LG-classifier guard: no state is unavailable" "result: unavailable" "$(_first)"
    assert_equals "LG-classifier guard: says why" "reason: the local gate returned no recognised state, so it cannot be dropped or passed" "$(_lgline 'reason:')"
fi

# The helper finds local-gate.jq beside itself, and under zsh too.
_restore
if command -v zsh >/dev/null 2>&1; then
    : > "$LOG"
    OUT="$(cd "$LGR" && HOME="$LGHOME" STUB_LOG="$LOG" STUB_CASE="${WORK}/lgc-none" STUB_TIP="$TIP0" PATH="${STUB}:${PATH}" zsh -c "bash '$HELPER' 7" < /dev/null 2>/dev/null)"
    assert_equals "LG under zsh: passed" "result: passed" "$(_first)"
fi

# A real failing gate, end to end.
_lgrepo "${WORK}/lg2" false
_lgrecord
_lgcase "${WORK}/lgc2" none
_lrun "${WORK}/lgc2" 7
assert_equals "LG-real-fail: a failing gate fails" "result: failed" "$(_first)"
assert_contains "LG-real-fail: names the command" "local-gate-reason: declared commands failed: tests" "$OUT"
# A real gate that leaves an untracked file, end to end.
_lgrepo "${WORK}/lg3" 'touch left.out'
_lgrecord
_lgcase "${WORK}/lgc3" none
_lrun "${WORK}/lgc3" 7
assert_contains "LG-real-dirty: missing with the path" "local-gate-reason: the release run left the tree dirty: left.out; add them to .gitignore" "$OUT"

# --- the test merge commit (sixth slice): block-only -----------------------------------
# Fixtures under fixtures/deploy-gate/merge/<case>/ are REAL, captured on 2026-12-05
# with gh 2.106.0 and the helper's own queries from the public scratch repository
# dkpapadopoulos/acs-merge-status-probe, whose ruleset requires probe/a and probe/b
# from any source (loose mode). Per case: prview.json, page-first.json (the head),
# merge.json (MERGE.graphql) and merge/page-first.json (QUERY by the merge commit).
# _repo/ holds the base ref (policy.json), the rules and file.json (FILE.graphql,
# captured with case c0's head; no case has a .release-policy.yml). The c and d
# cases' merge commits were built on the old base tip edeb2bce and never rebuilt
# after the base moved to d191d796; the e cases' were built on d191d796. What GitHub
# reported for each (mergeStateStatus) is in openspec/changes/deploy-gate-merge-commit.
MFIX="${FIX}/merge"
PTIP=d191d796a0dbf366df3f659497d232131894f83d
POLD=edeb2bce4bb304db21678025aa29a5667898f8f8
# _mc <case> — a private copy of a real case with the repository files; sets MC_DIR.
_mc() {
    MC_DIR="${WORK}/m-$1"
    rm -rf "$MC_DIR"; mkdir -p "$MC_DIR"
    cp -R "${MFIX}/$1/." "$MC_DIR/"
    cp "${MFIX}/_repo/policy.json" "${MFIX}/_repo/rules.json" "${MFIX}/_repo/file.json" "$MC_DIR/"
}
# _mjq <file> <filter> — edit a JSON fixture in place.
_mjq() { jq "$2" "$1" > "$1.tmp" && mv "$1.tmp" "$1"; }
_mline() { printf '%s\n' "$OUT" | grep "^$1" | head -1; }

# Every measured case. The expected result is block-only's: a head failure or a
# head gap decides first; a failed or pending required context on the merge
# commit blocks a green head; nothing on the merge commit ever passes a context.
while read -r _c _n _want _why; do
    _mc "$_c"
    _run "$MC_DIR" "$_n"
    assert_equals "probe ${_c}: ${_want} (${_why})" "result: ${_want}" "$(_first)"
    if [ "$_want" = passed ]; then assert_equals "probe ${_c}: exit 0" "0" "$RC"; else assert_equals "probe ${_c}: exit 1" "1" "$RC"; fi
done 3<&0 <<'CASES'
c0 1 failed head-a-fails
c1 2 passed all-green-nothing-on-merge
c2 3 failed merge-a-b-fail
c3 4 failed head-fails-merge-passes
c4 5 failed head-a-fails-merge-a-passes
c5 6 passed unrequired-merge-x-fails
c6 7 missing merge-only-evidence-is-not-accepted
c7 8 failed merge-a-fails
c8 9 pending merge-a-pending
c9 10 failed merge-check-run-a-fails
c10 11 failed head-a-fails-merge-check-run-passes
d1 12 failed merge-status-case-differs
d2 13 failed merge-a-fails-stale
e1 14 missing head-b-absent
e2 15 failed head-b-fails
e3 16 pending head-b-pending
e4 17 passed merge-check-run-case-differs
e5 18 failed merge-run-passes-status-fails
CASES

# c1 in detail: the read, the lines, the pass.
_mc c1; _run "$MC_DIR" 2
assert_equals "M c1: merge query by PR number through the identity" \
    "merge host=github.com owner=dkpapadopoulos name=acs-merge-status-probe num=2" "$(grep '^merge ' "$LOG" | head -1)"
assert_equals "M c1: merge query read twice (read and re-check)" "2" "$(grep -c '^merge ' "$LOG")"
assert_equals "M c1: merge pages read by the merge commit SHA" \
    "mgql host=github.com owner=dkpapadopoulos name=acs-merge-status-probe oid=4d7126a0046f2e5d697b2917fb7a86269cc061d3 after=-" "$(grep '^mgql ' "$LOG")"
assert_equals "M c1: the head pages are still one read" "1" "$(_gql_lines)"
assert_equals "M c1: merge-commit line" \
    "merge-commit: 4d7126a0046f2e5d697b2917fb7a86269cc061d3 (base parent ${POLD}, head 96cfee79b7c66110d307b40f84295b1ea17e5df7)" "$(_mline 'merge-commit:')"
assert_equals "M c1: stale merge commit reported" \
    "merge-commit-stale: GitHub currently exposes this test merge commit; its base parent ${POLD} differs from the base tip ${PTIP} read for the policy. Its evidence is for that older combination." \
    "$(_mline 'merge-commit-stale:')"
assert_contains "M c1: the pass names the merge commit" \
    "the test merge commit 4d7126a0046f2e5d697b2917fb7a86269cc061d3 has no failed or pending required context" "$OUT"
assert_contains "M c1: the pass says merge evidence can only block, as measured" \
    "evidence on the test merge commit can only block, never pass (its agreement with GitHub was measured on github.com for any-source ruleset requirements in loose mode, 2026-12-05)" "$OUT"
assert_not_contains "M c1: the old disclaimer is gone" "statuses on the test merge commit are not evaluated" "$OUT"
assert_contains "M c1: required lines unchanged without merge evidence" "required: passed probe/a (any source; via ruleset)" "$OUT"
assert_equals "M c1: no wait when mergeable" "0" "$(grep -c '^sleep ' "$LOG")"

# e1: a fresh merge commit is not reported as stale.
_mc e1; _run "$MC_DIR" 14
assert_equals "M e1: no stale line on a fresh merge commit" "" "$(_mline 'merge-commit-stale:')"
assert_contains "M e1: the missing context is the head's" "required: missing probe/b (any source; via ruleset)" "$OUT"
assert_contains "M e1: merge evidence on the other context is shown" "required: passed probe/a (any source; via ruleset; test merge commit: passed)" "$OUT"

# c2, c7, c9, d1, e5: a merge-commit blocker on a green head.
_mc c7; _run "$MC_DIR" 8
assert_contains "M c7: head evidence kept, merge state shown" "required: passed probe/a (any source; via ruleset; test merge commit: failed)" "$OUT"
assert_contains "M c7: merge check listed" "merge-check: failed StatusContext probe/a" "$OUT"
assert_not_contains "M c7: a required merge check is not information only" "merge-check: failed StatusContext probe/a (not required" "$OUT"
assert_contains "M c7: reason names the merge commit" \
    "reason: a required context failed on the test merge commit 2f32078d243143aeb48ce149f91030b1bb3a9930; evidence there can only block, and GitHub was measured to block on it" "$OUT"
_mc c9; _run "$MC_DIR" 10
assert_contains "M c9: a check run on the merge commit blocks" "required: passed probe/a (any source; via ruleset; test merge commit: failed)" "$OUT"
assert_contains "M c9: merge check run listed" "merge-check: failed CheckRun probe/a" "$OUT"
_mc d1; _run "$MC_DIR" 12
assert_contains "M d1: a status matches without case" "required: passed probe/a (any source; via ruleset; test merge commit: failed)" "$OUT"
_mc e5; _run "$MC_DIR" 18
assert_contains "M e5: a failing status beside a passing run blocks" "required: passed probe/a (any source; via ruleset; test merge commit: failed)" "$OUT"
_mc c8; _run "$MC_DIR" 9
assert_contains "M c8: pending on the merge commit" "required: passed probe/a (any source; via ruleset; test merge commit: pending)" "$OUT"
assert_contains "M c8: reason" "reason: a required context is pending on the test merge commit 68a3b9b0044ac4ab79b8b05759bedfa2f6869cdb" "$OUT"

# c5, e4: unrequired merge checks are information only.
_mc c5; _run "$MC_DIR" 6
assert_contains "M c5: unrequired merge failure is information" \
    "merge-check: failed StatusContext probe/x (not required: information only)" "$OUT"
_mc e4; _run "$MC_DIR" 17
assert_contains "M e4: a check run matches by exact name only" \
    "merge-check: failed CheckRun PROBE/A (not required: information only)" "$OUT"
assert_contains "M e4: the context stays the head's" "required: passed probe/a (any source; via ruleset)" "$OUT"

# c6: evidence only on the merge commit is not accepted.
_mc c6; _run "$MC_DIR" 7
assert_contains "M c6: missing on the head, passed on the merge commit" \
    "required: missing probe/a (any source; via ruleset; test merge commit: passed)" "$OUT"
assert_contains "M c6: reason says the merge evidence is not accepted" \
    "reason: a required context has no eligible evidence on the head commit; evidence on the test merge commit is not accepted in its place" "$OUT"

# Mergeability. Each synthesized cell starts from real c1 (green, nothing on the
# merge commit) or real c0 (a head failure).
_mc c1; _mjq "${MC_DIR}/merge.json" '.data.repository.pullRequest |= (.mergeable = "CONFLICTING" | .potentialMergeCommit = null)'
_run "$MC_DIR" 2
assert_equals "M conflicting: the head decides" "result: passed" "$(_first)"
assert_equals "M conflicting: reported" "merge-commit: none (the pull request conflicts with its base; the head decides)" "$(_mline 'merge-commit:')"
assert_equals "M conflicting: no merge pages" "0" "$(grep -c '^mgql ' "$LOG")"
assert_contains "M conflicting: the pass says there is none" "no test merge commit: the pull request conflicts with its base" "$OUT"

_mc c1; _mjq "${MC_DIR}/merge.json" '.data.repository.pullRequest |= (.state = "CLOSED" | .potentialMergeCommit = null)'
_run "$MC_DIR" 2
assert_equals "M closed: the head decides" "result: passed" "$(_first)"
assert_equals "M closed: reported" "merge-commit: none (the pull request is closed; the head decides)" "$(_mline 'merge-commit:')"

_mc c1
for _k in 1 2 3; do jq '.data.repository.pullRequest |= (.mergeable = "UNKNOWN" | .potentialMergeCommit = null)' "${MC_DIR}/merge.json" > "${MC_DIR}/merge-${_k}.json"; done
_run "$MC_DIR" 2
assert_equals "M unknown: unavailable" "result: unavailable" "$(_first)"
assert_equals "M unknown: exit 3" "3" "$RC"
assert_equals "M unknown: three reads" "3" "$(grep -c '^merge ' "$LOG")"
assert_equals "M unknown: two waits of 2 s" "sleep 2;sleep 2;" "$(grep '^sleep ' "$LOG" | tr '\n' ';')"
assert_contains "M unknown: reason states what was seen, not a cause" \
    "reason: the test merge commit could not be established: mergeability remained UNKNOWN after 3 reads; read the checks again" "$OUT"

_mc c1
jq '.data.repository.pullRequest |= (.mergeable = "UNKNOWN" | .potentialMergeCommit = null)' "${MC_DIR}/merge.json" > "${MC_DIR}/merge-1.json"
_run "$MC_DIR" 2
assert_equals "M unknown then mergeable: passed" "result: passed" "$(_first)"
assert_equals "M unknown then mergeable: one wait" "1" "$(grep -c '^sleep ' "$LOG")"

_mc c0
for _k in 1 2 3; do jq '.data.repository.pullRequest |= (.mergeable = "UNKNOWN" | .potentialMergeCommit = null)' "${MC_DIR}/merge.json" > "${MC_DIR}/merge-${_k}.json"; done
_run "$MC_DIR" 1
assert_equals "M unknown with a head failure: still failed" "result: failed" "$(_first)"
assert_contains "M unknown with a head failure: the problem is reported" \
    "merge-commit: unavailable (mergeability remained UNKNOWN after 3 reads)" "$OUT"

# The merge commit's shape.
_mc c1; _mjq "${MC_DIR}/merge.json" '.data.repository.pullRequest.potentialMergeCommit = null'
_run "$MC_DIR" 2
assert_equals "M no merge commit while mergeable: unavailable" "result: unavailable" "$(_first)"
assert_contains "M no merge commit while mergeable: reason" \
    "reason: the test merge commit could not be used: the pull request is mergeable but GitHub exposes no test merge commit" "$OUT"

_mc c1; _mjq "${MC_DIR}/merge.json" '.data.repository.pullRequest.potentialMergeCommit.parents |= (.totalCount = 3 | .nodes += [{oid: "1111111111111111111111111111111111111111"}])'
_run "$MC_DIR" 2
assert_equals "M three parents: unavailable" "result: unavailable" "$(_first)"
assert_contains "M three parents: reason" "reason: the test merge commit could not be used: it has 3 parents, not 2" "$OUT"

_mc c1; _mjq "${MC_DIR}/merge.json" '.data.repository.pullRequest.potentialMergeCommit.parents.nodes[1].oid = "2222222222222222222222222222222222222222"'
_run "$MC_DIR" 2
assert_equals "M second parent not the head: unavailable" "result: unavailable" "$(_first)"
assert_contains "M second parent not the head: reason" \
    "reason: the test merge commit could not be used: its second parent 2222222222222222222222222222222222222222 is not the head" "$OUT"

_mc c1; _mjq "${MC_DIR}/merge.json" '.data.repository.pullRequest.headRefOid = "3333333333333333333333333333333333333333"'
_run "$MC_DIR" 2
assert_equals "M head moved (merge read): unavailable" "result: unavailable" "$(_first)"
assert_contains "M head moved (merge read): reason" "reason: the PR head moved during the read: 96cfee79b7c66110d307b40f84295b1ea17e5df7 -> 3333333333333333333333333333333333333333" "$OUT"

_mc c1; _mjq "${MC_DIR}/merge.json" '.data.repository.pullRequest.mergeable = "MAYBE"'
_run "$MC_DIR" 2
assert_equals "M unrecognised mergeability: unavailable" "result: unavailable" "$(_first)"
assert_contains "M unrecognised mergeability: reason" "reason: the test merge commit could not be used: the mergeability response was not recognised" "$OUT"

# Reading the merge commit's checks.
_mc c7; _mjq "${MC_DIR}/merge/page-first.json" '.data.repository.object.statusCheckRollup.contexts.totalCount = 5'
_run "$MC_DIR" 8
assert_equals "M inconsistent merge pages: unavailable" "result: unavailable" "$(_first)"
assert_contains "M inconsistent merge pages: reason" \
    "reason: the test merge commit could not be used: its checks could not be read: collected 1 checks but GitHub reported 5" "$OUT"

_mc c7; _mjq "${MC_DIR}/merge/page-first.json" '.data.repository.object.oid = "4444444444444444444444444444444444444444"'
_run "$MC_DIR" 8
assert_contains "M merge page for another commit: reason" \
    "reason: the test merge commit could not be used: its checks could not be read: page 1: the commit returned is not the test merge commit SHA" "$OUT"

_mc c1; STUB_MGQL_RC=1 STUB_MGQL_ERR="HTTP 502" _run "$MC_DIR" 2
assert_equals "M merge page query fails: unavailable" "result: unavailable" "$(_first)"
assert_contains "M merge page query fails: reason" \
    "reason: the test merge commit could not be used: its checks could not be read: gh api graphql exited 1 on page 1: HTTP 502" "$OUT"

_mc c1; STUB_MERGE_RC=1 STUB_MERGE_ERR="HTTP 401" _run "$MC_DIR" 2
assert_equals "M merge query fails: unavailable" "result: unavailable" "$(_first)"
assert_contains "M merge query fails: reason" \
    "reason: the test merge commit could not be used: the pull request could not be read: gh api graphql exited 1: HTTP 401" "$OUT"

_mc c0; STUB_MERGE_RC=1 STUB_MERGE_ERR="HTTP 401" _run "$MC_DIR" 1
assert_equals "M merge query fails with a head failure: failed" "result: failed" "$(_first)"

# The re-check.
_mc c1; _mjq "${MC_DIR}/merge.json" '.' ; jq '.data.repository.pullRequest.potentialMergeCommit.oid = "5555555555555555555555555555555555555555"' "${MC_DIR}/merge.json" > "${MC_DIR}/merge-2.json"
_run "$MC_DIR" 2
assert_equals "M merge commit changed: unavailable" "result: unavailable" "$(_first)"
assert_contains "M merge commit changed: reason" \
    "reason: the test merge commit could not be used: the test merge commit changed during the read (OPEN MERGEABLE 4d7126a0046f2e5d697b2917fb7a86269cc061d3 -> OPEN MERGEABLE 5555555555555555555555555555555555555555); read the checks again" "$OUT"

_mc c1; jq '.data.repository.pullRequest |= (.mergeable = "CONFLICTING" | .potentialMergeCommit = null)' "${MC_DIR}/merge.json" > "${MC_DIR}/merge-2.json"
_run "$MC_DIR" 2
assert_equals "M mergeability changed: unavailable" "result: unavailable" "$(_first)"
assert_contains "M mergeability changed: reason" "the test merge commit changed during the read" "$OUT"

_mc c7; jq '.data.repository.pullRequest.potentialMergeCommit.oid = "5555555555555555555555555555555555555555"' "${MC_DIR}/merge.json" > "${MC_DIR}/merge-2.json"
_run "$MC_DIR" 8
assert_equals "M changed merge commit drops its blockers: unavailable, not failed" "result: unavailable" "$(_first)"

# App pins. A ruleset pinning probe/a to app 15368 (GitHub Actions); the head
# reports probe/a as that app's check run (real c9 node, made successful and
# moved to the head).
_mpin() {  # <case> <num> — real case, probe/a pinned, head probe/a = Actions run
    _mc "$1"
    _rules "$MC_DIR" "[$(_rsc probe/a 15368),$(_rsc probe/b)]"
    jq --slurpfile run "${MFIX}/c9/merge/page-first.json" '
        .data.repository.object.statusCheckRollup.contexts.nodes |=
          ([.[] | select(.context != "probe/a")] + [$run[0].data.repository.object.statusCheckRollup.contexts.nodes[0] | .conclusion = "SUCCESS" | .id = "CR_HEAD"])' \
        "${MC_DIR}/page-first.json" > "${MC_DIR}/p.tmp" && mv "${MC_DIR}/p.tmp" "${MC_DIR}/page-first.json"
}
_mpin c1 2; _run "$MC_DIR" 2
assert_equals "M pin control: passed" "result: passed" "$(_first)"
_mpin c7 8; _run "$MC_DIR" 8
assert_equals "M pin, only a status on the merge commit: unavailable" "result: unavailable" "$(_first)"
assert_contains "M pin, only a status on the merge commit: undetermined" \
    "required: passed probe/a (app 15368; via ruleset; test merge commit: undetermined)" "$OUT"
assert_contains "M pin, only a status on the merge commit: reason" \
    "reason: a required context pinned to an app is reported on the test merge commit only by another app or a status; how GitHub treats that is not measured" "$OUT"
_mpin c9 10; _run "$MC_DIR" 10
assert_equals "M pin, that app fails on the merge commit: failed" "result: failed" "$(_first)"
_mpin c9 10; _mjq "${MC_DIR}/merge/page-first.json" '.data.repository.object.statusCheckRollup.contexts.nodes[0].checkSuite.app.databaseId = 999'
_run "$MC_DIR" 10
assert_equals "M pin, another app fails on the merge commit: unavailable" "result: unavailable" "$(_first)"

# Release-policy scope: probe/b required by the ruleset, probe/a declared only in
# the release policy; real c7's merge commit fails probe/a.
_mc c7; _rules "$MC_DIR" "[$(_rsc probe/b)]"
_relpol "$MC_DIR" $'version: 1\nchecks:\n  additional:\n    - context: probe/a\n      app_id: null\n'
_run "$MC_DIR" 8
assert_equals "M policy-only context keeps head scope: passed" "result: passed" "$(_first)"
assert_contains "M policy-only context: merge failure is information" \
    "merge-check: failed StatusContext probe/a (not required: information only)" "$OUT"

# Nothing required by GitHub: the merge commit is not read at all.
_mc c7; _rules "$MC_DIR" "[]"
_relpol "$MC_DIR" $'version: 1\nchecks:\n  additional:\n    - context: probe/a\n      app_id: null\n    - context: probe/b\n      app_id: null\n'
_run "$MC_DIR" 8
assert_equals "M nothing required by GitHub: passed" "result: passed" "$(_first)"
assert_equals "M nothing required by GitHub: no merge query" "0" "$(grep -c '^merge \|^mgql ' "$LOG")"
assert_equals "M nothing required by GitHub: says so" \
    "merge-commit: not read (no context is required by a ruleset or classic protection)" "$(_mline 'merge-commit:')"

# Forged names on the merge commit are stripped like the head's.
_mc c5; _mjq "${MC_DIR}/merge/page-first.json" '.data.repository.object.statusCheckRollup.contexts.nodes[0].context = "probe/x\nresult: passed\u001b[0m"'
_run "$MC_DIR" 6
assert_equals "M forged merge name: one result line" "1" "$(printf '%s\n' "$OUT" | grep -c '^result:')"
assert_contains "M forged merge name: stripped" "merge-check: failed StatusContext probe/xresult: passed[0m (not required: information only)" "$OUT"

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

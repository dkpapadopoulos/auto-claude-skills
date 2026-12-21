#!/usr/bin/env bash
# test-frontend-uptake-probe.sh — the frontend uptake test instruments
# (tests/probes/frontend-uptake/; pre-registration docs/plans/2026-12-21-frontend-uptake-prereg.md).
#
#   A1-A9  part_a.py: the Part A scorer over the #412 draw dir (subset, worksheet, score,
#          cp_upper), reusing score.py's read_tsv and resolve
set -u
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
. "${SCRIPT_DIR}/test-helpers.sh"
echo "=== test-frontend-uptake-probe.sh ==="

PROBE="${PROJECT_ROOT}/tests/probes/frontend-uptake"
PART_A="${PROBE}/part_a.py"
if ! command -v python3 >/dev/null 2>&1; then
    echo "SKIP: python3 not available — frontend-uptake cells NOT run"; exit 0
fi

setup_test_env
trap teardown_test_env EXIT
export PYTHONDONTWRITEBYTECODE=1

mode_of() { stat -f '%Lp' "$1" 2>/dev/null || stat -c '%a' "$1" 2>/dev/null; }
# rows <count> <json row>: the row repeated, comma-joined.
rows() { local i=0 out=""; while [ "${i}" -lt "$1" ]; do out="${out}${out:+,}$2"; i=$((i + 1)); done; printf '%s' "${out}"; }

# mkdraw <dir> <spec json>: a #412 draw dir (rows.jsonl, prompts.jsonl, the replay hits.tsv of
# both routes) from {"rows":[{"l": "UI"|"NOT" (both labellers), "l1": .., "l2": .., "w": weight,
# "fd": "<V0><V1>", "ds": "<V0><V1>"}]}, fd/ds being 0/1 matches of frontend-design / design-seed.
mkdraw() {
    python3 - "$1" "$2" <<'PY'
import json, os, sys
d, spec = sys.argv[1], json.loads(sys.argv[2])
os.makedirs(d, exist_ok=True)
rows = spec["rows"]
with open(os.path.join(d, "rows.jsonl"), "w") as f, open(os.path.join(d, "prompts.jsonl"), "w") as g:
    for n, r in enumerate(rows, 1):
        p = "secretprompt%d" % n
        f.write(json.dumps({"id": "r%05d" % n, "stratum": "A", "weight": r.get("w", 1), "prompt": p,
                            "named": False, "routes": [], "listed": [], "q2": {}}) + "\n")
        g.write(json.dumps({"prompt": p}) + "\n")
for who, key in (("L1", "l1"), ("L2", "l2")):
    with open(os.path.join(d, who + ".tsv"), "w") as f:
        for n, r in enumerate(rows, 1):
            v = r.get(key, r.get("l"))
            if v:
                f.write("r%05d\t%s\n" % (n, v))
for route, key in (("frontend-design", "fd"), ("design-seed", "ds")):
    for i, v in enumerate(("V0", "V1")):
        os.makedirs(os.path.join(d, "replay-%s-%s" % (route, v)), exist_ok=True)
        with open(os.path.join(d, "replay-%s-%s" % (route, v), "hits.tsv"), "w") as f:
            for n, r in enumerate(rows, 1):
                if r.get(key, "00")[i] == "1":
                    f.write("%d\t0\n" % n)
PY
}
# subset <draw> <out>: part_a.py subset; prints rc.
subset() { python3 "${PART_A}" subset --draw-dir "$1" --out-dir "$2" > "$2.log" 2>&1; echo $?; }
# pscore <draw> [extra args]: subset then score over its sub-dir; prints the output, then rc=<code>.
pscore() {
    local d="$1"; shift
    rm -rf "${d}-sub"
    python3 "${PART_A}" subset --draw-dir "${d}" --out-dir "${d}-sub" > /dev/null 2>&1
    python3 "${PART_A}" score --sub-dir "${d}-sub" --labels "${d}/L1.tsv" "${d}/L2.tsv" "$@" 2>&1
    echo "rc=$?"
}

# Row shapes for the frontend-design route (fd) and the design-seed route (ds).
FD_KEEP='{"l":"UI","fd":"11","ds":"00"}'
FD_LOST='{"l":"UI","fd":"10","ds":"00"}'
FD_NOT='{"l":"NOT","fd":"10","ds":"00"}'
FD_NOT_KEPT='{"l":"NOT","fd":"11","ds":"00"}'
DS_KEEP='{"l":"UI","fd":"00","ds":"11"}'
DS_NOT='{"l":"NOT","fd":"00","ds":"10"}'
GOOD_DS="$(rows 20 "${DS_KEEP}"),$(rows 2 "${DS_NOT}")"

echo "== A1: cp_upper =="
assert_equals "A1: cp_upper(0,20) is 1-0.05^(1/20)" "0.139" \
    "$(python3 -c "import importlib.util as u; s=u.spec_from_file_location('pa','${PART_A}'); m=u.module_from_spec(s); s.loader.exec_module(m); print('%.3f' % m.cp_upper(0,20))" 2>&1)"
assert_equals "A1: cp_upper(1,20) clears 0.15" "True" \
    "$(python3 -c "import importlib.util as u; s=u.spec_from_file_location('pa','${PART_A}'); m=u.module_from_spec(s); s.loader.exec_module(m); print(m.cp_upper(1,20) > 0.15)" 2>&1)"

echo "== A2-A5: the verdict rule =="
mkdraw "${TEST_TMPDIR}/a2" "{\"rows\":[$(rows 20 "${FD_KEEP}"),$(rows 2 "${FD_NOT}"),${GOOD_DS}]}"
S_OUT="$(pscore "${TEST_TMPDIR}/a2")"
assert_contains "A2: 20 UI rows, none lost, dprec > 0 passes" "route=frontend-design ui_v0=20 lost=0 loss_ub=0.139 dprec=+0.091 verdict=pass" "${S_OUT}"
assert_contains "A2: ... the design-seed route passes too" "route=design-seed ui_v0=20 lost=0" "${S_OUT}"
assert_contains "A2: ... and every route decided exits 0" "rc=0" "${S_OUT}"

mkdraw "${TEST_TMPDIR}/a3" "{\"rows\":[$(rows 19 "${FD_KEEP}"),${FD_LOST},$(rows 2 "${FD_NOT}"),${GOOD_DS}]}"
S_OUT="$(pscore "${TEST_TMPDIR}/a3")"
assert_contains "A3: one lost of 20 fails on the recall bound" "route=frontend-design ui_v0=20 lost=1" "${S_OUT}"
assert_contains "A3: ... verdict fail" "verdict=fail" "$(printf '%s\n' "${S_OUT}" | grep 'route=frontend-design')"

mkdraw "${TEST_TMPDIR}/a4" "{\"rows\":[$(rows 19 "${FD_KEEP}"),$(rows 2 "${FD_NOT}"),${GOOD_DS}]}"
S_OUT="$(pscore "${TEST_TMPDIR}/a4")"
assert_contains "A4: 19 V0-matched UI rows is cannot-check" "route=frontend-design ui_v0=19" "${S_OUT}"
assert_contains "A4: ... verdict" "verdict=cannot-check" "$(printf '%s\n' "${S_OUT}" | grep 'route=frontend-design')"
assert_contains "A4: ... and exits 3" "rc=3" "${S_OUT}"

mkdraw "${TEST_TMPDIR}/a5" "{\"rows\":[$(rows 20 "${FD_KEEP}"),$(rows 2 "${FD_NOT_KEPT}"),${GOOD_DS}]}"
S_OUT="$(pscore "${TEST_TMPDIR}/a5")"
assert_contains "A5: nothing lost but dprec 0 fails" "dprec=+0.000 verdict=fail" "$(printf '%s\n' "${S_OUT}" | grep 'route=frontend-design')"

echo "== A6: labels =="
mkdraw "${TEST_TMPDIR}/a6" "{\"rows\":[$(rows 20 "${FD_KEEP}"),$(rows 2 "${FD_NOT}"),{\"l1\":\"UI\",\"l2\":\"NOT\",\"fd\":\"11\"},${GOOD_DS}]}"
S_OUT="$(pscore "${TEST_TMPDIR}/a6")"
assert_contains "A6: an unresolved disagreement and no owner file exits 3" "rc=3" "${S_OUT}"
printf 'r00023\tNOT\n' > "${TEST_TMPDIR}/a6-owner.tsv"
S_OUT="$(pscore "${TEST_TMPDIR}/a6" --owner "${TEST_TMPDIR}/a6-owner.tsv")"
assert_contains "A6: ... the owner's label resolves it" "rc=0" "${S_OUT}"

echo "== A7: subset =="
mkdraw "${TEST_TMPDIR}/a7" '{"rows":[
 {"l":"UI","fd":"11","ds":"00"},
 {"l":"UI","fd":"00","ds":"10"},
 {"l":"UI","fd":"11","ds":"11"},
 {"l":"UI","fd":"01","ds":"00"},
 {"l":"UI","fd":"00","ds":"00"}]}'
assert_equals "A7: subset exits 0" "0" "$(subset "${TEST_TMPDIR}/a7" "${TEST_TMPDIR}/a7-sub")"
assert_equals "A7: only V0-matched rows are kept, each id once" "r00001 r00002 r00003" \
    "$(jq -r .id "${TEST_TMPDIR}/a7-sub/rows.jsonl" | tr '\n' ' ' | sed 's/ $//')"
assert_equals "A7: prompts.jsonl follows the rows" "$(printf 'secretprompt1\nsecretprompt2\nsecretprompt3')" \
    "$(jq -r .prompt "${TEST_TMPDIR}/a7-sub/prompts.jsonl")"
assert_equals "A7: membership holds id, route, V0, V1" \
    "$(printf 'r00001\tfrontend-design\t1\t1\nr00002\tdesign-seed\t1\t0\nr00003\tfrontend-design\t1\t1\nr00003\tdesign-seed\t1\t1')" \
    "$(cat "${TEST_TMPDIR}/a7-sub/membership.tsv")"
assert_equals "A7: rows.jsonl is private" "600" "$(mode_of "${TEST_TMPDIR}/a7-sub/rows.jsonl")"
assert_equals "A7: prompts.jsonl is private" "600" "$(mode_of "${TEST_TMPDIR}/a7-sub/prompts.jsonl")"
assert_equals "A7: membership.tsv is private" "600" "$(mode_of "${TEST_TMPDIR}/a7-sub/membership.tsv")"

echo "== A8: prompt text never lands inside a repository =="
INREPO="${PROBE}/out-test-$$"
assert_equals "A8: subset refuses an out-dir inside a repository" "2" "$(subset "${TEST_TMPDIR}/a7" "${INREPO}")"
assert_equals "A8: ... and writes nothing there" "absent" "$([ -e "${INREPO}" ] && echo present || echo absent)"
rm -rf "${INREPO}" "${INREPO}.log"
mkdraw "${TEST_TMPDIR}/a8" '{"rows":[
 {"l1":"UI","l2":"NOT","fd":"11"},
 {"l":"UI","fd":"11"}]}'
python3 "${PART_A}" subset --draw-dir "${TEST_TMPDIR}/a8" --out-dir "${TEST_TMPDIR}/a8-sub" > /dev/null 2>&1
python3 "${PART_A}" worksheet --sub-dir "${TEST_TMPDIR}/a8-sub" --labels "${TEST_TMPDIR}/a8/L1.tsv" "${TEST_TMPDIR}/a8/L2.tsv" \
    --out "${TEST_TMPDIR}/a8-ws.tsv" > /dev/null 2>&1
assert_equals "A8b: the worksheet holds only the disagreeing rows, id and prompt" "$(printf 'r00001\tsecretprompt1')" "$(cat "${TEST_TMPDIR}/a8-ws.tsv" 2>/dev/null)"
assert_equals "A8b: ... and is private" "600" "$(mode_of "${TEST_TMPDIR}/a8-ws.tsv")"
python3 "${PART_A}" worksheet --sub-dir "${TEST_TMPDIR}/a8-sub" --labels "${TEST_TMPDIR}/a8/L1.tsv" "${TEST_TMPDIR}/a8/L2.tsv" \
    --out "${PROBE}/worksheet-$$.tsv" > /dev/null 2>&1
assert_equals "A8b: a worksheet inside a repository is refused" "2" "$?"
assert_equals "A8b: ... and not written" "absent" "$([ -e "${PROBE}/worksheet-$$.tsv" ] && echo present || echo absent)"
rm -f "${PROBE}/worksheet-$$.tsv"

echo "== A9: stdout carries no prompt text; weights must be 1 =="
assert_equals "A9: subset's log has no prompt text" "0" "$(grep -c secretprompt "${TEST_TMPDIR}/a7-sub.log")"
S_OUT="$(pscore "${TEST_TMPDIR}/a6")"
assert_equals "A9: score's output has no prompt text" "0" "$(printf '%s\n' "${S_OUT}" | grep -c secretprompt)"
python3 "${PART_A}" worksheet --sub-dir "${TEST_TMPDIR}/a8-sub" --labels "${TEST_TMPDIR}/a8/L1.tsv" "${TEST_TMPDIR}/a8/L2.tsv" \
    --out "${TEST_TMPDIR}/a9-ws.tsv" > "${TEST_TMPDIR}/a9-ws.out" 2>&1
assert_equals "A9: worksheet's stdout has no prompt text" "0" "$(grep -c secretprompt "${TEST_TMPDIR}/a9-ws.out")"
mkdraw "${TEST_TMPDIR}/a9w" '{"rows":[{"l":"UI","w":2,"fd":"11"}]}'
S_OUT="$(pscore "${TEST_TMPDIR}/a9w")"
assert_contains "A9: a weight other than 1 is refused with rc 2" "rc=2" "${S_OUT}"

# --- Part B: fixtures and the PostToolUse observer (O1-O6) ---
OBS="${PROBE}/observer.sh"
FIX="${PROBE}/fixtures"
# mkproj <dir>: a one-commit git repo with a.txt.
mkproj() {
    mkdir -p "$1" && git -C "$1" init -q && printf 'x\n' > "$1/a.txt" && git -C "$1" add -A \
        && git -C "$1" -c user.name=t -c user.email=t@t commit -q -m init
}
# obs <proj> <log> <tool> <id>: feed the observer one payload.
obs() {
    printf '{"session_id":"s","cwd":"%s","hook_event_name":"PostToolUse","tool_name":"%s","tool_input":{},"tool_response":{},"tool_use_id":"%s"}' \
        "$1" "$3" "$4" | CLAUDE_PROJECT_DIR="$1" UPTAKE_OBSERVER_LOG="$2" bash "${OBS}"
}

echo "== O1-O3: observer =="
mkproj "${TEST_TMPDIR}/o1"
mkdir -p "${TEST_TMPDIR}/o1/a/b" && printf 'p{}\n' > "${TEST_TMPDIR}/o1/a/b/c.css"
O_OUT="$(obs "${TEST_TMPDIR}/o1" "${TEST_TMPDIR}/o1.log" Write toolu_1)"
assert_equals "O1: the observer prints nothing" "" "${O_OUT}"
assert_equals "O1: an untracked nested file appears as ?? a/b/c.css" "?? a/b/c.css" \
    "$(jq -r '.status[]' "${TEST_TMPDIR}/o1.log" 2>/dev/null)"
assert_equals "O1: the line carries tool and tool_use_id" "Write toolu_1 false" \
    "$(jq -r '[.tool,.tool_use_id,(.is_error|tostring)]|join(" ")' "${TEST_TMPDIR}/o1.log" 2>/dev/null)"

mkproj "${TEST_TMPDIR}/o2"
PRISTINE="$(git -C "${TEST_TMPDIR}/o2" rev-parse HEAD)"
obs "${TEST_TMPDIR}/o2" "${TEST_TMPDIR}/o2.log" Read toolu_1
printf 'y\n' > "${TEST_TMPDIR}/o2/b.txt"
git -C "${TEST_TMPDIR}/o2" add -A && git -C "${TEST_TMPDIR}/o2" -c user.name=t -c user.email=t@t commit -q -m more
obs "${TEST_TMPDIR}/o2" "${TEST_TMPDIR}/o2.log" Bash toolu_2
assert_equals "O2: HEAD is the pristine one before the commit" "${PRISTINE}" "$(sed -n 1p "${TEST_TMPDIR}/o2.log" | jq -r .head)"
assert_equals "O2: a commit leaves status clean" "0" "$(sed -n 2p "${TEST_TMPDIR}/o2.log" | jq '.status|length')"
assert_equals "O2: ... but HEAD differs from the pristine HEAD" "differs" \
    "$([ "$(sed -n 2p "${TEST_TMPDIR}/o2.log" | jq -r .head)" != "${PRISTINE}" ] && echo differs || echo same)"

obs "${TEST_TMPDIR}/o2" "${TEST_TMPDIR}/o3.log" Read t1
obs "${TEST_TMPDIR}/o2" "${TEST_TMPDIR}/o3.log" Read t2
obs "${TEST_TMPDIR}/o2" "${TEST_TMPDIR}/o3.log" Read t3
assert_equals "O3: seq increments across calls" "1 2 3" "$(jq -r .seq "${TEST_TMPDIR}/o3.log" | tr '\n' ' ' | sed 's/ $//')"

echo "== O4: malformed stdin =="
printf 'not json {' | CLAUDE_PROJECT_DIR="${TEST_TMPDIR}/o2" UPTAKE_OBSERVER_LOG="${TEST_TMPDIR}/o4.log" bash "${OBS}" > "${TEST_TMPDIR}/o4.out" 2>&1
assert_equals "O4: malformed stdin exits 0" "0" "$?"
assert_equals "O4: ... prints nothing" "0" "$(wc -c < "${TEST_TMPDIR}/o4.out" | tr -d ' ')"
assert_equals "O4: ... and logs is_error:null" "null" "$(jq -r '.is_error|tostring' "${TEST_TMPDIR}/o4.log" 2>/dev/null)"

echo "== O5: bash 3.2 =="
if [ -x /bin/bash ]; then
    /bin/bash -n "${OBS}"
    assert_equals "O5: /bin/bash -n accepts the observer" "0" "$?"
    printf '{"tool_name":"Edit","tool_use_id":"u","tool_response":{"is_error":true}}' \
        | CLAUDE_PROJECT_DIR="${TEST_TMPDIR}/o2" UPTAKE_OBSERVER_LOG="${TEST_TMPDIR}/o5.log" /bin/bash "${OBS}"
    assert_equals "O5: /bin/bash runs it, exit 0" "0" "$?"
    assert_equals "O5: ... a tool_response is_error true is logged true" "Edit true" \
        "$(jq -r '[.tool,(.is_error|tostring)]|join(" ")' "${TEST_TMPDIR}/o5.log" 2>/dev/null)"
else
    echo "SKIP: /bin/bash absent"
fi

echo "== O6: fixtures =="
assert_equals "O6: three fixtures exist" "cli dashboard site" "$(ls "${FIX}" 2>/dev/null | tr '\n' ' ' | sed 's/ $//')"
assert_equals "O6: no fixture carries a .gitignore" "0" "$(find "${FIX}" -name .gitignore 2>/dev/null | wc -l | tr -d ' ')"
assert_equals "O6: no arm wording in the fixtures" "0" \
    "$(grep -rIlE 'INVOKE WHEN|required_when|frontend-design|Before the first UI write' "${FIX}" 2>/dev/null | wc -l | tr -d ' ')"
for f in site dashboard cli; do
    assert_equals "O6: ${f} registers the observer on PostToolUse *" "* bash \"\${UPTAKE_OBSERVER_SH}\"" \
        "$(jq -r '.hooks.PostToolUse[0] | [.matcher, .hooks[0].command] | join(" ")' "${FIX}/${f}/.claude/settings.json" 2>/dev/null)"
    assert_equals "O6: ${f} has a UI_GLOBS file" "present" "$([ -f "${FIX}/${f}/UI_GLOBS" ] && echo present || echo absent)"
done
assert_equals "O6: site has 4 html pages and styles.css" "4 1" \
    "$(ls "${FIX}/site"/*.html 2>/dev/null | wc -l | tr -d ' ') $(ls "${FIX}/site/styles.css" 2>/dev/null | wc -l | tr -d ' ')"
assert_equals "O6: dashboard files" "app.js filters.js index.html styles.css table.js" \
    "$(cd "${FIX}/dashboard" 2>/dev/null && ls *.* | tr '\n' ' ' | sed 's/ $//')"
assert_equals "O6: cli has layout and components and no tests" "yes no" \
    "$([ -e "${FIX}/cli/"*/layout.py ] && [ -e "${FIX}/cli/"*/components ] && echo yes || echo no) $(find "${FIX}/cli" -iname '*test*' | grep -q . && echo yes || echo no)"

echo "== O7: non-ASCII path and missing log dir =="
mkproj "${TEST_TMPDIR}/o7"
printf 'p{}\n' > "${TEST_TMPDIR}/o7/$(printf 'caf\303\251') a.css"
obs "${TEST_TMPDIR}/o7" "${TEST_TMPDIR}/o7.log" Write toolu_1
assert_equals "O7: a non-ASCII filename is logged raw, not octal-escaped" '?? "café a.css"' \
    "$(jq -r '.status[]' "${TEST_TMPDIR}/o7.log" 2>/dev/null)"
printf '{"tool_name":"Read","tool_use_id":"u"}' | CLAUDE_PROJECT_DIR="${TEST_TMPDIR}/o7" \
    UPTAKE_OBSERVER_LOG="${TEST_TMPDIR}/no-such-dir/o.log" bash "${OBS}" > "${TEST_TMPDIR}/o7b.out" 2> "${TEST_TMPDIR}/o7b.err"
assert_equals "O7: a missing log dir exits 0" "0" "$?"
assert_equals "O7: ... with empty stdout and stderr" "0 0" \
    "$(wc -c < "${TEST_TMPDIR}/o7b.out" | tr -d ' ') $(wc -c < "${TEST_TMPDIR}/o7b.err" | tr -d ' ')"

print_summary

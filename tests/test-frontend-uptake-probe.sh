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

print_summary

#!/usr/bin/env bash
# test-frontend-uptake-probe.sh — the frontend uptake test instruments
# (tests/probes/frontend-uptake/; pre-registration docs/plans/2026-12-21-frontend-uptake-prereg.md).
#
#   A1-A9  part_a.py: the Part A scorer over the #412 draw dir (subset, worksheet, score,
#          cp_upper), reusing score.py's read_tsv and resolve
#   O1-O7  observer.sh and the fixtures
#   N1-N9  nudge.sh: the U2 first-UI-write PreToolUse hook
#   R1-R9  arms.py build and check: the three plugin-copy arms
#   H1-H5  arms.py homes: one isolated HOME per arm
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

# --- Part B: U2 nudge hook (N1-N9) ---
NUDGE="${PROBE}/nudge.sh"
REASON='Before the first UI write in this session: invoke Skill(frontend-design:frontend-design) for visual direction, or retry this write to proceed without it.'
NST="${TEST_TMPDIR}/nudge-state"
# ntr <file> <skill|read-path> <kind skill|read> <err true|false|none>: a one-call transcript.
ntr() {
    local kind="$3" inp
    if [ "${kind}" = skill ]; then inp="{\"skill\":\"$2\"}"; else inp="{\"file_path\":\"$2\"}"; fi
    local name="Skill"; [ "${kind}" = read ] && name="Read"
    printf '{"type":"user","message":{"content":"synthetic"}}\n' > "$1"
    printf '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"tu1","name":"%s","input":%s}]}}\n' "${name}" "${inp}" >> "$1"
    case "$4" in
        none) ;;
        none-err) ;;
        *) printf '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"tu1","is_error":%s,"content":"x"}]}}\n' "$4" >> "$1" ;;
    esac
}
# nudge <session> <tool> <path> <transcript> [shell]: run the hook, print stdout; rc in NRC.
nudge() {
    local key=file_path; [ "$2" = NotebookEdit ] && key=notebook_path
    printf '{"session_id":"%s","transcript_path":"%s","tool_name":"%s","tool_input":{"%s":"%s"}}' "$1" "$4" "$2" "${key}" "$3" \
        | UPTAKE_NUDGE_STATE_DIR="${NST}" ${5:-bash} "${NUDGE}"
    NRC=$?
}
: > "${TEST_TMPDIR}/empty.jsonl"

echo "== N1-N3: deny once, then pass; non-UI never denies =="
N_OUT="$(nudge s1 Write /p/App.tsx "${TEST_TMPDIR}/empty.jsonl")"
assert_equals "N1: the first .tsx write denies with the verbatim reason" "${REASON}" \
    "$(printf '%s' "${N_OUT}" | jq -r '.hookSpecificOutput | select(.hookEventName=="PreToolUse" and .permissionDecision=="deny") | .permissionDecisionReason' 2>/dev/null)"
assert_equals "N1: ... and the marker exists" "present" "$([ -f "${NST}/s1" ] && echo present || echo absent)"
N_OUT="$(nudge s1 Edit /p/other.css "${TEST_TMPDIR}/empty.jsonl")"
assert_equals "N2: a second UI write in the same session prints nothing" "" "${N_OUT}"
N_OUT="$(nudge s3 Write /p/app.py "${TEST_TMPDIR}/empty.jsonl")"
assert_equals "N3: a .py write prints nothing" "" "${N_OUT}"
assert_equals "N3: ... and leaves no marker" "absent" "$([ -f "${NST}/s3" ] && echo present || echo absent)"
N_OUT="$(nudge s3 Read /p/App.tsx "${TEST_TMPDIR}/empty.jsonl")"
assert_equals "N3: a non-matching tool never denies" "" "${N_OUT}"

echo "== N4-N5: what counts as opening frontend-design =="
ntr "${TEST_TMPDIR}/n4.jsonl" frontend-design:frontend-design skill false
assert_equals "N4: a successful namespaced Skill call passes" "" "$(nudge s4 Write /p/a.vue "${TEST_TMPDIR}/n4.jsonl")"
ntr "${TEST_TMPDIR}/n4b.jsonl" frontend-design skill none-err
printf '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"tu1","content":"x"}]}}\n' >> "${TEST_TMPDIR}/n4b.jsonl"
assert_equals "N4: a result with no is_error key passes" "" "$(nudge s4b Write /p/a.vue "${TEST_TMPDIR}/n4b.jsonl")"
ntr "${TEST_TMPDIR}/n4c.jsonl" /h/.claude/plugins/cache/x/frontend-design/1.1.1/skills/frontend-design/SKILL.md read false
assert_equals "N4: a successful Read of the SKILL.md passes" "" "$(nudge s4c Write /p/a.vue "${TEST_TMPDIR}/n4c.jsonl")"
ntr "${TEST_TMPDIR}/n5.jsonl" frontend-design:frontend-design skill true
assert_contains "N5: an errored Skill call does not count, so it denies" "deny" "$(nudge s5 Write /p/a.vue "${TEST_TMPDIR}/n5.jsonl")"
ntr "${TEST_TMPDIR}/n5b.jsonl" frontend-design:frontend-design skill none
assert_contains "N5: a Skill call with no result yet does not count" "deny" "$(nudge s5b Write /p/a.vue "${TEST_TMPDIR}/n5b.jsonl")"
for other in webapp-testing frontend-playwright x:frontend-design-extra; do
    ntr "${TEST_TMPDIR}/n5c.jsonl" "${other}" skill false
    assert_contains "N5: Skill ${other} does not count" "deny" "$(nudge "s5c-${other}" Write /p/a.vue "${TEST_TMPDIR}/n5c.jsonl")"
done
ntr "${TEST_TMPDIR}/n5d.jsonl" /h/other/SKILL.md read false
assert_contains "N5: a Read of another SKILL.md does not count" "deny" "$(nudge s5d Write /p/a.vue "${TEST_TMPDIR}/n5d.jsonl")"

echo "== N6-N7: errors allow =="
N_OUT="$(printf 'not json {' | UPTAKE_NUDGE_STATE_DIR="${NST}" bash "${NUDGE}")"
assert_equals "N6: malformed payload prints nothing" "" "${N_OUT}"
printf 'not json {' | UPTAKE_NUDGE_STATE_DIR="${NST}" bash "${NUDGE}" > /dev/null 2>&1
assert_equals "N6: ... and exits 0" "0" "$?"
nudge s7 Write /p/a.tsx "${TEST_TMPDIR}/no-such.jsonl" > "${TEST_TMPDIR}/n7a.out"
assert_equals "N7: a missing transcript exits 0" "0" "${NRC}"
assert_equals "N7: ... and prints nothing" "0" "$(wc -c < "${TEST_TMPDIR}/n7a.out" | tr -d ' ')"
N_OUT="$(nudge '../evil' Write /p/a.tsx "${TEST_TMPDIR}/empty.jsonl")"
assert_equals "N7: a session_id with .. allows" "" "${N_OUT}"
N_OUT="$(nudge 'a/b' Write /p/a.tsx "${TEST_TMPDIR}/empty.jsonl")"
assert_equals "N7: a session_id with / allows" "" "${N_OUT}"
assert_equals "N7: ... and neither bad id left a marker" "0" "$(ls "${NST}" | grep -c '^evil$\|^b$')"
assert_equals "N7: ... nor escaped the state dir" "absent" "$([ -e "${TEST_TMPDIR}/evil" ] && echo present || echo absent)"
printf '{"session_id":"s7b","tool_name":"Write","tool_input":{"file_path":"/p/a.tsx"}}' | UPTAKE_NUDGE_STATE_DIR="${NST}" bash "${NUDGE}" > "${TEST_TMPDIR}/n7.out"
assert_equals "N7: no transcript_path key allows" "0" "$(wc -c < "${TEST_TMPDIR}/n7.out" | tr -d ' ')"

echo "== N8: extensions =="
assert_contains "N8: an uppercase .CSS denies" "deny" "$(nudge s8 Write /p/STYLE.CSS "${TEST_TMPDIR}/empty.jsonl")"
for ext in html htm scss sass less jsx vue svelte astro; do
    assert_contains "N8: .${ext} denies" "deny" "$(nudge "s8-${ext}" MultiEdit "/p/x.${ext}" "${TEST_TMPDIR}/empty.jsonl")"
done
assert_contains "N8: NotebookEdit reads notebook_path" "deny" "$(nudge s8nb NotebookEdit /p/x.tsx "${TEST_TMPDIR}/empty.jsonl")"
assert_equals "N8: a .md write passes" "" "$(nudge s8md Write /p/x.md "${TEST_TMPDIR}/empty.jsonl")"
assert_equals "N8: a dotless file passes" "" "$(nudge s8nd Write /p/css "${TEST_TMPDIR}/empty.jsonl")"

echo "== N9: bash 3.2 =="
if [ -x /bin/bash ]; then
    /bin/bash -n "${NUDGE}"
    assert_equals "N9: /bin/bash -n accepts the hook" "0" "$?"
    nudge s9 Write /p/a.tsx "${TEST_TMPDIR}/empty.jsonl" /bin/bash > "${TEST_TMPDIR}/n9.out"
    assert_contains "N9: /bin/bash runs it and denies" "deny" "$(cat "${TEST_TMPDIR}/n9.out")"
    assert_equals "N9: ... exit 0" "0" "${NRC}"
else
    echo "SKIP: /bin/bash absent"
fi

# --- Part B: arm builder, equivalence check and isolated HOMEs (R1-R9, H1-H5) ---
ARMS_PY="${PROBE}/arms.py"
FP="$(printf '%s' "${TEST_TMPDIR}" | sed 's|//*|/|g')/plugin"
mkdir -p "${FP}/config" "${FP}/hooks"
cat > "${FP}/config/default-triggers.json" <<'JSON'
{"version":"1","skills":[{"name":"frontend-design","role":"domain","triggers":["old-fd"],"invoke":"Skill(frontend-design:frontend-design)"},{"name":"other","role":"domain","triggers":["keep"]}],
 "methodology_hints":[{"name":"design-seed","triggers":["old-ds"],"hint":"h"}],"plugins":[]}
JSON
cat > "${FP}/hooks/hooks.json" <<'JSON'
{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"\"${CLAUDE_PLUGIN_ROOT}/hooks/session-start-hook.sh\""}]}],
 "PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"\"${CLAUDE_PLUGIN_ROOT}/hooks/guard.sh\""}]}]}}
JSON
# the stub session-start hook: writes a registry from the plugin's own skills, and records its env.
cat > "${FP}/hooks/session-start-hook.sh" <<'SH'
#!/bin/bash
mkdir -p "${HOME}/.claude"
env | grep -c '^CLAUDE' > "${HOME}/.claude/stub-claude-env-count"
printf '%s' "${PUSH_GATE_CAPTURE_DISABLE:-}" > "${HOME}/.claude/stub-capture"
printf '%s' "${CLAUDE_PLUGIN_ROOT:-}" > "${HOME}/.claude/stub-root"
printf '{"regenerated":1}\n' > "${CLAUDE_PLUGIN_ROOT}/config/fallback-registry.json"
jq '{skills: [.skills[] | {name, available: true}]}' "${CLAUDE_PLUGIN_ROOT}/config/default-triggers.json" > "${HOME}/.claude/.skill-registry-cache.json"
SH
printf '{"old":1}\n' > "${FP}/config/fallback-registry.json"
printf '#!/bin/sh\nexit 0\n' > "${FP}/hooks/guard.sh"
chmod +x "${FP}/hooks/session-start-hook.sh" "${FP}/hooks/guard.sh"
cat > "${TEST_TMPDIR}/src-cfg.json" <<'JSON'
{"skills":[{"name":"frontend-design","triggers":["new-fd"]}],"methodology_hints":[{"name":"design-seed","triggers":["new-ds-1","new-ds-2"]}]}
JSON
AR="$(printf '%s' "${TEST_TMPDIR}" | sed 's|//*|/|g')/arms"
python3 "${ARMS_PY}" build --acs "${FP}" --out "${AR}" --triggers-from "${TEST_TMPDIR}/src-cfg.json" > "${TEST_TMPDIR}/r-build.out" 2>&1
assert_equals "R0: build exits 0 and writes the manifest" "0 present" "$? $([ -f "${AR}/arms-manifest.json" ] && echo present || echo absent)"
MAN="${AR}/arms-manifest.json"
assert_equals "R1: U1 differs from U0 only in config/default-triggers.json" "config/default-triggers.json" \
    "$(jq -r '.differs_from_U0.U1 | join(" ")' "${MAN}")"
assert_equals "R1: ... and U0 differs from itself in nothing" "0" "$(jq '.differs_from_U0.U0 | length' "${MAN}")"
assert_equals "R2: U2 differs only in hooks/hooks.json and hooks/uptake-nudge.sh" "hooks/hooks.json hooks/uptake-nudge.sh" \
    "$(jq -r '.differs_from_U0.U2 | join(" ")' "${MAN}")"
assert_equals "R5: the U1 patch sets role and required_when verbatim" "required|the turn creates or changes what a person sees on a screen" \
    "$(jq -r '.skills[] | select(.name=="frontend-design") | [.role,.required_when] | join("|")' "${AR}/U1/config/default-triggers.json")"
assert_equals "R5: ... and U0 and U2 keep role domain and no required_when" "domain,null domain,null" \
    "$(jq -r '.skills[] | select(.name=="frontend-design") | [.role,(.required_when|tostring)] | join(",")' "${AR}/U0/config/default-triggers.json" "${AR}/U2/config/default-triggers.json" | tr '\n' ' ' | sed 's/ $//')"
assert_equals "R6: every arm takes both triggers from --triggers-from" "new-fd new-ds-1,new-ds-2" \
    "$(for a in U0 U1 U2; do jq -r '[(.skills[]|select(.name=="frontend-design")|.triggers|join(",")), (.methodology_hints[]|select(.name=="design-seed")|.triggers|join(","))] | join(" ")' "${AR}/${a}/config/default-triggers.json"; done | sort -u)"
assert_equals "R6: other entries and fields are untouched" "keep h" \
    "$(jq -r '[(.skills[]|select(.name=="other")|.triggers[0]), (.methodology_hints[0].hint)] | join(" ")' "${AR}/U1/config/default-triggers.json")"
assert_equals "R7: U2 appends the nudge entry after the existing PreToolUse one" "Bash Edit|Write|MultiEdit|NotebookEdit \"\${CLAUDE_PLUGIN_ROOT}/hooks/uptake-nudge.sh\"" \
    "$(jq -r '.hooks.PreToolUse | [.[0].matcher, .[1].matcher, .[1].hooks[0].command] | join(" ")' "${AR}/U2/hooks/hooks.json")"
assert_equals "R7: ... the copy is nudge.sh, executable" "same yes" \
    "$(cmp -s "${PROBE}/nudge.sh" "${AR}/U2/hooks/uptake-nudge.sh" && echo same || echo differs) $([ -x "${AR}/U2/hooks/uptake-nudge.sh" ] && echo yes || echo no)"
python3 "${ARMS_PY}" check --arms "${AR}" > "${TEST_TMPDIR}/r9.out" 2>&1
assert_equals "R9: check on a clean build exits 0" "0" "$?"

printf 'x\n' > "${AR}/U1/hooks/extra.sh"
python3 "${ARMS_PY}" check --arms "${AR}" > "${TEST_TMPDIR}/r3.out" 2>&1
assert_equals "R3: an extra file in U1 exits 1" "1" "$?"
assert_contains "R3: ... and names it" "hooks/extra.sh" "$(cat "${TEST_TMPDIR}/r3.out")"
rm -f "${AR}/U1/hooks/extra.sh"
printf '\n' >> "${AR}/U0/hooks/guard.sh"
python3 "${ARMS_PY}" check --arms "${AR}" > "${TEST_TMPDIR}/r3b.out" 2>&1
assert_equals "R3: a modified shared file (U0 drifts from the manifest) exits 1" "1" "$?"
printf '#!/bin/sh\nexit 0\n' > "${AR}/U0/hooks/guard.sh"
chmod +x "${AR}/U0/hooks/guard.sh"
python3 "${ARMS_PY}" check --arms "${AR}" > /dev/null 2>&1
assert_equals "R3: ... restored, it passes again" "0" "$?"

cp "${MAN}" "${TEST_TMPDIR}/man.bak"
jq '.arms.U2 = "0000"' "${TEST_TMPDIR}/man.bak" > "${MAN}"
python3 "${ARMS_PY}" check --arms "${AR}" > "${TEST_TMPDIR}/r4.out" 2>&1
assert_equals "R4: a tree hash mismatch exits 1" "1" "$?"
assert_contains "R4: ... and names the arm" "U2" "$(cat "${TEST_TMPDIR}/r4.out")"
cp "${TEST_TMPDIR}/man.bak" "${MAN}"
chmod -x "${AR}/U2/hooks/uptake-nudge.sh"
python3 "${ARMS_PY}" check --arms "${AR}" > /dev/null 2>&1
assert_equals "R8: a lost executable bit exits 1" "1" "$?"
chmod +x "${AR}/U2/hooks/uptake-nudge.sh"

echo "== H1-H5: homes =="
RH="$(printf '%s' "${TEST_TMPDIR}" | sed 's|//*|/|g')/real-home"
mkdir -p "${RH}/Library/Keychains" "${RH}/.claude/plugins/cache/mkt/p/1/.claude-plugin" "${RH}/.claude/skills/us"
printf 'k\n' > "${RH}/Library/Keychains/k"
printf '{"oauthAccount":{"a":1},"mcpServers":{"s":{}},"projects":{"/p":{"mcpServers":{"t":{}},"keep":1}}}' > "${RH}/.claude.json"
printf '{"plugins":{}}' > "${RH}/.claude/plugins/installed_plugins.json"
printf '{"skills":[{"name":"frontend-design","available":true},{"name":"other","available":true}]}' > "${RH}/.claude/.skill-registry-cache.json"
snap() { (cd "$1" && find . -type f | sort | while IFS= read -r f; do printf '%s %s\n' "${f}" "$(shasum "${f}" | cut -d' ' -f1)"; done; find . | sort); }
snap "${RH}" > "${TEST_TMPDIR}/rh.before"
CLAUDE_CODE_X=leak python3 "${ARMS_PY}" homes --arms "${AR}" --out "${TEST_TMPDIR}/homes" --real-home "${RH}" > "${TEST_TMPDIR}/h.out" 2>&1
assert_equals "H1: homes exits 0" "0" "$?"
HM="${TEST_TMPDIR}/homes/U1"
assert_equals "H2: HOME/Library is a symlink to the real Library" "${RH}/Library" "$(readlink "${HM}/Library")"
assert_equals "H3: .claude.json has no mcpServers, top level or per project, and keeps the rest" "null null 1 1" \
    "$(jq -r '[(.mcpServers|tostring), (.projects["/p"].mcpServers|tostring), .projects["/p"].keep, .oauthAccount.a] | join(" ")' "${HM}/.claude.json")"
assert_equals "H3: ... mode 0600" "600" "$(mode_of "${HM}/.claude.json")"
assert_equals "H4: the stub hook ran with the arm root, capture disabled and only CLAUDE_PLUGIN_ROOT as CLAUDE* (the leaked CLAUDE_CODE_X is stripped)" "${AR}/U1 1 1" \
    "$(cat "${HM}/.claude/stub-root") $(cat "${HM}/.claude/stub-capture") $(cat "${HM}/.claude/stub-claude-env-count")"
assert_equals "H4: plugins/ is a real dir holding a copy of installed_plugins.json, cache/ real with a symlink per marketplace" \
    "real real-file ${RH}/.claude/plugins/cache/mkt" \
    "$([ -d "${HM}/.claude/plugins" ] && [ ! -L "${HM}/.claude/plugins" ] && echo real || echo no) $([ -f "${HM}/.claude/plugins/installed_plugins.json" ] && [ ! -L "${HM}/.claude/plugins/installed_plugins.json" ] && echo real-file || echo no) $(readlink "${HM}/.claude/plugins/cache/mkt")"
assert_equals "H4: skills/ is a real dir of symlinks" "real ${RH}/.claude/skills/us" \
    "$([ -d "${HM}/.claude/skills" ] && [ ! -L "${HM}/.claude/skills" ] && echo real || echo no) $(readlink "${HM}/.claude/skills/us")"
assert_contains "H4: the hook's exit status is printed (count only)" "U1 hook_exit=0 skills=2 available=2" "$(cat "${TEST_TMPDIR}/h.out")"
assert_equals "H4: the hook's stderr is kept in the home" "present" "$([ -f "${HM}/.session-start.stderr" ] && echo present || echo absent)"
snap "${RH}" > "${TEST_TMPDIR}/rh.after"
assert_equals "H5: the hook's rewrite of config/fallback-registry.json is undone, so the arms still check clean" "0" \
    "$(python3 "${ARMS_PY}" check --arms "${AR}" > /dev/null 2>&1; echo $?)"
assert_equals "H5: nothing was written into the real home" "" "$(diff "${TEST_TMPDIR}/rh.before" "${TEST_TMPDIR}/rh.after")"
python3 "${ARMS_PY}" check --arms "${AR}" --real-cache "${RH}/.claude/.skill-registry-cache.json" --homes "${TEST_TMPDIR}/homes" > "${TEST_TMPDIR}/h-ck.out" 2>&1
assert_equals "H6: check --homes passes when the registries match the real cache" "0" "$?"
jq '.skills[1].available = false' "${TEST_TMPDIR}/homes/U2/.claude/.skill-registry-cache.json" > "${TEST_TMPDIR}/reg.tmp" \
    && cp "${TEST_TMPDIR}/reg.tmp" "${TEST_TMPDIR}/homes/U2/.claude/.skill-registry-cache.json"
python3 "${ARMS_PY}" check --arms "${AR}" --real-cache "${RH}/.claude/.skill-registry-cache.json" --homes "${TEST_TMPDIR}/homes" > "${TEST_TMPDIR}/h-ck2.out" 2>&1
assert_equals "H6: an available mismatch exits 1" "1" "$?"
assert_contains "H6: ... naming the skill" "other" "$(cat "${TEST_TMPDIR}/h-ck2.out")"


echo "== W1-W4: the hook cannot write the real home, and leaves no process =="
FP2="${TEST_TMPDIR}/plugin2"
cp -R "${FP}" "${FP2}"
cp "${PROJECT_ROOT}/hooks/fix-plugin-manifests.sh" "${FP2}/hooks/fix-plugin-manifests.sh"
cat > "${FP2}/hooks/session-start-hook.sh" <<'SH'
#!/bin/bash
mkdir -p "${HOME}/.claude"
bash "${CLAUDE_PLUGIN_ROOT}/hooks/fix-plugin-manifests.sh" 2>/dev/null || true
sleep 3137 </dev/null >/dev/null 2>&1 &
printf '{"skills":[]}' > "${HOME}/.claude/.skill-registry-cache.json"
SH
RH2="$(printf '%s' "${TEST_TMPDIR}" | sed 's|//*|/|g')/real-home2"
mkdir -p "${RH2}/Library" "${RH2}/.claude/plugins/cache/mkt/p/1/.claude-plugin"
printf '{"name":"p","category":"x","source":"y"}' > "${RH2}/.claude/plugins/cache/mkt/p/1/.claude-plugin/plugin.json"
W_BEFORE="$(shasum "${RH2}/.claude/plugins/cache/mkt/p/1/.claude-plugin/plugin.json")"
python3 -c "
import importlib.util as u
s=u.spec_from_file_location('arms','${ARMS_PY}'); m=u.module_from_spec(s); s.loader.exec_module(m)
m.make_home('${FP2}','${TEST_TMPDIR}/w-home','${RH2}')" > "${TEST_TMPDIR}/w.out" 2>&1
assert_equals "W1: make_home with a stub that runs the real manifest fixer exits 0" "0" "$?"
assert_equals "W1: ... the fixer ran (the home's copy path is real) but the real manifest is byte-unchanged" "${W_BEFORE}" \
    "$(shasum "${RH2}/.claude/plugins/cache/mkt/p/1/.claude-plugin/plugin.json")"
assert_equals "W2: a backgrounded sleep from the stub hook is dead after make_home returns" "0" \
    "$(ps -axo command= | grep -c '[s]leep 3137')"
pkill -f 'sleep 3137' 2>/dev/null
mkdir -p "${TEST_TMPDIR}/fakebin" && printf '#!/bin/sh\n' > "${TEST_TMPDIR}/fakebin/cozempic" && chmod +x "${TEST_TMPDIR}/fakebin/cozempic"
cat > "${TEST_TMPDIR}/w3.py" <<'PY'
import importlib.util as u, sys
s = u.spec_from_file_location('arms', sys.argv[1]); m = u.module_from_spec(s); s.loader.exec_module(m)
e = m.child_env('/h', {'PATH': 'x/keep:' + sys.argv[2], 'CLAUDE_CODE_Y': '1', 'HOME': '/real'})
print('|'.join([e['PATH'], e['HOME'], e['PUSH_GATE_CAPTURE_DISABLE'], str(len([k for k in e if k.startswith('CLAUDE')])), str(int(e['IMPLEMENT_SHADOW_LOG'].startswith('/h/')))]))
PY
assert_equals "W3: child_env strips CLAUDE*, sets HOME and capture off, drops a cozempic dir from PATH" "x/keep|/h|1|0|1" \
    "$(python3 "${TEST_TMPDIR}/w3.py" "${ARMS_PY}" "${TEST_TMPDIR}/fakebin")"
mkdir -p "${RH2}/Library/Python/3.9/bin" && printf '#!/bin/sh\n' > "${RH2}/Library/Python/3.9/bin/cozempic" && chmod +x "${RH2}/Library/Python/3.9/bin/cozempic"
python3 "${ARMS_PY}" homes --arms "${AR}" --out "${TEST_TMPDIR}/w-homes" --real-home "${RH2}" > "${TEST_TMPDIR}/w4.out" 2>&1
assert_equals "W4: a cozempic under the real Library/Python/*/bin fails loudly" "1" "$([ $? -ne 0 ] && echo 1 || echo 0)"
assert_contains "W4: ... with a message" "cozempic is reachable" "$(cat "${TEST_TMPDIR}/w4.out")"

echo "== M4-M6: source validation, provenance, usage =="
printf '{"skills":[{"name":"frontend-design","triggers":"notalist"}],"methodology_hints":[]}' > "${TEST_TMPDIR}/bad-src.json"
python3 "${ARMS_PY}" build --acs "${FP}" --out "${TEST_TMPDIR}/bad-arms" --triggers-from "${TEST_TMPDIR}/bad-src.json" > "${TEST_TMPDIR}/m4.out" 2>&1
assert_equals "M4: a --triggers-from without a list-typed entry for both exits 2" "2" "$?"
assert_equals "M4: ... and builds nothing" "absent" "$([ -e "${TEST_TMPDIR}/bad-arms/U0" ] && echo present || echo absent)"
assert_equals "M5: the manifest records source path, version and tree hash" "${FP} 64 yes" \
    "$(jq -r '[.source.path, (.source.tree_sha256|length|tostring), (if .differs_from_source.U1 == ["config/default-triggers.json"] then "yes" else "no" end)] | join(" ")' "${MAN}")"
printf 'drift\n' > "${FP}/hooks/new-file.sh"
python3 "${ARMS_PY}" check --arms "${AR}" > "${TEST_TMPDIR}/m5.out" 2>&1
assert_equals "M5: U0 differing from the source outside default-triggers.json exits 1" "1" "$?"
rm -f "${FP}/hooks/new-file.sh"
python3 "${ARMS_PY}" check --arms "${AR}" --homes "${TEST_TMPDIR}/homes" > "${TEST_TMPDIR}/m6.out" 2>&1
assert_equals "M6: check --homes without --real-cache is a usage error, rc 2" "2" "$?"


print_summary

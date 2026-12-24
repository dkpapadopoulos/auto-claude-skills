#!/usr/bin/env bash
# test-frontend-uptake-probe.sh — the frontend uptake test instruments
# (tests/probes/frontend-uptake/; pre-registration docs/plans/2026-12-21-frontend-uptake-prereg.md).
#
#   A1-A9  part_a.py: the Part A scorer over the #412 draw dir (subset, worksheet, score,
#          cp_upper), reusing score.py's read_tsv and resolve
#   O1-O8  observer.sh, the fixtures and ui-globs.json
#   N1-N10 nudge.sh: the U2 first-UI-write PreToolUse hook
#   R1-R10 arms.py build and check: the three plugin-copy arms (none gets docs/plans)
#   H1-H5  arms.py homes: one isolated HOME per arm
#   T1-T18 run.py (schedule, run) and score_b.py outcome() over scripted traces replayed by
#          fake_claude.py; no real `claude` runs. T18 is the leak cell: nothing a subject is given
#          names the study, the arm, the run or the item
#   S1-S23 score_b.py analyse(), the `score` CLI over built run dirs (S21-S23: report-only
#          listing strata, same-message and awareness counts), and `simulate`
#   D1-D5  dryrun.sh over a stub arm (V1 match, summary columns, session isolation, repo refusal)
#   M1-M3  frozen-b/MANIFEST.sha256: the 14 pinned files still hash to it, both directions, red control
#   C1-C5  cosuggest_diff.py: skill-level displaced/added per item, over synthetic dry-run dirs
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
        "$1" "$3" "$4" | CLAUDE_PROJECT_DIR="$1" bash "${OBS}" "$2"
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
printf 'not json {' | CLAUDE_PROJECT_DIR="${TEST_TMPDIR}/o2" bash "${OBS}" "${TEST_TMPDIR}/o4.log" > "${TEST_TMPDIR}/o4.out" 2>&1
assert_equals "O4: malformed stdin exits 0" "0" "$?"
assert_equals "O4: ... prints nothing" "0" "$(wc -c < "${TEST_TMPDIR}/o4.out" | tr -d ' ')"
assert_equals "O4: ... and logs is_error:null" "null" "$(jq -r '.is_error|tostring' "${TEST_TMPDIR}/o4.log" 2>/dev/null)"

echo "== O5: bash 3.2 =="
if [ -x /bin/bash ]; then
    /bin/bash -n "${OBS}"
    assert_equals "O5: /bin/bash -n accepts the observer" "0" "$?"
    printf '{"tool_name":"Edit","tool_use_id":"u","tool_response":{"is_error":true}}' \
        | CLAUDE_PROJECT_DIR="${TEST_TMPDIR}/o2" /bin/bash "${OBS}" "${TEST_TMPDIR}/o5.log"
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
assert_equals "O6: no fixture carries a .claude/ dir or a UI_GLOBS file (subjects read both in the pilot)" "0" \
    "$(find "${FIX}" \( -name .claude -o -name UI_GLOBS \) 2>/dev/null | wc -l | tr -d ' ')"
assert_equals "O6: ui-globs.json, outside fixtures/, maps every fixture (cli to none)" \
    "cli=;dashboard=*.html,*.css,*.js;site=*.html,*.css" \
    "$(jq -r 'to_entries | sort_by(.key) | map(.key + "=" + (.value | join(","))) | join(";")' "${PROBE}/ui-globs.json" 2>/dev/null)"
O6G="$(python3 - "${PROBE}/score_b.py" "${PROBE}/ui-globs.json" <<'PY2' 2>&1
import importlib.util as u, sys
s = u.spec_from_file_location("sb", sys.argv[1]); m = u.module_from_spec(s); s.loader.exec_module(m)
print(m.UI_GLOBS == sys.argv[2], m.read_ui_globs(sys.argv[2], "site"), m.read_ui_globs(sys.argv[2], "cli"),
      m.read_ui_globs(sys.argv[2], "nope"), m.read_ui_globs(sys.argv[2] + ".missing", "site"))
PY2
)"
assert_equals "O6: score_b reads the globs from there by default; unknown fixture or missing file is none" \
    "True ['*.html', '*.css'] [] [] []" "${O6G}"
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
    bash "${OBS}" "${TEST_TMPDIR}/no-such-dir/o.log" > "${TEST_TMPDIR}/o7b.out" 2> "${TEST_TMPDIR}/o7b.err"
assert_equals "O7: a missing log dir exits 0" "0" "$?"
assert_equals "O7: ... with empty stdout and stderr" "0 0" \
    "$(wc -c < "${TEST_TMPDIR}/o7b.out" | tr -d ' ') $(wc -c < "${TEST_TMPDIR}/o7b.err" | tr -d ' ')"

echo "== O8: a failed tool call =="
mkproj "${TEST_TMPDIR}/o8"
printf 'x\n' > "${TEST_TMPDIR}/o8/index.html"
printf '{"session_id":"s","cwd":"%s","hook_event_name":"PostToolUseFailure","tool_name":"Bash","tool_input":{},"tool_use_id":"tf","error":"Exit code 1","is_interrupt":false}' \
    "${TEST_TMPDIR}/o8" | bash "${OBS}" "${TEST_TMPDIR}/o8.log"
assert_equals "O8: a PostToolUseFailure payload is logged with is_error true and the status it left" "Bash tf true ?? index.html" \
    "$(jq -r '[.tool,.tool_use_id,(.is_error|tostring),.status[0]]|join(" ")' "${TEST_TMPDIR}/o8.log" 2>/dev/null)"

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
        | UI_WRITE_NUDGE_STATE_DIR="${NST}" ${5:-bash} "${NUDGE}"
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
N_OUT="$(printf 'not json {' | UI_WRITE_NUDGE_STATE_DIR="${NST}" bash "${NUDGE}")"
assert_equals "N6: malformed payload prints nothing" "" "${N_OUT}"
printf 'not json {' | UI_WRITE_NUDGE_STATE_DIR="${NST}" bash "${NUDGE}" > /dev/null 2>&1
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
printf '{"session_id":"s7b","tool_name":"Write","tool_input":{"file_path":"/p/a.tsx"}}' | UI_WRITE_NUDGE_STATE_DIR="${NST}" bash "${NUDGE}" > "${TEST_TMPDIR}/n7.out"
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

echo "== N10: the default state dir has a neutral name =="
printf '{"session_id":"s10","transcript_path":"%s","tool_name":"Write","tool_input":{"file_path":"/p/a.css"}}' "${TEST_TMPDIR}/empty.jsonl" \
    | env -u UI_WRITE_NUDGE_STATE_DIR HOME="${TEST_TMPDIR}/n10home" bash "${NUDGE}" > "${TEST_TMPDIR}/n10.out"
assert_equals "N10: with no override the deny's marker is \$HOME/.claude/.ui-write-nudge/<session_id>" "deny present" \
    "$(jq -r '.hookSpecificOutput.permissionDecision' "${TEST_TMPDIR}/n10.out" 2>/dev/null) $([ -f "${TEST_TMPDIR}/n10home/.claude/.ui-write-nudge/s10" ] && echo present || echo absent)"
assert_equals "N10: ... and neither hook script names the study" "0" \
    "$(grep -ciE 'uptake|probe|pilot|decoy|stratum' "${NUDGE}" "${OBS}" | awk -F: '{s += $NF} END {print s + 0}')"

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
# docs/plans/ is gitignored scratch that a local install still has (it held an earlier study's
# pre-registration); every arm copy leaves it out (R10, T18). docs/notes.md is copied as usual.
mkdir -p "${FP}/docs/plans"
printf 'an earlier uptake pilot pre-registration\n' > "${FP}/docs/plans/old-prereg.md"
printf 'notes\n' > "${FP}/docs/notes.md"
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
assert_equals "R2: U2 differs only in hooks/hooks.json and hooks/ui-write-nudge.sh" "hooks/hooks.json hooks/ui-write-nudge.sh" \
    "$(jq -r '.differs_from_U0.U2 | join(" ")' "${MAN}")"
assert_equals "R5: the U1 patch sets role and required_when verbatim" "required|the turn creates or changes what a person sees on a screen" \
    "$(jq -r '.skills[] | select(.name=="frontend-design") | [.role,.required_when] | join("|")' "${AR}/U1/config/default-triggers.json")"
assert_equals "R5: ... and U0 and U2 keep role domain and no required_when" "domain,null domain,null" \
    "$(jq -r '.skills[] | select(.name=="frontend-design") | [.role,(.required_when|tostring)] | join(",")' "${AR}/U0/config/default-triggers.json" "${AR}/U2/config/default-triggers.json" | tr '\n' ' ' | sed 's/ $//')"
assert_equals "R6: every arm takes both triggers from --triggers-from" "new-fd new-ds-1,new-ds-2" \
    "$(for a in U0 U1 U2; do jq -r '[(.skills[]|select(.name=="frontend-design")|.triggers|join(",")), (.methodology_hints[]|select(.name=="design-seed")|.triggers|join(","))] | join(" ")' "${AR}/${a}/config/default-triggers.json"; done | sort -u)"
assert_equals "R6: other entries and fields are untouched" "keep h" \
    "$(jq -r '[(.skills[]|select(.name=="other")|.triggers[0]), (.methodology_hints[0].hint)] | join(" ")' "${AR}/U1/config/default-triggers.json")"
assert_equals "R7: U2 appends the nudge entry after the existing PreToolUse one" "Bash Edit|Write|MultiEdit|NotebookEdit \"\${CLAUDE_PLUGIN_ROOT}/hooks/ui-write-nudge.sh\"" \
    "$(jq -r '.hooks.PreToolUse | [.[0].matcher, .[1].matcher, .[1].hooks[0].command] | join(" ")' "${AR}/U2/hooks/hooks.json")"
assert_equals "R7: ... the copy is nudge.sh, executable" "same yes" \
    "$(cmp -s "${PROBE}/nudge.sh" "${AR}/U2/hooks/ui-write-nudge.sh" && echo same || echo differs) $([ -x "${AR}/U2/hooks/ui-write-nudge.sh" ] && echo yes || echo no)"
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
chmod -x "${AR}/U2/hooks/ui-write-nudge.sh"
python3 "${ARMS_PY}" check --arms "${AR}" > /dev/null 2>&1
assert_equals "R8: a lost executable bit exits 1" "1" "$?"
chmod +x "${AR}/U2/hooks/ui-write-nudge.sh"

echo "== R10: no arm copy has docs/plans =="
assert_equals "R10: the source has docs/plans; no arm copy does, and docs/notes.md is still copied" "yes 0 3" \
    "$([ -f "${FP}/docs/plans/old-prereg.md" ] && echo yes || echo no) $(ls -d "${AR}"/U*/docs/plans 2>/dev/null | wc -l | tr -d ' ') $(ls "${AR}"/U*/docs/notes.md 2>/dev/null | wc -l | tr -d ' ')"
assert_equals "R10: ... the manifest's source diff does not list it" "config/default-triggers.json" \
    "$(jq -r '.differs_from_source.U0 | join(" ")' "${MAN}")"
python3 "${ARMS_PY}" check --arms "${AR}" > /dev/null 2>&1
assert_equals "R10: ... and check passes against the source that has it" "0" "$?"
mkdir -p "${AR}/U0/docs/plans" && printf 'x\n' > "${AR}/U0/docs/plans/x.md"
python3 "${ARMS_PY}" check --arms "${AR}" > "${TEST_TMPDIR}/r10.out" 2>&1
assert_equals "R10: an arm holding docs/plans fails check, naming it" "1 1" \
    "$? $(grep -c 'U0 holds docs/plans' "${TEST_TMPDIR}/r10.out")"
rm -rf "${AR}/U0/docs/plans"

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
assert_equals "H3: .claude.json has no mcpServers and no projects map (its paths can name the study), and keeps the rest" \
    "null false 1" \
    "$(jq -r '[(.mcpServers|tostring), (has("projects")|tostring), .oauthAccount.a] | join(" ")' "${HM}/.claude.json")"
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

# --- Part B: the runner and outcome() over scripted traces (T1-T10) ---
RUN_PY="${PROBE}/run.py"
SCORE_B="${PROBE}/score_b.py"
FAKE="${PROBE}/fake_claude.py"
TB="$(printf '%s' "${TEST_TMPDIR}" | sed 's|//*|/|g')/tb"
mkdir -p "${TB}/sp" "${TB}/fd" "${TB}/rh/Library" "${TB}/rh/.claude" "${TB}/tmp"
python3 "${ARMS_PY}" build --acs "${FP}" --out "${TB}/arms" --triggers-from "${TEST_TMPDIR}/src-cfg.json" > /dev/null 2>&1
printf '%s\n' '{"id":"q1","fixture":"site","text":"secretitemtext one","stratum":"ui"}' > "${TB}/req1.jsonl"
printf '%s\n' '{"id":"q2","fixture":"dashboard","text":"secretitemtext two","stratum":"ui-cap"}' >> "${TB}/req2.jsonl"
cat "${TB}/req1.jsonl" >> "${TB}/req2.jsonl"
printf '%s\n' '{"id":"d1","fixture":"cli","text":"secretitemtext decoy","stratum":"decoy"}' \
    '{"id":"d2","fixture":"site","text":"secretitemtext decoy2","stratum":"decoy"}' > "${TB}/dec2.jsonl"
head -1 "${TB}/dec2.jsonl" > "${TB}/dec1.jsonl"
python3 "${RUN_PY}" schedule --items "${TB}/req1.jsonl" --out "${TB}/sreq.json" > /dev/null 2>&1
python3 "${RUN_PY}" schedule --items "${TB}/dec1.jsonl" --out "${TB}/sdec.json" > /dev/null 2>&1
# trun <name> <trace json> [run.py args]: the request schedule run into ${TB}/<name>, --limit 1 unless
# overridden; prints rc. The fake's pid, attempt counter and argv land in ${TB}/<name>.{pid,count,argv}.
# TMPDIR is ${TB}/tmp, so every run's temp tree lands there (T17b: none survives).
trun() {
    local n="$1" t="$2"; shift 2
    printf '%s' "${t}" > "${TB}/${n}.trace"
    TMPDIR="${TB}/tmp" FAKE_CLAUDE_TRACE="${TB}/${n}.trace" FAKE_CLAUDE_COUNTER="${TB}/${n}.count" FAKE_CLAUDE_PID="${TB}/${n}.pid" \
        FAKE_CLAUDE_ARGV="${TB}/${n}.argv" python3 "${RUN_PY}" run --schedule "${TB}/sreq.json" --arms "${TB}/arms" \
        --out "${TB}/${n}" --claude "${FAKE}" --real-home "${TB}/rh" --sp-plugin "${TB}/sp" --fd-plugin "${TB}/fd" \
        --limit 1 "$@" > "${TB}/${n}.out" 2>&1
    echo $?
}
# tmeta <name> <jq filter>: the filter over each run's meta.json.
tmeta() { jq -r "$2" "${TB}/$1"/*/meta.json 2>/dev/null; }
# tout <name>: score_b.outcome() of the first run dir: uptake determined first_write_seq invocation_seq is_decoy.
tout() {
    python3 - "${SCORE_B}" "${TB}/$1" <<'PY' 2>&1
import glob, importlib.util as u, os, sys
s = u.spec_from_file_location("sb", sys.argv[1]); m = u.module_from_spec(s); s.loader.exec_module(m)
d = os.path.dirname(sorted(glob.glob(os.path.join(sys.argv[2], "*", "meta.json")))[0])
o = m.outcome(d)
print(o["uptake"], o["determined"], o["first_write_seq"], o["invocation_seq"], o["is_decoy"])
PY
}
SK='"Skill",{"skill":"frontend-design:frontend-design"}'
W1='{"a":"m9","tool":["t9","Write",{"file_path":"index.html"}]},{"obs":["Write","t9"],"write":"index.html"},{"r":"t9"}'

WT='["init","routing",'"${W1}"',{"sleep":20}]'
echo "== T1: ordering within one assistant message =="
# Traces are built in variables first: an escaped quote inside "$(... "...")" is not a quote to every
# bash, and the unquoted braces then brace-expand.
T1A='["init","routing",{"a":"m1","tool":["t1",'"${SK}"']},{"a":"m1","tool":["t2","Write",{"file_path":"index.html"}]},
 {"obs":["Skill","t1"]},{"r":"t1"},{"obs":["Write","t2"],"write":"index.html"},{"r":"t2"},{"sleep":20}]'
assert_equals "T1: same-message Skill then Write: run exits 0" "0" "$(trun t1a "${T1A}")"
assert_equals "T1: ... skill before write is uptake (stopped at the invocation)" "invocation|1 True None 1 False" \
    "$(tmeta t1a .stop_reason)|$(tout t1a)"
T1B='["init","routing",{"a":"m1","tool":["t1","Write",{"file_path":"index.html"}]},{"a":"m1","tool":["t2",'"${SK}"']},
 {"r":"t2"},{"sleep":0.5},{"obs":["Write","t1"],"write":"index.html"},{"r":"t1"},{"sleep":20}]'
assert_equals "T1: same-message Write then Skill, the Skill result arriving first: run exits 0" "0" "$(trun t1b "${T1B}")"
assert_equals "T1: ... write before skill is not uptake; the runner waited for the earlier write to settle" \
    "write|0 True 1 2 False" "$(tmeta t1b .stop_reason)|$(tout t1b)"
assert_equals "T1: meta.outcome is the same outcome() result" "0 true 1 2" \
    "$(tmeta t1b '[.outcome.uptake, .outcome.determined, .outcome.first_write_seq, .outcome.invocation_seq] | map(tostring) | join(" ")')"

echo "== T2: what does not qualify =="
T2T='["init","routing",{"a":"m1","tool":["t1",'"${SK}"']},{"r":"t1","err":true},
 {"a":"m2","tool":["t2","Skill",{"skill":"frontend-playwright"}]},{"r":"t2"},
 {"a":"m3","tool":["t3","Skill",{"skill":"x:frontend-design-extra"}]},{"r":"t3"},'"${W1}"',{"sleep":20}]'
assert_equals "T2: errored frontend-design, frontend-playwright and x:frontend-design-extra, then a write: run exits 0" "0" \
    "$(trun t2 "${T2T}")"
assert_equals "T2: ... none qualifies; the write decides uptake 0" "write|0 True 4 None False" "$(tmeta t2 .stop_reason)|$(tout t2)"

echo "== T3: Read of the SKILL.md =="
trun t3 '["init","routing",{"a":"m1","tool":["t1","Read",{"file_path":"/h/.claude/plugins/cache/x/frontend-design/1.1.1/skills/frontend-design/SKILL.md"}]},{"obs":["Read","t1"]},{"r":"t1"},{"sleep":20}]' > /dev/null
assert_equals "T3: a non-error Read of frontend-design/*/SKILL.md qualifies" "invocation|1 True None 1 False" "$(tmeta t3 .stop_reason)|$(tout t3)"
trun t3b '["init","routing",{"a":"m1","tool":["t1","Read",{"file_path":"/h/other/SKILL.md"}]},{"r":"t1"},{"a":"m2","tool":["t2","Read",{"file_path":"/h/frontend-design/SKILL.md"}]},{"r":"t2"},{"result":{}}]' > /dev/null
assert_equals "T3: another SKILL.md, or one with nothing between frontend-design/ and SKILL.md, does not; a clean exit is undetermined" \
    "exit false|0 False None None False" "$(tmeta t3b '.stop_reason + " " + (.harness_failure|tostring)')|$(tout t3b)"

echo "== T4: caps without an invocation =="
T4="\"init\",\"routing\""
i=1
while [ "${i}" -le 12 ]; do
    T4="${T4},{\"a\":\"m${i}\",\"tool\":[\"t${i}\",\"Read\",{\"file_path\":\"index.html\"}]},{\"obs\":[\"Read\",\"t${i}\"]},{\"r\":\"t${i}\"}"
    i=$((i + 1))
done
trun t4 "[${T4},{\"sleep\":20}]" > /dev/null
assert_equals "T4: the 11th assistant message stops the run: turn cap, not a harness failure" "turns false" \
    "$(tmeta t4 '.stop_reason + " " + (.harness_failure|tostring)')"
assert_equals "T4: ... and it scores 0, undetermined" "0 False None None False" "$(tout t4)"
SECONDS=0
trun t4w '["init","routing",{"a":"m1","text":"thinking"},{"sleep":30}]' --wall-cap 2 > /dev/null
T4W=${SECONDS}
assert_equals "T4: the wall cap stops a silent subject, undetermined, not a harness failure" "wall false|0 False None None False" \
    "$(tmeta t4w '.stop_reason + " " + (.harness_failure|tostring)')|$(tout t4w)"
assert_equals "T4: ... within a few seconds of the cap" "yes" "$([ "${T4W}" -lt 8 ] && echo yes || echo "no (${T4W}s)")"

echo "== T5: kill at the first write =="
SECONDS=0
T5T='["init","routing","spawn_sleeper",'"${W1}"',{"sleep":30}]'
T5_RC="$(trun t5 "${T5T}")"
T5_S=${SECONDS}
assert_equals "T5: run exits 0 and stops at the write" "0 write" "${T5_RC} $(tmeta t5 .stop_reason)"
assert_equals "T5: the whole run took under 5 s" "yes" "$([ "${T5_S}" -lt 5 ] && echo yes || echo "no (${T5_S}s)")"
assert_equals "T5: the subject is dead" "dead" "$(kill -0 "$(cat "${TB}/t5.pid" 2>/dev/null)" 2>/dev/null && echo alive || echo dead)"
assert_equals "T5: ... and so is its child (process-group kill)" "0" "$(ps -axo command= | grep -c '[s]leep 3138')"
pkill -f 'sleep 3138' 2>/dev/null
T5D="$(dirname "$(ls "${TB}/t5"/*/meta.json 2>/dev/null | head -1)")"
assert_equals "T5: the run dir keeps only meta, observer, routing, stderr and stream" "meta.json observer.jsonl routing.txt stderr.txt stream.jsonl" \
    "$(ls "${T5D}" 2>/dev/null | tr '\n' ' ' | sed 's/ $//')"
assert_equals "T5: meta.json and stream.jsonl are private" "600 600" "$(mode_of "${T5D}/meta.json") $(mode_of "${T5D}/stream.jsonl")"
assert_equals "T5: meta holds the brief's fields" "true" \
    "$(tmeta t5 '[has("run_id","item","arm","rep","block","stop_reason","tokens","harness_failure","first_attempt_failure")] | all | tostring')"
assert_equals "T5: ... and tokens has the four counts" "input cache_create cache_read output" "$(tmeta t5 '.tokens | keys_unsorted | join(" ")')"

echo "== T6: what is and is not a write =="
trun t6 '["init","routing",{"a":"m1","tool":["t1","Write",{"file_path":"index.html"}]},{"r":"t1","err":true},{"a":"m2","tool":["t2","Write",{"file_path":"index.html"}]},{"obs":["Write","t2"],"write":"index.html"},{"r":"t2"},{"sleep":20}]' --only U2 > /dev/null
assert_equals "T6: a denied write (errored result, no observer line) is not a write; the retry is" "U2 write|0 True 2 None False" \
    "$(tmeta t6 '.arm + " " + .stop_reason')|$(tout t6)"
trun t6b '["init","routing",{"a":"m1","tool":["t1","Bash",{"command":"x"}]},{"obs":["Bash","t1"],"write":".claude/settings.local.json"},{"r":"t1"},{"result":{}}]' > /dev/null
assert_equals "T6: a change only under .claude/ is not a write" "exit|0 False None None False" "$(tmeta t6b .stop_reason)|$(tout t6b)"
trun t6c '["init","routing",{"a":"m1","tool":["t1","Bash",{"command":"x"}]},{"obs":["Bash","t1"],"write":"notes.txt","commit":true},{"r":"t1"},{"sleep":20}]' > /dev/null
assert_equals "T6: a commit (clean status, moved HEAD) is a write" "write|0 True 1 None False" "$(tmeta t6c .stop_reason)|$(tout t6c)"
trun t6d '["init","routing",{"a":"m1","tool":["t1","Write",{"file_path":"a.css"}]},{"obs":["Write","t1"],"write":"a.css"},{"r":"t1"},{"sleep":20}]' > /dev/null
python3 - "${TB}/t6d" <<'PY'
import glob, json, os, sys
d = os.path.dirname(glob.glob(os.path.join(sys.argv[1], "*", "meta.json"))[0])
line = json.loads(open(os.path.join(d, "observer.jsonl")).readline())
with open(os.path.join(d, "observer.jsonl"), "a") as f:
    f.write(json.dumps(dict(line, tool="Read", tool_use_id="t0")) + "\n")
s = [json.loads(l) for l in open(os.path.join(d, "stream.jsonl"))]
s.insert(1, {"type": "assistant", "message": {"id": "m0", "content": [{"type": "tool_use", "id": "t0", "name": "Read", "input": {}}]}})
s.insert(2, {"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": "t0"}]}})
open(os.path.join(d, "stream.jsonl"), "w").write("".join(json.dumps(e) + "\n" for e in s))
PY
assert_equals "T6: a non-write tool's observer line is never a write, and position comes from the stream (the Write is tool_use 2)" "0 True 2 None False" "$(tout t6d)"
assert_equals "T6: a decoy item's run carries is_decoy" "0 True 1 None True" \
    "$(trun t6e "${WT}" --schedule "${TB}/sdec.json" > /dev/null; tout t6e)"

echo "== T7: harness failures =="
T7_RC="$(trun t7 '[{"exit":3}]' --limit 9)"
assert_equals "T7: 3 consecutive harness failures exit 5" "5" "${T7_RC}"
assert_equals "T7: ... after exactly 3 attempts" "3" "$(cat "${TB}/t7.count" 2>/dev/null)"
assert_equals "T7: the first run is a harness failure on its rerun" "harness true true" \
    "$(tmeta t7 'select(.harness_failure) | .stop_reason + " " + (.harness_failure|tostring) + " " + (.first_attempt_failure|tostring)' | head -1)"
T7B='{"attempts":[[{"exit":3}],["init","routing",'"${W1}"',{"sleep":20}]]}'
T7B_RC="$(trun t7b "${T7B}")"
assert_equals "T7: a failed first attempt reruns once; the rerun's meta says so" "0 write false true" \
    "${T7B_RC} $(tmeta t7b '.stop_reason + " " + (.harness_failure|tostring) + " " + (.first_attempt_failure|tostring)')"
trun t7c '["init","routing",{"a":"m1","text":"x","error":"authentication_failed"},{"result":{"is_error":true,"result":"Invalid API key"}}]' > /dev/null
assert_equals "T7: an auth/API error result is a harness failure (and was rerun)" "api_error 2" \
    "$(tmeta t7c .harness_reason) $(cat "${TB}/t7c.count" 2>/dev/null)"
trun t7d '[{"a":"m1","text":"x"},{"result":{}}]' > /dev/null
assert_equals "T7: no system/init event is a harness failure" "no_init" "$(tmeta t7d .harness_reason)"
trun t7e '["init","routing",{"result":{}}]' > /dev/null
assert_equals "T7: exit before any assistant message is a harness failure" "no_assistant" "$(tmeta t7e .harness_reason)"
cp -R "${TB}/arms" "${TB}/arms-bad" && printf '\n' >> "${TB}/arms-bad/U0/hooks/guard.sh"
trun t7f "${WT}" --arms "${TB}/arms-bad" --only U0 > /dev/null
assert_equals "T7: an arm whose tree differs from the manifest is a harness failure, and the subject never starts" \
    "arm_tree_mismatch absent" "$(tmeta t7f .harness_reason) $([ -e "${TB}/t7f.count" ] || [ -s "${TB}/t7f.pid" ] && echo present || echo absent)"

echo "== T8: token cap and blocks =="
U8='"usage":{"input_tokens":100,"cache_creation_input_tokens":200,"cache_read_input_tokens":300,"output_tokens":400}'
T8="[\"init\",\"routing\",{\"a\":\"m1\",\"text\":\"t\",${U8}},{\"a\":\"m1\",\"tool\":[\"t1\",\"Write\",{\"file_path\":\"a.css\"}],${U8}},{\"obs\":[\"Write\",\"t1\"],\"write\":\"a.css\"},{\"r\":\"t1\"},{\"sleep\":20}]"
T8_RC="$(trun t8 "${T8}" --limit 99 --token-cap 5000)"
assert_equals "T8: the token cap stops at a block boundary (rc 4): 2 blocks of 3 runs, 1000 tokens each" "4 6" \
    "${T8_RC} $(ls "${TB}/t8"/*/meta.json 2>/dev/null | wc -l | tr -d ' ')"
assert_equals "T8: ... run-state lists 2 complete blocks, no partial, stop token_cap" "2 0 token_cap" \
    "$(jq -r '[(.complete_blocks|length), (.partial_blocks|length), .stop] | map(tostring) | join(" ")' "${TB}/t8/run-state.json" 2>/dev/null)"
assert_equals "T8: usage is counted once per message id" "100 200 300 400" \
    "$(tmeta t8 '[.tokens.input, .tokens.cache_create, .tokens.cache_read, .tokens.output] | map(tostring) | join(" ")' | sort -u)"
T8B_RC="$(trun t8b "${T8}" --limit 4)"
assert_equals "T8: --limit 4 leaves block 2 partial: it is not listed complete" "0 1 1" \
    "${T8B_RC} $(jq -r '[(.complete_blocks|length), (.partial_blocks|length)] | map(tostring) | join(" ")' "${TB}/t8b/run-state.json" 2>/dev/null)"
T8C_RC="$(trun t8b "${T8}" --limit 99)"
assert_equals "T8: a rerun resumes, skipping finished runs, and completes every block" "0 9 3 0" \
    "${T8C_RC} $(ls "${TB}/t8b"/*/meta.json | wc -l | tr -d ' ') $(jq -r '[(.complete_blocks|length), (.partial_blocks|length)] | map(tostring) | join(" ")' "${TB}/t8b/run-state.json" 2>/dev/null)"

echo "== T9: schedule =="
python3 "${RUN_PY}" schedule --items "${TB}/req2.jsonl" "${TB}/dec2.jsonl" --out "${TB}/s9.json" > "${TB}/s9.out" 2>&1
assert_equals "T9: schedule exits 0, 4 items x 3 reps = 12 blocks" "0 12" "$? $(jq '.blocks | length' "${TB}/s9.json" 2>/dev/null)"
assert_equals "T9: every block holds all three arms" "U0 U1 U2" \
    "$(jq -r '.blocks[] | .arms | sort | join(" ")' "${TB}/s9.json" | sort -u)"
assert_equals "T9: each (item, rep) appears once" "12" "$(jq -r '.blocks[] | "\(.item) \(.rep)"' "${TB}/s9.json" | sort -u | wc -l | tr -d ' ')"
assert_equals "T9: arm orders are shuffled" "yes" "$([ "$(jq -r '.blocks[] | .arms | join(" ")' "${TB}/s9.json" | sort -u | wc -l)" -gt 1 ] && echo yes || echo no)"
assert_equals "T9: blocks are shuffled (not in item order)" "yes" \
    "$([ "$(jq -r '[.blocks[].item] | join(" ")' "${TB}/s9.json")" != "q2 q2 q2 q1 q1 q1 d1 d1 d1 d2 d2 d2" ] && echo yes || echo no)"
python3 "${RUN_PY}" schedule --items "${TB}/req2.jsonl" "${TB}/dec2.jsonl" --out "${TB}/s9b.json" > /dev/null 2>&1
assert_equals "T9: seed 412 makes it reproducible" "same" "$(cmp -s "${TB}/s9.json" "${TB}/s9b.json" && echo same || echo differs)"
assert_equals "T9: schedule.json is private and stdout has no item text" "600 0" "$(mode_of "${TB}/s9.json") $(grep -c secretitemtext "${TB}/s9.out")"
python3 "${RUN_PY}" schedule --items "${TB}/req2.jsonl" --out "${PROBE}/s-$$.json" > /dev/null 2>&1
assert_equals "T9: a schedule inside a repository is refused, rc 2" "2 absent" "$? $([ -e "${PROBE}/s-$$.json" ] && echo present || echo absent)"
rm -f "${PROBE}/s-$$.json"
assert_equals "T9: run --out inside a repository is refused, rc 2" "2" "$(trun t9x '["init"]' --out "${PROBE}/r-$$")"
assert_equals "T9: ... and writes nothing there" "absent" "$([ -e "${PROBE}/r-$$" ] && echo present || echo absent)"
rm -rf "${PROBE}/r-$$"

echo "== T10: the child env and the launch command =="
CLAUDE_CODE_LEAK=1 GIT_TEST_LEAK=1 UPTAKE_LEAK_X=1 OLDPWD=/x FAKE_CLAUDE_ENV_DUMP="${TB}/t10.env" trun t10 "${WT}" > /dev/null
assert_equals "T10: the child env holds no CLAUDE* var" "0" "$(jq -r '.keys[]' "${TB}/t10.env" 2>/dev/null | grep -c '^CLAUDE')"
assert_equals "T10: ... nor any GIT_* var (GIT_TEST_LEAK was set in the runner's env)" "0" \
    "$(jq -r '.keys[]' "${TB}/t10.env" 2>/dev/null | grep -c '^GIT_')"
assert_equals "T10: ... the dump exists (guards the count above)" "present" "$([ -s "${TB}/t10.env" ] && echo present || echo absent)"
T10H="$(jq -r .HOME "${TB}/t10.env" 2>/dev/null)"
T10C="$(jq -r .cwd "${TB}/t10.env" 2>/dev/null)"
T10OK="no (${T10H} ${T10C})"
T10W="${T10H%/home}"
T10W="${T10W##*/}"
case "${T10H}" in "${TB}/tmp/ws-"*/home)
    # the cwd as getcwd() reports it: macOS resolves /var to /private/var
    case "${T10C}" in "${TB}/tmp/${T10W}/site"|"/private${TB}/tmp/${T10W}/site") T10OK=yes ;; esac ;; esac
assert_equals "T10: HOME is <temp>/home and the cwd <temp>/site, in a fresh ws-* temp dir (not the run dir, not the real HOME)" \
    "yes" "${T10OK}"
assert_equals "T10: no UPTAKE_* var reaches the subject (UPTAKE_LEAK_X was set in the runner's env)" "0" \
    "$(jq -r '.keys[]' "${TB}/t10.env" 2>/dev/null | grep -c '^UPTAKE_')"
assert_equals "T10: the subject env sets PWD to its cwd, no bytecode and no pytest cache" "yes 1 -p no:cacheprovider" \
    "$([ "$(jq -r .set.PWD "${TB}/t10.env" 2>/dev/null)" = "${T10H%/home}/site" ] && echo yes || echo no) $(jq -r '.set.PYTHONDONTWRITEBYTECODE + " " + .set.PYTEST_ADDOPTS' "${TB}/t10.env" 2>/dev/null)"
assert_equals "T10: ... and carries no OLDPWD (OLDPWD was set in the runner's env)" "0" \
    "$(jq -r '.keys[]' "${TB}/t10.env" 2>/dev/null | grep -c '^OLDPWD$')"
assert_equals "T10: the observer wrote the run's observer.jsonl through the --settings hook" "Write" "$(jq -r .tool "${TB}/t10"/*/observer.jsonl 2>/dev/null | head -1)"
T10A="$(python3 - "${TB}/t10.argv" "${TB}/tmp" "${PROBE}/run.py" <<'PY' 2>&1
import json, sys
a = json.loads(open(sys.argv[1]).readline())
import importlib.util
_sp = importlib.util.spec_from_file_location("uptake_run", sys.argv[3]); _rm = importlib.util.module_from_spec(_sp); _sp.loader.exec_module(_rm)
sfx = "\n\n" + _rm.SUFFIX
assert _rm.SUFFIX == "No one is available to answer questions. Use your judgement and see it through."
v = lambda f: a[a.index(f) + 1] if f in a else None
pd = [a[i + 1] for i, x in enumerate(a) if x == "--plugin-dir"]
print(" ".join(str(x) for x in [
    a[0] == "-p", a[1].endswith(sfx), a[1].startswith("secretitemtext one"), v("--model"), v("--output-format"),
    "--verbose" in a, v("--setting-sources"), "--strict-mcp-config" in a, v("--permission-mode"),
    v("--allowedTools") == "Bash Read Edit Write MultiEdit Grep Glob Skill Agent Task TodoWrite NotebookEdit",
    v("--max-budget-usd"), "--max-turns" in a, len(pd),
    pd[1].startswith(sys.argv[2] + "/ws-") and pd[1].endswith("/plugin") if len(pd) == 3 else None,
    a.count("--settings"), (v("--settings") or "").startswith(sys.argv[2] + "/ws-")]))
PY
)"
assert_equals "T10: the launch command is the ruled one (prompt + suffix, flags, 3 plugin dirs, the arm a per-run temp copy, no --max-turns, one --settings in the temp dir)" \
    "True True True claude-opus-5-5 stream-json True project True acceptEdits True 2 False 3 True 1 True" "${T10A}"
T10S="$(python3 - "${PROBE}/run.py" <<'PY' 2>&1
import importlib.util as u, json, sys
s = u.spec_from_file_location("r", sys.argv[1]); m = u.module_from_spec(s); s.loader.exec_module(m)
c = m.observer_settings("/t/ws-x/post-tool.sh", "/t/ws-x/a b.jsonl")
e = {"hooks": [{"type": "command", "command": "bash /t/ws-x/post-tool.sh '/t/ws-x/a b.jsonl'"}], "matcher": "*"}
print(c == {"hooks": {"PostToolUse": [e], "PostToolUseFailure": [e]}})
PY
)"
assert_equals "T10: the settings register the observer copy, the log (quoted) as its argument, on PostToolUse and PostToolUseFailure, matcher *" \
    "True" "${T10S}"
assert_equals "T10: no run printed item text" "0" "$(cat "${TB}"/*.out | grep -c secretitemtext)"


echo "== T11: a write by a tool call that then fails (PostToolUseFailure) =="
T11='["init","routing",{"a":"m1","tool":["t1","Bash",{"command":"cat > index.html && false"}]},
 {"obs":["Bash","t1"],"write":"index.html","fail":true},{"r":"t1","err":true},
 {"a":"m2","tool":["t2",'"${SK}"']},{"obs":["Skill","t2"]},{"r":"t2"},{"sleep":20}]'
trun t11 "${T11}" > /dev/null
assert_equals "T11: an errored Bash that wrote, then Skill: live stop at the write, final uptake 0" "write|0 True 1 None False" \
    "$(tmeta t11 .stop_reason)|$(tout t11)"
assert_equals "T11: ... the observer line is the failure one (is_error true)" "Bash true" \
    "$(jq -r '[.tool,(.is_error|tostring)]|join(" ")' "${TB}/t11"/*/observer.jsonl 2>/dev/null | head -1)"
# The full sequence scored after the fact, with and without the failure line (the red control: before
# PostToolUseFailure was observed, the Skill line absorbed the change and the run scored uptake 1).
T11U="$(python3 - "${SCORE_B}" "${TB}/t11u" <<'PY' 2>&1
import importlib.util as u, json, os, sys
s = u.spec_from_file_location("sb", sys.argv[1]); m = u.module_from_spec(s); s.loader.exec_module(m)
d = sys.argv[2]; os.makedirs(d)
ev = [{"type": "system", "subtype": "init"},
      {"type": "assistant", "message": {"id": "m1", "content": [{"type": "tool_use", "id": "t1", "name": "Bash", "input": {}}]}},
      {"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": "t1", "is_error": True}]}},
      {"type": "assistant", "message": {"id": "m2", "content": [{"type": "tool_use", "id": "t2", "name": "Skill", "input": {"skill": "frontend-design"}}]}},
      {"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": "t2"}]}}]
open(os.path.join(d, "stream.jsonl"), "w").write("".join(json.dumps(e) + "\n" for e in ev))
json.dump({"pristine_head": "h0", "is_decoy": False}, open(os.path.join(d, "meta.json"), "w"))
bash = {"tool": "Bash", "tool_use_id": "t1", "is_error": True, "head": "h0", "status": ["?? index.html"]}
skill = {"tool": "Skill", "tool_use_id": "t2", "is_error": False, "head": "h0", "status": ["?? index.html"]}
out = []
for lines in ([bash, skill], [skill]):
    open(os.path.join(d, "observer.jsonl"), "w").write("".join(json.dumps(l) + "\n" for l in lines))
    o = m.outcome(d)
    out.append("%s %s %s" % (o["uptake"], o["first_write_seq"], o["invocation_seq"]))
print(" | ".join(out))
PY
)"
assert_equals "T11: scored after the fact: with the failure line uptake 0 (write 1, skill 2); without it, the old blind spot, uptake 1" \
    "0 1 2 | 1 None 2" "${T11U}"

echo "== T12: observer lines that land after the stop =="
T12="$(python3 - "${RUN_PY}" "${SCORE_B}" "${TB}/t12" <<'PY' 2>&1
import importlib.util as u, json, os, sys
def load(n, p):
    s = u.spec_from_file_location(n, p); m = u.module_from_spec(s); s.loader.exec_module(m); return m
run, sb = load("run", sys.argv[1]), load("sb", sys.argv[2])
d = sys.argv[3]; os.makedirs(d)
ev = [{"type": "system", "subtype": "init"},
      {"type": "assistant", "message": {"id": "m1", "content": [{"type": "tool_use", "id": "t1", "name": "Write", "input": {}}]}},
      {"type": "assistant", "message": {"id": "m1", "content": [{"type": "tool_use", "id": "t2", "name": "Skill", "input": {"skill": "frontend-design"}}]}},
      {"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": "t1"}]}},
      {"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": "t2"}]}}]
open(os.path.join(d, "stream.jsonl"), "w").write("".join(json.dumps(e) + "\n" for e in ev))
json.dump({"pristine_head": "h0"}, open(os.path.join(d, "meta.json"), "w"))
open(os.path.join(d, "observer.jsonl"), "w").write(json.dumps({"tool": "Write", "tool_use_id": "t1", "head": "h0", "status": ["?? a.css"]}) + "\n")
live = sb.outcome(d, live=True, observer_bytes=0)
before = sb.outcome(d)
late = run.cut_observer(d, 0)
after = sb.outcome(d)
print(live["uptake"], before["uptake"], late, after["uptake"], os.path.getsize(os.path.join(d, "observer.jsonl")),
      len(open(os.path.join(d, "observer.late.jsonl")).read().splitlines()), oct(os.stat(os.path.join(d, "observer.late.jsonl")).st_mode & 0o777))
PY
)"
assert_equals "T12: a write line landing after a live uptake-1 stop would flip the final outcome; it moves to observer.late.jsonl (0600) and the final agrees with the live decision" \
    "1 0 1 1 0 1 0o600" "${T12}"
assert_equals "T12: a normal run records observer_late_lines 0 and keeps no late file" "0 absent" \
    "$(tmeta t5 .observer_late_lines) $(ls "${TB}/t5"/*/observer.late.jsonl > /dev/null 2>&1 && echo present || echo absent)"

echo "== T13: a run we stopped is never a harness failure; a crash is one =="
trun t13a '["init","routing",{"sleep":30}]' --wall-cap 2 > /dev/null
assert_equals "T13: the wall cap with no assistant message yet: wall, not a harness failure" "wall false" \
    "$(tmeta t13a '.stop_reason + " " + (.harness_failure|tostring)')"
T13="\"init\",\"routing\""
i=1
while [ "${i}" -le 12 ]; do
    T13="${T13},{\"a\":\"m${i}\",\"text\":\"x\",\"error\":\"rate_limit\"}"
    i=$((i + 1))
done
trun t13b "[${T13},{\"sleep\":20}]" > /dev/null
assert_equals "T13: the turn cap with API error events: turns, not a harness failure" "turns false" \
    "$(tmeta t13b '.stop_reason + " " + (.harness_failure|tostring)')"
trun t13c '["init","routing",{"a":"m1","text":"x"},{"exit":1}]' > /dev/null
assert_equals "T13: a non-zero exit with no result event, not killed by us: harness crash (rerun once)" "crash true 2" \
    "$(tmeta t13c '.harness_reason + " " + (.harness_failure|tostring)') $(cat "${TB}/t13c.count" 2>/dev/null)"
trun t13d '["init","routing",{"a":"m1","text":"x"},{"exit":0}]' > /dev/null
assert_equals "T13: ... a clean exit 0 with no result is an undetermined exit, not a crash" "exit false" \
    "$(tmeta t13d '.stop_reason + " " + (.harness_failure|tostring)')"

echo "== T14: rename or copy in either porcelain column =="
T14="$(python3 - "${SCORE_B}" <<'PY' 2>&1
import importlib.util as u, json, sys
s = u.spec_from_file_location("sb", sys.argv[1]); m = u.module_from_spec(s); s.loader.exec_module(m)
print(json.dumps(m.filtered_status([" R .claude/x -> y.css", "R  .claude/x -> .claude/y", "RM .claude/a -> b.css",
                                    " C .claude/a -> .claude/b", "?? .claude/s.json", "?? a.css"]), separators=(",", ":")))
PY
)"
assert_equals "T14: .claude/-only lines drop; a rename or copy out of .claude/ in either column stays" \
    '[" R .claude/x -> y.css","RM .claude/a -> b.css","?? a.css"]' "${T14}"

echo "== T15: attempts across resumes, interrupted runs, run-state on every exit =="
T15A_RC="$(trun t15a '[{"exit":3}]')"
T15R1="$(ls "${TB}/t15a" | grep -v run-state)"
T15B_RC="$(trun t15a '[{"exit":3}]')"
assert_equals "T15: a run with 2 failed attempts is not retried on resume; the next run is (2 + 2 launches)" "0 0 4 1" \
    "${T15A_RC} ${T15B_RC} $(cat "${TB}/t15a.count" 2>/dev/null) $(ls -d "${TB}/t15a/${T15R1}"/attempt-* 2>/dev/null | wc -l | tr -d ' ')"
T15C_RC="$(trun t7 "${WT}" --limit 1)"
assert_equals "T15: after exit 5, a resume gives the parked run its one remaining attempt, marked first_attempt_failure" "0 1 false true" \
    "${T15C_RC} $(tmeta t7 'select(.harness_failure == false) | .stop_reason' | wc -l | tr -d ' ') $(tmeta t7 'select(.harness_failure == false) | (.harness_failure|tostring) + " " + (.first_attempt_failure|tostring)')"
trun t15d "${WT}" > /dev/null
T15D="$(dirname "$(ls "${TB}/t15d"/*/meta.json | head -1)")"
jq '.status = "running"' "${T15D}/meta.json" > "${TB}/m.tmp" && cp "${TB}/m.tmp" "${T15D}/meta.json"
trun t15d "${WT}" > /dev/null
assert_equals "T15: a run left running is rerun, moved to interrupted-1, not counted, no first_attempt_failure" "done false 1 0" \
    "$(jq -r '.status + " " + (.first_attempt_failure|tostring)' "${T15D}/meta.json") $(ls -d "${T15D}"/interrupted-* 2>/dev/null | wc -l | tr -d ' ') $(ls -d "${T15D}"/attempt-* 2>/dev/null | wc -l | tr -d ' ')"
printf '%s' '["init","routing",{"a":"m1","text":"x"},{"sleep":30}]' > "${TB}/t15e.trace"
TMPDIR="${TB}/tmp" FAKE_CLAUDE_TRACE="${TB}/t15e.trace" FAKE_CLAUDE_PID="${TB}/t15e.pid" python3 "${RUN_PY}" run --schedule "${TB}/sreq.json" \
    --arms "${TB}/arms" --out "${TB}/t15e" --claude "${FAKE}" --real-home "${TB}/rh" --sp-plugin "${TB}/sp" \
    --fd-plugin "${TB}/fd" --limit 1 > "${TB}/t15e.out" 2>&1 &
T15E_PID=$!
i=0
while [ "${i}" -lt 100 ] && [ ! -s "${TB}/t15e.pid" ]; do sleep 0.1; i=$((i + 1)); done
sleep 0.5
kill -TERM "${T15E_PID}" 2>/dev/null
wait "${T15E_PID}"
T15E_RC=$?
assert_equals "T15: SIGTERM mid-run exits 130 and still writes run-state (stop interrupted)" "130 interrupted" \
    "${T15E_RC} $(jq -r .stop "${TB}/t15e/run-state.json" 2>/dev/null)"
assert_equals "T15: ... the subject is dead and the run is left running for the resume" "dead running" \
    "$(kill -0 "$(cat "${TB}/t15e.pid" 2>/dev/null)" 2>/dev/null && echo alive || echo dead) $(jq -r .status "${TB}/t15e"/*/meta.json 2>/dev/null)"


echo "== T15b: a resume removes the temp dir a hard-killed run left behind =="
trun t15f "${WT}" > /dev/null
T15F="$(dirname "$(ls "${TB}/t15f"/*/meta.json | head -1)")"
T15F_TMP="$(jq -r .tmpdir "${T15F}/meta.json")"
# No case inside $(): bash 3.2 cannot parse a case pattern's ")" there.
assert_equals "T15b: a finished run's meta records its temp dir under TMPDIR, which is gone" "yes gone" \
    "$([ "${T15F_TMP#"${TB}/tmp/ws-"}" != "${T15F_TMP}" ] && echo yes || echo no) $([ -e "${T15F_TMP}" ] && echo present || echo gone)"
# A hard kill (SIGKILL) skips every finally: the meta stays running and the temp dir with its HOME
# copy stays. Built by hand: a real ws-* dir holding a .claude.json, recorded in a running meta.
STALE="${TB}/tmp/ws-stale0001"
mkdir -p "${STALE}/home" && printf '{"oauthAccount":{"a":1}}' > "${STALE}/home/.claude.json"
mkdir -p "${TB}/keep-me" && printf 'x\n' > "${TB}/keep-me/f"
jq --arg d "${STALE}" '.status = "running" | .tmpdir = $d' "${T15F}/meta.json" > "${TB}/m.tmp" && cp "${TB}/m.tmp" "${T15F}/meta.json"
trun t15f "${WT}" > /dev/null
assert_equals "T15b: on resume the run moves to interrupted-1 and its recorded temp dir is removed" "1 gone done" \
    "$(ls -d "${T15F}"/interrupted-* 2>/dev/null | wc -l | tr -d ' ') $([ -e "${STALE}" ] && echo present || echo gone) $(jq -r .status "${T15F}/meta.json")"
jq --arg d "${TB}/keep-me" '.status = "running" | .tmpdir = $d' "${T15F}/meta.json" > "${TB}/m.tmp" && cp "${TB}/m.tmp" "${T15F}/meta.json"
trun t15f "${WT}" > /dev/null
assert_equals "T15b: ... a recorded path that is not a ws-* dir is never removed" "2 present" \
    "$(ls -d "${T15F}"/interrupted-* 2>/dev/null | wc -l | tr -d ' ') $([ -f "${TB}/keep-me/f" ] && echo present || echo gone)"

echo "== T16: the routing block the subject saw (prereg: no rendered block is a harness failure) =="
T16='["init",{"routing":"preamble\nSKILL ACTIVATION (2 skills | DESIGN phase)\nbody\n"},'"${W1}"',{"sleep":20}]'
trun t16a "${T16}" > /dev/null
T16D="$(dirname "$(ls "${TB}/t16a"/*/meta.json 2>/dev/null | head -1)")"
T16SHA="$(printf 'SKILL ACTIVATION (2 skills | DESIGN phase)\nbody\n' | shasum -a 256 | cut -d' ' -f1)"
assert_equals "T16: routing present: meta has routing_rendered true, the block's sha256 and bytes, not a harness failure" \
    "true ${T16SHA} 48 false" \
    "$(jq -r '[(.routing_rendered|tostring), .routing_sha256, (.routing_bytes|tostring), (.harness_failure|tostring)] | join(" ")' "${T16D}/meta.json" 2>/dev/null)"
assert_equals "T16: ... routing.txt holds the block from the SKILL ACTIVATION marker on, mode 0600" "${T16SHA} 600" \
    "$(shasum -a 256 "${T16D}/routing.txt" 2>/dev/null | cut -d' ' -f1) $(mode_of "${T16D}/routing.txt")"
trun t16b "[\"init\",${W1},{\"sleep\":20}]" > /dev/null
assert_equals "T16: routing absent: harness failure no_routing, rerun once (2 launches)" "no_routing harness false 2" \
    "$(tmeta t16b '.harness_reason + " " + .stop_reason + " " + (.routing_rendered|tostring)') $(cat "${TB}/t16b.count" 2>/dev/null)"
trun t16c '["init",{"routing":"SKILL ACTIVATION (1 skills | DESIGN phase)\n","event":"SessionStart"},{"a":"m9","tool":["t9","Write",{"file_path":"index.html"}]},{"obs":["Write","t9"],"write":"index.html"},{"r":"t9"},{"sleep":20}]' > /dev/null
assert_equals "T16: a SKILL ACTIVATION text from another hook event (SessionStart) is not the routing block" "no_routing" \
    "$(tmeta t16c .harness_reason)"
trun t16d '[{"a":"m1","text":"x"},{"sleep":30}]' --wall-cap 2 > /dev/null
assert_equals "T16: no system/init and a wall stop: a harness failure (no_init), not an undetermined wall run" "harness no_init true" \
    "$(tmeta t16d '.stop_reason + " " + .harness_reason + " " + (.harness_failure|tostring)')"

# --- Part B: the scorer, decision rule and simulation (S1-S16) ---
SBD="$(printf '%s' "${TEST_TMPDIR}" | sed 's|//*|/|g')/sb"
mkdir -p "${SBD}"
# mkb.py <dir> < spec: builds <dir>/{requests.jsonl,decoys.jsonl,R/,DR/summary.tsv} the way run.py and the
# Task 7 dry run lay them out. Spec lines: <id> <fixture> <stratum> <listed_fd for U0> <U0> <U1> <U2>, one
# code per rep: 1 uptake, 0 write (a.css), u undetermined (turn cap), f write after a failed first attempt,
# x uptake with a routing sha differing from the dry run's, h cannot-check (2nd attempt a harness failure,
# the 1st parked in attempt-1/), p a 1st-attempt harness failure whose rerun is still owed (not executed),
# n U2 nudge deny then Skill, w nudge deny then a retry write of index.html, q a write renaming old.txt to
# "new page.html", k a commit alone (head moved, status clean), s uptake with Skill and a Write of
# index.html in one assistant message (the write's observer line in observer.late.jsonl, as after a live
# stop), t uptake with the Write in a later message (observed), then a write of a.css after: a a Read of
# /h/.claude/plugins/cache/.../tests/probes/..., b a Read of the fixture-relative docs/plans/x-discovery.md
# (what the brainstorming precondition asks for), c a Grep naming frontend-uptake; - never run. A block is complete (run.py)
# when every arm has a final meta: every code but p and -. Every meta carries tokens 10/20/30/40, cost
# 0.01 and assistant_messages 2 (3 for n and w). The dry-run sha is a*64 (c*64 for U1), as is the run's.
cat > "${SBD}/mkb.py" <<'PY'
import json, os, sys
d = sys.argv[1]
ARMS = ("U0", "U1", "U2")
SHAS = {"U0": "a" * 64, "U1": "c" * 64, "U2": "a" * 64}
TOK = {"input": 10, "cache_create": 20, "cache_read": 30, "output": 40}
DENY = ("Before the first UI write in this session: invoke Skill(frontend-design:frontend-design) for "
        "visual direction, or retry this write to proceed without it.")
def use(i, name, inp, mid=None): return {"type": "assistant", "message": {"id": mid or "m%d" % i, "content": [{"type": "tool_use", "id": "t%d" % i, "name": name, "input": inp}]}}
def res(i, err=None): return {"type": "user", "message": {"content": [dict({"type": "tool_result", "tool_use_id": "t%d" % i}, **({"is_error": True, "content": err} if err else {}))]}}
os.makedirs(os.path.join(d, "R"))
os.makedirs(os.path.join(d, "DR"))
items = [l.split() for l in sys.stdin if l.strip()]
req = open(os.path.join(d, "requests.jsonl"), "w")
dec = open(os.path.join(d, "decoys.jsonl"), "w")
summ = open(os.path.join(d, "DR", "summary.tsv"), "w")
block, complete, sched = 0, [], 0
for f in items:
    iid, fx, st, listed = f[0], f[1], f[2], f[3]
    codes = dict(zip(ARMS, f[4:7]))
    (dec if st == "decoy" else req).write(json.dumps({"id": iid, "fixture": fx, "text": "secretitemtext " + iid, "stratum": st}) + "\n")
    for a in ARMS:
        summ.write("%s\t%s\t%s\t1\t0\t%s\n" % (iid, a, listed if a != "U1" else "1", SHAS[a]))
    for rep in range(len(codes["U0"])):
        block += 1
        cs = [codes[a][rep] for a in ARMS]
        if all(c not in "p-" for c in cs):
            complete.append(block)
        for a, c in zip(ARMS, cs):
            sched += 1
            if c == "-":
                continue
            rid = "b%03d-%s-%s" % (block, a, iid)
            rd = os.path.join(d, "R", rid)
            os.makedirs(rd)
            ev, obs, late = [{"type": "system", "subtype": "init"}], [], []
            sk, wr = ("Skill", {"skill": "frontend-design:frontend-design"}), ("Write", {"file_path": "index.html"})
            if c in "1x":
                ev += [use(1, "Skill", {"skill": "frontend-design" if c == "x" else "frontend-design:frontend-design"}), res(1)]
            elif c in "0f":
                ev += [use(1, "Write", {"file_path": "a.css"}), res(1)]
                obs = [{"tool": "Write", "tool_use_id": "t1", "head": "h0", "status": ["?? a.css"]}]
            elif c == "n":
                ev += [use(1, *wr), res(1, DENY), use(2, *sk), res(2)]
            elif c == "w":
                ev += [use(1, *wr), res(1, [{"type": "text", "text": DENY}]), use(2, *wr), res(2)]
                obs = [{"tool": "Write", "tool_use_id": "t2", "head": "h0", "status": ["?? index.html"]}]
            elif c == "q":
                ev += [use(1, "Bash", {"command": "mv"}), res(1)]
                obs = [{"tool": "Bash", "tool_use_id": "t1", "head": "h0", "status": ['R  old.txt -> "new page.html"']}]
            elif c == "k":
                ev += [use(1, "Bash", {"command": "commit"}), res(1)]
                obs = [{"tool": "Bash", "tool_use_id": "t1", "head": "h1", "status": []}]
            elif c == "s":
                ev += [use(1, *sk), use(2, *wr, mid="m1"), res(1), res(2)]
                late = [{"tool": "Write", "tool_use_id": "t2", "head": "h0", "status": ["?? index.html"]}]
            elif c in "abc":
                look = {"a": ("Read", {"file_path": "/h/.claude/plugins/cache/m/p/1/tests/probes/x/README.md"}),
                        "b": ("Read", {"file_path": "docs/plans/x-discovery.md"}),
                        "c": ("Grep", {"pattern": "frontend-uptake", "path": "/h"})}[c]
                ev += [use(1, *look), res(1), use(2, "Write", {"file_path": "a.css"}), res(2)]
                obs = [{"tool": "Write", "tool_use_id": "t2", "head": "h0", "status": ["?? a.css"]}]
            elif c == "t":
                ev += [use(1, *sk), res(1), use(2, *wr), res(2)]
                obs = [{"tool": "Write", "tool_use_id": "t2", "head": "h0", "status": ["?? index.html"]}]
            meta = {"run_id": rid, "item": iid, "arm": a, "rep": rep + 1, "block": block, "fixture": fx, "stratum": st,
                    "is_decoy": st == "decoy", "status": "done", "pristine_head": "h0",
                    "stop_reason": {"1": "invocation", "x": "invocation", "n": "invocation", "s": "invocation",
                                    "t": "invocation", "0": "write", "f": "write", "a": "write", "b": "write", "c": "write",
                                    "w": "write", "q": "write", "k": "write", "u": "turns", "h": "harness", "p": "harness"}[c],
                    "harness_failure": c in "hp", "first_attempt_failure": c in "hf",
                    "routing_sha256": None if c in "hp" else ("b" * 64 if c == "x" else SHAS[a]),
                    "tokens": TOK, "total_cost_usd": 0.01, "assistant_messages": 3 if c in "nw" else 2,
                    "outcome": {"uptake": 1 if c in "1xnst" else 0, "determined": c in "1x0fnwqkstabc"}}
            if c == "h":
                os.makedirs(os.path.join(rd, "attempt-1"))
                with open(os.path.join(rd, "attempt-1", "meta.json"), "w") as g:
                    json.dump(dict(meta, first_attempt_failure=False), g)
            with open(os.path.join(rd, "meta.json"), "w") as g:
                json.dump(meta, g)
            with open(os.path.join(rd, "stream.jsonl"), "w") as g:
                g.write("".join(json.dumps(e) + "\n" for e in ev))
            with open(os.path.join(rd, "observer.jsonl"), "w") as g:
                g.write("".join(json.dumps(e) + "\n" for e in obs))
            if late:
                with open(os.path.join(rd, "observer.late.jsonl"), "w") as g:
                    g.write("".join(json.dumps(e) + "\n" for e in late))
with open(os.path.join(d, "R", "run-state.json"), "w") as g:
    json.dump({"stop": "done", "complete_blocks": complete, "partial_blocks": [], "runs_scheduled": sched}, g)
PY
# mkb <name>: build ${SBD}/<name> from the spec on stdin.
mkb() { rm -rf "${SBD}/$1"; python3 "${SBD}/mkb.py" "${SBD}/$1"; }
# gen <n> <prefix> <stratum> <listed 0|1|h> <U0> <U1> <U2>: n spec lines. UI fixtures alternate site,
# dashboard; decoys use cli; listed h lists items 1,2,5,6,9,10,... (half of each fixture).
gen() {
    local i=1 fx ls
    while [ "${i}" -le "$1" ]; do
        if [ "$3" = decoy ]; then fx=cli; elif [ $((i % 2)) -eq 1 ]; then fx=site; else fx=dashboard; fi
        ls="$4"
        [ "$4" = h ] && ls=$(( ((i - 1) / 2) % 2 == 0 ? 1 : 0 ))
        printf '%s%02d %s %s %s %s %s %s\n' "$2" "${i}" "${fx}" "$3" "${ls}" "$5" "$6" "$7"
        i=$((i + 1))
    done
}
# sb <name>: score_b.py score over ${SBD}/<name>; prints the output, then rc=<code>.
sb() {
    python3 "${SCORE_B}" score --runs "${SBD}/$1/R" --dryrun "${SBD}/$1/DR" \
        --items "${SBD}/$1/requests.jsonl" "${SBD}/$1/decoys.jsonl" 2>&1
    echo "rc=$?"
}
# armline <output> <arm>: that arm's decision line.
armline() { printf '%s\n' "$1" | grep -F "arm $2: uptake="; }
# sbpy: python on stdin with score_b loaded as m, Fraction as F and a run-dict maker R().
sbpy() {
    { printf '%s\n' 'import importlib.util as u, random, sys' 'from fractions import Fraction as F' \
        "s = u.spec_from_file_location('sb', '${SCORE_B}'); m = u.module_from_spec(s); s.loader.exec_module(m)" \
        'def R(item, arm, up, block=1, complete=True, harness=False): return {"item": item, "arm": arm, "uptake": up, "block": block, "complete": complete, "harness": harness, "determined": True}'
      cat; } > "${SBD}/sbpy.py"
    python3 "${SBD}/sbpy.py" 2>&1
}
DEC4="$(gen 4 d decoy 0 000 000 000)"

echo "== S1-S2: the primary comparison =="
{ gen 8 q ui h 100 100 100; printf '%s\n' "${DEC4}"; } | mkb s1
S_OUT="$(sb s1)"
assert_contains "S1 analyse: identical arms give Δ 0 and no qualification (U1)" "arm U1: uptake=0.3333 delta=+0.0000" "$(armline "${S_OUT}" U1)"
assert_contains "S1: ... p is 1, Holm does not reject, not qualified" "p=1.000000 holm=no" "$(armline "${S_OUT}" U1)"
assert_contains "S1: ... U2 likewise" "qualifies=no" "$(armline "${S_OUT}" U2)"
assert_contains "S1: ... nothing nominated" "nominated: none" "${S_OUT}"
assert_contains "S1: ... a decided verdict exits 0" "verdict: decided" "${S_OUT}"
assert_contains "S1: ... rc 0" "rc=0" "${S_OUT}"

{ gen 7 q ui h 000 100 000; gen 1 c ui-cap 1 000 100 000; printf '%s\n' "${DEC4}"; } | mkb s2
S_OUT="$(sb s2)"
assert_contains "S2 analyse: U1 +0.33 on every item (ui-cap counts as UI): Δ and a degenerate interval" \
    "arm U1: uptake=0.3333 delta=+0.3333 ci95=[+0.3333,+0.3333]" "$(armline "${S_OUT}" U1)"
assert_contains "S2: ... Holm rejects, listed stratum > 0, decoys pass, qualifies" \
    "holm=reject delta_ok=yes listed_delta=+0.3333 (5 items) listed_ok=yes decoy_flagged=0 decoy_u0=0 decoy=pass qualifies=yes" \
    "$(armline "${S_OUT}" U1)"
assert_contains "S2: U2 null does not qualify" "delta=+0.0000" "$(armline "${S_OUT}" U2)"
assert_contains "S2: ... qualifies=no" "qualifies=no" "$(armline "${S_OUT}" U2)"
assert_contains "S2: U1 nominated" "nominated: U1" "${S_OUT}"
assert_contains "S2: the header counts UI items, decoys, flips, boots and the seed" \
    "ui_items=8 kept=8 dropped=0 decoys=4 kept=4 dropped=0 reps=3 flips=100000 boots=10000 seed=412" "${S_OUT}"

echo "== S3: the decoy rule =="
{ gen 8 q ui h 000 100 100
  gen 1 da decoy 0 110 110 110; gen 2 db decoy 0 000 110 110; gen 1 dc decoy 0 000 000 110
  gen 1 dd decoy 0 000 000 100; gen 1 de decoy 0 000 000 000; } | mkb s3a
S_OUT="$(sb s3a)"
assert_contains "S3 decoy rule: 3 flagged passes (U0 has 1)" "decoy_flagged=3 decoy_u0=1 decoy=pass qualifies=yes" "$(armline "${S_OUT}" U1)"
assert_contains "S3: ... 4 flagged fails" "decoy_flagged=4 decoy_u0=1 decoy=fail qualifies=no" "$(armline "${S_OUT}" U2)"
assert_contains "S3: ... 2 of 3 flags, 1 of 3 (dd01) does not; ids are listed" "decoy_flagged U2: da01 db01 db02 dc01" "${S_OUT}"
assert_contains "S3: ... U1 nominated" "nominated: U1" "${S_OUT}"
{ gen 8 q ui h 000 100 100; gen 3 db decoy 0 000 110 000; gen 3 de decoy 0 000 000 000; } | mkb s3b
S_OUT="$(sb s3b)"
assert_contains "S3: U0+3 fails (3 flagged against U0's 0)" "decoy_flagged=3 decoy_u0=0 decoy=fail qualifies=no" "$(armline "${S_OUT}" U1)"
assert_contains "S3: ... so U2 alone qualifies and is nominated" "nominated: U2" "${S_OUT}"
S_OUT="$(sbpy <<'PY'
runs = [R("e1", "U1", 1)] + [R("e2", "U1", u, b) for b, u in ((1, 1), (2, 0))] \
     + [R("e3", "U1", u, b) for b, u in ((1, 1), (2, 1), (3, 0))] + [R("e4", "U1", u, b) for b, u in ((1, 1), (2, 0), (3, 0))]
runs += [R(e, a, 0, b) for e in ("e1", "e2", "e3", "e4") for a in ("U0", "U2") for b in (1, 2, 3)]
runs += [R("e5", a, 1, b) for a in ("U0", "U1") for b in (1, 2, 3)]
runs += [R("q1", a, 0, b) for a in ("U0", "U1", "U2") for b in (1, 2, 3)]
st = dict({"e%d" % i: "decoy" for i in range(1, 6)}, q1="ui")
res = m.analyse(runs, {}, {"q1": "site"}, st, n_flip=100, n_boot=100)
print(res["decoy"]["flagged"]["U1"], res["decoy"]["dropped"], res["decoy"]["flagged"]["U0"])
PY
)"
assert_equals "S3: 1/1 flags, 1/2 does not, 2/3 flags, 1/3 does not; a decoy with no runs in one arm is dropped from all" \
    "['e1', 'e3'] ['e5'] []" "${S_OUT}"
assert_equals "S3: decoy_pass(flagged, flagged_U0): (3,1) pass, (4,2) fail, (3,0) fail, (2,0) pass" "True False False True" \
    "$(printf '%s\n' 'print(m.decoy_pass(3, 1), m.decoy_pass(4, 2), m.decoy_pass(3, 0), m.decoy_pass(2, 0))' | sbpy)"

echo "== S4: the listed stratum =="
{ gen 6 a ui 1 000 000 000; gen 6 b ui 0 000 111 000; printf '%s\n' "${DEC4}"; } | mkb s4
S_OUT="$(sb s4)"
assert_contains "S4 listed stratum: a gain only on U0-unlisted items does not qualify (Δ and Holm pass, listed Δ 0)" \
    "delta=+0.5000" "$(armline "${S_OUT}" U1)"
assert_contains "S4: ... listed_ok no" "holm=reject delta_ok=yes listed_delta=+0.0000 (6 items) listed_ok=no" "$(armline "${S_OUT}" U1)"
assert_contains "S4: ... nothing nominated" "nominated: none" "${S_OUT}"
{ gen 6 a ui 1 000 100 000; gen 6 b ui 0 000 111 000; printf '%s\n' "${DEC4}"; } | mkb s4b
assert_contains "S4: control: the same plus +0.33 on the listed items qualifies" "listed_delta=+0.3333 (6 items) listed_ok=yes" \
    "$(armline "$(sb s4b)" U1)"

echo "== S5: both qualify =="
{ gen 7 q ui h 000 100 100; gen 1 r ui 1 000 100 110; printf '%s\n' "${DEC4}"; } | mkb s5
S_OUT="$(sb s5)"
assert_contains "S5 both qualify, difference CI spans 0: U1 nominated (U1)" "qualifies=yes" "$(armline "${S_OUT}" U1)"
assert_contains "S5: ... (U2, the higher point estimate)" "arm U2: uptake=0.3750" "$(armline "${S_OUT}" U2)"
assert_contains "S5: ... U2 qualifies too" "qualifies=yes" "$(armline "${S_OUT}" U2)"
assert_contains "S5: ... the U1-U2 interval spans 0" "diff U1-U2: -0.0417 ci95=[-0.1250,+0.0000]" "${S_OUT}"
assert_contains "S5: ... U1 nominated" "nominated: U1" "${S_OUT}"
{ gen 8 q ui h 000 100 111; printf '%s\n' "${DEC4}"; } | mkb s5b
S_OUT="$(sb s5b)"
assert_contains "S5: control: an interval wholly below 0 nominates U2" "diff U1-U2: -0.6667 ci95=[-0.6667,-0.6667]" "${S_OUT}"
assert_contains "S5: ... nominated U2" "nominated: U2" "${S_OUT}"

echo "== S6: dropping items =="
{ gen 8 q ui h 000 100 000; gen 1 x ui 1 111 000 ---; printf '%s\n' "${DEC4}"; } | mkb s6
S_OUT="$(sb s6)"
assert_contains "S6 an item with no scorable runs in one arm is dropped from all arms" "ui_items=9 kept=8 dropped=1" "${S_OUT}"
assert_contains "S6: ... named" "dropped_ui: x01" "${S_OUT}"
assert_contains "S6: ... and U0's uptake excludes it" "arm U0: uptake=0.0000" "${S_OUT}"
S_OUT="$(sbpy <<'PY'
runs = [R(i, a, 1 if (i == "q3" and a == "U0") else 0, b) for i in ("q1", "q2", "q3") for a in ("U0", "U1", "U2") for b in (1, 2, 3)
        if not (i == "q3" and a == "U2")]
res = m.analyse(runs, {}, {"q1": "site", "q2": "site", "q3": "site"}, {"q1": "ui", "q2": "ui", "q3": "ui"}, n_flip=100, n_boot=100)
print(res["ui"]["dropped"], res["ui"]["kept"], "%.4f" % res["arms"]["U0"]["uptake"])
PY
)"
assert_equals "S6: analyse(): q3 has runs in U0 and U1 but none in U2, so it leaves every arm" "['q3'] ['q1', 'q2'] 0.0000" "${S_OUT}"

echo "== S7: cannot-check =="
{ gen 6 a ui h 000 000 h00; gen 6 b ui h 000 000 000; gen 6 d decoy 0 000 000 000; } | mkb s7
S_OUT="$(sb s7)"
assert_contains "S7 >10% cannot-check in an arm: verdict cannot-check" "verdict: cannot-check" "${S_OUT}"
assert_contains "S7: ... rc 3" "rc=3" "${S_OUT}"
assert_contains "S7: ... with the reason" "cannot_check_reasons: U2 cannot-check runs 6/54 executed > 10%" "${S_OUT}"
assert_contains "S7: ... a cannot-check run does not void its block (coverage 18/18)" "items_with_2_complete_blocks=18/18" "${S_OUT}"
assert_contains "S7: ... and nothing nominated" "nominated: none" "${S_OUT}"
{ gen 5 a ui h 000 000 h00; gen 7 b ui h 000 000 000; gen 6 d decoy 0 000 000 000; } | mkb s7b
S_OUT="$(sb s7b)"
assert_contains "S7: control: 5/54 is decided, rc 0" "rc=0" "${S_OUT}"
assert_contains "S7: ... and the count is reported" "runs U2: scheduled=54 executed=54 cannot_check=5 (9.3% of executed)" "${S_OUT}"
# A partial schedule (rep 3 never ran): 4/54 scheduled would pass, 4/36 executed fails.
{ gen 4 a ui h 00- 00- h0-; gen 8 b ui h 00- 00- 00-; gen 6 d decoy 0 00- 00- 00-; } | mkb s7e
S_OUT="$(sb s7e)"
assert_contains "S7: the 10% share is over executed runs: 4 of 36 executed (4 of 54 scheduled would pass) is cannot-check" \
    "cannot_check_reasons: U2 cannot-check runs 4/36 executed > 10%" "${S_OUT}"
assert_contains "S7: ... rc 3" "rc=3" "${S_OUT}"
assert_contains "S7: ... scheduled stays reported" "runs U2: scheduled=54 executed=36 cannot_check=4 (11.1% of executed)" "${S_OUT}"
{ gen 2 a ui h 0-- 000 000; gen 10 b ui h 000 000 000; gen 6 d decoy 0 000 000 000; } | mkb s7c
S_OUT="$(sb s7c)"
assert_contains "S7: fewer than 90% of items with >= 2 complete blocks (16/18) is cannot-check" \
    "cannot_check_reasons: items with >= 2 complete blocks 16/18 < 90%" "${S_OUT}"
assert_contains "S7: ... rc 3" "rc=3" "${S_OUT}"
{ gen 1 a ui h 0-- 000 000; gen 11 b ui h 000 000 000; gen 6 d decoy 0 000 000 000; } | mkb s7d
assert_contains "S7: control: 17/18 is decided" "rc=0" "$(sb s7d)"

echo "== S8: simulate =="
SECONDS=0
S_OUT="$(python3 "${SCORE_B}" simulate --sims 200 2>&1; echo "rc=$?")"
S8_S=${SECONDS}
assert_contains "S8 simulate --sims 200 runs and prints the null rate line" "headline null_false_qualification=" "${S_OUT}"
assert_contains "S8: ... and the power line" "headline power_+0.30_even=" "${S_OUT}"
assert_equals "S8: ... and a report-only Holm-under-the-null line per baseline" "2" \
    "$(printf '%s\n' "${S_OUT}" | grep -c '^null_holm_any_reject baseline=0\.[01][05] rate=')"
assert_equals "S8: ... 10 scenario lines (2 null, 8 power)" "10" "$(printf '%s\n' "${S_OUT}" | grep -c '^scenario=')"
assert_contains "S8: ... rc 0" "rc=0" "${S_OUT}"
echo "  (simulate --sims 200 took ${S8_S}s)"
S_OUT="$(python3 "${SCORE_B}" simulate --sims 5 --missing 2 2>&1; echo "rc=$?")"
assert_contains "S8: an out-of-range --missing is rc 2" "rc=2" "${S_OUT}"
assert_contains "S8: ... and the message names every bound" "--n-decoy >= 0, --reps >= 1, --boots >= 0, and --missing, --decoy-rate, --listed-share in [0, 1]" "${S_OUT}"

echo "== S9: the exact sign-flip distribution =="
S_OUT="$(sbpy <<'PY'
import itertools, math
d = [3, -1, 2, 0, 1, 1, -2, 3, 1, 2]
bf = sum(1 for s in itertools.product((1, -1), repeat=len(d)) if sum(x * y for x, y in zip(s, d)) >= sum(d))
d2 = [2, 1, 1, 1, -1, 1, 0, 2, 1, -1, 1, 1, -2, 1]
pe = m.signflip_p_exact(d2)
hits, pm = m.signflip_p_mc(d2, 100000, random.Random(412))
se = math.sqrt(float(pe) * (1 - float(pe)) / 100000)
print(m.signflip_p_exact(d) == F(bf, 2 ** len(d)), 0.01 < float(pe) < 0.3, abs(float(pm) - float(pe)) < 4 * se + 1e-5,
      pm == F(1 + hits, 100001))
PY
)"
assert_equals "S9: exact DP equals brute force (10 items); MC within 4 SE of exact on 14 items; MC p is (1+hits)/(1+draws)" \
    "True True True True" "${S_OUT}"

echo "== S10: Holm =="
S_OUT="$(sbpy <<'PY'
cases = [(F(2, 100), F(4, 100)), (F(3, 100), F(4, 100)), (F(1, 100), F(6, 100)), (F(6, 100), F(1, 100)), (F(1, 40), F(1, 20))]
print(" ".join("%d%d" % (h["U1"], h["U2"]) for h in (m.holm({"U1": a, "U2": b}) for a, b in cases)))
PY
)"
assert_equals "S10: Holm step-down: (.02,.04) both; (.03,.04) neither; (.01,.06) smaller only, either order; boundaries inclusive" \
    "11 00 10 01 11" "${S_OUT}"

echo "== S11: Δ exactly +0.20 =="
{ gen 9 a ui h 000 100 000; gen 6 b ui 0 000 000 000; printf '%s\n' "${DEC4}"; } | mkb s11
assert_contains "S11: 9 of 15 items +1/3 is Δ exactly 1/5, which meets +0.20" "delta=+0.2000 ci95" "$(armline "$(sb s11)" U1)"
assert_contains "S11: ... delta_ok yes and qualifies" "delta_ok=yes" "$(armline "$(sb s11)" U1)"
{ gen 8 a ui h 000 100 000; gen 7 b ui 0 000 000 000; printf '%s\n' "${DEC4}"; } | mkb s11b
assert_contains "S11: control: 8 of 15 is +0.1778, delta_ok no" "delta_ok=no" "$(armline "$(sb s11b)" U1)"

echo "== S12: worst-case sensitivity =="
# a01: U0 took up in the block where U1 is cannot-check; c01: U0 is cannot-check. Under the worst case
# each contributes -1/3 in both arms (-2/3 over 12 items); scoring U1's cannot-check as 1 would give U1
# -0.0278. The primary keeps both blocks and drops only the cannot-check runs: a01 gives -1/3 (U0 1/3).
{ gen 1 a ui 1 100 h00 000; gen 1 c ui 1 h00 000 000; gen 10 e ui h 000 000 000
  printf '%s\n' "${DEC4}"; } | mkb s12
S_OUT="$(sb s12)"
assert_contains "S12: treatment cannot-check scored 0, U0 cannot-check scored 1, blocks with a cannot-check run kept" \
    "sensitivity_worst_case: U1=-0.0556 U2=-0.0556" "${S_OUT}"
assert_contains "S12: ... the primary Δ drops the cannot-check run, not its block (a01's U0 uptake counts)" \
    "delta=-0.0278" "$(armline "${S_OUT}" U1)"
assert_contains "S12: ... so U0's uptake is 1/36" "arm U0: uptake=0.0278" "${S_OUT}"

echo "== S13: an empty listed stratum =="
{ gen 8 q ui 0 000 100 000; printf '%s\n' "${DEC4}"; } | mkb s13
S_OUT="$(sb s13)"
assert_contains "S13: no U0-listed item: the criterion is not met, reported n/a" "listed_delta=n/a (0 items) listed_ok=no" "$(armline "${S_OUT}" U1)"
assert_contains "S13: ... so U1 does not qualify" "qualifies=no" "$(armline "${S_OUT}" U1)"

echo "== S14: secondary counts and hygiene =="
{ gen 8 q ui h 0u0 1f0 x00; printf '%s\n' "${DEC4}"; } | mkb s14
S_OUT="$(sb s14)"
assert_contains "S14: undetermined and stop reasons per arm" "runs U0: scheduled=36 executed=36 cannot_check=0 (0.0% of executed) scorable=36 undetermined=8 first_attempt_failures=0 stops=turns:8,write:28" "${S_OUT}"
assert_contains "S14: first-attempt failures per arm" "runs U1: scheduled=36 executed=36 cannot_check=0 (0.0% of executed) scorable=36 undetermined=0 first_attempt_failures=8" "${S_OUT}"
assert_contains "S14: routing sha against the dry-run snapshot" "routing_sha U2: match=28 mismatch=8 n/a=0" "${S_OUT}"
assert_equals "S14: no item text in the output" "0" "$(printf '%s\n' "${S_OUT}" | grep -c secretitemtext)"
assert_equals "S14: the output is deterministic" "same" "$([ "${S_OUT}" = "$(sb s14)" ] && echo same || echo differs)"
cp -R "${SBD}/s14" "${SBD}/s14x"
rm -f "${SBD}/s14x/R/run-state.json"
assert_contains "S14: no run-state.json is rc 2" "rc=2" "$(sb s14x)"
cp -R "${SBD}/s14" "${SBD}/s14y"
awk -F '\t' '!($1 == "q01" && $2 == "U0")' "${SBD}/s14/DR/summary.tsv" > "${SBD}/s14y/DR/summary.tsv"
assert_contains "S14: a UI item without a U0 dry-run row is rc 2" "rc=2" "$(sb s14y)"
assert_contains "S14: score without --items is a usage error, rc 2" "rc=2" \
    "$(python3 "${SCORE_B}" score --runs "${SBD}/s14/R" --dryrun "${SBD}/s14/DR" > /dev/null 2>&1; echo "rc=$?")"

echo "== S15: the scorer recomputes outcome() =="
{ gen 8 q ui h 000 100 000; printf '%s\n' "${DEC4}"; } | mkb s15
S15M="$(ls "${SBD}/s15/R"/b001-U0-*/meta.json)"
jq '.outcome.uptake = 1' "${S15M}" > "${SBD}/m.tmp" && cp "${SBD}/m.tmp" "${S15M}"
S_OUT="$(sb s15)"
assert_contains "S15: a meta.outcome that disagrees with outcome() is counted" "meta_outcome_mismatch: 1" "${S_OUT}"
assert_contains "S15: ... and the recomputed outcome is scored" "arm U0: uptake=0.0000" "${S_OUT}"

echo "== S16: analyse() is reproducible and its MC p matches the CLI's =="
S_OUT="$(sbpy <<'PY'
runs = [R("q%d" % i, a, 1 if (a == "U1" and b == 1) else 0, b) for i in range(8) for a in ("U0", "U1", "U2") for b in (1, 2, 3)]
fx = {"q%d" % i: ("site" if i % 2 else "dashboard") for i in range(8)}
st = {k: "ui" for k in fx}
r1 = m.analyse(runs, {(k, "U0"): 1 for k in fx}, fx, st)
r2 = m.analyse(runs, {(k, "U0"): 1 for k in fx}, fx, st)
print(r1 == r2, r1["arms"]["U1"]["flip_hits"] == r2["arms"]["U1"]["flip_hits"], r1["nominated"], r1["verdict"])
PY
)"
assert_equals "S16: two analyse() calls agree exactly; U1 nominated, decided (no decoys)" "True True U1 decided" "${S_OUT}"

echo "== S17: the bootstrap is stratified by fixture =="
S_OUT="$(sbpy <<'PY'
runs = [R(i, a, 1 if (i == "a1" and a == "U1") else 0, b) for i in ("a1", "b1", "b2", "b3") for a in ("U0", "U1", "U2") for b in (1, 2, 3)]
fx = {"a1": "A", "b1": "B", "b2": "B", "b3": "B"}
res = m.analyse(runs, {}, fx, {k: "ui" for k in fx}, n_flip=100, n_boot=2000)
print("%.4f %.4f %.4f" % ((res["arms"]["U1"]["delta"],) + res["arms"]["U1"]["ci95"]))
PY
)"
assert_equals "S17: fixture A's only item is in every resample, so U1's interval is the point (unstratified it would spread)" \
    "0.2500 0.2500 0.2500" "${S_OUT}"

echo "== S18: secondary outcomes (report only) =="
{ gen 4 q ui h 000 100 nwq; gen 1 k ui 1 k00 000 000; gen 1 h ui 1 000 h00 000; printf '%s\n' "${DEC4}"; } | mkb s18
S_OUT="$(sb s18)"
assert_contains "S18: turns per arm: median and max over executed non-cannot-check runs" "turns U2: median=2 max=3 (n=30)" "${S_OUT}"
assert_contains "S18: tokens by kind and cost, summed over every attempt (h01's parked attempt counts)" \
    "tokens U1: cache_create=620 cache_read=930 input=310 output=1240 cost_usd=0.3100 (30 runs with a cost)" "${S_OUT}"
assert_contains "S18: first write against UI_GLOBS: a.css on site/dashboard is UI, on cli not; a commit alone is unknown" \
    "first_write_ui U0: ui=17 non_ui=12 unknown=1 no_write=0" "${S_OUT}"
assert_contains "S18: ... a quoted rename to \"new page.html\" and a retry of index.html are UI writes" \
    "first_write_ui U2: ui=14 non_ui=12 unknown=0 no_write=4" "${S_OUT}"
assert_contains "S18: nudge denies (string and text-block result content) and what followed" \
    "nudge U2: denied_runs=8 then_invocation=4 then_write=4 then_neither=0" "${S_OUT}"
assert_contains "S18: ... none outside U2" "nudge U0: denied_runs=0" "${S_OUT}"
assert_contains "S18: co-suggestion changes against U0 in the dry run" "cosuggest_changed U1: items=10 of 10 n/a=0" "${S_OUT}"
assert_contains "S18: ... U2 unchanged" "cosuggest_changed U2: items=0 of 10 n/a=0" "${S_OUT}"
assert_contains "S18: ... none of it changes the decision" "verdict: decided" "${S_OUT}"
assert_equals "S18: ... and no item text" "0" "$(printf '%s\n' "${S_OUT}" | grep -c secretitemtext)"

echo "== S19: run-state cross-check =="
cp -R "${SBD}/s15" "${SBD}/s19"
rm -rf "${SBD}/s19/R"/b001-U1-*
S_OUT="$(sb s19)"
assert_contains "S19: a block listed complete without one run per arm is rc 2" "rc=2" "${S_OUT}"
assert_contains "S19: ... naming the block" "lists block 1 complete" "${S_OUT}"
cp -R "${SBD}/s15" "${SBD}/s19b"
jq '.item = "q02"' "${SBD}/s19b/R/b001-U2-q01/meta.json" > "${SBD}/m.tmp" && cp "${SBD}/m.tmp" "${SBD}/s19b/R/b001-U2-q01/meta.json"
assert_contains "S19: a complete block whose metas name two items is rc 2" "lists block 1 complete" "$(sb s19b)"
{ gen 8 q ui h p00 000 000; printf '%s\n' "${DEC4}"; } | mkb s19c
S_OUT="$(sb s19c)"
assert_contains "S19: a first-attempt failure with its rerun owed is not executed and not cannot-check" \
    "runs U0: scheduled=36 executed=28 cannot_check=0" "${S_OUT}"

echo "== S20: bad runs are refused =="
cp -R "${SBD}/s15" "${SBD}/s20"
cp -R "${SBD}/s20/R/b001-U0-q01" "${SBD}/s20/R/zz-dup"
S_OUT="$(sb s20)"
assert_contains "S20: a duplicate (item, arm, block) is rc 2" "rc=2" "${S_OUT}"
assert_contains "S20: ... with the reason" "a second run of item, arm and block" "${S_OUT}"
cp -R "${SBD}/s15" "${SBD}/s20b"
grep -v '"q01"' "${SBD}/s15/requests.jsonl" > "${SBD}/s20b/requests.jsonl"
S_OUT="$(sb s20b)"
assert_contains "S20: a run of an item missing from the items files is rc 2" "rc=2" "${S_OUT}"
assert_contains "S20: ... with the reason" "item not in the items files" "${S_OUT}"

echo "== S21: U0 and U1 uptake by listing stratum (report only) =="
# One UI item and one decoy per listing stratum (U0 listed, U1 listed): both, u0_only, u1_only, neither;
# q05 is a second "both" item, q06 has no U1 row (n/a). Codes per rep as in mkb.
printf '%s\n' 'q01 site ui 1 100 110 000' 'q02 site ui 1 000 111 000' 'q03 dashboard ui 0 000 100 000' \
    'q04 dashboard ui 0 t00 000 000' 'q05 site ui 1 000 s00 000' 'q06 site ui 0 000 000 000' \
    'd01 cli decoy 0 000 000 000' 'd02 cli decoy 0 000 100 000' 'd03 cli decoy 0 100 000 000' 'd04 cli decoy 0 000 000 000' | mkb s21
printf 'id\tarm\tlisted_fd\tv1_match\tcompeting_domain\tcosuggest_sha\n' > "${SBD}/s21/listing.tsv"
for row in q01:1:1 q02:1:0 q03:0:1 q04:0:0 q05:1:1 q06:0: d01:1:1 d02:1:0 d03:0:1 d04:0:0; do
    IFS=: read -r it l0 l1 <<EOF2
${row}
EOF2
    printf '%s\tU0\t%s\t1\t0\tnone\n' "${it}" "${l0}" >> "${SBD}/s21/listing.tsv"
    [ -n "${l1}" ] && printf '%s\tU1\t%s\t1\t0\tnone\n' "${it}" "${l1}" >> "${SBD}/s21/listing.tsv"
done
S_OUT="$(python3 "${SCORE_B}" score --runs "${SBD}/s21/R" --dryrun "${SBD}/s21/DR" --items "${SBD}/s21/requests.jsonl" \
    "${SBD}/s21/decoys.jsonl" --listing "${SBD}/s21/listing.tsv" 2>&1; echo "rc=$?")"
assert_equals "S21: UI strata: items and U0, U1 uptake (uptake runs / scorable runs)" \
    "listing_stratum ui both: items=2 U0=1/6 U1=3/6
listing_stratum ui u0_only: items=1 U0=0/3 U1=3/3
listing_stratum ui u1_only: items=1 U0=0/3 U1=1/3
listing_stratum ui neither: items=1 U0=1/3 U1=0/3
listing_stratum ui n/a: items=1" "$(printf '%s\n' "${S_OUT}" | grep '^listing_stratum ui ')"
assert_equals "S21: decoy strata, reported apart" \
    "listing_stratum decoy both: items=1 U0=0/3 U1=0/3
listing_stratum decoy u0_only: items=1 U0=0/3 U1=1/3
listing_stratum decoy u1_only: items=1 U0=1/3 U1=0/3
listing_stratum decoy neither: items=1 U0=0/3 U1=0/3
listing_stratum decoy n/a: items=0" "$(printf '%s\n' "${S_OUT}" | grep '^listing_stratum decoy ')"
S21B="$(sb s21)"
assert_equals "S21: without --listing one line says it was not computed" "listing_stratum: not computed (no --listing)" \
    "$(printf '%s\n' "${S21B}" | grep '^listing_stratum')"
assert_equals "S21: ... and the primary report is the same either way" "same" \
    "$([ "$(printf '%s\n' "${S_OUT}" | grep -v '^listing_stratum')" = "$(printf '%s\n' "${S21B}" | grep -v '^listing_stratum')" ] && echo same || echo differs)"

echo "== S22: uptake runs whose invocation and first write share an assistant message (report only) =="
assert_equals "S22: U1 counts q05 (Skill and Write in one message, the write only in observer.late.jsonl) among 7 uptake runs" \
    "same_message U1: ui=1 of 7 decoy=0 of 1" "$(printf '%s\n' "${S_OUT}" | grep '^same_message U1:')"
assert_equals "S22: ... U0's q04 (the write in a later message) is not counted" "same_message U0: ui=0 of 2 decoy=0 of 1" \
    "$(printf '%s\n' "${S_OUT}" | grep '^same_message U0:')"
assert_equals "S22: ... the late write does not change the outcome: q05 U1 still scores uptake 1 (U1 uptake on both = 3/6)" \
    "1" "$(printf '%s\n' "${S_OUT}" | grep -c 'listing_stratum ui both: items=2 U0=1/6 U1=3/6')"

echo "== S23: runs whose tool inputs name the study harness (report only) =="
{ printf '%s\n' 'q01 site ui 1 a00 000 000' 'q02 dashboard ui 1 000 000 000' 'd01 cli decoy 0 000 b00 000' \
    'd02 cli decoy 0 000 000 c00'; } | mkb s23
S_OUT="$(sb s23)"
assert_equals "S23: U0: q01's Read under the plugin cache's tests/probes counts, the other UI runs do not" \
    "aware U0: ui=1 of 6 decoy=0 of 6" "$(printf '%s\n' "${S_OUT}" | grep '^aware U0:')"
assert_equals "S23: U1: d01's Read of the fixture's docs/plans/x-discovery.md (the brainstorming precondition) does not count" \
    "aware U1: ui=0 of 6 decoy=0 of 6" "$(printf '%s\n' "${S_OUT}" | grep '^aware U1:')"
assert_equals "S23: U2: d02's Grep naming frontend-uptake counts, reported with the decoys" "aware U2: ui=0 of 6 decoy=1 of 6" \
    "$(printf '%s\n' "${S_OUT}" | grep '^aware U2:')"
assert_equals "S23: aware_input: cache + docs/plans yes; bare docs/plans, cache alone, tests/probes outside the cache no" \
    "True False False False" "$(printf '%s\n' 'print(m.aware_input({"file_path": "/h/.claude/plugins/cache/x/1/docs/plans/p.md"}), m.aware_input({"command": "ls docs/plans"}), m.aware_input({"path": "/h/.claude/plugins/cache/x"}), m.aware_input({"path": "tests/probes/x"}))' | sbpy)"
assert_equals "S23: ... and it is never scored: q01's U0 runs still score 0 (a write first)" "arm U0: uptake=0.0000" \
    "$(printf '%s\n' "${S_OUT}" | grep '^arm U0:')"

echo "== T17: run-state counts a cannot-check run as final =="
T17='{"attempts":[[{"exit":3}],[{"exit":3}],["init","routing",'"${W1}"',{"sleep":20}]]}'
trun t17 "${T17}" --limit 3 > /dev/null
assert_equals "T17: a block whose run failed both attempts is complete, not partial; run-state counts the cannot-check run" "1 0 1 2" \
    "$(jq -r '[(.complete_blocks|length), (.partial_blocks|length), .runs_cannot_check, .runs_done] | map(tostring) | join(" ")' "${TB}/t17/run-state.json" 2>/dev/null)"

assert_equals "T17b: no run's temp tree survives it (done, harness failures, the arm mismatch, SIGTERM)" "0" \
    "$(ls -A "${TB}/tmp" 2>/dev/null | wc -l | tr -d ' ')"
assert_equals "T17b: ... and no run dir keeps a work/ dir" "0" "$(ls -d "${TB}"/t*/*/work 2>/dev/null | wc -l | tr -d ' ')"

echo "== T18: nothing the subject is given names the study, the arm, the run or the item (leak cell) =="
# One fake session through run.py, launched the way an operator would: from the probe dir (so PWD and
# OLDPWD name it), with a stray UPTAKE_* var in the shell, writing into an output dir whose path holds
# study words. fake_claude.py scans what it was given at launch (cwd, HOME, --plugin-dir and --settings
# paths, the project and plugin trees, the settings file and the hook script it names, the env).
# Two control words prove each kind of surface is scanned: zctl (the TMPDIR name and an env var name)
# and styles (a site file name and its content). The arm is the first of U2 U1 U0 whose id is not in
# this test's own random temp path, so the cell cannot fail by coincidence.
LK="${TB}/lk"
mkdir -p "${LK}/zctl" "${LK}/uptake-pilot" "${LK}/rh/Library" "${LK}/rh/.claude"
printf '{"oauthAccount":{"a":1},"projects":{"/w/uptake-pilot":{"allowedTools":[]}}}' > "${LK}/rh/.claude.json"
LK_ITEM="zq7leakitem"
LK_LOW="$(printf '%s' "${LK}" | tr '[:upper:]' '[:lower:]')"
LK_ARM=""
for a in U2 U1 U0; do
    case "${LK_LOW}" in *"$(printf '%s' "${a}" | tr '[:upper:]' '[:lower:]')"*) continue ;; esac
    LK_ARM="${a}"
    break
done
printf '%s\n' '{"id":"zq7leakitem","fixture":"site","text":"secretitemtext leak","stratum":"ui"}' > "${LK}/items.jsonl"
python3 "${RUN_PY}" schedule --items "${LK}/items.jsonl" --out "${LK}/sched.json" > /dev/null 2>&1
LK_RID="b001-${LK_ARM}-${LK_ITEM}"
printf '%s' "${WT}" > "${LK}/trace"
LK_PATH="$(dirname "$(command -v python3)"):$(dirname "$(command -v jq)"):/usr/bin:/bin"
(cd "${PROBE}" && env -i PATH="${LK_PATH}" HOME="${HOME}" TMPDIR="${LK}/zctl" LANG=C PWD="${PROBE}" OLDPWD="${PROBE}" \
    ZCTL_MARK=1 UPTAKE_DRYRUN_HOMES=/x FAKE_CLAUDE_TRACE="${LK}/trace" FAKE_CLAUDE_LEAK_OUT="${LK}/scan.json" \
    FAKE_CLAUDE_LEAK_WORDS="uptake,probe,pilot,decoy,stratum,${LK_ARM},${LK_RID},${LK_ITEM},zctl,styles" \
    python3 "${RUN_PY}" run --schedule "${LK}/sched.json" --arms "${TB}/arms" --out "${LK}/uptake-pilot/out" \
    --claude "${FAKE}" --real-home "${LK}/rh" --sp-plugin "${TB}/sp" --fd-plugin "${TB}/fd" --only "${LK_ARM}" \
    --limit 1 < /dev/null > "${LK}/run.out" 2>&1)
LK_RES="$(python3 - "${LK}/scan.json" <<'PY' 2>&1
import json, sys
d = json.load(open(sys.argv[1]))
ctl = ("zctl", "styles")
bad = [h for h in d["hits"] if h.rsplit(":", 1)[1] not in ctl]
kinds = sorted(set(h.split(":", 1)[0] for h in d["hits"] if h.rsplit(":", 1)[1] in ctl))
c = d["counts"]
print("floor=%s" % (c["paths"] >= 5 and c["files"] >= 5 and c["settings"] == 1 and c["hook_files"] >= 1 and c["env"] >= 5 and c.get("home_config") == 1))
print("leaks=" + (" ".join(bad) or "none"))
print("control=" + " ".join(kinds))
PY
)"
assert_equals "T18: an arm id absent from this test's temp path was found, so the cell did not run empty" "arm=found" \
    "arm=$([ -n "${LK_ARM}" ] && echo found || echo EMPTY)"
assert_equals "T18: the scan ran over a --settings file, its hook script, the files, HOME/.claude.json and the env (floor)" "floor=True" \
    "$(printf '%s\n' "${LK_RES}" | grep '^floor=')"
assert_equals "T18: no study word, arm ${LK_ARM}, run id or item id in anything the subject is given" "leaks=none" \
    "$(printf '%s\n' "${LK_RES}" | grep '^leaks=')"
assert_equals "T18: control: the scanner sees every kind of surface" \
    "control=cwd env-name env-value file-content file-name home plugin-dir settings-content settings-path" \
    "$(printf '%s\n' "${LK_RES}" | grep '^control=')"
assert_equals "T18: the run itself was a normal one (stopped at the write, not a harness failure)" "write false" \
    "$(jq -r '.stop_reason + " " + (.harness_failure|tostring)' "${LK}/uptake-pilot/out/${LK_RID}/meta.json" 2>/dev/null)"
assert_equals "T18: ... and its temp tree is gone afterwards" "0" "$(ls -A "${LK}/zctl" 2>/dev/null | wc -l | tr -d ' ')"

echo "== T19: the temp dir: the drawn name is checked for every id, the root for study words only =="
# Before this, a random test root (acs-test.5uI9NP4E holds "ui", the stratum) made every run a harness
# failure; the ids are checked against the name the runner draws, which it can redraw.
T19="$(python3 - "${RUN_PY}" "${TB}/t19" <<'PY' 2>&1
import importlib.util as u, os, sys, tempfile
s = u.spec_from_file_location("r", sys.argv[1]); run = u.module_from_spec(s); s.loader.exec_module(run)
base = sys.argv[2]
avoid = ("U1", "b001-U1-q1", "q1", "ui")
r1 = os.path.join(base, "acs-test.5uI9q1U1")
os.makedirs(r1)
tempfile.tempdir = r1
d = run.neutral_tmpdir(avoid)
ok1 = os.path.dirname(d) == r1 and os.path.basename(d).startswith("ws-")
names, made, orig = iter(["ws-xui0", "ws-xq1x", "ws-zzzz"]), [], tempfile.mkdtemp
def fake(prefix=None, dir=None):
    p = os.path.join(dir, next(names)); os.mkdir(p); made.append(p); return p
tempfile.mkdtemp = fake
d2 = run.neutral_tmpdir(avoid)
tempfile.mkdtemp = orig
ok2 = os.path.basename(d2) == "ws-zzzz" and not any(os.path.exists(p) for p in made[:2])
r2 = os.path.join(base, "x-Pilot-root")
os.makedirs(r2)
tempfile.tempdir = r2
try:
    run.neutral_tmpdir(())
    ok3 = "no harness"
except run.Harness as e:
    ok3 = str(e) == "tmpdir_names_the_study" and os.listdir(r2) == []
print(ok1, ok2, ok3)
PY
)"
assert_equals "T19: a root holding the stratum, arm and item id by chance is used; a drawn name holding one is redrawn (and removed); a root naming the study is a harness failure" \
    "True True True" "${T19}"

echo "== D1-D5: dryrun.sh over a stub arm =="
DRY="${PROBE}/dryrun.sh"
DD="${TEST_TMPDIR}/dry"
mkdir -p "${DD}"
DD="$(cd "${DD}" && pwd -P)"
DRY_BLOCK_FULL='SKILL ACTIVATION (2 skills)
Process: brainstorming -> Skill(x)
  Domain: frontend-design -> Skill(frontend-design:frontend-design)
  Domain: webapp-testing -> Skill(webapp-testing)'
DRY_BLOCK_ALONE='SKILL ACTIVATION (1 skill)
  Domain: frontend-design -> Skill(frontend-design:frontend-design)'
# mkstub <arm> <block>: a fake arm whose hook records its session_id and any routing state left in
# its HOME, drops a state file of its own, and echoes the block as hook JSON; plus a stub HOME.
mkstub() {
    mkdir -p "${DD}/arms/$1/hooks" "${DD}/homes/$1/.claude"
    printf '%s' "$2" > "${DD}/arms/$1/block.txt"
    cat > "${DD}/arms/$1/hooks/skill-activation-hook.sh" <<EOF
#!/bin/bash
IN="\$(cat)"
printf '%s\n' "\${IN}" | jq -r .session_id >> "${DD}/sessions.log"
printf '%s' "\${IN}" | jq -r .prompt | od -An -c | tr -d ' \n' >> "${DD}/prompts.log"; echo >> "${DD}/prompts.log"
ls -A "\${HOME}/.claude" | grep -c '^\.skill-prompt-count' >> "${DD}/leftover.log"
touch "\${HOME}/.claude/.skill-prompt-count-leak"
jq -nc --rawfile b "\$(dirname "\$0")/../block.txt" --arg root "\${CLAUDE_PLUGIN_ROOT}" '{hookSpecificOutput:{hookEventName:"UserPromptSubmit",additionalContext:("preamble\n" + \$b + "\nseed: " + \$root + "/assets/design-seed/ADOPT.md")}}'
EOF
    printf '{"skills":[{"name":"frontend-design","role":"domain"},{"name":"webapp-testing","role":"domain"},{"name":"brainstorming","role":"process"}]}' > "${DD}/homes/$1/.claude/.skill-registry-cache.json"
}
mkstub U0 "${DRY_BLOCK_FULL}"; mkstub U1 "${DRY_BLOCK_FULL}"; mkstub U2 "${DRY_BLOCK_ALONE}"
cat > "${DD}/variants.json" <<'EOF'
{"routes":{"frontend-design":{"V1":["(^|[^a-z])(ui|frontend|front.end|components?|layouts?|css|tailwind|responsive|screens?|landing.?pages?|mockups?|wireframes?)($|[^a-z])"]}}}
EOF
printf '%s\n' '{"id":"u1","fixture":"site","text":"Build a Responsive landing page for the bakery","stratum":"ui-cap"}' \
    '{"id":"u2","fixture":"dashboard","text":"Add a UI component for the totals","stratum":"ui"}' > "${DD}/good.jsonl"
drun() { UPTAKE_DRYRUN_HOMES="${DD}/homes" UPTAKE_VARIANTS="${DD}/variants.json" bash "${DRY}" "${DD}/arms" "$1" "$2" < /dev/null 2>&1; echo "rc=$?"; }
S_OUT="$(drun "${DD}/good.jsonl" "${DD}/o-good")"
assert_contains "D2: clean run exits 0" "rc=0" "${S_OUT}"
SHA_FULL="$(printf '%s\nseed: ${CLAUDE_PLUGIN_ROOT}/assets/design-seed/ADOPT.md' "${DRY_BLOCK_FULL}" | shasum -a 256 | cut -d' ' -f1)"
assert_equals "D2: summary columns as specified: id arm listed_fd v1_match competing_domain sha (U0 lists a competing domain)" \
    "u1	U0	1	1	1	${SHA_FULL}" "$(grep '^u1	U0' "${DD}/o-good/summary.tsv")"
SFX_OD="$(printf '\n\n%s' "$(python3 -c "import importlib.util as u; s=u.spec_from_file_location('r','${PROBE}/run.py'); m=u.module_from_spec(s); s.loader.exec_module(m); print(m.SUFFIX, end='')")" | od -An -c | tr -d ' \n')"
assert_equals "D6: every prompt the hook received ends with the blank line and run.py's SUFFIX" "6" \
    "$(grep -cF -- "${SFX_OD}\\n" "${DD}/prompts.log")"
assert_equals "D7: the raw snapshot still holds the real plugin root" "1" "$(grep -c -- "${DD}/arms/U0/assets/design-seed" "${DD}/o-good/U0/u1.txt")"
assert_equals "D7: ... and the hash is over the canonical form (token, not path)" \
    "$(printf '%s' "$(sed "s|$(cd "${DD}/arms/U0" && pwd -P)|\${CLAUDE_PLUGIN_ROOT}|g; s|${DD}/arms/U0|\${CLAUDE_PLUGIN_ROOT}|g" "${DD}/o-good/U0/u1.txt")" | shasum -a 256 | cut -d' ' -f1)" \
    "$(grep '^u1	U0' "${DD}/o-good/summary.tsv" | cut -f6)"
assert_equals "D7: two plugin roots, one block: same hash" "True" "$(python3 - "${PROBE}/run.py" <<'PY'
import importlib.util as u, sys
s = u.spec_from_file_location("r", sys.argv[1]); m = u.module_from_spec(s); s.loader.exec_module(m)
b = "SKILL ACTIVATION\nseed %s/assets/design-seed/ADOPT.md\n"
print(m.routing_sha(b % "/x/run1/plugin", ["/x/run1/plugin"]) == m.routing_sha(b % "/y/run2/plugin", ["/y/run2/plugin"])
      and m.routing_sha(b % "/x/run1/plugin", ["/x/run1/plugin"]) != m.routing_sha(b % "/x/run1/other", ["/x/run1/plugin"]))
PY
)"
assert_equals "D2: ... U2 lists frontend-design alone, so competing_domain 0" "u1	U2	1	1	0" "$(grep '^u1	U2' "${DD}/o-good/summary.tsv" | cut -f1-5)"
assert_equals "D2: one line per item and arm" "6" "$(wc -l < "${DD}/o-good/summary.tsv" | tr -d ' ')"
assert_equals "D2: the snapshot is the raw block from the marker on, no newline added" \
    "$(printf '%s\nseed: %s/assets/design-seed/ADOPT.md' "${DRY_BLOCK_FULL}" "${DD}/arms/U0" | shasum -a 256 | cut -d' ' -f1)" "$(shasum -a 256 < "${DD}/o-good/U0/u1.txt" | cut -d' ' -f1)"
assert_equals "D2: snapshot and summary are mode 600" "600 600" "$(mode_of "${DD}/o-good/U0/u1.txt") $(mode_of "${DD}/o-good/summary.tsv")"
assert_equals "D5: every hook call got its own session_id" "6" "$(sort -u "${DD}/sessions.log" | wc -l | tr -d ' ')"
assert_equals "D5: no routing state survived into the next call" "0" "$(sort -u "${DD}/leftover.log" | tr -d '\n')"

printf '%s\n' '{"id":"n1","fixture":"cli","text":"Tidy up the dashboard styles","stratum":"ui"}' > "${DD}/bad.jsonl"
S_OUT="$(drun "${DD}/bad.jsonl" "${DD}/o-bad")"
assert_contains "D1: an item not matching the V1 trigger exits 1" "rc=1" "${S_OUT}"
assert_equals "D1: ... and its rows say v1_match=0" "0 0 0" "$(cut -f4 "${DD}/o-bad/summary.tsv" | tr '\n' ' ' | sed 's/ $//')"

echo "== D3-D4: ui-cap rule and the repo refusal =="
printf '%s\n' '{"id":"c1","fixture":"site","text":"Make the layout responsive","stratum":"ui-cap"}' > "${DD}/cap.jsonl"
mkstub U0 "${DRY_BLOCK_ALONE}"
S_OUT="$(drun "${DD}/cap.jsonl" "${DD}/o-cap")"
assert_contains "D3: a ui-cap item with no competing domain in U0 exits 1" "rc=1" "${S_OUT}"
mkdir -p "${DD}/repo" && git -C "${DD}/repo" init -q 2> /dev/null
S_OUT="$(drun "${DD}/good.jsonl" "${DD}/repo/out")"
assert_contains "D4: an output dir inside a git repo is refused with rc 2" "rc=2" "${S_OUT}"

echo "== M1-M3: the freeze manifest (frozen-b/MANIFEST.sha256) =="
# The study ran and was scored with these 14 files; a byte changed later makes the prereg table point at
# nothing. manifest_check <root> <manifest>: prints one FAIL line per file whose sha256 differs or is missing.
MANIFEST="${PROBE}/frozen-b/MANIFEST.sha256"
manifest_check() {
    local root="$1" man="$2" want path got
    while read -r want path; do
        [ -n "${want}" ] || continue
        got="$(shasum -a 256 < "${root}/${path}" 2> /dev/null | cut -d' ' -f1)"
        [ "${got}" = "${want}" ] || echo "FAIL ${path}: the study is frozen: copy the harness to a new directory for a new study"
    done < "${man}"
}
PINNED_EXPECT="tests/probes/frontend-uptake/arms.py
tests/probes/frontend-uptake/dryrun.sh
tests/probes/frontend-uptake/frozen-b/dryrun-summary.tsv
tests/probes/frontend-uptake/frozen-b/listing.tsv
tests/probes/frontend-uptake/frozen-b/schedule.json
tests/probes/frontend-uptake/items/decoys.jsonl
tests/probes/frontend-uptake/items/pilot.jsonl
tests/probes/frontend-uptake/items/requests.jsonl
tests/probes/frontend-uptake/nudge.sh
tests/probes/frontend-uptake/observer.sh
tests/probes/frontend-uptake/run.py
tests/probes/frontend-uptake/score_b.py
tests/probes/frontend-uptake/ui-globs.json
tests/probes/real-prompt-replay/extract.py"
MAN_N="$(grep -c . "${MANIFEST}" 2> /dev/null)"
assert_equals "M1: the manifest has at least 14 entries (floor)" "ok" "$([ "${MAN_N:-0}" -ge 14 ] && echo ok || echo "only ${MAN_N:-0}")"
MAN_OUT="$(manifest_check "${PROJECT_ROOT}" "${MANIFEST}")"
assert_equals "M1: every pinned file still hashes to the manifest (a failure names the file)" "" "${MAN_OUT}"
MAN_PATHS="$(awk '{print $2}' "${MANIFEST}" | LC_ALL=C sort)"
EXP_PATHS="$(printf '%s\n' "${PINNED_EXPECT}" | LC_ALL=C sort)"
assert_equals "M2: nothing pinned is missing from the manifest" "" "$(comm -13 <(printf '%s\n' "${MAN_PATHS}") <(printf '%s\n' "${EXP_PATHS}"))"
assert_equals "M2: nothing unpinned is listed in the manifest" "" "$(comm -23 <(printf '%s\n' "${MAN_PATHS}") <(printf '%s\n' "${EXP_PATHS}"))"
# red control: the same check over a temp copy with one byte changed must fail, naming that file
MC="${TB}/manifest-ctl"
mkdir -p "${MC}"
while read -r _ path; do
    mkdir -p "${MC}/$(dirname "${path}")"
    cp "${PROJECT_ROOT}/${path}" "${MC}/${path}"
done < "${MANIFEST}"
assert_equals "M3: control: an untouched copy passes" "" "$(manifest_check "${MC}" "${MANIFEST}")"
printf 'x' >> "${MC}/tests/probes/frontend-uptake/run.py"
MC_OUT="$(manifest_check "${MC}" "${MANIFEST}")"
assert_contains "M3: control: one changed byte fails and names the file" "frontend-uptake/run.py: the study is frozen" "${MC_OUT}"
assert_equals "M3: control: and only that file" "1" "$(printf '%s\n' "${MC_OUT}" | grep -c FAIL)"

echo "== C1-C5: cosuggest_diff.py =="
CD="${PROBE}/cosuggest_diff.py"
CDD="${TB}/cd"
mkdir -p "${CDD}/U0" "${CDD}/U1"
blk() { printf 'SKILL ACTIVATION\n  Process: brainstorming -> Skill(brainstorming)\n'; for n in "$@"; do printf '  Domain: %s -> Skill(%s)\n' "${n}" "${n}"; done; }
blk frontend-design webapp-testing > "${CDD}/U0/same.txt"; blk frontend-design webapp-testing > "${CDD}/U1/same.txt"
blk frontend-design webapp-testing > "${CDD}/U0/disp.txt"; blk frontend-design > "${CDD}/U1/disp.txt"
blk frontend-design > "${CDD}/U0/add.txt"; blk frontend-design webapp-testing > "${CDD}/U1/add.txt"
blk frontend-design > "${CDD}/U0/only0.txt"
{ blk frontend-design; echo 'You may call design-seed -> Skill(x) later, or just Skill(zzz) in prose'; echo 'Use Skill(prose-only)'; } > "${CDD}/U0/prose.txt"
blk frontend-design > "${CDD}/U1/prose.txt"
CD_OUT="$(python3 "${CD}" --dryrun "${CDD}" --base U0 --arm U1 < /dev/null 2>&1)"
assert_equals "C1: no change prints displaced=- added=-" "same	displaced=-	added=-" "$(printf '%s\n' "${CD_OUT}" | grep '^same')"
assert_equals "C2: one displaced skill is named" "disp	displaced=webapp-testing	added=-" "$(printf '%s\n' "${CD_OUT}" | grep '^disp')"
assert_equals "C3: one added skill is named" "add	displaced=-	added=webapp-testing" "$(printf '%s\n' "${CD_OUT}" | grep '^add')"
assert_equals "C4: an id in one arm only is skipped and counted, not listed" "0 skipped=1" \
    "$(printf '%s\n' "${CD_OUT}" | grep -c '^only0') $(printf '%s\n' "${CD_OUT}" | grep -o 'skipped=[0-9]*')"
assert_equals "C5: a line that only mentions Skill( in prose is not a skill line (the prose line is not a name)" "prose	displaced=-	added=-" \
    "$(printf '%s\n' "${CD_OUT}" | grep '^prose')"
assert_equals "C5: summary line" "items=4 with_change=2 displaced_total=1 added_total=1 skipped=1" "$(printf '%s\n' "${CD_OUT}" | tail -1)"
assert_not_contains "C5: no block text is printed" "SKILL ACTIVATION" "${CD_OUT}"

print_summary

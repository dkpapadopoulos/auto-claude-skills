#!/usr/bin/env bash
# test-activation-registry-extract.sh — the activation hook reads the registry with ONE
# jq call that validates it and emits every section scoring needs (skills, methodology
# hints, required_when pairs, all phases' compositions). It replaced five calls, about
# 11ms of fixed overhead (openspec/changes/composition-contract-fixes/PERF-activation-hook.md).
#
# What batching could break, and what each cell pins:
#   C1  the cache really is read once, and the old `jq empty` validation is gone
#   C2  a malformed entry still costs only its own section, and never the whole cache
#   C3  an unparseable cache still falls back exactly as a missing one does
#   C4  composition lines come from the CURRENT phase only (all phases are extracted)
#   C5  a multi-line composition value keeps its continuation lines, in its own phase
#   C6  each JSON document is isolated, as jq's CLI isolated them per call: skills, hints
#       and compositions all still come from a document after a malformed one
#   C7  an RS in registry text, or in a phase key, cannot shift the sections
#   C8  a phase key containing a newline, US or NUL cannot forge another phase's lines
#   C9  methodology hints still render
#   C10 the SKILL_EXPLAIN trace still scores the skills
# C6-C8 pin the equivalence breaks independent review found in earlier versions.
set -u
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
. "${SCRIPT_DIR}/test-helpers.sh"
echo "=== test-activation-registry-extract.sh ==="

HOOK="${PROJECT_ROOT}/hooks/skill-activation-hook.sh"
REAL_JQ="$(command -v jq 2>/dev/null)"
if [ -z "${REAL_JQ}" ]; then
    _record_fail "jq available" "jq is required"
    print_summary
    exit 1
fi

setup_test_env
BASE_HOME="${TEST_TMPDIR}/base"
mkdir -p "${BASE_HOME}/.claude"
echo '{}' | HOME="${BASE_HOME}" CLAUDE_PLUGIN_ROOT="${PROJECT_ROOT}" \
    /bin/bash "${PROJECT_ROOT}/hooks/session-start-hook.sh" >/dev/null 2>&1
CACHE0="${BASE_HOME}/.claude/.skill-registry-cache.json"

# Every skill and plugin available, plus a marker skill that exists ONLY in the cache,
# so its presence in the output proves the cache (not the fallback registry) was used.
# zz-required-skill carries the required_when the section-3 cells look for. It is the
# test's own, not a production skill: whether any shipped skill is condition-gated is a
# routing decision (agent-team-review was demoted to domain on 2026-12-23), and these
# cells test extraction, so they must not go vacuous when that decision changes. It
# fires only on its own token: a third selected skill switches the hook to its long
# layout, which has no "Phase: [REVIEW]" line for the setup cells to find.
FULL="${TEST_TMPDIR}/full.json"
"${REAL_JQ}" '
  .skills |= (map(.available = true | .enabled = true) + [{
    name: "zz-marker-skill", role: "domain", priority: 0, available: true, enabled: true,
    invoke: "Skill(test:zz-marker-skill)", phase: "", triggers: ["zzmarker"]}, {
    name: "zz-required-skill", role: "required", priority: 0, available: true, enabled: true,
    invoke: "Skill(test:zz-required-skill)", phase: "REVIEW",
    triggers: ["zzrequired"], required_when: "zzrw-condition"}])
  | .plugins |= map(.available = true)
' "${CACHE0}" > "${FULL}" 2>/dev/null

if ! "${REAL_JQ}" -e '.skills | length > 1' "${FULL}" >/dev/null 2>&1; then
    _record_fail "setup: registry built" "session-start produced no usable registry"
    teardown_test_env
    print_summary
    exit 1
fi

# run_hook <registry-file|-> <prompt> [extra env...] : prints the hook's stdout.
# "-" runs with no cache file at all.
run_hook() {
    local reg="$1" prompt="$2"; shift 2
    local h
    h="$(mktemp -d "${TEST_TMPDIR}/run.XXXXXX")"
    mkdir -p "${h}/.claude"
    [ "${reg}" != "-" ] && cp "${reg}" "${h}/.claude/.skill-registry-cache.json"
    "${REAL_JQ}" -nc --arg p "${prompt}" --arg t "${h}/.claude/a.jsonl" \
        '{prompt:$p,transcript_path:$t}' \
      | env HOME="${h}" CLAUDE_PLUGIN_ROOT="${PROJECT_ROOT}" \
            SKILL_PROJECT_ROOT="${TEST_TMPDIR}" "$@" /bin/bash "${HOOK}" 2>/dev/null
}

# ---------------------------------------------------------------------------
# C1: one jq read of the registry file, and no separate validation call.
# ---------------------------------------------------------------------------
SHIM="${TEST_TMPDIR}/shim"
mkdir -p "${SHIM}"
JQLOG="${TEST_TMPDIR}/jq.log"
cat > "${SHIM}/jq" <<EOF
#!/bin/bash
printf '%s\x1e' "\$*" >> "${JQLOG}"
exec "${REAL_JQ}" "\$@"
EOF
chmod +x "${SHIM}/jq"
: > "${JQLOG}"
OUT1="$(run_hook "${FULL}" "debug the flaky login test zzmarker" PATH="${SHIM}:${PATH}")"
# Records are RS-terminated, so two jq processes of one pipeline cannot merge.
N_ALL="$(tr -cd '\036' < "${JQLOG}" | wc -c | tr -d ' ')"
N_CACHE="$(tr '\036\n' '\n ' < "${JQLOG}" | grep -c '\.skill-registry-cache\.json')"
N_EMPTY="$(tr '\036\n' '\n ' < "${JQLOG}" | grep -c '^empty ')"
# The old per-section calls read the registry from STDIN, so they never name the file;
# count calls by what their program extracts instead.
#
# `phase_compositions` has a SECOND potential reader — _render_driver_precondition,
# which resolves phase_compositions[<phase>].driver — so a bare count of calls naming
# ANY of the three keys risks turning this cell into a tripwire against every new
# reader rather than against the regression it exists for, which is splitting the
# registry LOAD back into one call per section. So the census is by SHAPE:
#
#   GROUPED  names all three keys — the batched extraction, of which there is exactly
#            one. A per-section re-split makes this 0.
#   PARTIAL  names some but not all — a per-section re-split makes this 3.
#   DRIVER   names phase_compositions AND .driver — identified POSITIVELY by what its
#            program does rather than exempted by name.
#
# On THIS prompt both PARTIAL and DRIVER are 0: the prompt selects the process skill
# systematic-debugging, and _render_driver_precondition returns on `PROCESS_SKILL`
# being non-empty BEFORE its jq call. So this cell also pins that the driver fallback
# costs no fork on a prompt where a process skill was selected. The complementary
# case — exactly one driver lookup on an anchorless prompt — is pinned in
# tests/test-context.sh::test_driver_fallback_forks_jq_once_and_only_when_needed,
# which owns that property rather than bolting it onto the registry-load cell.
#
# HIDDEN DEPENDENCY, stated so a future failure is not hunted in the wrong file:
# `N_DRIVER == 0` holds only while this cell's probe prompt keeps selecting a
# `process` skill. It does today because `debug ...` matches systematic-debugging.
# Change the prompt to something domain-only and the count becomes 1 — measured:
# `zzmarker the layout needs a visual pass` gives N_DRIVER=1 (frontend-design
# co-selects, so PRIMARY_PHASE resolves to DESIGN), while a bare `zzmarker` gives 0
# again for a THIRD reason (zz-marker-skill is created with phase "", so
# PRIMARY_PHASE is empty and the lookup returns before its jq call). Three prompts,
# three different causes for the same number: if this assertion ever fails, read it
# as "the probe prompt's routing changed", not as a registry-extraction regression.
N_GROUPED="$(tr '\036\n' '\n ' < "${JQLOG}" \
    | grep 'methodology_hints' | grep 'phase_compositions' | grep -c 'required_when')"
N_ANY="$(tr '\036\n' '\n ' < "${JQLOG}" | grep -c 'methodology_hints\|phase_compositions\|required_when')"
N_PARTIAL=$(( N_ANY - N_GROUPED ))
N_DRIVER="$(tr '\036\n' '\n ' < "${JQLOG}" | grep 'phase_compositions' | grep -c '\.driver')"
if [ "${N_ALL}" -gt 1 ]; then
    _record_pass "C1 setup: the jq shim recorded the hook's calls (${N_ALL})"
else
    _record_fail "C1 setup: the jq shim recorded the hook's calls" "recorded ${N_ALL}"
fi
assert_contains "C1 setup: the hook routed the prompt" "Skill(test:zz-marker-skill)" "${OUT1}"
assert_equals "C1: the registry cache file is opened by exactly one jq call" "1" "${N_CACHE}"
assert_equals "C1: one jq call extracts hints, compositions and required_when" "1" "${N_GROUPED}"
assert_equals "C1: no driver lookup fires when a process skill was selected" "0" "${N_DRIVER}"
assert_equals "C1: no partial section reader on this prompt" "0" "${N_PARTIAL}"
assert_equals "C1: no separate 'jq empty' validation call" "0" "${N_EMPTY}"

# ---------------------------------------------------------------------------
# C2: fault isolation. A broken plugin list breaks the hint and composition
# sections; the skills section, extracted from the same call, must survive, and
# the cache must not be abandoned for the fallback registry.
# ---------------------------------------------------------------------------
BROKEN="${TEST_TMPDIR}/broken-plugins.json"
"${REAL_JQ}" '.plugins = "broken"' "${FULL}" > "${BROKEN}"
OUT2="$(run_hook "${BROKEN}" "debug the flaky login test zzmarker")"
assert_contains "C2: skills still route when the plugin list is malformed" \
    "Skill(test:zz-marker-skill)" "${OUT2}"
assert_contains "C2: the process skill is still selected" \
    "Skill(superpowers:systematic-debugging)" "${OUT2}"
# A malformed skill AFTER the marker ends the skills section there; the skills already
# emitted (the marker among them) must survive, as they did with a separate call.
BADSKILL="${TEST_TMPDIR}/bad-skill.json"
"${REAL_JQ}" '.skills += [{name: "zz-bad", role: "domain", available: true, enabled: true,
  triggers: ["zzbad"], required_when: 42}]' "${FULL}" > "${BADSKILL}"
OUT2B="$(run_hook "${BADSKILL}" "debug the flaky login test zzmarker")"
assert_contains "C2: skills emitted before a malformed skill still route" \
    "Skill(test:zz-marker-skill)" "${OUT2B}"

# ---------------------------------------------------------------------------
# C3: an unparseable cache falls back to the fallback registry, exactly like a
# missing one. The shipped fallback marks no skill available, so its output is
# empty and indistinguishable from a crash; this cell therefore runs the hook with
# a plugin root whose fallback registry is FULL (marker skill included). Everything
# else in that root is a symlink to this checkout, so the hook's libs still load.
# ---------------------------------------------------------------------------
FAKE_ROOT="${TEST_TMPDIR}/plugin-root"
mkdir -p "${FAKE_ROOT}/config"
for _entry in "${PROJECT_ROOT}"/* "${PROJECT_ROOT}"/.claude-plugin; do
    [ "${_entry##*/}" = "config" ] && continue
    ln -s "${_entry}" "${FAKE_ROOT}/${_entry##*/}"
done
cp -R "${PROJECT_ROOT}"/config/* "${FAKE_ROOT}/config/"
cp "${FULL}" "${FAKE_ROOT}/config/fallback-registry.json"
BAD="${TEST_TMPDIR}/bad.json"
printf '{"skills": [ not json' > "${BAD}"
OUT3A="$(run_hook "${BAD}" "debug the flaky login test zzmarker" CLAUDE_PLUGIN_ROOT="${FAKE_ROOT}")"
OUT3B="$(run_hook - "debug the flaky login test zzmarker" CLAUDE_PLUGIN_ROOT="${FAKE_ROOT}")"
assert_contains "C3 setup: a missing cache routes through the fallback registry" \
    "Skill(test:zz-marker-skill)" "${OUT3B}"
assert_contains "C3: an unparseable cache routes through the fallback registry" \
    "Skill(test:zz-marker-skill)" "${OUT3A}"
assert_equals "C3: an unparseable cache is treated exactly like a missing cache" "${OUT3B}" "${OUT3A}"
# Control: when the fallback is unparseable too, the no-registry branch answers.
cp "${BAD}" "${FAKE_ROOT}/config/fallback-registry.json"
OUT3C="$(run_hook "${BAD}" "debug the flaky login test zzmarker" CLAUDE_PLUGIN_ROOT="${FAKE_ROOT}")"
assert_contains "C3 control: with both unparseable, the no-registry checkpoint is emitted" \
    "phase checkpoint only" "${OUT3C}"

# ---------------------------------------------------------------------------
# C4 + C5: phase filtering, and multi-line composition values. Each phase gets a
# hint whose text spans lines; the continuation line is itself shaped like a hint,
# which the composition reader has always turned into its own hint.
# ---------------------------------------------------------------------------
# The FIRST phase in the registry also gets a malformed parallel entry: the old call
# only ever evaluated one phase, so a broken phase must not take later phases with it.
ML="${TEST_TMPDIR}/multiline.json"
"${REAL_JQ}" '
  .phase_compositions |= with_entries(
    .value.hints = ((.value.hints // []) + [{text: ("zzfirst-" + .key + "\nHINT:zzcont-" + .key)}]))
  | (.phase_compositions | keys_unsorted[0]) as $first
  | .phase_compositions[$first].parallel = ["not-an-object"]
' "${FULL}" > "${ML}"
FIRST_PHASE="$("${REAL_JQ}" -r '.phase_compositions | keys_unsorted[0]' "${ML}")"
if [ "${FIRST_PHASE}" != "REVIEW" ]; then
    _record_pass "C4 setup: the broken phase (${FIRST_PHASE}) precedes REVIEW"
else
    _record_fail "C4 setup: the broken phase precedes REVIEW" "REVIEW is the first phase"
fi
OUT4="$(run_hook "${ML}" "review the PR diff for bugs")"
assert_contains "C4 setup: the prompt landed in the REVIEW phase" "Phase: [REVIEW]" "${OUT4}"
assert_contains "C4: the REVIEW composition hint is rendered despite a broken earlier phase" \
    "zzfirst-REVIEW" "${OUT4}"
# The required_when pairs come from the same call (section 3).
OUT4R="$(run_hook "${ML}" "review the PR diff for bugs zzrequired")"
assert_contains "C4: required_when text is rendered for a condition-gated skill" \
    "INVOKE WHEN: zzrw-condition" "${OUT4R}"
assert_not_contains "C4: another phase's composition hint is not rendered" "zzfirst-DEBUG" "${OUT4}"
assert_not_contains "C4: no other phase leaks in (SHIP)" "zzfirst-SHIP" "${OUT4}"
assert_contains "C5: a continuation line stays with its phase" "zzcont-REVIEW" "${OUT4}"
assert_not_contains "C5: another phase's continuation line does not leak" "zzcont-DEBUG" "${OUT4}"

# ---------------------------------------------------------------------------
# C6: documents are isolated. The old calls each ran jq over the file, and jq's CLI
# reports a runtime error and continues with the NEXT document, so a non-object
# document before the real registry cost nothing. Every section must still come from
# the second document: skills, methodology hints and the current phase's compositions.
# ---------------------------------------------------------------------------
DOC2="${TEST_TMPDIR}/doc2.json"
"${REAL_JQ}" -c '
  .methodology_hints = ((.methodology_hints // []) + [{hint: "zz-doc2-hint", triggers: ["zzmarker"]}])
  | .phase_compositions.DEBUG.hints = ((.phase_compositions.DEBUG.hints // []) + [{text: "zz-doc2-comp"}])
' "${FULL}" > "${DOC2}"
for _lead in '[]' '"bad"' 'null' '42'; do
    CAT="${TEST_TMPDIR}/concat.json"
    { printf '%s\n' "${_lead}"; cat "${DOC2}"; } > "${CAT}"
    OUT6="$(run_hook "${CAT}" "debug the flaky login test zzmarker")"
    assert_contains "C6: after a leading ${_lead} document, skills still route" \
        "Skill(test:zz-marker-skill)" "${OUT6}"
    assert_contains "C6: after a leading ${_lead} document, methodology hints still render" \
        "zz-doc2-hint" "${OUT6}"
    assert_contains "C6: after a leading ${_lead} document, compositions still render" \
        "zz-doc2-comp" "${OUT6}"
    OUT6R="$(run_hook "${CAT}" "review the PR diff for bugs zzrequired")"
    assert_contains "C6: after a leading ${_lead} document, required_when still renders" \
        "INVOKE WHEN: zzrw-condition" "${OUT6R}"
done

# ---------------------------------------------------------------------------
# C7: an RS must not shift the sections, whether it sits in rendered text or in a
# phase key. The two are separate registries so neither can trigger the fallback on
# the other's behalf.
# ---------------------------------------------------------------------------
RSTEXT="${TEST_TMPDIR}/rs-text.json"
"${REAL_JQ}" '
  ([30] | implode) as $rs
  | .phase_compositions.REVIEW.hints = ((.phase_compositions.REVIEW.hints // [])
        + [{text: ("zzbefore" + $rs + "zzafter")}])
' "${FULL}" > "${RSTEXT}"
OUT7="$(run_hook "${RSTEXT}" "review the PR diff for bugs")"
RS_NEEDLE="zzbefore$(printf '%s' '\')u001ezzafter"
assert_contains "C7: text containing RS is rendered whole" "${RS_NEEDLE}" "${OUT7}"
assert_contains "C7: REVIEW composition lines survive RS in the text" "PARALLEL:" "${OUT7}"

RSKEY="${TEST_TMPDIR}/rs-key.json"
"${REAL_JQ}" '
  ([30] | implode) as $rs
  | .phase_compositions = ({("RE" + $rs): {hints: [{text: "zzrskey"}]}} + .phase_compositions)
  | .phase_compositions.REVIEW.hints = ((.phase_compositions.REVIEW.hints // []) + [{text: "zz-after-rs-key"}])
' "${FULL}" > "${RSKEY}"
OUT7B="$(run_hook "${RSKEY}" "review the PR diff for bugs")"
assert_contains "C7: an RS-bearing phase key placed first does not cost REVIEW" \
    "zz-after-rs-key" "${OUT7B}"
assert_not_contains "C7: the RS-bearing phase is not rendered" "zzrskey" "${OUT7B}"

# RS in the skills section (an invoke string) and in the hints section (a methodology
# hint) must trigger the fallback too, not only RS in compositions.
BSL="$(printf '%s' '\')"
RSSKILL="${TEST_TMPDIR}/rs-skill.json"
"${REAL_JQ}" '([30] | implode) as $rs
  | .skills |= map(if .name == "zz-marker-skill"
                   then .invoke = ("Skill(test:zz-rs" + $rs + "marker)") else . end)' \
    "${FULL}" > "${RSSKILL}"
OUT7C="$(run_hook "${RSSKILL}" "debug the flaky login test zzmarker")"
assert_contains "C7: an invoke containing RS is rendered whole" \
    "zz-rs${BSL}u001emarker)" "${OUT7C}"
assert_contains "C7: RS in the skills section does not cost the process skill" \
    "Skill(superpowers:systematic-debugging)" "${OUT7C}"
OUT7CR="$(run_hook "${RSSKILL}" "review the PR diff for bugs zzrequired")"
assert_contains "C7: on the RS fallback path, required_when still renders" \
    "INVOKE WHEN: zzrw-condition" "${OUT7CR}"
assert_contains "C7: on the RS fallback path, compositions still render" \
    "PARALLEL:" "${OUT7CR}"

RSHINT="${TEST_TMPDIR}/rs-hint.json"
"${REAL_JQ}" '([30] | implode) as $rs
  | .methodology_hints = ((.methodology_hints // []) + [{hint: ("zz-hint" + $rs + "tail"), triggers: ["zzmarker"]}])' \
    "${FULL}" > "${RSHINT}"
OUT7D="$(run_hook "${RSHINT}" "debug the flaky login test zzmarker")"
assert_contains "C7: a methodology hint containing RS is rendered whole" \
    "zz-hint${BSL}u001etail" "${OUT7D}"
assert_contains "C7: RS in the hints section does not cost the skills" \
    "Skill(test:zz-marker-skill)" "${OUT7D}"

# RS only in a DISABLED skill's required_when: the required_when section selects every
# skill that has one, the skills section only enabled ones, so only the RS check over
# section 3 can see this. The DEBUG compositions must still render. The DEBUG hint is a
# fixture: the shipped phase compositions carry none (openspec/changes/registered-hint-cut).
RSRW="${TEST_TMPDIR}/rs-rw.json"
"${REAL_JQ}" '([30] | implode) as $rs
  | .skills |= map(if .name == "deploy-gate"
                   then .enabled = false | .required_when = ("x" + $rs + "y") else . end)
  | .phase_compositions.DEBUG.hints = ((.phase_compositions.DEBUG.hints // []) + [{text: "zz-rsrw-debug-hint"}])' \
    "${FULL}" > "${RSRW}"
OUT7F="$(run_hook "${RSRW}" "debug the flaky login test")"
assert_contains "C7 setup: the prompt still routes to the DEBUG process skill" \
    "Skill(superpowers:systematic-debugging)" "${OUT7F}"
assert_contains "C7: RS only in a disabled skill's required_when keeps the DEBUG compositions" \
    "[unified-context-stack]" "${OUT7F}"
assert_contains "C7: RS only in a disabled skill's required_when keeps the DEBUG hints" \
    "zz-rsrw-debug-hint" "${OUT7F}"

# RS as the FIRST character of an emitted value: the check must test for presence, not
# for a positive position.
RSFIRST="${TEST_TMPDIR}/rs-first.json"
"${REAL_JQ}" '([30] | implode) as $rs
  | .methodology_hints = ((.methodology_hints // []) + [{skill: ($rs + "s"), hint: "zz-rs-first", triggers: ["review"]}])' \
    "${FULL}" > "${RSFIRST}"
OUT7G="$(run_hook "${RSFIRST}" "review the PR diff for bugs zzrequired")"
assert_contains "C7: RS leading a value keeps required_when rendering" "INVOKE WHEN: zzrw-condition" "${OUT7G}"
assert_contains "C7: RS leading a value keeps the REVIEW compositions" "SEQUENCE:" "${OUT7G}"

# A NUL before the RS: the `contains` of jq 1.5 and 1.6 stops at NUL and would miss the
# RS. This cell can only fail on such a jq; on jq >= 1.7 it passes with either detector.
RSNUL="${TEST_TMPDIR}/rs-nul.json"
"${REAL_JQ}" '([30] | implode) as $rs | ([0] | implode) as $nul
  | .phase_compositions.REVIEW.hints = ((.phase_compositions.REVIEW.hints // [])
        + [{text: ("zznul" + $nul + $rs + "zzafter")}, {text: "zz-later-hint"}])' \
    "${FULL}" > "${RSNUL}"
OUT7E="$(run_hook "${RSNUL}" "review the PR diff for bugs")"
assert_contains "C7: a hint after NUL+RS text still renders" "zz-later-hint" "${OUT7E}"

# ---------------------------------------------------------------------------
# C8: a phase key containing a newline, a US or a NUL cannot forge another phase's
# lines. The old exact-key lookup could never select such a key; bash drops NUL, so
# REVIEW<NUL> would otherwise read as REVIEW. Each key is placed FIRST.
# ---------------------------------------------------------------------------
BADKEYS="${TEST_TMPDIR}/badkeys.json"
"${REAL_JQ}" '
  ([31] | implode) as $us | ([0] | implode) as $nul
  | .phase_compositions = ({
        "OTHER\nREVIEW": {hints: [{text: "zzleak-nl"}]},
        ("REVIEW" + $us + "HINT:zzleak-us"): {hints: [{text: "zzleak-us2"}]},
        ("REVIEW" + $nul): {hints: [{text: "zzleak-nul"}]}
      } + .phase_compositions)
' "${FULL}" > "${BADKEYS}"
OUT8="$(run_hook "${BADKEYS}" "review the PR diff for bugs")"
assert_contains "C8 setup: the prompt landed in the REVIEW phase" "Phase: [REVIEW]" "${OUT8}"
assert_not_contains "C8: a newline-bearing phase key does not leak into REVIEW" "zzleak-nl" "${OUT8}"
assert_not_contains "C8: a US-bearing phase key does not leak into REVIEW" "zzleak-us" "${OUT8}"
assert_not_contains "C8: a NUL-bearing phase key does not leak into REVIEW" "zzleak-nul" "${OUT8}"
assert_contains "C8: the real REVIEW compositions still render" "PARALLEL:" "${OUT8}"

# ---------------------------------------------------------------------------
# C9: methodology hints come from the same call (section 2) and still render.
# ---------------------------------------------------------------------------
HINTREG="${TEST_TMPDIR}/hint.json"
"${REAL_JQ}" '.methodology_hints = ((.methodology_hints // []) + [{hint: "zz-method-hint", triggers: ["zzmarker"]}])' \
    "${FULL}" > "${HINTREG}"
OUT9="$(run_hook "${HINTREG}" "debug the flaky login test zzmarker")"
assert_contains "C9: a matching methodology hint is rendered" "zz-method-hint" "${OUT9}"

# ---------------------------------------------------------------------------
# C10: the SKILL_EXPLAIN trace still scores skills read from the single call.
# ---------------------------------------------------------------------------
H10="$(mktemp -d "${TEST_TMPDIR}/run.XXXXXX")"
mkdir -p "${H10}/.claude"
cp "${FULL}" "${H10}/.claude/.skill-registry-cache.json"
TRACE10="$("${REAL_JQ}" -nc --arg p "debug the flaky login test zzmarker" --arg t "${H10}/.claude/a.jsonl" \
    '{prompt:$p,transcript_path:$t}' \
  | env HOME="${H10}" CLAUDE_PLUGIN_ROOT="${PROJECT_ROOT}" SKILL_PROJECT_ROOT="${TEST_TMPDIR}" \
        SKILL_EXPLAIN=1 /bin/bash "${HOOK}" 2>&1 >/dev/null)"
assert_contains "C10: the trace scores the marker skill" "zz-marker-skill: trigger=(zzmarker)" "${TRACE10}"
assert_contains "C10: the trace reports the selection result" "Result: " "${TRACE10}"
assert_contains "C10: the trace lists the hint and composition phase" "phase=DEBUG" "${TRACE10}"

# The composition state the hook writes for a chain-starting prompt still names the chain.
H10B="$(mktemp -d "${TEST_TMPDIR}/run.XXXXXX")"
mkdir -p "${H10B}/.claude"
cp "${FULL}" "${H10B}/.claude/.skill-registry-cache.json"
"${REAL_JQ}" -nc --arg p "review the PR diff for bugs" --arg t "${H10B}/.claude/a.jsonl" \
    '{prompt:$p,transcript_path:$t}' \
  | env HOME="${H10B}" CLAUDE_PLUGIN_ROOT="${PROJECT_ROOT}" SKILL_PROJECT_ROOT="${TEST_TMPDIR}" \
        /bin/bash "${HOOK}" >/dev/null 2>&1
STATE10="$(cat "${H10B}"/.claude/.skill-composition-state-* 2>/dev/null)"
assert_contains "C10: composition state is written with the chain" \
    "requesting-code-review" "${STATE10}"

teardown_test_env
print_summary

#!/usr/bin/env bash
# test-readme-diagrams.sh — the README diagrams must stay pinned to the code they draw.
#
# docs/diagrams/ holds two Archify candidates (the editable source) and their
# exported light/dark SVGs. A diagram is a second copy of claims the code makes,
# so it drifts silently when a hook is renamed or a push-gate leg is added. This
# test checks what can be checked without re-rendering:
#   1. every source a candidate cites exists, and its cited lines are in range;
#   2. every top-level hook a candidate cites is still registered in hooks.json;
#   3. push-gate deny labels, BOTH directions: every label the diagram names
#      exists in the guard, and every label the guard emits is in the diagram
#      (a new leg must be drawn, or allowlisted below with a reason);
#   4. README <-> docs/diagrams SVGs, BOTH directions, light/dark paired.
# It cannot see a changed MEANING at an unchanged path; the candidates pin a
# revision, and `archify finalize --repo-root .` re-verifies every line range
# when the diagrams are regenerated (see docs/diagrams/README.md).
set -u
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
. "${SCRIPT_DIR}/test-helpers.sh"
echo "=== test-readme-diagrams.sh ==="

DIAGRAMS="${PROJECT_ROOT}/docs/diagrams"
CAND_A="${DIAGRAMS}/how-it-works.architecture.json"
CAND_B="${DIAGRAMS}/push-gate.workflow.json"
GUARD="${PROJECT_ROOT}/hooks/openspec-guard.sh"
HOOKS_JSON="${PROJECT_ROOT}/hooks/hooks.json"
README="${PROJECT_ROOT}/README.md"

# Deny labels the guard emits that the diagram deliberately does not draw.
# phase-enforcement: the DESIGN/PLAN leg only warns by default (docs/enforcement-map.md).
DENY_NOT_DRAWN=" phase-enforcement "

# _candidate_problems <candidate.json> — prints one line per problem; empty = clean.
# Covers checks 1 and 2. Every source of every node/component is examined.
_candidate_problems() {
    local cand="$1" path line end n
    jq -r '[(.components // .nodes)[] | .sources[]? | [.path, (.line // ""), (.end_line // .line // "")] | join("\t")] | .[]' \
        "${cand}" 2>/dev/null > "${TEST_TMP}/srcs" || { echo "unparseable candidate: ${cand}"; return; }
    [ -s "${TEST_TMP}/srcs" ] || { echo "no sources cited in ${cand}"; return; }
    while IFS="$(printf '\t')" read -r path line end; do
        [ -z "${path}" ] && continue
        if [ ! -e "${PROJECT_ROOT}/${path}" ]; then
            echo "cited path does not exist: ${path}"
            continue
        fi
        if [ -n "${end}" ] && [ -f "${PROJECT_ROOT}/${path}" ]; then
            n="$(wc -l < "${PROJECT_ROOT}/${path}" | tr -d ' ')"
            [ "${end}" -le "${n}" ] 2>/dev/null || echo "cited lines ${line}-${end} past end of ${path} (${n} lines)"
        fi
        case "${path}" in
            hooks/lib/*) ;;
            hooks/*.sh)
                grep -qF "/hooks/$(basename "${path}")" "${HOOKS_JSON}" 2>/dev/null \
                    || echo "cited hook is not registered in hooks/hooks.json: ${path}" ;;
        esac
    done < "${TEST_TMP}/srcs"
}

TEST_TMP="$(mktemp -d "${TMPDIR:-/tmp}/acs-test.XXXXXXXX")"
trap 'rm -rf "${TEST_TMP}"' EXIT

# --- Checks 1+2: both candidates --------------------------------------------
for cand in "${CAND_A}" "${CAND_B}"; do
    name="$(basename "${cand}")"
    assert_file_exists "${name} exists" "${cand}"
    nsrc="$(jq '[(.components // .nodes)[] | .sources[]?] | length' "${cand}" 2>/dev/null || echo 0)"
    # Floor: both candidates cite well over 10 ranges; fewer means the query broke.
    if [ "${nsrc}" -ge 10 ] 2>/dev/null; then
        _record_pass "${name} cites ${nsrc} source ranges (>= 10)"
    else
        _record_fail "${name} source population implausible (${nsrc})" "The jq query or the candidate shape changed."
    fi
    problems="$(_candidate_problems "${cand}")"
    if [ -z "${problems}" ]; then
        _record_pass "${name}: every cited source exists, is in range, and every cited hook is registered"
    else
        _record_fail "${name}: stale citations" "${problems}"
    fi
done

# Red control: the checker must catch an unregistered hook and a missing file.
jq '.components[0].sources += [{"path":"hooks/no-such-hook.sh","line":1,"end_line":1},{"path":"hooks/session-start-hook.sh","line":1,"end_line":999999}]' \
    "${CAND_A}" > "${TEST_TMP}/mutant.json" 2>/dev/null
mutant="$(_candidate_problems "${TEST_TMP}/mutant.json")"
case "${mutant}" in
    *"does not exist: hooks/no-such-hook.sh"*"past end of hooks/session-start-hook.sh"*)
        _record_pass "red control: checker reports a missing path and an out-of-range citation" ;;
    *) _record_fail "red control: checker missed an injected stale citation" "got: ${mutant:-<nothing>}" ;;
esac

# --- Check 3: deny labels, both directions -----------------------------------
drawn="$(jq -r '[.nodes[].explanation? // empty | scan("deny:[a-z-]+")] | unique | .[]' "${CAND_B}" 2>/dev/null | sed 's/^deny://')"
emitted="$(grep -oE '_DECISION="deny:[a-z-]+"' "${GUARD}" 2>/dev/null | sed 's/.*deny://; s/"$//' | sort -u)"
n_drawn="$(printf '%s\n' "${drawn}" | grep -c .)"
n_emitted="$(printf '%s\n' "${emitted}" | grep -c .)"
if [ "${n_drawn}" -ge 5 ] && [ "${n_emitted}" -ge 6 ]; then
    _record_pass "deny-label populations are sane (drawn ${n_drawn} >= 5, emitted ${n_emitted} >= 6)"
else
    _record_fail "deny-label population implausible (drawn ${n_drawn}, emitted ${n_emitted})" "A query broke."
fi
bad=0
while IFS= read -r label; do
    [ -z "${label}" ] && continue
    printf '%s\n' "${emitted}" | grep -qxF "${label}" || {
        _record_fail "diagram names a deny label the guard no longer emits: ${label}" "Update docs/diagrams/push-gate.workflow.json."
        bad=$((bad + 1)); }
done <<EOF
${drawn}
EOF
[ "${bad}" -eq 0 ] && _record_pass "every deny label in the diagram is emitted by the guard"
bad=0
while IFS= read -r label; do
    [ -z "${label}" ] && continue
    case "${DENY_NOT_DRAWN}" in *" ${label} "*) continue ;; esac
    printf '%s\n' "${drawn}" | grep -qxF "${label}" || {
        _record_fail "guard emits a deny label the diagram does not draw: ${label}" \
            "Draw the new leg in docs/diagrams/push-gate.workflow.json and regenerate, or add it to DENY_NOT_DRAWN with a reason."
        bad=$((bad + 1)); }
done <<EOF
${emitted}
EOF
[ "${bad}" -eq 0 ] && _record_pass "every deny label the guard emits is drawn (or allowlisted)"

# --- Check 3b: visible wording must not overstate or misstate a check --------
# Only label, sublabel and tag reach the exported SVG (explanation does not).
# global-failclosed denies when EITHER record is missing (openspec-guard.sh,
# `_g_review = false || _g_verify = false`), so the node must say both are needed;
# verify-hardening runs only inside an active workflow that includes verification
# (`-f _COMP_STATE` and `_verif_in_chain`), so the node must say so.
_visible() { jq -r --arg id "$1" '.nodes[] | select(.id == $id) | [.label, .sublabel, .tag] | map(select(. != null)) | join(" ")' "${CAND_B}" 2>/dev/null; }
case "$(_visible missing)" in
    *both*) _record_pass "fail-closed node says both records are needed" ;;
    *) _record_fail "fail-closed node does not say both records are needed" "visible text: $(_visible missing)" ;;
esac
case "$(_visible failing)" in
    *workflow*) _record_pass "verify-hardening node is scoped to a workflow" ;;
    *) _record_fail "verify-hardening node overstates its scope (runs only in a workflow)" "visible text: $(_visible failing)" ;;
esac
grep -q '_verif_in_chain}" = "true" \]' "${GUARD}" 2>/dev/null \
    && _record_pass "guard still scopes verify-hardening to the workflow (premise of the check above)" \
    || _record_fail "guard no longer scopes verify-hardening by _verif_in_chain" "Re-read the leg and update the failing node's wording."

# --- Check 4: README <-> SVGs, both directions --------------------------------
refs="$(grep -oE 'docs/diagrams/[a-z0-9-]+\.svg' "${README}" 2>/dev/null | sort -u)"
files="$(cd "${DIAGRAMS}" 2>/dev/null && ls -1 *.svg 2>/dev/null | sed 's|^|docs/diagrams/|' | sort -u)"
n_refs="$(printf '%s\n' "${refs}" | grep -c .)"
if [ "${n_refs}" -ge 4 ]; then
    _record_pass "README references ${n_refs} diagram SVGs (>= 4)"
else
    _record_fail "README references ${n_refs} diagram SVGs, expected >= 4" "Embed both diagrams, light and dark."
fi
bad=0
while IFS= read -r ref; do
    [ -z "${ref}" ] && continue
    [ -f "${PROJECT_ROOT}/${ref}" ] || { _record_fail "README references a missing SVG: ${ref}" ""; bad=$((bad + 1)); }
    case "${ref}" in
        *-light.svg) grep -qxF "${ref%-light.svg}-dark.svg" <<EOR || { _record_fail "no dark pair referenced for ${ref}" ""; bad=$((bad + 1)); }
${refs}
EOR
        ;;
    esac
done <<EOF
${refs}
EOF
[ "${bad}" -eq 0 ] && _record_pass "every README diagram reference exists, light paired with dark"
bad=0
while IFS= read -r f; do
    [ -z "${f}" ] && continue
    printf '%s\n' "${refs}" | grep -qxF "${f}" || { _record_fail "orphan SVG not referenced by README: ${f}" ""; bad=$((bad + 1)); }
done <<EOF
${files}
EOF
[ "${bad}" -eq 0 ] && _record_pass "every SVG in docs/diagrams is referenced by README"

print_summary
exit $?

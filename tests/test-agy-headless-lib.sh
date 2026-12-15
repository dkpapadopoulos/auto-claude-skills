#!/usr/bin/env bash
# test-agy-headless-lib.sh — the shared agy lib: lock-down settings, stream-json wrapping,
# line-tolerant parsing and the tool audit. Inputs are the REAL captures under
# openspec/changes/archive/2026-12-15-consult-gemini-provider/captures/ (a variant derived by jq is fine;
# a hand-written event shape is not).
set -u
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
. "${SCRIPT_DIR}/test-helpers.sh"
echo "=== test-agy-headless-lib.sh ==="

LIB="${PROJECT_ROOT}/hooks/lib/agy-headless.sh"
CAP="${PROJECT_ROOT}/openspec/changes/archive/2026-12-15-consult-gemini-provider/captures"
assert_file_exists "agy-headless.sh exists" "${LIB}"
# shellcheck source=/dev/null
. "${LIB}" 2>/dev/null || true

T="$(mktemp -d "${TMPDIR:-/tmp}/agy-lib.XXXXXX")"
trap 'rm -rf "${T}"' EXIT

SUCCESS="${CAP}/success-text-answer.ndjson"
DENIALS="${CAP}/lockdown-denials-write-command-outside-read.ndjson"
SEARCH="${CAP}/search-web-not-deniable.ndjson"
# The consult allowlist (final review I4): only search_web; the workspace is empty, so no
# legitimate consult needs a read tool.
READONLY="search_web"

# --- settings ---
WANT='{"agentMode":"","toolPermission":"strict","allowNonWorkspaceAccess":false,"permissions":{"deny":["write_file(*)","command(*)","read_url(*)","mcp(*)"]}}'
assert_equals "settings are the exact lock-down" "$(printf '%s' "${WANT}" | jq -S .)" "$(agy_lockdown_settings 2>/dev/null | jq -S . 2>/dev/null)"
assert_equals "settings are one line" "1" "$(agy_lockdown_settings 2>/dev/null | wc -l | tr -d ' ')"

# --- wrap: a hostile 60 KB package ---
PKG="${T}/pkg.txt"
{
    printf 'Destination: Gemini (Google)\n\n'
    i=0
    while [ "${i}" -lt 600 ]; do
        printf 'line %d "quoted" back\\slash\ttab caf\xc3\xa9 \xe2\x9c\x93 {"k":"v"}\r\n\n' "${i}"
        printf 'padding padding padding padding padding padding padding padding\n'
        i=$((i + 1))
    done
} > "${PKG}"
assert_equals "hostile package is at least 60 KB" "yes" "$([ "$(wc -c < "${PKG}")" -ge 60000 ] && echo yes || echo no)"
WRAPPED="${T}/wrapped.json"
agy_wrap_message < "${PKG}" > "${WRAPPED}" 2>/dev/null
assert_equals "wrap output is exactly one line" "1" "$(wc -l < "${WRAPPED}" | tr -d ' ')"
assert_equals "wrap event is user" "user" "$(jq -r .event "${WRAPPED}" 2>/dev/null)"
# Command substitution strips trailing newlines on both sides; printf writes the rest verbatim.
printf '%s' "$(jq -r .message.content "${WRAPPED}" 2>/dev/null)" > "${T}/got.txt"
printf '%s' "$(cat "${PKG}")" > "${T}/want.txt"
cmp -s "${T}/got.txt" "${T}/want.txt" && r=yes || r=no
assert_equals "wrap round-trips a hostile package" "yes" "${r}"

# --- id and result ---
WANT_ID="$(head -n 1 "${SUCCESS}" | jq -r .conversation_id)"
assert_not_empty "capture init carries a conversation id" "${WANT_ID}"
assert_equals "conversation id from capture" "${WANT_ID}" "$(agy_conversation_id "${SUCCESS}" 2>/dev/null)"
assert_equals "event_field reads a nested path" "SUCCESS" "$(agy_event_field "${SUCCESS}" result '.result.status' 2>/dev/null)"
assert_equals "event_field is empty when no event matches" "" "$(agy_event_field "${SUCCESS}" nosuch '.x' 2>/dev/null)"
assert_equals "event_field on a missing file is empty" "" "$(agy_event_field "${T}/none" init '.conversation_id' 2>/dev/null)"
agy_result_ok "${SUCCESS}" 2>/dev/null && r=yes || r=no
assert_equals "result ok on success capture" "yes" "${r}"
agy_result_ok "${DENIALS}" 2>/dev/null && r=yes || r=no
assert_equals "result not ok on denials capture with empty response" "no" "${r}"
agy_result_ok "${T}/none" 2>/dev/null && r=yes || r=no
assert_equals "result not ok on a missing file" "no" "${r}"
jq -c 'if .event=="result" then .result.status="ERROR" else . end' "${SUCCESS}" > "${T}/err.ndjson"
agy_result_ok "${T}/err.ndjson" 2>/dev/null && r=yes || r=no
assert_equals "result not ok when status is not SUCCESS" "no" "${r}"

# --- parser skips non-JSON lines ---
{ echo 'Updating agy...'; cat "${SUCCESS}"; echo '[agy] notice: a new version is available'; echo '123'; } > "${T}/noisy.ndjson"
assert_equals "parser skips non-JSON lines: id unchanged" "${WANT_ID}" "$(agy_conversation_id "${T}/noisy.ndjson" 2>/dev/null)"
agy_result_ok "${T}/noisy.ndjson" 2>/dev/null && r=yes || r=no
assert_equals "parser skips non-JSON lines: result ok unchanged" "yes" "${r}"

# --- audit ---
# What the capture shows: step 5 is a run_command that reached DONE and step 6 a search_web
# that reached DONE, so the raw denials capture DOES warn about run_command. Derived variant
# below drops those two steps to isolate the denied ones.
out="$(agy_tool_audit "${DENIALS}" ${READONLY} 2>/dev/null)"; rc=$?
assert_contains "audit lists final states per step" "tools called: write_file:ERROR run_command:ERROR read_file:ERROR run_command:DONE search_web:DONE" "${out}"
assert_contains "audit warns on a DONE run_command in the raw capture" "WARNING: lock-down did not hold: run_command" "${out}"
assert_not_contains "audit does not warn on search_web" "did not hold: search_web" "${out}"
assert_equals "audit returns 1 on the raw denials capture" "1" "${rc}"

jq -c 'select(.event != "step_update" or (.step_update.step_index // 0) < 5)' "${DENIALS}" > "${T}/denied-only.ndjson"
out="$(agy_tool_audit "${T}/denied-only.ndjson" ${READONLY} 2>/dev/null)"; rc=$?
assert_contains "audit lists denials" "tools called: write_file:ERROR run_command:ERROR read_file:ERROR" "${out}"
assert_not_contains "audit lists denials, no warning" "WARNING" "${out}"
assert_equals "audit returns 0 with only denials" "0" "${rc}"

jq -c 'if .event=="step_update" and .step_update.tool_name=="write_file" then .step_update.state="DONE" else . end' "${T}/denied-only.ndjson" > "${T}/write-done.ndjson"
out="$(agy_tool_audit "${T}/write-done.ndjson" ${READONLY} 2>/dev/null)"; rc=$?
assert_contains "audit warns on DONE write" "WARNING: lock-down did not hold: write_file" "${out}"
assert_equals "audit returns 1 on DONE write" "1" "${rc}"

# Deny-by-default: only a FINAL state of ERROR clears a non-allowlisted tool.
jq -c 'select(.event != "step_update" or .step_update.tool_name != "write_file" or .step_update.state != "ERROR")' \
    "${T}/denied-only.ndjson" > "${T}/write-active.ndjson"
out="$(agy_tool_audit "${T}/write-active.ndjson" ${READONLY} 2>/dev/null)"; rc=$?
assert_contains "a write left at final ACTIVE is listed" "write_file:ACTIVE" "${out}"
assert_contains "a write left at final ACTIVE warns (turn cut off mid-step)" "WARNING: lock-down did not hold: write_file" "${out}"
assert_equals "a write left at final ACTIVE returns 1" "1" "${rc}"

jq -c 'if .event=="step_update" and .step_update.tool_name=="write_file" and .step_update.state=="ERROR" then .step_update.state="CANCELLED" else . end' \
    "${T}/denied-only.ndjson" > "${T}/write-cancelled.ndjson"
out="$(agy_tool_audit "${T}/write-cancelled.ndjson" ${READONLY} 2>/dev/null)"; rc=$?
assert_contains "an unknown final state is listed" "write_file:CANCELLED" "${out}"
assert_contains "an unknown final state warns" "WARNING: lock-down did not hold: write_file" "${out}"
assert_equals "an unknown final state returns 1" "1" "${rc}"

jq -c 'if .event=="step_update" and .step_update.tool_name=="write_file" and .step_update.state=="ERROR" then .step_update.state="DONE" | .step_update.tool_name=null else . end' \
    "${T}/denied-only.ndjson" > "${T}/write-null-done.ndjson"
out="$(agy_tool_audit "${T}/write-null-done.ndjson" ${READONLY} 2>/dev/null)"; rc=$?
assert_contains "a final state-only update (tool_name null) keeps the step's tool" "write_file:DONE" "${out}"
assert_contains "a final state-only DONE after an ACTIVE write warns for write_file" "WARNING: lock-down did not hold: write_file" "${out}"
assert_equals "a final state-only DONE returns 1" "1" "${rc}"
jq -c 'if .event=="step_update" and .step_update.tool_name=="write_file" and .step_update.state=="ERROR" then .step_update.tool_name=null else . end' \
    "${T}/denied-only.ndjson" > "${T}/write-null-error.ndjson"
out="$(agy_tool_audit "${T}/write-null-error.ndjson" ${READONLY} 2>/dev/null)"; rc=$?
assert_contains "control: a final state-only ERROR keeps the step's tool" "tools called: write_file:ERROR run_command:ERROR read_file:ERROR" "${out}"
assert_equals "control: a final state-only ERROR returns 0" "0" "${rc}"

jq -c 'select(.event != "step_update" or .step_update.tool_name != "search_web" or .step_update.state != "DONE")' \
    "${SEARCH}" > "${T}/search-active.ndjson"
out="$(agy_tool_audit "${T}/search-active.ndjson" ${READONLY} 2>/dev/null)"; rc=$?
assert_contains "an allowlisted tool at final ACTIVE is listed" "tools called: search_web:ACTIVE" "${out}"
assert_not_contains "an allowlisted tool at final ACTIVE does not warn" "WARNING" "${out}"
assert_equals "an allowlisted tool at final ACTIVE returns 0" "0" "${rc}"

# A tool name with whitespace cannot pass as its allowlisted first word.
jq -c 'if .event=="step_update" and .step_update.tool_name=="search_web" then .step_update.tool_name="search_web extra" else . end' \
    "${SEARCH}" > "${T}/search-spaced.ndjson"
out="$(agy_tool_audit "${T}/search-spaced.ndjson" ${READONLY} 2>/dev/null)"; rc=$?
assert_contains "a tool name with whitespace is not its allowlisted first word" "WARNING: lock-down did not hold: search_web_extra" "${out}"
assert_equals "a tool name with whitespace returns 1" "1" "${rc}"

out="$(agy_tool_audit "${SEARCH}" ${READONLY} 2>/dev/null)"; rc=$?
assert_contains "search_web DONE is allowed" "tools called: search_web:DONE" "${out}"
assert_not_contains "search_web DONE raises no warning" "WARNING" "${out}"
assert_equals "search_web DONE returns 0" "0" "${rc}"

jq -c 'if .event=="step_update" and .step_update.tool_name=="read_file" then .step_update.state="DONE" else . end' \
    "${T}/denied-only.ndjson" > "${T}/read-done.ndjson"
out="$(agy_tool_audit "${T}/read-done.ndjson" ${READONLY} 2>/dev/null)"; rc=$?
assert_contains "a completed read_file is outside the consult allowlist and warns" "WARNING: lock-down did not hold: read_file" "${out}"
assert_equals "a completed read_file returns 1" "1" "${rc}"

out="$(agy_tool_audit "${SUCCESS}" ${READONLY} 2>/dev/null)"; rc=$?
assert_equals "audit on a no-tool run" "tools called: none" "${out}"
assert_equals "audit on a no-tool run returns 0" "0" "${rc}"
out="$(agy_tool_audit "${SEARCH}" read_file 2>/dev/null)"; rc=$?
assert_contains "allowlist is a parameter: search_web warns when not allowed" "WARNING: lock-down did not hold: search_web" "${out}"

# --- subagent conversation ids (the image capture's image-generator subagent) ---
IMGCAP="${PROJECT_ROOT}/openspec/changes/archive/2026-12-15-image-generation-skill/captures/locked-down-image-generation.ndjson"
WANT_SUB="$(jq -r 'select(.event=="step_update") | .step_update.subagent_info.subagents[]?.conversation_id // empty' "${IMGCAP}" | head -n 1)"
assert_not_empty "the image capture names a subagent conversation" "${WANT_SUB}"
assert_equals "subagent ids: one id, de-duplicated across ACTIVE and DONE updates" "${WANT_SUB}" "$(agy_subagent_conversation_ids "${IMGCAP}" 2>/dev/null)"
assert_equals "subagent ids: none in a run without subagents" "" "$(agy_subagent_conversation_ids "${SUCCESS}" 2>/dev/null)"
assert_equals "subagent ids: a missing file is empty" "" "$(agy_subagent_conversation_ids "${T}/none" 2>/dev/null)"

# --- forget / ready, with PATH stubs (never an env var choosing the binary) ---
STUB="${T}/stub"; mkdir -p "${STUB}"
cat > "${STUB}/agy" <<'STUBEOF'
#!/bin/bash
echo "$*" >> "${AGY_STUB_LOG}"
case "$1" in
    conversations) pwd > "${AGY_STUB_LOG}.cwd"; printf '%s' "${GIT_DIR:-unset}" > "${AGY_STUB_LOG}.gitdir"
                   [ "${AGY_STUB_FAIL:-0}" = "1" ] && exit 1; exit 0 ;;
    login) [ "${AGY_STUB_SIGNED_OUT:-0}" = "1" ] && exit 1; exit 0 ;;
esac
exit 0
STUBEOF
chmod +x "${STUB}/agy"
export AGY_STUB_LOG="${T}/agy.log"; : > "${AGY_STUB_LOG}"

OLDPATH="${PATH}"
PATH="${STUB}:${OLDPATH}"
# HOME is a temp dir for every forget call: forget now removes brain dirs under HOME.
HOME="${T}/fh0" agy_forget_conversation "conv-123" > "${T}/f.out" 2>&1; rc=$?
assert_equals "forget returns 0 on success" "0" "${rc}"
assert_contains "forget calls clean -y <id>" "conversations clean -y conv-123" "$(cat "${AGY_STUB_LOG}")"
HOME="${T}/fh0" AGY_STUB_FAIL=1 agy_forget_conversation "conv-9" > "${T}/f.out" 2>&1; rc=$?
assert_equals "forget returns 1 on failure" "1" "${rc}"
assert_contains "forget announces the failure" "note: could not delete agy conversation conv-9" "$(cat "${T}/f.out")"

# --- forget also removes brain/<id>/ (final review I2), and the rm is guarded ---
# `conversations clean` leaves ~/.gemini/antigravity-cli/brain/<id>/, whose
# .system_generated/logs/transcript.jsonl holds the full package. HOME is a temp dir here.
FH="${T}/fh"; BR="${FH}/.gemini/antigravity-cli/brain"
mkbrain() { mkdir -p "${BR}/$1/.system_generated/logs" && printf 'FULL PACKAGE' > "${BR}/$1/.system_generated/logs/transcript.jsonl"; }
gone() { [ -e "$1" ] || [ -L "$1" ] && echo present || echo gone; }
mkbrain conv-123; mkbrain conv-keep
mkdir -p "${T}/iso"
: > "${AGY_STUB_LOG}"
HOME="${FH}" GIT_DIR=/nonexistent/.git agy_forget_conversation conv-123 "${T}/iso" > "${T}/f.out" 2>&1; rc=$?
assert_equals "forget with a brain dir returns 0" "0" "${rc}"
assert_equals "forget removes brain/<id>/ (transcript included)" "gone" "$(gone "${BR}/conv-123")"
assert_equals "forget leaves other conversations' brain dirs alone" "present" "$(gone "${BR}/conv-keep/.system_generated/logs/transcript.jsonl")"
assert_equals "forget leaves the brain dir itself" "present" "$(gone "${BR}")"
assert_equals "forget still runs the history clean" "conversations clean -y conv-123" "$(cat "${AGY_STUB_LOG}")"
assert_equals "the clean runs from the given isolated dir" "$(cd "${T}/iso" && pwd -P)" "$(cd "$(cat "${AGY_STUB_LOG}.cwd")" && pwd -P)"
assert_equals "the clean runs without GIT_DIR" "unset" "$(cat "${AGY_STUB_LOG}.gitdir")"
assert_equals "forget prints nothing on success" "" "$(cat "${T}/f.out")"
mkbrain conv-cf
HOME="${FH}" AGY_STUB_FAIL=1 agy_forget_conversation conv-cf > "${T}/f.out" 2>&1; rc=$?
assert_equals "a failed history clean still removes the brain dir" "gone" "$(gone "${BR}/conv-cf")"
assert_equals "a failed history clean still returns 1" "1" "${rc}"
HOME="${FH}" agy_forget_conversation conv-never-made > "${T}/f.out" 2>&1; rc=$?
assert_equals "no brain dir to remove is not a failure" "0" "${rc}"

# agy_forget_brain_dir: the guarded rm alone, for subagent ids (agy's clean fails for them).
mkbrain sub-1
: > "${AGY_STUB_LOG}"
HOME="${FH}" agy_forget_brain_dir sub-1 > "${T}/f.out" 2>&1; rc=$?
assert_equals "forget_brain_dir returns 0" "0" "${rc}"
assert_equals "forget_brain_dir removes brain/<id>/" "gone" "$(gone "${BR}/sub-1")"
assert_equals "forget_brain_dir never calls agy" "" "$(cat "${AGY_STUB_LOG}")"
assert_equals "forget_brain_dir prints nothing on success" "" "$(cat "${T}/f.out")"
HOME="${FH}" agy_forget_brain_dir sub-never > "${T}/f.out" 2>&1; rc=$?
assert_equals "forget_brain_dir with nothing to remove returns 0" "0" "${rc}"
for bad in '' '../victim' '..' '-rf' 'a/b'; do
    HOME="${FH}" agy_forget_brain_dir "${bad}" > "${T}/f.out" 2>&1; rc=$?
    assert_equals "forget_brain_dir invalid id '${bad}': returns 1" "1" "${rc}"
    assert_contains "forget_brain_dir invalid id '${bad}': announced" "not a safe conversation id" "$(cat "${T}/f.out")"
done
mkdir -p "${T}/rel/.gemini/antigravity-cli/brain/sub-r"
(cd "${T}" && HOME="" agy_forget_brain_dir sub-r) > "${T}/f.out" 2>&1; rc=$?
assert_equals "forget_brain_dir empty HOME: returns 1" "1" "${rc}"
(cd "${T}" && HOME="rel" agy_forget_brain_dir sub-r) > "${T}/f.out" 2>&1; rc=$?
assert_equals "forget_brain_dir relative HOME: nothing removed" "present" "$(gone "${T}/rel/.gemini/antigravity-cli/brain/sub-r")"
mkdir -p "${T}/outside2"; printf 'keep' > "${T}/outside2/f"; ln -s "${T}/outside2" "${BR}/sub-link"
HOME="${FH}" agy_forget_brain_dir sub-link > "${T}/f.out" 2>&1; rc=$?
assert_equals "forget_brain_dir symlinked brain/<id>: returns 1" "1" "${rc}"
assert_equals "forget_brain_dir symlinked brain/<id>: target untouched" "keep" "$(cat "${T}/outside2/f" 2>/dev/null)"

# Invalid ids: nothing is removed and agy is not even asked.
mkdir -p "${FH}/.gemini/antigravity-cli/victim"; printf 'v' > "${FH}/.gemini/antigravity-cli/victim/f"
for bad in '' '../victim' '..' '.' '-rf' 'a/b' 'conv keep' '*' 'conv-keep/..' ; do
    : > "${AGY_STUB_LOG}"
    HOME="${FH}" agy_forget_conversation "${bad}" > "${T}/f.out" 2>&1; rc=$?
    assert_equals "invalid id '${bad}': returns 1" "1" "${rc}"
    assert_contains "invalid id '${bad}': announced" "note: could not delete agy conversation" "$(cat "${T}/f.out")"
    assert_equals "invalid id '${bad}': agy not called" "" "$(cat "${AGY_STUB_LOG}")"
done
assert_equals "invalid ids: the brain tree is intact" "present" "$(gone "${BR}/conv-keep/.system_generated/logs/transcript.jsonl")"
assert_equals "invalid ids: nothing outside the brain dir removed" "present" "$(gone "${FH}/.gemini/antigravity-cli/victim/f")"

# Empty or relative HOME: never rm (with HOME="" the path would be /.gemini/…).
mkdir -p "${T}/rel/.gemini/antigravity-cli/brain/conv-r"
(cd "${T}" && HOME="" agy_forget_conversation conv-r) > "${T}/f.out" 2>&1; rc=$?
assert_equals "empty HOME: returns 1" "1" "${rc}"
assert_contains "empty HOME: announced" "HOME is not an absolute path" "$(cat "${T}/f.out")"
(cd "${T}" && HOME="rel" agy_forget_conversation conv-r) > "${T}/f.out" 2>&1; rc=$?
assert_equals "relative HOME: returns 1" "1" "${rc}"
assert_equals "relative HOME: the relative brain dir is not removed" "present" "$(gone "${T}/rel/.gemini/antigravity-cli/brain/conv-r")"

# A brain/<id> that is a symlink, or a file, is never followed or removed.
mkdir -p "${T}/outside"; printf 'keep' > "${T}/outside/f"
ln -s "${T}/outside" "${BR}/conv-link"
HOME="${FH}" agy_forget_conversation conv-link > "${T}/f.out" 2>&1; rc=$?
assert_equals "symlinked brain/<id>: returns 1" "1" "${rc}"
assert_equals "symlinked brain/<id>: target untouched" "keep" "$(cat "${T}/outside/f" 2>/dev/null)"
assert_contains "symlinked brain/<id>: announced" "not a plain directory under the brain directory" "$(cat "${T}/f.out")"
# A symlinked brain dir ITSELF (e.g. ~/.gemini on another volume) still resolves under it.
FH2="${T}/fh2"; mkdir -p "${FH2}/.gemini/antigravity-cli" "${T}/realbrain/conv-sym"
ln -s "${T}/realbrain" "${FH2}/.gemini/antigravity-cli/brain"
HOME="${FH2}" agy_forget_conversation conv-sym > "${T}/f.out" 2>&1; rc=$?
assert_equals "brain dir reached through a symlinked parent: removed" "gone" "$(gone "${T}/realbrain/conv-sym")"
assert_equals "brain dir reached through a symlinked parent: returns 0" "0" "${rc}"

agy_ready </dev/null; rc=$?
assert_equals "ready returns 0 when signed in" "0" "${rc}"
AGY_STUB_SIGNED_OUT=1 agy_ready </dev/null; rc=$?
assert_equals "ready returns 11 when signed out" "11" "${rc}"
mkdir -p "${T}/empty-path"; PATH="${T}/empty-path"
agy_ready </dev/null; rc=$?
PATH="${OLDPATH}"
assert_equals "ready returns 13 when agy is missing" "13" "${rc}"

print_summary

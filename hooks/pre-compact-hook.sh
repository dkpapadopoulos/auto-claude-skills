#!/bin/bash
# pre-compact-hook.sh — log compaction, arm the recovery marker, then
# checkpoint/prune via cozempic (optional dependency).
# Runs on both auto and manual compaction. Fail-open: errors exit 0.
#
# Called by Claude Code PreCompact hook. stdin receives JSON with:
#   session_id, transcript_path, trigger ("auto"|"manual"), cwd
#
# ORDER MATTERS: logging + marker MUST precede the cozempic dependency
# check — auto-compaction recovery rides the marker (prompt-carrier; see
# openspec/changes/archive/2026-07-16-compact-recovery-prompt-carrier) and must work on
# machines without cozempic.

set -o pipefail

# --- Read hook input ---
INPUT="$(cat)" || INPUT=""
TRANSCRIPT_PATH=""
TRIGGER="unknown"
AGENT_ID=""
if command -v jq >/dev/null 2>&1; then
    # Single jq fork: join transcript_path, trigger and agent_id on \x1f, split in bash.
    _JQ_OUT="$(printf '%s' "$INPUT" | jq -r '[.transcript_path // "", .trigger // "unknown", (.agent_id // "" | tostring)] | join("\u001f")' 2>/dev/null)" || _JQ_OUT=""
    if [ -n "$_JQ_OUT" ]; then
        TRANSCRIPT_PATH="${_JQ_OUT%%$'\x1f'*}"
        _JQ_REST="${_JQ_OUT#*$'\x1f'}"
        TRIGGER="${_JQ_REST%%$'\x1f'*}"
        AGENT_ID="${_JQ_REST#*$'\x1f'}"
        [ "$AGENT_ID" = "$_JQ_REST" ] && AGENT_ID=""
    fi
fi
# Only a plain id is logged: anything else would break the space-separated line.
case "$AGENT_ID" in *[!A-Za-z0-9_-]*) AGENT_ID="" ;; esac

_PLUGIN_ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"

# --- Log compaction event (read by scripts/compaction-pairing.sh) ---
# cc=<x.y.z> is the Claude Code version from acs_cc_version, the one parser of
# AI_AGENT, so the pairing report can split recoveries by version. Loaded in a
# subshell so a lib that fails while loading cannot touch this hook; omitted,
# never written empty, when the version or the lib is unavailable. Same form in
# compact-recovery-hook.sh and compact-recovery-prompt-hook.sh.
# agent=<id> is the payload's agent_id, present when the hook fired inside a
# subagent. Recorded because in 2026-12 21 PreCompact events were followed by no
# compact_boundary in any transcript, and each still armed the marker of the
# session its transcript_path named, so the carrier injected a recovery into a
# session that had not compacted; whether those events came from subagents is
# the open question this field answers.
LOG_FILE="$HOME/.claude/.compact-events.log"
if [ -n "$TRANSCRIPT_PATH" ] && [ -f "$TRANSCRIPT_PATH" ]; then
    FILE_SIZE=$(stat -f%z "$TRANSCRIPT_PATH" 2>/dev/null || stat -c%s "$TRANSCRIPT_PATH" 2>/dev/null || echo "unknown")
    _CC_VER="$( { . "${_PLUGIN_ROOT}/hooks/lib/credited-skills.sh" && acs_cc_version; } 2>/dev/null )" || _CC_VER=""
    case "$_CC_VER" in *[!0-9.]*) _CC_VER="" ;; esac   # only a version reaches the line
    printf '%s trigger=%s size_bytes=%s path=%s%s%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$TRIGGER" "$FILE_SIZE" "$TRANSCRIPT_PATH" \
        "${AGENT_ID:+ agent=${AGENT_ID}}" "${_CC_VER:+ cc=${_CC_VER}}" >> "$LOG_FILE" 2>/dev/null
fi

# --- Arm the post-compaction recovery marker (prompt-carrier) ---
# Payload-first token resolution (issue #51); singleton fallback.
_SESSION_TOKEN=""
# Payload-first (issue #51): derive the token from THIS payload's own
# transcript_path. The shared singleton (~/.claude/.skill-session-token) has
# last-writer-wins semantics across concurrent sessions, so it must only be
# consulted as a fallback — resolve_session_token_from_transcript already
# does that internally when transcript-derivation is empty.
if [ -f "${_PLUGIN_ROOT}/hooks/lib/session-token.sh" ]; then
    # shellcheck source=lib/session-token.sh
    . "${_PLUGIN_ROOT}/hooks/lib/session-token.sh" 2>/dev/null || true
    command -v resolve_session_token_from_transcript >/dev/null 2>&1 && \
        _SESSION_TOKEN="$(resolve_session_token_from_transcript "${TRANSCRIPT_PATH}")"
fi
# Last-resort fallback if the lib itself was unavailable/unsourceable.
if [ -z "$_SESSION_TOKEN" ] && [ -f "${HOME}/.claude/.skill-session-token" ]; then
    _SESSION_TOKEN="$(cat "${HOME}/.claude/.skill-session-token" 2>/dev/null)"
fi
if [ -n "$_SESSION_TOKEN" ]; then
    printf '%s trigger=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$TRIGGER" \
        > "${HOME}/.claude/.skill-compact-pending-${_SESSION_TOKEN}" 2>/dev/null || true
    # Sticky repeat (#333): after a compaction the earlier display of a chain step may be
    # gone from the model's context, so the record of it is dropped and each step is shown
    # once more. It is dropped HERE because this is the only hook that fires for every
    # compaction, manual and auto: the 2026-10-12 snapshot of
    # ~/.claude/.compact-events.log read as SessionStart(compact) missing roughly 1
    # compaction in 20, so removing it only in compact-recovery-hook.sh would have
    # left it in place for those (found in review). The 2026-12 measurement in
    # scripts/compaction-pairing.sh attributes most such cases to PreCompact events
    # that finished no compaction; this hook drops the record for those too, which
    # costs one repeated display. Removed, never truncated:
    # truncating writes through a link.
    rm -f "${HOME}/.claude/.sticky-repeat-shown-${_SESSION_TOKEN}" 2>/dev/null || true
fi

# --- cozempic checkpoint + prune (optional; PATH discovery as before) ---
if ! command -v cozempic >/dev/null 2>&1; then
    for _p in "$HOME/.local/bin" "$HOME/Library/Python"/*/bin; do
        [ -x "$_p/cozempic" ] && export PATH="$_p:$PATH" && break
    done
fi
if command -v cozempic >/dev/null 2>&1; then
    cozempic checkpoint 2>/dev/null
    cozempic treat current -rx standard --execute 2>/dev/null
fi

exit 0

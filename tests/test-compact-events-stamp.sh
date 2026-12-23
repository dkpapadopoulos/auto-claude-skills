#!/usr/bin/env bash
# test-compact-events-stamp.sh — the three writers of ~/.claude/.compact-events.log
# stamp the Claude Code version (cc=<x.y.z>), and the prompt carrier also stamps
# its session's transcript path, so scripts/compaction-pairing.sh can split the
# carrier rate by version and pair a carrier recovery with ITS compaction.
#
# Why: in 2026-12 the carrier count rose from 4-5 a month to 24 while the
# SessionStart count fell, and no line said which Claude Code version wrote it,
# so a tool regression could not be told apart from a change in how the tool
# was used. The retirement rule for the carrier is a monthly rate, and a tool
# update can change it without anything here changing.
#
# Contracts pinned here:
#   - cc= comes from acs_cc_version (hooks/lib/credited-skills.sh), the one
#     parser of AI_AGENT, and is OMITTED (never `cc=` or `cc=unknown`) when
#     AI_AGENT is absent or malformed, or the lib cannot load.
#   - every field is still on one line, in the old order, with cc= appended,
#     so an older reader still recognises the line.
#   - a missing lib never stops the line being written (fail-open telemetry).
#
# AI_AGENT is set in the environment of any agent session that runs this suite,
# so every cell sets or removes it explicitly with env(1).

set -u
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
. "${SCRIPT_DIR}/test-helpers.sh"
echo "=== test-compact-events-stamp.sh ==="

# The trap names the temp directory's own variable, never HOME: a later edit
# that restores HOME before exit must not turn this cleanup into rm -rf of the
# real home directory.
_OLDHOME="$HOME"
_CES_HOME="$(mktemp -d /tmp/ces-home-XXXXXX)" || exit 1
export HOME="$_CES_HOME"
mkdir -p "$HOME/.claude"
_NOLIB_ROOT=""
trap 'rm -rf "$_CES_HOME" ${_NOLIB_ROOT:+"$_NOLIB_ROOT"}; export HOME="$_OLDHOME"' EXIT

PRE_HOOK="${PROJECT_ROOT}/hooks/pre-compact-hook.sh"
SS_HOOK="${PROJECT_ROOT}/hooks/compact-recovery-hook.sh"
PROMPT_HOOK="${PROJECT_ROOT}/hooks/compact-recovery-prompt-hook.sh"
LOG="$HOME/.claude/.compact-events.log"
TOKEN="session-ces"
TRANSCRIPT="$HOME/ces.jsonl"
printf '{"type":"user"}\n' > "$TRANSCRIPT"
GOOD_AGENT="claude-code_2-1-345_agent"

# The carrier renders nothing (and so logs nothing) without state to render.
_seed_state() {
    printf '%s' "$TOKEN" > "$HOME/.claude/.skill-session-token"
    printf '{"chain":["superpowers:brainstorming"],"completed":[],"current_index":0}\n' \
        > "$HOME/.claude/.skill-composition-state-${TOKEN}"
}
_reset() { rm -f "$LOG" "$HOME/.claude/.skill-compact-pending-"* 2>/dev/null; _seed_state; }

# _pre <root> [env assignments...] — run the PreCompact hook on the fixture transcript.
_pre() {
    local _root="$1"; shift
    printf '{"session_id":"s","transcript_path":"%s","trigger":"auto"}' "$TRANSCRIPT" \
        | env -u AI_AGENT "$@" PATH="/usr/bin:/bin" CLAUDE_PLUGIN_ROOT="$_root" /bin/bash "$PRE_HOOK" >/dev/null 2>&1
}
_ss() {
    local _root="$1"; shift
    printf '{"transcript_path":"%s","source":"compact"}' "$TRANSCRIPT" \
        | env -u AI_AGENT "$@" CLAUDE_PLUGIN_ROOT="$_root" /bin/bash "$SS_HOOK" >/dev/null 2>&1
}
_prompt() {
    local _root="$1"; shift
    printf '{"transcript_path":"%s","prompt":"go on"}' "$TRANSCRIPT" \
        | env -u AI_AGENT "$@" CLAUDE_PLUGIN_ROOT="$_root" /bin/bash "$PROMPT_HOOK" >/dev/null 2>&1
}
# _line <pattern> — the one log line matching an awk regex, or empty.
_line() { awk -v re="$1" '$0 ~ re' "$LOG" 2>/dev/null; }
_count() { awk -v re="$1" '$0 ~ re { n++ } END { print n+0 }' "$LOG" 2>/dev/null; }
# A compaction line: the timestamp then trigger= as the second word. Anchored, so
# the carrier line (which also carries `trigger=auto `) is never counted as one.
COMPACTION='^[^ ]+ trigger='

# The fixture transcript must derive the token the state is seeded under, or
# the carrier finds no marker and every carrier cell is vacuous.
assert_equals "fixture: transcript basename derives the seeded token" "session-ces" \
    "session-$(basename "$TRANSCRIPT" .jsonl)"

# --- 1. PreCompact ----------------------------------------------------------
_reset
_pre "$PROJECT_ROOT" AI_AGENT="$GOOD_AGENT"
_l="$(_line "$COMPACTION")"
assert_equals "pre-compact: exactly one compaction line" "1" "$(_count "$COMPACTION")"
assert_equals "pre-compact: the line keeps its old fields in order, cc= appended" "yes" \
    "$(printf '%s' "$_l" | grep -Eq "^[0-9T:Z-]+ trigger=auto size_bytes=[0-9]+ path=${TRANSCRIPT} cc=2\.1\.345\$" && echo yes || echo no)"

_reset
_pre "$PROJECT_ROOT"
_l="$(_line "$COMPACTION")"
assert_equals "pre-compact without AI_AGENT: line still written" "1" "$(_count "$COMPACTION")"
assert_not_contains "pre-compact without AI_AGENT: no cc= field at all" "cc=" "$_l"

_reset
_pre "$PROJECT_ROOT" AI_AGENT="claude-code_2-1-0345_agent"
_l="$(_line "$COMPACTION")"
assert_not_contains "pre-compact with a malformed AI_AGENT (leading zero): no cc=" "cc=" "$_l"

_reset
_pre "$PROJECT_ROOT" AI_AGENT="claude-code_2-1-345_agent cc=9.9.9"
_l="$(_line "$COMPACTION")"
assert_not_contains "pre-compact: AI_AGENT text never reaches the line unparsed" "9.9.9" "$_l"

# agent=<id>: the payload's agent_id (present when the hook fires inside a
# subagent), between path= and cc=; absent without one; a value that is not a
# plain id is dropped rather than written.
_pre_agent() {
    printf '{"session_id":"s","transcript_path":"%s","trigger":"auto","agent_id":"%s"}' "$TRANSCRIPT" "$1" \
        | env -u AI_AGENT AI_AGENT="$GOOD_AGENT" PATH="/usr/bin:/bin" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" /bin/bash "$PRE_HOOK" >/dev/null 2>&1
}
_reset
_pre_agent "a0f8f08484dd47c72"
_l="$(_line "$COMPACTION")"
assert_equals "pre-compact in a subagent: path=, then agent=<id>, then cc=" "yes" \
    "$(printf '%s' "$_l" | grep -Eq "^[0-9T:Z-]+ trigger=auto size_bytes=[0-9]+ path=${TRANSCRIPT} agent=a0f8f08484dd47c72 cc=2\.1\.345\$" && echo yes || echo no)"
_reset
_pre_agent "x y;z"
_l="$(_line "$COMPACTION")"
assert_equals "pre-compact: an agent_id that is not a plain id is dropped, the line still written" "1 no" \
    "$(_count "$COMPACTION") $(printf '%s' "$_l" | grep -q 'agent=' && echo yes || echo no)"
_reset
_pre "$PROJECT_ROOT" AI_AGENT="$GOOD_AGENT"
assert_not_contains "pre-compact without agent_id: no agent= field" "agent=" "$(_line "$COMPACTION")"

# --- 2. SessionStart(compact) recovery ---------------------------------------
# marker=1: this hook found and consumed the pending marker PreCompact armed.
_reset
_pre "$PROJECT_ROOT" AI_AGENT="$GOOD_AGENT"
_ss "$PROJECT_ROOT" AI_AGENT="$GOOD_AGENT"
_l="$(_line 'event=post_compact ')"
assert_equals "sessionstart after PreCompact: old fields in order, then marker=1, then cc=" "yes" \
    "$(printf '%s' "$_l" | grep -Eq "^[0-9T:Z-]+ event=post_compact size_bytes=[0-9]+ path=${TRANSCRIPT} marker=1 cc=2\.1\.345\$" && echo yes || echo no)"
assert_equals "sessionstart after PreCompact: the marker is consumed" "no" \
    "$([ -f "$HOME/.claude/.skill-compact-pending-${TOKEN}" ] && echo yes || echo no)"

# marker=0: nothing to consume, here because the carrier got there first.
_reset
_pre "$PROJECT_ROOT" AI_AGENT="$GOOD_AGENT"
_prompt "$PROJECT_ROOT" AI_AGENT="$GOOD_AGENT"
_ss "$PROJECT_ROOT" AI_AGENT="$GOOD_AGENT"
_l="$(_line 'event=post_compact ')"
assert_contains "sessionstart after the carrier consumed the marker: marker=0" " marker=0 cc=2.1.345" "$_l"

_reset
_ss "$PROJECT_ROOT"
_l="$(_line 'event=post_compact ')"
assert_equals "sessionstart without AI_AGENT: line still written" "1" "$(_count 'event=post_compact ')"
assert_not_contains "sessionstart without AI_AGENT: no cc= field" "cc=" "$_l"

# --- 3. Prompt carrier: cc= AND path= ----------------------------------------
_reset
_pre "$PROJECT_ROOT" AI_AGENT="$GOOD_AGENT"
assert_file_exists "carrier fixture: PreCompact armed this session's marker" \
    "$HOME/.claude/.skill-compact-pending-${TOKEN}"
_prompt "$PROJECT_ROOT" AI_AGENT="$GOOD_AGENT"
_l="$(_line 'event=post_compact_prompt')"
assert_equals "carrier: exactly one carrier line" "1" "$(_count 'event=post_compact_prompt')"
assert_equals "carrier: trigger, then path=<its transcript>, then cc=" "yes" \
    "$(printf '%s' "$_l" | grep -Eq "^[0-9T:Z-]+ event=post_compact_prompt trigger=auto path=${TRANSCRIPT} cc=2\.1\.345\$" && echo yes || echo no)"

_reset
_pre "$PROJECT_ROOT"
_prompt "$PROJECT_ROOT"
_l="$(_line 'event=post_compact_prompt')"
assert_equals "carrier without AI_AGENT: line still written" "1" "$(_count 'event=post_compact_prompt')"
assert_contains "carrier without AI_AGENT: path= still stamped" "path=${TRANSCRIPT}" "$_l"
assert_not_contains "carrier without AI_AGENT: no cc= field" "cc=" "$_l"

# --- 4. The lib cannot load: every line is still written, without cc= ---------
# A copy of the plugin with credited-skills.sh removed. Each hook is run from
# the REAL checkout; only CLAUDE_PLUGIN_ROOT points at the copy, so the copy's
# missing lib is the one difference.
_NOLIB_ROOT="$(mktemp -d /tmp/ces-nolib-XXXXXX)"
cp -R "${PROJECT_ROOT}/hooks" "$_NOLIB_ROOT/hooks"
rm -f "$_NOLIB_ROOT/hooks/lib/credited-skills.sh"
_reset
_pre "$_NOLIB_ROOT" AI_AGENT="$GOOD_AGENT"; _rc_pre=$?
_prompt "$_NOLIB_ROOT" AI_AGENT="$GOOD_AGENT"; _rc_prompt=$?
_ss "$_NOLIB_ROOT" AI_AGENT="$GOOD_AGENT"; _rc_ss=$?
assert_equals "no lib: all three hooks exit 0" "0 0 0" "${_rc_pre} ${_rc_prompt} ${_rc_ss}"
assert_equals "no lib: compaction, carrier and sessionstart lines all written" "1 1 1" \
    "$(_count "$COMPACTION") $(_count 'event=post_compact_prompt') $(_count 'event=post_compact ')"
assert_equals "no lib: no line carries cc=" "0" "$(_count 'cc=')"

# --- 4b. A lib that prints while loading: only a version may reach cc= ----------
printf 'echo "junk text"\n' | cat - "${PROJECT_ROOT}/hooks/lib/credited-skills.sh" > "$_NOLIB_ROOT/hooks/lib/credited-skills.sh"
_reset
_pre "$_NOLIB_ROOT" AI_AGENT="$GOOD_AGENT"
_prompt "$_NOLIB_ROOT" AI_AGENT="$GOOD_AGENT"
_ss "$_NOLIB_ROOT" AI_AGENT="$GOOD_AGENT"
assert_equals "noisy lib: all three lines written, none with cc= or the junk" "1 1 1 0 0" \
    "$(_count "$COMPACTION") $(_count 'event=post_compact_prompt') $(_count 'event=post_compact ') $(_count 'cc=') $(_count 'junk')"

# --- 5. Portability -----------------------------------------------------------
for _h in "$PRE_HOOK" "$SS_HOOK" "$PROMPT_HOOK"; do
    if /bin/bash -n "$_h" 2>/dev/null; then
        _record_pass "$(basename "$_h") parses under /bin/bash (3.2)"
    else
        _record_fail "$(basename "$_h") /bin/bash -n" "syntax error under /bin/bash"
    fi
done

print_summary

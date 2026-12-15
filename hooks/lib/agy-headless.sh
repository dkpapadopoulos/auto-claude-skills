#!/bin/bash
# agy-headless.sh — everything `agy`-specific for a headless, locked-down run: the
# lock-down settings, stream-json wrapping, line-tolerant event parsing, the tool
# audit and conversation cleanup. Sourced by scripts (consult-dispatch.sh,
# gemini-image.sh), never by the model. Functions read files by path, print to
# stdout and never exit the caller. Bash 3.2: no associative arrays, no set -e.
# The binary is whatever `agy` is first on PATH; no variable may change that.

# The exact lock-down (one line). Real captures: openspec/changes/archive/2026-12-15-consult-gemini-provider/captures/.
agy_lockdown_settings() {
    printf '%s\n' '{"agentMode":"","toolPermission":"strict","allowNonWorkspaceAccess":false,"permissions":{"deny":["write_file(*)","command(*)","read_url(*)","mcp(*)"]}}'
}

# stdin text -> one-line stream-json user message.
agy_wrap_message() {
    jq -Rsc '{event:"user",message:{content:.}}'
}

# Line-tolerant: agy may print non-JSON notices on stdout between events.
_agy_events() {
    jq -R 'fromjson? // empty | select(type == "object")' "$1" 2>/dev/null
}

# agy_event_field <events-file> <event> <jq-path> -> first non-null match, empty if none.
# Returns only the FIRST LINE of a multi-line value, and <jq-path> must be a literal jq path.
agy_event_field() {
    [ -f "${1:-}" ] || return 0
    _agy_events "$1" | jq -r --arg e "${2:-}" "select(.event == \$e) | (${3:-empty}) | select(. != null)" 2>/dev/null | head -n 1
}

agy_conversation_id() {
    agy_event_field "${1:-}" init '.conversation_id'
}

# 0 iff result.status == "SUCCESS" and result.response is a non-empty string.
agy_result_ok() {
    [ -f "${1:-}" ] || return 1
    local ok
    ok="$(_agy_events "$1" | jq -rs '[.[] | select(.event == "result") | .result
        | select(.status == "SUCCESS" and ((.response // "") | type == "string") and ((.response // "") != ""))] | length > 0' 2>/dev/null)"
    [ "${ok}" = "true" ]
}

# agy_tool_audit <events-file> <allowlist words...>
# Final state per step index; a step's tool is the last non-null tool_name seen for it, so a
# state-only final update still counts against that tool. Prints "tools called: name:STATE ..."
# or "tools called: none", then a WARNING per tool outside the allowlist whose final state is
# anything but ERROR (DONE, ACTIVE from a cut-off turn, or an unknown state): deny-by-default.
# Returns 1 on any warning.
agy_tool_audit() {
    local file="${1:-}" allow="" w rows line name state warned=0 listed=""
    shift
    for w in "$@"; do allow="${allow} ${w} "; done
    if [ -f "${file}" ]; then
        rows="$(_agy_events "${file}" | jq -rs '
            [.[] | select(.event == "step_update") | .step_update | objects
             | select(.step_index != null)]
            | reduce .[] as $s ({}; ($s.step_index | tostring) as $k
                | .[$k] = {step_index: $s.step_index, state: $s.state,
                           tool_name: ($s.tool_name // .[$k].tool_name)})
            | [.[] | select(.tool_name != null)] | sort_by(.step_index) | .[]
            | "\(.tool_name | tostring | gsub("\\s"; "_")) \(.state | tostring | gsub("\\s"; "_"))"' 2>/dev/null)"
    else
        rows=""
    fi
    if [ -z "${rows}" ]; then
        echo "tools called: none"
        return 0
    fi
    while IFS= read -r line; do
        [ -n "${line}" ] || continue
        listed="${listed:+${listed} }${line%% *}:${line#* }"
    done <<EOF2
${rows}
EOF2
    echo "tools called: ${listed}"
    while IFS= read -r line; do
        [ -n "${line}" ] || continue
        name="${line%% *}"; state="${line#* }"
        [ "${state}" = "ERROR" ] && continue
        case "${allow}" in
            *" ${name} "*) ;;
            *) echo "WARNING: lock-down did not hold: ${name}"; warned=1 ;;
        esac
    done <<EOF3
${rows}
EOF3
    [ "${warned}" -eq 0 ]
}

# _agy_safe_id <id>: 0 iff the id is [A-Za-z0-9_-]+ and does not start with -.
_agy_safe_id() {
    case "${1:-}" in
        ''|-*|*[!A-Za-z0-9_-]*) return 1 ;;
    esac
    return 0
}

# agy_forget_brain_dir <id>
# Remove ~/.gemini/antigravity-cli/brain/<id>/ only: the full transcript
# (.system_generated/logs/transcript.jsonl) and any generated files. Used alone for a
# subagent's conversation, which `agy conversations clean` refuses (measured live, 1.5.31).
# Guarded: the id must be [A-Za-z0-9_-] not starting with -, HOME must be absolute, and
# brain/<id> must be a real directory (not a symlink) whose physical path is exactly
# <physical brain dir>/<id>; otherwise nothing is removed. Nothing to remove is success.
# Every failure is announced on stdout and returns 1, never fatal.
agy_forget_brain_dir() {
    local id="${1:-}" base pbase dir pdir
    if ! _agy_safe_id "${id}"; then
        echo "note: could not delete agy conversation ${id} (not a safe conversation id)"
        return 1
    fi
    case "${HOME:-}" in
        /*) ;;
        *) echo "note: could not delete agy conversation files for ${id} (HOME is not an absolute path)"
           return 1 ;;
    esac
    base="${HOME}/.gemini/antigravity-cli/brain"
    dir="${base}/${id}"
    if [ ! -e "${dir}" ] && [ ! -L "${dir}" ]; then
        return 0
    fi
    pbase="$(cd "${base}" 2>/dev/null && pwd -P)" || pbase=""
    pdir="$(cd "${dir}" 2>/dev/null && pwd -P)" || pdir=""
    if [ -L "${dir}" ] || [ ! -d "${dir}" ] || [ -z "${pbase}" ] || [ "${pdir}" != "${pbase}/${id}" ]; then
        echo "note: could not delete agy conversation files ${dir} (not a plain directory under the brain directory)"
        return 1
    fi
    rm -rf -- "${pdir}" 2>/dev/null
    if [ -e "${pdir}" ]; then
        echo "note: could not delete agy conversation files ${dir}"
        return 1
    fi
    return 0
}

# agy_forget_conversation <id> [<cwd>]
# Delete one top-level saved conversation: its history entry (`agy conversations clean`,
# run from <cwd> without GIT_* variables), then its brain directory, which `clean` leaves
# behind (agy_forget_brain_dir, with all its guards). An unsafe id is refused before agy
# is called. Every failure is announced on stdout and returns 1, never fatal.
agy_forget_conversation() {
    local id="${1:-}" cwd="${2:-}" rc=0
    if ! _agy_safe_id "${id}"; then
        echo "note: could not delete agy conversation ${id} (not a safe conversation id)"
        return 1
    fi
    if ! ( if [ -n "${cwd}" ]; then cd "${cwd}" || exit 1; fi
           exec env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE -u GIT_OBJECT_DIRECTORY \
               -u GIT_CEILING_DIRECTORIES -u GIT_DISCOVERY_ACROSS_FILESYSTEM \
               agy conversations clean -y "${id}" ) </dev/null >/dev/null 2>&1; then
        echo "note: could not delete agy conversation ${id}"
        rc=1
    fi
    agy_forget_brain_dir "${id}" || rc=1
    return "${rc}"
}

# agy_subagent_conversation_ids <events-file> -> the subagents' conversation ids
# (step_update.subagent_info.subagents[].conversation_id), one per line, de-duplicated.
# Unvalidated: callers validate each before use.
agy_subagent_conversation_ids() {
    [ -f "${1:-}" ] || return 0
    _agy_events "$1" | jq -r 'select(.event == "step_update") | .step_update | objects
        | .subagent_info | objects | .subagents | arrays | .[] | objects
        | .conversation_id | strings | select(. != "")' 2>/dev/null | awk '!seen[$0]++'
}

# 0 ready, 13 agy missing, 11 signed out.
agy_ready() {
    command -v agy >/dev/null 2>&1 || return 13
    agy login --status </dev/null >/dev/null 2>&1 || return 11
    return 0
}

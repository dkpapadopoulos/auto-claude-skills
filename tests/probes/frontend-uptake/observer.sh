#!/bin/bash
# PostToolUse and PostToolUseFailure hook: `bash <this file> <log>`. A failing tool fires only
# PostToolUseFailure, so without it a write by a call that then errors (`cat > x.html && false`)
# would show up on the next, unrelated line. The runner copies this file under a neutral name, so
# it names no study, arm or log location of its own.
# Appends one JSON line per tool call to the log named by $1:
#   {"seq":N,"tool":..,"tool_use_id":..,"is_error":bool|null,"head":"<sha>","status":[porcelain v1 lines],"ts":..}
# is_error is true for a PostToolUseFailure payload, a top-level error, or a tool_response error.
# seq is the lines already in the log plus 1. status is `git status --porcelain=v1 -uall` of
# $CLAUDE_PROJECT_DIR (the payload cwd when unset), so a nested untracked file is named, not its dir.
# head lets the scorer see a commit (clean status, moved HEAD). Prints nothing, always exits 0;
# malformed stdin logs is_error null. Bash 3.2, two jq forks.
trap 'exit 0' EXIT
LOG="${1:-}"
[ -n "${LOG}" ] || exit 0
PAYLOAD=""
[ -t 0 ] || PAYLOAD="$(cat)"
SEP="$(printf '\037')"
PARSED="$(printf '%s' "${PAYLOAD}" | jq -r '[(.tool_name // ""), (.tool_use_id // ""), (.cwd // ""),
  (((.hook_event_name == "PostToolUseFailure") or (has("error") and .error != null and .error != false)
    or (.tool_response | if type == "object" then ((.is_error == true) or (has("error") and .error != null and .error != false)) else false end)) | tostring)]
  | join("\u001f")' 2>/dev/null)" || PARSED=""
TOOL=""; TUID=""; CWD=""; ISERR="null"
if [ -n "${PARSED}" ]; then
    IFS="${SEP}" read -r TOOL TUID CWD ISERR <<EOP
${PARSED}
EOP
fi
DIR="${CLAUDE_PROJECT_DIR:-${CWD}}"
HEAD=""; STATUS=""
if [ -n "${DIR}" ]; then
    HEAD="$(git -C "${DIR}" rev-parse HEAD 2>/dev/null)" || HEAD=""
    STATUS="$(git -C "${DIR}" -c core.quotepath=false status --porcelain=v1 -uall 2>/dev/null)" || STATUS=""
fi
SEQ=1
[ -f "${LOG}" ] && SEQ=$(( $(wc -l < "${LOG}" | tr -d ' ') + 1 ))
TS="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
{ jq -cn --argjson seq "${SEQ}" --arg tool "${TOOL}" --arg id "${TUID}" --argjson err "${ISERR:-null}" \
    --arg head "${HEAD}" --arg st "${STATUS}" --arg ts "${TS}" \
    '{seq:$seq, tool:$tool, tool_use_id:$id, is_error:$err, head:$head, status:($st | split("\n") | map(select(length > 0))), ts:$ts}' \
    >> "${LOG}"; } 2>/dev/null
exit 0

#!/bin/bash
# nudge.sh: PreToolUse hook for the U2 arm of the frontend uptake test (#412 follow-up, Part B).
# Denies the FIRST UI-file write in a session, once, unless the transcript already shows a
# non-error Skill call for frontend-design (bare or `<plugin>:frontend-design`) or a non-error Read
# of */frontend-design/*/SKILL.md. The deny writes a marker, so the retry passes. Matcher in the
# arm's settings: Edit|Write|MultiEdit|NotebookEdit. Any error (bad payload, no transcript, no jq,
# unusable session_id) allows: prints nothing, exits 0. Bash 3.2, one jq for the payload, one for
# the transcript.
trap 'exit 0' EXIT
command -v jq >/dev/null 2>&1 || exit 0
PAYLOAD=""
[ -t 0 ] || PAYLOAD="$(cat)"
SEP="$(printf '\037')"
PARSED="$(printf '%s' "${PAYLOAD}" | jq -r '[(.session_id // ""), (.transcript_path // ""), (.tool_name // ""),
  (.tool_input.file_path // .tool_input.notebook_path // "")] | join("\u001f")' 2>/dev/null)" || exit 0
[ -n "${PARSED}" ] || exit 0
IFS="${SEP}" read -r SID TRANSCRIPT TOOL FPATH <<EOP
${PARSED}
EOP
case "${TOOL}" in Edit|Write|MultiEdit|NotebookEdit) ;; *) exit 0 ;; esac
[ -n "${SID}" ] || exit 0
case "${SID}" in */*|*..*) exit 0 ;; esac
[ -n "${FPATH}" ] || exit 0
LOWER="$(printf '%s' "${FPATH}" | tr '[:upper:]' '[:lower:]')"
case "${LOWER}" in
    *.html|*.htm|*.css|*.scss|*.sass|*.less|*.jsx|*.tsx|*.vue|*.svelte|*.astro) ;;
    *) exit 0 ;;
esac
DIR="${UPTAKE_NUDGE_STATE_DIR:-${HOME}/.claude/.uptake-nudge}"
[ -e "${DIR}/${SID}" ] && exit 0
if [ -n "${TRANSCRIPT}" ] && [ -r "${TRANSCRIPT}" ]; then
    OPENED="$(jq -nR '
      [inputs | fromjson? | select(type == "object")] as $l
      | ([$l[] | select(.type == "user") | .message.content? | arrays | .[]
          | select(type == "object" and .type == "tool_result" and (.is_error != true)) | .tool_use_id]) as $ok
      | [$l[] | select(.type == "assistant") | .message.content? | arrays | .[]
          | select(type == "object" and .type == "tool_use")
          | select((.name == "Skill" and ((.input.skill? // "") | tostring | test("^([^:]*:)?frontend-design$")))
                or (.name == "Read" and ((.input.file_path? // "") | tostring | test("/frontend-design/.+/SKILL[.]md$"))))
          | select(.id as $i | $ok | index($i) != null)] | length > 0' "${TRANSCRIPT}" 2>/dev/null)" || exit 0
else
    exit 0
fi
[ "${OPENED}" = "false" ] || exit 0
mkdir -p "${DIR}" 2>/dev/null && : > "${DIR}/${SID}" 2>/dev/null || exit 0
printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"Before the first UI write in this session: invoke Skill(frontend-design:frontend-design) for visual direction, or retry this write to proceed without it."}}'
exit 0

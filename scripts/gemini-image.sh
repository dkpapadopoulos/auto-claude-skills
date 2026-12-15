#!/bin/bash
# gemini-image.sh — generate ONE image through Google's Antigravity CLI (agy), locked down,
# and deliver a verified file.
#
#   gemini-image.sh <prompt> --out <path> [--model <name>] [--timeout <dur>] [--force]
#
# Exit codes: 0 ok, 1 usage, 2 generation produced no image, 3 agy error or unusable
#             environment (stderr shown; includes a scratch dir inside a git repository and
#             gitleaks failing to run), 6 secret-scan findings (nothing was sent),
#             11 not signed in, 12 timeout, 13 agy missing, 130 interrupted (INT/TERM).
#
# There is no consent step: the prompt goes to Google on the user's own request. Before
# anything is sent the wrapped prompt is secret-scanned with gitleaks, the way
# consult-dispatch.sh scans a package; without gitleaks the run proceeds and says so.
# Every path deletes the saved conversations: the run's history entry and brain directory
# (agy_forget_conversation), and the image subagent's brain directory only, since agy's
# `clean` refuses subagent ids (agy_forget_brain_dir; both in hooks/lib/agy-headless.sh).
#
# Timeout signal (exit 12): agy enforces the limit itself through `--print-timeout <dur>`; this
# script treats a run whose `result` event carries finished_reason "print_timeout" as 12,
# whatever agy's own exit code was. If that signal is absent, an agy exit != 0 is 3, and a
# clean exit with no image is 2.
#
# The prompt reaches agy only on stdin (the wrapped stream-json message), never in argv.
# Bash 3.2: no associative arrays, no set -e.

_ROOT="${CLAUDE_PLUGIN_ROOT:-}"
if [ -z "${_ROOT}" ] || [ ! -f "${_ROOT}/hooks/lib/agy-headless.sh" ]; then
    _ROOT="$(cd "$(dirname "$0")/.." 2>/dev/null && pwd)" || _ROOT=""
fi
# Tools a run may complete without a warning. No read tools: the workspace is empty.
_AGY_IMAGE_ALLOW="search_web invoke_subagent generate_image"

_err() { printf '%s\n' "$*" >&2; }
_usage() {
    _err "usage: gemini-image.sh <prompt> --out <path> [--model <name>] [--timeout <dur>] [--force]"
    [ -n "${1:-}" ] && _err "gemini-image: $1"
    exit 1
}

_prompt=""; _have_prompt=0; _out=""; _model=""; _timeout="5m"; _force=0
while [ $# -gt 0 ]; do
    case "$1" in
        --out) [ $# -ge 2 ] || _usage "--out needs a path"; _out="$2"; shift 2 ;;
        --model) [ $# -ge 2 ] || _usage "--model needs a name"; _model="$2"; shift 2 ;;
        --timeout) [ $# -ge 2 ] || _usage "--timeout needs a duration"; _timeout="$2"; shift 2 ;;
        --force) _force=1; shift ;;
        --) shift ;;
        -*) _usage "unknown option: $1" ;;
        *) [ "${_have_prompt}" -eq 0 ] || _usage "only one prompt is accepted (quote it)"
           _prompt="$1"; _have_prompt=1; shift ;;
    esac
done

case "${_prompt}" in *[![:space:]]*) ;; *) _usage "the prompt is empty" ;; esac
[ -n "${_out}" ] || _usage "--out <path> is required"
case "${_model}" in
    -*|*[!A-Za-z0-9._-]*) _usage "invalid model name: ${_model}" ;;
esac
case "${_timeout}" in
    ''|*[!0-9smh]*|[!0-9]*|*[smh]?*) _usage "invalid --timeout (use e.g. 90s, 5m, 1h): ${_timeout}" ;;
    *[smh]) ;;
    *) _usage "invalid --timeout (use e.g. 90s, 5m, 1h): ${_timeout}" ;;
esac

case "${_out}" in -*) _out="./${_out}" ;; esac   # an --out starting with - is never an option
[ -d "${_out}" ] && _usage "${_out} is a directory; --out must name a file"
_pdir="$(dirname "${_out}")"
[ -d "${_pdir}" ] || _usage "the directory for --out does not exist: ${_pdir}"
if [ -e "${_out}" ] && [ "${_force}" -ne 1 ]; then
    _usage "${_out} already exists (pass --force to overwrite)"
fi

command -v jq >/dev/null 2>&1 || { _err "jq is required"; exit 3; }
[ -n "${_ROOT}" ] && . "${_ROOT}/hooks/lib/agy-headless.sh" 2>/dev/null \
    && command -v agy_lockdown_settings >/dev/null 2>&1 \
    && command -v agy_tool_audit >/dev/null 2>&1 \
    && command -v agy_subagent_conversation_ids >/dev/null 2>&1 \
    && command -v agy_forget_brain_dir >/dev/null 2>&1 \
    || { _err "the agy library is not loadable under ${_ROOT:-<unknown>}"; exit 3; }

agy_ready
_rc=$?
case "${_rc}" in
    13) _err "agy (the Antigravity CLI) is not installed. Install it with: curl -fsSL https://antigravity.google/cli/install.sh | bash   (then run: agy login)"; exit 13 ;;
    11) _err "agy is not signed in. Run: agy login"; exit 11 ;;
esac

_tmpd="$(cd "${TMPDIR:-/tmp}" 2>/dev/null && pwd -P)" || { _err "temporary directory ${TMPDIR:-/tmp} is not usable"; exit 3; }
_WORK="$(mktemp -d "${_tmpd}/gemini-image.XXXXXX" 2>/dev/null)" || { _err "could not create a scratch directory"; exit 3; }
_ISO="${_WORK}/iso"
mkdir -p "${_ISO}" && chmod 0700 "${_WORK}" "${_ISO}" || { rm -rf "${_WORK}"; _err "could not create a private scratch directory"; exit 3; }
# Never name HOME here: the scratch dir is removed by its own variable.
_STAGE=""
_cleanup() { [ -n "${_STAGE}" ] && rm -f "${_STAGE}"; rm -rf "${_WORK}"; }
trap _cleanup EXIT
trap 'exit 130' INT TERM

# agy could load an enclosing repository's context (AGENTS.md and the like), which the prompt
# never showed: refuse before anything is sent, as consult-dispatch.sh does.
if command -v git >/dev/null 2>&1 \
    && env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_CEILING_DIRECTORIES -u GIT_DISCOVERY_ACROSS_FILESYSTEM \
        git -C "${_ISO}" rev-parse --git-dir > /dev/null 2>&1; then
    _err "the scratch directory ${_ISO} is inside a git repository (TMPDIR=${_tmpd}); agy could load that repository's context — nothing was sent. Point TMPDIR outside any repository."
    exit 3
fi

_wrapped="Generate exactly one image with your image tool. Do not run commands or write files. Prompt: ${_prompt}"
# The scanned file is the one that is wrapped and sent: no second copy of the prompt.
printf '%s' "${_wrapped}" > "${_WORK}/prompt.txt" 2>/dev/null \
    || { _err "could not stage the prompt — nothing was sent"; exit 3; }
if command -v gitleaks >/dev/null 2>&1; then
    # From the empty isolated directory, without config overrides, ignoring inline
    # `gitleaks:allow` comments and any .gitleaksignore (the dispatcher's invocation).
    ( cd "${_ISO}" && env -u GITLEAKS_CONFIG -u GITLEAKS_CONFIG_TOML \
        gitleaks stdin --no-banner --redact --exit-code 3 --ignore-gitleaks-allow \
            --gitleaks-ignore-path "${_ISO}" < "${_WORK}/prompt.txt" > /dev/null 2>&1 )
    _grc=$?
    case "${_grc}" in
        0) ;;
        3) _err "secret scan findings — nothing was sent. gitleaks flagged the prompt; remove the secret and run again."
           exit 6 ;;
        *) _err "gitleaks failed to run (exit ${_grc}) — nothing was sent."
           exit 3 ;;
    esac
else
    _err "note: gitleaks not available; prompt was not secret-scanned"
fi
agy_wrap_message < "${_WORK}/prompt.txt" > "${_WORK}/message.json" 2>/dev/null && [ -s "${_WORK}/message.json" ] \
    || { _err "could not wrap the prompt for agy (jq failed)"; exit 3; }

_ev="${_WORK}/agy.ndjson"
_safe_cid=""
# Set _safe_cid from the events written so far (init event first, result event second).
_resolve_cid() {
    local _cid
    _cid="$(agy_conversation_id "${_ev}")"
    [ -n "${_cid}" ] || _cid="$(agy_event_field "${_ev}" result '.result.conversation_id')"
    case "${_cid}" in
        '') _safe_cid="" ;;
        -*|*[!A-Za-z0-9_-]*) _err "note: unexpected agy conversation id, not used or deleted: ${_cid}"; _safe_cid="" ;;
        *) _safe_cid="${_cid}" ;;
    esac
}
# Delete the saved conversations (announce, never fail); used on every path. The image
# subagent keeps its own transcript under brain/<its id>/; `agy conversations clean` refuses
# a subagent id (measured live, agy 1.5.31), so only that brain dir is removed for it.
_forget() {
    local _sid
    if [ -n "${_safe_cid}" ]; then
        agy_forget_conversation "${_safe_cid}" "${_ISO}" || true
    else
        _err "note: no usable agy conversation id was seen, so no saved conversation was deleted."
    fi
    while IFS= read -r _sid; do
        [ -n "${_sid}" ] && [ "${_sid}" != "${_safe_cid}" ] || continue
        agy_forget_brain_dir "${_sid}" || true
    done <<EOFSUB
$(agy_subagent_conversation_ids "${_ev}")
EOFSUB
}
_audit() {
    # shellcheck disable=SC2086 # the allowlist is a fixed word list
    agy_tool_audit "${_ev}" ${_AGY_IMAGE_ALLOW} || true
}

# agy runs in the background and the script waits for it: bash defers a trap until a
# FOREGROUND child exits, so a TERM from a timed-out shell tool would otherwise be handled
# only after agy finishes (measured: the test's 20 s hang). Interrupted: stop agy, delete the
# conversation if its id was already seen, exit 130 (the EXIT trap removes the scratch dir).
_APID=""
_on_signal() {
    trap '' INT TERM
    if [ -n "${_APID}" ]; then
        kill -TERM "${_APID}" 2>/dev/null
        wait "${_APID}" 2>/dev/null
    fi
    _resolve_cid
    _forget
    _err "interrupted; no image was delivered."
    exit 130
}
trap _on_signal INT TERM

( cd "${_ISO}" && exec env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE -u GIT_OBJECT_DIRECTORY \
    -u GIT_CEILING_DIRECTORIES -u GIT_DISCOVERY_ACROSS_FILESYSTEM \
    agy ${_model:+--model "${_model}"} --settings "$(agy_lockdown_settings)" --disable-slash-commands \
    --print-timeout "${_timeout}" --input-format stream-json --output-format stream-json ) \
    < "${_WORK}/message.json" > "${_ev}" 2> "${_WORK}/agy.log" &
_APID=$!
wait "${_APID}"
_arc=$?
_APID=""

_resolve_cid

_reason="$(agy_event_field "${_ev}" result '.result.finished_reason')"
if [ "${_reason}" = "print_timeout" ]; then
    _forget
    _err "agy hit its print timeout (${_timeout}); no image was delivered. Try a simpler prompt or a longer --timeout."
    _audit
    exit 12
fi
if [ "${_arc}" -ne 0 ]; then
    _forget
    _err "agy exited ${_arc}; no image was delivered."
    [ -s "${_WORK}/agy.log" ] && head -c 2000 "${_WORK}/agy.log" >&2
    _audit
    exit 3
fi

# Newest image directly under brain/<id>/ (never .system_generated/, which is a subdirectory).
_src=""
if [ -n "${_safe_cid}" ] && [ -n "${HOME:-}" ]; then
    _bdir="${HOME}/.gemini/antigravity-cli/brain/${_safe_cid}"
    if [ -d "${_bdir}" ]; then
        while IFS= read -r _f; do
            [ -n "${_f}" ] || continue
            if [ -z "${_src}" ] || [ "${_f}" -nt "${_src}" ]; then _src="${_f}"; fi
        done <<EOF2
$(find "${_bdir}" -maxdepth 1 -type f \( -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.png' -o -iname '*.webp' \) 2>/dev/null)
EOF2
    fi
fi
if [ -z "${_src}" ]; then
    _forget
    _err "agy finished but produced no image (conversation ${_safe_cid:-unknown}); nothing was written."
    _audit
    exit 2
fi

_mime() { file --mime-type -b -- "$1" 2>/dev/null; }
_ext_lc="$(printf '%s' "${_out##*.}" | tr 'A-Z' 'a-z')"
case "${_ext_lc}" in
    jpg|jpeg) _want="image/jpeg" ;;
    png) _want="image/png" ;;
    webp) _want="image/webp" ;;
    *) _want="" ;;
esac

# Random, exclusively created staging file in the destination directory (same-filesystem rename).
_tmp="$(mktemp "${_pdir}/.gemini-image.XXXXXX" 2>/dev/null)" || _tmp=""
_STAGE="${_tmp}"
if [ -z "${_tmp}" ] || ! cp -- "${_src}" "${_tmp}" 2>/dev/null; then
    rm -f "${_tmp}"; _forget
    _err "could not copy the image to ${_out}"
    _audit
    exit 3
fi
_note=""
_have="$(_mime "${_tmp}")"
if [ -n "${_want}" ] && [ "${_have}" != "${_want}" ]; then
    _conv="${_WORK}/converted"
    _fmt=""; case "${_want}" in image/jpeg) _fmt="jpeg" ;; image/png) _fmt="png" ;; esac
    if [ -n "${_fmt}" ] && command -v sips >/dev/null 2>&1 \
        && sips -s format "${_fmt}" "${_tmp}" --out "${_conv}" >/dev/null 2>&1 && [ "$(_mime "${_conv}")" = "${_want}" ]; then
        cat "${_conv}" > "${_tmp}"; _note="converted ${_have} to ${_want} (sips)"
    elif command -v magick >/dev/null 2>&1 \
        && magick "${_tmp}" "${_conv}" >/dev/null 2>&1 && [ "$(_mime "${_conv}")" = "${_want}" ]; then
        cat "${_conv}" > "${_tmp}"; _note="converted ${_have} to ${_want} (magick)"
    else
        rm -f "${_conv}"
        _note="kept source format (${_have}); the .${_ext_lc} extension does not match and no converter (sips, magick) worked"
    fi
fi
_final="$(_mime "${_tmp}")"
case "${_final}" in
    image/*) ;;
    *) rm -f "${_tmp}"; _forget
       _err "the generated file is not an image (${_final:-unknown}); nothing was written."
       _audit
       exit 2 ;;
esac
if [ "${_force}" -ne 1 ] && [ -e "${_out}" ]; then
    rm -f "${_tmp}"; _forget
    _err "${_out} appeared during the run; not overwriting it (pass --force)."
    _audit
    exit 1
fi
# mktemp created the staging file 0600; deliver it with the mode a new file gets under this
# umask (0666 & ~umask), as `touch` would.
_um="$(umask)"
case "${_um}" in ''|*[!0-7]*) _um=022 ;; esac
chmod "$(printf '%o' $(( 0666 & ~0${_um} )))" "${_tmp}" 2>/dev/null || true
if ! mv -f -- "${_tmp}" "${_out}" 2>/dev/null; then
    rm -f "${_tmp}"; _forget
    _err "could not write ${_out}"
    _audit
    exit 3
fi

# Pixel size: `file` first, then sips.
_size="$(file -b -- "${_out}" 2>/dev/null | sed -n -E 's/.*[^0-9]([0-9]+) ?x ?([0-9]+).*/\1x\2/p' | head -n 1)"
if [ -z "${_size}" ] && command -v sips >/dev/null 2>&1; then
    _w="$(sips -g pixelWidth "${_out}" 2>/dev/null | sed -n 's/.*pixelWidth: *//p')"
    _h="$(sips -g pixelHeight "${_out}" 2>/dev/null | sed -n 's/.*pixelHeight: *//p')"
    [ -n "${_w}" ] && [ -n "${_h}" ] && _size="${_w}x${_h}"
fi

_forget
printf 'image: %s\n' "${_out}"
printf 'size: %s\n' "${_size:-unknown}"
[ -n "${_note}" ] && printf 'note: %s\n' "${_note}"
printf 'prompt sent:\n%s\n' "${_wrapped}"
_audit
exit 0

#!/bin/bash
# consult-dispatch.sh — the ONLY sender panel and second-opinion may use for cross-family
# content. It refuses to send unless the user approved this exact package.
#
#   consult-dispatch.sh prepare <codex|gemini> <package-file>
#       The package's FIRST line must be the provider's destination line, exactly
#       `Destination: Codex (OpenAI)` or `Destination: Gemini (Google)`. Freeze the package
#       and print its digest plus the exact AskUserQuestion to use; in warn mode
#       (consultation.egress_consent: "warn") print instead a disclosure to show in chat,
#       starting `consent enforcement is OFF`, and the send command.
#   consult-dispatch.sh send <digest> [--model <name>]
#       Send the frozen package read-only, if and only if a fresh, unused approval receipt
#       for <digest> exists in this conversation (written by
#       hooks/egress-consent-receipt-hook.sh from the user's answer). The provider (codex
#       or gemini) is read from the package's own destination line, never from an argument.
#       Gemini runs through `agy` locked down (hooks/lib/agy-headless.sh); its output ends
#       with a `tools called:` line and a WARNING for any non-read-only tool that completed.
#
#   consult-dispatch.sh providers [--named <name>]
#       List the eligible providers, one `<name> available` or `<name> unavailable (<reason>)`
#       line each: the opt-in list consultation.providers (default ["codex"]) plus --named.
#       An invalid list or unknown name is announced on a `note:` line. Sends nothing.
#
# Exit codes: 0 sent · 2 usage/unsupported · 3 CANNOT VERIFY · 4 NOT APPROVED ·
#             5 MAY HAVE SENT · 6 secret-scan findings
#
# Refuses when it cannot verify — a deliberate, argued exception to this repo's
# fail-open convention (#198): the question here is authorisation, the scope is only this
# consultation, and the action is optional. The escape hatch is the announced
# `consultation.egress_consent: "warn"` setting in ~/.claude/skill-config.json.
# There is intentionally NO environment override for the codex or gitleaks binaries:
# one that changes what runs, or skips the scan, would itself be a bypass.
#
# Receipts are agent-writable files: this stops a model that SKIPS the ask, not one that
# forges a receipt. Design: openspec/changes/archive/2026-09-17-egress-consent-dispatcher/design.md
# The model's shell is zsh on macOS; this script is bash-only (unmatched globs are fatal in
# zsh). Re-exec rather than misbehave when someone runs `zsh consult-dispatch.sh`.
if [ -z "${BASH_VERSION:-}" ]; then
    exec /bin/bash "$0" "$@"
fi
set -u

_err() { printf 'consult-dispatch: %s\n' "$*" >&2; }
_usage() {
    _err "usage: consult-dispatch.sh prepare <provider> <package-file>"
    _err "       consult-dispatch.sh send <digest> [--model <name>]"
    _err "       consult-dispatch.sh providers [--named <name>]"
    exit 2
}
_cannot() {
    _err "CANNOT VERIFY: $1 — nothing was sent. This is not a missing approval: asking the user again will not help.${2:+ $2}"
    exit 3
}
_not_approved() {
    _err "NOT APPROVED: $1 — nothing was sent."
    exit 4
}

_ROOT="${CLAUDE_PLUGIN_ROOT:-}"
if [ -z "${_ROOT}" ]; then
    _ROOT="$(cd "$(dirname "$0")/.." 2>/dev/null && pwd)" || _ROOT=""
fi
# shellcheck source=/dev/null
if ! { . "${_ROOT}/hooks/lib/egress-consent.sh" 2>/dev/null \
        && command -v egress_digest_stdin >/dev/null 2>&1 \
        && . "${_ROOT}/hooks/lib/session-token.sh" 2>/dev/null \
        && command -v resolve_own_session_token_strict >/dev/null 2>&1; }; then
    _cannot "consent libraries not loadable under ${_ROOT:-<no plugin root>}"
fi

_own_token() {
    local _t
    _t="$(resolve_own_session_token_strict)" && egress_valid_token "${_t}" && { printf '%s' "${_t}"; return 0; }
    return 1
}
_NO_IDENTITY="no session identity for this conversation (CLAUDE_CODE_SESSION_ID is unset or has no transcript); the shared session token is never used here because it can name another conversation's approval"

# The provider is bound into the package bytes by its first line, so an approval of a
# digest names exactly one vendor. Exact byte match (a CR, trailing space or other case
# does not match); prints codex or gemini, else nothing.
_package_provider() {
    local _l=""
    IFS= read -r _l < "$1" 2>/dev/null || [ -n "${_l}" ] || return 0
    case "${_l}" in
        "Destination: Codex (OpenAI)") printf 'codex' ;;
        "Destination: Gemini (Google)") printf 'gemini' ;;
    esac
    return 0
}

# enforce (default) or warn, from ~/.claude/skill-config.json; anything else enforces.
_consent_mode() {
    local _v
    if [ -f "${HOME}/.claude/skill-config.json" ]; then
        _v="$(jq -r '.consultation.egress_consent // "enforce"' "${HOME}/.claude/skill-config.json" 2>/dev/null)"
        [ "${_v}" = "warn" ] && { printf 'warn'; return 0; }
    fi
    printf 'enforce'
}

_prepare() {
    [ $# -eq 2 ] || _usage
    local _prov="$1" _file="$2" _tok _d _pkg _tmp _name _vendor _mode_note _bytes
    case "${_prov}" in
        codex) _name="Codex"; _vendor="OpenAI"
               _mode_note="Codex runs read-only but its sandbox can still read other files on this machine" ;;
        gemini) _name="Gemini"; _vendor="Google"
               _mode_note="Gemini runs with writes, commands and URL fetches denied, but can still search the web; the names and descriptions of the skills in ~/.agents/skills are also sent" ;;
        *)
            _err "unsupported provider '${_prov}' (supported: codex, gemini) — nothing was prepared. Ask the user how to proceed."
            exit 2 ;;
    esac
    if [ ! -f "${_file}" ] || [ ! -r "${_file}" ] || [ -z "$(cat "${_file}" 2>/dev/null)" ]; then
        _err "package file missing, unreadable, empty or blank: ${_file}"
        exit 2
    fi
    if [ "$(_package_provider "${_file}")" != "${_prov}" ]; then
        _err "the package's first line must be exactly the destination line for ${_prov} (\"Destination: ${_name} (${_vendor})\", no other spacing, case or line ending) — nothing was prepared. The destination line is what binds an approval to one vendor."
        exit 2
    fi
    # NUL, and anything that can hide or reorder text in a rendered preview: the user
    # would otherwise approve bytes they could not see.
    if ! LC_ALL=C tr -d '\000' < "${_file}" | cmp -s - "${_file}"; then
        _err "package contains NUL bytes; only text packages can be shown to the user and sent."
        exit 2
    fi
    egress_has_hidden_chars < "${_file}"
    case $? in
        0) _err "package contains characters that could hide or reorder text in the user's preview (control characters other than tab/newline, DEL, C1 controls, or bidi overrides)."
           exit 2 ;;
        1) ;;
        *) _cannot "could not check the package for hidden characters (grep unavailable)" ;;
    esac
    # A package the preview cannot carry byte-for-byte could never be approved; say so now
    # rather than looping on "paste it verbatim". Skipped when iconv is unavailable.
    if command -v iconv >/dev/null 2>&1 && ! iconv -f UTF-8 -t UTF-8 < "${_file}" > /dev/null 2>&1; then
        _err "package is not valid UTF-8, so it cannot be shown to the user verbatim."
        exit 2
    fi
    _tok="$(_own_token)" || _cannot "${_NO_IDENTITY}"
    # Freeze FIRST, then hash the frozen copy: the digest must describe the bytes that
    # will be sent, not a file the caller may still be writing.
    _tmp="${HOME}/.claude/.skill-egress-pkg-${_tok}.preparing.$$"
    egress_write_atomic "${_tmp}" < "${_file}" || _cannot "could not freeze the package under ${HOME}/.claude"
    _d="$(egress_digest_stdin < "${_tmp}")"
    if ! egress_valid_digest "${_d}"; then
        rm -f "${_tmp}"
        _cannot "could not hash the package (no shasum or sha256sum)"
    fi
    _pkg="$(egress_pkg_path "${_tok}" "${_d}")"
    mv -f "${_tmp}" "${_pkg}" 2>/dev/null || { rm -f "${_tmp}"; _cannot "could not freeze the package at ${_pkg}"; }
    _bytes="$(wc -c < "${_pkg}" | tr -d ' ')"
    if [ "$(_consent_mode)" = "warn" ]; then
        cat <<EOF
consent enforcement is OFF (egress_consent=warn in ~/.claude/skill-config.json) — there is no approval step; show this disclosure in chat, then send.
provider: ${_prov}
mode: ${_mode_note}
bytes: ${_bytes}
headings:
$(grep '^#' "${_pkg}" 2>/dev/null | sed 's/^/  /')
digest: ${_d}
frozen package: ${_pkg}
  (this exact text is what will be sent; trailing newlines aside, nothing may differ)

Send only if the user's own message asked for another model's view; being routed here is not enough.
  bash "${_ROOT}/scripts/consult-dispatch.sh" send ${_d}
EOF
        return 0
    fi
    cat <<EOF
digest: ${_d}
frozen package: ${_pkg}
  (this exact text is what will be sent; trailing newlines aside, nothing may differ)

Now ask the user with AskUserQuestion — exactly ONE question, single-select:
  question: "<one line: what is sent, to ${_name} / ${_vendor}> [egress-consent:${_d}]"
  option 1: label "${EGRESS_DECLINE_LABEL}"   (no preview) — FIRST, so the default declines
  option 2: label "${EGRESS_APPROVE_LABEL}"  preview: the COMPLETE package text, verbatim
The marker goes in the question text only. Never pre-fill answers or annotations.
The preview must be the whole package; say in the question that ${_mode_note}.
Asking again about this package withdraws any earlier, unused approval of it.

After the user chooses "${EGRESS_APPROVE_LABEL}":
  bash "${_ROOT}/scripts/consult-dispatch.sh" send ${_d}
EOF
}

# `providers [--named <name>]`: which providers a skill may use when the user named none.
# Only the opt-in list (consultation.providers, default ["codex"]) plus an explicitly named
# provider. Sends nothing, reads no receipts. Availability is probed now, never cached.
_provider_status() {
    local _rc=0
    case "$1" in
        codex) command -v codex >/dev/null 2>&1 && printf 'codex available\n' || printf 'codex unavailable (codex not installed)\n' ;;
        gemini)
            # shellcheck source=/dev/null
            if ! { . "${_ROOT}/hooks/lib/agy-headless.sh" 2>/dev/null && command -v agy_ready >/dev/null 2>&1; }; then
                printf 'gemini unavailable (agy library not loadable)\n'; return 0
            fi
            agy_ready || _rc=$?
            case "${_rc}" in
                0) printf 'gemini available\n' ;;
                13) printf 'gemini unavailable (agy not installed)\n' ;;
                *) printf 'gemini unavailable (not signed in)\n' ;;
            esac ;;
    esac
    return 0
}

_providers() {
    local _named="" _cfg="${HOME}/.claude/skill-config.json" _r="" _list="" _p _seen=" "
    while [ $# -gt 0 ]; do
        case "$1" in
            --named) [ $# -ge 2 ] || _usage; _named="$2"; shift 2 ;;
            *) _usage ;;
        esac
    done
    if [ -f "${_cfg}" ] && command -v jq >/dev/null 2>&1; then
        # One jq call reads egress_consent and providers together: line 1 is the consent
        # mode, line 2 "absent", "invalid", or the validated, de-duplicated names.
        _r="$(jq -r 'def known: . == "codex" or . == "gemini";
            (try .consultation.egress_consent catch null) as $m
            | (try .consultation.providers catch "bad") as $p
            | ($m // "enforce"),
              (if $p == null then "absent"
               elif ($p | type) == "array" and ($p | length) > 0 and ($p | all(.[]; type == "string" and known))
               then ($p | reduce .[] as $x ([]; if index($x) then . else . + [$x] end) | join(" "))
               else "invalid" end)' "${_cfg}" 2>/dev/null)" || _r=""
        _list="$(printf '%s\n' "${_r}" | sed -n '2p')"
        [ -n "${_list}" ] || _list="invalid"
    else
        _list="absent"
    fi
    case "${_list}" in
        absent) _list="codex" ;;
        invalid) printf 'note: consultation.providers is invalid; using ["codex"]\n'; _list="codex" ;;
    esac
    case "${_named}" in
        '') ;;
        codex|gemini) case " ${_list} " in *" ${_named} "*) ;; *) _list="${_list} ${_named}" ;; esac ;;
        *) printf "note: unknown provider '%s'\n" "${_named}" ;;
    esac
    for _p in ${_list}; do
        case "${_seen}" in *" ${_p} "*) continue ;; esac
        _seen="${_seen}${_p} "
        _provider_status "${_p}"
    done
    return 0
}

_ISO=""
_OUT=""
_KEEP_OUT=false
_cleanup() {
    [ -n "${_ISO}" ] && rm -rf "${_ISO}" 2>/dev/null
    [ "${_KEEP_OUT}" = "true" ] || { [ -n "${_OUT}" ] && rm -rf "${_OUT}" 2>/dev/null; }
    return 0
}
trap _cleanup EXIT

# The tools a consult may complete without a warning (design step 7). An allowlist, because
# agy's step_update tool names differ from its init.tools names. Only search_web (which no
# deny rule blocks): the workspace is empty, so no legitimate consult needs a read tool.
_AGY_CONSULT_ALLOW="search_web"

# Runs after the approval is claimed, from the isolated directory, on the verified private
# copy already wrapped in ${_OUT}/message.json. Always exits: 0 sent, 5 MAY HAVE SENT.
_send_gemini() {
    local _m="${1:-gemini-4-neon-high}" _ev="${_OUT}/agy.ndjson" _arc _cid _ok=false
    [ -n "${_m}" ] || _m="gemini-4-neon-high"
    ( cd "${_ISO}" && env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE -u GIT_OBJECT_DIRECTORY \
        agy --model "${_m}" --settings "$(agy_lockdown_settings)" --disable-slash-commands \
        --print-timeout 10m --input-format stream-json --output-format stream-json ) \
        < "${_OUT}/message.json" > "${_ev}" 2> "${_OUT}/agy.log"
    _arc=$?
    # Success needs agy's own exit 0 AND a SUCCESS result with a non-empty response: an
    # interrupted run (e.g. print_timeout, exit 3) may carry a partial result.
    if [ "${_arc}" -eq 0 ] && agy_result_ok "${_ev}"; then
        # Not agy_event_field: it keeps only the first line of a value.
        jq -R 'fromjson? // empty' "${_ev}" 2>/dev/null \
            | jq -rs '[.[] | objects | select(.event == "result") | .result
                       | select(.status == "SUCCESS") | .response | strings | select(. != "")] | first // empty' \
                > "${_OUT}/answer.md" 2>/dev/null
        [ -s "${_OUT}/answer.md" ] && _ok=true
    fi
    # Delete the saved conversation whatever the outcome, when its id is known.
    _cid="$(agy_conversation_id "${_ev}")"
    [ -n "${_cid}" ] || _cid="$(agy_event_field "${_ev}" result '.result.conversation_id')"
    case "${_cid}" in
        '') _err "note: no agy conversation id was seen, so no saved conversation was deleted." ;;
        -*|*[!A-Za-z0-9_-]*) _err "note: unexpected agy conversation id, not deleted: ${_cid}" ;;
        *) agy_forget_conversation "${_cid}" "${_ISO}" >&2 ;;
    esac
    if [ "${_ok}" = "true" ]; then
        printf 'sent to gemini (locked down, isolated working directory)\n'
        printf 'answer: %s\n' "${_OUT}/answer.md"
        printf 'run directory (session scratch; delete with: rm -rf %s)\n' "${_OUT}"
        # shellcheck disable=SC2086 # the allowlist is a fixed word list
        agy_tool_audit "${_ev}" ${_AGY_CONSULT_ALLOW}
        exit 0
    fi
    _err "MAY HAVE SENT: agy exited ${_arc} without a complete answer; the package may already have left this machine. Events: ${_ev}; log: ${_OUT}/agy.log. The approval was used; a retry needs the user's approval again."
    # shellcheck disable=SC2086
    agy_tool_audit "${_ev}" ${_AGY_CONSULT_ALLOW}
    exit 5
}

_send() {
    [ $# -ge 1 ] || _usage
    local _d="$1" _model="" _tok _pkg _copy _pd _grc _mode _v _now _r _ts _ask _veto _claimed="" _tmpd _rc _prov
    shift
    while [ $# -gt 0 ]; do
        case "$1" in
            --model) [ $# -ge 2 ] || _usage; _model="$2"; shift 2 ;;
            *) _usage ;;
        esac
    done
    egress_valid_digest "${_d}" || _usage
    case "${_model}" in
        -*|*[!A-Za-z0-9._-]*) _err "invalid model name: ${_model}"; exit 2 ;;
    esac

    command -v jq >/dev/null 2>&1 || _cannot "jq is unavailable, so approval receipts cannot be read" "Install jq, or run codex yourself outside the plugin."
    _tok="$(_own_token)" || _cannot "${_NO_IDENTITY}"
    _pkg="$(egress_pkg_path "${_tok}" "${_d}")"
    [ -f "${_pkg}" ] || _not_approved "no prepared package for digest ${_d} in this conversation (run prepare first)"

    # Private working space BEFORE anything is claimed, so a failure here costs no approval.
    _tmpd="$(cd "${TMPDIR:-/tmp}" 2>/dev/null && pwd -P)" \
        || _cannot "the temporary directory ${TMPDIR:-/tmp} is not usable"
    _ISO="$(mktemp -d "${_tmpd}/consult-iso.XXXXXX" 2>/dev/null)" || _ISO=""
    _OUT="$(mktemp -d "${_tmpd}/consult-run.XXXXXX" 2>/dev/null)" || _OUT=""
    { [ -n "${_ISO}" ] && [ -n "${_OUT}" ] && chmod 0700 "${_ISO}" "${_OUT}"; } \
        || _cannot "could not create private scratch directories under ${_tmpd}"

    # Read the frozen package exactly ONCE. Everything after this point — digest check,
    # secret scan, send — uses the private copy, so nothing can change in between.
    _copy="${_OUT}/package"
    egress_write_atomic "${_copy}" < "${_pkg}" || _cannot "could not copy the frozen package"
    _pd="$(egress_digest_stdin < "${_copy}")"
    egress_valid_digest "${_pd}" || _cannot "could not hash the package (no shasum or sha256sum)"
    [ "${_pd}" = "${_d}" ] \
        || _cannot "the frozen package no longer matches its digest (it was modified after prepare)" "Prepare the package again; the user must approve the new one."

    # The vendor is the one the user approved: the destination line of the verified copy.
    # No argument can choose it. Binary checks sit here, before any approval is claimed.
    _prov="$(_package_provider "${_copy}")"
    case "${_prov}" in
        codex)
            command -v codex >/dev/null 2>&1 || { _err "codex CLI not found — nothing was sent. Ask the user how to proceed."; exit 2; } ;;
        gemini)
            command -v agy >/dev/null 2>&1 || { _err "agy CLI not found — nothing was sent. Ask the user how to proceed."; exit 2; }
            # shellcheck source=/dev/null
            { . "${_ROOT}/hooks/lib/agy-headless.sh" 2>/dev/null \
                && command -v agy_lockdown_settings >/dev/null 2>&1 \
                && command -v agy_tool_audit >/dev/null 2>&1 \
                && command -v agy_ready >/dev/null 2>&1; } \
                || _cannot "the agy library is not loadable under ${_ROOT}"
            # Signed out: refuse now, so the approval is not spent on a run that cannot start.
            _rc=0; agy_ready || _rc=$?
            case "${_rc}" in
                0) ;;
                13) _err "agy CLI not found — nothing was sent. Ask the user how to proceed."; exit 2 ;;
                *) _err 'agy is not signed in — run `agy login`; nothing was sent.'; exit 2 ;;
            esac
            # The package goes on stdin as one stream-json user message, never in argv.
            agy_wrap_message < "${_copy}" > "${_OUT}/message.json" 2>/dev/null && [ -s "${_OUT}/message.json" ] \
                || _cannot "could not wrap the package for agy (jq failed)" ;;
        *)
            _err "the package has no recognised destination line, so it names no provider — nothing was sent. Prepare it again with a destination line."
            exit 2 ;;
    esac

    # The provider could load AGENTS.md or other git context from an enclosing repository —
    # content the user never saw in the preview. Checked once the provider is known, so the
    # refusal names it; still before any approval is claimed.
    if command -v git >/dev/null 2>&1 \
        && env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_CEILING_DIRECTORIES -u GIT_DISCOVERY_ACROSS_FILESYSTEM \
            git -C "${_ISO}" rev-parse --git-dir > /dev/null 2>&1; then
        if [ "${_prov}" = "gemini" ]; then _v="Gemini (agy)"; else _v="Codex"; fi
        _cannot "the isolated directory ${_ISO} is inside a git repository (TMPDIR=${_tmpd}); ${_v} could load that repository's context" "Point TMPDIR outside any repository."
    fi

    if command -v gitleaks >/dev/null 2>&1; then
        # From the empty isolated directory, without config overrides, ignoring inline
        # `gitleaks:allow` comments and any .gitleaksignore: each of those would otherwise
        # let the package itself, the caller's tree, or the environment silence the scan.
        ( cd "${_ISO}" && env -u GITLEAKS_CONFIG -u GITLEAKS_CONFIG_TOML \
            gitleaks stdin --no-banner --redact --exit-code 3 --ignore-gitleaks-allow \
                --gitleaks-ignore-path "${_ISO}" < "${_copy}" > /dev/null 2>&1 )
        _grc=$?
        case "${_grc}" in
            0) ;;
            3) _err "SECRET SCAN FINDINGS: gitleaks flagged the package — nothing was sent and the approval was not used. Remove the secret, prepare again, and ask the user again."
               exit 6 ;;
            *) _cannot "gitleaks failed to run (exit ${_grc})" ;;
        esac
    else
        _err "note: gitleaks is not installed — this package was NOT secret-scanned."
    fi

    _mode="$(_consent_mode)"

    if [ "${_mode}" = "warn" ]; then
        _err "consent enforcement is OFF (egress_consent=warn in ~/.claude/skill-config.json) — sending WITHOUT checking for the user's approval."
    else
        _veto="$(egress_veto_ts "${_tok}" "${_d}")"
        _now="$(date +%s 2>/dev/null)"
        case "${_now}" in ''|*[!0-9]*) _cannot "clock unavailable, so approval freshness cannot be checked" ;; esac
        for _r in "$(egress_receipt_path "${_tok}" "${_d}" "")"*; do
            [ -f "${_r}" ] || continue
            case "${_r}" in *.consumed|*.revoked|*.tmp.*) continue ;; esac
            read -r _ts _ask <<EOF
$(jq -r --arg d "${_d}" 'select(type == "object" and .digest == $d) | "\(.ts | numbers | floor) \(.ask_ms | numbers | floor)"' "${_r}" 2>/dev/null)
EOF
            case "${_ts}" in ''|*[!0-9]*) continue ;; esac
            case "${_ask:-}" in ''|*[!0-9]*) continue ;; esac
            # A decline answered after this question was asked wins, whatever order the
            # harness delivered the answers in.
            [ "${_ask}" -gt "${_veto}" ] || continue
            [ $(( _now - _ts )) -le "${EGRESS_RECEIPT_TTL}" ] || continue
            [ $(( _ts - _now )) -le 60 ] || continue
            # Only a successful rename authorises a send: two concurrent sends cannot
            # both claim one approval.
            if mv "${_r}" "${_r}.consumed" 2>/dev/null; then
                _claimed="${_r}"
                break
            fi
        done
        # Re-check AFTER claiming: a decline answered while this loop ran must still win.
        if [ -n "${_claimed}" ] && [ "${_ask}" -le "$(egress_veto_ts "${_tok}" "${_d}")" ]; then
            mv "${_claimed}.consumed" "${_claimed}.revoked" 2>/dev/null
            _not_approved "the user declined this package after the approval was given"
        fi
        [ -n "${_claimed}" ] || _not_approved "no fresh, unused approval for digest ${_d}. Approvals come only from the user's answer to the consent question, expire after 15 minutes, and authorise one send. Ask the user again with the consent question from 'prepare'"
    fi

    _KEEP_OUT=true
    if [ "${_prov}" = "gemini" ]; then
        _send_gemini "${_model}"
        exit 5   # not reached: _send_gemini always exits; never fall through to codex
    fi
    [ "${_prov}" = "codex" ] || exit 5   # not reached: the provider was checked before the claim

    # Everything Codex loads on its own is egress the preview never showed. Measured live
    # 2026-09-16: from an empty directory a plain `codex exec` still ran 18 user/plugin
    # hooks and started MCP servers. These flags removed both while still reaching the
    # model. A global ~/.codex/AGENTS.md is NOT known to be excluded (residual risk).
    ( cd "${_ISO}" && env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE -u GIT_OBJECT_DIRECTORY \
        codex exec -s read-only -C "${_ISO}" --skip-git-repo-check --ephemeral \
        --ignore-user-config --disable hooks --disable plugins --disable memories --disable apps \
        -o "${_OUT}/answer.md" ${_model:+-m "${_model}"} - ) < "${_copy}" > "${_OUT}/codex.log" 2>&1
    _rc=$?
    if [ "${_rc}" -eq 0 ] && [ -s "${_OUT}/answer.md" ]; then
        printf 'sent to codex (read-only, isolated working directory)\n'
        printf 'answer: %s\n' "${_OUT}/answer.md"
        printf 'run directory (session scratch; delete with: rm -rf %s)\n' "${_OUT}"
        exit 0
    fi
    _err "MAY HAVE SENT: codex exited ${_rc} without a complete answer; the package may already have left this machine. Log: ${_OUT}/codex.log. The approval was used; a retry needs the user's approval again."
    exit 5
}

case "${1:-}" in
    prepare) shift; _prepare "$@" ;;
    send) shift; _send "$@" ;;
    providers) shift; _providers "$@" ;;
    *) _usage ;;
esac

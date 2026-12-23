#!/usr/bin/env bash
# dryrun.sh - the no-model dry run of the frontend uptake pre-registration (#412 follow-up).
#
#   dryrun.sh <arms-dir> <items.jsonl> <out-dir>
#
# For each arm (U0 U1 U2 under <arms-dir>) and each item ({"id","fixture","text","stratum"}), runs
# that arm's hooks/skill-activation-hook.sh with the item text plus run.py's suffix ("\n\n" + SUFFIX) as the prompt, in the arm's prepared
# HOME, from a git-committed working copy of the item's fixture (fixtures/<fixture>/, as run.py
# prepares one). No model runs. Writes <out>/<arm>/<id>.txt (the routing block: the hook's
# additionalContext from SKILL ACTIVATION on, no newline added; empty when none rendered) and
# <out>/summary.tsv, one line per (item, arm):
#   <id> TAB <arm> TAB listed_fd TAB v1_match TAB competing_domain TAB cosuggest_sha
#   listed_fd        1 when the block has a `frontend-design -> Skill(` line
#   v1_match         1 when the frontend-design V1 trigger (docs/plans/2026-10-31-frontend-hint-variants.json,
#                    routes.frontend-design.V1[0]) matches the lowercased item text under the hook's own
#                    positional scan; arm-independent, since the real arms carry V0 triggers
#   competing_domain 1 when the block lists another skill whose role is domain in that arm's registry
#   cosuggest_sha    sha256 of the block with the plugin root replaced by ${CLAUDE_PLUGIN_ROOT} (run.py routing_sha), `none` when no block rendered
#
# HOMEs: prepared fresh under <out>/homes with `arms.py homes`, unless UPTAKE_DRYRUN_HOMES names an
# existing dir of prepared HOMEs (one subdir per arm), used as-is. UPTAKE_VARIANTS overrides the
# variants file. Each hook call gets a fresh session_id and transcript path, and the routing state a
# previous call left in the HOME is deleted first, so no item can see another's sticky-repeat state.
#
# Exit: 0 clean; 1 an item fails v1_match, or a ui-cap item has competing_domain=0 in U0; 2 bad
# input or an output dir inside a git repository (the snapshots are regenerated, never committed).
# Bash 3.2 compatible. Outputs are mode 0600 (dirs 0700); stdout prints counts only.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
ARMS=(U0 U1 U2)
SUFFIX_MARK="SKILL ACTIVATION"

if [ "$#" -ne 3 ]; then
    echo "usage: dryrun.sh <arms-dir> <items.jsonl> <out-dir>" >&2
    exit 2
fi
ARMS_DIR="$1"; ITEMS="$2"; OUT="$3"
command -v jq > /dev/null 2>&1 || { echo "dryrun.sh: jq is required" >&2; exit 2; }
[ -d "${ARMS_DIR}" ] || { echo "dryrun.sh: no arms dir ${ARMS_DIR}" >&2; exit 2; }
[ -f "${ITEMS}" ] || { echo "dryrun.sh: no items file ${ITEMS}" >&2; exit 2; }
for a in "${ARMS[@]}"; do
    [ -f "${ARMS_DIR}/${a}/hooks/skill-activation-hook.sh" ] || { echo "dryrun.sh: arm ${a} has no activation hook" >&2; exit 2; }
done
ARMS_DIR="$(cd "${ARMS_DIR}" && pwd)"
case "${ITEMS}" in /*) ;; *) ITEMS="$(pwd)/${ITEMS}" ;; esac
case "${OUT}" in /*) ;; *) OUT="$(pwd)/${OUT}" ;; esac

# The output holds item text and routing blocks: refuse a directory inside any git repository.
if ! PYTHONDONTWRITEBYTECODE=1 python3 - "${OUT}" "${HERE}" <<'PY'
import os, sys
sys.path.insert(0, os.path.join(sys.argv[2], "..", "real-prompt-replay"))
from extract import refuse_repo_path
sys.exit(2 if refuse_repo_path(sys.argv[1]) else 0)
PY
then
    exit 2
fi
umask 077
mkdir -p "${OUT}" || exit 2
chmod 700 "${OUT}" 2> /dev/null

VARIANTS="${UPTAKE_VARIANTS:-${HERE}/../../../docs/plans/2026-10-31-frontend-hint-variants.json}"
V1_RE="$(jq -r '.routes["frontend-design"].V1[0] // empty' "${VARIANTS}" 2> /dev/null)"
[ -n "${V1_RE}" ] || { echo "dryrun.sh: no frontend-design V1 trigger in ${VARIANTS}" >&2; exit 2; }

n_items="$(jq -s 'length' "${ITEMS}" 2> /dev/null)" || n_items=""
case "${n_items}" in ''|0|*[!0-9]*) echo "dryrun.sh: ${ITEMS} holds no items" >&2; exit 2 ;; esac

if [ -n "${UPTAKE_DRYRUN_HOMES:-}" ]; then
    HOMES="${UPTAKE_DRYRUN_HOMES}"
else
    HOMES="${OUT}/homes"
    PYTHONDONTWRITEBYTECODE=1 python3 "${HERE}/arms.py" homes --arms "${ARMS_DIR}" --out "${HOMES}" > /dev/null || { echo "dryrun.sh: arms.py homes failed" >&2; exit 2; }
fi
for a in "${ARMS[@]}"; do
    [ -d "${HOMES}/${a}/.claude" ] || { echo "dryrun.sh: no prepared HOME for ${a} under ${HOMES}" >&2; exit 2; }
    mkdir -p "${OUT}/${a}"
done
HOMES="$(cd "${HOMES}" && pwd)"

# v1_scan <lowercased prompt>: 0 when V1 matches it the way the hook's _score_skills trigger scan
# does (a whole-word hit, or a hit touching a word boundary on one side; a hit interior to a word
# on both sides is an accident and does not count). Copied from the hook's scan, not re-invented.
v1_scan() {
    local P="$1" _scan _offset=0 _best=0 matched _pre _abs _aft _left_ok _right_ok _skip
    _scan="${P}"
    [[ "${P}" =~ ${V1_RE} ]] || return 1
    while true; do
        matched="${BASH_REMATCH[0]}"
        [[ -z "${matched}" ]] && break
        _pre="${_scan%%"${matched}"*}"
        _abs=$((_offset + ${#_pre}))
        _aft=$((_abs + ${#matched}))
        _left_ok=1
        [[ "${_abs}" -gt 0 ]] && [[ "${P:$((_abs-1)):1}" =~ [a-z0-9_.] ]] && _left_ok=0
        _right_ok=1
        [[ "${_aft}" -lt "${#P}" ]] && [[ "${P:${_aft}:1}" =~ [a-z0-9_.] ]] && _right_ok=0
        if [[ "${_left_ok}" -eq 1 ]] && [[ "${_right_ok}" -eq 1 ]]; then
            _best=30
            break
        fi
        if [[ "${_left_ok}" -eq 1 ]] || [[ "${_right_ok}" -eq 1 ]]; then
            _best=10
        fi
        _skip=$((${#_pre} + 1))
        _scan="${_scan:${_skip}}"
        _offset=$((_offset + _skip))
        [[ -z "${_scan}" ]] && break
        [[ "${_scan}" =~ ${V1_RE} ]] || break
    done
    [ "${_best}" -gt 0 ]
}

# The run suffix and the hashed form of a block come from run.py, so the two cannot drift: the live
# prompt is text + "\n\n" + SUFFIX, and routing_sha256 is over the block with the plugin root replaced
# by ${CLAUDE_PLUGIN_ROOT} (run.canon_routing). sha_of <arm plugin root> reads the block on stdin.
SUFFIX="$(PYTHONDONTWRITEBYTECODE=1 python3 -c 'import importlib.util as u, sys
s = u.spec_from_file_location("uptake_run", sys.argv[1]); m = u.module_from_spec(s); s.loader.exec_module(m)
sys.stdout.write(m.SUFFIX)' "${HERE}/run.py")" || SUFFIX=""
[ -n "${SUFFIX}" ] || { echo "dryrun.sh: cannot read SUFFIX from run.py" >&2; exit 2; }
sha_of() {
    PYTHONDONTWRITEBYTECODE=1 python3 -c 'import importlib.util as u, sys
s = u.spec_from_file_location("uptake_run", sys.argv[1]); m = u.module_from_spec(s); s.loader.exec_module(m)
sys.stdout.write(m.routing_sha(sys.stdin.buffer.read().decode("utf-8", "replace"), [sys.argv[2]]))' "${HERE}/run.py" "$1"
}

# The PATH the subjects get: no directory holding an executable `cozempic` (arms.child_env).
SAFE_PATH=""
_old_ifs="${IFS}"; IFS=":"
for d in ${PATH}; do
    [ -n "${d}" ] || continue
    [ -x "${d}/cozempic" ] && continue
    SAFE_PATH="${SAFE_PATH}${SAFE_PATH:+:}${d}"
done
IFS="${_old_ifs}"

# clear_state <home>: the routing state a previous call left (all keyed by session token, plus the
# singleton and the prompt counters), so every call starts as a first prompt of a new session.
clear_state() {
    local c="$1/.claude"
    rm -f "${c}"/.skill-composition-state-* "${c}"/.skill-last-invoked-* "${c}"/.skill-prompt-count-* \
          "${c}"/.skill-session-token* "${c}"/.skill-phase-attest-* "${c}"/.sticky-repeat-shown-* 2> /dev/null
    rm -rf "${c}/.sticky-repeat-shadow.d" 2> /dev/null
    return 0
}

# prep_fixture <fixture> <dest>: a git-committed copy of the fixture, as run.py prepares one.
prep_fixture() {
    local fx="${HERE}/fixtures/$1" dest="$2"
    [ -d "${fx}" ] || return 1
    cp -R "${fx}" "${dest}" || return 1
    (
        cd "${dest}" || exit 1
        for v in $(env | sed -n 's/^\(GIT_[A-Za-z_]*\)=.*/\1/p'); do unset "${v}"; done
        export GIT_AUTHOR_NAME=uptake GIT_AUTHOR_EMAIL=uptake@example.invalid GIT_COMMITTER_NAME=uptake \
               GIT_COMMITTER_EMAIL=uptake@example.invalid GIT_AUTHOR_DATE=2026-12-21T00:00:00Z \
               GIT_COMMITTER_DATE=2026-12-21T00:00:00Z GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
        git -c init.defaultBranch=main init -q . > /dev/null 2>&1 \
            && git add -A > /dev/null 2>&1 \
            && git -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q -m fixture > /dev/null 2>&1
    )
}

WORK="$(mktemp -d "${TMPDIR:-/tmp}/uptake-dryrun.XXXXXXXX")" || exit 2
trap 'rm -rf "${WORK}"' EXIT

: > "${OUT}/summary.tsv"
fail_v1=0; fail_cap=0; rows=0; u0_listed=0; u0_items=0
n=0
while [ "${n}" -lt "${n_items}" ]; do
    item="$(jq -c -s ".[${n}]" "${ITEMS}")"
    n=$((n + 1))
    # One jq call per field: item text may hold tabs and newlines, so no joined field is safe.
    id="$(printf '%s' "${item}" | jq -r '.id')"
    fixture="$(printf '%s' "${item}" | jq -r '.fixture')"
    stratum="$(printf '%s' "${item}" | jq -r '.stratum // ""')"
    text="$(printf '%s' "${item}" | jq -r '.text')"
    case "${id}" in ''|*/*|*..*) echo "dryrun.sh: bad item id" >&2; exit 2 ;; esac
    proj="${WORK}/proj-${n}"
    prep_fixture "${fixture}" "${proj}" || { echo "dryrun.sh: no fixture '${fixture}' for item ${id}" >&2; exit 2; }
    prompt="${text}"$'\n\n'"${SUFFIX}"
    lower="$(printf '%s' "${prompt}" | tr '[:upper:]' '[:lower:]')"
    if v1_scan "${lower}"; then v1=1; else v1=0; fi
    [ "${v1}" -eq 0 ] && fail_v1=$((fail_v1 + 1))
    for arm in "${ARMS[@]}"; do
        home="${HOMES}/${arm}"
        clear_state "${home}"
        sid="dryrun-${arm}-${n}-$$-${RANDOM}"
        tpath="${home}/.claude/projects/dryrun/${sid}.jsonl"
        payload="$(jq -nc --arg sid "${sid}" --arg tp "${tpath}" --arg cwd "${proj}" --arg p "${prompt}" \
            '{session_id:$sid, transcript_path:$tp, cwd:$cwd, hook_event_name:"UserPromptSubmit", prompt:$p}')"
        raw="$(cd "${proj}" && printf '%s' "${payload}" | env -i HOME="${home}" PATH="${SAFE_PATH}" \
            LANG="${LANG:-C}" TMPDIR="${TMPDIR:-/tmp}" CLAUDE_PLUGIN_ROOT="${ARMS_DIR}/${arm}" \
            PUSH_GATE_CAPTURE_DISABLE=1 IMPLEMENT_SHADOW_LOG="${home}/.claude/.implement-shadow.jsonl" \
            REVIEW_SHADOW_LOG="${home}/.claude/.review-shadow.jsonl" VERIFY_SHADOW_LOG="${home}/.claude/.verify-shadow.jsonl" \
            bash "${ARMS_DIR}/${arm}/hooks/skill-activation-hook.sh" 2> /dev/null)" || raw=""
        clear_state "${home}"
        ctx="$(printf '%s' "${raw}" | jq -r '.hookSpecificOutput.additionalContext // empty' 2> /dev/null)" || ctx=""
        block=""
        case "${ctx}" in *"${SUFFIX_MARK}"*) block="${ctx#*"${SUFFIX_MARK}"}"; block="${SUFFIX_MARK}${block}" ;; esac
        # printf '%s' keeps the bytes exactly: no newline added (the command substitution above
        # already stripped trailing newlines, as the transcript text carries none for the hash).
        printf '%s' "${block}" > "${OUT}/${arm}/${id}.txt"
        listed=0
        printf '%s\n' "${block}" | grep -Eq '(^|[[:space:]])frontend-design -> Skill\(' && listed=1
        comp=0
        reg="${home}/.claude/.skill-registry-cache.json"
        if [ -n "${block}" ] && [ -f "${reg}" ]; then
            doms="$(jq -r '.skills[]? | select(.role == "domain") | .name' "${reg}" 2> /dev/null)"
            printf '%s\n' "${doms}" | while IFS= read -r dn; do
                [ -n "${dn}" ] && [ "${dn}" != "frontend-design" ] || continue
                printf '%s\n' "${block}" | grep -Fq -- "${dn} -> Skill(" && echo "${dn}"
            done | head -n 1 | grep -q . && comp=1
        fi
        if [ -n "${block}" ]; then sha="$(printf '%s' "${block}" | sha_of "${ARMS_DIR}/${arm}")"; else sha="none"; fi
        printf '%s\t%s\t%s\t%s\t%s\t%s\n' "${id}" "${arm}" "${listed}" "${v1}" "${comp}" "${sha}" >> "${OUT}/summary.tsv"
        rows=$((rows + 1))
        if [ "${arm}" = "U0" ]; then
            u0_items=$((u0_items + 1)); u0_listed=$((u0_listed + listed))
            if [ "${stratum}" = "ui-cap" ] && [ "${comp}" -eq 0 ]; then
                fail_cap=$((fail_cap + 1))
            fi
        fi
    done
    rm -rf "${proj}"
done
chmod 600 "${OUT}/summary.tsv" "${OUT}"/*/*.txt 2> /dev/null

echo "dryrun: items=${n_items} rows=${rows} u0_listed_fd=${u0_listed}/${u0_items} v1_misses=${fail_v1} ui_cap_without_competing_domain=${fail_cap}"
if [ "${fail_v1}" -gt 0 ] || [ "${fail_cap}" -gt 0 ]; then
    exit 1
fi
exit 0

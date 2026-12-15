#!/usr/bin/env bash
# test-gemini-image.sh — scripts/gemini-image.sh generates one image through a locked-down
# agy run and delivers a verified file. agy is a PATH stub that replays the REAL capture
# (openspec/changes/image-generation-skill/captures/) with its conversation id rewritten to a
# fresh one, and writes images under $HOME/.gemini/antigravity-cli/brain/<id>/. HOME is a temp
# dir for every run. No test ever runs the real agy.
set -u
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
. "${SCRIPT_DIR}/test-helpers.sh"
echo "=== test-gemini-image.sh ==="

IMG="${PROJECT_ROOT}/scripts/gemini-image.sh"
assert_file_exists "gemini-image.sh exists" "${IMG}"

T="$(mktemp -d "${TMPDIR:-/tmp}/gemini-image.XXXXXX")" || exit 1
trap 'rm -rf "${T}"' EXIT
H="${T}/home"; mkdir -p "${H}"
W="${T}/work"; mkdir -p "${W}"
CAP="${PROJECT_ROOT}/openspec/changes/image-generation-skill/captures/locked-down-image-generation.ndjson"
CAPID="$(jq -rs '[.[] | select(.event == "init") | .conversation_id] | first' "${CAP}")"

TOOLS="${T}/tools"; mkdir -p "${TOOLS}"
for tool in bash sh cat mv rm cp date basename dirname sed tr cut mkdir chmod stat find head tail wc env \
            mktemp cmp grep printf ln ls rmdir touch file sips od awk sleep; do
    src="$(command -v "${tool}" 2>/dev/null)"; [ -n "${src}" ] && [ -x "${src}" ] && ln -sf "${src}" "${TOOLS}/${tool}"
done
JQD="${T}/jqd"; mkdir -p "${JQD}"; ln -sf "$(command -v jq)" "${JQD}/jq"
STUBS="${T}/stubs"; mkdir -p "${STUBS}"
AREC="${T}/agy-calls"; mkdir -p "${AREC}"
# 1x1 PNG, printf octal escapes (no binary file is committed).
PNG_OCT='\211\120\116\107\015\012\032\012\000\000\000\015\111\110\104\122\000\000\000\001\000\000\000\001\010\006\000\000\000\037\025\304\211\000\000\000\015\111\104\101\124\170\332\143\374\317\300\120\017\000\004\205\001\200\204\251\214\041\000\000\000\000\111\105\116\104\256\102\140\202'
cat > "${STUBS}/agy" <<EOF
#!/bin/bash
if [ "\${1:-}" = "login" ] && [ "\${2:-}" = "--status" ]; then
    exit "\$(cat "${T}/agy.login.rc" 2>/dev/null || echo 0)"
fi
if [ "\${1:-}" = "conversations" ] && [ "\${2:-}" = "clean" ]; then
    printf '%s\n' "\$*" >> "${T}/agy-clean"
    exit "\$(cat "${T}/agy.clean.rc" 2>/dev/null || echo 0)"
fi
n=\$(ls "${AREC}" | wc -l | tr -d ' '); n=\$((n + 1)); d="${AREC}/\${n}"; mkdir -p "\$d"
printf '%s\n' "\$@" > "\$d/argv"; cat > "\$d/stdin"; pwd > "\$d/cwd"; env > "\$d/env"
cid="11111111-2222-3333-4444-\$(printf '%012d' "\$n")"
printf '%s' "\$cid" > "${T}/agy.cid"
ev="${CAP}"; [ -f "${T}/agy.events" ] && ev="${T}/agy.events"
if [ ! -f "${T}/agy.noimage" ]; then
    b="\${HOME}/.gemini/antigravity-cli/brain/\${cid}"
    mkdir -p "\$b/.system_generated/logs/media"
    printf 'OLDER-IMAGE' > "\$b/old_1.jpg"; touch -t 202001010000 "\$b/old_1.jpg"
    printf '${PNG_OCT}' > "\$b/new_2.png"; touch -t 202101010000 "\$b/new_2.png"
    printf 'SYSTEM-COPY' > "\$b/.system_generated/logs/media/sys_3.png"; touch -t 202201010000 "\$b/.system_generated/logs/media/sys_3.png"
fi
sed "s/${CAPID}/\${cid}/g" "\$ev"
if [ -f "${T}/agy.hang" ]; then
    # An interrupted run: the events so far are out, then agy hangs. exec keeps the pid.
    printf '%s' "\$\$" > "${T}/agy.pid"
    exec sleep 20
fi
exit "\$(cat "${T}/agy.rc" 2>/dev/null || echo 0)"
EOF
chmod +x "${STUBS}/agy"
NOAGY="${T}/noagy"; mkdir -p "${NOAGY}"
P_FULL="${STUBS}:${JQD}:${TOOLS}"
P_NOAGY="${NOAGY}:${JQD}:${TOOLS}"

acalls() { ls "${AREC}" | wc -l | tr -d ' '; }
reset() { rm -rf "${AREC:?}"/* "${H:?}"/.gemini "${W:?}"/*; rm -f "${T}/agy.rc" "${T}/agy.events" "${T}/agy.login.rc" "${T}/agy.clean.rc" "${T}/agy-clean" "${T}/agy.noimage" "${T}/agy.cid" "${T}/agy.hang" "${T}/agy.pid"; }
# run <PATH> args... : sets OUT (stdout+stderr) and RC
run() {
    local p="$1"; shift
    OUT="$(cd "${W}" && PATH="${p}" HOME="${H}" /bin/bash "${IMG}" "$@" 2>&1 < /dev/null)"; RC=$?
}
BRAIN() { printf '%s/.gemini/antigravity-cli/brain/%s' "${H}" "$(cat "${T}/agy.cid" 2>/dev/null)"; }

echo "-- delivery --"
reset
run "${P_FULL}" "a flat lighthouse icon" --out "${W}/out.png"
assert_equals "success exits 0" "0" "${RC}"
assert_equals "agy invoked once" "1" "$(acalls)"
assert_equals "newest top-level image is delivered (bytes equal the newer file)" "0" "$(cmp -s "${W}/out.png" "$(BRAIN)/new_2.png"; echo $?)"
assert_equals "delivered file is image/png" "image/png" "$(file --mime-type -b "${W}/out.png")"
assert_contains "image: line printed" "image: ${W}/out.png" "${OUT}"
assert_contains "size: line printed (1x1)" "size: 1x1" "${OUT}"
assert_contains "tools called line printed" "tools called: " "${OUT}"
assert_contains "the audit allows invoke_subagent (no warning)" "invoke_subagent" "${OUT}"
assert_not_contains "no lock-down warning on the capture" "WARNING: lock-down did not hold" "${OUT}"
assert_equals "conversation deleted after copy" "conversations clean -y $(cat "${T}/agy.cid")" "$(cat "${T}/agy-clean" 2>/dev/null)"

echo "-- prompt sent verbatim, prompt only via stdin --"
WRAP='Generate exactly one image with your image tool. Do not run commands or write files. Prompt: a flat lighthouse icon'
assert_contains "prompt sent: label" "prompt sent:" "${OUT}"
assert_contains "exact wrapped message printed" "${WRAP}" "${OUT}"
STDIN1="$(cat "${AREC}/1/stdin")"
assert_equals "stdin is the one-line stream-json message" "${WRAP}" "$(printf '%s' "${STDIN1}" | jq -r '.message.content')"
assert_equals "stdin event is user" "user" "$(printf '%s' "${STDIN1}" | jq -r '.event')"
assert_not_contains "prompt never in argv" "lighthouse" "$(cat "${AREC}/1/argv")"

echo "-- lock-down flags --"
ARGV="$(cat "${AREC}/1/argv")"
LOCK="$(. "${PROJECT_ROOT}/hooks/lib/agy-headless.sh" && agy_lockdown_settings)"
assert_contains "settings passed inline" "${LOCK}" "${ARGV}"
assert_contains "--settings" "--settings" "${ARGV}"
assert_contains "--disable-slash-commands" "--disable-slash-commands" "${ARGV}"
assert_contains "--input-format stream-json" "--input-format
stream-json" "${ARGV}"
assert_contains "--output-format stream-json" "--output-format
stream-json" "${ARGV}"
assert_contains "print timeout default 5m" "--print-timeout
5m" "${ARGV}"
assert_not_contains "no --model by default" "--model" "${ARGV}"
CWD1="$(cat "${AREC}/1/cwd")"
case "${CWD1}" in "${W}"*|"${PROJECT_ROOT}"*) _record_fail "agy runs in an isolated dir" "cwd=${CWD1}" ;; *) _record_pass "agy runs in an isolated dir outside the caller's cwd" ;; esac
assert_equals "isolated dir is not inside a git repo" "no" "$( (cd "${CWD1}" 2>/dev/null && git rev-parse --git-dir >/dev/null 2>&1 && echo yes) || echo no)"
reset
run "${P_FULL}" "x" --out "${W}/o.png" --model gemini-4-neon-high --timeout 90s
ARGV="$(cat "${AREC}/1/argv")"
assert_contains "--model passed when given" "--model
gemini-4-neon-high" "${ARGV}"
assert_contains "--timeout passed through" "--print-timeout
90s" "${ARGV}"
assert_equals "env GIT_DIR is stripped" "0" "$(grep -c '^GIT_DIR=' "${AREC}/1/env")"

echo "-- usage refusals --"
reset
run "${P_FULL}" "" --out "${W}/o.png"
assert_equals "empty prompt is usage (1)" "1" "${RC}"
run "${P_FULL}" "   " --out "${W}/o.png"
assert_equals "blank prompt is usage (1)" "1" "${RC}"
run "${P_FULL}" "p"
assert_equals "missing --out is usage (1)" "1" "${RC}"
printf 'precious' > "${W}/exists.png"
run "${P_FULL}" "p" --out "${W}/exists.png"
assert_equals "existing out refused without --force (1)" "1" "${RC}"
assert_equals "existing out: no agy call" "0" "$(acalls)"
assert_equals "existing out untouched" "precious" "$(cat "${W}/exists.png")"
run "${P_FULL}" "p" --out "${W}/nodir/o.png"
assert_equals "missing parent dir refused (1)" "1" "${RC}"
assert_equals "missing parent: no agy call" "0" "$(acalls)"
run "${P_FULL}" "p" --out "${W}/o.png" --model "bad model"
assert_equals "invalid model name (space) is 1" "1" "${RC}"
run "${P_FULL}" "p" --out "${W}/o.png" --model "-x"
assert_equals "model starting with - is 1" "1" "${RC}"
run "${P_FULL}" "p" --out "${W}/o.png" --timeout "5 minutes"
assert_equals "invalid timeout is 1" "1" "${RC}"
assert_equals "usage errors never reach agy" "0" "$(acalls)"
run "${P_FULL}" "p" --out "${W}/exists.png" --force
assert_equals "--force overwrites (0)" "0" "${RC}"
assert_equals "--force: the new image replaced it" "image/png" "$(file --mime-type -b "${W}/exists.png")"

echo "-- directory --out, staging hygiene --"
reset
mkdir -p "${W}/adir"; ln -s "${W}/adir" "${W}/alink"
run "${P_FULL}" "p" --out "${W}/adir" --force
assert_equals "--out naming a directory is 1 (with --force)" "1" "${RC}"
run "${P_FULL}" "p" --out "${W}/alink"
assert_equals "--out naming a symlink to a directory is 1" "1" "${RC}"
run "${P_FULL}" "p" --out "${W}/alink" --force
assert_equals "symlink to a directory is 1 even with --force" "1" "${RC}"
assert_equals "directory --out: no agy call" "0" "$(acalls)"
assert_equals "directory --out: nothing placed inside it" "0" "$(ls -A "${W}/adir" | wc -l | tr -d ' ')"
reset
printf 'victim' > "${W}/victim"
ln -s "${W}/victim" "${W}/o.png.partial.1"; ln -s "${W}/victim" "${W}/o.png.convert.1"
run "${P_FULL}" "p" --out "${W}/o.png"
assert_equals "pre-planted staging symlinks are not followed" "victim" "$(cat "${W}/victim")"
assert_equals "after success only --out and the planted links remain (no staging litter)" "o.png o.png.convert.1 o.png.partial.1 victim" "$(ls -A "${W}" | tr '\n' ' ' | sed 's/ $//')"
reset
: > "${T}/agy.noimage"
run "${P_FULL}" "p" --out "${W}/o.png"
assert_equals "after a failure the out dir is empty" "0" "$(ls -A "${W}" | wc -l | tr -d ' ')"
reset
run "${P_FULL}" "p" --out "-dash.png"
assert_equals "--out starting with - is not read as an option" "0" "${RC}"
assert_equals "dash-leading out written relative" "image/png" "$(file --mime-type -b -- "${W}/-dash.png")"

echo "-- readiness --"
reset
run "${P_NOAGY}" "p" --out "${W}/o.png"
assert_equals "agy missing is 13" "13" "${RC}"
assert_contains "agy missing gives the documented install line" "curl -fsSL https://antigravity.google/cli/install.sh | bash" "${OUT}"
assert_contains "agy missing then says agy login" "agy login" "${OUT}"
assert_equals "agy missing writes nothing" "no" "$([ -e "${W}/o.png" ] && echo yes || echo no)"
echo 1 > "${T}/agy.login.rc"
run "${P_FULL}" "p" --out "${W}/o.png"
assert_equals "signed out is 11" "11" "${RC}"
assert_contains "signed out names the fix" "agy login" "${OUT}"
assert_equals "signed out: agy not run" "0" "$(acalls)"

echo "-- failures write nothing, delete the conversation --"
reset
: > "${T}/agy.noimage"
run "${P_FULL}" "p" --out "${W}/o.png"
assert_equals "no image is exit 2" "2" "${RC}"
assert_equals "no image: nothing written" "no" "$([ -e "${W}/o.png" ] && echo yes || echo no)"
assert_equals "no image: conversation still deleted" "conversations clean -y $(cat "${T}/agy.cid")" "$(cat "${T}/agy-clean" 2>/dev/null)"
reset
echo 1 > "${T}/agy.rc"
run "${P_FULL}" "p" --out "${W}/o.png"
assert_equals "agy error with no timeout signal is 3" "3" "${RC}"
assert_equals "agy error: nothing written" "no" "$([ -e "${W}/o.png" ] && echo yes || echo no)"
assert_equals "agy error: conversation deleted" "conversations clean -y $(cat "${T}/agy.cid")" "$(cat "${T}/agy-clean" 2>/dev/null)"
reset
jq -c 'if .event == "result" then .result.finished_reason = "print_timeout" else . end' "${CAP}" > "${T}/agy.events"
echo 3 > "${T}/agy.rc"
: > "${T}/agy.noimage"
run "${P_FULL}" "p" --out "${W}/o.png"
assert_equals "result finished_reason print_timeout + exit 3 is 12" "12" "${RC}"
assert_equals "timeout: nothing written" "no" "$([ -e "${W}/o.png" ] && echo yes || echo no)"
assert_equals "timeout: conversation deleted" "conversations clean -y $(cat "${T}/agy.cid")" "$(cat "${T}/agy-clean" 2>/dev/null)"
reset
jq -c 'if .event == "result" then .result.finished_reason = "print_timeout" else . end' "${CAP}" > "${T}/agy.events"
run "${P_FULL}" "p" --out "${W}/o.png"
assert_equals "finished_reason print_timeout at agy exit 0 is still 12" "12" "${RC}"
reset
echo 1 > "${T}/agy.clean.rc"
run "${P_FULL}" "p" --out "${W}/o.png"
assert_equals "failed clean does not change the exit code" "0" "${RC}"
assert_contains "failed clean is announced" "could not delete agy conversation $(cat "${T}/agy.cid")" "${OUT}"
assert_equals "image still delivered when clean fails" "image/png" "$(file --mime-type -b "${W}/o.png")"
reset
jq -c 'if .event == "init" then .conversation_id = "../../evil" else . end' "${CAP}" > "${T}/agy.events"
run "${P_FULL}" "p" --out "${W}/o.png"
assert_equals "unsafe conversation id: nothing cleaned" "no" "$([ -e "${T}/agy-clean" ] && echo yes || echo no)"
assert_equals "unsafe conversation id: no image is 2" "2" "${RC}"

echo "-- interrupted run (TERM) still deletes the conversation --"
# A shell tool that times out sends TERM while agy is still running. The conversation id is
# already in the init event, so the saved conversation must be deleted before exit 130.
reset
jq -c 'select(.event == "init")' "${CAP}" > "${T}/agy.events"
: > "${T}/agy.hang"; : > "${T}/agy.noimage"
TD="${T}/tmpd"; rm -rf "${TD:?}"; mkdir -p "${TD}"
( cd "${W}" && PATH="${P_FULL}" HOME="${H}" TMPDIR="${TD}" exec /bin/bash "${IMG}" "p" --out "${W}/o.png" \
    > "${T}/term.out" 2>&1 < /dev/null ) &
SPID=$!
# Wait on the artifact (the init event in the script's scratch dir), never a fixed sleep.
n=0
until [ -s "${T}/agy.pid" ] && grep -q '"init"' "${TD}"/gemini-image.*/agy.ndjson 2>/dev/null; do
    n=$((n + 1)); [ "${n}" -ge 100 ] && break; sleep 0.1
done
assert_equals "TERM cell: the init event was written before the signal" "yes" "$([ "${n}" -lt 100 ] && echo yes || echo no)"
T0=$(date +%s)
kill -TERM "${SPID}" 2>/dev/null
wait "${SPID}"; RC=$?
T1=$(date +%s)
assert_equals "TERM: exit code is 130" "130" "${RC}"
assert_equals "TERM: the script exits promptly, not after agy finishes" "yes" "$([ $((T1 - T0)) -lt 10 ] && echo yes || echo no)"
assert_equals "TERM: conversation deleted" "conversations clean -y $(cat "${T}/agy.cid" 2>/dev/null)" "$(cat "${T}/agy-clean" 2>/dev/null)"
assert_contains "TERM: the interruption is announced" "interrupted; no image was delivered." "$(cat "${T}/term.out" 2>/dev/null)"
APID="$(cat "${T}/agy.pid" 2>/dev/null)"
assert_equals "TERM: agy is not left running" "no" "$([ -n "${APID}" ] && kill -0 "${APID}" 2>/dev/null && echo yes || echo no)"
[ -n "${APID}" ] && kill "${APID}" 2>/dev/null
assert_equals "TERM: no scratch dir left behind" "0" "$(ls -A "${TD}" | wc -l | tr -d ' ')"
assert_equals "TERM: nothing written to the out dir" "0" "$(ls -A "${W}" | wc -l | tr -d ' ')"

echo "-- extension mismatch --"
reset
run "${P_FULL}" "p" --out "${W}/x.jpg"
assert_equals "mismatch run exits 0" "0" "${RC}"
CONV=0; KEPT=0
[ "$(file --mime-type -b "${W}/x.jpg")" = "image/jpeg" ] && CONV=1
printf '%s' "${OUT}" | grep -F -q "kept source format" && KEPT=1
assert_equals "extension mismatch converts XOR says kept source format (exactly one)" "1" "$((CONV + KEPT))"
assert_equals "mismatch: delivered file is still an image" "image" "$(file --mime-type -b "${W}/x.jpg" | cut -d/ -f1)"

echo "-- hostile prompt reaches agy intact --"
reset
HP="quote\" back\\slash	tab \$(touch ${W}/pwned) \`x\`"
run "${P_FULL}" "${HP}" --out "${W}/o.png"
assert_equals "hostile prompt: exit 0" "0" "${RC}"
assert_equals "hostile prompt: byte-identical inside content" "Generate exactly one image with your image tool. Do not run commands or write files. Prompt: ${HP}" "$(jq -r '.message.content' "${AREC}/1/stdin")"
assert_equals "hostile prompt: no command ran" "no" "$([ -e "${W}/pwned" ] && echo yes || echo no)"

print_summary

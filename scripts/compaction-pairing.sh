#!/bin/bash
# compaction-pairing.sh — does every compaction get a recovery?
#
# Reads ~/.claude/.compact-events.log (or the file given as $1), written by
# hooks/pre-compact-hook.sh (one `<ts> trigger=auto|manual ... path=<jsonl>` line
# per compaction), hooks/compact-recovery-hook.sh (`<ts> event=post_compact ...
# path=<jsonl>`, the SessionStart(compact) recovery) and
# hooks/compact-recovery-prompt-hook.sh (`<ts> event=post_compact_prompt
# trigger=...`, the prompt-carrier recovery).
#
# Since 2026-12 each writer appends `cc=<x.y.z>`, the Claude Code version, when it
# can read one; the SessionStart line adds `marker=1|0` (whether it consumed the
# pending marker); and the carrier line adds `path=<jsonl>`. Lines without them
# (older plugin versions) are still read: see Pairing and "By version" below.
#
# Why it exists: the prompt carrier was added on the premise that auto
# compaction had stopped emitting SessionStart(compact). The log says the event
# pairs with compactions again in almost every case (snapshot 2026-10-12, Sep
# 2026: 11 of 11; Oct: 9 of 10, the carrier recovered the tenth). Whether the
# carrier can be retired is a question this reader answers from evidence rather
# than memory. A carrier recovery is logged only when SessionStart did not
# consume the marker first, so the per-month `carrier=` count approximates the
# compactions the SessionStart path missed. It is a LOWER BOUND, not the exact
# count: the carrier exits without logging when it has nothing to render and
# consumes a marker older than 24h silently, and in both cases the compaction
# stays OPEN here, which the pending/unpaired output shows; it can also
# overcount when SessionStart fired but could not resolve its token (see the
# header of hooks/compact-recovery-prompt-hook.sh). The retirement rule is
# therefore three consecutive months with carrier=0 AND exit 0 with zero
# pending.
#
# carrier= ALSO counts recoveries after no compaction at all, and in 2026-12 that
# was most of it (measured 2026-12-23 against the transcripts): of 121 PreCompact
# lines, the 100 followed by a `compact_boundary` record in their transcript
# within 30 minutes ALL got a SessionStart recovery, across five Claude Code
# versions (2.1.326 to 2.1.345); the other 21 have no boundary in any transcript
# under ~/.claude/projects, and 13 of them got no SessionStart (SessionStart
# rightly does not fire when nothing compacted), so the carrier consumed their
# marker at the next prompt. So December's carrier=24 measures PreCompact events
# that did not finish a compaction, not SessionStart misses. Where they come from
# is open; the agent= field on the PreCompact line (the payload's agent_id) is
# there to test the subagent explanation.
#
# Pairing: a compaction is OPEN until a recovery for its session arrives. A
# SessionStart recovery names its session and closes that one. A carrier line
# with a path does the same; if its session has nothing open it is listed as
# STRAY-CARRIER, closes nothing, and still counts in carrier= (the carrier did
# recover something, so dropping it would bias the count toward retirement).
# A carrier line with no path comes from an older plugin version (or from a
# payload with no transcript_path) and closes the OLDEST open compaction, preferring
# one whose PreCompact line has no cc= (in the upgrade window a session still on an
# old plugin writes both of its lines unstamped, so its path-less carrier belongs
# to an unstamped compaction): every SessionStart
# recovery in the log lands within ~2 minutes of its compaction, while the
# carrier fires at the next prompt, often much later, so when two sessions are
# open the older one is the one whose SessionStart is overdue and the newer
# one's is still coming (a "most recent" rule orphaned that one in review). A
# second compaction in a session that still has one open marks the earlier one
# UNPAIRED. An open compaction at the end of the log is PENDING (the session
# may still be live), never unpaired. A line that is none of the three shapes
# (a blank line excepted) is UNRECOGNISED and listed: dropping it silently
# would under-count compactions, and pre-compact-hook.sh writes trigger=unknown
# when a payload carries no trigger.
#
# By version: after the monthly rows, one `version <x.y.z>:` row per cc= value
# with the same four counts, each line counted under its OWN cc= (a session's
# recovery can run on a newer version than its compaction after a restart).
# Lines with no cc= are counted under `version unstamped:`, printed only when
# there are some. A stray SessionStart is counted nowhere, so it adds no row. The retirement rule reads the monthly rows; these rows say
# whether a change in them follows a Claude Code version.
#
# Exit codes, like scripts/assert-suite-complete.sh: never two states.
#   0  every compaction paired and every line recognised
#   1  at least one unpaired compaction or unrecognised line (listed)
#   3  cannot check: no log, an empty / whitespace-only log, or a log in which
#      no compaction line was recognised. A run over zero compactions is not
#      "paired".
#
# Bash 3.2 and BSD awk; reads only; writes nothing.

LOG="${1:-${HOME}/.claude/.compact-events.log}"

if [ ! -f "${LOG}" ]; then
    printf 'cannot check: log missing: %s\n' "${LOG}"
    exit 3
fi
if ! grep -q '[^[:space:]]' "${LOG}" 2>/dev/null; then
    printf 'cannot check: log is empty: %s\n' "${LOG}"
    exit 3
fi

awk '
function month(ts) { return substr(ts, 1, 7) }
function field(line, key,   n, i, parts) {
    n = split(line, parts, " ")
    for (i = 1; i <= n; i++) if (index(parts[i], key "=") == 1) return substr(parts[i], length(key) + 2)
    return ""
}
# ver: the cc= value of a line ("unstamped" if none), registering its row. Called
# only for lines that are counted, so no row is ever all zeros.
function ver(line,   v) {
    v = field(line, "cc")
    if (v == "") { v = "unstamped"; nunst++ }
    if (!(v in vseen)) { vseen[v] = 1; vorder[++nv] = v }
    return v
}
NF == 0 { next }
{
    ts = $1
    ev = field($0, "event"); tr = field($0, "trigger"); p = field($0, "path")
    if (ev == "post_compact") {
        m = month(ts); if (!(m in seen)) { seen[m] = 1; order[++nm] = m }
        if (p != "" && (p in open)) {
            v = ver($0); ss[m]++; vss[v]++
            delete open[p]; delete open_ts[p]; delete open_tr[p]; delete open_cc[p]
        } else {
            # a recovery for a session with no open compaction: the pre-compact hook did
            # not log, or the two hooks saw different paths. Listed, kept out of
            # sessionstart= so sessionstart + carrier never exceeds the compactions.
            mk = field($0, "marker")
            stray[++nstray] = ts " (" (p == "" ? "no-path" : p) (mk == "" ? "" : ", marker=" mk) ")"
        }
    } else if (ev == "post_compact_prompt") {
        m = month(ts); if (!(m in seen)) { seen[m] = 1; order[++nm] = m }
        v = ver($0)
        carrier[m]++; vcarrier[v]++
        if (p != "") {
            # names its session: closes that one or, with nothing open there, no one
            if (p in open) { delete open[p]; delete open_ts[p]; delete open_tr[p]; delete open_cc[p] }
            else strayc[++nstrayc] = ts " (" p ")"
        } else {
            # no path: closes the OLDEST open compaction, an unstamped one first (see header)
            best = ""; bts = ""
            for (k in open) if (!open_cc[k] && (bts == "" || open_ts[k] < bts)) { bts = open_ts[k]; best = k }
            if (best == "") for (k in open) if (bts == "" || open_ts[k] < bts) { bts = open_ts[k]; best = k }
            if (best != "") { delete open[best]; delete open_ts[best]; delete open_tr[best]; delete open_cc[best] }
        }
    } else if (ev == "" && (tr == "auto" || tr == "manual")) {
        m = month(ts); if (!(m in seen)) { seen[m] = 1; order[++nm] = m }
        v = ver($0)
        total++
        if (tr == "auto") { auto[m]++; vauto[v]++ } else { manual[m]++; vmanual[v]++ }
        if (p == "") p = "(no-path)"
        if (p in open) unpaired[++nu] = open_ts[p] " (" open_tr[p] ", " p ")"
        open[p] = 1; open_ts[p] = ts; open_tr[p] = tr; open_cc[p] = (v != "unstamped")
    } else {
        unrec[++nr] = $0
    }
}
END {
    if (total == 0) {
        printf "cannot check: no compaction line recognised (%d unrecognised line(s))\n", nr
        exit 3
    }
    for (i = 1; i <= nm; i++) {
        m = order[i]
        printf "%s: auto=%d manual=%d sessionstart=%d carrier=%d\n", m, auto[m]+0, manual[m]+0, ss[m]+0, carrier[m]+0
    }
    # first-seen order; "unstamped" last, and only when some line had no cc=
    for (i = 1; i <= nv; i++) {
        v = vorder[i]; if (v == "unstamped") continue
        printf "version %s: auto=%d manual=%d sessionstart=%d carrier=%d\n", v, vauto[v]+0, vmanual[v]+0, vss[v]+0, vcarrier[v]+0
    }
    if (nunst > 0) {
        v = "unstamped"
        printf "version %s: auto=%d manual=%d sessionstart=%d carrier=%d\n", v, vauto[v]+0, vmanual[v]+0, vss[v]+0, vcarrier[v]+0
    }
    pending = 0
    for (k in open) { pending++; printf "pending: %s (%s, %s)\n", open_ts[k], open_tr[k], k }
    for (i = 1; i <= nstray; i++) printf "stray-sessionstart: %s\n", stray[i]
    for (i = 1; i <= nstrayc; i++) printf "stray-carrier: %s\n", strayc[i]
    for (i = 1; i <= nu; i++) printf "unpaired: %s\n", unpaired[i]
    for (i = 1; i <= nr; i++) printf "unrecognised: %s\n", unrec[i]
    if (nu > 0 || nr > 0) {
        printf "summary: %d compactions, %d unpaired, %d unrecognised, %d pending\n", total, nu, nr, pending
        exit 1
    }
    printf "summary: %d compactions, all paired, %d pending\n", total, pending
    exit 0
}
' "${LOG}"

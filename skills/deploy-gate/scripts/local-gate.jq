# local-gate.jq — judge a local release record for reported-checks.sh (#462, slice 5).
#
# Input: the record file read with -s (an array: one element for one JSON
# document), or nothing. reported-checks.sh prepends its `strip` definition.
# Arguments:
#   --arg kind  ok | none | symlink | notfile | big   (what the shell found at the path)
#   --arg head  the PR head SHA (read at the start and re-checked at the end)
#   --arg local the HEAD of the checkout the helper runs in, or "" (not a checkout)
#   --arg vy    the base tip's .verify.yml blob id, or ""
#   --arg rpb   the base tip's .release-policy.yml blob id
#   --arg tip   the base tip SHA;  --arg base  the base branch name
#   --arg baserel  how the record's policy base relates to the tip in this clone:
#               same | ancestor | stale | not | unknown | undetermined | ""
#               (unknown: the tip is not here; undetermined: a shallow clone, or a
#               failed ancestry query, cannot show it; "": no readable base)
#   --arg tiphere  yes | no: whether this clone has the tip
#   --arg headintip  yes | no: whether the tip already contains HEAD (the PR head)
#   --arg shallow  "true" when this clone is shallow
#   --arg vycomma  the first command name with a comma in the tip's .verify.yml, as
#               this clone shows it, or "" (the writer refuses such a declaration)
#   --arg mbrec / --arg mbtip  merge base of HEAD with the record's base / the tip
#               (set when baserel is ancestor or stale)
#   --argjson max  max_age_minutes;  --argjson now  the clock, epoch seconds
# Output: {state: passed|failed|missing|unavailable, reason: string|null,
#          base_moved: bool, finished_at: string|null, policy_base: string|null,
#          show_run: bool}
#
# The rules are the design's, checked in order, and `reason` names the first that
# fails (openspec/changes/archive/2026-12-05-deploy-gate-local-evidence/design.md,
# section 3; hardened in openspec/changes/deploy-gate-hardening):
#   1. one JSON object: schema 2, purpose release, full declared gate, verify-yml
#   2. candidate == PR head == local HEAD == HEAD at the end of the run
#   3. the record's base is today's tip, or an ancestor of it that gives the same
#      gate-gaming start (merge base with HEAD) as the tip (else a base at the PR head
#      or older than the branch point would hide changes to tests), and the .verify.yml
#      and .release-policy.yml blob ids equal those at today's base tip
#   4. the tree was clean at the start and at the end
#   5. valid UTC times, start <= finish <= now, age <= max_age_minutes
#   6. declared non-empty, every declared command passed, none failed or unverified
#   7. gate gaming exactly clean
# Failed when 1-5 hold and a command failed or gate gaming is suspect (the record
# is valid evidence of a failure). These rules establish evidence consistency,
# not authenticity: the record is a file the agent's shell can write.

def txt: if type == "string" then strip | .[0:120] else "?" end;
def sha: type == "string" and test("\\A[0-9a-f]{40}\\z");
# Epoch seconds of a strict YYYY-MM-DDTHH:MM:SSZ time, or null when it is not one or
# names no real moment from 1970 to 9999. Computed here (days from civil), never with
# fromdateiso8601: that accepts 2026-02-30 as 2 March (jq 1.6 and 1.8.2), and jq 1.6
# on macOS reads it an hour late when the host time zone is on summer time.
def utc_epoch:
  if type == "string" and test("\\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\\z") then
    (.[0:4] | tonumber) as $y | (.[5:7] | tonumber) as $m | (.[8:10] | tonumber) as $d
    | (.[11:13] | tonumber) as $hh | (.[14:16] | tonumber) as $mi | (.[17:19] | tonumber) as $ss
    | (if $m == 2 then (if $y % 4 == 0 and ($y % 100 != 0 or $y % 400 == 0) then 29 else 28 end)
       elif $m == 4 or $m == 6 or $m == 9 or $m == 11 then 30 else 31 end) as $dim
    | if $y < 1970 or $m < 1 or $m > 12 or $d < 1 or $d > $dim or $hh > 23 or $mi > 59 or $ss > 59 then null
      else
        (if $m <= 2 then $y - 1 else $y end) as $yy
        | ($yy / 400 | floor) as $era
        | ($yy - $era * 400) as $yoe
        | ((153 * (if $m > 2 then $m - 3 else $m + 9 end) + 2) / 5 | floor) as $mp
        | ($yoe * 365 + ($yoe / 4 | floor) - ($yoe / 100 | floor) + $mp + $d - 1) as $doe
        | ($era * 146097 + $doe - 719468) * 86400 + $hh * 3600 + $mi * 60 + $ss
      end
  else null end;
def names: type == "array" and all(.[]; type == "string");
def list: map(txt) | join(" ");
def r($state; $why): {state: $state, reason: $why};
def minus($b): [.[] | select(. as $x | ($b | any(.[]; . == $x)) | not)];

(if ($local == "") then
   r("missing"; "this directory is not a git checkout, so it cannot be shown to be at the PR head \($head); run deploy-gate from a checkout of the PR head") + {show_run: false}
 elif $local != $head then
   r("missing"; "this checkout is at \($local), not the PR head \($head); check out the PR head here and run again") + {show_run: false}
 else null end) as $where
| if $kind == "symlink" then r("unavailable"; "the release record is a symbolic link")
  elif $kind == "notfile" then r("unavailable"; "the release record is not a regular file")
  elif $kind == "big" then r("unavailable"; "the release record is larger than 64 KB")
  elif $where != null then $where
  elif $vy == "" then r("missing"; "\($base | txt) at \($tip) has no .verify.yml, so no declared gate can be matched") + {show_run: false}
  elif $kind == "none" and $tiphere != "yes" then
    r("missing"; "this clone does not have \($base | txt) at \($tip); fetch the base branch, then run deploy-gate again") + {show_run: false}
  elif $kind == "none" then r("missing"; "no release record for \($head)") + {show_run: true}
  elif length != 1 or (.[0] | type) != "object" then r("unavailable"; "the release record could not be read: it is not exactly one JSON object")
  else .[0] as $rec
  | if ($rec.schema_version != 2 or $rec.purpose != "release" or $rec.coverage != "full_declared_gate"
        or $rec.discovery_source != "verify-yml") then
      r("missing"; "the release record is not a version 2 release record for the full declared gate")
    else
      ([["candidate_sha", "head_after", "policy_base_sha", "verify_yml_blob", "release_policy_blob"][] | select(($rec[.] | sha) | not)]
       + [["declared", "passed", "failed", "could_not_verify", "dirty_end_paths"][] | select(($rec[.] | names) | not)]
       + [["tree_clean_start", "tree_clean_end"][] | select(($rec[.] | type) != "boolean")]
       + [["gate_gaming_status", "started_at", "finished_at"][] | select(($rec[.] | type) != "string")]) as $bad
    | if ($bad | length) > 0 then r("unavailable"; "the release record could not be read: \($bad[0]) has the wrong type")
      else
        ($rec.policy_base_sha != $tip) as $moved
      | {base_moved: ($moved and $baserel == "ancestor"), finished_at: ($rec.finished_at | txt), policy_base: $rec.policy_base_sha} as $meta
      | (if $rec.candidate_sha != $head then r("missing"; "the release record is for \($rec.candidate_sha), not the PR head \($head)")
         elif $rec.head_after != $rec.candidate_sha then r("missing"; "HEAD moved during the release run (\($rec.candidate_sha) -> \($rec.head_after)); run it again on a settled HEAD")
         elif $moved and $baserel == "undetermined" then
           (if $shallow == "true" then
              r("missing"; "this clone is shallow, so it cannot show whether the release run's base \($rec.policy_base_sha) is an ancestor of \($base | txt) at \($tip); fetch more history of \($base | txt) (for example git fetch --unshallow <remote>), then run deploy-gate again")
            else
              r("missing"; "git could not determine whether the release run's base \($rec.policy_base_sha) is an ancestor of \($base | txt) at \($tip) (the ancestry query failed); check this clone (git fsck), then run deploy-gate again")
            end) + {show_run: false}
         elif $moved and $baserel == "unknown" then
           r("missing"; "\($base | txt) is at \($tip), not the release run's base \($rec.policy_base_sha), and this clone cannot show that the run's base is an ancestor of it; fetch the base branch, then run deploy-gate again") + {show_run: false}
         elif $moved and $baserel == "stale" then
           r("missing"; "the release run measured gate gaming from \($mbrec), but \($base | txt) at \($tip) branches from this PR at \($mbtip); run the release with --policy-base \($tip)")
         elif $moved and $baserel != "ancestor" then
           r("missing"; "the release record's base \($rec.policy_base_sha) is not an ancestor of \($base | txt) at \($tip); run the release with --policy-base \($tip)")
         elif $rec.verify_yml_blob != $vy then r("missing"; ".verify.yml on \($base | txt) at \($tip) is not the one the release run used (it ran against \($rec.policy_base_sha)); run the release again")
         elif $rec.release_policy_blob != $rpb then r("missing"; ".release-policy.yml on \($base | txt) at \($tip) is not the one the release run used (it ran against \($rec.policy_base_sha)); run the release again")
         elif $rec.tree_clean_start != true then r("missing"; "the release run did not start from a clean tree")
         elif $rec.tree_clean_end != true then
           r("missing"; "the release run left the tree dirty: \($rec.dirty_end_paths | .[0:20] | list); add them to .gitignore (or stop the gate leaving them), then run the release again")
         elif ($rec.started_at | utc_epoch) == null or ($rec.finished_at | utc_epoch) == null then
           r("missing"; "the release record's times are not valid UTC timestamps (YYYY-MM-DDTHH:MM:SSZ, a real date from 1970)")
         elif ($rec.started_at | utc_epoch) > ($rec.finished_at | utc_epoch) then r("missing"; "the release record started after it finished")
         elif ($rec.finished_at | utc_epoch) > $now then r("missing"; "the release record finished in the future (\($rec.finished_at)); check the clock and run the release again")
         elif $now - ($rec.finished_at | utc_epoch) > $max * 60 then r("missing"; "the release record is older than \($max) minutes (finished \($rec.finished_at)); run the release again")
         elif ($rec.failed | length) > 0 then r("failed"; "declared commands failed: \($rec.failed | list)")
         elif $rec.gate_gaming_status == "suspect" then r("failed"; "the gate-gaming check found weakened tests (suspect)")
         elif ($rec.declared | any(.[]; contains(","))) then
           r("missing"; "the declared command \([$rec.declared[] | select(contains(","))][0] | txt) has a comma in its name, which a release record cannot carry; rename it in .verify.yml on \($base | txt)") + {show_run: false}
         elif ($rec.declared | length) == 0 then r("missing"; "the record declares no command")
         elif ($rec.could_not_verify | length) > 0 then r("missing"; "the gate did not complete: could not verify \($rec.could_not_verify | list)")
         elif ($rec.declared | minus($rec.passed) | length) > 0 then r("missing"; "declared commands without a pass: \($rec.declared | minus($rec.passed) | list)")
         elif ($rec.passed | minus($rec.declared) | length) > 0 then r("missing"; "the record lists passes for commands the gate does not declare: \($rec.passed | minus($rec.declared) | list)")
         elif $rec.gate_gaming_status != "clean" then r("missing"; "the gate-gaming check did not run (\($rec.gate_gaming_status | txt))")
         else r("passed"; null) end) as $verdict
      | $meta + $verdict
      end
    end
  end
# The writer command is offered for every missing state it can fix: not for a wrong
# checkout, a tip with no .verify.yml, a base this clone has not fetched or cannot
# trace (shallow), or a comma in a command name. Two more are checked here, for every
# record state (#462 hardening): a tip this clone lacks (the writer refuses a base it
# does not have) and a tip that already contains the PR head (the writer refuses a
# policy base that contains HEAD). The reason then says why no run is offered.
| (if has("show_run") then .show_run else .state == "missing" end) as $sr
| (if $sr and $tiphere != "yes" then
     {show: false, why: "this clone does not have \($base | txt) at \($tip); fetch the base branch, then run deploy-gate again"}
   elif $sr and $headintip == "yes" then
     {show: false, why: "\($base | txt) at \($tip) already contains the PR head, and the writer refuses a policy base that contains HEAD, so no release run can be made against it"}
   elif $sr and $vycomma != "" then
     {show: false, why: "the declared command \($vycomma | txt) on \($base | txt) at \($tip) has a comma in its name, which a release record cannot carry, so the writer refuses it; rename it in .verify.yml on \($base | txt)"}
   else {show: $sr, why: null} end) as $run
| {state, reason: (if $run.why == null then (.reason // null) else "\(.reason // "no release run is possible"); \($run.why)" end),
   base_moved: (.base_moved // false), finished_at: (.finished_at // null),
   policy_base: (.policy_base // null), show_run: $run.show}

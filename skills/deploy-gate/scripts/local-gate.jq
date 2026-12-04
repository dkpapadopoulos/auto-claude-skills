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
#               same | ancestor | stale | not | unknown | "" (no readable base)
#   --arg tiphere  yes | no: whether this clone has the tip
#   --arg mbrec / --arg mbtip  merge base of HEAD with the record's base / the tip
#               (set when baserel is ancestor or stale)
#   --argjson max  max_age_minutes;  --argjson now  the clock, epoch seconds
# Output: {state: passed|failed|missing|unavailable, reason: string|null,
#          base_moved: bool, finished_at: string|null, policy_base: string|null,
#          show_run: bool}
#
# The rules are the design's, checked in order, and `reason` names the first that
# fails (openspec/changes/deploy-gate-local-evidence/design.md, section 3):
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
def utc: type == "string" and test("\\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\\z");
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
         elif ($rec.started_at | utc | not) or ($rec.finished_at | utc | not) then r("missing"; "the release record's times are not UTC timestamps (YYYY-MM-DDTHH:MM:SSZ)")
         elif ($rec.started_at | fromdateiso8601) > ($rec.finished_at | fromdateiso8601) then r("missing"; "the release record started after it finished")
         elif ($rec.finished_at | fromdateiso8601) > $now then r("missing"; "the release record finished in the future (\($rec.finished_at)); check the clock and run the release again")
         elif $now - ($rec.finished_at | fromdateiso8601) > $max * 60 then r("missing"; "the release record is older than \($max) minutes (finished \($rec.finished_at)); run the release again")
         elif ($rec.failed | length) > 0 then r("failed"; "declared commands failed: \($rec.failed | list)")
         elif $rec.gate_gaming_status == "suspect" then r("failed"; "the gate-gaming check found weakened tests (suspect)")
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
# checkout, a tip with no .verify.yml, or a base this clone has not fetched.
| {state, reason: (.reason // null), base_moved: (.base_moved // false), finished_at: (.finished_at // null),
   policy_base: (.policy_base // null),
   show_run: (if has("show_run") then .show_run else .state == "missing" end)}

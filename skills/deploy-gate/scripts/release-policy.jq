# release-policy.jq — read .release-policy.yml for reported-checks.sh (#462, slice 4).
#
# Input: the one GraphQL response of FILE_QUERY (reported-checks.sh), with
# --arg tip <base tip SHA> (the commit the file was read at). Output: one
# JSON object: {"bad": "<why>"} when the response could not be read,
# {"bad": "<why>", "invalid": true} when the file itself is not a valid policy, or
#   {"present": bool, "blob": oid|null, "verify_blob": oid|null (the base tip's
#    .verify.yml), "head": "same"|"changed"|"added"|"removed",
#    "mode": "hosted"|"local", "max_age_minutes": n|null,
#    "additional": [{"context": s, "app_id": n|null}]}
# reported-checks.sh prepends its `strip` definition; nothing else is shared.
#
# The file is YAML, but no YAML library is available to a Bash 3.2 + jq helper,
# so this reads a DOCUMENTED SUBSET and refuses everything else, naming the line:
#   - block mappings and block lists of mappings, indented with spaces; `[]` for
#     an empty list; full-line and trailing ` #` comments; one leading `---`;
#   - values: plain, single-quoted (with doubled quotes) or double-quoted without
#     backslash escapes; whole numbers without leading zeros; null.
# Refused: tabs, any control or invisible character anywhere (the `strip` set:
# YAML 1.1 reads NEL, U+2028 and U+2029 as line breaks, so a comment holding one
# could hide a key from this reader that a YAML 1.1 parser would see), flow collections other than `[]`, anchors, tags, block scalars,
# multi-line values, quoted keys, duplicate keys, and any plain value whose YAML
# type is not obviously a string (yes, no, on, off, true, false, ~, or anything
# that starts like a number, `<<` and `=`): it has to be quoted. Whatever this
# subset accepts is meant to mean the same thing to a YAML 1.1 or 1.2 parser
# (fuzzed against PyYAML and ruamel in review, 2026-12-04); whatever it cannot
# say for certain, it refuses. Trailing spaces are ignored, as in YAML. A refusal is a configuration error, never "no policy".
#
# Schema, version 1 (unknown keys are errors):
#   version: 1                       required
#   verification:                    optional
#     mode: hosted | local           required inside it; `local` adds the local
#                                    gate requirement (slice 5)
#     max_age_minutes: <1-1440>      optional, local only (default 60): how old
#                                    a release record may be
#   checks:                          optional
#     additional:                    required inside it; a list, or []
#       - context: <exact name>      required, 1-200 characters
#         app_id: <app id> | null    required: one GitHub App, or null for any
#                                    source, stated explicitly
# A context listed twice is an error, whether or not the app_id values agree.

def perr($ln; $m): error({ln: $ln, m: $m});
def show: strip | .[0:120];

# --- scalars ------------------------------------------------------------------
def scalar($ln):
  if startswith("\"") then
    ((capture("\\A\"(?<v>[^\"]*)\"(?:[ ]+#.*)?\\z") // perr($ln; "a double-quoted value must end on the same line, followed by nothing but a comment"))
     | if (.v | test("\\\\")) then perr($ln; "backslash escapes are not supported; use single quotes")
       else {t: "str", v: .v, ln: $ln} end)
  elif startswith("\u0027") then
    ((capture("\\A\u0027(?<v>(?:[^\u0027]|\u0027\u0027)*)\u0027(?:[ ]+#.*)?\\z") // perr($ln; "a single-quoted value must end on the same line, followed by nothing but a comment"))
     | {t: "str", v: (.v | gsub("\u0027\u0027"; "\u0027")), ln: $ln})
  elif test("\\A\\[\\](?:[ ]+#.*)?\\z") then {t: "emptyseq", ln: $ln}
  elif test("\\A[-+.0-9]") then perr($ln; "quote this value: it starts like a number")
  elif test("\\A[\\[\\]{}&*!|>%@`,?:#]") then perr($ln; "this YAML form is not supported; use the block form")
  else (sub("[ ]+#.*\\z"; "") | sub("[ ]+\\z"; "")) as $p
    | if ($p | test(": |:\\z")) then perr($ln; "a value containing a colon followed by a space must be quoted")
      elif ($p | test("\\A(?:<<|=)\\z")) then perr($ln; "quote this value: YAML gives it a special meaning")
      elif ($p | test("\\A(?:null|Null|NULL|~)\\z")) then {t: "null", ln: $ln}
      elif ($p | test("\\A(?:y|Y|yes|Yes|YES|n|N|no|No|NO|true|True|TRUE|false|False|FALSE|on|On|ON|off|Off|OFF)\\z")) then {t: "bool", ln: $ln}
      else {t: "str", v: $p, ln: $ln} end
  end;
def number($ln):
  if test("\\A(?:0|[1-9][0-9]{0,9})(?:[ ]+#.*)?\\z") then {t: "int", v: (sub("[ ]+#.*\\z"; "") | tonumber), ln: $ln}
  else scalar($ln) end;
def value($ln): if test("\\A[0-9]") then number($ln) else scalar($ln) end;

# --- lines -> tokens --------------------------------------------------------------
def tokens:
  split("\n") | to_entries | map({ln: (.key + 1), s: (.value | sub("\r\\z"; "") | sub("[ ]+\\z"; ""))})
  # Every line, comments included, before anything is skipped.
  | map(.ln as $ln | .s as $s
        | if ($s | test("[\t]")) then perr($ln; "tabs are not allowed; indent with spaces")
          elif ($s | test("[\r]")) then perr($ln; "a carriage return is only allowed at the end of a line")
          elif ($s | strip) != $s then perr($ln; "control or invisible characters are not allowed (YAML 1.1 reads some of them as line breaks)")
          else . end)
  | map(select(.s | test("\\A[ ]*(?:#.*)?\\z") | not))
  | . as $ls
  | [range(0; length) as $i | $ls[$i] | .ln as $ln | .s as $s
     | if ($s | test("\\A---(?:[ ]+#.*)?\\z")) then (if $i == 0 then empty else perr($ln; "only one document is allowed") end)
       elif ($s | test("\\A[.][.][.]")) then perr($ln; "only one document is allowed")
       elif ($s | test("\\A[ ]*-[ ]*(?:#.*)?\\z")) then perr($ln; "put the first key of a list item on the same line as its dash")
       else
         (($s | capture("\\A(?<d>[ ]*)-(?<g>[ ]+)(?<k>[A-Za-z_][A-Za-z0-9_]*):(?<r>(?:[ ].*)?)\\z")
           | {ln: $ln, item: true, dash: (.d | length), ind: ((.d | length) + 1 + (.g | length)), key: .k, raw: .r})
          // ($s | capture("\\A(?<d>[ ]*)(?<k>[A-Za-z_][A-Za-z0-9_]*):(?<r>(?:[ ].*)?)\\z")
           | {ln: $ln, item: false, dash: null, ind: (.d | length), key: .k, raw: .r})
          // (if ($s | test("\\A[ ]*-[ ]")) then perr($ln; "each list item must be a mapping (- context: ..., app_id: ...)")
              else perr($ln; "this line is not in the supported form (key: value, or - key: value)") end))
         | .raw |= (sub("\\A[ ]+"; "") | if startswith("#") then "" else . end)
       end];

# --- tokens -> tree ----------------------------------------------------------------
# Every value is {t, v?, ln}; t is str, int, null, bool, emptyseq, map or seq.
def parse($t):
  def itemkeys($i; $c; $acc):
    if $i < ($t | length) and ($t[$i].item | not) and $t[$i].ind == $c then
      $t[$i] as $k
      | if ($acc | has($k.key)) then perr($k.ln; "\($k.key) appears twice in one list item")
        elif $k.raw == "" then perr($k.ln; "\($k.key) needs a value on the same line")
        else itemkeys($i + 1; $c; $acc + {($k.key): ($k.raw | value($k.ln))}) end
    else {v: $acc, i: $i} end;
  def seqat($i; $dash; $acc):
    if $i >= ($t | length) then {v: {t: "seq", v: $acc}, i: $i}
    else $t[$i] as $k
      | if $k.item and $k.dash == $dash then
          (if $k.raw == "" then perr($k.ln; "\($k.key) needs a value on the same line") else . end)
          | itemkeys($i + 1; $k.ind; {($k.key): ($k.raw | value($k.ln))}) as $r
          | seqat($r.i; $dash; $acc + [{t: "map", v: $r.v, ln: $k.ln}])
        elif $k.item and $k.dash > $dash then perr($k.ln; "unexpected indentation")
        else {v: {t: "seq", v: $acc}, i: $i} end
    end;
  def mapat($i; $ind; $acc):
    if $i >= ($t | length) then {v: $acc, i: $i}
    else $t[$i] as $k
      | if $k.item then
          (if $k.dash < $ind then {v: $acc, i: $i} else perr($k.ln; "unexpected list item") end)
        elif $k.ind < $ind then {v: $acc, i: $i}
        elif $k.ind > $ind then perr($k.ln; "unexpected indentation")
        elif ($acc | has($k.key)) then perr($k.ln; "\($k.key) appears twice")
        elif $k.raw != "" then mapat($i + 1; $ind; $acc + {($k.key): ($k.raw | value($k.ln))})
        else
          (if $i + 1 < ($t | length) then $t[$i + 1] else null end) as $n
          | if $n != null and $n.item and $n.dash >= $ind then
              seqat($i + 1; $n.dash; []) as $r
              | mapat($r.i; $ind; $acc + {($k.key): ($r.v + {ln: $k.ln})})
            elif $n != null and ($n.item | not) and $n.ind > $ind then
              mapat($i + 1; $n.ind; {}) as $r
              | mapat($r.i; $ind; $acc + {($k.key): {t: "map", v: $r.v, ln: $k.ln}})
            else mapat($i + 1; $ind; $acc + {($k.key): {t: "null", ln: $k.ln}}) end
        end
    end;
  if ($t | length) == 0 then perr(1; "the file is empty; it needs at least version: 1")
  elif $t[0].ind != 0 or $t[0].item then perr($t[0].ln; "the file must start with a key at the left margin")
  else mapat(0; 0; {}) as $r
    | if $r.i < ($t | length) then perr($t[$r.i].ln; "unexpected indentation")
      else {t: "map", v: $r.v, ln: 1} end
  end;

# --- tree -> policy ------------------------------------------------------------------
def only($allowed; $where):
  ([.v | keys_unsorted[] | select(. as $k | $allowed | index($k) | not)]) as $x
  | if ($x | length) > 0 then perr(.v[$x[0]].ln; "unknown key \($x[0])\($where)") else . end;
def policy:
  only(["version", "verification", "checks"]; "")
  | .v as $root
  | (if ($root | has("version") | not) then perr(1; "version is required (version: 1)")
     elif $root.version.t == "int" and $root.version.v == 1 then .
     elif $root.version.t == "int" then perr($root.version.ln; "unsupported version \($root.version.v); this deploy-gate reads version 1")
     else perr($root.version.ln; "version must be the number 1") end)
  | (if ($root | has("verification") | not) then {mode: "hosted", age: null}
     elif $root.verification.t != "map" then perr($root.verification.ln; "verification must be a mapping holding mode:")
     else $root.verification | only(["mode", "max_age_minutes"]; " in verification")
       | (if (.v | has("mode") | not) then perr(.ln; "verification needs mode: hosted or local")
          elif .v.mode.t == "str" and (.v.mode.v == "hosted" or .v.mode.v == "local") then .v.mode.v
          else perr(.v.mode.ln; "verification.mode must be hosted or local") end) as $m
       | if (.v | has("max_age_minutes") | not) then {mode: $m, age: (if $m == "local" then 60 else null end)}
         elif $m != "local" then perr(.v.max_age_minutes.ln; "max_age_minutes applies only to mode: local")
         elif .v.max_age_minutes.t == "int" and .v.max_age_minutes.v >= 1 and .v.max_age_minutes.v <= 1440 then {mode: $m, age: .v.max_age_minutes.v}
         else perr(.v.max_age_minutes.ln; "max_age_minutes must be a whole number of minutes from 1 to 1440") end
     end) as $ver
  | (if ($root | has("checks") | not) then []
     elif $root.checks.t != "map" then perr($root.checks.ln; "checks must be a mapping holding additional:")
     else $root.checks | only(["additional"]; " in checks")
       | if (.v | has("additional") | not) then perr(.ln; "checks needs additional: (a list, or [] for none)")
         elif .v.additional.t == "emptyseq" then []
         elif .v.additional.t != "seq" then perr(.v.additional.ln; "checks.additional must be a list of - context: ..., app_id: ... entries, or []")
         elif (.v.additional.v | length) > 100 then perr(.v.additional.ln; "checks.additional lists more than 100 checks")
         else [.v.additional.v[] | only(["context", "app_id"]; " in a checks.additional entry")
               | .ln as $ln | .v as $e
               | if ($e | has("context") | not) then perr($ln; "a checks.additional entry needs context:")
                 elif ($e | has("app_id") | not) then perr($ln; "a checks.additional entry needs app_id: (a GitHub App id, or null for any source)")
                 elif $e.context.t != "str" then perr($e.context.ln; "context must be a check name; quote it")
                 elif ($e.context.v | length) == 0 or ($e.context.v | length) > 200 then perr($e.context.ln; "context must be 1 to 200 characters")
                 elif ($e.context.v | strip) != $e.context.v then perr($e.context.ln; "context contains control or invisible characters")
                 elif ($e.context.v | test("\\A[ ]|[ ]\\z")) then perr($e.context.ln; "context must not start or end with a space")
                 elif $e.app_id.t == "null" then {context: $e.context.v, app_id: null, ln: $ln}
                 elif $e.app_id.t == "int" and $e.app_id.v >= 1 then {context: $e.context.v, app_id: $e.app_id.v, ln: $ln}
                 else perr($e.app_id.ln; "app_id must be a positive whole number (a GitHub App id) or null") end]
         end
     end) as $add
  | ([$add | group_by(.context)[] | select(length > 1) | sort_by(.ln)] | sort_by(.[1].ln) | first) as $dup
  | if $dup != null then
      perr($dup[1].ln; "context \($dup[0].context | show) is listed twice\(if ($dup | map(.app_id) | unique | length) > 1 then " with different app_id values" else "" end); list it once")
    else {mode: $ver.mode, max_age_minutes: $ver.age, additional: [$add[] | {context, app_id}]} end;

# --- the response ----------------------------------------------------------------------
def intish: type == "number" and . >= 0 and . == floor;
(if length != 1 then {bad: "the release policy response was not exactly one JSON document"} else {doc: .[0]} end)
| if .bad then . else .doc
  | if type != "object" then {bad: "the release policy response was not a JSON object"}
    elif ((.errors // []) | length) > 0 then {bad: "the release policy response carried GraphQL errors"}
    elif (.data | type) != "object" or (.data.repository | type) != "object" then {bad: "the repository could not be read for the release policy"}
    elif (.data.repository.commit | type) != "object" or .data.repository.commit.__typename != "Commit"
         or .data.repository.commit.oid != $tip then {bad: "the base commit could not be read for the release policy"}
    else .data.repository as $r
      | ($r.head | if . == null then null elif type == "object" then (.oid // .__typename) else "?" end) as $h
      # The base tip's .verify.yml blob id (fifth slice), for binding a local
      # release record to the gate declared there; null unless a plain Blob.
      | ($r.verify | if type == "object" and .__typename == "Blob" and (.oid | type) == "string"
                        and (.oid | test("\\A[0-9a-f]{40}\\z")) then .oid else null end) as $vb
      | if $r.base == null then
          {present: false, blob: null, verify_blob: $vb, mode: "hosted", max_age_minutes: null, additional: [],
           head: (if $h == null then "same" else "added" end)}
        elif ($r.base | type) != "object" or $r.base.__typename != "Blob" then {bad: "the release policy path is not a file", invalid: true}
        elif ($r.base.oid | type) != "string" or ($r.base.oid | test("\\A[0-9a-f]{40}\\z") | not) then {bad: "the release policy file has no readable id", invalid: true}
        elif $r.base.isBinary != false then {bad: "the release policy file is not text", invalid: true}
        elif ($r.base.byteSize | intish | not) or $r.base.byteSize > 65536 then {bad: "the release policy file is larger than 64 KB", invalid: true}
        elif $r.base.isTruncated != false or ($r.base.text | type) != "string" then {bad: "the release policy file could not be read in full", invalid: true}
        else $r.base.oid as $blob
          | (try ($r.base.text | tokens as $t | parse($t) | policy | {ok: .})
             catch (if type == "object" and (.ln | type) == "number" then {bad: "line \(.ln): \(.m)"}
                    else {bad: "the file could not be parsed"} end)) as $p
          | if $p.bad then {bad: $p.bad, invalid: true}
            else $p.ok + {present: true, blob: $blob, verify_blob: $vb,
                          head: (if $h == $blob then "same" elif $h == null then "removed" else "changed" end)} end
        end
    end
  end

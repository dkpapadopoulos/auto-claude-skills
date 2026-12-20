# security-scanner — dependency scan scripts (trivy, OSV)

Read at SKILL.md Step 3 (trivy) and Step 3.5 (OSV) before running those scans. The rules for reading their output stay in SKILL.md. Each block prints one of two things, never both: a JSON projection, or a `COULD NOT CHECK` line followed by some of the scanner's stderr (trivy: its FATAL or ERROR lines, else the last five; OSV: the first five). A block reaches its projection only when the scanner exited as expected, the report is one JSON object whose results field and each element of it have the expected types, and the projection itself ran without error; anything else (a failed run, no output, trailing garbage, a missing or wrongly typed field) is COULD NOT CHECK. The trivy blocks also require at least one scanned target. OSV cannot (a clean scan lists no results), so it relies on exit 128 for "no packages found" and on its exit code agreeing with the findings.

`--exit-code 0` overrides a repo's own `trivy.yaml` or `TRIVY_EXIT_CODE`, which would otherwise make trivy exit 1 on findings and hide them as COULD NOT CHECK; with it, any non-zero exit is a failed run.

**trivy fs (dependencies and misconfigurations):**
```bash
TRIVY_REPORT="$(mktemp)"; TRIVY_ERR="$(mktemp)"
trivy fs --exit-code 0 --scanners vuln,misconfig --format json --severity HIGH,CRITICAL --ignore-unfixed . > "$TRIVY_REPORT" 2>"$TRIVY_ERR"; TRIVY_RC=$?
if [ "$TRIVY_RC" -eq 0 ] && jq -se 'length == 1 and (.[0] | type == "object" and (.Results | type) == "array"
      and all(.Results[]; type == "object" and (.Target | type) == "string"
        and ((.Vulnerabilities | type) | . == "array" or . == "null")
        and ((.Misconfigurations | type) | . == "array" or . == "null")
        and all((.Vulnerabilities // [])[], (.Misconfigurations // [])[]; type == "object")))' "$TRIVY_REPORT" >/dev/null 2>&1 \
  && TRIVY_OUT="$(jq -e '{
       targets: [.Results[] | .Target],
       dep_targets: [.Results[] | select(.Class == "lang-pkgs" or .Class == "os-pkgs") | .Target],
       count: ([.Results[] | (.Vulnerabilities // [])[]] | length),
       results: [.Results[] | (.Vulnerabilities // [])[] | {pkg: .PkgName, installed: .InstalledVersion, fixed: .FixedVersion, severity: .Severity, cve: .VulnerabilityID, title: .Title}],
       misconfig_count: ([.Results[] | (.Misconfigurations // [])[]] | length),
       misconfigs: [.Results[] | .Target as $t | (.Misconfigurations // [])[] | {target: $t, id: .ID, severity: .Severity, title: .Title}]}
     | select((.targets | length) > 0)
     | .dependency_scan = (if (.dep_targets | length) == 0 then "NOT CHECKED (no dependency manifest found)"
                           elif .count > 0 then "findings" else "clean" end)' "$TRIVY_REPORT" 2>/dev/null)"; then
  printf '%s\n' "$TRIVY_OUT"
else
  echo "trivy fs: COULD NOT CHECK (exit ${TRIVY_RC}; exit 0 with no targets means nothing was found to scan)"
  grep -E 'FATAL|ERROR' "$TRIVY_ERR" | head -n 5 | grep . || tail -n 5 "$TRIVY_ERR"
fi; rm -f "$TRIVY_REPORT" "$TRIVY_ERR"
```

**trivy config (when a Dockerfile exists):**
```bash
TRIVY_CFG="$(mktemp)"; TRIVY_CFG_ERR="$(mktemp)"
trivy config --exit-code 0 --format json --severity HIGH,CRITICAL . > "$TRIVY_CFG" 2>"$TRIVY_CFG_ERR"; TRIVY_CFG_RC=$?
if [ "$TRIVY_CFG_RC" -eq 0 ] && jq -se 'length == 1 and (.[0] | type == "object" and (.Results | type) == "array"
      and all(.Results[]; type == "object" and (.Target | type) == "string"
        and ((.Vulnerabilities | type) | . == "array" or . == "null")
        and ((.Misconfigurations | type) | . == "array" or . == "null")
        and all((.Vulnerabilities // [])[], (.Misconfigurations // [])[]; type == "object")))' "$TRIVY_CFG" >/dev/null 2>&1 \
  && TRIVY_CFG_OUT="$(jq -e '{
       targets: [.Results[] | .Target],
       misconfig_count: ([.Results[] | (.Misconfigurations // [])[]] | length),
       misconfigs: [.Results[] | .Target as $t | (.Misconfigurations // [])[] | {target: $t, id: .ID, severity: .Severity, title: .Title}]}
     | select((.targets | length) > 0)' "$TRIVY_CFG" 2>/dev/null)"; then
  printf '%s\n' "$TRIVY_CFG_OUT"
else
  echo "trivy config: COULD NOT CHECK (exit ${TRIVY_CFG_RC}; exit 0 with no targets means no config file was found)"
  grep -E 'FATAL|ERROR' "$TRIVY_CFG_ERR" | head -n 5 | grep . || tail -n 5 "$TRIVY_CFG_ERR"
fi; rm -f "$TRIVY_CFG" "$TRIVY_CFG_ERR"
```

**osv-scanner (recursive directory mode):**
```bash
OSV_REPORT="$(mktemp)"; OSV_ERR="$(mktemp)"
osv-scanner scan -r --all-vulns --format=json . > "$OSV_REPORT" 2>"$OSV_ERR"; OSV_RC=$?
case "$OSV_RC" in 0|1) OSV_OK=1 ;; *) OSV_OK=0 ;; esac
# --all-vulns: by default osv-scanner exits 0 when every vulnerability is uncalled or unimportant
# (Go call analysis is on by default) yet still lists them in the JSON; with it, any listed one exits 1.
# The exit code and the finding count must then agree: exit 1 with no finding, or exit 0 with one, is not a result.
if [ "$OSV_OK" = 1 ] && jq -se 'length == 1 and (.[0] | type == "object" and (.results | type) == "array"
      and all(.results[]; type == "object" and ((.packages | type) | . == "array" or . == "null")
        and all((.packages // [])[]; type == "object" and (.package | type) == "object"
          and ((.vulnerabilities | type) | . == "array" or . == "null")
          and all((.vulnerabilities // [])[]; type == "object"))))' "$OSV_REPORT" >/dev/null 2>&1 \
  && OSV_OUT="$(jq -e --argjson rc "$OSV_RC" '{exit: $rc,
       results: [.results[] | (.packages // [])[] | {pkg: .package.name, ecosystem: .package.ecosystem, version: .package.version,
         vulns: [(.vulnerabilities // [])[] | {id: .id, aliases: .aliases, severity: (.database_specific.severity // (.severity[0].score | if . != null then "cvss_vector:\(.)" else null end) // "unknown"), summary: .summary}]}]}
     | .count = ([.results[].vulns[]] | length) | select((.exit == 1) == (.count > 0))' "$OSV_REPORT" 2>/dev/null)"; then
  printf '%s\n' "$OSV_OUT"
else
  echo "osv-scanner: COULD NOT CHECK (exit ${OSV_RC}; 128 means no packages found; if the error below names all-vulns (as -all-vulns), osv-scanner is older than 2.1.0)"
  head -n 5 "$OSV_ERR"
fi; rm -f "$OSV_REPORT" "$OSV_ERR"
```

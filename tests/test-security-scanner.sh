#!/usr/bin/env bash
# tests/test-security-scanner.sh — Tests for security scanner integration
set -u
PASS=0; FAIL=0; ERRORS=""

# Note: grep -qF -- "$needle" prevents needles starting with '--' (e.g., '--format=json') from being interpreted as grep flags
assert_contains() {
  local label="$1" needle="$2" haystack="$3"
  if printf '%s' "$haystack" | grep -qF -- "$needle"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    ERRORS="${ERRORS}\n  FAIL: ${label}\n    expected to contain: ${needle}\n    got: $(printf '%s' "$haystack" | head -c 200)"
  fi
}

assert_not_contains() {
  local label="$1" needle="$2" haystack="$3"
  if printf '%s' "$haystack" | grep -qF -- "$needle"; then
    FAIL=$((FAIL + 1))
    ERRORS="${ERRORS}\n  FAIL: ${label}\n    expected NOT to contain: ${needle}"
  else
    PASS=$((PASS + 1))
  fi
}

# ── Test: security_capabilities appears in session-start output ──
test_security_capabilities_in_output() {
  echo "--- test_security_capabilities_in_output ---"
  local output home
  # The hook writes under ~/.claude, so it gets a HOME of its own, never the one
  # this file was started with (#372). Regression: tests/test-suite-isolation.sh
  home="$(mktemp -d "${TMPDIR:-/tmp}/acs-secscan.XXXXXX")" || return 1
  output="$(HOME="${home}" bash hooks/session-start-hook.sh < /dev/null 2>/dev/null)" || true
  rm -rf "${home}"
  assert_contains "session-start emits security tools" "Security tools:" "$output"
  assert_contains "session-start emits semgrep capability" "semgrep=" "$output"
  assert_contains "session-start emits trivy capability" "trivy=" "$output"
  assert_contains "session-start emits osv_scanner capability" "osv_scanner=" "$output"
}

# ── Test: security-scanner removed from missing external skills ──
test_security_scanner_not_in_external_check() {
  echo "--- test_security_scanner_not_in_external_check ---"
  local hook_source
  hook_source="$(cat hooks/session-start-hook.sh)"
  assert_not_contains "security-scanner not in external skills loop" \
    "doc-coauthoring webapp-testing security-scanner" "$hook_source"
}

# ── Test: methodology hint exists in registry with correct triggers ──
test_methodology_hint_in_registry() {
  echo "--- test_methodology_hint_in_registry ---"
  local registry
  registry="$(cat config/default-triggers.json)"
  assert_contains "registry has deterministic-security-scan hint" \
    "deterministic-security-scan" "$registry"
  assert_contains "hint triggers include security keyword" \
    "security|vulnerabilit" "$registry"
  assert_not_contains "hint triggers exclude plain review" \
    '"(review|security' "$registry"
}

# ── Test: methodology hint fires in all phases ──
test_methodology_hint_phase_scoped() {
  echo "--- test_methodology_hint_phase_scoped ---"
  local hint_block
  hint_block="$(jq '.methodology_hints[] | select(.name == "deterministic-security-scan")' config/default-triggers.json 2>/dev/null)" || true
  assert_contains "hint fires in all phases" '"*"' "$hint_block"
  assert_contains "hint references bundled skill" "auto-claude-skills:security-scanner" "$hint_block"
}

# ── Test: REVIEW composition has updated invoke path ──
test_review_composition_invoke_path() {
  echo "--- test_review_composition_invoke_path ---"
  local registry
  registry="$(cat config/default-triggers.json)"
  assert_contains "REVIEW composition uses bundled invoke path" \
    "Skill(auto-claude-skills:security-scanner)" "$registry"
  assert_not_contains "REVIEW composition has no stale external path" \
    '"Skill(security-scanner)"' "$registry"
}

# ── Test: fallback registry has updated invoke path ──
test_fallback_registry_parity() {
  echo "--- test_fallback_registry_parity ---"
  local fallback
  fallback="$(cat config/fallback-registry.json)"
  assert_contains "fallback has new invoke path" "auto-claude-skills:security-scanner" "$fallback"
  assert_not_contains "fallback has no stale invoke path" '"Skill(security-scanner)"' "$fallback"
}

# ── Test: SKILL.md documents OSV-Scanner step ──
test_skill_md_documents_osv_scanner_step() {
  echo "--- test_skill_md_documents_osv_scanner_step ---"
  local skill_md
  # The scan command moved to references/dependency-scans.md; the model reads both.
  skill_md="$(cat skills/security-scanner/SKILL.md skills/security-scanner/references/dependency-scans.md)"
  assert_contains "SKILL.md mentions OSV-Scanner step" "OSV-Scanner" "$skill_md"
  assert_contains "SKILL.md documents osv-scanner scan command" "osv-scanner scan" "$skill_md"
  assert_contains "SKILL.md mentions GHSA/registry-native advisories" "registry-native" "$skill_md"
  assert_contains "SKILL.md documents JSON output flag" "--format=json" "$skill_md"
  assert_contains "SKILL.md mentions install fallback" "github.com/google/osv-scanner" "$skill_md"
}

# ── Test: SKILL.md documents dependency-provenance (slopsquat) step ──
test_skill_md_documents_dependency_provenance() {
  echo "--- test_skill_md_documents_dependency_provenance ---"
  local skill_md
  skill_md="$(cat skills/security-scanner/SKILL.md)"
  assert_contains "SKILL.md has a Dependency Provenance step" "Dependency Provenance" "$skill_md"
  assert_contains "SKILL.md names the slopsquatting threat" "Slopsquatting" "$skill_md"
  assert_contains "SKILL.md distinguishes the typosquat case" "typosquat" "$skill_md"
  assert_contains "SKILL.md mandates registry resolution, not memory" "resolve" "$skill_md"
  assert_contains "SKILL.md gives an npm resolver command" "npm view" "$skill_md"
  assert_contains "SKILL.md gives a pip resolver command" "pip index versions" "$skill_md"
  # The check must target NEWLY-ADDED deps in the diff, not a full re-scan
  assert_contains "SKILL.md scopes the check to added dependencies" "newly-added" "$skill_md"
}

# ── Test: agent-team-review security lens checks dependency provenance ──
test_review_security_lens_checks_provenance() {
  echo "--- test_review_security_lens_checks_provenance ---"
  local review_md
  # The security lens prompt lives in references/ (re-attach budget split).
  review_md="$(awk '/^[[:space:]]*name: "security-reviewer"/{f=1;next} f && /^[[:space:]]*name: "/{exit} f' \
    skills/agent-team-review/references/reviewer-prompts.md)"
  assert_contains "security lens names provenance" "provenance" "$review_md"
  assert_contains "security lens names slopsquatting" "slopsquatting" "$review_md"
}

# ── Test: the documented gitleaks command reports a planted secret ──
# Without --report-path, gitleaks v8 writes no JSON to stdout, so the jq in
# Step 4 got no input and printed nothing: a repo full of secrets read as
# clean. `--report-path -` means stdout only from gitleaks 8.22, so the skill
# writes the report to a temp file it then reads. Runs the command exactly as
# SKILL.md documents it, against a scratch repo, so the assertion is on the
# real producer's bytes.
test_gitleaks_command_reports_planted_secret() {
  echo "--- test_gitleaks_command_reports_planted_secret ---"
  local cmd n skill_md
  skill_md="$(cat skills/security-scanner/SKILL.md)"
  # The command line, not prose that names it, starts with the report variable.
  n="$(grep -cE '^GL_REPORT=.*gitleaks detect --source' skills/security-scanner/SKILL.md)"
  assert_contains "SKILL.md documents exactly one gitleaks detect command" "count=1;" "count=${n};"
  cmd="$(grep -E '^GL_REPORT=.*gitleaks detect --source' skills/security-scanner/SKILL.md | head -1)"
  assert_contains "gitleaks command writes its report to a file it reads" '--report-path "$GL_REPORT"' "$cmd"
  assert_contains "gitleaks command reads that report" 'jq' "$cmd"
  assert_contains "gitleaks command redacts secret values" "--redact" "$cmd"
  # gitleaks' stderr is its "N commits scanned" and ERR lines and never a
  # secret; discarding it turns a scan of zero commits into a clean count: 0.
  assert_not_contains "gitleaks command keeps its scan summary visible" "2>/dev/null" "$cmd"
  # Uncommitted work is scanned with protect; committing first would put an
  # unfound secret into history.
  assert_contains "SKILL.md scans uncommitted changes with gitleaks protect" "gitleaks protect --staged" "$skill_md"
  assert_not_contains "SKILL.md never says to commit before scanning" "commit before this step" "$skill_md"
  # protect logs "0 commits scanned" on every run, so detect's pass rule would
  # make every clean uncommitted-work scan read as could-not-check.
  assert_contains "SKILL.md gives protect its own pass rule" "For \`protect\`, which always logs \`0 commits scanned\`" "$skill_md"

  if ! command -v gitleaks >/dev/null 2>&1 || ! command -v jq >/dev/null 2>&1; then
    echo "  SKIP: gitleaks or jq not installed; behavioural check not run"
    return 0
  fi
  local tmp out count key secret built
  tmp="$(mktemp -d "${TMPDIR:-/tmp}/acs-gitleaks.XXXXXX")" || return 1
  # Assembled at runtime so this file carries no key-shaped literal.
  key="AKIA""Z4XQ7NWPR2BTK5MD"
  secret="wJalrXUtnFEMI/K7MDENG/""bPxRfiCYzQ8vN2kLp4"
  printf 'aws_access_key_id = %s\naws_secret_access_key = %s\n' "$key" "$secret" > "${tmp}/creds.txt"
  # The user's git and gitleaks config stay out: a global pre-commit hook (a
  # secret scanner, likely where gitleaks is installed), commit signing, an
  # inherited GIT_DIR, or a GITLEAKS_CONFIG without the AWS rules would
  # otherwise turn a fixture failure into a false skill defect.
  out="$(
    unset GIT_DIR GIT_WORK_TREE GITLEAKS_CONFIG GITLEAKS_CONFIG_TOML
    export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
    cd "$tmp" || exit 1
    git init -q && git add creds.txt \
      && git -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -q --no-verify -m planted \
      || { echo "FIXTURE-NOT-BUILT"; exit 0; }
    eval "$cmd" 2>/dev/null
  )" || true
  rm -rf "$tmp"
  case "$out" in
    *FIXTURE-NOT-BUILT*)
      FAIL=$((FAIL + 1))
      ERRORS="${ERRORS}\n  FAIL: could not build the gitleaks fixture repo (git init/add/commit failed); the skill was not tested"
      return 0 ;;
  esac
  count="$(printf '%s' "$out" | jq -r '.count' 2>/dev/null)"
  case "$count" in
    ''|null|0|*[!0-9]*)
      FAIL=$((FAIL + 1))
      ERRORS="${ERRORS}\n  FAIL: documented gitleaks command reports the planted secret\n    got count: '${count}' output: $(printf '%s' "$out" | head -c 200)" ;;
    *) PASS=$((PASS + 1)) ;;
  esac
  # The jq projection, not --redact, is what keeps these out of the parsed
  # output; --redact is pinned by the flag assertion above.
  assert_not_contains "parsed gitleaks output carries no key value" "$key" "$out"
  assert_not_contains "parsed gitleaks output carries no secret value" "$secret" "$out"
}

# ── Test: the SAST fast scan still scans when the branch deletes a file ──
# `git diff --name-only` lists deleted files too, and one missing path makes
# opengrep scan nothing: count 0, "File not found" in .errors, paths.scanned
# empty (measured on opengrep 1.26.0). The old command dropped stderr and read
# only .results, so a branch that deleted any file got a clean SAST result.
# Runs the documented fast-scan block, guards included, against a scratch repo
# whose branch deletes one file and adds one finding, and against one with no
# main branch. `--config auto` is swapped for a local rule so the check needs
# no network: the file list is under test, not the rule source.
test_sast_fast_scan_survives_a_deleted_file() {
  echo "--- test_sast_fast_scan_survives_a_deleted_file ---"
  local block n skill_md scans with_errors
  skill_md="$(cat skills/security-scanner/SKILL.md)"
  # The fenced block after the "Fast scan" heading, without its fences.
  block="$(sed -n '/^\*\*Fast scan/,/^```$/p' skills/security-scanner/SKILL.md | sed '1,2d;$d')"
  n="$(printf '%s\n' "$block" | grep -cE '^git diff --name-only -z --diff-filter=d "\$BASE\.\.HEAD" \| xargs -0 ')"
  assert_contains "fast-scan block has exactly one filtered scan of the branch" "count=1;" "count=${n};"
  assert_contains "fast-scan block resolves the base once and stops without main" \
    'BASE="$(git merge-base HEAD main)" ||' "$block"
  assert_contains "fast-scan block uses --config auto, which the test swaps out" "--config auto" "$block"
  assert_contains "SKILL.md's last-commit fallback leaves deleted files out too" \
    'git diff --name-only -z --diff-filter=d HEAD~1' "$skill_md"
  # Every documented SAST scan shows its errors, how many files it scanned, and
  # which files it did not fully parse; a projection of .results alone turns a
  # scan of nothing into count: 0.
  scans="$(grep -cF '"$SAST_BIN" scan' skills/security-scanner/SKILL.md)"
  with_errors="$(grep -F '"$SAST_BIN" scan' skills/security-scanner/SKILL.md | grep -F 'select(.level == "error")' \
    | grep -F 'not_fully_parsed' | grep -cF '.paths.scanned')"
  assert_contains "every SAST scan command reports errors, files scanned and unparsed files" \
    "scans=${scans};" "scans=${with_errors};"
  assert_contains "SKILL.md gives the SAST pass rule" \
    '`count: 0` is a pass only when `errors` is empty and `scanned` is above 0' "$skill_md"

  local bin
  bin="$(command -v opengrep || command -v semgrep || true)"
  if [ -z "$bin" ] || ! command -v jq >/dev/null 2>&1; then
    echo "  SKIP: no SAST binary or jq installed; behavioural check not run"
    return 0
  fi
  local tmp out count mutant main_out
  tmp="$(mktemp -d "${TMPDIR:-/tmp}/acs-sast.XXXXXX")" || return 1
  # The bash rule makes the scanner parse partial.sh, whose one line (taken from
  # hooks/skill-gate.sh) parses only partly: a level "warn" entry. That file is
  # named as not fully parsed; the scan of the rest still stands.
  printf 'rules:\n  - id: acs-probe-eval\n    pattern: eval(...)\n    message: eval call\n    languages: [python]\n    severity: WARNING\n  - id: acs-probe-rm\n    pattern: rm -rf $X\n    message: rm call\n    languages: [bash]\n    severity: WARNING\n' \
    > "${tmp}/rule.yml"
  block="${block//--config auto/--config ${tmp}/rule.yml}"
  # The branch's own deletion, not a dropped finding, is what must not empty the scan.
  mutant="${block//--diff-filter=d /}"
  # The user's git config stays out, as in the gitleaks fixture above. Each
  # block runs in its own bash, because it ends with exit on its guards.
  # opengrep writes ~/.opengrep/semgrep.log, ~/.cache/opengrep and
  # semgrep-*.rules in TMPDIR, so the scans get a HOME and TMPDIR inside $tmp.
  mkdir -p "${tmp}/home" "${tmp}/tmp" || return 1
  out="$(
    unset GIT_DIR GIT_WORK_TREE
    export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
    export HOME="${tmp}/home" TMPDIR="${tmp}/tmp" XDG_CACHE_HOME="${tmp}/home/.cache"
    g() { git -c user.email=t@t -c user.name=t -c commit.gpgsign=false "$@"; }
    cd "$tmp" || exit 1
    git init -q -b main repo && cd repo \
      && printf 'x = 1\n' > gone.py && git add gone.py && g commit -q --no-verify -m base \
      && git checkout -q -b feature && git rm -q gone.py \
      && printf 'x = eval(input())\n' > hit.py \
      && printf '%s\n' 'case "$m" in a) ;; *) m=""; [ -f "${r}/p.json" ] && \' > partial.sh \
      && git add hit.py partial.sh && g commit -q --no-verify -m change \
      || { echo "FIXTURE-NOT-BUILT"; exit 0; }
    bash -c "$block" 2>/dev/null
    echo "@@MUTANT@@"
    bash -c "$mutant" 2>/dev/null
  )" || true
  # A repo whose default branch is not main: the block must say it could not
  # check, never that nothing was left to scan.
  main_out="$(
    unset GIT_DIR GIT_WORK_TREE
    export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
    export HOME="${tmp}/home" TMPDIR="${tmp}/tmp" XDG_CACHE_HOME="${tmp}/home/.cache"
    g() { git -c user.email=t@t -c user.name=t -c commit.gpgsign=false "$@"; }
    cd "$tmp" || exit 1
    git init -q -b master nomain && cd nomain \
      && printf 'x = 1\n' > a.py && git add a.py && g commit -q --no-verify -m base \
      && git checkout -q -b feature && printf 'x = eval(input())\n' > hit.py \
      && git add hit.py && g commit -q --no-verify -m change \
      || { echo "FIXTURE-NOT-BUILT"; exit 0; }
    bash -c "$block" 2>/dev/null
  )" || true
  rm -rf "$tmp"
  case "${out}${main_out}" in
    *FIXTURE-NOT-BUILT*)
      FAIL=$((FAIL + 1))
      ERRORS="${ERRORS}\n  FAIL: could not build the SAST fixture repos (git init/commit failed); the skill was not tested"
      return 0 ;;
  esac
  count="$(printf '%s' "${out%%@@MUTANT@@*}" | jq -r '.count' 2>/dev/null)"
  case "$count" in
    ''|null|0|*[!0-9]*)
      FAIL=$((FAIL + 1))
      ERRORS="${ERRORS}\n  FAIL: documented SAST fast scan reports the finding on a branch that deletes a file\n    got count: '${count}' output: $(printf '%s' "$out" | head -c 300)" ;;
    *) PASS=$((PASS + 1)) ;;
  esac
  assert_contains "a partly parsed file is named, and is not a scan error" \
    'errors=0;unparsed=["partial.sh"];' \
    "$(printf '%s' "${out%%@@MUTANT@@*}" | jq -r '"errors=\(.errors | length);unparsed=\(.not_fully_parsed | tojson);"' 2>/dev/null)"
  # Without the filter the scan covers nothing; the projection must say so
  # rather than read as clean.
  assert_contains "a scan of nothing shows its error, not just count: 0" \
    "File not found" "$(printf '%s' "${out#*@@MUTANT@@}" | jq -r '.errors[]?' 2>/dev/null)"
  assert_contains "no main branch reads as could not check" "no merge base with main: could not check" "$main_out"
  assert_not_contains "no main branch never reads as nothing to scan" "no changed files left" "$main_out"
}

# ── Test: trivy and OSV scans have three outcomes ──
# Each block in references/dependency-scans.md (trivy fs, trivy config, OSV)
# prints a projection or COULD NOT CHECK, never both. A failed scan, no output,
# a report followed by garbage, a missing or wrongly typed field, a nested
# element of the wrong type, a scan that covered no target, or an OSV exit code
# that disagrees with its findings must never print a clean-looking projection.
# Before this, both trivy pipes discarded trivy's exit status, an empty
# directory read as count: 0 (measured on trivy 0.77.0), and OSV was read by a
# package list that lists only vulnerable packages. The blocks are lifted from
# the reference file and run under bash and zsh against stub binaries, and the
# trivy fs block also, unchanged, against real trivy when it is installed.
_SS_REF="skills/security-scanner/references/dependency-scans.md"
_ss_block() {  # <heading-prefix>: the first ```bash fence after that heading line
  awk -v h="$1" 'index($0, h) == 1 {f = 1; next} f && /^```bash$/ {b = 1; next} b && /^```$/ {exit} b {print}' "${_SS_REF}"
}
_ss_run() {  # <shell> <block-file> <dir> <stub-out> <stub-rc> -> stdout+stderr
  ( cd "$3" && PATH="${_SS_TMP}/bin:${PATH}" STUB_OUT="$4" STUB_RC="$5" "$1" "$2" ) 2>&1
}
_ss_cnc() {  # <label> <expected COULD NOT CHECK prefix> <must-not-contain> <output>
  assert_contains "$1 reads COULD NOT CHECK" "$2" "$4"
  assert_not_contains "$1 prints no projection" "$3" "$4"
}
test_dependency_scans_report_what_they_scanned() {
  echo "--- test_dependency_scans_report_what_they_scanned ---"
  local skill_md ref shells sh fs cfg osv out f n
  skill_md="$(cat skills/security-scanner/SKILL.md)"
  ref="$(cat "${_SS_REF}" 2>/dev/null)"
  assert_contains "SKILL.md points trivy at the reference blocks" 'Read `references/dependency-scans.md` and run its **trivy fs** block' "$skill_md"
  assert_contains "SKILL.md points OSV at the reference block" 'run its **osv-scanner** block' "$skill_md"
  assert_contains "SKILL.md gives the trivy dependency_scan reading" '`NOT CHECKED (no dependency manifest found)`' "$skill_md"
  assert_contains "SKILL.md gives the OSV pass rule by exit code" '`exit: 0` is a pass (packages found, none vulnerable)' "$skill_md"
  assert_not_contains "OSV is never skipped silently" "skipped silently" "$skill_md"
  assert_contains "the report has a slot for an unchecked scan" '`<tool>: not checked (<reason>)`' "$skill_md"
  assert_contains "the report has a trivy misconfigurations table" "### Trivy (Misconfigurations)" "$skill_md"
  # A repo's trivy.yaml or TRIVY_EXIT_CODE would otherwise turn findings into exit 1.
  assert_contains "trivy fs overrides a repo's exit-code setting" "trivy fs --exit-code 0 " "$ref"
  assert_contains "trivy config overrides a repo's exit-code setting" "trivy config --exit-code 0 " "$ref"
  # Without --all-vulns, uncalled Go vulnerabilities exit 0 while the JSON lists
  # them, so the exit/count agreement check would hide real findings.
  assert_contains "osv counts every listed vulnerability in its exit code" "osv-scanner scan -r --all-vulns " "$ref"
  assert_contains "SKILL.md states the osv-scanner version --all-vulns needs" "osv-scanner 2.1.0 or later" "$skill_md"

  if ! command -v jq >/dev/null 2>&1; then
    echo "  SKIP: jq not installed; behavioural checks not run"
    return 0
  fi
  _SS_TMP="$(mktemp -d "${TMPDIR:-/tmp}/acs-depscan.XXXXXX")" || return 1
  mkdir -p "${_SS_TMP}/bin" "${_SS_TMP}/fx" "${_SS_TMP}/cwd"
  printf '#!/bin/sh\n[ -f "${STUB_ERR:-}" ] && cat "$STUB_ERR" >&2\n[ -f "$STUB_OUT" ] && cat "$STUB_OUT"\nexit "$STUB_RC"\n' > "${_SS_TMP}/bin/trivy"
  cp "${_SS_TMP}/bin/trivy" "${_SS_TMP}/bin/osv-scanner"
  chmod +x "${_SS_TMP}/bin/trivy" "${_SS_TMP}/bin/osv-scanner"
  fs="${_SS_TMP}/fs.sh"; cfg="${_SS_TMP}/cfg.sh"; osv="${_SS_TMP}/osv.sh"
  _ss_block '**trivy fs (' > "$fs"
  _ss_block '**trivy config (' > "$cfg"
  _ss_block '**osv-scanner (' > "$osv"
  for f in "$fs" "$cfg" "$osv"; do
    n="$(grep -c . "$f")"
    case "$n" in [0-4]) FAIL=$((FAIL + 1)); ERRORS="${ERRORS}\n  FAIL: extracted $(basename "$f") has ${n} lines" ;; *) PASS=$((PASS + 1)) ;; esac
  done
  local x="${_SS_TMP}/fx"
  printf '%s' '{"Results":[{"Target":"package-lock.json","Class":"lang-pkgs"}]}' > "$x/lock.json"
  printf '%s' '{"Results":[{"Target":"package-lock.json","Class":"lang-pkgs","Vulnerabilities":[{"PkgName":"lodash","InstalledVersion":"4.17.4","FixedVersion":"4.17.21","Severity":"HIGH","VulnerabilityID":"CVE-1","Title":"t"}]}]}' > "$x/lock-vuln.json"
  printf '%s' '{"Results":[{"Target":"Dockerfile","Class":"config","Misconfigurations":[{"ID":"DS-0002","Severity":"HIGH","Title":"root"}]}]}' > "$x/docker.json"
  { cat "$x/lock.json"; printf ' BROKEN'; } > "$x/lock-garbage.json"
  cat "$x/lock.json" "$x/lock.json" > "$x/two-reports.json"
  printf '%s' '{"Results":42}' > "$x/results-42.json"
  printf '%s' '{"Results":false}' > "$x/results-false.json"
  printf '%s' '{"Results":[42]}' > "$x/results-elem-42.json"
  printf '%s' '{"Results":[]}' > "$x/results-empty.json"
  printf '%s' '{"Results":[null]}' > "$x/results-elem-null.json"
  printf '%s' '{"Results":[{"Target":"package-lock.json","Class":"lang-pkgs","Vulnerabilities":[null]}]}' > "$x/vuln-elem-null.json"
  printf '%s' '{"Results":[{"Target":"Dockerfile","Class":"config","Misconfigurations":[null]}]}' > "$x/misconf-elem-null.json"
  printf '%s' '{"Results":[{"Class":"lang-pkgs"}]}' > "$x/results-no-target.json"
  printf '%s' '{"Results":[{"Target":"package-lock.json","Class":"lang-pkgs","Vulnerabilities":false}]}' > "$x/vulns-false.json"
  printf '%s' '{"Results":[{"Target":"Dockerfile","Class":"config","Misconfigurations":{"a":1}}]}' > "$x/misconf-object.json"
  printf '%s' '{"SchemaVersion":2,"ArtifactName":"."}' > "$x/no-results.json"
  : > "$x/empty.json"
  printf '%s' '{"results":[]}' > "$x/osv-clean.json"
  printf '%s' '{"results":[{"packages":[{"package":{"name":"lodash","ecosystem":"npm","version":"4.17.4"},"vulnerabilities":[{"id":"GHSA-x","aliases":["CVE-1"],"summary":"s"}]}]}]}' > "$x/osv-vuln.json"
  { cat "$x/osv-clean.json"; printf ' BROKEN'; } > "$x/osv-garbage.json"
  printf '%s' 'null' > "$x/null.json"
  printf '%s' '{}' > "$x/osv-no-results.json"
  printf '%s' '{"results":42}' > "$x/osv-results-42.json"
  printf '%s' '{"results":false}' > "$x/osv-results-false.json"
  printf '%s' '{"results":[{"packages":42}]}' > "$x/osv-packages-42.json"
  printf '%s' '{"results":[{"packages":[42]}]}' > "$x/osv-package-elem-42.json"
  printf '%s' '{"results":[{"packages":false}]}' > "$x/osv-packages-false.json"
  printf '%s' '{"results":[{"packages":[{"package":null,"vulnerabilities":[{"id":"x"}]}]}]}' > "$x/osv-package-null.json"
  printf '%s' '{"results":[{"packages":[{"package":{"name":"a"},"vulnerabilities":[null]}]}]}' > "$x/osv-vuln-elem-null.json"
  printf '%s' '{"results":[{"packages":[{"package":{"name":"a"},"vulnerabilities":false}]}]}' > "$x/osv-vulns-false.json"
  printf 'INFO one\nINFO two\nINFO three\nINFO four\nINFO five\nINFO six\nFATAL db download failed\n' > "$x/trivy-stderr.txt"

  shells="bash"; command -v zsh >/dev/null 2>&1 && shells="bash zsh"
  for sh in $shells; do
    # trivy fs: the three readings, then every shape that must not read as a result.
    out="$(_ss_run "$sh" "$fs" "${_SS_TMP}/cwd" "$x/lock.json" 0)"
    assert_contains "${sh}: trivy fs clean lockfile reads clean" '"dependency_scan": "clean"' "$out"
    assert_not_contains "${sh}: trivy fs clean lockfile is not could-not-check" "COULD NOT CHECK" "$out"
    out="$(_ss_run "$sh" "$fs" "${_SS_TMP}/cwd" "$x/lock-vuln.json" 0)"
    assert_contains "${sh}: trivy fs vulnerable lockfile reads findings" '"dependency_scan": "findings"' "$out"
    out="$(_ss_run "$sh" "$fs" "${_SS_TMP}/cwd" "$x/docker.json" 0)"
    assert_contains "${sh}: trivy fs Dockerfile-only reads dependency NOT CHECKED" '"dependency_scan": "NOT CHECKED (no dependency manifest found)"' "$out"
    assert_contains "${sh}: trivy fs counts a Dockerfile misconfiguration" '"misconfig_count": 1' "$out"
    while read -r f rc label; do
      out="$(_ss_run "$sh" "$fs" "${_SS_TMP}/cwd" "$x/$f" "$rc")"
      _ss_cnc "${sh}: trivy fs ${label}" "trivy fs: COULD NOT CHECK" "dependency_scan" "$out"
    done <<'CASES'
lock.json 1 trivy-exit-1
lock-garbage.json 0 report-then-garbage
two-reports.json 0 two-reports
results-42.json 0 Results-not-array
results-false.json 0 Results-false
results-elem-42.json 0 Results-element-not-object
results-elem-null.json 0 Results-element-null
results-no-target.json 0 Results-element-without-Target
vulns-false.json 0 Vulnerabilities-false
vuln-elem-null.json 0 Vulnerabilities-element-null
misconf-elem-null.json 0 Misconfigurations-element-null
misconf-object.json 0 Misconfigurations-object
results-empty.json 0 no-targets
no-results.json 0 no-Results-key
empty.json 0 no-output
CASES
    # A failed run names its cause even behind more than five INFO lines.
    out="$( cd "${_SS_TMP}/cwd" && PATH="${_SS_TMP}/bin:${PATH}" STUB_OUT="$x/lock.json" STUB_RC=1 \
      STUB_ERR="$x/trivy-stderr.txt" "$sh" "$fs" 2>&1 )"
    assert_contains "${sh}: trivy fs failure shows trivy's FATAL line" "FATAL db download failed" "$out"
    out="$( cd "${_SS_TMP}/cwd" && PATH="${_SS_TMP}/bin:${PATH}" STUB_OUT="$x/docker.json" STUB_RC=1 \
      STUB_ERR="$x/trivy-stderr.txt" "$sh" "$cfg" 2>&1 )"
    assert_contains "${sh}: trivy config failure shows trivy's FATAL line" "FATAL db download failed" "$out"
    # trivy config
    out="$(_ss_run "$sh" "$cfg" "${_SS_TMP}/cwd" "$x/docker.json" 0)"
    assert_contains "${sh}: trivy config report lists its target" '"Dockerfile"' "$out"
    assert_contains "${sh}: trivy config counts its misconfiguration" '"misconfig_count": 1' "$out"
    while read -r f rc label; do
      out="$(_ss_run "$sh" "$cfg" "${_SS_TMP}/cwd" "$x/$f" "$rc")"
      _ss_cnc "${sh}: trivy config ${label}" "trivy config: COULD NOT CHECK" "misconfig_count" "$out"
    done <<'CASES'
docker.json 1 trivy-exit-1
lock-garbage.json 0 report-then-garbage
results-42.json 0 Results-not-array
results-elem-42.json 0 Results-element-not-object
results-elem-null.json 0 Results-element-null
misconf-object.json 0 Misconfigurations-object
misconf-elem-null.json 0 Misconfigurations-element-null
results-empty.json 0 no-targets
no-results.json 0 no-Results-key
empty.json 0 no-output
CASES
    # OSV
    out="$(_ss_run "$sh" "$osv" "${_SS_TMP}/cwd" "$x/osv-clean.json" 0)"
    assert_contains "${sh}: osv exit 0 is a pass" '"exit": 0' "$out"
    assert_not_contains "${sh}: osv exit 0 is not could-not-check" "COULD NOT CHECK" "$out"
    out="$(_ss_run "$sh" "$osv" "${_SS_TMP}/cwd" "$x/osv-vuln.json" 1)"
    assert_contains "${sh}: osv exit 1 reports its finding" '"count": 1' "$out"
    while read -r f rc label; do
      out="$(_ss_run "$sh" "$osv" "${_SS_TMP}/cwd" "$x/$f" "$rc")"
      _ss_cnc "${sh}: osv ${label}" "osv-scanner: COULD NOT CHECK" '"exit":' "$out"
    done <<'CASES'
osv-clean.json 128 no-packages
osv-clean.json 127 general-error
osv-clean.json 1 exit-1-without-finding
osv-vuln.json 0 exit-0-with-finding
osv-garbage.json 0 report-then-garbage
null.json 0 null-report
osv-no-results.json 0 no-results-key
osv-results-42.json 0 results-not-array
osv-results-false.json 0 results-false
osv-packages-42.json 0 packages-not-array
osv-package-elem-42.json 0 package-element-not-object
osv-packages-false.json 0 packages-false
osv-vulns-false.json 0 vulnerabilities-false
osv-package-null.json 1 package-null
osv-vuln-elem-null.json 1 vulnerability-element-null
empty.json 0 no-output
CASES
  done

  local real; real="$(command -v trivy || true)"
  if [ -z "$real" ]; then
    echo "  SKIP: trivy not installed; real-output check not run"
    rm -rf "${_SS_TMP}"; return 0
  fi
  # The documented block runs unchanged; a shim adds a private scan cache and
  # reuses the vulnerability DB and checks bundle from trivy's default cache
  # through symlinks (--skip-db-update and --skip-check-update: no writes to them).
  local default_cache d r="${_SS_TMP}/real"
  default_cache="$("$real" fs --help 2>/dev/null | sed -n 's/.*--cache-dir .*(default "\(.*\)").*/\1/p' | head -1)"
  mkdir -p "$r/bin" "$r/cache" "$r/empty" "$r/lock" "$r/docker"
  [ -n "$default_cache" ] && [ -d "${default_cache}/db" ] && ln -s "${default_cache}/db" "$r/cache/db"
  [ -n "$default_cache" ] && [ -d "${default_cache}/policy" ] && ln -s "${default_cache}/policy" "$r/cache/policy"
  # trivy config rejects --skip-db-update (it uses no vulnerability DB), so only fs gets it.
  printf '#!/bin/sh\nsub="$1"; shift\ndb=""; [ "$sub" = fs ] && db="--skip-db-update"\nexec "%s" "$sub" --cache-dir "%s" $db --skip-check-update "$@"\n' \
    "$real" "$r/cache" > "$r/bin/trivy"
  chmod +x "$r/bin/trivy"
  printf '%s' '{"name":"x","version":"1.0.0","lockfileVersion":3,"packages":{"":{"name":"x","version":"1.0.0","dependencies":{"left-pad":"1.3.0"}},"node_modules/left-pad":{"version":"1.3.0"}}}' \
    > "$r/lock/package-lock.json"
  printf 'FROM ubuntu:latest\nUSER root\n' > "$r/docker/Dockerfile"
  # A repo that sets trivy's exit code for its CI: findings must still be reported.
  printf 'exit-code: 1\n' > "$r/docker/trivy.yaml"
  # Whether this machine can scan at all is decided once, outside the block, so a
  # block that rejects real trivy output fails rather than reading as a skip.
  if ! ( cd "$r/lock" && PATH="$r/bin:${PATH}" trivy fs --exit-code 0 --scanners vuln,misconfig --format json . >/dev/null 2>&1 ); then
    echo "  SKIP: real trivy cannot scan here (no cached DB?); real-output check not run"
    rm -rf "${_SS_TMP}"; return 0
  fi
  for d in empty lock docker; do
    out="$( cd "$r/$d" && PATH="$r/bin:${PATH}" bash "$fs" 2>&1 )"
    case "$d" in
      empty)  assert_contains "real trivy: an empty directory reads COULD NOT CHECK" "trivy fs: COULD NOT CHECK" "$out" ;;
      lock)   assert_contains "real trivy: a lockfile is a scanned dependency target" '"package-lock.json"' "$out"
              assert_contains "real trivy: a clean lockfile reads clean" '"dependency_scan": "clean"' "$out" ;;
      docker) assert_contains "real trivy: a Dockerfile alone leaves dependencies NOT CHECKED" '"dependency_scan": "NOT CHECKED' "$out"
              assert_not_contains "real trivy: a repo exit-code setting does not hide findings" "COULD NOT CHECK" "$out"
              case "$(printf '%s' "$out" | jq -r '.misconfig_count' 2>/dev/null)" in
                ''|null|0|*[!0-9]*)
                  FAIL=$((FAIL + 1))
                  ERRORS="${ERRORS}\n  FAIL: real trivy: a Dockerfile's HIGH misconfigurations are counted\n    got: ${out}" ;;
                *) PASS=$((PASS + 1)) ;;
              esac ;;
    esac
  done
  # The trivy config block, unchanged, against the same repo exit-code setting.
  out="$( cd "$r/docker" && PATH="$r/bin:${PATH}" bash "$cfg" 2>&1 )"
  assert_not_contains "real trivy config: a repo exit-code setting does not hide findings" "COULD NOT CHECK" "$out"
  case "$(printf '%s' "$out" | jq -r '.misconfig_count' 2>/dev/null)" in
    ''|null|0|*[!0-9]*)
      FAIL=$((FAIL + 1))
      ERRORS="${ERRORS}\n  FAIL: real trivy config: a root Dockerfile's misconfiguration is counted\n    got: ${out}" ;;
    *) PASS=$((PASS + 1)) ;;
  esac
  rm -rf "${_SS_TMP}"
}

# ══════════════════════════════════════════════════════════════════
# Run tests
# ══════════════════════════════════════════════════════════════════
test_security_capabilities_in_output
test_security_scanner_not_in_external_check
test_methodology_hint_in_registry
test_methodology_hint_phase_scoped
test_review_composition_invoke_path
test_fallback_registry_parity
test_skill_md_documents_osv_scanner_step
test_skill_md_documents_dependency_provenance
test_review_security_lens_checks_provenance
test_gitleaks_command_reports_planted_secret
test_sast_fast_scan_survives_a_deleted_file
test_dependency_scans_report_what_they_scanned

echo ""
echo "Results: ${PASS} passed, ${FAIL} failed"
if [ -n "$ERRORS" ]; then
  printf '%b\n' "$ERRORS"
  exit 1
fi
exit 0

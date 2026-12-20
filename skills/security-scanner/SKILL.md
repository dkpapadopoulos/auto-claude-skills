---
name: security-scanner
description: Use when reviewing code changes for security issues — during REVIEW phase or on explicit security, vulnerability, SAST, or secret-scan requests — running a STRIDE threat-model pre-pass, then available Semgrep/Opengrep, Trivy, and Gitleaks scanners with a self-healing fix loop
---

# Security Scanner

Hybrid deterministic scanning: CLI tools find vulnerabilities, you fix them.

## When to Use

During REVIEW phase, after code changes are complete. Also invocable on explicit security requests.

## Step 0: STRIDE Threat-Model Pre-Pass

Before running tools, spend ~60 seconds orienting the scan with a STRIDE pass over
the change. Tools find known patterns; this catches the design-level risk a linter
can't see, and tells you *which* findings matter for *this* diff. Keep it to one line
per category — skip any that plainly don't apply.

| STRIDE | Ask of this change | Typical tells |
|--------|--------------------|---------------|
| **S**poofing | Can a caller fake identity / bypass authn? | new endpoint, token check, session handling |
| **T**ampering | Can inputs or stored data be altered untrusted? | request parsing, file writes, deserialization |
| **R**epudiation | Is a security-relevant action unlogged / unattributable? | new mutation with no audit log |
| **I**nformation disclosure | Can secrets / PII leak? | logging, error messages, new response fields, broad scopes |
| **D**enial of service | Can input cause unbounded work? | unpaginated query, regex on user input, recursion, large upload |
| **E**levation of privilege | Can a user gain rights they shouldn't? | authz check, role/permission change, admin path |

Use the result to **prioritize triage in Step 5**: a finding on a STRIDE axis you
flagged as live for this diff outranks an equal-severity finding on an axis that
doesn't apply here. If the change handles untrusted input AND private data AND an
outbound/privileged action, that is the lethal-trifecta surface — invoke
`agent-safety-review` rather than treating it as a routine scan.

## Step 1: Detect Available Tools

Pick the SAST binary (prefer opengrep, fall back to semgrep), then check the rest:

```bash
SAST_BIN="$(command -v opengrep || command -v semgrep || true)"
[ -n "$SAST_BIN" ] && echo "sast: $SAST_BIN" || echo "sast: not installed"
command -v trivy && echo "trivy: available" || echo "trivy: not installed"
command -v osv-scanner && echo "osv-scanner: available" || echo "osv-scanner: not installed (optional)"
command -v gitleaks && echo "gitleaks: available" || echo "gitleaks: not installed"
```

Why opengrep first: it's a fork of Semgrep v1.100.0 (LGPL 2.1) that produces byte-identical JSON for the fields this skill consumes (`check_id`, `extra.severity`, `path`, `start.line`, `extra.message`), uses the same `--config auto` registry (`semgrep.dev/c/auto`), honors `.semgrepignore`, and ships as a single signed binary with no Python dependency. It also returns real `extra.fingerprint` and `extra.lines` values that semgrep gates behind a login.

If **no SAST binary and no trivy** is installed, fall back to LLM-only code review and recommend installation:
- Opengrep (preferred): download the signed binary from https://github.com/opengrep/opengrep/releases or run the official install script
- Semgrep (fallback): `brew install semgrep` or `pip install semgrep`
- Trivy: `brew install trivy`
- Gitleaks: `brew install gitleaks`

## Step 2: Run SAST (Opengrep or Semgrep)

If a SAST binary is available, scan for code vulnerabilities. The `$SAST_BIN` var from Step 1 transparently uses opengrep when present, semgrep otherwise — flags and JSON shape are compatible.

**Important:** Each Bash invocation is a fresh shell. Resolve `SAST_BIN` at the top of every code block below — do not assume Step 1's resolution persists.

**Fast scan (changed files in current branch — prefer this for inner-loop reviews):**
```bash
SAST_BIN="$(command -v opengrep || command -v semgrep || true)"
[ -z "$SAST_BIN" ] && { echo "no SAST binary installed"; exit 0; }
BASE="$(git merge-base HEAD main)" || { echo "no merge base with main: could not check; use the HEAD~1 fallback below"; exit 1; }
[ -n "$(git diff --name-only --diff-filter=d "$BASE..HEAD")" ] || { echo "no changed files left to scan"; exit 0; }
git diff --name-only -z --diff-filter=d "$BASE..HEAD" | xargs -0 "$SAST_BIN" scan --json --config auto --severity WARNING 2>/dev/null | jq '{count: (.results | length), scanned: (.paths.scanned | length), errors: [.errors[]? | select(.level == "error") | .message], not_fully_parsed: ([.errors[]? | select(.level != "error") | .path // "?"] | unique), results: [.results[] | {rule: .check_id, severity: .extra.severity, file: .path, line: .start.line, message: .extra.message}]}'
```

`--diff-filter=d` leaves out files the branch deleted: one path the scanner cannot open makes it scan nothing (`File not found` in `errors`, `scanned: 0`), so without it any branch that deletes a file reads as clean. A symlink in the list, or a file deleted since its last commit, does the same; that reads as "could not check", so scan the remaining files by name. The guard line stops a branch that only deletes files: with an empty list, BSD xargs runs nothing and GNU xargs scans the whole directory.

`count: 0` is a pass only when `errors` is empty and `scanned` is above 0; empty output, an error or `scanned: 0` means "could not check", never clean. `errors` holds the `level: error` entries, which stop the whole scan. Files with a `level: warn` entry (a syntax error, a partial parse, a timeout) are listed in `not_fully_parsed`: the scanner did not analyse all of each, and a parse failure can hide a finding anywhere after it (measured: a bad `case` line hid an `rm -rf` on the next line). The pass covers the other scanned files only, so it covers nothing when every scanned file is listed; read each listed file yourself and report it as not checked by the scanner. (Measured on opengrep 1.26.0, where a scan of this repo's own hooks lists several; not re-measured on semgrep.)

Note: If there is no `main` branch, or no merge base with it (unrelated history, a shallow clone), the fast scan stops with "no merge base with main"; fall back to `git diff --name-only -z --diff-filter=d HEAD~1 | xargs -0 ...` for the last commit only.

**Full project scan (use for thorough reviews or when explicitly asked):**
```bash
SAST_BIN="$(command -v opengrep || command -v semgrep || true)"
[ -z "$SAST_BIN" ] && { echo "no SAST binary installed"; exit 0; }
"$SAST_BIN" scan --json --config auto --severity WARNING . 2>/dev/null | jq '{count: (.results | length), scanned: (.paths.scanned | length), errors: [.errors[]? | select(.level == "error") | .message], not_fully_parsed: ([.errors[]? | select(.level != "error") | .path // "?"] | unique), results: [.results[] | {rule: .check_id, severity: .extra.severity, file: .path, line: .start.line, message: .extra.message}]}'
```

**If output is large (count > 20), filter by severity first:**
```bash
SAST_BIN="$(command -v opengrep || command -v semgrep || true)"
[ -z "$SAST_BIN" ] && { echo "no SAST binary installed"; exit 0; }
"$SAST_BIN" scan --json --config auto --severity ERROR . 2>/dev/null | jq '{scanned: (.paths.scanned | length), errors: [.errors[]? | select(.level == "error") | .message], not_fully_parsed: ([.errors[]? | select(.level != "error") | .path // "?"] | unique), results: .results[:20]}'
```

## Step 3: Run Trivy (Dependency/CVE Scanning)

If trivy is available, scan for vulnerable dependencies and IaC misconfigurations.

**Dependency scan:**
```bash
TRIVY_REPORT="$(mktemp)"; trivy fs --scanners vuln,misconfig --format json --severity HIGH,CRITICAL --ignore-unfixed . > "$TRIVY_REPORT" 2>/dev/null; TRIVY_RC=$?
if [ "$TRIVY_RC" -eq 0 ] && jq -se 'length == 1 and (.[0] | type == "object") and ((.[0].Results // []) | type == "array")' "$TRIVY_REPORT" >/dev/null 2>&1; then
  jq '{dep_targets: [.Results // [] | .[] | select(.Class == "lang-pkgs" or .Class == "os-pkgs") | .Target], misconfig_count: ([.Results // [] | .[].Misconfigurations // [] | .[]] | length), misconfigs: [.Results // [] | .[] | .Target as $t | .Misconfigurations // [] | .[] | {target: $t, id: .ID, severity: .Severity, title: .Title}], count: (.Results // [] | map(.Vulnerabilities // [] | length) | add // 0), results: [.Results // [] | .[].Vulnerabilities // [] | .[] | {pkg: .PkgName, installed: .InstalledVersion, fixed: .FixedVersion, severity: .Severity, cve: .VulnerabilityID, title: .Title}]}' "$TRIVY_REPORT"
else
  echo "trivy fs: COULD NOT CHECK (exit ${TRIVY_RC}, or no single parseable report)"
fi; rm -f "$TRIVY_REPORT"
```

**If Dockerfile exists, also scan the image config:**
```bash
TRIVY_CFG="$(mktemp)"; trivy config --format json --severity HIGH,CRITICAL . > "$TRIVY_CFG" 2>/dev/null; TRIVY_CFG_RC=$?
if [ "$TRIVY_CFG_RC" -eq 0 ] && jq -se 'length == 1 and (.[0] | type == "object") and ((.[0].Results // []) | type == "array")' "$TRIVY_CFG" >/dev/null 2>&1; then
  jq '{targets: [.Results // [] | .[].Target], results: (.Results // [])}' "$TRIVY_CFG"
else
  echo "trivy config: COULD NOT CHECK (exit ${TRIVY_CFG_RC}, or no single parseable report)"
fi; rm -f "$TRIVY_CFG"
```

`COULD NOT CHECK` (trivy exited non-zero, which findings never cause without `--exit-code`, or printed no single parseable report) is never clean. `dep_targets: []` means trivy found no dependency manifest it recognises (trivy 0.77.0: an empty directory returns no `Results`; a Dockerfile-only one, only a `config` target): report the dependency scan as not checked. Otherwise `count: 0` is clean, and `misconfig_count` above 0 is findings. For `trivy config`, `targets: []` likewise means not checked.

## Step 3.5: Run OSV-Scanner (Registry-Native Advisories)

If `osv-scanner` is available, run a supplementary scan against [OSV.dev](https://osv.dev), which aggregates GHSA, PyPA, RustSec, Go vulnerability DB, and npm/Maven Central security advisories. OSV often surfaces registry-native advisories before they propagate to Trivy's NVD-anchored data.

**Detection:**
```bash
command -v osv-scanner >/dev/null 2>&1 && echo "osv-scanner: available" || echo "osv-scanner: not installed (optional)"
```

If not installed, document the install path and skip:

```bash
# macOS arm64
curl -L https://github.com/google/osv-scanner/releases/latest/download/osv-scanner_darwin_arm64 -o ~/.local/bin/osv-scanner
chmod +x ~/.local/bin/osv-scanner
```

(Ensure `~/.local/bin` is on your `PATH`, or use `/usr/local/bin/` instead.)

(Linux: replace `darwin_arm64` with `linux_amd64`. macOS Intel: `darwin_amd64`.)

**Scan (recursive directory mode):**

```bash
OSV_REPORT="$(mktemp)"; osv-scanner scan -r --format=json . > "$OSV_REPORT" 2>/dev/null; OSV_RC=$?
case "$OSV_RC" in 0|1) OSV_OK=1 ;; *) OSV_OK=0 ;; esac
if [ "$OSV_OK" = 1 ] && jq -se 'length == 1 and (.[0] | type == "object") and ((.[0].results // []) | type == "array")' "$OSV_REPORT" >/dev/null 2>&1; then
  jq --argjson rc "$OSV_RC" '{exit: $rc, count: ([.results[]?.packages[]?.vulnerabilities[]?] | length), results: [.results[]?.packages[]? | {pkg: .package.name, ecosystem: .package.ecosystem, version: .package.version, vulns: [.vulnerabilities[]? | {id: .id, aliases: .aliases, severity: (.database_specific.severity // (.severity[0].score | if . != null then "cvss_vector:\(.)" else null end) // "unknown"), summary: .summary}]}]}' "$OSV_REPORT"
else
  echo "osv-scanner: COULD NOT CHECK (exit ${OSV_RC}; 128 means no packages found; or no single parseable report)"
fi; rm -f "$OSV_REPORT"
```

Read the exit code, not the package list: without `--all-packages` the JSON lists only packages with findings, so a clean scan lists none. Per osv-scanner's documented return codes, `exit: 0` is a pass (packages found, none vulnerable) and `exit: 1` is findings; exit 128 (no packages found), any other code, or no single parseable report prints `COULD NOT CHECK`, never clean.

**De-duplicate against Trivy results.** Cross-check the `aliases` field: if a finding's `id` or any alias matches a CVE/GHSA already reported by Trivy in Step 3, treat as duplicate and surface only once. Label OSV-only findings (no Trivy counterpart) under the "Registry-native advisories" subsection of the report.

If `osv-scanner` is not available, skip this step and list OSV under what was not scanned in Step 6; Steps 4-6 are otherwise unaffected.

## Step 3.6: Dependency Provenance (Slopsquatting / Hallucinated Packages)

The scanners above all assume a package **already exists and is known**: SAST reads source, Trivy/OSV match *declared* dependencies against CVE/advisory feeds. None of them flag a *newly-introduced* dependency whose real problem is that it should not be trusted in the first place. Two distinct failure modes of AI-generated code:

- **Hallucinated package** — the model invents a plausible name that does not exist. Usually caught later by `npm install` / `pip install` / a type-checker / CI. Cheap to catch *if* a build runs.
- **Slopsquatting** — an attacker registers a real package under a name LLMs tend to hallucinate (a near-miss typosquat of a popular package). It installs cleanly, type-checks, and is invisible to OSV/Trivy until it becomes a *known* CVE. **This is the surface the build does not cover.**

So this is a review-time judgment step, not a scan you can fully automate here. Do it for **newly-added third-party dependencies only** — the slopsquatting surface is the diff, not the whole tree.

1. List third-party dependencies added in this branch (from dependency manifests):
   ```bash
   git diff "$(git merge-base HEAD main)..HEAD" -- '*requirements*.txt' '*package.json' '*go.mod' '*pom.xml' '*build.gradle*' '*Cargo.toml' '*pyproject.toml' 2>/dev/null | grep -E '^\+' | grep -viE '^\+\+\+' || echo "no manifest changes"
   ```
   If `merge-base` fails (no `main` branch), fall back to `git diff HEAD~1 -- <same globs>` for the last commit only (mirrors Step 2). Import-only additions that don't touch a manifest (e.g. importing an already-declared transitive) won't show here — cross-check those manually if the diff adds imports without a manifest change.
2. For each added package, **resolve it against its registry — do not judge from memory** (the model that may have hallucinated the name cannot reliably adjudicate it):
   - npm: `npm view <pkg> name version time.created homepage repository.url`
   - PyPI: `curl -sf https://pypi.org/pypi/<pkg>/json | jq '{name:.info.name, home:.info.home_page, urls:.info.project_urls, first_release:(.releases|keys|first)}'` — a non-zero exit or empty body means the package does not exist; the returned fields double as provenance signals. (The experimental `pip index versions <pkg>` also works if pip is handy.)
   - Go: `go list -m -versions <module>`
   - Maven/Gradle: search `https://central.sonatype.com/artifact/<group>/<artifact>`
3. Flag as **needs human review** (do not auto-remove — it may be legitimate) any package that shows provenance red flags:
   - Created very recently / extremely low download volume relative to its apparent popularity
   - Name is one edit away from a well-known package (typosquat of `requests` → `request`, `python-dotenv` → `dotenv-python`, etc.)
   - No source repository or homepage, or a maintainer/repo that doesn't match the claimed project
   - Unresolvable entirely (hallucinated) — confirm it isn't just a private/internal registry package before flagging

Report results under a **Dependency provenance** subsection (see Step 5). If no third-party dependencies were added, state that and skip.

## Step 4: Run Gitleaks (Secret Detection)

If gitleaks is available, scan for hardcoded secrets.

```bash
GL_REPORT="$(mktemp)"; gitleaks detect --source . --no-banner --report-format json --report-path "$GL_REPORT" --redact; jq '{count: (. | length), results: [.[] | {rule: .RuleID, file: .File, line: .StartLine, description: .Description}]}' "$GL_REPORT"; rm -f "$GL_REPORT"
```

gitleaks writes its JSON only to `--report-path`; piped without one, jq prints nothing and the step reads as clean whatever the repo holds. A temp file works on every gitleaks v8 (`--report-path -` means stdout only from 8.22). `--redact` keeps secret values out of the session; without `--verbose`, gitleaks' own log lines carry counts and git errors, not findings. `count: 0` is a pass only when gitleaks logged at least one commit scanned and no `ERR` line; an empty result, `0 commits scanned` or an `ERR` line is "could not check" (look at `gitleaks version` and the error). Any git warning also arrives as an `ERR` line, so a healthy repo can read "could not check"; that errs safe and is never a pass.

That covers committed history only. Scan uncommitted work without committing it (a commit would put any secret it holds into history): run the same command with `gitleaks protect --staged --source .` for staged changes and `gitleaks protect --source .` for unstaged changes to tracked files, in place of `gitleaks detect --source .`. For `protect`, which always logs `0 commits scanned`, `count: 0` is a pass when there is no `ERR` line; its `scanned ~N bytes` line shows what was covered (0 bytes after `--staged` means nothing is staged). Untracked files are not covered until staged.

## Step 5: Triage and Fix

Present findings as a structured table:

```markdown
## Security Scan Results

### SAST (Opengrep/Semgrep) — N findings
| Severity | File | Line | Rule | Message |
|----------|------|------|------|---------|

### Trivy (Dependencies) — N vulnerabilities
| Severity | Package | Installed | Fixed | CVE | Title |
|----------|---------|-----------|-------|-----|-------|

### Trivy (Misconfigurations) — N findings
| Severity | Target | ID | Title |
|----------|--------|----|-------|

### OSV-Scanner (Registry-native advisories) — N findings
| Severity | Package | Ecosystem | Version | Advisory ID | Aliases | Summary |
|----------|---------|-----------|---------|-------------|---------|---------|

### Gitleaks (Secrets) — N findings
| Rule | File | Line | Description |
|------|------|------|-------------|

### Dependency provenance (newly-added) — N flagged
| Package | Ecosystem | Resolved? | Red flag | Action |
|---------|-----------|-----------|----------|--------|
```

For a scanner that printed `COULD NOT CHECK`, or scanned no targets, write `<tool>: not checked (<reason>)` under its heading in place of the table; never `0 findings`.

**Fix priority:** CRITICAL > HIGH > ERROR > WARNING

For each fixable finding:
1. Fix the issue using your normal editing tools
2. Re-run the specific scanner on the changed file to verify the fix
3. Move to the next finding

**Max 3 fix-rescan iterations** to prevent infinite loops.

## Step 6: Report

After fixing, present a final summary:
- Total findings by tool and severity
- What was fixed (with file:line references)
- What needs human review (and why — e.g., business logic dependency, false positive candidate)
- What was NOT scanned: tools not installed, and any scan that could not check (with its reason), with install recommendations

## Ignore Files

If false positives are found, help the user configure:
- `.semgrepignore` for Semgrep/Opengrep exclusions (both binaries honor the same filename)
- `.trivyignore` for Trivy exclusions
- `.gitleaksignore` for Gitleaks exclusions

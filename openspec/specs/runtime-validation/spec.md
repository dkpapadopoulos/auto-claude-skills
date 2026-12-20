# runtime-validation Specification

## Purpose
TBD - created by archiving change frontend-perf-overlay. Update Purpose after archive.
## Requirements
### Requirement: Frontend Performance Overlay

The runtime-validation skill SHALL provide an optional Lighthouse-based performance
overlay that reports **Lighthouse lab metrics** against a running dev server during
REVIEW, activating only when a Lighthouse-family tool is already present, and degrading
to a manual checklist otherwise. Performance findings SHALL be **report-only advisory**
— they MUST NOT enter the fix-rescan loop and MUST NOT hard-block REVIEW. The report
MUST NOT present its results as field Core Web Vitals.

#### Scenario: Lighthouse present and server reachable

- **GIVEN** a `lighthouse` binary on PATH (or a `lighthouse` entry in `package.json`)
  AND a dev server reachable on a probed port
- **WHEN** runtime-validation runs the perf overlay
- **THEN** it SHALL run Lighthouse against the discovered URL and emit a "Perf Results
  (Lighthouse — lab)" report section containing the performance score and LCP, CLS, and
  TBT classified against the documented Good/Needs-work/Poor bands, AND the section
  SHALL state that these are lab signals for one URL — that field INP is not measured
  (TBT is its lab proxy) and the production bundle/field data are out of scope

#### Scenario: No Lighthouse tool installed

- **GIVEN** no Lighthouse-family tool on PATH or in `package.json`
- **WHEN** runtime-validation reaches the perf overlay
- **THEN** it SHALL skip execution without error AND emit a manual checklist line that
  names Lighthouse (e.g. "run `npx lighthouse <url>` manually"), preserving fail-open
  behavior

#### Scenario: Poor perf band is report-only and does not block REVIEW

- **GIVEN** the perf overlay ran and returned a Poor band (e.g. perf score < 50)
- **WHEN** runtime-validation assembles the report and runs the fix-rescan loop
- **THEN** perf findings SHALL NOT enter the fix-rescan loop (which is reserved for
  functional + a11y defects) AND SHALL be emitted as report-only advisory with a
  remediation hint, never as a standalone hard failure
- **AND** when render-blocking CSS is the flagged cause AND the project has no
  framework-level critical-CSS optimizer, the hint MAY name `critical`/`beasties` as a
  concrete remediation; otherwise it defers to the framework's own inlining

#### Scenario: Perf routing terms activate the skill

- **GIVEN** a user prompt containing "check lighthouse" or "core web vitals" or "page
  speed"
- **WHEN** the activation hook scores skills in REVIEW
- **THEN** runtime-validation SHALL match, AND the bare terms "perf"/"performance"
  alone SHALL NOT be sufficient to match (collision avoidance)

### Requirement: Report-only visual-regression overlay

The `runtime-validation` skill SHALL provide a visual-regression overlay in its Browser Path that
uses Playwright's built-in screenshot comparison (no new dependency), is self-gated on Playwright
availability, and is **report-only** — excluded from the fix-rescan loop and never hard-blocking
REVIEW, consistent with the existing Lighthouse perf overlay.

#### Scenario: First run seeds a baseline instead of failing

- **GIVEN** a browser scenario with no existing baseline screenshot
- **WHEN** the visual-regression overlay runs
- **THEN** it SHALL capture the current screenshot as the baseline under
  `tests/artifacts/validation/visual-baselines/<scenario>/<viewport>.png`
- **AND** report the result as `BASELINE_MISSING/SEEDED`, listing it in Coverage Gaps rather than
  as PASS or FAIL

#### Scenario: Subsequent run diffs against the baseline

- **GIVEN** an existing baseline for a scenario
- **WHEN** the visual-regression overlay runs and the rendered page differs
- **THEN** it SHALL report `CHANGED` in a dedicated report-only section with the diff artifact path
- **AND** the change SHALL NOT enter the fix-rescan loop or hard-block REVIEW

#### Scenario: Baselines are gitignored, not committed

- **GIVEN** the visual-regression artifact paths
- **WHEN** the repository ignore rules are evaluated
- **THEN** baselines, actuals, and diffs under `tests/artifacts/validation/` SHALL be gitignored
- **AND** the skill SHALL direct users to project-native committed snapshots for durable
  cross-commit regression

### Requirement: Visual-regression overlay is documented with an honesty note

The skill documentation SHALL state that the overlay performs session-scoped diffing (detecting
change within a review session), not cross-commit field regression, mirroring the "lab, not field"
honesty convention of the Lighthouse perf overlay.

#### Scenario: Report carries the session-scope caveat

- **GIVEN** the visual-regression report section in `skills/runtime-validation/references/report-template.md`
- **WHEN** the section is inspected
- **THEN** it SHALL include a note that diffing is session-scoped and that durable regression is
  delegated to the consumer's committed snapshot suite

### Requirement: Expectation provenance for validation scenarios

`skills/runtime-validation/SKILL.md` SHALL require, in the scenario-derivation step (Step 2), that every validation scenario's expected outcome traces to one of the three source tiers — `eval-pack`, `intent-truth`, or `generic-smoke`. The implementation under validation MAY inform which paths to exercise and supplies actual observations, but MUST NOT define what counts as correct. A scenario whose expectation cannot be traced to a source tier MUST NOT be reported as PASS.

#### Scenario: Expectation derivable only from the implementation

- GIVEN a change whose only statement of expected behavior is the implementation itself
- WHEN the agent derives validation scenarios per Step 2
- THEN the scenario MUST be downgraded to `generic-smoke` or recorded as a Coverage Gap flagged for human definition of expected behavior, not reported as a spec-backed PASS

#### Scenario: Report row with out-of-enum Source

- GIVEN a validation report row whose Source value is not `eval-pack`, `intent-truth`, or `generic-smoke`
- WHEN the report is assembled per Step 4
- THEN the row is invalid and MUST be re-derived from a valid source tier or dropped

#### Scenario: Content test asserts the directive

- GIVEN `tests/test-validation-skill-content.sh` runs against `skills/runtime-validation/SKILL.md`
- WHEN the provenance assertions execute
- THEN they MUST fail if the Expectation Provenance rule (source-tier enum + "MUST NOT define what counts as correct") is absent from the skill

### Requirement: The a11y overlay runs only an installed axe

The runtime-validation skill MUST run the axe a11y overlay only through an axe CLI that is already installed (a global `axe` or the project's `node_modules/.bin/axe`), and MUST NOT run it through `npx @axe-core/cli`, which downloads an unpinned version when the package is not installed.

#### Scenario: axe installed in the project

- **GIVEN** `node_modules/.bin/axe` is executable and no global `axe` is on PATH
- **WHEN** runtime-validation reaches the a11y overlay
- **THEN** it SHALL run `node_modules/.bin/axe --stdout` against the dev-server URL and read the violations from the first entry of the JSON array it prints

#### Scenario: axe not installed

- **GIVEN** no global `axe` and no `node_modules/.bin/axe`, even if `@axe-core/cli` is listed in `package.json`
- **WHEN** runtime-validation reaches the a11y overlay
- **THEN** it SHALL print that the overlay was skipped and SHALL NOT download or run any axe package

### Requirement: The a11y overlay reports could-not-check, never a false clean
The runtime-validation axe overlay MUST print exactly one of: a projection with `axe: "findings"` or `axe: "clean"` and the scanned URL, or `axe: COULD NOT CHECK`. It MUST run axe only when the page answers HTTP 2xx, and MUST print the projection only when axe exited 0, printed one JSON array whose first entry has `violations` and `passes` arrays with at least one rule between them, and the projection ran without error.

#### Scenario: page is an error page
- **WHEN** the dev server answers HTTP 500 or does not answer
- **THEN** the overlay SHALL NOT run axe and SHALL print `axe: COULD NOT CHECK` with the HTTP code

#### Scenario: axe fails
- **WHEN** axe exits non-zero, prints nothing, or prints a report with no rule evaluated
- **THEN** the overlay SHALL print `axe: COULD NOT CHECK` and a labelled excerpt of axe's raw output, never `"clean"`


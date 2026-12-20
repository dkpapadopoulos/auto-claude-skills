## ADDED Requirements

### Requirement: Dependency scans report could-not-check, never a false clean
The security-scanner skill's trivy fs, trivy config and osv-scanner blocks MUST each print exactly one of: a JSON projection, or a `COULD NOT CHECK` line followed by an excerpt of the scanner's stderr. A block MUST print the projection only when the scanner exited as a completed scan does, the report is a single JSON value whose results field and each of its elements have the expected types, and the projection itself ran without error. A trivy scan that covered no target MUST print `COULD NOT CHECK`.

#### Scenario: trivy fails
- **WHEN** trivy exits non-zero
- **THEN** the block SHALL print `trivy fs: COULD NOT CHECK` with trivy's FATAL or ERROR lines, and SHALL NOT print a projection

#### Scenario: nothing to scan
- **WHEN** trivy exits 0 with no `Results` or an empty `Results` array
- **THEN** the block SHALL print `COULD NOT CHECK`, never `count: 0`

#### Scenario: malformed report
- **WHEN** the report has trailing garbage, two JSON values, or a results field or element of the wrong type
- **THEN** the block SHALL print `COULD NOT CHECK`

#### Scenario: Dockerfile only
- **WHEN** trivy fs scans only a config target
- **THEN** the projection SHALL report `dependency_scan: "NOT CHECKED (no dependency manifest found)"` and count the misconfigurations

### Requirement: Scanner exit codes cannot hide findings
The trivy commands MUST pass `--exit-code 0` so a repository's `trivy.yaml` or `TRIVY_EXIT_CODE` cannot turn findings into a failed run. The osv-scanner command MUST pass `--all-vulns`, and the block MUST print `COULD NOT CHECK` when osv-scanner's exit code and the number of findings disagree.

#### Scenario: repo sets trivy's exit code
- **WHEN** the scanned repository's `trivy.yaml` sets `exit-code: 1` and trivy finds a HIGH misconfiguration
- **THEN** the block SHALL print the finding, not `COULD NOT CHECK`

#### Scenario: OSV exit and findings disagree
- **WHEN** osv-scanner exits 1 with no finding listed, or 0 with one
- **THEN** the block SHALL print `osv-scanner: COULD NOT CHECK`

## ADDED Requirements

### Requirement: The a11y overlay reports could-not-check, never a false clean
The runtime-validation axe overlay MUST print exactly one of: a projection with `axe: "findings"` or `axe: "clean"` and the scanned URL, or `axe: COULD NOT CHECK`. It MUST run axe only when the page answers HTTP 2xx, and MUST print the projection only when axe exited 0, printed one JSON array whose first entry has `violations` and `passes` arrays with at least one rule between them, and the projection ran without error.

#### Scenario: page is an error page
- **WHEN** the dev server answers HTTP 500 or does not answer
- **THEN** the overlay SHALL NOT run axe and SHALL print `axe: COULD NOT CHECK` with the HTTP code

#### Scenario: axe fails
- **WHEN** axe exits non-zero, prints nothing, or prints a report with no rule evaluated
- **THEN** the overlay SHALL print `axe: COULD NOT CHECK` and a labelled excerpt of axe's raw output, never `"clean"`

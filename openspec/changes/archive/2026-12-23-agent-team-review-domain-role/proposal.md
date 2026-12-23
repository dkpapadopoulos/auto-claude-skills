## Why
`agent-team-review` was a `required` skill with a `required_when` condition on the broadest REVIEW trigger (any `review`, `pr`, `pull request`, `check ... code`, `code quality`). Measured on one user's transcripts since 2026-09-23, it rendered "Required when PR touches 3+ files ..." on 537 of 4,583 routed prompts (12%) and was invoked 0 times. In a sample of 40 of those prompts, 6 asked for a code review and none for a team review. Its condition cannot be read from a prompt. Removing the broad trigger was tried and rejected in review: without superpowers it was the only owned skill a plain "review this PR" reached, so those users would get no REVIEW guidance at all.

## What Changes
- `agent-team-review` role `required` -> `domain` in `config/default-triggers.json` and `config/fallback-registry.json`. It renders as a YES/NO domain suggestion under the role caps. With no process skill it still sets the phase, so REVIEW stays reachable without superpowers.
- Priority 20 -> 10, so the broad trigger no longer outranks more specific domain skills (agent-safety-review, design-debate, panel) or moves DESIGN/LEARN/PLAN prompts to REVIEW.
- `required_when` removed: the hook reads it only for role `required`. The condition still reaches the model through the REVIEW composition's `agent-team-review` sequence entry.
- Trigger 1's `full|thorough|comprehensive ... review` gets a left word boundary, so it no longer matches inside `preview`.
- The skill-routing spec's iteration-cap scenarios no longer name `agent-team-review` as the example required skill; it is now the example domain skill.

## Capabilities

### Modified Capabilities
- `skill-routing`: the iteration-cap requirement's examples follow agent-team-review's new role.

## Impact
`config/default-triggers.json`, `config/fallback-registry.json`, `tests/fixtures/routing/agent-team-review.txt` (preview decoy), `tests/test-activation-registry-extract.sh` (section-3 cells use a test-owned required skill on its own token). No hook code changes.

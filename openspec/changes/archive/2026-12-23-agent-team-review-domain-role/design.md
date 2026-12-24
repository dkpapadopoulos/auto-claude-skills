# Design: agent-team-review as a domain suggestion

## Architecture
Config only. `hooks/skill-activation-hook.sh` already treats roles differently:
- `required` skills matching the tentative phase bypass all caps (pass 0) and render "Required when <required_when>" with `INVOKE WHEN:`.
- `domain` skills compete for 2 domain slots within `MAX_SUGGESTIONS` and render `YES/NO`.
- When no process skill is selected, the top non-required skill sets the phase. A `required` skill sets it only as a last resort, so the demotion lets `agent-team-review` carry REVIEW for installs without superpowers, as it did in effect before.
- `max_iterations` is honoured for both roles, so the cap of 1 is unchanged.

## Dependencies
None.

## Decisions & Trade-offs
- **Drop the broad trigger (rejected).** It removed the noise, but cut users without superpowers off from REVIEW, security-scanner pointer included. It also turned 11 cells red in two test files.
- **Demote at priority 20 (rejected).** As a domain skill on the broadest trigger, it then displaced agent-safety-review, design-debate and panel, and moved DESIGN/LEARN/PLAN prompts to REVIEW. 10 of 40 fixture prompts changed. At 10 those come back.
- **Accepted residual.** Without superpowers, two frontend-design prompts that mention "review" (e.g. "design the screens for the review flow") route to REVIEW. With superpowers, requesting-code-review's identical trigger already sends them there.
- **Evidence limit.** The 12% / 0-invoked measurement is one user's transcripts. The change is deliberately one that keeps reach and changes only emphasis.

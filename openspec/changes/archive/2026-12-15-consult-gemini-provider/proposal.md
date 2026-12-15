# Gemini as a second consult provider, and an honest warn mode

## Why

`second-opinion` and `panel` already route prompts that name Gemini ("ask gemini to critique this"), but `scripts/consult-dispatch.sh` refuses every provider except `codex` (`prepare`: "unsupported provider"), so each of those requests fails at the send. The owner now has the Antigravity CLI (`agy` 1.5.31) signed in on a Google AI Pro subscription, which exposes Gemini 4 Neon at no per-call cost, and wants Gemini as a reviewer on the same terms as Codex.

A second finding, measured 2026-12-15: `~/.claude/skill-config.json` sets `consultation.egress_consent: "warn"`. In warn mode `send` never reads approval receipts, yet both skills still ask the consent question. All 9 approvals in the 7-day retention window were issued and then revoked unused, while 14 sends went out. The user answers a question nothing enforces. The owner chose (2026-12-15) to keep warn mode and drop the question in it.

## What Changes

- `consult-dispatch.sh prepare` accepts `gemini` as well as `codex`. Every package starts with a `Destination:` line naming one provider. That line is part of the hashed, user-approved bytes, so an approval names exactly one vendor and `send` cannot change it.
- `send` for `gemini` runs `agy` from the existing isolated empty directory, locked down: Default agent mode, strict tool permission, no access outside the workspace, deny rules for file writes, commands, URL reads and MCP. The package goes in on stdin as one stream-json message. The answer is taken from the `result` event, the conversation is deleted from `agy`'s local history afterwards, and every tool the participant called is listed in the output.
- In warn mode, `prepare` prints a disclosure summary to show in chat instead of the consent question, and the two skills send without asking. They still require that the user's own message asked for another model's view.
- New setting `consultation.providers` (default `["codex"]`) lists the providers that may be used when the request names none. `second-opinion` sends to the model the user named, or else to the first available opted-in provider. `panel`'s default roster becomes Claude plus every available opted-in provider. A provider named in the request is always eligible. The owner opts Gemini in; other users' behaviour does not change.
- `hooks/outbound-consent-hook.sh` recognises `agy` print-mode calls and Antigravity subagents made outside the dispatcher.

## Not changing

The Codex send path; the enforce-mode consent protocol, receipts and hooks; and `design-debate`, which sends nothing off the machine (only its redirect text names Gemini).

## Considered and rejected

- **The `antigravity-for-claude-code` plugin.** Its `agy-delegate` sends around the dispatcher (no consent, no secret scan), injects about 2.9 KB of routing policy at every session start, and nudges delegation on common words. It cannot generate images.
- **`gemini-api-cli`.** It needs a paid API key for Neon. Through `agy`, the owner's Pro subscription covers it.
- **A separate `gemini-dispatch.sh`.** It would duplicate the consent, freeze and secret-scan code, which paired sites in this repo have shown drift.

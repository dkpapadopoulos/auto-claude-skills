# Live end-to-end: Gemini consult (2026-12-15)

`agy` 1.5.31, Google AI Pro, owner's machine. Config: `consultation.egress_consent: "warn"`, no `consultation.providers` (default `["codex"]`). The request named Gemini, so no opt-in was needed (spec: "A named provider works without being listed").

1. `consult-dispatch.sh providers --named gemini` printed `codex available` and `gemini available`.
2. Package (435 bytes): first line `Destination: Gemini (Google)`, then one `# Question` heading, the anti-sycophancy block and the read-only line. It was a non-sensitive bash question.
3. `prepare gemini` (warn mode) printed the disclosure and asked no question:
   ```
   consent enforcement is OFF (egress_consent=warn in ~/.claude/skill-config.json) — there is no approval step; show this disclosure in chat, then send.
   provider: gemini
   mode: Gemini runs with writes, commands and URL fetches denied, but can still search the web
   bytes: 435
   headings:
     # Question
   digest: 798fbf36…
   frozen package: <HOME>/.claude/.skill-egress-pkg-session-<sid>.<digest>
   ```
4. `send <digest>` exited 0:
   ```
   consult-dispatch: consent enforcement is OFF (egress_consent=warn …) — sending WITHOUT checking for the user's approval.
   sent to gemini (locked down, isolated working directory)
   answer: <TMP>/consult-run.XXXXXX/answer.md
   run directory (session scratch; delete with: rm -rf <TMP>/consult-run.XXXXXX)
   tools called: run_command:ERROR
   ```
   Gemini tried to run a command, the lock-down refused it, and it answered anyway. `answer.md` held a non-empty, on-topic answer of 117 words.
5. The consult conversation was gone from `agy conversations list` after the send. That checks the history entry only: `agy conversations clean -y <id>` left `~/.gemini/antigravity-cli/brain/<id>/` behind, including `.system_generated/logs/transcript.jsonl` with the full package (final review I2). The send now deletes the history entry AND that brain directory.
   - Verified after fix (e62647f9, live, 2026-12-15 17:30): a second consult ("is `set -o pipefail` available in bash 3.2?") exited 0 with `tools called: run_command:ERROR` and an on-topic answer. The listings of `~/.gemini/antigravity-cli/brain/` and `conversations/` were identical before and after, so both the history entry and the brain directory were deleted. The warn disclosure's `mode:` line now also says that the names and descriptions of the skills in `~/.agents/skills` are sent.

Lock-down network check, run the same day before this E2E: plain `curl` GETs to a local listener and to example.com were refused as `unsandboxed(...)`, and the listener logged no request. See `captures/lockdown-plain-curl-denied.ndjson`.

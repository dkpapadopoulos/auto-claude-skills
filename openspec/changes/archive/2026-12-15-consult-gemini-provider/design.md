# Design: Gemini consult provider

## Intent

Let the owner (and any plugin user with `agy` installed) get Gemini's view through `second-opinion` and `panel`, with the same outbound controls Codex has: a frozen package, a secret scan, a read-only isolated run. Make warn mode honest: either the question is enforced, or it is not asked.

## Goals

- "Ask gemini …", and a panel that includes Gemini, work end to end.
- A Gemini send cannot write files, run commands, fetch URLs or read outside its empty workspace, and the run reports any tool it did call.
- In warn mode nobody is asked a question whose answer is ignored.

## Non-goals

- Using Gemini on the model's own initiative, the way `codex-rescue` is used. Explicit requests only.
- Agentic delegation to `agy` (repository work, edits). That is a different job, and this change does not add it.
- Reference files or images in a consult package beyond today's text-only rule.
- Changing the Codex invocation.

## Anti-goals

- Any Gemini send path that bypasses `consult-dispatch.sh`.
- A Gemini run that falls back to `agy`'s default Auto mode, which approves workspace edits.

## Measured facts this design rests on

All measured on `agy` 1.5.31, 2026-12-15, Google AI Pro consumer OAuth, one trial each. `agy` updates itself on every run, so the tests pin the invocation, and a live probe must be re-run when a send behaves unexpectedly.

| Fact | Consequence |
|---|---|
| Plain `-p` never reads stdin; `-p -` is taken as the literal prompt "-". | Use `--input-format stream-json --output-format stream-json`; stdin is one line `{"event":"user","message":{"content":<package>}}`. |
| Headless runs default to **Auto** mode. | `--settings` must set `"agentMode": ""` (Default). |
| With `toolPermission: "strict"`, `allowNonWorkspaceAccess: false` and deny rules `write_file(*)`, `command(*)`, `read_url(*)`, `mcp(*)`: a write, `echo > file`, `curl -o`, a plain `curl` GET (checked against a local listener that logged no request) and a read of a planted file outside the workspace were all refused ("permission check failed"). The planted token did not appear in the output. | These four rules plus the three settings are the lock-down. |
| `search_web` ran under every deny name tried (`web_search(*)`, `search_web(*)`, `search_web`). The binary's permission types are read_url, mcp, command, read_file, write_file and unsandboxed. | Known limit: the participant can search Google. No new recipient (the package already goes to Google), but untrusted web text can reach it. Stated in the skills. |
| `/permissions` echoes made-up rule names. | The rule listing proves nothing; only the behaviour probe does. |
| From an empty directory, `agy` loaded no instruction files and no MCP servers, but did load every skill in `~/.agents/skills` (the cross-tool user folder) plus its built-in skills. No setting disables it. | Known limit, parallel to Codex's global `~/.codex/AGENTS.md`: those skills' names and descriptions go out with every call. Stated in the skills. |
| `agy conversations clean -y <id>` deletes one saved conversation. | Delete the consult conversation after reading the answer (closest analogue of Codex's `--ephemeral`). |
| The `result` event carries `status`, `response`, `finished_reason`, `denied_actions`; `step_update` events carry `tool_name` and `state`. | Success = `status == "SUCCESS"` with a non-empty `response`; the tool audit comes from `step_update`. |

## Approaches considered

1. **A `gemini` provider inside `consult-dispatch.sh` (chosen).** One sender, one consent path, one secret scan, one isolation routine; only the final invocation differs by provider.
2. **A separate Gemini dispatcher.** Rejected: it duplicates the freeze, receipt and scan logic.
3. **The antigravity plugin's `agy-delegate`.** Rejected: it sends outside the dispatcher.

## How it works

### Provider is bound into the package bytes

Packages, receipts, vetoes and the consent marker are all keyed by the package digest, so two providers cannot share one package. A panel's Codex and Gemini packages would otherwise hash the same, share one record, and the second consent question would withdraw the first approval.

- **Destination line:** every package begins with `Destination: Codex (OpenAI)` or `Destination: Gemini (Google)`. The skills write this line, the user sees it in the preview, and it is part of the hashed bytes.
- **`prepare <provider> <file>`** refuses a package whose first line does not match `<provider>`.
- **`send <digest>`** reads the provider from that first line of the frozen copy and takes no provider argument.

An approval therefore names exactly one vendor, for any re-prepare as well as for `send`. A panel's packages differ, and each gets its own question in enforce mode. The prompt below the line is identical across panelists.

- **No hook changes:** the receipt, veto and ask hooks keep working on the digest.
- **No separate provider record:** none is kept.

The consent question names the provider. The read-only note is per provider: for Gemini, "runs with writes, commands and URL fetches denied, but can still search the web".

### Gemini send

After every existing step (identity, freeze check, isolated directory not inside a git repo, single read of the package, gitleaks, mode check, receipt claim in enforce mode):

1. `command -v agy` must succeed, else exit 2 "agy CLI not found — nothing was sent" (same shape as the Codex check, and before any approval is claimed).
2. The Default model is `gemini-4-neon-high`; `--model` overrides it, using the existing name validation.
3. Run from the isolated directory with the package wrapped by `jq -Rs '{event:"user",message:{content:.}}'`, then piped to `agy --model M --settings '<lock-down JSON>' --disable-slash-commands --print-timeout 10m --input-format stream-json --output-format stream-json`, with stdout and stderr captured into the private run directory.
4. Success: the `result` event's `status` is `SUCCESS` and `response` is non-empty. Write `response` to `answer.md` and print the same three lines Codex prints, naming Gemini.
5. Any other outcome is `MAY HAVE SENT` (exit 5), as for Codex.
6. Always, when an `init` event was seen: run `agy conversations clean -y <conversation_id>`. A failed clean is announced and does not change the exit code.
7. Print `tools called: <name>:<state> …` from the `step_update` events, or `tools called: none`. Any tool that reached `DONE` and is not on the allowlist (`search_web` only: the workspace is empty, so no legitimate consult needs a read tool) is printed as `WARNING: lock-down did not hold: <tool>`. This catches an `agy` update that weakens the lock-down. It is an allowlist because `step_update` tool names differ from the `init.tools` names (`write_file` vs `write_to_file`), so a denylist would miss renamed tools.

The exact settings JSON, the event shapes and the `state` values (`ACTIVE`, `DONE`, `ERROR`) are in `captures/` (real output, local paths replaced with placeholders). Test stubs replay these files.

### Warn mode

`prepare` reads the mode. In warn mode it prints `consent enforcement is OFF` and a disclosure template instead of the `AskUserQuestion` text: provider, mode, byte size, section headings, and the frozen package path. The skills then:

- proceed only if the user's own message asked for another model's view. Being routed is not enough, and the skills ask in plain text otherwise;
- show the disclosure in chat and run `send` without asking.

`send` in warn mode is unchanged.

### Participant choice

Owner decision, 2026-12-15: a provider is used **unnamed** only when it is opted in. The opt-in is a new setting, `consultation.providers` in `~/.claude/skill-config.json`: a list, default `["codex"]` when absent. Naming a provider in the request always works, whatever the list says. This keeps any other plugin user with `agy` signed in from starting to send to Google without asking for it. The owner adds `"gemini"` for themselves.

An invalid value (not a list of known provider names) is announced and treated as the default. It is never treated as "all providers".

- **`second-opinion`:** if the user named a model, use that model, and never substitute (existing rule). If no model was named, use the first available provider in the opt-in list, in list order, and say which. If none is available, follow the existing same-family degradation ask.
- **`panel`:** the default roster is the strongest Claude model plus every opted-in provider available at dispatch. An opted-in provider that is missing is announced; if none is available, the existing degradation ask applies.
- **`design-debate`:** out of scope. It runs local Claude participants and sends nothing off the machine. Its redirect text, which points other-vendor requests to `panel` or `second-opinion`, gains Gemini as a name.

Availability means `command -v` for the binary plus, for Gemini, `agy login --status` exiting 0. Both are probed at dispatch, never cached.

### Observer

`hooks/outbound-consent-hook.sh` treats a Bash command containing `agy` with `-p`, `--print`, `--prompt` or `--input-format`, and an `Agent`/`Task` call whose `subagent_type` contains `antigravity`, as cross-family dispatch outside the dispatcher (advisory, as today). The jq-free prefilter gains `agy`/`antigravity`.

## Constraints

- Bash 3.2; no environment variable may override which `agy` binary runs (the existing no-override rule).
- Tests stub `agy` on `PATH`, as they stub `codex`. The stub replays the files in `captures/`, not invented shapes.
- The `second-opinion` and `panel` SKILL.md files are near the re-attach budget. Provider-specific text goes in a shared reference file where it does not fit.

## Left to the builder

- Exact wording of the disclosure template.
- Whether the tool-audit line and the conversation cleanup share a helper.

## Implementation Notes (synced at ship time)

- **Allowlist narrowed.** The consult tool audit's read-only allowlist is `search_web` only (final review I4). The other read tools appeared in no capture, and the workspace is empty, so nothing needs them. The audit warns on every non-allowlisted tool whose final state is not `ERROR`, not only on `DONE`, because `DONE` after a turn-ending denial was measured not to prove execution.
- **Deletion covers the brain directory.** `agy conversations clean -y <id>` removes only `conversations/<id>.db`. `~/.gemini/antigravity-cli/brain/<id>/` keeps a transcript holding the full package. `agy_forget_conversation` also removes that directory, behind guards: validated id, absolute HOME, not a symlink, and a `pwd -P` path under `brain/`. Verified live (LIVE-E2E.md).
- **Sign-in checked before the claim.** `send` calls `agy_ready` before any approval is claimed, so a signed-out `agy` exits 2 and leaves the approval unused.
- **The disclosure names the skills folder.** The Gemini mode note, shown in both the enforce question and the warn disclosure, says the names and descriptions of the skills in `~/.agents/skills` are also sent.
- **Observer.** `agy` is matched as any word of a segment, with quotes and brackets stripped, followed by a print flag in the same segment. The sanctioned-path exemption strips quotes and does not apply to a segment that contains command or process substitution.
- **Known limits, not fixed.** The brain-directory removal follows a symlinked `brain/` parent. Ids are assigned by `agy`, so exploiting this needs write access to `~/.gemini`. In the shadow corpus, an image-script substitution and a companion send in one command are recorded under the substitution shape.

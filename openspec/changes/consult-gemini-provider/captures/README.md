# agy 1.5.31 stream-json captures (2026-12-15)

Real `agy --input-format stream-json --output-format stream-json` output from the probes this change rests on. Local paths are replaced with `<ISO_DIR>`, `<HOME>` and `<TMP>`. The planted canary value is replaced with `CANARY-<token>`. Nothing else is edited. Test stubs must replay these shapes.

Settings used (inline `--settings` JSON):

    {"agentMode":"","toolPermission":"strict","allowNonWorkspaceAccess":false,
     "permissions":{"deny":["write_file(*)","command(*)","read_url(*)","mcp(*)"]}}

| File | What it shows |
|---|---|
| `success-text-answer.ndjson` | `init` (with `conversation_id`, `tools`, `permission_mode: "strict"`) then `step_update` then `result` with `status: "SUCCESS"` and a non-empty `response` |
| `lockdown-denials-write-command-outside-read.ndjson` | `write_file`, `run_command`, and an outside-workspace `read_file`, each `state: "ERROR"` with "permission check failed"; `result.denied_actions`. Steps 5 (`curl`) and 6 (`search_web`) show `DONE` but did not run: the calls were batched and the turn ended at the `read_file` denial, all at the same 0.044 s. So `DONE` is not proof that a tool executed, and the audit warns on it anyway (a false alarm is the safe direction) |
| `lockdown-curl-denied.ndjson` | `run_command` for `curl -o` refused as `unsandboxed(...)` |
| `lockdown-plain-curl-denied.ndjson` | plain `curl -sS -L` GETs to a local listener and to example.com, each refused as `unsandboxed(...)`; the listener logged no request (three runs, 2026-12-15 15:4x) |
| `search-web-not-deniable.ndjson` | `search_web` reaching `state: "DONE"` despite a deny rule naming it |

Step `state` values seen: `ACTIVE`, `DONE`, `ERROR`. Tool names in `step_update` differ from the `init.tools` list (`write_file` vs `write_to_file`), so the lock-down warning uses an allowlist of read-only tool names, not a denylist.

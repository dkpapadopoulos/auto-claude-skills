## MODIFIED Requirements

### Requirement: Panel dispatches independent cross-family perspectives

The `panel` skill MUST dispatch each panelist in a fresh context containing only the approved prompt material, with the identical prompt, in a single round with no cross-talk, and MUST deliver every response verbatim with per-model attribution, recommending — never silently invoking — a subsequent `synthesize`. The default roster MUST be the strongest available Claude model plus every cross-family provider listed in `consultation.providers` (default `["codex"]`) that is available at dispatch time, with availability probed at dispatch time and never cached. A provider the user names is eligible whether or not it is listed. Every cross-family dispatch MUST be read-only and MUST be preceded by a disclosure naming the destination provider and the material to be sent. The prompt argument is mandatory; a missing prompt MUST fail loudly rather than be inferred. Raw responses MUST be written only to a securely created per-run directory (0700, non-colliding) with stated deletion guidance.

#### Scenario: Cross-family panel runs

- GIVEN `consultation.providers` is `["codex","gemini"]`, and the Codex CLI and the Antigravity CLI (`agy`, signed in) are both reachable
- WHEN the user invokes `panel` with a design question
- THEN the disclosure names Codex and Gemini as destinations and shows what will be sent, AND one Claude panelist, one Codex panelist and one Gemini panelist each receive the identical prompt (with the anti-sycophancy block appended) in fresh contexts, AND both cross-family dispatches are read-only, AND all responses are delivered verbatim with attribution, unsynthesized, with `synthesize` recommended as an explicit next step

#### Scenario: An unlisted provider is not used unnamed

- GIVEN `consultation.providers` is absent, and both Codex and a signed-in `agy` are reachable
- WHEN the user invokes `panel` without naming panelists
- THEN the roster is Claude plus Codex only, AND nothing is sent to Gemini

#### Scenario: One unavailable provider is announced, not fatal

- GIVEN `consultation.providers` is `["codex","gemini"]`, Codex is reachable, `agy` is absent or not signed in, and the user did not name panelists
- WHEN the user invokes `panel`
- THEN the skill announces that Gemini is unavailable and runs Claude plus Codex, AND MUST NOT claim a three-family panel

#### Scenario: Default roster degrades only with consent

- GIVEN no cross-family provider is reachable at dispatch, and the user did not request a specific panelist
- WHEN the user invokes `panel`
- THEN the skill announces the degradation ("same-family panel — materially weaker per upstream evidence") and asks whether to proceed same-family or abort, AND MUST NOT proceed silently or refuse without the ask

#### Scenario: An explicitly requested panelist is never substituted

- GIVEN the user explicitly requested Codex or Gemini (or another named family) as a panelist, and that panelist is unavailable at dispatch
- WHEN the user invokes `panel`
- THEN the skill says so and asks how to proceed, AND MUST NOT silently substitute another panelist for the requested one

## ADDED Requirements

### Requirement: Gemini sends are locked down and audited

`consult-dispatch.sh` MUST accept `gemini` as a provider at `prepare`. Every package MUST begin with a `Destination:` line naming exactly one provider, which is part of the hashed bytes the user approves. `prepare` MUST refuse a package whose destination line does not match the provider argument, and `send` MUST take the provider from that line, so that no approval can be spent on a different vendor. A Gemini send MUST run the Antigravity CLI from the dispatcher's isolated empty directory with agent mode set to Default (never the headless Auto default), strict tool permission, no access outside the workspace, and deny rules for file writes, commands, URL reads and MCP tools. The package MUST be delivered on stdin as one stream-json user message, never on the command line. The send MUST succeed only on a `SUCCESS` result with a non-empty response. After the run, the dispatcher MUST delete that conversation from the CLI's local history, MUST print every tool the participant called, and MUST print a warning when a write, edit or command tool completed.

#### Scenario: A Gemini package is sent locked down

- GIVEN a package prepared for `gemini` and approved (or warn mode)
- WHEN `consult-dispatch.sh send <digest>` runs
- THEN `agy` is invoked from the isolated directory with Default agent mode, strict permission, workspace-only access and the four deny rules, AND the package reaches it only through stdin as `{"event":"user","message":{"content":...}}`, AND the answer is written to `answer.md` in the private run directory

#### Scenario: A package prepared for one provider cannot be sent to another

- GIVEN a package whose first line is `Destination: Codex (OpenAI)`
- WHEN `prepare gemini` is run on it
- THEN `prepare` refuses, AND `send` for its digest delivers only to Codex, AND no argument to `send` can select Gemini

#### Scenario: A panel's two consent questions do not cancel each other

- GIVEN a panel prompt prepared once for Codex and once for Gemini in enforce mode
- WHEN the user approves both questions
- THEN the two packages have different digests, AND each approval authorises only its own provider's send

#### Scenario: A failed Gemini run reports that content may have left

- GIVEN `agy` returns a result whose status is not `SUCCESS`, or an empty response
- WHEN `send` finishes
- THEN it exits `MAY HAVE SENT` (5) and names the log, AND still deletes the conversation when its id is known

#### Scenario: A weakened lock-down is reported

- GIVEN a Gemini run in which a write, edit or command tool step reached `DONE`
- WHEN `send` finishes
- THEN its output says the lock-down did not hold and names the tool

#### Scenario: agy missing is refused before any approval is used

- GIVEN `agy` is not on `PATH`
- WHEN `send` runs for a package prepared for `gemini`
- THEN it exits 2 saying nothing was sent, AND no approval receipt is consumed

### Requirement: Warn mode discloses without asking

When `consultation.egress_consent` is `warn`, `prepare` MUST print that consent enforcement is off and a disclosure (provider, mode, size, section headings, frozen package path) in place of the consent question, and `second-opinion` and `panel` MUST show that disclosure in chat and send without an `AskUserQuestion`. In warn mode the skills MUST still send only when the user's own message asked for another model's view; being routed to the skill is not such a request.

#### Scenario: Warn mode sends without a consent question

- GIVEN `consultation.egress_consent` is `warn` and the user asked "ask gemini whether this design holds up"
- WHEN `second-opinion` prepares and sends
- THEN no consent `AskUserQuestion` is asked, AND the disclosure is shown in chat before the send, AND the send output repeats that consent enforcement is off

#### Scenario: Warn mode does not send on routing alone

- GIVEN `consultation.egress_consent` is `warn` and a prompt that routed to `second-opinion` without asking for another model's view
- WHEN the skill runs
- THEN it asks in plain text whether to consult another model, AND nothing is sent before the user says yes

### Requirement: Unnamed participants come only from the opt-in list

`consultation.providers` in `~/.claude/skill-config.json` MUST list the providers that may be used when the request names none. When it is absent the default MUST be `["codex"]`, and an invalid value MUST be announced and treated as that default, never as every provider. When the user names no model, `second-opinion` MUST use the first provider in the list that is available at dispatch, announcing which, and otherwise MUST follow the same-family degradation ask. When the user names a model, that model MUST be used whether or not it is listed, or the skill MUST say it is unavailable and ask.

#### Scenario: Codex unavailable, opted-in Gemini used and announced

- GIVEN `consultation.providers` is `["codex","gemini"]`, the Codex CLI is absent, `agy` is signed in, and the user asked for "a second opinion from another model"
- WHEN `second-opinion` dispatches
- THEN the package is prepared for `gemini`, AND the user is told Gemini was used because Codex is unavailable

#### Scenario: Gemini is not a silent fallback when not opted in

- GIVEN `consultation.providers` is absent, the Codex CLI is absent, and `agy` is signed in
- WHEN the user asks for "a second opinion from another model"
- THEN nothing is sent to Gemini, AND the same-family degradation ask is made

#### Scenario: A named provider works without being listed

- GIVEN `consultation.providers` is absent and `agy` is signed in
- WHEN the user asks "ask gemini to critique this plan"
- THEN the package is prepared for `gemini`

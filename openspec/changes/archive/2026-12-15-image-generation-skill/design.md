# Design: image-generation skill

## Intent

A user asks for an image ("generate an icon of …", "make a hero image for the landing page with Nano Banana") and gets a real file at the path they want, made by Gemini through their own `agy` sign-in, with the prompt shown so they know what was sent.

## Goals

- One command produces a verified image file at a caller-chosen path.
- Works for any plugin user who has `agy`. Says plainly how to get it when they do not.
- Routing fires on explicit image-generation requests and stays silent on ordinary frontend talk about images.

## Non-goals

- Editing an existing image, reference or style images, video, audio.
- Image understanding (`agy` can read images, but that is a different job).
- Picking a "best of N" automatically. The user can ask for several images.

## Anti-goals

- Sending repository files or code to Google as part of an image request.
- Claiming an image was made without checking the file exists and is an image.
- Routing that fires on "add an image component", "image pull error" or "the image is broken".

## Measured facts

`agy` 1.5.31, 2026-12-15, one trial each:

- Image requests go to a built-in `image-generator` subagent through the `generate_image` tool. Results are 1024×1024 JPEG, saved as `~/.gemini/antigravity-cli/brain/<conversation_id>/<slug>_<ms>.jpg`, plus a copy under `.system_generated/logs/media/` to be ignored.
- This works with Default agent mode, strict permission and deny rules for `write_file(*)`, `command(*)`, `read_url(*)`, `mcp(*)`. An earlier accept-edits run tried to convert the image with `sips` and was refused, so the conversion must happen in this script, never in `agy`.
- The `init` event of `--output-format stream-json` carries `conversation_id`.
- Stdin input requires `--input-format stream-json` with `{"event":"user","message":{"content":...}}`.

## Approaches considered

1. **A script plus a thin skill (chosen).** The script owns the mechanics and is testable with a stubbed `agy`; the skill owns judgement (prompt writing, checking the result).
2. **A skill that tells the model to call `agy` directly.** Rejected: the lock-down flags, the file location and verification would be re-derived on every use.
3. **`gemini-api-cli`.** Rejected: it needs a paid key.

## How it works

### `scripts/gemini-image.sh`

1. Arguments: the prompt (required, non-empty), `--out <path>` (required; its parent directory must exist; refuse to overwrite unless `--force`), `--model` (optional, validated like the dispatcher's; default: let `agy` choose, since the image subagent picks its own model), `--timeout` (default `5m`).
2. Preflight: `command -v agy`, else exit 13 with the install line from Google's docs. `agy login --status`, else exit 11 with "run `agy login`".
3. Create a private empty directory (mktemp, 0700) outside any git repository, and run `agy` there with the same lock-down settings as the consult provider plus `--disable-slash-commands`. The message is a fixed wrapper ("Generate exactly one image with your image tool. Do not run commands or write files. Prompt: …") around the user's prompt.
4. Read `conversation_id` from the `init` event. Take the newest `*.jpg|*.jpeg|*.png|*.webp` directly under `brain/<id>/`, excluding `.system_generated/`.
5. Copy it to `--out`. If the `--out` extension differs from the source format, convert with `sips` on macOS, else `magick` if present, else keep the source format and say so.
6. Verify with `file --mime-type` that it is `image/*`, and read the pixel size.
7. Delete the conversation with `agy conversations clean -y <id>`, after the copy. A failure to delete is announced.
8. Print `image: <path>`, `size: WxH`, `prompt sent:` and the exact wrapped message, and `tools called:` (as in the consult provider). The allowlist here is `search_web`, `invoke_subagent` and `generate_image` (no read tools: the workspace is empty): the captured run (`captures/locked-down-image-generation.ndjson`) shows the top level calling `invoke_subagent` for the image subagent.

Exit codes: 0 ok, 1 usage, 2 generation produced no image, 3 agy error (stderr shown), 11 not signed in, 12 timeout, 13 agy missing.

### Skill `image-generation`

- **When:** explicit requests to generate or create an image, icon, logo, illustration, hero or banner image, or mockup asset, or a request naming Nano Banana or Gemini for an image.
- **Prompt craft:** subject, style, palette, background, composition, aspect, any text to render. One image per call.
- **Data rule:** the prompt is written from the user's words and the task. Never paste repository code, secrets or file contents into it.
- **Before saying it worked:** look at the file (Read the image), compare it with the request, and say what is off. Offer one regeneration with a revised prompt rather than claiming a match.
- **Where files go:** the user's path, else a sensible project assets folder, stated.
- **Unavailable:** if `agy` is missing or signed out, say so with the one-line fix. Never substitute another tool silently.

### Routing

Role `domain`, phase-agnostic, regex triggers requiring a generation verb (`generate|create|make|draw|design|render`) near an image noun (`image|icon|logo|illustration|picture|hero image|banner|mockup asset`), or `nano banana`. The NO_MATCH decoys are borrowed verbatim from the negative corpus and real prompts: `ImagePullBackOff`, "image pull error", "add an image component", "the image doesn't load", "docker image". The precision/recall trade-off at the margins is the owner's call; the builder brings ambiguous cases back.

## Constraints

- Bash 3.2; the script must run under bash, and every command in the SKILL.md must work in zsh.
- Tests stub `agy` on `PATH` using the real event shapes, and assert the lock-down flags, the conversation-id lookup, the `.system_generated` exclusion, the overwrite refusal, and each exit code.
- The skill needs a routing fixture (`tests/fixtures/routing/image-generation.txt`) and a test that references `skills/image-generation/` (done-gate).

## Left to the builder

- Exact trigger regexes, within the anti-goals above.
- Whether the shared `agy` lock-down JSON and stream-json helpers live in a small lib used by both scripts (preferred) or are duplicated with a pairing test.

## Implementation Notes (synced at ship time)

- **Secret scan.** The wrapped prompt is scanned with gitleaks before `agy` runs, with the same hardening flags as the dispatcher. Findings exit 6 and nothing is sent. A missing gitleaks is announced and the run proceeds.
- **Isolation.** The scratch directory must be outside any git repository, or the script exits 3. Staging uses `mktemp` in the `--out` directory, and the delivered file gets the umask default mode. A directory `--out` is refused.
- **Interruption.** `agy` runs as a background child. INT or TERM stops it, deletes the conversation if its id was seen, and exits 130.
- **Deletion.** The run's history entry and `brain/<id>/` are removed. The image subagent's `brain/<subagent id>/` is removed by the guarded directory removal only, because `agy conversations clean` rejects subagent ids (measured live).
- **Exit codes as built:** 0, 1, 2, 3 (also a scratch directory inside a git repo), 6 (secret scan), 11, 12, 13, 130.
- **Image allowlist:** `search_web invoke_subagent generate_image`.
- **Routing.** "nano banana" needs a generation verb whose object is an image noun, or it/one/them. Bare mentions do not route (in a 3,803-prompt replay, 6 of 7 bare mentions were model-news text). The phase is PLAN, because phase does not gate domain selection.
- **The skill runs the script in the background**, so a long generation is not cut off by a foreground tool timeout.

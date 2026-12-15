# Image generation through Gemini (`agy`)

## Why

Claude Code cannot generate images. The owner wants Nano Banana-class generation (icons, illustrations, hero images, mockup assets) without leaving the session. Measured 2026-12-15: `agy` 1.5.31 on a Google AI Pro subscription generates images headless through its built-in `image-generator` subagent, even with commands and file writes denied, and saves them to `~/.gemini/antigravity-cli/brain/<conversation_id>/`. Two images cost about 1% of the weekly Gemini quota. Nothing in this plugin generates images today.

## What Changes

- New skill `image-generation`: when to use it, how to write the prompt, and to look at the result before claiming it worked.
- New script `scripts/gemini-image.sh "<prompt>" --out <path> [--model <name>] [--timeout <dur>]`. It checks that `agy` is installed and signed in, runs it locked down from an empty directory, finds the generated image by conversation id, copies it to `--out`, verifies it is an image, deletes the conversation, and prints the path, the pixel size and the exact prompt sent.
- A narrow routing entry, with a fixture of MATCH lines and NO_MATCH decoys borrowed from real prompts, and a content test (the repo's done-gate).

## Not changing

The consult dispatcher and its consent machinery. Only the prompt text leaves the machine, and the skill shows that prompt in chat.

## Considered and rejected

- **`gemini-api-cli` (`gemini-api image`).** It needs a paid Gemini API key; `agy` uses the owner's Pro subscription.
- **Routing image requests through `second-opinion`.** Wrong shape: no package of repository content, and no opinion is asked for.
- **Reference images and edits in v1.** These would send local files, which brings back the consent question. Deferred.

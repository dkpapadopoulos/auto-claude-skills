---
name: image-generation
description: Use when the user asks to generate, create, make or draw an image, icon, logo, illustration, picture, hero or banner image, or names Nano Banana or Gemini for making an image.
---

# Image generation

Images are made by Gemini through the user's own Antigravity CLI (`agy`) sign-in. One
script does the whole run: it locks `agy` down, sends only your prompt, picks the image
out of that run's conversation, verifies the file is an image, and deletes the
conversation.

**Hard rule: never call `agy` yourself.** No `agy -p`, no `--mode`, no model id taken
from `agy models`, no searching `~/.gemini` for the newest picture. Every image goes
through `scripts/gemini-image.sh`.

## Steps

1. **Choose the output path.** Use the user's path. If they gave none, use the project's
   existing assets folder (`assets/`, `public/images/`, `src/assets/`) and say which one
   you chose. Use the extension the user named, else `.jpg` (what Gemini returns; the
   script converts to another extension when it can). The folder must already exist.

2. **Write the prompt from the user's words.** Cover subject, style, palette, background,
   composition, aspect ratio and any text the image must show. One image per call; for
   several, run the script once per image. The prompt goes to Google:
   never paste repository code, file contents or secrets into it. Plain values the user
   pointed you to, such as hex colours from their theme file, may go in as words. If a
   file they named does not exist or a detail you need is missing, ask.

3. **Run the script in the background.** Single-quote the prompt and write any apostrophe
   inside it as `'\''`.

   ```bash
   bash '<PLUGIN_ROOT>/scripts/gemini-image.sh' '<prompt>' --out '<path>'
   ```

   A run can take minutes. If your shell tool can run a command in the background (Claude
   Code's Bash tool: `run_in_background: true`), do that and read the output when the
   completion notification arrives; a long foreground call can be cut off and its result
   lost. Otherwise give the call a timeout above the script's `--timeout` (default 5m).
   Leave out `--model`: the image tool picks its own.

4. **View the file before you say it matches.** Open the image with the Read tool and
   compare it with the request: subject, style, colours, and any text (generated text is
   often misspelt). Name each mismatch. If there is one, offer one regeneration with a
   revised prompt, run with `--force` to replace the file.

5. **Report** the path, the size, and the `prompt sent:` block exactly as the script
   printed it, so the user sees what went to Google. Show any `note:` line (one says when
   gitleaks was not available to scan the prompt) and any `WARNING: lock-down did not hold`
   line too.

## When the script fails

- **Exit 13, `agy` not installed.** Tell the user, with the script's install line:
  `curl -fsSL https://antigravity.google/cli/install.sh | bash`, then `agy login`.
- **Exit 11, not signed in.** Tell the user to run `agy login`.
- **Exit 12, timed out.** Retry once, in the background as in step 3, with a simpler
  prompt and `--timeout 9m`.
- **Exit 2, no image produced.** Say so and offer one retry with a reworded prompt.
- **Exit 6, secret scan findings.** Nothing was sent. Rewrite the prompt without the
  secret (it should never have held one) and run again.
- **Exit 3, `agy` or environment error.** Show the error the script printed (an `agy`
  failure, gitleaks failing to run, or `TMPDIR` inside a git repository).
- **Exit 130, interrupted.** No image was delivered; say so, and run again only if asked.
- **Exit 1, usage.** Show the script's error line and act on what it names: an existing
  or directory `--out`, a missing folder, an empty prompt, a quoting slip that split the
  prompt, a bad `--model` or `--timeout`. Pass `--force` only when the user wants that
  file replaced.

When `agy` is missing or signed out, stop there:
never substitute another image generator, an API, a hand-drawn SVG or a placeholder
file. The user decides what happens next.

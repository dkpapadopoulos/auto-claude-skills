# image-generation Specification

## Purpose
TBD - created by archiving change image-generation-skill. Update Purpose after archive.
## Requirements
### Requirement: Image generation produces a verified file at the requested path

`scripts/gemini-image.sh` MUST generate an image through the Antigravity CLI and place it at the caller's `--out` path only after confirming the file is an image, and MUST report the path, pixel size and the exact prompt sent. It MUST run `agy` from a private empty directory with Default agent mode, strict permission, workspace-only access and deny rules for file writes, commands, URL reads and MCP tools, MUST locate the image by the run's conversation id (excluding the CLI's `.system_generated` copies), MUST scan the prompt for secrets and refuse to send on findings, and MUST delete that conversation after copying.

#### Scenario: An image is generated and delivered

- GIVEN `agy` is installed and signed in
- WHEN `gemini-image.sh "a flat lighthouse icon" --out assets/lighthouse.jpg` runs
- THEN `assets/lighthouse.jpg` exists and `file --mime-type` reports `image/*`, AND the output names the path, the pixel size and the prompt sent, AND the conversation is deleted from the CLI's history

#### Scenario: An existing file is not overwritten by default

- GIVEN `--out` names a file that already exists
- WHEN the script runs without `--force`
- THEN it exits with a usage error before calling `agy`

#### Scenario: No image produced is a failure, not a success

- GIVEN the run completes but no image file is found under the conversation's directory
- WHEN the script finishes
- THEN it exits 2 and says no image was produced, AND nothing is written to `--out`

#### Scenario: agy missing or signed out is reported with the fix

- GIVEN `agy` is not on `PATH`, or `agy login --status` fails
- WHEN the script runs
- THEN it exits 13 or 11 with the one-line fix, AND sends nothing

#### Scenario: A prompt carrying a secret is not sent

- GIVEN a prompt in which gitleaks finds a secret
- WHEN `gemini-image.sh` runs
- THEN it exits 6 saying nothing was sent, AND `agy` is never invoked

#### Scenario: An interrupted run leaves no conversation behind

- GIVEN a run whose `init` event has been received
- WHEN the script receives TERM
- THEN it stops `agy`, deletes that conversation, and exits 130

### Requirement: The skill sends only the user's prompt and checks the result

The `image-generation` skill MUST build the prompt from the user's request and MUST NOT include repository code, file contents or secrets in it. It MUST show the user the prompt that was sent, and before claiming the image matches the request it MUST view the generated file. When `agy` is unavailable it MUST say so and MUST NOT substitute another generator silently.

#### Scenario: The result is checked before it is reported as matching

- GIVEN a generated image
- WHEN the skill reports the outcome
- THEN it has viewed the file, AND it states any mismatch with the request instead of claiming a match

### Requirement: Routing fires on explicit image-generation requests only

The routing entry for `image-generation` MUST match explicit requests to generate an image-like asset, and MUST NOT match container-image, image-loading or UI-component talk.

#### Scenario: Explicit request routes

- GIVEN the prompt "generate an icon of a satellite for the app"
- WHEN the activation hook scores it
- THEN `image-generation` is selected

#### Scenario: Container and UI image talk does not route

- GIVEN prompts such as "ImagePullBackOff on the worker pod" or "add an image component to the card"
- WHEN the activation hook scores them
- THEN `image-generation` is not selected


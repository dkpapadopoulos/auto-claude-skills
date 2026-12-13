# README diagrams

The two diagrams in the top-level README are built with [Archify](https://github.com/tt-a1i/archify). Each `*.json` file here is the editable source; the `*-light.svg` / `*-dark.svg` pair is exported from it and embedded with `<picture>`.

| Source | Shows | Embedded in |
|---|---|---|
| `how-it-works.architecture.json` | hooks, the local state they write, and what Claude sees | How It Works |
| `push-gate.workflow.json` | the push gate's checks in order, each refusal with its fix | What can block you |

Every node cites the source lines it describes, pinned to the commit in `meta.repository.revision`.

## Regenerating

Archify is not bundled with this plugin; install it separately (it needs Node and Chrome). From the repository root, after updating a candidate and its `meta.repository.revision` to a commit that contains the cited code:

```bash
A=~/.claude/skills/archify/bin   # wherever Archify is installed
node "$A/archify.mjs" finalize architecture docs/diagrams/how-it-works.architecture.json .archify/how-it-works.html --repo-root . --quality showcase --json
node "$A/archify.mjs" finalize workflow docs/diagrams/push-gate.workflow.json .archify/push-gate.html --repo-root . --quality showcase --json
rm -f docs/diagrams/*.svg        # export-svg refuses to overwrite
node "$A/export-svg.mjs" .archify/how-it-works.html docs/diagrams/how-it-works-light.svg light
node "$A/export-svg.mjs" .archify/how-it-works.html docs/diagrams/how-it-works-dark.svg dark
node "$A/export-svg.mjs" .archify/push-gate.html docs/diagrams/push-gate-light.svg light
node "$A/export-svg.mjs" .archify/push-gate.html docs/diagrams/push-gate-dark.svg dark
```

`finalize` re-checks every cited line range against the pinned commit. Look at the exported SVGs at README width before committing: the automated checks do not judge readability.

`tests/test-readme-diagrams.sh` fails when a cited file or hook disappears, when the push gate gains or loses a deny label the diagram does not match, or when the README and the SVGs here fall out of step. It cannot tell when the code behind an unchanged path changes meaning; re-read the cited lines when you change them.

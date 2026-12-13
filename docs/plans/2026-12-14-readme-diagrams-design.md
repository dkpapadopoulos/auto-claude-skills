# README diagrams (Archify) — short design

**Intent.** The README explains two mechanisms in prose that readers struggle to hold in their heads: how hooks, local state and Claude interact, and why an agent push is refused. Add one diagram for each, built with the locally installed Archify skill, exported as static light/dark SVG. Reader: someone deciding to install, or a new user asking "why did that happen?" — not a maintainer.

**Goals.** (A) "How It Works": guidance vs enforcement, and which hooks record the evidence the gates read. (B) "What can block you": the push gate as an ordered checklist, first failure stops, each refusal paired with its remedy.

**Non-goals.** No prose rewrite of the README. No hook inventory (script names, scoring weights, nudges, consent receipts, team checkpoints, cozempic). No phase-lifecycle diagram (the phase table + End-to-End Example already cover it).

**Anti-goals.** A diagram that implies hooks run review/verification automatically; a "HALT" that looks like a denied tool call; "allowed" read as "GitHub accepted it"; a picture that drifts from hooks/hooks.json unnoticed.

**Approaches considered.**
1. Archify architecture diagram (A) + vertical workflow (B), SVG in `docs/diagrams/`, candidate JSON committed beside it — **chosen**: regenerable, source-cited, readable at README width.
2. Mermaid in the README — renders natively on GitHub, but no source evidence, weaker layout control, and the plugin's owner asked for Archify.
3. Data-flow type for A (Codex's suggestion) — Archify's dataflow is a staged left-to-right pipeline; the prompt hook both reads and updates session state, so a loop-capable architecture map with verb-labelled edges carries the same content.

**Decided.** Both diagrams; skip the phase diagram. Codex (independent read, 2026-12-14) shaped the content: two outcomes for A (context vs tool-call decision), separate per-session state / branch ledger / verdict, recovery restores guidance not the conversation; for B, push-only checks marked, terminal outside the gate, routing governance subordinate, "first failing check stops" stated.

**Drift guard.** A test asserts, for both committed candidates: every cited source path exists; every cited top-level `hooks/*.sh` is still registered in `hooks/hooks.json`; every push-gate deny label the B candidate names still exists in `hooks/openspec-guard.sh`; and every diagram image the README references exists. It cannot see a changed meaning at an unchanged path; the candidates pin their revision so `finalize --repo-root` re-verifies line ranges on regeneration.

**Left to the builder.** Exact layout, node wording, caption text, `<picture>` markup.

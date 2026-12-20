# runtime-validation — axe-core a11y overlay script

Read at SKILL.md Step 3 before running the axe a11y overlay (alongside the browser path, when axe was detected in Step 1). The overlay's rules (three outcomes; COULD NOT CHECK is never a pass) stay in SKILL.md. Moved from SKILL.md when the could-not-check outcome was added.

```bash
# Self-gate: a global axe or node_modules/.bin/axe, run directly, never npx,
# which would download whatever version npm serves when it is not installed.
# The -x check drops a shell alias, which zsh's `command -v` prints instead of a path.
AXE_BIN="$(command -v axe 2>/dev/null)"; [ -x "$AXE_BIN" ] || AXE_BIN=""
[ -n "$AXE_BIN" ] || { [ -x node_modules/.bin/axe ] && AXE_BIN=node_modules/.bin/axe; }
if [ -n "$AXE_BIN" ]; then
  # Three outcomes, never two: findings, clean, or COULD NOT CHECK. A failed run, an
  # error page, or an empty or malformed report is never read as clean.
  # --stdout prints the results as a JSON array, one entry per URL; errors go to stderr.
  AXE_URL="http://localhost:${PORT}/"; AXE_JSON="$(mktemp)"; AXE_ERR="$(mktemp)"; AXE_RC=none
  # -L: a root that redirects (to /login, /en) is judged by the page it lands on, as axe's browser does.
  AXE_CODE="$(curl -sL -o /dev/null -w '%{http_code}' --connect-timeout 2 --max-time 15 "$AXE_URL" 2>/dev/null)"
  # axe exits 0 unless given --exit, so any other exit is a failed run (per @axe-core/cli's source; not measured here).
  case "$AXE_CODE" in 2??) "$AXE_BIN" --stdout "$AXE_URL" > "$AXE_JSON" 2>"$AXE_ERR"; AXE_RC=$? ;; esac
  if [ "$AXE_RC" = 0 ] && jq -se 'length == 1 and (.[0] | type == "array" and length > 0
      and (.[0].violations | type) == "array" and (.[0].passes | type) == "array"
      and ((.[0].violations | length) + (.[0].passes | length)) > 0)' "$AXE_JSON" >/dev/null 2>&1 \
    && AXE_OUT="$(jq -e '{axe: (if (.[0].violations | length) > 0 then "findings" else "clean" end),
         url: .[0].url, rules_passed: (.[0].passes | length),
         violations: [.[0].violations[] | {id, impact, description, nodes: [.nodes[] | .target]}]}' "$AXE_JSON" 2>/dev/null)"; then
    printf '%s\n' "$AXE_OUT"   # url: the page axe scanned, after any redirect
  else
    echo "axe: COULD NOT CHECK (HTTP ${AXE_CODE:-none}, axe exit ${AXE_RC}); not a clean result"
    echo "  HTTP 000 from a dev server that compiles on first load: open the page once, then rerun."
    if [ "$AXE_RC" != none ]; then
      echo "  axe's raw output (a diagnostic, not a result):"
      { head -c 1000 "$AXE_JSON"; echo; head -c 1000 "$AXE_ERR"; } 2>/dev/null | head -n 10 | sed 's/^/    /'
    fi
  fi
  rm -f "$AXE_JSON" "$AXE_ERR"
else
  echo "axe: not installed; a11y not checked (overlay skipped)"
fi

# Capture screenshots with a11y annotations
npx playwright screenshot --full-page "http://localhost:${PORT}/" "tests/artifacts/validation/a11y-screenshot.png" 2>/dev/null
```

---
name: verify-ui
description: Use after editing a React web page or component in web/ to visually verify it renders correctly. Opens the page in Chrome at phone, tablet and desktop widths in both Canopy themes, captures full-page screenshots plus an accessibility snapshot of <main>, asserts the expected text, checks for console errors, sideways scroll and error states, and reports PASS or ISSUES. Web only; for Flutter screens drive the simulator instead. An inner-loop check, not a regression suite.
---

# verify-ui — in-session visual verification (web)

Confirm that a page you just edited actually renders correctly — layout, expected
elements, no error or empty state, no sideways scroll — in both themes and at the three
widths Canopy is designed for. Adapted from the OCRecipes iOS `verify-ui` skill: same
inputs, capture, assert and verdict; Playwright and Chrome instead of the iOS Simulator.

It complements Vitest and the Playwright e2e suite (`web/e2e/`); it writes no committed
tests and never blocks a commit.

## Inputs (gather before starting)

- **Target path** — the route, e.g. `/`, `/forum`, `/identify`.
- **Assertions** — the visible text that proves the page rendered (a heading, a button
  label, a list item). Two or three is enough.
- **State** — anonymous by default. A signed-in view needs the backend on :8000 and a
  session; for a layout check, mock the API with `page.route` instead (see
  `cook/shoot-extra.mjs` for a worked example), never a real account.

## Prerequisites

- Vite on :5174. Start it detached from `web/` (`npx vite --port 5174 --strictPort --host 127.0.0.1`).
  A sandboxed Vite can miss file edits (its watcher), so if the capture shows the old page,
  restart Vite outside the sandbox before believing it.
- `web/node_modules` installed (the script loads Playwright from there).
- Google Chrome installed. The script launches it with `channel: 'chrome'`, so no Playwright
  browser download is needed. Chrome's profile lock fails inside the Bash sandbox; run the
  script with the sandbox off (it only talks to localhost).

## Procedure

1. Run:

   ```bash
   node .claude/skills/verify-ui/verify.mjs --path / --expect "Bring your plant" --expect "What a visit looks like"
   ```

   Options: `--out <dir>` (default `$TMPDIR/verify-ui`), `--base <origin>`
   (default `http://127.0.0.1:5174`). Large or repeated capture sets go on U34Bolt.

2. **Look at the screenshots.** The script's checks are necessary, not sufficient. Open
   `phone-dark.png`, `tablet-dark.png`, `desktop-dark.png` and at least one light capture,
   and check: alignment to one content edge, wrapping (no one-word lines in headings),
   button stacking on phone, contrast of muted text, nothing cut off.

3. **Read the accessibility snapshot** (`aria-dark.yml`): one `h1`, headings in order,
   every link and button with a name, decorative images hidden.

4. **Check interaction states** the screenshots cannot show when the edit touched them:
   hover, keyboard focus (`page.keyboard.press('Tab')` until the element is focused), and
   motion with `reducedMotion: 'no-preference'`.

## Verdict

Report to the user:

- **PASS** — "`/route` renders correctly" + the capture folder + which assertions matched.
- **ISSUES** — each problem with the capture it shows in (missing text, console error,
  sideways scroll, error state, or a layout problem you saw) + the capture folder.

Exit codes: 0 PASS, 1 ISSUES, 2 could not run (no Vite, no browser, no Playwright). A
stopped backend shows as network console errors; the script reports those but does not
fail on them, since anonymous pages are expected to render without it.

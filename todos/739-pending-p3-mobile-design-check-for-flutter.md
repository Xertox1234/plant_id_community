---
status: pending
priority: p3
issue_id: "739"
tags: [mobile, flutter, design, harness]
dependencies: []
---

# Automatic design checks for Flutter (Dart) UI edits

## Problem

The Impeccable design hook reviews web files only, so it gives no design
feedback on Flutter screens. The mobile app is the primary platform, so most
UI work gets no automatic design check. Today the only check is by hand:
render stills, then send them to critics, as in the My Plants Cook run.

## Findings

- 2026-12-18: `impeccable hooks on` was run in a worktree. Its docs list the
  file types the detector scans: `.tsx`, `.jsx`, `.html`, `.vue`, `.svelte`,
  `.astro`, `.css`, `.scss`, `.sass`, `.less`, plus plain `.ts` and `.js`.
  `.dart` is not on that list. The detector config can add only extensions
  read as `html` or `text`, so a `.dart` file would get no widget-aware
  analysis.
- The hook config lives in `.impeccable/`, which `.git/info/exclude` keeps out
  of git, so each checkout must turn it on separately.
- These parts of a working design-check loop already exist for Flutter:
  - a real-font widget-test render harness, used in the Cook run;
  - `test/core/theme/canopy_visual_golden_test.dart`, gated by
    `CANOPY_GOLDENS=1`;
  - the `flutter-ui-designer` agent;
  - the `flutter` rules in `docs/rules/flutter.md`.

## Proposed Solutions

### Option 1: Render-and-critique step for changed screens (recommended)

- **Implementation:** a script or skill finds the changed screens under
  `plant_community_mobile/lib/features/**`. It renders each one to PNG with
  real fonts, dark and light (the Cook harness pattern), and sends the
  stills to a fresh-context critic that scores them with the Canopy rubric.
  It runs on request or at the end of a session, not on every edit.
- **Pros:** judges what the user sees, and reuses parts that already work.
- **Cons:** each screen needs provider overrides and demo data to render.
- **Effort:** hours.
- **Risk:** low. Advisory only, and it never blocks a commit.

### Option 2: Static Dart lint rules for Canopy

- **Implementation:** custom lints (custom_lint or analyzer plugin) for the
  mechanical bans. Examples: a raw `Color(0x…)` in feature code,
  `.withOpacity`, a font size not taken from `AppTypography`, a Unicode glyph
  used as an icon.
- **Pros:** fast; runs in `flutter analyze` and the pre-commit hook.
- **Cons:** catches only mechanical drift, never layout or hierarchy.
- **Effort:** hours to days.
- **Risk:** medium, because false positives on existing code need a baseline.

## Recommended Action

1. Owner picks Option 1, Option 2 or both.
2. Option 1: make the Cook render harness reusable. Move it under
   `plant_community_mobile/test/visual/`, gated by an env var. Add a
   critic prompt, and document the workflow in
   `plant_community_mobile/docs/patterns/flutter-ui-design.md`.
3. Option 2: start from the bans in `docs/rules/flutter.md` and the Canopy
   hard rules.

## Technical Details

- Impeccable hook docs: `~/.claude/skills/impeccable/reference/hooks.md`.
- Canopy on mobile: `plant_community_mobile/docs/patterns/flutter-ui-design.md`.
- Font loading in tests: `test/core/theme/canopy_visual_golden_test.dart`.

## Acceptance Criteria

- [ ] A documented command produces design feedback for a changed Flutter
      screen without manual capture steps.
- [ ] The feedback covers at least dark mode, light mode and a large text
      size.
- [ ] The command is described in
      `plant_community_mobile/docs/patterns/flutter-ui-design.md`.

## Work Log

### 2026-12-18 - Filed

- Filed during the My Plants Cook run, after the Impeccable design hook was
  turned on and turned out to skip `.dart` files.

### 2026-12-18 - Renumbered 738 → 739

- Filed as 738 in PR #1495 the same day todo 738 (drop Kimi from code
  review, PR #1496) took that number. Renumbered so each id names one todo.

---
status: pending
priority: p3
issue_id: "736"
tags: [docs, wagtail, forum, streamfield]
dependencies: []
---

# Refresh the StreamField reference set from Wagtail 7.4 to 8.1

## Problem

The StreamField reference set in `backend/docs/cowork/` says it targets the
pinned Wagtail 7.4.2 and was checked against the 7.4 docs and source. The
project now runs Wagtail 8.1. The set is the required reading before proposing
a forum block, so stale claims in it lead to wrong designs.

## Findings

Source: a Claude Project session reviewing the repo on 2026-12-14.

- `backend/docs/cowork/00-README.md` line 3: "targeting the pinned **Wagtail
  7.4.2**".
- `backend/requirements.txt` pins `wagtail==8.1`.
- Lines mentioning 7.4, per file: 00-README 9, 01-primer 0, 02-block-reference
  9, 03-data-api-and-migrations 14, 04-custom-blocks 3, 05-headless-serving 11,
  06-wagtail-subsystems-for-ugc 13, 07-forum-integration-proposals 2,
  08-more-wagtail-features 43.
- `02-block-reference.md` carries a "5.x -> 7.4" change log that stops at 7.4.
- Some claims are marked as derived from the 7.4 source tree. Those are the
  ones most likely to have moved.
- `wagtail-forum` declares `Wagtail>=7.0`, and Learning Studio also installs
  it. The docs should say which statements hold for 7.x as well as 8.1, not
  only swap the version number.

## Recommended Action

1. Read the Wagtail 8.0 and 8.1 release notes and upgrade considerations
   (Context7 is the sanctioned docs source; see `.mcp.json`).
2. Go through the files in order. For each version-specific claim: confirm it
   on 8.1, correct it, or mark it "7.x only". Re-check every source-derived
   claim against the 8.1 source.
3. Extend the change log in `02-block-reference.md` through 8.1.
4. Update the header in `00-README.md` to name the version checked and the
   date.
5. Re-read `07-forum-integration-proposals.md` sections 2 and 10 and note any
   proposal or anti-proposal whose reasoning the 8.x changes affect.
6. Docs only. Do not change code in this todo; file a follow-up for anything
   the refresh shows is broken.

## Technical Details

- Files: `backend/docs/cowork/00-README.md` through `08-more-wagtail-features.md`
  (9 files; `00-README.md` indexes them).
- Related: `backend/docs/patterns/domain/wagtail.md`, `docs/rules/wagtail.md`.
- The `wagtail-reviewer` agent and `docs-researcher` agent fit this work.

## Acceptance Criteria

- [ ] `00-README.md` names Wagtail 8.1 and the date of the check.
- [ ] No file states a 7.4-only fact as current without a "7.x only" label.
- [ ] The change log in `02-block-reference.md` covers 8.0 and 8.1.
- [ ] Source-derived claims are re-checked against 8.1 or flagged as unchecked.
- [ ] Any behaviour change that affects the forum package is listed, with a
      follow-up todo where action is needed.

## Work Log

### 2026-12-14 - Filed

- Filed from a Claude Project session.

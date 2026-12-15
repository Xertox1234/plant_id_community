---
status: completed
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

- [x] `00-README.md` names Wagtail 8.1 and the date of the check.
      Evidence: header now reads "Checked against Wagtail 8.1.1 (with Django 6.1.4) on 2026-12-15"
      (the repo pins `wagtail==8.1.1` since this todo was filed, so the check is against 8.1.1).
- [x] No file states a 7.4-only fact as current without a "7.x only" label.
      Evidence: every version-specific claim has a row in a per-file ledger; 6 are labelled
      `[7.x only]`, 97 corrected (with `[8.x: was … on 7.4]` where the old wording held on 7.x),
      and a grep for pinned-version wording finds no current-tense 7.4 pin.
- [x] The change log in `02-block-reference.md` covers 8.0 and 8.1.
      Evidence: §10 renamed "Version changes 5.x -> 8.1.1", with rows for 7.4.2, 7.4.5, 8.0, 8.0.2,
      8.1 and 8.1.1.
- [x] Source-derived claims are re-checked against 8.1 or flagged as unchecked.
      Evidence: each `[source-derived]` passage re-checked by diffing the module between the
      wagtail 7.4.2 wheel and the 8.1.1 source and re-tagged `[source-derived; re-checked 8.1.1]`;
      12 claims that source cannot settle carry `[unchecked on 8.1.1]`.
- [x] Any behaviour change that affects the forum package is listed, with a
      follow-up todo where action is needed.
      Evidence: listed in `00-README.md` and `07-forum-integration-proposals.md` §2 ("8.x notes");
      follow-up todo 737 (P2) filed for the package's version range.

## Work Log

### 2026-12-14 - Filed

- Filed from a Claude Project session.

### 2026-12-15 - Completed

- Owner decision 2026-12-15: `backend/docs/cowork/` is gitignored (PR #562), so the nine files were
  refreshed as local copies in a worktree and handed to the owner to copy over; this PR carries only
  this archive and todo 737 ("Edit local copies (Recommended)").
- Checked against Wagtail 8.1.1 / Django 6.1.4 (`backend/requirements.txt`), not 8.1. Method: module
  diff of the wagtail 7.4.2 PyPI wheel against an 8.1.1 install whose files match the wheel's RECORD
  hashes (the repo's `backend/venv` was still on 8.1 / Django 6.1.3); release notes 7.4.3–7.4.5 and
  8.0–8.1.1 read from the v8.1.1 tag; Context7 for the 8.x docs.
- Counts across the nine files (689 claims): 574 confirmed, 97 corrected, 6 labelled 7.x only,
  12 unchecked. Per file: 00 5/3/0/0, 01 8/1/0/0, 02 135/10/2/0, 03 55/9/0/0, 04 75/8/0/1,
  05 82/19/2/5, 06 54/15/1/4, 07 15/3/1/0, 08 145/29/0/2 (confirmed/corrected/7.x only/unchecked).
- Corrections that were wrong on 7.4 as well: a historical model's StreamField in a data migration is
  a `StreamValue`, not a JSON list (03 recipe now uses `raw_data`); prefetched renditions do not reach
  chooser blocks through any query cache (03); `BoundBlock.__html__` does not exist (04); the forum
  serialiser does call `get_api_representation` for heading/quote/code (04 project fact).
- Forum-package impact: the package already needs Wagtail 8.0 (`register_permission_policy`,
  `action_registry`) though it declares `>=7.0`, and it imports `wagtail.images.permissions`, which
  warns on 8.x and goes in 9.0 -> todo 737 (P2). On 7.4.2–7.4.4 a scheduled revision fires
  `published` at schedule time; per the 7.4.5 and 8.1.1 release notes this also affects 8.0.x and 8.1.0.
  `Topic`/`Post` are schedulable and the forum's counter and live receivers listen to `published`;
  whether they would act on not-yet-live content is not verified (noted in 737).
  `{{ id }}` in child templates, UUID PKs in `ChooserBlock.bulk_to_python`, `rich_text_format` and the
  v3 API are 8.x only and labelled so. The forum declares no `api_fields`, so the v3 preview cannot
  write forum bodies past `validate_forum_body`.
- Probed (test database, repo venv on Wagtail 8.1): `BlogPostPageViewSet.get_serializer_context` skips
  `super()`. With a `paragraph` and a `plant_spotlight` description each holding a page link, the detail
  endpoint returned the stored DB HTML with 200 for no parameter, `rich_text_format=html` and
  `rich_text_format=bogus`; the list endpoint answered 200 to both. The blog-post endpoint ignores the
  parameter rather than returning a 500; `/api/v2/blog-index/<id>/` answers 400 to `bogus`. Below P2, no
  todo; recorded in `05-headless-serving.md`.
- Caveats on the counts: 689 is the number of ledger rows (one per version-specific or source-derived
  claim), not every sentence; docs-only prose in modules the diff showed unchanged got no row. Agents
  refreshed 03–06 and 08; their corrections were spot-checked by re-reading source where they touched
  code facts (`BoundBlock.__str__`, the forum serialiser, `wagtail.images.permissions`, snippet bulk
  delete, scheduled-publish notes). Context7 returned excerpts only; the release notes came from the
  GitHub v8.1.1 tag.
- Not filed (below P2 or out of scope): the repo's `backend/venv` lags the pins (8.1 / 6.1.3);
  `backend/docs/patterns/domain/wagtail.md` line 3 still names 7.1.2 / 7.4; the blog serves Wagtail
  API v2, which warns from 8.2 and leaves core in 9.0; `wagtail_forum/models/boards.py` imports
  `Page` directly (matters only for a host that swaps the base Page model).

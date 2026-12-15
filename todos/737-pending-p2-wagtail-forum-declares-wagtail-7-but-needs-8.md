---
status: pending
priority: p2
issue_id: "737"
tags: [forum, wagtail, packaging, wagtail-forum]
dependencies: []
---

# wagtail-forum declares `Wagtail>=7.0` but cannot import on Wagtail 7.x

## Problem

`backend/packages/wagtail_forum/pyproject.toml` declares
`dependencies = ["Django>=4.2", "Wagtail>=7.0"]`, so pip will install the
package next to any Wagtail 7.x. The package has imported two names that only
exist from Wagtail 8.0 since September and October 2026. On a 7.x host, Django
fails at startup when it loads the package's admin modules.

Nothing is broken today: this project pins `wagtail==8.1.1` and Learning
Studio (the other host) also runs 8.1.1. The declared range is still wrong,
and the StreamField reference docs (todo 736) can no longer say the package
supports 7.x hosts.

## Findings

Source: todo 736 (StreamField docs refresh to Wagtail 8.1.1), 2026-12-15.
Checked by resolving every `from wagtail… import …` in the package (tests and
migrations excluded) against the unpacked `wagtail-7.4.2` wheel from PyPI.

- `wagtail_forum/wagtail_hooks.py:17`:
  `from wagtail.permissions import register_permission_policy`. Wagtail 7.4.2's
  `wagtail/permissions.py` defines only the module-level policy instances; the
  registry and `register_permission_policy` are new in 8.0 ("Permission policy
  registry", 8.0 release notes). Added by PR #1228 (2026-10-30, todos 674–680).
- `wagtail_forum/admin_views.py:76`: `from wagtail.actions import action_registry`.
  Wagtail 7.4.2's `wagtail/actions/` has no `registry.py` and its `__init__.py`
  exports no `action_registry`; 8.1.1 adds `wagtail/actions/registry.py`.
  Added by PR #895 (2026-09-29, todo 495), three weeks after the project moved
  to Wagtail 8.0 (PR #710).
- Every other `wagtail` import in the package resolves on 7.4.2 (the panels,
  blocks, `permission_policies` and `search.backends` names come through star
  re-exports there).
- 7.x is not abandoned upstream: 7.4.5 shipped on 2026-12-07.
- The other end of the range: `wagtail_forum/api/image_management.py:32` imports
  `wagtail.images.permissions` at module level and reads its
  `permission_policy`. On 8.1.1 that module emits `RemovedInWagtail90Warning`
  on import ("Use `wagtail.permissions.policy_registry.get_by_type(get_image_model())`
  instead"), so it stops importing on Wagtail 9.0. The replacement does not exist
  on 7.x, so whichever option is picked below decides how this import is written.
  The comment above line 86 ("a test overriding `WAGTAILIMAGES_IMAGE_MODEL` resets
  this at runtime") describes 7.x; the 8.x module has no such receiver.
- `backend/pytest.ini` only errors on `RemovedInDjango70Warning`, so the suite does
  not fail on `RemovedInWagtail90Warning`; nothing would flag the 9.0 removal early.

## Recommended Action

Pick one; it is an owner decision because it sets the package's support policy:

1. **Raise the floor** to `Wagtail>=8.0` in `pyproject.toml` (and mention it in
   the package README/changelog if there is one). One line, matches reality.
2. **Restore 7.x support** by guarding both imports (fall back to the 7.x
   behaviour when the name is missing) and adding a CI job that imports the
   package under Wagtail 7.4.x. More work, and every future 8.x-only API needs
   the same treatment.
   The 7.x floor would then be 7.4.5, not 7.0 (see the scheduling note below).

Scheduling note for either option: before 7.4.5 and 8.1.1, scheduling a revision
for future publishing fired the generic `published` signal at schedule time
("Prevent `published` / `page_published` signals and alias updates when
scheduling a revision for future publishing", 7.4.5 and 8.1.1 release notes;
8.0.x and 8.1.0 have the old behaviour). `Topic` and `Post` use
`DraftStateMixin`, so a scheduled revision is possible from the admin, and
`wagtail_forum/signals.py` (`update_counters_on_publish`) plus the host's
`apps/forum_host/live_receivers.py` (`_live_published`) receive `published`.
Whether they would then act on content that is not yet live is not verified.
So option 1's floor is arguably `Wagtail>=8.1.1` (or `>=7.4.5,!=8.0.*,!=8.1.0`
for option 2). 7.4.5 / 8.0.2 / 8.1.1 also carry the TableBlock XSS fix.

Either way, add a test that fails when the declared floor and the real one
drift apart again (for example, an import smoke test run against the minimum
declared Wagtail).

## Technical Details

- Files: `backend/packages/wagtail_forum/pyproject.toml`,
  `backend/packages/wagtail_forum/wagtail_forum/wagtail_hooks.py`,
  `backend/packages/wagtail_forum/wagtail_forum/admin_views.py`,
  `backend/packages/wagtail_forum/wagtail_forum/api/image_management.py`.
- Related: `backend/docs/cowork/` (local, gitignored) now labels 8.x-only
  behaviour; `07-forum-integration-proposals.md` §2 notes this todo.

## Acceptance Criteria

- [ ] The declared Wagtail range in `backend/packages/wagtail_forum/pyproject.toml`
      matches the oldest Wagtail the package imports on (owner picks option 1 or 2).
- [ ] A test or CI step proves the package imports on the declared minimum Wagtail.
- [ ] `wagtail_forum/api/image_management.py` no longer imports `wagtail.images.permissions`
      on Wagtail 8.x (no `RemovedInWagtail90Warning` from the package).

## Work Log

### 2026-12-15 - Filed

- Filed from todo 736's refresh of the StreamField reference docs.

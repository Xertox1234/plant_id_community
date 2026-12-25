---
status: blocked
priority: p4
issue_id: "742"
tags: [security, dependencies, backend]
dependencies: []
triage: blocked-external
blocked_on: a Pillow release later than 13.0.0 that contains the fix for CVE-2026-137940
triaged: 2026-12-25
---

# Drop the Pillow ImageMath suppression when a fixed release ships

## Problem

Pillow 13.0.0 has a known advisory, CVE-2026-137940 (GHSA-rr9w-vmjp-9cg9), and
no release fixes it. `pip-audit` therefore warns on every pull request and
would fail the weekly security scan. The advisory is suppressed in
`.github/security-suppressions.yml` until 2027-03-25; this todo is what that
entry points at.

## Findings

- OSV, 2026-12-25: every version up to and including 13.0.0 is affected
  (`introduced: 0`, `last_affected: 13.0.0`), so an older pin does not help.
  13.0.0 is the newest release on PyPI. The advisory links a fix upstream
  (python-pillow/Pillow pull 10641), not yet in a release.
- The bug: an `ImageMath` integer divide or modulo of -2147483648 by -1 crashes
  the process.
- Our only use is `_from_16_bit` in
  `backend/packages/wagtail_events/wagtail_events/images.py`. It compares
  (`!=`), multiplies and converts; it never divides or takes a modulo.
- No other package installed in the backend's virtual environment mentions
  `ImageMath` (searched `site-packages`, 2026-12-25).

## Recommended Action

1. When the weekly scan reports that a fix has shipped (or the entry expires),
   move the Pillow pin to the fixed release in both lock files.
2. Delete the entry from `.github/security-suppressions.yml`.
3. Archive this todo in the same pull request.

If the entry expires with no fix out, repeat the search for `ImageMath` before
renewing it: the reason holds only while nothing divides or takes a modulo.

## Technical Details

- Re-assess with an UNSUPPRESSED audit, as the header of
  `.github/security-suppressions.yml` explains.
- `scripts/check_suppressions.py --recheck` fails the weekly scan when the
  entry expires, when `pip-audit` lists a fixed version, or when this todo is
  closed while the entry is still there.

## Acceptance Criteria

- [ ] Both backend lock files pin a Pillow release that `pip-audit` does not
      report for CVE-2026-137940
- [ ] `.github/security-suppressions.yml` has no entry for CVE-2026-137940

## Work Log

### 2026-12-25 - Filed

- The scan's comment on two events pull requests led here. No fixed release
  exists, so the advisory was suppressed with an expiry date.

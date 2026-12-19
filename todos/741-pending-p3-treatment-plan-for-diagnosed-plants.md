---
status: pending
priority: p3
issue_id: "741"
tags: [mobile, backend, my-plants, scan, home]
dependencies: []
---

# A dated treatment plan for a diagnosed plant

## Problem

After a scan diagnoses a plant, the app stores the plant's health status and a
one-line summary, and nothing else. The owner is not told what to do on which
day, and cannot see how far through the recovery the plant is. The Home tab
"Today" mockups (owner picked direction A on 2026-12-19) drew this as a card:
"Marble Queen, early root rot. Day 4 of 14", a four-step track (Diagnosed,
Dry out, Repot, Re-check) and a "Re-check with a photo" button. The owner
chose to ship Today without the track and to file the track as this todo.

## Findings

- 2026-12-19: `MyPlant` (`plant_community_mobile/lib/features/my_plants/models/my_plant.dart`)
  carries `health` (status, label, source, summary, updatedAt),
  `healthHistory` and `pendingRescans`. None of them holds steps, dates per
  step or a plan length.
- The Today design (`docs/superpowers/specs/2026-12-19-home-today-design.md`)
  ships a health card built from those fields. It is laid out so a step track
  can be added between the summary and the button without moving anything
  else.
- A re-check already has an entry point:
  `/camera?mode=diagnose&plant=<uuid>` (`plant_screen.dart`).
- The mockup's steps and day counts were invented for the drawing. Where real
  steps would come from is the open design question: the diagnosis provider's
  treatment text, a fixed plan per diagnosis class, or the LLM.

## Proposed Solutions

### Option 1: Server-built plan stored with the diagnosis (recommended)

- **Implementation:** when a scan ends `done` as a diagnosis and the plant is
  kept, the backend builds a plan: a short ordered list of steps, each with a
  label, a due date and a done flag, plus a re-check date. It is mirrored to
  the plant's Firestore document next to `health`. The app shows the track on
  the Home health card and on the plant screen, and lets the owner tick a
  step. A re-check scan that comes back healthy closes the plan.
- **Pros:** one source of truth; works with the existing mirror and outbox;
  reminders can reuse the care-reminder scheduler.
- **Cons:** needs a decision on where step text comes from, and a review of
  that text, because it is care advice shown as instructions.
- **Effort:** days. Backend model, migration, mirror field, one new outbox
  action, two mobile surfaces.
- **Risk:** medium. Wrong advice is worse than no advice.

### Option 2: Re-check date only

- **Implementation:** store a single "re-check on" date with the diagnosis and
  show "Re-check in 5 days" on the health card, with a reminder.
- **Pros:** small; no advice text to get wrong.
- **Cons:** no steps, so it does not deliver the "what do I do today" part.
- **Effort:** hours to a day.
- **Risk:** low.

## Recommended Action

1. Owner decides where step text comes from, and whether Option 2 should ship
   first.
2. Write a design doc under `docs/superpowers/specs/` before any code.

## Acceptance Criteria

- [ ] Owner decision on the source of step text is recorded here.
- [ ] A design doc exists and is approved.
- [ ] A kept, diagnosed plant shows its plan on the Home health card and on
      the plant screen, with the current step marked.
- [ ] A healthy re-check closes the plan.

## Work Log

- 2026-12-19: Filed from the Home "Today" redesign at the owner's request.

"""Move each user's older plants into My Plants, once. Run --dry-run first.

Prints, per user, every plant it would create (with its source), every scan
it would link, every merge into an existing plant and every garden-bed plant
it leaves hidden. Plant names go to this console only, never to the app log.
"""

from typing import Any

from apps.garden_calendar.services.my_plants_migration import (
    Candidate,
    MigrationPlan,
    apply_plan,
    plan_user,
)
from django.contrib.auth import get_user_model
from django.core.management.base import BaseCommand, CommandError
from django.db.models import Q


def _describe(candidate: Candidate) -> str:
    text = candidate.common_name
    if candidate.scientific_name:
        text += f" ({candidate.scientific_name})"
    text += f" {_origin(candidate)}"
    if candidate.had_image:
        text += " — photo not copied"
    if candidate.new_species:
        text += " — new species, AI care profile will be generated"
    return text


def _origin(candidate: Candidate) -> str:
    if candidate.doc_name:
        return f'[phone doc "{candidate.doc_name}"]'
    source = "phone" if candidate.source == "firestore" else "web UserPlant"
    return f"[from {source} {candidate.source_id}]"


class Command(BaseCommand):
    help = (
        "Move phone (Firestore identified_plants), web (UserPlant) and Garden "
        "plants into My Plants. Run with --dry-run first."
    )

    def add_arguments(self, parser: Any) -> None:
        parser.add_argument(
            "--dry-run", action="store_true", help="Print the plan, write nothing"
        )
        parser.add_argument("--user", type=int, help="Only this user id")

    def handle(self, *args: Any, **options: Any) -> None:
        User = get_user_model()
        dry_run = options["dry_run"]
        if options["user"] is not None:
            users = User.objects.filter(pk=options["user"])
            if not users.exists():
                raise CommandError(f"No user with id {options['user']}")
        else:
            users = (
                User.objects.filter(
                    (Q(firebase_uid__isnull=False) & ~Q(firebase_uid=""))
                    | Q(plants__isnull=False)
                    | Q(garden_plants__isnull=False)
                )
                .distinct()
                .order_by("pk")
            )
        if dry_run:
            self.stdout.write("DRY RUN — nothing is written.")
        new_species = 0
        for user in users.iterator():
            if not user.is_active:
                # Pending deletion: writing plants would schedule a mirror
                # rebuild racing the Firestore erase.
                self.stdout.write(f"user {user.pk}: SKIPPED — account inactive")
                continue
            plan = plan_user(user)
            if not dry_run and user.firebase_uid and not plan.firestore_read:
                # A real run without the phone plants would let web plants win
                # their duplicates and need a second run; do neither.
                self.stdout.write(
                    f"user {user.pk}: SKIPPED — Firestore plants could not be "
                    "read; rerun when Firestore is reachable"
                )
                continue
            new_species += len(plan.new_species)
            self._print_plan(user, plan)
            if dry_run:
                self.stdout.write(
                    f"  would create {len(plan.create)}, link "
                    f"{len(plan.link_scan)}, merge {len(plan.merge_skip)}, "
                    f"hide {len(plan.hidden_bed)}"
                )
                continue
            counts = apply_plan(user, plan)
            self.stdout.write(
                f"  {counts['created']} created, {counts['linked']} linked, "
                f"{counts['merged']} merged, {counts['hidden']} hidden"
            )
        verb = "will be generated" if dry_run else "queued"
        self.stdout.write(
            f"new species (AI care profile {verb}): {new_species} in total"
        )

    def _print_plan(self, user: Any, plan: MigrationPlan) -> None:
        write = self.stdout.write
        write(f"user {user.pk}:")
        if not plan.firestore_read:
            write(f"  Firestore plants were NOT read: {plan.firestore_note}")
        for candidate in plan.create:
            write(f"  create: {_describe(candidate)}")
        for candidate in plan.link_scan:
            write(f"  link scan {candidate.scan_id}: {_describe(candidate)}")
        for candidate, winner in plan.merge_skip:
            origin = f" {_origin(candidate)}" if candidate.doc_name else ""
            write(f"  merge: {candidate.common_name}{origin} → {winner}")
        for plant in plan.hidden_bed:
            write(f"  hidden (in a garden bed, not touched): {plant.common_name}")
        for note in plan.skipped:
            write(f"  skipped: {note}")

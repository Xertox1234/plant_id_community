"""Rebuild the My Plants Firestore mirror for one user or every user."""

from typing import Any

from apps.garden_calendar.services.my_plants_mirror import (
    MirrorUnavailable,
    rebuild_user_mirror,
)
from django.contrib.auth import get_user_model
from django.core.management.base import BaseCommand, CommandError


class Command(BaseCommand):
    help = "Rebuild the My Plants Firestore mirror (--user <id> or --all)."

    def add_arguments(self, parser: Any) -> None:
        parser.add_argument("--user", type=int, help="User id to rebuild")
        parser.add_argument(
            "--all",
            action="store_true",
            help="Rebuild every active user with a firebase_uid",
        )

    def handle(self, *args: Any, **options: Any) -> None:
        User = get_user_model()
        if bool(options["user"]) == bool(options["all"]):
            raise CommandError("Pass exactly one of --user <id> or --all")
        if options["all"]:
            # Inactive = pending deletion: never recreate an erased mirror.
            users = User.objects.filter(
                firebase_uid__isnull=False, is_active=True
            ).exclude(firebase_uid="")
        else:
            users = User.objects.filter(pk=options["user"])
            if not users.exists():
                raise CommandError(f"No user with id {options['user']}")
            if not users.filter(is_active=True).exists():
                raise CommandError(
                    f"User {options['user']} is inactive (deletion pending?); "
                    "not rebuilding its mirror"
                )
        for user in users.iterator():
            try:
                written, deleted = rebuild_user_mirror(user)
            except MirrorUnavailable as exc:
                raise CommandError(f"Firestore unavailable: {exc}") from exc
            self.stdout.write(f"user {user.pk}: {written} written, {deleted} deleted")

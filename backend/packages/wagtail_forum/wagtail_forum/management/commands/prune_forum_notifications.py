"""Management command: delete old in-app notifications (audit F108).

Every ``Notification`` row older than ``WAGTAILFORUM_NOTIFICATION_RETENTION_DAYS``
(default 90) is deleted, read or unread (owner decision): the bell is a
recent-activity list, and an unread row from months ago is not news. ``None``
or ``0`` turns pruning off, and the command then exits 0 without deleting, so a
cron that chains its nightly jobs with ``&&`` carries on.

Rows go in primary-key batches, each its own short delete with no outer
transaction, so a large first run never holds one long lock on the table and a
failure part-way keeps what was already pruned. Nothing references a
``Notification`` row, so a batch deletes exactly the rows it names.
"""

from __future__ import annotations

import logging
from datetime import timedelta
from typing import Any

from django.core.management.base import BaseCommand, CommandError
from django.utils import timezone

logger = logging.getLogger("wagtail_forum")

DEFAULT_BATCH_SIZE = 1000


class Command(BaseCommand):
    help = (
        "Delete in-app forum notifications older than "
        "WAGTAILFORUM_NOTIFICATION_RETENTION_DAYS, read or unread."
    )

    def add_arguments(self, parser: Any) -> None:
        parser.add_argument(
            "--dry-run",
            action="store_true",
            help="Report how many rows would be deleted and delete nothing.",
        )
        parser.add_argument(
            "--batch-size",
            type=int,
            default=DEFAULT_BATCH_SIZE,
            help=f"Rows deleted per statement (default {DEFAULT_BATCH_SIZE}).",
        )

    def _say(self, line: str) -> None:
        logger.info(line)
        self.stdout.write(line)

    def handle(self, *args: Any, **options: Any) -> None:
        from wagtail_forum.conf import get_setting
        from wagtail_forum.models import Notification

        batch_size = options["batch_size"]
        if batch_size < 1:
            raise CommandError("--batch-size must be at least 1.")
        dry_run = bool(options["dry_run"])

        days = get_setting("NOTIFICATION_RETENTION_DAYS")
        # Only a positive int is a window. Anything else is "off": a negative
        # value would put the cutoff in the future and delete every row, and
        # raising would stop the && cron chain behind this command.
        if isinstance(days, bool) or not isinstance(days, int) or days <= 0:
            self._say(
                "[PRUNE] notifications: retention is off "
                f"(WAGTAILFORUM_NOTIFICATION_RETENTION_DAYS={days!r}, not a "
                "positive whole number of days); nothing deleted"
            )
            return

        cutoff = timezone.now() - timedelta(days=days)
        old = Notification.objects.filter(created_at__lt=cutoff)

        if dry_run:
            self._say(
                f"[PRUNE] notifications: {old.count()} row(s) older than "
                f"{days} day(s) would be deleted"
            )
            return

        deleted = 0
        while True:
            pks = list(old.order_by("pk").values_list("pk", flat=True)[:batch_size])
            if not pks:
                break
            count, _ = Notification.objects.filter(pk__in=pks).delete()
            deleted += count
        self._say(
            f"[PRUNE] notifications: {deleted} row(s) older than {days} day(s) deleted"
        )

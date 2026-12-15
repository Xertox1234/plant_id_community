"""prune_forum_notifications (audit F108, owner decision): in-app
notifications older than WAGTAILFORUM_NOTIFICATION_RETENTION_DAYS (90) are
deleted, read or unread, and the cron chain survives retention being off."""

from datetime import timedelta
from io import StringIO

import pytest
from django.contrib.auth import get_user_model
from django.core.management import call_command
from django.test import override_settings
from django.utils import timezone
from wagtail_forum.models import Notification, NotificationVerb

User = get_user_model()
pytestmark = pytest.mark.django_db


def _notification(recipient, *, days_ago, read=False):
    # post=None: the (recipient, verb, post) constraint never matches NULLs,
    # so any number of rows can share a recipient and verb.
    row = Notification.objects.create(recipient=recipient, verb=NotificationVerb.REPLY)
    created = timezone.now() - timedelta(days=days_ago)
    # created_at is auto_now_add, so it is backdated with an UPDATE.
    Notification.objects.filter(pk=row.pk).update(
        created_at=created, read_at=created if read else None
    )
    return row.pk


def _prune(*args):
    out = StringIO()
    call_command("prune_forum_notifications", *args, stdout=out)
    return out.getvalue()


@pytest.fixture
def member():
    return User.objects.create_user(username="bell-owner")


def _left():
    return set(Notification.objects.values_list("pk", flat=True))


def test_old_rows_go_read_or_unread_and_recent_rows_stay(member):
    old_unread = _notification(member, days_ago=91)
    old_read = _notification(member, days_ago=200, read=True)
    recent_unread = _notification(member, days_ago=89)
    recent_read = _notification(member, days_ago=1, read=True)

    out = _prune()

    assert _left() == {recent_unread, recent_read}
    assert old_unread not in _left() and old_read not in _left()
    assert "[PRUNE] notifications: 2 row(s) older than 90 day(s) deleted" in out


def test_dry_run_deletes_nothing(member):
    old = _notification(member, days_ago=120)
    recent = _notification(member, days_ago=3)

    out = _prune("--dry-run")

    assert _left() == {old, recent}
    assert "1 row(s) older than 90 day(s) would be deleted" in out


@pytest.mark.parametrize("off", [None, 0, -1, -90, "30", 7.5, True])
def test_retention_off_deletes_nothing_and_exits_cleanly(member, off):
    old = _notification(member, days_ago=400)

    with override_settings(WAGTAILFORUM_NOTIFICATION_RETENTION_DAYS=off):
        out = _prune()  # raising here would stop the && cron chain

    assert _left() == {old}
    assert "retention is off" in out


def test_the_setting_sets_the_window(member):
    eleven = _notification(member, days_ago=11)
    nine = _notification(member, days_ago=9)

    with override_settings(WAGTAILFORUM_NOTIFICATION_RETENTION_DAYS=10):
        _prune()

    assert _left() == {nine}
    assert eleven not in _left()


def test_a_small_batch_size_still_deletes_every_old_row(member):
    other = User.objects.create_user(username="other-bell")
    old = {_notification(u, days_ago=100) for u in (member, other) for _ in range(3)}
    recent = _notification(member, days_ago=5)
    assert old <= _left()

    out = _prune("--batch-size", "2")

    assert _left() == {recent}
    assert "6 row(s)" in out


def test_batch_size_below_one_is_refused(member):
    from django.core.management.base import CommandError

    _notification(member, days_ago=100)
    with pytest.raises(CommandError):
        _prune("--batch-size", "0")
    assert Notification.objects.count() == 1

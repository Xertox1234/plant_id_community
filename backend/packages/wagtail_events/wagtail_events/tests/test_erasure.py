"""Erasing a leaving member's events, and the ones held for a report."""

import logging
import sys
from datetime import timedelta
from traceback import walk_tb
from unittest.mock import patch

import pytest
from django.contrib.auth import get_user_model
from django.db import connection
from django.test.utils import CaptureQueriesContext
from django.utils import timezone
from rest_framework.test import APIClient
from wagtail.images import get_image_model
from wagtail.log_actions import log
from wagtail.models import Collection, ModelLogEntry
from wagtail_events import erasure
from wagtail_events.erasure import erase_user_events, release_held_events
from wagtail_events.images import replace_cover
from wagtail_events.models import Attendance, Event, EventDate, EventReport
from wagtail_events.services import (
    cancel_date,
    cancel_event,
    dismiss_report,
    remove_event,
)
from wagtail_events.signals import ChangeKind
from wagtail_events.tests import image_files
from wagtail_events.tests.api.conftest import url
from wagtail_events.tests.conftest import SATURDAYS
from wagtail_events.tests.factories import make_attendance, make_event

Image = get_image_model()
DAY = timedelta(days=1)


@pytest.fixture(autouse=True)
def files(settings, tmp_path):
    settings.MEDIA_ROOT = str(tmp_path)
    settings.CACHES = {
        **settings.CACHES,
        "renditions": {"BACKEND": "django.core.cache.backends.dummy.DummyCache"},
    }


def in_30_days():
    return timezone.now() + 30 * DAY


def report(event, reporter, **fields):
    return EventReport.objects.create(
        event=event, reporter=reporter, reason=EventReport.UNSAFE, **fields
    )


def cover_of(event, uploader):
    replace_cover(event, image_files.jpeg(), uploader)
    event.refresh_from_db()
    return event.cover


@pytest.fixture
def held(single, host, attendee):
    """``single``, reported and held for 30 days."""
    report(single, attendee)
    erase_user_events(host, hold_until=in_30_days())
    single.refresh_from_db()
    return single


# --- Erasing -------------------------------------------------------------------


def test_one_signal_per_event_tells_the_dates_still_to_come(
    weekly_saturday, host, attendee, clock, sent
):
    single = make_event(host)
    dates = list(weekly_saturday.dates.order_by("starts_at"))
    for row in dates:
        make_attendance(row, attendee)
    cancel_date(dates[3], actor=host)
    sent.clear()
    clock.move_to("2027-05-08 16:00:00")  # The second date is under way.

    erase_user_events(host, hold_until=in_30_days())

    # ``single`` took place on 1 May.
    [change] = sent
    assert change.event_id == weekly_saturday.pk
    assert (change.host_id, change.actor_id) == (host.pk, None)
    assert [row.date_id for row in change.dates] == [
        dates[1].pk,
        dates[2].pk,
        dates[4].pk,
    ]
    assert {row.kind for row in change.dates} == {ChangeKind.CANCELLED}
    assert {row.attending_user_ids for row in change.dates} == {(attendee.pk,)}
    assert not Event.objects.filter(pk__in=[single.pk, weekly_saturday.pk]).exists()


def test_past_events_are_deleted_without_a_notice(single, host, attendee, clock, sent):
    make_attendance(single.dates.get(), attendee)
    clock.move_to("2027-05-02 12:00:00")

    erase_user_events(host, hold_until=in_30_days())

    assert sent == []
    assert not Event.objects.exists()
    assert not EventDate.objects.exists()
    assert not Attendance.objects.exists()


@pytest.mark.parametrize("stop", [cancel_event, remove_event])
def test_an_event_already_off_is_deleted_without_a_notice(
    single, host, attendee, sent, stop
):
    make_attendance(single.dates.get(), attendee)
    stop(single, actor=None)
    sent.clear()

    erase_user_events(host, hold_until=in_30_days())

    assert sent == []
    assert not Event.objects.exists()


def test_only_the_members_own_events_go(single, host, attendee, sent):
    theirs = make_event(attendee)
    own_reply = make_attendance(theirs.dates.get(), attendee)

    erase_user_events(host, hold_until=in_30_days())

    assert list(Event.objects.all()) == [theirs]
    assert Event.objects.get().status == Event.LIVE
    assert list(Attendance.objects.all()) == [own_reply]
    assert [change.event_id for change in sent] == [single.pk]


def test_own_attendance_elsewhere_is_deleted(single, host, attendee, sent):
    kept = make_attendance(single.dates.get(), host)
    make_attendance(single.dates.get(), attendee)
    declined = make_event(host)
    make_attendance(declined.dates.get(), attendee, "not_attending")

    erase_user_events(attendee, hold_until=in_30_days())

    assert list(Attendance.objects.all()) == [kept]
    assert Event.objects.count() == 2
    assert sent == []


def test_a_receiver_that_fails_leaves_everything(single, host, attendee):
    make_attendance(single.dates.get(), attendee)
    with patch("wagtail_events.services.event_changed.send", side_effect=RuntimeError):
        with pytest.raises(RuntimeError):
            erase_user_events(host, hold_until=None)

    single.refresh_from_db()
    assert single.status == Event.LIVE
    assert Attendance.objects.count() == 1


def test_the_cover_goes_unless_something_else_uses_it(single, host, attendee):
    gone = cover_of(single, host)
    other = make_event(host)
    shared = cover_of(other, host)
    theirs = make_event(attendee, cover=shared)

    erase_user_events(host, hold_until=in_30_days())

    assert not Image.objects.filter(pk=gone.pk).exists()
    assert Image.objects.filter(pk=shared.pk).exists()
    theirs.refresh_from_db()
    assert theirs.cover == shared


def test_a_cover_two_of_their_events_share_goes_with_the_last(single, host):
    make_event(host, cover=cover_of(single, host))

    erase_user_events(host, hold_until=in_30_days())

    assert not Image.objects.exists()


def test_the_log_entries_with_its_title_go_too(single, host, attendee):
    theirs = make_event(attendee)
    for event in (single, theirs):
        log(instance=event, action="wagtail.edit")

    erase_user_events(host, hold_until=in_30_days())

    assert [entry.object_id for entry in ModelLogEntry.objects.all()] == [
        str(theirs.pk)
    ]


def test_a_member_with_no_events_costs_little(attendee):
    with CaptureQueriesContext(connection) as queries:
        erase_user_events(attendee, hold_until=in_30_days())

    # A savepoint and its release, the events and the replies.
    assert len(queries) == 4


# --- Holding -------------------------------------------------------------------


def test_reported_event_is_hidden_and_held_with_its_cover(single, host, attendee, sent):
    cover = cover_of(single, host)
    make_attendance(single.dates.get(), attendee)
    open_report = report(single, attendee)
    until = in_30_days()

    erase_user_events(host, hold_until=until)

    single.refresh_from_db()
    assert (single.status, single.erase_after) == (Event.REMOVED, until)
    assert single.cover == cover
    cover.refresh_from_db()
    assert cover.uploaded_by_user is None
    open_report.refresh_from_db()
    assert open_report.status == EventReport.OPEN
    assert single.dates.get().cancelled_at is not None
    assert not Attendance.objects.exists()
    # They are told, as for an event that is erased.
    [change] = sent
    assert change.dates[0].kind == ChangeKind.CANCELLED
    assert change.dates[0].attending_user_ids == (attendee.pk,)


def test_a_reported_event_that_was_cancelled_is_held_without_a_notice(
    single, host, attendee, sent
):
    report(single, attendee)
    cancel_event(single, actor=host)
    sent.clear()

    erase_user_events(host, hold_until=in_30_days())

    single.refresh_from_db()
    assert single.status == Event.REMOVED
    assert single.erase_after is not None
    assert sent == []


def test_a_resolved_report_does_not_hold_an_event(single, host, attendee):
    report(single, attendee, status=EventReport.DISMISSED)

    erase_user_events(host, hold_until=in_30_days())

    assert not Event.objects.exists()


def test_with_no_hold_a_reported_event_is_deleted(single, host, attendee, sent):
    cover_of(single, host)
    make_attendance(single.dates.get(), attendee)
    report(single, attendee)

    erase_user_events(host, hold_until=None)

    assert len(sent) == 1
    assert not Event.objects.exists()
    assert not EventReport.objects.exists()
    assert not Image.objects.exists()


def test_erasing_again_neither_extends_a_hold_nor_tells_anyone(held, host, clock, sent):
    until = held.erase_after
    clock.tick(DAY)

    erase_user_events(host, hold_until=in_30_days())

    held.refresh_from_db()
    assert held.erase_after == until
    assert sent == []


def test_a_held_event_is_on_no_public_route(held, staff, settings):
    settings.ROOT_URLCONF = "wagtail_events.tests.urls"
    date_uuid = held.dates.get().uuid
    for viewer in (None, staff):
        client = APIClient()
        if viewer is not None:
            client.force_authenticate(viewer)
        for when in ("", "&when=past"):
            for query in (f"?event={held.slug}{when}", f"?{when}"):
                page = client.get(url("event-list") + query)
                assert page.status_code == 200
                assert page.json()["results"] == []
        assert client.get(url("event-options")).json()["cities"] == []
        assert client.get(url("event-detail", held.slug)).status_code == 404
        assert client.get(url("event-calendar", held.slug)).status_code == 404
        attendees = client.get(url("event-date-attendees", held.slug, date_uuid))
        assert attendees.status_code == (404 if viewer else 401)


# --- Releasing -----------------------------------------------------------------


def test_a_held_event_waits_for_its_report(held, clock):
    clock.tick(29 * DAY)

    assert release_held_events(timezone.now()) == 0
    assert Event.objects.filter(pk=held.pk).exists()


def test_held_event_erased_when_report_dismissed(single, host, attendee, sent):
    cover_of(single, host)
    first = report(single, attendee)
    second = report(single, get_user_model().objects.create_user(username="other"))
    erase_user_events(host, hold_until=in_30_days())
    sent.clear()

    dismiss_report(first, actor=None)
    assert release_held_events(timezone.now()) == 0
    dismiss_report(second, actor=None)
    log(instance=single, action="wagtail_events.dismiss")

    assert release_held_events(timezone.now()) == 1
    assert not Event.objects.exists()
    assert not Image.objects.exists()
    assert not ModelLogEntry.objects.exists()
    assert sent == []


def test_held_event_erased_when_removed_by_staff(held, sent, staff):
    remove_event(held, actor=staff)

    resolved = EventReport.objects.get()
    assert (resolved.status, resolved.resolved_by) == (EventReport.REMOVED, staff)
    assert release_held_events(timezone.now()) == 1
    assert not Event.objects.exists()
    assert sent == []


def test_held_event_erased_when_time_is_up(held, clock):
    clock.tick(30 * DAY)

    assert release_held_events(timezone.now()) == 1
    assert not Event.objects.exists()
    assert not EventReport.objects.exists()


def move_out_of_the_cover_collection(image):
    image.collection = Collection.get_first_root_node().add_child(name="Evidence")
    image.save(update_fields=["collection"])


@pytest.mark.parametrize("removed_first", [False, True])
def test_a_former_cover_goes_wherever_staff_moved_it(
    single,
    host,
    attendee,
    clock,
    staff,
    removed_first,
    django_capture_on_commit_callbacks,
):
    """Holding it cleared its uploader, so nothing else would ever find it."""
    cover = cover_of(single, host)
    storage, name = cover.file.storage, cover.file.name
    report(single, attendee)
    erase_user_events(host, hold_until=in_30_days())
    cover.refresh_from_db()
    move_out_of_the_cover_collection(cover)
    assert storage.exists(name)
    clock.tick(30 * DAY)

    with django_capture_on_commit_callbacks(execute=True):
        if removed_first:
            remove_event(single, actor=staff)
        assert release_held_events(timezone.now()) == 1

    assert not Image.objects.exists()
    assert not storage.exists(name)


def test_a_former_cover_in_use_elsewhere_stays_wherever_it_is(
    single, host, attendee, clock
):
    cover = cover_of(single, host)
    theirs = make_event(attendee, cover=cover)
    report(single, attendee)
    erase_user_events(host, hold_until=in_30_days())
    cover.refresh_from_db()
    move_out_of_the_cover_collection(cover)
    clock.tick(30 * DAY)

    assert release_held_events(timezone.now()) == 1

    theirs.refresh_from_db()
    assert theirs.cover == cover


def test_dry_run_deletes_nothing(held, clock):
    clock.tick(30 * DAY)

    assert release_held_events(timezone.now(), dry_run=True) == 1
    assert Event.objects.filter(pk=held.pk).exists()


def test_release_leaves_events_that_are_not_held(single, host, attendee, clock):
    removed = make_event(attendee)
    remove_event(removed, actor=None)
    make_event(None, rule=SATURDAYS)
    clock.tick(365 * DAY)

    assert release_held_events(timezone.now()) == 0
    assert Event.objects.count() == 3


def test_a_release_checks_each_event_again_under_its_lock(held, clock, monkeypatch):
    """Another run, or a hold set later, may have come between."""
    clock.tick(30 * DAY)
    real_lock = erasure.Event.objects.select_for_update

    def changed_first(*args, **kwargs):
        Event.objects.filter(pk=held.pk).update(erase_after=in_30_days())
        return real_lock(*args, **kwargs)

    monkeypatch.setattr(erasure.Event.objects, "select_for_update", changed_first)

    assert release_held_events(timezone.now()) == 0
    assert Event.objects.filter(pk=held.pk).exists()


def two_held_events(host, attendee):
    events = [make_event(host), make_event(host)]
    for event in events:
        report(event, attendee)
    erase_user_events(host, hold_until=in_30_days())
    return events


def failing_for(bad, error):
    real_delete = Event.delete

    def delete(self, *args, **kwargs):
        if self.pk == bad.pk:
            raise error
        return real_delete(self, *args, **kwargs)

    return patch.object(Event, "delete", delete)


def test_one_failing_erase_does_not_stop_the_rest(clock, host, attendee, caplog):
    bad, _ = two_held_events(host, attendee)
    log(instance=bad, action="wagtail.edit")
    clock.tick(30 * DAY)

    with (
        failing_for(bad, OSError("a private path")),
        caplog.at_level(logging.ERROR, logger="wagtail_events"),
    ):
        assert release_held_events(timezone.now()) == 1

    # Whole: its log entry had been deleted before the failure.
    assert list(Event.objects.all()) == [bad]
    assert ModelLogEntry.objects.count() == 1
    assert "OSError" in caplog.text
    assert "a private path" not in caplog.text


def package_locals(frames):
    """What an error tracker would read from this module's frames."""
    return [
        repr(value)
        for frame in frames
        if frame.f_code.co_filename == erasure.__file__
        for value in frame.f_locals.values()
    ]


class FrameReader(logging.Handler):
    """Reads the frames that lead to a logging call, as Sentry does."""

    def __init__(self):
        super().__init__(logging.ERROR)
        self.seen = []

    def emit(self, record):
        frame, frames = sys._getframe(), []
        while frame is not None:
            frames.append(frame)
            frame = frame.f_back
        self.seen += package_locals(frames)


def test_a_failure_is_logged_from_a_frame_without_the_event(clock, host, attendee):
    bad, _ = two_held_events(host, attendee)
    clock.tick(30 * DAY)
    reader = FrameReader()
    logging.getLogger("wagtail_events").addHandler(reader)
    try:
        with failing_for(bad, OSError(f"cannot delete {bad.title}")):
            release_held_events(timezone.now())
    finally:
        logging.getLogger("wagtail_events").removeHandler(reader)

    assert str(bad.pk) in reader.seen
    assert not [text for text in reader.seen if bad.title in text]


def test_a_workers_time_limit_stops_the_release(clock, host, attendee):
    class SoftTimeLimitExceeded(Exception):
        """Billiard's, by name: the package does not import Celery."""

    bad, _ = two_held_events(host, attendee)
    clock.tick(30 * DAY)

    with failing_for(bad, SoftTimeLimitExceeded()):
        with pytest.raises(SoftTimeLimitExceeded):
            release_held_events(timezone.now())

    assert Event.objects.count() == 2


def test_a_workers_time_limit_carries_no_frame_with_the_event(clock, host, attendee):
    """The worker reports it to an error tracker, with its traceback."""

    class SoftTimeLimitExceeded(Exception):
        pass

    bad, _ = two_held_events(host, attendee)
    clock.tick(30 * DAY)

    with failing_for(bad, SoftTimeLimitExceeded()):
        with pytest.raises(SoftTimeLimitExceeded) as stopped:
            release_held_events(timezone.now())

    seen = package_locals(frame for frame, _ in walk_tb(stopped.tb))
    assert str(bad.pk) in seen
    assert not [text for text in seen if bad.title in text]

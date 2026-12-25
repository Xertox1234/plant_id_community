"""Event notices from the edit to the phone, the browser and the inbox. The
fakes are the providers: the FCM client, the web push call and the mail
outbox."""

import json
import logging
from dataclasses import replace
from datetime import date, datetime, time, timedelta
from datetime import timezone as dt_timezone
from types import SimpleNamespace
from unittest.mock import patch
from zoneinfo import ZoneInfo

import pytest
import requests
from apps.core import delivery
from apps.core.fcm import FCM_CREDENTIALS_STOP_FAILURES
from apps.core.models import DeliveryIntent, PushDevice
from apps.events_host import tasks
from apps.forum_host import pacing
from apps.users.models import PushSubscription
from celery.exceptions import Retry, SoftTimeLimitExceeded
from django.core import mail
from django.db import OperationalError, connection, transaction
from django.test.utils import CaptureQueriesContext
from django.utils import timezone
from firebase_admin import exceptions as fb_exceptions
from firebase_admin import messaging
from freezegun import freeze_time
from pywebpush import WebPushException
from wagtail_events.models import Attendance, Event, EventDate
from wagtail_events.recurrence import RepeatRule
from wagtail_events.services import (
    cancel_date,
    cancel_event,
    remove_event,
    restore_date,
    restore_event,
    update_date,
    update_event,
)
from wagtail_events.signals import event_changed
from wagtail_events.tests.factories import event_data, make_attendance, make_event
from wagtail_forum.models import ForumProfile

# "MDT" or "CST", as the installed time zone data has it: Alberta's clocks stopped
# changing in 2026.
ZONE = datetime(2027, 5, 1, tzinfo=ZoneInfo("America/Edmonton")).tzname()

pytestmark = [
    pytest.mark.django_db,
    # Optional email goes only to a verified address.
    pytest.mark.usefixtures("verified_accounts"),
]

Kind = DeliveryIntent.Kind
Status = DeliveryIntent.Status
SITE = "https://example.com"
TITLE = "Spring plant market"


class FakeFcm:
    """The Firebase messaging module, but ``send`` records."""

    Message = messaging.Message
    Notification = messaging.Notification
    AndroidConfig = messaging.AndroidConfig
    APNSConfig = messaging.APNSConfig

    def __init__(self):
        self.sent = []
        self.tried = []
        self.errors = {}  # token -> the errors its next sends raise

    def fail(self, token, *errors):
        self.errors[token] = list(errors)

    def send(self, message):
        self.tried.append(message.token)
        if self.errors.get(message.token):
            raise self.errors[message.token].pop(0)
        self.sent.append(message)
        return "projects/x/messages/1"

    @property
    def tokens(self):
        return [message.token for message in self.sent]


def unavailable():
    return fb_exceptions.UnavailableError("try later")


@pytest.fixture
def fcm():
    fake = FakeFcm()
    with patch(
        "apps.core.firebase_config.is_firebase_available", return_value=True
    ), patch("apps.core.firebase_config.get_fcm_client", return_value=fake):
        yield fake


@pytest.fixture(autouse=True)
def web(settings):
    """The browser push service, on. Yields the calls it got."""
    settings.VAPID_PUBLIC_KEY = "BPub"
    settings.VAPID_PRIVATE_KEY = "priv"  # pragma: allowlist secret
    settings.VAPID_CLAIMS_EMAIL = "ops@example.com"
    settings.SITE_URL = SITE
    settings.WAGTAILEVENTS_EVENT_URL_TEMPLATE = f"{SITE}/events/{{slug}}"
    with patch("apps.users.services.webpush") as webpush:
        yield webpush


@pytest.fixture
def member(make_user):
    def build(name="fern", *, phones=(), browser=False, quiet=False, **fields):
        user = make_user(name, email=f"{name}@example.com", **fields)
        for token in phones:
            PushDevice.objects.create(user=user, token=token)
        if browser:
            PushSubscription.objects.create(
                user=user,
                endpoint=f"https://push.example.com/{name}",
                p256dh_key="p256dh",
                auth_key="auth",  # pragma: allowlist secret
            )
        if quiet:
            # It is 06:00 in Edmonton: quiet for another hour.
            profile = ForumProfile.for_user(user)
            profile.quiet_hours_enabled = True
            profile.quiet_hours_start = time(22)
            profile.quiet_hours_end = time(7)
            profile.time_zone = "America/Edmonton"
            profile.save()
        return user

    return build


RELEASE = datetime(2027, 4, 20, 13, tzinfo=dt_timezone.utc)


@pytest.fixture
def market(make_user):
    def build(*people, start="2027-05-01T09:00", **fields):
        event = make_event(make_user("host"), start=start, **fields)
        for user in people:
            make_attendance(event.dates.get(), user)
        return event

    return build


@pytest.fixture
def commit(django_capture_on_commit_callbacks):
    def run(write, *args, **kwargs):
        with django_capture_on_commit_callbacks(execute=True):
            return write(*args, actor=None, **kwargs)

    return run


def weekly(host, user):
    """Saturdays 1 to 22 May, ``user`` attending them all."""
    event = make_event(host, rule=RepeatRule(1, (5,), date(2027, 5, 22)))
    dates = list(event.dates.order_by("starts_at"))
    for event_date in dates:
        make_attendance(event_date, user)
    return event, dates


def later(event, hours=1):
    data = event_data(event)
    return event_data(
        event,
        start=data.start + timedelta(hours=hours),
        end=data.end + timedelta(hours=hours),
    )


def row(kind, user=None):
    rows = DeliveryIntent.objects.filter(kind=kind)
    return rows.get(recipient=user) if user else rows.get()


def outcome(kind, user=None):
    found = row(kind, user)
    return found.status, found.last_error


def redrive():
    """What reconciliation does with the rows that are due."""
    due = DeliveryIntent.objects.filter(
        status=Status.PENDING, next_attempt_at__lte=timezone.now()
    )
    tasks.redrive_event_deliveries(list(due))


# --- what is sent ---------------------------------------------------------------


def test_a_cancellation_reaches_phone_browser_and_inbox(
    fcm, web, member, market, commit
):
    fern = member(phones=["phone"], browser=True)
    event = market(fern)
    commit(cancel_event, event)

    [push] = fcm.sent
    key = f"event-notice-{row(Kind.EVENT_PUSH).subject_key}"
    assert push.data == {
        "type": "event_notice",
        "event_slug": event.slug,
        "event_date": str(event.dates.get().uuid),
        "kind": "cancelled",
    }
    assert push.notification.title == f"Cancelled: {TITLE}"
    assert push.notification.body == "Sat, May 1, 9:00 AM is cancelled."
    assert push.android.collapse_key == key
    assert push.apns.headers == {"apns-collapse-id": key}

    shown = json.loads(web.call_args.kwargs["data"])
    assert (shown["title"], shown["body"]) == (
        f"Cancelled: {TITLE}",
        "Sat, May 1, 9:00 AM is cancelled.",
    )
    path = f"/events/{event.slug}?date={event.dates.get().uuid}"
    assert shown["data"]["url"] == path
    assert shown["tag"] == key
    assert PushSubscription.objects.get().last_used is not None

    [message] = mail.outbox
    assert message.subject == f"Cancelled: {TITLE}"
    assert message.to == [fern.email]
    html = message.alternatives[0][0]
    for text in (message.body, html):
        assert "Sat, May 1, 9:00 AM is cancelled." in text
        assert f"{SITE}{path}" in text
        assert "/unsubscribe" in text
    assert "List-Unsubscribe" in message.extra_headers
    for kind in (Kind.EVENT_PUSH, Kind.EVENT_WEB_PUSH, Kind.EVENT_EMAIL):
        assert outcome(kind) == (Status.SENT, "")


def test_the_title_is_escaped_in_the_email_only(fcm, member, market, commit):
    event = market(member(phones=["phone"]))
    Event.objects.update(title="Ferns <b>&</b>\nmoss")
    event.refresh_from_db()
    commit(cancel_event, event)
    assert fcm.sent[0].notification.title == "Cancelled: Ferns <b>&</b> moss"
    [message] = mail.outbox
    assert message.subject == "Cancelled: Ferns <b>&</b> moss"
    html = message.alternatives[0][0]
    assert "Ferns &lt;b&gt;&amp;&lt;/b&gt; moss" in html
    assert "<b>&</b>" not in html


def test_two_cancelled_dates_of_a_series_are_two_notifications(
    fcm, web, member, make_user, commit
):
    """The second must not replace the first on the phone or in the browser."""
    fern = member(phones=["phone"], browser=True)
    first, second = weekly(make_user("host"), fern)[1][:2]
    commit(cancel_date, first)
    commit(cancel_date, second)
    keys = [message.android.collapse_key for message in fcm.sent]
    tags = [json.loads(c.kwargs["data"])["tag"] for c in web.call_args_list]
    assert len(set(keys)) == 2
    assert tags == keys
    assert all(len(key.encode()) <= 64 for key in keys)  # the APNs limit


def test_browser_push_reaches_a_member_with_no_phone(fcm, web, member, market, commit):
    fern = member(browser=True)
    commit(cancel_event, market(fern))
    web.assert_called_once()
    assert outcome(Kind.EVENT_WEB_PUSH) == (Status.SENT, "")
    assert outcome(Kind.EVENT_PUSH) == (Status.SUPPRESSED, "no_destination")


def test_no_phone_and_no_browser_is_suppressed_not_failed(fcm, member, market, commit):
    commit(cancel_event, market(member()))
    for kind in (Kind.EVENT_PUSH, Kind.EVENT_WEB_PUSH):
        assert outcome(kind) == (Status.SUPPRESSED, "no_destination")
    assert fcm.tried == []


def test_push_disabled_marks_rows_suppressed(settings, member, market, commit, caplog):
    settings.VAPID_PRIVATE_KEY = ""
    fern = member(phones=["phone"], browser=True)
    with patch("apps.core.firebase_config.is_firebase_available", return_value=False):
        commit(cancel_event, market(fern))
    for kind in (Kind.EVENT_PUSH, Kind.EVENT_WEB_PUSH):
        assert outcome(kind) == (Status.SUPPRESSED, "channel_off")
    assert not [r for r in caplog.records if r.levelno >= logging.ERROR]


# --- what is linked -------------------------------------------------------------


def urls(web):
    """The page each browser push opens."""
    return [json.loads(c.kwargs["data"])["data"]["url"] for c in web.call_args_list]


def email_link(message):
    """The event link of the plain text part, or None."""
    marker = "View the event: "
    lines = message.body.splitlines()
    return next((x.removeprefix(marker) for x in lines if marker in x), None)


def test_a_notice_about_one_cancelled_date_opens_that_date(
    fcm, web, member, make_user, commit
):
    fern = member(phones=["phone"], browser=True)
    event, dates = weekly(make_user("host"), fern)
    commit(cancel_date, dates[2])
    path = f"/events/{event.slug}?date={dates[2].uuid}"
    assert fcm.sent[0].data["event_date"] == str(dates[2].uuid)
    assert urls(web) == [path]
    assert email_link(mail.outbox[0]) == f"{SITE}{path}"


def test_each_member_of_a_batch_gets_their_own_link(
    fcm, web, member, make_user, commit
):
    """A notice that counts several dates opens the event, not one of them."""
    fern = member(phones=["one"], browser=True)
    moss = member("moss", phones=["two"], browser=True)
    event, dates = weekly(make_user("host"), fern)
    make_attendance(dates[1], moss)
    commit(cancel_event, event)
    plain = f"/events/{event.slug}"
    dated = f"{plain}?date={dates[1].uuid}"
    several, one = sorted(fcm.sent, key=lambda message: message.token)
    assert "event_date" not in several.data
    assert one.data["event_date"] == str(dates[1].uuid)
    assert sorted(urls(web)) == [plain, dated]
    assert {m.to[0]: email_link(m) for m in mail.outbox} == {
        fern.email: f"{SITE}{plain}",
        moss.email: f"{SITE}{dated}",
    }


def test_a_date_deleted_before_the_send_opens_the_event(
    fcm, web, member, make_user, django_capture_on_commit_callbacks
):
    fern = member(phones=["phone"], browser=True)
    event, dates = weekly(make_user("host"), fern)
    with django_capture_on_commit_callbacks(execute=True):
        cancel_date(dates[2], actor=None)
        event.dates.filter(pk=dates[2].pk).delete()
    assert "event_date" not in fcm.sent[0].data
    assert urls(web) == [f"/events/{event.slug}"]
    assert email_link(mail.outbox[0]) == f"{SITE}/events/{event.slug}"


def test_a_date_of_another_event_is_not_linked(fcm, member, market, commit):
    """The id alone is not trusted: the date must be of the notice's event."""
    other = make_event(None, title="Seed swap").dates.get()
    with patch.object(tasks.send_event_push_batch, "delay") as delay:
        commit(cancel_event, market(member(phones=["phone"])))
    push = row(Kind.EVENT_PUSH)
    push.payload["date_ids"] = [other.pk]
    push.save()
    tasks.send_event_push_batch(*delay.call_args.args)
    assert "event_date" not in fcm.sent[0].data


def test_the_date_joins_an_address_with_a_query_and_a_fragment(
    settings, member, market, commit
):
    settings.WAGTAILEVENTS_EVENT_URL_TEMPLATE = f"{SITE}/?e={{slug}}#when"
    event = market(member())
    commit(cancel_event, event)
    want = f"{SITE}/?e={event.slug}&date={event.dates.get().uuid}#when"
    assert email_link(mail.outbox[0]) == want


@pytest.mark.parametrize("task", tasks.BATCH_TASKS.values())
def test_the_dates_of_a_batch_are_one_query(task, fcm, member, make_user, commit):
    host = make_user("host")
    people = [member(f"p{n}", phones=[f"p{n}"], browser=True) for n in range(4)]
    event, dates = weekly(host, people[0])
    for user, event_date in zip(people[1:], dates, strict=False):
        make_attendance(event_date, user)
    with patch.object(task, "delay") as delay:
        commit(cancel_event, event)
    with CaptureQueriesContext(connection) as queries:
        task(*delay.call_args.args)
    table = f'FROM "{EventDate._meta.db_table}"'
    assert sum(table in query["sql"] for query in queries) == 1


@pytest.mark.parametrize("task", tasks.BATCH_TASKS.values())
def test_the_date_is_looked_up_before_the_rows_are_claimed(
    task, fcm, member, market, commit
):
    """So a database error in it retries the task with nothing claimed."""
    fern = member(phones=["phone"], browser=True)
    with patch.object(task, "delay") as delay:
        commit(cancel_event, market(fern))
    with patch.object(tasks, "_date_uuids", side_effect=OperationalError), patch(
        "apps.core.delivery.claim_batch"
    ) as claim_batch, pytest.raises(OperationalError):
        task(*delay.call_args.args)
    claim_batch.assert_not_called()


def test_email_for_a_deleted_event_has_no_link(
    fcm, member, market, django_capture_on_commit_callbacks
):
    fern = member(phones=["phone"])
    event = market(fern)
    slug = event.slug
    with django_capture_on_commit_callbacks(execute=True):
        cancel_event(event, actor=None)
        Event.objects.all().delete()
    [message] = mail.outbox
    text = message.body + message.alternatives[0][0]
    assert "/events/" not in text and "date=" not in text
    # The push still opens the event: the app has its own not-found page.
    assert fcm.sent[0].data["event_slug"] == slug


def test_email_for_a_removed_event_has_no_link(member, market, commit):
    commit(remove_event, market(member()))
    [message] = mail.outbox
    assert "won't take place" in message.body
    text = message.body + message.alternatives[0][0]
    assert "/events/" not in text and "date=" not in text


def test_notice_sends_after_the_event_is_deleted(
    fcm, web, member, market, django_capture_on_commit_callbacks
):
    fern = member(phones=["phone"], browser=True)
    event = market(fern)
    with django_capture_on_commit_callbacks(execute=True):
        cancel_event(event, actor=None)
        Event.objects.all().delete()
    assert fcm.sent[0].notification.body == "Sat, May 1, 9:00 AM is cancelled."
    web.assert_called_once()
    assert len(mail.outbox) == 1


# --- preferences ----------------------------------------------------------------


def test_forum_mute_does_not_silence_event_notices(fcm, web, member, market, commit):
    fern = member(phones=["phone"], browser=True, forum_notifications=False)
    commit(cancel_event, market(fern))
    assert (fcm.tokens, web.call_count, len(mail.outbox)) == (["phone"], 1, 1)


@pytest.mark.parametrize("push, email", [(True, False), (False, True)])
def test_push_off_and_email_off_are_separate(
    push, email, fcm, web, member, market, commit
):
    fern = member(
        phones=["phone"],
        browser=True,
        event_push_notifications=push,
        event_email_notifications=email,
    )
    commit(cancel_event, market(fern))
    assert (len(fcm.sent), web.call_count, len(mail.outbox)) == (push, push, email)
    for kind, on in (
        (Kind.EVENT_PUSH, push),
        (Kind.EVENT_WEB_PUSH, push),
        (Kind.EVENT_EMAIL, email),
    ):
        want = (Status.SENT, "") if on else (Status.SUPPRESSED, "preference_off")
        assert outcome(kind) == want


def test_an_account_closed_before_the_send_hears_nothing(
    fcm, web, member, market, django_capture_on_commit_callbacks
):
    fern = member(phones=["phone"], browser=True)
    with django_capture_on_commit_callbacks(execute=True):
        cancel_event(market(fern), actor=None)
        type(fern).objects.filter(pk=fern.pk).update(is_active=False)
    assert (fcm.tried, web.call_count, mail.outbox) == ([], 0, [])
    for kind in (Kind.EVENT_PUSH, Kind.EVENT_WEB_PUSH, Kind.EVENT_EMAIL):
        assert outcome(kind) == (Status.SUPPRESSED, "recipient_inactive")


# --- quiet hours ----------------------------------------------------------------


def test_cancellation_within_24_hours_ignores_quiet_hours(
    fcm, web, member, market, commit
):
    fern = member(phones=["phone"], browser=True, quiet=True)
    # 05:00 on 21 April in Edmonton is 23 hours away.
    commit(cancel_event, market(fern, start="2027-04-21T05:00"))
    assert (fcm.tokens, web.call_count, len(mail.outbox)) == (["phone"], 1, 1)


def test_later_cancellation_waits_for_quiet_hours_to_end(
    fcm, web, member, market, commit
):
    fern = member(phones=["phone"], browser=True, quiet=True)
    moss = member("moss", phones=["other"])
    commit(cancel_event, market(fern, moss, start="2027-04-21T07:00"))
    assert (fcm.tokens, web.call_count) == (["other"], 0)
    assert [message.to for message in mail.outbox] == [[moss.email]]
    for kind in (Kind.EVENT_PUSH, Kind.EVENT_WEB_PUSH, Kind.EVENT_EMAIL):
        held = row(kind, fern)
        assert (held.status, held.last_error) == (Status.PENDING, "quiet_hours")
        assert (held.next_attempt_at, held.attempts) == (RELEASE, 0)

    with freeze_time(RELEASE + timedelta(minutes=1)):
        redrive()
    assert (fcm.tokens, web.call_count) == (["other", "phone"], 1)
    assert len(mail.outbox) == 2


@pytest.mark.parametrize("starts, sent", [("07:00", True), ("07:01", False)])
def test_change_goes_now_when_the_date_starts_before_quiet_hours_end(
    starts, sent, fcm, member, market, commit
):
    """Quiet hours end at 07:00."""
    fern = member(phones=["phone"], quiet=True)
    event = market(fern, start=f"2027-04-20T{starts}")
    data = event_data(event, venue_name="Library")
    commit(update_event, event, data)
    assert bool(fcm.sent) is sent


def test_changing_quiet_hours_moves_held_event_notices(member, market, commit, fcm):
    fern = member(phones=["phone"], browser=True, quiet=True)
    commit(cancel_event, market(fern))
    profile = ForumProfile.for_user(fern)
    profile.quiet_hours_enabled = False
    profile.save()
    assert pacing.reschedule_quiet_holds(profile) == 3
    redrive()
    assert fcm.tokens == ["phone"]


def test_a_date_moved_later_reaches_the_member_before_the_old_start(
    fcm, member, market, commit
):
    """It was at 07:00, when quiet hours end; it moves to 17:00."""
    event = market(member(phones=["phone"], quiet=True), start="2027-04-20T07:00")
    commit(update_event, event, later(event, hours=10))
    assert fcm.tokens == ["phone"]


def corrected_link(event):
    return event_data(event, address="2 Main St")


def test_a_change_to_a_date_under_way_waits_for_the_morning(
    fcm, web, member, market, commit
):
    """A promo that has run for weeks: nobody is about to set off for it."""
    event = market(
        member(phones=["phone"], browser=True, quiet=True),
        start="2027-04-01T09:00",
        hours=24 * 28,
    )
    commit(update_event, event, corrected_link(event))
    assert (fcm.tokens, web.call_count) == ([], 0)
    with freeze_time(RELEASE):
        redrive()
    assert (fcm.tokens, web.call_count) == (["phone"], 1)


def test_a_cancellation_of_a_date_under_way_goes_now(fcm, member, market, commit):
    fern = member(phones=["phone"], quiet=True)
    commit(cancel_event, market(fern, start="2027-04-20T01:00", hours=12))
    assert fcm.tokens == ["phone"]


def test_a_date_under_way_does_not_hide_one_about_to_start(
    fcm, member, make_user, commit
):
    """Monday's runs until 06:15 on Tuesday, and Tuesday's starts at 06:30."""
    fern = member(phones=["phone"], quiet=True)
    event = make_event(
        make_user("host"),
        start="2027-04-19T06:30",
        hours=23.75,
        rule=RepeatRule(1, (0, 1), date(2027, 4, 20)),
    )
    for event_date in event.dates.all():
        make_attendance(event_date, fern)
    commit(update_event, event, new_place(event))
    assert fcm.tokens == ["phone"]


def quiet_until(user, hour):
    profile = ForumProfile.for_user(user)
    profile.quiet_hours_end = time(hour)
    profile.save()


def test_longer_quiet_hours_do_not_hold_a_notice_past_its_date(
    fcm, web, member, market, commit
):
    """Held until 07:00, for a date at 08:00."""
    fern = member(phones=["phone"], browser=True, quiet=True)
    event = market(fern, start="2027-04-20T08:00")
    commit(update_event, event, later(event))
    assert row(Kind.EVENT_PUSH).next_attempt_at == RELEASE
    quiet_until(fern, 10)
    delivery.reconcile()
    assert (fcm.tokens, web.call_count) == (["phone"], 1)


def test_a_notice_that_can_wait_is_held_again_at_no_cost(fcm, member, market, commit):
    fern = member(phones=["phone"], quiet=True)
    event = market(fern)
    commit(update_event, event, later(event))
    quiet_until(fern, 10)
    for _ in range(3):
        delivery.reconcile()
        held = row(Kind.EVENT_PUSH)
        assert (held.status, held.last_error) == (Status.PENDING, "quiet_hours")
        assert held.next_attempt_at == RELEASE + timedelta(hours=3)
        assert held.attempts == 0
    assert fcm.tried == []
    with freeze_time(RELEASE + timedelta(hours=3)):
        delivery.reconcile()
    assert fcm.tokens == ["phone"]


# --- a newer notice overtakes an older one --------------------------------------


@pytest.fixture
def morning(fcm, web):
    """End quiet hours: what the member then hears, on phone and browser alike."""

    def end():
        assert (fcm.sent, web.call_count, mail.outbox) == ([], 0, [])
        with freeze_time(RELEASE):
            redrive()
        shown = [json.loads(call.kwargs["data"])["body"] for call in web.call_args_list]
        heard = [message.notification.body for message in fcm.sent]
        assert sorted(shown) == sorted(heard)
        return heard

    return end


@pytest.fixture
def held(member, make_user, morning):
    """A quiet member of a weekly series, and what they get in the morning."""
    fern = member(phones=["phone"], browser=True, quiet=True)
    event, dates = weekly(make_user("host"), fern)
    return SimpleNamespace(event=event, dates=dates, morning=morning, user=fern)


def reasons(kind=Kind.EVENT_PUSH):
    rows = DeliveryIntent.objects.filter(kind=kind).order_by("pk")
    return [each.last_error for each in rows]


def new_place(event, name="Library"):
    return event_data(event, venue_name=name)


@pytest.mark.parametrize("deleted", [False, True])
def test_a_held_change_then_a_cancellation(deleted, held, commit):
    commit(update_event, held.event, later(held.event))
    held.event.refresh_from_db()
    commit(cancel_event, held.event)
    if deleted:
        Event.objects.all().delete()
    assert held.morning() == ["4 dates you planned to attend are cancelled."]
    for kind in (Kind.EVENT_PUSH, Kind.EVENT_WEB_PUSH):
        assert reasons(kind) == ["superseded", ""]
    assert len(mail.outbox) == 1


def test_a_cancellation_sent_at_once_is_the_last_thing_heard(
    fcm, web, member, market, commit
):
    """The date starts within 24 hours, so only the change is held."""
    fern = member(phones=["phone"], browser=True, quiet=True)
    event = market(fern, start="2027-04-21T05:00")
    commit(update_event, event, later(event))
    assert fcm.sent == []
    event.refresh_from_db()
    commit(cancel_event, event)
    with freeze_time(RELEASE):
        redrive()
    assert [message.data["kind"] for message in fcm.sent] == ["cancelled"]
    assert web.call_count == len(mail.outbox) == 1


def test_a_cancellation_email_in_retry_then_a_restore(member, make_user, commit):
    fern = member()
    event, dates = weekly(make_user("host"), fern)
    shorter = event_data(event, rule=RepeatRule(1, (5,), date(2027, 5, 15)))
    longer = event_data(event)
    with patch(
        "django.core.mail.backends.locmem.EmailBackend.send_messages",
        side_effect=ConnectionError("refused"),
    ):
        commit(update_event, event, shorter)
    assert outcome(Kind.EVENT_EMAIL) == (Status.PENDING, "smtp_transient")
    commit(update_event, event, longer)
    with freeze_time(timezone.now() + timedelta(hours=1)):
        redrive()
    assert mail.outbox == []
    assert reasons(Kind.EVENT_EMAIL) == ["superseded", "cancel_not_sent"]


def test_of_two_held_time_changes_only_the_newer_arrives(held, commit):
    for _ in range(2):
        commit(update_event, held.event, later(held.event))
        held.event.refresh_from_db()
    assert held.morning() == ["4 dates you planned to attend have new times."]
    assert reasons() == ["superseded", ""]


def test_a_held_notice_about_another_date_survives(held, commit):
    commit(cancel_date, held.dates[0])
    commit(cancel_date, held.dates[1])
    assert sorted(held.morning()) == [
        "Sat, May 1, 9:00 AM is cancelled.",
        "Sat, May 8, 9:00 AM is cancelled.",
    ]


def test_a_held_new_time_survives_a_place_only_edit(held, commit):
    commit(update_event, held.event, later(held.event))
    held.event.refresh_from_db()
    commit(update_event, held.event, new_place(held.event))
    assert sorted(held.morning()) == [
        "4 dates you planned to attend have new times.",
        "Now at Library, Calgary.",
    ]


def test_an_address_fix_does_not_hide_a_new_venue(held, commit):
    commit(update_event, held.event, new_place(held.event))
    held.event.refresh_from_db()
    commit(update_event, held.event, event_data(held.event, address="2 Main St"))
    assert sorted(held.morning()) == [
        "Now at Library, Calgary.",
        "The address or link has changed. See the event page.",
    ]


def test_a_new_venue_overtakes_an_address_fix(held, commit):
    commit(update_event, held.event, event_data(held.event, address="2 Main St"))
    held.event.refresh_from_db()
    commit(update_event, held.event, new_place(held.event))
    assert held.morning() == ["Now at Library, Calgary."]


def test_a_new_venue_is_named_when_time_and_address_change_after_it(
    member, market, morning, commit
):
    event = market(member(phones=["phone"], browser=True, quiet=True))
    commit(update_event, event, replace(later(event), venue_name="Library"))
    event.refresh_from_db()
    commit(update_event, event, replace(later(event), address="2 Main St"))
    assert sorted(morning()) == [
        "Now Sat, May 1, 10:00 AM. New place: Library, Calgary.",
        "Now Sat, May 1, 11:00 AM. The address or link has changed too.",
    ]


def drop_and_bring_back(held, commit, count):
    """Two rule edits: the last ``count`` dates go and return."""
    for until in (date(2027, 5, 22) - timedelta(weeks=count), date(2027, 5, 22)):
        held.event.refresh_from_db()
        rule = RepeatRule(1, (5,), until)
        commit(update_event, held.event, event_data(held.event, rule=rule))


def attend_only_the_last(held, count):
    Attendance.objects.filter(event_date__in=held.dates[:-count]).delete()


def test_a_new_venue_survives_a_cancellation_that_was_undone(held, commit):
    attend_only_the_last(held, 1)
    commit(update_event, held.event, new_place(held.event))
    drop_and_bring_back(held, commit, 1)
    assert held.morning() == ["Now at Library, Calgary."]
    assert mail.outbox == []


def test_new_times_survive_dates_dropped_and_brought_back(held, commit):
    attend_only_the_last(held, 2)
    commit(update_event, held.event, later(held.event))
    drop_and_bring_back(held, commit, 2)
    assert held.morning() == ["2 dates you planned to attend have new times."]
    assert mail.outbox == []


def test_a_date_cancelled_again_stays_cancelled(held, commit):
    attend_only_the_last(held, 1)
    commit(update_event, held.event, new_place(held.event))
    drop_and_bring_back(held, commit, 1)
    commit(cancel_date, held.dates[-1])
    assert held.morning() == ["Sat, May 22, 9:00 AM is cancelled."]


@pytest.fixture
def weekend(member, make_user, morning):
    """A quiet member of a market on Sun 2, Sat 8 and Sun 9 May, going to the
    last two."""
    fern = member(phones=["phone"], browser=True, quiet=True)
    event = make_event(
        make_user("host"),
        start="2027-05-02T09:00",
        rule=RepeatRule(1, (5, 6), date(2027, 5, 9)),
    )
    for event_date in event.dates.order_by("starts_at")[1:]:
        make_attendance(event_date, fern)
    return SimpleNamespace(event=event, morning=morning)


def drop_saturday(weekend, commit):
    """Held as "Sat, May 8, 9:00 AM is cancelled."."""
    rule = RepeatRule(1, (6,), date(2027, 5, 9))
    commit(update_event, weekend.event, event_data(weekend.event, rule=rule))
    weekend.event.refresh_from_db()
    assert row(Kind.EVENT_PUSH).payload["kind"] == "cancelled"


def test_a_date_restored_as_another_moves_is_not_called_cancelled(weekend, commit):
    whole = weekend.event.repeat_weekdays
    drop_saturday(weekend, commit)
    moved = later(weekend.event)
    rule = replace(moved.rule, weekdays=tuple(whole))
    commit(update_event, weekend.event, replace(moved, rule=rule))
    assert weekend.morning() == [
        f"Sat, May 8, 10:00 AM {ZONE} is back on. It now ends at 2:00 PM {ZONE}. "
        "Other dates you planned to attend have changed too."
    ]
    assert [message.subject for message in mail.outbox] == [f"Back on: {TITLE}"]
    assert reasons(Kind.EVENT_EMAIL) == ["superseded", ""]


def restore_saturday(weekend, commit, data):
    rule = RepeatRule(1, (5, 6), date(2027, 5, 9))
    commit(update_event, weekend.event, replace(data, rule=rule))


def test_an_older_new_time_is_sent_beside_a_restore_that_moved_the_date_again(
    weekend, commit
):
    """An accepted limit: Sunday is at 11:00 by now, which the restore of
    Saturday only mentions."""
    drop_saturday(weekend, commit)
    commit(update_event, weekend.event, later(weekend.event))
    weekend.event.refresh_from_db()
    restore_saturday(weekend, commit, later(weekend.event))
    assert sorted(weekend.morning()) == [
        "Now Sun, May 9, 10:00 AM.",
        f"Sat, May 8, 11:00 AM {ZONE} is back on. It now ends at 3:00 PM {ZONE}. "
        "Other dates you planned to attend have changed too.",
    ]


def test_new_times_are_told_when_a_cancellation_that_moved_a_date_is_undone(
    weekend, commit
):
    """Only the first notice still says that Sunday moved."""
    commit(update_event, weekend.event, later(weekend.event))
    weekend.event.refresh_from_db()
    rule = RepeatRule(1, (6,), date(2027, 5, 9))
    commit(update_event, weekend.event, replace(later(weekend.event), rule=rule))
    weekend.event.refresh_from_db()
    restore_saturday(weekend, commit, event_data(weekend.event))
    assert sorted(weekend.morning()) == [
        "2 dates you planned to attend have new times.",
        f"Sat, May 8, 11:00 AM {ZONE} is back on. It now ends at 3:00 PM {ZONE}.",
    ]


def test_a_date_restored_as_another_is_cancelled_is_not_called_cancelled(
    weekend, commit
):
    drop_saturday(weekend, commit)
    rule = RepeatRule(1, (5, 6), date(2027, 5, 8))
    commit(update_event, weekend.event, event_data(weekend.event, rule=rule))
    assert weekend.morning() == [
        "Sun, May 9, 9:00 AM is cancelled. "
        "Other dates you planned to attend have changed too."
    ]
    assert len(mail.outbox) == 1


def test_a_change_covering_only_some_of_its_dates_does_not_overtake(held, commit):
    commit(update_event, held.event, later(held.event))
    commit(cancel_date, held.dates[0])
    assert len(held.morning()) == 2


def test_dates_are_covered_by_several_notices_together(held, commit):
    commit(update_event, held.event, later(held.event))
    for event_date in held.dates:
        commit(cancel_date, event_date)
    assert "4 dates you planned to attend have new times." not in held.morning()


def test_another_event_overtakes_nothing(held, make_user, commit):
    commit(update_event, held.event, later(held.event))
    other = make_event(held.event.host, title="Orchid night")
    make_attendance(other.dates.get(), held.user)
    commit(cancel_event, other)
    assert len(held.morning()) == 2


def test_another_member_overtakes_nothing(held, member, commit):
    """The date is cancelled for both, but only the member is told of it."""
    commit(update_event, held.event, later(held.event))
    moss = member("moss", phones=["other"])
    make_attendance(held.dates[0], moss)
    push = row(Kind.EVENT_PUSH)
    push.pk, push.recipient, push.batch_id = None, moss, None
    push.payload = {**push.payload, "kind": "cancelled", "tells": ["status"]}
    push.status = Status.SENT
    push.save()
    assert held.morning() == ["4 dates you planned to attend have new times."]


def test_a_push_switched_off_still_overtakes_an_email(member, make_user, commit):
    fern = member(event_push_notifications=False, quiet=True)
    event, _ = weekly(make_user("host"), fern)
    commit(
        update_event,
        event,
        event_data(event, rule=RepeatRule(1, (5,), date(2027, 5, 15))),
    )
    event.refresh_from_db()
    commit(
        update_event,
        event,
        event_data(event, rule=RepeatRule(1, (5,), date(2027, 5, 22))),
    )
    with freeze_time(RELEASE):
        redrive()
    assert mail.outbox == []
    assert reasons(Kind.EVENT_EMAIL) == ["superseded", "cancel_not_sent"]


def test_the_overtaking_check_costs_the_same_for_any_number(
    fcm, member, market, commit
):
    def cost(count):
        people = [member(f"p{count}-{n}") for n in range(count)]
        event = make_event(None, title=f"Market {count}")
        for user in people:
            make_attendance(event.dates.get(), user)
        with patch.object(tasks.send_event_push_batch, "delay"), patch.object(
            tasks.send_event_web_push_batch, "delay"
        ), patch.object(tasks.send_event_email_batch, "delay"):
            commit(update_event, event, later(event))
            event.refresh_from_db()
            commit(update_event, event, later(event))
        first = DeliveryIntent.objects.filter(
            kind=Kind.EVENT_PUSH, recipient__in=people
        ).order_by("pk")[0]
        with CaptureQueriesContext(connection) as queries:
            tasks.send_event_push_batch([u.pk for u in people], str(first.batch_id))
        return len(queries)

    assert cost(2) == cost(8)


# --- back on --------------------------------------------------------------------

CHANNELS = (Kind.EVENT_PUSH, Kind.EVENT_WEB_PUSH, Kind.EVENT_EMAIL)
BACK_ON = f"Sat, May 22, 9:00 AM {ZONE} is back on."
BACK_ON_LATER = f"Sat, May 22, 10:00 AM {ZONE} is back on."


@pytest.fixture
def last(held, fcm, web, commit):
    """``held``, attending only Saturday 22 May. ``yesterday`` makes an edit
    whose notices were sent, by day."""
    attend_only_the_last(held, 1)

    def yesterday(write, *args):
        with freeze_time("2027-04-19 18:00:00"):
            commit(write, *args)
        for kind in CHANNELS:
            newest = DeliveryIntent.objects.filter(kind=kind).latest("pk")
            assert newest.status == Status.SENT
        fcm.sent.clear()
        web.reset_mock()
        mail.outbox.clear()

    held.date = held.dates[-1]
    held.yesterday = yesterday
    return held


def emailed():
    return [message.subject for message in mail.outbox]


def test_back_on_email_after_the_cancellation_was_sent(member, market, commit):
    event = market(member())
    commit(cancel_event, event)
    commit(restore_event, event)
    assert emailed() == [f"Cancelled: {TITLE}", f"Back on: {TITLE}"]


def test_event_email_reads_right_for_a_restored_date(member, market, commit):
    event = market(member())
    commit(cancel_event, event)
    commit(restore_event, event)
    message = mail.outbox[1]
    html = message.alternatives[0][0]
    for text in (message.body, html):
        assert f"Sat, May 1, 9:00 AM {ZONE} is back on." in text
        assert "You get this email because you planned to attend." in text
        assert f"{SITE}/events/{event.slug}" in text
        assert "cancel" not in text.lower()


@pytest.mark.parametrize("cancel_heard", [True, False])
def test_restore_email_follows_the_event_email_switch(
    cancel_heard, member, market, commit
):
    """The switch is the reason given, also for a cancellation never sent."""
    fern = member()
    event = market(fern)
    with patch.object(tasks.send_event_email_batch, "delay") as delay:
        commit(cancel_event, event)
    if cancel_heard:
        tasks.send_event_email_batch(*delay.call_args.args)
    type(fern).objects.update(event_email_notifications=False)
    commit(restore_event, event)
    assert emailed() == [f"Cancelled: {TITLE}"] * cancel_heard
    assert reasons(Kind.EVENT_EMAIL)[1] == "preference_off"


@pytest.mark.parametrize("times", [1, 2])
@pytest.mark.parametrize("kind", CHANNELS)
def test_no_back_on_when_the_cancellation_never_left(kind, times, last, commit):
    for _ in range(times):
        commit(cancel_date, last.date)
        commit(restore_date, last.date)
    assert last.morning() == []
    assert mail.outbox == []
    assert reasons(kind) == ["superseded", "cancel_not_sent"] * times
    assert set(statuses(kind)) == {Status.SUPPRESSED}


def test_each_member_is_judged_by_what_they_heard(fcm, member, market, commit):
    """One batch: the cancellation reached Moss, and waits for Fern."""
    fern = member(phones=["phone"], quiet=True)
    moss = member("moss", phones=["other"])
    event = market(fern, moss)
    commit(cancel_event, event)
    commit(restore_event, event)
    with freeze_time(RELEASE):
        redrive()
    assert fcm.tokens == ["other", "other"]
    assert [message.to for message in mail.outbox] == [[moss.email]] * 2
    assert outcome_of_last(Kind.EVENT_PUSH, fern) == "cancel_not_sent"


def outcome_of_last(kind, user):
    rows = DeliveryIntent.objects.filter(kind=kind, recipient=user)
    return rows.latest("pk").last_error


def test_everyone_in_a_batch_who_heard_the_cancellation_is_told(
    fcm, member, market, commit
):
    event = market(member(phones=["one"]), member("moss", phones=["two"]))
    commit(cancel_event, event)
    commit(restore_event, event)
    assert sorted(fcm.tokens) == ["one", "one", "two", "two"]
    assert emailed() == [f"Cancelled: {TITLE}"] * 2 + [f"Back on: {TITLE}"] * 2


def test_no_back_on_after_the_cancellation_ended_superseded(last, commit):
    """Both waited for a worker, and the cancellation's task ran first."""
    with patch.object(tasks.send_event_push_batch, "delay") as delay:
        commit(cancel_date, last.date)
        commit(restore_date, last.date)
    first, second = delay.call_args_list
    tasks.send_event_push_batch(*first.args)
    assert reasons() == ["superseded", ""]
    tasks.send_event_push_batch(*second.args)
    assert reasons() == ["superseded", "cancel_not_sent"]


def test_a_cancellation_of_another_date_does_not_count(held, last, commit):
    make_attendance(held.dates[0], held.user)
    last.yesterday(cancel_date, held.dates[0])
    commit(cancel_date, last.date)
    commit(restore_date, last.date)
    assert last.morning() == []
    assert reasons() == ["", "superseded", "cancel_not_sent"]


@pytest.mark.parametrize(
    "edit, body",
    [
        (
            later,
            f"Sat, May 22, 10:00 AM {ZONE} is back on. It now ends at 2:00 PM {ZONE}.",
        ),
        (new_place, f"{BACK_ON} New place: Library, Calgary."),
    ],
)
def test_back_on_with_a_new_time_or_place_is_always_sent(edit, body, last, commit):
    commit(cancel_date, last.date)
    commit(update_event, last.event, edit(last.event))
    commit(restore_date, last.date)
    assert last.morning() == [body]
    assert emailed() == [f"Back on: {TITLE}"]
    for kind in CHANNELS:
        assert reasons(kind) == ["superseded", ""]


def own_time(held):
    """Saturday 22 May from 11:00 by hand, and nothing said of it yet."""
    date_id = held.date.pk
    row = held.event.dates.get(pk=date_id)
    update_date(row, start_time=time(11), end_time=None, note=None, actor=None)
    DeliveryIntent.objects.all().delete()


def to_toronto(held, commit):
    held.event.refresh_from_db()
    data = event_data(held.event, timezone="America/Toronto")
    commit(update_event, held.event, data)


def test_times_changed_while_off_are_told(last, commit):
    own_time(last)
    commit(cancel_date, last.date)
    to_toronto(last, commit)
    commit(restore_date, last.date)
    assert last.morning() == [
        "Sat, May 22, 11:00 AM EDT is back on. It now ends at 1:00 PM EDT."
    ]
    assert emailed() == [f"Back on: {TITLE}"]
    for kind in CHANNELS:
        assert reasons(kind) == ["superseded", ""]


def test_a_zone_changed_while_off_is_named(last, commit):
    """The clock reads as before, but the date starts two hours earlier."""
    commit(cancel_date, last.date)
    to_toronto(last, commit)
    commit(restore_date, last.date)
    assert last.morning() == [
        "Sat, May 22, 9:00 AM EDT is back on. It now ends at 1:00 PM EDT."
    ]
    assert emailed() == [f"Back on: {TITLE}"]
    for kind in CHANNELS:
        assert reasons(kind) == ["superseded", ""]


def test_a_zone_changed_before_the_date_was_off_is_named(last, commit):
    """The restore moves nothing, but overtakes the notice of the new zone."""
    to_toronto(last, commit)
    commit(cancel_date, last.date)
    commit(restore_date, last.date)
    assert last.morning() == ["Sat, May 22, 9:00 AM EDT is back on."]
    assert reasons() == ["superseded", "superseded", ""]


def test_a_time_changed_while_off_is_told_once(last, commit):
    own_time(last)
    last.yesterday(cancel_date, last.date)
    to_toronto(last, commit)
    last.yesterday(restore_date, last.date)
    commit(cancel_date, last.date)
    commit(restore_date, last.date)
    assert last.morning() == []
    assert mail.outbox == []


def test_a_shorter_date_back_on_says_when_it_ends(last, commit):
    commit(cancel_date, last.date)
    data = event_data(last.event)
    noon = replace(data, end=data.end - timedelta(hours=1))
    commit(update_event, last.event, noon)
    commit(restore_date, last.date)
    assert last.morning() == [
        f"Sat, May 22, 9:00 AM {ZONE} is back on. It now ends at 12:00 PM {ZONE}."
    ]
    assert emailed() == [f"Back on: {TITLE}"]


def test_a_place_changed_while_off_is_news_only_for_that_date(
    fcm, web, member, make_user, commit
):
    """8 May is dropped, the venue moves, and one edit brings 8 May back and
    changes the start. Those going on 15 May knew the venue."""
    fern, moss, ivy = (
        member(name, phones=[name], browser=True) for name in ("fern", "moss", "ivy")
    )
    whole = RepeatRule(1, (5,), date(2027, 5, 15))
    event = make_event(make_user("host"), rule=whole)
    _, eighth, fifteenth = event.dates.order_by("starts_at")
    for event_date, user in (
        (eighth, fern),
        (fifteenth, moss),
        (eighth, ivy),
        (fifteenth, ivy),
    ):
        make_attendance(event_date, user)
    commit(update_event, event, event_data(event, rule=replace(whole, interval=2)))
    event.refresh_from_db()
    commit(update_event, event, new_place(event))
    event.refresh_from_db()
    fcm.sent.clear()
    web.reset_mock()
    mail.outbox.clear()

    commit(update_event, event, replace(later(event), rule=whole))

    back_on = (
        f"Sat, May 8, 10:00 AM {ZONE} is back on. It now ends at 2:00 PM {ZONE}. "
        "New place: Library, Calgary."
    )
    more = " Other dates you planned to attend have changed too."
    bodies = {
        "fern": back_on,
        "moss": "Now Sat, May 15, 10:00 AM.",
        "ivy": back_on + more,
    }
    assert {m.token: m.notification.body for m in fcm.sent} == bodies
    shown = [json.loads(call.kwargs["data"])["body"] for call in web.call_args_list]
    assert sorted(shown) == sorted(bodies.values())
    assert {m.to[0]: back_on in m.body for m in mail.outbox} == {
        fern.email: True,
        ivy.email: True,
    }


def test_one_of_two_dates_whose_cancellation_waits_is_back_on(held, commit):
    """The cancellation still goes out whole, naming both."""
    attend_only_the_last(held, 2)
    for until in (date(2027, 5, 8), date(2027, 5, 15)):
        held.event.refresh_from_db()
        rule = RepeatRule(1, (5,), until)
        commit(update_event, held.event, event_data(held.event, rule=rule))
    assert sorted(held.morning()) == [
        "2 dates you planned to attend are cancelled.",
        f"Sat, May 15, 9:00 AM {ZONE} is back on.",
    ]
    assert sorted(emailed()) == [f"Back on: {TITLE}", f"Cancelled: {TITLE}"]


def test_back_on_is_sent_when_an_older_cancellation_was(last, commit):
    """Without it the member still thinks the date is off."""
    last.yesterday(cancel_date, last.date)
    commit(restore_date, last.date)
    commit(cancel_date, last.date)
    commit(restore_date, last.date)
    assert last.morning() == [BACK_ON]
    assert emailed() == [f"Back on: {TITLE}"]
    for kind in CHANNELS:
        assert reasons(kind) == ["", "superseded", "superseded", ""]


def test_back_on_is_not_said_twice(last, commit):
    last.yesterday(cancel_date, last.date)
    last.yesterday(restore_date, last.date)
    commit(cancel_date, last.date)
    commit(restore_date, last.date)
    assert last.morning() == []
    assert mail.outbox == []
    for kind in CHANNELS:
        assert reasons(kind) == ["", "", "superseded", "cancel_not_sent"]


@pytest.mark.parametrize(
    "status, reason",
    [
        (Status.FAILED, "permanent"),
        (Status.SUPPRESSED, "no_destination"),
        (Status.SUPPRESSED, "preference_off"),
        (Status.SENT, delivery.HANDED_OFF),
        (Status.CLAIMED, ""),
    ],
)
def test_back_on_is_said_again_when_the_first_may_not_have_arrived(
    status, reason, last, commit
):
    last.yesterday(cancel_date, last.date)
    last.yesterday(restore_date, last.date)
    DeliveryIntent.objects.filter(payload__kind="restored").update(
        status=status, last_error=reason, claimed_at=timezone.now()
    )
    commit(cancel_date, last.date)
    commit(restore_date, last.date)
    assert last.morning() == [BACK_ON]
    assert emailed() == [f"Back on: {TITLE}"]


def test_a_new_time_overtaken_by_a_restore_is_still_told(last, commit):
    """By push only: a new time is never emailed."""
    commit(update_event, last.event, later(last.event))
    commit(cancel_date, last.date)
    commit(restore_date, last.date)
    assert last.morning() == [BACK_ON_LATER]
    assert reasons() == ["superseded", "superseded", ""]
    assert mail.outbox == []
    assert reasons(Kind.EVENT_EMAIL) == ["superseded", "cancel_not_sent"]


def test_a_new_time_in_an_overtaken_back_on_is_still_told(last, commit):
    commit(cancel_date, last.date)
    commit(update_event, last.event, later(last.event))
    commit(restore_date, last.date)
    commit(cancel_date, last.date)
    commit(restore_date, last.date)
    assert last.morning() == [BACK_ON_LATER]
    assert emailed() == [f"Back on: {TITLE}"]
    for kind in CHANNELS:
        assert reasons(kind) == ["superseded"] * 3 + [""]


def test_back_on_is_sent_when_the_same_edit_moves_another_date(held, commit):
    """Saturday 22 May has a time of its own, so only 1 May moves."""
    Attendance.objects.filter(event_date__in=held.dates[1:3]).delete()
    first, last = held.dates[0], held.dates[-1]
    update_date(last, start_time=time(11), end_time=None, note=None, actor=None)
    DeliveryIntent.objects.all().delete()
    held.event.refresh_from_db()
    shorter = RepeatRule(1, (5,), date(2027, 5, 15))
    commit(update_event, held.event, event_data(held.event, rule=shorter))
    held.event.refresh_from_db()
    whole = replace(later(held.event), rule=RepeatRule(1, (5,), date(2027, 5, 22)))
    commit(update_event, held.event, whole)
    first.refresh_from_db()
    assert first.starts_at.hour == 16  # 10:00 in Edmonton
    assert held.morning() == [
        f"Sat, May 22, 11:00 AM {ZONE} is back on. "
        "Other dates you planned to attend have changed too."
    ]
    assert emailed() == [f"Back on: {TITLE}"]


@pytest.fixture
def moved_yesterday(last, commit, fcm, web):
    """``last``, told by push and browser of its new time."""
    with freeze_time("2027-04-19 18:00:00"):
        commit(update_event, last.event, later(last.event))
    assert (len(fcm.sent), web.call_count) == (1, 1)
    fcm.sent.clear()
    web.reset_mock()
    return last


def test_no_back_on_after_a_new_time_when_the_cancellation_never_left(
    moved_yesterday, commit
):
    """The member knows that the date is on."""
    commit(cancel_date, moved_yesterday.date)
    commit(restore_date, moved_yesterday.date)
    assert moved_yesterday.morning() == []
    for kind in (Kind.EVENT_PUSH, Kind.EVENT_WEB_PUSH):
        assert reasons(kind) == ["", "superseded", "cancel_not_sent"]


@pytest.mark.parametrize(
    "status, reason",
    [
        (Status.SENT, delivery.HANDED_OFF),
        (Status.CLAIMED, ""),
        (Status.FAILED, "permanent"),
    ],
)
def test_back_on_is_sent_after_a_new_time_that_may_not_have_arrived(
    status, reason, moved_yesterday, commit
):
    DeliveryIntent.objects.update(
        status=status, last_error=reason, claimed_at=timezone.now()
    )
    commit(cancel_date, moved_yesterday.date)
    commit(restore_date, moved_yesterday.date)
    assert moved_yesterday.morning() == [BACK_ON_LATER]


def test_back_on_is_sent_after_a_new_time_when_the_cancellation_has_no_row(
    moved_yesterday, commit
):
    commit(cancel_date, moved_yesterday.date)
    DeliveryIntent.objects.filter(payload__kind="cancelled").delete()
    commit(restore_date, moved_yesterday.date)
    assert moved_yesterday.morning() == [BACK_ON_LATER]


def test_a_second_back_on_is_sent_when_the_first_is_overtaken_later(
    held, fcm, web, commit
):
    """The first covers both dates and still waits when the second is written.
    Only the last cancellation overtakes it."""
    attend_only_the_last(held, 2)
    first, second = held.dates[-2:]
    with freeze_time("2027-04-19 18:00:00"):
        commit(cancel_event, held.event)
    assert (len(fcm.sent), web.call_count, len(mail.outbox)) == (1, 1, 1)
    fcm.sent.clear()
    web.reset_mock()
    mail.outbox.clear()
    commit(restore_event, held.event)
    commit(cancel_date, first)
    commit(restore_date, first)
    commit(cancel_date, second)
    assert sorted(held.morning()) == [
        f"Sat, May 15, 9:00 AM {ZONE} is back on.",
        "Sat, May 22, 9:00 AM is cancelled.",
    ]
    assert sorted(emailed()) == [f"Back on: {TITLE}", f"Cancelled: {TITLE}"]
    for kind in CHANNELS:
        assert reasons(kind) == ["", "superseded", "superseded", "", ""]


def test_a_new_time_in_a_back_on_that_is_overtaken_later_is_still_told(held, commit):
    attend_only_the_last(held, 2)
    first, second = held.dates[-2:]
    shorter = RepeatRule(1, (5,), date(2027, 5, 8))
    commit(update_event, held.event, event_data(held.event, rule=shorter))
    held.event.refresh_from_db()
    whole = replace(later(held.event), rule=RepeatRule(1, (5,), date(2027, 5, 22)))
    commit(update_event, held.event, whole)
    commit(cancel_date, first)
    commit(restore_date, first)
    commit(cancel_date, second)
    assert sorted(held.morning()) == [
        f"Sat, May 15, 10:00 AM {ZONE} is back on.",
        "Sat, May 22, 10:00 AM is cancelled.",
    ]


def test_cancelled_again_before_the_back_on_email_left(last, commit):
    last.yesterday(cancel_date, last.date)
    commit(restore_date, last.date)
    commit(cancel_date, last.date)
    assert last.morning() == ["Sat, May 22, 9:00 AM is cancelled."]
    assert emailed() == [f"Cancelled: {TITLE}"]
    assert reasons(Kind.EVENT_EMAIL) == ["", "superseded", ""]


@pytest.mark.parametrize(
    "status, reason",
    [
        (Status.CLAIMED, ""),
        (Status.FAILED, "permanent"),
        (Status.SUPPRESSED, "no_destination"),
        (None, ""),  # pruned
    ],
)
def test_back_on_is_sent_unless_the_cancellation_surely_was_not(
    status, reason, last, commit
):
    last.yesterday(cancel_date, last.date)
    cancellation = DeliveryIntent.objects.all()
    if status is None:
        cancellation.delete()
    else:
        cancellation.update(status=status, last_error=reason, claimed_at=timezone.now())
    commit(restore_date, last.date)
    assert last.morning() == [BACK_ON]
    assert emailed() == [f"Back on: {TITLE}"]


def test_queued_payload_without_news_is_sent(last, commit):
    """Queued by the release before ``news``."""
    commit(cancel_date, last.date)
    with patch.object(tasks.send_event_push_batch, "delay"), patch.object(
        tasks.send_event_web_push_batch, "delay"
    ), patch.object(tasks.send_event_email_batch, "delay"):
        commit(restore_date, last.date)
    for kind in CHANNELS:
        queued = DeliveryIntent.objects.filter(kind=kind).latest("pk")
        assert queued.payload.pop("news") is False
        queued.save()
    assert last.morning() == [BACK_ON]
    assert emailed() == [f"Back on: {TITLE}"]


def test_the_back_on_check_costs_the_same_for_any_number(member, commit):
    def cost(count):
        people = [member(f"p{count}-{n}") for n in range(count)]
        event = make_event(None, title=f"Market {count}")
        for user in people:
            make_attendance(event.dates.get(), user)
        with patch.object(tasks.send_event_email_batch, "delay") as delay:
            commit(cancel_event, event)
            commit(restore_event, event)
        with CaptureQueriesContext(connection) as queries:
            tasks.send_event_email_batch(*delay.call_args.args)
        assert reasons(Kind.EVENT_EMAIL)[-count:] == ["cancel_not_sent"] * count
        return len(queries)

    assert cost(2) == cost(8)


# --- the outbox -----------------------------------------------------------------


def test_rolled_back_edit_leaves_no_rows(
    fcm, member, market, django_capture_on_commit_callbacks
):
    event = market(member(phones=["phone"]))
    with django_capture_on_commit_callbacks(execute=True) as callbacks:
        with pytest.raises(RuntimeError), transaction.atomic():
            cancel_event(event, actor=None)
            raise RuntimeError
    assert callbacks == []
    assert not DeliveryIntent.objects.exists()
    assert fcm.tried == []


def test_same_change_twice_sends_once(
    fcm, web, member, market, django_capture_on_commit_callbacks
):
    fern = member(phones=["phone"], browser=True)
    changes = []

    def keep(sender, change, **kwargs):
        changes.append(change)

    event_changed.connect(keep)
    try:
        with django_capture_on_commit_callbacks(execute=True):
            cancel_event(market(fern), actor=None)
            event_changed.send(Event, change=changes[0])
    finally:
        event_changed.disconnect(keep)
    assert (len(fcm.sent), web.call_count, len(mail.outbox)) == (1, 1, 1)
    assert DeliveryIntent.objects.count() == 3


def test_the_same_task_twice_sends_once(fcm, member, market, commit):
    fern = member(phones=["phone"])
    commit(cancel_event, market(fern))
    sent = row(Kind.EVENT_PUSH)
    tasks.send_event_push_batch([fern.pk], str(sent.batch_id))
    assert fcm.tokens == ["phone"]


def test_reconcile_redrives_a_lost_task(fcm, web, member, market, commit, caplog):
    fern = member(phones=["phone"], browser=True)
    event = market(fern)
    lost = OSError("redis://secret@broker")
    with patch.object(
        tasks.send_event_push_batch, "delay", side_effect=lost
    ), patch.object(
        tasks.send_event_web_push_batch, "delay", side_effect=lost
    ), patch.object(
        tasks.send_event_email_batch, "delay", side_effect=lost
    ):
        commit(cancel_event, event)
    assert caplog.text.count("events_host: failed to enqueue") == 3
    assert "(broker: OSError)" in caplog.text
    assert "secret" not in caplog.text
    assert (fcm.tried, web.call_count, mail.outbox) == ([], 0, [])

    with freeze_time(timezone.now() + timedelta(hours=1)):
        delivery.reconcile()
    assert (fcm.tokens, web.call_count, len(mail.outbox)) == (["phone"], 1, 1)


def test_the_time_limit_stops_the_queueing(member, market, commit, caplog):
    """The account deletion job queues notices too, and its limit is no broker
    failure. The rows wait for reconciliation."""
    with patch.object(
        tasks.send_event_push_batch, "delay", side_effect=SoftTimeLimitExceeded
    ), patch.object(tasks.send_event_web_push_batch, "delay") as next_batch:
        with pytest.raises(SoftTimeLimitExceeded):
            commit(cancel_event, market(member()))
    next_batch.assert_not_called()
    assert "failed to enqueue" not in caplog.text
    assert row(Kind.EVENT_PUSH).status == Status.PENDING


def countdown(task, retries, *args):
    """The countdown of the retry after ``retries`` earlier ones. ``.apply()``
    ignores it, so ``retry`` is faked, and full jitter is at its most."""
    task.push_request(retries=retries)
    try:
        with patch(
            "celery.utils.time.random.randrange", side_effect=lambda n: n - 1
        ), patch.object(task, "retry", side_effect=Retry("retried")) as retry:
            with pytest.raises(Retry):
                task.run(*args)
    finally:
        task.pop_request()
    return retry.call_args.kwargs["countdown"]


RETRIES = pytest.mark.parametrize("retries, wait", [(0, 30), (1, 60), (2, 120)])


@RETRIES
@pytest.mark.parametrize(
    "task",
    [
        tasks.send_event_push_batch,
        tasks.send_event_web_push_batch,
        tasks.send_event_email_batch,
    ],
)
def test_a_batch_waits_twice_as_long_for_each_retry(task, retries, wait, fcm):
    with patch.object(tasks, "_read_rows", side_effect=OperationalError):
        assert countdown(task, retries, [1], "batch") == wait


@RETRIES
def test_a_device_waits_twice_as_long_for_each_retry(
    retries, wait, fcm, member, market, commit
):
    fern = member(phones=["flaky"])
    commit(cancel_event, market(fern))
    sent = row(Kind.EVENT_PUSH)
    fcm.fail("flaky", unavailable())
    args = (fern.pk, sent.payload, "flaky", sent.pk)
    assert countdown(tasks.send_event_push_to_device, retries, *args) == wait


def test_a_payload_missing_a_field_fails_alone(fcm, member, market, commit):
    """Two people of one batch, and only one of the rows is unreadable."""
    fern, moss = member(phones=["phone"], quiet=True), member("moss", quiet=True)
    commit(cancel_event, market(fern, moss))
    broken = row(Kind.EVENT_EMAIL, fern)
    del broken.payload["starts_at"]
    broken.save()
    with freeze_time(RELEASE):
        redrive()
    assert outcome(Kind.EVENT_EMAIL, fern) == (Status.FAILED, "bad_payload")
    assert outcome(Kind.EVENT_EMAIL, moss) == (Status.SENT, "")
    assert [message.to for message in mail.outbox] == [[moss.email]]
    assert fcm.tokens == ["phone"]


def test_one_batch_sends_each_person_their_own_text(fcm, member, make_user, commit):
    fern, moss = member(phones=["one"]), member("moss", phones=["two"])
    event, dates = weekly(make_user("host"), fern)
    make_attendance(dates[1], moss)
    commit(cancel_event, event)
    assert DeliveryIntent.objects.values("batch_id").distinct().count() == 3
    assert {m.token: m.notification.body for m in fcm.sent} == {
        "one": "4 dates you planned to attend are cancelled.",
        "two": "Sat, May 8, 9:00 AM is cancelled.",
    }
    assert {m.to[0]: "Sat, May 8" in m.body for m in mail.outbox} == {
        fern.email: False,
        moss.email: True,
    }


def test_recipients_are_split_into_chunks(member, market, commit):
    people = [member(f"p{n}") for n in range(3)]
    with patch("apps.forum_host.constants.NOTIFICATION_BATCH_CHUNK_SIZE", 2):
        commit(cancel_event, market(*people))
    calls = [call.args[0] for call in tasks.send_event_email_batch.delay.mock_calls]
    assert [len(ids) for ids in calls] == [2, 1]
    assert len(mail.outbox) == 3


# --- phones ---------------------------------------------------------------------


def test_dead_device_token_is_forgotten(fcm, member, market, commit):
    fern = member(phones=["dead", "live"])
    fcm.fail("dead", messaging.UnregisteredError("gone"))
    commit(cancel_event, market(fern))
    assert fcm.tokens == ["live"]
    assert list(PushDevice.objects.values_list("token", flat=True)) == ["live"]
    assert outcome(Kind.EVENT_PUSH) == (Status.SENT, "")


def test_one_failing_device_does_not_resend_to_the_other(fcm, member, market, commit):
    fern = member(phones=["good", "flaky"])
    fcm.fail("flaky", unavailable(), unavailable())
    commit(cancel_event, market(fern))
    assert fcm.tried.count("good") == 1
    assert fcm.tried.count("flaky") == 3
    assert sorted(fcm.tokens) == ["flaky", "good"]
    assert outcome(Kind.EVENT_PUSH) == (Status.SENT, "")


def test_a_device_retry_gives_up_quietly(fcm, member, market, commit, caplog):
    fern = member(phones=["good", "flaky"])
    fcm.fail("flaky", *[unavailable() for _ in range(9)])
    commit(cancel_event, market(fern))
    assert fcm.tried.count("flaky") == 5  # the batch, then a try and 3 retries
    assert f"device retry gave up (user={fern.pk})" in caplog.text
    assert "flaky" not in caplog.text
    assert "try later" not in caplog.text
    assert TITLE not in caplog.text


@pytest.fixture
def retry(fcm, member, market, commit):
    """Run the retry of the device "flaky", which its batch handed off."""
    fern = member(phones=["good", "flaky"])
    event = market(fern)
    fcm.fail("flaky", unavailable())
    with patch.object(tasks.send_event_push_to_device, "delay") as delay:
        commit(update_event, event, later(event))
    [call] = delay.call_args_list
    fcm.tried.clear()

    def run(**changes):
        user_id, payload, token, row_id = call.args
        tasks.send_event_push_to_device.delay(
            user_id, {**payload, **changes}, token, row_id
        )

    return SimpleNamespace(run=run, event=event, user=fern)


@pytest.mark.parametrize("moved_on", [None, "switch", "inactive", "token", "newer"])
def test_a_device_retry_rechecks(moved_on, fcm, retry, commit):
    users = type(retry.user).objects
    if moved_on == "switch":
        users.update(event_push_notifications=False)
    elif moved_on == "inactive":
        users.update(is_active=False)
    elif moved_on == "token":
        PushDevice.objects.filter(token="flaky").update(token="new-phone")
    elif moved_on == "newer":
        retry.event.refresh_from_db()
        with patch.object(tasks.send_event_push_batch, "delay"):
            commit(cancel_event, retry.event)
    retry.run()
    assert fcm.tried == ([] if moved_on else ["flaky"])


def test_a_device_retry_carries_the_same_data(fcm, retry):
    first = fcm.sent[0].data
    assert first["event_date"] == str(retry.event.dates.get().uuid)
    retry.run()
    assert [message.data for message in fcm.sent] == [first, first]


def test_a_device_retry_survives_a_database_error_in_the_date_lookup(fcm, retry):
    """It fails once: one more try, one send, and the date is still in it."""
    first = fcm.sent[0].data
    look_up, outcomes = tasks._date_uuids, [OperationalError]

    def fails_once(rows):
        if outcomes:
            raise outcomes.pop()
        return look_up(rows)

    with patch.object(tasks, "_date_uuids", side_effect=fails_once) as lookup:
        retry.run()
    assert lookup.call_count == 2
    assert fcm.tried == ["flaky"]
    assert [message.data for message in fcm.sent] == [first, first]


def test_a_device_retry_drops_a_payload_it_cannot_read(fcm, retry, caplog):
    retry.run(starts_at="soon")
    assert fcm.tried == []
    assert "unreadable" in caplog.text


def test_no_device_reached_and_a_dead_one_hands_the_other_off(
    fcm, member, market, commit
):
    fern = member(phones=["dead", "flaky"])
    fcm.fail("dead", messaging.UnregisteredError("gone"))
    fcm.fail("flaky", unavailable())
    commit(cancel_event, market(fern))
    assert fcm.tokens == ["flaky"]
    assert outcome(Kind.EVENT_PUSH) == (Status.SENT, delivery.HANDED_OFF)


def test_every_device_failing_for_now_goes_back_to_the_outbox(
    fcm, member, market, commit
):
    fern = member(phones=["one", "two"])
    for token in ("one", "two"):
        fcm.fail(token, unavailable())
    commit(cancel_event, market(fern))
    assert fcm.tried == ["one", "two"]
    assert outcome(Kind.EVENT_PUSH) == (Status.PENDING, "fcm_transient")
    with freeze_time(timezone.now() + timedelta(hours=1)):
        redrive()
    assert sorted(fcm.tokens) == ["one", "two"]


def test_a_refused_hand_off_keeps_the_row_when_nobody_got_it(
    fcm, member, market, commit
):
    fern = member(phones=["dead", "flaky"])
    fcm.fail("dead", messaging.UnregisteredError("gone"))
    fcm.fail("flaky", unavailable())
    with patch.object(
        tasks.send_event_push_to_device, "delay", side_effect=OSError("broker")
    ):
        commit(cancel_event, market(fern))
    assert outcome(Kind.EVENT_PUSH) == (Status.PENDING, "fcm_transient")


def test_credentials_errors_stop_the_batch_and_keep_the_tokens(
    fcm, member, market, commit, caplog
):
    people = [member(f"p{n}", phones=[f"phone{n}"]) for n in range(5)]
    for n in range(5):
        fcm.fail(f"phone{n}", messaging.SenderIdMismatchError("wrong project"))
    commit(cancel_event, market(*people))
    assert len(fcm.tried) == FCM_CREDENTIALS_STOP_FAILURES
    assert PushDevice.objects.count() == 5
    push = DeliveryIntent.objects.filter(kind=Kind.EVENT_PUSH)
    assert push.filter(status=Status.FAILED, last_error="fcm_credentials").count() == 3
    # The two not tried wait for reconciliation, with backoff.
    assert push.filter(status=Status.PENDING, last_error="fcm_credentials").count() == 2
    errors = [r for r in caplog.records if r.levelno == logging.ERROR]
    assert len(errors) == 1
    assert "wrong project" not in caplog.text


def test_one_success_proves_the_credentials(fcm, member, market, commit):
    people = [member(f"p{n}", phones=[f"phone{n}"]) for n in range(5)]
    for n in range(1, 5):
        fcm.fail(f"phone{n}", messaging.SenderIdMismatchError("dev build"))
    commit(cancel_event, market(*people))
    assert len(fcm.tried) == 5


def test_no_fcm_client_retries_later(member, market, commit):
    fern = member(phones=["phone"])
    with patch(
        "apps.core.firebase_config.is_firebase_available", return_value=True
    ), patch("apps.core.firebase_config.get_fcm_client", return_value=None):
        commit(cancel_event, market(fern))
    assert outcome(Kind.EVENT_PUSH) == (Status.PENDING, "fcm_unavailable")


# --- browsers and email ---------------------------------------------------------


def web_error(status):
    response = requests.Response()
    response.status_code = status
    return WebPushException("push failed", response=response)


@pytest.mark.parametrize(
    "status, want",
    [
        (410, (Status.FAILED, "subscription_gone")),
        (503, (Status.PENDING, "web_push_failed")),
    ],
)
def test_browser_failures(status, want, web, member, market, commit):
    web.side_effect = web_error(status)
    commit(cancel_event, market(member(browser=True)))
    assert outcome(Kind.EVENT_WEB_PUSH) == want


def test_an_unverified_address_gets_no_email(member, market, commit):
    fern = member()
    fern.email = "new@example.com"
    fern.save()  # not through update_fields: the new address is unverified
    commit(cancel_event, market(fern))
    assert mail.outbox == []
    assert row(Kind.EVENT_EMAIL).status == Status.SUPPRESSED


def test_no_address_is_suppressed(member, market, commit):
    fern = member()
    type(fern).objects.update(email="")
    commit(cancel_event, market(fern))
    assert outcome(Kind.EVENT_EMAIL) == (Status.SUPPRESSED, "no_destination")


def test_a_transient_mail_failure_is_retried(member, market, commit):
    fern = member()
    with patch(
        "django.core.mail.backends.locmem.EmailBackend.send_messages",
        side_effect=ConnectionError("refused"),
    ):
        commit(cancel_event, market(fern))
    assert outcome(Kind.EVENT_EMAIL) == (Status.PENDING, "smtp_transient")


# --- interrupted runs -----------------------------------------------------------


@pytest.fixture
def three(member, market, commit):
    """Three members' notices, recorded but with no task run yet."""
    people = [member(f"p{n}", phones=[f"phone{n}"], browser=True) for n in range(3)]
    with patch.object(tasks.send_event_push_batch, "delay"), patch.object(
        tasks.send_event_web_push_batch, "delay"
    ), patch.object(tasks.send_event_email_batch, "delay"):
        commit(cancel_event, market(*people))
    return people


def run(task, kind, people):
    batch_id = str(DeliveryIntent.objects.filter(kind=kind).first().batch_id)
    task([user.pk for user in people], batch_id)


def statuses(kind):
    rows = DeliveryIntent.objects.filter(kind=kind).order_by("recipient_id")
    return list(rows.values_list("status", flat=True))


INTERRUPTED = [Status.SENT, Status.PENDING, Status.PENDING]


def test_a_push_batch_out_of_time_releases_the_rest(fcm, three):
    fcm.fail("phone1", SoftTimeLimitExceeded())
    with pytest.raises(SoftTimeLimitExceeded):
        run(tasks.send_event_push_batch, Kind.EVENT_PUSH, three)
    assert statuses(Kind.EVENT_PUSH) == INTERRUPTED


def test_a_push_out_of_time_between_devices_counts_as_sent(fcm, three):
    PushDevice.objects.create(user=three[1], token="phone1b")
    fcm.fail("phone1b", SoftTimeLimitExceeded())
    with pytest.raises(SoftTimeLimitExceeded):
        run(tasks.send_event_push_batch, Kind.EVENT_PUSH, three)
    assert statuses(Kind.EVENT_PUSH) == [Status.SENT, Status.SENT, Status.PENDING]


def test_a_browser_batch_out_of_time_releases_the_rest(web, three):
    web.side_effect = [None, SoftTimeLimitExceeded()]
    with pytest.raises(SoftTimeLimitExceeded):
        run(tasks.send_event_web_push_batch, Kind.EVENT_WEB_PUSH, three)
    assert statuses(Kind.EVENT_WEB_PUSH) == INTERRUPTED


def test_a_browser_already_reached_counts_when_the_database_fails(web, three):
    """The second browser is gone, and forgetting it fails: the task's retry
    must not send to the first again."""
    PushSubscription.objects.create(
        user=three[0],
        endpoint="https://push.example.com/second",
        p256dh_key="p256dh",
        auth_key="auth",  # pragma: allowlist secret
    )
    web.side_effect = [None, web_error(410)]
    with patch.object(PushSubscription, "deactivate", side_effect=OperationalError):
        with pytest.raises(OperationalError):
            run(tasks.send_event_web_push_batch, Kind.EVENT_WEB_PUSH, three)
    assert statuses(Kind.EVENT_WEB_PUSH) == INTERRUPTED


def test_an_email_batch_out_of_time_releases_the_rest(three):
    from django.core.mail.backends.locmem import EmailBackend

    send, calls = EmailBackend.send_messages, []

    def out_of_time_on_the_second(self, messages):
        calls.append(1)
        if len(calls) == 2:
            raise SoftTimeLimitExceeded
        return send(self, messages)

    with patch.object(EmailBackend, "send_messages", out_of_time_on_the_second):
        with pytest.raises(SoftTimeLimitExceeded):
            run(tasks.send_event_email_batch, Kind.EVENT_EMAIL, three)
    assert statuses(Kind.EVENT_EMAIL) == INTERRUPTED


@pytest.mark.parametrize(
    "task, kind",
    [
        (tasks.send_event_push_batch, Kind.EVENT_PUSH),
        (tasks.send_event_web_push_batch, Kind.EVENT_WEB_PUSH),
        (tasks.send_event_email_batch, Kind.EVENT_EMAIL),
    ],
)
def test_a_failed_hold_hands_the_rows_back_for_the_retry(
    task, kind, fcm, member, market, commit
):
    """The retry finds them claimable, not held by the run that failed."""
    fern = member(phones=["phone"], browser=True, quiet=True)
    moss = member("moss", phones=["other"], browser=True)
    with patch.object(task, "delay"):
        commit(cancel_event, market(fern, moss))
    with patch("apps.core.delivery.mark_held", side_effect=OperationalError):
        # Called directly, autoretry re-raises instead of queueing.
        with pytest.raises(OperationalError):
            run(task, kind, [fern, moss])
    assert statuses(kind) == [Status.PENDING, Status.PENDING]
    run(task, kind, [fern, moss])
    assert row(kind, fern).last_error == "quiet_hours"
    assert row(kind, moss).status == Status.SENT


def test_a_lost_outcome_write_does_not_send_again(fcm, three):
    """A send already made must not be repeated by the task's own retry."""
    with patch("apps.core.delivery.mark_sent", side_effect=OperationalError):
        run(tasks.send_event_push_batch, Kind.EVENT_PUSH, three)
    assert fcm.tokens == ["phone0", "phone1", "phone2"]
    assert statuses(Kind.EVENT_PUSH) == [Status.CLAIMED] * 3


def test_logs_name_nobody(fcm, member, market, commit, caplog):
    caplog.set_level(logging.DEBUG, logger="apps.events_host")
    fern = member("fern", phones=["phone", "secret-token"])
    fcm.fail("secret-token", fb_exceptions.InvalidArgumentError("secret-token bad"))
    commit(cancel_event, market(fern))
    ours = [r for r in caplog.records if r.name.startswith("apps.events_host")]
    text = "\n".join(record.getMessage() for record in ours)
    assert ours
    for private in ("secret-token", fern.email, "fern", TITLE):
        assert private not in text

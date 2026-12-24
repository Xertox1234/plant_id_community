"""Event notices from the edit to the phone, the browser and the inbox. The
fakes are the providers: the FCM client, the web push call and the mail
outbox."""

import json
import logging
from datetime import datetime, time, timedelta
from datetime import timezone as dt_timezone
from unittest.mock import patch

import pytest
import requests
from apps.core import delivery
from apps.core.fcm import FCM_CREDENTIALS_STOP_FAILURES
from apps.core.models import DeliveryIntent, PushDevice
from apps.events_host import tasks
from apps.forum_host import pacing
from apps.users.models import PushSubscription
from celery.exceptions import SoftTimeLimitExceeded
from django.core import mail
from django.db import OperationalError, transaction
from django.utils import timezone
from firebase_admin import exceptions as fb_exceptions
from firebase_admin import messaging
from freezegun import freeze_time
from pywebpush import WebPushException
from wagtail_events.models import Event
from wagtail_events.services import cancel_event, remove_event, update_event
from wagtail_events.signals import event_changed
from wagtail_events.tests.factories import event_data, make_attendance, make_event
from wagtail_forum.models import ForumProfile

pytestmark = [
    pytest.mark.django_db,
    # Optional email goes only to a verified address.
    pytest.mark.usefixtures("verified_accounts", "run_event_tasks_inline"),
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
    def build(*people, start="2027-05-01T09:00"):
        event = make_event(make_user("host"), start=start)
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
    key = f"event-notice-{event.slug}"
    assert push.data == {
        "type": "event_notice",
        "event_slug": event.slug,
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
    assert shown["data"]["url"] == f"/events/{event.slug}"
    assert shown["tag"] == key
    assert PushSubscription.objects.get().last_used is not None

    [message] = mail.outbox
    assert message.subject == f"Cancelled: {TITLE}"
    assert message.to == [fern.email]
    html = message.alternatives[0][0]
    for text in (message.body, html):
        assert "Sat, May 1, 9:00 AM is cancelled." in text
        assert f"{SITE}/events/{event.slug}" in text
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


def test_long_slugs_keep_their_own_collapse_key():
    keys = {tasks.notice_key("a" * 113 + suffix) for suffix in ("-abc123", "-abc124")}
    assert len(keys) == 2
    assert {len(key.encode()) for key in keys} == {64}
    assert all(key.startswith("event-notice-") for key in keys)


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


# --- whether the page is linked -------------------------------------------------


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
    assert "/events/" not in message.body + message.alternatives[0][0]
    # The push still opens the event: the app has its own not-found page.
    assert fcm.sent[0].data["event_slug"] == slug


def test_email_for_a_removed_event_has_no_link(member, market, commit):
    commit(remove_event, market(member()))
    [message] = mail.outbox
    assert "won't take place" in message.body
    assert "/events/" not in message.body + message.alternatives[0][0]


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
    assert "secret" not in caplog.text
    assert (fcm.tried, web.call_count, mail.outbox) == ([], 0, [])

    with freeze_time(timezone.now() + timedelta(hours=1)):
        delivery.reconcile()
    assert (fcm.tokens, web.call_count, len(mail.outbox)) == (["phone"], 1, 1)


def test_a_payload_missing_a_field_fails_alone(fcm, member, market, commit):
    fern, moss = member(phones=["phone"], quiet=True), member("moss", quiet=True)
    commit(cancel_event, market(fern, moss))
    broken = row(Kind.EVENT_EMAIL, fern)
    del broken.payload["starts_at"]
    DeliveryIntent.objects.filter(kind=Kind.EVENT_EMAIL).update(payload=broken.payload)
    with freeze_time(RELEASE):
        redrive()
    assert outcome(Kind.EVENT_EMAIL, fern) == (Status.FAILED, "bad_payload")
    assert outcome(Kind.EVENT_EMAIL, moss) == (Status.FAILED, "bad_payload")
    assert fcm.tokens == ["phone"]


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
    assert "flaky" not in caplog.text
    assert "try later" not in caplog.text
    assert TITLE not in caplog.text


@pytest.mark.parametrize("moved_on", ["switch", "inactive", "token"])
def test_a_device_retry_rechecks(moved_on, fcm, member):
    fern = member(phones=["phone"])
    if moved_on == "switch":
        type(fern).objects.update(event_push_notifications=False)
    elif moved_on == "inactive":
        type(fern).objects.update(is_active=False)
    else:
        PushDevice.objects.update(token="new-phone")
    payload = {
        "slug": "x-abc123",
        "kind": "cancelled",
        "title": "t",
        "body": "b",
        "urgent": True,
        "starts_at": timezone.now().isoformat(),
    }
    tasks.send_event_push_to_device.delay(fern.pk, payload, "phone")
    assert fcm.tried == []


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


def test_a_newer_notice_of_an_event_replaces_only_that_events(
    fcm, member, market, make_user, commit
):
    fern = member(phones=["phone"])
    one = market(fern)
    two = make_event(one.host, title="Orchid night")
    make_attendance(two.dates.get(), fern)
    commit(update_event, one, later(one))
    commit(cancel_event, two)
    commit(cancel_event, one)
    keys = [message.android.collapse_key for message in fcm.sent]
    assert keys[0] == keys[2] != keys[1]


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

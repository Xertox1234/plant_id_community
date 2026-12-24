"""The Wagtail admin for events, driven through its URLs. Time is frozen (see
``conftest``), so log in only after the ``clock`` fixture."""

import re
from datetime import UTC, date, datetime, time, timedelta

import pytest
from bs4 import BeautifulSoup, Comment
from django.contrib.auth import get_user_model
from django.contrib.auth.models import Permission
from django.db import connection
from django.test.utils import CaptureQueriesContext
from django.urls import reverse
from wagtail import hooks
from wagtail.images import get_image_model
from wagtail.images.tests.utils import get_test_image_file
from wagtail.log_actions import registry as log_registry
from wagtail.models import ModelLogEntry
from wagtail_events import admin_forms
from wagtail_events.erasure import erase_user_events
from wagtail_events.form_mapping import event_data, stored_values
from wagtail_events.images import replace_cover
from wagtail_events.models import Event, EventCategory, EventReport
from wagtail_events.recurrence import RepeatRule
from wagtail_events.services import cancel_event, create_event, update_event
from wagtail_events.tests import image_files
from wagtail_events.tests.conftest import SATURDAYS
from wagtail_events.tests.factories import event_data as event_details
from wagtail_events.tests.factories import make_attendance, make_category, make_event

User = get_user_model()


@pytest.fixture(autouse=True)
def files(settings, local_media):
    settings.CACHES = {
        **settings.CACHES,
        "renditions": {"BACKEND": "django.core.cache.backends.dummy.DummyCache"},
    }


@pytest.fixture
def admin(db, clock, client):
    user = User.objects.create_superuser(username="root", email="root@example.com")
    client.force_login(user)
    client.user = user
    return client


def staff_with(client, *codenames, username="moderator"):
    """A non-superuser who may enter the admin and holds only ``codenames``."""
    user = User.objects.create_user(username=username, is_staff=True)
    wanted = ["access_admin", *codenames]
    permissions = Permission.objects.filter(codename__in=wanted)
    assert {p.codename for p in permissions} == set(wanted)
    user.user_permissions.add(*permissions)
    client.force_login(user)
    client.user = user
    return client


def events_url(name, *args):
    return reverse(f"wagtail_events:{name}", args=args)


def reports_url(name="index", *args):
    return reverse(f"wagtail_events_reports:{name}", args=args)


def categories_url(name, *args):
    return reverse(f"wagtail_events_categories:{name}", args=args)


def form_data(**changes):
    """What the create form submits for a single event on Saturday 1 May."""
    data = {
        "title": "Seed swap",
        "category": str(make_category().pk),
        "host": "host",
        "description": "Bring seeds.",
        "venue_name": "Community hall",
        "address": "1 Main St",
        "city": "Calgary",
        "region": "CA-AB",
        "country": "CA",
        "online_url": "",
        "external_url": "",
        "timezone": "America/Edmonton",
        "start_date": "2027-05-01",
        "start_time": "09:00",
        "end_date": "2027-05-01",
        "end_time": "13:00",
        "repeat_interval": "0",
        "repeat_until": "",
    }
    data.update(changes)
    return data


def submitted_by(response):
    """What a browser would post back from the rendered edit form, unchanged."""
    form = response.context_data["form"]
    data = {}
    for bound in form:
        value = bound.value()
        if value is None or value is False:
            continue
        widget = bound.field.widget
        if isinstance(value, list):
            data[bound.name] = [str(item) for item in value]
            continue
        value = widget.format_value(value)
        if bound.name == "description":
            # A browser sends a textarea's line breaks as CR LF.
            value = (value or "").replace("\n", "\r\n")
        if bound.name == "all_day":
            data[bound.name] = "on"
            continue
        data[bound.name] = value[0] if isinstance(value, list) else value or ""
    return data


def logs(action):
    return ModelLogEntry.objects.filter(action=action)


def shown_messages(response):
    return " | ".join(str(message) for message in response.context["messages"])


def assert_refused(response):
    assert response.status_code == 302
    assert response["Location"] == reverse("wagtailadmin_home")


def file_report(event, reporter="reporter", **fields):
    user, _ = User.objects.get_or_create(username=reporter)
    return EventReport.objects.create(
        event=event, reporter=user, reason=EventReport.SPAM, **fields
    )


def snapshot(event):
    event.refresh_from_db()
    values = {f.attname: getattr(event, f.attname) for f in Event._meta.fields}
    return values, list(event.dates.order_by("pk").values())


# --- Creating ----------------------------------------------------------------


def test_staff_create_for_a_chosen_host(admin, host, sent):
    assert admin.get(events_url("add")).status_code == 200

    response = admin.post(events_url("add"), form_data())

    assert response.status_code == 302, response.context_data["form"].errors
    event = Event.objects.get()
    assert event.host == host
    assert (event.title, event.region, event.timezone) == (
        "Seed swap",
        "AB",
        "America/Edmonton",
    )
    assert [d.starts_at.hour for d in event.dates.all()] == [15]
    entry = logs("wagtail.create").get(object_id=str(event.pk))
    assert entry.user == admin.user


def test_create_an_all_day_weekly_event(admin, host):
    data = form_data(
        all_day="on",
        start_time="",
        end_time="",
        repeat_interval="1",
        repeat_weekdays=["5"],
        repeat_until="2027-05-15",
    )

    response = admin.post(events_url("add"), data)

    assert response.status_code == 302, response.context_data["form"].errors
    event = Event.objects.get()
    assert (event.all_day, event.repeat_interval, event.repeat_weekdays) == (
        True,
        1,
        [5],
    )
    assert event.dates.count() == 3


@pytest.mark.parametrize("name", ["nobody", "HOST", "gone", "ho"])
def test_the_host_is_an_exact_active_username(admin, host, name):
    User.objects.create_user(username="gone", is_active=False)

    response = admin.post(events_url("add"), form_data(host=name))

    assert response.status_code == 200
    assert response.context_data["form"].errors["host"] == [
        "No active account has this username."
    ]
    assert not Event.objects.exists()


def test_members_are_never_listed_as_hosts(admin, host):
    User.objects.create_user(username="someone-else")

    page = admin.get(events_url("add")).content.decode()

    assert "someone-else" not in page


@pytest.mark.parametrize(
    "changes, field",
    [
        ({"title": ""}, "title"),
        ({"title": "a" * 121}, "title"),
        ({"title": "a\x00b"}, "title"),
        ({"description": "a" * 10_001}, "description"),
        ({"category": "999999"}, "category"),
        ({"category": "abc"}, "category"),
        ({"venue_name": ""}, "venue_name"),
        ({"city": ""}, "city"),
        ({"region": "US-WA"}, "region"),
        ({"region": "nonsense"}, "region"),
        ({"country": "FR"}, "country"),
        ({"online_url": "javascript:alert(1)"}, "online_url"),
        ({"external_url": "not a url"}, "external_url"),
        ({"timezone": "Mars/Olympus"}, "timezone"),
        ({"timezone": "../etc"}, "timezone"),
        ({"start_time": ""}, "start_time"),
        ({"end_time": ""}, "end_time"),
        ({"start_date": "2027-02-30"}, "start_date"),
        ({"start_date": "0001-01-01"}, "start_date"),
        ({"start_date": "9999-12-31", "end_date": "9999-12-31"}, "start_date"),
        ({"end_time": "08:00"}, "end_time"),
        ({"end_date": "2027-04-30"}, "end_date"),
        ({"start_date": "2027-04-01", "end_date": "2027-04-01"}, "end_date"),
        ({"all_day": "on", "end_date": "9999-12-31"}, "end_date"),
        ({"repeat_interval": "7"}, "repeat_interval"),
        ({"repeat_interval": "1", "repeat_until": "2027-05-15"}, "repeat_weekdays"),
        ({"repeat_interval": "1", "repeat_weekdays": ["9"]}, "repeat_weekdays"),
        ({"repeat_interval": "1", "repeat_weekdays": ["5"]}, "repeat_until"),
        (
            {
                "repeat_interval": "1",
                "repeat_weekdays": ["5"],
                "repeat_until": "2029-05-15",
            },
            "repeat_until",
        ),
    ],
)
def test_bad_input_is_an_error_on_its_field(admin, host, changes, field):
    response = admin.post(events_url("add"), form_data(**changes))

    assert response.status_code == 200
    assert field in response.context_data["form"].errors
    assert not Event.objects.exists()


def test_the_daily_limit_of_the_host_applies(admin, host, settings):
    settings.WAGTAILEVENTS_CREATE_DAILY_LIMIT = 1
    make_event(host)

    response = admin.post(events_url("add"), form_data())

    assert response.status_code == 200
    assert response.context_data["form"].non_field_errors() == [
        "This host has created too many events today."
    ]
    assert Event.objects.count() == 1
    assert not logs("wagtail.create").exists()


# --- Editing -----------------------------------------------------------------


def test_staff_edit_moves_dates_and_sends_the_signal(
    admin, weekly_saturday, attendee, sent
):
    event = weekly_saturday
    make_attendance(event.dates.order_by("starts_at").first(), attendee)
    page = admin.get(events_url("edit", event.pk))
    data = submitted_by(page)

    response = admin.post(
        events_url("edit", event.pk),
        {**data, "start_time": "10:00", "end_time": "14:00", "city": "Edmonton"},
    )

    assert response.status_code == 302, response.context_data["form"].errors
    event.refresh_from_db()
    assert event.city == "Edmonton"
    assert {d.starts_at.hour for d in event.dates.all()} == {16}
    assert len(sent) == 1
    assert sent[0].time_changed and sent[0].place_changed
    assert sent[0].actor_id == admin.user.pk
    assert logs("wagtail.edit").get().user == admin.user


@pytest.mark.parametrize(
    "fields",
    [
        {},
        {"rule": "weekly"},
        {"all_day": True, "start": "2027-05-01T00:00", "hours": 48},
        {"start": "2027-05-01T22:00", "hours": 4},
        {"rule": "two-weekly"},
        {
            "venue_name": "",
            "city": "",
            "region": "",
            "country": "",
            "online_url": "https://example.com/live",
        },
        # As an API client may have stored them.
        {"description": "One\nTwo\r\nThree", "title": "Two\nlines"},
    ],
    ids=[
        "single",
        "weekly",
        "all-day",
        "over-midnight",
        "two-weekly",
        "online",
        "line-breaks",
    ],
)
def test_saving_an_unchanged_form_changes_nothing(admin, host, attendee, sent, fields):
    fields = {**fields}
    if fields.get("rule") == "weekly":
        fields["rule"] = SATURDAYS
    elif fields.get("rule") == "two-weekly":
        fields["rule"] = RepeatRule(2, (5,), date(2027, 5, 29))
    event = make_event(host, **fields)
    make_attendance(event.dates.order_by("starts_at").first(), attendee)
    before = snapshot(event)
    page = admin.get(events_url("edit", event.pk))

    response = admin.post(events_url("edit", event.pk), submitted_by(page), follow=True)

    assert "Nothing was changed." in shown_messages(response)
    assert snapshot(event) == before
    assert sent == []
    assert not logs("wagtail.edit").exists()


def test_an_old_series_is_created_without_past_dates_and_saves_unchanged(
    admin, host, sent
):
    response = admin.post(
        events_url("add"),
        form_data(
            start_date="2027-02-06",
            end_date="2027-02-06",
            repeat_interval="1",
            repeat_weekdays=["5"],
            repeat_until="2027-05-29",
        ),
    )
    assert response.status_code == 302, response.context_data["form"].errors
    event = Event.objects.get()
    assert event.dates.count() == 6
    before = list(event.dates.order_by("pk").values())
    page = admin.get(events_url("edit", event.pk))

    admin.post(events_url("edit", event.pk), submitted_by(page))

    event.refresh_from_db()
    assert event.first_start == "2027-02-06T09:00"
    assert list(event.dates.order_by("pk").values()) == before
    assert sent == []


def test_the_edit_page_names_the_time_zone_and_shows_times_in_it(admin, single):
    page = admin.get(events_url("edit", single.pk))

    form = page.context_data["form"]
    assert form["start_time"].value().strftime("%H:%M") == "09:00"
    assert "All times are in America/Edmonton." in page.content.decode()


def test_the_host_cannot_be_changed(admin, single, attendee):
    page = admin.get(events_url("edit", single.pk))
    assert page.context_data["form"].fields["host"].disabled

    admin.post(
        events_url("edit", single.pk),
        {**submitted_by(page), "host": attendee.username, "title": "Renamed"},
    )

    single.refresh_from_db()
    assert (single.title, single.host.username) == ("Renamed", "host")


def test_an_event_of_a_deleted_host_can_still_be_edited(admin, clock):
    event = make_event(None)
    page = admin.get(events_url("edit", event.pk))
    assert "Deleted account" in page.content.decode()

    response = admin.post(
        events_url("edit", event.pk), {**submitted_by(page), "title": "Renamed"}
    )

    assert response.status_code == 302
    assert Event.objects.get().title == "Renamed"


def test_the_cover_is_shown_and_not_editable(admin, single):
    image = get_image_model().objects.create(title="c", file=get_test_image_file())
    Event.objects.filter(pk=single.pk).update(cover=image)

    page = admin.get(events_url("edit", single.pk))

    content = page.content.decode()
    assert 'class="events-cover"' in content
    assert not {"cover", "image"} & set(page.context_data["form"].fields)
    admin.post(events_url("edit", single.pk), {**submitted_by(page), "cover": ""})
    single.refresh_from_db()
    assert single.cover == image


def test_a_refused_edit_is_an_error_on_its_field(admin, single, sent):
    page = admin.get(events_url("edit", single.pk))
    before = snapshot(single)

    response = admin.post(
        events_url("edit", single.pk),
        {**submitted_by(page), "start_date": "2027-04-01", "end_date": "2027-04-01"},
    )

    assert response.status_code == 200
    assert response.context_data["form"].errors["end_date"] == ["This is in the past."]
    assert snapshot(single) == before
    assert sent == []
    assert not logs("wagtail.edit").exists()


def test_an_edit_of_an_event_that_is_over_shows_the_error(admin, single, clock):
    page = admin.get(events_url("edit", single.pk))
    clock.tick(timedelta(days=30))
    admin.force_login(admin.user)

    response = admin.post(
        events_url("edit", single.pk), {**submitted_by(page), "start_time": "10:00"}
    )

    assert response.context_data["form"].non_field_errors() == ["This event is over."]


def test_cancelled_event_opens_for_editing(admin, single, sent):
    cancel_event(single, actor=None)
    sent.clear()

    page = admin.get(events_url("edit", single.pk))
    content = page.content.decode()
    assert "This event is cancelled." in content
    assert events_url("remove", single.pk) in content
    response = admin.post(
        events_url("edit", single.pk), {**submitted_by(page), "title": "Renamed"}
    )

    assert response.status_code == 302, response.context_data["form"].errors
    single.refresh_from_db()
    assert (single.title, single.status) == ("Renamed", Event.CANCELLED)
    assert logs("wagtail.edit").count() == 1
    assert sent == []


@pytest.mark.parametrize("changes", [{"start_time": "10:00"}, {"all_day": "on"}])
def test_dates_of_a_cancelled_event_are_refused_on_the_form(
    admin, single, sent, changes
):
    cancel_event(single, actor=None)
    sent.clear()
    before = snapshot(single)
    data = submitted_by(admin.get(events_url("edit", single.pk)))

    response = admin.post(
        events_url("edit", single.pk), {**data, "title": "Renamed", **changes}
    )

    assert response.status_code == 200
    assert response.context_data["form"].non_field_errors() == [
        "Put the event back on first."
    ]
    assert snapshot(single) == before
    assert sent == []
    assert not logs("wagtail.edit").exists()


def test_the_edit_page_says_where_a_cancelled_event_is_put_back_on(admin, single):
    says = "The host, or staff, can do that on the event&#x27;s page."
    page = admin.get(events_url("edit", single.pk)).content.decode()
    assert says not in page.replace("&#39;", "&#x27;")
    cancel_event(single, actor=None)

    page = admin.get(events_url("edit", single.pk)).content.decode()

    assert says in page.replace("'", "&#x27;").replace("&#39;", "&#x27;")


def test_a_removed_event_is_read_only(admin, single, sent):
    page = admin.get(events_url("edit", single.pk))
    data = {**submitted_by(page), "title": "Renamed"}
    Event.objects.filter(pk=single.pk).update(status=Event.REMOVED)
    before = snapshot(single)

    page = admin.get(events_url("edit", single.pk))

    content = page.content.decode()
    assert page.status_code == 200
    assert "w-editor-form" not in content
    assert "Removed" in content
    assert events_url("remove", single.pk) not in content

    response = admin.post(events_url("edit", single.pk), data, follow=True)

    assert "This event has been cancelled or removed." in shown_messages(response)
    assert snapshot(single) == before
    assert sent == []
    assert not logs("wagtail.edit").exists()


STALE = (
    "This event was changed since you opened it. Reload the page to see the "
    "latest version."
)


def moved_by_the_host(event):
    """The host's own edit, made after staff opened the form."""

    def edit(locked):
        values = stored_values(locked)
        values.update(start_time=time(11), end_time=time(15), venue_name="Barn")
        return event_data(values)

    update_event(event, edit, actor=event.host)


def assert_stale(response, event, before, sent):
    assert response.status_code == 200
    assert response.context_data["form"].non_field_errors() == [STALE]
    assert "was changed since you opened it" in response.content.decode()
    assert snapshot(event) == before
    assert sent == []
    assert not logs("wagtail.edit").exists()


@pytest.mark.parametrize("changes", [{}, {"title": "Renamed"}], ids=["none", "one"])
def test_a_stale_form_undoes_nothing(admin, single, sent, changes):
    data = submitted_by(admin.get(events_url("edit", single.pk)))
    moved_by_the_host(single)
    sent.clear()
    before = snapshot(single)

    response = admin.post(events_url("edit", single.pk), {**data, **changes})

    assert_stale(response, single, before, sent)


@pytest.mark.parametrize(
    "token",
    [None, "", "nonsense", "a\x00b", "\N{SNOWMAN}" * 100],
    ids=["missing", "empty", "wrong", "nul", "not-ascii"],
)
def test_a_bad_version_token_saves_nothing(admin, single, sent, token):
    data = submitted_by(admin.get(events_url("edit", single.pk)))
    assert data.pop("version")
    if token is not None:
        data["version"] = token
    before = snapshot(single)

    response = admin.post(events_url("edit", single.pk), {**data, "title": "Renamed"})

    assert_stale(response, single, before, sent)


def past(data):
    return {**data, "start_date": "2027-04-01", "end_date": "2027-04-01"}


def sent_token(response):
    """The token as the browser gets it: in the page, not just on the form."""
    found = re.search(
        r'<input type="hidden" name="version" value="([0-9a-f]+)"',
        response.content.decode(),
    )
    assert found, "the page has no version token"
    return found[1]


def test_a_refused_save_corrected_and_saved_again(admin, single, sent):
    page = admin.get(events_url("edit", single.pk))
    data = submitted_by(page)
    assert sent_token(page) == data["version"]
    refused = admin.post(events_url("edit", single.pk), past(data))
    assert sent_token(refused) == data["version"]
    assert "end_date" in refused.context_data["form"].errors
    again = submitted_by(refused)
    assert again["version"] == data["version"]

    response = admin.post(
        events_url("edit", single.pk),
        {**again, "start_date": "2027-05-02", "end_date": "2027-05-02"},
    )

    assert response.status_code == 302, response.context_data["form"].errors
    single.refresh_from_db()
    assert single.first_start.startswith("2027-05-02")
    assert len(sent) == 1


def test_a_refused_save_does_not_take_a_newer_token(admin, single, sent):
    data = submitted_by(admin.get(events_url("edit", single.pk)))
    moved_by_the_host(single)
    sent.clear()
    before = snapshot(single)

    # Refused for the title, before the version is looked at.
    refused = admin.post(events_url("edit", single.pk), {**data, "title": ""})
    again = submitted_by(refused)
    assert again["version"] == data["version"]
    response = admin.post(events_url("edit", single.pk), {**again, "title": "Renamed"})

    assert_stale(response, single, before, sent)


def test_an_event_removed_while_it_is_being_saved(admin, single, sent, monkeypatch):
    data = submitted_by(admin.get(events_url("edit", single.pk)))
    clean = admin_forms.EventAdminForm.clean

    def remove_after_the_view_has_looked(form):
        Event.objects.filter(pk=single.pk).update(status=Event.REMOVED)
        return clean(form)

    monkeypatch.setattr(
        admin_forms.EventAdminForm, "clean", remove_after_the_view_has_looked
    )

    response = admin.post(events_url("edit", single.pk), {**data, "title": "Renamed"})

    assert response.status_code == 200
    assert response.context_data["form"].non_field_errors() == [
        "This event has been cancelled or removed."
    ]
    single.refresh_from_db()
    assert single.title != "Renamed"
    assert sent == []
    assert not logs("wagtail.edit").exists()


# --- The time zone -----------------------------------------------------------


@pytest.fixture
def few_zones(monkeypatch):
    monkeypatch.setattr(admin_forms, "_zone_names", lambda: ["Asia/Tokyo", "UTC"])


def chosen(response):
    return response.context_data["form"]["timezone"].value()


def test_the_time_zone_is_chosen_from_a_list(admin, settings):
    settings.TIME_ZONE = "America/Halifax"

    response = admin.get(events_url("add"))

    assert chosen(response) == "America/Halifax"
    content = response.content.decode()
    assert re.search(r'<select name="timezone"', content)
    assert '<option value="America/Edmonton">' in content
    assert '<option value="localtime">' not in content


def test_an_unlisted_site_zone_is_not_preselected(admin, settings, few_zones):
    settings.TIME_ZONE = "America/Halifax"

    assert not chosen(admin.get(events_url("add")))


def test_a_stored_zone_missing_from_the_list_still_saves(admin, single, few_zones):
    page = admin.get(events_url("edit", single.pk))
    assert chosen(page) == "America/Edmonton"
    assert '<option value="America/Edmonton" selected>' in page.content.decode()
    data = submitted_by(page)

    same = admin.post(events_url("edit", single.pk), data, follow=True)
    assert "Nothing was changed." in shown_messages(same)

    response = admin.post(events_url("edit", single.pk), {**data, "title": "Renamed"})

    assert response.status_code == 302, response.context_data["form"].errors
    single.refresh_from_db()
    assert (single.title, single.timezone) == ("Renamed", "America/Edmonton")


def test_the_time_zone_line_follows_the_form(admin, single):
    data = submitted_by(admin.get(events_url("edit", single.pk)))

    response = admin.post(
        events_url("edit", single.pk), {**past(data), "timezone": "America/Halifax"}
    )

    assert response.status_code == 200
    assert "All times are in America/Halifax." in response.content.decode()

    response = admin.post(events_url("edit", single.pk), {**data, "timezone": ""})

    assert "All times are in" not in response.content.decode()


def test_a_region_without_a_country_asks_for_the_country(admin, host):
    response = admin.post(events_url("add"), form_data(country=""))

    errors = response.context_data["form"].errors
    assert errors["country"] == ["Choose the country of this province or state."]
    assert "region" not in errors
    assert not Event.objects.exists()


# --- The read-only page ------------------------------------------------------


def test_the_read_only_page_tells_the_whole_event(admin, host, clock):
    image = get_image_model().objects.create(title="c", file=get_test_image_file())
    event = make_event(
        host,
        start="2027-05-01T00:00",
        hours=24,
        rule=SATURDAYS,
        all_day=True,
        venue_name="Riverside Park",
        address="100 River Rd",
        status=Event.REMOVED,
    )
    Event.objects.filter(pk=event.pk).update(cover=image)

    content = admin.get(events_url("edit", event.pk)).content.decode()

    assert "Riverside Park, 100 River Rd, Calgary, Alberta, Canada" in content
    assert "All day" in content
    assert "Every week on Saturday until May 29, 2027" in content
    assert 'alt="Cover photo"' in content


def test_a_place_no_longer_on_the_lists_is_shown_by_its_codes(admin, host):
    event = make_event(host, status=Event.REMOVED)
    Event.objects.filter(pk=event.pk).update(region="ZZ", country="CA")
    assert "ZZ, Canada" in admin.get(events_url("edit", event.pk)).content.decode()

    Event.objects.filter(pk=event.pk).update(country="QQ")
    assert "ZZ, QQ" in admin.get(events_url("edit", event.pk)).content.decode()


def test_the_edit_pages_cover_has_alt_text(admin, single):
    image = get_image_model().objects.create(title="c", file=get_test_image_file())
    Event.objects.filter(pk=single.pk).update(cover=image)

    content = admin.get(events_url("edit", single.pk)).content.decode()

    assert 'alt="Cover photo"' in content


# --- The list ----------------------------------------------------------------


def listed(response):
    return [event.title for event in response.context_data["object_list"]]


def test_the_list_shows_each_events_details(admin, host, clock):
    event = make_event(host, title="Seed swap", rule=None)
    file_report(event)
    file_report(event, "other", status=EventReport.DISMISSED)

    response = admin.get(events_url("index"))

    row = response.context_data["object_list"][0]
    assert row.open_reports == 1
    assert row.next_date == event.dates.get().starts_at
    content = response.content.decode()
    for text in ["Seed swap", "host", "Market", "Live", "America/Edmonton"]:
        assert text in content
    assert events_url("edit", event.pk) in content


@pytest.mark.parametrize("may_see", [True, False])
def test_open_reports_show_only_to_who_may_see_reports(clock, client, single, may_see):
    file_report(single)
    held = ["change_event", *(["view_eventreport"] if may_see else [])]
    staff = staff_with(client, *held)

    for url in [events_url("index"), events_url("index_results")]:
        with CaptureQueriesContext(connection) as queries:
            response = staff.get(url, {"ordering": "open_reports"})

        assert response.status_code == 200
        assert ("Open reports" in response.content.decode()) is may_see
        counted = any("wagtail_events_eventreport" in q["sql"] for q in queries)
        assert counted is may_see


def test_the_list_is_newest_first_and_keeps_every_status(admin, host, clock):
    make_event(host, title="Old", status=Event.REMOVED)
    clock.tick(timedelta(minutes=1))
    make_event(None, title="New", status=Event.CANCELLED)

    assert listed(admin.get(events_url("index"))) == ["New", "Old"]
    assert listed(admin.get(events_url("index_results"))) == ["New", "Old"]


def test_the_list_searches_title_host_and_city(admin, host, attendee, clock):
    make_event(host, title="Seed swap", city="Calgary")
    make_event(attendee, title="Plant walk", city="Red Deer")

    for query, found in [
        ("seed", "Seed swap"),
        ("attendee", "Plant walk"),
        ("red deer", "Plant walk"),
    ]:
        assert listed(admin.get(events_url("index"), {"q": query})) == [found]


def test_the_list_filters_by_status_and_category(admin, host, clock):
    walk = make_category(slug="walk")
    make_event(host, title="Live market")
    make_event(host, title="Removed walk", status=Event.REMOVED, category=walk)

    by_status = admin.get(events_url("index"), {"status": Event.REMOVED})
    by_category = admin.get(events_url("index"), {"category": walk.pk})

    assert listed(by_status) == ["Removed walk"]
    assert listed(by_category) == ["Removed walk"]


def test_odd_list_parameters_are_no_error(admin, single):
    for query in [
        {"status": "bogus", "category": "abc"},
        {"ordering": "nope", "p": "x"},
        {"q": "\x00"},
    ]:
        assert admin.get(events_url("index"), query).status_code < 500


def test_the_list_costs_the_same_however_long(admin, clock):
    def add(number):
        owner = User.objects.create_user(username=f"owner{number}")
        event = make_event(owner, category=make_category(slug=f"c{number}"))
        file_report(event, f"reporter{number}")

    def count():
        with CaptureQueriesContext(connection) as queries:
            assert admin.get(events_url("index")).status_code == 200
        return len(queries)

    add(1)
    add(2)
    count()  # Fill the per-process caches.
    two = count()
    for number in range(3, 9):
        add(number)

    assert count() == two


def test_member_text_is_escaped(admin, host, clock):
    bad = "<script>alert('x')</script>"
    event = make_event(host, title=bad, description=bad, venue_name=bad)
    file_report(event, detail=bad)
    pages = [
        events_url("index"),
        events_url("edit", event.pk),
        events_url("remove", event.pk),
        reports_url(),
    ]
    pages.append(events_url("history", event.pk))
    for url in pages:
        assert bad not in admin.get(url).content.decode(), url
    removed = admin.post(events_url("remove", event.pk), follow=True)
    assert "removed" in shown_messages(removed)
    assert bad not in removed.content.decode()
    assert bad not in admin.get(events_url("edit", event.pk)).content.decode()


# --- Removing and dismissing -------------------------------------------------


def test_remove_is_offered_where_an_event_is_worked_on(admin, single):
    file_report(single)
    url = events_url("remove", single.pk)

    for page in [events_url("edit", single.pk), reports_url()]:
        assert f'href="{url}' in admin.get(page).content.decode(), page


def test_the_history_shows_what_was_done(admin, single):
    page = admin.get(events_url("edit", single.pk))
    assert events_url("history", single.pk) in page.content.decode()
    admin.post(
        events_url("edit", single.pk), {**submitted_by(page), "title": "Renamed"}
    )
    admin.post(events_url("remove", single.pk))

    content = admin.get(events_url("history", single.pk)).content.decode()

    assert "Edited" in content
    assert "Event removed" in content


def test_remove_resolves_open_reports_and_hides_the_event(
    admin, single, attendee, sent
):
    make_attendance(single.dates.get(), attendee)
    report = file_report(single)
    confirm = admin.get(events_url("remove", single.pk))
    content = confirm.content.decode()
    for text in ["Spring plant market", "disappears for everyone", "cannot be undone"]:
        assert text in content

    response = admin.post(events_url("remove", single.pk), follow=True)

    assert response.redirect_chain[-1][0] == events_url("index")
    single.refresh_from_db()
    report.refresh_from_db()
    assert single.status == Event.REMOVED
    assert (report.status, report.resolved_by) == (EventReport.REMOVED, admin.user)
    assert single.dates.get().cancelled_at is not None
    assert len(sent) == 1
    assert logs("wagtail_events.remove").get().user == admin.user


def test_removing_an_event_takes_its_cover_down(admin, single, tmp_path):
    question = "cover photo is deleted unless"
    assert question not in admin.get(events_url("remove", single.pk)).content.decode()
    replace_cover(single, image_files.jpeg(), admin.user)
    assert question in admin.get(events_url("remove", single.pk)).content.decode()

    admin.post(events_url("remove", single.pk))

    assert not get_image_model().objects.exists()
    page = admin.get(events_url("edit", single.pk))
    assert page.status_code == 200
    assert "Cover photo" not in page.content.decode()
    assert "Spring plant market" in page.content.decode()


def test_an_edit_form_cannot_change_the_times_of_a_series_that_ended(
    admin, host, clock, sent
):
    """It was published after its first date, whose times the form shows."""
    first = datetime(2027, 2, 6, 9)
    rule = RepeatRule(1, (5,), date(2027, 5, 29))
    end = first + timedelta(hours=4)
    data = event_details(make_event(host), start=first, end=end, rule=rule)
    event, _ = create_event(host, data)
    clock.move_to("2027-04-24 16:00:00")  # Its one stored date is under way.
    update_event(event, event_details(event, rule=None), actor=host)
    sent.clear()
    admin.force_login(admin.user)
    url = events_url("edit", event.pk)
    unchanged = submitted_by(admin.get(url))
    before = list(event.dates.values())

    assert admin.post(url, unchanged).status_code == 302
    page = submitted_by(admin.get(url))
    assert admin.post(url, {**page, "title": "Thanks"}).status_code == 302
    page = submitted_by(admin.get(url))
    refusal = admin.post(url, {**page, "end_time": "14:00"})

    assert refusal.status_code == 200
    assert "This event is over." in refusal.content.decode()
    event.refresh_from_db()
    assert (event.title, event.first_end) == ("Thanks", "2027-02-06T13:00")
    assert list(event.dates.values()) == before
    assert sent == []


def test_removing_twice_is_a_message(admin, single):
    admin.post(events_url("remove", single.pk))

    for response in [
        admin.post(events_url("remove", single.pk), follow=True),
        admin.get(events_url("remove", single.pk), follow=True),
    ]:
        assert response.status_code == 200
        assert "already been removed" in shown_messages(response)
    assert logs("wagtail_events.remove").count() == 1


# An event of a deleted member is taken down but kept while a report on it is
# open, so the report can still be decided.


@pytest.fixture
def held(admin, single, host):
    replace_cover(single, image_files.jpeg(), host)
    report = file_report(single, detail="Not a real place.")
    erase_user_events(host, hold_until=datetime(2027, 5, 20, tzinfo=UTC))
    host.delete()
    return report


def test_staff_read_a_held_event_and_its_report(admin, single, held):
    page = admin.get(events_url("edit", single.pk)).content.decode()
    for text in ["Spring plant market", "Deleted account", "Cover photo", "Removed"]:
        assert text in page
    reports = admin.get(reports_url()).content.decode()
    assert "Not a real place." in reports
    assert reports_url("dismiss", held.pk) in reports
    for content in (page, reports):
        assert events_url("remove", single.pk) in content


def test_a_held_event_says_why_it_is_kept_and_until_when(admin, single, held):
    removed = make_event(None, status=Event.REMOVED)

    page = admin.get(events_url("edit", single.pk)).content.decode()
    ordinary = admin.get(events_url("edit", removed.pk)).content.decode()

    for text in [
        "held for its report",
        "account was deleted",
        "May 20, 2027",
        "last open report is dismissed",
    ]:
        assert text in page
        assert text not in ordinary


def test_staff_dismiss_the_report_on_a_held_event(admin, single, held, sent):
    admin.post(reports_url("dismiss", held.pk))

    held.refresh_from_db()
    assert held.status == EventReport.DISMISSED
    page = admin.get(events_url("edit", single.pk)).content.decode()
    assert events_url("remove", single.pk) not in page
    assert sent == []


def test_staff_remove_a_held_event_once(admin, single, held, sent):
    assert admin.get(events_url("remove", single.pk)).status_code == 200

    done = admin.post(events_url("remove", single.pk), follow=True)
    again = admin.post(events_url("remove", single.pk), follow=True)

    assert "already" not in shown_messages(done)
    assert "already been removed" in shown_messages(again)
    held.refresh_from_db()
    assert (held.status, held.resolved_by) == (EventReport.REMOVED, admin.user)
    assert not get_image_model().objects.exists()
    assert logs("wagtail_events.remove").count() == 1
    assert sent == []


def test_remove_by_get_changes_nothing(admin, single, sent):
    report = file_report(single)
    before = snapshot(single)

    assert admin.get(events_url("remove", single.pk)).status_code == 200

    report.refresh_from_db()
    assert snapshot(single) == before
    assert report.status == EventReport.OPEN
    assert sent == []
    assert not logs("wagtail_events.remove").exists()


def test_remove_returns_to_the_reports_it_came_from(admin, single):
    response = admin.post(events_url("remove", single.pk), {"next": reports_url()})

    assert response["Location"] == reports_url()


def test_remove_never_redirects_off_the_site(admin, single):
    response = admin.post(
        events_url("remove", single.pk), {"next": "https://evil.example/"}
    )

    assert response["Location"] == events_url("index")


def test_an_event_that_does_not_exist_is_not_found(admin):
    for url in [
        events_url("remove", 999999),
        events_url("edit", 999999),
        events_url("remove", 10**30),
    ]:
        assert admin.post(url).status_code == 404
    assert admin.post(reports_url("dismiss", 999999)).status_code == 404


def test_dismiss_keeps_the_event(admin, single, sent):
    report = file_report(single)
    before = snapshot(single)

    response = admin.post(reports_url("dismiss", report.pk), follow=True)

    assert response.redirect_chain[-1][0] == reports_url()
    report.refresh_from_db()
    assert (report.status, report.resolved_by) == (EventReport.DISMISSED, admin.user)
    assert snapshot(single) == before
    assert sent == []
    assert logs("wagtail_events.dismiss").get().user == admin.user

    again = admin.post(reports_url("dismiss", report.pk), follow=True)

    assert "already resolved" in shown_messages(again)
    assert logs("wagtail_events.dismiss").count() == 1


def test_the_dismiss_log_says_which_report(admin, single):
    report = file_report(single, detail="private words")

    admin.post(reports_url("dismiss", report.pk))

    entry = logs("wagtail_events.dismiss").get()
    assert entry.data == {"report_id": report.pk}


@pytest.mark.parametrize("may_see", [True, False])
def test_dismiss_leads_only_where_the_user_may_go(clock, client, single, may_see):
    report = file_report(single)
    held = ["change_eventreport", *(["view_eventreport"] if may_see else [])]
    staff = staff_with(client, *held)

    response = staff.post(reports_url("dismiss", report.pk))

    expected = reports_url() if may_see else reverse("wagtailadmin_home")
    assert response["Location"] == expected
    report.refresh_from_db()
    assert report.status == EventReport.DISMISSED


def test_the_reports_table_names_its_columns_and_buttons(admin, single):
    file_report(single, detail="Not a real market")

    content = admin.get(reports_url()).content.decode()

    # On a phone the table scrolls sideways and the detail stays readable.
    wrapper = content.index('<div class="w-overflow-x-auto">')
    start = content.index('<table class="listing')
    assert content[wrapper:start].count("<") == 1
    assert '<div class="w-w-52">Detail</div></th>' in content

    table = content[start:]
    table = table[: table.index("</table>")]
    assert table.count("<th ") == table.count('scope="col"') == 5
    # ``title`` lets Wagtail break a word anywhere.
    assert 'class="title"' not in table
    assert 'aria-label="Dismiss report on Spring plant market"' in table
    assert 'aria-label="Remove event Spring plant market"' in table
    for text in ["Not a real market", "Spam", "reporter", "Open"]:
        assert text in table


def test_dismiss_by_get_changes_nothing(admin, single):
    report = file_report(single)

    assert admin.get(reports_url("dismiss", report.pk)).status_code == 405

    report.refresh_from_db()
    assert report.status == EventReport.OPEN


def test_the_log_actions_have_labels(db):
    for action in ["wagtail_events.remove", "wagtail_events.dismiss"]:
        assert log_registry.action_exists(action)


# --- Reports -----------------------------------------------------------------


def test_reports_newest_first_with_open_before_closed(admin, single, clock):
    def report(name, status):
        clock.tick(timedelta(minutes=1))
        return file_report(single, name, status=status, detail=f"detail of {name}")

    old_open = report("a", EventReport.OPEN)
    old_closed = report("b", EventReport.DISMISSED)
    new_open = report("c", EventReport.OPEN)
    new_closed = report("d", EventReport.REMOVED)

    response = admin.get(reports_url())

    assert list(response.context_data["object_list"]) == [
        new_open,
        old_open,
        new_closed,
        old_closed,
    ]
    content = response.content.decode()
    for text in ["Spring plant market", "Spam", "detail of a", "Dismissed"]:
        assert text in content
    assert reports_url("dismiss", old_open.pk) in content
    assert reports_url("dismiss", old_closed.pk) not in content


def test_reports_are_paginated(admin, single):
    for number in range(21):
        file_report(single, f"reporter{number}")

    assert len(admin.get(reports_url()).context_data["object_list"]) == 20
    assert len(admin.get(reports_url(), {"p": 2}).context_data["object_list"]) == 1
    assert admin.get(reports_url(), {"p": "junk"}).status_code == 200


def test_the_reports_page_costs_the_same_however_long(admin, host, clock):
    def add(number):
        event = make_event(host)
        resolver = User.objects.create_user(username=f"resolver{number}")
        file_report(
            event,
            f"reporter{number}",
            status=EventReport.DISMISSED,
            resolved_by=resolver,
        )

    def count():
        with CaptureQueriesContext(connection) as queries:
            assert admin.get(reports_url()).status_code == 200
        return len(queries)

    add(1)
    count()
    one = count()
    for number in range(2, 7):
        add(number)

    assert count() == one


def test_reports_cannot_be_created_edited_or_deleted(admin, single):
    report = file_report(single)
    base = reports_url()
    for path in ["new/", f"edit/{report.pk}/", f"delete/{report.pk}/"]:
        assert admin.get(base + path).status_code == 404


# --- The menu ----------------------------------------------------------------


def menu(client):
    """The admin's sidebar, as the page's data holds it."""
    page = client.get(reverse("wagtailadmin_home"))
    assert page.status_code == 200
    soup = BeautifulSoup(page.content, "html.parser")
    return soup.find(id="wagtail-sidebar-props").string


def test_the_menu_shows_the_open_report_count(admin, single):
    file_report(single)
    file_report(single, "other")
    file_report(single, "done", status=EventReport.DISMISSED)

    with CaptureQueriesContext(connection) as queries:
        shown = menu(admin)

    assert "Reports (2)" in shown
    for url in [events_url("index"), reports_url(), categories_url("index")]:
        assert url in shown
    counts = [q for q in queries if "wagtail_events_eventreport" in q["sql"]]
    assert len(counts) == 1


@pytest.mark.parametrize(
    "codenames, visible",
    [
        (["add_event"], ["events"]),
        (["change_event"], ["events"]),
        (["view_eventreport"], ["reports"]),
        (["change_eventcategory"], ["categories"]),
        ([], []),
    ],
)
def test_the_menu_shows_only_what_a_user_can_open(
    clock, client, single, codenames, visible
):
    file_report(single)
    staff = staff_with(client, *codenames)

    with CaptureQueriesContext(connection) as queries:
        shown = menu(staff)

    urls = {
        "events": events_url("index"),
        "reports": reports_url(),
        "categories": categories_url("index"),
    }
    assert [name for name, url in urls.items() if f'"{url}"' in shown] == visible
    asked = [q for q in queries if "wagtail_events_eventreport" in q["sql"]]
    assert bool(asked) is ("reports" in visible)


# --- Permissions -------------------------------------------------------------


def test_the_permissions_offered_to_groups(db):
    offered = set()
    for hook in hooks.get_hooks("register_permissions"):
        offered |= {
            p.codename for p in hook() if p.content_type.app_label == "wagtail_events"
        }

    assert offered == {
        "add_event",
        "change_event",
        "view_eventreport",
        "change_eventreport",
        "add_eventcategory",
        "change_eventcategory",
        "delete_eventcategory",
    }


def pages(event, report):
    """Every admin URL with the permission that opens it, and how it is sent."""
    return {
        "events index": ("get", events_url("index"), {"add_event", "change_event"}),
        "events results": (
            "get",
            events_url("index_results"),
            {"add_event", "change_event"},
        ),
        "add": ("get", events_url("add"), {"add_event"}),
        "add post": ("post", events_url("add"), {"add_event"}),
        "history": (
            "get",
            events_url("history", event.pk),
            {"add_event", "change_event"},
        ),
        "history results": (
            "get",
            events_url("history_results", event.pk),
            {"add_event", "change_event"},
        ),
        "edit": ("get", events_url("edit", event.pk), {"change_event"}),
        "edit post": ("post", events_url("edit", event.pk), {"change_event"}),
        "remove": ("get", events_url("remove", event.pk), {"change_event"}),
        "remove post": ("post", events_url("remove", event.pk), {"change_event"}),
        "reports": ("get", reports_url(), {"view_eventreport"}),
        "dismiss": (
            "post",
            reports_url("dismiss", report.pk),
            {"change_eventreport"},
        ),
        "category add": ("get", categories_url("add"), {"add_eventcategory"}),
        "category add post": ("post", categories_url("add"), {"add_eventcategory"}),
        "category edit post": (
            "post",
            categories_url("edit", event.category_id),
            {"change_eventcategory"},
        ),
        "category delete post": (
            "post",
            categories_url("delete", event.category_id),
            {"delete_eventcategory"},
        ),
        "category index": (
            "get",
            categories_url("index"),
            {"add_eventcategory", "change_eventcategory", "delete_eventcategory"},
        ),
        "category history": (
            "get",
            categories_url("history", event.category_id),
            {"add_eventcategory", "change_eventcategory", "delete_eventcategory"},
        ),
        "category edit": (
            "get",
            categories_url("edit", event.category_id),
            {"change_eventcategory"},
        ),
        "category delete": (
            "get",
            categories_url("delete", event.category_id),
            {"delete_eventcategory"},
        ),
    }


ALL_CODENAMES = [
    "add_event",
    "change_event",
    "view_eventreport",
    "change_eventreport",
    "add_eventcategory",
    "change_eventcategory",
    "delete_eventcategory",
]


@pytest.mark.parametrize("held", ALL_CODENAMES)
def test_each_page_checks_its_own_permission(clock, client, single, held):
    report = file_report(single)
    staff = staff_with(client, held)

    for name, (method, url, needed) in pages(single, report).items():
        response = getattr(staff, method)(url)
        if held not in needed:
            assert_refused(response)
        elif name == "dismiss" and held == "change_eventreport":
            # Let in, but with no reports page to go back to.
            report.refresh_from_db()
            assert report.status == EventReport.DISMISSED
        elif name.startswith("category delete"):
            # Let in, then refused because the category has events.
            assert response["Location"] == categories_url("index")
        else:
            assert response.status_code in (200, 302), name
            assert response.get("Location") != reverse("wagtailadmin_home"), name


def test_admin_user_without_event_permission_is_refused(clock, client, single, sent):
    report = file_report(single)
    staff = staff_with(client)
    before = snapshot(single)

    for method, url, _needed in pages(single, report).values():
        assert_refused(getattr(staff, method)(url))

    report.refresh_from_db()
    assert snapshot(single) == before
    assert report.status == EventReport.OPEN
    assert sent == []
    assert Event.objects.count() == 1


def test_a_reports_viewer_is_offered_no_action(clock, client, single):
    report = file_report(single)
    staff = staff_with(client, "view_eventreport")

    content = staff.get(reports_url()).content.decode()

    assert "Spring plant market" in content
    for url in [
        reports_url("dismiss", report.pk),
        events_url("remove", single.pk),
        events_url("edit", single.pk),
    ]:
        assert url not in content


def test_an_editor_without_add_can_work_with_an_event(clock, client, single):
    staff = staff_with(client, "change_event")
    page = staff.get(events_url("edit", single.pk))

    response = staff.post(
        events_url("edit", single.pk),
        {**submitted_by(page), "title": "Renamed"},
        follow=True,
    )

    content = response.content.decode()
    assert events_url("edit", single.pk) in content
    assert events_url("add") not in content


def test_a_creator_without_change_is_offered_no_edit_link(clock, client, host):
    staff = staff_with(client, "add_event")

    response = staff.post(events_url("add"), form_data(), follow=True)

    event = Event.objects.get()
    assert events_url("edit", event.pk) not in response.content.decode()


# --- No delete ----------------------------------------------------------------


def shown_words(content):
    """The page's text and the labels its links and buttons carry."""
    soup = BeautifulSoup(content, "html.parser")
    for element in soup.find_all(["script", "style"]):
        element.decompose()
    # Not get_text(), which leaves out a <template>, where a menu may wait.
    words = [text for text in soup.find_all(string=True) if type(text) is not Comment]
    for control in soup.find_all(["a", "button", "input"]):
        words += [control.get(name, "") for name in ("aria-label", "title", "value")]
    return words


def test_there_is_no_delete_button(admin, single):
    for url in [events_url("index"), events_url("edit", single.pk)]:
        content = admin.get(url).content.decode()
        assert events_url("index") + "delete/" not in content
        assert events_url("index") + "copy/" not in content
        assert [words for words in shown_words(content) if "Delete" in words] == []


@pytest.mark.parametrize("name", ["delete", "copy", "usage", "inspect"])
def test_the_views_that_do_not_apply_have_no_url(admin, single, name):
    url = f"{events_url('index')}{name}/{single.pk}/"

    assert admin.get(url).status_code == 404
    assert admin.post(url).status_code == 404
    assert Event.objects.exists()


def test_there_is_no_bulk_delete(admin, single):
    url = reverse("wagtail_bulk_action", args=["wagtail_events", "event", "delete"])

    assert admin.post(f"{url}?id={single.pk}").status_code == 404
    assert Event.objects.exists()


# --- Categories --------------------------------------------------------------


def test_categories_are_created_edited_and_deleted(admin):
    admin.post(categories_url("add"), {"name": "Talk", "slug": "talk", "order": "3"})
    talk = EventCategory.objects.get(slug="talk")
    admin.post(
        categories_url("edit", talk.pk), {"name": "Talks", "slug": "talk", "order": "4"}
    )
    talk.refresh_from_db()
    assert (talk.name, talk.order) == ("Talks", 4)

    assert admin.get(categories_url("delete", talk.pk)).status_code == 200
    admin.post(categories_url("delete", talk.pk))

    assert not EventCategory.objects.filter(pk=talk.pk).exists()


def test_a_category_with_events_is_not_deleted(admin, single):
    url = categories_url("delete", single.category_id)

    for response in [admin.get(url, follow=True), admin.post(url, follow=True)]:
        assert response.redirect_chain[-1][0] == categories_url("index")
        assert "has events" in shown_messages(response)
    assert EventCategory.objects.filter(pk=single.category_id).exists()


def test_a_category_claims_no_usage(admin, single):
    pk = single.category_id
    usage = f"{categories_url('index')}usage/{pk}/"

    for url in [categories_url("edit", pk), categories_url("index")]:
        content = admin.get(url).content.decode()
        assert usage not in content
        assert "0 times" not in content
    assert admin.get(usage).status_code == 404

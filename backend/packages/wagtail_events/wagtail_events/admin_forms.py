"""The admin's event form. It has no model fields: it maps to ``EventData``
and writes through ``services``, so the admin follows the API's rules."""

import hashlib
import json
from dataclasses import replace
from functools import cache
from typing import Any
from zoneinfo import available_timezones

from django import forms
from django.conf import settings
from django.contrib.auth import get_user_model
from django.core.validators import MaxLengthValidator
from django.utils.dates import WEEKDAYS
from django.utils.translation import gettext
from django.utils.translation import gettext_lazy as _

from .form_mapping import MESSAGES, event_data, input_name, stored_values
from .models import Event, EventCategory
from .places import COUNTRIES, REGIONS
from .services import (
    DailyLimitReached,
    EventData,
    EventError,
    create_event,
    update_event,
)


class Unchanged(Exception):
    """The form holds what is stored, so there is nothing to write."""


class Stale(Exception):
    """The event was changed after the form was loaded from it."""


def _version(stored: dict[str, Any]) -> str:
    """A token for the values a form was loaded from. ``updated_at`` would not
    do: it also moves for writes the form neither shows nor replaces."""
    values = {**stored, "category": stored["category"].pk}
    text = json.dumps(values, sort_keys=True, default=str)
    return hashlib.sha256(text.encode()).hexdigest()


@cache
def _zone_names() -> list[str]:
    # "localtime" and "Factory" are of the server's own files, not places.
    return sorted(available_timezones() - {"localtime", "Factory"})


def _zone_choices(names: list[str]) -> list:
    return [("", "---------"), *((name, name) for name in names)]


def _model_length(name: str) -> int:
    length: int = Event._meta.get_field(name).max_length  # type: ignore[union-attr,assignment]
    return length


def _line(name: str, label, **kwargs) -> forms.CharField:
    return forms.CharField(label=label, max_length=_model_length(name), **kwargs)


def _day(label, **kwargs) -> forms.DateField:
    widget = forms.DateInput(attrs={"type": "date"}, format="%Y-%m-%d")
    return forms.DateField(label=label, widget=widget, **kwargs)


def _clock_time(label) -> forms.TimeField:
    widget = forms.TimeInput(attrs={"type": "time"}, format="%H:%M")
    return forms.TimeField(label=label, widget=widget, required=False)


def _region_choices() -> list:
    """Regions by country, each valued with its ISO 3166-2 code: several
    countries share a suffix."""
    return [("", "---------")] + [
        (
            COUNTRIES[country],
            [(f"{country}-{code}", name) for code, name in regions.items()],
        )
        for country, regions in REGIONS.items()
    ]


def _as_typed(name: str, value: str) -> str:
    """``value`` as a browser sends it back from the form, so that line breaks
    alone are not a change."""
    newline = "\n" if name == "description" else ""
    value = value.replace("\r\n", "\n").replace("\r", "\n")
    return value.replace("\n", newline).strip()


class EventAdminForm(forms.Form):
    """``instance`` is None to create an event and the event to edit one."""

    title = _line("title", _("Title"))
    category = forms.ModelChoiceField(
        label=_("Category"), queryset=EventCategory.objects.all()
    )
    host = forms.CharField(
        label=_("Host"),
        max_length=254,
        help_text=_("The exact username of an active account."),
    )
    description = forms.CharField(
        label=_("Description"), widget=forms.Textarea, required=False
    )
    venue_name = _line("venue_name", _("Venue name"), required=False)
    address = _line("address", _("Address"), required=False)
    city = _line("city", _("City"), required=False)
    region = forms.ChoiceField(
        label=_("Province or state"), choices=_region_choices, required=False
    )
    country = forms.ChoiceField(
        label=_("Country"),
        choices=[("", "---------"), *COUNTRIES.items()],
        required=False,
    )
    online_url = _line("online_url", _("Online link"), required=False)
    external_url = _line("external_url", _("Website"), required=False)
    timezone = forms.ChoiceField(
        label=_("Time zone"),
        help_text=_("The dates and times below are in this zone."),
    )
    all_day = forms.BooleanField(
        label=_("All day"), required=False, help_text=_("Times are then ignored.")
    )
    start_date = _day(_("Start date"))
    start_time = _clock_time(_("Start time"))
    end_date = _day(_("End date"), help_text=_("For an all-day event, the last day."))
    end_time = _clock_time(_("End time"))
    repeat_interval = forms.TypedChoiceField(
        label=_("Repeats"), choices=Event.REPEAT_CHOICES, coerce=int, initial=0
    )
    repeat_weekdays = forms.TypedMultipleChoiceField(
        label=_("Repeats on"),
        choices=list(WEEKDAYS.items()),
        coerce=int,
        required=False,
        widget=forms.CheckboxSelectMultiple,
    )
    repeat_until = _day(_("Repeats until"), required=False)
    # Not a CharField: whatever is posted must reach the comparison.
    version = forms.Field(widget=forms.HiddenInput, required=False)

    def __init__(self, *args, instance: Event | None = None, actor, **kwargs):
        super().__init__(*args, **kwargs)
        self.instance = instance
        self.actor = actor
        # What the service judged and, for an edit, what it replaces: for
        # naming the input of a refusal.
        self.submitted: EventData | None = None
        self.stored: dict[str, Any] | None = None
        zones = _zone_names()
        if instance is None:
            if settings.TIME_ZONE in zones:
                self.initial.setdefault("timezone", settings.TIME_ZONE)
        else:
            self._show(instance)
            if instance.timezone not in zones:
                zones = [*zones, instance.timezone]
        zone_field: forms.ChoiceField = self.fields["timezone"]  # type: ignore[assignment]
        zone_field.choices = _zone_choices(zones)

    def _show(self, event: Event) -> None:
        values = stored_values(event)
        self.initial["version"] = _version(values)
        repeat = values.pop("repeat")
        self.initial.update(values)
        self.initial["category"] = event.category_id
        if event.region:
            self.initial["region"] = f"{event.country}-{event.region}"
        self.initial["repeat_interval"] = event.repeat_interval
        if repeat:
            self.initial["repeat_weekdays"] = repeat["weekdays"]
            self.initial["repeat_until"] = repeat["until"]
        host = self.fields["host"]
        host.disabled = True
        host.help_text = ""
        self.initial["host"] = (
            event.host.get_username() if event.host else gettext("Deleted account")
        )

    def clean_host(self):
        if self.instance is not None:
            return self.cleaned_data["host"]
        users = get_user_model()
        host = users._default_manager.filter(
            **{users.USERNAME_FIELD: self.cleaned_data["host"], "is_active": True}
        ).first()
        if host is None:
            raise forms.ValidationError(_("No active account has this username."))
        return host

    def clean_description(self):
        value = self.cleaned_data["description"].replace("\r\n", "\n")
        # Counted as stored: a browser sends each line break as two characters.
        limit = _model_length("description")
        MaxLengthValidator(limit)(value)
        return value

    def clean(self):
        super().clean()
        values = self.cleaned_data
        if values.get("region") and values.get("country") == "":
            self.add_error(
                "country", _("Choose the country of this province or state.")
            )
        return values

    def save(self) -> Event:
        """Create or edit through the services. Raises ``EventError`` when they
        refuse, ``Stale`` when the event changed since the form was loaded and
        ``Unchanged`` when an edit changes nothing."""
        if self.instance is None:
            event, _created = create_event(self.cleaned_data["host"], self._data)
            return event
        return update_event(self.instance, self._edit, actor=self.actor)

    def add_service_error(self, error: EventError) -> None:
        name = input_name(error, self.submitted, self.stored)
        if name is not None:
            name = name.replace(".", "_")
        if isinstance(error, DailyLimitReached):
            message = _("This host has created too many events today.")
        else:
            message = MESSAGES.get(error.code, MESSAGES["invalid"])
        self.add_error(name if name in self.fields else None, message)

    def _edit(self, locked: Event) -> EventData:
        self.stored = stored_values(locked)
        # On the locked row, so that no edit can slip in after the comparison.
        if self.cleaned_data["version"] != _version(self.stored):
            raise Stale
        data = self._data()
        if _comparable(data) == _comparable(event_data(self.stored)):
            raise Unchanged
        return data

    def _data(self) -> EventData:
        values = dict(self.cleaned_data)
        values["region"] = values["region"].removeprefix(f"{values['country']}-")
        if self.stored is not None:
            for name, value in values.items():
                old = self.stored.get(name)
                if isinstance(old, str) and _as_typed(name, old) == _as_typed(
                    name, value
                ):
                    values[name] = old
        values["repeat"] = None
        if values["repeat_interval"]:
            values["repeat"] = {
                "interval": values["repeat_interval"],
                "weekdays": values["repeat_weekdays"],
                "until": values["repeat_until"],
            }
        self.submitted = event_data(values)
        return self.submitted


def _comparable(data: EventData) -> EventData:
    rule = data.rule
    if rule is None:
        return data
    return replace(data, rule=replace(rule, weekdays=tuple(sorted(rule.weekdays))))

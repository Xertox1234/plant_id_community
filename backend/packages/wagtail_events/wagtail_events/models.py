"""The events data model. All writes and business rules live in services."""

import uuid

from django.conf import settings
from django.core.validators import URLValidator
from django.db import models
from django.db.models import F, Q
from django.utils.crypto import get_random_string
from django.utils.text import slugify
from django.utils.translation import gettext_lazy as _
from wagtail.images import get_image_model_string

from .places import city_key

SLUG_MAX_LENGTH = 120
SLUG_SUFFIX_LENGTH = 6
CITY_KEY_MAX_LENGTH = 255
http_url = URLValidator(schemes=["http", "https"])


class EventCategory(models.Model):
    name = models.CharField(max_length=60, unique=True)
    slug = models.SlugField(max_length=60, unique=True)
    order = models.PositiveIntegerField(default=0)

    class Meta:
        ordering = ["order", "name"]
        verbose_name_plural = "event categories"

    def __str__(self):
        return self.name


class Event(models.Model):
    LIVE = "live"
    CANCELLED = "cancelled"
    REMOVED = "removed"
    STATUS_CHOICES = [
        (LIVE, _("Live")),
        (CANCELLED, _("Cancelled")),
        (REMOVED, _("Removed")),
    ]
    REPEAT_CHOICES = [
        (0, _("Does not repeat")),
        (1, _("Every week")),
        (2, _("Every two weeks")),
    ]

    uuid = models.UUIDField(default=uuid.uuid4, unique=True, editable=False)
    # Set once, on first save: the title plus six random characters.
    slug = models.SlugField(max_length=SLUG_MAX_LENGTH, unique=True, blank=True)
    # NULL once the host's account is deleted.
    host = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="hosted_events",
    )
    title = models.CharField(max_length=120)
    description = models.TextField(max_length=10_000, blank=True)
    category = models.ForeignKey(
        EventCategory, on_delete=models.PROTECT, related_name="events"
    )
    cover = models.ForeignKey(
        get_image_model_string(),
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="+",
    )

    venue_name = models.CharField(max_length=120, blank=True)
    address = models.CharField(max_length=200, blank=True)
    city = models.CharField(max_length=80, blank=True)
    # ISO 3166-2 suffix and country code; see places.
    region = models.CharField(max_length=3, blank=True)
    country = models.CharField(max_length=2, blank=True)
    city_key = models.CharField(
        max_length=CITY_KEY_MAX_LENGTH, blank=True, editable=False, db_index=True
    )
    online_url = models.URLField(max_length=500, blank=True, validators=[http_url])
    external_url = models.URLField(max_length=500, blank=True, validators=[http_url])

    # IANA zone name; dates are computed from local wall time in this zone.
    timezone = models.CharField(max_length=64)
    all_day = models.BooleanField(default=False)
    repeat_interval = models.PositiveSmallIntegerField(
        choices=REPEAT_CHOICES, default=0
    )
    repeat_weekdays = models.JSONField(default=list, blank=True)  # Monday is 0
    repeat_until = models.DateField(null=True, blank=True)
    # Naive local wall times as ISO strings, so no zone is ever implied.
    first_start = models.CharField(max_length=19)
    first_end = models.CharField(max_length=19)

    status = models.CharField(max_length=16, choices=STATUS_CHOICES, default=LIVE)
    # The creator's idempotency key, so a retried create makes one event.
    client_key = models.UUIDField(null=True, blank=True)
    erase_after = models.DateTimeField(null=True, blank=True)
    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        constraints = [
            models.CheckConstraint(
                condition=Q(venue_name__gt="") | Q(online_url__gt=""),
                name="events_event_venue_or_online",
            ),
            # NULL hosts are distinct from each other, so deleting hosts can
            # never collide on this.
            models.UniqueConstraint(
                fields=["host", "client_key"],
                condition=Q(client_key__isnull=False),
                name="uniq_events_host_client_key",
            ),
        ]
        indexes = [
            models.Index(fields=["status", "city_key"], name="events_status_city_idx")
        ]

    def __str__(self):
        return self.title

    @property
    def is_online(self) -> bool:
        """Online only: there is no place to travel to. An event with any part
        of a place has a city (services check it)."""
        return bool(self.online_url) and not self.city

    def save(self, *args, **kwargs):
        if not self.slug:
            self.slug = self._new_slug()
        self.city_key = (
            city_key(self.country, self.region, self.city)[:CITY_KEY_MAX_LENGTH]
            if self.city.strip()
            else ""
        )
        update_fields = kwargs.get("update_fields")
        if update_fields is not None and {"city", "region", "country"} & set(
            update_fields
        ):
            kwargs["update_fields"] = {*update_fields, "city_key"}
        super().save(*args, **kwargs)

    def _new_slug(self) -> str:
        # The suffix is always there, so no title can take a route like "new".
        room = SLUG_MAX_LENGTH - SLUG_SUFFIX_LENGTH - 1
        base = slugify(self.title)[:room].rstrip("-") or "event"
        suffix = get_random_string(
            SLUG_SUFFIX_LENGTH, "abcdefghijklmnopqrstuvwxyz0123456789"
        )
        return f"{base}-{suffix}"


class EventDate(models.Model):
    """One occurrence of an event, stored in UTC."""

    uuid = models.UUIDField(default=uuid.uuid4, unique=True, editable=False)
    event = models.ForeignKey(Event, on_delete=models.CASCADE, related_name="dates")
    local_date = models.DateField()
    starts_at = models.DateTimeField()
    ends_at = models.DateTimeField()
    cancelled_at = models.DateTimeField(null=True, blank=True)
    # Cancelled because a repeat-rule edit dropped the day, so it may return.
    cancelled_by_rule = models.BooleanField(default=False)
    # Cancelled with the whole event, so it comes back with it. ``db_default``
    # here and below: during a deploy the previous release inserts dates without
    # these three columns.
    cancelled_with_event = models.BooleanField(default=False, db_default=False)
    # The event's place changed while this date was cancelled. Those attending
    # were not told, so the notice that it is back on says so.
    place_changed_while_off = models.BooleanField(default=False, db_default=False)
    # The same for the times stored here. Those of a date without times of its own
    # are not touched while it is off: they change as it is put back on.
    time_changed_while_off = models.BooleanField(default=False, db_default=False)
    note = models.CharField(max_length=140, blank=True)
    # The host changed this date's time by hand; series edits leave it alone.
    time_overridden = models.BooleanField(default=False)

    class Meta:
        constraints = [
            models.UniqueConstraint(
                fields=["event", "local_date"], name="uniq_events_date_per_day"
            ),
            models.CheckConstraint(
                condition=Q(ends_at__gt=F("starts_at")),
                name="events_date_ends_after_start",
            ),
        ]
        indexes = [
            models.Index(fields=["starts_at", "id"], name="events_date_start_idx"),
            models.Index(fields=["ends_at"], name="events_date_end_idx"),
        ]

    def __str__(self):
        return f"event {self.event_id} on {self.local_date}"


class Attendance(models.Model):
    """One member's reply for one date. Counts are computed from these rows."""

    ATTENDING = "attending"
    NOT_ATTENDING = "not_attending"
    STATUS_CHOICES = [
        (ATTENDING, _("Attending")),
        (NOT_ATTENDING, _("Not attending")),
    ]

    event_date = models.ForeignKey(
        EventDate, on_delete=models.CASCADE, related_name="attendances"
    )
    user = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.CASCADE,
        related_name="event_replies",
    )
    status = models.CharField(max_length=16, choices=STATUS_CHOICES)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        constraints = [
            models.UniqueConstraint(
                fields=["event_date", "user"], name="uniq_events_reply_per_user"
            )
        ]

    def __str__(self):
        return f"user {self.user_id} {self.status} date {self.event_date_id}"


class EventReport(models.Model):
    SPAM = "spam"
    WRONG_INFO = "wrong_info"
    UNSAFE = "unsafe"
    OTHER = "other"
    REASON_CHOICES = [
        (SPAM, _("Spam")),
        (WRONG_INFO, _("Wrong information")),
        (UNSAFE, _("Unsafe")),
        (OTHER, _("Other")),
    ]

    OPEN = "open"
    DISMISSED = "dismissed"
    REMOVED = "removed"
    STATUS_CHOICES = [
        (OPEN, _("Open")),
        (DISMISSED, _("Dismissed")),
        (REMOVED, _("Event removed")),
    ]

    event = models.ForeignKey(Event, on_delete=models.CASCADE, related_name="reports")
    # NULL once the reporter's account is deleted: the report outlives them.
    reporter = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="filed_event_reports",
    )
    reason = models.CharField(max_length=16, choices=REASON_CHOICES)
    detail = models.TextField(max_length=1000, blank=True)
    status = models.CharField(max_length=16, choices=STATUS_CHOICES, default=OPEN)
    resolved_by = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="+",
    )
    resolved_at = models.DateTimeField(null=True, blank=True)
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        ordering = ["-created_at"]
        constraints = [
            models.UniqueConstraint(
                fields=["event", "reporter"],
                condition=Q(status="open"),
                name="uniq_events_open_report",
            )
        ]

    def __str__(self):
        return f"{self.reason} report on event {self.event_id}"

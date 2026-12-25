"""An event's forum thread. The only code that writes to both the events and
the forum package."""

from __future__ import annotations

from django.contrib.auth import get_user_model
from django.core.exceptions import ValidationError as InvalidValue
from django.core.validators import validate_slug
from django.db import transaction
from django.utils import timezone
from django.utils.html import linebreaks
from rest_framework.exceptions import APIException, ValidationError
from rest_framework.request import Request
from wagtail_events.models import Event
from wagtail_forum.api.sanitize import validate_forum_body
from wagtail_forum.api.views import _enforce_forum_write, _get_board
from wagtail_forum.models import Forum
from wagtail_forum.services.forum_permissions import POST
from wagtail_forum.services.topics import create_topic, submit_topic

from .constants import THREAD_BLANK_BODY, THREAD_FORUM_REFUSED
from .models import EventThread


class ThreadRefused(Exception):
    """The event cannot have a thread now: ``not_live`` or ``event_over``."""

    def __init__(self, code: str) -> None:
        super().__init__(code)
        self.code = code


def forum_to_post_in(request: Request, slug: object) -> Forum:
    """The forum ``slug`` names, if the member may start a topic there. Asks the
    forum's own view checks, and answers every refusal alike."""
    refused = ValidationError({"forum": [THREAD_FORUM_REFUSED]})
    if not isinstance(slug, str):
        raise refused
    try:
        # PostgreSQL would raise on a NUL.
        validate_slug(slug)
        board: Forum = _get_board(slug, request)
        _enforce_forum_write(request, board, POST)
    except (InvalidValue, APIException):
        raise refused from None
    return board


def opening_body(description: str) -> list[dict]:
    """The first post: the description as typed, in one block, since the forum
    limits how many blocks a post has."""
    text = description.strip() or THREAD_BLANK_BODY
    return [{"type": "paragraph", "value": linebreaks(text, autoescape=True)}]


def start_thread(event: Event, board: Forum, request: Request) -> EventThread:
    """The event's thread, started in ``board`` if it has none. The caller has
    checked that the member is the host and may post in ``board``. Never call it
    inside a transaction: it may fetch pages, and it submits after its own commit.

    Raises ``ThreadRefused``, or the forum's ``ValidationError`` for a
    description it does not take."""
    user = request.user
    if user.pk is None or user.pk != event.host_id:
        raise ValueError("Only the event's host can start its thread.")
    existing = EventThread.objects.filter(event=event).first()
    if existing is not None:
        return existing
    # Before any lock: it may fetch link previews.
    body = validate_forum_body(
        opening_body(event.description), {user.pk}, user=user, request=request
    )
    with transaction.atomic(durable=True):
        # The member first, as when their account is erased: the new topic points
        # at them, so the other order could deadlock. NO KEY as in create_event.
        author = get_user_model().objects.select_for_update(no_key=True).get(pk=user.pk)
        event = Event.objects.select_for_update().get(pk=event.pk)
        existing = EventThread.objects.filter(event=event).first()
        if existing is not None:
            return existing
        if event.status != Event.LIVE:
            raise ThreadRefused("not_live")
        if not event.dates.filter(ends_at__gt=timezone.now()).exists():
            raise ThreadRefused("event_over")
        topic, opening = create_topic(
            author=author,
            board=board,
            title=event.title,
            # Unique, so events with one title do not use up the forum's few tries
            # at a free slug.
            slug=event.slug,
            body=body,
        )
        link = EventThread.objects.create(event=event, topic=topic)
    submit_topic(opening, author)
    # Publishing wrote to rows of its own.
    topic.refresh_from_db()
    return link

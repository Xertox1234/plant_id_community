"""Starting a topic: the draft rows (:func:`create_topic`) and then moderation
(:func:`submit_topic`). The API view calls both, and so can another caller that
must create inside its own transaction and submit after it commits. Permissions,
input validation and idempotency are the caller's job.
"""

from __future__ import annotations

import logging
from collections.abc import Sequence

from django.contrib.auth.models import AbstractBaseUser
from django.db import IntegrityError, transaction

from ..blocks import ForumBodyBlock
from ..constants import MAX_SLUG_ATTEMPTS
from ..models import (
    Forum,
    ForumIdentificationAttachment,
    Poll,
    PollOption,
    Post,
    Topic,
)
from ..workflow import submit_for_moderation

logger = logging.getLogger("wagtail_forum")


class SlugUnavailable(Exception):
    """Every slug candidate for a new topic was taken."""


def create_topic(
    *,
    author: AbstractBaseUser,
    board: Forum,
    title: str,
    slug: str,
    body: list[dict],
    tags: Sequence[str] = (),
    identification: dict | None = None,
    poll: dict | None = None,
) -> tuple[Topic, Post]:
    """Create the draft topic + opening post atomically (born live=False).

    ``body``, ``identification`` and ``poll`` are already validated.

    A taken slug is auto-suffixed instead of failing: the unique constraint
    also covers DRAFT topics, so a conflict response would leak a hidden
    draft's existence (audit L4). Each attempt runs in its own transaction
    so an IntegrityError can't poison an outer atomic block. Raises
    :class:`SlugUnavailable` after ``MAX_SLUG_ATTEMPTS``.

    CAVEAT (audit M6): the ``except IntegrityError`` now also covers the
    identification insert. If the referenced image row is deleted between
    ``validate_image_id``'s existence check and this insert, the FK
    violation is retried as if it were a slug clash and the caller
    eventually gets "could not allocate a unique slug" rather than a bad
    image reference. Accepted: the race window is tiny, each attempt rolls
    back cleanly so no orphan rows survive, and narrowing the catch costs
    more churn than the confusing-but-rare message is worth.
    """
    for attempt in range(MAX_SLUG_ATTEMPTS):
        if attempt == 0:
            slug_try = slug
        else:
            # Truncate so base+suffix fits SlugField(max_length=255) —
            # Postgres raises DataError (500) past it; SQLite won't.
            suffix = f"-{attempt + 1}"
            slug_try = f"{slug[: 255 - len(suffix)]}{suffix}"
        try:
            with transaction.atomic():
                topic = Topic(
                    board=board,
                    title=title,
                    slug=slug_try,
                    author=author,  # type: ignore[misc]  # any host user
                    live=False,
                )
                topic.save()
                # Tags are an M2M — they need the topic's PK, so they are set
                # after save() but inside the same transaction as the topic +
                # opening post (audit M5).
                if tags:
                    topic.tags.set(tags)
                opening = Post(
                    topic=topic,
                    author=author,  # type: ignore[misc]
                    is_opening_post=True,
                    body=ForumBodyBlock().to_python(body),
                    live=False,
                )
                opening.save()
                # The plant-ID snapshot (audit M6), inside the same
                # transaction as the topic + opening post: a topic whose
                # attachment failed to write would render as an ordinary
                # question, silently losing the thing it was asked about.
                if identification:
                    ForumIdentificationAttachment.objects.create(
                        topic=topic,
                        image_id=identification.get("image_id"),
                        provider=identification.get("provider", ""),
                        candidates=identification["candidates"],
                        identification_result_id=identification.get(
                            "identification_result_id", ""
                        ),
                    )
                if poll:
                    row = Poll.objects.create(
                        topic=topic,
                        question=poll["question"],
                        closes_at=poll.get("closes_at"),
                        max_choices=poll["max_choices"],
                    )
                    # bulk_create so a 10-option poll costs ONE insert, not
                    # ten, inside the topic-create transaction. `order` is
                    # the submitted position — the composer's list order is
                    # the author's intended display order.
                    PollOption.objects.bulk_create(
                        [
                            PollOption(poll=row, text=text, order=index)
                            for index, text in enumerate(poll["options"])
                        ]
                    )
            return topic, opening
        except IntegrityError:
            continue
    raise SlugUnavailable(slug)


def submit_topic(opening: Post, user: AbstractBaseUser) -> str:
    """Route a new topic's opening post through moderation: ``"published"`` or
    ``"pending"``.

    Call it OUTSIDE the creation transaction. A pluggable spam backend can
    raise; the draft is already live=False, so never fail the caller — leave it
    as a pending draft for a moderator.
    """
    try:
        status: str = submit_for_moderation(opening, user)
        return status
    except Exception:
        logger.exception(
            "[ERROR] submit_for_moderation failed for post %s; left as draft",
            opening.pk,
        )
        return "pending"

"""Taking an erased member's words and names out of the staff logs: Wagtail's
``ModelLogEntry`` and the Django admin's ``LogEntry``.

A row stays, with who did what and when. Its text goes: the label is the
object's title or name, and the rest can quote it. (django-auditlog's rows are
deleted instead, see ``deletion.py``.)
"""

from __future__ import annotations

from collections.abc import Iterable
from typing import TYPE_CHECKING, Any

from django.contrib.admin.models import LogEntry
from django.contrib.contenttypes.models import ContentType
from django.db.models import Model, QuerySet
from django.db.models.deletion import Collector

from .constants import DELETED_LOG_LABEL, ERASE_LOGENTRY_CHUNK_SIZE

if TYPE_CHECKING:
    from wagtail_forum.models import Post, Topic

    from .models import User

# In a log row's data: the member whose words it holds.
AUTHOR_KEY = "erase_with_user"


def note_deleted_author(instance: Post | Topic) -> None:
    """Write the author of a topic or post being deleted into its log rows.

    Nothing else ties those rows to the author once the object is gone, and the
    staff history keeps the title until the author's account is erased. A post
    held for a report has lost its author already: its rows are emptied now."""
    from wagtail.models import ModelLogEntry
    from wagtail_forum.models import Post

    rows = ModelLogEntry.objects.for_instance(instance)
    if isinstance(instance, Post):
        # Its label is made of ids; only the data can quote it.
        rows = rows.exclude(data={})
        if instance.author_id is None:
            if instance.erase_after is not None:
                rows.update(data={})
            return
    if instance.author_id is None:
        return
    for row in rows:
        row.data = {**row.data, AUTHOR_KEY: instance.author_id}
        # Not save(), which validates the whole row again.
        ModelLogEntry.objects.filter(pk=row.pk).update(data=row.data)


def blank_deleted_content(user: User) -> None:
    """Blank the log rows of the topics and posts ``user`` wrote that were
    deleted before now."""
    from wagtail.models import ModelLogEntry
    from wagtail_forum.models import Topic

    rows = ModelLogEntry.objects.filter(**{f"data__{AUTHOR_KEY}": user.pk})
    topic_type = ContentType.objects.get_for_model(Topic)
    rows.filter(content_type=topic_type).update(label=DELETED_LOG_LABEL)
    rows.update(data={})


def blank_owned_objects(collector: Collector) -> None:
    """Blank the log rows of every object ``collector`` is about to delete: the
    account itself, its profile, garden, collections and so on."""
    from wagtail.models import ModelLogEntry

    logged = set(
        ModelLogEntry.objects.order_by().values_list("content_type", flat=True)
    ) | set(LogEntry.objects.order_by().values_list("content_type", flat=True))
    for model, pks in _collected(collector):
        content_type = ContentType.objects.get_for_model(model)
        if content_type.pk not in logged:
            continue
        ids = [str(pk) for pk in pks]
        for start in range(0, len(ids), ERASE_LOGENTRY_CHUNK_SIZE):
            chunk = ids[start : start + ERASE_LOGENTRY_CHUNK_SIZE]
            ModelLogEntry.objects.filter(
                content_type=content_type, object_id__in=chunk
            ).update(label=DELETED_LOG_LABEL, data={})
            LogEntry.objects.filter(
                content_type=content_type, object_id__in=chunk
            ).update(object_repr=DELETED_LOG_LABEL, change_message="")


def _collected(collector: Collector) -> Iterable[tuple[type[Model], Iterable[Any]]]:
    for model, instances in collector.data.items():
        yield model, [instance.pk for instance in instances]
    # Rows no signal or cascade needs, which Django deletes unread.
    for rows in collector.fast_deletes:
        if isinstance(rows, QuerySet):
            yield rows.model, rows.values_list("pk", flat=True)

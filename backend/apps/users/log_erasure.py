"""Taking an erased member's words and names out of the staff logs: Wagtail's
``ModelLogEntry`` and the Django admin's ``LogEntry``.

A row stays, with who did what and when. Its text goes: the label is the
object's title or name, and the rest can quote it. (django-auditlog's rows are
deleted instead, see ``deletion.py``.)
"""

from __future__ import annotations

from collections.abc import Iterable
from typing import Any

from django.contrib.admin.models import LogEntry
from django.contrib.auth import get_user_model
from django.contrib.contenttypes.models import ContentType
from django.db import router
from django.db.models import CASCADE, ForeignObjectRel, Model, QuerySet
from django.db.models.deletion import Collector

from .constants import DELETED_LOG_LABEL, ERASE_LOGENTRY_CHUNK_SIZE

# In a log row's data: the member whose words it holds.
OWNER_KEY = "erase_with_user"


def note_deleted_owner(instance: Model, owner_id: int | None) -> None:
    """Write whose words they hold into the log rows of a topic, post, photo or
    profile being deleted.

    Nothing else ties those rows to the member once the object is gone, and the
    staff history keeps the text until their account is erased. It goes now if
    there is no account to wait for: a held post or its photo has lost its owner
    already, and staff may delete what they loaded before an erasure."""
    from wagtail.models import ModelLogEntry

    rows = ModelLogEntry.objects.for_instance(instance)
    if (
        owner_id is None
        or not get_user_model()._base_manager.filter(pk=owner_id).exists()
    ):
        _blank(rows)
        return
    for row in rows:
        row.data = {**row.data, OWNER_KEY: owner_id}
        # Not save(), which validates the whole row again.
        ModelLogEntry.objects.filter(pk=row.pk).update(data=row.data)


def blank_deleted_content(user_id: int) -> None:
    """Blank the log rows of what ``user_id`` wrote or uploaded that was deleted
    before now.

    Call it after the account's own delete, in the same transaction. That delete
    waits for a staff delete already under way, whose rows are only then seen."""
    from wagtail.models import ModelLogEntry

    _blank(ModelLogEntry.objects.filter(**{f"data__{OWNER_KEY}": user_id}))


def _blank(rows: QuerySet[Any]) -> None:
    """Empty these ``ModelLogEntry`` rows. A post's label is made of ids, and
    stays."""
    from wagtail_forum.models import Post

    post_type = ContentType.objects.get_for_model(Post)
    rows.exclude(content_type=post_type).update(label=DELETED_LOG_LABEL)
    rows.update(data={})


def blank_admin_rows(instance: Model) -> None:
    """Blank the Django admin's log rows of one deleted object. They have no
    place to note an owner in, so the text cannot wait for the account to go."""
    LogEntry.objects.filter(
        content_type=ContentType.objects.get_for_model(instance),
        object_id=str(instance.pk),
    ).update(object_repr=DELETED_LOG_LABEL, change_message="")


def models_deleted_with_a_user() -> set[type[Model]]:
    """Every model a user's deletion cascades to, however many hops away."""
    found: set[type[Model]] = set()
    pending: list[type[Model]] = [get_user_model()]
    while pending:
        for field in pending.pop()._meta.get_fields(include_hidden=True):
            if not isinstance(field, ForeignObjectRel) or field.on_delete != CASCADE:
                continue
            model = field.related_model
            if model not in found:
                found.add(model)
                pending.append(model)
    return found


def blank_owned_objects(user: Model) -> Collector:
    """Blank the log rows of every object ``user.delete()`` will delete: the
    account itself, its profile, garden, collections and so on. Returns the
    ``Collector`` that lists them."""
    from wagtail.models import ModelLogEntry

    collector = Collector(using=router.db_for_write(type(user)))
    collector.collect([user])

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
    return collector


def _collected(collector: Collector) -> Iterable[tuple[type[Model], Iterable[Any]]]:
    for model, instances in collector.data.items():
        yield model, [instance.pk for instance in instances]
    # Rows no signal or cascade needs, which Django deletes unread.
    for rows in collector.fast_deletes:
        if isinstance(rows, QuerySet):
            yield rows.model, rows.values_list("pk", flat=True)

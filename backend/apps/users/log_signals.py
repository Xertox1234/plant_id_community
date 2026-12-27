"""Keep a member's words out of the staff logs once an object of theirs is
deleted (see ``log_erasure``). Connected from ``UsersConfig.ready``."""

from typing import Any

from django.contrib import admin
from django.contrib.auth import get_user_model
from django.db.models import Model
from django.db.models.signals import post_delete
from wagtail.images import get_image_model
from wagtail_forum.models import ForumProfile, Post, Topic

from .log_erasure import (
    blank_admin_rows,
    models_deleted_with_a_user,
    note_deleted_owner,
)

# What Wagtail's admin deletes and logs, with the field that names its owner.
_OWNER_FIELDS: dict[type[Model], str] = {
    Topic: "author_id",
    Post: "author_id",
    ForumProfile: "user_id",
    get_image_model(): "uploaded_by_user_id",
}


def _note_owner(sender: type[Model], instance: Model, **kwargs: Any) -> None:
    note_deleted_owner(instance, getattr(instance, _OWNER_FIELDS[sender]))


def _blank_admin_rows(
    sender: type[Model], instance: Model, origin: Any = None, **kwargs: Any
) -> None:
    # An account's deletion has blanked them all at once.
    if not isinstance(origin, get_user_model()):
        blank_admin_rows(instance)


def connect() -> None:
    for model in _OWNER_FIELDS:
        post_delete.connect(
            _note_owner, sender=model, dispatch_uid=f"staff_logs.owner.{model.__name__}"
        )
    # Only these: a receiver stops Django deleting a model's rows in one query.
    named = models_deleted_with_a_user() | {get_image_model()}
    for model in named & set(admin.site._registry):
        post_delete.connect(
            _blank_admin_rows,
            sender=model,
            dispatch_uid=f"staff_logs.admin.{model._meta.label}",
        )

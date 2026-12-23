"""The answers this app gives the events package (the WAGTAILEVENTS_* hooks in
settings)."""

from typing import Any

from apps.users.models import User
from django.http import HttpRequest
from wagtail_forum.api.serializers import serialize_forum_author
from wagtail_forum.models import UserBlock


def can_create(user: User) -> bool:
    """Premium members publish events; staff count as premium."""
    return user.has_premium_access()


def hidden_user_ids(viewer: User) -> set[int]:
    """The members ``viewer`` blocked. Mutes hide nothing."""
    blocks = UserBlock.objects.filter(blocker=viewer)
    return set(blocks.values_list("blocked_id", flat=True))


def hidden_by_user_ids(viewer: User) -> set[int]:
    """The members who blocked ``viewer``: as in the forum's member search,
    neither finds the other's name among an event's attendees."""
    blocks = UserBlock.objects.filter(blocked=viewer)
    return set(blocks.values_list("blocker_id", flat=True))


def member_card(user: User | None, request: HttpRequest) -> dict[str, Any]:
    """A member as the forum shows them, without their standing there. ``user``
    is None once their account is deleted."""
    author = serialize_forum_author(user, request)
    return {
        "username": author["username"],
        "display_name": author["display_name"],
        "avatar_url": author["avatar"],
    }

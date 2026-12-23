"""Who may write through the API. The services never check permission."""

from rest_framework.permissions import BasePermission

from ..conf import resolve_callable
from ..models import Event


def can_create(user) -> bool:
    """Whether the host app lets ``user`` publish a new event."""
    if not user.is_authenticated:
        return False
    hook = resolve_callable("CAN_CREATE")
    return hook is None or bool(hook(user))


def can_manage(user, event: Event) -> bool:
    """The host, or staff with the permission the admin asks for to edit or
    remove an event. An event whose host is gone is staff's alone."""
    if not user.is_authenticated:
        return False
    if event.host_id is not None and event.host_id == user.pk:
        return True
    # In this order: the permission costs queries, which a member never needs.
    return user.is_staff and bool(user.has_perm("wagtail_events.change_event"))


class CanCreateEvent(BasePermission):
    """For creating only: a member who may no longer create keeps their
    events."""

    def has_permission(self, request, view):
        return can_create(request.user)


class IsHostOrStaff(BasePermission):
    def has_object_permission(self, request, view, obj):
        return can_manage(request.user, obj)

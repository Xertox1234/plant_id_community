import copy
from collections.abc import Callable
from typing import Any

from django.conf import settings
from django.utils.module_loading import import_string

DEFAULTS: dict[str, Any] = {
    # Dotted path to a host callable (user) -> bool. None = any signed-in
    # member may create an event.
    "CAN_CREATE": None,
    # Dotted path to a host callable (viewer) -> set[int]: the users whose
    # content this viewer must not see (blocks, mutes). Asked for signed-in
    # viewers only. None = nobody hidden.
    "HIDDEN_USER_IDS": None,
    # Dotted path to a host callable (viewer) -> set[int]: the users who must
    # not be seen by this viewer because they blocked them. It hides names
    # among a date's attendees and nothing else. Asked for signed-in viewers
    # only. None = nobody hidden.
    "HIDDEN_BY_USER_IDS": None,
    # Dotted path to a host callable (user, request) -> dict describing a
    # member; user is None for a deleted account. None = {"username",
    # "display_name", "avatar_url": None}.
    "MEMBER_CARD": None,
    # Relation paths from the user that the MEMBER_CARD hook reads, joined
    # wherever hosts or attendees are loaded, so no card costs its own query.
    "MEMBER_SELECT_RELATED": [],
    # Dotted path to a host callable (event, request) -> dict | None: where the
    # event is talked about, for this viewer. The keys are those of
    # EventDiscussionSerializer. None = nowhere.
    "DISCUSSION": None,
    "CREATE_DAILY_LIMIT": 10,
    # An event's public URL, containing "{slug}".
    "EVENT_URL_TEMPLATE": "",
    # Cover-image upload: the collection uploads land in and the validation
    # limits.
    "IMAGE_COLLECTION_NAME": "Event covers",
    "IMAGE_ALLOWED_EXTENSIONS": ["jpg", "jpeg", "png", "gif", "webp"],
    "IMAGE_ALLOWED_MIME_TYPES": [
        "image/jpeg",
        "image/png",
        "image/gif",
        "image/webp",
    ],
    "IMAGE_MAX_SIZE_BYTES": 10 * 1024 * 1024,  # 10MB — DoS guard
    # Read from the file's header before decoding. Large enough for a phone's
    # 24 MP photo either way up, unlike the forum's.
    "IMAGE_MAX_PIXELS": 25_000_000,
    "IMAGE_MAX_WIDTH": 10_000,
    "IMAGE_MAX_HEIGHT": 10_000,
}


def get_setting(name: str) -> Any:
    """Resolve a tunable: the ``WAGTAILEVENTS_<name>`` Django setting, then the
    package default. Unknown names raise ``KeyError``, so a typo cannot pass."""
    default = DEFAULTS[name]
    # deepcopy so a caller that mutates a returned list cannot change DEFAULTS
    # for later reads.
    return copy.deepcopy(getattr(settings, f"WAGTAILEVENTS_{name}", default))


def resolve_callable(name: str) -> Callable | None:
    """The callable a dotted-path setting names, or None when it is unset."""
    path = get_setting(name)
    return import_string(path) if path else None

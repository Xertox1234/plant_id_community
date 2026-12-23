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
    # Dotted path to a host callable (user, request) -> dict describing a
    # member; user is None for a deleted account. None = {"username",
    # "display_name", "avatar_url": None}.
    "MEMBER_CARD": None,
    "CREATE_DAILY_LIMIT": 10,
    # An event's public URL, containing "{slug}".
    "EVENT_URL_TEMPLATE": "",
    # Cover-image upload: the collection uploads land in and the validation
    # limits, the same values as the forum package's.
    "IMAGE_COLLECTION_NAME": "Event covers",
    "IMAGE_ALLOWED_EXTENSIONS": ["jpg", "jpeg", "png", "gif", "webp"],
    "IMAGE_ALLOWED_MIME_TYPES": [
        "image/jpeg",
        "image/png",
        "image/gif",
        "image/webp",
    ],
    "IMAGE_MAX_SIZE_BYTES": 10 * 1024 * 1024,  # 10MB — DoS guard
    "IMAGE_MAX_PIXELS": 100_000_000,  # PIL decompression-bomb threshold
    "IMAGE_MAX_WIDTH": 5000,
    "IMAGE_MAX_HEIGHT": 5000,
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

"""Host hooks the API tests point the package settings at."""

HIDDEN: set[int] = set()
HIDDEN_BY: set[int] = set()
CARD_CALLS: list = []
DISCUSSIONS: list = []


def hidden_user_ids(viewer):
    assert viewer.is_authenticated
    return set(HIDDEN)


def hidden_by_user_ids(viewer):
    assert viewer.is_authenticated
    return set(HIDDEN_BY)


def can_create(user):
    return user.username == "premium"


def member_card(user, request):
    CARD_CALLS.append(user)
    return {"handle": None if user is None else user.username}


def discussion(event, request):
    DISCUSSIONS.append((event.slug, request.user))
    return {"state": "open", "url": "/talk/1", "place": "Talk", "replies": 2}

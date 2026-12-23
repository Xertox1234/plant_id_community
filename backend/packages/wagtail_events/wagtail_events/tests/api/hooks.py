"""Host hooks the API tests point the package settings at."""

HIDDEN: set[int] = set()
CARD_CALLS: list = []


def hidden_user_ids(viewer):
    assert viewer.is_authenticated
    return set(HIDDEN)


def can_create(user):
    return user.username == "premium"


def member_card(user, request):
    CARD_CALLS.append(user)
    return {"handle": None if user is None else user.username}

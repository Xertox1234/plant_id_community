"""What this app answers when the events package asks about a member."""

import pytest
from apps.events_host import hooks
from apps.events_host.constants import event_url_template
from django.conf import settings
from wagtail.images import get_image_model
from wagtail.images.tests.utils import get_test_image_file
from wagtail_events.conf import get_setting, resolve_callable
from wagtail_forum.models import ForumProfile, UserBlock, UserMute

pytestmark = pytest.mark.django_db


def test_premium_member_and_staff_can_create(make_user):
    assert hooks.can_create(make_user("premium", is_premium=True)) is True
    assert hooks.can_create(make_user("staff", is_staff=True)) is True


def test_free_member_cannot_create(make_user):
    assert hooks.can_create(make_user("free")) is False


def test_members_i_blocked_are_hidden(make_user):
    viewer, blocked, muted, blocker = (
        make_user(name) for name in ("viewer", "blocked", "muted", "blocker")
    )
    UserBlock.objects.create(blocker=viewer, blocked=blocked)
    UserMute.objects.create(muter=viewer, muted=muted)
    UserBlock.objects.create(blocker=blocker, blocked=viewer)

    assert hooks.hidden_user_ids(viewer) == {blocked.pk}
    assert hooks.hidden_by_user_ids(viewer) == {blocker.pk}


def test_member_card_is_three_fields_from_the_forum_author(make_user, rf):
    user = make_user("fern", email="fern@example.com", first_name="Real")
    profile = ForumProfile.for_user(user)
    profile.display_name = "Fern Friend"
    profile.title = "Moderator"
    profile.avatar = get_image_model().objects.create(
        title="me", file=get_test_image_file()
    )
    profile.save()

    card = hooks.member_card(user, rf.get("/"))

    assert card == {
        "username": "fern",
        "display_name": "Fern Friend",
        "avatar_url": f"http://testserver{profile.avatar.file.url}",
    }


def test_member_card_of_a_deleted_account(rf):
    card = hooks.member_card(None, rf.get("/"))

    assert set(card) == {"username", "display_name", "avatar_url"}
    assert card["username"] == "[deleted]"
    assert card["display_name"]
    assert card["avatar_url"] is None


def test_the_package_asks_this_app():
    assert resolve_callable("CAN_CREATE") is hooks.can_create
    assert resolve_callable("HIDDEN_USER_IDS") is hooks.hidden_user_ids
    assert resolve_callable("HIDDEN_BY_USER_IDS") is hooks.hidden_by_user_ids
    assert resolve_callable("MEMBER_CARD") is hooks.member_card
    assert get_setting("MEMBER_SELECT_RELATED") == ["wagtail_forum_profile__avatar"]


def test_event_urls_have_no_double_slash():
    expected = "https://web.test/events/{slug}"

    assert event_url_template("https://web.test/") == expected
    assert event_url_template("https://web.test") == expected
    assert get_setting("EVENT_URL_TEMPLATE") == event_url_template(settings.SITE_URL)

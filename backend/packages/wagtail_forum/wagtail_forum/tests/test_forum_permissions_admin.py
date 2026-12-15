"""The forum *Permissions* screen (todo 675): a principal × role grid and
"copy permissions from", behind the Forum ``change`` permission."""

import re

import pytest
from django.contrib.auth import get_user_model
from django.contrib.auth.models import Group, Permission
from django.urls import reverse
from wagtail_forum.models import ForumGrant, ForumRole
from wagtail_forum.services.forum_permissions import set_grant
from wagtail_forum.tests.factories import make_forum

User = get_user_model()
pytestmark = pytest.mark.django_db
XHR = {"HTTP_X_REQUESTED_WITH": "XMLHttpRequest"}


def _url(forum):
    return reverse("wagtail_forum_forums:permissions", args=(forum.pk,))


def _staff(username, *codenames):
    user = User.objects.create_user(username=username)
    user.user_permissions.set(
        Permission.objects.filter(codename__in=["access_admin", *codenames])
    )
    return User.objects.get(pk=user.pk)


def _rows(forum):
    return set(
        ForumGrant.objects.filter(forum=forum).values_list("principal", "group", "role")
    )


def test_the_permissions_tab_requires_the_change_permission(client):
    forum = make_forum()
    client.force_login(_staff("viewer", "view_forum", "add_forum"))

    # The view's own refusal is the 403 an XHR sees; a browser request is
    # sent to the dashboard with Wagtail's "Sorry, ..." (test_forum_admin).
    assert client.get(_url(forum), **XHR).status_code == 403
    denied = client.post(_url(forum), {"members": ForumRole.NO_ACCESS})
    assert denied.status_code == 302
    assert denied["Location"] == reverse("wagtailadmin_home")
    assert not ForumGrant.objects.filter(forum=forum).exists()


def test_a_change_user_sees_the_grid_and_the_edit_page_links_to_it(client):
    forum = make_forum()
    Group.objects.create(name="Experts")
    client.force_login(_staff("editor", "change_forum"))

    resp = client.get(_url(forum))
    edit = client.get(reverse("wagtail_forum_forums:edit", args=(forum.pk,)))

    assert resp.status_code == 200
    body = resp.content.decode()
    assert "Guests" in body and "All members" in body and "Experts" in body
    assert _url(forum) in edit.content.decode()


def test_saving_the_grid_writes_one_row_per_chosen_role(client):
    forum = make_forum()
    experts = Group.objects.create(name="Experts")
    Group.objects.create(name="Lurkers")
    set_grant(forum, ForumGrant.ANONYMOUS, ForumRole.NO_ACCESS)
    client.force_login(_staff("editor", "change_forum"))

    resp = client.post(
        _url(forum),
        {
            "action": "save",
            "anonymous": "",  # back to the default: the row goes
            "members": ForumRole.READ_ONLY,
            f"group_{experts.pk}": ForumRole.FULL,
        },
    )

    assert resp.status_code == 302
    assert _rows(forum) == {
        (ForumGrant.MEMBERS, None, ForumRole.READ_ONLY),
        (ForumGrant.GROUP, experts.pk, ForumRole.FULL),
    }


def test_copy_permissions_asks_first_then_overwrites_exactly(client):
    source = make_forum(name="Source", slug="source")
    target = make_forum(name="Target", slug="target")
    set_grant(source, ForumGrant.MEMBERS, ForumRole.LIMITED)
    set_grant(target, ForumGrant.ANONYMOUS, ForumRole.NO_ACCESS)
    client.force_login(_staff("editor", "change_forum"))

    asked = client.post(_url(target), {"action": "copy", "source": source.pk})

    assert asked.status_code == 200
    assert "cannot be undone" in asked.content.decode()
    assert _rows(target) == {(ForumGrant.ANONYMOUS, None, ForumRole.NO_ACCESS)}

    done = client.post(
        _url(target), {"action": "copy", "source": source.pk, "confirm": "on"}
    )

    assert done.status_code == 302
    assert (
        _rows(target)
        == _rows(source)
        == {(ForumGrant.MEMBERS, None, ForumRole.LIMITED)}
    )


def _header(resp):
    """The page's breadcrumb rows and its visible heading."""
    body = resp.content.decode()
    nav = body[body.index('aria-label="Breadcrumb"') :]
    heading = re.search(r'<h2[^>]*id="header-title"[^>]*>(.*?)</h2>', body, re.S)
    return nav[: nav.index("</nav>")], heading


@pytest.mark.parametrize(
    ("page", "title"),
    [("permissions", "Permissions"), ("change_type", "Change type")],
)
def test_a_forum_row_page_shows_its_heading_and_breadcrumb(client, page, title):
    """F307: the slim header hides the h1 and the breadcrumb was only Home."""
    forum = make_forum(name="Ferns & Palms", slug="ferns")
    client.force_login(_staff("editor", "change_forum"))

    resp = client.get(reverse(f"wagtail_forum_forums:{page}", args=(forum.pk,)))

    nav, heading = _header(resp)
    assert heading is not None, "no visible heading"
    assert f"{title}: Ferns &amp; Palms" in heading.group(1)
    assert f'href="{reverse("wagtail_forum_forums:index")}"' in nav
    assert f'href="{reverse("wagtail_forum_forums:edit", args=(forum.pk,))}"' in nav
    assert "Categories &amp; forums" in nav
    assert title in nav


def test_the_copy_confirmation_shows_the_same_heading_and_breadcrumb(client):
    forum = make_forum(name="Ferns", slug="ferns")
    source = make_forum(name="Palms", slug="palms")
    client.force_login(_staff("editor", "change_forum"))

    resp = client.post(_url(forum), {"action": "copy", "source": source.pk})

    nav, heading = _header(resp)
    assert heading is not None
    assert "Permissions: Ferns" in heading.group(1)
    assert f'href="{_url(forum)}"' not in nav  # the last item is this page
    assert "Permissions" in nav


def test_each_grid_radio_names_its_principal_for_assistive_tech(client):
    """F73: a radio's label was only its role ("Read only"), so a screen
    reader outside table navigation could not tell whose role it sets."""
    from bs4 import BeautifulSoup

    forum = make_forum()
    Group.objects.create(name="Experts")
    client.force_login(_staff("editor", "change_forum"))

    soup = BeautifulSoup(client.get(_url(forum)).content, "html.parser")
    rows = soup.select("table.listing tbody tr")

    assert rows
    for row in rows:
        principal = row.find("th").get_text(strip=True)
        labels = row.select("td label")
        assert labels
        for label in labels:
            # w-sr-only, not visuallyhidden: Wagtail 8.1 styles only the
            # former, so the latter would show "for <principal>" on screen.
            assert label.find(class_="visuallyhidden") is None
            hidden = label.find(class_="w-sr-only")
            assert hidden is not None, f"{label.get_text(strip=True)!r} has no row"
            assert principal in hidden.get_text()


def test_the_grid_scrolls_inside_its_own_container(client):
    """F309: at 390 px the grid ran past the right edge of the page; it now
    scrolls horizontally inside its own box."""
    from bs4 import BeautifulSoup

    forum = make_forum()
    client.force_login(_staff("editor", "change_forum"))

    soup = BeautifulSoup(client.get(_url(forum)).content, "html.parser")
    table = soup.select_one("form table.listing")

    assert "w-overflow-x-auto" in (table.parent.get("class") or [])


def test_copy_sources_name_their_category_and_type(client):
    """Same-named rows in different categories read apart (forum audit F70)."""
    from wagtail_forum.tests.factories import make_category

    indoor = make_category(name="Indoor", slug="indoor")
    outdoor = make_category(name="Outdoor", slug="outdoor")
    target = make_forum(name="Ferns", slug="ferns", category=indoor)
    source = make_forum(name="Pests", slug="pests-out", category=outdoor)
    client.force_login(_staff("editor", "change_forum"))

    form = client.get(_url(target)).context["copy_form"]
    asked = client.post(_url(target), {"action": "copy", "source": source.pk})

    labels = {label for _value, label in form.fields["source"].choices}
    assert {"Indoor (Category)", "Outdoor / Pests (Forum)"} <= labels
    assert "Outdoor / Pests (Forum)" in asked.content.decode()

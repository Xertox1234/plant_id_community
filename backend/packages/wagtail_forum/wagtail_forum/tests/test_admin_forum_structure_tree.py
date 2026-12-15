"""The forum structure tree (todo 668): the *Categories & forums* landing
screen and its one move endpoint, for drag and drop and the move buttons."""

import re

import pytest
from django.contrib.auth import get_user_model
from django.contrib.auth.models import Group, Permission
from django.test import Client
from django.urls import reverse
from wagtail_forum.models import Forum, ForumGrant, ForumRole
from wagtail_forum.services.forum_permissions import (
    is_hidden_for_everyone,
    set_grant,
    visible_forums,
)
from wagtail_forum.tests.factories import hide_forum, make_category, make_forum

User = get_user_model()

NS = "wagtail_forum_forums"
XHR = {"HTTP_X_REQUESTED_WITH": "XMLHttpRequest"}

pytestmark = pytest.mark.django_db


def _url(name, *args):
    return reverse(f"{NS}:{name}", args=args)


def _staff(username, *codenames):
    user = User.objects.create_user(username=username, email=f"{username}@x.io")
    user.user_permissions.set(
        Permission.objects.filter(codename__in=["access_admin", *codenames])
    )
    return User.objects.get(pk=user.pk)


@pytest.fixture
def admin_client(client):
    client.force_login(User.objects.create_superuser(username="root", email="r@x.io"))
    return client


@pytest.fixture
def structure():
    """Two categories and three forums, with GAPPED positions (0, 5, 9), so
    a passing test proves the move renumbers rather than keeps them."""
    indoor = make_category(name="Indoor", slug="indoor", position=0)
    outdoor = make_category(name="Outdoor", slug="outdoor", position=5)
    ferns = make_forum(name="Ferns", slug="ferns", category=indoor, position=0)
    cacti = make_forum(name="Cacti", slug="cacti", category=indoor, position=5)
    palms = make_forum(name="Palms", slug="palms", category=indoor, position=9)
    roses = make_forum(name="Roses", slug="roses", category=outdoor, position=3)
    return {
        "indoor": indoor,
        "outdoor": outdoor,
        "ferns": ferns,
        "cacti": cacti,
        "palms": palms,
        "roses": roses,
    }


def _move(client, row, parent, position, **extra):
    return client.post(
        _url("move"),
        {
            "forum_id": row.pk,
            "parent_id": "" if parent is None else parent.pk,
            "position": position,
        },
        **extra,
    )


def _level(parent):
    """[(name, position)] of one level in display order."""
    rows = Forum.objects.filter(parent=parent)
    if parent is None:
        rows = rows.filter(forum_type=Forum.CATEGORY)
    return list(rows.order_by("position", "pk").values_list("name", "position"))


def _contiguous(parent):
    positions = [position for _name, position in _level(parent)]
    return positions == list(range(len(positions)))


def _snapshot():
    return sorted(Forum.objects.values_list("pk", "parent_id", "position"))


# --- the tree is the landing screen ---


def test_the_tree_scripts_wait_for_the_tree(admin_client, structure):
    """Todo 683: Wagtail's admin skeleton renders ``extra_js`` before the
    page content, so a script tag that runs at once runs before
    ``#wf-structure`` exists. ``forum-structure.js`` then returns at its
    first guard and no drag is ever set up, with no error (found on the live
    site 2026-11-23: no handle responded). ``defer`` runs both scripts, in
    order, once the document is parsed."""
    from html.parser import HTMLParser

    class TreeScripts(HTMLParser):
        """Each of the tree's script tags: did the tree come first, and is
        the tag deferred?"""

        def __init__(self):
            super().__init__()
            self.tree_seen = False
            self.scripts: list[tuple[str, bool, bool]] = []

        def handle_starttag(self, tag, attrs):
            values = dict(attrs)
            if values.get("id") == "wf-structure":
                self.tree_seen = True
            src = values.get("src") or ""
            if tag == "script" and "wagtail_forum/js/" in src:
                self.scripts.append((src, self.tree_seen, "defer" in values))

    page = TreeScripts()
    page.feed(admin_client.get(_url("index")).content.decode())

    assert page.tree_seen
    assert len(page.scripts) == 2
    for src, after_the_tree, deferred in page.scripts:
        assert after_the_tree or deferred, src


def test_the_index_is_the_structure_tree(admin_client, structure):
    resp = admin_client.get(_url("index"))

    assert resp.status_code == 200
    html = resp.content.decode()
    assert 'id="wf-structure"' in html
    assert f'data-move-url="{_url("move")}"' in html
    assert "wagtail_forum/js/vendor/Sortable.min.js" in html
    assert "wagtail_forum/js/forum-structure.js" in html
    # Categories in position order, each forum under its own category.
    shown = ["indoor", "ferns", "cacti", "palms", "outdoor", "roses"]
    order = [html.index(f'id="forum-row-{structure[k].pk}"') for k in shown]
    assert order == sorted(order)
    # Row actions: edit, add forum, delete.
    indoor = structure["indoor"]
    assert _url("edit", indoor.pk) in html
    assert _url("delete", indoor.pk) in html
    assert f"{_url('add')}?forum_type=forum&amp;parent={indoor.pk}" in html


def test_view_only_staff_see_the_tree_without_move_controls(client, structure):
    client.force_login(_staff("viewer", "view_forum"))

    html = client.get(_url("index")).content.decode()

    assert 'data-can-change="false"' in html
    assert "wf-structure__handle" not in html
    assert 'data-move="up"' not in html
    assert "Sortable.min.js" not in html


def test_add_forum_link_prefills_the_category(admin_client, structure):
    indoor = structure["indoor"]

    resp = admin_client.get(f"{_url('add')}?forum_type=forum&parent={indoor.pk}")

    assert resp.status_code == 200
    form = resp.context["form"]
    assert form["forum_type"].value() == Forum.FORUM
    assert str(form["parent"].value()) == str(indoor.pk)


@pytest.mark.parametrize("parent", ["²", "abc", "-1"])
def test_add_forum_ignores_a_malformed_parent(admin_client, structure, parent):
    # "²".isdigit() is True but int("²") raises, so isdigit() is not enough.
    resp = admin_client.get(_url("add"), {"forum_type": "forum", "parent": parent})

    assert resp.status_code == 200
    assert resp.context["form"]["parent"].value() is None


# --- AC0: each of the three moves persists, positions contiguous per parent ---


def test_reordering_categories_persists_and_renumbers(admin_client, structure):
    resp = _move(admin_client, structure["outdoor"], None, 0, **XHR)

    assert resp.status_code == 200, resp.content
    assert resp.json()["position"] == 0
    assert _level(None) == [("Outdoor", 0), ("Indoor", 1)]
    assert _contiguous(None)


def test_reordering_forums_within_a_category_persists(admin_client, structure):
    indoor = structure["indoor"]

    resp = _move(admin_client, structure["palms"], indoor, 0, **XHR)

    assert resp.status_code == 200, resp.content
    assert _level(indoor) == [("Palms", 0), ("Ferns", 1), ("Cacti", 2)]
    assert _contiguous(indoor)


def test_moving_a_forum_to_another_category_persists(admin_client, structure):
    indoor, outdoor = structure["indoor"], structure["outdoor"]

    resp = _move(admin_client, structure["cacti"], outdoor, 0, **XHR)

    assert resp.status_code == 200, resp.content
    structure["cacti"].refresh_from_db()
    assert structure["cacti"].parent_id == outdoor.pk
    assert _level(outdoor) == [("Cacti", 0), ("Roses", 1)]
    assert _level(indoor) == [("Ferns", 0), ("Palms", 1)]
    assert _contiguous(outdoor) and _contiguous(indoor)


def test_a_position_past_the_end_means_last(admin_client, structure):
    indoor = structure["indoor"]

    resp = _move(admin_client, structure["ferns"], indoor, 99, **XHR)

    assert resp.status_code == 200, resp.content
    assert _level(indoor) == [("Cacti", 0), ("Palms", 1), ("Ferns", 2)]


def test_move_button_without_javascript_redirects_to_the_tree(admin_client, structure):
    """The keyboard alternative posts the same form without JavaScript: a
    blank position ("move to category") goes to the end of the category."""
    outdoor = structure["outdoor"]

    resp = admin_client.post(
        _url("move"), {"forum_id": structure["ferns"].pk, "parent_id": outdoor.pk}
    )

    assert resp.status_code == 302
    assert resp["Location"] == f"{_url('index')}#forum-row-{structure['ferns'].pk}"
    assert _level(outdoor) == [("Roses", 0), ("Ferns", 1)]
    assert _contiguous(structure["indoor"])


def test_the_tree_renders_move_buttons_with_the_positions(admin_client, structure):
    html = admin_client.get(_url("index")).content.decode()

    assert 'data-move="up"' in html
    assert 'data-move="down"' in html
    assert 'data-move="to"' in html


def test_the_move_buttons_post_without_javascript(structure):
    """The up/down forms are the no-JS path, so each must carry its own CSRF
    token; one posted as the browser would, CSRF enforced, moves the row."""
    client = Client(enforce_csrf_checks=True)
    client.force_login(User.objects.create_superuser(username="root", email="r@x.io"))
    html = client.get(_url("index")).content.decode()

    forms = re.findall(
        r'<form[^>]*data-move="(?:up|down)"[^>]*>(.*?)</form>', html, re.S
    )
    assert forms
    assert all('name="csrfmiddlewaretoken"' in f for f in forms)

    ferns = structure["ferns"].pk
    down = next(
        f for f in forms if f'name="forum_id" value="{ferns}"' in f and "down" in f
    )
    fields = dict(
        re.findall(r'<input type="hidden" name="(\w+)" value="([^"]*)"', down)
    )
    resp = client.post(_url("move"), fields)

    assert resp.status_code == 302
    assert _level(structure["indoor"]) == [("Cacti", 0), ("Ferns", 1), ("Palms", 2)]


def test_leaving_a_hidden_category_for_a_visible_one_hides_the_forum(
    admin_client, structure
):
    indoor = structure["indoor"]
    hide_forum(indoor)

    resp = _move(admin_client, structure["ferns"], structure["outdoor"], 0, **XHR)

    assert resp.status_code == 200, resp.content
    assert resp.json()["is_hidden"] is True
    assert is_hidden_for_everyone(structure["ferns"]) is True


def test_moving_between_visible_categories_keeps_the_forum_visible(
    admin_client, structure
):
    resp = _move(admin_client, structure["ferns"], structure["outdoor"], 0, **XHR)

    assert resp.status_code == 200, resp.content
    assert is_hidden_for_everyone(structure["ferns"]) is False


def _sees(user, forum):
    return visible_forums(user).filter(pk=forum.pk).exists()


def test_leaving_a_guest_restricted_category_keeps_guests_out(admin_client, structure):
    ferns = structure["ferns"]
    set_grant(structure["indoor"], ForumGrant.ANONYMOUS, ForumRole.NO_ACCESS)
    member = User.objects.create_user(username="reader")
    assert not _sees(None, ferns) and _sees(member, ferns)

    resp = _move(admin_client, ferns, structure["outdoor"], 0, **XHR)

    assert resp.status_code == 200, resp.content
    assert not _sees(None, ferns)
    assert _sees(member, ferns)


def test_leaving_a_group_only_category_keeps_it_to_that_group(admin_client, structure):
    ferns, indoor = structure["ferns"], structure["indoor"]
    club = Group.objects.create(name="Club")
    set_grant(indoor, ForumGrant.ANONYMOUS, ForumRole.NO_ACCESS)
    set_grant(indoor, ForumGrant.MEMBERS, ForumRole.NO_ACCESS)
    set_grant(indoor, ForumGrant.GROUP, ForumRole.STANDARD, group=club)
    outsider = User.objects.create_user(username="outsider")
    insider = User.objects.create_user(username="insider")
    insider.groups.add(club)
    assert _sees(insider, ferns) and not _sees(outsider, ferns)

    resp = _move(admin_client, ferns, structure["outdoor"], 0, **XHR)

    assert resp.status_code == 200, resp.content
    assert _sees(insider, ferns)
    assert not _sees(outsider, ferns)
    assert not _sees(None, ferns)


def test_changing_the_category_on_the_edit_form_keeps_guests_out(
    admin_client, structure
):
    # Round-2 review: the edit form's Category field moved a forum without
    # the tree move's rule, so a guest-restricted forum opened up.
    ferns = structure["ferns"]
    set_grant(structure["indoor"], ForumGrant.ANONYMOUS, ForumRole.NO_ACCESS)
    assert not _sees(None, ferns)

    resp = admin_client.post(
        reverse("wagtail_forum_forums:edit", args=(ferns.pk,)),
        {
            "parent": structure["outdoor"].pk,
            "name": ferns.name,
            "slug": ferns.slug,
            "description": "",
            "link_url": "",
            "topic_template": "",
            "moderator_users": "",
        },
    )

    assert resp.status_code == 302, resp.content.decode()[:3000]
    ferns.refresh_from_db()
    assert ferns.parent_id == structure["outdoor"].pk
    assert not _sees(None, ferns)


def test_a_link_cannot_be_given_a_password(admin_client, structure):
    # Round-2 review: only forum rows can be unlocked, so a password would
    # hide a link for good.
    shop = Forum.objects.create(
        forum_type=Forum.LINK,
        parent=structure["indoor"],
        name="Shop",
        slug="shop",
        link_url="https://shop.example.com/",
    )

    resp = admin_client.post(
        reverse("wagtail_forum_forums:edit", args=(shop.pk,)),
        {
            "parent": shop.parent_id,
            "name": shop.name,
            "slug": shop.slug,
            "description": "",
            "link_url": shop.link_url,
            "track_clicks": "on",
            "topic_template": "",
            "moderator_users": "",
            "new_password": "fake-link-password",  # pragma: allowlist secret
        },
    )

    assert resp.status_code == 200  # the form again, with the error
    assert "Only a forum can have a password." in resp.content.decode()
    shop.refresh_from_db()
    assert shop.password_hash == ""


# --- AC1: illegal drops are refused and change nothing ---


@pytest.fixture
def link(structure):
    return Forum.objects.create(
        forum_type=Forum.LINK,
        parent=structure["indoor"],
        name="Shop",
        slug="shop",
        position=10,
    )


def _assert_refused(client, row, parent, position=0):
    before = _snapshot()
    resp = _move(client, row, parent, position, **XHR)
    assert resp.status_code == 400, resp.content
    assert resp.json()["message"]
    assert _snapshot() == before
    return resp


def test_a_category_cannot_be_dropped_into_a_category(admin_client, structure):
    resp = _assert_refused(admin_client, structure["outdoor"], structure["indoor"])
    assert "category cannot have a parent" in resp.json()["message"]


def test_a_forum_cannot_be_dropped_at_the_root(admin_client, structure):
    resp = _assert_refused(admin_client, structure["ferns"], None)
    assert "must belong to a category" in resp.json()["message"]


def test_nothing_can_be_dropped_under_a_forum(admin_client, structure):
    _assert_refused(admin_client, structure["ferns"], structure["cacti"])
    _assert_refused(admin_client, structure["indoor"], structure["cacti"])


def test_nothing_can_be_dropped_under_a_link(admin_client, structure, link):
    _assert_refused(admin_client, structure["ferns"], link)
    _assert_refused(admin_client, structure["indoor"], link)


def test_a_row_cannot_be_dropped_into_itself(admin_client, structure):
    _assert_refused(admin_client, structure["indoor"], structure["indoor"])


def test_a_refused_move_without_javascript_redirects_with_the_message(
    admin_client, structure
):
    before = _snapshot()

    resp = admin_client.post(
        _url("move"),
        {"forum_id": structure["ferns"].pk, "parent_id": "", "position": 0},
        follow=True,
    )

    assert resp.redirect_chain[-1][0] == _url("index")
    assert "must belong to a category" in resp.content.decode()
    assert _snapshot() == before


@pytest.mark.parametrize(
    "data",
    [
        {},
        {"forum_id": "x", "parent_id": "", "position": 0},
        {"forum_id": 1, "parent_id": "abc", "position": 0},
        {"forum_id": 1, "parent_id": "", "position": "-1"},
    ],
)
def test_a_malformed_move_is_a_400(admin_client, structure, data):
    if data.get("forum_id") == 1:
        data = {**data, "forum_id": structure["indoor"].pk}
    before = _snapshot()

    resp = admin_client.post(_url("move"), data, **XHR)

    assert resp.status_code == 400
    assert _snapshot() == before


def test_a_missing_row_or_parent_is_refused(admin_client, structure):
    resp = admin_client.post(
        _url("move"), {"forum_id": 999999, "parent_id": "", "position": 0}, **XHR
    )
    assert resp.status_code == 404

    resp = admin_client.post(
        _url("move"),
        {"forum_id": structure["ferns"].pk, "parent_id": 999999, "position": 0},
        **XHR,
    )
    assert resp.status_code == 400


# --- AC2: the change permission and a CSRF token ---


@pytest.mark.parametrize(
    "codenames", [(), ("view_forum",), ("add_forum", "delete_forum")]
)
def test_moving_needs_the_change_permission(client, structure, codenames):
    client.force_login(_staff("staff", *codenames))
    before = _snapshot()

    resp = _move(client, structure["outdoor"], None, 0, **XHR)

    assert resp.status_code == 403
    assert _snapshot() == before


def test_an_anonymous_move_is_sent_to_the_login_page(client, structure):
    before = _snapshot()

    resp = _move(client, structure["outdoor"], None, 0)

    assert resp.status_code == 302
    assert "/login/" in resp["Location"]
    assert _snapshot() == before


def test_change_permission_alone_may_move(client, structure):
    client.force_login(_staff("arranger", "change_forum"))

    resp = _move(client, structure["outdoor"], None, 0, **XHR)

    assert resp.status_code == 200, resp.content
    assert _level(None) == [("Outdoor", 0), ("Indoor", 1)]


def test_moving_needs_a_csrf_token(structure):
    csrf_client = Client(enforce_csrf_checks=True)
    csrf_client.force_login(
        User.objects.create_superuser(username="root", email="r@x.io")
    )
    before = _snapshot()

    resp = _move(csrf_client, structure["outdoor"], None, 0, **XHR)

    assert resp.status_code == 403
    assert _snapshot() == before

    # The session's CSRF cookie token is accepted.
    csrf_client.get(_url("index"))
    token = csrf_client.cookies["csrftoken"].value
    resp = _move(
        csrf_client, structure["outdoor"], None, 0, HTTP_X_CSRFTOKEN=token, **XHR
    )

    assert resp.status_code == 200, resp.content
    assert _level(None) == [("Outdoor", 0), ("Indoor", 1)]


def test_moving_is_post_only(admin_client, structure):
    assert admin_client.get(_url("move"), **XHR).status_code == 405


# --- todo 729: a move is logged ---


def test_a_move_writes_a_log_entry_naming_the_acting_user(admin_client, structure):
    from wagtail.models import ModelLogEntry

    resp = _move(admin_client, structure["ferns"], structure["outdoor"], 0, **XHR)

    assert resp.status_code == 200, resp.content
    entry = ModelLogEntry.objects.get(
        content_type__model="forum", object_id=str(structure["ferns"].pk)
    )
    assert entry.action == "wagtail_forum.forum.move"
    assert entry.user.is_superuser
    assert entry.data == {
        "from_parent_id": structure["indoor"].pk,
        "from_position": 0,
        "to_parent_id": structure["outdoor"].pk,
        "to_position": 0,
    }


def test_a_drop_in_place_writes_no_log_entry(admin_client, structure):
    """Review round 1 (todo 729): a row dropped where it already is did not
    move, so the audit log must not say it did."""
    from wagtail.models import ModelLogEntry

    resp = _move(admin_client, structure["ferns"], structure["indoor"], 0, **XHR)

    assert resp.status_code == 200, resp.content
    assert not ModelLogEntry.objects.filter(content_type__model="forum").exists()


def test_a_drop_in_place_on_a_gapped_level_writes_no_log_entry(admin_client, structure):
    """Review round 2 (todo 729): Cacti is stored at position 5 and shown
    second. Dropped back at index 1 it is renumbered to 1, which is not a
    move."""
    from wagtail.models import ModelLogEntry

    resp = _move(admin_client, structure["cacti"], structure["indoor"], 1, **XHR)

    assert resp.status_code == 200, resp.content
    structure["cacti"].refresh_from_db()
    assert structure["cacti"].position == 1
    assert not ModelLogEntry.objects.filter(content_type__model="forum").exists()


def test_a_reorder_that_keeps_the_stored_number_is_logged(admin_client, structure):
    """Review round 2 (todo 729): Cacti (stored 5) and Palms (stored 9) sit
    at indexes 1 and 2. With Ferns gone they are stored 1 and 2 after any
    renumber; here Cacti is first given the number its new place will have,
    so the move leaves its number alone and only the order shows it."""
    from wagtail.models import ModelLogEntry

    Forum.objects.filter(pk=structure["cacti"].pk).update(position=2)
    Forum.objects.filter(pk=structure["palms"].pk).update(position=3)

    resp = _move(admin_client, structure["cacti"], structure["indoor"], 2, **XHR)

    assert resp.status_code == 200, resp.content
    structure["cacti"].refresh_from_db()
    assert structure["cacti"].position == 2
    entry = ModelLogEntry.objects.get(
        content_type__model="forum", object_id=str(structure["cacti"].pk)
    )
    assert entry.action == "wagtail_forum.forum.move"
    assert (entry.data["from_position"], entry.data["to_position"]) == (1, 2)


def test_a_refused_move_writes_no_log_entry(admin_client, structure):
    from wagtail.models import ModelLogEntry

    resp = _move(admin_client, structure["ferns"], structure["ferns"], 0, **XHR)

    assert resp.status_code == 400
    assert not ModelLogEntry.objects.filter(content_type__model="forum").exists()


# --- feedback and labels (forum audit F72, F308) ---


def _hidden_classes():
    """The classes Wagtail's admin CSS really hides off screen. Wagtail 8
    has no ``visuallyhidden`` rule, so a span carrying it is plain visible
    text (F308)."""
    from pathlib import Path

    from django.contrib.staticfiles import finders

    css = Path(str(finders.find("wagtailadmin/css/core.css"))).read_text()
    return {
        name
        for name in ("w-sr-only", "visuallyhidden")
        if re.search(r"\." + name + r"\{[^}]*clip:rect\(0,0,0,0\)", css)
    }


def test_the_row_names_in_the_controls_are_for_screen_readers_only(
    admin_client, structure
):
    """F308: every Edit, Add forum, Delete, Move and arrow control names its
    row for a screen reader, but only the short word shows, so a row does
    not wrap into five lines."""
    from bs4 import BeautifulSoup

    hidden = _hidden_classes()
    assert "w-sr-only" in hidden
    soup = BeautifulSoup(admin_client.get(_url("index")).content, "html.parser")
    tree = soup.find(id="wf-structure")

    def visible_text(element):
        return "".join(
            text
            for text in element.find_all(string=True)
            if not any(
                hidden & set(parent.get("class") or [])
                for parent in text.parents
                if parent is not element.parent
            )
        )

    checked = 0
    for row in tree.select(".wf-structure__row"):
        name = row.select_one(".wf-structure__name").get_text(strip=True)
        controls = row.select(
            ".wf-structure__actions a, .wf-structure__moves button, "
            ".wf-structure__moves label"
        )
        for control in controls:
            assert name in control.get_text(), control
            assert name not in visible_text(control), control
            checked += 1
    assert checked > 20


def test_a_vanished_row_tells_the_script_user_to_reload(admin_client, structure):
    """F72: after a stale-row refusal the tree on screen is out of date, and
    only a reload shows the real one."""
    resp = admin_client.post(
        _url("move"), {"forum_id": 999999, "parent_id": "", "position": 0}, **XHR
    )

    assert resp.status_code == 404
    assert "Reload the page" in resp.json()["message"]


def test_the_tree_has_an_alert_region_for_errors(admin_client, structure):
    from bs4 import BeautifulSoup

    soup = BeautifulSoup(admin_client.get(_url("index")).content, "html.parser")

    assert soup.find(id="wf-structure-error").get("role") == "alert"
    assert soup.find(id="wf-structure-status").get("role") == "status"


_SCRIPT_HARNESS = r"""
const fs = require("fs");
const [scriptPath, mode] = process.argv.slice(-2);
function el(extra) {
  return Object.assign({
    textContent: "",
    dataset: {},
    classList: { toggle() {}, add() {}, remove() {} },
    querySelector() { return null; },
    querySelectorAll() { return []; },
    addEventListener(type, fn) { this.listeners[type] = fn; },
    listeners: {},
  }, extra);
}
const root = el({ dataset: {
  canChange: "true", moveUrl: "/move/",
  msgFailed: "MSG_FAILED", msgSaving: "Saving",
} });
const status = el();
const alert = el();
const ids = { "wf-structure": root, "wf-structure-status": status,
              "wf-structure-error": alert };
global.document = { getElementById: (id) => ids[id] || null, activeElement: null };
global.window = {};
global.FormData = class { append() {} };
global.fetch = () => mode === "network"
  ? Promise.reject(new TypeError("Failed to fetch"))
  : Promise.resolve({ ok: false, status: 404,
                      json: () => Promise.resolve({ message: "GONE" }) });
eval(fs.readFileSync(scriptPath, "utf8"));
const list = el({ dataset: { parentId: "1" } });
const other = el({ hasAttribute: () => true, dataset: { forumId: "1" } });
const item = el({ hasAttribute: () => true, dataset: { forumId: "2" },
                  parentElement: list, contains: () => false });
list.children = [other, item];
const form = el({ dataset: { move: "up" }, closest: () => item });
root.listeners.submit({ target: { closest: () => form }, preventDefault() {} });
setTimeout(() => {
  process.stdout.write(JSON.stringify({ status: status.textContent,
                                        alert: alert.textContent }));
}, 50);
"""


@pytest.mark.parametrize(
    "mode, expected", [("network", "MSG_FAILED"), ("http", "GONE")]
)
def test_a_failed_move_is_announced_as_an_alert(mode, expected):
    """F72: a refused or failed move button press puts its message in the
    ``role=alert`` region, not the polite status line, and a network failure
    says the move was not saved rather than the browser's raw "Failed to
    fetch". Runs the real script under Node with a minimal DOM stand-in."""
    import json
    import shutil
    import subprocess
    from pathlib import Path

    from django.contrib.staticfiles import finders

    node = shutil.which("node")
    if node is None:
        pytest.skip("node is not installed")
    script = Path(str(finders.find("wagtail_forum/js/forum-structure.js")))
    result = subprocess.run(
        [node, "-e", _SCRIPT_HARNESS, "--", str(script), mode],
        capture_output=True,
        text=True,
        timeout=30,
        check=True,
    )

    assert json.loads(result.stdout) == {"status": "", "alert": expected}

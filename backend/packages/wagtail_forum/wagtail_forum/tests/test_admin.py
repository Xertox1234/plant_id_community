import pytest
from django.contrib.auth import get_user_model
from wagtail_forum.tests.factories import make_forum

User = get_user_model()


@pytest.mark.django_db
def test_topic_snippet_list_is_reachable_in_admin(client):
    admin = User.objects.create_superuser(username="root", email="r@x.io")
    client.force_login(admin)

    resp = client.get("/cms/snippets/wagtail_forum/topic/")
    assert resp.status_code == 200


@pytest.mark.django_db
def test_post_snippet_list_is_reachable_in_admin(client):
    admin = User.objects.create_superuser(username="root", email="r@x.io")
    client.force_login(admin)

    resp = client.get("/cms/snippets/wagtail_forum/post/")
    assert resp.status_code == 200


@pytest.mark.django_db
def test_profile_snippet_list_is_reachable_in_admin(client):
    # ForumProfileViewSet is registered but its __str__ touches user.get_username();
    # guard the profile list against a silent 500 on a field/relation regression.
    admin = User.objects.create_superuser(username="root", email="r@x.io")
    client.force_login(admin)

    resp = client.get("/cms/snippets/wagtail_forum/forumprofile/")
    assert resp.status_code == 200


@pytest.mark.django_db
def test_report_snippet_list_is_reachable_in_admin(client):
    admin = User.objects.create_superuser(username="root", email="r@x.io")
    client.force_login(admin)

    resp = client.get("/cms/snippets/wagtail_forum/report/")
    assert resp.status_code == 200


@pytest.mark.django_db
def test_report_snippet_list_renders_with_a_message_report_present(client):
    # todo 319/M10: ReportViewSet.list_display gained "message_summary"
    # (a @property) alongside the pre-existing "post" column. Pin that the
    # index view still renders 200 — and shows something readable — with a
    # message report in the queryset, not just the post-report-only case
    # test_report_snippet_list_is_reachable_in_admin already covers.
    from wagtail_forum.models import Conversation, Message, Post, Report, Topic

    admin = User.objects.create_superuser(username="root", email="r@x.io")
    sender = User.objects.create_user(username="sender", email="s@x.io")
    recipient = User.objects.create_user(username="recipient", email="rc@x.io")
    conversation = Conversation.between(sender, recipient)
    message = Message.objects.create(
        conversation=conversation, sender=sender, body="reported dm body"
    )
    Report.objects.create(message=message, reporter=recipient, reason=Report.SPAM)

    # A post report too, so both columns are exercised in the same listing —
    # mirrors test_reports.py's `_post()` helper.
    board = make_forum(name="General", slug="general")
    topic = Topic.objects.create(board=board, title="T", slug="t", author=sender)
    post = Post.objects.create(topic=topic, author=sender, is_opening_post=True)
    Report.objects.create(post=post, reporter=recipient, reason=Report.ABUSE)

    client.force_login(admin)
    resp = client.get("/cms/snippets/wagtail_forum/report/")

    assert resp.status_code == 200
    assert "sender: reported dm body" in resp.content.decode()


@pytest.mark.django_db
def test_moderation_summary_item_counts_spam_rejected_post(client):
    # The homepage panel's signal is NEEDS_CHANGES content (spam the workflow
    # rejected, left as a draft) — drive a real post through submit_for_moderation
    # rather than hand-constructing a WorkflowState, so this proves the whole
    # chain: reject -> active WorkflowState -> _pending_moderation_count ->
    # homepage summary item (audit H16).
    from wagtail_forum.models import ForumProfile, Post, Topic
    from wagtail_forum.wagtail_hooks import _pending_moderation_count
    from wagtail_forum.workflow import ensure_default_workflow, submit_for_moderation

    ensure_default_workflow()
    author = User.objects.create_user(username="spammer")
    ForumProfile.for_user(author)  # trust NEW -- screened, not autopublished

    board = make_forum(name="General", slug="general")
    topic = Topic.objects.create(board=board, title="T", slug="t", author=author)
    spam = (
        "http://a.com http://b.com http://c.com http://d.com http://e.com http://f.com"
    )
    post = Post(
        topic=topic,
        author=author,
        is_opening_post=True,
        body=[{"type": "paragraph", "value": f"<p>{spam}</p>"}],
    )
    post.save()
    status = submit_for_moderation(post, author)
    assert status == "pending"  # sanity: this really did get rejected, not published

    assert _pending_moderation_count() == 1

    admin = User.objects.create_superuser(username="root", email="r@x.io")
    client.force_login(admin)
    resp = client.get("/cms/")

    assert resp.status_code == 200
    assert b"1 Forum post awaiting moderation" in resp.content

    # Audit 2026-07-17 M1: the panel link is resolved via the snippet
    # viewset's URL name, not hardcoded to the /cms/ mount.
    # Todo 423: it lands on the pending-content page, whose rows are exactly
    # what the count counts (it pointed at the Posts list before).
    from django.urls import reverse

    expected_url = reverse("wagtail_forum_pending:index")
    assert f'href="{expected_url}"'.encode() in resp.content


@pytest.mark.django_db
def test_forum_search_area_appears_on_admin_pages_search(client):
    # register_admin_search_area hooks render on Wagtail's global Pages search
    # page (wagtailadmin/pages/search_results.html), not on /cms/ itself —
    # SnippetViewSet listings default show_other_searches=False so they don't
    # render it either (audit M20).
    from django.urls import reverse

    admin = User.objects.create_superuser(username="root", email="r@x.io")
    client.force_login(admin)

    resp = client.get(reverse("wagtailadmin_pages:search"), {"q": "anything"})

    assert resp.status_code == 200
    assert b"Forum" in resp.content

    # Audit 2026-07-17 M1: the search area's target is resolved via the
    # snippet viewset's URL name, not hardcoded to the /cms/ mount.
    from wagtail_forum.models import Topic

    expected_url = reverse(Topic.snippet_viewset.get_url_name("list"))
    assert expected_url.encode() in resp.content


@pytest.mark.django_db
def test_post_search_fields_finds_live_post_by_body_text(client):
    from wagtail_forum.models import ForumProfile, Post, Topic

    author = User.objects.create_user(username="searchable_author")
    ForumProfile.for_user(author)
    board = make_forum(name="SGeneral", slug="sgeneral")
    topic = Topic.objects.create(board=board, title="ST", slug="st", author=author)
    post = Post(
        topic=topic,
        author=author,
        is_opening_post=True,
        body=[{"type": "paragraph", "value": "<p>photosynthesis basics</p>"}],
    )
    post.save()
    post.save_revision().publish()

    admin = User.objects.create_superuser(username="root3", email="r3@x.io")
    client.force_login(admin)

    resp = client.get("/cms/snippets/wagtail_forum/post/?q=photosynthesis")

    assert resp.status_code == 200
    # A rendered ROW, not a substring: `str(post.pk)` matched asset hashes
    # and the CSRF token, so the old assertion passed on "No posts".
    assert b"No posts" not in resp.content
    assert f"/post/edit/{post.pk}/".encode() in resp.content


@pytest.mark.django_db
def test_topic_listing_search_matches_a_title_prefix(client):
    """Pins `index.AutocompleteField("title")` on Topic (todo 276 / audit L8).

    The reader is WAGTAIL, not our code: TopicViewSet is a SnippetViewSet with
    search_fields=["title"], and the generic admin `search_queryset` calls
    `search_backend.autocomplete()` only while
    `Topic.get_autocomplete_search_fields()` is non-empty — otherwise it falls
    back to whole-word `search()` (plus a RuntimeWarning that pytest.ini does
    NOT turn into a failure). So dropping the field silently breaks prefix
    search in the CMS with every test still green.

    A PREFIX query is the whole point: "mons" is not a word in the title, so it
    only matches through the autocomplete path.
    """
    from wagtail_forum.models import ForumProfile, Topic

    author = User.objects.create_user(username="topic_search_author")
    ForumProfile.for_user(author)
    board = make_forum(name="TSGeneral", slug="tsgeneral")
    topic = Topic.objects.create(
        board=board,
        title="Monstera repotting",
        slug="monstera-repotting",
        author=author,
    )
    topic.save_revision().publish()

    admin = User.objects.create_superuser(username="root_ts", email="rts@x.io")
    client.force_login(admin)

    resp = client.get("/cms/snippets/wagtail_forum/topic/?q=mons")

    assert resp.status_code == 200
    assert b"Monstera repotting" in resp.content


@pytest.mark.django_db
def test_forum_profile_search_fields_finds_profile_by_username(client):
    from wagtail_forum.models import ForumProfile

    user = User.objects.create_user(username="findme_by_search")
    ForumProfile.for_user(user)

    admin = User.objects.create_superuser(username="root4", email="r4@x.io")
    client.force_login(admin)

    resp = client.get("/cms/snippets/wagtail_forum/forumprofile/?q=findme_by_search")

    assert resp.status_code == 200
    assert b"findme_by_search" in resp.content


@pytest.mark.django_db
def test_post_preview_renders_pending_revision_body():
    # make_preview_request() is what Wagtail's own moderation UI calls to
    # preview a pending revision (PreviewableMixin docstring: "Used for
    # previewing / moderation") — this is the actual M16 code path, not just
    # the edit page wiring (see test_post_edit_view_reachable_with_preview_
    # enabled for that).
    from wagtail_forum.models import ForumProfile, Post, Topic
    from wagtail_forum.workflow import ensure_default_workflow, submit_for_moderation

    ensure_default_workflow()
    author = User.objects.create_user(username="pending_author")
    ForumProfile.for_user(author)  # trust NEW -- screened, not autopublished

    board = make_forum(name="PGeneral", slug="pgeneral")
    topic = Topic.objects.create(board=board, title="PT", slug="pt", author=author)
    spam = (
        "http://a.com http://b.com http://c.com http://d.com http://e.com http://f.com"
    )
    post = Post(
        topic=topic,
        author=author,
        is_opening_post=True,
        body=[{"type": "paragraph", "value": f"<p>{spam}</p>"}],
    )
    post.save()
    status = submit_for_moderation(post, author)
    assert status == "pending"  # sanity: really rejected, not published

    revision_obj = post.get_latest_revision_as_object()
    response = revision_obj.make_preview_request()

    assert response.status_code == 200
    assert b"a.com" in response.content


@pytest.mark.django_db
def test_post_edit_view_reachable_with_preview_enabled(client):
    # PreviewableMixin wiring (SnippetViewSet.preview_enabled auto-detection)
    # doesn't break the ordinary snippet edit page (audit M16).
    from django.urls import reverse
    from wagtail_forum.models import ForumProfile, Post, Topic

    author = User.objects.create_user(username="edit_view_author")
    ForumProfile.for_user(author)
    board = make_forum(name="EGeneral", slug="egeneral")
    topic = Topic.objects.create(board=board, title="ET", slug="et", author=author)
    post = Post(
        topic=topic,
        author=author,
        is_opening_post=True,
        body=[{"type": "paragraph", "value": "<p>hello</p>"}],
    )
    post.save()
    post.save_revision().publish()

    admin = User.objects.create_superuser(username="root5", email="r5@x.io")
    client.force_login(admin)

    from wagtail_forum.models import Post as PostModel

    url = reverse(PostModel.snippet_viewset.get_url_name("edit"), args=(post.pk,))
    resp = client.get(url)

    assert resp.status_code == 200


@pytest.mark.django_db
def test_bulk_unpublish_action_unpublishes_selected_posts(client):
    # Spam-wave cleanup (audit M20): reuses the same UnpublishAction(...)
    # .execute(skip_permission_checks=True) mechanism as the single-object
    # DELETE view, attributed to the acting moderator.
    from django.urls import reverse
    from wagtail.models import ModelLogEntry
    from wagtail_forum.models import ForumProfile, Post, Topic

    author = User.objects.create_user(username="bulk_target_author")
    ForumProfile.for_user(author)
    board = make_forum(name="BGeneral", slug="bgeneral")
    topic = Topic.objects.create(board=board, title="BT", slug="bt", author=author)

    posts = []
    for i in range(2):
        p = Post(
            topic=topic,
            author=author,
            is_opening_post=(i == 0),
            body=[{"type": "paragraph", "value": f"<p>spam {i}</p>"}],
        )
        p.save()
        p.save_revision().publish()
        posts.append(p)

    admin = User.objects.create_superuser(username="root6", email="r6@x.io")
    client.force_login(admin)

    url = reverse(
        "wagtail_bulk_action",
        args=("wagtail_forum", "post", "unpublish"),
    )
    query = "&".join(f"id={p.pk}" for p in posts)

    # A real moderator always sees the GET confirmation page before POSTing
    # (the snippet list's "Unpublish" button). Check it too, not just the
    # POST — it renders a distinct template block (titletag) that a POST-only
    # test never touches (kimi-review follow-up: this caught a real
    # {% load %} bug, a missing wagtailadmin_tags for the intcomma filter,
    # that 500'd this exact page for every user, privileged or not).
    confirm_resp = client.get(f"{url}?{query}")
    assert confirm_resp.status_code == 200

    resp = client.post(f"{url}?{query}", data={})

    assert resp.status_code == 302
    for p in posts:
        p.refresh_from_db()
        assert p.live is False

    # get_execution_context() overrides user=self.request.user specifically so
    # takedowns attribute to the acting moderator, not "the system" (todo 265;
    # mirrors test_actor_attribution.py::test_api_delete_unpublish_logs_acting_user).
    entry = (
        ModelLogEntry.objects.filter(
            action="wagtail.unpublish", object_id=str(posts[0].pk)
        )
        .order_by("-timestamp")
        .first()
    )
    assert entry is not None
    assert entry.user == admin


@pytest.mark.django_db
def test_bulk_unpublish_needs_publish_not_only_change(client):
    """The bulk action asks what Wagtail's own unpublish asks, the publish
    permission: change_post alone took posts down (audit 2026-11-21 L6)."""
    from django.contrib.auth.models import Permission
    from django.urls import reverse
    from wagtail_forum.models import ForumProfile, Post, Topic

    author = User.objects.create_user(username="bulk_perm_author")
    ForumProfile.for_user(author)
    board = make_forum(name="BPerm", slug="bperm")
    topic = Topic.objects.create(board=board, title="BP", slug="bp", author=author)
    post = Post(
        topic=topic,
        author=author,
        is_opening_post=True,
        body=[{"type": "paragraph", "value": "<p>keep me</p>"}],
    )
    post.save()
    post.save_revision().publish()

    editor = User.objects.create_user(username="change_only", is_staff=True)
    editor.user_permissions.add(
        Permission.objects.get(
            content_type__app_label="wagtailadmin", codename="access_admin"
        ),
        Permission.objects.get(
            content_type__app_label="wagtail_forum", codename="change_post"
        ),
    )
    client.force_login(editor)
    url = reverse("wagtail_bulk_action", args=("wagtail_forum", "post", "unpublish"))

    client.post(f"{url}?id={post.pk}", data={})

    post.refresh_from_db()
    assert post.live is True


@pytest.mark.django_db
def test_bulk_unpublish_action_execution_context_carries_acting_user():
    """Pins `ForumUnpublishBulkAction.get_execution_context()`'s
    `user=self.request.user` override directly (todo 265).

    The end-to-end `ModelLogEntry` assertion in the test above CANNOT catch
    this override's removal. `wagtail.admin.auth.require_admin_access` wraps
    every admin view in `LogContext(user=request.user)`, and
    `LogActionRegistry.log()` does `user = user or
    get_active_log_context().user` — so a bulk unpublish dispatched through a
    real admin view is attributed to the acting moderator whether or not the
    override exists. The override is load-bearing only against a future caller
    outside that ambient context (the DRF paths pinned by
    test_actor_attribution.py have no LogContext at all).

    Same shape as test_schema.py::test_topic_list_view_guards_schema_generation:
    when an ambient framework fallback supplies the same value, only a direct
    unit test can pin the explicit override. Drop the override and this fails
    with `None != <admin>` (`super()` returns `{"self": self}`, no user key).
    """
    from django.test import RequestFactory
    from wagtail_forum.models import Post
    from wagtail_forum.wagtail_hooks import ForumUnpublishBulkAction

    admin = User.objects.create_superuser(username="ctxroot", email="ctx@x.io")
    request = RequestFactory().post("/cms/bulk/wagtail_forum/post/unpublish/")
    request.user = admin

    action = ForumUnpublishBulkAction(request, Post)

    # .get(), not ["user"]: with the override dropped this must be an
    # unambiguous value mismatch, not a KeyError that could be mistaken for
    # an unrelated crash during mutation verification.
    assert action.get_execution_context().get("user") == admin


@pytest.mark.django_db
def test_bulk_unpublish_action_blocks_user_without_change_permission(client):
    # check_perm gates on wagtail_forum.change_post — a staff user who can
    # reach /cms/ (access_admin) but lacks that specific permission must not
    # be able to unpublish via this action (kimi-review follow-up: the
    # golden-path test alone never proved check_perm actually blocks anyone).
    from django.contrib.auth.models import Permission
    from django.urls import reverse
    from wagtail_forum.models import ForumProfile, Post, Topic

    author = User.objects.create_user(username="perm_test_author")
    ForumProfile.for_user(author)
    board = make_forum(name="PermGeneral", slug="permgeneral")
    topic = Topic.objects.create(
        board=board, title="PermT", slug="permt", author=author
    )
    post = Post(
        topic=topic,
        author=author,
        is_opening_post=True,
        body=[{"type": "paragraph", "value": "<p>should stay live</p>"}],
    )
    post.save()
    post.save_revision().publish()

    # access_admin alone (no wagtail_forum.change_post) mirrors that
    # forum_host/bootstrap.py's own "Forum Moderators" group needs BOTH —
    # access_admin just to reach /cms/, change_post to actually moderate.
    staff = User.objects.create_user(username="no_change_perm", is_staff=True)
    staff.user_permissions.add(
        Permission.objects.get(
            content_type__app_label="wagtailadmin", codename="access_admin"
        )
    )
    client.force_login(staff)

    url = reverse("wagtail_bulk_action", args=("wagtail_forum", "post", "unpublish"))

    # GET the confirmation page first: proves check_perm was actually reached
    # and returned False for THIS object (not just "nothing happened", which
    # a negative-only assertion after POST can't distinguish from a broken
    # request that never dispatched at all — kimi-review follow-up).
    confirm_resp = client.get(f"{url}?id={post.pk}")
    assert confirm_resp.status_code == 200
    assert b"You don't have permission to unpublish this post" in confirm_resp.content

    client.post(f"{url}?id={post.pk}", data={})

    post.refresh_from_db()
    assert post.live is True


# --- CSV export + inspect view (Wagtail quick wins, item 4) -------------------
#
# ``list_export`` drives the "Download CSV/XLSX" button on the snippet index;
# ``inspect_view_enabled`` adds a read-only detail page. Pinned here because a
# column that resolves through a nullable FK (a message report has no post)
# would 500 the whole export, and because the headings are what a moderator
# sees in the spreadsheet.


def _admin_client(client):
    client.force_login(User.objects.create_superuser(username="root", email="r@x.io"))
    return client


def _post_report(detail="looks like a bot"):
    from wagtail_forum.models import Post, Report, Topic

    author = User.objects.create_user(username="author")
    reporter = User.objects.create_user(username="reporter")
    board = make_forum(name="General", slug="general")
    topic = Topic.objects.create(
        board=board, title="Seedling help", slug="seedling-help", author=author
    )
    post = Post.objects.create(topic=topic, author=author, is_opening_post=True)
    return Report.file(post, reporter, Report.SPAM, detail=detail)


def _message_report():
    from wagtail_forum.models import Conversation, Message, Report

    sender = User.objects.create_user(username="sender")
    recipient = User.objects.create_user(username="recipient")
    message = Message.objects.create(
        conversation=Conversation.between(sender, recipient), sender=sender, body="hi"
    )
    return Report.objects.create(
        message=message, reporter=recipient, reason=Report.ABUSE
    )


def _csv(resp):
    raw = b"".join(resp.streaming_content) if resp.streaming else resp.content
    return raw.decode("utf-8-sig").splitlines()


REPORT_HEADINGS = [
    "ID",
    "Status",
    "Reason",
    "Detail",
    "Topic",
    "Post",
    "Message",
    "Reporter",
    "Created",
    "Resolved at",
    "Resolved by",
]

TOPIC_HEADINGS = [
    "ID",
    "Title",
    "Forum",
    "Author",
    "Live",
    "Pinned",
    "Closed",
    "Replies",
    "Views",
    "Solved post ID",
    "Created",
    "Last post",
]


@pytest.mark.django_db
def test_report_csv_export_has_triage_columns(client):
    report = _post_report()

    resp = _admin_client(client).get("/cms/snippets/wagtail_forum/report/?export=csv")

    assert resp.status_code == 200
    assert resp["Content-Type"].startswith("text/csv")
    header, row = _csv(resp)[:2]
    assert header.split(",") == REPORT_HEADINGS
    assert "looks like a bot" in row
    assert "Seedling help" in row
    assert f"Post #{report.post_id}" in row
    assert "reporter" in row


@pytest.mark.django_db
def test_report_csv_export_survives_a_message_report(client):
    _post_report()
    _message_report()

    resp = _admin_client(client).get("/cms/snippets/wagtail_forum/report/?export=csv")

    assert resp.status_code == 200
    rows = _csv(resp)
    assert len(rows) == 3  # header + two reports
    assert any("sender: hi" in r for r in rows)


@pytest.mark.django_db
def test_topic_csv_export_has_triage_columns(client):
    report = _post_report()

    resp = _admin_client(client).get("/cms/snippets/wagtail_forum/topic/?export=csv")

    assert resp.status_code == 200
    header, row = _csv(resp)[:2]
    assert header.split(",") == TOPIC_HEADINGS
    assert row.startswith(f"{report.post.topic_id},Seedling help,General,author,True")


@pytest.mark.django_db
def test_report_inspect_view_is_reachable(client):
    from django.urls import reverse
    from wagtail_forum.models import Report

    report = _post_report()
    url = reverse(Report.snippet_viewset.get_url_name("inspect"), args=[report.pk])

    resp = _admin_client(client).get(url)

    assert resp.status_code == 200
    assert b"looks like a bot" in resp.content


@pytest.mark.django_db
def test_topic_inspect_view_is_reachable(client):
    from django.urls import reverse
    from wagtail_forum.models import Topic

    topic = _post_report().post.topic
    url = reverse(Topic.snippet_viewset.get_url_name("inspect"), args=[topic.pk])

    resp = _admin_client(client).get(url)

    assert resp.status_code == 200
    assert b"seedling-help" in resp.content


@pytest.mark.django_db
def test_post_listing_search_matches_a_body_prefix(client):
    """Pins `index.AutocompleteField("body")` on Post (audit 2026-09-04 L10),
    the Post half of test_topic_listing_search_matches_a_title_prefix: with
    PostViewSet.search_fields=["body"] but no AutocompleteField, Wagtail's
    admin `search_queryset` falls back to whole-word search() (plus a
    RuntimeWarning pytest does not fail on), so "photosynth" stops matching
    "photosynthesis basics" in the CMS with every test still green."""
    from wagtail_forum.models import ForumProfile, Post, Topic

    author = User.objects.create_user(username="prefix_search_author")
    ForumProfile.for_user(author)
    board = make_forum(name="PGeneral", slug="pgeneral")
    topic = Topic.objects.create(board=board, title="PT", slug="pt", author=author)
    post = Post(
        topic=topic,
        author=author,
        is_opening_post=True,
        body=[{"type": "paragraph", "value": "<p>photosynthesis basics</p>"}],
    )
    post.save()
    post.save_revision().publish()

    admin = User.objects.create_superuser(username="root_pp", email="rpp@x.io")
    client.force_login(admin)

    resp = client.get("/cms/snippets/wagtail_forum/post/?q=photosynth")

    assert resp.status_code == 200
    # Mutation-checked (code review, PR #629): with the AutocompleteField
    # removed the page says "No posts" — `str(post.pk)` still matched asset
    # hashes, so only a rendered-row marker pins the field.
    assert b"No posts" not in resp.content
    assert f"/post/edit/{post.pk}/".encode() in resp.content


@pytest.mark.django_db
def test_badge_snippet_list_is_reachable_in_admin(client):
    """todo 348: badges are CMS-curated snippets in the Forum group."""
    from wagtail_forum.models import Badge, BadgeMetric, BadgeRule

    admin = User.objects.create_superuser(username="root", email="r@x.io")
    badge = Badge.objects.create(slug="listed", name="Listed")
    BadgeRule.objects.create(badge=badge, metric=BadgeMetric.POSTS, threshold=1)
    client.force_login(admin)

    resp = client.get("/cms/snippets/wagtail_forum/badge/")

    assert resp.status_code == 200
    assert "Listed" in resp.content.decode()


@pytest.mark.django_db
def test_badge_snippet_create_form_saves_inline_rules(client):
    """The genuinely new Wagtail surface (todo 348 review): a ClusterableModel
    snippet whose InlinePanel child formset must persist through the real
    create view, not just list."""
    from django.urls import reverse
    from wagtail_forum.models import Badge

    admin = User.objects.create_superuser(username="root", email="r@x.io")
    client.force_login(admin)
    url = reverse(Badge.snippet_viewset.get_url_name("add"))
    assert client.get(url).status_code == 200

    resp = client.post(
        url,
        {
            "name": "Helper",
            "slug": "helper",
            "description": "Answered a question.",
            "order": "5",
            "is_active": "on",
            "rules-TOTAL_FORMS": "1",
            "rules-INITIAL_FORMS": "0",
            "rules-MIN_NUM_FORMS": "1",
            "rules-MAX_NUM_FORMS": "1000",
            "rules-0-metric": "solutions_accepted",
            "rules-0-threshold": "1",
            "rules-0-ORDER": "1",
            "rules-0-DELETE": "",
        },
    )

    assert resp.status_code == 302, resp.content.decode()[:2000]
    badge = Badge.objects.get(slug="helper")
    rule = badge.rules.get()
    assert (rule.metric, rule.threshold) == ("solutions_accepted", 1)


@pytest.mark.django_db
def test_profile_snippet_edit_form_never_renders_the_token_or_preference_json(client):
    """The FCM token is a credential and the preference overrides are only
    valid through the API's validation (todo 343) — neither may appear as a
    raw admin input (cross-cutting review)."""
    from django.urls import reverse
    from wagtail_forum.models import ForumProfile

    admin = User.objects.create_superuser(username="root_prefs", email="rp@x.io")
    client.force_login(admin)
    member = User.objects.create_user(username="prefs-member")
    profile = ForumProfile.for_user(member)

    resp = client.get(
        reverse("wagtailsnippets_wagtail_forum_forumprofile:edit", args=[profile.pk])
    )

    assert resp.status_code == 200
    html = resp.content.decode()
    assert 'name="notification_preferences"' not in html
    assert 'name="fcm_token"' not in html
    assert 'name="bio"' in html  # the ordinary fields still render


def _posts_for_list(count, topic_title="Yellow leaves"):
    from wagtail_forum.models import Post, Topic

    author = User.objects.create_user(username="listed")
    board = make_forum(name="Listed", slug="listed")
    topic = Topic.objects.create(
        board=board, title=topic_title, slug="listed-topic", author=author
    )
    return [
        Post.objects.create(
            topic=topic,
            author=author,
            is_opening_post=(index == 0),
            body=[{"type": "paragraph", "value": f"<p>words{index} &amp; more</p>"}],
        )
        for index in range(count)
    ]


POST_LIST = "/cms/snippets/wagtail_forum/post/"


@pytest.mark.django_db
def test_post_list_shows_an_excerpt_and_the_date_newest_first(client):
    """F68: rows were "Post #12 in 3", oldest first, with no date."""
    posts = _posts_for_list(3)
    admin = User.objects.create_superuser(username="root", email="r@x.io")
    client.force_login(admin)

    resp = client.get(POST_LIST)

    body = resp.content.decode()
    assert [p.pk for p in resp.context["object_list"]] == [p.pk for p in posts[::-1]]
    for index, post in enumerate(posts):
        assert f"Post #{post.pk}: words{index} &amp; more" in body
    assert "Created at" in body
    assert "ordering=created_at" in body  # the date column sorts


@pytest.mark.django_db
def test_post_list_breaks_a_date_tie_by_newest_id(client):
    from django.utils import timezone
    from wagtail_forum.models import Post

    posts = _posts_for_list(4)
    Post.objects.update(created_at=timezone.now())
    admin = User.objects.create_superuser(username="root", email="r@x.io")
    client.force_login(admin)

    for query in ("", "?ordering=-created_at"):
        listed = client.get(POST_LIST + query).context["object_list"]
        assert [p.pk for p in listed] == [p.pk for p in posts[::-1]]
    listed = client.get(POST_LIST + "?ordering=created_at").context["object_list"]
    assert [p.pk for p in listed] == [p.pk for p in posts]


@pytest.mark.django_db
def test_post_list_can_be_searched_while_sorted_by_date(client):
    # A search sorted by a column the index does not declare is a 500.
    posts = _posts_for_list(2)
    admin = User.objects.create_superuser(username="root", email="r@x.io")
    client.force_login(admin)

    resp = client.get(POST_LIST + "?q=more&ordering=-created_at")

    assert resp.status_code == 200
    assert [p.pk for p in resp.context["object_list"]] == [p.pk for p in posts[::-1]]


@pytest.mark.django_db
def test_post_list_query_count_does_not_grow_with_rows(client):
    from django.db import connection
    from django.test.utils import CaptureQueriesContext
    from wagtail_forum.models import Post

    posts = _posts_for_list(2)
    admin = User.objects.create_superuser(username="root", email="r@x.io")
    client.force_login(admin)
    client.get(POST_LIST)  # warm per-process caches

    with CaptureQueriesContext(connection) as few:
        client.get(POST_LIST)
    for index in range(6):
        author = User.objects.create_user(username=f"more{index}")
        Post.objects.create(
            topic=posts[0].topic,
            author=author,
            body=[{"type": "paragraph", "value": "<p>x</p>"}],
        )
    with CaptureQueriesContext(connection) as many:
        client.get(POST_LIST)

    assert len(many) == len(few)


@pytest.mark.django_db
@pytest.mark.parametrize("count", [1, 2])
def test_bulk_unpublish_confirmation_names_posts_by_their_text(client, count):
    from urllib.parse import urlencode

    from django.urls import reverse

    posts = _posts_for_list(count)
    admin = User.objects.create_superuser(username="root", email="r@x.io")
    client.force_login(admin)
    url = reverse("wagtail_bulk_action", args=("wagtail_forum", "post", "unpublish"))

    query = urlencode([("id", p.pk) for p in posts])
    body = client.get(f"{url}?{query}").content.decode()

    main = body[body.index("<main") :]
    for index, post in enumerate(posts):
        assert f"Post #{post.pk}: words{index} &amp; more" in main


@pytest.mark.django_db
def test_bulk_unpublish_confirmation_still_names_a_topic_by_its_title(client):
    from django.urls import reverse

    post = _posts_for_list(1, topic_title="Wilting fern")[0]
    admin = User.objects.create_superuser(username="root", email="r@x.io")
    client.force_login(admin)
    url = reverse("wagtail_bulk_action", args=("wagtail_forum", "topic", "unpublish"))

    body = client.get(f"{url}?id={post.topic_id}").content.decode()

    assert "Wilting fern" in body[body.index("<main") :]


@pytest.mark.django_db
def test_a_post_without_text_still_has_a_row_title():
    post = _posts_for_list(1)[0]
    post.body = []
    assert post.admin_title == f"Post #{post.pk}: (no text)"


# --- Staff-set trust (audit 2026-11-24 F53) ----------------------------------


def _member_with_posts(count, username="trusted"):
    from wagtail_forum.models import ForumProfile, Post, Topic

    author = User.objects.create_user(username=username)
    board = make_forum(name="Trust", slug=f"trust-{username}")
    topic = Topic.objects.create(board=board, title="T", slug="t", author=author)
    for _ in range(count):
        _publish(Post(topic=topic, author=author, body=[]))
    return topic, ForumProfile.objects.get(user=author)


def _publish(post):
    post.live = False
    post.save()
    post.save_revision().publish()


def _edit_profile(client, profile, **changes):
    """POST the profile edit form as the page rendered it, plus ``changes``."""
    from django.urls import reverse
    from wagtail_forum.models import ForumProfile

    url = reverse(ForumProfile.snippet_viewset.get_url_name("edit"), args=[profile.pk])
    page = client.get(url)
    assert page.status_code == 200
    form = page.context["form"]
    data = {}
    for field in form:
        value = field.value()
        if value is not None and value is not False:
            data[field.html_name] = value
    resp = client.post(url, {**data, **changes})
    assert resp.status_code == 302, resp.context["form"].errors
    profile.refresh_from_db()
    return form


@pytest.mark.django_db
def test_a_staff_demotion_survives_the_members_next_post(client):
    from wagtail_forum.models import Post

    topic, profile = _member_with_posts(6)
    assert profile.trust_level == 2
    admin = _admin_client(client)

    _edit_profile(admin, profile, trust_level_override="0")
    assert profile.trust_level == 0

    _publish(Post(topic=topic, author=profile.user, body=[]))
    profile.refresh_from_db()
    assert profile.post_count == 7
    assert profile.trust_level == 0


@pytest.mark.django_db
def test_a_staff_promotion_survives_posts_being_taken_down(client):
    from wagtail_forum.models import Post

    topic, profile = _member_with_posts(1)
    _edit_profile(_admin_client(client), profile, trust_level_override="1")

    Post.objects.filter(author=profile.user).first().unpublish()

    profile.refresh_from_db()
    assert profile.post_count == 0
    assert profile.trust_level == 1


@pytest.mark.django_db
@pytest.mark.parametrize("level", ["0", "4"])
def test_clearing_a_staff_level_returns_to_the_earned_one(client, level):
    _, profile = _member_with_posts(6)
    admin = _admin_client(client)
    _edit_profile(admin, profile, trust_level_override=level)
    assert profile.trust_level == int(level)

    _edit_profile(admin, profile, trust_level_override="")

    assert profile.trust_level_override is None
    assert profile.trust_level == 2


@pytest.mark.django_db
def test_an_unrelated_profile_edit_leaves_the_trust_level_alone(client):
    from wagtail_forum.models import ForumProfile

    # A level granted before the override existed keeps today's behaviour.
    _, profile = _member_with_posts(1)
    ForumProfile.objects.filter(pk=profile.pk).update(trust_level=3)

    form = _edit_profile(_admin_client(client), profile, title="Head moderator")

    assert profile.title == "Head moderator"
    assert profile.trust_level == 3
    assert profile.trust_level_override is None
    # One control: the derived level is shown, not edited.
    assert "trust_level" not in form.fields


def _forum_search_link(user):
    """Whether Wagtail's admin search offers ``user`` the forum area (the
    pages search page itself needs page permissions these users lack)."""
    from django.test import RequestFactory
    from wagtail.admin.search import admin_search_areas

    request = RequestFactory().get("/cms/")
    request.user = user
    return "forum" in {
        area.name for area in admin_search_areas.search_items_for_request(request)
    }


@pytest.mark.django_db
def test_forum_search_area_is_hidden_from_an_admin_without_forum_permissions():
    """The search area links to the Topic listing, which such a user cannot
    open (audit 2026-11-24 F11)."""
    from django.contrib.auth.models import Permission

    user = User.objects.create_user(username="editor")
    user.user_permissions.set(Permission.objects.filter(codename="access_admin"))

    assert not _forum_search_link(User.objects.get(pk=user.pk))


@pytest.mark.django_db
def test_forum_search_area_is_shown_to_a_forum_moderator():
    from django.contrib.auth.models import Permission
    from wagtail_forum.models import ForumModerator

    user = User.objects.create_user(username="fern-mod")
    user.user_permissions.set(Permission.objects.filter(codename="access_admin"))
    ForumModerator.objects.create(
        forum=make_forum(name="Ferns", slug="ferns"), user=user
    )

    assert _forum_search_link(User.objects.get(pk=user.pk))


@pytest.mark.django_db
def test_report_edit_form_shows_resolution_fields_without_inputs(client):
    """resolved_at/resolved_by are a record of the decision, not raw inputs
    (audit 2026-11-24 F67): shown, never posted."""
    from django.urls import reverse
    from django.utils import timezone
    from wagtail_forum.models import Report

    before = timezone.now()

    report = _post_report()
    url = reverse(Report.snippet_viewset.get_url_name("edit"), args=[report.pk])
    admin = _admin_client(client)

    resp = admin.get(url)

    assert resp.status_code == 200
    html = resp.content.decode()
    assert 'name="resolved_at"' not in html
    assert 'name="resolved_by"' not in html
    assert "Resolved at" in html  # still displayed, read-only
    assert 'name="status"' in html  # the decision itself stays editable

    other = User.objects.create_user(username="someone")
    form = resp.context["form"]
    data = {
        name: form[name].value() if form[name].value() is not None else ""
        for name in form.fields
    }
    original = (report.reporter_id, report.reason, report.detail)
    data.update(
        status=Report.DISMISSED,
        resolved_at="2020-01-01 00:00",
        resolved_by=str(other.pk),
        reporter=str(other.pk),
        reason="other",
        detail="rewritten by a moderator",
    )
    resp = admin.post(url, data)

    assert resp.status_code == 302, resp.content.decode()[:2000]
    report.refresh_from_db()
    assert report.status == Report.DISMISSED
    # Closing the report records who closed it and when.
    assert report.resolved_by_id == resp.wsgi_request.user.pk
    assert report.resolved_at is not None and report.resolved_at >= before
    # What the reporter said cannot be rewritten once the report exists.
    assert (report.reporter_id, report.reason, report.detail) == original


@pytest.mark.django_db
def test_topic_admin_names_the_board_a_forum(client):
    """Every other admin screen says "forum"; the Topic form, listing and
    inspect view said "Board" (audit 2026-11-24 F74)."""
    from django.urls import reverse
    from wagtail_forum.models import Topic

    report = _post_report()
    admin = _admin_client(client)

    assert str(Topic._meta.get_field("board").verbose_name) == "forum"
    for view, args in (
        ("list", []),
        ("edit", [report.post.topic_id]),
        ("inspect", [report.post.topic_id]),
    ):
        html = admin.get(
            reverse(Topic.snippet_viewset.get_url_name(view), args=args)
        ).content.decode()
        assert ">Board<" not in html and "Board\n" not in html, view
        assert "Forum" in html, view


@pytest.mark.django_db
def test_homepage_summary_line_is_translatable(client):
    """The summary line goes through ngettext, so a locale can translate it
    and its plural (audit 2026-11-24 F74)."""
    from unittest import mock

    from django.template.loader import render_to_string
    from django.utils import translation

    with mock.patch.object(
        translation, "ngettext", wraps=translation.ngettext
    ) as ngettext:
        html = render_to_string(
            "wagtail_forum/homepage/site_summary_moderation.html",
            {"count": 2, "moderation_url": "/x/"},
        )

    assert "2 Forum posts awaiting moderation" in html
    assert any(
        "awaiting moderation" in str(call.args[0]) for call in ngettext.call_args_list
    )

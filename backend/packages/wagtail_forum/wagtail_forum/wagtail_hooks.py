from functools import cached_property

from django.db import transaction
from django.urls import path, reverse
from django.utils import timezone
from django.utils.translation import gettext_lazy as _
from django.utils.translation import ngettext
from wagtail import hooks
from wagtail.actions.unpublish import UnpublishAction
from wagtail.admin.forms import WagtailAdminModelForm
from wagtail.admin.panels import FieldPanel, ObjectList
from wagtail.admin.panels.model_utils import extract_panel_definitions_from_model_class
from wagtail.admin.search import SearchArea
from wagtail.admin.site_summary import SummaryItem
from wagtail.admin.widgets import Button
from wagtail.log_actions import log
from wagtail.permissions import register_permission_policy
from wagtail.snippets.bulk_actions.snippet_bulk_action import SnippetBulkAction
from wagtail.snippets.models import register_snippet
from wagtail.snippets.views.chooser import (
    ChooseResultsView,
    ChooseView,
    SnippetChooserViewSet,
)
from wagtail.snippets.views.snippets import (
    IndexView,
    InspectView,
    SnippetViewSet,
    SnippetViewSetGroup,
)

from .admin.forums import ForumViewSet
from .admin.reported_message import (
    READ_MESSAGE_LOG_ACTION,
    REMOVE_MESSAGE_LOG_ACTION,
    RemoveReportedMessageView,
    can_remove_reported_message,
)
from .models import Badge, ForumProfile, Message, Post, Report, Topic, TrustLevel
from .permissions import (
    LIST_ACTIONS,
    ForumScopedPermissionPolicy,
    forum_ids_moderated_by,
    post_policy,
    report_policy,
    scope_object_urls,
    topic_policy,
)

# Per-forum moderators (todo 674): each snippet's own permissions, plus the
# moderation actions for the moderators of the forum the row is in.
for _policy in (topic_policy, post_policy, report_policy):
    register_permission_policy(_policy.model, _policy, exact_class=True)


def scoped_chooser_viewset(policy: ForumScopedPermissionPolicy):
    """The snippet chooser for ``policy``'s model, listing only what the
    policy's listing shows the user (round-1 review): the chooser modal is a
    second listing, and an unscoped one would show a forum moderator every
    forum's topics and posts, hidden forums' included."""

    class ScopedChooseView(ChooseView):
        def get_object_list(self):
            return policy.scope(super().get_object_list(), self.request.user)

    class ScopedChooseResultsView(ChooseResultsView):
        def get_object_list(self):
            return policy.scope(super().get_object_list(), self.request.user)

    class ScopedSnippetChooserViewSet(SnippetChooserViewSet):
        choose_view_class = ScopedChooseView
        choose_results_view_class = ScopedChooseResultsView

    return ScopedSnippetChooserViewSet


class ForumScopedSnippetViewSet(SnippetViewSet):
    """A snippet a forum moderator may moderate in their forums only: the
    listing and the chooser are narrowed and every object URL refuses other
    forums' rows."""

    scoped_policy: ForumScopedPermissionPolicy

    @cached_property
    def chooser_viewset_class(self):
        return scoped_chooser_viewset(self.scoped_policy)

    def scope_queryset(self, qs, request):
        return self.scoped_policy.scope(qs, request.user)

    def get_urlpatterns(self):
        return scope_object_urls(super().get_urlpatterns(), self.scoped_policy)


class TopicAdminForm(WagtailAdminModelForm):
    """A forum moderator may move a topic only to another forum they
    moderate (owner decision 2026-10-30); the source is already theirs, or
    the edit page would have refused them. Only ``change_topic`` itself, the
    permission the edit view needs, offers every forum."""

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        user = self.for_user
        board = self.fields.get("board")
        if (
            board is not None
            and user is not None
            and not topic_policy.has_model_perm(user, ("change",))
        ):
            board.queryset = board.queryset.filter(pk__in=forum_ids_moderated_by(user))


class PostAdminForm(WagtailAdminModelForm):
    """The same rule for a post's topic (round-1 review): a forum moderator
    may move a post only into a topic of a forum they moderate. Without this,
    the post's ``topic`` field offered every topic, hidden forums' included."""

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        user = self.for_user
        topic = self.fields.get("topic")
        if (
            topic is not None
            and user is not None
            and not post_policy.has_model_perm(user, ("change",))
        ):
            topic.queryset = topic.queryset.filter(
                board_id__in=forum_ids_moderated_by(user)
            )


class ReportAdminForm(WagtailAdminModelForm):
    """A forum moderator editing a report in their forum (round-1 review):
    its post may only be one of their forums' posts, and its message, a
    private message only a post-less report has, is never offered at all.

    Anyone else is offered the reported message only (audit 2026-11-24 F84):
    a report opens its message's text, so a free choice would open every
    private message."""

    # What the reporter said is their record, not the moderator's (audit
    # 2026-11-24 F67): fixed once the report exists.
    reporter_fields = ("reporter", "reason", "detail")
    # A status that closes a report: the moderator who sets it resolved it.
    resolved_statuses = (Report.ACTIONED, Report.DISMISSED)

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        if self.instance.pk:
            for name in self.reporter_fields:
                if name in self.fields:
                    self.fields[name].disabled = True
        user = self.for_user
        if "message" in self.fields:
            self.fields["message"].queryset = Message.objects.filter(
                pk=self.instance.message_id
            )
        if user is None or report_policy.has_model_perm(user, ("change",)):
            return
        if "post" in self.fields:
            self.fields["post"].queryset = self.fields["post"].queryset.filter(
                topic__board_id__in=forum_ids_moderated_by(user)
            )
        if "message" in self.fields:
            self.fields["message"].queryset = Message.objects.none()

    def save(self, commit=True):
        if (
            "status" in self.changed_data
            and self.instance.status in self.resolved_statuses
        ):
            self.instance.resolved_at = timezone.now()
            self.instance.resolved_by = self.for_user
        return super().save(commit)


class ForumProfileAdminForm(WagtailAdminModelForm):
    """Staff set ``trust_level_override``; the level in force follows it at
    once. Clearing it goes back to the level the member's posts earn now,
    whatever staff had set."""

    def save(self, commit=True):
        if "trust_level_override" not in self.changed_data:
            return super().save(commit)
        from .signals import _refresh_profile

        override = self.instance.trust_level_override
        # NEW when cleared: the recount treats a level above the earned one
        # as granted by hand and would keep it.
        self.instance.trust_level = TrustLevel.NEW if override is None else override
        with transaction.atomic():
            instance = super().save(commit)
            if commit and override is None:
                _refresh_profile(instance.user_id)
                instance.refresh_from_db(fields=["trust_level", "post_count"])
        return instance


class TopicViewSet(ForumScopedSnippetViewSet):
    scoped_policy = topic_policy
    edit_handler = ObjectList(Topic.panels, base_form_class=TopicAdminForm)
    model = Topic
    icon = "form"
    menu_label = _("Topics")
    list_display = ["title", "board", "author", "live", "reply_count"]
    list_filter = ["live"]
    search_fields = ["title"]
    # CSV/XLSX download + read-only inspect page (Wagtail quick wins, item
    # 4). Export columns are the moderation-triage set: enough to spot a
    # spam wave (author, created, live) and thread health (replies, views,
    # solved) without a shell. Headings are explicit so the spreadsheet
    # doesn't depend on verbose_name drift.
    list_export = [
        "id",
        "title",
        "board",
        "author",
        "live",
        "is_pinned",
        "is_closed",
        "reply_count",
        "view_count",
        "solved_post_id",
        "created_at",
        "last_post_at",
    ]
    export_headings = {
        "id": _("ID"),
        "title": _("Title"),
        "board": _("Forum"),
        "author": _("Author"),
        "live": _("Live"),
        "is_pinned": _("Pinned"),
        "is_closed": _("Closed"),
        "reply_count": _("Replies"),
        "view_count": _("Views"),
        "solved_post_id": _("Solved post ID"),
        "created_at": _("Created"),
        "last_post_at": _("Last post"),
    }
    export_filename = "forum-topics"
    inspect_view_enabled = True
    inspect_view_fields = [
        "title",
        "slug",
        "board",
        "author",
        "live",
        "is_pinned",
        "is_closed",
        "tags",
        "reply_count",
        "view_count",
        "solved_post",
        "solved_at",
        "last_post_at",
        "last_post_author",
        "created_at",
        "updated_at",
    ]

    def get_queryset(self, request):
        qs = super().get_queryset(request)
        if qs is None:
            qs = self.model.objects.all()
        qs = self.scope_queryset(qs, request)
        return qs.select_related("board", "author", "last_post_author")


class PostIndexView(IndexView):
    # Newest first: a moderator triages what just arrived.
    default_ordering = "-created_at"

    def order_queryset(self, queryset):
        # Tie-break by id, in the same direction: pages must not overlap. Not
        # on a search, whose backend sorts only by declared index fields.
        if not self.is_searching and self.ordering in ("created_at", "-created_at"):
            tie_break = "-pk" if self.ordering.startswith("-") else "pk"
            return queryset.order_by(self.ordering, tie_break)
        return super().order_queryset(queryset)


class PostViewSet(ForumScopedSnippetViewSet):
    scoped_policy = post_policy
    edit_handler = ObjectList(Post.panels, base_form_class=PostAdminForm)
    model = Post
    icon = "comment"
    menu_label = _("Posts")
    index_view_class = PostIndexView
    list_display = ["admin_title", "topic", "author", "live", "created_at"]
    list_filter = ["live"]
    # Post is index.Indexed with one SearchField ("body"); this list is passed
    # through to the search backend as the `fields` filter, not a separate ORM
    # icontains mechanism (audit M20; wagtail/admin/views/generic/base.py
    # search_queryset()).
    search_fields = ["body"]

    def get_queryset(self, request):
        qs = super().get_queryset(request)
        if qs is None:
            qs = self.model.objects.all()
        qs = self.scope_queryset(qs, request)
        return qs.select_related("topic", "author")


class ForumProfileViewSet(SnippetViewSet):
    model = ForumProfile
    icon = "user"
    menu_label = _("Profiles")
    list_display = ["__str__", "trust_level", "trust_level_override", "post_count"]
    list_filter = ["trust_level"]
    # ForumProfile is a plain model (not index.Indexed), so this list drives a
    # direct ORM icontains filter, not the search backend (audit M20).
    search_fields = ["user__username"]
    # Never render as raw admin inputs: the FCM token is a device credential
    # and the preference overrides are only valid through the API's
    # validate_preferences contract (cross-cutting review, todo 343) — an
    # auto-generated JSON field would let an admin store any shape.
    exclude_form_fields = ["fcm_token", "notification_preferences"]

    def get_edit_handler(self):
        # The level in force is derived: shown, and changed only through
        # `trust_level_override` (a recount would revert a direct edit).
        panels = [
            (
                FieldPanel("trust_level", read_only=True)
                if panel.field_name == "trust_level"
                else panel
            )
            for panel in extract_panel_definitions_from_model_class(
                self.model, exclude=self.get_exclude_form_fields()
            )
        ]
        return ObjectList(panels, base_form_class=ForumProfileAdminForm).bind_to_model(
            self.model
        )

    def get_queryset(self, request):
        # __str__ falls back to user.get_username() — N+1 without this.
        qs = super().get_queryset(request)
        if qs is None:
            qs = self.model.objects.all()
        return qs.select_related("user")


class ReportInspectView(InspectView):
    """Shows a message report's whole message, that one only, to a moderator
    holding view or change on reports; each such read is logged. The queue,
    the listing and the export keep their excerpt."""

    message_fields = (
        "message_sender",
        "message_sent_at",
        "message_text",
        "message_removed_at",
    )

    def shows_message(self):
        return self.object.message_id is not None and report_policy.has_model_perm(
            self.request.user, ("view", "change")
        )

    def get(self, request, *args, **kwargs):
        response = super().get(request, *args, **kwargs)
        if self.shows_message():
            log(
                instance=self.object,
                action=READ_MESSAGE_LOG_ACTION,
                user=request.user,
            )
        return response

    def get_fields_context(self):
        hidden = ("message_summary",) if self.shows_message() else self.message_fields
        return [
            self.get_context_for_field(name)
            for name in self.fields
            if name not in hidden
        ]

    @cached_property
    def header_more_buttons(self):
        buttons = list(super().header_more_buttons)
        if can_remove_reported_message(self.request.user, self.object):
            buttons.append(
                Button(
                    _("Remove message"),
                    url=reverse(
                        Report.snippet_viewset.get_url_name(  # type: ignore[attr-defined]
                            "remove_message"
                        ),
                        args=[self.object.pk],
                    ),
                    icon_name="bin",
                    priority=30,
                )
            )
        return buttons


class ReportViewSet(ForumScopedSnippetViewSet):
    scoped_policy = report_policy
    model = Report
    inspect_view_class = ReportInspectView

    def get_urlpatterns(self):
        # Guarded like the other object URLs; the view asks for `change` too.
        return super().get_urlpatterns() + scope_object_urls(
            [
                path(
                    "remove-message/<str:pk>/",
                    RemoveReportedMessageView.as_view(),
                    name="remove_message",
                )
            ],
            self.scoped_policy,
        )

    # The record of a decision, shown but never typed in (audit 2026-11-24
    # F67): ReportAdminForm.save fills them when a status change closes the
    # report, as auto-hide and Remove message do.
    read_only_fields = ("resolved_at", "resolved_by")

    def get_edit_handler(self):
        # Report has no panels: Wagtail's own fallback, on ReportAdminForm.
        panels = [
            (
                FieldPanel(panel.field_name, read_only=True)
                if panel.field_name in self.read_only_fields
                else panel
            )
            for panel in extract_panel_definitions_from_model_class(
                self.model, exclude=self.get_exclude_form_fields()
            )
        ]
        return ObjectList(panels, base_form_class=ReportAdminForm).bind_to_model(
            self.model
        )

    icon = "warning"
    menu_label = _("Reports")
    # "post" is unchanged from before todo 319/M10 (blank for a message
    # report, same as always). "message_summary" is additive — a report has
    # exactly one of post/message set (forum_report_exactly_one_target), so
    # exactly one of the two columns is populated per row.
    list_display = [
        "post",
        "message_summary",
        "reporter",
        "reason",
        "status",
        "created_at",
    ]
    list_filter = ["status", "reason"]
    # CSV/XLSX download + inspect page (Wagtail quick wins, item 4). Every
    # column is safe for BOTH report shapes: `topic_title` and
    # `message_summary` are model properties that return "" for the other
    # target, because the export resolves dotted paths with multigetattr
    # and a NULL post would 500 the whole download (see Report.topic_title).
    list_export = [
        "id",
        "status",
        "reason",
        "detail",
        "topic_title",
        "post",
        "message_summary",
        "reporter",
        "created_at",
        "resolved_at",
        "resolved_by",
    ]
    export_headings = {
        "id": _("ID"),
        "status": _("Status"),
        "reason": _("Reason"),
        "detail": _("Detail"),
        "topic_title": _("Topic"),
        "post": _("Post"),
        "message_summary": _("Message"),
        "reporter": _("Reporter"),
        "created_at": _("Created"),
        "resolved_at": _("Resolved at"),
        "resolved_by": _("Resolved by"),
    }
    export_filename = "forum-reports"
    inspect_view_enabled = True
    inspect_view_fields = [
        "status",
        "reason",
        "detail",
        "topic_title",
        "post",
        "message_summary",
        *ReportInspectView.message_fields,
        "reporter",
        "created_at",
        "resolved_at",
        "resolved_by",
    ]

    def get_queryset(self, request):
        qs = super().get_queryset(request)
        if qs is None:
            qs = self.model.objects.all()
        qs = self.scope_queryset(qs, request)
        return qs.select_related(
            "post",
            "post__topic",  # topic_title (export/inspect)
            "message__sender",
            "message__conversation",
            "reporter",
            "resolved_by",
        )


class BadgeViewSet(SnippetViewSet):
    """CMS-curated badges (todo 348): a host adds or retunes a badge here —
    rules are inline on the edit form — with no code change."""

    model = Badge
    icon = "pick"
    menu_label = _("Badges")
    list_display = ["name", "slug", "is_active", "order"]
    list_filter = ["is_active"]
    search_fields = ["name", "slug"]


class ForumViewSetGroup(SnippetViewSetGroup):
    # ForumViewSet is a plain ModelViewSet (categories and forums are not
    # snippets, todo 666); the group only gives it a place in this menu.
    items = (
        ForumViewSet,
        TopicViewSet,
        PostViewSet,
        ForumProfileViewSet,
        ReportViewSet,
        BadgeViewSet,
    )
    menu_icon = "group"
    menu_label = _("Forum")
    menu_name = "forum"


register_snippet(ForumViewSetGroup)


@hooks.register("register_log_actions")
def register_forum_structure_log_actions(actions):
    """The structure screen's own log actions (todo 729) and the reported
    private message's. A forum delete
    logs Wagtail's ``wagtail.delete`` with the topics choice in its data."""
    from .admin.forum_delete import CHANGE_TYPE_LOG_ACTION
    from .admin.forum_structure_tree import MOVE_LOG_ACTION

    actions.register_action(CHANGE_TYPE_LOG_ACTION, _("Change type"), _("Type changed"))
    actions.register_action(MOVE_LOG_ACTION, _("Move"), _("Moved"))
    actions.register_action(
        READ_MESSAGE_LOG_ACTION,
        _("Read reported message"),
        _("Reported private message read"),
    )
    actions.register_action(
        REMOVE_MESSAGE_LOG_ACTION,
        _("Remove reported message"),
        _("Reported private message removed"),
    )


def _pending_moderation_count(user=None):
    """Posts waiting for a moderator: exactly the rows of the pending-content
    page (``admin_views.pending_posts``) the summary item links to, so the
    count never disagrees with the page it opens (todo 423).

    SpamCheckTask resolves synchronously within the same request, so
    IN_PROGRESS never outlives it. What persists is NEEDS_CHANGES content the
    spam check held, a crashed spam BACKEND included (the task is rejected
    with the error since todo 561), and a never-published draft whose
    moderation step failed some other way: Wagtail's AbstractWorkflow.start()
    is @transaction.atomic, so that rolls its WorkflowState back and only
    "never published, still a draft" still finds it.

    This count and the page are the only signal: moderators are not pushed
    or emailed when something is waiting (owner decision 2026-09-28)."""
    from .admin_views import pending_posts, pending_posts_for

    # A forum moderator counts their own forums' rows (todo 674), the rows
    # their page lists.
    return (pending_posts_for(user) if user is not None else pending_posts()).count()


class ForumModerationSummaryItem(SummaryItem):
    # SummaryItem is a Component: __init__ only takes request, and rendering
    # is template-driven (get_context_data + template_name), NOT the
    # positional-args constructor apps/blog/wagtail_hooks.py uses — that
    # older API doesn't exist on this installed Wagtail version (confirmed
    # via wagtail.images.wagtail_hooks.ImagesSummaryItem, the in-tree
    # precedent this mirrors).
    order = 210
    template_name = "wagtail_forum/homepage/site_summary_moderation.html"

    def __init__(self, request, count):
        super().__init__(request)
        self.count = count

    def get_context_data(self, parent_context):
        from django.urls import reverse

        return {
            "count": self.count,
            # Resolved, not hardcoded: the admin mount (/cms/ here) is host
            # config, and this package is reusable (audit 2026-07-17 M1).
            # The pending-content page, whose rows are what this counts and
            # where one Approve publishes a whole thread (todo 423).
            "moderation_url": reverse("wagtail_forum_pending:index"),
        }


@hooks.register("after_edit_snippet")
def screen_admin_edit_of_a_pending_opening_post(request, instance):
    """A plain "Save draft" of a never-published opening post is screened
    like the author's API edit, and never published (todo 579). Publish and
    the workflow actions are left alone: Publish is the moderator approving,
    and Submit/Resubmit already run the spam check, which does not publish
    such a post on a re-screen (``SpamCheckTask``)."""
    if not isinstance(instance, Post) or request.method != "POST":
        return None
    if any(key.startswith("action-") for key in request.POST):
        return None
    if not request.accepts("text/html"):
        # An autosave (Wagtail 8, on by default) is a JSON save of the same
        # form, every few seconds: screening each one would restart the
        # workflow and call the paid spam backend on half-typed text (PR
        # #1035 review). Wagtail tells the two apart the same way
        # (``expects_json_response``); only an explicit Save draft screens.
        return None
    from .workflow import screen_admin_edit_of_pending_opening_post

    screen_admin_edit_of_pending_opening_post(instance, request.user)
    return None


@hooks.register("construct_homepage_summary_items")
def add_forum_moderation_summary_item(request, items):
    """Mirrors the blog's "Pending Comments" summary item — same hook, same
    "N awaiting X" shape (apps/blog/wagtail_hooks.py) — so forum moderation
    gets the same homepage visibility blog content already has (audit H16).

    Only for users who can open the page it links to (todo 495): anyone else
    got a link that bounced, and paid for the count on every dashboard load."""
    from .admin_views import user_can_moderate_pending

    if not user_can_moderate_pending(request.user):
        return
    try:
        count = _pending_moderation_count(request.user)
    except Exception:
        return  # graceful degradation if forum models aren't ready
    if count > 0:
        items.append(ForumModerationSummaryItem(request, count))


class ForumSearchArea(SearchArea):
    """Offered only to a user who may open the Topic listing it links to
    (audit 2026-11-24 F11): the same check the listing's own view makes,
    through ``topic_policy``, so a forum moderator sees it too."""

    def is_shown(self, request):
        return topic_policy.user_has_any_permission(request.user, LIST_ACTIONS)


@hooks.register("register_admin_search_area")
def register_forum_search_area():
    """Makes the forum visible in Wagtail's global admin search picker (audit
    M20) — mirrors the blog's register_blog_search (apps/blog/wagtail_hooks.py).
    SearchArea is a plain positional-args class (confirmed via
    wagtail.admin.search.SearchArea) — not the Component-style trap
    ForumModerationSummaryItem's docstring above warns about."""
    from django.urls import reverse

    return ForumSearchArea(
        _("Forum"),
        reverse(Topic.snippet_viewset.get_url_name("list")),
        name="forum",
        icon_name="group",
        order=300,
    )


class ForumUnpublishBulkAction(SnippetBulkAction):
    """Bulk-unpublish selected Topics/Posts from the admin snippet list, for
    spam-wave cleanup (audit M20). Reuses the same UnpublishAction(...).execute(
    skip_permission_checks=True) call the single-object DELETE view and the
    report auto-hide threshold use (api/views.py, models/reports.py) — one
    unpublish mechanism, so the `unpublished` signal's counter/trust recount
    fires identically regardless of which path triggered it.
    """

    models = [Post, Topic]
    display_name = _("Unpublish")
    action_type = "unpublish"
    aria_label = _("Unpublish selected forum items")
    template_name = "wagtail_forum/admin/bulk_actions/confirm_bulk_unpublish.html"
    action_priority = 40
    classes = {"serious"}

    def check_perm(self, obj):
        # What Wagtail's own unpublish asks (UnpublishAction's
        # permission_policy_action is "publish"), through the model's policy
        # like the built-in DeleteBulkAction: `change` alone let a user who
        # may not publish take posts down in bulk (audit 2026-11-21 L6).
        return self.permission_policy.user_has_permission_for_instance(
            self.request.user, "publish", obj
        )

    def object_context(self, snippet):
        # A post's str() is two ids; the confirmation shows its text.
        return {
            **super().object_context(snippet),
            "title": getattr(snippet, "admin_title", None) or str(snippet),
        }

    def get_execution_context(self):
        # SnippetBulkAction.get_execution_context() supplies {"self": self}
        # only — no user — so a copy-paste of the Page bulk-unpublish action
        # would silently attribute every take-down to the system instead of
        # the acting moderator (audit M20 follow-up).
        return {**super().get_execution_context(), "user": self.request.user}

    @classmethod
    def execute_action(cls, objects, user=None, **kwargs):
        for obj in objects:
            UnpublishAction(obj, user=user).execute(skip_permission_checks=True)
        return len(objects), 0

    def get_success_message(self, num_parent_objects, num_child_objects):
        return ngettext(
            "%(count)d item has been unpublished",
            "%(count)d items have been unpublished",
            num_parent_objects,
        ) % {"count": num_parent_objects}


hooks.register("register_bulk_action", ForumUnpublishBulkAction)


@hooks.register("register_admin_urls")
def register_moderation_queue_urls():
    """Mounts the moderation queue report under the admin root (todo 345).
    Wagtail wraps every hook-registered admin pattern in require_admin_access,
    so the view's own PermissionCheckedMixin only has to add the moderator
    check on top of "may enter the admin at all"."""
    from django.urls import include, path

    from .admin_urls import pending_urlpatterns

    return [
        path("forum/reports/", include("wagtail_forum.admin_urls")),
        # Pending content (todo 423): its own namespace, so the reported-
        # content URL names above stay exactly as they were.
        path(
            "forum/pending/",
            include((pending_urlpatterns, "wagtail_forum_pending")),
        ),
    ]


@hooks.register("register_reports_menu_item")
def register_moderation_queue_menu_item():
    """ "Reported forum content" under the admin Reports menu, shown to users
    the Report snippet views admit — any of add/change/delete/view on
    wagtail_forum.report (ModerationQueueMenuItem.is_shown) — not
    AdminOnlyMenuItem, because the trust system grants moderation below
    superuser. reverse() inside the hook body, never a hardcoded /cms/ path
    (audit 2026-07-17 M1); the registry is lazy so the URLconf is loaded.

    Named for what it lists, user-filed reports (todo 423): as "Forum
    moderation queue" it read as the place pending posts wait, and it never
    listed them. The ``name`` stays, so a host's menu customisation keeps
    matching it."""
    from django.urls import reverse

    from .admin_views import ModerationQueueMenuItem

    return ModerationQueueMenuItem(
        _("Reported forum content"),
        reverse("wagtail_forum_reports:moderation_queue"),
        name="forum-moderation-queue",
        icon_name="warning",
        order=1300,
    )


@hooks.register("register_reports_menu_item")
def register_pending_content_menu_item():
    """ "Pending forum content" under the admin Reports menu (todo 423): every
    topic and post waiting for a moderator, with Approve on each row. Shown
    to whoever may publish a post (PendingContentMenuItem.is_shown), the
    right Approve exercises; placed just above "Reported forum content"."""
    from django.urls import reverse

    from .admin_views import PendingContentMenuItem

    return PendingContentMenuItem(
        _("Pending forum content"),
        reverse("wagtail_forum_pending:index"),
        name="forum-pending-content",
        icon_name="doc-empty-inverse",
        order=1290,
    )

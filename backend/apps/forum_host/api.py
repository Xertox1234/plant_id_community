"""Rate-limited wrappers around the wagtail_forum API views (audit H1).

The package is deliberately host-agnostic and leaves throttling to the host
(plan 1C/1D); this module is where the host applies it. `api_urls.py` mounts
these in place of `wagtail_forum.api.urls`. Rates resolve through
`settings.FORUM_RATELIMITS` at request time so deployments (and tests) can
override them without re-importing the decorators.
"""

from apps.core.ratelimit import client_ip_key, ratelimit
from django.conf import settings
from django.utils.decorators import method_decorator
from wagtail_forum.api import bookmarks as forum_bookmark_views
from wagtail_forum.api import direct_messages as forum_direct_message_views
from wagtail_forum.api import forum_rows as forum_row_views
from wagtail_forum.api import image_management as forum_image_management_views
from wagtail_forum.api import notifications as forum_notification_views
from wagtail_forum.api import pins as forum_pin_views
from wagtail_forum.api import polls as forum_poll_views
from wagtail_forum.api import solutions as forum_solution_views
from wagtail_forum.api import subscriptions as forum_subscription_views
from wagtail_forum.api import user_blocks as forum_user_block_views
from wagtail_forum.api import user_mutes as forum_user_mute_views
from wagtail_forum.api import user_search as forum_user_search_views
from wagtail_forum.api import views as forum_views

from .constants import DEFAULT_FORUM_RATELIMITS, TOPIC_CREATE_GROUP
from .search_hits import record_query_hit
from .semantic_search import SemanticSearchMixin


def _rate(name):
    def resolve(group, request):
        overrides = getattr(settings, "FORUM_RATELIMITS", {})
        return {**DEFAULT_FORUM_RATELIMITS, **overrides}[name]

    return resolve


def _throttled(rate_name, http_method, *, key="user", group=None):
    """Rate-limit ONE HTTP method of a host forum view AND flag it for the schema.

    Behaviourally identical to the prior inline
    ``@method_decorator(ratelimit(...), name=<method>)`` — same key, rate and
    method — it additionally records the method on ``_forum_throttled_methods`` so
    the OpenAPI hooks (``api_schema.record_throttled_operations`` /
    ``document_throttle_429``) document a 429 for exactly that operation, and only
    those (todo 254). New throttled wrappers get their 429 documented for free.

    ``group`` names the counter, for a budget that other code spends too; without
    one django-ratelimit counts each handler apart.
    """

    def decorate(cls):
        cls = method_decorator(
            ratelimit(group=group, key=key, rate=_rate(rate_name), method=http_method),
            name=http_method.lower(),
        )(cls)
        cls._forum_throttled_methods = {
            *getattr(cls, "_forum_throttled_methods", ()),
            http_method.upper(),
        }
        return cls

    return decorate


# Every argument is hashed into the counter, so these must match TopicListView's.
@ratelimit(
    group=TOPIC_CREATE_GROUP, key="user", rate=_rate("topic_create"), method="POST"
)
def spend_topic_create(request) -> None:
    """Count one topic started elsewhere than through ``TopicListView``. Raises
    ``Ratelimited``, which answers 429, when the member has none left."""


@_throttled("topic_create", "POST", group=TOPIC_CREATE_GROUP)
class TopicListView(forum_views.TopicListView):
    # GET (list) is public + unthrottled; only the merged POST (create) is rated.
    pass


@_throttled("reply_create", "POST")
class PostListView(forum_views.PostListView):
    # GET (list) is public + unthrottled; only the merged POST (reply) is rated.
    pass


@_throttled("post_update", "PATCH")
@_throttled("post_delete", "DELETE")
class PostWriteView(forum_views.PostWriteView):
    pass


@_throttled("image_upload", "POST")
class PostImageUploadView(forum_views.PostImageUploadView):
    pass


@_throttled("image_delete", "DELETE")
class ForumImageDetailView(forum_image_management_views.ForumImageDetailView):
    pass


@_throttled("reaction_toggle", "POST")
class ReactionToggleView(forum_views.ReactionToggleView):
    pass


@_throttled("report_create", "POST")
class PostReportView(forum_views.PostReportView):
    pass


@_throttled("profile_update", "PATCH")
class MeProfileView(forum_views.MeProfileView):
    def perform_update(self, serializer):
        """Mirror a legacy ``fcm_token`` write into ``PushDevice`` (todo 621).

        An app build from before todo 621 registers and clears its token here.
        A token becomes one of the account's devices; a clear (``""``) removes
        only the device this profile last registered, never the account's
        other devices. The package writes the column itself, so a backend
        instance from before the deploy still sees it during the rollover.

        The column holds one token, so a legacy write that REPLACES it also
        unregisters the token it replaced, as the single-device semantics did:
        otherwise a second pre-621 build on the account would leave the first
        build's row behind, and that build's later sign-out (a clear, which can
        only name the column's current token) would remove the second build's
        device while the signed-out one kept receiving pushes.

        A phone that registers through ``/push-devices/`` takes its token out
        of the column (``register_device``), so an old build's write here never
        names it. Known limits of the one-token column during deploy skew: an
        upgraded build that falls back to this endpoint (a 404 from a pre-621
        instance) writes the column again, and a clear names no token, so
        interleaved legacy writes from two phones can release the other
        phone's row (a missed push until its next registration). A legacy
        clear that lands on a pre-621 instance clears only the column, so that
        device's row stays until its next registration or a dead-token report.
        """
        import logging

        from apps.core.push_devices import register_device, unregister_device
        from django.db import IntegrityError, transaction

        previous = serializer.instance.fcm_token
        # One transaction for the column write and its mirror (todo 650 #4):
        # any other error rolls both back, so the column is never left set
        # without its device row, nor a replaced token still registered.
        with transaction.atomic():
            super().perform_update(serializer)
            if "fcm_token" not in serializer.validated_data:
                return
            token = serializer.validated_data["fcm_token"]
            try:
                if token:
                    # The replaced token goes first, so it frees its slot
                    # before the device cap evicts a live phone.
                    if previous and previous != token:
                        unregister_device(self.request.user, previous)
                    register_device(
                        self.request.user, token, platform="legacy", legacy=True
                    )
                elif previous:
                    unregister_device(self.request.user, previous)
            except IntegrityError:
                # Lost a race to a concurrent registration of the same token
                # (register_device's own savepoint rolled back). The column
                # write above stands and the send path reads it, so the
                # device is still reached; the next registration settles the
                # row.
                logging.getLogger("forum_host.api").warning(
                    "[PUSH] legacy token mirror lost a race (user=%s)",
                    self.request.user.pk,
                )


@_throttled("search", "GET", key=client_ip_key)
class SearchView(SemanticSearchMixin, forum_views.SearchView):
    # The mixin adds the opt-in premium `semantic` section (todo 275 / M12); it
    # must precede the package view in the MRO so its `get` wraps the FTS one.
    # `_throttled` is applied to THIS class, so it wraps the already-composed
    # `get` — a subclass that overrode `get` instead would silently drop the
    # throttle.

    def record_search(self, request, *, query, page):
        # Wagtail search-terms report (quick wins, item 5). First page only:
        # later pages are the same search, not a new one. record_query_hit
        # swallows its own failures. Overriding the hook, not `get`, keeps
        # the throttle above and the mixin's `semantic` section untouched.
        if page == 1:
            record_query_hit(query)


@_throttled("sync", "GET", key=client_ip_key)
class SyncView(forum_views.SyncView):
    pass


# GET-only, public, but a polling target since todo 346 (`?peek=1` from the
# web thread page every 30 s per visible tab) — the same per-IP floor as
# sync/, so a misbehaving client cannot hammer the join-heavy detail query.
@_throttled("topic_detail", "GET", key=client_ip_key)
class TopicDetailView(forum_views.TopicDetailView):
    pass


# NotificationListView has no wrapper here — GET (list) is public-shape (auth
# required, but not a polling target) and mounted straight from the package in
# api_urls.py, same as BoardListView.


@_throttled("notification_unread_count", "GET")
class NotificationUnreadCountView(forum_notification_views.NotificationUnreadCountView):
    pass


@_throttled("notification_mark_read", "POST")
class NotificationMarkReadView(forum_notification_views.NotificationMarkReadView):
    pass


@_throttled("forum_mark_read", "POST")
class ForumMarkReadView(forum_row_views.ForumMarkReadView):
    pass


@_throttled("forum_mark_all_read", "POST")
class ForumMarkAllReadView(forum_row_views.ForumMarkAllReadView):
    pass


@_throttled("forum_unlock", "POST")
class ForumUnlockView(forum_row_views.ForumUnlockView):
    pass


@_throttled("forum_subscription_update", "PUT")
@_throttled("forum_subscription_update", "DELETE")
class ForumSubscriptionView(forum_row_views.ForumSubscriptionView):
    pass


@_throttled("collapsed_categories_update", "PUT")
class MeCollapsedCategoriesView(forum_row_views.MeCollapsedCategoriesView):
    pass


@_throttled("link_go", "GET", key=client_ip_key)
class ForumLinkGoView(forum_row_views.ForumLinkGoView):
    pass


@_throttled("subscription_create", "POST")
@_throttled("subscription_delete", "DELETE")
class TopicSubscriptionView(forum_subscription_views.TopicSubscriptionView):
    pass


@_throttled("bookmark_create", "POST")
@_throttled("bookmark_delete", "DELETE")
class TopicBookmarkView(forum_bookmark_views.TopicBookmarkView):
    pass


# TopicBookmarkListView has no wrapper here — GET (list) is a page load, not a
# polling target, same treatment as NotificationListView above — mounted
# straight from the package in api_urls.py.


@_throttled("block_create", "POST")
@_throttled("block_delete", "DELETE")
class UserBlockView(forum_user_block_views.UserBlockView):
    pass


@_throttled("mute_create", "POST")
@_throttled("mute_delete", "DELETE")
class UserMuteView(forum_user_mute_views.UserMuteView):
    pass


# MyMutesView has no wrapper here — GET (list) is a page load, like
# MyBlocksView above — mounted straight from the package in api_urls.py.


# MyBlocksView has no wrapper here — GET (list) is a page load, not a polling
# target, same treatment as TopicBookmarkListView above — mounted straight
# from the package in api_urls.py.


@_throttled("poll_vote", "POST")
class PollVoteView(forum_poll_views.PollVoteView):
    pass


@_throttled("solution_mark", "POST")
@_throttled("solution_clear", "DELETE")
class TopicSolutionView(forum_solution_views.TopicSolutionView):
    pass


@_throttled("topic_pin", "POST")
@_throttled("topic_unpin", "DELETE")
class TopicPinView(forum_pin_views.TopicPinView):
    pass


@_throttled("mention_user_search", "GET", key="user")
class UserMentionSearchView(forum_user_search_views.UserMentionSearchView):
    pass


@_throttled("message_send", "POST")
class MessageSendView(forum_direct_message_views.MessageSendView):
    pass


@_throttled("report_create", "POST")
class MessageReportView(forum_direct_message_views.MessageReportView):
    pass


@_throttled("dm_unread_count", "GET")
class ConversationUnreadCountView(
    forum_direct_message_views.ConversationUnreadCountView
):
    pass


# ConversationWithUserView has no wrapper here — GET (detail) is a page load,
# not a polling target, same treatment as NotificationListView/
# TopicBookmarkListView/MyBlocksView above — mounted straight from the
# package in api_urls.py. The list and messages views ARE wrapped since todo
# 350 gave them POST arms (group create, send by id); their GETs stay unrated.


@_throttled("dm_group_create", "POST")
class ConversationListView(forum_direct_message_views.ConversationListView):
    pass


@_throttled("message_send", "POST")
class ConversationMessagesView(forum_direct_message_views.ConversationMessagesView):
    pass


@_throttled("dm_group_manage", "POST")
class ConversationParticipantsView(
    forum_direct_message_views.ConversationParticipantsView
):
    pass


@_throttled("dm_group_manage", "DELETE")
class ConversationParticipantView(
    forum_direct_message_views.ConversationParticipantView
):
    pass

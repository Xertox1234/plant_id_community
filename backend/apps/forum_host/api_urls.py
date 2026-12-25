"""Host mount of the forum API with rate-limited views (audit H1).

Mirrors `wagtail_forum.api.urls` exactly — same routes, same names, same
`app_name` — substituting the throttled wrappers from `api.py`. A parity test
(`tests/test_ratelimits.py`) asserts the route sets stay identical so a new
package endpoint cannot silently ship unmounted or unthrottled.
"""

# Registers the forum_username converter the username routes below use (F210).
import wagtail_forum.api.converters  # noqa: F401

# This app's throttled view, with the topic's event added.
from apps.events_host.topics import TopicDetailView
from django.urls import path

# Same treatment as NotificationListView — a page load, not a polling target.
from wagtail_forum.api.bookmarks import TopicBookmarkListView

# GET-only public read (a forum's top contributors) — no throttle wrapper.
from wagtail_forum.api.contributors import BoardContributorsView

# GET-only, page-load views — no throttle wrapper, same treatment as
# NotificationListView/TopicBookmarkListView/MyBlocksView (todo 319/M10).
from wagtail_forum.api.direct_messages import (
    ConversationDetailView,
    ConversationWithUserView,
)

# The notification list is auth-gated but not a polling target — mounted
# straight from the package like BoardListView above.
# GET-only personal-library list — mounted straight from the package like the
# other read views; the DELETE sibling comes from .api with its throttle.
from wagtail_forum.api.image_management import MyForumImagesView
from wagtail_forum.api.notifications import NotificationListView

# Same treatment as TopicBookmarkListView — a page load, not a polling target.
from wagtail_forum.api.user_blocks import MyBlocksView
from wagtail_forum.api.user_mutes import MyMutesView

# GET-only views are mounted straight from the package (no throttle); views with
# a throttled write handler come from the host wrappers in .api.
from wagtail_forum.api.views import (
    BoardListView,
    CategoryListView,
    CommunityStatsView,
    EventHeroView,
    ExpertsView,
    MeStatsView,
    PostRevisionDetailView,
    PostRevisionListView,
    PublicProfileView,
    RecentTopicsView,
    TopicLatestRepliesView,
)

from .api import (
    ConversationListView,
    ConversationMessagesView,
    ConversationParticipantsView,
    ConversationParticipantView,
    ConversationUnreadCountView,
    ForumImageDetailView,
    ForumLinkGoView,
    ForumMarkAllReadView,
    ForumMarkReadView,
    ForumSubscriptionView,
    ForumUnlockView,
    MeCollapsedCategoriesView,
    MeProfileView,
    MessageReportView,
    MessageSendView,
    NotificationMarkReadView,
    NotificationUnreadCountView,
    PollVoteView,
    PostImageUploadView,
    PostListView,
    PostReportView,
    PostWriteView,
    ReactionToggleView,
    SearchView,
    SyncView,
    TopicBookmarkView,
    TopicListView,
    TopicPinView,
    TopicSolutionView,
    TopicSubscriptionView,
    UserBlockView,
    UserMentionSearchView,
    UserMuteView,
)

# Host-only routes — AI features and link preview have no package counterpart.
# The route-drift guard allow-lists these host-only additions (see
# HOST_ONLY_ROUTES in tests/test_ratelimits.py).
from .compose_assist import ComposeAssistView
from .link_preview import LinkPreviewView
from .rag import PlantCareAnswerReportView, PlantCareAskView
from .similar import SimilarTopicsView
from .summary import TopicSummaryView

app_name = "wagtail_forum_api"

urlpatterns = [
    path("link-preview/", LinkPreviewView.as_view(), name="link-preview"),
    path(
        "compose/assist/",
        ComposeAssistView.as_view(),
        name="compose-assist",
    ),
    # RAG plant-care answers (todo 289 / M13) — host-only, dormant behind
    # FORUM_RAG_ENABLED + FORUM_VECTOR_SEARCH_ENABLED. The report route is
    # deliberately NOT flag-gated (see rag.py).
    path("care/ask/", PlantCareAskView.as_view(), name="care-ask"),
    path(
        "care/answers/<int:answer_id>/report/",
        PlantCareAnswerReportView.as_view(),
        name="care-answer-report",
    ),
    path("boards/", BoardListView.as_view(), name="board-list"),
    # GET-only + AllowAny, like the board list it groups (todo 665).
    path("categories/", CategoryListView.as_view(), name="category-list"),
    path("boards/<slug:slug>/topics/", TopicListView.as_view(), name="topic-list"),
    # Read marks (todo 671) and link redirects (todo 670), throttled (api.py).
    path(
        "boards/<slug:slug>/read/",
        ForumMarkReadView.as_view(),
        name="forum-mark-read",
    ),
    path("read-all/", ForumMarkAllReadView.as_view(), name="forum-mark-all-read"),
    # Password forums (todo 680), throttled (api.py) on top of the package's
    # own wrong-password count.
    path(
        "boards/<slug:slug>/unlock/",
        ForumUnlockView.as_view(),
        name="forum-unlock",
    ),
    # Watch / track / mute (todo 672), throttled (api.py).
    path(
        "boards/<slug:slug>/subscription/",
        ForumSubscriptionView.as_view(),
        name="forum-subscription",
    ),
    path("links/<int:link_id>/go/", ForumLinkGoView.as_view(), name="forum-link-go"),
    # GET-only + AllowAny, mounted straight from the package (no throttle
    # wrapper) — same treatment as BoardListView above. Before
    # topics/<int:topic_id>/, mirroring the package's literal-over-capture order.
    path("topics/recent/", RecentTopicsView.as_view(), name="topics-recent"),
    # Throttled per IP since todo 346 — the web polls it (`?peek=1`); see api.py.
    path("topics/<int:topic_id>/", TopicDetailView.as_view(), name="topic-detail"),
    path(
        "topics/<int:topic_id>/subscription/",
        TopicSubscriptionView.as_view(),
        name="topic-subscription",
    ),
    path(
        "topics/<int:topic_id>/bookmark/",
        TopicBookmarkView.as_view(),
        name="topic-bookmark",
    ),
    path(
        "topics/<int:topic_id>/poll/vote/",
        PollVoteView.as_view(),
        name="topic-poll-vote",
    ),
    path(
        "topics/<int:topic_id>/solution/",
        TopicSolutionView.as_view(),
        name="topic-solution",
    ),
    path("topics/<int:topic_id>/pin/", TopicPinView.as_view(), name="topic-pin"),
    path("topics/<int:topic_id>/posts/", PostListView.as_view(), name="post-list"),
    # GET-only + AllowAny, mounted straight from the package (no throttle
    # wrapper) — same treatment as topics/recent/ above.
    path(
        "topics/<int:topic_id>/latest-replies/",
        TopicLatestRepliesView.as_view(),
        name="topic-latest-replies",
    ),
    path(
        "topics/<int:topic_id>/summary/",
        TopicSummaryView.as_view(),
        name="topic-summary",
    ),
    path(
        "topics/similar/",
        SimilarTopicsView.as_view(),
        name="topic-similar",
    ),
    # "mine" before <int:image_id>/ — mirrors the package ordering.
    path("images/mine/", MyForumImagesView.as_view(), name="image-list-mine"),
    path("images/", PostImageUploadView.as_view(), name="image-upload"),
    path(
        "images/<int:image_id>/",
        ForumImageDetailView.as_view(),
        name="image-detail",
    ),
    path("posts/<int:post_id>/", PostWriteView.as_view(), name="post-detail"),
    # GET-only, so mounted straight from the package (no throttled wrapper) —
    # same treatment as the other read views here.
    path(
        "posts/<int:post_id>/revisions/",
        PostRevisionListView.as_view(),
        name="post-revision-list",
    ),
    path(
        "posts/<int:post_id>/revisions/<int:revision_id>/",
        PostRevisionDetailView.as_view(),
        name="post-revision-detail",
    ),
    path(
        "posts/<int:post_id>/reactions/",
        ReactionToggleView.as_view(),
        name="reaction-toggle",
    ),
    path(
        "posts/<int:post_id>/reports/",
        PostReportView.as_view(),
        name="post-report",
    ),
    path("me/profile/", MeProfileView.as_view(), name="me-profile"),
    path("me/stats/", MeStatsView.as_view(), name="me-stats"),
    # Collapsed index categories (todo 673): own throttle scope (api.py).
    path(
        "me/collapsed-categories/",
        MeCollapsedCategoriesView.as_view(),
        name="me-collapsed-categories",
    ),
    path("me/bookmarks/", TopicBookmarkListView.as_view(), name="me-bookmarks"),
    path("me/blocks/", MyBlocksView.as_view(), name="me-blocks"),
    path("me/mutes/", MyMutesView.as_view(), name="me-mutes"),
    # GET-only + AllowAny — mounted straight from the package (no throttle
    # wrapper), mirrors RecentTopicsView/ExpertsView.
    path("event/", EventHeroView.as_view(), name="event-hero"),
    path("search/", SearchView.as_view(), name="search"),
    path("sync/", SyncView.as_view(), name="sync"),
    path("users/search/", UserMentionSearchView.as_view(), name="user-mention-search"),
    # After users/search/ so the literals aren't captured as usernames (mirrors
    # the package). GET-only + AllowAny — mounted straight, no throttle wrapper.
    path("users/experts/", ExpertsView.as_view(), name="users-experts"),
    # GET-only, public read — mounted straight, no throttle wrapper (mirrors
    # ExpertsView): a flat few queries (the ranking is cached per forum),
    # capped at BOARD_CONTRIBUTORS_LIMIT rows.
    path(
        "boards/<slug:slug>/contributors/",
        BoardContributorsView.as_view(),
        name="board-contributors",
    ),
    # GET-only + AllowAny — mounted straight, no throttle wrapper (mirrors
    # ExpertsView). The counts are one cached value; the per-viewer online
    # sample and newest member are two small bounded queries.
    path(
        "community/stats/",
        CommunityStatsView.as_view(),
        name="community-stats",
    ),
    path(
        "users/<forum_username:username>/",
        PublicProfileView.as_view(),
        name="user-profile",
    ),
    path(
        "users/<forum_username:username>/block/",
        UserBlockView.as_view(),
        name="user-block",
    ),
    path(
        "users/<forum_username:username>/mute/",
        UserMuteView.as_view(),
        name="user-mute",
    ),
    path(
        "users/<forum_username:username>/messages/",
        MessageSendView.as_view(),
        name="user-message-send",
    ),
    # Private messaging (todo 319/M10; inbox todo 339). List/detail views are
    # GET-only page loads — mounted straight from the package, same treatment
    # as MyBlocksView above; the unread-count badge poll is throttled (api.py).
    path("conversations/", ConversationListView.as_view(), name="conversation-list"),
    path(
        "conversations/unread-count/",
        ConversationUnreadCountView.as_view(),
        name="conversation-unread-count",
    ),
    path(
        "conversations/with/<forum_username:username>/",
        ConversationWithUserView.as_view(),
        name="conversation-with-user",
    ),
    path(
        "conversations/<int:conversation_id>/",
        ConversationDetailView.as_view(),
        name="conversation-detail",
    ),
    path(
        "conversations/<int:conversation_id>/messages/",
        ConversationMessagesView.as_view(),
        name="conversation-messages",
    ),
    # Group membership (todo 350) — creator-managed; rated via dm_group_manage.
    path(
        "conversations/<int:conversation_id>/participants/",
        ConversationParticipantsView.as_view(),
        name="conversation-participants",
    ),
    path(
        "conversations/<int:conversation_id>/participants/<forum_username:username>/",
        ConversationParticipantView.as_view(),
        name="conversation-participant",
    ),
    path(
        "messages/<int:message_id>/report/",
        MessageReportView.as_view(),
        name="message-report",
    ),
    path("notifications/", NotificationListView.as_view(), name="notification-list"),
    path(
        "notifications/unread-count/",
        NotificationUnreadCountView.as_view(),
        name="notification-unread-count",
    ),
    path(
        "notifications/mark-read/",
        NotificationMarkReadView.as_view(),
        name="notification-mark-read",
    ),
]

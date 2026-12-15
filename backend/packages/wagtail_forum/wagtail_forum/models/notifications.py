"""Persisted in-app notifications (todo 253 slice 1, audit C2).

Kept in the package alongside Topic/Post so the primitive is host-agnostic;
delivery (FCM push, email) is a host concern — see
``apps/forum_host/notifications.py`` and the fan-out helper in
``wagtail_forum.notifications``.
"""

from django.conf import settings
from django.db import models
from django.utils.translation import gettext_lazy as _


class NotificationVerb(models.TextChoices):
    REPLY = "reply", _("Reply")
    MENTION = "mention", _("Mention")
    # The topic author accepted this post as the answer (audit H6, roadmap
    # Wave 2 slice 2). Always carries `post`, so the (recipient, verb, post)
    # dedupe constraint below applies — re-marking the same answer cannot
    # produce a second bell entry.
    SOLUTION = "solution", _("Answer accepted")
    # Someone quoted this member's post with a structured post_quote block
    # (todo 342). Carries `post` (the quoting post) and `quoted_post`.
    QUOTE = "quote", _("Quoted")
    # A new topic in a forum the member watches (todo 672). Carries `post`
    # (the opening post), so the (recipient, verb, post) dedupe holds.
    NEW_TOPIC = "new_topic", _("New topic")
    # moderation/subscription verbs are added by later slices of todo 253.


class Notification(models.Model):
    recipient = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.CASCADE,
        # NOT "forum_notifications" — that name collides with the existing
        # User.forum_notifications preference BooleanField (apps/users/models.py)
        # and trips Django's reverse-accessor clash check at import time.
        related_name="received_forum_notifications",
    )
    # None for a system-generated notification with no single actor.
    actor = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.SET_NULL,
        null=True,
        blank=True,
        related_name="+",
    )
    verb = models.CharField(max_length=20, choices=NotificationVerb.choices)
    topic = models.ForeignKey(
        "wagtail_forum.Topic",
        on_delete=models.CASCADE,
        null=True,
        blank=True,
        related_name="+",
    )
    post = models.ForeignKey(
        "wagtail_forum.Post",
        on_delete=models.CASCADE,
        null=True,
        blank=True,
        related_name="+",
    )
    # QUOTE only: the recipient's post that was quoted (todo 342).
    quoted_post = models.ForeignKey(
        "wagtail_forum.Post",
        on_delete=models.SET_NULL,
        null=True,
        blank=True,
        related_name="+",
    )
    read_at = models.DateTimeField(null=True, blank=True)
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        ordering = ["-created_at"]
        indexes = [
            models.Index(fields=["recipient", "read_at"]),
            models.Index(fields=["recipient", "-created_at"]),
            # The bell list pages by -id (ForumCursorPagination); without
            # this it reads and sorts every row the member has (audit F108).
            models.Index(fields=["recipient", "-id"]),
        ]
        constraints = [
            # Idempotency backstop for the fan-out helper's bulk_create(...,
            # ignore_conflicts=True) — a signal firing twice for the same
            # reply must not duplicate a recipient's notification. NOTE:
            # Postgres never treats NULL as equal to NULL, so this does NOT
            # dedupe rows where `post` is null — every verb defined so far
            # (reply) always sets `post`; a future post-less verb needs its
            # own dedupe key.
            models.UniqueConstraint(
                fields=["recipient", "verb", "post"], name="uniq_notification_target"
            )
        ]

    def __str__(self):
        return f"Notification({self.verb}) to user {self.recipient_id}"

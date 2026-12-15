from django.conf import settings
from django.db import models, transaction
from django.db.models import Count
from django.utils.translation import gettext_lazy as _


class Reaction(models.Model):
    LIKE = "like"
    LOVE = "love"
    HELPFUL = "helpful"
    THANKS = "thanks"
    REACTION_CHOICES = [
        (LIKE, _("Like")),
        (LOVE, _("Love")),
        (HELPFUL, _("Helpful")),
        (THANKS, _("Thanks")),
    ]

    post = models.ForeignKey(
        "wagtail_forum.Post", on_delete=models.CASCADE, related_name="reactions"
    )
    user = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.CASCADE,
        related_name="wagtail_forum_reactions",
    )
    reaction_type = models.CharField(max_length=16, choices=REACTION_CHOICES)
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        constraints = [
            models.UniqueConstraint(
                fields=["post", "user", "reaction_type"], name="uniq_forum_reaction"
            )
        ]

    @staticmethod
    def recount(post):
        """Recompute and persist a post's denormalized reaction_counts.

        Reaction types with a zero count are absent from the dict (not written
        as 0), so consumers must read it as ``post.reaction_counts.get(type, 0)``,
        never by direct key access.
        """
        from .posts import Post

        # Lock the post row for the read-recount-write: two concurrent toggles
        # could otherwise interleave and persist a stale count (lost update).
        with transaction.atomic():
            locked = Post.objects.select_for_update().get(pk=post.pk)
            counts = {
                row["reaction_type"]: row["n"]
                for row in Reaction.objects.filter(post=locked)
                .values("reaction_type")
                .annotate(n=Count("pk"))
            }
            # A queryset update, not save(): a counter write must not fire
            # post_save, which re-indexes the post for search and the
            # reference index while holding this row lock (audit F102). No
            # forum receiver acts on a reaction_counts-only save.
            Post.objects.filter(pk=locked.pk).update(reaction_counts=counts)
        post.reaction_counts = counts
        return counts

    def __str__(self):
        return f"{self.reaction_type} on post {self.post_id}"

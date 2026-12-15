import datetime

from django.conf import settings
from django.contrib.auth import get_user_model
from django.db import models
from django.utils import timezone
from django.utils.translation import gettext_lazy as _
from wagtail.images import get_image_model_string


class TrustLevel(models.IntegerChoices):
    NEW = 0, _("New")
    BASIC = 1, _("Basic")
    MEMBER = 2, _("Member")
    REGULAR = 3, _("Regular")
    LEADER = 4, _("Leader")


class DigestFrequency(models.TextChoices):
    """How often a member wants the forum digest email (todo 340). Opt-in:
    the package default is OFF; a host may change the default for NEW
    profiles via ``WAGTAILFORUM_DIGEST_DEFAULT_FREQUENCY``."""

    OFF = "off", _("Off")
    WEEKLY = "weekly", _("Weekly")


class ForumProfile(models.Model):
    user = models.OneToOneField(
        settings.AUTH_USER_MODEL,
        on_delete=models.CASCADE,
        related_name="wagtail_forum_profile",
    )
    # Member-editable (via API in Plan 1C).
    display_name = models.CharField(max_length=80, blank=True)
    avatar = models.ForeignKey(
        get_image_model_string(),
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="+",
    )
    bio = models.TextField(blank=True)
    signature = models.CharField(max_length=255, blank=True)
    # FCM device token — registered by the mobile app on login. Blank for a
    # user who has never registered one (web-only). One token per account:
    # a host that supports several devices keeps them elsewhere and treats
    # this column as the legacy single-device registration (this project:
    # apps.core.PushDevice, todo 621, mirrored from writes here).
    fcm_token = models.CharField(max_length=255, blank=True, default="")
    # Forum "user title" (cf. Discourse): a role label shown beside the name
    # ("Head moderator", "Master gardener"). Admin-set only — deliberately NOT
    # member-editable via MeProfileSerializer; it reads as an endorsement.
    title = models.CharField(max_length=80, blank=True, default="")
    # System-computed (read-only to members).
    trust_level = models.PositiveSmallIntegerField(
        choices=TrustLevel.choices, default=TrustLevel.NEW
    )
    # The level staff pinned in the admin, or None for automatic. While set,
    # `trust_level` equals it and the recount never moves it, up or down.
    trust_level_override = models.PositiveSmallIntegerField(
        _("trust level set by staff"),
        choices=TrustLevel.choices,
        null=True,
        blank=True,
        help_text=_(
            "Keeps the member at this trust level whatever they post. Leave "
            "empty for the level their posts earn."
        ),
    )
    post_count = models.PositiveIntegerField(default=0)
    flags_received = models.PositiveIntegerField(default=0)
    joined_at = models.DateTimeField(auto_now_add=True)
    last_seen = models.DateTimeField(null=True, blank=True)
    # Digest email (todo 340). `digest_frequency` is the member's choice —
    # exposed read/write on `me/`; `last_digest_sent_at` is the command's
    # idempotency marker (a re-run inside the window sends nothing twice).
    digest_frequency = models.CharField(
        max_length=10, choices=DigestFrequency.choices, default=DigestFrequency.OFF
    )
    last_digest_sent_at = models.DateTimeField(null=True, blank=True)
    # Per-channel notification overrides (todo 343): a SPARSE map
    # {verb: {channel: bool}} holding only the cells the member changed;
    # everything else resolves to `NOTIFICATION_DEFAULTS` at read time
    # (`preferences.resolve_preferences`), so a host default change reaches
    # every member who never touched that cell. `{}` == all defaults.
    notification_preferences = models.JSONField(default=dict, blank=True)
    # Quiet hours (todo 624): opt-in. While on, a push or email that would
    # reach the member inside the window is held and released when it ends
    # (``quiet_hours.quiet_release``). The window is wall-clock time in
    # ``time_zone``, an IANA name the client reports; blank (or a name this
    # server cannot resolve) means UTC. Start == end is an empty window.
    quiet_hours_enabled = models.BooleanField(default=False)
    quiet_hours_start = models.TimeField(default=datetime.time(22, 0))
    quiet_hours_end = models.TimeField(default=datetime.time(7, 0))
    time_zone = models.CharField(max_length=64, blank=True, default="")
    # Category ids this member collapsed on the forum index (todo 673;
    # phpBB's collapsible-categories extension stores them per user, a
    # cookie for guests — the web keeps a guest's in localStorage). A plain
    # id list, not FKs: a deleted category's id is harmless and is dropped
    # the next time the member toggles. Capped on write
    # (`PUT /forum/me/collapsed-categories/`, CollapsedCategoriesSerializer).
    collapsed_categories = models.JSONField(default=list, blank=True)
    # Per-user fallback baseline for "unread" (todo 253 slice 5, H10): a
    # topic is unread if its last_post_at is newer than this, UNLESS a more
    # specific TopicRead row exists for that exact topic. Plain default (not
    # auto_now_add) so "mark all read" (todo 671, `POST /forum/read-all/`)
    # can advance it.
    #
    # This wall-clock default is now only the LAST resort: both creation paths
    # pass an explicit seed from initial_read_watermark() (see that method), so
    # this default only fires for a row created by something that bypasses both
    # — e.g. a raw ForumProfile.objects.create() in a test. A host whose user
    # model has no `date_joined` lands on the same now() value, but via
    # initial_read_watermark()'s own fallback rather than this default.
    #
    # Todo 285 (2026-07-31) closed the tradeoff todo 271 #1 had accepted here.
    # The gap was: profile creation is reached from seven non-test call sites
    # across five modules, only ONE of which means "this user read something":
    #   * api/views.py TopicDetailView.retrieve   — a genuine read
    #   * api/views.py MeProfileView.get_object   — fetching one's own profile
    #   * workflow.py (x2)                        — trust check when the user
    #                                               submits a post
    #   * api/direct_messages.py _screen_dm_body  — trust check when the user
    #                                               sends a DM (todo 280)
    #   * forum_host/tasks.py                     — push delivery, i.e. a
    #                                               THIRD PARTY's action
    #   * signals.py _refresh_profile             — post-count/trust recount,
    #                                               which bypasses for_user()
    #                                               entirely (get_or_create on
    #                                               user_id)
    # (api/presence.py touch_last_seen deliberately does NOT appear here: it
    # uses .filter(user=user), so a presence ping creates no row.)
    # Whichever fired first stamped read_watermark_at=now, so for a pre-ship
    # "sleeper" account (no profile row yet) an unrelated trigger could
    # collapse that user's whole pre-existing unread backlog forest-wide, not
    # just the topic they were looking at (a push delivery involves no looking
    # at all). Seeding from a stable per-user fact makes *which* trigger fires
    # first stop mattering, which is why BOTH creation paths were fixed rather
    # than only the lazy classmethod.
    #
    # Existing rows are deliberately left alone: migration 0016 already
    # backfilled them to migration-apply time, and re-deriving them from
    # date_joined would resurface an established member's entire pre-0016
    # backlog — exactly what 0016 was written to avoid.
    #
    # The sleeper cohort (an old account with no profile row yet) DOES get its
    # real backlog surfaced on first touch, and that is the intended outcome,
    # not an inconsistency with the paragraph above: the two cases differ in
    # whether the user was ever shown that content. An 0016 row's owner had a
    # profile through launch; a sleeper never did, so collapsing their backlog
    # would be hiding posts they have not seen. In practice the flood is
    # bounded because no forum content predates UNREAD_LAUNCH_AT — NOT
    # because the annotation falls through to that constant. _annotate_topic_unread
    # Coalesces TopicRead, then the watermark, then UNREAD_LAUNCH_AT, so once
    # any profile row exists the constant is never reached. If UNREAD_LAUNCH_AT
    # is ever moved forward past a sleeper's date_joined, that bound is gone.
    read_watermark_at = models.DateTimeField(default=timezone.now)

    class Meta:
        # Public home-page reads and the push-token handoff (audit F103):
        # the experts rail (trust_level, post_count), the online sample and
        # count (last_seen), and moving a token off another profile
        # (fcm_token). Without them each scans every profile.
        indexes = [
            models.Index(fields=["trust_level", "post_count"]),
            models.Index(fields=["last_seen"]),
            models.Index(fields=["fcm_token"]),
        ]

    @staticmethod
    def initial_read_watermark(user):
        """Seed value for a NEW profile's ``read_watermark_at``.

        Derived from a stable per-user fact rather than wall-clock-at-first-
        touch, so an unrelated trigger creating the row does not silently mark
        that user's whole backlog read (todo 285).

        ``getattr`` keeps this host-agnostic: ``date_joined`` is
        ``AbstractUser``-only, not part of the ``AbstractBaseUser`` contract
        this package assumes, so a host without it falls back to the field's
        wall-clock default, i.e. to the pre-285 behaviour.
        """
        return getattr(user, "date_joined", None) or timezone.now()

    @classmethod
    def initial_read_watermark_for_user_id(cls, user_id):
        """``initial_read_watermark`` for a caller that holds only a user id.

        Pass this as a *callable* in ``get_or_create(defaults=...)``: Django
        resolves callable defaults only on the create branch (``resolve_callables``
        in ``django/db/models/query.py``), so this extra SELECT never runs on the
        common already-exists path.
        """
        # _base_manager, not _default_manager: a host whose User model
        # filters its default manager (soft-delete / active-only) would
        # otherwise get None back for those users and silently fall through
        # to now(), reinstating the very bug this closes. _base_manager is
        # unfiltered by contract — it is what Django itself uses to resolve
        # related objects.
        user = get_user_model()._base_manager.filter(pk=user_id).first()
        return cls.initial_read_watermark(user)

    @classmethod
    def for_user(cls, user):
        # Concurrent first-touch requests (e.g. fan-out mobile API calls) can
        # both miss the SELECT and race to INSERT. get_or_create already owns
        # that race: its INSERT runs in a savepoint and an IntegrityError is
        # retried as a .get() before it is re-raised, so the loser gets the
        # winner's row. Re-wrapping it (audit 2026-09-04 L1) only masked the
        # genuinely unrecoverable case — an IntegrityError whose retry also
        # finds nothing, e.g. the user row vanished — as a misleading
        # DoesNotExist. See services.md "Don't Re-Wrap get_or_create".
        from ..conf import get_setting

        profile, _ = cls.objects.get_or_create(
            user=user,
            defaults={
                "read_watermark_at": lambda: cls.initial_read_watermark(user),
                # The host's default for NEW members only; an existing member's
                # explicit choice is never overwritten by a setting change.
                "digest_frequency": lambda: get_setting("DIGEST_DEFAULT_FREQUENCY"),
            },
        )
        return profile

    def __str__(self):
        return self.display_name or self.user.get_username()

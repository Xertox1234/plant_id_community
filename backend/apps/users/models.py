"""
User models for the Plant Community application.

Extends Django's default User model with plant-specific fields and social features.
"""

import uuid

from apps.core.validators import validate_avatar_image
from django.contrib.auth.models import AbstractUser
from django.db import models
from django.urls import reverse
from imagekit.models import ImageSpecField
from imagekit.processors import ResizeToFill
from taggit.managers import TaggableManager

from .constants import (
    DELETED_ACCOUNT_REASON_ABUSE,
    DELETED_ACCOUNT_REASON_SELF,
    DELETED_ACCOUNT_REASON_STAFF,
    DELETED_ACCOUNT_REASON_UNDER_13,
    DELETED_ACCOUNT_STATUS_DONE,
    DELETED_ACCOUNT_STATUS_PENDING,
)


# The stubs plugin cannot resolve the reverse manager that wagtail's BlogPostPage.author
# adds (Page multi-table inheritance), so it reports the class itself.
class User(AbstractUser):  # type: ignore[django-manager-missing]
    """
    Custom User model extending Django's AbstractUser with plant community features.
    """

    # UUID for secure references (prevents IDOR attacks)
    uuid = models.UUIDField(
        default=uuid.uuid4,
        editable=False,
        unique=True,
        help_text="Unique identifier for secure references",
    )

    # Firebase Authentication binding. Defence-in-depth: link accounts by the
    # stable Firebase UID, not by email alone (an email can be reassigned at the
    # identity provider). Nullable for accounts created before Firebase auth.
    firebase_uid = models.CharField(
        max_length=128,
        unique=True,
        null=True,
        blank=True,
        db_index=True,
        help_text="Firebase Authentication UID bound to this account",
    )

    # Verification mails queued in the current window, capped at
    # VERIFICATION_EMAIL_CAP per VERIFICATION_EMAIL_WINDOW so a squatter cannot
    # keep mailing the address's real owner (todo 447). A window, not a
    # lifetime: each link expires after 3 days, so a lifetime cap could leave
    # a real owner with no working link, ever.
    verification_emails_sent = models.PositiveSmallIntegerField(
        default=0,
        help_text="Verification mails queued in the current window (capped)",
    )
    verification_window_started_at = models.DateTimeField(
        null=True,
        blank=True,
        help_text="When the current verification-mail window began",
    )

    # Stamped by the token refresh view (todo 485). expire_unverified_accounts
    # reads it as "came back": the rotated OutstandingToken rows that also show
    # it are deleted by flushexpiredtokens. Not last_login, which Django's
    # password-reset token hashes, so a refresh would void every reset link.
    last_token_refresh = models.DateTimeField(
        null=True,
        blank=True,
        editable=False,
        help_text="When this account last rotated a refresh token",
    )
    # Set at sign-up from the server's LEGAL_POLICY_VERSION; NULL for accounts
    # that predate the consent step.
    policy_version_accepted = models.CharField(max_length=20, null=True, blank=True)
    policy_accepted_at = models.DateTimeField(null=True, blank=True)
    # The person's switch for the two records the Privacy Policy lists as
    # optional (todo 701): which email links they open (EmailClick) and which
    # blog posts they read (BlogPostView). Off writes neither for this
    # account. Rows already written age out on their own 90-day retention.
    usage_records = models.BooleanField(
        default=True,
        help_text="Record which email links this person opens and which blog "
        "posts they read",
    )

    # Profile Information
    bio = models.TextField(
        max_length=500,
        blank=True,
        help_text="Tell us about yourself and your plant interests",
    )

    location = models.CharField(
        max_length=100, blank=True, help_text="City, Country or general location"
    )

    # Enhanced Location Fields for Garden Calendar
    hardiness_zone = models.CharField(
        max_length=5,
        blank=True,
        help_text="USDA Hardiness Zone (e.g., '7a', '9b') for climate-specific recommendations",
    )

    zip_code = models.CharField(
        max_length=10,
        blank=True,
        help_text="ZIP/Postal code for weather and local event integration",
    )

    latitude = models.DecimalField(
        max_digits=9,
        decimal_places=6,
        null=True,
        blank=True,
        help_text="Latitude coordinate for precise location-based features",
    )

    longitude = models.DecimalField(
        max_digits=9,
        decimal_places=6,
        null=True,
        blank=True,
        help_text="Longitude coordinate for precise location-based features",
    )

    location_privacy = models.CharField(
        max_length=20,
        choices=[
            ("private", "Private - Don't share my location"),
            ("zone_only", "Zone Only - Share my hardiness zone"),
            ("city", "City Level - Share my city/region"),
            ("precise", "Precise - Share exact coordinates (for close friends)"),
        ],
        default="zone_only",
        help_text="Control how much location information is shared with other users",
    )

    microclimate_offset = models.SmallIntegerField(
        default=0,
        help_text="Temperature offset in Fahrenheit for microclimate adjustments (-10 to +10)",
    )

    website = models.URLField(blank=True, help_text="Your personal website or blog")

    # Profile Image
    avatar = models.ImageField(
        upload_to="avatars/",
        validators=[validate_avatar_image],
        null=True,
        blank=True,
        help_text="Upload a profile picture",
    )

    avatar_thumbnail = ImageSpecField(
        source="avatar",
        processors=[ResizeToFill(150, 150)],
        format="JPEG",
        options={"quality": 85},
    )

    # Plant-related fields
    gardening_experience = models.CharField(
        max_length=20,
        choices=[
            ("beginner", "Beginner (< 1 year)"),
            ("intermediate", "Intermediate (1-5 years)"),
            ("advanced", "Advanced (5+ years)"),
            ("expert", "Expert (Professional/Botanist)"),
        ],
        blank=True,
        help_text="Your gardening/plant care experience level",
    )

    favorite_plant_types = TaggableManager(
        blank=True,
        help_text="Tag your favorite types of plants (e.g., succulents, ferns, flowers)",
    )

    # Social Features
    following = models.ManyToManyField(
        "self",
        symmetrical=False,
        related_name="followers",
        blank=True,
        help_text="Users you are following",
    )

    # Notification Settings
    email_notifications = models.BooleanField(
        default=True, help_text="Receive email notifications for activity"
    )

    plant_id_notifications = models.BooleanField(
        default=True, help_text="Get notified when someone identifies your plant photos"
    )

    forum_notifications = models.BooleanField(
        default=True, help_text="Get notified about forum replies and mentions"
    )

    # Care reminder push opt-out, read by the garden_calendar reminder sweep
    # (todo 410). There is no care-reminder email.
    care_reminder_notifications = models.BooleanField(
        default=True, help_text="Receive push notifications for plant care reminders"
    )

    # Event notices have their own two switches, apart from the forum master
    # switch; the email one is also the ``event_notice`` unsubscribe list.
    # ``db_default`` as well: the previous release inserts accounts without them.
    event_push_notifications = models.BooleanField(
        default=True,
        db_default=True,
        help_text="Receive push notifications about events you're attending",
    )

    event_email_notifications = models.BooleanField(
        default=True,
        db_default=True,
        help_text="Receive email about events you're attending",
    )

    # Account Statistics
    plants_identified = models.PositiveIntegerField(
        default=0, help_text="Number of plants identified by this user"
    )

    identifications_helped = models.PositiveIntegerField(
        default=0,
        help_text="Number of times this user helped identify plants for others",
    )

    forum_posts_count = models.PositiveIntegerField(
        default=0, help_text="Number of forum posts made by this user"
    )

    # Trust Level System for Forum Permissions
    TRUST_LEVELS = [
        ("new", "New Member"),
        ("basic", "Basic Member"),
        ("trusted", "Trusted Member"),
        ("veteran", "Veteran Member"),
    ]

    trust_level = models.CharField(
        max_length=10,
        choices=TRUST_LEVELS,
        default="new",
        help_text="Trust level for forum permissions (affects image uploads, etc.)",
    )

    posts_count_verified = models.PositiveIntegerField(
        default=0,
        help_text="Number of approved/verified forum posts (cached for performance)",
    )

    trust_level_updated = models.DateTimeField(
        auto_now=True,
        null=True,
        blank=True,
        help_text="Last time trust level was recalculated",
    )

    # Premium entitlement for AI features
    is_premium = models.BooleanField(
        default=False,
        help_text="Premium entitlement gating AI features (thread summaries, etc.)",
    )

    # Generic created/updated timestamps for API parity
    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        db_table = "auth_user"
        verbose_name = "User"
        verbose_name_plural = "Users"

    def __str__(self):
        return self.username

    def get_absolute_url(self):
        return reverse("users:profile", kwargs={"username": self.username})

    @property
    def display_name(self) -> str:
        """Return the best display name for the user."""
        if self.get_full_name():
            return self.get_full_name()
        return self.username

    @property
    def public_name(self) -> str:
        """The name other people see: the member's chosen (forum) display
        name, else their username. Never ``get_full_name()``: sign in with
        Apple, Google or Firebase copies the provider's name into
        ``first_name``, and blog comments and bylines reach anonymous readers
        (owner decisions 2026-11-21 and 2026-11-22, todo 731). ``display_name``
        above stays for the member's own profile. No query when the caller
        select_related-joined ``wagtail_forum_profile``."""
        from wagtail_forum.api.serializers import forum_display_name

        return str(forum_display_name(self))

    @property
    def follower_count(self) -> int:
        """Return the number of followers."""
        return self.followers.count()

    @property
    def following_count(self) -> int:
        """Return the number of users being followed."""
        return self.following.count()

    def is_following(self, user):
        """Check if this user is following another user."""
        return self.following.filter(id=user.id).exists()

    def follow(self, user):
        """Follow another user."""
        if not self.is_following(user) and user != self:
            self.following.add(user)

    def unfollow(self, user):
        """Unfollow another user."""
        if self.is_following(user):
            self.following.remove(user)

    @property
    def account_age_days(self):
        """Return the number of days since account creation."""
        from django.utils import timezone

        return (timezone.now() - self.date_joined).days

    def can_upload_images(self):
        """Check if user can upload images based on trust level."""
        # Staff and superusers can always upload
        if self.is_staff or self.is_superuser:
            return True

        # Basic trust level and above can upload images
        return self.trust_level in ["basic", "trusted", "veteran"]

    def has_premium_access(self) -> bool:
        """Premium entitlement gate for AI features.

        Staff and superusers are granted premium access implicitly so their
        elevated quotas/permissions are preserved without a separate flag.
        """
        return self.is_premium or self.is_staff or self.is_superuser


class UserPlantCollection(models.Model):
    """
    Model to represent a user's plant collection.
    """

    # UUID for secure references (prevents IDOR attacks)
    uuid = models.UUIDField(
        default=uuid.uuid4,
        editable=False,
        unique=True,
        help_text="Unique identifier for secure references",
    )

    user = models.ForeignKey(
        User, on_delete=models.CASCADE, related_name="plant_collections"
    )

    name = models.CharField(
        max_length=100,
        help_text="Name of your plant collection (e.g., 'Indoor Plants', 'Garden')",
    )

    description = models.TextField(
        blank=True, help_text="Description of this plant collection"
    )

    is_public = models.BooleanField(
        default=True, help_text="Make this collection visible to other users"
    )

    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        ordering = ["-created_at"]
        unique_together = ["user", "name"]

    def __str__(self):
        return f"{self.user.username}'s {self.name}"

    @property
    def plant_count(self) -> int:
        """Return the number of plants in this collection."""
        return self.plants.count()


class UserMessage(models.Model):
    """
    Model for private messages between users.
    """

    sender = models.ForeignKey(
        User, on_delete=models.CASCADE, related_name="sent_messages"
    )

    recipient = models.ForeignKey(
        User, on_delete=models.CASCADE, related_name="received_messages"
    )

    subject = models.CharField(max_length=200, help_text="Message subject")

    message = models.TextField(help_text="Message content")

    is_read = models.BooleanField(
        default=False, help_text="Has the recipient read this message?"
    )

    parent_message = models.ForeignKey(
        "self",
        on_delete=models.CASCADE,
        null=True,
        blank=True,
        related_name="replies",
        help_text="Parent message if this is a reply",
    )

    created_at = models.DateTimeField(auto_now_add=True)
    read_at = models.DateTimeField(null=True, blank=True)

    class Meta:
        ordering = ["-created_at"]

    def __str__(self):
        return f"Message from {self.sender.username} to {self.recipient.username}: {self.subject}"

    def mark_as_read(self):
        """Mark this message as read."""
        from django.utils import timezone

        if not self.is_read:
            self.is_read = True
            self.read_at = timezone.now()
            self.save(update_fields=["is_read", "read_at"])


class ActivityLog(models.Model):
    """
    Model to track user activities for the activity feed.
    """

    ACTIVITY_TYPES = [
        ("plant_identified", "Plant Identified"),
        ("plant_added", "Plant Added to Collection"),
        ("user_followed", "User Followed"),
        ("forum_post", "Forum Post Created"),
        ("forum_reply", "Forum Reply Created"),
        ("profile_updated", "Profile Updated"),
        ("trust_level_upgrade", "Trust Level Upgraded"),
    ]

    user = models.ForeignKey(User, on_delete=models.CASCADE, related_name="activities")

    activity_type = models.CharField(max_length=20, choices=ACTIVITY_TYPES)

    description = models.CharField(
        max_length=255, help_text="Human-readable description of the activity"
    )

    # Generic foreign key fields for linking to any model
    content_type = models.ForeignKey(
        "contenttypes.ContentType", on_delete=models.CASCADE, null=True, blank=True
    )
    object_id = models.PositiveIntegerField(null=True, blank=True)

    is_public = models.BooleanField(
        default=True, help_text="Should this activity be visible to other users?"
    )

    created_at = models.DateTimeField(auto_now=True)

    class Meta:
        ordering = ["-created_at"]
        indexes = [
            models.Index(fields=["-created_at"]),
            models.Index(fields=["user", "-created_at"]),
        ]

    def __str__(self):
        return f"{self.user.username}: {self.description}"


class PushSubscription(models.Model):
    """
    Model to store Web Push API subscription data for users.
    """

    user = models.ForeignKey(
        User,
        on_delete=models.CASCADE,
        related_name="push_subscriptions",
        help_text="User who owns this push subscription",
    )

    # Web Push subscription data
    endpoint = models.URLField(max_length=500, help_text="Push service endpoint URL")

    p256dh_key = models.CharField(
        max_length=255, help_text="P256DH public key for encryption"
    )

    auth_key = models.CharField(max_length=255, help_text="Auth secret for encryption")

    # Device/browser identification
    user_agent = models.TextField(
        blank=True, help_text="User agent string for device identification"
    )

    device_name = models.CharField(
        max_length=100,
        blank=True,
        help_text="Human-readable device name (e.g., 'Chrome on Android')",
    )

    # Subscription metadata
    is_active = models.BooleanField(
        default=True, help_text="Is this subscription currently active?"
    )

    created_at = models.DateTimeField(auto_now_add=True)
    last_used = models.DateTimeField(
        null=True,
        blank=True,
        help_text="Last time this subscription was used to send a notification",
    )

    class Meta:
        unique_together = ["user", "endpoint"]
        indexes = [
            models.Index(fields=["user", "is_active"]),
            models.Index(fields=["endpoint"]),
        ]
        constraints = [
            # One browser endpoint delivers to one account at a time (todo
            # 602 item 3). A transaction alone does not hold this under READ
            # COMMITTED: two concurrent subscribes each release nothing the
            # other has committed. The services retry once on the violation.
            models.UniqueConstraint(
                fields=["endpoint"],
                condition=models.Q(is_active=True),
                name="push_sub_one_active_endpoint",
            ),
        ]

    def __str__(self):
        return f"Push subscription for {self.user.username} ({self.device_name or 'Unknown device'})"

    def mark_as_used(self):
        """Update the last_used timestamp."""
        from django.utils import timezone

        self.last_used = timezone.now()
        self.save(update_fields=["last_used"])

    def deactivate(self):
        """Deactivate this subscription (usually due to failed delivery)."""
        self.is_active = False
        self.save(update_fields=["is_active"])


class OnboardingProgress(models.Model):
    """
    Model to track user's onboarding progress through the getting started checklist.
    """

    ONBOARDING_STEPS = [
        ("account_created", "Account Created"),
        ("profile_completed", "Profile Completed"),
        ("first_plant_identified", "First Plant Identified"),
        ("care_card_saved", "Care Card Saved"),
        ("forum_category_followed", "Forum Category Followed"),
        ("first_forum_post", "First Forum Post Created"),
        ("push_notifications_enabled", "Push Notifications Enabled"),
        ("onboarding_completed", "Onboarding Completed"),
    ]

    # UUID for secure references
    uuid = models.UUIDField(
        default=uuid.uuid4,
        editable=False,
        unique=True,
        help_text="Unique identifier for secure references",
    )

    user = models.OneToOneField(
        User,
        on_delete=models.CASCADE,
        related_name="onboarding_progress",
        help_text="User whose onboarding progress this tracks",
    )

    # Onboarding steps tracking
    current_step = models.CharField(
        max_length=30,
        choices=ONBOARDING_STEPS,
        default="account_created",
        help_text="Current step in the onboarding process",
    )

    completed_steps = models.JSONField(
        default=list, help_text="List of completed onboarding steps"
    )

    # Progress metadata
    is_onboarding_active = models.BooleanField(
        default=True, help_text="Is the user currently in the onboarding flow?"
    )

    is_onboarding_completed = models.BooleanField(
        default=False, help_text="Has the user completed the full onboarding?"
    )

    onboarding_version = models.CharField(
        max_length=10,
        default="1.0",
        help_text="Version of the onboarding flow the user went through",
    )

    # Demo mode settings
    demo_mode_enabled = models.BooleanField(
        default=False, help_text="Is demo mode currently enabled for this user?"
    )

    demo_data_shown = models.JSONField(
        default=dict, help_text="Track which demo data has been shown to the user"
    )

    # User preferences during onboarding
    skip_demo_mode = models.BooleanField(
        default=False, help_text="User chose to skip demo mode"
    )

    preferred_plant_types = models.JSONField(
        default=list,
        help_text="Plant types the user showed interest in during onboarding",
    )

    interested_features = models.JSONField(
        default=list, help_text="Features the user expressed interest in"
    )

    # Simple flags used by frontend onboarding UI
    completed_welcome = models.BooleanField(
        default=False, help_text="User completed welcome step"
    )
    completed_first_tour = models.BooleanField(
        default=False, help_text="User completed their first guided tour"
    )
    completed_tours = models.JSONField(
        default=list, help_text="List of completed tour identifiers (e.g., 'dashboard')"
    )
    completed_checklist = models.BooleanField(
        default=False, help_text="User completed the getting started checklist"
    )
    demo_data_created = models.BooleanField(
        default=False, help_text="Demo data has been generated for this user"
    )
    demo_data_skipped = models.BooleanField(
        default=False, help_text="User chose to skip creating demo data"
    )
    first_identification_completed = models.BooleanField(
        default=False, help_text="User completed their first plant identification"
    )
    first_forum_post_created = models.BooleanField(
        default=False, help_text="User created their first forum post"
    )
    push_notifications_enabled = models.BooleanField(
        default=False, help_text="User enabled push notifications during onboarding"
    )
    batch_identification_tried = models.BooleanField(
        default=False, help_text="User tried batch identification feature"
    )

    # Analytics data
    onboarding_entry_point = models.CharField(
        max_length=50,
        blank=True,
        help_text="How the user discovered the platform (organic, referral, etc.)",
    )

    total_onboarding_time_seconds = models.PositiveIntegerField(
        null=True, blank=True, help_text="Total time spent in onboarding flow"
    )

    steps_completion_times = models.JSONField(
        default=dict, help_text="Time taken to complete each onboarding step"
    )

    # Timestamps
    onboarding_started_at = models.DateTimeField(auto_now_add=True)
    last_step_completed_at = models.DateTimeField(
        null=True,
        blank=True,
        help_text="When the user last completed an onboarding step",
    )
    onboarding_completed_at = models.DateTimeField(
        null=True, blank=True, help_text="When the user completed the full onboarding"
    )

    # Generic created/updated timestamps for API parity
    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        indexes = [
            models.Index(fields=["is_onboarding_active"]),
            models.Index(fields=["current_step"]),
            models.Index(fields=["onboarding_completed_at"]),
        ]

    def __str__(self):
        return (
            f"Onboarding for {self.user.username} - {self.get_current_step_display()}"
        )

    @property
    def completion_percentage(self):
        """Calculate the completion percentage of onboarding."""
        total_steps = len(self.ONBOARDING_STEPS)
        completed = len(self.completed_steps)
        return (completed / total_steps) * 100

    @property
    def remaining_steps(self):
        """Get list of remaining onboarding steps."""
        all_steps = [choice[0] for choice in self.ONBOARDING_STEPS]
        return [step for step in all_steps if step not in self.completed_steps]


class OnboardingAnalytics(models.Model):
    """
    Model for tracking onboarding analytics and user behavior.
    """

    ACTION_TYPES = [
        ("step_started", "Onboarding Step Started"),
        ("step_completed", "Onboarding Step Completed"),
        ("step_skipped", "Onboarding Step Skipped"),
        ("demo_viewed", "Demo Data Viewed"),
        ("demo_interacted", "Demo Data Interacted With"),
        ("help_requested", "Help Requested"),
        ("onboarding_abandoned", "Onboarding Abandoned"),
        ("onboarding_completed", "Onboarding Completed"),
    ]

    # Link to user and onboarding progress
    user = models.ForeignKey(
        User, on_delete=models.CASCADE, related_name="onboarding_analytics"
    )

    onboarding_progress = models.ForeignKey(
        OnboardingProgress, on_delete=models.CASCADE, related_name="analytics_events"
    )

    # Event details
    action_type = models.CharField(
        max_length=30, choices=ACTION_TYPES, help_text="Type of action that occurred"
    )

    step_name = models.CharField(
        max_length=30, blank=True, help_text="Onboarding step related to this action"
    )

    # Event data
    event_data = models.JSONField(
        default=dict, help_text="Additional data about the event"
    )

    # Context
    page_url = models.URLField(blank=True, help_text="URL where the action occurred")

    user_agent = models.TextField(blank=True, help_text="User agent string")

    ip_address = models.GenericIPAddressField(
        null=True, blank=True, help_text="IP address of the user"
    )

    # Timing
    time_spent_seconds = models.PositiveIntegerField(
        null=True, blank=True, help_text="Time spent on this action/step"
    )

    session_duration_seconds = models.PositiveIntegerField(
        null=True,
        blank=True,
        help_text="Total session duration when this action occurred",
    )

    # Timestamp
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        ordering = ["-created_at"]
        indexes = [
            models.Index(fields=["user", "-created_at"]),
            models.Index(fields=["action_type", "-created_at"]),
            models.Index(fields=["onboarding_progress", "-created_at"]),
        ]

    def __str__(self):
        return f"{self.user.username} - {self.get_action_type_display()}"

    @classmethod
    def log_event(cls, user, action_type, step_name=None, event_data=None, **kwargs):
        """Log an onboarding analytics event."""
        try:
            onboarding_progress = user.onboarding_progress
        except OnboardingProgress.DoesNotExist:
            # Create onboarding progress if it doesn't exist
            onboarding_progress = OnboardingProgress.objects.create(user=user)

        return cls.objects.create(
            user=user,
            onboarding_progress=onboarding_progress,
            action_type=action_type,
            step_name=step_name or "",
            event_data=event_data or {},
            **kwargs,
        )


class DeletedAccount(models.Model):
    """Record of an account deletion (Plan B).

    Not an FK to User: the user row is gone. ``email`` and ``firebase_uid`` are
    cleared when the deletion finishes; ``email_hash`` stays so an address
    deleted for abuse or under-13 cannot sign up again. A finished ``self`` or
    ``staff`` deletion is thinned by the nightly prune after
    ``PRIVACY_RETENTION_DAYS``: ``email_hash`` blank and ``user_id`` NULL,
    keeping ``reason``, ``deleted_at`` and ``policy_version``.
    """

    REASON_CHOICES = [
        (DELETED_ACCOUNT_REASON_SELF, "Self-service"),
        (DELETED_ACCOUNT_REASON_STAFF, "Staff"),
        (DELETED_ACCOUNT_REASON_ABUSE, "Abuse"),
        (DELETED_ACCOUNT_REASON_UNDER_13, "Under 13"),
    ]
    STATUS_CHOICES = [
        (DELETED_ACCOUNT_STATUS_PENDING, "Pending"),
        (DELETED_ACCOUNT_STATUS_DONE, "Done"),
    ]

    user_id = models.BigIntegerField(null=True, unique=True)
    email = models.CharField(max_length=254, blank=True)
    email_hash = models.CharField(max_length=64, db_index=True, blank=True)
    firebase_uid = models.CharField(max_length=128, blank=True)
    reason = models.CharField(max_length=16, choices=REASON_CHOICES)
    policy_version = models.CharField(max_length=32, blank=True)
    status = models.CharField(
        max_length=16, choices=STATUS_CHOICES, default=DELETED_ACCOUNT_STATUS_PENDING
    )
    steps_done = models.JSONField(default=list)
    requested_at = models.DateTimeField(auto_now_add=True)
    deleted_at = models.DateTimeField(null=True)

    def __str__(self):
        return f"DeletedAccount {self.user_id} ({self.reason}, {self.status})"


class RotatedRefreshToken(models.Model):
    """A refresh token that ``token_refresh`` blacklisted by rotating it.

    Only rotation writes this row, in the transaction that blacklists the
    token; logout, a refused refresh and a session revocation do not. Reuse
    detection (``refresh_sessions.end_sessions_on_reuse``) counts only
    a token with this row, so a token another path blacklisted coming back is
    a plain 401 and never ends the account's other sessions (todo 705 repair).
    Detection deletes the row, so it fires once per token. The row goes with
    its token when ``flushexpiredtokens`` deletes it.
    """

    token = models.OneToOneField(
        "token_blacklist.OutstandingToken",
        on_delete=models.CASCADE,
        primary_key=True,
        related_name="rotation",
    )
    rotated_at = models.DateTimeField(auto_now_add=True)

    def __str__(self):
        return f"RotatedRefreshToken {self.token_id}"

"""
Garden Calendar Constants

Centralized configuration for the garden_calendar app.
Follows pattern from apps/forum/constants.py and apps/plant_identification/constants.py.
All configuration values are defined here to avoid magic numbers.
"""

from datetime import timedelta
from typing import Final

# =============================================================================
# Cache Configuration
# =============================================================================

# Cache timeouts (in seconds)
CACHE_TIMEOUT_GARDEN_BED_LIST = 1800  # 30 minutes
CACHE_TIMEOUT_GARDEN_BED_DETAIL = 3600  # 1 hour
CACHE_TIMEOUT_PLANT_LIST = 1800  # 30 minutes
CACHE_TIMEOUT_PLANT_DETAIL = 3600  # 1 hour
CACHE_TIMEOUT_CARE_TASK_LIST = 900  # 15 minutes (tasks change frequently)
CACHE_TIMEOUT_ANALYTICS = 3600  # 1 hour
CACHE_TIMEOUT_WEATHER = 1800  # 30 minutes
CACHE_TIMEOUT_GROWING_ZONE = 86400  # 24 hours (rarely changes)
CACHE_TIMEOUT_SEASONAL_TEMPLATE = 86400  # 24 hours
CACHE_TIMEOUT_COMMUNITY_EVENT = 3600  # 1 hour

# Cache key formats (standardized: "app:feature:scope:identifier")
CACHE_KEY_GARDEN_BED_LIST = "garden:beds:user:{user_id}"
CACHE_KEY_GARDEN_BED_DETAIL = "garden:bed:{bed_uuid}"
CACHE_KEY_PLANT_LIST = "garden:plants:bed:{bed_uuid}"
CACHE_KEY_PLANT_DETAIL = "garden:plant:{plant_uuid}"
CACHE_KEY_CARE_TASKS_UPCOMING = "garden:tasks:upcoming:user:{user_id}"
CACHE_KEY_ANALYTICS = "garden:analytics:user:{user_id}"
CACHE_KEY_GARDEN_ANALYTICS = "garden:analytics:{metric}:user:{user_id}"
CACHE_KEY_WEATHER_CURRENT = "garden:weather:current:{lat}:{lng}"
CACHE_KEY_WEATHER_FORECAST = "garden:weather:forecast:{lat}:{lng}"
CACHE_KEY_COMPANION_PLANTS = "garden:companion:{species_id}"

# =============================================================================
# Rate Limiting Configuration (django-ratelimit)
# =============================================================================

# Garden Bed Operations
RATE_LIMIT_GARDEN_BED_CREATE = "10/day"  # Max 10 new beds per day
RATE_LIMIT_GARDEN_BED_UPDATE = "50/hour"  # 50 updates per hour
RATE_LIMIT_GARDEN_BED_DELETE = "5/hour"  # Prevent accidental bulk deletion

# Plant Operations
RATE_LIMIT_PLANT_CREATE = "100/day"  # Max 100 new plants per day
RATE_LIMIT_PLANT_UPDATE = "200/hour"  # Frequent updates expected
RATE_LIMIT_PLANT_DELETE = "50/hour"

# My Plants writes (health, schedule, log, remove, edit), per user per action
RATE_LIMIT_MY_PLANTS_WRITE = "60/h"

# Care Task Operations
RATE_LIMIT_CARE_TASK_CREATE = "100/day"
RATE_LIMIT_CARE_TASK_COMPLETE = "500/hour"  # High limit for task completion
RATE_LIMIT_CARE_TASK_SKIP = "500/hour"

# AI and External API Operations
RATE_LIMIT_AI_CARE_PLAN = "5/hour"  # Expensive AI generation
RATE_LIMIT_WEATHER_API = "100/hour"  # OpenWeatherMap free tier
RATE_LIMIT_COMPANION_SUGGESTIONS = "50/hour"

# Community Event Operations
RATE_LIMIT_EVENT_CREATE = "10/day"
RATE_LIMIT_EVENT_RSVP = "100/hour"

# Image Upload Operations (prevents DoS via upload spam)
RATE_LIMIT_IMAGE_UPLOAD = "20/hour"  # Max 20 image uploads per hour per user

# =============================================================================
# Model Limits
# =============================================================================

# Garden Bed Limits
MAX_GARDEN_BEDS_PER_USER = 50  # Reasonable limit for personal use
MAX_BED_NAME_LENGTH = 200
MAX_BED_DESCRIPTION_LENGTH = 2000
MAX_BED_NOTES_LENGTH = 5000

# Plant Limits
MAX_PLANTS_PER_GARDEN_BED = 500  # Large beds can have many plants
MAX_PLANT_NAME_LENGTH = 200
MAX_PLANT_NOTES_LENGTH = 5000
MAX_PLANT_VARIETY_LENGTH = 200

# Care Task Limits
MAX_CARE_TASKS_PER_PLANT = 100  # Prevent task spam
MAX_CARE_TASKS_PENDING_PER_USER = 1000  # Total pending tasks
MAX_TASK_TITLE_LENGTH = 200
MAX_TASK_NOTES_LENGTH = 2000

# Journal/Log Limits
MAX_CARE_LOG_ENTRIES_PER_PLANT = 500
MAX_HARVESTS_PER_PLANT = 200
MAX_LOG_CONTENT_LENGTH = 5000

# =============================================================================
# File Upload Configuration
# =============================================================================
# Security Pattern: backend/docs/patterns/security/file-upload.md
# 4-layer validation: extension → MIME type → file size → PIL magic number
# Rate limiting: backend/docs/patterns/architecture/rate-limiting.md

# Allowed image formats (4-layer security validation)
ALLOWED_IMAGE_EXTENSIONS = ["jpg", "jpeg", "png", "gif", "webp"]
ALLOWED_IMAGE_MIME_TYPES = ["image/jpeg", "image/png", "image/gif", "image/webp"]

# File size limits
MAX_PLANT_IMAGE_SIZE_BYTES = 10 * 1024 * 1024  # 10MB
MAX_GARDEN_BED_IMAGE_SIZE_BYTES = 10 * 1024 * 1024  # 10MB
MAX_CARE_LOG_IMAGE_SIZE_BYTES = 5 * 1024 * 1024  # 5MB

# Image count limits
MAX_IMAGES_PER_PLANT = 10
MAX_IMAGES_PER_GARDEN_BED = 20
MAX_IMAGES_PER_CARE_LOG = 5

# Image dimension limits (decompression bomb protection)
MAX_IMAGE_PIXELS = 100_000_000  # 100 megapixels (PIL decompression bomb threshold)
MAX_IMAGE_WIDTH = 5000  # Max width in pixels
MAX_IMAGE_HEIGHT = 5000  # Max height in pixels

# =============================================================================
# Health Status Configuration
# =============================================================================

HEALTH_STATUS_CHOICES = [
    ("thriving", "Thriving"),
    ("healthy", "Healthy"),
    ("fair", "Fair/OK"),
    ("struggling", "Struggling"),
    ("diseased", "Diseased"),
    ("pest_damage", "Pest Damage"),
    ("dying", "Dying"),
    ("dead", "Dead/Removed"),
]

HEALTH_STATUS_DEFAULT = "healthy"

# My Plants: the four states an owner can set by hand, and the one label each
# stored status shows under.
MY_PLANTS_HAND_HEALTH = ("thriving", "healthy", "fair", "struggling")
# Watering interval (days) for a new plant whose species has no care profile.
DEFAULT_WATERING_DAYS = 7
# A second log of the same activity for the same plant this soon after the
# first is a double tap: it returns the first log and completes nothing.
MY_PLANTS_LOG_DEDUP_SECONDS = 60
# An outbox log_care is dated at the phone's tap time (its client_ts), so a
# watering queued offline still counts from when it happened. The time is
# clamped to [now - this, now]: never in the future, never further back.
MY_PLANTS_LOG_BACKDATE_MAX = timedelta(days=7)
# A log's tap time is the phone's clock, which can run a little slow. A
# pending task created up to this long after the tap still counts as the one
# that care was for (keep a scan, tap Watered seconds later on a phone a
# minute or two slow). Keep it small: an older tap inside it completes a
# newer task.
MY_PLANTS_LOG_CLOCK_SLACK = timedelta(minutes=5)
# Detail serializer: how many recent care logs, and how many health history
# entries from each source (kept scans, hand-set health), are listed.
MY_PLANTS_RECENT_CARE_LIMIT = 10
MY_PLANTS_HEALTH_HISTORY_LIMIT = 50

# My Plants action outbox: the phone queues these and the server applies each
# id once (services/my_plants_actions.py).
MY_PLANTS_ACTION_TYPES = (
    "log_care",
    "set_schedule",
    "set_health",
    "edit",
    "remove",
    "keep_scan",
)
MY_PLANTS_ACTION_ID_MAX_LENGTH = 64
MY_PLANTS_ACTION_TYPE_MAX_LENGTH = 32
MY_PLANTS_ACTION_APPLIED: Final = "applied"
MY_PLANTS_ACTION_REJECTED: Final = "rejected"
MY_PLANTS_ACTION_STATUS_CHOICES = [
    (MY_PLANTS_ACTION_APPLIED, "Applied"),
    (MY_PLANTS_ACTION_REJECTED, "Rejected"),
]
# Why an action was rejected (stored on the action row and sent back).
MY_PLANTS_REASON_PLANT_GONE = "plant_gone"
MY_PLANTS_REASON_INVALID_PAYLOAD = "invalid_payload"
MY_PLANTS_REASON_UNKNOWN_TYPE = "unknown_type"
MY_PLANTS_REASON_SCAN_NOT_FOUND = "scan_not_found"
MY_PLANTS_REASON_NOT_UNDECIDED = "not_undecided"
MY_PLANTS_REASON_ALREADY_APPLIED = "already_applied"
# Returned (never stored) for an action that failed unexpectedly, so a later
# flush retries it.
MY_PLANTS_REASON_ERROR = "error"
HEALTH_LABELS_MY_PLANTS = {
    "thriving": "Thriving",
    "healthy": "Healthy",
    "fair": "Needs attention",
    "struggling": "Struggling",
    "diseased": "Needs attention",
    "pest_damage": "Needs attention",
    "dying": "Struggling",
    "dead": "Struggling",
}

HEALTH_SOURCE_CHOICES = [
    ("default", "Default"),
    ("scan", "Scan"),
    ("manual", "Set by owner"),
]

# Health status colors for UI (hex codes)
HEALTH_STATUS_COLORS = {
    "thriving": "#10B981",  # Green
    "healthy": "#34D399",  # Light Green
    "fair": "#FBBF24",  # Yellow
    "struggling": "#F59E0B",  # Amber
    "diseased": "#EF4444",  # Red
    "pest_damage": "#DC2626",  # Dark Red
    "dying": "#991B1B",  # Very Dark Red
    "dead": "#6B7280",  # Gray
}

# =============================================================================
# Care Task Configuration
# =============================================================================

CARE_TASK_TYPES = [
    ("watering", "Watering"),
    ("fertilizing", "Fertilizing"),
    ("pruning", "Pruning"),
    ("deadheading", "Deadheading"),
    ("repotting", "Repotting/Transplanting"),
    ("pest_check", "Pest Inspection"),
    ("disease_check", "Disease Check"),
    ("soil_amendment", "Soil Amendment"),
    ("mulching", "Mulching"),
    ("staking", "Staking/Support"),
    ("harvesting", "Harvesting"),
    ("winterization", "Winter Preparation"),
    ("spring_cleanup", "Spring Cleanup"),
    ("custom", "Custom Task"),
]

CARE_TASK_PRIORITY = [
    ("low", "Low"),
    ("medium", "Medium"),
    ("high", "High"),
    ("urgent", "Urgent"),
]

# =============================================================================
# Care Log Configuration
# =============================================================================

# Controlled vocabulary for CareLog.activity_type — the action a gardener logs
# as completed. Defining `choices` makes get_activity_type_display() exist (so
# the API's activity_type_display field renders) and lets drf-spectacular emit an
# enum. This list is a SUPERSET of every value existing clients already send
# (watering/fertilizing/pruning/treatment in tests; web sends watering/
# fertilizing); `other` is the escape hatch for anything outside the canon.
ACTIVITY_TYPE_CHOICES = [
    ("watering", "Watering"),
    ("fertilizing", "Fertilizing"),
    ("pruning", "Pruning"),
    ("harvesting", "Harvesting"),
    ("planting", "Planting"),
    ("transplanting", "Transplanting"),
    ("repotting", "Repotting"),
    ("mulching", "Mulching"),
    ("weeding", "Weeding"),
    ("treatment", "Treatment"),
    ("pest_control", "Pest Control"),
    ("observation", "Observation"),
    ("other", "Other"),
]

# Default care intervals (in days)
DEFAULT_WATERING_INTERVAL_DAYS = 3
DEFAULT_FERTILIZING_INTERVAL_DAYS = 14
DEFAULT_PRUNING_INTERVAL_DAYS = 30
DEFAULT_PEST_CHECK_INTERVAL_DAYS = 7
DEFAULT_DISEASE_CHECK_INTERVAL_DAYS = 7

# =============================================================================
# Growing Zone Configuration
# =============================================================================

# USDA Hardiness Zones (common ranges)
USDA_HARDINESS_ZONES = [
    "1a",
    "1b",
    "2a",
    "2b",
    "3a",
    "3b",
    "4a",
    "4b",
    "5a",
    "5b",
    "6a",
    "6b",
    "7a",
    "7b",
    "8a",
    "8b",
    "9a",
    "9b",
    "10a",
    "10b",
    "11a",
    "11b",
    "12a",
    "12b",
    "13a",
    "13b",
]

# Temperature ranges for zones (Fahrenheit)
ZONE_TEMP_RANGES = {
    "1a": (-60, -55),
    "1b": (-55, -50),
    "2a": (-50, -45),
    "2b": (-45, -40),
    "3a": (-40, -35),
    "3b": (-35, -30),
    "4a": (-30, -25),
    "4b": (-25, -20),
    "5a": (-20, -15),
    "5b": (-15, -10),
    "6a": (-10, -5),
    "6b": (-5, 0),
    "7a": (0, 5),
    "7b": (5, 10),
    "8a": (10, 15),
    "8b": (15, 20),
    "9a": (20, 25),
    "9b": (25, 30),
    "10a": (30, 35),
    "10b": (35, 40),
    "11a": (40, 45),
    "11b": (45, 50),
    "12a": (50, 55),
    "12b": (55, 60),
    "13a": (60, 65),
    "13b": (65, 70),
}

# =============================================================================
# Weather Configuration
# =============================================================================

# OpenWeatherMap API Configuration
WEATHER_API_TIMEOUT = 10  # seconds
WEATHER_API_MAX_RETRIES = 2

# Weather thresholds
FROST_TEMP_F = 32
FREEZE_TEMP_F = 28
HEATWAVE_TEMP_F = 95
HIGH_WIND_MPH = 25
HEAVY_RAIN_INCHES = 0.5

# Weather-based care task adjustments
SKIP_WATERING_IF_RAIN_INCHES = 0.25  # Skip if >= 0.25" rain expected
SKIP_FERTILIZING_IF_RAIN_INCHES = 0.5  # Skip if heavy rain expected

# =============================================================================
# Companion Planting Configuration
# =============================================================================

# Companion planting relationship types
COMPANION_RELATIONSHIP = [
    ("excellent", "Excellent Companions"),
    ("good", "Good Companions"),
    ("neutral", "Neutral"),
    ("avoid", "Avoid Planting Together"),
    ("harmful", "Harmful/Allelopathic"),
]

# =============================================================================
# Analytics Configuration
# =============================================================================

# Analytics time windows
ANALYTICS_WINDOW_DAYS = 90  # 3 months of data for trends
ANALYTICS_MIN_DATA_POINTS = 5  # Minimum entries for meaningful analytics

# Garden bed utilization thresholds
BED_UTILIZATION_LOW = 0.25  # <25% planted
BED_UTILIZATION_MEDIUM = 0.60  # 25-60% planted
BED_UTILIZATION_HIGH = 0.85  # 60-85% planted
BED_UTILIZATION_FULL = 1.0  # >85% planted

# =============================================================================
# Seasonal Configuration
# =============================================================================

SEASONS = [
    ("spring", "Spring"),
    ("summer", "Summer"),
    ("fall", "Fall/Autumn"),
    ("winter", "Winter"),
]

# Season month mappings (Northern Hemisphere)
SEASON_MONTHS = {
    "spring": [3, 4, 5],  # March, April, May
    "summer": [6, 7, 8],  # June, July, August
    "fall": [9, 10, 11],  # September, October, November
    "winter": [12, 1, 2],  # December, January, February
}

# =============================================================================
# Pagination Configuration
# =============================================================================

DEFAULT_PAGE_SIZE = 20
MAX_PAGE_SIZE = 100

# =============================================================================
# Logging Prefixes (for filtering)
# =============================================================================

LOG_PREFIX_GARDEN = "[GARDEN]"
LOG_PREFIX_PLANT = "[PLANT]"
LOG_PREFIX_CARE_TASK = "[CARE_TASK]"
LOG_PREFIX_WEATHER = "[WEATHER]"
LOG_PREFIX_ANALYTICS = "[ANALYTICS]"
LOG_PREFIX_CACHE = "[CACHE]"
LOG_PREFIX_PERF = "[PERF]"
LOG_PREFIX_ERROR = "[ERROR]"

# =============================================================================
# Care Reminders (todo 410)
# =============================================================================

# The beat sweep that pushes due CareTasks runs every 15 minutes
# (settings.CELERY_BEAT_SCHEDULE["care-task-reminders"]). Keep this equal to
# that crontab: the sweep uses it to warn before a reminder ages out unsent.
CARE_REMINDER_SWEEP_INTERVAL_MINUTES = 15

# Only tasks that fell due within this window are pushed (owner decision
# 2026-09-27). An older overdue task never pushes; it still shows as overdue
# in the app. It also bounds the catch-up after a worker outage.
CARE_REMINDER_LOOKBACK_HOURS = 24

# A phone that holds a local reminder for a task (``PushDevice
# .local_care_claims``) gets no server push for it, but only until this long
# after the task's ``scheduled_date``: nothing confirms the phone's alarm
# still exists (a force-stopped app, a deep-sleeping phone). Until then the
# sweep un-claims the task so it looks again each sweep; after it, a task
# still pending is pushed once, to every device. The phone's alarm is 9:00
# local on the due date, up to 9 h after ``scheduled_date`` (10 h across a
# DST change), so this outlasts it with room for an inexact alarm. It must
# end at least two sweeps inside CARE_REMINDER_LOOKBACK_HOURS or the task
# leaves the window first (test_care_reminder_local_devices.py).
CARE_LOCAL_REMINDER_GRACE = timedelta(hours=12)

# Due tasks claimed per sweep. The rest wait for the next sweep. Sized to the
# soft limit below at ~1 s per FCM send (the forum digest's measured budget);
# the batch is per TASK, so owners, and therefore sends, are at most this.
CARE_REMINDER_BATCH_SIZE = 200

# A sweep sends one push per owner, one after another; the global 90 s limit
# is request-shaped (docs/rules/celery.md). On the soft limit the sweep
# un-claims every owner it has not reached.
CARE_REMINDER_SOFT_TIME_LIMIT = 4 * 60
CARE_REMINDER_TIME_LIMIT = 5 * 60

# One collapse key for every care push: a newer reminder replaces an older
# one in the tray instead of stacking (docs/rules/celery.md).
CARE_REMINDER_COLLAPSE_KEY = "care-task-due"
CARE_REMINDER_EVENT = "care_task_due"

# Task titles are user-written; cap them in the tray.
CARE_REMINDER_TITLE_MAX_CHARS = 60
CARE_REMINDER_BODY_MAX_TASKS = 3

# My Plants Firestore mirror (slice 2): users/{uid}/my_plants/{plant_uuid}.
# MIRROR_SCHEMA_VERSION is written into every document so a client can refuse
# a shape it does not know; bump it on a breaking change to the document.
MIRROR_COLLECTION = "my_plants"
MIRROR_SCHEMA_VERSION = 1
# Firestore caps a batch at 500 writes; chunk below it.
MIRROR_BATCH_SIZE = 400
# A burst of changes (log_care touches a log, two tasks and the plant) schedules
# one rebuild: the first change claims the pending key, the rest see it taken.
# The task deletes the key before it reads, so a change made while it runs
# schedules the next rebuild. The TTL is the safety net if the task is lost.
MIRROR_DEBOUNCE_SECONDS = 3
MIRROR_PENDING_KEY = "my_plants:mirror:pending:{user_id}"
MIRROR_PENDING_TTL_SECONDS = 60
# One rebuild per user at a time: two overlapping rebuilds could let the older
# one delete a document the newer one just wrote. A rebuild that finds the lock
# held re-enqueues itself (a fresh message carrying a ``lock_waits`` count, so
# the waits never use up the Firestore-error retries); the wait (retry seconds
# x max waits) outlasts the lock TTL, so a holder that died without releasing
# never drops a change. An account deletion's Firestore erase takes the same
# lock (apps/users/deletion.py), so no rebuild re-creates what it deletes.
MIRROR_REBUILD_LOCK_KEY = "my_plants:mirror:lock:{user_id}"
MIRROR_REBUILD_LOCK_SECONDS = 120
MIRROR_REBUILD_LOCK_RETRY_SECONDS = 10
MIRROR_REBUILD_LOCK_MAX_RETRIES = 15
# Every mirror document carries ``applied_actions``: the ids of the user's
# outbox actions applied in the last window, newest first, capped. The phone
# drops an action's overlay once its id shows up there, whatever order the
# mirror and the outbox deletion arrive in.
MIRROR_APPLIED_ACTIONS_WINDOW = timedelta(minutes=10)
MIRROR_APPLIED_ACTIONS_LIMIT = 50

# My Plants action outbox pickup (slice 2): the phone writes queued actions to
# users/{uid}/my_plants_actions/{action_id}; the flush endpoint and the beat
# sweep apply them and write the outcome back (services/my_plants_outbox.py).
ACTIONS_COLLECTION = "my_plants_actions"
# One pickup per user at a time. The lock must outlive the sweep's hard time
# limit (OUTBOX_SWEEP_TIME_LIMIT below), so it cannot expire mid-pickup and let
# a flush run the same user alongside it; a test pins the relation.
OUTBOX_LOCK_KEY = "my_plants:outbox:lock:{user_id}"
OUTBOX_LOCK_SECONDS = 4 * 60
# The beat sweep's interval (settings.CELERY_BEAT_SCHEDULE["my-plants-outbox-sweep"]).
# Keep this equal to that entry's crontab: a test asserts they match.
OUTBOX_SWEEP_MINUTES = 5
# The sweep's own limits, inside the beat interval so two sweeps never overlap
# (the global 90/120 s is request-shaped, docs/rules/celery.md). The gap before
# the hard kill lets the soft limit's ``finally`` blocks free the outbox locks.
OUTBOX_SWEEP_SOFT_TIME_LIMIT = 3 * 60 + 30
OUTBOX_SWEEP_TIME_LIMIT = 4 * 60
# The last owner pk a sweep finished. The next sweep starts after it and wraps
# round to the start, so owners late in pk order are not starved by a sweep
# that keeps running out of time. Cleared once a sweep finishes a full pass.
OUTBOX_SWEEP_CURSOR_KEY = "my_plants:outbox:sweep_cursor"
OUTBOX_SWEEP_CURSOR_TTL_SECONDS = 24 * 60 * 60
# An owner whose pickup keeps outlasting the soft limit would be retried first
# by every sweep and starve everyone after it. ``{"pk", "hits"}`` of the owner
# the last sweep timed out on; after OUTBOX_SWEEP_TIMEOUT_SKIP_AFTER timeouts in
# a row on the same owner the cursor moves past it.
OUTBOX_SWEEP_TIMEOUT_KEY = "my_plants:outbox:sweep_timeout"
OUTBOX_SWEEP_TIMEOUT_SKIP_AFTER = 2
# A rejected doc stays this long so the phone can show why, then is deleted.
REJECTED_ACTION_KEEP_DAYS = 7
RATE_LIMIT_MY_PLANTS_FLUSH = "30/m"

# One-time migration into My Plants (slice 2, migrate_my_plants): the phone's
# older saved plants live at users/{uid}/identified_plants/{scan_uuid}.
IDENTIFIED_PLANTS_COLLECTION = "identified_plants"
# Field cap shared with Plant.common_name / scientific_name.
MY_PLANTS_NAME_MAX_LENGTH = 200

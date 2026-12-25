"""
Django settings for plant_community_backend project.

Plant Community Web App - A comprehensive platform for plant enthusiasts
Built with Django 5.2 LTS, Wagtail 7.0 LTS, and modern web technologies.
"""

import importlib.util
import logging
import os
import re
import sys
from datetime import timedelta
from email.utils import parseaddr
from pathlib import Path
from typing import Any
from urllib.parse import urlsplit

import dj_database_url
import sentry_sdk
from apps.events_host.constants import event_url_template
from celery.schedules import crontab
from decouple import config
from django.core.exceptions import ImproperlyConfigured

# Single source of truth for the R2 var list + object metadata, shared with
# apps/core/management/commands/sync_media_to_r2.py (todo 321). Pure literals,
# no Django imports — safe this early in settings.
from plant_community_backend.env_placeholders import (
    OPTIONAL_INTEGRATION_KEYS,
    is_legacy_placeholder,
)
from plant_community_backend.r2_config import (
    R2_CACHE_CONTROL,
    R2_REGION_NAME,
    R2_REQUIRED_VARS,
)

# Optional JSON logging availability check for tests/local
try:
    from pythonjsonlogger import jsonlogger  # noqa: F401

    _HAS_JSON_LOGGER = True
except Exception:
    _HAS_JSON_LOGGER = False

# Optional request_id dependency
try:
    import request_id  # noqa: F401

    _HAS_REQUEST_ID = True
except Exception:
    _HAS_REQUEST_ID = False

# Build paths inside the project like this: BASE_DIR / 'subdir'.
BASE_DIR = Path(__file__).resolve().parent.parent

# ============================================================================
# Placeholder / example-value rejection (todo 367)
# ============================================================================
# `.env.example` marks every must-replace value with a REQUIRED__GENERATE_WITH__
# or REQUIRED__GET_FROM__ placeholder. Until todo 367 nothing enforced that
# convention, and four of the five booted clean in production.
#
# JWT_SECRET_KEY was the one with teeth. Its own checks are set / != SECRET_KEY /
# len >= 50, and the 66-character placeholder cleared all three, landing in
# SIMPLE_JWT["SIGNING_KEY"]. Every JWT would then be signed with a value
# published in a committed file in a PUBLIC repo.
#
# SECRET_KEY looked enforced and was not: it survived only because someone wrote
# "get_random_secret_key" in the generate hint, so the word "secret" in
# INSECURE_PATTERNS happened to match. Reword the hint and the last guard
# disappears silently. A guard that works by coincidence is not a guard.
REQUIRED_PLACEHOLDER_PREFIX = "REQUIRED__"


def is_required_placeholder(value):
    """True if `value` is a `.env.example` REQUIRED__ placeholder.

    A substring test, not a prefix (todo 391, PR #822): python-decouple
    strips values read from a `.env` FILE but not from `os.environ`, so a
    paste into Railway can carry padding, quotes in either order, backticks,
    or a whole `KEY=REQUIRED__...` line. No real key contains `REQUIRED__`,
    so matching anywhere can only widen what is rejected.
    """
    return bool(value) and REQUIRED_PLACEHOLDER_PREFIX in value


# Substrings that mark a value as an example rather than a real secret. Matched
# case-insensitively against the whole value.
INSECURE_PATTERNS = [
    "django-insecure",
    "change-me",
    "your-secret-key-here",
    "secret",
    "password",
    "abc123",
]


def reject_insecure_value(name, value):
    """Raise ImproperlyConfigured if `value` is a placeholder or example.

    One function rather than a loop copied per key: the SECRET_KEY loop existed
    for years while JWT_SECRET_KEY, the more dangerous of the two, had no such
    check at all.

    The REQUIRED__ prefix is checked first and reported on its own, because its
    remedy differs -- "you copied .env.example and did not fill this in" is a
    different mistake from "you chose a weak value".
    """
    if not value:
        return
    if is_required_placeholder(value):
        raise ImproperlyConfigured(
            f"{name} is still the unmodified .env.example placeholder "
            f"({value[:40]}...).\n"
            f"That value is committed to a PUBLIC repository -- anyone can read "
            f"it.\n"
            f"The placeholder itself names how to generate or obtain the real "
            f"value."
        )
    for pattern in INSECURE_PATTERNS:
        if pattern in value.lower():
            raise ImproperlyConfigured(
                f"Production {name} contains insecure pattern: '{pattern}'\n"
                f"Generate a new value; do not adapt the example."
            )


# SECURITY WARNING: keep the secret key used in production secret!
# Environment-aware SECRET_KEY configuration with production validation
if config("DEBUG", default=False, cast=bool):
    # Development: Allow insecure default for local testing
    SECRET_KEY = config(
        "SECRET_KEY",
        default="django-insecure-dev-only-DO-NOT-USE-IN-PRODUCTION-abc123xyz",
    )
else:
    # Production: MUST have SECRET_KEY set - fail loudly if missing
    try:
        SECRET_KEY = config("SECRET_KEY")  # Raises Exception if not set
    except Exception as exc:
        raise ImproperlyConfigured(
            "\n"
            "=" * 70 + "\n"
            "CRITICAL: SECRET_KEY environment variable is not set!\n"
            "=" * 70 + "\n"
            "Django requires a unique SECRET_KEY for production security.\n"
            "This key is used for cryptographic signing of:\n"
            "  - Session cookies (authentication)\n"
            "  - CSRF tokens (security)\n"
            "  - Password reset tokens\n"
            "  - Signed cookies\n"
            "\n"
            "Generate a secure key with:\n"
            "  python -c 'from django.core.management.utils import get_random_secret_key; "
            "print(get_random_secret_key())'\n"
            "\n"
            "Then set in environment:\n"
            "  export SECRET_KEY='your-generated-key-here'\n"
            "\n"
            "Or add to .env file (do NOT commit):\n"
            "  SECRET_KEY=your-generated-key-here\n"
            "=" * 70 + "\n"
        ) from exc

    # Validate it's not a default/example value
    reject_insecure_value("SECRET_KEY", SECRET_KEY)

    # Validate minimum length
    if len(SECRET_KEY) < 50:
        raise ImproperlyConfigured(
            f"Production SECRET_KEY is too short ({len(SECRET_KEY)} characters).\n"
            f"Django recommends at least 50 characters for security.\n"
            f"Generate a new key with:\n"
            "  python -c 'from django.core.management.utils import get_random_secret_key; "
            "print(get_random_secret_key())'"
        )

# SECURITY WARNING: don't run with debug turned on in production!
# Default to False for security - explicitly set DEBUG=True in development
DEBUG = config("DEBUG", default=False, cast=bool)
ENABLE_FILE_LOGGING = config("ENABLE_FILE_LOGGING", default=True, cast=bool)
# Default to disabling file logging inside Celery processes (can be overridden)
if any("celery" in arg for arg in sys.argv):
    ENABLE_FILE_LOGGING = config("ENABLE_FILE_LOGGING_CELERY", default=False, cast=bool)
print(f"[settings] ENABLE_FILE_LOGGING={ENABLE_FILE_LOGGING} (argv={sys.argv})")

ALLOWED_HOSTS = config(
    "ALLOWED_HOSTS",
    default="localhost,127.0.0.1",
    cast=lambda v: [s.strip() for s in v.split(",")],
)

# The Android emulator reaches the host machine's loopback as 10.0.2.2, so the
# mobile dev loop (README's documented `flutter run -d android` command) sends
# Host: 10.0.2.2:8000. Dev-only — never appended when DEBUG is off.
if DEBUG and "10.0.2.2" not in ALLOWED_HOSTS:
    ALLOWED_HOSTS.append("10.0.2.2")

# Railway's platform healthcheck probes the container with Host: healthcheck.railway.app.
# Django's ALLOWED_HOSTS check (get_host) rejects unknown hosts with a 400 before the view
# runs, which fails the healthcheck (it requires a 200). Always allow that internal host —
# it is only reachable via Railway's healthcheck, never publicly routable to the container.
if "healthcheck.railway.app" not in ALLOWED_HOSTS:
    ALLOWED_HOSTS.append("healthcheck.railway.app")

# Application definition
DJANGO_APPS = [
    "django.contrib.admin",
    "django.contrib.auth",
    "django.contrib.contenttypes",
    "django.contrib.sessions",
    "django.contrib.messages",
    "django.contrib.staticfiles",
    "django.contrib.sites",
    "django.contrib.sitemaps",  # forum SEO sitemap (todo 256 H9)
    "django.contrib.postgres",
]

WAGTAIL_APPS = [
    "wagtail.contrib.forms",
    "wagtail.contrib.redirects",
    "wagtail.contrib.settings",  # Required for Wagtail AI 3.0 admin UI
    # Search-terms report + promoted results; fed by the forum SearchView
    # (apps/forum_host/search_hits.py). Its own migrations run on `migrate`.
    "wagtail.contrib.search_promotions",
    "wagtail.embeds",
    "wagtail.sites",
    "wagtail.users",
    "wagtail.snippets",
    "wagtail.documents",
    "wagtail.images",
    "wagtail.search",
    "wagtail.admin",
    "wagtail",
    "wagtail.api.v2",
    "wagtail_ai",  # AI-powered content generation (Phase 1: Issue #157)
    "wagtail_headless_preview",  # Phase 3: Headless preview for React/Flutter
    "modelcluster",
    "taggit",
]

THIRD_PARTY_APPS = [
    "rest_framework",
    "rest_framework_simplejwt",
    "rest_framework_simplejwt.token_blacklist",
    "drf_spectacular",  # OpenAPI 3.0 schema generation
    "corsheaders",
    "django_filters",
    "imagekit",
    "widget_tweaks",
    "csp",  # Content Security Policy
    "auditlog",  # Audit trail for data access tracking (GDPR compliance)
    # OAuth Authentication
    "allauth",
    "allauth.account",
    "allauth.socialaccount",
    "allauth.socialaccount.providers.google",
    # django-ai-core vector index for the forum "similar topics" feature
    # (todo 255 slice 4 / H15). The pgvector storage app ships the
    # `CREATE EXTENSION vector` migration; the index app owns the embedding +
    # embedding-cache tables. Always installed (the migration runs wherever the
    # vector extension is available — local/CI-pgvector-image/Railway); the
    # feature itself gates on FORUM_VECTOR_SEARCH_ENABLED (below).
    "django_ai_core.contrib.index",
    "django_ai_core.contrib.index.storage.pgvector",
    # Admin second factor (todo 705 M22): TOTP apps, plus one-time static
    # codes for recovery (`manage.py addstatictoken <username>`).
    "django_otp",
    "django_otp.plugins.otp_totp",
    "django_otp.plugins.otp_static",
]

# Local Apps
LOCAL_APPS = [
    "apps.users",
    "apps.plant_identification",
    "apps.blog",
    "apps.core",
    "apps.garden_calendar",
    "wagtail_forum",
    "wagtail_events",
    # MUST stay after "wagtail_forum": its post_migrate bootstrap filters
    # wagtail_forum permissions, which only exist once wagtail_forum's own
    # post_migrate (create_permissions) has run — registry order decides that.
    "apps.forum_host",
    # Joins wagtail_events to this app; its migration seeds the categories.
    "apps.events_host",
]
INSTALLED_APPS = DJANGO_APPS + WAGTAIL_APPS + THIRD_PARTY_APPS + LOCAL_APPS

# WebSockets via Django Channels
INSTALLED_APPS += [
    "channels",
]

# Dev tools, from requirements-dev.txt only (todo 708). The production image
# installs requirements.txt alone, and its build runs compilemessages and
# collectstatic with DEBUG=True, so each is added only when it is installed.
_HAS_DEBUG_TOOLBAR = DEBUG and importlib.util.find_spec("debug_toolbar") is not None
_HAS_DJANGO_EXTENSIONS = (
    DEBUG and importlib.util.find_spec("django_extensions") is not None
)
if _HAS_DEBUG_TOOLBAR:
    INSTALLED_APPS += ["debug_toolbar"]
if _HAS_DJANGO_EXTENSIONS:
    INSTALLED_APPS += ["django_extensions"]

MIDDLEWARE = [
    "django.middleware.security.SecurityMiddleware",
    "whitenoise.middleware.WhiteNoiseMiddleware",  # Static file serving
    "apps.core.security.SecurityMiddleware",  # Security monitoring
    "apps.core.middleware.RateLimitMonitoringMiddleware",  # Rate limit monitoring
    "apps.core.middleware.SecurityMetricsMiddleware",  # Security metrics collection
    "apps.core.middleware.PermissionsPolicyMiddleware",  # Permissions-Policy header (Issue #145)
    "corsheaders.middleware.CorsMiddleware",
    "django.contrib.sessions.middleware.SessionMiddleware",
    "django.middleware.common.CommonMiddleware",
    "django.middleware.csrf.CsrfViewMiddleware",
    "django.contrib.auth.middleware.AuthenticationMiddleware",
    # Admin sign-in hardening (todo 705 M22, apps/core/admin_security.py):
    # OTPMiddleware gives request.user is_verified(); the staff middleware
    # sends an unverified user on /cms/ or /admin/ to the second factor.
    "django_otp.middleware.OTPMiddleware",
    "apps.core.admin_security.StaffOTPRequiredMiddleware",
    "apps.core.admin_security.AdminLoginThrottleMiddleware",
    "allauth.account.middleware.AccountMiddleware",  # OAuth middleware
    "django.contrib.messages.middleware.MessageMiddleware",
    "django.middleware.clickjacking.XFrameOptionsMiddleware",
    "apps.forum_host.redirects.ForumRedirectMiddleware",
    "apps.blog.middleware.BlogViewTrackingMiddleware",  # Blog analytics (Phase 6.2)
]

# Add CSP middleware only in production (disabled in dev to allow Wagtail admin widgets)
if not DEBUG:
    MIDDLEWARE.insert(
        MIDDLEWARE.index("django.middleware.clickjacking.XFrameOptionsMiddleware") + 1,
        "csp.middleware.CSPMiddleware",
    )

if _HAS_REQUEST_ID:
    MIDDLEWARE.append(
        "request_id.middleware.RequestIdMiddleware"
    )  # Request ID tracking

if _HAS_DEBUG_TOOLBAR:
    MIDDLEWARE += ["debug_toolbar.middleware.DebugToolbarMiddleware"]

ROOT_URLCONF = "plant_community_backend.urls"

_base_context_processors = [
    "django.template.context_processors.debug",
    "django.template.context_processors.request",
    "django.contrib.auth.context_processors.auth",
    "django.contrib.messages.context_processors.messages",
    "apps.core.context_processors.email_sender",
]
_template_dirs = [BASE_DIR / "templates"]

TEMPLATES = [
    {
        "BACKEND": "django.template.backends.django.DjangoTemplates",
        "DIRS": _template_dirs,
        "APP_DIRS": True,
        "OPTIONS": {
            "context_processors": _base_context_processors,
        },
    },
]

WSGI_APPLICATION = "plant_community_backend.wsgi.application"
# ASGI application for Channels
ASGI_APPLICATION = "plant_community_backend.asgi.application"

# Database
# https://docs.djangoproject.com/en/5.2/ref/settings/#databases
# Persistent connections are a production optimisation for a bounded number of
# long-lived processes, such as the Celery worker. The web process serves the ASGI
# app with uvicorn, where Django gives each in-flight request its own thread, so
# bin/start.sh starts it with DB_CONN_MAX_AGE=0 (live forum replies, slice 1).
# `runserver` is the extreme case — it spawns a THREAD PER REQUEST, and each thread's
# connection is kept for CONN_MAX_AGE, so connections accumulate far faster than
# they expire. Under a parallel E2E run this exhausts Postgres `max_connections`
# in seconds and the backend starts 500ing with
# "FATAL: sorry, too many clients already" (todo 331).
#
# So: default to 600s wherever DEBUG is off (Railway, CI) for the long-lived
# processes, and close per-request in local development. `DB_CONN_MAX_AGE`
# overrides either way, which is how the uvicorn web process gets 0.
DB_CONN_MAX_AGE = config("DB_CONN_MAX_AGE", default=0 if DEBUG else 600, cast=int)

DATABASES = {
    "default": dj_database_url.config(
        default=config("DATABASE_URL", default="sqlite:///db.sqlite3"),
        conn_max_age=DB_CONN_MAX_AGE,
        conn_health_checks=True,
    )
}

# Use PostgreSQL for tests to match production environment
# This ensures PostgreSQL-specific features (GIN indexes, trigrams, etc.) work correctly
# pytest-django imports this settings module after pytest itself is loaded, while
# Django's runner exposes the literal `test` command in sys.argv. Both paths must
# use PostgreSQL so pgvector queries are never silently sent to SQLite. An
# explicit DATABASE_URL is the pytest contract; Django's runner keeps the
# TEST_DB_* settings contract for compatibility.
_IS_PYTEST_RUN = "pytest" in sys.modules
_IS_DJANGO_TEST_RUN = "test" in sys.argv
_IS_TEST_RUN = _IS_PYTEST_RUN or _IS_DJANGO_TEST_RUN

# Every signed-in request to /cms/ or /admin/ needs a verified django-otp
# second factor (todo 705 M22, owner decision 2026-11-17). Off under test runs
# only, so the admin's own tests keep using force_login; the tests of the
# gate itself turn it on (apps/core/tests/test_admin_login_ratelimit.py). Set
# STAFF_OTP_REQUIRED=False in a local .env to skip it in development.
STAFF_OTP_REQUIRED = config("STAFF_OTP_REQUIRED", default=not _IS_TEST_RUN, cast=bool)
# The name an authenticator app shows for the account.
OTP_TOTP_ISSUER = "Houseplant MD"
if _IS_TEST_RUN:
    configured_database_url = config("DATABASE_URL", default="").strip()
    if _IS_PYTEST_RUN and configured_database_url:
        DATABASES["default"] = dj_database_url.parse(
            configured_database_url,
            conn_max_age=DB_CONN_MAX_AGE,
            conn_health_checks=True,
        )
    else:
        import getpass

        DATABASES["default"] = {
            "ENGINE": "django.db.backends.postgresql",
            "NAME": config("TEST_DB_NAME", default="plant_community_test"),
            "USER": config("TEST_DB_USER", default=getpass.getuser()),
            "PASSWORD": config("TEST_DB_PASSWORD", default=""),
            "HOST": config("TEST_DB_HOST", default="localhost"),
            "PORT": config("TEST_DB_PORT", default="5432"),
            "TEST": {
                "NAME": "test_plant_community",
            },
        }

    if DATABASES["default"]["ENGINE"] != "django.db.backends.postgresql":
        raise ImproperlyConfigured(
            "Django test runs require PostgreSQL with the vector extension; "
            "configure DATABASE_URL or TEST_DB_* instead of SQLite."
        )


# Redis client timeouts, in seconds (todo 710). redis-py 8 made 5 s the
# default read timeout; every pool that runs a blocking command needs a read
# timeout longer than its longest block, or an idle wait raises TimeoutError.
REDIS_SOCKET_CONNECT_TIMEOUT = 5
REDIS_CACHE_SOCKET_TIMEOUT = 20  # > CACHE_LOCK_TIMEOUT (15 s lock BLPOP)
REDIS_CHANNEL_LAYER_SOCKET_TIMEOUT = 15  # > channels_redis brpop_timeout (5 s)

# Cache configuration with Redis fallback to dummy cache
try:
    # Try Redis configuration if available
    import redis

    redis_url = config("REDIS_URL", default="redis://127.0.0.1:6379/1")
    redis_client = redis.from_url(redis_url)
    redis_client.ping()  # Test connection

    # redis-py 8 defaults socket_timeout to 5 s (7.x waited forever). The
    # distributed lock on this pool BLPOPs for up to CACHE_LOCK_TIMEOUT (15 s,
    # apps/plant_identification/constants.py), and a read timeout shorter than
    # that turns a contended lock into a TimeoutError (todo 710). Connects keep
    # a short timeout of their own. The read timeout covers every op on this
    # pool, so against a hung Redis a cache call now waits up to ~20 s (twice
    # that with retry_on_timeout) before IGNORE_EXCEPTIONS swallows it; 7.x
    # waited forever. The `renditions` pool runs no blocking command, so it
    # keeps redis-py's 5 s default: give it a longer one before blocking on it.
    _redis_pool_kwargs: dict[str, Any] = {
        "retry_on_timeout": True,
        "socket_timeout": REDIS_CACHE_SOCKET_TIMEOUT,
        "socket_connect_timeout": REDIS_SOCKET_CONNECT_TIMEOUT,
    }
    if not redis_url.startswith("unix://"):
        # TCP-only: a Unix-socket connection rejects them with a TypeError that
        # IGNORE_EXCEPTIONS then hides, silently disabling the cache. Sweep
        # workers reach Redis over /tmp/redis.sock (todo 469).
        _redis_pool_kwargs.update(socket_keepalive=True, socket_keepalive_options={})

    CACHES = {
        "default": {
            "BACKEND": "django_redis.cache.RedisCache",
            "LOCATION": redis_url,
            "OPTIONS": {
                "CLIENT_CLASS": "django_redis.client.DefaultClient",
                "CONNECTION_POOL_KWARGS": _redis_pool_kwargs,
                "IGNORE_EXCEPTIONS": True,
            },
            "KEY_PREFIX": "plant_community",
            "TIMEOUT": 300,
        },
        "renditions": {
            # Phase 2.5: Wagtail image rendition cache
            # Long TTL (1 year) because renditions are immutable
            # Significantly reduces database queries for image generation
            "BACKEND": "django_redis.cache.RedisCache",
            "LOCATION": config("REDIS_URL", default="redis://127.0.0.1:6379/3"),
            "OPTIONS": {
                "CLIENT_CLASS": "django_redis.client.DefaultClient",
                "IGNORE_EXCEPTIONS": True,
            },
            "KEY_PREFIX": "wagtail_renditions",
            "TIMEOUT": 31536000,  # 1 year (images rarely change)
        },
    }
except (ImportError, redis.ConnectionError, redis.TimeoutError):
    # Fallback to local memory cache if Redis is not available
    CACHES = {
        "default": {
            "BACKEND": "django.core.cache.backends.locmem.LocMemCache",
            "LOCATION": "unique-snowflake",
            "TIMEOUT": 300,
            "OPTIONS": {
                "MAX_ENTRIES": 1000,
            },
        },
        "renditions": {
            # Phase 2.5: Fallback rendition cache (file-based)
            "BACKEND": "django.core.cache.backends.filebased.FileBasedCache",
            "LOCATION": BASE_DIR / "wagtail_renditions_cache",
            "TIMEOUT": 31536000,  # 1 year
            "OPTIONS": {
                "MAX_ENTRIES": 5000,
            },
        },
    }

# Session configuration - use database sessions for development
SESSION_ENGINE = "django.contrib.sessions.backends.db"
# Session timeout after 24 hours of inactivity
SESSION_COOKIE_AGE = 86400  # 24 hours
SESSION_SAVE_EVERY_REQUEST = True  # Reset timeout on activity

# Password validation
AUTH_PASSWORD_VALIDATORS = [
    {
        "NAME": "django.contrib.auth.password_validation.UserAttributeSimilarityValidator",
    },
    {
        "NAME": "django.contrib.auth.password_validation.MinimumLengthValidator",
        "OPTIONS": {
            "min_length": 14,
        },
    },
    {
        "NAME": "django.contrib.auth.password_validation.CommonPasswordValidator",
    },
    {
        "NAME": "django.contrib.auth.password_validation.NumericPasswordValidator",
    },
]

# Internationalization
LANGUAGE_CODE = "en-us"
TIME_ZONE = "UTC"
USE_I18N = True
USE_TZ = True

# Static files (CSS, JavaScript, Images)
STATIC_URL = "/static/"
STATIC_ROOT = BASE_DIR / "staticfiles"
STATICFILES_DIRS = [
    BASE_DIR / "static",
]

# WhiteNoise configuration for optimized static file serving
STATICFILES_STORAGE = "whitenoise.storage.CompressedManifestStaticFilesStorage"
WHITENOISE_AUTOREFRESH = DEBUG  # Auto-refresh in development
WHITENOISE_USE_FINDERS = DEBUG  # Use finders in development
WHITENOISE_COMPRESS_OFFLINE = not DEBUG  # Pre-compress files in production
WHITENOISE_KEEP_ONLY_HASHED_FILES = not DEBUG  # Keep only hashed files in production
WHITENOISE_MANIFEST_STRICT = not DEBUG  # Strict manifest in production

# Media files
MEDIA_URL = "/media/"
MEDIA_ROOT = BASE_DIR / "media"

# Object storage (Cloudflare R2) — flag-gated, defaults off (todo 305).
# STORAGES itself was never defined in this file before now, so Django was
# already using its own implicit defaults for both keys — critically,
# STATICFILES_STORAGE above has been dead since Django 5.1 removed the
# shim that used to synthesize STORAGES["staticfiles"] from it (see
# docs/deployment/railway.md: "vestigial"), so "staticfiles" was already
# resolving to plain StaticFilesStorage, not whitenoise, despite that
# setting. Defining STORAGES explicitly means every key must be spelled
# out or it's dropped — mirror Django's own default here verbatim so this
# PR changes ONLY "default" (media), not the pre-existing (undocumented
# side effect, out of scope for todo 305) static-file behavior.
# "default" starts as the implicit FileSystemStorage and switches to R2
# below when USE_R2 is on. When off, MEDIA_URL/MEDIA_ROOT above serve as
# usual; when on, they're unused for URL generation — S3Storage.url()
# builds URLs from `custom_domain` below, not MEDIA_URL.
STORAGES: dict[str, dict[str, Any]] = {
    "default": {"BACKEND": "django.core.files.storage.FileSystemStorage"},
    "staticfiles": {"BACKEND": "django.contrib.staticfiles.storage.StaticFilesStorage"},
}

# Scan 2.0 limits: daily scan allowances by mode and tier, plus the Plant.id
# call caps they draw on. A diagnosis spends two Plant.id calls
# (identification + health_assessment), so the reserve keeps an identify-only
# scan from eating the second call a diagnosis still needs.
SCAN_DIAGNOSE_DAILY_FREE = config("SCAN_DIAGNOSE_DAILY_FREE", default=1, cast=int)
SCAN_DIAGNOSE_DAILY_PREMIUM = config("SCAN_DIAGNOSE_DAILY_PREMIUM", default=3, cast=int)
SCAN_IDENTIFY_DAILY_FREE = config("SCAN_IDENTIFY_DAILY_FREE", default=5, cast=int)
SCAN_IDENTIFY_DAILY_PREMIUM = config(
    "SCAN_IDENTIFY_DAILY_PREMIUM", default=20, cast=int
)
PLANT_ID_DAILY_QUOTA = config("PLANT_ID_DAILY_QUOTA", default=3, cast=int)
PLANT_ID_MONTHLY_QUOTA = config("PLANT_ID_MONTHLY_QUOTA", default=100, cast=int)
PLANT_ID_DIAGNOSIS_RESERVE = config("PLANT_ID_DIAGNOSIS_RESERVE", default=2, cast=int)
SCAN_PLANTNET_CONFIDENCE_FLOOR = config(
    "SCAN_PLANTNET_CONFIDENCE_FLOOR", default=0.5, cast=float
)
SCAN_JOB_STALE_MINUTES = config("SCAN_JOB_STALE_MINUTES", default=10, cast=int)
# Exposed to the app: how long a job runs before it offers Wait / Cancel.
SCAN_SLOW_AFTER_SECONDS = config("SCAN_SLOW_AFTER_SECONDS", default=45, cast=int)

# Private scan photos (Scan 2.0). Never the default storage: in prod that one
# serves public permanent URLs. Outside MEDIA_ROOT so the dev media URL can
# never serve these files. With USE_R2 they go to a private bucket instead.
SCAN_PHOTO_LOCAL_ROOT = BASE_DIR / "private_scans"
R2_SCANS_BUCKET_NAME = config("R2_SCANS_BUCKET_NAME", default="")
# Shared with the STORAGES block below; the scan storage reads them from here.
R2_ACCESS_KEY_ID = config("R2_ACCESS_KEY_ID", default="")
R2_SECRET_ACCESS_KEY = config("R2_SECRET_ACCESS_KEY", default="")
R2_ENDPOINT_URL = config("R2_ENDPOINT_URL", default="")

# Clears a deleted media file from Cloudflare's cache (apps/core/media_cache.py):
# the zone id of R2_CUSTOM_DOMAIN's site, and an API token with only the "Cache
# Purge" permission on that zone. Read by the Celery worker. Always empty under
# test runs, so a local backend/.env can never purge the real site.
CLOUDFLARE_ZONE_ID = "" if _IS_TEST_RUN else config("CLOUDFLARE_ZONE_ID", default="")
CLOUDFLARE_CACHE_PURGE_TOKEN = (
    "" if _IS_TEST_RUN else config("CLOUDFLARE_CACHE_PURGE_TOKEN", default="")
)

USE_R2 = config("USE_R2", default=False, cast=bool)
if USE_R2:
    STORAGES["default"] = {
        "BACKEND": "apps.core.media_storage.PublicMediaStorage",
        "OPTIONS": {
            "bucket_name": config("R2_BUCKET_NAME", default=""),
            "access_key": R2_ACCESS_KEY_ID,
            "secret_key": R2_SECRET_ACCESS_KEY,
            "endpoint_url": R2_ENDPOINT_URL,
            "region_name": R2_REGION_NAME,
            "custom_domain": config("R2_CUSTOM_DOMAIN", default=""),
            # querystring_auth defaults True upstream, which signs every URL
            # with expiring query params — that defeats CDN caching while
            # still "working" in a quick smoke test. Must be off.
            "querystring_auth": False,
            # file_overwrite defaults True upstream (unlike FileSystemStorage).
            # Paired with the immutable Cache-Control below: a same-name
            # re-upload must get a new key, not silently replace bytes at a
            # URL we told the CDN to cache forever.
            "file_overwrite": False,
            "object_parameters": {
                "CacheControl": R2_CACHE_CONTROL,
            },
            # No default_acl — R2 doesn't support ACLs; django-storages
            # already defaults this to None, so leave it unset.
        },
    }

# Default primary key field type
DEFAULT_AUTO_FIELD = "django.db.models.BigAutoField"

# Sites framework
SITE_ID = 1

# Wagtail settings
WAGTAIL_SITE_NAME = "Houseplant MD"
WAGTAIL_FRONTEND_LOGIN_URL = "/accounts/login/"
# WAGTAILIMAGES_IMAGE_MODEL = 'core.CustomImage'  # Uncomment after creating core app

# Base URL to use when referring to full URLs within the Wagtail admin backend
# (workflow-notification email links, user bar, preview). Must be the public
# backend origin in production — a localhost fallback ships broken links.
WAGTAILADMIN_BASE_URL = config("WAGTAILADMIN_BASE_URL", default="http://localhost:8000")
# Frontend base URL (used for OAuth redirect targets)
FRONTEND_BASE_URL = config("FRONTEND_BASE_URL", default="http://localhost:3000")

# Wagtail Headless Preview: editors' "Preview" opens the React app.
# wagtail-headless-preview 0.9 reads ONLY this dict. The old top-level
# HEADLESS_PREVIEW_CLIENT_URLS is a *removed* setting: while it was defined,
# every preview settings read raised RuntimeError, so the admin Preview button
# errored (web dead-code audit 2026-09-23, M2). HEADLESS_PREVIEW_LIVE was never
# a setting of this package and did nothing.
#
# The library appends ?content_type=<app.model>&token=<signed> to this root
# URL (query params, NOT path segments); the web app's /blog/preview route
# reads them and fetches GET /api/v2/page_preview/.
#
# REDIRECT_ON_PREVIEW: send the editor straight to the web app instead of
# rendering the package's iframe page. That page carries an un-nonced inline
# <style>, which the production CSP blocks.
HEADLESS_PREVIEW_CLIENT_URL = config(
    "HEADLESS_PREVIEW_CLIENT_URL", default="http://localhost:5174/blog/preview"
)


def validate_preview_client_url(value):
    """Return a problem with HEADLESS_PREVIEW_CLIENT_URL, or None.

    Two ways a value silently breaks only the editor's Preview button:
    - the pre-0.9 path-template format, which kept this env var's name
      (``…/{content_type}/{token}/``; 0.9 appends ``?content_type=…&token=…``
      to a plain root), sends every editor to an unroutable URL;
    - a value with no scheme or host makes the CSP frame-src origin ``://``
      and redirects editors to a relative path on the backend.

    Reported as a startup WARNING by validate_environment(), never raised:
    a preview misconfiguration must not stop the whole backend (and
    forum-prune-cron, which imports these settings) from booting (todo 407,
    PR #817 review).
    """
    if "{" in value or "}" in value:
        return (
            f"HEADLESS_PREVIEW_CLIENT_URL looks like the old path-template "
            f"format ({value!r}); set it to the web app's preview root, e.g. "
            f"https://<web host>/blog/preview - blog Preview is broken until then"
        )
    parts = urlsplit(value)
    if not (parts.scheme and parts.netloc):
        return (
            f"HEADLESS_PREVIEW_CLIENT_URL has no scheme or host ({value!r}); "
            f"blog Preview and its CSP frame-src are broken until it does"
        )
    return None


WAGTAIL_HEADLESS_PREVIEW = {
    "CLIENT_URLS": {"default": HEADLESS_PREVIEW_CLIENT_URL},
    "REDIRECT_ON_PREVIEW": True,
    "ENFORCE_TRAILING_SLASH": False,
}
# Origin of the preview client, allowed as a frame source (below) so the
# Wagtail editor's side-by-side preview panel can show it.
_preview_url_parts = urlsplit(HEADLESS_PREVIEW_CLIENT_URL)
HEADLESS_PREVIEW_CLIENT_ORIGIN = (
    f"{_preview_url_parts.scheme}://{_preview_url_parts.netloc}"
)
# ONE value for both CSP dicts below, so the report-only (DEBUG) dict a test
# can read and the enforcing production dict it can't cannot drift (todo 407).
# Not named CSP_*: django-csp 4 flags ANY CSP_-prefixed setting as its
# pre-4.0 format (csp.E001) and fails `manage.py check`.
PREVIEW_FRAME_SRC = ("'self'", HEADLESS_PREVIEW_CLIENT_ORIGIN)

# Use custom user model
AUTH_USER_MODEL = "users.User"

# The /cms/ sign-in refuses an account that has not accepted the current
# policy version and sends it to the website to accept (todo 701).
WAGTAILADMIN_USER_LOGIN_FORM = "apps.users.login_forms.PolicyCheckedWagtailLoginForm"

# Django REST Framework settings
REST_FRAMEWORK = {
    "DEFAULT_AUTHENTICATION_CLASSES": [
        "apps.users.authentication.CookieJWTAuthentication",
        "rest_framework_simplejwt.authentication.JWTAuthentication",  # Fallback
        # Session sign-in, ignored for an account that must accept the
        # current policy version first (todo 701).
        "apps.users.authentication.PolicyCheckedSessionAuthentication",
    ],
    "DEFAULT_PERMISSION_CLASSES": [
        "rest_framework.permissions.IsAuthenticatedOrReadOnly",
    ],
    "DEFAULT_PAGINATION_CLASS": "rest_framework.pagination.PageNumberPagination",
    "PAGE_SIZE": 20,
    "DEFAULT_FILTER_BACKENDS": [
        "django_filters.rest_framework.DjangoFilterBackend",
        "rest_framework.filters.SearchFilter",
        "rest_framework.filters.OrderingFilter",
    ],
    "DEFAULT_RENDERER_CLASSES": [
        "rest_framework.renderers.JSONRenderer",
    ],
    "EXCEPTION_HANDLER": "apps.core.exceptions.custom_exception_handler",
    # API Versioning
    "DEFAULT_VERSIONING_CLASS": "rest_framework.versioning.NamespaceVersioning",
    "DEFAULT_VERSION": "v1",
    "ALLOWED_VERSIONS": ["v1", "v2"],  # v2 is for Wagtail API endpoints
    "VERSION_PARAM": "version",
    # API Schema Generation
    "DEFAULT_SCHEMA_CLASS": "drf_spectacular.openapi.AutoSchema",
}

# drf-spectacular OpenAPI Schema Settings
SPECTACULAR_SETTINGS = {
    "TITLE": "Plant ID Community API",
    "DESCRIPTION": "Plant identification and community platform API with dual provider support (Plant.id + PlantNet)",
    "VERSION": "1.0.0",
    "SERVE_INCLUDE_SCHEMA": False,
    # SECURITY (todo 248): gate the schema + Swagger + Redoc endpoints to staff only.
    # All three views (SpectacularAPIView/SwaggerView/RedocView) read their
    # permission_classes from this setting, so this single knob locks down
    # /api/schema/, /api/docs/, and /api/redoc/ — anonymous requests get 401/403,
    # staff/admin still get the docs in production. SERVE_AUTHENTICATION is left as
    # the default (None) so the project's DEFAULT_AUTHENTICATION_CLASSES apply.
    "SERVE_PERMISSIONS": ["rest_framework.permissions.IsAdminUser"],
    "CONTACT": {
        "name": "Plant ID Community",
        "url": "https://github.com/Xertox1234/plant_id_community",
    },
    "LICENSE": {
        "name": "MIT License",
    },
    "COMPONENT_SPLIT_REQUEST": True,
    # Distinct choice sets that share a field name (`status`, `priority`,
    # `task_type`) and one set used under several field names get a fixed,
    # readable component name. Without these, generation warns and falls back
    # to hashed names like "Status7dfEnum" (todo 581).
    "ENUM_NAME_OVERRIDES": {
        "CareTaskPriorityEnum": "apps.garden_calendar.constants.CARE_TASK_PRIORITY",
        "CareTaskTypeEnum": "apps.garden_calendar.constants.CARE_TASK_TYPES",
        "PlantHealthStatusEnum": "apps.garden_calendar.constants.HEALTH_STATUS_CHOICES",
        "DiseaseRequestStatusEnum": (
            "apps.plant_identification.constants.DISEASE_REQUEST_STATUS_CHOICES"
        ),
        "ScanModeEnum": "apps.plant_identification.constants.SCAN_MODE_CHOICES",
    },
    "SORT_OPERATIONS": False,
    "SCHEMA_PATH_PREFIX": r"/api/v[0-9]",
    "SCHEMA_PATH_PREFIX_TRIM": True,
    "SERVERS": [
        {"url": "http://localhost:8000", "description": "Development server"},
    ],
    "TAGS": [
        {
            "name": "authentication",
            "description": "User authentication and JWT token management",
        },
        {
            "name": "plant-identification",
            "description": "Plant identification using AI (Plant.id + PlantNet)",
        },
        {"name": "blog", "description": "Blog posts and content management"},
        {"name": "users", "description": "User profile and account management"},
        {"name": "search", "description": "Search functionality across the platform"},
    ],
    "SWAGGER_UI_SETTINGS": {
        "deepLinking": True,
        # SECURITY (todo 248): do not persist a manually entered auth value in
        # browser localStorage — inconsistent with the httpOnly-cookie auth posture.
        "persistAuthorization": False,
        "displayOperationId": True,
        "filter": True,
    },
    # Exclude Wagtail API endpoints that don't use DRF versioning
    "PREPROCESSING_HOOKS": [
        "plant_community_backend.api_schema.preprocess_exclude_wagtail",
        "plant_community_backend.api_schema.record_throttled_operations",
    ],
    "POSTPROCESSING_HOOKS": [
        # Setting this key overrides drf-spectacular's default, so keep its enum
        # postprocessor, then document a 429 on every rate-limited forum op (254).
        "drf_spectacular.hooks.postprocess_schema_enums",
        "plant_community_backend.api_schema.document_throttle_429",
    ],
}

# JWT Settings
# SECURITY: Access token lifetime should be short (15 minutes) per OWASP recommendations
# Changed: 15 minutes (OWASP compliant - Issue #018)
# Previous: 60 minutes (too long for security best practices)
# See: https://cheatsheetseries.owasp.org/cheatsheets/JSON_Web_Token_for_Java_Cheat_Sheet.html
#
# Environment variables:
#   JWT_ACCESS_TOKEN_LIFETIME - Access token lifetime in MINUTES (default: 15 minutes)
#   JWT_REFRESH_TOKEN_LIFETIME - Refresh token lifetime in DAYS (default: 7 days)
#   JWT_ACCESS_TOKEN_LIFETIME_DEBUG - Debug mode access token lifetime in MINUTES (default: 120 = 2 hours)
SIMPLE_JWT = {
    "ACCESS_TOKEN_LIFETIME": timedelta(
        minutes=config("JWT_ACCESS_TOKEN_LIFETIME", default=15, cast=int)
    ),
    "REFRESH_TOKEN_LIFETIME": timedelta(
        days=config("JWT_REFRESH_TOKEN_LIFETIME", default=7, cast=int)
    ),
    "ACCESS_TOKEN_LIFETIME_DEBUG": (
        timedelta(
            minutes=config("JWT_ACCESS_TOKEN_LIFETIME_DEBUG", default=120, cast=int)
        )
        if DEBUG
        else None
    ),
    "ROTATE_REFRESH_TOKENS": True,
    "BLACKLIST_AFTER_ROTATION": True,
    "UPDATE_LAST_LOGIN": True,
    "ALGORITHM": "HS256",
    "SIGNING_KEY": None,  # Will be set below after validation
    "VERIFYING_KEY": None,
    "AUDIENCE": None,
    "ISSUER": None,
    "JWK_URL": None,
    "LEEWAY": 0,
    "AUTH_HEADER_TYPES": ("Bearer",),
    "AUTH_HEADER_NAME": "HTTP_AUTHORIZATION",
    "USER_ID_FIELD": "id",
    "USER_ID_CLAIM": "user_id",
    "USER_AUTHENTICATION_RULE": "rest_framework_simplejwt.authentication.default_user_authentication_rule",
    "AUTH_TOKEN_CLASSES": ("rest_framework_simplejwt.tokens.AccessToken",),
    "TOKEN_TYPE_CLAIM": "token_type",
    "JTI_CLAIM": "jti",
    "SLIDING_TOKEN_REFRESH_EXP_CLAIM": "refresh_exp",
    "SLIDING_TOKEN_LIFETIME": timedelta(minutes=5),
    "SLIDING_TOKEN_REFRESH_LIFETIME": timedelta(days=1),
}

# Password reset links (Django's token generator: Wagtail admin and allauth
# resets) live one hour, not Django's default three days (todo 705 L7).
PASSWORD_RESET_TIMEOUT = 60 * 60

# JWT_SECRET_KEY Validation (CRITICAL SECURITY)
# JWT tokens MUST use a separate signing key from Django's SECRET_KEY
# This prevents SECRET_KEY compromise from affecting JWT authentication
#
# SECURITY REQUIREMENTS (TODO #007):
# 1. JWT_SECRET_KEY MUST be set in ALL environments (no fallbacks allowed)
# 2. JWT_SECRET_KEY MUST be different from SECRET_KEY (no key reuse)
# 3. JWT_SECRET_KEY MUST be at least 50 characters (cryptographic strength)
# 4. NO default values allowed (fail loudly if missing)
#
# IMPORTANT: Do NOT add default=None or any fallback behavior
# Settings should fail immediately if JWT_SECRET_KEY is not configured
try:
    JWT_SECRET_KEY = config("JWT_SECRET_KEY")  # No default - fail if not set
except Exception as e:
    raise ImproperlyConfigured(
        "\n"
        "=" * 70 + "\n"
        "CRITICAL: JWT_SECRET_KEY environment variable is not set!\n"
        "=" * 70 + "\n"
        "JWT authentication requires a separate signing key from SECRET_KEY.\n"
        "This is REQUIRED in ALL environments (development and production).\n"
        "\n"
        "Why this is critical:\n"
        "  - Prevents cascade compromise if SECRET_KEY is leaked\n"
        "  - Isolates JWT authentication from Django session security\n"
        "  - Enables independent key rotation without affecting sessions\n"
        "\n"
        "Generate a secure JWT_SECRET_KEY with:\n"
        "  python -c 'import secrets; print(secrets.token_urlsafe(64))'\n"
        "\n"
        "Then add to your .env file (do NOT commit):\n"
        "  JWT_SECRET_KEY=your-generated-key-here\n"
        "\n"
        "See: backend/.env.example for complete configuration\n"
        "=" * 70 + "\n"
    ) from e

# Validate JWT_SECRET_KEY is different from SECRET_KEY
if JWT_SECRET_KEY == SECRET_KEY:
    raise ImproperlyConfigured(
        "\n"
        "=" * 70 + "\n"
        "CRITICAL: JWT_SECRET_KEY cannot be the same as SECRET_KEY!\n"
        "=" * 70 + "\n"
        "Using the same key for both JWT and Django session/CSRF tokens\n"
        "creates a single point of failure and security vulnerability.\n"
        "\n"
        "If one key is compromised, ALL authentication mechanisms are broken.\n"
        "\n"
        "Generate a DIFFERENT JWT_SECRET_KEY with:\n"
        "  python -c 'import secrets; print(secrets.token_urlsafe(64))'\n"
        "\n"
        "Your .env should have TWO separate keys:\n"
        "  SECRET_KEY=<django-secret-key>\n"
        "  JWT_SECRET_KEY=<different-jwt-secret-key>\n"
        "=" * 70 + "\n"
    )

# Validate minimum length for cryptographic strength
if len(JWT_SECRET_KEY) < 50:
    raise ImproperlyConfigured(
        "\n"
        "=" * 70 + "\n"
        f"CRITICAL: JWT_SECRET_KEY is too short ({len(JWT_SECRET_KEY)} characters)!\n"
        "=" * 70 + "\n"
        "JWT secret keys must be at least 50 characters for cryptographic security.\n"
        "\n"
        "Generate a secure key with:\n"
        "  python -c 'import secrets; print(secrets.token_urlsafe(64))'\n"
        "\n"
        "This will generate an 86-character URL-safe key.\n"
        "=" * 70 + "\n"
    )

# Reject the .env.example placeholder (todo 367).
#
# This is the case with teeth. The three checks above are set / != SECRET_KEY /
# len >= 50, and the 66-character placeholder clears all three -- so without this
# line it lands in SIGNING_KEY below and signs every JWT with a value committed
# to a PUBLIC repository. Anyone who can read the repo can forge tokens.
#
# Gated on `not DEBUG` to match SECRET_KEY's own guard: a local dev environment
# is not the threat model, and failing every dev boot is not this todo's ask.
if not DEBUG:
    reject_insecure_value("JWT_SECRET_KEY", JWT_SECRET_KEY)

# Set JWT signing key (validation passed)
SIMPLE_JWT["SIGNING_KEY"] = JWT_SECRET_KEY

# CORS settings - Secure configuration
# SECURITY FIX: Never use CORS_ALLOW_ALL_ORIGINS, even in DEBUG mode
# Whitelist specific dev origins to prevent CSRF attacks (CVSS 7.5)
if DEBUG:
    CORS_ALLOWED_ORIGINS = [
        "http://localhost:3000",
        "http://127.0.0.1:3000",
        "http://localhost:3001",
        "http://127.0.0.1:3001",
        "http://localhost:5173",
        "http://127.0.0.1:5173",
        "http://localhost:5174",  # React blog dev server
        "http://127.0.0.1:5174",
        "https://localhost:5174",
        "https://127.0.0.1:5174",
    ]
else:
    # Production: Use environment variable for allowed origins
    CORS_ALLOWED_ORIGINS = config(
        "CORS_ALLOWED_ORIGINS",
        default="https://plantcommunity.com",
        cast=lambda v: [s.strip() for s in v.split(",")],
    )

CORS_ALLOW_CREDENTIALS = True
# SECURITY: NEVER set to True, even in DEBUG mode (prevents CSRF attacks)
CORS_ALLOW_ALL_ORIGINS = False

# Additional CORS settings for proper API access
CORS_ALLOW_METHODS = [
    "DELETE",
    "GET",
    "OPTIONS",
    "PATCH",
    "POST",
    "PUT",
]
CORS_ALLOW_HEADERS = [
    "accept",
    "accept-encoding",
    "authorization",
    "content-type",
    "dnt",
    "origin",
    "user-agent",
    "x-csrftoken",
    # Retry-safe writes (M35/M36). The forum composer's image upload sends this
    # on every attempt; the backend has honoured it since M35 but no BROWSER
    # client sent one until then, so its absence here was invisible. CORS is an
    # allowlist: a preflight naming an unlisted header still returns 200, the
    # response simply omits it from Access-Control-Allow-Headers and the browser
    # then refuses to send the real request. The POST never leaves the tab —
    # no error reaches Django, and Access-Control-Max-Age caches the refusal for
    # 24h. Caught by web/e2e/forum-image-upload.spec.js (todo 357); jsdom cannot
    # see it because it does not enforce CORS.
    "idempotency-key",
    "x-scan-decisions",  # Scan keep-or-dismiss opt-in (new clients send "1")
    "x-request-id",  # For distributed tracing (httpClient)
    "x-requested-with",
]
# Response headers a cross-origin page may read beyond the safelisted ones.
CORS_EXPOSE_HEADERS = [
    "retry-after",  # how long a rate-limited client waits
]

# CSRF trusted origins - environment-driven for production security
# In production, set CSRF_TRUSTED_ORIGINS env var with https URLs
if DEBUG:
    # Development origins - localhost only
    CSRF_TRUSTED_ORIGINS = [
        "http://localhost:3000",
        "http://127.0.0.1:3000",
        "http://localhost:3001",
        "http://127.0.0.1:3001",
        "http://localhost:5173",
        "http://127.0.0.1:5173",
        "http://localhost:5174",
        "http://127.0.0.1:5174",
        "http://localhost:8000",
        "http://127.0.0.1:8000",
    ]
else:
    # Production origins - from environment variable with https
    CSRF_TRUSTED_ORIGINS = config(
        "CSRF_TRUSTED_ORIGINS",
        default="",
        cast=lambda v: [s.strip() for s in v.split(",") if s.strip()],
    )

# Channels configuration
# Redis channel layer. The in-memory fallback is for DEBUG and test runs only:
# in production each uvicorn worker would get its own in-memory layer, and a
# live forum event would reach only the sockets on the worker that sent it,
# silently. So production keeps Redis even when the boot ping fails (Redis
# may come up after this process) and says so in the log.
_redis_url = config("REDIS_URL", default="redis://127.0.0.1:6379/1")
_REDIS_CHANNEL_LAYERS = {
    "default": {
        "BACKEND": "channels_redis.core.RedisChannelLayer",
        "CONFIG": {
            # A host dict, not a bare URL, so the pool gets a read timeout
            # longer than the BZPOPMIN each receive() blocks on; under
            # redis-py 8's 5 s default an idle socket's receive raised
            # TimeoutError (todo 710).
            "hosts": [
                {
                    "address": _redis_url,
                    "socket_timeout": REDIS_CHANNEL_LAYER_SOCKET_TIMEOUT,
                    "socket_connect_timeout": REDIS_SOCKET_CONNECT_TIMEOUT,
                }
            ],
        },
    },
}
try:
    import redis as _redis

    _redis.from_url(_redis_url).ping()
    CHANNEL_LAYERS = _REDIS_CHANNEL_LAYERS
except Exception as _exc:
    if DEBUG or _IS_TEST_RUN:
        CHANNEL_LAYERS = {
            "default": {
                "BACKEND": "channels.layers.InMemoryChannelLayer",
            }
        }
    else:
        CHANNEL_LAYERS = _REDIS_CHANNEL_LAYERS
        logging.getLogger(__name__).warning(
            "[CHANNELS] Redis ping failed at boot (%s); keeping the Redis "
            "channel layer",
            type(_exc).__name__,
        )

# External API settings
TREFLE_API_KEY = config("TREFLE_API_KEY", default="")
TREFLE_API_BASE_URL = "https://trefle.io/api/v1"

# Plant.id API (Kindwise) - Primary identification service
PLANT_ID_API_KEY = config("PLANT_ID_API_KEY", default="")
PLANT_ID_API_BASE_URL = "https://api.plant.id/v3"  # Correct URL per official docs

PLANTNET_API_KEY = config("PLANTNET_API_KEY", default="")
PLANTNET_API_BASE_URL = "https://my-api.plantnet.org/v2"

# Plant.health API (for disease diagnosis)
PLANT_HEALTH_API_KEY = config("PLANT_HEALTH_API_KEY", default="")
PLANT_HEALTH_API_BASE_URL = "https://api.plant.id"

# OpenAI API key for Wagtail AI
OPENAI_API_KEY = config("OPENAI_API_KEY", default="")

# Forum spam-moderation backend (todo 255 slice 2 / H13). Default is the
# wagtail_forum package's heuristic check; set this env var to
# "apps.forum_host.spam.LLMSpamBackend" to enable the LLM screen (requires a
# working OPENAI_API_KEY). Ships dormant — the default does not change behavior.
WAGTAILFORUM_SPAM_BACKEND = config(
    "WAGTAILFORUM_SPAM_BACKEND",
    default="wagtail_forum.spam.heuristic.HeuristicSpamBackend",
)

# The weekly digest's signed unsubscribe link + List-Unsubscribe headers
# (todo 416): the package asks the host to mint them.
WAGTAILFORUM_DIGEST_UNSUBSCRIBE = "apps.users.email_unsubscribe.digest_unsubscribe"
# The account-wide master switches gate the digest too (todo 620): either
# User.email_notifications or User.forum_notifications off means no digest.
WAGTAILFORUM_DIGEST_RECIPIENT_FILTER = (
    "apps.users.notification_policy.digest_recipient_filter"
)
# One photo everywhere: an author with no forum avatar is shown with their
# account photo (User.avatar, the one the mobile and web profile screens set)
# instead of an initial.
WAGTAILFORUM_AUTHOR_AVATAR_FALLBACK = "apps.forum_host.avatars.account_avatar_url"
# An anonymous reader's topic view is deduplicated on the real client address
# (the rate limiter's resolver), not REMOTE_ADDR, which behind Cloudflare and
# Railway is the proxy's (todo 730, audit 2026-11-21 L15).
WAGTAILFORUM_VIEW_COUNT_CLIENT_RESOLVER = "apps.core.ratelimit.request_client_id"
# This host tells an author when a moderator approves or rejects their held
# post (owner decision 2026-12-15, apps.forum_host.notifications), so the
# package offers those two rows in the notification preferences.
WAGTAILFORUM_MODERATION_DECISION_NOTICES = True
# This API's own public origin (e.g. https://api.houseplant-md.com). SITE_URL
# is the WEB app's. Set, every list email carries an RFC 8058 one-click
# List-Unsubscribe URL on this origin plus List-Unsubscribe-Post; unset, the
# header points at the web /unsubscribe page and one-click is off (todo 416).
API_PUBLIC_URL = config("API_PUBLIC_URL", default="")
# The origin of the web OAuth provider callbacks (todo 705 L6): fixed, never
# the request's Host header. Unset (and not a test run) means web OAuth answers
# 503 rather than guess; development (DEBUG) uses http://localhost:8000.
OAUTH_CALLBACK_ORIGIN = API_PUBLIC_URL or ("http://testserver" if _IS_TEST_RUN else "")

# Forum link preview cards (todo 428): a link posted on its own is stored as
# a card (title, description, site, and OUR re-encoded copy of its image),
# fetched once at write time through the SSRF-pinned host fetcher; reads never
# fetch. FORUM_LINK_PREVIEWS_ENABLED=False is the kill switch (links then stay
# auto-linked paragraphs; stored cards still render and survive edits). Off
# under test runs so no test reaches the network: a test that wants cards
# overrides the setting.
LINK_PREVIEW_FETCHER_PATH = "apps.forum_host.link_preview.link_preview_snapshot"
WAGTAILFORUM_LINK_PREVIEW_FETCHER = (
    LINK_PREVIEW_FETCHER_PATH
    if config("FORUM_LINK_PREVIEWS_ENABLED", default=True, cast=bool)
    and not _IS_TEST_RUN
    else None
)

# Forum video embeds (todo 344). The package's embed block is inert until this
# is True; the provider allowlist below is Wagtail's own finder config and is
# deliberately SHORT — every provider is an external oEmbed endpoint the write
# path calls and a third-party iframe host the web sandboxes. Add a provider
# here only with its own embed-URL derivation in wagtail_forum/embeds.py.
WAGTAILFORUM_ALLOW_EMBED_BLOCKS = config(
    "FORUM_EMBEDS_ENABLED", default=True, cast=bool
)
from wagtail.embeds.oembed_providers import vimeo as _oembed_vimeo  # noqa: E402
from wagtail.embeds.oembed_providers import youtube as _oembed_youtube  # noqa: E402

WAGTAILEMBEDS_FINDERS = [
    {
        # The package finder: Wagtail's oEmbed lookup plus a real socket
        # timeout (the stock finder has none) — bounds the API write path
        # AND the admin embed chooser.
        "class": "wagtail_forum.embeds.TimeoutOEmbedFinder",
        "providers": [_oembed_youtube, _oembed_vimeo],
    }
]

# Forum semantic "similar topics" (todo 255 slice 4 / H15). The pgvector index
# apps are always installed (the CREATE EXTENSION migration runs wherever the
# vector extension is present), but the endpoint + any embedding API spend gate
# on this flag. Default OFF: no accidental embedding cost over an empty forum;
# enable in prod (with a working OPENAI_API_KEY + a rebuilt index) when there is
# a corpus worth searching. Embeddings use FORUM_EMBED_MODEL via the openai
# provider (reuses OPENAI_API_KEY).
FORUM_VECTOR_SEARCH_ENABLED = config(
    "FORUM_VECTOR_SEARCH_ENABLED", default=False, cast=bool
)
FORUM_EMBED_MODEL = config("FORUM_EMBED_MODEL", default="text-embedding-3-small")

# Forum AI composer assist (todo 275 / M14). The route is always mounted but
# 503s while this is off. Default OFF for the same reason as the two settings
# above: this is the most expensive AI feature per call (an interactive,
# uncacheable completion per keystroke-batch), so it must not start spending the
# moment it merges. Enable per-deployment with a working OPENAI_API_KEY once the
# forum has enough real drafting traffic to justify it; the forum-wide
# COMPOSE_BUDGET_LIMIT and the per-user `compose_assist` throttle bound it then.
FORUM_COMPOSE_ASSIST_ENABLED = config(
    "FORUM_COMPOSE_ASSIST_ENABLED", default=False, cast=bool
)

# Forum RAG plant-care answers (todo 289 / M13). The routes are always mounted
# but `POST /forum/care/ask/` 503s while this is off. Default OFF, and it is a
# TWO-flag gate: the feature also needs FORUM_VECTOR_SEARCH_ENABLED (it is a
# strict superset of the semantic-search substrate — with vector search off
# every question would silently come back "no information"). Ships dark by
# design: the corpus is empty and the wrong-answer review queue has no owner
# yet. Enable per the operator procedure in todo 330, in this order: a working
# OPENAI_API_KEY, FORUM_VECTOR_SEARCH_ENABLED, `rebuild_indexes SimilarTopics
# BlogChunks`, a named review-queue owner, then this flag. Bounded then by
# IsPremiumUser, the per-user `care_ask` throttle and RAG_BUDGET_LIMIT.
FORUM_RAG_ENABLED = config("FORUM_RAG_ENABLED", default=False, cast=bool)

# In-flight HTTP requests per uvicorn worker (plant_community_backend.asgi,
# HttpConcurrencyLimit). Each holds a thread and a Postgres connection, so
# 2 workers x 20 keeps the web tier near 40 connections; sockets are bounded
# separately (bin/start.sh --limit-concurrency, the forum live caps).
WEB_HTTP_CONCURRENCY = config("WEB_HTTP_CONCURRENCY", default=20, cast=int)

# Live forum replies over WebSockets (spec 2026-10-18). Kill switch: off, no
# event is broadcast and ws/forum/topics/<id>/ closes 4503, which clients treat
# like their own "Live updates" setting being off. Ships dark; slice 5 turns
# it on after the owner's device check.
FORUM_LIVE_UPDATES_ENABLED = config(
    "FORUM_LIVE_UPDATES_ENABLED", default=False, cast=bool
)
# Plan B task 8: the nightly prune deletes Firebase logins no account owns
# only when this is True. Default False: it logs the count and uids instead.
ORPHAN_FIREBASE_PRUNE_ENABLED = config(
    "ORPHAN_FIREBASE_PRUNE_ENABLED", default=False, cast=bool
)

# Firebase Admin SDK service-account JSON path — the CANONICAL credentials
# setting: both the auth token exchange (apps/users) and the FCM sender
# (apps/core/firebase_config.py) read this. Falls back to the
# GOOGLE_APPLICATION_CREDENTIALS env var so a deployment configured for ADC
# alone gets push too (review 2026-07-16: a path-only gate left push silently
# dead on ADC-only configs). Set-but-EMPTY explicitly disables (and does NOT
# fall through to the env var — an operator's FIREBASE_CREDENTIALS_PATH=""
# must win over GAC set for other GCP tooling); empty normalizes to None so
# availability checks stay unambiguous. Unset/None → forum push disabled.
_firebase_credentials_path = config("FIREBASE_CREDENTIALS_PATH", default=None)
if _firebase_credentials_path is None:
    _firebase_credentials_path = os.environ.get("GOOGLE_APPLICATION_CREDENTIALS")
FIREBASE_CREDENTIALS_PATH = _firebase_credentials_path or None

# Firebase project id — used by the auth exchange's projectId-only init tier
# (Auth-emulator dev loop / ADC-resolvable environments). FCM sending always
# needs FIREBASE_CREDENTIALS_PATH above.
FIREBASE_PROJECT_ID = config("FIREBASE_PROJECT_ID", default=None)

# Image API settings
UNSPLASH_ACCESS_KEY = config("UNSPLASH_ACCESS_KEY", default="")
PEXELS_API_KEY = config("PEXELS_API_KEY", default="")

# Email settings (todo 364). Django 6.1 deprecates the EMAIL_* settings family
# in favour of MAILERS (removed in 7.0), and refuses to start with both. The
# ENV VAR names are unchanged, so Railway needs no edit. See
# apps/core/mail_config.py for which backend gets which OPTIONS, and the
# core.E364 system check that builds the mailer at deploy. Code that needs
# the backend reads MAILERS["default"]["BACKEND"].
from apps.core.mail_config import build_default_mailer  # noqa: E402

_EMAIL_BACKEND = config(
    "EMAIL_BACKEND", default="django.core.mail.backends.console.EmailBackend"
)
MAILERS = {
    "default": build_default_mailer(
        _EMAIL_BACKEND,
        host=config("EMAIL_HOST", default=""),
        port=config("EMAIL_PORT", default=587, cast=int),
        use_tls=config("EMAIL_USE_TLS", default=True, cast=bool),
        use_ssl=config("EMAIL_USE_SSL", default=False, cast=bool),
        username=config("EMAIL_HOST_USER", default=""),
        password=config("EMAIL_HOST_PASSWORD", default=""),
        timeout=config("EMAIL_TIMEOUT", default=30, cast=int),
    )
}
DEFAULT_FROM_EMAIL = config(
    "DEFAULT_FROM_EMAIL", default="Plant Community <noreply@plantcommunity.com>"
)
SERVER_EMAIL = config(
    "SERVER_EMAIL", default="Plant Community <server@plantcommunity.com>"
)

# Browser (Web Push) notifications (todo 413). The key pair is the one set on
# Railway and in backend/.env: raw base64url, the format
# `npx web-push generate-vapid-keys` prints. Empty = web push disabled: the
# public-key endpoint says so and no send is attempted. The claims email is
# the push services' contact for this sender; it follows DEFAULT_FROM_EMAIL
# (the old default named a domain this app no longer uses).
VAPID_PUBLIC_KEY = config("VAPID_PUBLIC_KEY", default="")
VAPID_PRIVATE_KEY = config("VAPID_PRIVATE_KEY", default="")
VAPID_CLAIMS_EMAIL = config(
    "VAPID_CLAIMS_EMAIL", default=parseaddr(DEFAULT_FROM_EMAIL)[1]
)

# Email provider feedback (todo 625). The signing secret of the Resend webhook
# (Resend dashboard -> Webhooks, a `whsec_...` value) that posts to
# /api/v1/email/webhooks/resend/. Empty = the webhook answers 503 and no
# bounce or complaint is recorded. Policy: docs/operations/notification-baseline.md.
RESEND_WEBHOOK_SECRET = config("RESEND_WEBHOOK_SECRET", default="")
# A Resend API key with sending access (todo 740). Set, tracked email
# (EmailService.send_email) goes through Resend's HTTP API so its webhook
# events link back to their EmailNotification; empty (default), it goes
# through the SMTP mailer above as before. Always empty under test runs, so a
# key in a local backend/.env can never send real mail from pytest; a test
# that wants the API overrides it and mocks the request.
RESEND_API_KEY = "" if _IS_TEST_RUN else config("RESEND_API_KEY", default="")
# First-party click attribution (owner decision 2026-10-12): forum email
# content links go through a signed redirect on API_PUBLIC_URL. Off when
# API_PUBLIC_URL is unset, or with this kill switch. Opens are never tracked.
EMAIL_CLICK_TRACKING_ENABLED = config(
    "EMAIL_CLICK_TRACKING_ENABLED", default=True, cast=bool
)

# Not deprecated by MAILERS (a message setting, not a connection one).
EMAIL_USE_LOCALTIME = config("EMAIL_USE_LOCALTIME", default=False, cast=bool)

# Site configuration for email templates
SITE_NAME = config("SITE_NAME", default="Houseplant MD")
SITE_URL = config("SITE_URL", default="https://plantcommunity.com")

# The events package asks this app who may publish, whom a viewer has hidden, how
# a member is shown (apps.events_host.hooks) and where an event is talked about.
WAGTAILEVENTS_CAN_CREATE = "apps.events_host.hooks.can_create"
WAGTAILEVENTS_HIDDEN_USER_IDS = "apps.events_host.hooks.hidden_user_ids"
WAGTAILEVENTS_HIDDEN_BY_USER_IDS = "apps.events_host.hooks.hidden_by_user_ids"
WAGTAILEVENTS_MEMBER_CARD = "apps.events_host.hooks.member_card"
# What that card reads, so a page of members costs no query per member.
WAGTAILEVENTS_MEMBER_SELECT_RELATED = ["wagtail_forum_profile__avatar"]
WAGTAILEVENTS_DISCUSSION = "apps.events_host.threads.discussion"
WAGTAILEVENTS_EVENT_URL_TEMPLATE = event_url_template(SITE_URL)

# Who sends our email, printed in every email's footer (todo 703): CASL
# s. 6(2) with SOR/2012-36 s. 2(1)(d) and CAN-SPAM 15 U.S.C. 7704(a)(5)(A)(iii)
# want the sender's name and a valid postal address on commercial email. Read
# at render time by apps.core.context_processors.email_sender, so every send
# path gets them, with or without a request. Blank (the default) prints no
# sender line: the owner sets both on Railway at launch (todo 724). They are
# not declared in .railway/railway.ts until then, as for any variable Railway
# does not have yet (see the comment there).
EMAIL_SENDER_NAME = config("EMAIL_SENDER_NAME", default="")
EMAIL_SENDER_ADDRESS = config("EMAIL_SENDER_ADDRESS", default="")

# Logging configuration
# Request ID configuration
REQUEST_ID_HEADER = "X-Request-ID"
GENERATE_REQUEST_ID_IF_NOT_FOUND = True

# Choose production console formatter based on availability
_PROD_CONSOLE_FORMATTER = "json" if _HAS_JSON_LOGGER else "simple"

LOGGING: dict[str, Any] = {
    "version": 1,
    "disable_existing_loggers": False,
    "formatters": (
        {
            "verbose": {
                "format": "{levelname} {asctime} {module} {process:d} {thread:d} {message}",
                "style": "{",
            },
            "simple": {
                "format": "{levelname} {message}",
                "style": "{",
            },
        }
        if not _HAS_JSON_LOGGER
        else {
            "verbose": {
                "format": "{levelname} {asctime} {module} {process:d} {thread:d} {message}",
                "style": "{",
            },
            "simple": {
                "format": "{levelname} {message}",
                "style": "{",
            },
            "json": {
                "()": "pythonjsonlogger.jsonlogger.JsonFormatter",
                "format": "%(asctime)s %(name)s %(levelname)s %(message)s %(pathname)s %(lineno)d %(request_id)s",
            },
        }
    ),
    "filters": {
        "require_debug_true": {
            "()": "django.utils.log.RequireDebugTrue",
        },
        "require_debug_false": {
            "()": "django.utils.log.RequireDebugFalse",
        },
        **(
            {"request_id": {"()": "request_id.logging.RequestIdFilter"}}
            if _HAS_REQUEST_ID
            else {}
        ),
    },
    "handlers": {
        "console": {
            "level": "INFO",
            "filters": ["require_debug_true"]
            + (["request_id"] if _HAS_REQUEST_ID else []),
            "class": "logging.StreamHandler",
            "formatter": "simple",
        },
        "console_prod": {
            "level": "INFO",
            "filters": ["require_debug_false"]
            + (["request_id"] if _HAS_REQUEST_ID else []),
            "class": "logging.StreamHandler",
            "formatter": _PROD_CONSOLE_FORMATTER,
        },
        "file": {
            "level": "INFO",
            "class": "logging.FileHandler",
            "filename": BASE_DIR / "logs" / "django.log",
            "formatter": "verbose",
            "filters": (["request_id"] if _HAS_REQUEST_ID else []),
        },
    },
    "root": {
        "handlers": ["console", "console_prod"]
        + (["file"] if ENABLE_FILE_LOGGING else []),
    },
    "loggers": {
        "django": {
            "handlers": ["console", "console_prod"]
            + (["file"] if ENABLE_FILE_LOGGING else []),
            "level": "INFO",
            # Without this, django.* records emit once here AND again via root
            # (which has the same handlers) — double logging. Match the sibling
            # loggers below, which already set propagate=False.
            "propagate": False,
        },
        "plant_community_backend": {
            "handlers": ["console", "console_prod"]
            + (["file"] if ENABLE_FILE_LOGGING else []),
            "level": "DEBUG" if DEBUG else "INFO",
            "propagate": False,
        },
        "apps": {
            "handlers": ["console", "console_prod"]
            + (["file"] if ENABLE_FILE_LOGGING else []),
            "level": "DEBUG" if DEBUG else "INFO",
            "propagate": False,
        },
    },
}

# Cleanup: when file logging is disabled, ensure the 'file' handler and any
# references are removed before Django applies logging config.
if not ENABLE_FILE_LOGGING:
    try:
        LOGGING["handlers"].pop("file", None)
        if "handlers" in LOGGING.get("root", {}):
            LOGGING["root"]["handlers"] = [
                h for h in LOGGING["root"]["handlers"] if h != "file"
            ]
        for _name, _logger in LOGGING.get("loggers", {}).items():
            if isinstance(_logger, dict) and "handlers" in _logger:
                _logger["handlers"] = [h for h in _logger["handlers"] if h != "file"]
    except Exception:
        pass

# Sentry Error Tracking
SENTRY_DSN = config("SENTRY_DSN", default="")
if SENTRY_DSN and not DEBUG:
    from plant_community_backend.sentry_config import before_send as _sentry_before_send
    from plant_community_backend.sentry_config import (
        sentry_integrations as _sentry_integrations,
    )

    sentry_sdk.init(
        dsn=SENTRY_DSN,
        # Django + Celery, with Cron Monitors for every beat entry (todo 623;
        # plant_community_backend/sentry_config.py says what they alert on).
        integrations=_sentry_integrations(),
        # Drops frame variables from alerts and from errors about a member's
        # data (sentry_config.py says which).
        before_send=_sentry_before_send,
        traces_sample_rate=config("SENTRY_TRACES_SAMPLE_RATE", default=0.1, cast=float),
        send_default_pii=False,  # Don't send personally identifiable information
        environment=config("ENVIRONMENT", default="production"),
        release=config("RELEASE_VERSION", default="1.0.0"),
        attach_stacktrace=True,
        # NOT request_bodies="medium". That option was removed in sentry-sdk
        # 2.x and the real SDK REJECTS unknown options (TypeError: Unknown
        # option), so it would crash Django at boot the moment SENTRY_DSN is
        # set -- masked for years by a local stub that shadowed the package
        # (todo 395). Bodies stay OFF deliberately: POST/PUT payloads carry
        # login and registration credentials, which is the same data
        # send_default_pii=False above exists to keep out of a third party.
        max_request_body_size="never",
        profiles_sample_rate=config(
            "SENTRY_PROFILES_SAMPLE_RATE", default=0.1, cast=float
        ),
    )

# Celery configuration
# Use Redis (same REDIS_URL as cache by default)
CELERY_BROKER_URL = config(
    "CELERY_BROKER_URL", default=config("REDIS_URL", default="redis://127.0.0.1:6379/1")
)
CELERY_RESULT_BACKEND = config("CELERY_RESULT_BACKEND", default=CELERY_BROKER_URL)
CELERY_TASK_TIME_LIMIT = config("CELERY_TASK_TIME_LIMIT", default=120, cast=int)
CELERY_TASK_SOFT_TIME_LIMIT = config(
    "CELERY_TASK_SOFT_TIME_LIMIT", default=90, cast=int
)
CELERY_TASK_ALWAYS_EAGER = config("CELERY_TASK_ALWAYS_EAGER", default=False, cast=bool)
# The worker is co-located with uvicorn (bin/start.sh, todo 335) and boots in
# parallel with it; keep retrying the broker at startup instead of exiting
# (which would trip the start script's crash coupling and restart the
# container). Explicit because Celery 5.3+ warns when it is unset.
CELERY_BROKER_CONNECTION_RETRY_ON_STARTUP = True
# The forum tasks ack early (no acks_late — a redelivered email batch would
# double-send; the idempotent sync_blog_page_chunks is the deliberate exception),
# so every prefetched message dies with the worker. Reserve one per pool process
# instead of the default four so a redeploy can strand at most `concurrency`
# messages; drainingSeconds in .railway/railway.ts gives the warm shutdown time.
CELERY_WORKER_PREFETCH_MULTIPLIER = 1
# Periodic tasks (beat is embedded in the co-located worker: bin/start.sh
# starts `celery worker -B`). Crontabs are evaluated in CELERY_TIMEZONE —
# pinned to Django's TIME_ZONE (UTC) so "Monday 09:00" cannot drift if
# either default changes (todo 340). Overlap safety lives in the command
# (run lock + per-member marker), not here.
CELERY_TIMEZONE = TIME_ZONE
CELERY_BEAT_SCHEDULE = {
    "forum-weekly-digest": {
        "task": "apps.forum_host.tasks.send_forum_weekly_digest",
        "schedule": crontab(hour=9, minute=0, day_of_week="monday"),
    },
    # Todo 728: the digest respects quiet hours. A member whose quiet window
    # covered the 09:00 run was skipped and is still due; these hourly runs
    # look only at members with quiet hours on and send once the window has
    # ended. A window is shorter than a day, so the 24 hours after the main
    # run cover every member: Monday 09:30-23:30, then Tuesday 00:30-09:30.
    # On the half hour, so they never start with the 09:00 digest or the
    # 10:00 newsletter.
    "forum-weekly-digest-quiet-release-monday": {
        "task": "apps.forum_host.tasks.send_forum_weekly_digest",
        "schedule": crontab(hour="9-23", minute=30, day_of_week="monday"),
        "kwargs": {"quiet_only": True},
    },
    "forum-weekly-digest-quiet-release-tuesday": {
        "task": "apps.forum_host.tasks.send_forum_weekly_digest",
        "schedule": crontab(hour="0-9", minute=30, day_of_week="tuesday"),
        "kwargs": {"quiet_only": True},
    },
    # Todo 409: the blog newsletter, to confirmed subscribers only. An hour
    # after the forum digest so the two runs don't share the worker.
    "blog-weekly-newsletter": {
        "task": "apps.blog.tasks.send_blog_weekly_newsletter",
        "schedule": crontab(hour=10, minute=0, day_of_week="monday"),
    },
    # Todo 410: push CareTasks that fell due, so a reminder lands within 15
    # minutes of its time (the lookback is in garden_calendar/constants.py).
    "care-task-reminders": {
        "task": "apps.garden_calendar.tasks.send_due_care_task_reminders",
        "schedule": crontab(minute="*/15"),
    },
    # My Plants slice 2: apply the phone's queued actions that no flush picked
    # up. Keep */5 equal to OUTBOX_SWEEP_MINUTES (garden_calendar/constants.py).
    "my-plants-outbox-sweep": {
        "task": "apps.garden_calendar.tasks.sweep_my_plants_actions",
        "schedule": crontab(minute="*/5"),
    },
    # Todo 619: the delivery outbox. Re-drives forum email/browser-push and
    # account-mail deliveries whose enqueue was lost, whose transient failure
    # is due again, or whose worker died (apps/core/delivery.py).
    "delivery-reconcile": {
        "task": "apps.core.tasks.reconcile_deliveries",
        "schedule": crontab(minute="*/5"),
    },
    # Clear deleted public files from Cloudflare's cache (apps/core/media_cache.py).
    "media-cache-purge": {
        "task": "apps.core.tasks.purge_deleted_media",
        "schedule": crontab(),
    },
    # Scan-2 audit M2: fail scan jobs stuck past SCAN_JOB_STALE_MINUTES (10)
    # even when their owner never polls again, and send the failed push.
    "scan-stale-sweep": {
        "task": "apps.plant_identification.tasks.expire_stale_scan_jobs",
        "schedule": crontab(minute="*/2"),
    },
    # Keep-or-dismiss: erase finished scans undecided past 24 h as "expired".
    "scan-decision-sweep": {
        "task": "apps.plant_identification.tasks.expire_undecided_scan_jobs",
        "schedule": crontab(minute="*/15"),
    },
    # Todo 625: email click rows and provider events are kept 90 days.
    "email-feedback-prune": {
        "task": "apps.core.tasks.prune_email_feedback",
        "schedule": crontab(hour=3, minute=40),
    },
    # Plan B task 8: 90-day privacy retention, release of forum posts held
    # for a report, re-queue of stalled account deletions, and the orphaned
    # Firebase login prune (apps/users/retention.py).
    "privacy-retention-prune": {
        "task": "apps.users.tasks.privacy_retention_prune",
        "schedule": crontab(hour=3, minute=50),
    },
}

# Security settings - Apply to both development and production (Issue #014)
SECURE_BROWSER_XSS_FILTER = True  # Enable XSS filtering in IE/Edge (legacy browsers)
SECURE_CONTENT_TYPE_NOSNIFF = True  # Prevent MIME type sniffing
X_FRAME_OPTIONS = "DENY"  # Anti-clickjacking - prevent embedding in iframes

# Permissions-Policy (Issue #145 fix) - Restrict browser features to prevent abuse
# See: https://developer.mozilla.org/en-US/docs/Web/HTTP/Headers/Permissions-Policy
# Format: 'feature': [] (deny all) or ['self'] (allow same origin only)
PERMISSIONS_POLICY = {
    "accelerometer": [],  # Deny accelerometer access (not needed)
    "camera": ["self"],  # Camera only from same origin (plant photo uploads)
    "geolocation": [
        "self"
    ],  # Geolocation only from same origin (plant location tracking)
    "gyroscope": [],  # Deny gyroscope access (not needed)
    "magnetometer": [],  # Deny magnetometer access (not needed)
    "microphone": [],  # Deny microphone access (not needed)
    "payment": [],  # Deny payment API (no e-commerce)
    "usb": [],  # Deny USB access (not needed)
}
SECURE_REFERRER_POLICY = (
    "strict-origin-when-cross-origin"  # Privacy-preserving referrer policy
)

# Additional security headers
SECURE_HSTS_SECONDS = 31536000 if not DEBUG else 0
SECURE_HSTS_INCLUDE_SUBDOMAINS = not DEBUG
SECURE_HSTS_PRELOAD = not DEBUG
SECURE_SSL_REDIRECT = not DEBUG
# Behind a TLS-terminating proxy (Railway, Render, Heroku, etc.) the app receives
# plain HTTP with the original scheme in X-Forwarded-Proto. Trusting that header
# makes request.is_secure() correct — otherwise SECURE_SSL_REDIRECT above causes
# an infinite http->https redirect loop. Only enable this where a trusted proxy
# always sets the header; on a directly-reachable host a client could spoof it.
# Railway routes solely through its proxy, so set TRUST_PROXY_SSL_HEADER=True there.
if config("TRUST_PROXY_SSL_HEADER", default=False, cast=bool):
    SECURE_PROXY_SSL_HEADER = ("HTTP_X_FORWARDED_PROTO", "https")

# Railway's platform healthcheck probes the container over plain HTTP and does not
# set X-Forwarded-Proto, so with SECURE_SSL_REDIRECT the health endpoint would 301
# and the healthcheck (which requires a 200) would fail the deploy. Exempt only that
# one path from the HTTPS redirect; it exposes no sensitive data.
SECURE_REDIRECT_EXEMPT = [r"^api/v1/plant-identification/health/$"]

# Per-IP rate limiting behind a reverse proxy (todo 218). django-ratelimit's
# key="ip" keys on REMOTE_ADDR, which behind Railway's proxy is the *proxy*
# address — so the per-IP limit never accumulates per real client. apps.core
# .ratelimit.client_ip_key resolves the real client from X-Forwarded-For,
# trusting only the rightmost N hops set here. X-Forwarded-For is
# client-controllable on the left, so N MUST equal the number of proxies that
# actually append to XFF in the live environment (confirm against prod). Default
# 0 (no trusted proxy → REMOTE_ADDR) keeps local/dev/test correct; set to the
# confirmed hop count on Railway.
# max(0, ...): a negative count would index X-Forwarded-For from the left (the
# attacker-controllable end), so clamp to a safe floor.
RATELIMIT_TRUSTED_PROXY_COUNT = max(
    0, config("RATELIMIT_TRUSTED_PROXY_COUNT", default=0, cast=int)
)
# Alternative to the positional XFF count: a single trusted META key that already
# holds the real client IP. Railway/Envoy expose it as X-Envoy-External-Address →
# set RATELIMIT_CLIENT_IP_META_KEY=HTTP_X_ENVOY_EXTERNAL_ADDRESS. Takes precedence
# over the count when set. The proxy MUST set this header authoritatively (else a
# client could spoof it). Empty = use the XFF-count strategy.
# The Django setting is RATELIMIT_CLIENT_IP_HEADER (todo 718): CodeQL read the
# old setting name's `_KEY` as a secret and raised every log line that carried
# the resolved client IP. The environment variable keeps its old name, which
# is the one set on Railway (=HTTP_X_REAL_IP) and declared in railway.ts.
RATELIMIT_CLIENT_IP_HEADER = config("RATELIMIT_CLIENT_IP_META_KEY", default="")
# One-time diagnostic: log how each rate-limited request resolved its client IP
# (REMOTE_ADDR + candidate forwarding headers). Enable briefly on a new proxy to
# confirm its real shape, then set back to False. Default off.
RATELIMIT_LOG_RESOLUTION = config("RATELIMIT_LOG_RESOLUTION", default=False, cast=bool)
SESSION_COOKIE_SECURE = not DEBUG
CSRF_COOKIE_SECURE = not DEBUG
SESSION_COOKIE_HTTPONLY = True
# ✅ Secure - prevents XSS attacks from stealing CSRF tokens (JavaScript reads from meta tag instead)
CSRF_COOKIE_HTTPONLY = True
# SameSite policy - stricter in production if workflows allow.
# Prod serves the API same-site with the frontend (api.houseplant-md.com is a
# subdomain of the frontend's own registrable domain, houseplant-md.com), so
# SESSION_COOKIE_SAMESITE=Lax and CSRF_COOKIE_SAMESITE=Lax are set in the
# environment — Lax, not Strict, because the Google OAuth callback returns via
# a cross-site top-level GET redirect, which only Lax/None cookies survive.
# A genuinely cross-site deploy (frontend and API on different registrable
# domains) would need "None" instead, which the browser only honors alongside
# Secure=True (set above) — and is still refused as a third-party cookie by
# Safari ITP / Chrome incognito regardless (see docs/LEARNINGS.md, todo 296).
SESSION_COOKIE_SAMESITE = config(
    "SESSION_COOKIE_SAMESITE", default="Strict" if not DEBUG else "Lax"
)
CSRF_COOKIE_SAMESITE = config(
    "CSRF_COOKIE_SAMESITE", default="Lax"
)  # Lax handles standard POST flows; set None for cross-site SPA

# Content Security Policy using django-csp 4.0+ format (Issue #014)
# CSP provides defense-in-depth against XSS by restricting resource origins
# Report violations to /api/v1/security/csp-report/ for monitoring and refinement
if DEBUG:
    # More permissive in development for hot reload
    # REPORT_ONLY mode doesn't block resources, just logs violations
    CONTENT_SECURITY_POLICY_REPORT_ONLY = {
        "DIRECTIVES": {
            "base-uri": ("'self'",),
            "connect-src": ("'self'", "http://localhost:*", "ws://localhost:*"),
            "default-src": ("'self'",),
            "font-src": ("'self'", "data:", "https://fonts.gstatic.com"),
            "form-action": ("'self'",),
            "frame-ancestors": (
                "'none'",
            ),  # Anti-clickjacking (also enforced by X-Frame-Options)
            # The Wagtail editor's preview panel frames the React preview page.
            "frame-src": PREVIEW_FRAME_SRC,
            "img-src": ("'self'", "data:", "https:", "blob:"),
            "media-src": ("'self'",),
            "object-src": ("'none'",),  # Block Flash, Java applets, etc.
            "script-src": (
                "'self'",
                "'unsafe-inline'",
                "'unsafe-eval'",
                "http://localhost:*",
                "ws://localhost:*",
            ),
            "style-src": ("'self'", "'unsafe-inline'"),
            "worker-src": ("'self'", "blob:"),
        },
        "REPORT_URI": "/api/v1/security/csp-report/",  # Log violations for refinement
    }
else:
    # Strict CSP in production with nonces (Issue #145 fix)
    # Enforcing mode - blocks resources that violate policy
    CONTENT_SECURITY_POLICY = {
        "DIRECTIVES": {
            "base-uri": ("'self'",),
            "connect-src": (
                "'self'",
                "https://api.plant.id",  # Plant.id API
                "https://my-api.plantnet.org",  # PlantNet API
            ),
            "default-src": ("'self'",),
            "font-src": ("'self'", "data:", "https://fonts.gstatic.com"),
            "form-action": ("'self'",),
            "frame-ancestors": (
                "'none'",
            ),  # Anti-clickjacking (redundant with X-Frame-Options but defense-in-depth)
            # The Wagtail editor's preview panel frames the React preview page.
            "frame-src": PREVIEW_FRAME_SRC,
            "img-src": (
                "'self'",
                "data:",
                "https:",
                "blob:",
            ),  # Allow HTTPS images (plant photos from external sources)
            "media-src": ("'self'",),
            "object-src": ("'none'",),  # Block Flash, Java applets, etc.
            "script-src": ("'self'",),  # Will add nonces dynamically for inline scripts
            "style-src": ("'self'",),  # Will add nonces dynamically for inline styles
            "worker-src": ("'self'", "blob:"),
            "upgrade-insecure-requests": True,  # Force HTTPS for all resources
        },
        "INCLUDE_NONCE_IN": ["script-src", "style-src"],  # Allow inline with nonces
        "REPORT_URI": "/api/v1/security/csp-report/",  # Monitor violations in production
    }

# Debug toolbar settings
if DEBUG:
    INTERNAL_IPS = [
        "127.0.0.1",
        "localhost",
    ]

# File upload settings
FILE_UPLOAD_MAX_MEMORY_SIZE = 10485760  # 10MB
DATA_UPLOAD_MAX_MEMORY_SIZE = 10485760  # 10MB
DATA_UPLOAD_MAX_NUMBER_FIELDS = 1000

# Create logs directory if it doesn't exist
os.makedirs(BASE_DIR / "logs", exist_ok=True)

# Django Allauth Configuration
AUTHENTICATION_BACKENDS = [
    "django.contrib.auth.backends.ModelBackend",
    "allauth.account.auth_backends.AuthenticationBackend",
]

# Allauth settings (django-allauth 65.x+ API)
# Replaced ACCOUNT_AUTHENTICATION_METHOD with ACCOUNT_LOGIN_METHODS
ACCOUNT_LOGIN_METHODS = {
    "username",
    "email",
}  # Allow login with either username or email
# Replaced ACCOUNT_EMAIL_REQUIRED and ACCOUNT_USERNAME_REQUIRED with ACCOUNT_SIGNUP_FIELDS
ACCOUNT_SIGNUP_FIELDS = [
    "email*",
    "username*",
    "password1*",
    "password2*",
]  # * = required
ACCOUNT_EMAIL_VERIFICATION = "mandatory"  # Require email verification for new accounts
ACCOUNT_USER_MODEL_USERNAME_FIELD = "username"
ACCOUNT_USER_MODEL_EMAIL_FIELD = "email"
ACCOUNT_UNIQUE_EMAIL = True
ACCOUNT_SESSION_REMEMBER = True
ACCOUNT_LOGOUT_ON_GET = False  # Require POST for logout for security

# Social account settings
SOCIALACCOUNT_AUTO_SIGNUP = True
SOCIALACCOUNT_EMAIL_REQUIRED = True
SOCIALACCOUNT_QUERY_EMAIL = True
SOCIALACCOUNT_STORE_TOKENS = True  # Store OAuth tokens for API access

# OAuth Provider Configuration
SOCIALACCOUNT_PROVIDERS = {
    "google": {
        "SCOPE": [
            "profile",
            "email",
        ],
        "AUTH_PARAMS": {
            "access_type": "online",
        },
        "OAUTH_PKCE_ENABLED": True,
        "APP": {
            "client_id": config("GOOGLE_OAUTH2_CLIENT_ID", default=""),
            "secret": config("GOOGLE_OAUTH2_CLIENT_SECRET", default=""),
            "key": "",
        },
    },
}

# Custom adapter for JWT integration
SOCIALACCOUNT_ADAPTER = "apps.users.oauth_adapters.CustomSocialAccountAdapter"
ACCOUNT_ADAPTER = "apps.users.oauth_adapters.CustomAccountAdapter"

# Wagtail AI Configuration (Phase 1: Issue #157)
# Provides AI-powered content generation for blog posts and CMS content
# Cost-effective configuration using GPT-4o-mini (~$0.003/request)
# Expected usage: ~500 requests/month = $1.50/month (before 80% caching)
WAGTAIL_AI = {
    # v3.0 Provider Configuration (replaces BACKENDS)
    # https://github.com/wagtail/wagtail-ai/blob/main/docs/configuration.md
    "PROVIDERS": {
        "default": {
            "provider": "openai",  # LLM provider (openai, anthropic, etc.)
            "model": "gpt-4o-mini",  # Cost-effective model for text generation
            "api_key": config("OPENAI_API_KEY", default=""),
        },
    },
    # Legacy BACKENDS configuration (deprecated but kept for backward compatibility)
    # Will be removed when all code migrates to PROVIDERS
    "BACKENDS": {
        "default": {
            "CLASS": "wagtail_ai.ai.openai.OpenAIBackend",
            "CONFIG": {
                "MODEL_ID": "gpt-4o-mini",  # Cost-effective model for text generation
                "TOKEN_LIMIT": 16384,  # GPT-4o-mini supports up to 16K tokens
                "OPENAI_API_KEY": config("OPENAI_API_KEY", default=""),
            },
        },
    },
    # Custom prompts for plant-specific content (Wagtail AI 3.0)
    # These override the default prompts with plant care and gardening context
    "AGENT_SETTINGS": {
        "wai_basic_prompt": {
            # Title generation - Optimized for plant blog posts
            "page_title_prompt": (
                "Generate an SEO-optimized blog post title about plants, gardening, or plant care. "
                "Make it compelling, informative, and under 60 characters for optimal SEO. "
                "Focus on actionable benefits and specific plant topics. "
                "Context: {context}"
            ),
            # Meta description - Optimized for search engines and plant content
            "page_description_prompt": (
                "Write a compelling meta description (150-160 characters) for this plant care or "
                "gardening blog post. Focus on specific benefits, care tips, or plant characteristics "
                "that would attract readers. Include relevant keywords naturally. "
                "Make it actionable and engaging. "
                "Context: {context}"
            ),
        }
    },
}

# Additional Feature Flags
ENABLE_TREFLE_ENRICHMENT = config("ENABLE_TREFLE_ENRICHMENT", default=True, cast=bool)
ENABLE_AI_CONTENT_GENERATION = config(
    "ENABLE_AI_CONTENT_GENERATION", default=True, cast=bool
)
ENABLE_COMMUNITY_VOTING = config("ENABLE_COMMUNITY_VOTING", default=True, cast=bool)
ENABLE_DISEASE_DIAGNOSIS = config("ENABLE_DISEASE_DIAGNOSIS", default=True, cast=bool)

# Environment Validation and Warning System
logger = logging.getLogger(__name__)


def validate_environment():
    """
    Validate critical environment variables on startup (Issue #156).

    FAIL FAST in production if critical configurations are missing.
    This prevents runtime failures and provides clear setup guidance.

    Critical Validations:
    - PLANT_ID_API_KEY: Required for plant identification
    - REDIS_URL: Required for caching (connection tested)
    - API key format: Minimum 32 characters
    - ALLOWED_HOSTS: Production domains configured
    - CORS_ALLOWED_ORIGINS: Production origins configured
    """
    warnings = []
    critical_errors = []

    # ========================================
    # CRITICAL: Production-only requirements
    # ========================================
    if not DEBUG:
        # Required: ALLOWED_HOSTS
        if not ALLOWED_HOSTS or ALLOWED_HOSTS == ["localhost", "127.0.0.1"]:
            critical_errors.append(
                "ALLOWED_HOSTS must be configured for production domains"
            )

        # Required: CSRF_TRUSTED_ORIGINS
        if not config("CSRF_TRUSTED_ORIGINS", default=""):
            critical_errors.append("CSRF_TRUSTED_ORIGINS must be set in production")

        # Required: SITE_URL (todo 408) — the web app's origin. Every link in
        # our email (topics, unsubscribe, settings), the RSS feeds and the
        # sitemap are built on it, and its default names a domain we do not
        # own: unset, the service boots fine and ships wrong links.
        if not config("SITE_URL", default=""):
            critical_errors.append(
                "SITE_URL must be set in production to the web app's origin "
                "(e.g. https://houseplant-md.com)"
            )

        # Required: PLANT_ID_API_KEY (Issue #156)
        if not PLANT_ID_API_KEY:
            critical_errors.append(
                "PLANT_ID_API_KEY is required in production for plant identification. "
                "Get your API key from https://admin.kindwise.com/"
            )

        # Required: CORS_ALLOWED_ORIGINS (Issue #156)
        if not CORS_ALLOWED_ORIGINS or CORS_ALLOWED_ORIGINS == [
            "https://plantcommunity.com"
        ]:
            critical_errors.append(
                "CORS_ALLOWED_ORIGINS must be configured with actual production domains. "
                "Set CORS_ALLOWED_ORIGINS=https://yourdomain.com in environment."
            )

    # ========================================
    # R2_* credentials when object storage is enabled (todo 305)
    # ========================================
    # Checked in EVERY environment, not just `if not DEBUG:` above — the
    # STORAGES block that builds S3Storage's OPTIONS (this file, ~line 435)
    # has no DEBUG guard either, so USE_R2=True with blank vars would
    # otherwise construct S3Storage with empty credentials and boot clean,
    # failing later with an opaque low-level boto3 error far from the real
    # misconfiguration (e.g. a dev/scratch server with USE_R2 flipped on by
    # accident). Only production treats it as fatal; DEBUG surfaces it as a
    # visible warning instead, matching this function's usual warn-vs-error split.
    if USE_R2:
        missing_r2_vars = [
            r2_var for r2_var in R2_REQUIRED_VARS if not config(r2_var, default="")
        ]
        for r2_var in missing_r2_vars:
            message = (
                f"{r2_var} is required when USE_R2 is enabled. Also set it on "
                "the forum-prune-cron Railway service — it imports these same "
                "settings."
            )
            if not DEBUG:
                critical_errors.append(message)
            else:
                warnings.append(message)

        if not (CLOUDFLARE_ZONE_ID and CLOUDFLARE_CACHE_PURGE_TOKEN):
            # Not fatal: the site works, but deleted photos stay cached.
            warnings.append(
                "CLOUDFLARE_ZONE_ID and CLOUDFLARE_CACHE_PURGE_TOKEN are not set: "
                "deleted public files can stay in Cloudflare's cache for a year. "
                "Only the service that runs the Celery worker needs them."
            )

        # The media bucket is public (custom domain, permanent URLs). Scans
        # pointed at it would make users' plant photos public. Raises in every
        # environment (not warn-only in DEBUG): a dev box can hold real data too.
        scans_bucket = config("R2_SCANS_BUCKET_NAME", default="")
        if scans_bucket and scans_bucket == config("R2_BUCKET_NAME", default=""):
            raise ImproperlyConfigured(
                "R2_SCANS_BUCKET_NAME must not equal R2_BUCKET_NAME: the media "
                "bucket is public, so scan photos stored there would be public."
            )

    # ========================================
    # API Key Format Validation (Issue #156)
    # ========================================
    api_key_checks = [
        ("PLANT_ID_API_KEY", PLANT_ID_API_KEY, 32, "Plant.id API"),
        # PlantNet keys are ~26 chars (e.g. "2b10…"), so 32 wrongly rejects a
        # valid key. Keep a low floor that still catches obviously-truncated keys.
        ("PLANTNET_API_KEY", PLANTNET_API_KEY, 20, "PlantNet API (fallback provider)"),
    ]

    for key_name, key_value, min_length, description in api_key_checks:
        # Placeholder first: both placeholders are longer than their floor (41
        # and 44 chars vs 32 and 20), so a length check alone accepts them.
        if is_required_placeholder(key_value):
            critical_errors.append(
                f"{key_name} is still the unmodified .env.example placeholder. "
                f"Get a real key: {description}."
            )
        elif key_value and len(key_value) < min_length:
            critical_errors.append(
                f"{key_name} appears invalid (too short: {len(key_value)} chars, minimum {min_length}). "
                f"Check your {description} key configuration."
            )

    # ========================================
    # Optional-integration placeholders (todo 436)
    # ========================================
    # Every key here is read with a default, so unset leaves that integration
    # off and is never an error. The verbatim .env.example placeholder is: it
    # is truthy, so it switches the integration ON with a value published in a
    # PUBLIC repo (an OAuth client "secret", an API key every client then
    # authenticates with). Read through config() rather than the settings
    # above: OPENWEATHER_API_KEY is read by the weather service itself and the
    # OAuth pairs only inside SOCIALACCOUNT_PROVIDERS. Fatal in production, a
    # warning under DEBUG -- the same split as the R2 vars above. The values
    # these keys had in the template before todo 436 (`your-...`,
    # `path/to/...`) are refused the same way (todo 561): an environment built
    # from that older template still carries them.
    for key_name in OPTIONAL_INTEGRATION_KEYS:
        key_value = config(key_name, default="")
        if is_required_placeholder(key_value):
            message = (
                f"{key_name} is still the unmodified .env.example placeholder. "
                f"Set a real value, or unset it to leave that integration off."
            )
        elif is_legacy_placeholder(key_name, key_value):
            message = (
                f"{key_name} is still the old .env.example placeholder "
                f"(a your-.../path/to/... value). Set a real value, or unset it "
                f"to leave that integration off."
            )
        else:
            continue
        if not DEBUG:
            critical_errors.append(message)
        else:
            warnings.append(message)

    # ========================================
    # Redis Connection Test (Issue #156)
    # ========================================
    redis_url = config("REDIS_URL", default="")
    if not redis_url:
        if not DEBUG:
            critical_errors.append(
                "REDIS_URL is required in production for caching and session storage. "
                "Install Redis and set REDIS_URL=redis://localhost:6379/1"
            )
        else:
            warnings.append(
                "Redis not configured - caching will use in-memory fallback (not recommended)"
            )
    else:
        # Test Redis connection (Issue #156)
        try:
            from urllib.parse import urlsplit

            import redis

            r = redis.from_url(redis_url)
            r.ping()
            # Log the endpoint only — REDIS_URL carries the password in its
            # userinfo component, and this runs on every process start.
            # `.port` is None when the URL omits one (managed Redis often does),
            # so fall back rather than printing the literal string "None".
            _redis_parts = urlsplit(redis_url)
            _redis_port = _redis_parts.port or "default"
            logger.info(
                f"[ENV VALIDATION] ✅ Redis connection successful: {_redis_parts.hostname}"
                f":{_redis_port}{_redis_parts.path}"
            )
        except redis.ConnectionError as e:
            critical_errors.append(
                f"Redis connection failed: {e}. "
                f"Verify Redis is running: redis-cli ping"
            )
        except redis.TimeoutError as e:
            critical_errors.append(f"Redis connection timeout: {e}")
        except Exception as e:
            critical_errors.append(f"Redis error: {e}")

    # ========================================
    # Optional API Keys (warnings only)
    # ========================================
    optional_api_checks = [
        (
            "TREFLE_API_KEY",
            TREFLE_API_KEY,
            ENABLE_TREFLE_ENRICHMENT,
            "Plant data enrichment",
        ),
        (
            "PLANT_HEALTH_API_KEY",
            PLANT_HEALTH_API_KEY,
            ENABLE_DISEASE_DIAGNOSIS,
            "Disease diagnosis",
        ),
        (
            "OPENAI_API_KEY",
            OPENAI_API_KEY,
            ENABLE_AI_CONTENT_GENERATION,
            "AI content generation",
        ),
    ]

    for (
        key_name,
        key_value,
        feature_enabled,
        feature_description,
    ) in optional_api_checks:
        if feature_enabled and not key_value:
            warnings.append(f"{key_name} not set - {feature_description} will not work")

    # ========================================
    # OAuth Providers (warnings only)
    # ========================================
    google_configured = bool(
        config("GOOGLE_OAUTH2_CLIENT_ID", default="")
        and config("GOOGLE_OAUTH2_CLIENT_SECRET", default="")
    )
    if not google_configured:
        warnings.append(
            "No OAuth providers configured - users can only register with username/password"
        )

    # ========================================
    # Database Configuration
    # ========================================
    try:
        db_config = DATABASES["default"]
        if "sqlite" in db_config["ENGINE"]:
            message = (
                "SQLite database detected; DATABASE_URL must point to PostgreSQL "
                "when DEBUG=False."
            )
            if not DEBUG:
                critical_errors.append(message)
            else:
                warnings.append(message)
    except Exception:
        critical_errors.append("Database configuration is invalid")

    # ========================================
    # Blog preview client (todo 407)
    # ========================================
    preview_problem = validate_preview_client_url(HEADLESS_PREVIEW_CLIENT_URL)
    if preview_problem:
        warnings.append(preview_problem)

    # ========================================
    # One-click unsubscribe origin (todo 416)
    # ========================================
    # RFC 8058 one-click needs an https URI; a plain-http or path-carrying
    # value makes providers ignore the header. Warn, never block boot.
    if API_PUBLIC_URL and not re.match(r"^https://[^/]+/?$", API_PUBLIC_URL):
        warnings.append(
            f"API_PUBLIC_URL should be a bare https origin (got {API_PUBLIC_URL!r}); "
            f"one-click unsubscribe headers will be ignored by mail providers"
        )

    # ========================================
    # Email Configuration
    # ========================================
    if _EMAIL_BACKEND == "django.core.mail.backends.console.EmailBackend" and not DEBUG:
        warnings.append(
            "Email backend is console in production - emails will not be sent"
        )

    # ========================================
    # Security Headers
    # ========================================
    security_checks = [
        (
            not SECURE_SSL_REDIRECT and not DEBUG,
            "SECURE_SSL_REDIRECT should be True in production",
        ),
        (
            not SESSION_COOKIE_SECURE and not DEBUG,
            "SESSION_COOKIE_SECURE should be True in production",
        ),
        (
            not CSRF_COOKIE_SECURE and not DEBUG,
            "CSRF_COOKIE_SECURE should be True in production",
        ),
        (
            not CSRF_COOKIE_HTTPONLY,
            "CSRF_COOKIE_HTTPONLY should be True (prevents XSS token theft)",
        ),
    ]

    for condition, message in security_checks:
        if condition:
            warnings.append(message)

    # ========================================
    # Results - FAIL FAST in production
    # ========================================
    if critical_errors:
        error_message = (
            "\n" + "=" * 70 + "\n"
            "CRITICAL ENVIRONMENT CONFIGURATION ERRORS\n"
            "=" * 70 + "\n"
            "The following critical configuration issues must be fixed:\n\n"
        )
        for idx, error in enumerate(critical_errors, 1):
            error_message += f"{idx}. {error}\n"

        error_message += (
            "\n"
            "=" * 70 + "\n"
            "See: backend/.env.example for configuration template\n"
            "=" * 70 + "\n"
        )

        for error in critical_errors:
            logger.error(f"[ENV VALIDATION] {error}")

        # FAIL FAST in production (Issue #156)
        if not DEBUG:
            raise ImproperlyConfigured(error_message)
        else:
            # In development, just print errors but allow startup
            print(error_message)

    if warnings:
        logger.warning("[ENV VALIDATION] Configuration warnings detected:")
        for warning in warnings:
            logger.warning(f"[ENV VALIDATION]   - {warning}")

        if DEBUG:
            print("\n" + "=" * 60)
            print("🔧 CONFIGURATION WARNINGS")
            print("=" * 60)
            for warning in warnings:
                print(f"⚠️  {warning}")
            print("=" * 60 + "\n")

    # Success message
    if not warnings and not critical_errors:
        logger.info(
            "[ENV VALIDATION] ✅ All critical environment variables properly configured"
        )
        if DEBUG:
            print("✅ Environment configuration validated successfully")


# Run validation on settings load
validate_environment()

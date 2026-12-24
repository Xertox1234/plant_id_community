"""The Sentry integrations ``settings.py`` passes to ``sentry_sdk.init`` (todo 623).

A function, not a literal in the gated ``init()`` block, so a test can build
the same list without a DSN: the init only runs when ``SENTRY_DSN`` is set and
``DEBUG`` is off, which no test or CI run has.

``CeleryIntegration(monitor_beat_tasks=True)`` is the beat alert (owner
decision 2026-10-12: operational alerts go to Sentry). Sentry auto-enables the
Celery integration whenever Celery is installed, but with crons off. With them
on, the SDK patches ``celery.beat.Scheduler.apply_entry``, which the embedded
beat (``worker -B``, ``bin/start.sh``) runs in-process, so every
``CELERY_BEAT_SCHEDULE`` entry becomes a Sentry Cron Monitor named after its
schedule key:

- beat sends an ``in_progress`` check-in when it enqueues the task;
- the worker sends ``ok`` when the task succeeds, ``error`` when it fails or
  retries;
- Sentry raises a **missed** check-in when beat did not enqueue on schedule
  (worker or beat dead), and a **timeout** when the task did not finish within
  the monitor's max runtime (the queue is backed up, or the worker is wedged).

Only messages beat itself sent carry the monitor headers, so a weekly
recovery run (``schedule_weekly_recovery``) or a manual ``.delay()`` does not
check in. Every entry must be a ``crontab`` or a ``schedule`` of a minute or
more; ``apps/core/tests/test_notification_ops.py`` pins that.
"""


def sentry_integrations() -> list:
    from sentry_sdk.integrations.celery import CeleryIntegration
    from sentry_sdk.integrations.django import DjangoIntegration

    return [
        DjangoIntegration(),
        CeleryIntegration(monitor_beat_tasks=True),
    ]


# The operational alerts (todo 623) are ERROR logs. With ``attach_stacktrace``
# and local variables on, the logging integration would ship the frame
# locals of whoever logged them: a dispatch's ``payload``, a task's
# ``token`` kwarg, a bound broker exception whose text holds the broker URL.
# The alerts promise counts and class names only, so their events lose frame
# variables here. Every other event keeps them: this is narrow on purpose.
ALERT_LOGGERS = (
    "apps.core.notification_ops",
    "apps.core.delivery",
    "apps.events_host",
)
ALERT_MARKERS = (
    "[PUSH]",
    "[DELIVERY]",
    "[OUTCOME]",
    "[FCM]",
    "[EMAIL]",
    "[ACCOUNT DELETE]",
)
BROKER_MARKER = " (broker: %s)"
# An error captured as an exception has no logger or message to go by. One that
# passed through these modules has a member, an event's title or a phone token
# among its variables.
PRIVATE_MODULES = (
    "apps.core.media_cache",
    "apps.core.media_storage",
    "apps.events_host.notices",
    "apps.events_host.tasks",
    "apps.users.deletion",
)


def is_alert_event(event: dict) -> bool:
    logger_name = str(event.get("logger") or "")
    template = str((event.get("logentry") or {}).get("message") or "")
    return (
        logger_name.startswith(ALERT_LOGGERS)
        or template.startswith(ALERT_MARKERS)
        or template.endswith(BROKER_MARKER)
    )


def _frames(event: dict) -> list[dict]:
    return [
        frame
        for key in ("exception", "threads")
        for entry in (event.get(key) or {}).get("values") or []
        for frame in (entry.get("stacktrace") or {}).get("frames") or []
    ]


# Request headers that hold a credential the SDK does not know to strip
# (it only knows Authorization / Cookie and friends). X-Forum-Unlock carries
# a member's password-forum unlock tokens.
SECRET_REQUEST_HEADERS = frozenset({"x-forum-unlock"})


def _strip_secret_headers(event) -> None:
    headers = (event.get("request") or {}).get("headers")
    if isinstance(headers, dict):
        for name in [h for h in headers if str(h).lower() in SECRET_REQUEST_HEADERS]:
            headers[name] = "[Filtered]"


def before_send(event, hint):
    """Filter credential headers from every event, and drop frame variables
    from the operational alerts and from errors out of ``PRIVATE_MODULES``."""
    _strip_secret_headers(event)
    frames = _frames(event)
    if is_alert_event(event) or any(
        frame.get("module") in PRIVATE_MODULES for frame in frames
    ):
        for frame in frames:
            frame.pop("vars", None)
    return event

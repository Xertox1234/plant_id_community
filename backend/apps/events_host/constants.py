"""Host-level configuration for the mounted wagtail_events API and the event
notices."""

from datetime import timedelta

# The package leaves throttling to the host. Writes are counted per member and
# the calendar download, which anyone may fetch, per client address. Routes
# under one name share its budget. Override via settings.EVENT_RATELIMITS.
DEFAULT_EVENT_RATELIMITS = {
    "create": "30/h",
    "edit": "60/h",
    # Apart from "edit": each one may email everyone attending.
    "restore": "10/h",
    "cover": "20/h",
    "attendance": "60/m",
    "report": "10/h",
    "calendar": "60/m",
}


def event_url_template(site_url: str) -> str:
    """WAGTAILEVENTS_EVENT_URL_TEMPLATE for the web app at ``site_url``."""
    return f"{site_url.rstrip('/')}/events/{{slug}}"


# An urgent notice about a date this close is sent through quiet hours.
URGENT_WINDOW = timedelta(hours=24)

# One device's own retries, after the rest of its member's got the notice. The
# delay doubles with each.
DEVICE_RETRY_DELAY = 30
DEVICE_MAX_RETRIES = 3

# The first post of an event with no description.
THREAD_BLANK_BODY = "Ask questions and make plans for this event here."
# One text for every reason, so it does not tell that a hidden forum exists.
THREAD_FORUM_REFUSED = "You can't post in that forum. Pick another."
# Other topics there already have the event's slug, and every variant tried.
THREAD_NO_SLUG = "The thread couldn't be started in that forum. Pick another forum."
# Why a new event has no thread, beside the events package's own refusals.
THREAD_ERRORS = {
    "rate_limited": "You've started too many forum threads. Try again later.",
    "failed": "The forum thread couldn't be started. Try again later.",
    # The only thing the forum refuses a description for is its size.
    "too_long": "This description is too long for a forum post.",
}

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

# An event's forum thread. The forum's limit on a topic slug: slugify can make a
# title longer ("Ⅷ" becomes "viii").
THREAD_SLUG_MAX_LENGTH = 255
THREAD_BLANK_BODY = "Ask questions and make plans for this event here."
# One text for every reason, so it does not tell that a hidden forum exists.
THREAD_FORUM_REFUSED = "You can't post in that forum. Pick another."

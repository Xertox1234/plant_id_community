"""Host-level configuration for the mounted wagtail_events API."""

# The package leaves throttling to the host. Writes are counted per member and
# the calendar download, which anyone may fetch, per client address. Routes
# under one name share its budget. Override via settings.EVENT_RATELIMITS.
DEFAULT_EVENT_RATELIMITS = {
    "create": "30/h",
    "edit": "60/h",
    "cover": "20/h",
    "attendance": "60/m",
    "report": "10/h",
    "calendar": "60/m",
}


def event_url_template(site_url: str) -> str:
    """WAGTAILEVENTS_EVENT_URL_TEMPLATE for the web app at ``site_url``."""
    return f"{site_url.rstrip('/')}/events/{{slug}}"

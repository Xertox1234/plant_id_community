# wagtail-events

A reusable, Wagtail-native events section. It imports nothing from its host or
from `wagtail_forum`, so it runs in a Wagtail site with no forum.

So far it has the data model, the country and region lists, the write services,
the read API and the settings below. The write endpoints and admin follow.

Write through `wagtail_events.services`, never through the models. When a write
affects upcoming dates it sends one `wagtail_events.signals.event_changed`,
inside its transaction: a receiver that raises undoes the write.

## Requirements

- Python >= 3.11
- Django >= 4.2
- Wagtail >= 8.1.1
- For the API extra: `djangorestframework>=3.14`

## Installation

```bash
pip install wagtail-events          # core
pip install wagtail-events[api]     # + Django REST framework
```

Add `"wagtail_events"` to `INSTALLED_APPS`.

## API

Read-only so far. Include `wagtail_events.api.urls` under your API prefix:
`events/`, `events/options/`, `events/<slug>/` and
`events/<slug>/dates/<uuid>/attendees/` (signed-in members). The views have no
throttles; add them where you mount them.

## Settings

Each is read as `WAGTAILEVENTS_<NAME>`. A callable is given as a dotted path.

| Name | Default | Meaning |
|------|---------|---------|
| `CAN_CREATE` | `None` | `(user) -> bool`; `None` = any signed-in member |
| `HIDDEN_USER_IDS` | `None` | `(viewer) -> set[int]` of users to hide from that viewer; asked for signed-in viewers only |
| `MEMBER_CARD` | `None` | `(user, request) -> dict`; `user` is `None` for a deleted account. `None` = `{"username", "display_name", "avatar_url": None}` |
| `CREATE_DAILY_LIMIT` | `10` | Daily limit on creating events |
| `EVENT_URL_TEMPLATE` | `""` | An event's public URL, with `{slug}` |
| `IMAGE_COLLECTION_NAME` | `"Event covers"` | Wagtail collection for cover images |
| `IMAGE_ALLOWED_EXTENSIONS` | jpg, jpeg, png, gif, webp | Accepted upload extensions |
| `IMAGE_ALLOWED_MIME_TYPES` | the matching `image/*` types | Accepted upload MIME types |
| `IMAGE_MAX_SIZE_BYTES` | 10 MB | Largest upload |
| `IMAGE_MAX_PIXELS` | 100,000,000 | Decompression-bomb threshold |
| `IMAGE_MAX_WIDTH` / `IMAGE_MAX_HEIGHT` | 5000 | Largest dimensions |

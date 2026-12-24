"""What the write services take from a host, and the errors they raise."""

from dataclasses import dataclass
from datetime import datetime

from .models import EventCategory
from .recurrence import RepeatRule


class EventError(Exception):
    """A write the caller can explain to the member: ``code`` says what is
    wrong and ``field`` names the input to correct, if there is one."""

    def __init__(self, code: str, field: str | None = None) -> None:
        super().__init__(code if field is None else f"{code}: {field}")
        self.code = code
        self.field = field


class DailyLimitReached(EventError):
    def __init__(self) -> None:
        super().__init__("daily_limit")


@dataclass(frozen=True, kw_only=True)
class EventData:
    """What a host may edit. The cover image is not here: it has its own
    upload."""

    title: str
    category: EventCategory
    timezone: str
    start: datetime  # naive local wall times in ``timezone``
    end: datetime
    rule: RepeatRule | None = None
    description: str = ""
    venue_name: str = ""
    address: str = ""
    city: str = ""
    region: str = ""
    country: str = ""
    online_url: str = ""
    external_url: str = ""
    all_day: bool = False

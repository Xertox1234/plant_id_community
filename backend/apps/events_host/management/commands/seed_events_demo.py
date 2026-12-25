"""Seed a local member with the made-up events of the approved mockups.

Local development only: refuses to run unless ``settings.DEBUG`` is true. The
dates count from today. One event gets a forum thread, in the first forum its
host may post in. Nobody is told of any event: what is cancelled or moved here is
so before anyone can have replied, and ``--reset`` deletes the events instead of
cancelling them. The thread is an ordinary new topic to those who watch its forum.
"""

from datetime import date, datetime, time, timedelta
from pathlib import Path
from zoneinfo import ZoneInfo

from apps.events_host.threads import forum_to_post_in, start_thread
from django.conf import settings
from django.contrib.auth import get_user_model
from django.core.files.uploadedfile import SimpleUploadedFile
from django.core.management import call_command
from django.core.management.base import BaseCommand, CommandError
from django.db import transaction
from django.http import HttpRequest
from django.utils import timezone
from rest_framework.exceptions import ValidationError
from rest_framework.request import Request
from wagtail_events.covers import delete_unused_cover
from wagtail_events.images import replace_cover
from wagtail_events.inputs import DailyLimitReached, EventData
from wagtail_events.models import Event, EventCategory
from wagtail_events.recurrence import RepeatRule
from wagtail_events.services import cancel_date, cancel_event, create_event, update_date
from wagtail_forum.models import Forum, Topic

ZONE = "America/Edmonton"
SATURDAY = 5
# The photos the blog's and the forum's demo content already use.
APPS_DIR = Path(__file__).resolve().parents[3]
BLOG_PHOTOS = APPS_DIR / "blog" / "seed_assets"
FORUM_PHOTOS = APPS_DIR / "forum_host" / "seed_assets"


class Command(BaseCommand):
    help = "Seed six made-up events hosted by a local member (DEBUG only)."

    def add_arguments(self, parser):
        parser.add_argument("--email", required=True, help="the member who hosts them")
        parser.add_argument(
            "--reset",
            action="store_true",
            help=(
                "first delete every event that member hosts, and its forum thread, "
                "without notice"
            ),
        )
        parser.add_argument(
            "--premium",
            action="store_true",
            help="also make that member premium, which publishing an event needs",
        )

    def handle(self, *args, **options):
        if not settings.DEBUG:
            raise CommandError("seed_events_demo only runs with DEBUG=True.")
        email = options["email"].strip()
        if not email:
            raise CommandError("--email is blank. Name the member who hosts them.")
        accounts = get_user_model().objects.filter(email__iexact=email)
        if len(accounts) > 1:
            raise CommandError(
                f"{len(accounts)} accounts have the email {email}. Nothing was changed."
            )
        host = accounts.first()
        if host is None:
            raise CommandError(f"No account with email {email}. Sign up first.")

        try:
            with transaction.atomic():
                if options["premium"]:
                    host.is_premium = True
                    host.save(update_fields=["is_premium"])
                if options["reset"]:
                    self._delete_events(host)
                market = self._seed(host)
        except DailyLimitReached as error:
            raise CommandError(
                "That member has reached the daily limit of new events. "
                "Run again with --reset to replace the ones they host."
            ) from error
        self.stdout.write(self.style.SUCCESS(f"Seeded 6 events for {host.username}."))
        # Outside the transaction, as ``start_thread`` asks.
        self._start_thread(market)

    def _start_thread(self, event: Event) -> None:
        forums = Forum.objects.filter(forum_type=Forum.FORUM)
        if not forums.exists():
            call_command("seed_default_forum", stdout=self.stdout)
        request = Request(HttpRequest())
        request.user = event.host
        for forum in forums.order_by("position", "pk"):
            try:
                board = forum_to_post_in(request, forum.slug)
            except ValidationError:
                continue
            topic = start_thread(event, board, request).topic
            if topic.live:
                self.stdout.write(f"Started its thread in {board.name}: {event.title}.")
            else:
                self.stdout.write(
                    self.style.WARNING(
                        f"The thread in {board.name} waits for a moderator: "
                        f"{event.title}."
                    )
                )
            return
        self.stdout.write(
            self.style.WARNING("No thread: that member may not post in any forum.")
        )

    def _delete_events(self, host) -> None:
        # Deleting an event leaves its topic, so a second run would add another.
        for topic in Topic.objects.filter(event_thread__event__host=host):
            topic.delete()
        for event in Event.objects.filter(host=host):
            cover = event.cover
            event.delete()
            if cover is not None:
                delete_unused_cover(cover)

    def _seed(self, host) -> Event:
        today = timezone.now().astimezone(ZoneInfo(ZONE)).date()
        # Never today, so that every date of the market is still to start.
        saturday = today + timedelta(days=(SATURDAY - today.weekday()) % 7 or 7)

        sale = _event(
            host,
            title="Holiday sale: 30% off all houseplants",
            category="store-promo",
            start=datetime.combine(today - timedelta(days=6), time.min),
            end=datetime.combine(today + timedelta(days=11), time.min),
            all_day=True,
            description=(
                "Every houseplant in the shop is 30% off, including the big ones by "
                "the window.\n\nPots and soil are not part of the sale."
            ),
            venue_name="Fern & Fable",
            address="412 Larch Avenue",
            city="Edmonton",
            external_url="https://example.com/fern-and-fable",
        )
        market = _event(
            host,
            title="Riverside Farmers Market",
            category="farmers-market",
            **_hours(saturday, 9, 15),
            rule=RepeatRule(1, (SATURDAY,), saturday + timedelta(weeks=17)),
            description=(
                "Thirty local growers and makers, every Saturday. Expect cut greens, "
                "seedlings, and two tables of houseplants near the back door.\n\n"
                "Free parking behind the hall. Dogs on leads are welcome."
            ),
            venue_name="Riverside Community Hall",
            address="1180 Cottonwood Lane",
            city="Calgary",
        )
        _event(
            host,
            title="Cutting swap",
            category="other",
            **_hours(saturday, 13, 15),
            description=(
                "Bring rooted cuttings, go home with someone else’s. No money changes "
                "hands.\n\nLabel your cuttings if you know what they are."
            ),
            venue_name="Millwood Library, Room 2",
            address="88 Millwood Road",
            city="Calgary",
        )
        talk = _event(
            host,
            title="Winter light for houseplants: live Q&A",
            category="other",
            # Another zone than the rest: an online event shows in the viewer's.
            timezone="America/Toronto",
            **_hours(today + timedelta(days=4), 21, 22),
            description=(
                "An hour on where to put your plants when the sun barely clears the "
                "roofline. Bring a photo of your window."
            ),
            online_url="https://example.com/live/winter-light",
        )
        aroids = _event(
            host,
            title="Rare aroid market",
            category="market",
            **_hours(saturday + timedelta(weeks=2), 10, 14),
            description=(
                "Twelve private sellers with monstera, philodendron and anthurium. "
                "Cash and card.\n\nPlease keep plants wrapped until you are inside."
            ),
            venue_name="Station Hall",
            address="20 Station Street",
            city="Red Deer",
        )
        orchids = _event(
            host,
            title="Orchid repotting day",
            category="store-promo",
            **_hours(saturday + timedelta(weeks=3, days=1), 11, 16),
            description=(
                "Bring one orchid and we will repot it with you. Bark mix is free "
                "that day."
            ),
            venue_name="Fern & Fable",
            address="412 Larch Avenue",
            city="Edmonton",
        )

        first, second, _third, fourth = market.dates.order_by("starts_at")[:4]
        _change(first, host, note="Indoors today")
        _change(second, host, note="Hall closed that day")
        cancel_date(second, actor=host)
        _change(fourth, host, start_time=time(10))
        cancel_event(aroids, actor=host)

        # Last: a rollback past the daily limit would leave the files behind.
        for event, photo in (
            (sale, FORUM_PHOTOS / "post-pothos-years.webp"),
            (market, BLOG_PHOTOS / "cover-jungle.webp"),
            (talk, FORUM_PHOTOS / "post-fiddle-leaf.webp"),
            (aroids, FORUM_PHOTOS / "post-monstera-albo.webp"),
            (orchids, FORUM_PHOTOS / "post-orchid-bloom.webp"),
        ):
            upload = SimpleUploadedFile(photo.name, photo.read_bytes(), "image/webp")
            replace_cover(event, upload, host)
        return market


def _event(host, *, category: str, **values) -> Event:
    place = {} if "online_url" in values else {"region": "AB", "country": "CA"}
    data = EventData(
        category=EventCategory.objects.get(slug=category),
        **{"timezone": ZONE, **place, **values},
    )
    event, _ = create_event(host, data)
    return event


def _hours(day: date, start: int, end: int) -> dict[str, datetime]:
    return {
        "start": datetime.combine(day, time(start)),
        "end": datetime.combine(day, time(end)),
    }


def _change(row, host, *, start_time: time | None = None, note: str | None = None):
    update_date(row, start_time=start_time, end_time=None, note=note, actor=host)

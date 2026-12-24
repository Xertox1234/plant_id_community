/** One event at its own address, readable signed out. `?date=` picks the date. */
import { Link, useLocation, useOutletContext, useParams } from 'react-router-dom';
import { ArrowLeft } from 'lucide-react';
import PageMeta from '../../components/PageMeta';
import EventBody from '../../components/events/EventBody';
import EventNotice from '../../components/events/EventNotice';
import { SkeletonBlock, SkeletonStatus } from '../../components/forum/ForumSkeleton';
import Button from '../../components/ui/Button';
import ButtonLink from '../../components/ui/ButtonLink';
import { useShownEvent } from '../../hooks/useShownEvent';
import { eventErrorText } from '../../utils/eventErrors';
import type { EventsOutletContext, OpenedFromList } from '../../types/events';

function EventSkeleton() {
  return (
    <SkeletonStatus label="Loading event">
      <div className="grid gap-x-10 gap-y-7 lg:grid-cols-[minmax(0,1fr)_360px]">
        <div>
          <SkeletonBlock rounded="lg" className="aspect-video w-full" />
          <SkeletonBlock className="mt-7 h-9 w-3/4" />
          <SkeletonBlock className="mt-4 h-4 w-1/2" />
        </div>
        <div className="flex flex-col gap-3.5">
          {[0, 1].map((i) => (
            <div key={i} className="flex items-center gap-3.5">
              <SkeletonBlock rounded="sm" className="h-12 w-12 flex-none" />
              <div className="flex-1">
                <SkeletonBlock className="h-4 w-3/5" />
                <SkeletonBlock className="mt-2 h-3.5 w-2/5" />
              </div>
            </div>
          ))}
          <SkeletonBlock rounded="md" className="h-32 w-full" />
        </div>
      </div>
    </SkeletonStatus>
  );
}

export default function EventPage() {
  const { slug = '' } = useParams();
  const from = useLocation().state as OpenedFromList | null;
  // Null when there is no list under the page.
  const list = useOutletContext<EventsOutletContext | null>();
  const { event, gone, error, date, showDate, setEvent, reload, retry, retrying } =
    useShownEvent(slug);
  const toList = `/events${from?.list ?? ''}`;

  let title = 'Event';
  let body;
  if (event) {
    title = event.title;
    body = (
      <EventBody
        key={event.slug}
        event={event}
        dateUuid={date}
        onDateChange={showDate}
        onEventChange={setEvent}
        onRowChange={list?.patchRow}
        onReload={reload}
        layout="page"
      />
    );
  } else if (gone) {
    title = 'This event isn’t available';
    body = (
      <EventNotice title={title} text="It may have been removed, or the link may be wrong.">
        <ButtonLink to={toList} variant="outline" className="min-h-11">
          See all events
        </ButtonLink>
      </EventNotice>
    );
  } else if (error) {
    body = (
      <EventNotice title="This event didn’t load" text={eventErrorText(error)}>
        <Button
          variant="outline"
          className="min-h-11"
          onClick={() => void retry()}
          loading={retrying}
        >
          Try again
        </Button>
      </EventNotice>
    );
  } else {
    body = <EventSkeleton />;
  }

  return (
    <div className="mx-auto max-w-5xl px-4 py-6 sm:px-6">
      <PageMeta
        title={`${title} · Houseplant MD`}
        description={event?.description.replace(/\s+/g, ' ').slice(0, 160) || undefined}
      />
      <Link
        to={toList}
        className="-ml-3 mb-3 inline-flex min-h-11 items-center gap-2 rounded-pill px-3 text-body font-medium text-ink-2 hover:bg-surface-2 hover:text-ink focus:outline-none focus-visible:ring-2 focus-visible:ring-secondary active:opacity-80"
      >
        <ArrowLeft className="h-4 w-4" aria-hidden="true" />
        Events
      </Link>
      {body}
    </div>
  );
}

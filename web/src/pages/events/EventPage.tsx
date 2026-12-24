/** One event at its own address, readable signed out. `?date=` picks the date. */
import { useState, type ReactNode } from 'react';
import { Link, useLocation, useParams, useSearchParams } from 'react-router-dom';
import { ArrowLeft } from 'lucide-react';
import PageMeta from '../../components/PageMeta';
import EventBody from '../../components/events/EventBody';
import { SkeletonBlock, SkeletonStatus } from '../../components/forum/ForumSkeleton';
import Button from '../../components/ui/Button';
import ButtonLink from '../../components/ui/ButtonLink';
import { useEvent } from '../../hooks/useEvents';
import { eventErrorText } from '../../utils/eventErrors';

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

function Notice({ title, text, children }: { title: string; text: string; children: ReactNode }) {
  return (
    <div className="flex flex-col items-center rounded-lg border border-dashed border-line-2 px-6 py-12 text-center">
      <h1 className="gt-h2 text-balance text-ink">{title}</h1>
      <p className="mt-2 max-w-sm text-balance text-body-lg text-ink-2">{text}</p>
      <div className="mt-5">{children}</div>
    </div>
  );
}

export default function EventPage() {
  const { slug = '' } = useParams();
  const { state } = useLocation();
  const [params, setParams] = useSearchParams();
  const { event, gone, error, reload, setEvent } = useEvent(slug, params.get('date'));
  const [retrying, setRetrying] = useState(false);

  const showDate = (uuid: string) => {
    setParams(
      (prev) => {
        const next = new URLSearchParams(prev);
        next.set('date', uuid);
        return next;
      },
      { replace: true, state }
    );
  };
  const retry = async () => {
    setRetrying(true);
    await reload();
    setRetrying(false);
  };

  let title = 'Event';
  let body;
  if (event) {
    title = event.title;
    body = (
      <EventBody
        key={event.slug}
        event={event}
        dateUuid={params.get('date')}
        onDateChange={showDate}
        onEventChange={setEvent}
        onReload={reload}
        layout="page"
      />
    );
  } else if (gone) {
    title = 'This event isn’t available';
    body = (
      <Notice title={title} text="It may have been removed, or the link may be wrong.">
        <ButtonLink to="/events" variant="outline" className="min-h-11">
          See all events
        </ButtonLink>
      </Notice>
    );
  } else if (error) {
    body = (
      <Notice title="This event didn’t load" text={eventErrorText(error)}>
        <Button
          variant="outline"
          className="min-h-11"
          onClick={() => void retry()}
          loading={retrying}
        >
          Try again
        </Button>
      </Notice>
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
        to="/events"
        className="-ml-3 mb-3 inline-flex min-h-11 items-center gap-2 rounded-pill px-3 text-body font-medium text-ink-2 hover:bg-surface-2 hover:text-ink focus:outline-none focus-visible:ring-2 focus-visible:ring-secondary active:opacity-80"
      >
        <ArrowLeft className="h-4 w-4" aria-hidden="true" />
        Events
      </Link>
      {body}
    </div>
  );
}

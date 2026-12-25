/** Publishing an event, for the members who may. The photo follows once it is live. */
import { useEffect, useRef, useState } from 'react';
import { Link, useLocation } from 'react-router-dom';
import { ArrowLeft } from 'lucide-react';
import PageMeta from '../../components/PageMeta';
import EventForm from '../../components/events/EventForm';
import EventFormSkeleton from '../../components/events/EventFormSkeleton';
import EventNotice from '../../components/events/EventNotice';
import Button from '../../components/ui/Button';
import ButtonLink from '../../components/ui/ButtonLink';
import { useAuth } from '../../contexts/AuthContext';
import { useEventOptions } from '../../hooks/useEvents';
import { eventsService } from '../../services/eventsService';
import { coverUploads, type CoverChange } from '../../utils/eventCover';
import { browserZone } from '../../utils/eventDates';
import { publishErrorText } from '../../utils/eventErrors';
import { emptyForm } from '../../utils/eventForm';
import { draftKey } from '../../utils/forumDrafts';
import type { EventInput, JustPublished, OpenedFromList } from '../../types/events';

export default function CreateEventPage() {
  const from = useLocation().state as OpenedFromList | null;
  const toList = `/events${from?.list ?? ''}`;
  const { options, loading, reload } = useEventOptions();
  const [initial] = useState(() => emptyForm(new Date(), browserZone() ?? ''));
  const { user } = useAuth();

  const [retrying, setRetrying] = useState(false);
  const retry = async () => {
    setRetrying(true);
    await reload();
    setRetrying(false);
  };
  // The Try again button goes with the notice it was in.
  const headingRef = useRef<HTMLHeadingElement>(null);
  const failed = !loading && !options;
  const failedRef = useRef(false);
  useEffect(() => {
    if (failedRef.current && !failed) headingRef.current?.focus();
    failedRef.current = failed;
  }, [failed]);

  const publish = async (
    body: EventInput,
    photo: CoverChange | null,
    key: string,
    forum?: string
  ) => {
    const sendPhoto = coverUploads.sender();
    const { slug, thread_error } = await eventsService.create(body, key, forum);
    // Not waited for: the event's own page shows how it goes, and can try again.
    if (photo) void sendPhoto(slug, photo);
    const published: JustPublished = { published: true };
    if (thread_error && forum) published.thread = { error: thread_error, forum };
    return { to: `/events/${encodeURIComponent(slug)}`, state: { ...from, ...published } };
  };

  let body;
  if (failed) {
    body = (
      <EventNotice title="The form didn’t load" text="Check your connection and try again.">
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
  } else if (options && !options.can_create) {
    body = (
      <EventNotice
        title="Hosting events comes with a premium account"
        text="You can still browse events and say which ones you’re attending."
      >
        <ButtonLink to={toList} variant="outline" className="min-h-11">
          See all events
        </ButtonLink>
      </EventNotice>
    );
  } else {
    body = (
      <>
        <h1
          ref={headingRef}
          tabIndex={-1}
          className="gt-h1 text-ink focus:outline-none md:text-hero"
        >
          Create event
        </h1>
        {options ? (
          <EventForm
            key={user?.id}
            initial={initial}
            draftKey={user ? draftKey('event', String(user.id)) : undefined}
            options={options}
            submitLabel="Publish event"
            busyLabel="Publishing…"
            note="It goes live right away. You can edit or cancel it later."
            onSubmit={publish}
            errorText={publishErrorText}
          />
        ) : (
          <EventFormSkeleton />
        )}
      </>
    );
  }

  return (
    <div className="mx-auto max-w-5xl px-4 py-6 sm:px-6">
      <PageMeta title="Create event · Houseplant MD" />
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

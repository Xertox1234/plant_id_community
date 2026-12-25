/** Changing an event, for its host and for staff. It opens from the event and goes back to it. */
import { useEffect, useRef, useState } from 'react';
import { Link, Navigate, useLocation, useParams } from 'react-router-dom';
import { ArrowLeft } from 'lucide-react';
import PageMeta from '../../components/PageMeta';
import EventForm from '../../components/events/EventForm';
import EventFormSkeleton from '../../components/events/EventFormSkeleton';
import EventNotice from '../../components/events/EventNotice';
import Button from '../../components/ui/Button';
import ButtonLink from '../../components/ui/ButtonLink';
import { useAuth } from '../../contexts/AuthContext';
import { useEvent, useEventOptions } from '../../hooks/useEvents';
import { EventRequestError, eventsService } from '../../services/eventsService';
import { coverUploads, type CoverChange } from '../../utils/eventCover';
import { eventErrorText, isUnconfirmed, saveErrorText } from '../../utils/eventErrors';
import {
  changedBody,
  fromEvent,
  isSchedule,
  lockOf,
  toBody,
  type ScheduleLock,
} from '../../utils/eventForm';
import type {
  EventDetail,
  EventInput,
  EventOptions,
  JustEdited,
  OpenedFromList,
} from '../../types/events';

const TOLD = 'anyone attending is told.';

function intro(event: EventDetail, lock: ScheduleLock | null): string {
  if (lock === 'over') return 'This event is over. Your changes show on its page.';
  if (lock === 'cancelled') {
    return 'This event is cancelled. Your changes show on its page, and it stays cancelled.';
  }
  return event.repeat
    ? `Changes apply to all upcoming dates. If the time or place changes, ${TOLD}`
    : `If the time or place changes, ${TOLD}`;
}

interface EditFormProps {
  /** As it was loaded: what the host changes is told apart from this. */
  event: EventDetail;
  options: EventOptions;
}

function EditForm({ event, options }: EditFormProps) {
  const { search, state: from } = useLocation();
  const [initial] = useState(() => fromEvent(event));
  const [lock, setLock] = useState(() => lockOf(event));
  // Sent by a save that got no answer. The event may have these by now, so they
  // go again even if the host has since put them back as they were.
  const unansweredRef = useRef<Partial<EventInput>>({});

  const save = async (body: EventInput, photo: CoverChange | null) => {
    const sendPhoto = coverUploads.sender();
    const again = (Object.keys(unansweredRef.current) as (keyof EventInput)[]).map((name) => [
      name,
      body[name],
    ]);
    const changes: Partial<EventInput> = {
      ...(Object.fromEntries(again) as Partial<EventInput>),
      ...changedBody(toBody(initial), body),
    };
    let { slug } = event;
    const some = Object.keys(changes).length > 0;
    if (some) {
      try {
        ({ slug } = await eventsService.update(slug, changes));
      } catch (error) {
        if (isUnconfirmed(error)) unansweredRef.current = changes;
        // The form takes its dates back, so they are not to be sent again.
        else if (error instanceof EventRequestError && /^event_/.test(error.code ?? '')) {
          unansweredRef.current = Object.fromEntries(
            Object.entries(unansweredRef.current).filter(([name]) => !isSchedule(name))
          );
        }
        throw error;
      }
    }
    // After the details, and not waited for: the event's own page shows how it
    // goes, and can try again.
    if (photo) void sendPhoto(slug, photo);
    const edited: JustEdited['edited'] = some ? 'saved' : photo ? 'photo' : 'nothing';
    return {
      to: `/events/${encodeURIComponent(slug)}${search}`,
      state: { ...(from as OpenedFromList | null), edited },
    };
  };

  return (
    <>
      <p className="mt-2 max-w-[68ch] text-body-lg text-ink-2">{intro(event, lock)}</p>
      <EventForm
        initial={initial}
        event={event}
        onLock={setLock}
        options={options}
        submitLabel="Save changes"
        busyLabel="Saving…"
        onSubmit={save}
        errorText={saveErrorText}
      />
    </>
  );
}

export default function EditEventPage() {
  const { slug = '' } = useParams();
  const { search, state } = useLocation();
  const from = state as OpenedFromList | null;
  const { user } = useAuth();
  const { event, gone, error, reload } = useEvent(slug);
  const { options, loading: optionsLoading, reload: reloadOptions } = useEventOptions();
  const toEvent = `/events/${encodeURIComponent(slug)}${search}`;

  const [retrying, setRetrying] = useState(false);
  const retry = async () => {
    setRetrying(true);
    await Promise.all([event ? null : reload(), options ? null : reloadOptions()]);
    setRetrying(false);
  };
  // The Try again button goes with the notice it was in.
  const headingRef = useRef<HTMLHeadingElement>(null);
  const failed = !gone && (!!(error && !event) || (!optionsLoading && !options));
  const failedRef = useRef(false);
  useEffect(() => {
    if (failedRef.current && !failed) headingRef.current?.focus();
    failedRef.current = failed;
  }, [failed]);

  if (event && !event.can_edit) return <Navigate to={toEvent} state={from} replace />;

  let body;
  if (gone) {
    body = (
      <EventNotice
        title="This event isn’t available"
        text="It may have been removed, or the link may be wrong."
      >
        <ButtonLink to={`/events${from?.list ?? ''}`} variant="outline" className="min-h-11">
          See all events
        </ButtonLink>
      </EventNotice>
    );
  } else if (failed) {
    body = (
      <EventNotice
        title="The form didn’t load"
        text={error ? eventErrorText(error) : 'Check your connection and try again.'}
      >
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
    body = (
      <>
        <h1
          ref={headingRef}
          tabIndex={-1}
          className="gt-h1 text-ink focus:outline-none md:text-hero"
        >
          Edit event
        </h1>
        {event && options ? (
          <EditForm key={user?.id} event={event} options={options} />
        ) : (
          <EventFormSkeleton />
        )}
      </>
    );
  }

  return (
    <div className="mx-auto max-w-5xl px-4 py-6 sm:px-6">
      <PageMeta title="Edit event · Houseplant MD" />
      {!gone && (
        <Link
          to={toEvent}
          state={from}
          className="-ml-3 mb-3 inline-flex min-h-11 items-center gap-2 rounded-pill px-3 text-body font-medium text-ink-2 hover:bg-surface-2 hover:text-ink focus:outline-none focus-visible:ring-2 focus-visible:ring-secondary active:opacity-80"
        >
          <ArrowLeft className="h-4 w-4" aria-hidden="true" />
          Back to event
        </Link>
      )}
      {body}
    </div>
  );
}

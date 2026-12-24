/**
 * An event opened beside the list, at the same address as its page. The header
 * stays in reach whatever state the event is in; only what is under it scrolls.
 */
import { useEffect, useRef } from 'react';
import { Link, useLocation } from 'react-router-dom';
import { ChevronDown, ChevronsRight, ChevronUp, ExternalLink } from 'lucide-react';
import PageMeta from '../../components/PageMeta';
import EventBody from '../../components/events/EventBody';
import EventNotice from '../../components/events/EventNotice';
import { SkeletonBlock, SkeletonStatus } from '../../components/forum/ForumSkeleton';
import Button from '../../components/ui/Button';
import { useAnnounce } from '../../contexts/AnnouncerContext';
import { useBodyScrollLock } from '../../hooks/useBodyScrollLock';
import { useModalFocus } from '../../hooks/useModalFocus';
import { useShownEvent } from '../../hooks/useShownEvent';
import { dayText } from '../../utils/eventDates';
import { eventErrorText } from '../../utils/eventErrors';
import type { DateCard, EventDateRow } from '../../types/events';

const CONTROL =
  'inline-flex h-11 items-center justify-center rounded-pill text-ink-2 hover:bg-surface-3 hover:text-ink focus:outline-none focus-visible:ring-2 focus-visible:ring-secondary active:opacity-80';
const ICON = `${CONTROL} w-11 aria-disabled:cursor-default aria-disabled:opacity-35 aria-disabled:hover:bg-transparent`;

interface EventPanelProps {
  slug: string;
  /** The rows on either side in the list; absent at its ends. */
  previous: DateCard | undefined;
  next: DateCard | undefined;
  onStep: (row: DateCard) => void;
  onClose: () => void;
  onRowChange: (uuid: string, partial: Partial<EventDateRow>) => void;
  /** The API refused a write: the event is not as the list has it. */
  onListStale: () => Promise<void>;
}

function PanelSkeleton() {
  return (
    <SkeletonStatus label="Loading event">
      <SkeletonBlock rounded="md" className="aspect-video w-full" />
      <SkeletonBlock className="mt-6 h-8 w-3/4" />
      <SkeletonBlock className="mt-3 h-4 w-1/2" />
      {[0, 1].map((i) => (
        <div key={i} className="mt-5 flex items-center gap-3.5">
          <SkeletonBlock rounded="sm" className="h-12 w-12 flex-none" />
          <div className="flex-1">
            <SkeletonBlock className="h-4 w-3/5" />
            <SkeletonBlock className="mt-2 h-3.5 w-2/5" />
          </div>
        </div>
      ))}
      <SkeletonBlock rounded="md" className="mt-5 h-32 w-full" />
    </SkeletonStatus>
  );
}

export default function EventPanel({
  slug,
  previous,
  next,
  onStep,
  onClose,
  onRowChange,
  onListStale,
}: EventPanelProps) {
  const { pathname, search } = useLocation();
  const announce = useAnnounce();
  const { event, gone, error, date, showDate, setEvent, reload, retry, retrying } =
    useShownEvent(slug);
  const dialogRef = useRef<HTMLDivElement>(null);
  const scrollRef = useRef<HTMLDivElement>(null);

  // The list puts focus back on closing. useModalFocus would do it as well, and
  // scroll a card that is half out of sight, unless there is nothing to go back to.
  useEffect(() => {
    if (document.activeElement instanceof HTMLElement) document.activeElement.blur();
  }, []);
  // Escape belongs to a dialog open over the panel, such as the report's.
  useModalFocus(true, dialogRef, () => {
    const dialogs = [...document.querySelectorAll('[aria-modal="true"]')];
    if (dialogs.every((dialog) => dialog === dialogRef.current)) onClose();
  });
  useBodyScrollLock(true);

  // What had focus can go with the event it belonged to.
  useEffect(() => {
    if (document.activeElement === document.body) dialogRef.current?.focus({ preventScroll: true });
  }, [event, gone, error]);

  const step = (row: DateCard | undefined) => {
    if (!row) return;
    if (scrollRef.current) scrollRef.current.scrollTop = 0;
    // Focus stays on the button, so nothing else says what is shown now.
    announce(`${row.event.title}, ${dayText(row, row.event, 'long')}`);
    onStep(row);
  };

  let title = 'Loading event';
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
        onRowChange={onRowChange}
        onReload={async () => {
          await reload();
          await onListStale();
        }}
        layout="panel"
      />
    );
  } else if (gone) {
    title = 'This event isn’t available';
    body = <EventNotice headingLevel={2} title={title} text="It may have been removed." />;
  } else if (error) {
    title = 'This event didn’t load';
    body = (
      <EventNotice headingLevel={2} title={title} text={eventErrorText(error)}>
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
    body = <PanelSkeleton />;
  }

  return (
    <div className="fixed inset-0 z-50">
      <PageMeta
        title={`${event || gone ? title : 'Event'} · Houseplant MD`}
        description={event?.description.replace(/\s+/g, ' ').slice(0, 160) || undefined}
      />
      <div
        data-testid="event-panel-dim"
        aria-hidden="true"
        className="event-panel-dim absolute inset-0 bg-abyss/55"
        onClick={onClose}
      />
      <div
        ref={dialogRef}
        role="dialog"
        aria-modal="true"
        aria-labelledby={event ? 'event-title' : undefined}
        aria-label={event ? undefined : title}
        tabIndex={-1}
        className="event-panel absolute inset-y-0 right-0 flex w-full max-w-[500px] flex-col bg-surface-2 shadow-3 focus:outline-none"
      >
        <div className="flex flex-none items-center gap-1 border-b border-line px-3 py-1.5">
          <button
            type="button"
            data-autofocus
            onClick={onClose}
            aria-label="Close"
            className={ICON}
          >
            <ChevronsRight className="h-5 w-5" aria-hidden="true" />
          </button>
          {/* The same address without the state that opens it here. */}
          <Link
            to={pathname + search}
            replace
            className={`${CONTROL} gap-2 px-3 text-body font-medium`}
          >
            Open full page
            <ExternalLink className="h-3.5 w-3.5" aria-hidden="true" />
          </Link>
          {/* Not `disabled` at the ends, which would drop the focus of a reader stepping. */}
          <button
            type="button"
            onClick={() => step(previous)}
            aria-label="Previous event"
            aria-disabled={!previous || undefined}
            className={`${ICON} ml-auto`}
          >
            <ChevronUp className="h-5 w-5" aria-hidden="true" />
          </button>
          <button
            type="button"
            onClick={() => step(next)}
            aria-label="Next event"
            aria-disabled={!next || undefined}
            className={ICON}
          >
            <ChevronDown className="h-5 w-5" aria-hidden="true" />
          </button>
        </div>
        <div ref={scrollRef} className="min-h-0 flex-1 overflow-y-auto overscroll-contain">
          {event ? body : <div className="p-5">{body}</div>}
        </div>
      </div>
    </div>
  );
}

import type { MouseEvent } from 'react';
import { Link } from 'react-router-dom';
import { CalendarX2, Check, MapPin, Video } from 'lucide-react';
import Card from '../ui/Card';
import { EVENT_COVER_BOX } from '../ui/dimensions';
import EventCover from './EventCover';
import { cardTime } from '../../utils/eventDates';
import { specimenAvatar } from '../../utils/forumAvatars';
import type { DateCard } from '../../types/events';

// The icon carries the colour: red or green text on its own tint is too faint in dark mode.
const BADGE = 'inline-flex items-center gap-1 rounded-pill px-2.5 py-1 text-meta font-semibold';

interface EventCardProps {
  row: DateCard;
  now: Date;
  /** The viewer hosts this event. */
  hosting?: boolean;
  /** Takes a plain click in place of the link; a new-tab click stays the browser's. */
  onOpen?: () => void;
}

/** One date in the list: a link to its event's page, opened at that date. */
export default function EventCard({ row, now, hosting = false, onOpen }: EventCardProps) {
  const { event, cancelled, note } = row;
  const city = [event.city, event.region].filter(Boolean).join(', ');
  const place = [city, event.venue_name].filter(Boolean).join(' · ');
  const PlaceIcon = event.is_online ? Video : MapPin;

  const onClick = (e: MouseEvent<HTMLAnchorElement>) => {
    if (!onOpen || e.button !== 0 || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return;
    e.preventDefault();
    onOpen();
  };

  return (
    <Card interactive className="@container shadow-1">
      <Link
        id={`event-date-${row.uuid}`}
        to={`/events/${encodeURIComponent(event.slug)}?date=${encodeURIComponent(row.uuid)}`}
        onClick={onClick}
        className="grid grid-cols-[minmax(0,1fr)_auto] gap-4 p-3.5 active:opacity-80 sm:p-4"
      >
        <div className="min-w-0">
          <p className="text-body-sm font-medium text-ink-2">
            {cardTime(row, event, now)}
            {note && !cancelled && <span className="text-tertiary"> · {note}</span>}
          </p>
          <h3
            className={`gt-h3 mt-1 text-balance [overflow-wrap:anywhere] ${
              cancelled ? 'text-ink-3 line-through decoration-1' : 'text-ink'
            }`}
          >
            {event.title}
          </h3>
          <p className="mt-2 flex items-center gap-1.5 text-body-sm text-ink-2">
            <PlaceIcon className="h-4 w-4 flex-none text-ink-3" aria-hidden="true" />
            <span className="truncate">{event.is_online ? 'Online' : place}</span>
          </p>
          <p className="mt-1.5 flex items-center gap-1.5 text-body-sm text-ink-3">
            <img
              src={event.host.avatar_url ?? specimenAvatar(event.host.username)}
              alt=""
              loading="lazy"
              className="h-4 w-4 flex-none rounded-full border border-line-2 object-cover"
            />
            <span className="truncate">{event.host.username}</span>
          </p>
          <div className="mt-3 flex flex-wrap items-center gap-2 text-body-sm text-ink-2">
            {cancelled ? (
              <>
                <span className={`${BADGE} bg-error/12 text-ink`}>
                  <CalendarX2 className="h-3.5 w-3.5 text-error" aria-hidden="true" />
                  Cancelled
                </span>
                {note && <span className="[overflow-wrap:anywhere]">{note}</span>}
              </>
            ) : (
              <>
                {row.my_reply === 'attending' && (
                  <span className={`${BADGE} bg-ok/12 text-ink`}>
                    <Check className="h-3.5 w-3.5 text-ok" aria-hidden="true" />
                    Attending
                  </span>
                )}
                {hosting && <span className={`${BADGE} bg-surface-3 text-ink-2`}>Hosting</span>}
                <span>{row.attending_count} attending</span>
              </>
            )}
          </div>
        </div>
        <EventCover
          event={event}
          className={`rounded-sm ${EVENT_COVER_BOX} ${cancelled ? 'opacity-45 saturate-50' : ''}`}
        />
      </Link>
    </Card>
  );
}

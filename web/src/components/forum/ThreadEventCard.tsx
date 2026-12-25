/** The event a forum thread was started for, with the viewer's reply to its next date. */
import { useEffect, useRef, useState, type ReactNode, type Ref } from 'react';
import { Link, useLocation, useNavigate } from 'react-router-dom';
import {
  CalendarDays,
  CalendarX2,
  ChevronRight,
  Clock,
  MapPin,
  Repeat,
  Video,
  type LucideIcon,
} from 'lucide-react';
import Card from '../ui/Card';
import EventCover from '../events/EventCover';
import ReplyButtons from '../events/ReplyButtons';
import { useAnnounce } from '../../contexts/AnnouncerContext';
import { useEventReplies } from '../../hooks/useEventReplies';
import { dayText, timeWithZone } from '../../utils/eventDates';
import type { EventDateRow, Reply, ThreadEvent, ThreadEventDetails } from '../../types/events';

interface ThreadEventCardProps {
  event: ThreadEvent;
  signedIn: boolean;
  onDateChange: (uuid: string, partial: Partial<EventDateRow>) => void;
  /** Reads the event again, once a reply shows that it has changed. */
  onReload: () => Promise<void>;
}

function Fact({
  Icon,
  strong,
  children,
}: {
  Icon: LucideIcon;
  strong?: boolean;
  children: ReactNode;
}) {
  return (
    <p
      className={`flex items-start gap-2 text-body ${strong ? 'font-semibold text-ink' : 'text-ink-2'}`}
    >
      <Icon className="mt-0.5 h-4 w-4 flex-none text-secondary" aria-hidden="true" />
      <span className="min-w-0 [overflow-wrap:anywhere]">{children}</span>
    </p>
  );
}

/** Why there is no date to reply to; null while there is one. */
function closedState({ status, ended, next_date }: ThreadEventDetails) {
  if (status === 'cancelled') {
    return { Icon: CalendarX2, tone: 'text-error', text: 'This event is cancelled' };
  }
  // Also one refused as cancelled whose new read failed: its buttons are the way
  // to try again.
  if (next_date) return null;
  return ended
    ? { Icon: Clock, tone: 'text-ink-3', text: 'This event is over' }
    : { Icon: CalendarX2, tone: 'text-ink-3', text: 'No dates are on right now' };
}

interface EventDetailsProps extends Omit<ThreadEventCardProps, 'event'> {
  event: ThreadEventDetails;
  closedRef: Ref<HTMLParagraphElement>;
}

function EventDetails({ event, signedIn, onDateChange, onReload, closedRef }: EventDetailsProps) {
  const navigate = useNavigate();
  const { pathname, search, hash } = useLocation();
  const { next_date: next, last_date: last } = event;
  const replies = useEventReplies({
    event,
    shown: next?.uuid,
    onDateChange,
    onReload: async () => {
      await onReload();
      return null;
    },
  });

  const reply = (pressed: Reply) => {
    if (!signedIn) void navigate('/login', { state: { from: { pathname, search, hash } } });
    else if (next) void replies.send(next, pressed);
  };

  const closed = closedState(event);
  const { failure } = replies;
  // The card has moved on to another date by the time a refused one is gone.
  const failureText =
    failure && failure.date !== null && failure.date !== next?.uuid
      ? `${failure.day}: ${failure.text}`
      : failure?.text;
  const place = [event.venue_name, event.city, event.region].filter(Boolean).join(', ');
  const count = next && `${next.attending_count} attending`;

  return (
    <Card className="@container mb-8 overflow-hidden shadow-1">
      <article
        aria-label={`Event: ${event.title}`}
        className="grid @2xl:grid-cols-[264px_minmax(0,1fr)]"
      >
        <EventCover
          event={event}
          iconClassName="h-12 w-12"
          className={`w-full ${event.cover_url ? 'aspect-video' : 'h-24'} @2xl:aspect-auto @2xl:h-full @2xl:min-h-[220px] ${
            closed ? 'opacity-45 saturate-50' : ''
          }`}
        />
        <div className="flex min-w-0 flex-col gap-4 p-4 sm:p-5">
          <div>
            <h2 className="gt-h2 text-balance text-ink [overflow-wrap:anywhere]">{event.title}</h2>
            <div className="mt-2.5 flex flex-col gap-1.5">
              {!closed && next && (
                <Fact Icon={CalendarDays} strong>
                  {dayText(next, event, 'short')}, {timeWithZone(next, event)}
                </Fact>
              )}
              {event.is_online ? (
                <Fact Icon={Video}>Online</Fact>
              ) : (
                place && <Fact Icon={MapPin}>{place}</Fact>
              )}
              {!closed && event.repeat_text && <Fact Icon={Repeat}>{event.repeat_text}</Fact>}
            </div>
          </div>
          {closed ? (
            <div>
              <p
                ref={closedRef}
                tabIndex={-1}
                className="flex items-center gap-2 text-lead font-semibold text-ink focus:outline-none"
              >
                <closed.Icon className={`h-5 w-5 flex-none ${closed.tone}`} aria-hidden="true" />
                {closed.text}
              </p>
              {event.status === 'live' && event.ended && last && (
                <p className="mt-1 text-body text-ink-2">
                  {event.repeat_text ? 'The last date was' : 'It was on'}{' '}
                  {dayText(last, event, 'short')}.
                </p>
              )}
            </div>
          ) : (
            <div>
              <ReplyButtons
                reply={next ? replies.withReply(next).my_reply : null}
                signedIn={signedIn}
                onReply={reply}
              />
              {failureText && (
                <p className="mt-2.5 text-body font-medium text-ink">{failureText}</p>
              )}
            </div>
          )}
          <div className="flex flex-wrap items-center justify-between gap-x-4 gap-y-1">
            <span className="text-body text-ink-2">
              {!closed && (signedIn ? count : `${count}. Log in to reply.`)}
            </span>
            <Link
              to={`/events/${encodeURIComponent(event.slug)}`}
              className="-mr-2 inline-flex min-h-11 items-center gap-1 rounded-pill px-2 text-body font-semibold text-ink underline decoration-line-2 underline-offset-3 focus:outline-none focus-visible:ring-2 focus-visible:ring-secondary active:opacity-80"
            >
              View event
              <ChevronRight className="h-4 w-4" aria-hidden="true" />
            </Link>
          </div>
        </div>
      </article>
    </Card>
  );
}

export default function ThreadEventCard({ event, onReload, ...rest }: ThreadEventCardProps) {
  const announce = useAnnounce();
  const closedRef = useRef<HTMLParagraphElement>(null);
  const next = event.status === 'removed' ? null : event.next_date;
  const closed = event.status === 'removed' || closedState(event) !== null;
  const nextText =
    event.status !== 'removed' && next
      ? `Next date: ${dayText(next, event, 'long')}, ${timeWithZone(next, event)}`
      : '';

  // The refused date whose new read has just come back, for one look at what it
  // brought. Anything that changes the card later is not the reader's doing.
  const [reread, setReread] = useState<{ refused: string | undefined } | null>(null);
  const seenRef = useRef(reread);
  useEffect(() => {
    if (seenRef.current === reread) return;
    seenRef.current = reread;
    if (closed) {
      // The pressed button is gone: what stands there now has the news.
      if (document.activeElement === document.body) {
        closedRef.current?.focus({ preventScroll: true });
      }
    } else if (next?.uuid !== reread?.refused) {
      // The focus stays on a button that now means another day.
      announce(nextText);
    }
  }, [reread, closed, next?.uuid, nextText, announce]);

  if (event.status === 'removed') {
    return (
      <Card className="mb-8 flex items-center gap-3 p-4">
        <CalendarX2 className="h-5 w-5 flex-none text-ink-3" aria-hidden="true" />
        <p ref={closedRef} tabIndex={-1} className="text-body text-ink-2 focus:outline-none">
          The event this thread was about was removed.
        </p>
      </Card>
    );
  }
  return (
    <EventDetails
      {...rest}
      event={event}
      closedRef={closedRef}
      onReload={async () => {
        await onReload();
        setReread({ refused: next?.uuid });
      }}
    />
  );
}

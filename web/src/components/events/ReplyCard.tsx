import { useId, useState, type ReactNode, type Ref } from 'react';
import { CalendarX2, Check, X } from 'lucide-react';
import Button from '../ui/Button';
import Card from '../ui/Card';
import { MemberFace } from './MemberName';
import { dayText } from '../../utils/eventDates';
import type { EventDateRow, EventDetail, MemberCard, Reply } from '../../types/events';

const REPLIES = [
  ['attending', 'Attending', Check],
  ['not_attending', 'Not attending', X],
] as const;
const TITLES = { attending: 'You’re attending', not_attending: 'You’re not attending' };

interface ReplyCardProps {
  event: EventDetail;
  /** The date shown, with the reply now being sent. */
  row: EventDateRow;
  over: boolean;
  signedIn: boolean;
  /** A few of those attending, for their faces. */
  faces: MemberCard[];
  /** Everyone attending, opened from the count; absent when listed elsewhere. */
  people?: ReactNode;
  failure: string;
  onReply: (reply: Reply) => void;
  /** The heading that stands in for the buttons once a date takes no replies. */
  closedRef: Ref<HTMLParagraphElement>;
  /** Asks about putting the date back on, if the viewer may. */
  onRestore?: () => void;
}

/** The viewer's reply to one date, or why it takes none. */
export default function ReplyCard({
  event,
  row,
  over,
  signedIn,
  faces,
  people,
  failure,
  onReply,
  closedRef,
  onRestore,
}: ReplyCardProps) {
  const [open, setOpen] = useState(false);
  const peopleId = useId();
  const eventOff = event.status === 'cancelled';
  const next = event.next_date?.uuid === row.uuid ? null : event.next_date;
  const nextText = next && `The next one is on ${dayText(next, event, 'long')}.`;

  if (eventOff || row.cancelled) {
    return (
      <div className="rounded-md border border-error/35 bg-error/8 p-4">
        <p
          ref={closedRef}
          tabIndex={-1}
          className="flex items-center gap-2 text-lead font-semibold text-ink focus:outline-none"
        >
          <CalendarX2 className="h-5 w-5 flex-none text-error" aria-hidden="true" />
          {eventOff ? 'This event is cancelled' : 'This date is cancelled'}
        </p>
        <div className="mt-1 text-body text-ink-2 [overflow-wrap:anywhere]">
          {row.cancelled && row.note && <p>{row.note}</p>}
          {eventOff ? (
            <>
              <p>Everyone who was attending has been told.</p>
              {event.can_edit && <p>You can still edit the page, for example to say why.</p>}
            </>
          ) : (
            nextText && <p>{nextText}</p>
          )}
        </div>
        {onRestore && (
          <Button
            size="sm"
            variant="outline"
            className="mt-3 min-h-11 sm:min-h-9 active:opacity-80"
            onClick={onRestore}
          >
            Put it back on
          </Button>
        )}
      </div>
    );
  }

  const count = `${row.attending_count} attending`;
  const countWithFaces = (
    <>
      {faces.length > 0 && (
        <span className="flex -space-x-1.5">
          {faces.map((member, i) => (
            <MemberFace key={`${i}-${member.username}`} member={member} />
          ))}
        </span>
      )}
      {count}
    </>
  );

  return (
    <Card className="p-4 shadow-1">
      <div className="flex min-h-11 flex-wrap items-center justify-between gap-x-3 sm:min-h-9">
        {over ? (
          <p
            ref={closedRef}
            tabIndex={-1}
            className="text-lead font-semibold text-ink focus:outline-none"
          >
            {next ? 'This date is over' : 'This event is over'}
          </p>
        ) : (
          <p className="text-lead font-semibold text-ink" aria-live="polite">
            {row.my_reply ? TITLES[row.my_reply] : 'Will you be there?'}
          </p>
        )}
        {people ? (
          <button
            type="button"
            aria-expanded={open}
            aria-controls={open ? peopleId : undefined}
            onClick={() => setOpen(!open)}
            className="flex min-h-11 items-center gap-2 rounded-pill text-body font-medium text-ink-2 underline decoration-line-2 underline-offset-3 hover:text-ink focus:outline-none focus-visible:ring-2 focus-visible:ring-secondary active:opacity-80 sm:min-h-9"
          >
            {countWithFaces}
          </button>
        ) : (
          <span className="flex items-center gap-2 text-body font-medium text-ink-2">
            {countWithFaces}
          </span>
        )}
      </div>
      {over && nextText && <p className="mt-1 text-body text-ink-2">{nextText}</p>}
      {!over && (
        <div className="mt-3 grid grid-cols-2 gap-2">
          {REPLIES.map(([value, label, Icon]) => {
            const mine = row.my_reply === value;
            const look = !mine
              ? ''
              : value === 'attending'
                ? 'border-ok! bg-ok/15'
                : 'border-ink-3! bg-surface-3';
            return (
              <Button
                key={value}
                aria-pressed={signedIn ? mine : undefined}
                variant={value === 'attending' && !row.my_reply ? 'primary' : 'outline'}
                className={`min-h-11 px-2! text-body-lg! active:opacity-80 ${look}`}
                onClick={() => onReply(value)}
              >
                {mine && (
                  <Icon
                    aria-hidden="true"
                    className={`mr-1.5 h-4 w-4 flex-none ${value === 'attending' ? 'text-ok' : ''}`}
                  />
                )}
                {label}
              </Button>
            );
          })}
        </div>
      )}
      {!over && failure && <p className="mt-2.5 text-body font-medium text-ink">{failure}</p>}
      {!over && !signedIn && (
        <p className="mt-2.5 text-body-sm text-ink-2">Log in to reply and see who’s attending.</p>
      )}
      {people && open && (
        <div id={peopleId} className="mt-4 border-t border-line pt-3">
          {people}
        </div>
      )}
    </Card>
  );
}

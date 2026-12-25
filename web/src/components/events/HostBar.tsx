/**
 * What whoever may change an event sees above it: that it is theirs to run, and
 * the ways to edit it or the date shown, to cancel either, and to put a cancelled
 * event back on.
 */
import { useRef, useState, type Ref } from 'react';
import { useLocation, useNavigate } from 'react-router-dom';
import { CalendarX2, Pencil } from 'lucide-react';
import ChoiceDialog, { type Choice } from './ChoiceDialog';
import EditDateDialog from './EditDateDialog';
import { cancelHint, othersText } from './hostActionText';
import Button from '../ui/Button';
import ButtonLink from '../ui/ButtonLink';
import type { EventAnswer, EventChange } from '../../hooks/useEvents';
import type { HostActions } from '../../hooks/useHostActions';
import { dayName, dayText } from '../../utils/eventDates';
import { patchDate } from '../../utils/eventRows';
import type { DateInput, EventDateRow, EventDetail, EventsOutletContext } from '../../types/events';

interface HostBarProps {
  event: EventDetail;
  /** The date shown. */
  row: EventDateRow | null;
  /** It has ended, so nothing about it can change. */
  over: boolean;
  /** Not staff looking after someone else's event. */
  isHost: boolean;
  /** The query of the event's address, to come back to the same date. */
  query: string;
  list?: EventsOutletContext | null;
  onEventChange: (change: EventChange) => void;
  onReload: () => Promise<EventAnswer>;
  host: HostActions;
  newsRef: Ref<HTMLParagraphElement>;
}

export default function HostBar({
  event,
  row,
  over,
  isHost,
  query,
  list,
  onEventChange,
  onReload,
  host,
  newsRef,
}: HostBarProps) {
  const navigate = useNavigate();
  const { state } = useLocation();
  const [choosing, setChoosing] = useState<'edit' | 'cancel' | null>(null);
  /** The date being edited, whichever the page shows by then. */
  const [editing, setEditing] = useState<{ row: EventDateRow; unanswered?: DateInput } | null>(
    null
  );
  const { say, refresh } = host;

  const { slug } = event;
  const editPath = `/events/${encodeURIComponent(slug)}/edit${query}`;
  const off = event.status === 'cancelled';
  const look = {
    size: 'sm',
    variant: 'secondary',
    className: 'min-h-11 sm:min-h-9 active:opacity-80',
  } as const;
  const edit = (
    <>
      <Pencil className="mr-1.5 h-4 w-4" aria-hidden="true" />
      Edit
    </>
  );

  /** Per date, what was sent and may have been saved although nothing said so. */
  const unansweredRef = useRef(new Map<string, DateInput>());
  const close = async (row: EventDateRow, unanswered?: DateInput) => {
    setEditing(null);
    if (!unanswered) return;
    unansweredRef.current.set(row.uuid, unanswered);
    // With an answer the page shows which it was. Without, it goes again next time.
    const known = (await refresh(row.uuid)) !== null;
    if (known && unansweredRef.current.get(row.uuid) === unanswered) {
      unansweredRef.current.delete(row.uuid);
    }
  };

  const gone = async () => {
    const uuid = editing?.row.uuid;
    setEditing(null);
    const now = await onReload();
    // With the event gone too, the page says so.
    if (now === 'gone') return;
    if (now) list?.removeRows(slug, uuid);
    say('That date was taken off, so nothing was saved.');
  };

  const timed = !off && !row?.cancelled && !event.all_day;
  const options: Choice<'date' | 'event'>[] = row
    ? [
        {
          value: 'date',
          label: `Only ${dayName(row.local_date, 'short')}`,
          hint: timed ? 'Its time, or a short note' : 'A short note',
        },
        off
          ? { value: 'event', label: 'The whole event', hint: 'Its details and photo' }
          : {
              value: 'event',
              label: 'All upcoming dates',
              hint: 'Anything, including the place and the schedule',
            },
      ]
    : [];

  const cancelOptions: typeof options = row
    ? [
        {
          value: 'date',
          label: `Only ${dayText(row, event, 'short')}`,
          hint: `Anyone attending is told. ${othersText(event)}`,
        },
        { value: 'event', label: 'The whole event', hint: cancelHint(event, isHost) },
      ]
    : [];
  const scope = event.cancel_scope;
  const cancel = () => {
    if (event.repeat && row && !over && !row.cancelled) {
      host.clearNews();
      setChoosing('cancel');
    } else host.ask({ act: 'cancel', row: null });
  };
  return (
    <div className="flex flex-wrap items-center gap-2 rounded-md border border-line-2 bg-surface-3 p-3 pl-4">
      <div className="mr-auto max-sm:w-full">
        <p className="text-body font-semibold text-ink">
          {isHost ? 'You’re hosting this event' : 'You can manage this event'}
        </p>
        {host.news && (
          <p
            ref={newsRef}
            tabIndex={-1}
            // With the line above it, and clear of the header a page has.
            className="mt-0.5 scroll-mt-32 in-[.event-panel]:scroll-mt-12 text-pretty text-body text-ink-2 [overflow-wrap:anywhere] focus:outline-none"
          >
            {host.news}
          </p>
        )}
      </div>
      {event.repeat && row && !over ? (
        <Button
          {...look}
          onClick={() => {
            host.clearNews();
            setChoosing('edit');
          }}
        >
          {edit}
        </Button>
      ) : (
        <ButtonLink {...look} to={editPath} state={state}>
          {edit}
        </ButtonLink>
      )}
      {(scope || event.can_restore) && (
        // One button whatever it says, so that it keeps focus.
        <Button
          size="sm"
          variant={scope ? 'ghost' : 'outline'}
          className="min-h-11 sm:min-h-9 active:opacity-80"
          onClick={scope ? cancel : () => host.ask({ act: 'restore', row: null })}
        >
          {scope && <CalendarX2 className="mr-1.5 h-4 w-4 text-error" aria-hidden="true" />}
          {scope ? 'Cancel event' : 'Put it back on'}
        </Button>
      )}
      {choosing === 'cancel' && (
        <ChoiceDialog
          title="What do you want to cancel?"
          options={cancelOptions}
          onClose={() => setChoosing(null)}
          onChoose={(choice) => {
            setChoosing(null);
            host.ask({ act: 'cancel', row: choice === 'date' ? row : null });
          }}
        />
      )}
      {choosing === 'edit' && (
        <ChoiceDialog
          title="What do you want to change?"
          options={options}
          onClose={() => setChoosing(null)}
          onChoose={(choice) => {
            setChoosing(null);
            if (choice === 'date' && row) {
              setEditing({ row, unanswered: unansweredRef.current.get(row.uuid) });
            } else void navigate(editPath, { state });
          }}
        />
      )}
      {editing && (
        <EditDateDialog
          event={event}
          row={editing.row}
          unanswered={editing.unanswered}
          onClose={(unanswered) => void close(editing.row, unanswered)}
          onSaved={(now) => {
            unansweredRef.current.delete(now.uuid);
            setEditing(null);
            host.wrote(now.uuid);
            onEventChange((e) => patchDate(e, now.uuid, now));
            list?.patchRow(now.uuid, now);
            say(`Your changes to ${dayName(now.local_date, 'short')} are saved.`);
          }}
          onGone={() => void gone()}
          onStale={() => void refresh(editing.row.uuid)}
        />
      )}
    </div>
  );
}

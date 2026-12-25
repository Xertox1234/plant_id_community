/**
 * What whoever may change an event sees above it: that it is theirs to run, and
 * the way to edit it or the date shown. Further actions go in as `children`.
 */
import { useRef, useState, type ReactNode } from 'react';
import { useLocation, useNavigate } from 'react-router-dom';
import { Pencil } from 'lucide-react';
import ChoiceDialog, { type Choice } from './ChoiceDialog';
import EditDateDialog from './EditDateDialog';
import Button from '../ui/Button';
import ButtonLink from '../ui/ButtonLink';
import { useAnnounce } from '../../contexts/AnnouncerContext';
import type { EventAnswer, EventChange } from '../../hooks/useEvents';
import { dayName } from '../../utils/eventDates';
import { findDate, patchDate } from '../../utils/eventRows';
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
  children?: ReactNode;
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
  children,
}: HostBarProps) {
  const announce = useAnnounce();
  const navigate = useNavigate();
  const { state } = useLocation();
  const [choosing, setChoosing] = useState(false);
  /** The date being edited, whichever the page shows by then. */
  const [editing, setEditing] = useState<{ row: EventDateRow; unanswered?: DateInput } | null>(
    null
  );
  const [said, setSaid] = useState('');
  const say = (text: string) => {
    setSaid(text);
    announce(text);
  };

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

  /** Loads the event again, for the list too. */
  const refresh = async (uuid: string) => {
    const now = await onReload();
    if (!now || now === 'gone') return now;
    const fresh = findDate(now, uuid);
    if (fresh) list?.patchRow(uuid, fresh);
    else list?.removeRows(slug, uuid);
    if (now.status === 'cancelled') list?.cancelRows(now);
    return now;
  };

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

  return (
    <div className="flex flex-wrap items-center gap-2 rounded-md border border-line-2 bg-surface-3 p-3 pl-4">
      <div className="mr-auto max-sm:w-full">
        <p className="text-body font-semibold text-ink">
          {isHost ? 'You’re hosting this event' : 'You can manage this event'}
        </p>
        {said && <p className="mt-0.5 text-body text-ink-2">{said}</p>}
      </div>
      {event.repeat && row && !over ? (
        <Button
          {...look}
          onClick={() => {
            setSaid('');
            setChoosing(true);
          }}
        >
          {edit}
        </Button>
      ) : (
        <ButtonLink {...look} to={editPath} state={state}>
          {edit}
        </ButtonLink>
      )}
      {children}
      {choosing && (
        <ChoiceDialog
          title="What do you want to change?"
          options={options}
          onClose={() => setChoosing(false)}
          onChoose={(choice) => {
            setChoosing(false);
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

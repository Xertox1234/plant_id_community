/**
 * One date of a repeating event: its times and the host's note for the day. Only
 * the note where its times cannot change. Open while it is mounted.
 */
import { useRef, useState, type FormEvent } from 'react';
import { flushSync } from 'react-dom';
import { CircleAlert } from 'lucide-react';
import Button from '../ui/Button';
import EventDialog from './EventDialog';
import { useAnnounce } from '../../contexts/AnnouncerContext';
import { EventGone, EventRequestError, eventsService } from '../../services/eventsService';
import { addDays, browserZone, dayName, zoneNote } from '../../utils/eventDates';
import { isUnconfirmed, saveErrorText } from '../../utils/eventErrors';
import { zoneLabel } from '../../utils/eventZones';
import type { DateInput, EventDateRow, EventDetail } from '../../types/events';

const INPUT =
  'min-h-11 w-full min-w-0 rounded-sm border bg-surface-2/60 px-3 py-2 text-body-lg text-ink placeholder:text-ink-3 focus:border-primary focus:outline-none focus:ring-2 focus:ring-primary/30 max-sm:text-base dark:scheme-dark';

type Name = 'start_time' | 'end_time' | 'note';
const TIMES: ['start_time' | 'end_time', string][] = [
  ['start_time', 'Starts'],
  ['end_time', 'Ends'],
];
/** Refusals that are about the date, not about the time put in. */
const NO_TIMES = ['already_started', 'date_cancelled', 'all_day_event', 'date_over'];

interface EditDateDialogProps {
  event: EventDetail;
  row: EventDateRow;
  /** What an earlier opening sent and got no answer to. */
  unanswered?: DateInput;
  /** With what was sent and got no answer, if anything: the date may have it by now. */
  onClose: (unanswered?: DateInput) => void;
  /** With the date as it now is. */
  onSaved: (row: EventDateRow) => void;
  /** The date, or its event, is not there any more. */
  onGone: () => void;
  /** The server knows the date in another state than the page shows. */
  onStale: () => void;
}

export default function EditDateDialog({
  event,
  row,
  unanswered = {},
  onClose,
  onSaved,
  onGone,
  onStale,
}: EditDateDialogProps) {
  const announce = useAnnounce();
  // The date as it was opened: the page behind can load again.
  const [saved] = useState(() => ({
    start_time: row.local_start.slice(11, 16),
    end_time: row.local_end.slice(11, 16),
    note: row.note,
  }));
  const [values, setValues] = useState(() => ({ ...saved, ...unanswered }));
  const [noTimes, setNoTimes] = useState(
    () =>
      event.all_day ||
      event.status === 'cancelled' ||
      row.cancelled ||
      Date.parse(row.starts_at) <= Date.now()
  );
  const [wrong, setWrong] = useState<{ name: Name; text: string } | null>(null);
  const [failure, setFailure] = useState('');
  const [sending, setSending] = useState(false);
  const sendingRef = useRef(false);
  // Sent by a save that got no answer: the date may have these by now, so they go
  // again even if they were put back.
  const unansweredRef = useRef(unanswered);
  const formRef = useRef<HTMLFormElement>(null);

  const day = dayName(row.local_date, 'short');
  const { start_time: start, end_time: end } = values;
  const startChanged = start !== saved.start_time;
  const endChanged = end !== saved.end_time;
  // The server's rule: an end at or before the start is on the next day, but not
  // if only one of the two was changed and the date did not go past midnight.
  const pastMidnight = !!start && !!end && end <= start;
  const mayPass = (startChanged && endChanged) || saved.end_time <= saved.start_time;

  const close = () => {
    if (sendingRef.current) return;
    const left = unansweredRef.current;
    onClose(Object.keys(left).length > 0 ? left : undefined);
  };
  const change = (name: Name, value: string) => {
    if (sending) return;
    setValues((now) => ({ ...now, [name]: value }));
    if (name === wrong?.name || (name !== 'note' && wrong?.name !== 'note')) setWrong(null);
  };
  const refuse = (name: Name, text: string) => {
    flushSync(() => setWrong({ name, text }));
    formRef.current?.querySelector<HTMLElement>(`[name="${name}"]`)?.focus();
    announce(text, 'assertive');
  };

  const save = async (e: FormEvent) => {
    e.preventDefault();
    if (sendingRef.current) return;
    setFailure('');
    setWrong(null);
    const changes: DateInput = {};
    const again = unansweredRef.current;
    if (!noTimes) {
      if (!start) return refuse('start_time', 'Pick a start time.');
      if (!end) return refuse('end_time', 'Pick an end time.');
      if (pastMidnight && !mayPass) {
        return refuse(
          startChanged ? 'start_time' : 'end_time',
          end === start ? 'The end must be after the start.' : 'The end is before the start.'
        );
      }
      if (startChanged || 'start_time' in again) changes.start_time = start;
      if (endChanged || 'end_time' in again) changes.end_time = end;
    }
    const note = values.note.trim();
    if (note !== saved.note || 'note' in again) changes.note = note;
    if (Object.keys(changes).length === 0) return close();

    sendingRef.current = true;
    setSending(true);
    try {
      const now = await eventsService.updateDate(event.slug, row.uuid, changes);
      onSaved(now);
    } catch (error) {
      sendingRef.current = false;
      setSending(false);
      if (error instanceof EventGone) return onGone();
      if (isUnconfirmed(error)) unansweredRef.current = { ...again, ...changes };
      const {
        status,
        code = '',
        field,
        fields = {},
      } = error instanceof EventRequestError ? error : ({} as Partial<EventRequestError>);
      if (status === 409) onStale();
      const name = [field, ...Object.keys(fields)].find(
        (one): one is Name => !!one && one in saved
      );
      if (name && !NO_TIMES.includes(code)) {
        return refuse(name, fields[name] ?? (error as Error).message);
      }
      if (NO_TIMES.includes(code)) setNoTimes(true);
      const text = saveErrorText(error);
      setFailure(text);
      announce(text, 'assertive');
    }
  };

  const input = (name: Name, hint?: string) => ({
    name,
    id: `date-${name}`,
    value: values[name],
    onChange: (e: { target: { value: string } }) => change(name, e.target.value),
    'aria-invalid': wrong?.name === name || undefined,
    'aria-describedby':
      [hint, wrong?.name === name && 'date-error'].filter(Boolean).join(' ') || undefined,
    className: `${INPUT} ${wrong?.name === name ? 'border-error' : 'border-line-2'}`,
  });
  // The icon carries the colour: dark error text on this surface is under 4.5:1.
  const problem = wrong && (
    <p id="date-error" className="mt-2 flex items-center gap-1.5 text-body font-medium text-ink">
      <CircleAlert className="h-4 w-4 flex-none text-error" aria-hidden="true" />
      {wrong.text}
    </p>
  );

  return (
    <EventDialog open title={`Edit ${day}`} onClose={close}>
      <form ref={formRef} noValidate onSubmit={(e) => void save(e)}>
        {!noTimes && (
          <div className="mt-4">
            <div className="grid grid-cols-2 gap-3">
              {TIMES.map(([name, label]) => (
                <div key={name} className="min-w-0">
                  <label
                    htmlFor={`date-${name}`}
                    className="mb-1.5 block text-body font-semibold text-ink"
                  >
                    {label}
                  </label>
                  <input {...input(name)} type="time" />
                </div>
              ))}
            </div>
            {wrong && wrong.name !== 'note' && problem}
            {pastMidnight && mayPass && (
              <p className="mt-2 text-body text-ink-2">
                Ends on {dayName(addDays(row.local_date, 1), 'short')}.
              </p>
            )}
            {zoneNote(event, browserZone(), row) && (
              <p className="mt-2 text-body text-ink-2">Times are {zoneLabel(event.timezone)}.</p>
            )}
          </div>
        )}
        <div className="mt-4">
          <label htmlFor="date-note" className="mb-1.5 block text-body font-semibold text-ink">
            Note for this date
          </label>
          <input
            {...input('note', 'date-note-hint')}
            type="text"
            maxLength={140}
            autoComplete="off"
          />
          <p id="date-note-hint" className="mt-1.5 text-pretty text-body text-ink-2">
            Shows on the list and the event page, for example “Indoors today”.
          </p>
          {wrong?.name === 'note' && problem}
        </div>
        {!noTimes && (
          <p className="mt-4 text-pretty text-body text-ink-2">
            If you change the time, anyone attending this date is told.
          </p>
        )}
        {failure && (
          <p className="mt-4 flex items-start gap-1.5 text-body font-medium text-ink">
            <CircleAlert className="mt-0.5 h-4 w-4 flex-none text-error" aria-hidden="true" />
            {failure}
          </p>
        )}
        <div className="mt-6 flex flex-wrap justify-end gap-2">
          <Button variant="outline" className="min-h-11" onClick={close}>
            Back
          </Button>
          <Button type="submit" className="min-h-11" loading={sending} loadingText="Saving…">
            Save
          </Button>
        </div>
      </form>
    </EventDialog>
  );
}

import { useEffect, useRef, useState } from 'react';
import { CalendarX2, Check } from 'lucide-react';
import { buttonClassNames } from '../ui/buttonStyles';
import { useHeldFocus } from '../../hooks/useHeldFocus';
import { eventsService } from '../../services/eventsService';
import { dayText, timeWithZone } from '../../utils/eventDates';
import { eventErrorText } from '../../utils/eventErrors';
import { addAllDates } from '../../utils/eventRows';
import type { EventChange } from '../../hooks/useEvents';
import type { EventDateRow, EventDetail } from '../../types/events';

const FIRST = 4;

interface OtherDatesProps {
  event: EventDetail;
  /** The date shown above, left out here. */
  shown: string;
  /** Adds the reply being sent to a row. */
  withReply: (row: EventDateRow) => EventDateRow;
  onPick: (uuid: string) => void;
  onEventChange: (change: EventChange) => void;
  /** Asks about putting a cancelled date back on. */
  onRestore: (row: EventDateRow) => void;
  headingLevel: 2 | 3;
}

/** The dates still to come, or the past ones when there are no others. */
export default function OtherDates({
  event,
  shown,
  withReply,
  onPick,
  onEventChange,
  onRestore,
  headingLevel,
}: OtherDatesProps) {
  const [open, setOpen] = useState(false);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState('');
  const loadingRef = useRef(false);
  const aliveRef = useRef(true);
  const listRef = useRef<HTMLUListElement>(null);
  useEffect(() => {
    aliveRef.current = true;
    return () => {
      aliveRef.current = false;
    };
  }, []);

  const isOther = (row: EventDateRow) => row.uuid !== shown;
  const upcoming = event.upcoming_dates.filter(isOther);
  const unloaded = event.upcoming_dates_count - event.upcoming_dates.length;
  const past = upcoming.length === 0 && unloaded <= 0;
  const others = past ? event.past_dates.filter(isOther) : upcoming;
  const total = past ? event.past_dates.length : event.upcoming_dates_count;
  const rows = open ? others : others.slice(0, FIRST);
  const more = rows.length < others.length || (!past && unloaded > 0);

  // The button goes once every date shows, so focus moves from it to the first new one.
  const { heldRef, holder } = useHeldFocus();
  const seenRef = useRef<Set<string> | null>(null);
  useEffect(() => {
    const seen = seenRef.current;
    if (!seen) return;
    const i = rows.findIndex((row) => !seen.has(row.uuid));
    if (i < 0 && (loading || more)) return;
    seenRef.current = null;
    if (!heldRef.current) return;
    const row = listRef.current?.children[Math.max(i, 0)];
    row?.querySelector('button')?.focus({ preventScroll: true });
  });

  const showAll = async () => {
    if (loadingRef.current) return;
    seenRef.current = new Set(rows.map((row) => row.uuid));
    setOpen(true);
    if (past || unloaded <= 0) return;
    loadingRef.current = true;
    setLoading(true);
    setError('');
    try {
      // The pages start from the first date: there is no way into the middle.
      const all: EventDateRow[] = [];
      let next: string | undefined;
      do {
        const page = await eventsService.datesOf(event.slug, next);
        all.push(...page.results);
        next = page.next ?? undefined;
      } while (next && aliveRef.current);
      if (aliveRef.current) onEventChange((e) => addAllDates(e, all));
    } catch (e) {
      seenRef.current = null;
      setError(eventErrorText(e));
    } finally {
      loadingRef.current = false;
      setLoading(false);
    }
  };

  if (others.length === 0 && !more) return null;
  const Heading = `h${headingLevel}` as const;

  return (
    <section>
      <Heading className="gt-h3 text-ink">{past ? 'Past dates' : 'Other dates'}</Heading>
      <ul ref={listRef} className="mt-2 divide-y divide-line border-y border-line">
        {rows.map(withReply).map((row) => (
          <li key={row.uuid} className="sm:flex sm:items-center sm:gap-4">
            <button
              type="button"
              id={`other-date-${row.uuid}`}
              onClick={() => onPick(row.uuid)}
              className="flex min-h-14 w-full items-center gap-4 rounded-xs py-2.5 text-left hover:bg-surface-2/60 focus:outline-none focus-visible:ring-2 focus-visible:ring-secondary active:bg-surface-2"
            >
              <span className="flex min-w-0 flex-1 flex-col gap-x-4 sm:flex-row sm:items-baseline">
                <span
                  className={`flex-none text-body-lg font-semibold sm:min-w-32 ${
                    row.cancelled ? 'text-ink-3 line-through' : 'text-ink'
                  }`}
                >
                  {dayText(row, event, 'short')}
                </span>{' '}
                <span className="min-w-0 text-body text-ink-2 [overflow-wrap:anywhere]">
                  {(row.cancelled && row.note) || timeWithZone(row, event)}
                </span>
              </span>{' '}
              <span className="flex flex-none items-center gap-1 text-body-sm text-ink-2">
                {row.cancelled ? (
                  <>
                    <CalendarX2 className="h-3.5 w-3.5 text-error" aria-hidden="true" />
                    <span className="font-semibold text-ink">Cancelled</span>
                  </>
                ) : row.my_reply === 'attending' ? (
                  <>
                    <Check className="h-3.5 w-3.5 text-ok" aria-hidden="true" />
                    <span className="font-semibold text-ink">Attending</span>
                  </>
                ) : (
                  `${row.attending_count} attending`
                )}
              </span>
            </button>
            {row.can_restore && (
              <button
                type="button"
                onClick={() => onRestore(row)}
                className="-mt-2 min-h-11 flex-none rounded-xs text-body font-medium text-primary underline underline-offset-3 focus:outline-none focus-visible:ring-2 focus-visible:ring-secondary active:opacity-80 sm:mt-0"
              >
                Put it back on<span className="sr-only">: {dayText(row, event, 'short')}</span>
              </button>
            )}
          </li>
        ))}
      </ul>
      {/* Always mounted, so a screen reader hears each failure. */}
      <p aria-live="polite" className={error ? 'mt-3 text-body text-ink-2' : 'sr-only'}>
        {error && `The rest didn’t load. ${error}`}
      </p>
      {more && (
        // One button whatever it says, so that it keeps focus.
        <button
          type="button"
          onClick={() => void showAll()}
          aria-disabled={loading || undefined}
          className={
            error
              ? buttonClassNames('outline', 'sm', 'mt-2 min-h-11')
              : 'mt-1 min-h-11 rounded-xs text-body font-medium text-primary underline underline-offset-3 focus:outline-none focus-visible:ring-2 focus-visible:ring-secondary active:opacity-80'
          }
          {...holder}
        >
          {error ? 'Try again' : loading ? 'Loading…' : `Show all ${total} dates`}
        </button>
      )}
    </section>
  );
}

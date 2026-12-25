/**
 * The dates an event's page carries. `next_date` repeats a row of
 * `upcoming_dates`, or lies past its first 60, so changes go to every copy.
 */
import type { DateCard, EventDateRow, EventDetail, EventSummary } from '../types/events';

/** How many upcoming dates the API lists; one asked for may follow, after a gap. */
const LISTED = 60;

/** The address of a date in the list: its event's page, opened at it. */
export const datePath = ({ uuid, event }: DateCard) =>
  `/events/${encodeURIComponent(event.slug)}?date=${encodeURIComponent(uuid)}`;

/** Where an event is, on one line; empty when no place is given. */
export const placeText = (event: Pick<EventSummary, 'venue_name' | 'city' | 'region'>) =>
  [event.venue_name, event.city, event.region].filter(Boolean).join(', ');

export function findDate(event: EventDetail, uuid: string | null): EventDateRow | null {
  const { next_date, upcoming_dates, past_dates } = event;
  return [next_date, ...upcoming_dates, ...past_dates].find((row) => row?.uuid === uuid) ?? null;
}

/** The date asked for, else the next one on, else the newest past one. */
export function shownDate(event: EventDetail, uuid: string | null): EventDateRow | null {
  const { next_date, upcoming_dates, past_dates } = event;
  const asked = findDate(event, uuid) ?? next_date;
  if (asked) return asked;
  // A cancelled event has no next date: what was called off matters more than what was.
  const [first, second] =
    event.status === 'cancelled' ? [upcoming_dates, past_dates] : [past_dates, upcoming_dates];
  return first[0] ?? second[0] ?? null;
}

export function patchDate(
  event: EventDetail,
  uuid: string,
  partial: Partial<EventDateRow>
): EventDetail {
  const patch = <T extends EventDateRow | null>(row: T): T =>
    row?.uuid === uuid ? { ...row, ...partial } : row;
  return {
    ...event,
    next_date: patch(event.next_date),
    upcoming_dates: event.upcoming_dates.map(patch),
    past_dates: event.past_dates.map(patch),
  };
}

/** `rows` and those of `more` they lack, soonest first. */
function merge(rows: EventDateRow[], more: EventDateRow[]): EventDateRow[] {
  const have = new Set(rows.map((row) => row.uuid));
  return [...rows, ...more.filter((row) => !have.has(row.uuid))].sort(
    (a, b) => Date.parse(a.starts_at) - Date.parse(b.starts_at)
  );
}

/** `event` with one more date, which it does not list. */
export function withDate(event: EventDetail, row: EventDateRow, over: boolean): EventDetail {
  return over
    ? { ...event, past_dates: [...event.past_dates, row] }
    : { ...event, upcoming_dates: merge(event.upcoming_dates, [row]) };
}

/**
 * A fresh `event` with the dates `prev` had loaded past the first 60. The API
 * lists the date `asked` for if there is one, so if it is not here, it is gone.
 */
export function withLaterDates(
  event: EventDetail,
  prev: EventDetail,
  asked: string | null
): EventDetail {
  const { upcoming_dates: rows, upcoming_dates_count: count } = event;
  const last = rows[LISTED - 1] ?? rows.at(-1);
  if (!last || count <= rows.length) return event;
  const later = prev.upcoming_dates.filter(
    (row) => row.uuid !== asked && Date.parse(row.starts_at) > Date.parse(last.starts_at)
  );
  return { ...event, upcoming_dates: merge(rows, later) };
}

/** Adds every upcoming date `rows` has and the event lacks: then it has them all. */
export function addAllDates(event: EventDetail, rows: EventDateRow[]): EventDetail {
  const past = new Set(event.past_dates.map((row) => row.uuid));
  const upcoming = merge(
    event.upcoming_dates,
    rows.filter((row) => !past.has(row.uuid))
  );
  return { ...event, upcoming_dates: upcoming, upcoming_dates_count: upcoming.length };
}

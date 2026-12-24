/**
 * The dates an event's page carries. `next_date` repeats a row of
 * `upcoming_dates`, or lies past its first 60, so changes go to every copy.
 */
import type { EventDateRow, EventDetail } from '../types/events';

/** The date asked for, else the next one on, else the newest past one. */
export function shownDate(event: EventDetail, uuid: string | null): EventDateRow | null {
  const { next_date, upcoming_dates, past_dates } = event;
  const asked = [next_date, ...upcoming_dates, ...past_dates].find((row) => row?.uuid === uuid);
  // A cancelled event has no next date, and may have no past one either.
  return asked ?? next_date ?? past_dates[0] ?? upcoming_dates[0] ?? null;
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

/** Adds every upcoming date `rows` has and the event lacks: then it has them all. */
export function addAllDates(event: EventDetail, rows: EventDateRow[]): EventDetail {
  const have = new Set([...event.upcoming_dates, ...event.past_dates].map((row) => row.uuid));
  const upcoming = [...event.upcoming_dates, ...rows.filter((row) => !have.has(row.uuid))];
  return { ...event, upcoming_dates: upcoming, upcoming_dates_count: upcoming.length };
}

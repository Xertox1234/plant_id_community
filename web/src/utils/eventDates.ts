/**
 * Day and time text for events.
 *
 * An in-person event reads in its own zone, taken from the API's `local_start`
 * and `local_end` strings. Never work those times out from the instants: older
 * browsers do not know Alberta stopped changing its clocks. An online event
 * reads in the viewer's zone.
 */
import type { DateCard, EventDateRow, EventSummary } from '../types/events';

type Zoned = Pick<EventSummary, 'is_online' | 'all_day' | 'timezone'>;

const pad = (n: number) => String(n).padStart(2, '0');

/** An instant as the browser's own wall time, in the form the API uses. */
function browserWall(iso: string): string {
  const d = new Date(iso);
  const day = `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
  return `${day}T${pad(d.getHours())}:${pad(d.getMinutes())}`;
}

/** The wall times to show, "2026-12-26T09:00". */
function wall(row: EventDateRow, event: Zoned): { start: string; end: string } {
  // All-day dates are days, not moments. In the event's own zone the API's
  // strings are right even where the browser's zone data is old.
  const asSent =
    !event.is_online ||
    event.all_day ||
    event.timezone === Intl.DateTimeFormat().resolvedOptions().timeZone;
  return asSent
    ? { start: row.local_start, end: row.local_end }
    : { start: browserWall(row.starts_at), end: browserWall(row.ends_at) };
}

const dayOf = (local: string) => local.slice(0, 10);
const clockOf = (local: string) => local.slice(11, 16);

/** The day at midnight UTC, only for counting and naming days in UTC. */
function utcDay(day: string): Date {
  const [y, m, d] = day.split('-').map(Number);
  return new Date(Date.UTC(y, m - 1, d));
}

function addDays(day: string, count: number): string {
  const d = utcDay(day);
  d.setUTCDate(d.getUTCDate() + count);
  return d.toISOString().slice(0, 10);
}

const inUtc = (options: Intl.DateTimeFormatOptions) =>
  new Intl.DateTimeFormat('en-US', { ...options, timeZone: 'UTC' });
const MONTH_DAY = inUtc({ month: 'short', day: 'numeric' });
const MONTH_DAY_YEAR = inUtc({ month: 'short', day: 'numeric', year: 'numeric' });
const WEEKDAY = inUtc({ weekday: 'long' });

/** "15:00" → "3:00 PM" */
function clockText(local: string): string {
  const [hours, minutes] = clockOf(local).split(':');
  const h = Number(hours);
  return `${h % 12 || 12}:${minutes} ${h < 12 ? 'AM' : 'PM'}`;
}

/** Longer than 24 hours by the clock, so more than one day or one night. */
function spansDays(start: string, end: string): boolean {
  const nextDay = addDays(dayOf(start), 1);
  return dayOf(end) > nextDay || (dayOf(end) === nextDay && clockOf(end) > clockOf(start));
}

/** The YYYY-MM-DD the row is listed under. */
export function dayKey(row: DateCard): string {
  return dayOf(wall(row, row.event).start);
}

/** "Dec 26" and "Saturday"; "Jan 2, 2027" when that is not this year. */
export function dayHeading(key: string, now = new Date()): { date: string; weekday: string } {
  const day = utcDay(key);
  const format = day.getUTCFullYear() === now.getFullYear() ? MONTH_DAY : MONTH_DAY_YEAR;
  return { date: format.format(day), weekday: WEEKDAY.format(day) };
}

/** "9:00 AM to 3:00 PM" or "All day". `zoneNote` says whose time it is. */
export function timeText(row: EventDateRow, event: Zoned): string {
  if (event.all_day) return 'All day';
  const { start, end } = wall(row, event);
  const endDay = spansDays(start, end) ? `${MONTH_DAY.format(utcDay(dayOf(end)))}, ` : '';
  return `${clockText(start)} to ${endDay}${clockText(end)}`;
}

/** "9:00 AM", "7:00 PM your time", "All day", or "Until Jan 3" while happening now. */
export function cardTime(row: EventDateRow, event: Zoned, now: Date): string {
  if (isHappeningNow(row, now)) {
    const { end } = wall(row, event);
    // Midnight ends the day before.
    const last = clockOf(end) === '00:00' ? addDays(dayOf(end), -1) : dayOf(end);
    // No year: an event lasts at most 60 days.
    return `Until ${MONTH_DAY.format(utcDay(last))}`;
  }
  if (event.all_day) return 'All day';
  const start = clockText(wall(row, event).start);
  return event.is_online ? `${start} your time` : start;
}

/**
 * Whether a date lasting several days is under way. A date of one day, or one
 * night, stays under its own day in the list.
 */
export function isHappeningNow(row: EventDateRow, now: Date): boolean {
  return (
    !row.cancelled &&
    spansDays(row.local_start, row.local_end) &&
    Date.parse(row.starts_at) <= now.getTime() &&
    now.getTime() < Date.parse(row.ends_at)
  );
}

/** The wall time of an instant in `zone`, in the form the API uses. */
function wallIn(zone: string, iso: string): string {
  const parts = new Intl.DateTimeFormat('en-US', {
    timeZone: zone,
    hourCycle: 'h23',
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
    hour: '2-digit',
    minute: '2-digit',
  }).formatToParts(new Date(iso));
  const part = (type: Intl.DateTimeFormatPartTypes) => parts.find((p) => p.type === type)?.value;
  return `${part('year')}-${part('month')}-${part('day')}T${part('hour')}:${part('minute')}`;
}

/**
 * Whose time `timeText` gives: "Mountain Time", or "your time" for an online
 * event. Empty when both zones read the same as the date starts.
 */
export function zoneNote(event: Zoned, viewerZone: string, row: EventDateRow): string {
  if (event.all_day || viewerZone === event.timezone) return '';
  if (wallIn(viewerZone, row.starts_at) === row.local_start) return '';
  if (event.is_online) return 'your time';
  // The name has no offset in it, so old zone data cannot make it wrong.
  const parts = new Intl.DateTimeFormat('en-US', {
    timeZone: event.timezone,
    timeZoneName: 'longGeneric',
  }).formatToParts(new Date(row.starts_at));
  return parts.find((p) => p.type === 'timeZoneName')?.value ?? '';
}

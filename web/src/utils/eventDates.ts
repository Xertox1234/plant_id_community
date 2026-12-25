/**
 * Day and time text for events.
 *
 * An in-person event reads in its own zone, taken from the API's `local_start`
 * and `local_end` strings. Never work those times out from the instants: older
 * browsers do not know Alberta stopped changing its clocks. An online event
 * reads in the viewer's zone, or in its own if the browser's is unknown.
 */
import type { DateCard, EventDateRow, EventSummary } from '../types/events';

type Zoned = Pick<EventSummary, 'is_online' | 'all_day' | 'timezone' | 'city'>;

/** An instant's parts in `zone`; none if the browser does not know the zone. */
function partsIn(
  zone: string | undefined,
  iso: string,
  options: Intl.DateTimeFormatOptions
): Partial<Record<Intl.DateTimeFormatPartTypes, string>> {
  if (!zone) return {}; // Intl would take the browser's own.
  try {
    const format = new Intl.DateTimeFormat('en-US', { ...options, timeZone: zone });
    return Object.fromEntries(format.formatToParts(new Date(iso)).map((p) => [p.type, p.value]));
  } catch {
    return {};
  }
}

/** An instant as wall time in `zone`, in the form the API uses; null if unknown. */
export function wallIn(zone: string | undefined, iso: string): string | null {
  const p = partsIn(zone, iso, {
    hourCycle: 'h23',
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
    hour: '2-digit',
    minute: '2-digit',
  });
  return p.year ? `${p.year}-${p.month}-${p.day}T${p.hour}:${p.minute}` : null;
}

export const browserZone = () => Intl.DateTimeFormat().resolvedOptions().timeZone;

/** The wall times to show, "2026-12-26T09:00". */
function wall(row: EventDateRow, event: Zoned): { start: string; end: string } {
  const asSent = { start: row.local_start, end: row.local_end };
  // All-day dates are days, not moments. In the event's own zone the API's
  // strings are right even where the browser's zone data is old.
  const zone = browserZone();
  if (!event.is_online || event.all_day || event.timezone === zone) return asSent;
  const start = wallIn(zone, row.starts_at);
  const end = wallIn(zone, row.ends_at);
  return start && end ? { start, end } : asSent;
}

const placeTime = (event: Zoned) => (event.city ? `${event.city} time` : 'local time there');

/** "Mountain Time", for an online event shown in its own zone. */
function zoneTime(event: Zoned, row: EventDateRow): string {
  const name = partsIn(event.timezone, row.starts_at, { timeZoneName: 'longGeneric' }).timeZoneName;
  // Newer zone data says "Mountain Time (Canada)".
  return name?.replace(/ \(.*\)$/, '') || placeTime(event);
}

const dayOf = (local: string) => local.slice(0, 10);
const clockOf = (local: string) => local.slice(11, 16);

/** The day at midnight UTC, only for counting and naming days in UTC. */
export function utcDay(day: string): Date {
  const [y, m, d] = day.split('-').map(Number);
  return new Date(Date.UTC(y, m - 1, d));
}

export function addDays(day: string, count: number): string {
  const d = utcDay(day);
  d.setUTCDate(d.getUTCDate() + count);
  return d.toISOString().slice(0, 10);
}

const inUtc = (options: Intl.DateTimeFormatOptions) =>
  new Intl.DateTimeFormat('en-US', { ...options, timeZone: 'UTC' });
export const MONTH_DAY = inUtc({ month: 'short', day: 'numeric' });
export const MONTH_DAY_YEAR = inUtc({ month: 'short', day: 'numeric', year: 'numeric' });
export const WEEKDAY = inUtc({ weekday: 'long' });
const FULL_DAY = {
  long: { weekday: 'long', month: 'long', day: 'numeric' },
  short: { weekday: 'short', month: 'short', day: 'numeric' },
} as const;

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

/** "Saturday, December 26", or short "Sat, Dec 26", with the year when it is not this one. */
export function dayName(key: string, style: 'long' | 'short', now = new Date()): string {
  const day = utcDay(key);
  const year = day.getUTCFullYear() === now.getFullYear() ? undefined : 'numeric';
  return inUtc({ ...FULL_DAY[style], year }).format(day);
}

/**
 * "Saturday, December 26", or short "Sat, Dec 26", with the year when it is not
 * this one. An all-day event of several days gives its first and last. One with
 * hours gives the first only: `timeText` names the day it ends.
 */
export function dayText(
  row: EventDateRow,
  event: Zoned,
  style: 'long' | 'short',
  now = new Date()
): string {
  const name = (key: string) => dayName(key, style, now);
  const { start, end } = wall(row, event);
  const first = dayOf(start);
  const last = event.all_day ? addDays(dayOf(end), -1) : first;
  return last > first ? `${name(first)} to ${name(last)}` : name(first);
}

/** "Dec" and "26", for the calendar tile. */
export function dayTile(row: EventDateRow, event: Zoned): { month: string; day: string } {
  const [month, day] = MONTH_DAY.format(utcDay(dayOf(wall(row, event).start))).split(' ');
  return { month, day };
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
    // Midnight ends the day before. Where a clock change skips midnight it reads
    // 01:00, which the API's strings do not tell from a date that kept its hours.
    const last = clockOf(end) === '00:00' ? addDays(dayOf(end), -1) : dayOf(end);
    // No year: an event lasts at most 60 days.
    return `Until ${MONTH_DAY.format(utcDay(last))}`;
  }
  if (event.all_day) return 'All day';
  const start = clockText(wall(row, event).start);
  if (!event.is_online) return start;
  // With no known zone, `wall` gave the event's own time.
  const zone = browserZone();
  return `${start} ${wallIn(zone, row.starts_at) ? 'your time' : zoneTime(event, row)}`;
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

/**
 * Whose time `timeText` gives: "Calgary time", or "your time" for an online
 * event. Empty when both zones read the same as the date starts. In person it
 * is never the zone's name: Denver is on "Mountain Time" too, an hour behind
 * Calgary in winter.
 */
export function zoneNote(event: Zoned, viewerZone: string, row: EventDateRow): string {
  if (event.all_day || viewerZone === event.timezone) return '';
  const viewerStart = wallIn(viewerZone, row.starts_at);
  if (viewerStart === row.local_start) return '';
  if (!event.is_online) return placeTime(event);
  return viewerStart ? 'your time' : zoneTime(event, row);
}

/** "9:00 AM to 3:00 PM", then whose time it is if that is not plain. */
export function timeWithZone(row: EventDateRow, event: Zoned): string {
  const note = zoneNote(event, browserZone(), row);
  return note ? `${timeText(row, event)} ${note}` : timeText(row, event);
}

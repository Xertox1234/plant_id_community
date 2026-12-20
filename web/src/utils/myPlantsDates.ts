/**
 * Calendar-day helpers for My Plants, in the viewer's LOCAL days (the phone
 * counts local days too): a task at 23:30 local is "Today" at 22:00 whatever
 * the UTC date says.
 */

const startOfLocalDay = (d: Date) => new Date(d.getFullYear(), d.getMonth(), d.getDate());

/** Whole local calendar days from `now` to `iso` (negative = past). */
export function daysUntil(iso: string, now: Date): number {
  const diff = startOfLocalDay(new Date(iso)).getTime() - startOfLocalDay(now).getTime();
  // Round: a DST change makes a local day 23 or 25 hours long.
  return Math.round(diff / 86_400_000);
}

export function dueLabel(iso: string, now: Date): string {
  const n = daysUntil(iso, now);
  if (n === 0) return 'Today';
  if (n === 1) return 'Tomorrow';
  if (n > 1) return `In ${n} days`;
  if (n === -1) return 'was due yesterday';
  return `${-n} days late`;
}

export function everyLabel(days: number | null): string {
  if (days === null) return '';
  return days === 1 ? 'every day' : `every ${days} days`;
}

export type DueBucket = 'late' | 'today' | 'week' | 'later' | 'beyond';

/** The phone's buckets: week is 1-7 days out, later is 8-14. */
export function bucket(iso: string, now: Date): DueBucket {
  const n = daysUntil(iso, now);
  if (n < 0) return 'late';
  if (n === 0) return 'today';
  if (n <= 7) return 'week';
  if (n <= 14) return 'later';
  return 'beyond';
}

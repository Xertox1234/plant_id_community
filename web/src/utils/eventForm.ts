/**
 * The event form's values: where they start, what is wrong with them and what
 * is sent. The rules are the server's own (backend/packages/wagtail_events:
 * `recurrence.py`, `schedule.py`, `services.py`), and each message is kept under
 * the name the API gives the input, so one form shows both. The server alone
 * judges what is past or too far ahead.
 *
 * Days are "2027-01-09" and are only ever counted on the calendar.
 */
import { MONTH_DAY, MONTH_DAY_YEAR, WEEKDAY, addDays, utcDay, wallIn } from './eventDates';
import { zoneCountry } from './eventZones';
import { safeExternalUrl } from './externalUrl';
import type { EventDateRow, EventDetail, EventInput } from '../types/events';

export interface EventFormState {
  title: string;
  /** A category's slug. */
  category: string;
  all_day: boolean;
  start_date: string;
  /** Kept while `all_day` is on, like every input that is switched away. */
  start_time: string;
  end_date: string;
  end_time: string;
  timezone: string;
  repeats: boolean;
  /** Every 1 or 2 weeks. */
  interval: number;
  /** Monday is 0. */
  weekdays: number[];
  until: string;
  place: 'in_person' | 'online';
  /** An in-person event that has a join link as well: only staff can make one. */
  also_online: boolean;
  venue_name: string;
  address: string;
  city: string;
  region: string;
  country: string;
  online_url: string;
  description: string;
  external_url: string;
  /** Start a forum thread with a new event. Sent beside the event, not as part of it. */
  thread: boolean;
  /** A forum's slug. Kept while `thread` is off. */
  forum: string;
}

/** The message for each input that is wrong, by the API's name for it. */
export type FieldErrors = Record<string, string>;

const MAX_DAYS = 60;
const DAY_MINUTES = 24 * 60;

/** A full date. One being typed goes through years such as 0002. */
export const isDay = (day: string) => /^[2-9]\d{3}-\d\d-\d\d$/.test(day);
const daysBetween = (from: string, to: string) => (+utcDay(to) - +utcDay(from)) / 86_400_000;
/** Monday is 0. */
const weekdayOf = (day: string) => (utcDay(day).getUTCDay() + 6) % 7;

function minutesOf(time: string): number {
  const [hours, minutes] = time.split(':').map(Number);
  return hours * 60 + minutes;
}

/** `zone` is the browser's, or empty if it has none. */
export function emptyForm(now: Date, zone: string): EventFormState {
  const today = (wallIn(zone, now.toISOString()) ?? now.toISOString()).slice(0, 10);
  const tomorrow = addDays(today, 1);
  return {
    title: '',
    category: '',
    all_day: false,
    start_date: tomorrow,
    start_time: '09:00',
    end_date: tomorrow,
    end_time: '15:00',
    timezone: zone,
    repeats: false,
    interval: 1,
    weekdays: [weekdayOf(tomorrow)],
    until: '',
    place: 'in_person',
    also_online: false,
    venue_name: '',
    address: '',
    city: '',
    region: '',
    country: zoneCountry(zone) ?? '',
    online_url: '',
    description: '',
    external_url: '',
    thread: false,
    forum: '',
  };
}

export function fromEvent(event: EventDetail): EventFormState {
  const { repeat } = event;
  return {
    title: event.title,
    category: event.category.slug,
    all_day: event.all_day,
    start_date: event.start_date,
    start_time: event.start_time ?? '09:00',
    end_date: event.end_date,
    end_time: event.end_time ?? '15:00',
    timezone: event.timezone,
    repeats: repeat !== null,
    interval: repeat?.interval ?? 1,
    weekdays: repeat?.weekdays ?? [weekdayOf(event.start_date)],
    until: repeat?.until ?? '',
    place: event.is_online ? 'online' : 'in_person',
    also_online: !event.is_online && event.online_url !== '',
    venue_name: event.venue_name,
    address: event.address,
    city: event.city,
    region: event.region,
    country: event.country,
    online_url: event.online_url,
    description: event.description,
    external_url: event.external_url,
    thread: false,
    forum: '',
  };
}

/** A web address as typed, "example.com" too, in the form the server takes. */
function webAddress(typed: string): string {
  const url = typed.trim();
  return !url || /^[a-z][a-z\d+.-]*:\/\//i.test(url) ? url : `https://${url}`;
}

/** Every input of the event itself. What does not apply is sent empty, so an edit clears it. */
export function toBody(form: EventFormState): EventInput {
  const here = form.place === 'in_person';
  const placed = (value: string) => (here ? value.trim() : '');
  return {
    title: form.title.trim(),
    description: form.description.trim(),
    category: form.category,
    venue_name: placed(form.venue_name),
    address: placed(form.address),
    city: placed(form.city),
    region: placed(form.region),
    country: placed(form.country),
    online_url: here && !form.also_online ? '' : webAddress(form.online_url),
    external_url: webAddress(form.external_url),
    timezone: form.timezone,
    all_day: form.all_day,
    start_date: form.start_date,
    start_time: form.all_day ? null : form.start_time,
    end_date: form.end_date,
    end_time: form.all_day ? null : form.end_time,
    repeat: form.repeats
      ? {
          interval: form.interval,
          weekdays: [...form.weekdays].sort((a, b) => a - b),
          until: form.until,
        }
      : null,
  };
}

/**
 * What an edit sends: the values of `now` that are not those of `before`, the
 * event as it was loaded. The server keeps the rest as it has it, which someone
 * else may have changed since: to send a value that the host left alone would undo
 * that, and tell everyone attending again. A repeat is one value.
 */
export function changedBody(before: EventInput, now: EventInput): Partial<EventInput> {
  const names = Object.keys(now) as (keyof EventInput)[];
  return Object.fromEntries(
    names
      .filter((name) => JSON.stringify(before[name]) !== JSON.stringify(now[name]))
      .map((name) => [name, now[name]])
  );
}

/** The values an event's dates come from. */
export const isSchedule = (name: string) => /^(all_day|start_|end_|timezone|repeat)/.test(name);

/** Why an event's dates cannot be changed. The rest of it still can. */
export type ScheduleLock = 'cancelled' | 'over';

export function lockOf(event: EventDetail): ScheduleLock | null {
  if (event.status === 'cancelled') return 'cancelled';
  return event.upcoming_dates_count === 0 ? 'over' : null;
}

/** The same day next year; Feb 28 for Feb 29. */
function yearAfter(day: string): string {
  const next = `${Number(day.slice(0, 4)) + 1}${day.slice(4)}`;
  return day.endsWith('-02-29') ? next.replace(/29$/, '28') : next;
}

/** What is wrong with the first date and its end, once both are filled in. */
function checkLength(form: EventFormState, wrong: FieldErrors) {
  const days = daysBetween(form.start_date, form.end_date);
  // An all-day event lasts to the midnight after its last day.
  const length = form.all_day
    ? (days + 1) * DAY_MINUTES
    : days * DAY_MINUTES + minutesOf(form.end_time) - minutesOf(form.start_time);
  if (length <= 0) {
    wrong[days === 0 ? 'end_time' : 'end_date'] =
      length === 0 && !form.all_day
        ? 'The end must be after the start.'
        : 'The end is before the start.';
  } else if (form.repeats && length > DAY_MINUTES) {
    wrong.end_date = 'Each date of a repeating event can last up to 24 hours.';
  } else if (length > MAX_DAYS * DAY_MINUTES) {
    wrong.end_date = `An event can last up to ${MAX_DAYS} days.`;
  }
}

function checkRepeat(form: EventFormState, wrong: FieldErrors) {
  const { start_date: first, until, weekdays } = form;
  const known = isDay(first);
  if (weekdays.length === 0) wrong['repeat.weekdays'] = 'Pick at least one day.';
  else if (known && !weekdays.includes(weekdayOf(first))) {
    const day = WEEKDAY.format(utcDay(first));
    wrong.start_date = `This is a ${day}, which isn’t one of the repeat days.`;
  }
  if (!isDay(until)) wrong['repeat.until'] = 'Pick the last date.';
  else if (known && until < first) {
    wrong['repeat.until'] = 'The last date is before the first.';
  } else if (known && until > yearAfter(first)) {
    wrong['repeat.until'] = 'An event can repeat for up to 12 months.';
  }
}

function checkPlace(form: EventFormState, wrong: FieldErrors) {
  const { online_url: link } = toBody(form);
  if (form.place === 'in_person') {
    if (!form.venue_name.trim() && !link) wrong.venue_name = 'Say where it takes place.';
    if (!form.city.trim()) wrong.city = 'Add the city.';
    if (!form.country) wrong.country = 'Pick a country.';
    else if (!form.region) wrong.region = 'Pick a province or state.';
  } else if (!link) {
    wrong.online_url = 'Add the link people join with.';
  }
  const problem = linkProblem(link);
  if (problem) wrong.online_url = problem;
}

const MAX_LINK = 500;

/** What is wrong with a link as it is sent, https:// included. */
function linkProblem(link: string): string | null {
  if (!link) return null;
  if (!safeExternalUrl(link)) return 'Check this link. It should look like https://example.com.';
  return link.length > MAX_LINK
    ? `This link is too long. Use one of up to ${MAX_LINK} characters.`
    : null;
}

export const NO_FORUM = 'Pick a forum for the thread.';

export function check(form: EventFormState): FieldErrors {
  const wrong: FieldErrors = {};
  if (!form.title.trim()) wrong.title = 'Give your event a name.';
  if (!form.category) wrong.category = 'Pick a category.';

  if (!isDay(form.start_date)) wrong.start_date = 'Pick a date.';
  if (!form.all_day && !form.start_time) wrong.start_time = 'Pick a start time.';
  if (!isDay(form.end_date)) wrong.end_date = 'Pick a date.';
  if (!form.all_day && !form.end_time) wrong.end_time = 'Pick an end time.';
  if (!['start_date', 'start_time', 'end_date', 'end_time'].some((name) => name in wrong)) {
    checkLength(form, wrong);
  }
  if (!form.timezone) wrong.timezone = 'Pick a time zone.';
  if (form.repeats) checkRepeat(form, wrong);

  checkPlace(form, wrong);
  const website = linkProblem(toBody(form).external_url);
  if (website) wrong.external_url = website;
  if (form.thread && !form.forum) wrong.forum = NO_FORUM;
  return wrong;
}

/** The inputs now on the form, in its order. An error on any other has no place there. */
export function shownFields(form: EventFormState): string[] {
  const times = !form.all_day;
  const here = form.place === 'in_person';
  return [
    'title',
    'category',
    'all_day',
    'start_date',
    ...(times ? ['start_time'] : []),
    'end_date',
    ...(times ? ['end_time'] : []),
    'timezone',
    ...(form.repeats ? ['repeat.interval', 'repeat.until', 'repeat.weekdays'] : []),
    ...(here ? ['venue_name', 'address', 'city', 'region', 'country'] : []),
    ...(!here || form.also_online ? ['online_url'] : []),
    'description',
    'external_url',
    ...(form.thread ? ['forum'] : []),
  ];
}

/** The dates of the repeat, in order: weeks are counted from the first date's own. */
function repeatDates(form: EventFormState): string[] {
  const { start_date: first, until, weekdays, interval } = form;
  const dates: string[] = [];
  const days = [...weekdays].sort((a, b) => a - b);
  let week = addDays(first, -weekdayOf(first));
  for (; week <= until; week = addDays(week, 7 * interval)) {
    for (const weekday of days) {
      const day = addDays(week, weekday);
      if (first <= day && day <= until) dates.push(day);
    }
  }
  return dates;
}

/** "18 Saturdays, from Jan 9 to May 8"; empty while the rule is missing or wrong. */
export function repeatPreview(form: EventFormState): string {
  const wrong: FieldErrors = {};
  checkRepeat(form, wrong);
  if (!form.repeats || !isDay(form.start_date) || Object.keys(wrong).length > 0) return '';

  const dates = repeatDates(form);
  const [first, last] = [dates[0], dates[dates.length - 1]];
  const format = first.slice(0, 4) === last.slice(0, 4) ? MONTH_DAY : MONTH_DAY_YEAR;
  const day = (key: string) => format.format(utcDay(key));
  const weekday = WEEKDAY.format(utcDay(first));
  if (dates.length === 1) return `1 ${weekday}, ${day(first)}`;
  const what = form.weekdays.length === 1 ? `${weekday}s` : 'dates';
  return `${dates.length} ${what}, from ${day(first)} to ${day(last)}`;
}

/**
 * The first date changed to `day`. The end keeps its distance and a repeat on
 * the old day's weekday alone goes with it. `last` is the last full first date:
 * the one before may be half typed.
 */
export function moveStart(form: EventFormState, day: string, last: string): EventFormState {
  if (!isDay(day)) return { ...form, start_date: day };
  const follows = form.weekdays.length === 1 && isDay(last) && form.weekdays[0] === weekdayOf(last);
  return {
    ...form,
    start_date: day,
    end_date:
      isDay(last) && isDay(form.end_date)
        ? addDays(day, daysBetween(last, form.end_date))
        : form.end_date,
    weekdays: follows ? [weekdayOf(day)] : form.weekdays,
  };
}

/**
 * The form with its repeat turned off. The event becomes its first date alone,
 * and a series that has begun has that behind it: kept as it is, it would take
 * every date to come off the calendar. So `next`, the next date on, becomes the
 * first, at the times it has. `saved` is the form as the event was loaded: what
 * the host has changed since stays.
 */
export function stopRepeat(
  form: EventFormState,
  saved: EventFormState,
  next: EventDateRow | null
): EventFormState {
  const off = { ...form, repeats: false };
  if (!next || form.start_date !== saved.start_date) return off;
  const start = next.local_start.slice(0, 10);
  const same = (['all_day', 'start_time', 'end_date', 'end_time'] as const).every(
    (name) => form[name] === saved[name]
  );
  if (!same) return { ...moveStart(off, start, form.start_date), weekdays: form.weekdays };
  const end = next.local_end.slice(0, 10);
  if (form.all_day) return { ...off, start_date: start, end_date: addDays(end, -1) };
  return {
    ...off,
    start_date: start,
    start_time: next.local_start.slice(11, 16),
    end_date: end,
    end_time: next.local_end.slice(11, 16),
  };
}

/**
 * Events API: browse dates, open an event, reply, report, publish.
 *
 * Failures surface as two classes: `EventGone` (a 404 on a route under one
 * event) and `EventRequestError` (everything else, by `kind`).
 */
import axios from 'axios';
import apiClient from '../utils/httpClient';
import { httpErrorMessage } from '../utils/httpError';
import { API_ORIGIN } from '@/config/api';
import type {
  DateCard,
  DateInput,
  EventDateRow,
  EventDetail,
  EventFilters,
  EventInput,
  EventOptions,
  EventPage,
  MemberCard,
  Reply,
  ReportReason,
  ThreadError,
} from '../types/events';

const EVENTS = '/api/v1/events/';
/** A 10 MB photo takes longer than the client's 30 seconds on a weak connection. */
const COVER_TIMEOUT_MS = 180_000;

export class EventGone extends Error {
  constructor() {
    super("This event isn't available.");
    this.name = 'EventGone';
  }
}

export type EventErrorKind = 'offline' | 'server' | 'rate_limited' | 'refused';

interface EventErrorDetails {
  status?: number;
  code?: string;
  field?: string | null;
  fields?: Record<string, string>;
}

export class EventRequestError extends Error {
  readonly kind: EventErrorKind;
  /** The HTTP status when the server answered (absent offline). */
  readonly status?: number;
  readonly code?: string;
  /** The input an event rule refused. */
  readonly field?: string | null;
  /** The first message for each input, by name ("repeat.until"). */
  readonly fields: Record<string, string>;

  constructor(kind: EventErrorKind, message: string, details: EventErrorDetails = {}) {
    super(message);
    this.name = 'EventRequestError';
    this.kind = kind;
    this.status = details.status;
    this.code = details.code;
    this.field = details.field;
    this.fields = details.fields ?? {};
  }
}

/** The first message of each input. A nested input's name is dotted. */
function firstMessages(errors: unknown, prefix = ''): Record<string, string> {
  const found: Record<string, string> = {};
  if (!errors || typeof errors !== 'object') return found;
  for (const [key, value] of Object.entries(errors)) {
    // A bare string under `detail` is the whole request's message, not an input's.
    if (!prefix && key === 'detail' && typeof value === 'string') continue;
    const name = prefix + key;
    const first: unknown = Array.isArray(value) ? value[0] : value;
    if (typeof first === 'string') found[name] = first;
    else Object.assign(found, firstMessages(first, `${name}.`));
  }
  return found;
}

function translateError(error: unknown, underEvent: boolean): unknown {
  if (!axios.isAxiosError(error) || axios.isCancel(error)) return error;
  const response = error.response;
  if (!response) {
    return new EventRequestError('offline', 'Check your connection and try again.');
  }
  const { status } = response;
  if (status === 404 && underEvent) return new EventGone();
  const body = (response.data ?? {}) as { code?: string; field?: string | null; errors?: unknown };
  const details = {
    status,
    code: body.code,
    field: body.field,
    fields: firstMessages(body.errors),
  };
  if (status === 429) {
    return new EventRequestError('rate_limited', 'Too many requests. Try again later.', details);
  }
  if (status >= 500) {
    return new EventRequestError('server', 'Something went wrong. Try again.', details);
  }
  return new EventRequestError('refused', httpErrorMessage(response.data, status), details);
}

async function call<T>(request: Promise<{ data: T }>, underEvent = true): Promise<T> {
  try {
    return (await request).data;
  } catch (error) {
    throw translateError(error, underEvent);
  }
}

function parseUrl(url: string): URL | null {
  try {
    return new URL(url);
  } catch {
    return null;
  }
}

/** A page's `next` rebuilt on our own API, or a refusal if it points elsewhere. */
function nextUrl(next: string): string {
  const { origin, pathname, search } = parseUrl(next) ?? {};
  if (origin !== new URL(API_ORIGIN).origin || !pathname?.startsWith(EVENTS)) {
    throw new EventRequestError('refused', 'The next page could not be loaded.');
  }
  return `${API_ORIGIN}${pathname}${search}`;
}

const eventUrl = (slug: string, action = '') => `${EVENTS}${encodeURIComponent(slug)}/${action}`;
const dateUrl = (slug: string, date: string, action: string) =>
  eventUrl(slug, `dates/${encodeURIComponent(date)}/${action}`);

export const eventsService = {
  options(): Promise<EventOptions> {
    return call(apiClient.get<EventOptions>(`${EVENTS}options/`), false);
  },

  /** `next` already carries the filters. */
  async list(filters: EventFilters, next?: string): Promise<EventPage<DateCard>> {
    const { when, category, city, mine } = filters;
    const request = next
      ? apiClient.get<EventPage<DateCard>>(nextUrl(next))
      : apiClient.get<EventPage<DateCard>>(EVENTS, { params: { when, category, city, mine } });
    return call(request, false);
  },

  /** One event's upcoming dates, cancelled ones too, each with `can_restore`. */
  async datesOf(slug: string, next?: string): Promise<EventPage<DateCard>> {
    const request = next
      ? apiClient.get<EventPage<DateCard>>(nextUrl(next))
      : apiClient.get<EventPage<DateCard>>(EVENTS, { params: { when: 'upcoming', event: slug } });
    // The list answers an unknown event with no rows, so a 404 is a bad cursor.
    return call(request, false);
  },

  /** `date` is a uuid to list even if it lies past the page's limits. */
  async get(slug: string, date?: string | null): Promise<EventDetail> {
    // That address answers with the list's options, not an event.
    if (slug === 'options') throw new EventGone();
    return call(
      apiClient.get<EventDetail>(eventUrl(slug), { params: { date: date ?? undefined } })
    );
  },

  /**
   * The same `key` again answers with the event it first made. It must be a UUID.
   * With `forum`, a forum's slug, its thread is started too. A forum the member
   * may not post in is a 400, and nothing is published. When the thread fails
   * after that, the event stands and `thread_error` says why.
   */
  create(
    body: EventInput,
    key: string,
    forum?: string
  ): Promise<EventDetail & { thread_error: ThreadError | null }> {
    const headers = { 'Idempotency-Key': key };
    // The server refuses an empty `forum`: none asked for is no `forum` at all.
    const data = forum ? { ...body, forum } : body;
    return call(
      apiClient.post<EventDetail & { thread_error: ThreadError | null }>(EVENTS, data, {
        headers,
      }),
      false
    );
  },

  /** Starts the forum thread of an event that has none. `forum` is a forum's slug. */
  startThread(slug: string, forum: string): Promise<EventDetail> {
    return call(apiClient.post<EventDetail>(eventUrl(slug, 'thread/'), { forum }));
  },

  /** Sends only what is to change: the rest stays as the event has it by then. */
  update(slug: string, changes: Partial<EventInput>): Promise<EventDetail> {
    return call(apiClient.patch<EventDetail>(eventUrl(slug), changes));
  },

  /**
   * Changes one date of a repeating event. Times are "09:00" in the event's zone.
   * One sent alone may not newly push the date past midnight, so send only what
   * changed.
   */
  updateDate(slug: string, date: string, changes: DateInput): Promise<EventDateRow> {
    return call(apiClient.patch<EventDateRow>(dateUrl(slug, date, ''), changes));
  },

  cancel(slug: string): Promise<EventDetail> {
    return call(apiClient.post<EventDetail>(eventUrl(slug, 'cancel/')));
  },

  /** Of an event that does not repeat, its own date is the whole event. */
  cancelDate(slug: string, date: string): Promise<EventDetail> {
    return call(apiClient.post<EventDetail>(dateUrl(slug, date, 'cancel/')));
  },

  /** With the dates cancelled with it. One cancelled before that stays cancelled. */
  restore(slug: string): Promise<EventDetail> {
    return call(apiClient.post<EventDetail>(eventUrl(slug, 'restore/')));
  },

  /** At the times the event has by now, unless the date had its own. */
  restoreDate(slug: string, date: string): Promise<EventDetail> {
    return call(apiClient.post<EventDetail>(dateUrl(slug, date, 'restore/')));
  },

  /** Replaces the photo there is. */
  setCover(slug: string, file: File): Promise<EventDetail> {
    const form = new FormData();
    form.append('image', file);
    return call(
      apiClient.put<EventDetail>(eventUrl(slug, 'cover/'), form, {
        // Not the client's JSON default, which would stringify the form; axios
        // drops this header so that the browser adds the boundary.
        headers: { 'Content-Type': 'multipart/form-data' },
        timeout: COVER_TIMEOUT_MS,
      })
    );
  },

  removeCover(slug: string): Promise<EventDetail> {
    return call(apiClient.delete<EventDetail>(eventUrl(slug, 'cover/')));
  },

  /** `null` withdraws the reply. */
  reply(
    slug: string,
    date: string,
    reply: Reply | null
  ): Promise<{ attending_count: number; my_reply: Reply | null }> {
    const url = dateUrl(slug, date, 'attendance/');
    return call(reply ? apiClient.put(url, { status: reply }) : apiClient.delete(url));
  },

  /** Signed-in members only. */
  async attendees(slug: string, date: string, next?: string): Promise<EventPage<MemberCard>> {
    const url = next ? nextUrl(next) : dateUrl(slug, date, 'attendees/');
    return call(apiClient.get<EventPage<MemberCard>>(url));
  },

  async report(slug: string, reason: ReportReason, detail: string): Promise<void> {
    await call(apiClient.post(eventUrl(slug, 'report/'), { reason, detail }));
  },

  /** A file to download: one date, or every date that has not ended. */
  calendarUrl(slug: string, date?: string): string {
    const query = date ? `?date=${encodeURIComponent(date)}` : '';
    return `${API_ORIGIN}${eventUrl(slug, 'calendar.ics')}${query}`;
  },
};

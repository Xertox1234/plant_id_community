/**
 * Events API shapes. Field names are the backend serializers' own
 * (backend/packages/wagtail_events/wagtail_events/api/serializers.py).
 */

export type Reply = 'attending' | 'not_attending';

export type ReportReason = 'spam' | 'wrong_info' | 'unsafe' | 'other';

export interface EventCategory {
  slug: string;
  name: string;
}

/** Pages show `username`. A deleted member's is "[deleted]". */
export interface MemberCard {
  username: string;
  display_name: string;
  avatar_url: string | null;
}

export interface EventDateRow {
  uuid: string;
  /** Instants, in UTC. */
  starts_at: string;
  ends_at: string;
  /**
   * Wall time in the event's zone, "2026-12-26T09:00". An all-day event ends at
   * midnight after its last day.
   */
  local_start: string;
  local_end: string;
  /** The day in the event's schedule, "2026-12-26". */
  local_date: string;
  cancelled: boolean;
  note: string;
  attending_count: number;
  my_reply: Reply | null;
  /** Always sent on an event's page; in a list, only when it is one event's dates. */
  can_restore?: boolean;
}

export interface EventSummary {
  slug: string;
  title: string;
  cover_url: string | null;
  category: EventCategory;
  venue_name: string;
  city: string;
  region: string;
  country: string;
  /** Online only: there is no place to travel to. */
  is_online: boolean;
  /** An IANA zone name. */
  timezone: string;
  all_day: boolean;
  status: 'live' | 'cancelled';
  /** "Every Saturday until Oct 30, 2027", or empty. */
  repeat_text: string;
  host: MemberCard;
}

/**
 * The event's forum thread. The host alone is told `available` (there is none
 * yet), `pending` (awaiting a moderator) or `hidden`.
 */
export type Discussion =
  | { state: 'open'; url: string; place: string; replies: number }
  | { state: 'available' | 'pending' | 'hidden' };

/** Why an event was published without the thread asked for. */
export interface ThreadError {
  code: 'rate_limited' | 'not_live' | 'event_over' | 'too_long' | 'failed';
  message: string;
}

/** An event as its forum thread shows it. */
export interface ThreadEventDetails extends EventSummary {
  /** Every date is over. */
  ended: boolean;
  next_date: EventDateRow | null;
  /** The latest date that was on and is over; may be null when `ended`. */
  last_date: EventDateRow | null;
}

/** The `event` of a forum topic that was started for one. */
export type ThreadEvent = { status: 'removed' } | ThreadEventDetails;

/** One row of the list: a date, with its event. */
export interface DateCard extends EventDateRow {
  event: EventSummary;
}

export interface EventRepeat {
  /** Every 1 or 2 weeks. */
  interval: number;
  /** Monday is 0. */
  weekdays: number[];
  until: string;
}

export interface EventDetail extends EventSummary {
  address: string;
  description: string;
  online_url: string;
  external_url: string;
  repeat: EventRepeat | null;
  start_date: string;
  /** "09:00"; null for an all-day event, like `end_time`. */
  start_time: string | null;
  /** For an all-day event, the last day, inclusive. */
  end_date: string;
  end_time: string | null;
  can_edit: boolean;
  can_restore: boolean;
  /** What cancelling would reach; null unless the viewer may cancel. */
  cancel_scope: { dates: number; people: number } | null;
  has_reported: boolean;
  next_date: EventDateRow | null;
  /** The first 60; `upcoming_dates_count` has the full number. */
  upcoming_dates: EventDateRow[];
  upcoming_dates_count: number;
  /** The last 10, newest first. */
  past_dates: EventDateRow[];
  /** Null when there is no thread and this viewer cannot start one. */
  discussion: Discussion | null;
}

/** What a host sends to publish an event. Every input, empty where it does not apply. */
export interface EventInput {
  title: string;
  description: string;
  /** A category's slug. */
  category: string;
  venue_name: string;
  address: string;
  city: string;
  region: string;
  country: string;
  online_url: string;
  external_url: string;
  timezone: string;
  all_day: boolean;
  start_date: string;
  start_time: string | null;
  /** For an all-day event, the last day, inclusive. */
  end_date: string;
  end_time: string | null;
  repeat: EventRepeat | null;
}

/** What a host can change about one date of a repeating event. */
export interface DateInput {
  start_time?: string;
  end_time?: string;
  note?: string;
}

export interface EventCountry {
  code: string;
  name: string;
  regions: { code: string; name: string }[];
}

export interface EventOptions {
  can_create: boolean;
  has_hosted: boolean;
  categories: EventCategory[];
  countries: EventCountry[];
  /** `key` is the `city` filter's value; cities can share a name, so never filter by `label`. */
  cities: { key: string; label: string }[];
}

export interface EventFilters {
  when: 'upcoming' | 'past';
  /** A category's slug. */
  category?: string;
  /** A city's `key`. */
  city?: string;
  mine?: 'attending' | 'hosting';
}

/** A cursor page; `next` is an absolute URL. */
export interface EventPage<T> {
  results: T[];
  next: string | null;
}

/** How an event opened from the list keeps the rows behind it right, without a new load. */
export interface EventsOutletContext {
  patchRow: (uuid: string, partial: Partial<EventDateRow>) => void;
  /** Takes out one date that is gone, or without a `uuid` every date of the event. */
  removeRows: (slug: string, uuid?: string) => void;
  /** For the dates the event now has as cancelled. */
  cancelRows: (event: EventDetail) => void;
  /** Changes what every date of an event has in common, such as its photo. */
  patchEvent: (slug: string, partial: Partial<EventSummary>) => void;
  /** Asks for the rows again, unseen, for dates that belong in the list once more. */
  refresh: () => Promise<void>;
}

/** The history state of an event, or of the create form, opened from the list. */
export interface OpenedFromList {
  /** The list's query string, empty when unfiltered. */
  list: string;
  /** Opened on a wide screen, beside the list. */
  panel?: boolean;
}

/** The history state of an event its host has just published. */
export interface JustPublished {
  published: true;
  /** Only when the thread asked for was not started: why, and the forum picked for it. */
  thread?: { error: ThreadError; forum: string };
}

/**
 * The history state of an event that has just been edited: its details were
 * saved, only its photo changed (which is still being sent), or nothing did.
 */
export interface JustEdited {
  edited: 'saved' | 'photo' | 'nothing';
}

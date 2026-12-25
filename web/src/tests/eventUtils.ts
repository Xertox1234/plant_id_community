/** Events for tests: a weekly market in Calgary, whose next date is Dec 26, 2026. */
import type { EventDateRow, ThreadEventDetails } from '../types/events';

/** 9 AM to 3 PM in Calgary on `day`, which is also its uuid. */
export const createEventDate = (
  day: string,
  overrides: Partial<EventDateRow> = {}
): EventDateRow => ({
  uuid: day,
  starts_at: `${day}T15:00:00Z`,
  ends_at: `${day}T21:00:00Z`,
  local_start: `${day}T09:00`,
  local_end: `${day}T15:00`,
  local_date: day,
  cancelled: false,
  note: '',
  attending_count: 18,
  my_reply: null,
  ...overrides,
});

export const createThreadEvent = (
  overrides: Partial<ThreadEventDetails> = {}
): ThreadEventDetails => ({
  slug: 'riverside-market-a1b2c3',
  title: 'Riverside Farmers Market',
  cover_url: null,
  category: { slug: 'farmers-market', name: 'Farmers market' },
  venue_name: 'Riverside Community Hall',
  city: 'Calgary',
  region: 'AB',
  country: 'CA',
  is_online: false,
  timezone: 'America/Edmonton',
  all_day: false,
  status: 'live',
  repeat_text: 'Every Saturday until Apr 24, 2027',
  host: { username: 'riverside_market', display_name: 'Rita Rivers', avatar_url: null },
  ended: false,
  next_date: createEventDate('2026-12-26'),
  last_date: null,
  ...overrides,
});

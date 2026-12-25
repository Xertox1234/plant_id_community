import { describe, expect, it } from 'vitest';
import { addAllDates, placeText, shownDate } from './eventRows';
import type { EventDateRow, EventDetail } from '../types/events';

const row = (day: number, over: Partial<EventDateRow> = {}) =>
  ({
    uuid: `d${day}`,
    starts_at: new Date(Date.UTC(2027, 0, day)).toISOString(),
    ...over,
  }) as EventDateRow;
const event = (over: Partial<EventDetail>) =>
  ({
    status: 'live',
    next_date: null,
    upcoming_dates: [],
    upcoming_dates_count: 0,
    past_dates: [],
    ...over,
  }) as EventDetail;

describe('shownDate', () => {
  const past = [row(2), row(1)];

  it('opens a cancelled event on its first date to come', () => {
    const off = event({ status: 'cancelled', upcoming_dates: [row(8), row(9)], past_dates: past });
    expect(shownDate(off, null)?.uuid).toBe('d8');
    expect(shownDate(off, 'd1')?.uuid).toBe('d1');
  });

  it('opens a cancelled event with none to come on its newest past date', () => {
    expect(shownDate(event({ status: 'cancelled', past_dates: past }), null)?.uuid).toBe('d2');
  });
});

describe('addAllDates', () => {
  it('fills the gap before a far date, in order and once each, keeping newer rows', () => {
    const mine = row(1, { my_reply: 'attending' });
    const loaded = event({ upcoming_dates: [mine, row(5)], upcoming_dates_count: 5 });
    const all = addAllDates(
      loaded,
      [1, 2, 3, 4, 5].map((day) => row(day))
    );
    expect(all.upcoming_dates.map((d) => d.uuid)).toEqual(['d1', 'd2', 'd3', 'd4', 'd5']);
    expect(all.upcoming_dates[0]).toBe(mine);
    expect(all.upcoming_dates_count).toBe(5);
  });
});

describe('placeText', () => {
  it('names the venue, city and region, as far as they are known', () => {
    const place = { venue_name: 'Station Hall', city: 'Calgary', region: 'AB' };
    expect(placeText(place)).toBe('Station Hall, Calgary, AB');
    expect(placeText({ ...place, venue_name: '', region: '' })).toBe('Calgary');
    expect(placeText({ venue_name: '', city: '', region: '' })).toBe('');
  });
});

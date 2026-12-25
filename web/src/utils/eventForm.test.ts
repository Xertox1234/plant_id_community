import { describe, expect, it } from 'vitest';
import {
  changedBody,
  check,
  emptyForm,
  fromEvent,
  moveStart,
  repeatPreview,
  shownFields,
  stopRepeat,
  toBody,
  type EventFormState,
} from './eventForm';
import type { EventDateRow, EventDetail } from '../types/events';

const NOW = new Date('2026-12-25T03:00:00Z');

/** Northside Winter Market: Saturday Jan 9, 2027, 9 AM to 3 PM. */
const form = (over: Partial<EventFormState> = {}): EventFormState => ({
  ...emptyForm(NOW, 'America/Los_Angeles'),
  title: 'Northside Winter Market',
  category: 'farmers-market',
  start_date: '2027-01-09',
  start_time: '09:00',
  end_date: '2027-01-09',
  end_time: '15:00',
  venue_name: 'Northside Curling Club',
  address: '305 Northside Drive',
  city: 'Calgary',
  region: 'AB',
  country: 'CA',
  ...over,
});
const weekly = (over: Partial<EventFormState> = {}) =>
  form({ repeats: true, interval: 1, weekdays: [5], until: '2027-05-08', ...over });

describe('emptyForm', () => {
  it('starts tomorrow by the calendar of the zone', () => {
    // Already Dec 25 in UTC, still Dec 24 in Los Angeles.
    expect(emptyForm(NOW, 'America/Los_Angeles')).toMatchObject({
      timezone: 'America/Los_Angeles',
      start_date: '2026-12-25',
      end_date: '2026-12-25',
      repeats: false,
      place: 'in_person',
      category: '',
    });
    expect(emptyForm(NOW, 'Asia/Tokyo').start_date).toBe('2026-12-26');
  });

  it('takes the country from the zone', () => {
    expect(emptyForm(NOW, 'America/Toronto').country).toBe('CA');
    expect(emptyForm(NOW, 'America/Chicago').country).toBe('US');
    expect(emptyForm(NOW, 'America/Mexico_City').country).toBe('MX');
  });

  it('leaves the country to the host where the zone does not tell', () => {
    for (const zone of ['America/Detroit', 'America/Boise', 'America/Monterrey', 'Asia/Tokyo']) {
      expect(emptyForm(NOW, zone).country).toBe('');
    }
    expect(check(emptyForm(NOW, 'America/Detroit')).country).toBe('Pick a country.');
  });

  it('asks for a zone when the browser has none', () => {
    const empty = emptyForm(NOW, '');
    expect(empty.start_date).toBe('2026-12-26');
    expect(check(empty).timezone).toBe('Pick a time zone.');
  });
});

describe('toBody', () => {
  it('a single event', () => {
    expect(toBody(form({ title: '  Northside Winter Market ' }))).toEqual({
      title: 'Northside Winter Market',
      description: '',
      category: 'farmers-market',
      venue_name: 'Northside Curling Club',
      address: '305 Northside Drive',
      city: 'Calgary',
      region: 'AB',
      country: 'CA',
      online_url: '',
      external_url: '',
      timezone: 'America/Los_Angeles',
      all_day: false,
      start_date: '2027-01-09',
      start_time: '09:00',
      end_date: '2027-01-09',
      end_time: '15:00',
      repeat: null,
    });
  });

  it('an all-day event has no times', () => {
    expect(toBody(form({ all_day: true, end_date: '2027-01-12' }))).toMatchObject({
      all_day: true,
      start_time: null,
      end_date: '2027-01-12',
      end_time: null,
    });
  });

  it('every week, and every two weeks on two days in order', () => {
    expect(toBody(weekly()).repeat).toEqual({ interval: 1, weekdays: [5], until: '2027-05-08' });
    expect(toBody(weekly({ interval: 2, weekdays: [5, 2] })).repeat).toEqual({
      interval: 2,
      weekdays: [2, 5],
      until: '2027-05-08',
    });
  });

  it('sends only the chosen side of in person or online', () => {
    const both = { online_url: 'https://meet.example.com/a' };
    expect(toBody(form(both)).online_url).toBe('');
    expect(toBody(form({ ...both, place: 'online' }))).toMatchObject({
      online_url: 'https://meet.example.com/a',
      venue_name: '',
      address: '',
      city: '',
      region: '',
      country: '',
    });
  });

  it('completes a web address typed without https://', () => {
    expect(toBody(form({ external_url: ' example.com/shop ' })).external_url).toBe(
      'https://example.com/shop'
    );
    expect(toBody(form({ external_url: 'http://example.com' })).external_url).toBe(
      'http://example.com'
    );
  });
});

describe('fromEvent', () => {
  const body = {
    title: 'Riverside Farmers Market',
    description: 'Thirty growers.\n\nFree parking.',
    venue_name: 'Riverside Hall',
    address: '1180 Bow Trail',
    city: 'Calgary',
    region: 'AB',
    country: 'CA',
    online_url: '',
    external_url: 'https://example.com/',
    timezone: 'America/Edmonton',
    all_day: false,
    start_date: '2026-12-19',
    start_time: '09:00',
    end_date: '2026-12-19',
    end_time: '15:00',
    repeat: { interval: 1, weekdays: [5], until: '2027-04-24' },
  };
  const online = { venue_name: '', address: '', city: '', region: '', country: '' };
  const cases: [string, object][] = [
    ['a weekly event', {}],
    ['a single event', { repeat: null }],
    ['an all-day event', { all_day: true, start_time: null, end_time: null, repeat: null }],
    ['an online event', { ...online, online_url: 'https://meet.example.com/a' }],
    ['one both in person and online', { online_url: 'https://meet.example.com/a' }],
  ];
  it.each(cases)('gives back what the event has: %s', (_name, over) => {
    const saved = { ...body, ...over };
    const event = {
      ...saved,
      category: { slug: 'farmers-market', name: 'Farmers market' },
      is_online: saved.online_url !== '' && saved.city === '',
    } as EventDetail;
    expect(toBody(fromEvent(event))).toEqual({ ...saved, category: 'farmers-market' });
    expect(check(fromEvent(event))).toEqual({});
  });
});

describe('repeatPreview', () => {
  it('counts by the calendar, first and last date included', () => {
    expect(repeatPreview(weekly())).toBe('18 Saturdays, from Jan 9 to May 8');
  });

  it('counts two weekdays every other week, from the week of the first date', () => {
    // Weeks of Jan 4, Jan 18 and Feb 1: Sat 9; Wed 20, Sat 23; Wed Feb 3, Sat 6.
    const two = weekly({ interval: 2, weekdays: [2, 5], until: '2027-02-06' });
    expect(repeatPreview(two)).toBe('5 dates, from Jan 9 to Feb 6');
    expect(repeatPreview({ ...two, until: '2027-02-05' })).toBe('4 dates, from Jan 9 to Feb 3');
  });

  it('names the last date there is, not the day the repeat ends', () => {
    expect(repeatPreview(weekly({ until: '2027-01-22' }))).toBe(
      '2 Saturdays, from Jan 9 to Jan 16'
    );
  });

  it('gives the year where it changes, and one date alone', () => {
    expect(repeatPreview(weekly({ until: '2028-01-08' }))).toBe(
      '53 Saturdays, from Jan 9, 2027 to Jan 8, 2028'
    );
    expect(repeatPreview(weekly({ until: '2027-01-10' }))).toBe('1 Saturday, Jan 9');
  });

  it('says nothing while the rule is not one that can be sent', () => {
    expect(repeatPreview(form())).toBe('');
    expect(repeatPreview(weekly({ until: '' }))).toBe('');
    expect(repeatPreview(weekly({ weekdays: [4] }))).toBe('');
    expect(repeatPreview(weekly({ until: '2029-01-01' }))).toBe('');
    expect(repeatPreview(weekly({ start_date: '0202-01-09' }))).toBe('');
  });
});

describe('check', () => {
  it('finds nothing wrong with a full form', () => {
    expect(check(form())).toEqual({});
    expect(check(weekly())).toEqual({});
    expect(check(form({ place: 'online', online_url: 'example.com/a', city: '' }))).toEqual({});
  });

  it('a missing name and category', () => {
    expect(check(form({ title: '  ', category: '' }))).toEqual({
      title: 'Give your event a name.',
      category: 'Pick a category.',
    });
  });

  it('an end before the start, on whichever input is wrong', () => {
    expect(check(form({ end_time: '08:00' }))).toEqual({
      end_time: 'The end is before the start.',
    });
    expect(check(form({ end_time: '09:00' }))).toEqual({
      end_time: 'The end must be after the start.',
    });
    expect(check(form({ end_date: '2027-01-08' }))).toEqual({
      end_date: 'The end is before the start.',
    });
    expect(check(form({ all_day: true, end_date: '2027-01-08' }))).toHaveProperty('end_date');
    expect(check(form({ all_day: true }))).toEqual({});
  });

  it('missing dates, and times unless it lasts all day', () => {
    const blank = { start_date: '', start_time: '', end_time: '' };
    expect(Object.keys(check(form(blank)))).toEqual(['start_date', 'start_time', 'end_time']);
    expect(Object.keys(check(form({ ...blank, all_day: true })))).toEqual(['start_date']);
    expect(check(form({ start_date: '0027-01-09' }))).toHaveProperty('start_date');
  });

  it('60 days at most, the last day of an all-day event included', () => {
    expect(check(form({ end_date: '2027-03-10', end_time: '09:00' }))).toEqual({});
    expect(check(form({ end_date: '2027-03-10', end_time: '09:01' }))).toHaveProperty('end_date');
    expect(check(form({ all_day: true, end_date: '2027-03-09' }))).toEqual({});
    expect(check(form({ all_day: true, end_date: '2027-03-10' }))).toHaveProperty('end_date');
  });

  it('24 hours at most for each date of a repeat', () => {
    const night = { end_date: '2027-01-10', end_time: '09:00' };
    expect(check(weekly(night))).toEqual({});
    expect(check(weekly({ ...night, end_time: '09:01' }))).toHaveProperty('end_date');
    expect(check(weekly({ all_day: true, end_date: '2027-01-10' }))).toHaveProperty('end_date');
  });

  it('a first date that is not one of the repeat days', () => {
    expect(check(weekly({ weekdays: [4] }))).toEqual({
      start_date: 'This is a Saturday, which isn’t one of the repeat days.',
    });
  });

  it('no repeat days, and no last date', () => {
    expect(check(weekly({ weekdays: [], until: '' }))).toEqual({
      'repeat.weekdays': 'Pick at least one day.',
      'repeat.until': 'Pick the last date.',
    });
  });

  it('a last date before the first, or more than 12 months after it', () => {
    expect(check(weekly({ until: '2027-01-08' }))).toHaveProperty(['repeat.until']);
    expect(check(weekly({ until: '2028-01-09' }))).toEqual({});
    expect(check(weekly({ until: '2028-01-10' }))).toEqual({
      'repeat.until': 'An event can repeat for up to 12 months.',
    });
    // A year after Feb 29 is Feb 28, as on the server.
    const leap = { start_date: '2028-02-29', end_date: '2028-02-29', weekdays: [1] };
    expect(check(weekly({ ...leap, until: '2029-02-28' }))).toEqual({});
    expect(check(weekly({ ...leap, until: '2029-03-01' }))).toHaveProperty(['repeat.until']);
  });

  it('a city needs its region: two can share a name', () => {
    expect(check(form({ venue_name: '', city: ' ', region: '', country: '' }))).toEqual({
      venue_name: 'Say where it takes place.',
      city: 'Add the city.',
      // The country first: it decides what there is to pick from.
      country: 'Pick a country.',
    });
    expect(check(form({ region: '' }))).toEqual({ region: 'Pick a province or state.' });
  });

  it('a link to join only online, and links that can be opened', () => {
    expect(check(form({ place: 'online', city: '' }))).toEqual({
      online_url: 'Add the link people join with.',
    });
    expect(check(form({ place: 'online', online_url: 'javascript:alert(1)' }))).toHaveProperty(
      'online_url'
    );
    expect(check(form({ external_url: 'two words' }))).toHaveProperty('external_url');
    expect(check(form({ online_url: 'two words' }))).toEqual({});
  });
});

describe('check: long links', () => {
  it('counts what is sent, https:// included', () => {
    const link = (length: number) => `example.com/${'a'.repeat(length - 12)}`;
    expect(check(form({ external_url: link(492) }))).toEqual({});
    expect(check(form({ external_url: link(493) }))).toEqual({
      external_url: 'This link is too long. Use one of up to 500 characters.',
    });
    expect(check(form({ place: 'online', online_url: link(493) }))).toHaveProperty('online_url');
  });
});

describe('shownFields', () => {
  it('follows what is switched on', () => {
    expect(shownFields(form())).not.toContain('repeat.until');
    expect(shownFields(weekly())).toContain('repeat.until');
    expect(shownFields(form({ all_day: true }))).not.toContain('start_time');
    expect(shownFields(form({ place: 'online' }))).not.toContain('city');
    expect(shownFields(form())).not.toContain('online_url');
  });
});

describe('moveStart', () => {
  it('moves the end along and the repeat day with it', () => {
    const night = weekly({ end_date: '2027-01-10' });
    expect(moveStart(night, '2027-01-15', '2027-01-09')).toMatchObject({
      start_date: '2027-01-15',
      end_date: '2027-01-16',
      weekdays: [4],
    });
  });

  it('keeps repeat days the host chose', () => {
    const chosen = weekly({ weekdays: [2, 5] });
    expect(moveStart(chosen, '2027-01-13', '2027-01-09').weekdays).toEqual([2, 5]);
  });

  it('leaves the end alone while a date is half typed', () => {
    expect(moveStart(form(), '0002-01-15', '2027-01-09')).toMatchObject({
      start_date: '0002-01-15',
      end_date: '2027-01-09',
    });
  });
});

describe('changedBody', () => {
  const changed = (from: EventFormState, over: Partial<EventFormState>) =>
    changedBody(toBody(from), toBody({ ...from, ...over }));
  it('is empty when nothing changed, spaces around a text included', () => {
    expect(changed(weekly(), {})).toEqual({});
    expect(changed(form(), { title: ' Northside Winter Market ' })).toEqual({});
  });

  it('a text goes alone', () => {
    expect(changed(weekly(), { title: 'Swap' })).toEqual({ title: 'Swap' });
    expect(changed(weekly(), { external_url: 'example.com', category: 'other' })).toEqual({
      external_url: 'https://example.com',
      category: 'other',
    });
  });

  it('a time, a zone or an address goes alone: the rest may be someone else’s by now', () => {
    expect(changed(weekly(), { end_time: '16:00' })).toEqual({ end_time: '16:00' });
    expect(changed(weekly(), { timezone: 'America/Toronto' })).toEqual({
      timezone: 'America/Toronto',
    });
    expect(changed(form(), { address: '1 Main Street' })).toEqual({ address: '1 Main Street' });
  });

  it('all day on takes the times away, and off brings both', () => {
    expect(changed(form(), { all_day: true })).toEqual({
      all_day: true,
      start_time: null,
      end_time: null,
    });
    expect(changed(form({ all_day: true }), { all_day: false })).toEqual({
      all_day: false,
      start_time: '09:00',
      end_time: '15:00',
    });
  });

  it('online clears the place, and in person clears the link', () => {
    const online = form({ place: 'online', online_url: 'https://a.example' });
    expect(changedBody(toBody(form()), toBody(online))).toEqual({
      venue_name: '',
      address: '',
      city: '',
      region: '',
      country: '',
      online_url: 'https://a.example',
    });
    expect(changedBody(toBody(online), toBody(form()))).toEqual({
      venue_name: 'Northside Curling Club',
      address: '305 Northside Drive',
      city: 'Calgary',
      region: 'AB',
      country: 'CA',
      online_url: '',
    });
  });

  it('a repeat goes whole, and without the first date', () => {
    const repeat = { interval: 1, weekdays: [5], until: '2027-04-24' };
    expect(changed(weekly(), { until: '2027-04-24' })).toEqual({ repeat });
    expect(changed(weekly(), { repeats: false })).toEqual({ repeat: null });
    expect(changed(form(), { repeats: true, weekdays: [5], until: '2027-04-24' })).toEqual({
      repeat,
    });
  });
});

describe('stopRepeat', () => {
  const next = (day: string, start = '09:00', end = '15:00', endDay = day) =>
    ({
      local_date: day,
      local_start: `${day}T${start}`,
      local_end: `${endDay}T${end}`,
    }) as EventDateRow;
  const running = weekly({ start_date: '2026-12-19', end_date: '2026-12-19' });

  it('moves a first date that is over to the next one, which is the one that stays', () => {
    expect(stopRepeat(running, running, next('2026-12-26'))).toMatchObject({
      repeats: false,
      start_date: '2026-12-26',
      start_time: '09:00',
      end_date: '2026-12-26',
      end_time: '15:00',
    });
  });

  it('keeps the times that date has of its own', () => {
    expect(
      stopRepeat(running, running, next('2026-12-26', '20:00', '02:00', '2026-12-27'))
    ).toMatchObject({
      start_date: '2026-12-26',
      start_time: '20:00',
      end_date: '2026-12-27',
      end_time: '02:00',
    });
  });

  it('keeps what the host has already put in', () => {
    const later = { ...running, start_time: '10:00' };
    expect(stopRepeat(later, running, next('2026-12-26', '08:00', '14:00'))).toMatchObject({
      start_date: '2026-12-26',
      start_time: '10:00',
      end_time: '15:00',
    });
    const moved = { ...running, start_date: '2027-02-06', end_date: '2027-02-06' };
    expect(stopRepeat(moved, running, next('2026-12-26'))).toEqual({ ...moved, repeats: false });
  });

  it('an all-day date ends on its last day, not at the midnight after it', () => {
    const allDay = { ...running, all_day: true };
    expect(
      stopRepeat(allDay, allDay, next('2026-12-26', '00:00', '00:00', '2026-12-27'))
    ).toMatchObject({ start_date: '2026-12-26', end_date: '2026-12-26' });
  });

  it('with no date to come, only turns it off', () => {
    expect(stopRepeat(running, running, null)).toEqual({ ...running, repeats: false });
  });
});

describe('the forum thread', () => {
  it('is off for a new event, and its forum is asked for only when it is on', () => {
    expect(emptyForm(NOW, '')).toMatchObject({ thread: false, forum: '' });
    expect(check(form())).toEqual({});
    expect(check(form({ thread: true }))).toEqual({ forum: 'Pick a forum for the thread.' });
    expect(check(form({ thread: true, forum: 'local-meetups' }))).toEqual({});
    expect(shownFields(form())).not.toContain('forum');
    expect(shownFields(form({ thread: true })).at(-1)).toBe('forum');
  });

  it('is no part of what is sent of the event itself, so it cannot change the key', () => {
    expect(toBody(form({ thread: true, forum: 'local-meetups' }))).toEqual(toBody(form()));
  });
});

import { afterEach, describe, expect, it, vi } from 'vitest';
import type { DateCard, EventSummary } from '../types/events';
import {
  cardTime,
  dayHeading,
  dayKey,
  dayText,
  dayTile,
  isHappeningNow,
  timeText,
  timeWithZone,
  zoneNote,
} from './eventDates';

/** Node re-reads TZ when it is assigned, so this moves the browser's zone. */
const browserIn = (zone: string) => vi.stubEnv('TZ', zone);
afterEach(() => {
  vi.unstubAllEnvs();
});

const event = (over: Partial<EventSummary> = {}): EventSummary => ({
  slug: 'riverside-market-a1b2c3',
  title: 'Riverside Farmers Market',
  cover_url: null,
  category: { slug: 'farmers-market', name: 'Farmers market' },
  venue_name: 'Riverside Hall',
  city: 'Calgary',
  region: 'AB',
  country: 'CA',
  is_online: false,
  timezone: 'America/Edmonton',
  all_day: false,
  status: 'live',
  repeat_text: '',
  host: { username: 'riverside_market', display_name: 'riverside_market', avatar_url: null },
  ...over,
});

const row = (over: Partial<DateCard>, ev: EventSummary): DateCard => ({
  uuid: '11111111-1111-1111-1111-111111111111',
  starts_at: '2026-12-26T15:00:00Z',
  ends_at: '2026-12-26T21:00:00Z',
  local_start: '2026-12-26T09:00',
  local_end: '2026-12-26T15:00',
  local_date: '2026-12-26',
  cancelled: false,
  note: '',
  attending_count: 0,
  my_reply: null,
  event: ev,
  ...over,
});

const NOW = new Date('2026-12-24T18:00:00Z');

// 9 AM at UTC-6. Zone data from before Alberta stopped changing its clocks says
// UTC-7, so working the time out from the instant would give 8 AM.
const market = row({}, event());

const talk = row(
  {
    starts_at: '2026-12-29T02:00:00Z',
    ends_at: '2026-12-29T03:00:00Z',
    local_start: '2026-12-28T20:00',
    local_end: '2026-12-28T21:00',
    local_date: '2026-12-28',
  },
  event({ is_online: true, venue_name: '', city: '', region: '', country: '' })
);

// Dec 18 to Jan 3, all day: the end is midnight after the last day.
const sale = row(
  {
    starts_at: '2026-12-18T06:00:00Z',
    ends_at: '2027-01-04T06:00:00Z',
    local_start: '2026-12-18T00:00',
    local_end: '2027-01-04T00:00',
    local_date: '2026-12-18',
  },
  event({ all_day: true })
);

const party = row(
  {
    starts_at: '2026-12-27T03:00:00Z',
    ends_at: '2026-12-27T08:00:00Z',
    local_start: '2026-12-26T21:00',
    local_end: '2026-12-27T02:00',
  },
  event()
);

describe('in-person events', () => {
  it.each(['Asia/Tokyo', 'America/Edmonton', 'Pacific/Honolulu', 'UTC'])(
    "keep the event's own time and day in a browser in %s",
    (zone) => {
      browserIn(zone);
      expect(timeText(market, market.event)).toBe('9:00 AM to 3:00 PM');
      expect(cardTime(market, market.event, NOW)).toBe('9:00 AM');
      expect(dayKey(market)).toBe('2026-12-26');
      expect(dayHeading(dayKey(market), NOW)).toEqual({ date: 'Dec 26', weekday: 'Saturday' });
    }
  );

  it('writes noon and midnight as 12', () => {
    const late = { ...market, local_start: '2026-12-26T12:00', local_end: '2026-12-27T00:05' };
    expect(timeText(late, late.event)).toBe('12:00 PM to 12:05 AM');
  });
});

describe('online events', () => {
  it("read in the viewer's zone, on the viewer's day", () => {
    browserIn('America/Toronto');
    expect(new Date(talk.starts_at).getHours()).toBe(21); // The zone took effect.
    expect(timeText(talk, talk.event)).toBe('9:00 PM to 10:00 PM');
    expect(cardTime(talk, talk.event, NOW)).toBe('9:00 PM your time');
    expect(dayKey(talk)).toBe('2026-12-28');

    browserIn('Asia/Tokyo');
    expect(cardTime(talk, talk.event, NOW)).toBe('11:00 AM your time');
    expect(dayKey(talk)).toBe('2026-12-29');
  });

  it("in the event's own zone read as the API sent them, whatever the browser's zone data says", () => {
    browserIn('America/Edmonton');
    const stale = { ...talk, local_start: '2026-12-28T20:30' };
    expect(cardTime(stale, stale.event, NOW)).toBe('8:30 PM your time');
  });

  it("an all-day one keeps the event's days", () => {
    browserIn('Asia/Tokyo');
    const ev = event({ is_online: true, all_day: true });
    const online = { ...sale, event: ev };
    expect(dayKey(online)).toBe('2026-12-18');
    expect(timeText(online, ev)).toBe('All day');
    expect(cardTime(online, ev, NOW)).toBe('Until Jan 3');
  });
});

describe('dates that end on a later day', () => {
  it('an all-day range under way reads until its last day', () => {
    browserIn('Pacific/Honolulu');
    expect(cardTime(sale, sale.event, NOW)).toBe('Until Jan 3');
    expect(timeText(sale, sale.event)).toBe('All day');
  });

  it('before it starts and once it is over it reads All day', () => {
    expect(cardTime(sale, sale.event, new Date('2026-12-10T12:00:00Z'))).toBe('All day');
    expect(cardTime(sale, sale.event, new Date('2027-01-05T12:00:00Z'))).toBe('All day');
  });

  it('a date over midnight gives both times, without a day', () => {
    expect(timeText(party, party.event)).toBe('9:00 PM to 2:00 AM');
    expect(dayKey(party)).toBe('2026-12-26');
  });

  it('a timed date longer than a day says which day it ends', () => {
    const fair = { ...market, local_end: '2026-12-28T17:00', ends_at: '2026-12-28T23:00:00Z' };
    expect(timeText(fair, fair.event)).toBe('9:00 AM to Dec 28, 5:00 PM');
    expect(cardTime(fair, fair.event, new Date('2026-12-27T12:00:00Z'))).toBe('Until Dec 28');
  });
});

describe('isHappeningNow', () => {
  it('is for a date over several days, from its start up to its end', () => {
    expect(isHappeningNow(sale, new Date('2026-12-18T05:59:59Z'))).toBe(false);
    expect(isHappeningNow(sale, new Date('2026-12-18T06:00:00Z'))).toBe(true);
    expect(isHappeningNow(sale, new Date('2027-01-04T05:59:59Z'))).toBe(true);
    expect(isHappeningNow(sale, new Date('2027-01-04T06:00:00Z'))).toBe(false);
  });

  it('leaves a date of one day, or one night, under its own day', () => {
    expect(isHappeningNow(market, new Date('2026-12-26T18:00:00Z'))).toBe(false);
    expect(cardTime(market, market.event, new Date('2026-12-26T18:00:00Z'))).toBe('9:00 AM');
    expect(isHappeningNow(party, new Date('2026-12-27T04:00:00Z'))).toBe(false);
    const oneDay = { ...sale, local_end: '2026-12-19T00:00', ends_at: '2026-12-19T06:00:00Z' };
    expect(isHappeningNow(oneDay, new Date('2026-12-18T12:00:00Z'))).toBe(false);
  });

  it('is never a cancelled date', () => {
    const off = { ...sale, cancelled: true };
    expect(isHappeningNow(off, NOW)).toBe(false);
    expect(cardTime(off, off.event, NOW)).toBe('All day');
  });
});

describe('dayHeading', () => {
  it.each(['Pacific/Honolulu', 'Asia/Tokyo'])('names the day itself in %s', (zone) => {
    browserIn(zone);
    expect(dayHeading('2026-01-01', NOW)).toEqual({ date: 'Jan 1', weekday: 'Thursday' });
  });

  it('shows a different year', () => {
    expect(dayHeading('2027-01-02', NOW)).toEqual({ date: 'Jan 2, 2027', weekday: 'Saturday' });
    expect(dayHeading('2025-12-27', NOW).date).toBe('Dec 27, 2025');
  });
});

describe('zoneNote', () => {
  it("names the event's city when the viewer's clock differs", () => {
    expect(zoneNote(market.event, 'Asia/Tokyo', market)).toBe('Calgary time');
  });

  it('is empty when both zones read the same at that moment', () => {
    expect(zoneNote(market.event, 'America/Chicago', market)).toBe('');
    // In July, Chicago is an hour ahead of 9 AM at UTC-6.
    const july = {
      ...market,
      starts_at: '2027-07-10T15:00:00Z',
      local_start: '2027-07-10T09:00',
    };
    expect(zoneNote(july.event, 'America/Chicago', july)).toBe('Calgary time');
  });

  it("is empty in the event's own zone, whatever the browser's zone data says", () => {
    expect(zoneNote(market.event, 'America/Edmonton', market)).toBe('');
  });

  it("says an online time is the viewer's when the zones differ", () => {
    expect(zoneNote(talk.event, 'Asia/Tokyo', talk)).toBe('your time');
    expect(zoneNote(talk.event, 'America/Edmonton', talk)).toBe('');
  });

  it('is empty for an all-day event', () => {
    expect(zoneNote(sale.event, 'Asia/Tokyo', sale)).toBe('');
  });

  describe('for viewers whose own zone could share its name, or is unknown', () => {
    // local_start and starts_at put both events an hour ahead of the viewer.
    const vancouver = row(
      { starts_at: '2026-12-26T16:00:00Z', local_start: '2026-12-26T09:00' },
      event({ city: 'Vancouver', region: 'BC', timezone: 'America/Vancouver' })
    );

    it('names the city, not a zone the viewer would take for their own', () => {
      expect(zoneNote(market.event, 'America/Denver', market)).toBe('Calgary time');
      expect(zoneNote(vancouver.event, 'America/Los_Angeles', vancouver)).toBe('Vancouver time');
    });

    it('does without a city', () => {
      const ev = event({ city: '' });
      expect(zoneNote(ev, 'America/Denver', market)).toBe('local time there');
    });

    it("names the city when the browser does not know the event's zone", () => {
      const ev = event({ timezone: 'posixrules' });
      expect(zoneNote(ev, 'Asia/Tokyo', market)).toBe('Calgary time');
      expect(zoneNote(ev, 'Etc/Unknown', market)).toBe('Calgary time');
      expect(zoneNote({ ...ev, city: '' }, 'Asia/Tokyo', market)).toBe('local time there');
      // The clocks can still be compared.
      expect(zoneNote(ev, 'America/Chicago', market)).toBe('');
    });

    it("names the city, or an online event's zone, when the viewer's is unknown", () => {
      expect(zoneNote(market.event, 'Etc/Unknown', market)).toBe('Calgary time');
      expect(zoneNote(talk.event, 'Etc/Unknown', talk)).toBe('Mountain Time');
    });
  });
});

describe('an online event in a browser with no known zone', () => {
  it("reads in the event's zone, and says so", () => {
    browserIn('Etc/Unknown');
    expect(timeText(talk, talk.event)).toBe('8:00 PM to 9:00 PM');
    expect(cardTime(talk, talk.event, NOW)).toBe('8:00 PM Mountain Time');
    expect(dayKey(talk)).toBe('2026-12-28');
  });

  it('still tells whether it is happening now', () => {
    browserIn('Etc/Unknown');
    const long = {
      ...talk,
      ends_at: '2026-12-31T03:00:00Z',
      local_end: '2026-12-30T21:00',
    };
    const during = new Date('2026-12-30T00:00:00Z');
    expect(isHappeningNow(long, during)).toBe(true);
    expect(cardTime(long, long.event, during)).toBe('Until Dec 30');
  });

  it("does not throw when the event's zone is unknown too", () => {
    browserIn('Etc/Unknown');
    const ev = { ...talk.event, timezone: 'posixrules' };
    expect(cardTime(talk, ev, NOW)).toBe('8:00 PM local time there');
  });
});

describe('an event page', () => {
  const sale = row(
    {
      starts_at: '2026-12-18T06:00:00Z',
      ends_at: '2027-01-04T06:00:00Z',
      local_start: '2026-12-18T00:00',
      local_end: '2027-01-04T00:00',
    },
    event({ all_day: true })
  );

  it('names the day in full, with the year when it is another', () => {
    expect(dayText(market, market.event, 'long', NOW)).toBe('Saturday, December 26');
    expect(dayText(market, market.event, 'short', NOW)).toBe('Sat, Dec 26');
    const later = new Date('2027-02-01T18:00:00Z');
    expect(dayText(market, market.event, 'long', later)).toBe('Saturday, December 26, 2026');
    expect(dayText(market, market.event, 'short', later)).toBe('Sat, Dec 26, 2026');
  });

  it('runs an all-day event to its last day, not the midnight after', () => {
    expect(dayText(sale, sale.event, 'long', NOW)).toBe(
      'Friday, December 18 to Sunday, January 3, 2027'
    );
    expect(dayText(sale, sale.event, 'short', NOW)).toBe('Fri, Dec 18 to Sun, Jan 3, 2027');
    const oneDay = { ...sale, local_end: '2026-12-19T00:00' };
    expect(dayText(oneDay, sale.event, 'long', NOW)).toBe('Friday, December 18');
  });

  it('gives an online event the viewer’s day', () => {
    browserIn('Europe/London');
    expect(dayText(talk, talk.event, 'long', NOW)).toBe('Tuesday, December 29');
    expect(dayTile(talk, talk.event)).toEqual({ month: 'Dec', day: '29' });
  });

  it('says whose time it is only when that is not plain', () => {
    browserIn('America/Vancouver');
    expect(timeWithZone(market, market.event)).toBe('9:00 AM to 3:00 PM Calgary time');
    browserIn('America/Edmonton');
    expect(timeWithZone(market, market.event)).toBe('9:00 AM to 3:00 PM');
    expect(timeWithZone(sale, sale.event)).toBe('All day');
  });
});

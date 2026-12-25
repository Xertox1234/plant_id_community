/** Cancelling an event or one of its dates, and putting it back on, on its page and in the panel. */
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter, Route, Routes, useLocation } from 'react-router-dom';
import EventPage from './EventPage';
import EventsPage from './EventsPage';
import { AnnouncerProvider } from '../../contexts/AnnouncerContext';
import { EventGone, EventRequestError, eventsService } from '../../services/eventsService';
import type { DateCard, EventDateRow, EventDetail } from '../../types/events';

const auth = vi.hoisted(() => ({
  user: { id: 7, username: 'riverside_market' },
  isAuthenticated: true,
  isLoading: false,
}));
vi.mock('../../contexts/AuthContext', () => ({ useAuth: () => auth }));
vi.mock('../../services/eventsService', async (orig) => {
  const actual = await orig<typeof import('../../services/eventsService')>();
  return {
    ...actual,
    eventsService: {
      list: vi.fn(),
      options: vi.fn(),
      get: vi.fn(),
      updateDate: vi.fn(),
      cancel: vi.fn(),
      cancelDate: vi.fn(),
      restore: vi.fn(),
      restoreDate: vi.fn(),
      attendees: vi.fn(),
      calendarUrl: actual.eventsService.calendarUrl,
    },
  };
});
const service = vi.mocked(eventsService);

const SLUG = 'riverside-market-a1b2c3';
const TITLE = 'Riverside Farmers Market';
const date = (day: string, over: Partial<EventDateRow> = {}): EventDateRow => ({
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
  can_restore: false,
  ...over,
});
const off = (row: EventDateRow, can_restore = true): EventDateRow => ({
  ...row,
  cancelled: true,
  can_restore,
});
const DEC19 = date('2026-12-19');
const DEC26 = date('2026-12-26');
const JAN2 = date('2027-01-02', { attending_count: 6 });
const JAN9 = date('2027-01-09', { attending_count: 11 });

/** The event with these dates to come, as the API would send it. */
const market = (rows: EventDateRow[], over: Partial<EventDetail> = {}): EventDetail => {
  const on = rows.filter((row) => !row.cancelled);
  return {
    slug: SLUG,
    title: TITLE,
    cover_url: null,
    category: { slug: 'farmers-market', name: 'Farmers market' },
    venue_name: 'Riverside Hall',
    address: '1180 Bow Trail',
    city: 'Calgary',
    region: 'AB',
    country: 'CA',
    is_online: false,
    timezone: 'America/Edmonton',
    all_day: false,
    status: 'live',
    repeat_text: 'Every Saturday until Apr 24, 2027',
    host: { username: 'riverside_market', display_name: 'Rita Rivers', avatar_url: null },
    description: '',
    online_url: '',
    external_url: '',
    repeat: { interval: 1, weekdays: [5], until: '2027-04-24' },
    start_date: '2026-12-19',
    start_time: '09:00',
    end_date: '2026-12-19',
    end_time: '15:00',
    can_edit: true,
    can_restore: false,
    cancel_scope: on.length ? { dates: on.length, people: 29 } : null,
    has_reported: false,
    next_date: on[0] ?? null,
    upcoming_dates: rows,
    upcoming_dates_count: rows.length,
    past_dates: [DEC19],
    discussion: null,
    ...over,
  };
};
const cancelledMarket = (rows: EventDateRow[], over: Partial<EventDetail> = {}) =>
  market(
    rows.map((row) => off(row, false)),
    { status: 'cancelled', can_restore: true, ...over }
  );
const LIVE = market([DEC26, JAN2, JAN9]);
const JAN2_OFF = market([DEC26, off(JAN2), JAN9]);
const single = (over: Partial<EventDetail> = {}) =>
  market([DEC26], { repeat: null, repeat_text: '', past_dates: [], ...over });

const refused = (code: string, message: string) =>
  new EventRequestError('refused', message, { status: 409, code });
const offline = new EventRequestError('offline', 'Check your connection and try again.');

/** A promise answered by hand. */
function pending<T>() {
  let resolve!: (value: T) => void;
  const promise = new Promise<T>((res) => {
    resolve = res;
  });
  return { promise, resolve };
}

function Location() {
  const { pathname, search } = useLocation();
  return <output data-testid="location">{pathname + search}</output>;
}
const url = () => screen.getByTestId('location').textContent;

function show(event: EventDetail, entry = `/events/${SLUG}`) {
  service.get.mockResolvedValue(event);
  render(
    <AnnouncerProvider>
      <MemoryRouter initialEntries={[entry]}>
        <Routes>
          <Route path="/events" element={<EventsPage />}>
            <Route path=":slug" element={<EventPage />} />
          </Route>
        </Routes>
        <Location />
      </MemoryRouter>
    </AnnouncerProvider>
  );
}
const shown = { ignore: '[data-announcer]' };
const button = (name: string | RegExp) => screen.getByRole('button', { name });
const press = async (name: string | RegExp) =>
  userEvent.click(await screen.findByRole('button', { name }));
const dialog = (name: string | RegExp) => screen.getByRole('dialog', { name });
const noDialog = () => waitFor(() => expect(screen.queryByRole('dialog')).not.toBeInTheDocument());
const noQuestion = () =>
  waitFor(() => expect(screen.queryByRole('dialog', { name: /^Put / })).not.toBeInTheDocument());
const confirm = (name: string) =>
  userEvent.click(within(screen.getAllByRole('dialog').at(-1)!).getByRole('button', { name }));
const announced = (politeness: 'polite' | 'assertive') =>
  document.querySelector(`[data-announcer="${politeness}"]`);
const BACK_ON = 'Put it back on';
const replyButtons = () => screen.queryAllByRole('button', { name: /^(Not a|A)ttending$/ });

const chooseDate = async () => {
  await press('Cancel event');
  await press('Continue');
};
const chooseEvent = async () => {
  await press('Cancel event');
  await userEvent.click(screen.getByRole('radio', { name: /The whole event/ }));
  await press('Continue');
};

const originalMatchMedia = window.matchMedia;
beforeEach(() => {
  vi.useFakeTimers({ toFake: ['Date'], now: new Date('2026-12-24T18:00:00Z') });
  vi.stubEnv('TZ', 'America/Edmonton');
  auth.user = { id: 7, username: 'riverside_market' };
  for (const one of Object.values(service)) if (vi.isMockFunction(one)) one.mockReset();
  service.attendees.mockResolvedValue({ results: [], next: null });
  vi.spyOn(window, 'scrollTo').mockImplementation(() => {});
});
afterEach(() => {
  window.matchMedia = originalMatchMedia;
  vi.restoreAllMocks();
  vi.useRealTimers();
  vi.unstubAllEnvs();
});

describe('What cancelling asks', () => {
  it('a repeating event asks which: the date shown or all of it, with the counts', async () => {
    show(market([DEC26, JAN2, JAN9], { cancel_scope: { dates: 17, people: 46 } }));
    await press('Cancel event');
    const choice = dialog('What do you want to cancel?');
    expect(within(choice).getByRole('radio', { name: /Only Sat, Dec 26/ })).toBeChecked();
    expect(choice).toHaveTextContent('Anyone attending is told. The other dates stay on.');
    expect(choice).toHaveTextContent('All 17 upcoming dates, 46 people attending');
    // Not the date's own count, which has the host in it.
    expect(choice).not.toHaveTextContent('18');
    await userEvent.click(within(choice).getByRole('radio', { name: /The whole event/ }));
    await press('Continue');
    expect(dialog(`Cancel ${TITLE}?`)).toHaveTextContent(
      'All 17 upcoming dates are cancelled, and the 46 people attending are told by push and email. The page stays up, marked as cancelled.'
    );
    expect(service.cancel).not.toHaveBeenCalled();
  });

  it.each<[{ dates: number; people: number }, string]>([
    [{ dates: 1, people: 18 }, 'The 18 people attending are told by push and email. The page'],
    [{ dates: 1, people: 1 }, 'The 1 person attending is told by push and email. The page'],
    [{ dates: 1, people: 0 }, 'Nobody else is attending yet, so there’s no one to tell. The page'],
  ])('a single event goes straight to the question: %o', async (cancel_scope, text) => {
    show(single({ cancel_scope }));
    await press('Cancel event');
    expect(dialog(`Cancel ${TITLE}?`)).toHaveTextContent(text);
  });

  it.each([
    [2, 1, 'Both upcoming dates are cancelled, and the 1 person attending is told'],
    [2, 0, 'Both upcoming dates are cancelled. Nobody else is attending yet'],
    [1, 5, 'Its one upcoming date is cancelled, and the 5 people attending are told'],
  ])('words %i dates and %i people right', async (dates, people, text) => {
    show(market([DEC26, JAN2], { cancel_scope: { dates, people } }));
    await chooseEvent();
    expect(dialog(`Cancel ${TITLE}?`)).toHaveTextContent(text);
  });

  it('says it when no other date would be left on', async () => {
    show(market([DEC26, off(JAN2)]));
    await press('Cancel event');
    expect(dialog(/What do/)).toHaveTextContent('Anyone attending is told. No other date is on.');
    expect(dialog(/What do/)).toHaveTextContent('Its one upcoming date, 29 people attending');
    await press('Continue');
    expect(dialog('Cancel Sat, Dec 26?')).toHaveTextContent('No other date is on.');
  });

  it.each([
    ['over', '2026-12-19'],
    ['cancelled', '2027-01-02'],
  ])('from a date that is %s, only the whole event is left to cancel', async (_state, day) => {
    show(JAN2_OFF, `/events/${SLUG}?date=${day}`);
    await press('Cancel event');
    expect(dialog(`Cancel ${TITLE}?`)).toBeInTheDocument();
  });

  it('starts on the safe answer, which changes nothing', async () => {
    show(LIVE);
    await chooseDate();
    const question = dialog('Cancel Sat, Dec 26?');
    expect(question).toHaveAccessibleDescription(
      'Anyone attending is told by push and email. The other dates stay on.'
    );
    expect(button('Keep date')).toHaveFocus();
    await userEvent.keyboard('{Enter}');
    await noDialog();
    expect(service.cancelDate).not.toHaveBeenCalled();
    expect(button('Cancel event')).toHaveFocus();
  });

  it('is not offered with nothing left to cancel, nor to anyone else', async () => {
    show(market([off(DEC26)], { past_dates: [] }));
    await screen.findByText('You’re hosting this event');
    expect(screen.queryByRole('button', { name: 'Cancel event' })).not.toBeInTheDocument();
  });

  it('staff get the same, without a number that may have themselves in it', async () => {
    auth.user = { id: 1, username: 'moderator' };
    show(LIVE);
    expect(await screen.findByText('You can manage this event')).toBeInTheDocument();
    await press('Cancel event');
    expect(dialog(/What do/)).toHaveTextContent('All 3 upcoming dates. Anyone attending is told.');
    await userEvent.click(screen.getByRole('radio', { name: /The whole event/ }));
    await press('Continue');
    expect(dialog(`Cancel ${TITLE}?`)).toHaveTextContent(
      'All 3 upcoming dates are cancelled, and anyone attending is told by push and email.'
    );
    service.cancel.mockResolvedValue(cancelledMarket([DEC26, JAN2, JAN9]));
    await confirm('Cancel event');
    await screen.findByText('This event is cancelled');
    await press(BACK_ON);
    service.restore.mockResolvedValue(LIVE);
    await confirm(BACK_ON);
    await waitFor(() => expect(replyButtons()).toHaveLength(2));
  });
});

describe('Cancelling', () => {
  it('one date: the page stays on it, says so, and offers it back', async () => {
    show(LIVE);
    await screen.findByText('Saturday, December 26');
    expect(replyButtons()).toHaveLength(2);
    await chooseDate();
    service.cancelDate.mockResolvedValue(market([off(DEC26), JAN2, JAN9]));
    await confirm('Cancel date');
    await noDialog();
    expect(service.cancelDate.mock.calls).toEqual([[SLUG, DEC26.uuid]]);
    expect(service.cancel).not.toHaveBeenCalled();
    expect(screen.getByText('Saturday, December 26')).toBeInTheDocument();
    expect(screen.getByText('This date is cancelled')).toBeInTheDocument();
    expect(screen.getByText('The next one is on Saturday, January 2, 2027.')).toBeInTheDocument();
    expect(replyButtons()).toHaveLength(0);
    expect(url()).toBe(`/events/${SLUG}?date=${DEC26.uuid}`);
    expect(screen.getByText('Sat, Dec 26 is cancelled.', shown)).toBeInTheDocument();
    expect(announced('polite')).toHaveTextContent('Sat, Dec 26 is cancelled.');
    expect(button('Cancel event')).toHaveFocus();
    expect(button(BACK_ON)).toBeInTheDocument();
  });

  it('the last date on: no cancel button is left, so focus goes to the news', async () => {
    show(market([DEC26], { past_dates: [] }));
    await chooseDate();
    service.cancelDate.mockResolvedValue(market([off(DEC26)], { past_dates: [] }));
    await confirm('Cancel date');
    const news = await screen.findByText('Sat, Dec 26 is cancelled.', shown);
    await waitFor(() => expect(news).toHaveFocus());
    // Focus reads it already.
    expect(announced('polite')).toBeEmptyDOMElement();
    expect(screen.getByText('This date is cancelled')).toBeInTheDocument();
  });

  it('the page of a cancelled event does not say that somebody was attending', async () => {
    show(cancelledMarket([DEC26]));
    expect(await screen.findByText('Anyone who was attending has been told.')).toBeInTheDocument();
  });

  it('the event: its button becomes the way back, with focus', async () => {
    show(LIVE);
    await chooseEvent();
    service.cancel.mockResolvedValue(cancelledMarket([DEC26, JAN2, JAN9]));
    await confirm('Cancel event');
    await noDialog();
    expect(service.cancel.mock.calls).toEqual([[SLUG]]);
    expect(screen.getByText('This event is cancelled')).toBeInTheDocument();
    expect(screen.getByText(`${TITLE} is cancelled.`, shown)).toBeInTheDocument();
    expect(replyButtons()).toHaveLength(0);
    expect(screen.queryByRole('button', { name: 'Cancel event' })).not.toBeInTheDocument();
    // One, in the bar: a date cannot come back while the event is off.
    expect(screen.getAllByRole('button', { name: /Put it back on/ })).toHaveLength(1);
    expect(button(BACK_ON)).toHaveFocus();
  });

  it('a double press sends once, and nothing closes the dialog meanwhile', async () => {
    show(LIVE);
    await chooseDate();
    const answer = pending<EventDetail>();
    service.cancelDate.mockReturnValue(answer.promise);
    const yes = button('Cancel date');
    fireEvent.click(yes);
    fireEvent.click(yes);
    expect(await screen.findByRole('button', { name: 'Cancelling…' })).toBe(yes);
    await userEvent.keyboard('{Escape}');
    await userEvent.click(screen.getByTestId('event-dialog-backdrop'));
    await userEvent.click(button('Keep date'));
    expect(dialog('Cancel Sat, Dec 26?')).toBeInTheDocument();
    answer.resolve(market([off(DEC26), JAN2, JAN9]));
    await noDialog();
    expect(service.cancelDate).toHaveBeenCalledTimes(1);
  });

  it('keeps showing a date past those the answer lists', async () => {
    const day = (i: number) => new Date(Date.UTC(2027, 0, 1 + i)).toISOString().slice(0, 10);
    const all = Array.from({ length: 70 }, (_, i) => date(day(i)));
    const far = all[65];
    const page = (rows: EventDateRow[]) =>
      market(rows, { next_date: all[0], upcoming_dates_count: 70 });
    show(page([...all.slice(0, 60), far]), `/events/${SLUG}?date=${far.uuid}`);
    await chooseDate();
    service.cancelDate.mockResolvedValue(page(all.slice(0, 60)));
    service.get.mockResolvedValue(page([...all.slice(0, 60), off(far)]));
    await confirm('Cancel date');
    expect(await screen.findByText('This date is cancelled')).toBeInTheDocument();
    expect(url()).toContain(far.uuid);
    expect(service.get).toHaveBeenLastCalledWith(SLUG, far.uuid);
  });
});

/** 70 dates, of which the API lists the first 60, and the one asked for. */
describe('A date past those an answer lists', () => {
  const day = (i: number) => new Date(Date.UTC(2027, 0, 1 + i)).toISOString().slice(0, 10);
  const all = Array.from({ length: 70 }, (_, i) => date(day(i)));
  const first = all.slice(0, 60);
  const far = all[65];
  const NAME = 'Sun, Mar 7, 2027';
  const page = (rows: EventDateRow[], over: Partial<EventDetail> = {}) =>
    market(rows, { upcoming_dates_count: 70, ...over });
  const at = `/events/${SLUG}?date=${far.uuid}`;

  it('is cancelled, although it cannot be looked up after', async () => {
    show(page([...first, far]), at);
    await chooseDate();
    service.cancelDate.mockResolvedValue(page(first));
    service.get.mockRejectedValue(offline);
    await confirm('Cancel date');
    expect(await screen.findByText(`${NAME} is cancelled.`, shown)).toBeInTheDocument();
    expect(screen.getByText('This date is cancelled')).toBeInTheDocument();
    expect(screen.getByText('Sunday, March 7, 2027')).toBeInTheDocument();
    expect(button(BACK_ON)).toBeInTheDocument();
    expect(replyButtons()).toHaveLength(0);
  });

  it('is back on, although it cannot be looked up after', async () => {
    show(page([...first, off(far)]), at);
    await press(BACK_ON);
    service.restoreDate.mockResolvedValue(page(first));
    service.get.mockRejectedValue(offline);
    await confirm(BACK_ON);
    expect(
      await screen.findByText(`${NAME} is back on. Reload the page to check its times.`, shown)
    ).toBeInTheDocument();
    expect(screen.queryByText('This date is cancelled')).not.toBeInTheDocument();
    expect(replyButtons()).toHaveLength(2);
  });

  // 61, so that the date filled in makes the list look complete.
  it.each([
    [
      'one listed is on',
      first,
      `Any dates cancelled on their own stay off. We couldn’t check ${NAME}. Reload the page to see if it’s back on.`,
    ],
    [
      'every date was off',
      first.map((row) => off(row)),
      'Its dates were cancelled on their own, so none is on yet.',
    ],
  ])('may be off after its event is back on, and that is said: %s', async (_what, rows, text) => {
    const count = { upcoming_dates_count: 61 };
    show(cancelledMarket([...first, far], count), at);
    await press(BACK_ON);
    service.restore.mockResolvedValue(page(rows, count));
    service.get.mockRejectedValue(offline);
    await confirm(BACK_ON);
    expect(await screen.findByText(`${TITLE} is back on. ${text}`, shown)).toBeInTheDocument();
    expect(screen.getByText('Sunday, March 7, 2027')).toBeInTheDocument();
    // With no date on, this one is not either.
    expect(replyButtons()).toHaveLength(rows === first ? 2 : 0);
  });

  it('is not said to be unchecked once it was looked up', async () => {
    const count = { upcoming_dates_count: 61 };
    show(cancelledMarket([...first, far], count), at);
    await press(BACK_ON);
    service.restore.mockResolvedValue(page(first, count));
    service.get.mockResolvedValue(page([...first, far], count));
    await confirm(BACK_ON);
    expect(await screen.findByText(`${TITLE} is back on.`, shown)).toBeInTheDocument();
  });

  it('that is over stays as it was when its event is back on', async () => {
    const old = off(date('2026-06-06'), false);
    const event = cancelledMarket([DEC26, JAN2], { past_dates: [old] });
    show(event, `/events/${SLUG}?date=${old.uuid}`);
    await press(BACK_ON);
    service.restore.mockResolvedValue(market([DEC26, JAN2]));
    service.get.mockRejectedValue(offline);
    await confirm(BACK_ON);
    expect(await screen.findByText(`${TITLE} is back on.`, shown)).toBeInTheDocument();
    expect(screen.getByText('This date is cancelled')).toBeInTheDocument();
  });

  it('stays on the page when its whole event is cancelled', async () => {
    show(page([...first, far]), at);
    await chooseEvent();
    service.cancel.mockResolvedValue(cancelledMarket(first, { upcoming_dates_count: 70 }));
    service.get.mockRejectedValue(offline);
    await confirm('Cancel event');
    expect(await screen.findByText(`${TITLE} is cancelled.`, shown)).toBeInTheDocument();
    expect(screen.getByText('Sunday, March 7, 2027')).toBeInTheDocument();
    expect(replyButtons()).toHaveLength(0);
  });

  it('is not known to be cancelled when neither answer has it', async () => {
    show(page([...first, far]), at);
    await chooseDate();
    service.cancelDate.mockRejectedValue(refused('date_over', 'This date is over.'));
    // The reload answers without the date, as one that did not ask for it does.
    service.get.mockResolvedValueOnce(page(first)).mockRejectedValue(offline);
    await confirm('Cancel date');
    expect(await screen.findByText(/couldn’t confirm that it’s cancelled/, shown)).toBeVisible();
    expect(screen.queryByText(/was taken off/, shown)).not.toBeInTheDocument();
    expect(dialog(`Cancel ${NAME}?`)).toBeInTheDocument();
  });

  it('was taken off when an answer that was asked for it lacks it', async () => {
    show(page([...first, far]), at);
    await chooseDate();
    service.cancelDate.mockRejectedValue(new EventGone());
    service.get.mockResolvedValue(page(first));
    await confirm('Cancel date');
    expect(await screen.findByText(`${NAME} was taken off.`, shown)).toBeInTheDocument();
    expect(service.get).toHaveBeenLastCalledWith(SLUG, far.uuid);
  });

  it.each([
    ['may be off for all the page knows', first, 'Any dates cancelled on their own stay off.'],
    [
      'and one listed is off',
      [off(all[0]), ...all.slice(1, 60)],
      'Dates cancelled on their own are still off.',
    ],
  ])('%s after its event is back on', async (_what, rows, text) => {
    show(cancelledMarket(first, { upcoming_dates_count: 70 }));
    await press(BACK_ON);
    service.restore.mockResolvedValue(page(rows));
    await confirm(BACK_ON);
    expect(await screen.findByText(`${TITLE} is back on. ${text}`, shown)).toBeInTheDocument();
  });
});

describe('Putting back on', () => {
  it('a date, from its own page: reply buttons again', async () => {
    show(JAN2_OFF, `/events/${SLUG}?date=${JAN2.uuid}`);
    await press(BACK_ON);
    const question = dialog('Put Sat, Jan 2, 2027 back on?');
    expect(question).toHaveTextContent('Anyone attending is told.');
    expect(question).not.toHaveTextContent(/\d+ (people|person)/);
    expect(button('Keep it off')).toHaveFocus();
    service.restoreDate.mockResolvedValue(LIVE);
    await confirm(BACK_ON);
    await noDialog();
    expect(service.restoreDate.mock.calls).toEqual([[SLUG, JAN2.uuid]]);
    expect(replyButtons()).toHaveLength(2);
    expect(screen.queryByText('This date is cancelled')).not.toBeInTheDocument();
    expect(screen.getByText('Sat, Jan 2, 2027 is back on.', shown)).toBeInTheDocument();
    expect(screen.getByText('Saturday, January 2, 2027')).toHaveFocus();
  });

  it('a date, from its row under Other dates: the page stays where it is', async () => {
    // Shown without being asked for, and later than the one to come back.
    const before = market([off(DEC26), JAN2, JAN9]);
    show(before);
    await press(`${BACK_ON}: Sat, Dec 26`);
    service.restoreDate.mockResolvedValue(LIVE);
    await confirm(BACK_ON);
    await noDialog();
    expect(service.restoreDate).toHaveBeenCalledWith(SLUG, DEC26.uuid);
    expect(screen.getByText('Saturday, January 2, 2027')).toBeInTheDocument();
    const row = button(/^Sat, Dec 26 /);
    expect(row).toHaveTextContent('18 attending');
    expect(row).toHaveFocus();
    expect(screen.queryByRole('button', { name: /Put it back on/ })).not.toBeInTheDocument();
  });

  describe('a note that stays', () => {
    const NOTED = { ...off(JAN2), note: 'Hall closed that day' };
    const offSingle = (note: string) =>
      single({
        status: 'cancelled',
        can_restore: true,
        cancel_scope: null,
        next_date: null,
        upcoming_dates: [{ ...off(DEC26, false), note }],
      });
    const question = () => dialog(/^Put .+ back on\?$/);

    it.each([
      ['its host', 'riverside_market', 'Your note “Hall closed that day” stays on the page.'],
      ['staff', 'fernkeeper', 'The note “Hall closed that day” stays on the page.'],
    ])('is named to %s, for a date and a single event', async (_, username, text) => {
      auth.user = { id: 7, username };
      show(market([DEC26, NOTED, JAN9]), `/events/${SLUG}?date=${JAN2.uuid}`);
      await press(BACK_ON);
      expect(question()).toHaveTextContent(text);
      expect(question()).toHaveAccessibleDescription(`Anyone attending is told. ${text}`);
      cleanup();
      show(offSingle('Hall closed that day'));
      await press(BACK_ON);
      expect(question()).toHaveTextContent(text);
    });

    it('is not spoken of where there is none, nor for all of a repeating event', async () => {
      show(market([DEC26, off(JAN2), JAN9]), `/events/${SLUG}?date=${JAN2.uuid}`);
      await press(BACK_ON);
      expect(question()).not.toHaveTextContent(/note/);
      cleanup();
      show(offSingle(''));
      await press(BACK_ON);
      expect(question()).not.toHaveTextContent(/note/);
      cleanup();
      show(cancelledMarket([{ ...DEC26, note: 'Hall closed that day' }, JAN2]));
      await press(BACK_ON);
      expect(question()).not.toHaveTextContent(/note/);
    });
  });

  it('shows only what the server says can come back', async () => {
    show(market([DEC26, off(JAN2, false), off(JAN9)]));
    await screen.findByText('Saturday, December 26');
    const all = screen.getAllByRole('button', { name: /Put it back on/ });
    expect(all.map((one) => one.textContent)).toEqual([`${BACK_ON}: Sat, Jan 9, 2027`]);
  });

  it('is not offered to a reader', async () => {
    auth.user = { id: 2, username: 'fernkeeper' };
    show(
      market([DEC26, off(JAN2, false)], { can_edit: false, cancel_scope: null }),
      `/events/${SLUG}?date=${JAN2.uuid}`
    );
    await screen.findByText('This date is cancelled');
    expect(screen.queryByRole('button', { name: /back on|cancel/i })).not.toBeInTheDocument();
  });

  it('an event: what comes back, and what stays off', async () => {
    show(cancelledMarket([DEC26, JAN2, JAN9]));
    await press(BACK_ON);
    expect(dialog(`Put ${TITLE} back on?`)).toHaveTextContent(
      'Its upcoming dates return, except any cancelled on their own, and anyone attending is told.'
    );
    service.restore.mockResolvedValue(JAN2_OFF);
    await confirm(BACK_ON);
    await noDialog();
    expect(service.restore.mock.calls).toEqual([[SLUG]]);
    expect(replyButtons()).toHaveLength(2);
    expect(
      screen.getByText(`${TITLE} is back on. Dates cancelled on their own are still off.`, shown)
    ).toBeInTheDocument();
    expect(button(/^Sat, Jan 2, 2027 /)).toHaveTextContent('Cancelled');
    expect(button(`${BACK_ON}: Sat, Jan 2, 2027`)).toBeInTheDocument();
    expect(button('Cancel event')).toHaveFocus();
  });

  it('a single event', async () => {
    show(
      single({
        status: 'cancelled',
        can_restore: true,
        cancel_scope: null,
        next_date: null,
        upcoming_dates: [off(DEC26, false)],
      })
    );
    await press(BACK_ON);
    expect(dialog(`Put ${TITLE} back on?`)).toHaveTextContent(
      'Its date returns, and anyone attending is told.'
    );
    service.restore.mockResolvedValue(single());
    await confirm(BACK_ON);
    expect(await screen.findByText(`${TITLE} is back on.`, shown)).toBeInTheDocument();
  });

  it('an event with every date cancelled before it says that none is on', async () => {
    show(cancelledMarket([DEC26]));
    await press(BACK_ON);
    service.restore.mockResolvedValue(market([off(DEC26)]));
    await confirm(BACK_ON);
    expect(
      await screen.findByText(/Its dates were cancelled on their own, so none is on yet/, {
        ...shown,
      })
    ).toBeInTheDocument();
    expect(screen.getByText('This date is cancelled')).toBeInTheDocument();
  });

  it('does not bring back dates “Show all” had loaded as they were', async () => {
    const day = (i: number) => new Date(Date.UTC(2027, 0, 1 + i)).toISOString().slice(0, 10);
    const all = Array.from({ length: 62 }, (_, i) => date(day(i)));
    const first = (rows: EventDateRow[]) => rows.slice(0, 60);
    show(
      cancelledMarket(all, { upcoming_dates: all.map((row) => off(row, false)) }),
      `/events/${SLUG}`
    );
    await press(BACK_ON);
    service.restore.mockResolvedValue(market(first(all), { upcoming_dates_count: 62 }));
    await confirm(BACK_ON);
    await noDialog();
    expect(screen.queryByText('Cancelled')).not.toBeInTheDocument();
    expect(button('Show all 62 dates')).toBeInTheDocument();
  });
});

describe('The news in the host bar', () => {
  it.each([
    ['smoothly', false, 'smooth'],
    ['at once under reduced motion', true, 'auto'],
  ])('comes into view when it is not, %s', async (_how, reduced, behavior) => {
    window.matchMedia = (media: string) =>
      ({
        ...originalMatchMedia(media),
        matches: reduced && media === '(prefers-reduced-motion: reduce)',
      }) as MediaQueryList;
    const scrolled = vi.spyOn(HTMLElement.prototype, 'scrollIntoView').mockClear();
    show(market([off(DEC26), JAN2, JAN9]));
    await press(`${BACK_ON}: Sat, Dec 26`);
    expect(scrolled).not.toHaveBeenCalled();
    service.restoreDate.mockResolvedValue(LIVE);
    await confirm(BACK_ON);
    const news = await screen.findByText('Sat, Dec 26 is back on.', shown);
    await waitFor(() => expect(scrolled.mock.contexts).toEqual([news]));
    // "nearest" leaves the page alone when the news is in view already.
    expect(scrolled).toHaveBeenCalledWith({ block: 'nearest', behavior });
    // Focus stays on the date that came back.
    expect(button(/^Sat, Dec 26 /)).toHaveFocus();
  });
});

describe('When it does not go through', () => {
  it.each([
    ['date_over', 'This date is over.', 'Sat, Jan 2, 2027 is over, so it can’t come back on.'],
    [
      'not_in_schedule',
      'That day is no longer in the schedule.',
      'Sat, Jan 2, 2027 is no longer in the schedule, so it can’t come back on.',
    ],
  ])('says why a date cannot come back, and shows it as it is: %s', async (code, message, text) => {
    show(JAN2_OFF, `/events/${SLUG}?date=${JAN2.uuid}`);
    await press(BACK_ON);
    service.restoreDate.mockRejectedValue(refused(code, message));
    service.get.mockResolvedValue(market([DEC26, off(JAN2, false), JAN9]));
    await confirm(BACK_ON);
    expect(await screen.findByText(text, shown)).toBeInTheDocument();
    await noDialog();
    expect(screen.queryByRole('button', { name: BACK_ON })).not.toBeInTheDocument();
    expect(document.body).not.toHaveFocus();
  });

  it('a date of an event cancelled meanwhile: the event comes first', async () => {
    show(JAN2_OFF, `/events/${SLUG}?date=${JAN2.uuid}`);
    await press(BACK_ON);
    service.restoreDate.mockRejectedValue(
      refused('event_cancelled', 'Put the event back on first.')
    );
    service.get.mockResolvedValue(cancelledMarket([DEC26, JAN2, JAN9]));
    await confirm(BACK_ON);
    expect(
      await screen.findByText('The whole event is cancelled. Put the event back on first.', shown)
    ).toBeInTheDocument();
    expect(screen.getByText('This event is cancelled')).toBeInTheDocument();
  });

  it.each<[string, string, () => Promise<void>, 'cancel' | 'cancelDate', EventDetail, RegExp]>([
    [
      'the event',
      'not_live',
      chooseEvent,
      'cancel',
      cancelledMarket([DEC26, JAN2]),
      /Market is cancelled\.$/,
    ],
    [
      'the date',
      'date_cancelled',
      chooseDate,
      'cancelDate',
      market([off(DEC26), JAN2]),
      /^Sat, Dec 26 is cancelled\.$/,
    ],
    [
      'the date with its event',
      'not_live',
      chooseDate,
      'cancelDate',
      cancelledMarket([DEC26, JAN2]),
      /Market is cancelled\.$/,
    ],
  ])(
    'someone else had cancelled %s: that is news, not an error',
    async (_what, code, choose, method, now, text) => {
      show(LIVE);
      await choose();
      service[method].mockRejectedValue(refused(code, 'x'));
      service.get.mockResolvedValue(now);
      await confirm(method === 'cancel' ? 'Cancel event' : 'Cancel date');
      expect(await screen.findByText(text, shown)).toBeInTheDocument();
      await noDialog();
      expect(announced('assertive')).toBeEmptyDOMElement();
      expect(replyButtons()).toHaveLength(0);
    }
  );

  it('someone else had put the date back on', async () => {
    show(JAN2_OFF, `/events/${SLUG}?date=${JAN2.uuid}`);
    await press(BACK_ON);
    service.restoreDate.mockRejectedValue(refused('not_cancelled', 'This is not cancelled.'));
    service.get.mockResolvedValue(LIVE);
    await confirm(BACK_ON);
    expect(await screen.findByText('Sat, Jan 2, 2027 is back on.', shown)).toBeInTheDocument();
    expect(replyButtons()).toHaveLength(2);
  });

  it('a lost answer that did go through is found out', async () => {
    show(LIVE);
    await chooseDate();
    service.cancelDate.mockRejectedValue(offline);
    service.get.mockResolvedValue(market([off(DEC26), JAN2, JAN9]));
    await confirm('Cancel date');
    expect(await screen.findByText('Sat, Dec 26 is cancelled.', shown)).toBeInTheDocument();
    await noDialog();
    expect(screen.getByText('Saturday, December 26')).toBeInTheDocument();
  });

  it('one that did not says so, and can be sent again', async () => {
    show(LIVE);
    await chooseEvent();
    service.cancel.mockRejectedValueOnce(
      new EventRequestError('server', 'Something went wrong. Try again.', { status: 502 })
    );
    await confirm('Cancel event');
    const text = 'That didn’t go through, so it’s still on. Try again.';
    expect(await screen.findByText(text, shown)).toBeInTheDocument();
    expect(announced('assertive')).toHaveTextContent(text);
    service.cancel.mockResolvedValue(cancelledMarket([DEC26, JAN2, JAN9]));
    await confirm('Cancel event');
    await noDialog();
    expect(screen.getByText('This event is cancelled')).toBeInTheDocument();
  });

  it('with no answer to the question either, claims nothing', async () => {
    show(JAN2_OFF, `/events/${SLUG}?date=${JAN2.uuid}`);
    await press(BACK_ON);
    service.restoreDate.mockRejectedValue(offline);
    service.get.mockRejectedValue(offline);
    await confirm(BACK_ON);
    expect(
      await screen.findByText(/couldn’t confirm that it’s back on.*Check your connection/, shown)
    ).toBeInTheDocument();
    expect(dialog(/Put Sat, Jan 2, 2027/)).toBeInTheDocument();
  });

  it.each([
    [429, 'rate_limit_exceeded', 'Too many requests. Try again later.'],
    [401, 'not_authenticated', 'Your session has expired. Log in again in another tab'],
  ])('a %i did nothing, so it asks for nothing again', async (status, code, text) => {
    show(JAN2_OFF, `/events/${SLUG}?date=${JAN2.uuid}`);
    await press(BACK_ON);
    service.restoreDate.mockRejectedValue(
      new EventRequestError(status === 429 ? 'rate_limited' : 'refused', text, { status, code })
    );
    await confirm(BACK_ON);
    expect(await screen.findByText(new RegExp(text), shown)).toBeInTheDocument();
    expect(service.get).toHaveBeenCalledTimes(1);
    expect(dialog(/Put Sat, Jan 2, 2027/)).toBeInTheDocument();
  });

  it.each([
    ['the event', chooseEvent, 'cancel', 'Cancel event'],
    ['a date', chooseDate, 'cancelDate', 'Cancel date'],
  ] as const)(
    'a member who may not manage it any more sees that, and no way to cancel %s',
    async (_what, choose, method, yes) => {
      show(LIVE);
      await choose();
      service[method].mockRejectedValue(
        new EventRequestError('refused', 'You do not have permission to perform this action.', {
          status: 403,
          code: 'permission_denied',
        })
      );
      service.get.mockResolvedValue(
        market([DEC26, JAN2, JAN9], { can_edit: false, cancel_scope: null })
      );
      await confirm(yes);
      const news = await screen.findByText('You can’t manage this event any more.', shown);
      await noDialog();
      expect(service.get).toHaveBeenCalledTimes(2);
      expect(news).toHaveFocus();
      expect(screen.queryByText('You’re hosting this event')).not.toBeInTheDocument();
      expect(screen.queryByRole('button', { name: /cancel|edit/i })).not.toBeInTheDocument();
      expect(replyButtons()).toHaveLength(2);
    }
  );

  it('says why also when the event cannot be loaded again', async () => {
    show(JAN2_OFF, `/events/${SLUG}?date=${JAN2.uuid}`);
    await press(BACK_ON);
    service.restoreDate.mockRejectedValue(
      new EventRequestError('refused', 'No.', { status: 403, code: 'permission_denied' })
    );
    service.get.mockRejectedValue(offline);
    await confirm(BACK_ON);
    const news = await screen.findByText('You can’t manage this event any more.', shown);
    await noDialog();
    expect(news).toBeInTheDocument();
    expect(announced('polite')).toHaveTextContent('You can’t manage this event any more.');
  });

  it('a CSRF refusal is not that: it can be sent again', async () => {
    show(LIVE);
    await chooseDate();
    service.cancelDate.mockRejectedValue(
      new EventRequestError('refused', 'CSRF Failed: CSRF token missing.', { status: 403 })
    );
    await confirm('Cancel date');
    expect(await screen.findByText('That didn’t go through. Try again.', shown)).toBeVisible();
    expect(service.get).toHaveBeenCalledTimes(1);
    expect(dialog('Cancel Sat, Dec 26?')).toBeInTheDocument();
  });

  it('the same failure twice is announced twice', async () => {
    show(LIVE);
    await chooseDate();
    service.cancelDate.mockRejectedValueOnce(offline);
    await confirm('Cancel date');
    await waitFor(() => expect(announced('assertive')).toHaveTextContent('still on. Try again.'));
    const again = pending<EventDetail>();
    service.cancelDate.mockReturnValueOnce(again.promise.then(() => Promise.reject(offline)));
    await confirm('Cancel date');
    expect(announced('assertive')).toBeEmptyDOMElement();
    again.resolve(LIVE);
    await waitFor(() => expect(announced('assertive')).toHaveTextContent('still on. Try again.'));
  });

  it('a date taken off, and an event removed', async () => {
    show(LIVE);
    await chooseDate();
    service.cancelDate.mockRejectedValue(new EventGone());
    service.get.mockResolvedValue(market([JAN2, JAN9]));
    await confirm('Cancel date');
    expect(await screen.findByText('Sat, Dec 26 was taken off.', shown)).toBeInTheDocument();
    await chooseEvent();
    service.cancel.mockRejectedValue(new EventGone());
    service.get.mockRejectedValue(new EventGone());
    await confirm('Cancel event');
    expect(await screen.findByText('This event isn’t available', shown)).toBeInTheDocument();
  });
});

describe('With the list behind', () => {
  const summary = { ...LIVE };
  const card = (row: EventDateRow): DateCard => ({ ...row, event: summary });
  const link = (row: EventDateRow) => document.getElementById(`event-date-${row.uuid}`);
  const open = async (event: EventDetail, rows: EventDateRow[], query = '', at = rows[0]) => {
    window.matchMedia = (media: string) =>
      ({ ...originalMatchMedia(media), matches: media.includes('1024') }) as MediaQueryList;
    service.options.mockResolvedValue({
      can_create: true,
      has_hosted: true,
      categories: [],
      countries: [],
      cities: [],
    });
    service.list.mockResolvedValue({ results: rows.map(card), next: null });
    show(event, `/events${query}`);
    await waitFor(() => expect(link(at)).toBeVisible());
    await userEvent.click(link(at)!);
    return screen.findByRole('dialog', { name: TITLE });
  };

  it('a cancelled date leaves it, and comes back with the date', async () => {
    const panel = await open(LIVE, [DEC26, JAN2, JAN9]);
    await chooseDate();
    service.cancelDate.mockResolvedValue(market([off(DEC26), JAN2, JAN9]));
    await confirm('Cancel date');
    await waitFor(() => expect(link(DEC26)).not.toBeInTheDocument());
    expect(link(JAN2)).toBeInTheDocument();
    expect(within(panel).getByText('This date is cancelled')).toBeInTheDocument();
    expect(within(panel).getByRole('button', { name: 'Cancel event' })).toHaveFocus();
    await press(BACK_ON);
    service.restoreDate.mockResolvedValue(LIVE);
    await confirm(BACK_ON);
    await waitFor(() => expect(link(DEC26)).toBeInTheDocument());
    expect(within(panel).getByText('Saturday, December 26')).toHaveFocus();
  });

  it.each(['?mine=hosting', '?mine=attending'])(
    'keeps a date that could not be looked up after: %s',
    async (query) => {
      const day = (i: number) => new Date(Date.UTC(2027, 0, 1 + i)).toISOString().slice(0, 10);
      const all = Array.from({ length: 70 }, (_, i) => date(day(i)));
      const page = (rows: EventDateRow[]) => market(rows, { upcoming_dates_count: 70 });
      await open(page([...all.slice(0, 60), all[65]]), [all[65]], query);
      await chooseDate();
      service.cancelDate.mockResolvedValue(page(all.slice(0, 60)));
      service.get.mockRejectedValue(offline);
      await confirm('Cancel date');
      await waitFor(() => expect(link(all[65])).toHaveTextContent('Cancelled'));
    }
  );

  it('asks for the list again on closing when that failed, once', async () => {
    await open(market([off(DEC26), JAN2]), [JAN2]);
    await press(`${BACK_ON}: Sat, Dec 26`);
    service.restoreDate.mockResolvedValue(market([DEC26, JAN2]));
    service.list.mockRejectedValueOnce(offline);
    await confirm(BACK_ON);
    await noQuestion();
    expect(link(DEC26)).not.toBeInTheDocument();
    service.list.mockResolvedValue({ results: [DEC26, JAN2].map(card), next: null });
    await press('Close');
    await waitFor(() => expect(link(DEC26)).toBeInTheDocument());
    expect(service.list).toHaveBeenCalledTimes(3);
  });

  it('every date of a cancelled event leaves it', async () => {
    await open(LIVE, [DEC26, JAN2, JAN9]);
    await chooseEvent();
    service.cancel.mockResolvedValue(cancelledMarket([DEC26, JAN2, JAN9]));
    await confirm('Cancel event');
    await waitFor(() => expect(link(DEC26)).not.toBeInTheDocument());
    expect(link(JAN9)).not.toBeInTheDocument();
  });

  it('under Hosting they stay, marked, and are unmarked again', async () => {
    await open(LIVE, [DEC26, JAN2], '?mine=hosting');
    await chooseEvent();
    service.cancel.mockResolvedValue(cancelledMarket([DEC26, JAN2, JAN9]));
    await confirm('Cancel event');
    await waitFor(() => expect(link(DEC26)).toHaveTextContent('Cancelled'));
    expect(link(JAN2)).toHaveTextContent('Cancelled');
    await press(BACK_ON);
    service.restore.mockResolvedValue(JAN2_OFF);
    service.list.mockResolvedValue({ results: [DEC26, off(JAN2)].map(card), next: null });
    await confirm(BACK_ON);
    await waitFor(() => expect(link(DEC26)).toHaveTextContent('18 attending'));
    expect(link(JAN2)).toHaveTextContent('Cancelled');
  });

  it('a date found cancelled leaves it too', async () => {
    await open(LIVE, [DEC26, JAN2, JAN9]);
    await chooseDate();
    service.cancelDate.mockRejectedValue(refused('date_cancelled', 'This date is cancelled.'));
    service.get.mockResolvedValue(market([off(DEC26), JAN2, JAN9]));
    await confirm('Cancel date');
    await waitFor(() => expect(link(DEC26)).not.toBeInTheDocument());
  });

  it('one Escape closes the question only', async () => {
    await open(LIVE, [DEC26, JAN2, JAN9]);
    await chooseDate();
    await userEvent.keyboard('{Escape}');
    expect(screen.queryByRole('dialog', { name: /^Cancel Sat/ })).not.toBeInTheDocument();
    expect(dialog(TITLE)).toBeInTheDocument();
    expect(button('Cancel event')).toHaveFocus();
  });

  it('a slow reload does not undo a newer save on the card', async () => {
    await open(LIVE, [DEC26, JAN2]);
    const editDate = async () => {
      await press('Edit');
      await press('Continue');
    };
    const note = (value: string) =>
      fireEvent.change(screen.getByLabelText('Note for this date'), { target: { value } });
    await editDate();
    service.updateDate.mockRejectedValueOnce(offline);
    note('Back hall');
    await press('Save');
    await screen.findByText(/couldn’t confirm/, shown);
    const slow = pending<EventDetail>();
    service.get.mockReturnValue(slow.promise);
    await press('Back');
    await editDate();
    note('Front hall');
    service.updateDate.mockResolvedValue({ ...DEC26, note: 'Front hall' });
    await press('Save');
    await waitFor(() => expect(link(DEC26)).toHaveTextContent('Front hall'));
    slow.resolve(market([{ ...DEC26, note: 'Back hall' }, JAN2]));
    await slow.promise;
    await new Promise((resolve) => setTimeout(resolve));
    expect(link(DEC26)).toHaveTextContent('Front hall');
  });
});

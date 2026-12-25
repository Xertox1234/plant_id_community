import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { act, render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter, Route, Routes, useLocation, useNavigate } from 'react-router-dom';
import EventPage from './EventPage';
import { AnnouncerProvider } from '../../contexts/AnnouncerContext';
import { EventGone, EventRequestError, eventsService } from '../../services/eventsService';
import { coverUploads } from '../../utils/eventCover';
import type { DateCard, EventDateRow, EventDetail, MemberCard } from '../../types/events';

const auth = vi.hoisted(() => ({
  user: null as { id: number; username: string } | null,
  isAuthenticated: false,
  isLoading: false,
}));
vi.mock('../../contexts/AuthContext', () => ({ useAuth: () => auth }));
vi.mock('../../services/eventsService', async (orig) => {
  const actual = await orig<typeof import('../../services/eventsService')>();
  return {
    ...actual,
    eventsService: {
      get: vi.fn(),
      setCover: vi.fn(),
      reply: vi.fn(),
      attendees: vi.fn(),
      report: vi.fn(),
      datesOf: vi.fn(),
      calendarUrl: actual.eventsService.calendarUrl,
    },
  };
});
const service = vi.mocked(eventsService);
const offline = new EventRequestError('offline', 'Check your connection and try again.');
const refused = (code: string, message: string) =>
  new EventRequestError('refused', message, { status: 409, code });

const SLUG = 'riverside-market-a1b2c3';

/** 9 AM to 3 PM in Calgary on `day`, called by its day. */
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
const DEC26 = date('2026-12-26', { note: 'Indoors today' });
const JAN2 = date('2027-01-02', { cancelled: true, note: 'Hall closed for New Year' });
const JAN9 = date('2027-01-09', { attending_count: 11 });
const DEC19 = date('2026-12-19', { attending_count: 22 });

const detail = (over: Partial<EventDetail> = {}): EventDetail => ({
  slug: SLUG,
  title: 'Riverside Farmers Market',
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
  description: 'Thirty growers.\nCash and card.\n\nFree parking.',
  online_url: '',
  external_url: '',
  repeat: { interval: 1, weekdays: [5], until: '2027-04-24' },
  start_date: '2026-12-19',
  start_time: '09:00',
  end_date: '2026-12-19',
  end_time: '15:00',
  can_edit: false,
  can_restore: false,
  cancel_scope: null,
  has_reported: false,
  next_date: DEC26,
  upcoming_dates: [DEC26, JAN2, JAN9],
  upcoming_dates_count: 3,
  past_dates: [DEC19],
  discussion: null,
  ...over,
});
const person = (username: string): MemberCard => ({
  username,
  display_name: `Real ${username}`,
  avatar_url: null,
});

const signIn = (username = 'fernkeeper') => {
  auth.user = { id: 7, username };
  auth.isAuthenticated = true;
};

/** A promise answered by hand. */
function pending<T>() {
  let resolve!: (value: T) => void;
  let reject!: (error: unknown) => void;
  const promise = new Promise<T>((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
}

function Location() {
  const { pathname, search, state } = useLocation();
  const navigate = useNavigate();
  return (
    <>
      <output data-testid="location">{pathname + search}</output>
      <output data-testid="state">{JSON.stringify(state)}</output>
      <button onClick={() => void navigate(-1)}>Back</button>
    </>
  );
}
const url = () => screen.getByTestId('location').textContent;
const state = () => JSON.parse(screen.getByTestId('state').textContent || 'null');

function tree(entries: (string | { pathname: string; search?: string; state: unknown })[]) {
  return (
    <AnnouncerProvider>
      <MemoryRouter initialEntries={entries}>
        <main>
          <Routes>
            <Route path="/events/:slug" element={<EventPage />} />
            <Route path="*" element={<p>Elsewhere</p>} />
          </Routes>
        </main>
        <Location />
      </MemoryRouter>
    </AnnouncerProvider>
  );
}
const renderPage = async (path = `/events/${SLUG}`) => {
  render(tree(['/before', path]));
  await screen.findByRole('heading', { level: 1 });
};

const attending = () => screen.getByRole('button', { name: 'Attending' });
const notAttending = () => screen.getByRole('button', { name: 'Not attending' });
const when = () => screen.getByText('Saturday, December 26').parentElement?.textContent;
const noReplyButtons = () => {
  expect(screen.queryByRole('button', { name: 'Attending' })).not.toBeInTheDocument();
  expect(screen.queryByRole('button', { name: 'Not attending' })).not.toBeInTheDocument();
};
const otherDates = () =>
  within(screen.getByRole('heading', { name: 'Other dates' }).closest('section')!);
/** The page without the announcer, which says some of the same things. */
const page = () => within(screen.getByRole('main'));
const announced = (politeness: 'polite' | 'assertive') =>
  document.querySelector(`[data-announcer="${politeness}"]`);

const originalMatchMedia = window.matchMedia;
const wideScreen = () => {
  window.matchMedia = (query: string) =>
    ({ ...originalMatchMedia(query), matches: query.includes('1024') }) as MediaQueryList;
};

beforeEach(() => {
  vi.useFakeTimers({ toFake: ['Date'], now: new Date('2026-12-24T18:00:00Z') });
  vi.stubEnv('TZ', 'America/Edmonton');
  auth.user = null;
  auth.isAuthenticated = false;
  auth.isLoading = false;
  service.get.mockResolvedValue(detail());
  service.attendees.mockResolvedValue({ results: [person('leaf_ledger')], next: null });
});
afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllEnvs();
  vi.restoreAllMocks();
  window.matchMedia = originalMatchMedia;
});

describe('EventPage: what it says', () => {
  it('reads signed out, without names or a report button', async () => {
    await renderPage();
    expect(
      screen.getByRole('heading', { level: 1, name: 'Riverside Farmers Market' })
    ).toBeInTheDocument();
    expect(screen.getByText('Saturday, December 26')).toBeInTheDocument();
    expect(when()).toBe('Saturday, December 269:00 AM to 3:00 PMEvery Saturday until Apr 24, 2027');
    expect(screen.getByText('Riverside Hall')).toBeInTheDocument();
    expect(screen.getByText('1180 Bow Trail, Calgary, AB')).toBeInTheDocument();
    expect(screen.getByText(/Indoors today/)).toBeInTheDocument();
    expect(screen.getByText('18 attending')).toBeInTheDocument();
    expect(screen.getByText('Log in to reply and see who’s attending.')).toBeInTheDocument();
    expect(service.attendees).not.toHaveBeenCalled();
    expect(screen.queryByRole('button', { name: 'Report' })).not.toBeInTheDocument();
    expect(document.title).toBe('Riverside Farmers Market · Houseplant MD');
  });

  it('says whose time it is to a reader elsewhere', async () => {
    vi.stubEnv('TZ', 'America/Vancouver');
    await renderPage();
    expect(when()).toContain('9:00 AM to 3:00 PM Calgary time');
  });

  it('shows the host by username, linked to their profile', async () => {
    await renderPage();
    expect(screen.getByRole('link', { name: 'riverside_market' })).toHaveAttribute(
      'href',
      '/forum/users/riverside_market'
    );
    expect(screen.queryByText(/Rita/)).not.toBeInTheDocument();
  });

  it('never links a deleted host', async () => {
    service.get.mockResolvedValue(
      detail({ host: { username: '[deleted]', display_name: '[deleted]', avatar_url: null } })
    );
    await renderPage();
    expect(screen.getByText('[deleted]').closest('a')).toBeNull();
  });

  it('keeps the description’s line breaks, and shows its tags as text', async () => {
    service.get.mockResolvedValue(
      detail({ description: 'One\nTwo\n\n<b>Three</b><img src=x onerror=alert(1)>' })
    );
    await renderPage();
    const first = screen.getByText(/One/);
    expect(first.textContent).toBe('One\nTwo');
    expect(first).toHaveClass('whitespace-pre-line');
    expect(screen.getByText('<b>Three</b><img src=x onerror=alert(1)>')).toBeInTheDocument();
  });

  it('links the web page by its real address, in a new tab', async () => {
    service.get.mockResolvedValue(detail({ external_url: 'https://market.example/winter?a=1' }));
    await renderPage();
    const link = screen.getByRole('link', { name: /market\.example/ });
    expect(link).toHaveAttribute('href', 'https://market.example/winter?a=1');
    expect(link).toHaveAttribute('target', '_blank');
    expect(link.getAttribute('rel')).toContain('noopener');
  });

  it('renders no link for a javascript: address', async () => {
    service.get.mockResolvedValue(
      detail({
        external_url: 'javascript:alert(1)',
        online_url: 'javascript:alert(2)',
        is_online: true,
      })
    );
    await renderPage();
    const hrefs = [...document.querySelectorAll('a')].map((a) => a.getAttribute('href'));
    expect(hrefs.filter((href) => href?.startsWith('javascript'))).toEqual([]);
    expect(screen.getByText('Online')).toBeInTheDocument();
    expect(screen.queryByRole('link', { name: /join/i })).not.toBeInTheDocument();
  });

  it('gives an online event its join link', async () => {
    service.get.mockResolvedValue(
      detail({ is_online: true, city: '', venue_name: '', online_url: 'https://meet.example/x' })
    );
    await renderPage();
    expect(screen.getByRole('link', { name: /join link.*meet\.example/ })).toHaveAttribute(
      'href',
      'https://meet.example/x'
    );
  });

  it('lets the host reply like anyone, and cancel, and offers no forum thread yet', async () => {
    signIn('riverside_market');
    service.get.mockResolvedValue(
      detail({ can_edit: true, cancel_scope: { dates: 2, people: 29 } })
    );
    await renderPage();
    await screen.findByText('Will you be there?');
    expect(screen.getByRole('button', { name: 'Cancel event' })).toBeInTheDocument();
    expect(screen.queryByText(/forum thread/i)).not.toBeInTheDocument();
  });
});

describe('EventPage: which date', () => {
  it('opens at ?date=, a past one too', async () => {
    await renderPage(`/events/${SLUG}?date=2026-12-19`);
    expect(screen.getByText('Saturday, December 19')).toBeInTheDocument();
    expect(screen.getByText('This date is over')).toBeInTheDocument();
    noReplyButtons();
    expect(screen.queryByRole('link', { name: 'Add to calendar' })).not.toBeInTheDocument();
  });

  it('falls back to the next date for a date it does not know', async () => {
    await renderPage(`/events/${SLUG}?date=nope`);
    expect(screen.getByText('Saturday, December 26')).toBeInTheDocument();
  });

  it('falls back to the newest past date when none is coming', async () => {
    service.get.mockResolvedValue(
      detail({
        next_date: null,
        upcoming_dates: [],
        upcoming_dates_count: 0,
        past_dates: [DEC19, date('2026-12-12')],
      })
    );
    await renderPage();
    expect(screen.getByText('Saturday, December 19')).toBeInTheDocument();
    expect(screen.getByText('This event is over')).toBeInTheDocument();
    noReplyButtons();
  });

  it('knows a next date that lies past the first 60', async () => {
    const late = date('2027-06-05');
    service.get.mockResolvedValue(detail({ next_date: late, upcoming_dates: [JAN2] }));
    await renderPage(`/events/${SLUG}?date=2027-06-05`);
    expect(screen.getByText('Saturday, June 5, 2027')).toBeInTheDocument();
  });

  it('puts another date in the URL in place of this one, and moves focus to it', async () => {
    render(
      tree(['/before', { pathname: `/events/${SLUG}`, search: '?x=1', state: { panel: true } }])
    );
    await userEvent.click(await screen.findByRole('button', { name: /Jan 9, 2027/ }));
    expect(url()).toBe(`/events/${SLUG}?x=1&date=2027-01-09`);
    expect(state()).toEqual({ panel: true });
    expect(screen.getByText('Saturday, January 9, 2027')).toHaveFocus();
    expect(screen.getByText('11 attending')).toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'Back' }));
    expect(url()).toBe('/before');
  });

  it('lists the other dates, and says which are cancelled', async () => {
    await renderPage();
    const rows = otherDates().getAllByRole('button');
    expect(rows.map((r) => r.textContent)).toEqual([
      expect.stringMatching(/Sat, Jan 2, 2027.*Hall closed for New Year.*Cancelled/),
      expect.stringMatching(/Sat, Jan 9, 2027.*9:00 AM to 3:00 PM.*11 attending/),
    ]);
  });

  it('shows a cancelled date with its reason and the next one, and no buttons', async () => {
    await renderPage(`/events/${SLUG}?date=2027-01-02`);
    expect(screen.getByText('This date is cancelled')).toBeInTheDocument();
    expect(screen.getByText('Hall closed for New Year')).toBeInTheDocument();
    expect(screen.getByText('The next one is on Saturday, December 26.')).toBeInTheDocument();
    noReplyButtons();
    expect(screen.queryByRole('link', { name: 'Add to calendar' })).not.toBeInTheDocument();
  });

  it('shows a cancelled event as cancelled, with no buttons', async () => {
    signIn();
    const off = { ...JAN9, cancelled: true };
    service.get.mockResolvedValue(
      detail({
        status: 'cancelled',
        next_date: null,
        upcoming_dates: [off],
        upcoming_dates_count: 1,
        past_dates: [],
      })
    );
    await renderPage();
    expect(screen.getByText('This event is cancelled')).toBeInTheDocument();
    expect(screen.getByText('Saturday, January 9, 2027')).toBeInTheDocument();
    noReplyButtons();
    expect(service.attendees).not.toHaveBeenCalled();
    expect(screen.getByRole('button', { name: 'Report' })).toBeInTheDocument();
  });

  it('shows all the dates, paging past the first 60', async () => {
    const day = (i: number) => new Date(Date.UTC(2027, 0, 2 + i)).toISOString().slice(0, 10);
    const all = Array.from({ length: 62 }, (_, i) => date(day(i)));
    const cards = all.map((d) => ({ ...d, event: detail() }) as DateCard);
    service.get.mockResolvedValue(
      detail({ next_date: all[0], upcoming_dates: all.slice(0, 60), upcoming_dates_count: 62 })
    );
    service.datesOf
      .mockResolvedValueOnce({ results: cards.slice(0, 40), next: 'page-2' })
      .mockRejectedValueOnce(offline)
      .mockResolvedValueOnce({ results: cards.slice(0, 40), next: 'page-2' })
      .mockResolvedValueOnce({ results: cards.slice(40), next: null });
    await renderPage();
    expect(otherDates().getAllByRole('listitem')).toHaveLength(4);

    await userEvent.click(screen.getByRole('button', { name: 'Show all 62 dates' }));
    expect(otherDates().getAllByRole('listitem')).toHaveLength(59);
    expect(within(otherDates().getAllByRole('listitem')[4]).getByRole('button')).toHaveFocus();
    expect(await screen.findByText(/Check your connection/)).toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'Try again' }));
    await waitFor(() => expect(otherDates().getAllByRole('listitem')).toHaveLength(61));
    expect(service.datesOf).toHaveBeenLastCalledWith(SLUG, 'page-2');
    expect(screen.queryByRole('button', { name: /Show all|Try again/ })).not.toBeInTheDocument();

    await userEvent.click(otherDates().getAllByRole('button').at(-1)!);
    expect(url()).toContain(`date=${day(61)}`);
    expect(screen.getByText(/, March 4, 2027/)).toBeInTheDocument();
  });
});

describe('EventPage: a date past the limits', () => {
  it('asks the API for the date in the URL and shows that day', async () => {
    const old = date('2026-05-02');
    service.get.mockResolvedValue(detail({ past_dates: [DEC19, old] }));
    await renderPage(`/events/${SLUG}?date=2026-05-02`);
    expect(service.get.mock.calls).toEqual([[SLUG, '2026-05-02']]);
    expect(screen.getByText('Saturday, May 2')).toBeInTheDocument();
    noReplyButtons();
  });

  it('sends nothing when a listed date is picked', async () => {
    await renderPage();
    await userEvent.click(screen.getByRole('button', { name: /Jan 9, 2027/ }));
    expect(service.get).toHaveBeenCalledTimes(1);
  });

  it('fetches the dates between the first 60 and the one shown', async () => {
    const day = (i: number) => new Date(Date.UTC(2027, 0, 2 + i)).toISOString().slice(0, 10);
    const all = Array.from({ length: 70 }, (_, i) => date(day(i)));
    const loaded = [...all.slice(0, 60), all[68]];
    service.get.mockResolvedValue(
      detail({ next_date: all[0], upcoming_dates: loaded, upcoming_dates_count: 70 })
    );
    service.datesOf.mockResolvedValue({
      results: all.map((d) => ({ ...d, event: detail() }) as DateCard),
      next: null,
    });
    await renderPage(`/events/${SLUG}?date=${day(68)}`);
    await userEvent.click(screen.getByRole('button', { name: 'Show all 70 dates' }));
    await waitFor(() => expect(otherDates().getAllByRole('listitem')).toHaveLength(69));
    const last = otherDates().getAllByRole('listitem').slice(-2);
    expect(last[0]).toHaveTextContent('Mar 10, 2027');
    expect(last[1]).toHaveTextContent('Mar 12, 2027');
    expect(screen.queryByRole('button', { name: /Show all/ })).not.toBeInTheDocument();
  });
});

describe('EventPage: replying', () => {
  it.each(['Attending', 'Not attending'])(
    'sends a signed-out reader who presses %s to log in and back',
    async (name) => {
      await renderPage(`/events/${SLUG}?date=2027-01-09`);
      await userEvent.click(screen.getByRole('button', { name }));
      expect(url()).toBe('/login');
      expect(state().from).toEqual({
        pathname: `/events/${SLUG}`,
        search: '?date=2027-01-09',
      });
      expect(service.reply).not.toHaveBeenCalled();
    }
  );

  it('shows the reply at once, then the count the API gives, for one request', async () => {
    signIn();
    const answer = pending<{ attending_count: number; my_reply: 'attending' }>();
    service.reply.mockReturnValue(answer.promise);
    await renderPage();
    await userEvent.click(attending());
    expect(attending()).toHaveAttribute('aria-pressed', 'true');
    expect(screen.getByText('You’re attending')).toBeInTheDocument();
    await userEvent.click(attending());
    await userEvent.click(notAttending());
    expect(service.reply.mock.calls).toEqual([[SLUG, '2026-12-26', 'attending']]);

    await act(async () => answer.resolve({ attending_count: 25, my_reply: 'attending' }));
    expect(screen.getByRole('button', { name: /25 attending/ })).toBeInTheDocument();
    expect(attending()).toHaveAttribute('aria-pressed', 'true');
  });

  it('withdraws the reply already given', async () => {
    signIn();
    const mine = { ...DEC26, my_reply: 'not_attending' as const };
    service.get.mockResolvedValue(detail({ next_date: mine, upcoming_dates: [mine] }));
    service.reply.mockResolvedValue({ attending_count: 18, my_reply: null });
    await renderPage();
    expect(screen.getByText('You’re not attending')).toBeInTheDocument();
    await userEvent.click(notAttending());
    expect(service.reply).toHaveBeenCalledWith(SLUG, '2026-12-26', null);
    expect(screen.getByText('Will you be there?')).toBeInTheDocument();
  });

  it('goes back, with the reason, when the reply is refused', async () => {
    signIn();
    service.reply.mockRejectedValueOnce(offline);
    await renderPage();
    await userEvent.click(attending());
    expect(await page().findByText(/Your reply was not saved/)).toHaveTextContent(
      'Check your connection and try again.'
    );
    expect(attending()).toHaveAttribute('aria-pressed', 'false');
    expect(announced('assertive')).toHaveTextContent('Check your connection');

    service.reply.mockResolvedValueOnce({ attending_count: 19, my_reply: 'attending' });
    await userEvent.click(attending());
    await screen.findByRole('button', { name: /19 attending/ });
    expect(page().queryByText(/was not saved/)).not.toBeInTheDocument();
  });

  it('says a session has expired rather than quoting the API', async () => {
    signIn();
    service.reply.mockRejectedValue(
      new EventRequestError('refused', 'Authentication credentials were not provided.', {
        status: 401,
      })
    );
    await renderPage();
    await userEvent.click(attending());
    expect(await page().findByText(/Your session has expired/)).toBeInTheDocument();
  });

  it('keeps an answer with the date it was sent for', async () => {
    signIn();
    const answer = pending<{ attending_count: number; my_reply: 'attending' }>();
    service.reply.mockReturnValue(answer.promise);
    await renderPage();
    await userEvent.click(attending());
    await userEvent.click(screen.getByRole('button', { name: /Jan 9, 2027/ }));
    expect(attending()).toHaveAttribute('aria-pressed', 'false');

    await act(async () => answer.resolve({ attending_count: 19, my_reply: 'attending' }));
    expect(attending()).toHaveAttribute('aria-pressed', 'false');
    expect(screen.getByText('Will you be there?')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: /11 attending/ })).toBeInTheDocument();
    // Its own row in the list has it.
    expect(otherDates().getByRole('button', { name: /Dec 26/ })).toHaveTextContent('Attending');
  });

  it.each([
    ['date_cancelled', 'This date is cancelled'],
    ['date_over', 'This date is over'],
    ['not_live', 'This event is cancelled'],
  ])('reloads after %s and stays on that date', async (code, title) => {
    signIn();
    service.reply.mockRejectedValue(refused(code, `${title}.`));
    await renderPage();
    const now = { ...DEC26, cancelled: code !== 'date_over', note: '' };
    service.get.mockResolvedValue(
      detail({
        status: code === 'not_live' ? 'cancelled' : 'live',
        next_date: code === 'not_live' ? null : JAN9,
        upcoming_dates: code === 'date_over' ? [JAN9] : [now, JAN9],
        past_dates: code === 'date_over' ? [now] : [],
      })
    );
    await userEvent.click(attending());
    await waitFor(() => expect(screen.getByText(title)).toHaveFocus());
    expect(service.get).toHaveBeenCalledTimes(2);
    expect(screen.getByText('Saturday, December 26')).toBeInTheDocument();
    expect(announced('assertive')).toHaveTextContent(`${title}.`);
    noReplyButtons();
  });

  it.each([
    ['over', refused('date_over', 'This date is over.')],
    ['gone', new EventGone()],
  ])('takes the reply back before it reloads for a date that is %s', async (_why, error) => {
    signIn();
    service.reply.mockRejectedValue(error);
    await renderPage();
    service.get.mockReturnValue(pending<EventDetail>().promise);
    await userEvent.click(attending());
    expect(service.get).toHaveBeenCalledTimes(2);
    expect(attending()).toHaveAttribute('aria-pressed', 'false');
    expect(screen.getByText('Will you be there?')).toBeInTheDocument();
  });

  it('does not come back to a date the reader has left', async () => {
    signIn();
    const answer = pending<never>();
    service.reply.mockReturnValue(answer.promise);
    await renderPage();
    await userEvent.click(attending());
    await userEvent.click(screen.getByRole('button', { name: /Jan 9, 2027/ }));
    await act(async () => answer.reject(refused('date_over', 'This date is over.')));
    expect(url()).toBe(`/events/${SLUG}?date=2027-01-09`);
  });

  it('shows the not-available page when the event was removed meanwhile', async () => {
    signIn();
    service.reply.mockRejectedValue(new EventGone());
    await renderPage();
    service.get.mockRejectedValue(new EventGone());
    await userEvent.click(attending());
    expect(
      await screen.findByRole('heading', { name: 'This event isn’t available' })
    ).toBeInTheDocument();
  });

  it('leaves a far date that was removed', async () => {
    signIn();
    const day = (i: number) => new Date(Date.UTC(2027, 0, 2 + i)).toISOString().slice(0, 10);
    const all = Array.from({ length: 70 }, (_, i) => date(day(i)));
    const listed = { next_date: all[0], upcoming_dates: all.slice(0, 60) };
    const far = all[68];
    service.get.mockResolvedValue(
      detail({
        ...listed,
        upcoming_dates: [...listed.upcoming_dates, far],
        upcoming_dates_count: 70,
      })
    );
    service.reply.mockRejectedValue(new EventGone());
    await renderPage(`/events/${SLUG}?date=${far.uuid}`);
    expect(screen.getByText('Thursday, March 11, 2027')).toBeInTheDocument();

    service.get.mockResolvedValue(detail({ ...listed, upcoming_dates_count: 69 }));
    await userEvent.click(attending());
    expect(await screen.findByText('Saturday, January 2, 2027')).toBeInTheDocument();
    expect(page().getByText('The date you replied to was taken off.')).toBeInTheDocument();
    expect(service.get).toHaveBeenCalledTimes(2);

    service.datesOf.mockReturnValue(pending<never>().promise);
    await userEvent.click(screen.getByRole('button', { name: 'Show all 69 dates' }));
    expect(otherDates().getAllByRole('listitem')).toHaveLength(59);
    expect(page().queryByText(/Mar(ch)? 11/)).not.toBeInTheDocument();
  });

  it('says so when only the date was removed', async () => {
    signIn();
    service.reply.mockRejectedValue(new EventGone());
    await renderPage();
    service.get.mockResolvedValue(detail({ next_date: JAN9, upcoming_dates: [JAN9] }));
    await userEvent.click(attending());
    expect(await screen.findByText('Saturday, January 9, 2027')).toBeInTheDocument();
    expect(page().getByText('The date you replied to was taken off.')).toBeInTheDocument();
    expect(attending()).toHaveAttribute('aria-pressed', 'false');
  });
});

describe('EventPage: who is attending', () => {
  const names = Array.from({ length: 8 }, (_, i) => person(`member_${i}`));

  it('opens the names from the count on a narrow screen', async () => {
    signIn();
    await renderPage();
    const count = screen.getByRole('button', { name: /18 attending/ });
    expect(count).toHaveAttribute('aria-expanded', 'false');
    expect(screen.queryByRole('link', { name: 'leaf_ledger' })).not.toBeInTheDocument();
    await userEvent.click(count);
    expect(count).toHaveAttribute('aria-expanded', 'true');
    expect(screen.getByRole('link', { name: 'leaf_ledger' })).toHaveAttribute(
      'href',
      '/forum/users/leaf_ledger'
    );
    expect(screen.queryByText(/Real/)).not.toBeInTheDocument();
  });

  it('lists six beside the event on a wide one, then the rest', async () => {
    wideScreen();
    signIn();
    service.attendees
      .mockResolvedValueOnce({ results: names, next: 'more' })
      .mockResolvedValueOnce({ results: [person('late_one'), person('[deleted]')], next: null });
    await renderPage();
    const list = within(
      (await screen.findByRole('heading', { name: 'Who’s attending' })).closest('section')!
    );
    await waitFor(() => expect(list.getAllByRole('listitem')).toHaveLength(6));
    await userEvent.click(list.getByRole('button', { name: 'Show more' }));
    expect(list.getAllByRole('listitem')).toHaveLength(8);
    expect(list.getByRole('link', { name: 'member_6' })).toHaveFocus();
    await userEvent.click(list.getByRole('button', { name: 'Show more' }));
    const late = await list.findByRole('link', { name: 'late_one' });
    await waitFor(() => expect(late).toHaveFocus());
    expect(list.getByText('[deleted]').closest('a')).toBeNull();
    expect(list.queryByRole('button')).not.toBeInTheDocument();
  });

  it('offers another try when the names fail', async () => {
    wideScreen();
    signIn();
    service.attendees.mockRejectedValueOnce(offline);
    await renderPage();
    await userEvent.click(await screen.findByRole('button', { name: 'Try again' }));
    expect(await screen.findByRole('link', { name: 'leaf_ledger' })).toBeInTheDocument();
  });

  it('offers another try when a refresh of the names fails', async () => {
    wideScreen();
    signIn();
    service.reply.mockResolvedValue({ attending_count: 19, my_reply: 'attending' });
    await renderPage();
    await screen.findByRole('link', { name: 'leaf_ledger' });
    service.attendees.mockRejectedValueOnce(offline);
    await userEvent.click(attending());
    expect(await screen.findByText('These names may be out of date.')).toBeInTheDocument();
    service.attendees.mockResolvedValueOnce({
      results: [person('leaf_ledger'), person('fernkeeper')],
      next: null,
    });
    await userEvent.click(screen.getByRole('button', { name: 'Try again' }));
    expect(await screen.findByRole('link', { name: 'fernkeeper' })).toBeInTheDocument();
    expect(screen.queryByText(/out of date/)).not.toBeInTheDocument();
  });

  it('offers the next page again when it fails', async () => {
    wideScreen();
    signIn();
    service.attendees
      .mockResolvedValueOnce({ results: [person('leaf_ledger')], next: 'more' })
      .mockRejectedValueOnce(offline)
      .mockResolvedValueOnce({ results: [person('late_one')], next: null });
    await renderPage();
    await userEvent.click(await screen.findByRole('button', { name: 'Show more' }));
    expect(await screen.findByText('The rest didn’t load.')).toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'Try again' }));
    const late = await screen.findByRole('link', { name: 'late_one' });
    await waitFor(() => expect(late).toHaveFocus());
    expect(service.attendees).toHaveBeenLastCalledWith(SLUG, '2026-12-26', 'more');
  });

  it('asks again for the names once the viewer has replied', async () => {
    wideScreen();
    signIn();
    service.reply.mockResolvedValue({ attending_count: 19, my_reply: 'attending' });
    await renderPage();
    await screen.findByRole('link', { name: 'leaf_ledger' });
    service.attendees.mockResolvedValue({
      results: [person('leaf_ledger'), person('fernkeeper')],
      next: null,
    });
    await userEvent.click(attending());
    expect(await screen.findByRole('link', { name: 'fernkeeper' })).toBeInTheDocument();
  });
});

describe('EventPage: trying again', () => {
  const again = () => screen.getByRole('button', { name: 'Try again' });
  const loading = () => screen.getByRole('button', { name: 'Loading…' });
  /** The live region with `text` in it, which must be there before the text is. */
  const region = (text: RegExp) => {
    const live = page().getByText(text).closest('[aria-live="polite"]');
    expect(live).not.toBeNull();
    return live!;
  };
  /**
   * Presses the button by keyboard, twice, and fails the request; then again, and
   * answers it. `ask` is the request, called once so far.
   */
  const failThenAnswer = async <T,>(
    ask: { mock: { calls: unknown[] }; mockReturnValueOnce: (value: Promise<T>) => unknown },
    said: RegExp,
    answer: T,
    leave?: () => void
  ) => {
    const calls = ask.mock.calls.length;
    const live = region(said);
    const second = pending<T>();
    ask.mockReturnValueOnce(second.promise);
    again().focus();
    await userEvent.keyboard('{Enter}');
    expect(loading()).toHaveFocus();
    expect(loading()).toHaveAttribute('aria-disabled', 'true');
    expect(loading()).toBeEnabled();
    // Emptied, so that the same words are news again.
    expect(live).toBeEmptyDOMElement();
    await userEvent.keyboard('{Enter}');
    expect(ask.mock.calls).toHaveLength(calls + 1);
    await act(async () => second.reject(offline));
    expect(again()).toHaveFocus();
    expect(region(said)).toBe(live);

    const third = pending<T>();
    ask.mockReturnValueOnce(third.promise);
    await userEvent.keyboard('{Enter}');
    leave?.();
    await act(async () => third.resolve(answer));
    expect(screen.queryByRole('button', { name: /Try again|Loading/ })).toBeNull();
    expect(live).toBeEmptyDOMElement();
  };
  const NAMES = /^The names didn’t load/;

  describe.each([
    ['beside the event', true],
    ['under the count', false],
  ])('for the names %s', (_where, wide) => {
    const openNames = async () => {
      if (wide) wideScreen();
      signIn();
      service.attendees.mockRejectedValueOnce(offline);
      await renderPage();
      if (!wide) await userEvent.click(screen.getByRole('button', { name: /18 attending/ }));
      await screen.findByText(NAMES);
    };

    it('stays on the button, then goes to the first name', async () => {
      await openNames();
      await failThenAnswer(service.attendees, NAMES, {
        results: [person('leaf_ledger'), person('late_one')],
        next: null,
      });
      expect(screen.getByRole('link', { name: 'leaf_ledger' })).toHaveFocus();
    });

    it('goes to the note when there are no names', async () => {
      await openNames();
      await failThenAnswer(service.attendees, NAMES, { results: [], next: null });
      expect(screen.getByText('No names to show you here.')).toHaveFocus();
    });

    it('leaves the reader who has moved on where they are', async () => {
      await openNames();
      await failThenAnswer(
        service.attendees,
        NAMES,
        { results: [person('leaf_ledger')], next: null },
        () => attending().focus()
      );
      expect(attending()).toHaveFocus();
    });
  });

  it('says nothing before a failure', async () => {
    wideScreen();
    signIn();
    const first = pending<{ results: MemberCard[]; next: string | null }>();
    service.attendees.mockReturnValueOnce(first.promise);
    await renderPage();
    const live = [...screen.getByRole('main').querySelectorAll('[aria-live]')];
    await act(async () => first.reject(offline));
    // The region was there, with nothing in it.
    expect(live).toContain(region(NAMES));
  });

  it('goes to the first new name when a refresh works after all', async () => {
    wideScreen();
    signIn();
    service.reply.mockResolvedValue({ attending_count: 19, my_reply: 'attending' });
    await renderPage();
    await screen.findByRole('link', { name: 'leaf_ledger' });
    service.attendees.mockRejectedValueOnce(offline);
    await userEvent.click(attending());
    await screen.findByText(/out of date/);
    await failThenAnswer(service.attendees, /out of date/, {
      results: [person('leaf_ledger'), person('fernkeeper')],
      next: null,
    });
    expect(screen.getByRole('link', { name: 'fernkeeper' })).toHaveFocus();
  });

  it('says again that a refresh failed when the next reply finds the same', async () => {
    wideScreen();
    signIn();
    service.reply
      .mockResolvedValueOnce({ attending_count: 19, my_reply: 'attending' })
      .mockResolvedValueOnce({ attending_count: 18, my_reply: null });
    await renderPage();
    await screen.findByRole('link', { name: 'leaf_ledger' });
    service.attendees.mockRejectedValueOnce(offline);
    await userEvent.click(attending());
    const live = await waitFor(() => region(/out of date/));
    const refresh = pending<{ results: MemberCard[]; next: string | null }>();
    service.attendees.mockReturnValueOnce(refresh.promise);
    await userEvent.click(attending());
    await waitFor(() => expect(live).toBeEmptyDOMElement());
    await act(async () => refresh.reject(offline));
    expect(region(/out of date/)).toBe(live);
  });

  it('does the same for more names', async () => {
    wideScreen();
    signIn();
    service.attendees
      .mockResolvedValueOnce({ results: [person('leaf_ledger')], next: 'more' })
      .mockRejectedValueOnce(offline);
    await renderPage();
    await userEvent.click(await screen.findByRole('button', { name: 'Show more' }));
    await screen.findByText(/^The rest didn’t load/);
    await failThenAnswer(service.attendees, /^The rest didn’t load/, {
      results: [person('late_one')],
      next: null,
    });
    expect(screen.getByRole('link', { name: 'late_one' })).toHaveFocus();
  });

  describe('with a reply just sent', () => {
    type People = { results: MemberCard[]; next: string | null };
    /** Two pages of names shown, and a reply that asks for the first again. */
    const replied = async () => {
      wideScreen();
      signIn();
      service.reply.mockResolvedValue({ attending_count: 19, my_reply: 'attending' });
      const first = pending<People>();
      service.attendees
        .mockResolvedValueOnce({ results: [person('ada')], next: 'page-2' })
        .mockResolvedValueOnce({ results: [person('bee')], next: 'page-3' })
        .mockReturnValueOnce(first.promise);
      await renderPage();
      await userEvent.click(await screen.findByRole('button', { name: 'Show more' }));
      await screen.findByRole('link', { name: 'bee' });
      await userEvent.click(attending());
      await waitFor(() => expect(service.attendees).toHaveBeenCalledTimes(3));
      return first;
    };
    const press = async () => {
      screen.getByRole('button', { name: 'Show more' }).focus();
      await userEvent.keyboard('{Enter}');
      expect(loading()).toHaveFocus();
      expect(loading()).toHaveAttribute('aria-disabled', 'true');
    };

    it('shows more once the new names are in, and goes to the first of them', async () => {
      const first = await replied();
      const more = pending<People>();
      service.attendees.mockReturnValueOnce(more.promise);
      await press();
      await act(async () =>
        first.resolve({ results: [person('fernkeeper'), person('ada')], next: 'new-2' })
      );
      expect(loading()).toHaveFocus();
      await act(async () => more.resolve({ results: [person('bee'), person('cy')], next: null }));
      expect(screen.getByRole('link', { name: 'bee' })).toHaveFocus();
    });

    it('stays on the button, and says so, when they don’t load', async () => {
      const first = await replied();
      await press();
      await act(async () => first.reject(offline));
      expect(screen.getByRole('button', { name: 'Show more' })).toHaveFocus();
      region(/out of date/);
    });

    it('stays among the names when they are all in', async () => {
      const first = await replied();
      await press();
      await act(async () => first.resolve({ results: [person('fernkeeper')], next: null }));
      expect(screen.getByRole('link', { name: 'fernkeeper' })).toHaveFocus();
    });
  });

  it('unfolds names that may be out of date', async () => {
    wideScreen();
    signIn();
    service.reply.mockResolvedValue({ attending_count: 19, my_reply: 'attending' });
    service.attendees
      .mockResolvedValueOnce({ results: 'abcdefgh'.split('').map((n) => person(n)), next: null })
      .mockRejectedValueOnce(offline);
    await renderPage();
    await screen.findByRole('button', { name: 'Show 2 more' });
    await userEvent.click(attending());
    await screen.findByText(/out of date/);
    screen.getByRole('button', { name: 'Show 2 more' }).focus();
    await userEvent.keyboard('{Enter}');
    expect(screen.queryByRole('button', { name: /^Show \d/ })).toBeNull();
    expect(screen.getByRole('link', { name: 'g' })).toHaveFocus();
    expect(again()).toBeVisible();
  });

  describe('for the other dates', () => {
    const day = (i: number) => new Date(Date.UTC(2027, 0, 2 + i)).toISOString().slice(0, 10);
    const all = Array.from({ length: 62 }, (_, i) => date(day(i)));
    const cards = all.map((d) => ({ ...d, event: detail() }) as DateCard);
    const REST = /^The rest didn’t load/;
    const openDates = async (loaded: EventDateRow[], path?: string) => {
      service.get.mockResolvedValue(
        detail({ next_date: all[0], upcoming_dates: loaded, upcoming_dates_count: 62 })
      );
      service.datesOf.mockRejectedValueOnce(offline);
      await renderPage(path);
      await userEvent.click(screen.getByRole('button', { name: 'Show all 62 dates' }));
      await screen.findByText(REST);
    };
    const row = (i: number) => otherDates().getAllByRole('listitem')[i];

    it('stays on the button, then goes to the first new date', async () => {
      await openDates(all.slice(0, 60));
      await failThenAnswer(service.datesOf, REST, { results: cards, next: null });
      expect(row(59)).toHaveTextContent('Mar 3, 2027');
      expect(within(row(59)).getByRole('button')).toHaveFocus();
    });

    it('finds the first new date before one it had', async () => {
      await openDates([...all.slice(0, 59), all[61]], `/events/${SLUG}?date=${day(0)}`);
      await failThenAnswer(service.datesOf, REST, { results: cards, next: null });
      expect(row(58)).toHaveTextContent('Mar 2, 2027');
      expect(within(row(58)).getByRole('button')).toHaveFocus();
    });

    it('stays among the dates when none is new', async () => {
      await openDates(all.slice(0, 60));
      await failThenAnswer(service.datesOf, REST, { results: cards.slice(0, 60), next: null });
      expect(within(row(0)).getByRole('button')).toHaveFocus();
    });

    it('leaves the reader who has moved on where they are', async () => {
      await openDates(all.slice(0, 60));
      await failThenAnswer(service.datesOf, REST, { results: cards, next: null }, () =>
        attending().focus()
      );
      expect(attending()).toHaveFocus();
    });
  });
});

describe('EventPage: calendar, link and report', () => {
  it('downloads the shown date', async () => {
    await renderPage(`/events/${SLUG}?date=2027-01-09`);
    const href = screen.getByRole('link', { name: 'Add to calendar' }).getAttribute('href');
    expect(href).toMatch(new RegExp(`/events/${SLUG}/calendar\\.ics\\?date=2027-01-09$`));
  });

  it('copies the link to the date in the URL, and says so', async () => {
    const write = vi.spyOn(navigator.clipboard, 'writeText').mockResolvedValue();
    await renderPage(`/events/${SLUG}?date=2027-01-09`);
    await userEvent.click(screen.getByRole('button', { name: 'Copy link' }));
    expect(write).toHaveBeenCalledWith(`${window.location.origin}/events/${SLUG}?date=2027-01-09`);
    expect(await screen.findByRole('button', { name: 'Copied' })).toBeInTheDocument();
    expect(announced('polite')).toHaveTextContent('Link copied');
  });

  it('offers the link to select when the clipboard is refused', async () => {
    vi.spyOn(navigator.clipboard, 'writeText').mockRejectedValue(new Error('denied'));
    await renderPage();
    await userEvent.click(screen.getByRole('button', { name: 'Copy link' }));
    const field = await screen.findByRole<HTMLInputElement>('textbox', {
      name: 'Link to this event',
    });
    expect(field).toHaveValue(`${window.location.origin}/events/${SLUG}`);
    expect(field).toHaveAttribute('readonly');
    await waitFor(() => expect(field).toHaveFocus());
    expect(field.selectionEnd).toBe(field.value.length);
  });

  it.each([
    ['who has reported already', 'fernkeeper', { has_reported: true }],
    ['who hosts it', 'riverside_market', {}],
  ])('offers no report to a member %s', async (_who, username, over) => {
    signIn(username);
    service.get.mockResolvedValue(detail(over));
    await renderPage();
    expect(screen.queryByRole('button', { name: 'Report' })).not.toBeInTheDocument();
  });

  it('sends a report once, then hides the button and thanks the member', async () => {
    signIn();
    const sent = pending<void>();
    service.report.mockReturnValue(sent.promise);
    await renderPage();
    await userEvent.click(screen.getByRole('button', { name: 'Report' }));
    const dialog = within(screen.getByRole('dialog', { name: 'Report this event' }));

    await userEvent.click(dialog.getByRole('button', { name: 'Send report' }));
    expect(dialog.getByText('Pick a reason.')).toBeInTheDocument();
    expect(dialog.getByRole('radio', { name: 'Spam' })).toHaveFocus();
    expect(service.report).not.toHaveBeenCalled();

    await userEvent.click(dialog.getByRole('radio', { name: 'Wrong information' }));
    await userEvent.type(dialog.getByRole('textbox'), 'Moved');
    await userEvent.click(dialog.getByRole('button', { name: 'Send report' }));
    await userEvent.click(dialog.getByRole('button', { name: /Sending/ }));
    expect(service.report.mock.calls).toEqual([[SLUG, 'wrong_info', 'Moved']]);

    await act(async () => sent.resolve());
    expect(screen.queryByRole('dialog')).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Report' })).not.toBeInTheDocument();
    expect(screen.getByText(/Thanks for the report/)).toHaveFocus();
  });

  it('keeps Shift+Tab inside the report dialog', async () => {
    signIn();
    await renderPage();
    await userEvent.click(screen.getByRole('button', { name: 'Report' }));
    await userEvent.tab({ shift: true });
    expect(screen.getByRole('button', { name: 'Send report' })).toHaveFocus();
    await userEvent.click(screen.getByRole('radio', { name: 'Unsafe' }));
    await userEvent.tab({ shift: true });
    expect(screen.getByRole('button', { name: 'Send report' })).toHaveFocus();
  });

  it('keeps the dialog and what was typed when sending fails', async () => {
    signIn();
    service.report.mockRejectedValue(offline);
    await renderPage();
    await userEvent.click(screen.getByRole('button', { name: 'Report' }));
    await userEvent.click(screen.getByRole('radio', { name: 'Unsafe' }));
    await userEvent.type(screen.getByRole('textbox'), 'Broken steps');
    await userEvent.click(screen.getByRole('button', { name: 'Send report' }));
    const dialog = within(screen.getByRole('dialog'));
    expect(await dialog.findByText('Check your connection and try again.')).toBeInTheDocument();
    expect(dialog.getByRole('textbox')).toHaveValue('Broken steps');
    expect(dialog.getByRole('radio', { name: 'Unsafe' })).toBeChecked();
  });
});

describe('EventPage: when there is no event', () => {
  it('says a missing event isn’t available, with a way to the list', async () => {
    service.get.mockRejectedValue(new EventGone());
    await renderPage();
    expect(
      screen.getByRole('heading', { level: 1, name: 'This event isn’t available' })
    ).toBeInTheDocument();
    await userEvent.click(screen.getByRole('link', { name: 'See all events' }));
    expect(url()).toBe('/events');
  });

  it('offers another try after any other failure', async () => {
    service.get.mockRejectedValueOnce(offline);
    await renderPage();
    expect(screen.getByText('Check your connection and try again.')).toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'Try again' }));
    expect(
      await screen.findByRole('heading', { name: 'Riverside Farmers Market' })
    ).toBeInTheDocument();
  });

  it('says it is loading', () => {
    service.get.mockReturnValue(pending<EventDetail>().promise);
    render(tree([`/events/${SLUG}`]));
    expect(screen.getByRole('status', { name: 'Loading event' })).toBeInTheDocument();
  });
});

describe('EventPage: just published', () => {
  const photo = new File(['x'], 'market.jpg', { type: 'image/jpeg' });
  const saved = detail({ cover_url: 'https://media.example.com/new.jpg' });
  const setCover = vi.mocked(eventsService.setCover);
  const open = (over: Partial<EventDetail> = {}) => {
    service.get.mockResolvedValue(detail({ can_edit: true, ...over }));
    service.attendees.mockResolvedValue({ results: [], next: null });
    render(tree([{ pathname: `/events/${SLUG}`, state: { published: true } }]));
  };
  /** On the page, not in the live region that repeats it. */
  const shown = { ignore: '[data-announcer]' };
  const cover = () => document.querySelector(`img[src="${saved.cover_url}"]`);
  const button = (name: string) => screen.getByRole('button', { name });

  beforeEach(() => signIn('riverside_market'));
  afterEach(() => act(() => coverUploads.drop(SLUG)));

  it('says that the event is live', async () => {
    open();
    await screen.findByText('Your event is live.', shown);
    await waitFor(() => expect(screen.getByText('Your event is live.', shown)).toHaveFocus());
  });

  it('adds the photo when it arrives', async () => {
    const upload = pending<EventDetail>();
    setCover.mockReturnValue(upload.promise);
    void coverUploads.send(SLUG, photo);
    open();
    await screen.findByText('Your event is live. Adding your photo…', shown);
    await waitFor(() =>
      expect(screen.getByText('Your event is live. Adding your photo…', shown)).toHaveFocus()
    );
    await act(async () => upload.resolve(saved));
    await waitFor(() => expect(screen.getByText('Your event is live.', shown)).toHaveFocus());
    expect(cover()).toBeInTheDocument();
    expect(coverUploads.get(SLUG)).toBeUndefined();
  });

  it('says when the photo failed, and sends the same one again', async () => {
    setCover.mockRejectedValueOnce(offline);
    await coverUploads.send(SLUG, photo);
    open();
    await screen.findByText('Your event is live, but the photo didn’t upload.', shown);
    await waitFor(() =>
      expect(
        screen.getByText('Your event is live, but the photo didn’t upload.', shown)
      ).toHaveFocus()
    );
    const again = pending<EventDetail>();
    setCover.mockReturnValueOnce(again.promise);
    await userEvent.click(button('Try again'));
    expect(setCover).toHaveBeenLastCalledWith(SLUG, photo);
    await waitFor(() => expect(button('Adding…')).toHaveFocus());
    await act(async () => again.resolve(saved));
    expect(cover()).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Try again' })).not.toBeInTheDocument();
    await waitFor(() => expect(screen.getByText('Your event is live.', shown)).toHaveFocus());
  });

  it('still has the photo on another visit to the page', async () => {
    setCover.mockRejectedValue(offline);
    await coverUploads.send(SLUG, photo);
    service.get.mockResolvedValue(detail({ can_edit: true }));
    service.attendees.mockResolvedValue({ results: [], next: null });
    render(tree([`/events/${SLUG}`]));
    expect(await screen.findByText('The photo didn’t upload.', shown)).toBeInTheDocument();
    expect(button('Try again')).toBeInTheDocument();
  });

  it('asks for another photo when the server cannot use this one', async () => {
    setCover
      .mockRejectedValueOnce(refused('invalid', 'Check this value.'))
      .mockResolvedValue(saved);
    await coverUploads.send(SLUG, photo);
    open();
    expect(
      await screen.findByText('The server couldn’t use that photo.', shown)
    ).toBeInTheDocument();
    expect(button('Choose another')).toBeInTheDocument();
    const other = new File(['y'], 'other.png', { type: 'image/png' });
    await userEvent.upload(screen.getByTestId('event-photo-input'), other);
    expect(setCover).toHaveBeenLastCalledWith(SLUG, other);
    await waitFor(() => expect(cover()).toBeInTheDocument());
    expect(await screen.findByText('Your event is live.', shown)).toBeInTheDocument();
  });

  it('can go without the photo', async () => {
    setCover.mockRejectedValue(offline);
    await coverUploads.send(SLUG, photo);
    open();
    await userEvent.click(await screen.findByRole('button', { name: 'Skip the photo' }));
    expect(coverUploads.get(SLUG)).toBeUndefined();
    await waitFor(() => expect(screen.getByText('Your event is live.', shown)).toHaveFocus());
  });

  it('without a new one, does not deny the photo there is', async () => {
    const skip = async (cover_url: string | null) => {
      setCover.mockRejectedValue(offline);
      await coverUploads.send(SLUG, photo);
      service.get.mockResolvedValue(detail({ can_edit: true, cover_url }));
      const { unmount } = render(tree([`/events/${SLUG}`]));
      await userEvent.click(await screen.findByRole('button', { name: 'Skip the photo' }));
      return unmount;
    };
    const unmount = await skip('https://media.example/a.webp');
    expect(screen.getByText('The new photo wasn’t added.', shown)).toBeInTheDocument();
    unmount();
    await skip(null);
    expect(screen.getByText('No photo added.', shown)).toBeInTheDocument();
  });

  it("does not show one member's photo to another", async () => {
    setCover.mockRejectedValue(offline);
    await coverUploads.send(SLUG, photo);
    signIn('someone_else');
    open({ can_edit: false });
    await screen.findByRole('heading', { level: 1 });
    expect(screen.queryByText(/photo didn’t upload/)).not.toBeInTheDocument();
  });
});

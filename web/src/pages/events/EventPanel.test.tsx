/** An event opened from the list: beside it on wide screens, in its place on narrow ones. */
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { act, fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter, Route, Routes, useLocation, useNavigate } from 'react-router-dom';
import EventPage from './EventPage';
import EventsPage from './EventsPage';
import { AnnouncerProvider } from '../../contexts/AnnouncerContext';
import { EventGone, EventRequestError, eventsService } from '../../services/eventsService';
import type { DateCard, EventDateRow, EventDetail, EventSummary } from '../../types/events';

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
      list: vi.fn(),
      options: vi.fn(),
      get: vi.fn(),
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
  ...over,
});
const summary = (slug: string, title: string): EventSummary => ({
  slug,
  title,
  cover_url: null,
  category: { slug: 'market', name: 'Market' },
  venue_name: 'Riverside Hall',
  city: 'Calgary',
  region: 'AB',
  country: 'CA',
  is_online: false,
  timezone: 'America/Edmonton',
  all_day: false,
  status: 'live',
  repeat_text: '',
  host: { username: 'riverside_market', display_name: 'Rita Rivers', avatar_url: null },
});
const MARKET = summary('market', 'Riverside Farmers Market');
const SWAP = summary('swap', 'Cutting swap');
const AROID = summary('aroid', 'Rare aroid market');

const DEC26 = date('2026-12-26');
const JAN9 = date('2027-01-09', { attending_count: 11 });
/** A date of the market that the list has not loaded. */
const MAR6 = date('2027-03-06', { attending_count: 2 });
const SWAP_DAY = date('2026-12-27', { attending_count: 12 });
const AROID_DAY = date('2027-01-10', { attending_count: 23 });

const card = (row: EventDateRow, event: EventSummary): DateCard => ({ ...row, event });
const ROWS = [card(DEC26, MARKET), card(SWAP_DAY, SWAP), card(JAN9, MARKET)];
const LAST = card(AROID_DAY, AROID);

const detail = (event: EventSummary, rows: EventDateRow[]): EventDetail => ({
  ...event,
  address: '1180 Bow Trail',
  description: 'Thirty growers.',
  online_url: '',
  external_url: '',
  repeat: null,
  start_date: rows[0].local_date,
  start_time: '09:00',
  end_date: rows[0].local_date,
  end_time: '15:00',
  can_edit: false,
  can_restore: false,
  cancel_scope: null,
  has_reported: false,
  next_date: rows[0],
  upcoming_dates: rows,
  upcoming_dates_count: rows.length,
  past_dates: [],
});
const DETAILS: Record<string, EventDetail> = {
  market: detail(MARKET, [DEC26, JAN9, MAR6]),
  swap: detail(SWAP, [SWAP_DAY]),
  aroid: detail(AROID, [AROID_DAY]),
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

const originalMatchMedia = window.matchMedia;
let wide = true;
const onResize = new Set<() => void>();
const resize = (to: boolean) =>
  act(() => {
    wide = to;
    onResize.forEach((listener) => listener());
  });

function Location() {
  const { pathname, search, state } = useLocation();
  const navigate = useNavigate();
  return (
    <>
      <output data-testid="location">{pathname + search}</output>
      <output data-testid="state">{JSON.stringify(state)}</output>
      <button onClick={() => void navigate(-1)}>Go back</button>
    </>
  );
}
const url = () => screen.getByTestId('location').textContent;
const state = () => JSON.parse(screen.getByTestId('state').textContent || 'null');
const back = () => userEvent.click(screen.getByRole('button', { name: 'Go back' }));

type Entry = string | { pathname: string; search: string; state: unknown };
const renderAt = (...entries: Entry[]) =>
  render(
    <AnnouncerProvider>
      <MemoryRouter initialEntries={entries}>
        <Routes>
          <Route path="/events" element={<EventsPage />}>
            <Route path=":slug" element={<EventPage />} />
          </Route>
          <Route path="*" element={<p>Elsewhere</p>} />
        </Routes>
        <Location />
      </MemoryRouter>
    </AnnouncerProvider>
  );

/** The card for a date, by its link; present though hidden. */
const link = (uuid: string) => document.getElementById(`event-date-${uuid}`)!;
/** Opens the list and presses a card in it. */
const open = async (uuid: string, path = '/events') => {
  renderAt('/before', path);
  await waitFor(() => expect(link(uuid)).toBeVisible());
  await userEvent.click(link(uuid));
};
const panel = (name: string) => screen.findByRole('dialog', { name });
const button = (name: string | RegExp) => screen.getByRole('button', { name });
const previous = () => button('Previous event');
const next = () => button('Next event');
/** The reply in the panel; the list has a filter of that name. */
const attending = () => screen.getAllByRole('button', { name: 'Attending' }).at(-1)!;

beforeEach(() => {
  vi.useFakeTimers({ toFake: ['Date'], now: new Date('2026-12-24T18:00:00Z') });
  vi.stubEnv('TZ', 'America/Edmonton');
  auth.user = { id: 7, username: 'fernkeeper' };
  auth.isAuthenticated = true;
  auth.isLoading = false;
  wide = true;
  window.matchMedia = (query: string) =>
    ({
      ...originalMatchMedia(query),
      get matches() {
        return query.includes('1024') && wide;
      },
      addEventListener: (_: string, listener: (e: { matches: boolean }) => void) => {
        if (query.includes('1024')) onResize.add(() => listener({ matches: wide }));
      },
    }) as unknown as MediaQueryList;
  vi.spyOn(window, 'scrollTo').mockImplementation(() => {});
  service.options.mockResolvedValue({
    can_create: false,
    has_hosted: false,
    categories: [{ slug: 'market', name: 'Market' }],
    countries: [],
    cities: [],
  });
  service.list.mockResolvedValue({ results: ROWS, next: null });
  service.get.mockImplementation((slug) => Promise.resolve(DETAILS[slug]));
  service.attendees.mockResolvedValue({ results: [], next: null });
});
afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllEnvs();
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
  onResize.clear();
  window.matchMedia = originalMatchMedia;
});

describe('an event beside the list', () => {
  it('opens in a dialog named by the event, over the list, at the date pressed', async () => {
    await open(JAN9.uuid);
    const dialog = await panel('Riverside Farmers Market');
    expect(within(dialog).getByText('Saturday, January 9, 2027')).toBeInTheDocument();
    expect(url()).toBe('/events/market?date=2027-01-09');
    expect(link(DEC26.uuid)).toBeVisible();
    expect(service.list).toHaveBeenCalledTimes(1);
    expect(button('Close')).toHaveFocus();
    expect(document.body.style.overflow).toBe('hidden');
  });

  it('keeps the filters while open, and goes back to them, the card and the title', async () => {
    await open(DEC26.uuid, '/events?category=market');
    await panel('Riverside Farmers Market');
    expect(button('Market')).toHaveAttribute('aria-pressed', 'true');
    expect(document.title).toBe('Riverside Farmers Market · Houseplant MD');

    await userEvent.click(button('Close'));
    expect(screen.queryByRole('dialog')).toBeNull();
    expect(url()).toBe('/events?category=market');
    expect(link(DEC26.uuid)).toHaveFocus();
    expect(document.title).toBe('Events · Houseplant MD');
    expect(document.body.style.overflow).toBe('');
    expect(service.list).toHaveBeenCalledTimes(1);
  });

  it('leaves the list where it was on closing, unless the card is out of sight', async () => {
    await open(DEC26.uuid);
    await panel('Riverside Farmers Market');
    const focus = vi.spyOn(link(DEC26.uuid), 'focus');
    await userEvent.keyboard('{Escape}');
    // Any other call would scroll to a card half out of sight.
    expect(focus.mock.calls).toEqual([[{ preventScroll: true }]]);
    const frame = () => act(() => new Promise<void>((done) => requestAnimationFrame(() => done())));
    await frame();
    const scrollTo = vi.mocked(HTMLElement.prototype.scrollIntoView);
    expect(scrollTo).not.toHaveBeenCalled();

    await userEvent.click(link(DEC26.uuid));
    await panel('Riverside Farmers Market');
    await userEvent.click(next());
    const below = window.innerHeight + 200;
    vi.spyOn(link(SWAP_DAY.uuid), 'getBoundingClientRect').mockReturnValue(
      new DOMRect(0, below, 600, 160)
    );
    await userEvent.keyboard('{Escape}');
    await frame();
    expect(scrollTo.mock.contexts).toEqual([link(SWAP_DAY.uuid)]);
  });

  it('closes on Escape and on a press outside', async () => {
    await open(DEC26.uuid);
    await panel('Riverside Farmers Market');
    await userEvent.keyboard('{Escape}');
    expect(url()).toBe('/events');
    await userEvent.click(link(DEC26.uuid));
    await panel('Riverside Farmers Market');
    await userEvent.click(screen.getByTestId('event-panel-dim'));
    expect(url()).toBe('/events');
  });

  it('leaves a click for a new tab to the browser', async () => {
    renderAt('/events');
    await waitFor(() => expect(link(DEC26.uuid)).toBeVisible());
    // Not prevented here, so the browser would follow it.
    expect(fireEvent.click(link(DEC26.uuid), { metaKey: true })).toBe(true);
    expect(url()).toBe('/events');
    expect(screen.queryByRole('dialog')).toBeNull();
  });

  it('opens the full page in its place, without the list', async () => {
    await open(DEC26.uuid);
    await panel('Riverside Farmers Market');
    await userEvent.click(screen.getByRole('link', { name: 'Open full page' }));
    expect(await screen.findByRole('heading', { level: 1 })).toHaveTextContent('Riverside');
    expect(url()).toBe('/events/market?date=2026-12-26');
    expect(state()).toBeNull();
    expect(link(DEC26.uuid)).toBeNull();
    expect(window.scrollTo).toHaveBeenLastCalledWith(0, 0);
    await back();
    expect(url()).toBe('/events');
  });

  it('comes back to the event after signing in from a reply', async () => {
    auth.user = null;
    auth.isAuthenticated = false;
    await open(DEC26.uuid);
    await panel('Riverside Farmers Market');
    await userEvent.click(button('Attending'));
    expect(url()).toBe('/login');
    expect(state().from).toEqual({ pathname: '/events/market', search: '?date=2026-12-26' });
  });

  it('takes no focus when Show more finishes behind it', async () => {
    const more = pending<{ results: DateCard[]; next: null }>();
    service.list
      .mockResolvedValueOnce({ results: ROWS, next: 'next-url' })
      .mockReturnValueOnce(more.promise);
    renderAt('/events');
    await userEvent.click(await screen.findByRole('button', { name: 'Show more' }));
    await userEvent.click(link(DEC26.uuid));
    await panel('Riverside Farmers Market');
    await act(async () => more.resolve({ results: [LAST], next: null }));
    expect(link(LAST.uuid)).toBeVisible();
    expect(button('Close')).toHaveFocus();
    // Nor once it is closed, when the card pressed is the one to go back to.
    await userEvent.keyboard('{Escape}');
    expect(link(DEC26.uuid)).toHaveFocus();
  });
});

describe('the panel’s Previous and Next', () => {
  it('steps through the rows, two dates of one event too, and stops at the ends', async () => {
    await open(DEC26.uuid);
    await panel('Riverside Farmers Market');
    expect(previous()).toHaveAttribute('aria-disabled', 'true');
    await userEvent.click(previous());
    expect(url()).toBe('/events/market?date=2026-12-26');

    await userEvent.click(next());
    await panel('Cutting swap');
    expect(document.title).toBe('Cutting swap · Houseplant MD');
    expect(previous()).not.toHaveAttribute('aria-disabled');
    await userEvent.click(next());
    await panel('Riverside Farmers Market');
    expect(url()).toBe('/events/market?date=2027-01-09');
    expect(next()).toHaveAttribute('aria-disabled', 'true');
    expect(next()).toHaveFocus();

    // Each step replaced the one before.
    await back();
    expect(url()).toBe('/events');
    expect(link(JAN9.uuid)).toHaveFocus();
  });

  it('follows the order on screen, not the API’s', async () => {
    // Past days are listed newest first.
    service.list.mockResolvedValue({ results: [ROWS[0], ROWS[1]], next: null });
    await open(DEC26.uuid, '/events?when=past');
    await panel('Riverside Farmers Market');
    expect(next()).toHaveAttribute('aria-disabled', 'true');
    await userEvent.click(previous());
    await panel('Cutting swap');
  });

  it('keeps its place when a date outside the loaded rows is chosen', async () => {
    await open(DEC26.uuid);
    await panel('Riverside Farmers Market');
    await userEvent.click(button(/Mar 6/));
    expect(url()).toBe('/events/market?date=2027-03-06');
    expect(state()).toEqual({ panel: true, list: '' });
    expect(previous()).toHaveAttribute('aria-disabled', 'true');
    await userEvent.click(next());
    await panel('Cutting swap');
    await back();
    expect(url()).toBe('/events');
  });

  it('takes its place from a loaded row chosen inside', async () => {
    await open(DEC26.uuid);
    await panel('Riverside Farmers Market');
    await userEvent.click(button(/Jan 9/));
    expect(url()).toBe('/events/market?date=2027-01-09');
    expect(next()).toHaveAttribute('aria-disabled', 'true');
    expect(screen.getByText('Saturday, January 9, 2027')).toHaveFocus();
  });
});

describe('the panel without its event', () => {
  it('is named and can be left while loading', async () => {
    service.get.mockReturnValue(new Promise(() => {}));
    await open(DEC26.uuid);
    const dialog = await panel('Loading event');
    for (const name of ['Close', 'Previous event', 'Next event']) {
      expect(within(dialog).getByRole('button', { name })).toBeInTheDocument();
    }
    expect(screen.getByRole('link', { name: 'Open full page' })).toBeInTheDocument();
    await userEvent.click(button('Close'));
    expect(url()).toBe('/events');
  });

  it('offers another try after a failure, and keeps focus once that works', async () => {
    service.get.mockRejectedValueOnce(offline);
    await open(DEC26.uuid);
    await panel('This event didn’t load');
    await userEvent.click(button('Try again'));
    const dialog = await panel('Riverside Farmers Market');
    expect(dialog).toContainElement(document.activeElement as HTMLElement);
  });

  it('says a removed event isn’t available, and steps on', async () => {
    service.get.mockRejectedValueOnce(new EventGone());
    await open(DEC26.uuid);
    await panel('This event isn’t available');
    await userEvent.click(next());
    await panel('Cutting swap');
  });
});

describe('replying in the panel', () => {
  it('puts the count and the reply on the card, and takes them off again', async () => {
    service.reply
      .mockResolvedValueOnce({ attending_count: 19, my_reply: 'attending' })
      .mockResolvedValueOnce({ attending_count: 18, my_reply: null });
    await open(DEC26.uuid);
    await panel('Riverside Farmers Market');
    await userEvent.click(attending());
    await waitFor(() => expect(link(DEC26.uuid)).toHaveTextContent('Attending19 attending'));
    expect(link(JAN9.uuid)).toHaveTextContent('11 attending');
    await userEvent.click(attending());
    await waitFor(() => expect(link(DEC26.uuid)).toHaveTextContent('18 attending'));
    expect(link(DEC26.uuid)).not.toHaveTextContent('Attending');
    expect(service.list).toHaveBeenCalledTimes(1);
  });

  it.each(['Next event', 'Close'])('reaches its own card after %s', async (leave) => {
    const answer = pending<{ attending_count: number; my_reply: 'attending' }>();
    service.reply.mockReturnValue(answer.promise);
    await open(DEC26.uuid);
    await panel('Riverside Farmers Market');
    await userEvent.click(attending());
    await userEvent.click(button(leave));
    await act(async () => answer.resolve({ attending_count: 19, my_reply: 'attending' }));
    expect(link(DEC26.uuid)).toHaveTextContent('Attending19 attending');
    expect(link(SWAP_DAY.uuid)).toHaveTextContent('12 attending');
  });

  it('leaves the card alone when a reply is refused', async () => {
    service.reply.mockRejectedValue(offline);
    await open(DEC26.uuid);
    const dialog = await panel('Riverside Farmers Market');
    await userEvent.click(attending());
    await within(dialog).findByText(/Your reply was not saved/);
    expect(link(DEC26.uuid)).not.toHaveTextContent('Attending');
    expect(link(DEC26.uuid)).toHaveTextContent('18 attending');
    expect(service.list).toHaveBeenCalledTimes(1);
  });

  it('drops the news of a removed date on stepping to another of the event', async () => {
    service.list.mockResolvedValue({ results: [ROWS[0], ROWS[2]], next: null });
    service.reply.mockRejectedValue(new EventGone());
    await open(DEC26.uuid);
    const dialog = await panel('Riverside Farmers Market');
    await userEvent.click(attending());
    await within(dialog).findByText(/was taken off/);
    await userEvent.click(next());
    expect(within(dialog).getByText('Saturday, January 9, 2027')).toBeInTheDocument();
    expect(within(dialog).queryByText(/was taken off/)).toBeNull();
  });

  it('loads the list again once a removed date has been answered for, and keeps its place', async () => {
    await open(DEC26.uuid);
    await panel('Riverside Farmers Market');
    await userEvent.click(next());
    await panel('Cutting swap');
    const event = pending<EventDetail>();
    service.reply.mockRejectedValue(new EventGone());
    service.get.mockReturnValueOnce(event.promise);
    service.list.mockResolvedValue({ results: [ROWS[0], ROWS[2]], next: null });
    await userEvent.click(attending());
    await waitFor(() => expect(service.get).toHaveBeenCalledTimes(3));
    expect(service.list).toHaveBeenCalledTimes(1);

    await act(async () => event.reject(new EventGone()));
    const dialog = await panel('This event isn’t available');
    await waitFor(() => expect(link(SWAP_DAY.uuid)).toBeNull());
    expect(service.list).toHaveBeenCalledTimes(2);
    expect(dialog).toContainElement(document.activeElement as HTMLElement);
    // The rows on either side of the one that went.
    expect(previous()).not.toHaveAttribute('aria-disabled');
    expect(next()).not.toHaveAttribute('aria-disabled');
    // Its card is gone, so focus goes to the one first pressed.
    await userEvent.click(button('Close'));
    expect(link(DEC26.uuid)).toHaveFocus();
  });
});

it('closes only the report dialog on Escape when that is open', async () => {
  await open(DEC26.uuid);
  await panel('Riverside Farmers Market');
  await userEvent.click(button('Report'));
  await panel('Report this event');
  await userEvent.keyboard('{Escape}');
  expect(screen.queryByRole('dialog', { name: 'Report this event' })).toBeNull();
  expect(button('Report')).toHaveFocus();
  await userEvent.keyboard('{Escape}');
  expect(screen.queryByRole('dialog')).toBeNull();
});

describe('on a narrow screen', () => {
  beforeEach(() => {
    wide = false;
  });

  it('shows the page alone, and Back brings back every row and the place in the list', async () => {
    service.list
      .mockResolvedValueOnce({ results: ROWS, next: 'next-url' })
      .mockResolvedValueOnce({ results: [LAST], next: null });
    renderAt('/before', '/events?category=market');
    await userEvent.click(await screen.findByRole('button', { name: 'Show more' }));
    await waitFor(() => expect(link(LAST.uuid)).toBeVisible());
    vi.stubGlobal('scrollY', 640);
    fireEvent.scroll(window);
    await userEvent.click(link(LAST.uuid));

    expect(await screen.findByRole('heading', { level: 1 })).toHaveTextContent('Rare aroid market');
    expect(screen.queryByRole('dialog')).toBeNull();
    expect(link(LAST.uuid)).not.toBeVisible();
    expect(screen.queryByRole('button', { name: 'Market' })).toBeNull();
    expect(window.scrollTo).toHaveBeenLastCalledWith(0, 0);
    expect(document.title).toBe('Rare aroid market · Houseplant MD');

    // The shorter page moves the window; that is not a place in the list.
    vi.stubGlobal('scrollY', 0);
    fireEvent.scroll(window);
    await back();
    expect(url()).toBe('/events?category=market');
    expect(link(DEC26.uuid)).toBeVisible();
    expect(link(LAST.uuid)).toHaveFocus();
    expect(window.scrollTo).toHaveBeenLastCalledWith(0, 640);
    expect(document.title).toBe('Events · Houseplant MD');
    expect(service.list).toHaveBeenCalledTimes(2);
  });

  it('goes back to the filtered list from the page’s own link', async () => {
    await open(DEC26.uuid, '/events?category=market');
    await userEvent.click(await screen.findByRole('link', { name: 'Events' }));
    expect(url()).toBe('/events?category=market');
    expect(service.list).toHaveBeenCalledTimes(1);
  });

  it('puts a reply given on the page on the card', async () => {
    service.reply.mockResolvedValue({ attending_count: 19, my_reply: 'attending' });
    await open(DEC26.uuid);
    await userEvent.click(await screen.findByRole('button', { name: 'Attending' }));
    await back();
    expect(link(DEC26.uuid)).toHaveTextContent('Attending19 attending');
  });

  it('loads no list under a page that was reloaded, until the reader goes back', async () => {
    renderAt('/events', {
      pathname: '/events/market',
      search: '?date=2026-12-26',
      state: { list: '' },
    });
    await screen.findByRole('heading', { level: 1 });
    expect(service.list).not.toHaveBeenCalled();
    await back();
    await waitFor(() => expect(link(DEC26.uuid)).toBeVisible());
  });
});

it.each([true, false])('renders no list on a direct visit (wide: %s)', async (screenWide) => {
  wide = screenWide;
  renderAt('/events/market?date=2026-12-26');
  await screen.findByRole('heading', { level: 1 });
  expect(screen.queryByRole('dialog')).toBeNull();
  expect(service.list).not.toHaveBeenCalled();
});

it('turns the panel into the page when the screen shrinks, and back', async () => {
  await open(DEC26.uuid);
  await panel('Riverside Farmers Market');
  resize(false);
  expect(await screen.findByRole('heading', { level: 1 })).toHaveTextContent('Riverside');
  expect(screen.queryByRole('dialog')).toBeNull();
  expect(link(DEC26.uuid)).not.toBeVisible();
  resize(true);
  await panel('Riverside Farmers Market');
  expect(link(DEC26.uuid)).toBeVisible();
  expect(service.list).toHaveBeenCalledTimes(1);
});

import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { act, render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter, Route, Routes, useLocation, useNavigate } from 'react-router-dom';
import EventsPage from './EventsPage';
import { EventRequestError, eventsService } from '../../services/eventsService';
import type { DateCard, EventOptions, EventPage, EventSummary } from '../../types/events';

const auth = vi.hoisted(() => ({
  user: null as { id: number; username: string } | null,
  isAuthenticated: false,
  isLoading: false,
}));
vi.mock('../../contexts/AuthContext', () => ({ useAuth: () => auth }));
vi.mock('../../services/eventsService', async (orig) => {
  const actual = await orig<typeof import('../../services/eventsService')>();
  return { ...actual, eventsService: { list: vi.fn(), options: vi.fn() } };
});
const list = vi.mocked(eventsService.list);

const signIn = () => {
  auth.user = { id: 7, username: 'fernkeeper' };
  auth.isAuthenticated = true;
};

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
  host: { username: 'riverside_market', display_name: 'Rita Rivers', avatar_url: null },
  ...over,
});

/** 9 AM to 3 PM in Calgary on `day`. */
const row = (day: string, over: Partial<DateCard> = {}): DateCard => ({
  uuid: `date-${day}`,
  starts_at: `${day}T15:00:00Z`,
  ends_at: `${day}T21:00:00Z`,
  local_start: `${day}T09:00`,
  local_end: `${day}T15:00`,
  local_date: day,
  cancelled: false,
  note: '',
  attending_count: 18,
  my_reply: null,
  event: event(),
  ...over,
});
const sale = row('2026-12-18', {
  starts_at: '2026-12-18T06:00:00Z',
  ends_at: '2027-01-04T06:00:00Z',
  local_start: '2026-12-18T00:00',
  local_end: '2027-01-04T00:00',
  event: event({ slug: 'sale', title: 'Holiday sale', all_day: true }),
});

const OPTIONS: EventOptions = {
  can_create: false,
  has_hosted: false,
  categories: [
    { slug: 'farmers-market', name: 'Farmers market' },
    { slug: 'store-promo', name: 'Store promo' },
  ],
  countries: [],
  cities: [
    { key: 'US|IL|springfield', label: 'Springfield, IL, US' },
    { key: 'US|MO|springfield', label: 'Springfield, MO, US' },
  ],
};
const page = (results: DateCard[], next: string | null = null): EventPage<DateCard> => ({
  results,
  next,
});

function Location() {
  const { pathname, search } = useLocation();
  const navigate = useNavigate();
  return (
    <>
      <output data-testid="location">{pathname + search}</output>
      <button onClick={() => void navigate(-1)}>Back</button>
    </>
  );
}
const url = () => screen.getByTestId('location').textContent;

const renderPage = (path = '/events') =>
  render(
    <MemoryRouter initialEntries={[path]}>
      <Routes>
        <Route path="/events" element={<EventsPage />} />
      </Routes>
      <Location />
    </MemoryRouter>
  );

const headings = () => screen.getAllByRole('heading', { level: 2 }).map((h) => h.textContent);
const section = (name: RegExp | string) =>
  within(screen.getByRole('heading', { level: 2, name }).closest('section')!);

beforeEach(() => {
  vi.useFakeTimers({ toFake: ['Date'], now: new Date('2026-12-24T18:00:00Z') });
  vi.stubEnv('TZ', 'America/Edmonton');
  auth.user = null;
  auth.isAuthenticated = false;
  auth.isLoading = false;
  vi.mocked(eventsService.options).mockResolvedValue(OPTIONS);
  list.mockResolvedValue(page([row('2026-12-26')]));
});
afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllEnvs();
});

describe('EventsPage: the days', () => {
  it('groups dates by day, with what is happening now first', async () => {
    list.mockResolvedValue(
      page([
        sale,
        row('2026-12-26'),
        row('2026-12-26', { uuid: 'swap', event: event({ title: 'Cutting swap' }) }),
        row('2027-01-02'),
      ])
    );
    renderPage();
    await screen.findByText('Cutting swap');
    expect(headings()).toEqual(['Happening now', 'Dec 26 Saturday', 'Jan 2, 2027 Saturday']);
    expect(section('Happening now').getByText('Until Jan 3')).toBeInTheDocument();
    expect(section(/Dec 26/).getAllByRole('link')).toHaveLength(2);
  });

  it('has no Happening now among past dates, and lists the newest day first', async () => {
    list.mockResolvedValue(page([row('2026-12-19'), row('2026-12-12')]));
    renderPage('/events?when=past');
    await screen.findByRole('heading', { name: /Dec 19/ });
    expect(headings()).toEqual(['Dec 19 Saturday', 'Dec 12 Saturday']);
  });

  it('keeps a day whole across Show more, and moves focus to the first new card', async () => {
    const later = row('2026-12-26', { uuid: 'later', event: event({ title: 'Cutting swap' }) });
    list
      .mockResolvedValueOnce(page([row('2026-12-26')], 'next-url'))
      .mockResolvedValueOnce(page([later, row('2027-01-02')]));
    renderPage();
    await userEvent.click(await screen.findByRole('button', { name: 'Show more' }));
    const added = await screen.findByRole('link', { name: /Cutting swap/ });
    expect(headings()).toEqual(['Dec 26 Saturday', 'Jan 2, 2027 Saturday']);
    expect(section(/Dec 26/).getAllByRole('link')).toHaveLength(2);
    expect(added).toHaveFocus();
    expect(screen.queryByRole('button', { name: 'Show more' })).toBeNull();
  });

  it('says so when the next page fails, and keeps the list', async () => {
    list
      .mockResolvedValueOnce(page([row('2026-12-26')], 'next-url'))
      .mockRejectedValueOnce(new EventRequestError('offline', 'Check your connection.'));
    renderPage();
    const button = await screen.findByRole('button', { name: 'Show more' });
    // There, and empty, before anything fails: only then is the message read out.
    const region = document.querySelector('p[aria-live="polite"]');
    expect(region).toBeEmptyDOMElement();
    await userEvent.click(button);
    await waitFor(() => expect(region).toHaveTextContent('Check your connection.'));
    expect(screen.getByRole('link', { name: /Riverside/ })).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Show more' })).toBeInTheDocument();
  });
});

describe('EventsPage: focus after an unfinished Show more', () => {
  // The next list holds the old last row and one after it.
  const after = page([row('2026-12-26'), row('2027-01-02')]);

  it('stays on the chip pressed after a failure', async () => {
    list
      .mockResolvedValueOnce(page([row('2026-12-26')], 'next-url'))
      .mockRejectedValueOnce(new EventRequestError('offline', 'Check your connection.'))
      .mockResolvedValueOnce(after);
    renderPage();
    await userEvent.click(await screen.findByRole('button', { name: 'Show more' }));
    await screen.findByText('Check your connection.');
    const chip = screen.getByRole('button', { name: 'Store promo' });
    await userEvent.click(chip);
    await screen.findByRole('heading', { name: /Jan 2/ });
    expect(chip).toHaveFocus();
  });

  it('stays on the chip pressed while the page is loading', async () => {
    list
      .mockResolvedValueOnce(page([row('2026-12-26')], 'next-url'))
      .mockReturnValueOnce(new Promise(() => {}))
      .mockResolvedValueOnce(after);
    renderPage();
    await userEvent.click(await screen.findByRole('button', { name: 'Show more' }));
    const chip = screen.getByRole('button', { name: 'Store promo' });
    await userEvent.click(chip);
    await screen.findByRole('heading', { name: /Jan 2/ });
    expect(chip).toHaveFocus();
  });
});

describe('EventsPage: the filters', () => {
  it('adds nothing to the history when the chosen view is pressed again', async () => {
    renderPage('/events?when=past');
    await userEvent.click(screen.getByRole('button', { name: 'Upcoming' }));
    await userEvent.click(screen.getByRole('button', { name: 'Upcoming' }));
    expect(url()).toBe('/events');
    await userEvent.click(screen.getByRole('button', { name: 'Back' }));
    expect(url()).toBe('/events?when=past');
  });

  it('does not call a listed city unlisted while the options load', async () => {
    let answer!: (options: EventOptions) => void;
    vi.mocked(eventsService.options).mockReturnValue(new Promise((r) => (answer = r)));
    renderPage('/events?city=US%7CIL%7Cspringfield');
    await screen.findByRole('link', { name: /Riverside/ });
    expect(screen.queryByText('Selected city')).toBeNull();
    // Nor does the menu claim every city meanwhile.
    expect(screen.queryByRole('combobox', { name: 'City' })).toBeNull();
    await act(async () => answer(OPTIONS));
    expect(screen.getByRole('combobox', { name: 'City' })).toHaveDisplayValue(
      'Springfield, IL, US'
    );
  });

  it('puts a chosen filter in the URL and in the request', async () => {
    renderPage();
    await userEvent.click(await screen.findByRole('button', { name: 'Store promo' }));
    await userEvent.selectOptions(screen.getByRole('combobox', { name: 'City' }), [
      screen.getByRole('option', { name: 'Springfield, MO, US' }),
    ]);
    await userEvent.click(screen.getByRole('button', { name: 'Past' }));
    await waitFor(() =>
      expect(list).toHaveBeenLastCalledWith({
        when: 'past',
        category: 'store-promo',
        city: 'US|MO|springfield',
        mine: undefined,
      })
    );
    const params = new URLSearchParams(url()!.split('?')[1]);
    expect(Object.fromEntries(params)).toEqual({
      when: 'past',
      category: 'store-promo',
      city: 'US|MO|springfield',
    });

    // Pressed again, a filter goes.
    await userEvent.click(screen.getByRole('button', { name: 'Store promo', pressed: true }));
    expect(url()).not.toContain('category');
  });

  it('never lets a slow first answer replace the second', async () => {
    let answerFirst!: (value: EventPage<DateCard>) => void;
    list
      .mockReturnValueOnce(new Promise((resolve) => (answerFirst = resolve)))
      .mockResolvedValueOnce(page([row('2026-12-19')]));
    renderPage();
    await userEvent.click(screen.getByRole('button', { name: 'Past' }));
    await screen.findByRole('heading', { name: /Dec 19/ });
    answerFirst(page([row('2026-12-26')]));
    await new Promise((resolve) => setTimeout(resolve));
    expect(headings()).toEqual(['Dec 19 Saturday']);
  });

  it('offers no Attending or Hosting signed out, and ignores them in the URL', async () => {
    renderPage('/events?mine=hosting');
    await screen.findByRole('button', { name: 'Store promo' });
    expect(screen.queryByRole('button', { name: 'Attending' })).toBeNull();
    expect(screen.queryByRole('button', { name: 'Hosting' })).toBeNull();
    await waitFor(() =>
      expect(list).toHaveBeenCalledWith(expect.objectContaining({ mine: undefined }))
    );
  });

  it.each([
    ['a member who never hosted', false, false, false],
    ['a member who may host', true, false, true],
    ['a lapsed host', false, true, true],
  ])('offers %s the right chips', async (_, can_create, has_hosted, hosting) => {
    signIn();
    vi.mocked(eventsService.options).mockResolvedValue({ ...OPTIONS, can_create, has_hosted });
    renderPage();
    await screen.findByRole('button', { name: 'Store promo' });
    expect(screen.getByRole('button', { name: 'Attending' })).toBeInTheDocument();
    expect(screen.queryAllByRole('button', { name: 'Hosting' })).toHaveLength(hosting ? 1 : 0);
  });

  it('keeps a city and category the options do not list, and lets them go', async () => {
    renderPage('/events?category=workshop&city=CA%7CAB%7Cbanff');
    const chip = await screen.findByRole('button', { name: 'Selected category', pressed: true });
    expect(screen.getByRole('combobox', { name: 'City' })).toHaveDisplayValue('Selected city');
    expect(list).toHaveBeenCalledWith(
      expect.objectContaining({ category: 'workshop', city: 'CA|AB|banff' })
    );
    await userEvent.click(chip);
    await userEvent.selectOptions(screen.getByRole('combobox', { name: 'City' }), 'All cities');
    expect(url()).toBe('/events');
  });

  it('shows the list when the options fail', async () => {
    vi.mocked(eventsService.options).mockRejectedValue(new Error('down'));
    renderPage();
    expect(await screen.findByRole('link', { name: /Riverside/ })).toBeInTheDocument();
  });
});

describe('EventsPage: nothing to show', () => {
  beforeEach(() => {
    signIn();
    list.mockResolvedValue(page([]));
  });

  it.each([
    ['/events', 'No events coming up'],
    ['/events?when=past', 'No past events'],
    ['/events?mine=attending', 'You’re not attending anything yet'],
    ['/events?mine=attending&when=past', 'No past events you attended'],
    ['/events?mine=hosting', 'You have no events coming up'],
    ['/events?mine=hosting&when=past', 'No past events you hosted'],
  ])('at %s says "%s"', async (path, text) => {
    renderPage(path);
    expect(await screen.findByRole('heading', { name: text })).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Clear filters' })).toBeNull();
  });

  it('clears every filter when none match, and stays in the past', async () => {
    renderPage('/events?when=past&category=store-promo&mine=attending');
    await screen.findByRole('heading', { name: 'No events match' });
    await userEvent.click(screen.getByRole('button', { name: 'Clear filters' }));
    expect(url()).toBe('/events?when=past');
    expect(await screen.findByRole('heading', { name: 'No past events' })).toBeInTheDocument();
  });

  it('treats a filter the API refuses as one that matches nothing', async () => {
    list.mockRejectedValue(new EventRequestError('refused', 'Not a slug.', { status: 400 }));
    renderPage('/events?category=not%20a%20slug');
    expect(await screen.findByRole('heading', { name: 'No events match' })).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Clear filters' })).toBeInTheDocument();
  });

  it('offers Try again after a failed load', async () => {
    list
      .mockRejectedValueOnce(new EventRequestError('offline', 'Check your connection.'))
      .mockResolvedValueOnce(page([row('2026-12-26')]));
    renderPage();
    expect(await screen.findByText('Check your connection.')).toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'Try again' }));
    expect(await screen.findByRole('link', { name: /Riverside/ })).toBeInTheDocument();
    expect(screen.queryByText('Check your connection.')).toBeNull();
  });
});

it('says a cancelled date is cancelled', async () => {
  signIn();
  list.mockResolvedValue(page([row('2027-01-02', { cancelled: true, note: 'Hall closed' })]));
  renderPage('/events?mine=attending');
  const card = await screen.findByRole('link', { name: /Riverside Farmers/ });
  expect(within(card).getByText('Cancelled')).toBeInTheDocument();
  expect(within(card).getByText('Hall closed')).toBeInTheDocument();
});

it('marks the events the viewer hosts', async () => {
  signIn();
  const mine = event({
    title: 'Rare aroid market',
    host: { username: 'fernkeeper', display_name: 'Fern', avatar_url: null },
  });
  list.mockResolvedValue(page([row('2026-12-26'), row('2027-01-09', { event: mine })]));
  renderPage();
  const own = await screen.findByRole('link', { name: /Rare aroid market/ });
  expect(own).toHaveTextContent('Hosting');
  expect(screen.getByRole('link', { name: /Riverside Farmers/ })).not.toHaveTextContent('Hosting');
});

describe('EventsPage: hosting', () => {
  const NOTE = /Hosting events comes with a premium account/;

  it('offers Create event to a member who may, with the way back to this list', async () => {
    signIn();
    vi.mocked(eventsService.options).mockResolvedValue({ ...OPTIONS, can_create: true });
    renderPage('/events?category=store-promo');
    await userEvent.click(await screen.findByRole('link', { name: 'Create event' }));
    expect(url()).toBe('/events/new');
    expect(screen.queryByText(NOTE)).not.toBeInTheDocument();
  });

  it('tells a member who may not what hosting takes', async () => {
    signIn();
    renderPage();
    expect(await screen.findByText(NOTE)).toBeInTheDocument();
    expect(screen.queryByRole('link', { name: 'Create event' })).not.toBeInTheDocument();
  });

  it('says nothing of it signed out, or when the options did not load', async () => {
    const { unmount } = renderPage();
    await screen.findByRole('button', { name: 'Store promo' });
    expect(screen.queryByText(NOTE)).not.toBeInTheDocument();
    unmount();
    signIn();
    vi.mocked(eventsService.options).mockRejectedValue(new Error('offline'));
    renderPage();
    await screen.findByRole('button', { name: 'Attending' });
    await waitFor(() => expect(eventsService.options).toHaveBeenCalledTimes(2));
    expect(screen.queryByText(NOTE)).not.toBeInTheDocument();
  });
});

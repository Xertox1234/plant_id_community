/** An event's forum thread, on its page and in the panel: its row, and starting one. */
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { act, fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter, Route, Routes, useLocation, useNavigate } from 'react-router-dom';
import EventPage from './EventPage';
import EventsPage from './EventsPage';
import { AnnouncerProvider } from '../../contexts/AnnouncerContext';
import { EventGone, EventRequestError, eventsService } from '../../services/eventsService';
import { fetchCategories } from '../../services/forumService';
import { createEventDate, createThreadEvent } from '../../tests/eventUtils';
import type { Category } from '../../types/forum';
import type { Discussion, EventDetail } from '../../types/events';

const HOST = { id: 7, username: 'riverside_market' };
const auth = vi.hoisted(() => ({
  user: null as { id: number; username: string } | null,
  isAuthenticated: true,
  isLoading: false,
}));
vi.mock('../../contexts/AuthContext', () => ({ useAuth: () => auth }));
vi.mock('../../services/forumService', () => ({ fetchCategories: vi.fn() }));
vi.mock('../../services/eventsService', async (orig) => {
  const actual = await orig<typeof import('../../services/eventsService')>();
  return {
    ...actual,
    eventsService: {
      list: vi.fn(),
      options: vi.fn(),
      get: vi.fn(),
      attendees: vi.fn(),
      startThread: vi.fn(),
      cancel: vi.fn(),
      restore: vi.fn(),
      calendarUrl: actual.eventsService.calendarUrl,
    },
  };
});
const service = vi.mocked(eventsService);
const { startThread } = service;
const forums = vi.mocked(fetchCategories);

const LOCAL: Category = {
  id: '1',
  name: 'Local',
  slug: 'local',
  thread_count: 0,
  post_count: 0,
  last_post_at: null,
  forums: [
    ['local-meetups', 'Local meetups'],
    ['plant-swaps', 'Plant swaps'],
  ].map(([slug, name]) => ({
    id: slug,
    slug,
    name,
    created_at: '',
    capabilities: { can_post: true, can_reply: true, can_poll: true, can_attach: true },
  })),
};
const OPEN: Discussion = {
  state: 'open',
  url: '/forum/2-local-meetups/1-riverside',
  place: 'Local meetups',
  replies: 0,
};
const DEC26 = createEventDate('2026-12-26');
const { ended: _ended, last_date: _last, ...summary } = createThreadEvent();
const detail = (discussion: Discussion | null, over: Partial<EventDetail> = {}): EventDetail => ({
  ...summary,
  address: '1180 Bow Trail',
  description: '',
  online_url: '',
  external_url: '',
  repeat: null,
  start_date: '2026-12-26',
  start_time: '09:00',
  end_date: '2026-12-26',
  end_time: '15:00',
  can_edit: true,
  can_restore: false,
  cancel_scope: null,
  has_reported: false,
  next_date: DEC26,
  upcoming_dates: [DEC26],
  upcoming_dates_count: 1,
  past_dates: [],
  discussion,
  ...over,
});
const OVER = detail(null, {
  next_date: null,
  upcoming_dates: [],
  upcoming_dates_count: 0,
  past_dates: [DEC26],
});
const CANCELLED = detail(null, {
  status: 'cancelled',
  next_date: null,
  upcoming_dates: [{ ...DEC26, cancelled: true }],
});
const refused = (status: number, code: string, message: string, fields = {}) =>
  new EventRequestError(status === 429 ? 'rate_limited' : 'refused', message, {
    status,
    code,
    fields,
  });

function Location() {
  const navigate = useNavigate();
  return (
    <>
      <output data-testid="state">{JSON.stringify(useLocation().state)}</output>
      <button data-testid="leave" onClick={() => void navigate('/elsewhere')} />
    </>
  );
}
const state = () => JSON.parse(screen.getByTestId('state').textContent || 'null');

const PATH = `/events/${summary.slug}`;
const tree = (entry: string | object = PATH) => (
  <AnnouncerProvider>
    <MemoryRouter initialEntries={[entry]}>
      <Routes>
        <Route path="/events" element={<EventsPage />}>
          <Route path=":slug" element={<EventPage />} />
        </Route>
        <Route path="/elsewhere" element={<p>Elsewhere</p>} />
      </Routes>
      <Location />
    </MemoryRouter>
  </AnnouncerProvider>
);
function show(event: EventDetail, entry?: string | object) {
  service.get.mockResolvedValue(event);
  return render(tree(entry));
}
const link = () => screen.findByRole('link', { name: /Talk about it in the forum/ });
const START = /^Create a forum thread/;
const button = (name: string | RegExp) => screen.getByRole('button', { name });
const press = (name: string | RegExp) => userEvent.click(button(name));
const dialog = () => screen.queryByRole('dialog', { name: 'Create a forum thread' });
const picker = () => screen.getByRole('combobox', { name: 'Forum' });
/** On the page, not in the live region that repeats it. */
const shown = { ignore: '[data-announcer]' };
const said = (politeness: string) =>
  document.querySelector(`[data-announcer="${politeness}"]`)?.textContent;

async function openDialog(opener: string | RegExp = START) {
  await userEvent.click(await screen.findByRole('button', { name: opener }));
  await waitFor(() => expect(picker()).toBeEnabled());
}
async function start(forum = 'local-meetups') {
  await openDialog();
  await userEvent.selectOptions(picker(), forum);
  await press('Create thread');
}
const media = (wide: boolean) => {
  window.matchMedia = ((query: string) => ({
    matches: wide && query.includes('min-width'),
    media: query,
    addEventListener: () => {},
    removeEventListener: () => {},
  })) as unknown as typeof window.matchMedia;
};

const originalMatchMedia = window.matchMedia;
beforeEach(() => {
  vi.useFakeTimers({ toFake: ['Date'], now: new Date('2026-12-24T18:00:00Z') });
  vi.stubEnv('TZ', 'America/Edmonton');
  auth.user = HOST;
  auth.isLoading = false;
  service.attendees.mockResolvedValue({ results: [], next: null });
  forums.mockResolvedValue([LOCAL]);
  startThread.mockReset();
  vi.spyOn(window, 'scrollTo').mockImplementation(() => {});
});
afterEach(() => {
  window.matchMedia = originalMatchMedia;
  vi.restoreAllMocks();
  vi.useRealTimers();
  vi.unstubAllEnvs();
});

describe('The forum row', () => {
  it.each([
    ['narrow', false],
    ['wide', true],
  ])('comes after the reply card, %s', async (_name, wide) => {
    media(wide);
    show(detail(OPEN));
    const row = await link();
    expect(row).toHaveAttribute('href', OPEN.url);
    const follows = Node.DOCUMENT_POSITION_FOLLOWING;
    const isBefore = (a: Element, b: Element) => (a.compareDocumentPosition(b) & follows) !== 0;
    expect(isBefore(button('Not attending'), row)).toBe(true);
    expect(isBefore(row, button('Copy link'))).toBe(true);
  });

  it('is in the side panel too', async () => {
    media(true);
    const event = detail({ state: 'available' });
    service.get.mockResolvedValue(event);
    service.options.mockResolvedValue({
      can_create: false,
      has_hosted: false,
      categories: [],
      countries: [],
      cities: [],
    });
    service.list.mockResolvedValue({ results: [{ ...DEC26, event: summary }], next: null });
    render(tree('/events'));
    await userEvent.click(await screen.findByRole('link', { name: /Riverside Farmers Market/ }));
    const panel = await screen.findByRole('dialog', { name: 'Riverside Farmers Market' });
    expect(await within(panel).findByRole('button', { name: START })).toBeInTheDocument();
  });

  it('is not there without a thread that can be read or started', async () => {
    show(detail(null));
    await screen.findByRole('heading', { level: 1 });
    expect(screen.queryByText(/thread|forum/i)).not.toBeInTheDocument();
  });

  it('stays on a cancelled event that has a thread', async () => {
    show({ ...CANCELLED, discussion: OPEN });
    expect(await link()).toBeInTheDocument();
  });
});

describe('Starting a thread', () => {
  it('starts it in the forum picked, then shows the thread and moves there', async () => {
    startThread.mockResolvedValue(detail(OPEN));
    show(detail({ state: 'available' }));
    await openDialog();
    expect(dialog()).toHaveTextContent(
      'It opens with your event’s name and description, and shows the event with its reply buttons.'
    );
    await userEvent.selectOptions(picker(), 'plant-swaps');
    await press('Create thread');
    expect(startThread).toHaveBeenCalledExactlyOnceWith(summary.slug, 'plant-swaps');
    const row = await link();
    await waitFor(() => expect(row).toHaveFocus());
    expect(dialog()).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: START })).not.toBeInTheDocument();
  });

  it('moves to the news that a moderator has to approve it', async () => {
    startThread.mockResolvedValue(detail({ state: 'pending' }));
    show(detail({ state: 'available' }));
    await start();
    const row = await screen.findByText('Thread awaiting approval');
    await waitFor(() => expect(document.body).not.toHaveFocus());
    expect(document.activeElement).toContainElement(row);
  });

  it('asks for a forum first', async () => {
    show(detail({ state: 'available' }));
    await openDialog();
    await press('Create thread');
    expect(startThread).not.toHaveBeenCalled();
    expect(picker()).toHaveFocus();
    expect(picker()).toHaveAccessibleDescription('Pick a forum for the thread.');
  });

  it('Back starts nothing, and the next time begins afresh', async () => {
    show(detail({ state: 'available' }));
    await openDialog();
    await userEvent.selectOptions(picker(), 'plant-swaps');
    await press('Back');
    expect(dialog()).not.toBeInTheDocument();
    expect(button(START)).toHaveFocus();
    await openDialog();
    expect(picker()).toHaveDisplayValue('Pick a forum');
    expect(startThread).not.toHaveBeenCalled();
  });

  it.each([
    [
      'a 429',
      refused(429, 'rate_limit_exceeded', 'Too many requests. Try again later.'),
      'You’ve started several threads in the last hour, so try this one later.',
    ],
    [
      'a description that is too long',
      refused(400, 'invalid', 'Post body is too large.', {
        non_field_errors: 'Post body is too large.',
      }),
      'Your event’s description is too long for a forum post, so shorten it first.',
    ],
    [
      'an ended session',
      refused(401, 'not_authenticated', 'No.'),
      'Your session has expired. Log in again in another tab, then try again.',
    ],
  ])('%s stays in the dialog, and can be tried again', async (_name, error, text) => {
    startThread.mockRejectedValueOnce(error).mockResolvedValue(detail(OPEN));
    show(detail({ state: 'available' }));
    await start();
    expect(await screen.findByText(text, shown)).toBeInTheDocument();
    expect(dialog()).toContainElement(screen.getByText(text, shown));
    expect(said('assertive')).toBe(text);
    expect(picker()).toHaveValue('local-meetups');
    expect(service.get).toHaveBeenCalledOnce();
    await press('Create thread');
    const row = await link();
    await waitFor(() => expect(row).toHaveFocus());
  });

  it.each([
    [
      'refused',
      refused(400, 'invalid', "forum: You can't post in that forum. Pick another.", {
        forum: "You can't post in that forum. Pick another.",
      }),
      "You can't post in that forum. Pick another.",
    ],
    [
      'out of addresses',
      refused(409, 'failed', "The thread couldn't be started in that forum. Pick another forum."),
      "The thread couldn't be started in that forum. Pick another forum.",
    ],
  ])(
    'a forum that is %s is said at the picker, until another is picked',
    async (_n, error, text) => {
      startThread.mockRejectedValueOnce(error);
      show(detail({ state: 'available' }));
      await start();
      await waitFor(() => expect(picker()).toHaveAccessibleDescription(text));
      await waitFor(() => expect(picker()).toHaveFocus());
      expect(screen.queryByText(/forum: /)).not.toBeInTheDocument();
      await userEvent.selectOptions(picker(), 'plant-swaps');
      expect(screen.queryByText(text, shown)).not.toBeInTheDocument();
    }
  );

  it.each([
    ['not_live', CANCELLED, 'This event is cancelled, so it can’t get a forum thread.'],
    ['event_over', OVER, 'This event is over, so it can’t get a forum thread.'],
  ])('%s closes it, brings the page up to date and says why', async (code, now, text) => {
    startThread.mockRejectedValue(refused(409, code, 'No.'));
    show(detail({ state: 'available' }));
    await openDialog();
    service.get.mockResolvedValue(now);
    await userEvent.selectOptions(picker(), 'local-meetups');
    await press('Create thread');
    const news = await screen.findByText(text, shown);
    await waitFor(() => expect(news).toHaveFocus());
    expect(dialog()).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: START })).not.toBeInTheDocument();
  });

  it('an event that has been removed says so on the page', async () => {
    startThread.mockRejectedValue(new EventGone());
    show(detail({ state: 'available' }));
    await openDialog();
    service.get.mockRejectedValue(new EventGone());
    await userEvent.selectOptions(picker(), 'local-meetups');
    await press('Create thread');
    expect(await screen.findByText('This event isn’t available')).toBeInTheDocument();
    expect(dialog()).not.toBeInTheDocument();
  });

  const offline = new EventRequestError('offline', 'Check your connection and try again.');
  it('without an answer it does not claim that nothing happened', async () => {
    startThread.mockRejectedValueOnce(offline).mockResolvedValue(detail(OPEN));
    show(detail({ state: 'available' }));
    await openDialog();
    service.get.mockRejectedValue(offline);
    await userEvent.selectOptions(picker(), 'local-meetups');
    await press('Create thread');
    const text =
      'We couldn’t confirm that the thread was created. Check your connection, then try again.';
    expect(await screen.findByText(text, shown)).toBeInTheDocument();
    // Started already or not, the same press is safe.
    await press('Create thread');
    const row = await link();
    await waitFor(() => expect(row).toHaveFocus());
  });

  it('finds a thread that was started although the answer was lost', async () => {
    startThread.mockRejectedValue(offline);
    show(detail({ state: 'available' }));
    await openDialog();
    service.get.mockResolvedValue(detail(OPEN));
    await userEvent.selectOptions(picker(), 'local-meetups');
    await press('Create thread');
    const row = await link();
    await waitFor(() => expect(row).toHaveFocus());
    expect(dialog()).not.toBeInTheDocument();
    expect(screen.queryByText(/couldn’t confirm/)).not.toBeInTheDocument();
  });

  const server = new EventRequestError('server', 'Something went wrong. Try again.', {
    status: 503,
  });
  it('a server fault is not said to have done nothing either', async () => {
    startThread.mockRejectedValueOnce(server).mockResolvedValue(detail(OPEN));
    show(detail({ state: 'available' }));
    await start();
    const text = 'We couldn’t confirm that the thread was created. Try again.';
    expect(await screen.findByText(text, shown)).toBeInTheDocument();
    expect(service.get).toHaveBeenCalledTimes(2);
    expect(picker()).toHaveValue('local-meetups');
    await press('Create thread');
    expect(await link()).toBeInTheDocument();
  });

  it.each([
    ['cancelled', offline, CANCELLED, 'This event is cancelled, so it can’t get a forum thread.'],
    ['over', server, OVER, 'This event is over, so it can’t get a forum thread.'],
    [
      'one with a thread the host can’t see',
      offline,
      detail(null),
      'This event already has a thread, in a forum you can’t see.',
    ],
  ])('without an answer, says why when the event is now %s', async (_name, error, now, text) => {
    startThread.mockRejectedValue(error);
    show(detail({ state: 'available' }));
    await openDialog();
    service.get.mockResolvedValue(now);
    await userEvent.selectOptions(picker(), 'local-meetups');
    await press('Create thread');
    const news = await screen.findByText(text, shown);
    await waitFor(() => expect(news).toHaveFocus());
    expect(dialog()).not.toBeInTheDocument();
  });

  it('says why there is nothing to show when its thread is where the host can’t see', async () => {
    startThread.mockResolvedValue(detail(null));
    show(detail({ state: 'available' }));
    await start();
    const news = await screen.findByText(
      'This event already has a thread, in a forum you can’t see.',
      shown
    );
    await waitFor(() => expect(news).toHaveFocus());
    expect(dialog()).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: START })).not.toBeInTheDocument();
  });

  it('claims no thread from an answer that does not know the host', async () => {
    startThread.mockRejectedValueOnce(offline).mockResolvedValue(detail(OPEN));
    show(detail({ state: 'available' }));
    await openDialog();
    service.get.mockResolvedValue(detail(null, { can_edit: false }));
    await userEvent.selectOptions(picker(), 'local-meetups');
    await press('Create thread');
    const text =
      'We couldn’t confirm that the thread was created. Check your connection, then try again.';
    expect(await screen.findByText(text, shown)).toBeInTheDocument();
    expect(dialog()).toContainElement(screen.getByText(text, shown));
    expect(screen.queryByText(/already has a thread/)).not.toBeInTheDocument();
    expect(picker()).toHaveValue('local-meetups');
    await press('Create thread');
    const row = await link();
    await waitFor(() => expect(row).toHaveFocus());
    expect(dialog()).not.toBeInTheDocument();
  });

  it.each([
    ['a 404', new EventGone(), 'This event isn’t available any more.'],
    ['a 403', refused(403, 'permission_denied', 'No.'), 'You can’t manage this event any more.'],
  ])('%s closes it and says why, although the page did not refresh', async (_n, error, text) => {
    startThread.mockRejectedValue(error);
    show(detail({ state: 'available' }));
    await openDialog();
    service.get.mockRejectedValue(offline);
    await userEvent.selectOptions(picker(), 'local-meetups');
    await press('Create thread');
    expect(await screen.findByText(text, shown)).toBeInTheDocument();
    expect(dialog()).not.toBeInTheDocument();
    await waitFor(() => expect(document.body).not.toHaveFocus());
  });

  it.each([
    ['can be tried again', offline],
    ['cannot', refused(409, 'not_live', 'No.')],
  ])('says nothing on the page gone to since, of a failure that %s', async (_name, error) => {
    startThread.mockRejectedValue(error);
    show(detail({ state: 'available' }));
    await openDialog();
    let fail!: (reason: Error) => void;
    service.get.mockReturnValue(new Promise((_, reject) => (fail = reject)));
    await userEvent.selectOptions(picker(), 'local-meetups');
    await press('Create thread');
    await waitFor(() => expect(service.get).toHaveBeenCalledTimes(2));
    fireEvent.click(screen.getByTestId('leave'));
    expect(screen.getByText('Elsewhere')).toBeInTheDocument();
    await act(async () => fail(offline));
    expect(said('assertive')).toBe('');
    expect(said('polite')).toBe('');
  });

  it('cannot be left or sent twice while it is being sent', async () => {
    let answer!: (event: EventDetail) => void;
    startThread.mockReturnValue(new Promise((resolve) => (answer = resolve)));
    show(detail({ state: 'available' }));
    await start();
    await userEvent.click(button(/Creating/));
    await userEvent.click(button('Back'));
    await userEvent.keyboard('{Escape}');
    expect(dialog()).toBeInTheDocument();
    expect(startThread).toHaveBeenCalledOnce();
    await act(async () => answer(detail(OPEN)));
    const row = await link();
    await waitFor(() => expect(row).toHaveFocus());
  });

  it.each([
    ['is refused', false],
    ['is started', true],
  ])('keeps the forum it was sent for until it %s', async (_name, ok) => {
    let answer!: (event: EventDetail) => void;
    let refuse!: (error: Error) => void;
    startThread.mockReturnValue(
      new Promise((resolve, reject) => {
        answer = resolve;
        refuse = reject;
      })
    );
    show(detail({ state: 'available' }));
    await start('local-meetups');
    await userEvent.selectOptions(picker(), 'plant-swaps');
    expect(picker()).toHaveValue('local-meetups');
    if (ok) {
      await act(async () => answer(detail(OPEN)));
      expect(await link()).toBeInTheDocument();
      expect(startThread).toHaveBeenCalledExactlyOnceWith(summary.slug, 'local-meetups');
      return;
    }
    const text = "You can't post in that forum. Pick another.";
    await act(async () => refuse(refused(400, 'invalid', `forum: ${text}`, { forum: text })));
    expect(picker()).toHaveValue('local-meetups');
    expect(picker()).toHaveAccessibleDescription(text);
    await userEvent.selectOptions(picker(), 'plant-swaps');
    expect(picker()).toHaveValue('plant-swaps');
  });

  it.each([
    ['the page', false],
    ['the wide page', true],
  ])('Back moves to the title when nothing else is left, on %s', async (_name, wide) => {
    media(wide);
    startThread.mockRejectedValue(offline);
    show(detail({ state: 'available' }));
    await openDialog();
    service.get.mockResolvedValue(detail(null, { can_edit: false }));
    await userEvent.selectOptions(picker(), 'local-meetups');
    await press('Create thread');
    await screen.findByText(/couldn’t confirm/, shown);
    await press('Back');
    await waitFor(() => expect(screen.getByRole('heading', { level: 1 })).toHaveFocus());
  });

  it('goes, with the row, when another account takes over', async () => {
    const page = show(detail({ state: 'available' }));
    await openDialog();
    auth.user = { id: 2, username: 'fernkeeper' };
    service.get.mockResolvedValue(detail(null, { can_edit: false }));
    page.rerender(tree());
    await waitFor(() => expect(screen.queryByText(START)).not.toBeInTheDocument());
    await screen.findByRole('heading', { level: 1 });
    expect(screen.queryByText(START)).not.toBeInTheDocument();
    expect(dialog()).not.toBeInTheDocument();
  });
});

describe('A thread that was not created with its event', () => {
  const entry = (code = 'failed') => ({
    pathname: PATH,
    state: {
      list: '?city=x',
      published: true,
      thread: { error: { code, message: 'No.' }, forum: 'plant-swaps' },
    },
  });
  const FAILED = 'The forum thread wasn’t created';

  it('is news once, and leaves the rest of the history state', async () => {
    const page = show(detail({ state: 'available' }), entry());
    expect(await screen.findByText(FAILED)).toBeInTheDocument();
    await waitFor(() =>
      expect(said('polite')).toBe(
        `${FAILED}. Your event is live. Something went wrong with the thread, so try it again.`
      )
    );
    await waitFor(() => expect(state()).toEqual({ list: '?city=x' }));
    await waitFor(() => expect(screen.getByText('Your event is live.', shown)).toHaveFocus());
    expect(screen.getByText(FAILED)).toBeInTheDocument();
    page.unmount();
    show(detail({ state: 'available' }), { pathname: PATH, state: { list: '?city=x' } });
    expect(await screen.findByRole('button', { name: START })).toBeInTheDocument();
    expect(screen.queryByText(FAILED)).not.toBeInTheDocument();
  });

  it('Try again has the same forum picked, and the failure goes once there is a thread', async () => {
    startThread.mockResolvedValue(detail(OPEN));
    show(detail({ state: 'available' }), entry());
    await openDialog('Try again');
    expect(picker()).toHaveDisplayValue('Plant swaps');
    await press('Create thread');
    expect(startThread).toHaveBeenCalledWith(summary.slug, 'plant-swaps');
    const row = await link();
    await waitFor(() => expect(row).toHaveFocus());
    expect(screen.queryByText(FAILED)).not.toBeInTheDocument();
  });

  it('shows and sends that forum although the forums did not load', async () => {
    forums.mockRejectedValue(new Error('offline'));
    startThread.mockResolvedValue(detail(OPEN));
    show(detail({ state: 'available' }), entry());
    await userEvent.click(await screen.findByRole('button', { name: 'Try again' }));
    await screen.findByText('The forums didn’t load.');
    expect(picker()).toHaveDisplayValue('The forum you picked');
    await press('Create thread');
    expect(startThread).toHaveBeenCalledWith(summary.slug, 'plant-swaps');
  });

  it('survives a change of layout', async () => {
    const listeners = new Set<(e: { matches: boolean }) => void>();
    let wide = true;
    window.matchMedia = ((query: string) => ({
      get matches() {
        return wide && query.includes('min-width');
      },
      media: query,
      addEventListener: (_: string, listener: (e: { matches: boolean }) => void) =>
        listeners.add(listener),
      removeEventListener: (_: string, listener: (e: { matches: boolean }) => void) =>
        listeners.delete(listener),
    })) as unknown as typeof window.matchMedia;
    show(detail({ state: 'available' }), entry());
    await screen.findByText(FAILED);
    await waitFor(() => expect(state()).toEqual({ list: '?city=x' }));
    wide = false;
    act(() => listeners.forEach((listener) => listener({ matches: false })));
    expect(screen.queryByRole('complementary')).not.toBeInTheDocument();
    expect(screen.getByText(FAILED)).toBeInTheDocument();
  });

  it('does not come back after the event was cancelled and put back on', async () => {
    const live = detail({ state: 'available' }, { cancel_scope: { dates: 1, people: 0 } });
    show(live, entry());
    await screen.findByText(FAILED);
    service.cancel.mockResolvedValue({ ...CANCELLED, can_restore: true });
    await press('Cancel event');
    await userEvent.click(
      within(screen.getByRole('dialog')).getByRole('button', { name: 'Cancel event' })
    );
    await screen.findByText('This event is cancelled');
    service.restore.mockResolvedValue(live);
    await press('Put it back on');
    await userEvent.click(
      within(screen.getByRole('dialog')).getByRole('button', { name: 'Put it back on' })
    );
    expect(await screen.findByRole('button', { name: START })).toBeInTheDocument();
    expect(screen.getByText(/is back on/, shown)).toBeInTheDocument();
    expect(screen.queryByText(FAILED)).not.toBeInTheDocument();
    expect(said('polite')).not.toContain(FAILED);
  });

  it('is not said of an event that has its thread, or can have none', async () => {
    const page = show(detail(OPEN), entry());
    await link();
    expect(screen.queryByText(FAILED)).not.toBeInTheDocument();
    page.unmount();
    show(CANCELLED, entry('not_live'));
    await screen.findByText('This event is cancelled');
    expect(screen.queryByText(FAILED)).not.toBeInTheDocument();
    expect(said('polite')).not.toContain(FAILED);
  });
});

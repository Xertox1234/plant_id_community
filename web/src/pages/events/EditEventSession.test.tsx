/** An edit in progress when the member comes back to the tab, with the real sign-in code. */
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { act, fireEvent, render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter, Route, Routes } from 'react-router-dom';
import EditEventPage from './EditEventPage';
import { AnnouncerProvider } from '../../contexts/AnnouncerContext';
import { AuthProvider, useAuth } from '../../contexts/AuthContext';
import ProtectedLayout from '../../layouts/ProtectedLayout';
import { eventsService } from '../../services/eventsService';
import { coverUploads } from '../../utils/eventCover';
import type { EventDateRow, EventDetail } from '../../types/events';

vi.mock('../../services/eventsService', async (orig) => ({
  ...(await orig<typeof import('../../services/eventsService')>()),
  eventsService: { options: vi.fn(), get: vi.fn(), update: vi.fn(), setCover: vi.fn() },
}));
vi.mock('../../services/pushService', () => ({
  releaseBrowserPushOnLogout: vi.fn(async () => undefined),
}));
const service = vi.mocked(eventsService);

const HOST = { id: 7, username: 'riverside_market' };
const STAFF = { id: 8, username: 'greenhouse_desk' };
const DATE: EventDateRow = {
  uuid: 'd1',
  starts_at: '2026-12-26T15:00:00Z',
  ends_at: '2026-12-26T21:00:00Z',
  local_start: '2026-12-26T09:00',
  local_end: '2026-12-26T15:00',
  local_date: '2026-12-26',
  cancelled: false,
  note: '',
  attending_count: 0,
  my_reply: null,
};
const EVENT: EventDetail = {
  slug: 'riverside-market-a1b2c3',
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
  repeat_text: '',
  host: { username: HOST.username, display_name: 'Rita Rivers', avatar_url: null },
  description: 'Thirty growers.',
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
  next_date: DATE,
  upcoming_dates: [DATE],
  upcoming_dates_count: 1,
  past_dates: [],
  discussion: null,
};
const PATH = `/events/${EVENT.slug}/edit`;

type Answer = { status: number; body?: unknown; after?: Promise<void> };
/** What the server says from now on; a list is worked through, its last one repeats. */
let user: Answer[];
let refresh: Answer;
/** Whether the browser still has a refresh token to send. */
let signedIn: boolean;
const asked: string[] = [];
const next = (list: Answer[]) => (list.length > 1 ? list.shift()! : list[0]);

function LogOut() {
  const { logout } = useAuth();
  return <button onClick={() => void logout()}>Log out</button>;
}

const description = () => screen.queryByLabelText<HTMLTextAreaElement>('Description');
const picture = () => document.querySelector('img[src="blob:photo"]');
const TYPED = 'Forty growers this week.';

const open = () =>
  render(
    <AnnouncerProvider>
      <AuthProvider>
        <LogOut />
        <MemoryRouter initialEntries={[PATH]}>
          <Routes>
            <Route element={<ProtectedLayout />}>
              <Route path="/events/:slug/edit" element={<EditEventPage />} />
            </Route>
            <Route path="/login" element={<p>The login page</p>} />
            <Route path="*" element={<p>Elsewhere</p>} />
          </Routes>
        </MemoryRouter>
      </AuthProvider>
    </AnnouncerProvider>
  );

/** Opens the form as the host, types, and picks a photo. */
async function edit() {
  open();
  await waitFor(() => expect(description()).toBeInTheDocument());
  fireEvent.change(description()!, { target: { value: TYPED } });
  await userEvent.upload(
    screen.getByTestId('event-photo-input'),
    new File(['x'], 'market.jpg', { type: 'image/jpeg' })
  );
  await waitFor(() => expect(picture()).toBeInTheDocument());
  asked.length = 0;
}
const comeBack = async () => {
  await act(async () => {
    window.dispatchEvent(new Event('focus'));
  });
  await waitFor(() => expect(asked).toContain('user'));
  await act(async () => {
    await new Promise((resolve) => setTimeout(resolve, 20));
  });
};
const refreshes = () => asked.filter((one) => one === 'refresh').length;
const keepsAll = () => {
  expect(description()).toHaveValue(TYPED);
  expect(picture()).toBeInTheDocument();
};
const isSignedOut = () => {
  expect(screen.getByText('The login page')).toBeInTheDocument();
  expect(sessionStorage.getItem('user')).toBeNull();
};

beforeEach(() => {
  sessionStorage.clear();
  sessionStorage.setItem('user', JSON.stringify(HOST));
  user = [{ status: 200, body: HOST }];
  refresh = { status: 200 };
  signedIn = true;
  asked.length = 0;
  vi.stubGlobal('fetch', async (input: string) => {
    let answer: Answer = { status: 200, body: { csrfToken: 'token' } };
    if (input.includes('/auth/user/')) {
      asked.push('user');
      answer = next(user);
    } else if (input.includes('/auth/token/refresh/')) {
      asked.push('refresh');
      answer = signedIn ? refresh : { status: 400 };
    }
    await answer.after;
    if (!answer.status) throw new TypeError('Failed to fetch');
    return new Response(JSON.stringify(answer.body ?? {}), { status: answer.status });
  });
  vi.stubGlobal(
    'URL',
    Object.assign(URL, { createObjectURL: () => 'blob:photo', revokeObjectURL: () => {} })
  );
  service.get.mockResolvedValue(EVENT);
  service.options.mockResolvedValue({
    can_create: true,
    has_hosted: true,
    categories: [{ slug: 'farmers-market', name: 'Farmers market' }],
    countries: [{ code: 'CA', name: 'Canada', regions: [{ code: 'AB', name: 'Alberta' }] }],
    cities: [],
  });
});
afterEach(() => {
  vi.restoreAllMocks();
  vi.unstubAllGlobals();
});

describe('Coming back to an edit in progress', () => {
  it('keeps it when the access token is old and the session is renewed', async () => {
    await edit();
    user = [{ status: 401 }, { status: 200, body: HOST }];
    await comeBack();
    expect(refreshes()).toBe(1);
    keepsAll();
  });

  it.each([
    ['a 503', 503],
    ['a 429', 429],
    ['no network', 0],
  ])('keeps it on %s', async (_, status) => {
    await edit();
    user = [{ status }];
    await comeBack();
    expect(refreshes()).toBe(0);
    keepsAll();
  });

  it.each([
    ['a 503', 503],
    ['no network', 0],
  ])('keeps it when the refresh gets %s', async (_, status) => {
    await edit();
    user = [{ status: 401 }];
    refresh = { status };
    await comeBack();
    expect(refreshes()).toBe(1);
    keepsAll();
  });

  it('goes to the login page when the refresh is refused', async () => {
    await edit();
    user = [{ status: 401 }];
    refresh = { status: 401 };
    await comeBack();
    isSignedOut();
  });

  it('goes to the login page after a logout in another tab', async () => {
    await edit();
    signedIn = false;
    user = [{ status: 401 }];
    await comeBack();
    isSignedOut();
  });

  it('goes to the login page after a logout elsewhere with the refresh limit used up', async () => {
    await edit();
    // The server counts and refuses only a refresh that carries a token.
    signedIn = false;
    refresh = { status: 429 };
    user = [{ status: 401 }];
    await comeBack();
    isSignedOut();
  });

  it('keeps it past the refresh limit when nobody logged out', async () => {
    await edit();
    refresh = { status: 429 };
    user = [{ status: 401 }];
    await comeBack();
    keepsAll();
  });

  it('spends one refresh when the timer fires as the tab wakes', async () => {
    const every = vi.spyOn(window, 'setInterval');
    await edit();
    const timer = every.mock.calls.find(([, ms]) => ms === 10 * 60 * 1000)![0] as () => void;
    user = [{ status: 401 }, { status: 200, body: HOST }];
    timer();
    await comeBack();
    expect(refreshes()).toBe(1);
    keepsAll();
  });

  it('a first load does not wait for ever for a refresh that hangs', async () => {
    vi.useFakeTimers({ shouldAdvanceTime: true });
    let answer!: () => void;
    try {
      user = [{ status: 401 }];
      refresh = { status: 503, after: new Promise((resolve) => (answer = resolve)) };
      open();
      await waitFor(() => expect(refreshes()).toBe(1));
      expect(description()).not.toBeInTheDocument();
      await act(() => vi.advanceTimersByTimeAsync(10_000));
      await waitFor(() => expect(description()).toBeInTheDocument());
    } finally {
      await act(async () => answer());
      vi.useRealTimers();
    }
  });

  it('goes to the login page after a logout here, and stays there', async () => {
    await edit();
    await userEvent.click(screen.getByRole('button', { name: 'Log out' }));
    await screen.findByText('The login page');
    isSignedOut();
    user = [{ status: 401 }];
    await comeBack();
    isSignedOut();
    expect(refreshes()).toBe(0);
  });

  it.each([
    ['at once', []],
    ['after a refresh', [{ status: 401 }]],
  ])('another account replaces it, %s, with a form of its own', async (_, before) => {
    const forget = vi.spyOn(coverUploads, 'forget');
    sessionStorage.setItem('forum-draft:reply:28', '<p>not theirs</p>');
    await edit();
    user = [...before, { status: 200, body: STAFF }];
    await comeBack();
    expect(description()).toHaveValue(EVENT.description);
    expect(picture()).not.toBeInTheDocument();
    expect(forget).toHaveBeenCalledTimes(1);
    expect(sessionStorage.getItem('forum-draft:reply:28')).toBeNull();
    expect(JSON.parse(sessionStorage.getItem('user')!)).toEqual(STAFF);
  });
});

/** ThreadDetailPage: the event a thread was started for. */
import { act, render, renderHook, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter } from 'react-router-dom';
import * as ReactRouter from 'react-router-dom';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import ThreadDetailPage from './ThreadDetailPage';
import { AnnouncerProvider } from '../../contexts/AnnouncerContext';
import { useAuth } from '../../contexts/AuthContext';
import { useThreadEvent } from '../../hooks/useThreadEvent';
import * as blogService from '../../services/blogService';
import { EventRequestError, eventsService } from '../../services/eventsService';
import * as forumService from '../../services/forumService';
import { createEventDate as date, createThreadEvent as card } from '../../tests/eventUtils';
import { createMockPost, createMockThread } from '../../tests/forumUtils';
import { installFakeWebSocket, type FakeWs } from '../../tests/fakeWebSocket';
import type { Thread } from '@/types';
import type { Reply, ThreadEvent } from '../../types/events';

vi.mock('react-router-dom', async () => ({
  ...(await vi.importActual('react-router-dom')),
  useParams: vi.fn(),
}));
vi.mock('../../services/forumService', async (orig) => {
  const actual = await orig<typeof import('../../services/forumService')>();
  const mocked = Object.fromEntries(
    Object.entries(actual).map(([k, v]) => [k, typeof v === 'function' ? vi.fn() : v])
  );
  return { ...mocked, ForumApiError: actual.ForumApiError };
});
vi.mock('../../services/eventsService', async (orig) => ({
  ...(await orig<typeof import('../../services/eventsService')>()),
  eventsService: { reply: vi.fn() },
}));
vi.mock('../../services/blogService');
vi.mock('../../services/authService', () => ({ refreshAccessToken: vi.fn() }));
vi.mock('../../contexts/AuthContext', () => ({ useAuth: vi.fn() }));
vi.mock('../../components/forum/TipTapEditor', () => ({
  default: ({ placeholder }: { placeholder?: string }) => (
    <textarea aria-label={placeholder || 'body'} />
  ),
}));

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
type Answer = { attending_count: number; my_reply: Reply | null };

const reply = vi.mocked(eventsService.reply);
const fetchThread = vi.mocked(forumService.fetchThread);
const peeks = () => fetchThread.mock.calls.filter(([, options]) => options?.peek).length;

const topic = (event: ThreadEvent | null, over: Partial<Thread> = {}) =>
  createMockThread({ title: 'Market talk', post_count: 1, event, ...over });
const mine = (my_reply: Reply | null, attending_count = 18) =>
  card({ next_date: date('2026-12-26', { my_reply, attending_count }) });
const cancelled = () => card({ status: 'cancelled', next_date: null });

const as = (id: number | null) =>
  vi.mocked(useAuth).mockReturnValue({
    user: id === null ? null : { id, username: `member${id}` },
    isAuthenticated: id !== null,
    isLoading: false,
    revalidateIdentity: vi.fn().mockResolvedValue(id === null ? null : { id }),
  } as unknown as ReturnType<typeof useAuth>);
const at = (threadSlug: string) =>
  vi.mocked(ReactRouter.useParams).mockReturnValue({ categorySlug: '3-meetups', threadSlug });

const page = () => (
  <MemoryRouter initialEntries={['/forum/3-meetups/12-market']}>
    <AnnouncerProvider>
      <ThreadDetailPage />
    </AnnouncerProvider>
  </MemoryRouter>
);
const open = async () => {
  const view = render(page());
  await screen.findByRole('heading', { level: 1 });
  return view;
};
const attending = () => screen.getByRole('button', { name: 'Attending' });
const settle = () => act(async () => {});

let sockets: FakeWs[];
beforeEach(() => {
  localStorage.clear();
  sessionStorage.clear();
  sockets = installFakeWebSocket();
  as(1);
  at('12-market');
  window.scrollTo = vi.fn() as unknown as typeof window.scrollTo;
  vi.mocked(forumService.fetchThreads).mockResolvedValue({
    items: [],
    meta: { next: null, count: 0 },
  });
  vi.mocked(blogService.fetchPopularPosts).mockResolvedValue([]);
  vi.mocked(forumService.fetchPosts).mockResolvedValue({
    items: [
      createMockPost({
        id: '1',
        is_first_post: true,
        body: [{ id: 'b1', type: 'paragraph', value: '<p>Opening post</p>' }],
      }),
    ],
    meta: { count: 0, next: null, previous: null },
  });
  fetchThread.mockResolvedValue(topic(card()));
});

describe('ThreadDetailPage: the event', () => {
  it('shows it between the thread summary and the plant the thread asks about', async () => {
    fetchThread.mockResolvedValue(
      topic(card(), {
        identification: {
          image: null,
          provider: '',
          candidates: [{ name: 'Pothos', scientific_name: '', confidence: 0.9 }],
        } as unknown as Thread['identification'],
      })
    );
    await open();
    const headings = screen.getAllByRole('heading', { level: 2 }).map((h) => h.textContent);
    expect(headings.slice(0, 3)).toEqual([
      'Thread summary',
      'Riverside Farmers Market',
      'What the app suggested',
    ]);
  });

  it('shows nothing for a thread without one', async () => {
    fetchThread.mockResolvedValue(topic(null));
    await open();
    expect(screen.queryByRole('link', { name: 'View event' })).not.toBeInTheDocument();
    expect(screen.queryByText(/The event this thread/)).not.toBeInTheDocument();
  });

  it('replaces only the event when a reply finds it cancelled', async () => {
    reply.mockRejectedValue(
      new EventRequestError('refused', 'This event has been cancelled or removed.', {
        status: 409,
        code: 'not_live',
      })
    );
    await open();
    const draft = await screen.findByLabelText('Write a reply...');
    await userEvent.type(draft, 'Is there parking?');
    fetchThread.mockResolvedValue(topic(cancelled(), { title: 'Another title', view_count: 999 }));
    await userEvent.click(attending());

    expect(await screen.findByText('This event is cancelled')).toBeInTheDocument();
    expect(fetchThread).toHaveBeenLastCalledWith(12, { peek: true });
    expect(document.querySelector('[data-announcer="assertive"]')).toHaveTextContent(
      'This event has been cancelled or removed.'
    );
    expect(screen.getByRole('heading', { level: 1 })).toHaveTextContent('Market talk');
    expect(screen.queryByText(/999 views/)).not.toBeInTheDocument();
    expect(screen.getByText('Opening post')).toBeInTheDocument();
    expect(forumService.fetchPosts).toHaveBeenCalledTimes(1);
    expect(screen.getByLabelText('Write a reply...')).toBe(draft);
    expect(draft).toHaveValue('Is there parking?');
  });

  const connects = () => sockets[0].open();
  const isUpdated = () => sockets[0].message({ v: 1, topic_id: 12, type: 'topic.updated' });
  it.each([
    ['live updates connect', connects],
    ['the thread is updated', isUpdated],
  ])('keeps a reply given while the page reads it again as %s', async (_when, readAgain) => {
    const older = pending<Thread>();
    const answer = pending<Answer>();
    reply.mockReturnValue(answer.promise);
    await open();
    await waitFor(() => expect(sockets).toHaveLength(1));
    fetchThread.mockReturnValue(older.promise);
    if (readAgain === isUpdated) {
      fetchThread.mockResolvedValueOnce(topic(card()));
      await act(async () => connects());
    }
    const before = peeks();
    await act(async () => readAgain());
    await waitFor(() => expect(peeks()).toBe(before + 1), { timeout: 2000 });

    await userEvent.click(attending());
    await act(async () => answer.resolve({ attending_count: 19, my_reply: 'attending' }));
    await act(async () => older.resolve(topic(card(), { title: 'Newer title' })));
    expect(screen.getByRole('heading', { level: 1 })).toHaveTextContent('Newer title');
    expect(attending()).toHaveAttribute('aria-pressed', 'true');
    expect(screen.getByText('19 attending')).toBeInTheDocument();
  });

  it('keeps a reply still being sent when the thread is read again', async () => {
    reply.mockReturnValue(pending<Answer>().promise);
    await open();
    await waitFor(() => expect(sockets).toHaveLength(1));
    await userEvent.click(attending());
    fetchThread.mockResolvedValue(topic(mine(null, 21)));
    await act(async () => sockets[0].open());
    expect(await screen.findByText('21 attending')).toBeInTheDocument();
    expect(attending()).toHaveAttribute('aria-pressed', 'true');
  });

  it('ignores an older answer that comes after a newer one', async () => {
    const older = pending<Thread>();
    reply.mockRejectedValue(
      new EventRequestError('refused', 'Cancelled.', { status: 409, code: 'not_live' })
    );
    await open();
    await waitFor(() => expect(sockets).toHaveLength(1));
    fetchThread.mockReturnValueOnce(older.promise);
    await act(async () => sockets[0].open());
    fetchThread.mockResolvedValue(topic(cancelled()));
    await userEvent.click(attending());
    await screen.findByText('This event is cancelled');
    await act(async () => older.resolve(topic(card())));
    expect(screen.getByText('This event is cancelled')).toBeInTheDocument();
  });

  it('does not put one thread’s event in another', async () => {
    const late = pending<Thread>();
    reply.mockRejectedValue(
      new EventRequestError('refused', 'Cancelled.', { status: 409, code: 'not_live' })
    );
    const view = await open();
    fetchThread.mockReturnValueOnce(late.promise);
    await userEvent.click(attending());
    expect(peeks()).toBe(1);

    at('13-swap');
    fetchThread.mockResolvedValue(topic(card({ title: 'Cutting swap' }), { title: 'Swap talk' }));
    view.rerender(page());
    await screen.findByRole('heading', { level: 2, name: 'Cutting swap' });
    await act(async () => late.resolve(topic(cancelled())));
    expect(screen.getByRole('heading', { level: 2, name: 'Cutting swap' })).toBeInTheDocument();
    expect(screen.queryByText('This event is cancelled')).not.toBeInTheDocument();
  });

  it('has no event while the next thread is being read, not even a late one', () => {
    const { result, rerender } = renderHook(({ id }) => useThreadEvent(id), {
      initialProps: { id: 12 },
    });
    act(() => result.current.startEventRead()(card()));
    expect(result.current.event).not.toBeNull();
    const late = result.current.startEventRead();

    rerender({ id: 13 });
    expect(result.current.event).toBeNull();
    act(() => late(cancelled()));
    expect(result.current.event).toBeNull();
  });

  it.each([null, 2])('does not show one member’s reply to the next viewer (%s)', async (next) => {
    fetchThread.mockResolvedValue(topic(mine('attending')));
    const view = await open();
    expect(attending()).toHaveAttribute('aria-pressed', 'true');

    const fresh = pending<Thread>();
    fetchThread.mockReturnValue(fresh.promise);
    as(next);
    view.rerender(page());
    expect(attending()).not.toHaveAttribute('aria-pressed', 'true');
    expect(attending().querySelector('svg')).toBeNull();
    expect(peeks()).toBeGreaterThan(0);

    await act(async () => fresh.resolve(topic(mine(next === null ? null : 'not_attending', 30))));
    expect(screen.getByText(/^30 attending/)).toBeInTheDocument();
    if (next) {
      expect(screen.getByRole('button', { name: 'Not attending' })).toHaveAttribute(
        'aria-pressed',
        'true'
      );
    }
  });

  it('drops a reply answered after another member signed in', async () => {
    const answer = pending<Answer>();
    reply.mockReturnValue(answer.promise);
    const view = await open();
    await userEvent.click(attending());
    const fresh = pending<Thread>();
    fetchThread.mockReturnValue(fresh.promise);
    as(2);
    view.rerender(page());
    expect(attending()).toHaveAttribute('aria-pressed', 'false');
    await act(async () => answer.resolve({ attending_count: 19, my_reply: 'attending' }));
    expect(attending()).toHaveAttribute('aria-pressed', 'false');
    await act(async () => fresh.resolve(topic(mine(null, 30))));
    expect(screen.getByText('30 attending')).toBeInTheDocument();
    expect(attending()).toHaveAttribute('aria-pressed', 'false');
  });

  it('keeps the last member’s reply hidden when nothing can be read or sent', async () => {
    fetchThread.mockResolvedValue(topic(mine('not_attending')));
    const view = await open();
    fetchThread.mockRejectedValue(new Error('offline'));
    as(2);
    view.rerender(page());
    await settle();
    reply.mockRejectedValue(
      new EventRequestError('refused', 'Cancelled.', { status: 409, code: 'date_cancelled' })
    );
    await userEvent.click(attending());
    await waitFor(() => expect(attending()).toHaveAttribute('aria-pressed', 'false'));
    expect(screen.getByRole('button', { name: 'Not attending' })).toHaveAttribute(
      'aria-pressed',
      'false'
    );
  });

  it('shows the next viewer their own reply even when the new read fails', async () => {
    fetchThread.mockResolvedValue(topic(mine('not_attending')));
    const view = await open();
    fetchThread.mockRejectedValue(new Error('offline'));
    as(2);
    view.rerender(page());
    await settle();
    reply.mockResolvedValue({ attending_count: 19, my_reply: 'attending' });
    await userEvent.click(attending());
    expect(await screen.findByText('19 attending')).toBeInTheDocument();
    expect(attending()).toHaveAttribute('aria-pressed', 'true');
  });

  it('shows the event to the next member when the last one had blocked its host', async () => {
    // `null` is what a member who blocked the host is told.
    fetchThread.mockResolvedValue(topic(null));
    const view = await open();
    expect(screen.queryByRole('link', { name: 'View event' })).not.toBeInTheDocument();
    fetchThread.mockResolvedValue(topic(card()));
    as(2);
    view.rerender(page());
    expect(await screen.findByRole('link', { name: 'View event' })).toBeInTheDocument();
    expect(peeks()).toBe(1);
  });

  it('does not read again once a member who was being checked is known', async () => {
    as(null);
    const checking = vi.mocked(useAuth)();
    vi.mocked(useAuth).mockReturnValue({ ...checking, isLoading: true });
    fetchThread.mockResolvedValue(topic(mine('attending')));
    const view = await open();
    as(1);
    view.rerender(page());
    await settle();
    expect(attending()).toHaveAttribute('aria-pressed', 'true');
    expect(peeks()).toBe(0);
  });

  /** The session is checked, and renewed, while the topic is read as a guest. */
  const openChecking = async (event: ThreadEvent | null, for_member: boolean) => {
    as(null);
    const checking = vi.mocked(useAuth)();
    vi.mocked(useAuth).mockReturnValue({ ...checking, isLoading: true });
    fetchThread.mockResolvedValue(topic(event, { for_member }));
    return open();
  };

  it('reads it again, once, for a member who was taken for a guest', async () => {
    const view = await openChecking(mine(null), false);
    expect(peeks()).toBe(0);
    fetchThread.mockResolvedValue(topic(mine('attending'), { for_member: false }));
    as(1);
    view.rerender(page());
    await waitFor(() => expect(attending()).toHaveAttribute('aria-pressed', 'true'));
    view.rerender(page());
    await settle();
    expect(peeks()).toBe(1);
  });

  it('takes it away from a member who has blocked its host', async () => {
    const view = await openChecking(card(), false);
    expect(screen.getByRole('link', { name: 'View event' })).toBeInTheDocument();
    fetchThread.mockResolvedValue(topic(null, { for_member: true }));
    as(1);
    view.rerender(page());
    await waitFor(() =>
      expect(screen.queryByRole('link', { name: 'View event' })).not.toBeInTheDocument()
    );
  });

  it('keeps a reply given while it is read again for the member', async () => {
    const view = await openChecking(mine(null), false);
    const again = pending<Thread>();
    fetchThread.mockReturnValue(again.promise);
    reply.mockResolvedValue({ attending_count: 19, my_reply: 'attending' });
    as(1);
    view.rerender(page());
    await userEvent.click(attending());
    expect(await screen.findByText('19 attending')).toBeInTheDocument();
    await act(async () => again.resolve(topic(mine(null), { for_member: true })));
    expect(attending()).toHaveAttribute('aria-pressed', 'true');
    expect(screen.getByText('19 attending')).toBeInTheDocument();
  });

  it.each([
    ['for a member the answer was for', 1, true, mine(null)],
    ['for a reader who is signed out', null, false, mine(null)],
    ['when a guest was told of no event', 1, false, null],
  ])('does not read it again %s', async (_when, id, for_member, event) => {
    const view = await openChecking(event, for_member);
    as(id);
    view.rerender(page());
    await settle();
    expect(peeks()).toBe(0);
  });

  it('reads it again when the guest’s answer comes after the member is known', async () => {
    as(null);
    const checking = vi.mocked(useAuth)();
    vi.mocked(useAuth).mockReturnValue({ ...checking, isLoading: true });
    const late = pending<Thread>();
    fetchThread.mockReturnValueOnce(late.promise);
    const view = render(page());
    as(1);
    view.rerender(page());
    fetchThread.mockResolvedValue(topic(mine('attending'), { for_member: true }));
    await act(async () => late.resolve(topic(mine(null), { for_member: false })));
    await waitFor(() => expect(attending()).toHaveAttribute('aria-pressed', 'true'));
    expect(peeks()).toBe(1);
  });

  it('goes when the reader blocks its host, and comes back when they do not', async () => {
    const post = (is_blocked: boolean) => ({
      items: [createMockPost({ id: '1', author: topic(null).author, can_block: true, is_blocked })],
      meta: { count: 0, next: null, previous: null },
    });
    vi.mocked(forumService.fetchPosts).mockResolvedValue(post(false));
    await open();
    vi.mocked(forumService.fetchPosts).mockResolvedValue(post(true));
    fetchThread.mockResolvedValue(topic(null));
    await userEvent.click(screen.getByRole('button', { name: 'Block' }));
    const undo = await screen.findByRole('button', { name: 'Unblock' });
    expect(screen.queryByRole('link', { name: 'View event' })).not.toBeInTheDocument();
    expect(peeks()).toBe(1);

    fetchThread.mockResolvedValue(topic(card()));
    await userEvent.click(undo);
    expect(await screen.findByRole('link', { name: 'View event' })).toBeInTheDocument();
  });
});

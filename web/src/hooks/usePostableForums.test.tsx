import { act, renderHook, waitFor } from '@testing-library/react';
import { beforeEach, describe, expect, it, vi, type MockInstance } from 'vitest';
import { refreshSession } from '../services/authService';
import * as forumService from '../services/forumService';
import { usePostableForums } from './usePostableForums';
import type { Category, Forum } from '../types/forum';

vi.mock('../utils/logger', () => ({
  logger: { debug: vi.fn(), info: vi.fn(), warn: vi.fn(), error: vi.fn() },
}));
vi.mock('../services/authService', async (orig) => ({
  ...(await orig<typeof import('../services/authService')>()),
  refreshSession: vi.fn(async () => 'ok' as const),
}));
const renew = vi.mocked(refreshSession);

const CAN = { can_post: true, can_reply: true, can_poll: true, can_attach: true };
const forum = (id: string, partial: Partial<Forum> = {}): Forum => ({
  id,
  name: `Forum ${id}`,
  slug: `forum-${id}`,
  created_at: '',
  capabilities: CAN,
  ...partial,
});
const category = (name: string, forums: Forum[]): Category => ({
  id: name,
  name,
  slug: name.toLowerCase(),
  thread_count: 0,
  post_count: 0,
  last_post_at: null,
  forums,
});

describe('usePostableForums', () => {
  let fetch: MockInstance<typeof forumService.fetchCategories>;

  beforeEach(() => {
    vi.restoreAllMocks();
    renew.mockReset().mockResolvedValue('ok');
    fetch = vi.spyOn(forumService, 'fetchCategories');
  });

  const deferred = () => {
    let resolve!: (rows: Category[]) => void;
    let reject!: (error: Error) => void;
    const promise = new Promise<Category[]>((yes, no) => {
      resolve = yes;
      reject = no;
    });
    return { promise, resolve, reject };
  };

  it('asks for nothing until enabled', async () => {
    fetch.mockResolvedValue([category('Care', [forum('1')])]);
    const { result, rerender } = renderHook(({ on }) => usePostableForums(on), {
      initialProps: { on: false },
    });
    expect(fetch).not.toHaveBeenCalled();
    expect(result.current).toMatchObject({ forums: null, failed: false });
    rerender({ on: true });
    await waitFor(() => expect(result.current.forums).toHaveLength(1));
    expect(fetch).toHaveBeenCalledTimes(1);
  });

  it('keeps the forums the member may post in, in the order of the index', async () => {
    fetch.mockResolvedValue([
      category('Care', [
        forum('1'),
        forum('2', { capabilities: { ...CAN, can_post: false } }),
        forum('3', { is_closed: true }),
        forum('4', { is_locked: true }),
        forum('5', { capabilities: undefined }),
      ]),
      category('Local', [forum('6', { is_closed: false, is_locked: false })]),
    ]);
    const { result } = renderHook(() => usePostableForums(true));
    await waitFor(() => expect(result.current.forums).not.toBeNull());
    expect(result.current.forums?.map(({ id, category_name }) => [id, category_name])).toEqual([
      ['1', 'Care'],
      ['6', 'Local'],
    ]);
  });

  // What a guest is told: an expired access cookie makes the member one.
  const guests = () => [
    category('Care', [forum('1', { capabilities: { ...CAN, can_post: false } })]),
  ];

  it('renews the session and asks again when it may post nowhere', async () => {
    fetch.mockResolvedValueOnce(guests());
    fetch.mockResolvedValue([category('Care', [forum('1')])]);
    const { result } = renderHook(() => usePostableForums(true));
    await waitFor(() => expect(result.current.forums).toHaveLength(1));
    expect(renew).toHaveBeenCalledOnce();
    expect(renew.mock.invocationCallOrder[0]).toBeLessThan(fetch.mock.invocationCallOrder[1]);
    expect(fetch).toHaveBeenCalledTimes(2);
  });

  it('believes it once the session is renewed, without asking a third time', async () => {
    fetch.mockResolvedValue(guests());
    const { result } = renderHook(() => usePostableForums(true));
    await waitFor(() => expect(result.current.forums).toEqual([]));
    expect(result.current.failed).toBe(false);
    expect(renew).toHaveBeenCalledOnce();
    expect(fetch).toHaveBeenCalledTimes(2);
  });

  it.each(['unavailable', 'unauthorized'] as const)(
    'does not believe it when the session is not renewed: %s',
    async (outcome) => {
      renew.mockResolvedValueOnce(outcome);
      fetch.mockResolvedValueOnce(guests());
      fetch.mockResolvedValue([category('Care', [forum('1')])]);
      const { result } = renderHook(() => usePostableForums(true));
      await waitFor(() => expect(result.current.failed).toBe(true));
      expect(result.current.forums).toBeNull();
      expect(fetch).toHaveBeenCalledOnce();
      act(() => result.current.retry());
      await waitFor(() => expect(result.current.forums).toHaveLength(1));
    }
  );

  it('leaves the session alone when there is a forum to post in', async () => {
    fetch.mockResolvedValue([category('Care', [forum('1')])]);
    const { result } = renderHook(() => usePostableForums(true));
    await waitFor(() => expect(result.current.forums).toHaveLength(1));
    expect(renew).not.toHaveBeenCalled();
  });

  it('says that it failed, and asks again on retry', async () => {
    fetch.mockRejectedValueOnce(new Error('offline'));
    fetch.mockResolvedValue([category('Care', [forum('1')])]);
    const { result } = renderHook(() => usePostableForums(true));
    await waitFor(() => expect(result.current.failed).toBe(true));
    expect(result.current.forums).toBeNull();
    act(() => result.current.retry());
    expect(result.current.failed).toBe(false);
    await waitFor(() => expect(result.current.forums).toHaveLength(1));
    expect(fetch).toHaveBeenCalledTimes(2);
  });

  it('forgets a failure when it is turned off and on again', async () => {
    fetch.mockRejectedValueOnce(new Error('offline'));
    fetch.mockReturnValue(new Promise(() => {}));
    const { result, rerender } = renderHook(({ on }) => usePostableForums(on), {
      initialProps: { on: true },
    });
    await waitFor(() => expect(result.current.failed).toBe(true));
    rerender({ on: false });
    expect(result.current.failed).toBe(false);
    rerender({ on: true });
    expect(result.current).toMatchObject({ forums: null, failed: false });
  });

  it.each(['resolves', 'rejects'])(
    'ignores an earlier request that %s after a retry',
    async (how) => {
      const first = deferred();
      fetch.mockReturnValueOnce(first.promise);
      fetch.mockResolvedValue([category('Care', [forum('2')])]);
      const { result } = renderHook(() => usePostableForums(true));
      act(() => result.current.retry());
      await waitFor(() => expect(result.current.forums).toHaveLength(1));
      await act(async () => {
        if (how === 'resolves') first.resolve([category('Care', [forum('1')])]);
        else first.reject(new Error('late'));
      });
      expect(result.current.forums?.map((f) => f.id)).toEqual(['2']);
      expect(result.current.failed).toBe(false);
    }
  );

  it('ignores an answer that arrives after unmounting', async () => {
    const { logger } = await import('../utils/logger');
    vi.mocked(logger.error).mockClear();
    const first = deferred();
    fetch.mockReturnValueOnce(first.promise);
    const { unmount } = renderHook(() => usePostableForums(true));
    unmount();
    await act(async () => first.reject(new Error('late')));
    expect(logger.error).not.toHaveBeenCalled();
  });
});

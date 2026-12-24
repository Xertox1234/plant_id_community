import { beforeEach, describe, expect, it, vi } from 'vitest';
import { act, renderHook, waitFor } from '@testing-library/react';
import { useEventList, useEventOptions } from './useEvents';
import { EventRequestError, eventsService } from '../services/eventsService';
import type { DateCard, EventFilters, EventOptions, EventPage } from '../types/events';

const auth = vi.hoisted(() => ({ user: null as { id: number } | null, isLoading: false }));
vi.mock('../contexts/AuthContext', () => ({ useAuth: () => auth }));
vi.mock('../services/eventsService', async (orig) => {
  const actual = await orig<typeof import('../services/eventsService')>();
  return { ...actual, eventsService: { list: vi.fn(), options: vi.fn() } };
});

const list = vi.mocked(eventsService.list);
const row = (uuid: string) => ({ uuid, attending_count: 1 }) as DateCard;
const page = (uuids: string[], next: string | null = null): EventPage<DateCard> => ({
  results: uuids.map(row),
  next,
});
const offline = new EventRequestError('offline', 'Check your connection and try again.');

/** A list request answered by hand. */
function pending() {
  let resolve!: (value: EventPage<DateCard>) => void;
  const promise = new Promise<EventPage<DateCard>>((r) => {
    resolve = r;
  });
  return { promise, resolve };
}

const renderList = (initialProps: EventFilters = { when: 'upcoming' }) =>
  renderHook((filters: EventFilters) => useEventList(filters), { initialProps });
const uuids = (result: { current: ReturnType<typeof useEventList> }) =>
  result.current.rows.map((r) => r.uuid);

beforeEach(() => {
  auth.user = null;
  auth.isLoading = false;
});

describe('useEventList', () => {
  it('drops a slow answer for filters that have changed since', async () => {
    const first = pending();
    list.mockReturnValueOnce(first.promise).mockResolvedValueOnce(page(['past']));
    const { result, rerender } = renderList();
    rerender({ when: 'past' });
    await waitFor(() => expect(uuids(result)).toEqual(['past']));

    await act(async () => first.resolve(page(['upcoming'])));
    expect(uuids(result)).toEqual(['past']);
  });

  it('hides the old rows as soon as the filters change', async () => {
    list.mockResolvedValueOnce(page(['a'])).mockReturnValueOnce(pending().promise);
    const { result, rerender } = renderList();
    await waitFor(() => expect(uuids(result)).toEqual(['a']));
    rerender({ when: 'upcoming', city: 'CA|AB|calgary' });
    expect(result.current.rows).toEqual([]);
    expect(result.current.loading).toBe(true);
  });

  it('adds the next page once, however often it is asked for', async () => {
    const more = pending();
    list.mockResolvedValueOnce(page(['a', 'b'], 'next-url')).mockReturnValueOnce(more.promise);
    const { result } = renderList();
    await waitFor(() => expect(result.current.hasMore).toBe(true));

    act(() => {
      void result.current.loadMore();
      void result.current.loadMore();
    });
    expect(result.current.loadingMore).toBe(true);
    // A date the host moved in between comes round twice.
    await act(async () => more.resolve(page(['b', 'c'])));

    expect(list).toHaveBeenCalledTimes(2);
    expect(list).toHaveBeenLastCalledWith({ when: 'upcoming' }, 'next-url');
    expect(uuids(result)).toEqual(['a', 'b', 'c']);
    expect(result.current.hasMore).toBe(false);
    expect(result.current.loadingMore).toBe(false);
  });

  it('never adds a page of the old filters to the new list', async () => {
    const more = pending();
    list
      .mockResolvedValueOnce(page(['a'], 'next-url'))
      .mockReturnValueOnce(more.promise)
      .mockResolvedValueOnce(page(['past'], 'past-next'))
      .mockResolvedValueOnce(page(['older']));
    const { result, rerender } = renderList();
    await waitFor(() => expect(result.current.hasMore).toBe(true));
    act(() => void result.current.loadMore());
    rerender({ when: 'past' });
    await waitFor(() => expect(uuids(result)).toEqual(['past']));

    // The page still in flight does not hold up the new list's own.
    await act(() => result.current.loadMore());
    await act(async () => more.resolve(page(['b'])));
    expect(uuids(result)).toEqual(['past', 'older']);
  });

  it('keeps the rows when the next page fails, and tries again', async () => {
    list
      .mockResolvedValueOnce(page(['a'], 'next-url'))
      .mockRejectedValueOnce(offline)
      .mockResolvedValueOnce(page(['b']));
    const { result } = renderList();
    await waitFor(() => expect(result.current.hasMore).toBe(true));
    await act(() => result.current.loadMore());
    expect(uuids(result)).toEqual(['a']);
    expect(result.current.error).toBe(offline);
    await act(() => result.current.loadMore());
    expect(uuids(result)).toEqual(['a', 'b']);
    expect(result.current.error).toBeNull();
  });

  it('reports a failed load, and reload recovers', async () => {
    list.mockRejectedValueOnce(offline).mockResolvedValueOnce(page(['a']));
    const { result } = renderList();
    await waitFor(() => expect(result.current.error).toBe(offline));
    expect(result.current.loading).toBe(false);
    await act(() => result.current.reload());
    expect(uuids(result)).toEqual(['a']);
    expect(result.current.error).toBeNull();
  });

  it('patches one row', async () => {
    list.mockResolvedValueOnce(page(['a', 'b']));
    const { result } = renderList();
    await waitFor(() => expect(result.current.rows).toHaveLength(2));
    act(() => result.current.patchRow('b', { attending_count: 5, my_reply: 'attending' }));
    expect(result.current.rows.map((r) => r.attending_count)).toEqual([1, 5]);
    expect(result.current.rows[1].my_reply).toBe('attending');
  });

  it('waits to know who is asking, and asks again when that changes', async () => {
    list.mockResolvedValue(page(['a']));
    auth.isLoading = true;
    const { result, rerender } = renderList();
    expect(result.current.loading).toBe(true);
    expect(list).not.toHaveBeenCalled();

    auth.isLoading = false;
    auth.user = { id: 1 };
    rerender({ when: 'upcoming' });
    await waitFor(() => expect(uuids(result)).toEqual(['a']));
    expect(list).toHaveBeenCalledTimes(1);

    auth.user = { id: 2 };
    rerender({ when: 'upcoming' });
    expect(result.current.rows).toEqual([]);
    await waitFor(() => expect(uuids(result)).toEqual(['a']));
    expect(list).toHaveBeenCalledTimes(2);
  });
});

describe('useEventOptions', () => {
  it("never shows one account's options to the next", async () => {
    const options = (can_create: boolean) => ({ can_create }) as EventOptions;
    vi.mocked(eventsService.options)
      .mockResolvedValueOnce(options(true))
      .mockResolvedValueOnce(options(false));
    auth.user = { id: 1 };
    const { result, rerender } = renderHook(() => useEventOptions());
    await waitFor(() => expect(result.current.options?.can_create).toBe(true));
    auth.user = { id: 2 };
    rerender();
    expect(result.current).toEqual({ options: null, loading: true });
    await waitFor(() => expect(result.current.options?.can_create).toBe(false));
  });

  it('goes without options when they fail to load', async () => {
    vi.mocked(eventsService.options).mockRejectedValueOnce(offline);
    const { result } = renderHook(() => useEventOptions());
    await waitFor(() => expect(result.current.loading).toBe(false));
    expect(result.current.options).toBeNull();
  });
});

import { beforeEach, describe, expect, it, vi } from 'vitest';
import { act, renderHook, waitFor } from '@testing-library/react';
import { useAttendees, useEvent, useEventList, useEventOptions } from './useEvents';
import { EventGone, EventRequestError, eventsService } from '../services/eventsService';
import type {
  DateCard,
  EventDateRow,
  EventDetail,
  EventFilters,
  EventOptions,
  EventPage,
  MemberCard,
} from '../types/events';

const auth = vi.hoisted(() => ({ user: null as { id: number } | null, isLoading: false }));
vi.mock('../contexts/AuthContext', () => ({ useAuth: () => auth }));
vi.mock('../services/eventsService', async (orig) => {
  const actual = await orig<typeof import('../services/eventsService')>();
  return {
    ...actual,
    eventsService: { list: vi.fn(), options: vi.fn(), get: vi.fn(), attendees: vi.fn() },
  };
});

const list = vi.mocked(eventsService.list);
const row = (uuid: string) => ({ uuid, attending_count: 1 }) as DateCard;
const page = (uuids: string[], next: string | null = null): EventPage<DateCard> => ({
  results: uuids.map(row),
  next,
});
const offline = new EventRequestError('offline', 'Check your connection and try again.');

/** A request answered by hand, the list's unless said otherwise. */
function pending<T = EventPage<DateCard>>() {
  let resolve!: (value: T) => void;
  let reject!: (error: Error) => void;
  const promise = new Promise<T>((r, j) => {
    resolve = r;
    reject = j;
  });
  return { promise, resolve, reject };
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

  it('changes every row of one event', async () => {
    const of = (uuid: string, slug: string) =>
      ({ ...row(uuid), event: { slug, cover_url: null } }) as DateCard;
    list.mockResolvedValueOnce({
      results: [of('a', 'swap'), of('b', 'market'), of('c', 'swap')],
      next: null,
    });
    const { result } = renderList();
    await waitFor(() => expect(result.current.rows).toHaveLength(3));
    act(() => result.current.patchEvent('swap', { cover_url: 'x' }));
    expect(result.current.rows.map((r) => r.event.cover_url)).toEqual(['x', null, 'x']);
  });

  describe('refresh', () => {
    const loadedWith = async () => {
      list.mockResolvedValueOnce(page(['a', 'b'], 'p2')).mockResolvedValueOnce(page(['d'], 'p3'));
      const hook = renderList();
      await waitFor(() => expect(uuids(hook.result)).toEqual(['a', 'b']));
      await act(() => hook.result.current.loadMore());
      expect(uuids(hook.result)).toEqual(['a', 'b', 'd']);
      return hook;
    };
    const loaded = async () => (await loadedWith()).result;

    it('brings a date back in its place, with the pages the reader had, all at once', async () => {
      const result = await loaded();
      const second = pending();
      list.mockResolvedValueOnce(page(['a', 'b'], 'p2')).mockReturnValueOnce(second.promise);
      let done!: Promise<void>;
      await act(async () => {
        done = result.current.refresh();
      });
      expect(uuids(result)).toEqual(['a', 'b', 'd']);
      await act(async () => {
        second.resolve(page(['b', 'c'], 'p3'));
        await done;
      });
      expect(uuids(result)).toEqual(['a', 'b', 'c']);
      expect(result.current.hasMore).toBe(true);
      expect(list).toHaveBeenLastCalledWith(expect.objectContaining({ when: 'upcoming' }), 'p2');
    });

    it('that fails leaves the list as it was, and says nothing', async () => {
      const result = await loaded();
      list.mockRejectedValueOnce(offline);
      await act(() => result.current.refresh());
      expect(uuids(result)).toEqual(['a', 'b', 'd']);
      expect(result.current.error).toBeNull();
      expect(result.current.hasMore).toBe(true);
    });

    it('that failed is made up for once, when the list is next used', async () => {
      const result = await loaded();
      const calls = () => list.mock.calls.length;
      const before = calls();
      await act(() => result.current.catchUp());
      expect(calls()).toBe(before);
      list.mockRejectedValueOnce(offline);
      await act(() => result.current.refresh());
      list.mockResolvedValueOnce(page(['a', 'b', 'c'], 'p3'));
      await act(() => result.current.catchUp());
      expect(uuids(result)).toEqual(['a', 'b', 'c']);
      await act(() => result.current.catchUp());
      expect(calls()).toBe(before + 2);
    });

    it('that failed is made up for by “Show more” too', async () => {
      const result = await loaded();
      list.mockRejectedValueOnce(offline);
      await act(() => result.current.refresh());
      list
        .mockResolvedValueOnce(page(['a', 'b', 'c', 'd'], 'p3'))
        .mockResolvedValueOnce(page(['e']));
      await act(() => result.current.loadMore());
      expect(uuids(result)).toEqual(['a', 'b', 'c', 'd', 'e']);
      expect(result.current.firstAdded).toBe('e');
      expect(result.current.hasMore).toBe(false);
    });

    it('drops its pages when the filters change', async () => {
      const result = await loadedWith();
      const slow = pending();
      list.mockReturnValueOnce(slow.promise).mockResolvedValueOnce(page(['past']));
      act(() => void result.result.current.refresh());
      result.rerender({ when: 'past' });
      await waitFor(() => expect(uuids(result.result)).toEqual(['past']));
      const calls = list.mock.calls.length;
      await act(async () => slow.resolve(page(['x', 'y'], 'more')));
      expect(uuids(result.result)).toEqual(['past']);
      expect(list).toHaveBeenCalledTimes(calls);
    });

    it('keeps a change made during it', async () => {
      const result = await loaded();
      const slow = pending();
      list.mockReturnValueOnce(slow.promise);
      act(() => void result.current.refresh());
      act(() => result.current.patchRow('b', { attending_count: 9 }));
      await act(async () => slow.resolve(page(['a', 'b', 'c'])));
      expect(result.current.rows.map((r) => r.attending_count)).toEqual([1, 9, 1]);
    });

    it('counts a press of “Show more” made during it', async () => {
      const result = await loaded();
      const slow = pending();
      list.mockReturnValueOnce(slow.promise).mockResolvedValueOnce(page(['e'], 'p4'));
      act(() => void result.current.refresh());
      act(() => void result.current.loadMore());
      expect(result.current.loadingMore).toBe(true);
      await act(async () => slow.resolve(page(['a', 'b', 'c', 'd'], 'p3')));
      expect(uuids(result)).toEqual(['a', 'b', 'c', 'd', 'e']);
      expect(result.current.firstAdded).toBe('e');
      expect(result.current.loadingMore).toBe(false);
    });

    it('says which row is new also when the last one there was has gone', async () => {
      const result = await loaded();
      const slow = pending();
      list.mockReturnValueOnce(slow.promise).mockResolvedValueOnce(page(['e', 'f']));
      act(() => void result.current.refresh());
      act(() => void result.current.loadMore());
      await act(async () => slow.resolve(page(['a', 'b', 'c'], 'p3')));
      expect(uuids(result)).toEqual(['a', 'b', 'c', 'e', 'f']);
      expect(result.current.hasMore).toBe(false);
      // "d" was the last.
      expect(result.current.firstAdded).toBe('c');
    });

    it('brings the page that was loading when it began', async () => {
      const result = await loaded();
      const more = pending();
      list
        .mockReturnValueOnce(more.promise)
        .mockResolvedValueOnce(page(['a', 'b', 'c', 'd'], 'p3'))
        .mockResolvedValueOnce(page(['e']));
      act(() => void result.current.loadMore());
      await act(() => result.current.refresh());
      await act(async () => more.resolve(page(['e'])));
      expect(uuids(result)).toEqual(['a', 'b', 'c', 'd', 'e']);
      expect(result.current.loadingMore).toBe(false);
    });

    it('that fails says so when “Show more” was waiting for it', async () => {
      const result = await loaded();
      const slow = pending();
      list.mockReturnValueOnce(slow.promise);
      act(() => void result.current.refresh());
      act(() => void result.current.loadMore());
      await act(async () => slow.reject(offline));
      expect(result.current.error).toBe(offline);
      expect(result.current.loadingMore).toBe(false);
      expect(uuids(result)).toEqual(['a', 'b', 'd']);
    });
  });

  describe('rows changed after a refusal', () => {
    const NOW = new Date('2026-12-24T18:00:00Z');
    const of = (slug: string, uuid: string, ends_at = '2027-01-01T00:00:00Z') =>
      ({ uuid, ends_at, cancelled: false, event: { slug } }) as DateCard;
    const cards = (...results: DateCard[]) => ({ results, next: null });
    const off = (listed: Partial<EventDateRow>[], status = 'cancelled') =>
      ({
        slug: 'x',
        status,
        next_date: null,
        upcoming_dates: listed,
        past_dates: [],
      }) as unknown as EventDetail;
    beforeEach(() => {
      vi.useFakeTimers({ toFake: ['Date'], now: NOW });
      return () => vi.useRealTimers();
    });

    it('removes one date, or every date of an event', async () => {
      list.mockResolvedValueOnce(cards(of('x', 'a'), of('y', 'b'), of('x', 'c'), of('x', 'd')));
      const { result } = renderList();
      await waitFor(() => expect(result.current.rows).toHaveLength(4));
      act(() => result.current.removeRows('x', 'c'));
      expect(uuids(result)).toEqual(['a', 'b', 'd']);
      act(() => result.current.removeRows('x'));
      expect(uuids(result)).toEqual(['b']);
      expect(list).toHaveBeenCalledTimes(1);
    });

    it('removes rows that a first page or Show more is bringing', async () => {
      const first = pending();
      const more = pending();
      list.mockReturnValueOnce(first.promise).mockReturnValueOnce(more.promise);
      const { result } = renderList();
      act(() => result.current.removeRows('x'));
      await act(async () => first.resolve({ ...cards(of('x', 'a'), of('y', 'b')), next: 'n' }));
      expect(uuids(result)).toEqual(['b']);

      act(() => void result.current.loadMore());
      act(() => result.current.removeRows('z', 'c'));
      await act(async () => more.resolve(cards(of('z', 'c'), of('z', 'd'))));
      expect(uuids(result)).toEqual(['b', 'd']);
      expect(result.current.firstAdded).toBe('d');
    });

    it('leaves another viewer’s rows alone', async () => {
      list.mockResolvedValue(cards(of('x', 'a')));
      const { result, rerender } = renderList();
      await waitFor(() => expect(uuids(result)).toEqual(['a']));
      const { removeRows } = result.current;
      auth.user = { id: 8 };
      rerender({ when: 'upcoming' });
      await waitFor(() => expect(uuids(result)).toEqual(['a']));
      act(() => removeRows('x'));
      expect(uuids(result)).toEqual(['a']);
    });

    it('takes cancelled dates out, those the event does not list too, but no past ones', async () => {
      const past = of('x', 'over', '2026-12-01T00:00:00Z');
      list.mockResolvedValueOnce(cards(past, of('x', 'a'), of('x', 'far'), of('y', 'b')));
      const { result } = renderList();
      await waitFor(() => expect(result.current.rows).toHaveLength(4));
      act(() => result.current.cancelRows(off([{ uuid: 'a', cancelled: true }])));
      expect(uuids(result)).toEqual(['over', 'b']);
    });

    it('leaves the dates of an event that is on again', async () => {
      list.mockResolvedValueOnce(cards(of('x', 'a'), of('x', 'b'), of('x', 'far')));
      const { result } = renderList();
      await waitFor(() => expect(result.current.rows).toHaveLength(3));
      const listed = [
        { uuid: 'a', cancelled: true },
        { uuid: 'b', cancelled: false },
      ];
      act(() => result.current.cancelRows(off(listed, 'live')));
      expect(uuids(result)).toEqual(['b', 'far']);
    });

    it('goes by the filters of the page in flight, not those it was held from', async () => {
      const mine = pending();
      auth.user = { id: 7 };
      list.mockResolvedValueOnce(cards(of('x', 'a'))).mockReturnValueOnce(mine.promise);
      const { result, rerender } = renderList();
      await waitFor(() => expect(uuids(result)).toEqual(['a']));
      const { cancelRows } = result.current;
      rerender({ when: 'upcoming', mine: 'attending' });
      act(() => cancelRows(off([{ uuid: 'a', cancelled: true }])));
      await act(async () => mine.resolve(cards(of('x', 'a'))));
      expect(result.current.rows.map((r) => r.cancelled)).toEqual([true]);
    });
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

  describe('when loads overlap', () => {
    it('a reload held from other filters loads the current ones', async () => {
      list
        .mockResolvedValueOnce(page(['upcoming']))
        .mockResolvedValueOnce(page(['past']))
        .mockResolvedValueOnce(page(['past', 'newer']));
      const { result, rerender } = renderList();
      await waitFor(() => expect(uuids(result)).toEqual(['upcoming']));
      const held = result.current.reload;
      rerender({ when: 'past' });
      await waitFor(() => expect(uuids(result)).toEqual(['past']));

      await act(() => held());
      expect(list).toHaveBeenLastCalledWith({ when: 'past' });
      expect(uuids(result)).toEqual(['past', 'newer']);
      expect(result.current.loading).toBe(false);
    });

    it('a held reload does not cancel the first page of the current filters', async () => {
      list.mockResolvedValueOnce(page(['upcoming'])).mockResolvedValue(page(['past']));
      const { result, rerender } = renderList();
      await waitFor(() => expect(uuids(result)).toEqual(['upcoming']));
      const held = result.current.reload;
      rerender({ when: 'past' });
      await act(() => held());
      expect(uuids(result)).toEqual(['past']);
    });

    it('a held loadMore leaves another list alone', async () => {
      list
        .mockResolvedValueOnce(page(['a'], 'upcoming-next'))
        .mockResolvedValueOnce(page(['a'], 'past-next'))
        .mockResolvedValueOnce(page(['stray']));
      const { result, rerender } = renderList();
      await waitFor(() => expect(uuids(result)).toEqual(['a']));
      const held = result.current;
      rerender({ when: 'past' });
      await waitFor(() => expect(uuids(result)).toEqual(['a']));

      await act(() => held.loadMore());
      expect(list).toHaveBeenCalledTimes(2);
      expect(uuids(result)).toEqual(['a']);
      expect(result.current.hasMore).toBe(true);
    });

    it('a held patchRow reaches the same date under other filters, loading or loaded', async () => {
      const past = pending();
      list.mockResolvedValueOnce(page(['a'])).mockReturnValueOnce(past.promise);
      const { result, rerender } = renderList();
      await waitFor(() => expect(uuids(result)).toEqual(['a']));
      const { patchRow } = result.current;
      rerender({ when: 'past' });
      act(() => patchRow('a', { attending_count: 2 }));
      await act(async () => past.resolve(page(['a', 'b'])));
      expect(result.current.rows[0].attending_count).toBe(2);
      act(() => patchRow('b', { attending_count: 3 }));
      expect(result.current.rows[1].attending_count).toBe(3);
    });

    it('a held patchRow leaves another viewer’s rows alone', async () => {
      const theirs = pending();
      list.mockResolvedValueOnce(page(['a', 'b'])).mockReturnValueOnce(theirs.promise);
      const { result, rerender } = renderList();
      await waitFor(() => expect(uuids(result)).toEqual(['a', 'b']));
      const { patchRow } = result.current;
      auth.user = { id: 8 };
      rerender({ when: 'upcoming' });
      act(() => patchRow('a', { my_reply: 'attending' }));
      await act(async () => theirs.resolve(page(['a', 'b'])));
      act(() => patchRow('b', { my_reply: 'attending' }));
      expect(result.current.rows).toEqual([row('a'), row('b')]);
    });

    it('keeps a patch made to a row that Show more is bringing', async () => {
      const more = pending();
      list.mockResolvedValueOnce(page(['a'], 'next')).mockReturnValueOnce(more.promise);
      const { result } = renderList();
      await waitFor(() => expect(uuids(result)).toEqual(['a']));
      act(() => void result.current.loadMore());
      act(() => result.current.patchRow('b', { attending_count: 2 }));
      await act(async () => more.resolve(page(['b'])));
      expect(result.current.rows[1].attending_count).toBe(2);
    });

    it('names the first row Show more added, and nothing after a failure or a reload', async () => {
      list
        .mockResolvedValueOnce(page(['a'], 'next-1'))
        .mockResolvedValueOnce(page(['a', 'b', 'c'], 'next-2'))
        .mockRejectedValueOnce(offline)
        .mockResolvedValueOnce(page(['a', 'b'], 'next-1'));
      const { result } = renderList();
      await waitFor(() => expect(uuids(result)).toEqual(['a']));
      expect(result.current.firstAdded).toBeNull();
      await act(() => result.current.loadMore());
      expect(result.current.firstAdded).toBe('b');
      await act(() => result.current.loadMore());
      expect(result.current.error).toBe(offline);
      await act(() => result.current.reload());
      expect(result.current.firstAdded).toBeNull();
    });

    it('a loadMore held from before a reload does not use its old cursor', async () => {
      list
        .mockResolvedValueOnce(page(['a', 'b'], 'old-next'))
        .mockResolvedValueOnce(page(['new', 'a'], 'new-next'))
        .mockResolvedValueOnce(page(['c', 'd']));
      const { result } = renderList();
      await waitFor(() => expect(uuids(result)).toEqual(['a', 'b']));
      const held = result.current.loadMore;
      await act(() => result.current.reload());
      await act(async () => void (await held()));
      expect(list).toHaveBeenCalledTimes(2);
      expect(uuids(result)).toEqual(['new', 'a']);
    });

    it('does not page while a reload is in flight', async () => {
      const refresh = pending();
      list
        .mockResolvedValueOnce(page(['a', 'b'], 'old-next'))
        .mockReturnValueOnce(refresh.promise)
        .mockResolvedValueOnce(page(['b', 'c']));
      const { result } = renderList();
      await waitFor(() => expect(uuids(result)).toEqual(['a', 'b']));
      act(() => void result.current.reload());
      await act(async () => void (await result.current.loadMore()));
      expect(list).toHaveBeenCalledTimes(2);

      await act(async () => refresh.resolve(page(['new', 'a'], 'new-next')));
      await act(async () => void (await result.current.loadMore()));
      expect(list).toHaveBeenLastCalledWith({ when: 'upcoming' }, 'new-next');
      expect(uuids(result)).toEqual(['new', 'a', 'b', 'c']);
    });

    it.each(['the page', 'the reload'])(
      'a reload started during Show more wins when %s answers first',
      async (first) => {
        const more = pending();
        const refresh = pending();
        list
          .mockResolvedValueOnce(page(['a', 'b'], 'old-next'))
          .mockReturnValueOnce(more.promise)
          .mockReturnValueOnce(refresh.promise);
        const { result } = renderList();
        await waitFor(() => expect(uuids(result)).toEqual(['a', 'b']));
        act(() => void result.current.loadMore());
        act(() => void result.current.reload());

        const answers = [
          () => more.resolve(page(['c', 'd'])),
          () => refresh.resolve(page(['new', 'a'], 'new-next')),
        ];
        if (first === 'the reload') answers.reverse();
        await act(async () => answers[0]());
        // A page on the old cursor is never shown, not even until the reload lands.
        expect(uuids(result)).not.toContain('c');
        await act(async () => answers[1]());
        expect(uuids(result)).toEqual(['new', 'a']);
        expect(result.current.hasMore).toBe(true);
        expect(result.current.loadingMore).toBe(false);
      }
    );

    it('keeps a patch made while a reload is in flight', async () => {
      const refresh = pending();
      list
        .mockResolvedValueOnce(page(['a', 'b']))
        .mockReturnValueOnce(refresh.promise)
        .mockResolvedValueOnce(page(['a', 'b']));
      const { result } = renderList();
      await waitFor(() => expect(result.current.rows).toHaveLength(2));
      act(() => void result.current.reload());
      act(() => result.current.patchRow('a', { attending_count: 2 }));
      act(() => result.current.patchRow('a', { my_reply: 'attending' }));
      await act(async () => refresh.resolve(page(['a', 'b'])));
      expect(result.current.rows[0]).toMatchObject({ attending_count: 2, my_reply: 'attending' });

      // A reload asked for after the patch has the last word.
      await act(() => result.current.reload());
      expect(result.current.rows[0].attending_count).toBe(1);
    });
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
    expect(result.current).toMatchObject({ options: null, loading: true });
    await waitFor(() => expect(result.current.options?.can_create).toBe(false));
  });

  it('goes without options when they fail to load', async () => {
    vi.mocked(eventsService.options).mockRejectedValueOnce(offline);
    const { result } = renderHook(() => useEventOptions());
    await waitFor(() => expect(result.current.loading).toBe(false));
    expect(result.current.options).toBeNull();
    vi.mocked(eventsService.options).mockResolvedValueOnce({ can_create: true } as EventOptions);
    await act(() => result.current.reload());
    expect(result.current.options?.can_create).toBe(true);
  });
});

describe('useEvent', () => {
  const get = vi.mocked(eventsService.get);
  const date = (uuid: string, day = 1) =>
    ({ uuid, starts_at: `2027-01-${10 + day}T15:00:00Z` }) as EventDateRow;
  const detail = (slug: string, over: Partial<EventDetail> = {}) =>
    ({
      slug,
      title: slug,
      upcoming_dates: [],
      upcoming_dates_count: 0,
      ...over,
    }) as unknown as EventDetail;
  const renderEvent = (slug = 'a') =>
    renderHook((s: string) => useEvent(s), { initialProps: slug });

  it('waits for the sign-in check, and loads again when the member changes', async () => {
    auth.isLoading = true;
    get.mockResolvedValueOnce(detail('a', { can_edit: true }));
    const { result, rerender } = renderEvent();
    expect(get).not.toHaveBeenCalled();
    expect(result.current.loading).toBe(true);

    auth.isLoading = false;
    auth.user = { id: 7 };
    rerender('a');
    await waitFor(() => expect(result.current.event?.can_edit).toBe(true));

    get.mockResolvedValueOnce(detail('a', { can_edit: false }));
    auth.user = null;
    rerender('a');
    expect(result.current.event).toBeNull();
    await waitFor(() => expect(result.current.event?.can_edit).toBe(false));
  });

  it('never shows the last slug’s event, nor takes its late answer', async () => {
    const slow = pending<EventDetail>();
    get.mockReturnValueOnce(slow.promise).mockResolvedValueOnce(detail('b'));
    const { result, rerender } = renderEvent();
    rerender('b');
    expect(result.current.event).toBeNull();
    await waitFor(() => expect(result.current.event?.slug).toBe('b'));
    await act(async () => slow.resolve(detail('a')));
    expect(result.current.event?.slug).toBe('b');
  });

  it('tells an event that is gone from one that failed to load', async () => {
    get.mockRejectedValueOnce(offline).mockRejectedValueOnce(new EventGone());
    const { result } = renderEvent();
    await waitFor(() => expect(result.current.error).toBe(offline));
    expect(result.current.gone).toBe(false);
    await act(() => result.current.reload());
    expect(result.current).toMatchObject({ gone: true, error: null, event: null });
  });

  it('keeps the event when a reload fails', async () => {
    get.mockResolvedValueOnce(detail('a')).mockRejectedValueOnce(offline);
    const { result } = renderEvent();
    await waitFor(() => expect(result.current.event).not.toBeNull());
    await act(() => result.current.reload());
    expect(result.current.event?.slug).toBe('a');
    expect(result.current.error).toBe(offline);
  });

  it('keeps a change made while a reload is in flight', async () => {
    const again = pending<EventDetail>();
    get.mockResolvedValueOnce(detail('a')).mockReturnValueOnce(again.promise);
    const { result } = renderEvent();
    await waitFor(() => expect(result.current.event).not.toBeNull());
    act(() => void result.current.reload());
    act(() => result.current.setEvent((e) => ({ ...e, has_reported: true })));
    expect(result.current.event?.has_reported).toBe(true);
    await act(async () => again.resolve(detail('a', { title: 'new', has_reported: false })));
    expect(result.current.event).toMatchObject({ title: 'new', has_reported: true });
  });

  it('drops a change meant for another event', async () => {
    get.mockResolvedValueOnce(detail('a')).mockResolvedValueOnce(detail('b'));
    const { result, rerender } = renderEvent();
    await waitFor(() => expect(result.current.event).not.toBeNull());
    const held = result.current.setEvent;
    rerender('b');
    await waitFor(() => expect(result.current.event?.slug).toBe('b'));
    act(() => held((e) => ({ ...e, title: 'wrong' })));
    expect(result.current.event?.title).toBe('b');
  });

  it('keeps the dates loaded past the first 60 when it reloads', async () => {
    const first = { upcoming_dates: [date('one', 1)], upcoming_dates_count: 2 };
    get.mockResolvedValue(detail('a', first));
    const { result } = renderEvent();
    await waitFor(() => expect(result.current.event).not.toBeNull());
    const uuidsNow = () => result.current.event?.upcoming_dates.map((d) => d.uuid);
    act(() =>
      result.current.setEvent((e) => ({
        ...e,
        upcoming_dates: [...e.upcoming_dates, date('two', 2)],
      }))
    );
    await act(() => result.current.reload());
    expect(uuidsNow()).toEqual(['one', 'two']);

    // Everything fits in the first page now, so a date it lacks is no longer there.
    get.mockResolvedValue(detail('a', { ...first, upcoming_dates_count: 1 }));
    await act(() => result.current.reload());
    expect(uuidsNow()).toEqual(['one']);
  });

  describe('with a date in the URL', () => {
    const renderDate = (first: string | null) =>
      renderHook((d: string | null) => useEvent('a', d), { initialProps: first });
    const listing = (...rows: EventDateRow[]) =>
      detail('a', { upcoming_dates: rows, upcoming_dates_count: rows.length, past_dates: [] });

    it('asks for it, and only once when the API does not know it', async () => {
      get.mockResolvedValue(listing(date('one')));
      const { result, rerender } = renderDate('nope');
      await waitFor(() => expect(result.current.event).not.toBeNull());
      rerender('nope');
      expect(get.mock.calls).toEqual([['a', 'nope']]);
    });

    it('asks for nothing when the date chosen is listed', async () => {
      get.mockResolvedValue(listing(date('one'), date('two', 2)));
      const { result, rerender } = renderDate(null);
      await waitFor(() => expect(result.current.event).not.toBeNull());
      rerender('two');
      rerender(null);
      expect(result.current.event).not.toBeNull();
      expect(get).toHaveBeenCalledTimes(1);
    });

    it('loads once more for a later date it lacks, showing no other meanwhile', async () => {
      const again = pending<EventDetail>();
      get.mockResolvedValueOnce(listing(date('one'))).mockReturnValueOnce(again.promise);
      const { result, rerender } = renderDate(null);
      await waitFor(() => expect(result.current.event).not.toBeNull());
      rerender('far');
      expect(result.current).toMatchObject({ event: null, loading: true, error: null });
      expect(get).toHaveBeenLastCalledWith('a', 'far');
      // Not known to the API either: the event comes back, with no third request.
      await act(async () => again.resolve(listing(date('one'))));
      expect(result.current).toMatchObject({ event: { slug: 'a' }, loading: false });
      expect(get).toHaveBeenCalledTimes(2);
    });

    it('loads again when the date changed during the first load', async () => {
      const first = pending<EventDetail>();
      get
        .mockReturnValueOnce(first.promise)
        .mockResolvedValueOnce(listing(date('one'), date('far', 9)));
      const { result, rerender } = renderDate(null);
      rerender('far');
      await act(async () => first.resolve(listing(date('one'))));
      await waitFor(() => expect(result.current.event?.upcoming_dates).toHaveLength(2));
      expect(get.mock.calls).toEqual([
        ['a', null],
        ['a', 'far'],
      ]);
    });

    it('reports a failed look for a date, and tries again on request only', async () => {
      get.mockResolvedValueOnce(listing(date('one'))).mockRejectedValueOnce(offline);
      const { result, rerender } = renderDate(null);
      await waitFor(() => expect(result.current.event).not.toBeNull());
      rerender('far');
      await waitFor(() => expect(result.current.error).toBe(offline));
      expect(result.current).toMatchObject({ event: null, loading: false });
      expect(get).toHaveBeenCalledTimes(2);

      get.mockResolvedValueOnce(listing(date('one'), date('far', 9)));
      await act(() => result.current.reload());
      expect(result.current.event?.upcoming_dates).toHaveLength(2);
      expect(result.current.error).toBeNull();
    });

    it('is loading, not failed, on coming back to a date that failed before', async () => {
      const again = pending<EventDetail>();
      get.mockResolvedValueOnce(listing(date('one'))).mockRejectedValueOnce(offline);
      const { result, rerender } = renderDate('one');
      await waitFor(() => expect(result.current.event).not.toBeNull());
      rerender('far');
      await waitFor(() => expect(result.current.error).toBe(offline));
      rerender('one');
      expect(result.current.event).not.toBeNull();

      get.mockReturnValueOnce(again.promise);
      rerender('far');
      expect(result.current).toMatchObject({ event: null, loading: true, error: null });
      await act(async () => again.resolve(listing(date('one'), date('far', 9))));
      expect(result.current.event?.upcoming_dates).toHaveLength(2);
      expect(get).toHaveBeenCalledTimes(3);
    });

    it('keeps the event when a reload fails, even on a date the API does not know', async () => {
      get.mockResolvedValueOnce(listing(date('one'))).mockRejectedValueOnce(offline);
      const { result } = renderDate('nope');
      await waitFor(() => expect(result.current.event).not.toBeNull());
      await act(() => result.current.reload());
      expect(result.current.event?.slug).toBe('a');
    });
  });

  it('keeps loaded dates between the first 60 and a far one it asked for', async () => {
    const day = (i: number) =>
      ({
        uuid: `d${i}`,
        starts_at: new Date(Date.UTC(2027, 0, i)).toISOString(),
      }) as EventDateRow;
    const days = (from: number, to: number) =>
      Array.from({ length: to - from + 1 }, (_, i) => day(from + i));
    const answer = detail('a', {
      upcoming_dates: [...days(1, 60), day(90)],
      upcoming_dates_count: 100,
      past_dates: [],
    });
    get.mockResolvedValue(answer);
    const { result } = renderHook(() => useEvent('a', 'd90'));
    await waitFor(() => expect(result.current.event).not.toBeNull());
    act(() => result.current.setEvent((e) => ({ ...e, upcoming_dates: days(1, 100) })));
    await act(() => result.current.reload());
    expect(result.current.event?.upcoming_dates.map((d) => d.uuid)).toEqual(
      days(1, 100).map((d) => d.uuid)
    );
  });
});

describe('useAttendees', () => {
  const attendees = vi.mocked(eventsService.attendees);
  const people = (...names: string[]): MemberCard[] =>
    names.map((username) => ({ username, display_name: 'Real Name', avatar_url: null }));
  const renderPeople = (date: string | null) =>
    renderHook((p: { date: string | null; mine: boolean }) => useAttendees('a', p.date, p.mine), {
      initialProps: { date, mine: false },
    });
  const names = (result: { current: ReturnType<typeof useAttendees> }) =>
    result.current.people?.map((p) => p.username);

  it('asks for nothing without a date', () => {
    const { result } = renderPeople(null);
    expect(attendees).not.toHaveBeenCalled();
    expect(result.current.people).toBeNull();
  });

  it('drops the last date’s names, and its late answer', async () => {
    const slow = pending<EventPage<MemberCard>>();
    attendees
      .mockReturnValueOnce(slow.promise)
      .mockResolvedValueOnce({ results: people('fern'), next: null });
    const { result, rerender } = renderPeople('d1');
    rerender({ date: 'd2', mine: false });
    await waitFor(() => expect(names(result)).toEqual(['fern']));
    await act(async () => slow.resolve({ results: people('moss'), next: null }));
    expect(names(result)).toEqual(['fern']);
  });

  it('loads again after the viewer’s own reply, keeping the names meanwhile', async () => {
    const again = pending<EventPage<MemberCard>>();
    attendees
      .mockResolvedValueOnce({ results: people('fern'), next: null })
      .mockReturnValueOnce(again.promise);
    const { result, rerender } = renderPeople('d1');
    await waitFor(() => expect(names(result)).toEqual(['fern']));
    rerender({ date: 'd1', mine: true });
    expect(names(result)).toEqual(['fern']);
    await act(async () => again.resolve({ results: people('fern', 'me'), next: null }));
    expect(names(result)).toEqual(['fern', 'me']);
  });

  it('adds the next page once', async () => {
    attendees
      .mockResolvedValueOnce({ results: people('fern'), next: 'next-url' })
      .mockResolvedValueOnce({ results: people('moss'), next: null });
    const { result } = renderPeople('d1');
    await waitFor(() => expect(result.current.hasMore).toBe(true));
    await act(async () => {
      void result.current.loadMore();
      void result.current.loadMore();
    });
    expect(attendees).toHaveBeenCalledTimes(2);
    expect(attendees).toHaveBeenLastCalledWith('a', 'd1', 'next-url');
    expect(names(result)).toEqual(['fern', 'moss']);
    expect(result.current.hasMore).toBe(false);
  });

  it('reports a failure, and tries again', async () => {
    attendees
      .mockRejectedValueOnce(offline)
      .mockResolvedValueOnce({ results: people('fern'), next: null });
    const { result } = renderPeople('d1');
    await waitFor(() => expect(result.current.error).toBe(offline));
    await act(async () => result.current.retry());
    await waitFor(() => expect(names(result)).toEqual(['fern']));
    expect(result.current.error).toBeNull();
  });

  it('tells a failed next page from a failed refresh', async () => {
    attendees
      .mockResolvedValueOnce({ results: people('fern'), next: 'next-url' })
      .mockRejectedValueOnce(offline)
      .mockRejectedValueOnce(offline);
    const { result, rerender } = renderPeople('d1');
    await waitFor(() => expect(result.current.hasMore).toBe(true));
    await act(() => result.current.loadMore());
    expect(result.current).toMatchObject({ error: offline, moreFailed: true });
    rerender({ date: 'd1', mine: true });
    await waitFor(() =>
      expect(result.current).toMatchObject({ error: offline, moreFailed: false, retrying: false })
    );
    expect(names(result)).toEqual(['fern']);
  });

  describe('the next page, with a reply just sent', () => {
    /** Two pages loaded, and the first asked for again. */
    const replied = async () => {
      const first = pending<EventPage<MemberCard>>();
      attendees
        .mockResolvedValueOnce({ results: people('a1', 'a2'), next: 'page-2' })
        .mockResolvedValueOnce({ results: people('b1'), next: 'page-3' })
        .mockReturnValueOnce(first.promise);
      const { result, rerender } = renderPeople('d1');
      await waitFor(() => expect(result.current.hasMore).toBe(true));
      await act(() => result.current.loadMore());
      rerender({ date: 'd1', mine: true });
      expect(attendees).toHaveBeenCalledTimes(3);
      return { result, rerender, first };
    };

    it('waits for the new first page, and follows it', async () => {
      const { result, first } = await replied();
      const more = pending<EventPage<MemberCard>>();
      attendees.mockReturnValueOnce(more.promise);
      act(() => {
        void result.current.loadMore();
        void result.current.loadMore();
      });
      expect(result.current.loadingMore).toBe(true);
      expect(attendees).toHaveBeenCalledTimes(3);

      await act(async () => first.resolve({ results: people('me', 'a1'), next: 'new-2' }));
      expect(names(result)).toEqual(['me', 'a1']);
      expect(result.current.loadingMore).toBe(true);
      expect(attendees).toHaveBeenCalledTimes(4);
      expect(attendees).toHaveBeenLastCalledWith('a', 'd1', 'new-2');

      await act(async () => more.resolve({ results: people('a2', 'b1'), next: null }));
      expect(names(result)).toEqual(['me', 'a1', 'a2', 'b1']);
      expect(result.current).toMatchObject({ loadingMore: false, hasMore: false });
    });

    it('is asked for no more when the new first page is the last', async () => {
      const { result, first } = await replied();
      act(() => void result.current.loadMore());
      await act(async () => first.resolve({ results: people('me'), next: null }));
      expect(names(result)).toEqual(['me']);
      expect(result.current).toMatchObject({ loadingMore: false, hasMore: false });
      expect(attendees).toHaveBeenCalledTimes(3);
    });

    it('keeps the names, and its place in them, when the first page fails', async () => {
      const { result, first } = await replied();
      act(() => void result.current.loadMore());
      await act(async () => first.reject(offline));
      expect(names(result)).toEqual(['a1', 'a2', 'b1']);
      expect(result.current).toMatchObject({
        error: offline,
        moreFailed: false,
        loadingMore: false,
      });
      expect(attendees).toHaveBeenCalledTimes(3);
      attendees.mockResolvedValueOnce({ results: people('c1'), next: null });
      await act(() => result.current.loadMore());
      expect(attendees).toHaveBeenLastCalledWith('a', 'd1', 'page-3');
      expect(names(result)).toEqual(['a1', 'a2', 'b1', 'c1']);
    });

    it('is dropped for a second reply, and can be asked for after it', async () => {
      const { result, rerender, first } = await replied();
      act(() => void result.current.loadMore());
      const second = pending<EventPage<MemberCard>>();
      attendees.mockReturnValueOnce(second.promise);
      rerender({ date: 'd1', mine: false });
      await act(async () => first.resolve({ results: people('me', 'a1'), next: 'stale' }));
      await act(async () => second.resolve({ results: people('a1'), next: 'new-2' }));
      expect(names(result)).toEqual(['a1']);
      expect(attendees).toHaveBeenCalledTimes(4);
      expect(result.current.loadingMore).toBe(false);
      attendees.mockResolvedValueOnce({ results: people('a2'), next: null });
      await act(() => result.current.loadMore());
      expect(names(result)).toEqual(['a1', 'a2']);
    });

    it.each(['before', 'after'])(
      'drops a page asked for before the reply that lands %s the first',
      async (order) => {
        const more = pending<EventPage<MemberCard>>();
        const first = pending<EventPage<MemberCard>>();
        attendees
          .mockResolvedValueOnce({ results: people('a1', 'a2'), next: 'page-2' })
          .mockReturnValueOnce(more.promise)
          .mockReturnValueOnce(first.promise);
        const { result, rerender } = renderPeople('d1');
        await waitFor(() => expect(result.current.hasMore).toBe(true));
        act(() => void result.current.loadMore());
        rerender({ date: 'd1', mine: true });
        const lands = [
          () => more.resolve({ results: people('b1'), next: 'page-3' }),
          () => first.resolve({ results: people('me', 'a1'), next: 'new-2' }),
        ];
        if (order === 'after') lands.reverse();
        for (const land of lands) await act(async () => land());
        expect(names(result)).toEqual(['me', 'a1']);
        expect(result.current).toMatchObject({ loadingMore: false, hasMore: true });
      }
    );
  });
});

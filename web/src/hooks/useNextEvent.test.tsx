import { act, renderHook, waitFor } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { useNextEvent } from './useNextEvent';
import { eventsService } from '../services/eventsService';
import { createEventDate, createThreadEvent } from '../tests/eventUtils';

vi.mock('../services/eventsService', () => ({ eventsService: { list: vi.fn() } }));
const list = vi.mocked(eventsService.list);
const row = (uuid: string) => ({
  ...createEventDate('2026-12-26', { uuid }),
  event: createThreadEvent(),
});

describe('useNextEvent', () => {
  beforeEach(() => {
    list.mockReset().mockResolvedValue({ results: [row('first'), row('second')], next: null });
  });

  it('gives the first row, loading until then', async () => {
    const { result } = renderHook(() => useNextEvent(true));
    expect(result.current).toEqual({ next: null, loading: true });
    await waitFor(() => expect(result.current.loading).toBe(false));
    expect(result.current.next?.uuid).toBe('first');
  });

  it('asks for nothing while it is not wanted', () => {
    const { result } = renderHook(() => useNextEvent(false));
    expect(result.current).toEqual({ next: null, loading: false });
    expect(list).not.toHaveBeenCalled();
  });

  it.each([
    ['there is none', () => list.mockResolvedValue({ results: [], next: null })],
    ['it fails', () => list.mockRejectedValue(new Error('offline'))],
  ])('gives none when %s', async (_name, prepare) => {
    prepare();
    const { result } = renderHook(() => useNextEvent(true));
    await waitFor(() => expect(result.current.loading).toBe(false));
    expect(result.current.next).toBeNull();
  });

  it('is loading again as soon as it is wanted again, without the old one', async () => {
    const { result, rerender } = renderHook(({ wanted }) => useNextEvent(wanted), {
      initialProps: { wanted: true },
    });
    await waitFor(() => expect(result.current.next?.uuid).toBe('first'));
    rerender({ wanted: false });
    expect(result.current).toEqual({ next: null, loading: false });
    list.mockReturnValue(new Promise(() => {}));
    rerender({ wanted: true });
    expect(result.current).toEqual({ next: null, loading: true });
  });

  describe('once everything else is ready', () => {
    beforeEach(() => void vi.useFakeTimers());
    afterEach(() => void vi.useRealTimers());
    const pass = (ms: number) => act(() => vi.advanceTimersByTimeAsync(ms));
    const start = () => {
      let answer!: () => void;
      list.mockReturnValue(
        new Promise((resolve) => {
          answer = () => resolve({ results: [row('late')], next: null });
        })
      );
      const hook = renderHook(({ ready }) => useNextEvent(true, ready), {
        initialProps: { ready: false },
      });
      return { ...hook, answer: () => act(async () => answer()) };
    };

    it('waits a second more, and then ignores the answer', async () => {
      const { result, rerender, answer } = start();
      await pass(10_000);
      expect(result.current.loading).toBe(true);
      rerender({ ready: true });
      await pass(999);
      expect(result.current.loading).toBe(true);
      await pass(1);
      expect(result.current).toEqual({ next: null, loading: false });
      await answer();
      expect(result.current).toEqual({ next: null, loading: false });
    });

    it('keeps an answer that came in time', async () => {
      const { result, rerender, answer } = start();
      rerender({ ready: true });
      await pass(500);
      await answer();
      await pass(5000);
      expect(result.current.next?.uuid).toBe('late');
    });
  });
});

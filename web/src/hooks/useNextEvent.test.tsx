import { renderHook, waitFor } from '@testing-library/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';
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
});

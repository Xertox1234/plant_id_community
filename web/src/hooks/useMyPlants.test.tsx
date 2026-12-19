import { describe, it, expect, vi, beforeEach } from 'vitest';
import { act, renderHook, waitFor } from '@testing-library/react';
import { useMyPlantsList, usePlantDetail } from './useMyPlants';
import { MyPlantGone, myPlantsService } from '../services/myPlantsService';
import type { MyPlantDetail, MyPlantList } from '../types/myPlants';

// Records every state-setter call, so "no state update after unmount" is observable:
// React 18+ no longer warns about it, and a hook's result is frozen once unmounted.
const setterCalls = vi.hoisted(() => ({ count: 0 }));
vi.mock('react', async (orig) => {
  const actual = await orig<typeof import('react')>();
  return {
    ...actual,
    useState: ((initial: unknown) => {
      const [value, set] = actual.useState(initial);
      const counted = (...args: unknown[]) => {
        setterCalls.count += 1;
        return (set as (...a: unknown[]) => void)(...args);
      };
      return [value, counted];
    }) as typeof actual.useState,
  };
});

vi.mock('../services/myPlantsService', async (orig) => {
  const actual = await orig<typeof import('../services/myPlantsService')>();
  return { ...actual, myPlantsService: { list: vi.fn(), get: vi.fn() } };
});

const list = { due_today: [], done_recent: [], results: [] } as MyPlantList;
const detail = { uuid: 'u1' } as MyPlantDetail;

describe('useMyPlants hooks', () => {
  beforeEach(() => {
    vi.mocked(myPlantsService.list).mockReset();
    vi.mocked(myPlantsService.get).mockReset();
  });

  it('usePlantDetail sets gone on MyPlantGone', async () => {
    vi.mocked(myPlantsService.get).mockRejectedValue(new MyPlantGone());
    const { result } = renderHook(() => usePlantDetail('u1'));
    await waitFor(() => expect(result.current.gone).toBe(true));
    expect(result.current.loading).toBe(false);
    expect(result.current.data).toBeNull();
  });

  it('reload refetches, and focus does too', async () => {
    vi.mocked(myPlantsService.list).mockResolvedValue(list);
    const { result } = renderHook(() => useMyPlantsList());
    await waitFor(() => expect(result.current.data).toBe(list));
    expect(myPlantsService.list).toHaveBeenCalledTimes(1);
    await act(async () => {
      await result.current.reload();
    });
    expect(myPlantsService.list).toHaveBeenCalledTimes(2);
    await act(async () => {
      window.dispatchEvent(new Event('focus'));
    });
    await waitFor(() => expect(myPlantsService.list).toHaveBeenCalledTimes(3));
  });

  it('usePlantDetail loads and reloads', async () => {
    vi.mocked(myPlantsService.get).mockResolvedValue(detail);
    const { result } = renderHook(() => usePlantDetail('u1'));
    await waitFor(() => expect(result.current.data).toBe(detail));
    await act(async () => {
      await result.current.reload();
    });
    expect(myPlantsService.get).toHaveBeenCalledTimes(2);
    expect(result.current.gone).toBe(false);
  });

  it('no state update after unmount', async () => {
    let resolve!: (v: MyPlantList) => void;
    vi.mocked(myPlantsService.list).mockReturnValue(
      new Promise<MyPlantList>((r) => {
        resolve = r;
      })
    );
    const { unmount } = renderHook(() => useMyPlantsList());
    unmount();
    const before = setterCalls.count;
    await act(async () => {
      resolve(list);
    });
    expect(setterCalls.count).toBe(before);
  });

  it('a changed uuid clears the old plant at once and loads the new one', async () => {
    let resolveB!: (v: MyPlantDetail) => void;
    const b = { uuid: 'b' } as MyPlantDetail;
    vi.mocked(myPlantsService.get).mockImplementation((id) =>
      id === 'a'
        ? Promise.reject(new MyPlantGone())
        : new Promise<MyPlantDetail>((r) => {
            resolveB = r;
          })
    );
    const { result, rerender } = renderHook(({ id }) => usePlantDetail(id), {
      initialProps: { id: 'a' },
    });
    await waitFor(() => expect(result.current.gone).toBe(true));
    rerender({ id: 'b' });
    expect(result.current.loading).toBe(true);
    expect(result.current.gone).toBe(false);
    expect(result.current.data).toBeNull();
    await act(async () => {
      resolveB(b);
    });
    expect(result.current.data).toBe(b);
    expect(result.current.loading).toBe(false);
  });
});

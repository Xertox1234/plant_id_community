import { describe, it, expect, vi, beforeEach } from 'vitest';
import { act, renderHook, waitFor } from '@testing-library/react';
import { useMyPlantsList, usePlantDetail } from './useMyPlants';
import { MyPlantGone, myPlantsService } from '../services/myPlantsService';
import type { MyPlantDetail, MyPlantList } from '../types/myPlants';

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
    const errorSpy = vi.spyOn(console, 'error').mockImplementation(() => {});
    const { result, unmount } = renderHook(() => useMyPlantsList());
    unmount();
    await act(async () => {
      resolve(list);
    });
    expect(result.current.data).toBeNull();
    expect(errorSpy).not.toHaveBeenCalled();
    errorSpy.mockRestore();
  });
});

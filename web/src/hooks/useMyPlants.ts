/**
 * Data hooks for My Plants. Each loads on mount, re-loads on `reload()` and on
 * window focus (care logged on the phone shows up when the tab regains
 * focus), and never sets state after unmount.
 */
import { useCallback, useEffect, useRef, useState } from 'react';
import { MyPlantGone, myPlantsService } from '../services/myPlantsService';
import type { MyPlantDetail, MyPlantList } from '../types/myPlants';

interface Loaded<T> {
  data: T | null;
  gone: boolean;
  error: Error | null;
  loading: boolean;
  reload: () => Promise<void>;
}

/**
 * Shared loader. A request counter drops a response that a newer request (or
 * an unmount, which bumps it) has overtaken, so nothing stale or late lands.
 */
function useLoader<T>(fetcher: () => Promise<T>): Loaded<T> {
  const [data, setData] = useState<T | null>(null);
  const [gone, setGone] = useState(false);
  const [error, setError] = useState<Error | null>(null);
  const [loading, setLoading] = useState(true);
  const latestRef = useRef(0);

  const reload = useCallback(async () => {
    const id = ++latestRef.current;
    try {
      const next = await fetcher();
      if (id !== latestRef.current) return;
      setData(next);
      setGone(false);
      setError(null);
    } catch (e) {
      if (id !== latestRef.current) return;
      if (e instanceof MyPlantGone) {
        setGone(true);
        setData(null);
      } else {
        setError(e instanceof Error ? e : new Error('Something went wrong.'));
      }
    } finally {
      if (id === latestRef.current) setLoading(false);
    }
  }, [fetcher]);

  useEffect(() => {
    void reload();
    const onFocus = () => void reload();
    window.addEventListener('focus', onFocus);
    return () => {
      window.removeEventListener('focus', onFocus);
      latestRef.current += 1; // unmount (or a new fetcher): ignore anything in flight
    };
  }, [reload]);

  return { data, gone, error, loading, reload };
}

const fetchList = () => myPlantsService.list();

export function useMyPlantsList() {
  const { data, error, loading, reload } = useLoader<MyPlantList>(fetchList);
  return { data, error, loading, reload };
}

export function usePlantDetail(uuid: string) {
  const fetcher = useCallback(() => myPlantsService.get(uuid), [uuid]);
  return useLoader<MyPlantDetail>(fetcher);
}

/**
 * Data hooks for My Plants. Each loads on mount, re-loads on `reload()`, on
 * window focus (care logged on the phone shows up when the tab regains
 * focus) and when a held care log settles (`careLogQueue`: the log may land
 * after the page that held it has gone), and never sets state after unmount.
 */
import { useCallback, useEffect, useRef, useState } from 'react';
import { MyPlantGone, myPlantsService } from '../services/myPlantsService';
import { careLogQueue, type CareLogEvent } from '../services/careLogQueue';
import type { MyPlantDetail, MyPlantList } from '../types/myPlants';

interface Loaded<T> {
  data: T | null;
  gone: boolean;
  error: Error | null;
  loading: boolean;
  reload: () => Promise<void>;
}

interface Settled<T> {
  /** The fetcher this result belongs to: a result for another one is not shown. */
  fetcher: () => Promise<T>;
  data: T | null;
  gone: boolean;
  error: Error | null;
}

/**
 * Shared loader. A request counter drops a response that a newer request (or
 * an unmount, which bumps it) has overtaken, so nothing stale or late lands.
 * The result is stamped with its fetcher, so when the fetcher changes (a new
 * plant uuid) the old plant's data, `gone` and error vanish at once and
 * `loading` is true until the new one settles.
 */
function useLoader<T>(
  fetcher: () => Promise<T>,
  /** Which settled care logs call for a reload. */
  reloadsOn: (event: CareLogEvent) => boolean
): Loaded<T> {
  const [settled, setSettled] = useState<Settled<T> | null>(null);
  const latestRef = useRef(0);

  const reload = useCallback(async () => {
    const id = ++latestRef.current;
    let next: (prev: Settled<T> | null) => Settled<T>;
    try {
      const data = await fetcher();
      next = () => ({ fetcher, data, gone: false, error: null });
    } catch (e) {
      if (e instanceof MyPlantGone) {
        next = () => ({ fetcher, data: null, gone: true, error: null });
      } else {
        const error = e instanceof Error ? e : new Error('Something went wrong.');
        // A failed refresh keeps what this fetcher already showed.
        next = (prev) => ({
          fetcher,
          data: prev && prev.fetcher === fetcher ? prev.data : null,
          gone: false,
          error,
        });
      }
    }
    if (id !== latestRef.current) return;
    setSettled(next);
  }, [fetcher]);

  const reloadsOnRef = useRef(reloadsOn);
  useEffect(() => {
    reloadsOnRef.current = reloadsOn;
  }, [reloadsOn]);

  useEffect(() => {
    void reload();
    const onFocus = () => void reload();
    window.addEventListener('focus', onFocus);
    const stopListening = careLogQueue.subscribe((event) => {
      if (reloadsOnRef.current(event)) void reload();
    });
    return () => {
      window.removeEventListener('focus', onFocus);
      stopListening();
      latestRef.current += 1; // unmount (or a new fetcher): ignore anything in flight
    };
  }, [reload]);

  const current = settled && settled.fetcher === fetcher ? settled : null;
  return {
    data: current?.data ?? null,
    gone: current?.gone ?? false,
    error: current?.error ?? null,
    loading: current === null,
    reload,
  };
}

const fetchList = () => myPlantsService.list();

/** A log that landed, or that failed because its plant is gone (the list drops it). */
const listReloadsOn = (event: CareLogEvent) =>
  event.type === 'sent' || (event.type === 'failed' && event.error instanceof MyPlantGone);

export function useMyPlantsList() {
  const { data, error, loading, reload } = useLoader<MyPlantList>(fetchList, listReloadsOn);
  return { data, error, loading, reload };
}

export function usePlantDetail(uuid: string) {
  const fetcher = useCallback(() => myPlantsService.get(uuid), [uuid]);
  const reloadsOn = useCallback(
    (event: CareLogEvent) => event.plantUuid === uuid && listReloadsOn(event),
    [uuid]
  );
  return useLoader<MyPlantDetail>(fetcher, reloadsOn);
}

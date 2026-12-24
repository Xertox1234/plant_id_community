/**
 * Data hooks for the events list. Both wait until the app knows who is signed
 * in, since the answers depend on it, and load again when that changes. Unlike
 * My Plants they do not reload on window focus: that would drop the pages
 * "Show more" added and move the reader.
 */
import { useCallback, useEffect, useRef, useState } from 'react';
import { useAuth } from '../contexts/AuthContext';
import { eventsService } from '../services/eventsService';
import type { DateCard, EventFilters, EventOptions } from '../types/events';

/** The member's id, null signed out, undefined while that is being checked. */
function useViewerId(): number | null | undefined {
  const { user, isLoading } = useAuth();
  return isLoading ? undefined : (user?.id ?? null);
}

const asError = (e: unknown) => (e instanceof Error ? e : new Error('Something went wrong.'));

/** `options` stays null if they fail to load: the list works without them. */
export function useEventOptions(): { options: EventOptions | null; loading: boolean } {
  const viewer = useViewerId();
  const [settled, setSettled] = useState<{
    viewer: number | null;
    options: EventOptions | null;
  } | null>(null);

  useEffect(() => {
    if (viewer === undefined) return;
    let stale = false;
    eventsService
      .options()
      .catch(() => null)
      .then((options) => {
        if (!stale) setSettled({ viewer, options });
      });
    return () => {
      stale = true;
    };
  }, [viewer]);

  const current = settled?.viewer === viewer ? settled : null;
  return { options: current?.options ?? null, loading: !current };
}

interface Loaded {
  /** The viewer and filters these rows answer: rows for others are not shown. */
  key: string;
  rows: DateCard[];
  next: string | null;
  error: Error | null;
  loadingMore: boolean;
  at: Date;
}

const NO_ROWS: DateCard[] = [];

interface Patch {
  uuid: string;
  partial: Partial<DateCard>;
}

const patched = (rows: DateCard[], { uuid, partial }: Patch) =>
  rows.map((row) => (row.uuid === uuid ? { ...row, ...partial } : row));

export function useEventList({ when, category, city, mine }: EventFilters) {
  const viewer = useViewerId();
  const key = JSON.stringify([viewer, when, category, city, mine]);
  const [loaded, setLoaded] = useState<Loaded | null>(null);
  // The same list for callbacks to read, which may be older than the last render.
  const loadedRef = useRef<Loaded | null>(null);
  const store = useCallback((list: Loaded) => {
    loadedRef.current = list;
    setLoaded(list);
  }, []);
  // Bumped by every new list and on unmount: an answer to an older one is dropped.
  const latestRef = useRef(0);
  // The first page in flight, with the patches made since it was asked for.
  const firstPageRef = useRef<{ key: string; patches: Patch[] } | null>(null);
  const loadRef = useRef<(() => Promise<void>) | null>(null);

  useEffect(() => {
    if (viewer === undefined) return;
    const load = async () => {
      const id = ++latestRef.current;
      const patches: Patch[] = [];
      firstPageRef.current = { key, patches };
      let list: Loaded;
      try {
        const { results, next } = await eventsService.list({ when, category, city, mine });
        const rows = patches.reduce(patched, results);
        list = { key, rows, next, error: null, loadingMore: false, at: new Date() };
      } catch (e) {
        // A failed refresh keeps the rows already shown.
        const prev = loadedRef.current;
        const kept = prev?.key === key ? prev : { key, rows: NO_ROWS, next: null, at: new Date() };
        list = { ...kept, error: asError(e), loadingMore: false };
      }
      if (id !== latestRef.current) return;
      firstPageRef.current = null;
      store(list);
    };
    loadRef.current = load;
    void load();
    return () => {
      latestRef.current += 1;
      firstPageRef.current = null;
      loadRef.current = null;
    };
  }, [viewer, key, when, category, city, mine, store]);

  /** Loads the filters now chosen, whichever render it was taken from. */
  const reload = useCallback(async () => {
    await loadRef.current?.();
  }, []);

  const current = loaded?.key === key ? loaded : null;
  const next = current?.next ?? null;

  const loadMore = useCallback(async () => {
    const list = loadedRef.current;
    // Only for the list whose cursor this is, and not while it is being replaced.
    if (!next || list?.key !== key || list.next !== next) return;
    if (list.loadingMore || firstPageRef.current) return;
    const id = latestRef.current;
    store({ ...list, error: null, loadingMore: true });
    let settle: (prev: Loaded) => Loaded;
    try {
      const page = await eventsService.list({ when, category, city, mine }, next);
      settle = (prev) => {
        // A date moved between the two requests can come round again.
        const have = new Set(prev.rows.map((row) => row.uuid));
        const rows = [...prev.rows, ...page.results.filter((row) => !have.has(row.uuid))];
        return { ...prev, rows, next: page.next, at: new Date() };
      };
    } catch (e) {
      settle = (prev) => ({ ...prev, error: asError(e) });
    }
    if (id !== latestRef.current || !loadedRef.current) return;
    store({ ...settle(loadedRef.current), loadingMore: false });
  }, [key, next, when, category, city, mine, store]);

  const patchRow = useCallback(
    (uuid: string, partial: Partial<DateCard>) => {
      const patch = { uuid, partial };
      if (firstPageRef.current?.key === key) firstPageRef.current.patches.push(patch);
      const list = loadedRef.current;
      if (list?.key === key) store({ ...list, rows: patched(list.rows, patch) });
    },
    [key, store]
  );

  return {
    rows: current?.rows ?? NO_ROWS,
    /** When the rows arrived: the "now" to read them by. Null until they do. */
    loadedAt: current?.at ?? null,
    loading: current === null,
    error: current?.error ?? null,
    hasMore: next !== null,
    loadingMore: current?.loadingMore ?? false,
    loadMore,
    reload,
    patchRow,
  };
}

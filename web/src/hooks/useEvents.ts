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

export function useEventList({ when, category, city, mine }: EventFilters) {
  const viewer = useViewerId();
  const key = JSON.stringify([viewer, when, category, city, mine]);
  const [loaded, setLoaded] = useState<Loaded | null>(null);
  // Bumped by every new list and on unmount: an answer to an older one is dropped.
  const latestRef = useRef(0);
  const pagingRef = useRef(false);

  const reload = useCallback(async () => {
    const id = ++latestRef.current;
    pagingRef.current = false;
    let settle: (prev: Loaded | null) => Loaded;
    try {
      const { results: rows, next } = await eventsService.list({ when, category, city, mine });
      settle = () => ({ key, rows, next, error: null, loadingMore: false, at: new Date() });
    } catch (e) {
      const error = asError(e);
      // A failed refresh keeps the rows already shown.
      settle = (prev) =>
        prev?.key === key
          ? { ...prev, error, loadingMore: false }
          : { key, rows: NO_ROWS, next: null, error, loadingMore: false, at: new Date() };
    }
    if (id === latestRef.current) setLoaded(settle);
  }, [key, when, category, city, mine]);

  useEffect(() => {
    if (viewer !== undefined) void reload();
    return () => {
      latestRef.current += 1;
    };
  }, [viewer, reload]);

  const current = loaded?.key === key ? loaded : null;
  const next = current?.next ?? null;

  const loadMore = useCallback(async () => {
    if (!next || pagingRef.current) return;
    const id = latestRef.current;
    pagingRef.current = true;
    setLoaded((prev) => prev && { ...prev, error: null, loadingMore: true });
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
    if (id !== latestRef.current) return;
    pagingRef.current = false;
    setLoaded((prev) => prev && { ...settle(prev), loadingMore: false });
  }, [next, when, category, city, mine]);

  const patchRow = useCallback((uuid: string, partial: Partial<DateCard>) => {
    setLoaded(
      (prev) =>
        prev && {
          ...prev,
          rows: prev.rows.map((row) => (row.uuid === uuid ? { ...row, ...partial } : row)),
        }
    );
  }, []);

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

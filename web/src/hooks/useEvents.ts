/**
 * Data hooks for events. The list, its options and one event all wait until the
 * app knows who is signed in, since the answers depend on it, and load again
 * when that changes. Unlike My Plants they do not reload on window focus: that
 * would drop the pages "Show more" added and move the reader.
 */
import { useCallback, useEffect, useRef, useState } from 'react';
import { useAuth } from '../contexts/AuthContext';
import { EventGone, eventsService } from '../services/eventsService';
import { findDate, withLaterDates } from '../utils/eventRows';
import type {
  DateCard,
  EventDetail,
  EventFilters,
  EventOptions,
  EventPage,
  MemberCard,
} from '../types/events';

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
  viewer: number | null;
  rows: DateCard[];
  next: string | null;
  error: Error | null;
  loadingMore: boolean;
  at: Date;
  /** The first row the last "Show more" added. */
  firstAdded: string | null;
}

const NO_ROWS: DateCard[] = [];
const EMPTY = { rows: NO_ROWS, next: null, error: null, loadingMore: false, firstAdded: null };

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
  const firstPageRef = useRef<{ viewer: number | null; patches: Patch[] } | null>(null);
  // The patches made since "Show more" was last asked for a page.
  const morePatchesRef = useRef<Patch[]>([]);
  const loadRef = useRef<(() => Promise<void>) | null>(null);

  useEffect(() => {
    if (viewer === undefined) return;
    const load = async () => {
      const id = ++latestRef.current;
      const patches: Patch[] = [];
      firstPageRef.current = { viewer, patches };
      let list: Loaded;
      try {
        const { results, next } = await eventsService.list({ when, category, city, mine });
        const rows = patches.reduce(patched, results);
        list = { ...EMPTY, key, viewer, rows, next, at: new Date() };
      } catch (e) {
        // A failed refresh keeps the rows already shown.
        const prev = loadedRef.current;
        const kept = prev?.key === key ? prev : { ...EMPTY, key, viewer, at: new Date() };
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
    const patches: Patch[] = [];
    morePatchesRef.current = patches;
    store({ ...list, error: null, loadingMore: true });
    let settle: (prev: Loaded) => Loaded;
    try {
      const page = await eventsService.list({ when, category, city, mine }, next);
      settle = (prev) => {
        // A date moved between the two requests can come round again.
        const have = new Set(prev.rows.map((row) => row.uuid));
        const added = page.results.filter((row) => !have.has(row.uuid));
        return {
          ...prev,
          rows: [...prev.rows, ...patches.reduce(patched, added)],
          next: page.next,
          at: new Date(),
          firstAdded: added[0]?.uuid ?? null,
        };
      };
    } catch (e) {
      settle = (prev) => ({ ...prev, error: asError(e) });
    }
    if (id !== latestRef.current || !loadedRef.current) return;
    store({ ...settle(loadedRef.current), loadingMore: false });
  }, [key, next, when, category, city, mine, store]);

  /** For any list of the same viewer's: a reply can land after the filters change. */
  const patchRow = useCallback(
    (uuid: string, partial: Partial<DateCard>) => {
      const patch = { uuid, partial };
      if (firstPageRef.current?.viewer === viewer) firstPageRef.current.patches.push(patch);
      const list = loadedRef.current;
      if (list?.viewer !== viewer) return;
      morePatchesRef.current.push(patch);
      store({ ...list, rows: patched(list.rows, patch) });
    },
    [viewer, store]
  );

  return {
    rows: current?.rows ?? NO_ROWS,
    /** When the rows arrived: the "now" to read them by. Null until they do. */
    loadedAt: current?.at ?? null,
    loading: current === null,
    error: current?.error ?? null,
    hasMore: next !== null,
    loadingMore: current?.loadingMore ?? false,
    firstAdded: current?.firstAdded ?? null,
    loadMore,
    reload,
    patchRow,
  };
}

/** A change to the event as it now is, not as it was when a request was sent. */
export type EventChange = (event: EventDetail) => EventDetail;

interface LoadedEvent {
  /** The viewer and slug this answers: it is not shown for another. */
  key: string;
  event: EventDetail | null;
  gone: boolean;
  error: Error | null;
  /** The visit to a date the last request was for, whatever came of it. */
  tried: number;
  /** The date the API last answered for, whether it knew it or not. */
  answered: string | null;
}

/**
 * `date` is the uuid in the URL. The event lists only some of its dates, so it
 * loads again for one that is missing, and is not shown, on another day, until
 * the API has answered. A date the API does not know either is then ignored.
 */
export function useEvent(slug: string, date: string | null = null) {
  const viewer = useViewerId();
  const key = JSON.stringify([viewer, slug]);
  const [loaded, setLoaded] = useState<LoadedEvent | null>(null);
  // As in useEventList: a copy to read, a request count, and the changes made
  // while a load is in flight.
  const loadedRef = useRef<LoadedEvent | null>(null);
  const store = useCallback((next: LoadedEvent) => {
    loadedRef.current = next;
    setLoaded(next);
  }, []);
  const latestRef = useRef(0);
  const inFlightRef = useRef<{ key: string; changes: EventChange[] } | null>(null);
  const loadRef = useRef<(() => Promise<void>) | null>(null);
  // Counted, so that coming back to a date that failed to load looks for it afresh.
  const [visit, setVisit] = useState({ date, id: 0 });
  if (visit.date !== date) setVisit({ date, id: visit.id + 1 });
  const visitRef = useRef(visit);
  useEffect(() => {
    visitRef.current = visit;
  }, [visit]);

  useEffect(() => {
    if (viewer === undefined) return;
    const load = async () => {
      const id = ++latestRef.current;
      const { date: asked, id: tried } = visitRef.current;
      const changes: EventChange[] = [];
      inFlightRef.current = { key, changes };
      const shown = () => (loadedRef.current?.key === key ? loadedRef.current.event : null);
      let next: LoadedEvent;
      try {
        const answer = await eventsService.get(slug, asked);
        const prev = shown();
        const event = changes.reduce(
          (e, change) => change(e),
          prev ? withLaterDates(answer, prev, asked) : answer
        );
        next = { key, event, gone: false, error: null, tried, answered: asked };
      } catch (e) {
        const gone = e instanceof EventGone;
        // A failed refresh keeps the event already shown.
        next = {
          key,
          event: gone ? null : shown(),
          gone,
          error: gone ? null : asError(e),
          tried,
          answered: loadedRef.current?.key === key ? loadedRef.current.answered : null,
        };
      }
      if (id !== latestRef.current) return;
      inFlightRef.current = null;
      store(next);
    };
    loadRef.current = load;
    void load();
    return () => {
      latestRef.current += 1;
      inFlightRef.current = null;
      loadRef.current = null;
    };
  }, [viewer, key, slug, store]);

  const reload = useCallback(async () => {
    await loadRef.current?.();
  }, []);

  const setEvent = useCallback(
    (change: EventChange) => {
      if (inFlightRef.current?.key === key) inFlightRef.current.changes.push(change);
      const current = loadedRef.current;
      if (current?.key === key && current.event) {
        store({ ...current, event: change(current.event) });
      }
    },
    [key, store]
  );

  const current = loaded?.key === key ? loaded : null;
  const event = current?.event ?? null;
  const missing =
    date !== null && event !== null && current?.answered !== date && !findDate(event, date);
  useEffect(() => {
    if (missing) void loadRef.current?.();
  }, [missing, date]);

  const loading = current === null || (missing && current.tried !== visit.id);
  return {
    event: missing ? null : event,
    gone: current?.gone ?? false,
    error: loading ? null : current.error,
    loading,
    reload,
    setEvent,
  };
}

interface LoadedPeople {
  key: string;
  /** Null until a first page arrives. */
  people: MemberCard[] | null;
  next: string | null;
  error: Error | null;
  /** Whether the error is a further page's, not the list's own. */
  moreFailed: boolean;
  loadingMore: boolean;
}

/**
 * Who is attending a date; no request without one, as signed out. `replied` is
 * whether the viewer is attending: the names load again when that changes.
 */
export function useAttendees(slug: string, date: string | null, replied: boolean) {
  const key = JSON.stringify([slug, date]);
  const [loaded, setLoaded] = useState<LoadedPeople | null>(null);
  const [attempt, setAttempt] = useState(0);
  const latestRef = useRef(0);
  const busyRef = useRef(false);

  useEffect(() => {
    if (!date) return;
    const id = ++latestRef.current;
    busyRef.current = false;
    const settle = (page: EventPage<MemberCard> | null, error: Error | null) => {
      if (id !== latestRef.current) return;
      setLoaded((prev) => {
        const kept = prev?.key === key ? prev : { people: null, next: null };
        const { people, next } = page ? { people: page.results, next: page.next } : kept;
        return { key, people, next, error, moreFailed: false, loadingMore: false };
      });
    };
    eventsService.attendees(slug, date).then(
      (page) => settle(page, null),
      (e: unknown) => settle(null, asError(e))
    );
    return () => {
      latestRef.current += 1;
    };
  }, [slug, date, key, replied, attempt]);

  const current = date && loaded?.key === key ? loaded : null;
  const next = current?.next ?? null;

  const loadMore = useCallback(async () => {
    if (!date || !next || busyRef.current) return;
    busyRef.current = true;
    const id = latestRef.current;
    const update = (change: (prev: LoadedPeople) => Partial<LoadedPeople>) => {
      if (id !== latestRef.current) return;
      setLoaded((prev) => prev && { ...prev, ...change(prev) });
    };
    update(() => ({ loadingMore: true, error: null, moreFailed: false }));
    try {
      const page = await eventsService.attendees(slug, date, next);
      update((prev) => ({
        people: [...(prev.people ?? []), ...page.results],
        next: page.next,
        loadingMore: false,
      }));
    } catch (e) {
      update(() => ({ error: asError(e), moreFailed: true, loadingMore: false }));
    } finally {
      if (id === latestRef.current) busyRef.current = false;
    }
  }, [slug, date, next]);

  const retry = useCallback(() => setAttempt((n) => n + 1), []);

  return {
    people: current?.people ?? null,
    error: current?.error ?? null,
    moreFailed: current?.moreFailed ?? false,
    hasMore: next !== null,
    loadingMore: current?.loadingMore ?? false,
    loadMore,
    retry,
  };
}

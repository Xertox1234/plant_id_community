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
  EventSummary,
  MemberCard,
} from '../types/events';

/** The member's id, null signed out, undefined while that is being checked. */
export function useViewerId(): number | null | undefined {
  const { user, isLoading } = useAuth();
  return isLoading ? undefined : (user?.id ?? null);
}

const asError = (e: unknown) => (e instanceof Error ? e : new Error('Something went wrong.'));

/** `options` stays null if they fail to load: the list works without them. */
export function useEventOptions(): {
  options: EventOptions | null;
  loading: boolean;
  /** Asks again, with what there is kept until the answer. */
  reload: () => Promise<void>;
} {
  const viewer = useViewerId();
  const [settled, setSettled] = useState<{
    viewer: number | null;
    options: EventOptions | null;
  } | null>(null);
  const latestRef = useRef(0);

  const reload = useCallback(async () => {
    if (viewer === undefined) return;
    const asked = ++latestRef.current;
    const options = await eventsService.options().catch(() => null);
    if (asked === latestRef.current) setSettled({ viewer, options });
  }, [viewer]);
  useEffect(() => {
    void reload();
    return () => {
      latestRef.current += 1;
    };
  }, [reload]);

  const current = settled?.viewer === viewer ? settled : null;
  return { options: current?.options ?? null, loading: !current, reload };
}

interface Loaded {
  /** The viewer and filters these rows answer: rows for others are not shown. */
  key: string;
  viewer: number | null;
  /** Of the viewer's own events, which keeps cancelled dates; other lists leave them out. */
  mine: boolean;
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

/** A change to whichever rows a list has by then. */
type RowChange = (rows: DateCard[], mine: boolean) => DateCard[];

const changed = (rows: DateCard[], changes: RowChange[], mine: boolean) =>
  changes.reduce((some, change) => change(some, mine), rows);

/** The rows of a further page: a date moved between two requests can come round again. */
function unlisted(page: DateCard[], rows: DateCard[]): DateCard[] {
  const have = new Set(rows.map((row) => row.uuid));
  return page.filter((row) => !have.has(row.uuid));
}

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
  // The first page in flight, with the changes made since it was asked for.
  const firstPageRef = useRef<{
    viewer: number | null;
    changes: RowChange[];
    refreshing: boolean;
  } | null>(null);
  // The changes made since "Show more" was last asked for a page.
  const moreChangesRef = useRef<RowChange[]>([]);
  // Whether the last refresh failed, so that the rows may lack a date.
  const staleRef = useRef(false);
  const loadRef = useRef<((refreshing?: boolean) => Promise<void>) | null>(null);

  useEffect(() => {
    if (viewer === undefined) return;
    const load = async (refreshing = false) => {
      const id = ++latestRef.current;
      const changes: RowChange[] = [];
      firstPageRef.current = { viewer, changes, refreshing };
      const filters = { when, category, city, mine };
      const before = loadedRef.current?.key === key ? loadedRef.current.rows : NO_ROWS;
      // "Show more" was pressed, before the refresh or during it.
      const wanted = () => loadedRef.current?.key === key && loadedRef.current.loadingMore;
      let list: Loaded;
      try {
        let { results, next } = await eventsService.list(filters);
        // The pages "Show more" added come with it, not to move the reader.
        let extra = false;
        while (refreshing && next && id === latestRef.current) {
          if (results.length >= before.length) {
            if (extra || !wanted()) break;
            extra = true;
          }
          const page = await eventsService.list(filters, next);
          results = [...results, ...unlisted(page.results, results)];
          next = page.next;
        }
        const rows = changed(results, changes, !!mine);
        const last = rows.findIndex((row) => row.uuid === before.at(-1)?.uuid);
        // The last one there was can have gone meanwhile.
        const added = last >= 0 ? rows[last + 1] : unlisted(rows, before)[0];
        const firstAdded = (refreshing && wanted() && added?.uuid) || null;
        list = { ...EMPTY, key, viewer, mine: !!mine, rows, next, at: new Date(), firstAdded };
        if (id === latestRef.current) staleRef.current = false;
      } catch (e) {
        // A failed refresh keeps the rows already shown.
        const prev = loadedRef.current;
        const kept =
          prev?.key === key ? prev : { ...EMPTY, key, viewer, mine: !!mine, at: new Date() };
        // Nobody asked for a refresh, so its failure is no news, unless "Show more" waits.
        const quiet = refreshing && kept === prev && !prev.loadingMore;
        if (refreshing && id === latestRef.current) staleRef.current = true;
        list = { ...kept, error: quiet ? prev.error : asError(e), loadingMore: false };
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

  /** The same, with as many rows as there are, all at once. */
  const refresh = useCallback(async () => {
    await loadRef.current?.(true);
  }, []);

  /** Makes up for a refresh that failed, if one did. */
  const catchUp = useCallback(async () => {
    if (!staleRef.current) return;
    staleRef.current = false;
    await refresh();
  }, [refresh]);

  const current = loaded?.key === key ? loaded : null;
  const next = current?.next ?? null;

  const loadMore = useCallback(async () => {
    const list = loadedRef.current;
    // Only for the list whose cursor this is, and not while it is being replaced.
    if (!next || list?.key !== key || list.next !== next) return;
    if (list.loadingMore) return;
    const inFlight = firstPageRef.current;
    if (inFlight || staleRef.current) {
      if (inFlight && !inFlight.refreshing) return;
      // The refresh goes on to the next page: this cursor may be out of date by then.
      store({ ...list, error: null, loadingMore: true });
      if (!inFlight) await catchUp();
      return;
    }
    const id = latestRef.current;
    const changes: RowChange[] = [];
    moreChangesRef.current = changes;
    store({ ...list, error: null, loadingMore: true });
    let settle: (prev: Loaded) => Loaded;
    try {
      const page = await eventsService.list({ when, category, city, mine }, next);
      settle = (prev) => {
        const added = changed(unlisted(page.results, prev.rows), changes, prev.mine);
        return {
          ...prev,
          rows: [...prev.rows, ...added],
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
  }, [key, next, when, category, city, mine, store, catchUp]);

  /** For any list of the same viewer's: a reply can land after the filters change. */
  const changeRows = useCallback(
    (change: RowChange) => {
      if (firstPageRef.current?.viewer === viewer) firstPageRef.current.changes.push(change);
      const list = loadedRef.current;
      if (list?.viewer !== viewer) return;
      moreChangesRef.current.push(change);
      store({ ...list, rows: change(list.rows, list.mine) });
    },
    [viewer, store]
  );

  const patchRow = useCallback(
    (uuid: string, partial: Partial<DateCard>) =>
      changeRows((rows) => rows.map((row) => (row.uuid === uuid ? { ...row, ...partial } : row))),
    [changeRows]
  );

  /** Takes out one date that is gone, or without a `uuid` every date of the event. */
  const removeRows = useCallback(
    (slug: string, uuid?: string) =>
      changeRows((rows) =>
        rows.filter((row) => row.event.slug !== slug || (uuid !== undefined && row.uuid !== uuid))
      ),
    [changeRows]
  );

  const patchEvent = useCallback(
    (slug: string, partial: Partial<EventSummary>) =>
      changeRows((rows) =>
        rows.map((row) =>
          row.event.slug === slug ? { ...row, event: { ...row.event, ...partial } } : row
        )
      ),
    [changeRows]
  );

  /** Shows the dates `event` has cancelled the way a fresh list would. */
  const cancelRows = useCallback(
    (event: EventDetail) => {
      const now = Date.now();
      // An event lists only some of its dates. Cancelling it takes all that have not ended.
      const isOff = (row: DateCard) =>
        row.event.slug === event.slug &&
        (findDate(event, row.uuid)?.cancelled ??
          (event.status === 'cancelled' && Date.parse(row.ends_at) > now));
      changeRows((rows, own) =>
        own
          ? rows.map((row) => (isOff(row) ? { ...row, cancelled: true } : row))
          : rows.filter((row) => !isOff(row))
      );
    },
    [changeRows]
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
    refresh,
    catchUp,
    patchRow,
    removeRows,
    cancelRows,
    patchEvent,
  };
}

/** A change to the event as it now is, not as it was when a request was sent. */
export type EventChange = (event: EventDetail) => EventDetail;

/** The event as the API has it now; null if it could not be asked. */
export type EventAnswer = EventDetail | 'gone' | null;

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
  const loadRef = useRef<{ key: string; load: () => Promise<EventAnswer> } | null>(null);
  // Counted, so that coming back to a date that failed to load looks for it afresh.
  const [visit, setVisit] = useState({ date, id: 0 });
  if (visit.date !== date) setVisit({ date, id: visit.id + 1 });
  const visitRef = useRef(visit);
  useEffect(() => {
    visitRef.current = visit;
  }, [visit]);

  useEffect(() => {
    if (viewer === undefined) return;
    const load = async (): Promise<EventAnswer> => {
      const id = ++latestRef.current;
      const { date: asked, id: tried } = visitRef.current;
      const changes: EventChange[] = [];
      inFlightRef.current = { key, changes };
      const shown = () => (loadedRef.current?.key === key ? loadedRef.current.event : null);
      let answer: EventAnswer = null;
      let next: LoadedEvent;
      try {
        const fresh = await eventsService.get(slug, asked);
        answer = fresh;
        const prev = shown();
        const event = changes.reduce(
          (e, change) => change(e),
          prev ? withLaterDates(fresh, prev, asked) : fresh
        );
        next = { key, event, gone: false, error: null, tried, answered: asked };
      } catch (e) {
        const gone = e instanceof EventGone;
        if (gone) answer = 'gone';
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
      if (id === latestRef.current) {
        inFlightRef.current = null;
        store(next);
      }
      return answer;
    };
    loadRef.current = { key, load };
    void load();
    return () => {
      latestRef.current += 1;
      inFlightRef.current = null;
      loadRef.current = null;
    };
  }, [viewer, key, slug, store]);

  /** Answers for this event even once another is shown, for a list that has its dates. */
  const reload = useCallback(async (): Promise<EventAnswer> => {
    if (loadRef.current?.key === key) return loadRef.current.load();
    return eventsService
      .get(slug, null)
      .catch((e: unknown) => (e instanceof EventGone ? 'gone' : null));
  }, [key, slug]);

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
    if (missing) void loadRef.current?.load();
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
  /** Whether the list itself is being asked for again after a failure. */
  retrying: boolean;
}

/** The names with their error taken back, as they are asked for again. */
const asked = (prev: LoadedPeople): LoadedPeople =>
  prev.error ? { ...prev, error: null, moreFailed: false, retrying: !prev.moreFailed } : prev;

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
  // The first page in flight; gives the cursor to go on from, null if there is none.
  const firstPageRef = useRef<Promise<string | null> | null>(null);

  useEffect(() => {
    if (!date) return;
    const id = ++latestRef.current;
    busyRef.current = false;
    setLoaded((prev) => (prev?.key === key ? asked(prev) : prev));
    const settle = (page: EventPage<MemberCard> | null, error: Error | null) => {
      if (id !== latestRef.current) return;
      firstPageRef.current = null;
      // A press of "Show more" that waits for this page goes on to the next.
      const loadingMore = busyRef.current && !!page?.next;
      setLoaded((prev) => {
        const kept = prev?.key === key ? prev : { people: null, next: null };
        const { people, next } = page ? { people: page.results, next: page.next } : kept;
        return { key, people, next, error, moreFailed: false, loadingMore, retrying: false };
      });
    };
    firstPageRef.current = eventsService.attendees(slug, date).then(
      (page) => {
        settle(page, null);
        return page.next;
      },
      (e: unknown) => {
        settle(null, asError(e));
        return null;
      }
    );
    return () => {
      latestRef.current += 1;
      firstPageRef.current = null;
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
      // The cursor of a list about to be replaced would skip the names between.
      const cursor = firstPageRef.current ? await firstPageRef.current : next;
      if (!cursor || id !== latestRef.current) return;
      const page = await eventsService.attendees(slug, date, cursor);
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

  const retry = useCallback(() => {
    setLoaded((prev) => prev && asked(prev));
    setAttempt((n) => n + 1);
  }, []);

  return {
    people: current?.people ?? null,
    error: current?.error ?? null,
    moreFailed: current?.moreFailed ?? false,
    hasMore: next !== null,
    loadingMore: current?.loadingMore ?? false,
    retrying: current?.retrying ?? false,
    loadMore,
    retry,
  };
}

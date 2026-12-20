/**
 * The 5-second deferred care log behind every "Log watering" and Care check
 * box. A module-level store, so it outlives every page: leaving the panel
 * does NOT flush or drop a held log; its timer keeps running here, the log is
 * sent at 5 s, and whatever page is shown then reloads on `sent`.
 *
 * Hiding the tab (`visibilitychange` to hidden) sends every held log at once
 * through `logOnUnload` (fetch keepalive) in the same tick, with the CSRF
 * token `hold` warmed: a backgrounded tab's timers pause, and mobile Safari
 * may discard it without a `pagehide`. Those logs then settle from the
 * keepalive answer (`sent` or `failed`), so coming back to the tab sends
 * nothing twice. When the tab hides before that token has arrived (the first
 * log of a session), a tokenless POST would only be refused (403): the log
 * stays held and goes keepalive as soon as the token arrives, if the tab is
 * still hidden and the log still held. `pagehide` sends whatever is still
 * held the same way; a page torn down never reads the answer, and one
 * restored from the back/forward cache settles from it. Every send emits
 * `sending` first. There is no un-log endpoint, so Undo exists only while a
 * log is held, never once it is sending (owner, 2026-12-19: a tab switch
 * inside the 5 s ends Undo, rather than risk a discarded tab losing the log).
 */
import { myPlantsService } from './myPlantsService';
import { peekCsrfToken } from '../utils/csrf';
import type { CareActivity } from '../types/myPlants';

export const CARE_LOG_HOLD_MS = 5000;

export type CareLogEventType = 'held' | 'sending' | 'sent' | 'undone' | 'failed';

export interface CareLogEvent {
  type: CareLogEventType;
  plantUuid: string;
  activity: CareActivity;
  /** The plant's display name, as given to `hold` (the toast says "Watered {name}"). */
  name: string;
  logUuid?: string;
  error?: unknown;
}

export type CareLogListener = (event: CareLogEvent) => void;

interface Entry {
  plantUuid: string;
  activity: CareActivity;
  name: string;
  state: 'held' | 'sending';
  timer: ReturnType<typeof setTimeout> | null;
}

const entries = new Map<string, Entry>();
const listeners = new Set<CareLogListener>();
/** Bumped on every change, so `useSyncExternalStore` can tell when to re-read. */
let version = 0;
let unloadHooked = false;
/**
 * Plants removed in this tab. A log already sending when its plant is
 * removed answers 404; that is the removal the user just made, not a failure
 * ("removed on another device"), so it settles as `undone` instead.
 */
const removedPlants = new Set<string>();

const keyOf = (plantUuid: string, activity: CareActivity) => `${plantUuid}:${activity}`;

function emit(type: CareLogEventType, entry: Entry, extra: Partial<CareLogEvent> = {}): void {
  version += 1;
  const event: CareLogEvent = {
    type,
    plantUuid: entry.plantUuid,
    activity: entry.activity,
    name: entry.name,
    ...extra,
  };
  // A copy: a listener may unsubscribe while we iterate.
  Array.from(listeners).forEach((listener) => listener(event));
}

/** Put a held log on the wire (`keepalive`: the tab is being hidden); it settles from the answer. */
function send(key: string, keepalive = false): void {
  const entry = entries.get(key);
  if (!entry || entry.state !== 'held') return;
  if (entry.timer) clearTimeout(entry.timer);
  entry.timer = null;
  entry.state = 'sending';
  emit('sending', entry);
  const request = keepalive
    ? myPlantsService.logOnUnload(entry.plantUuid, entry.activity)
    : myPlantsService.log(entry.plantUuid, entry.activity);
  request.then(
    (result) => {
      entries.delete(key);
      emit('sent', entry, { logUuid: result.log_uuid });
    },
    (error: unknown) => {
      entries.delete(key);
      if (removedPlants.has(entry.plantUuid)) emit('undone', entry);
      else emit('failed', entry, { error });
    }
  );
}

/** The tab went to the background: send every held log now, keepalive. */
function flushOnHide(): void {
  if (document.visibilityState !== 'hidden') return;
  if (!peekCsrfToken()) {
    // Without the token the server refuses the POST: wait for the warm-up
    // `hold` started. The timers keep running, so a tab shown again first
    // sends normally; a token that never comes leaves that path to report it.
    const waiting = Array.from(entries.keys());
    void myPlantsService.warmUnload().then((token) => {
      if (!token || document.visibilityState !== 'hidden') return;
      waiting.forEach((key) => send(key, true));
    });
    return;
  }
  Array.from(entries.keys()).forEach((key) => send(key, true));
}

/** The tab is going away: send every held log now, keepalive. */
function flushOnUnload(): void {
  Array.from(entries.keys()).forEach((key) => send(key, true));
}

function hookUnload(): void {
  if (unloadHooked || typeof window === 'undefined') return;
  window.addEventListener('pagehide', flushOnUnload);
  document.addEventListener('visibilitychange', flushOnHide);
  unloadHooked = true;
}

export const careLogQueue = {
  /**
   * Hold a log for 5 s, then send it. False (and nothing held) when the same
   * plant and activity is already held or sending: a double click is one log.
   */
  hold(plantUuid: string, activity: CareActivity, name: string): boolean {
    const key = keyOf(plantUuid, activity);
    if (entries.has(key)) return false;
    hookUnload();
    // pagehide cannot wait for a token fetch: have it cached before then.
    void myPlantsService.warmUnload();
    const entry: Entry = { plantUuid, activity, name, state: 'held', timer: null };
    entries.set(key, entry);
    entry.timer = setTimeout(() => send(key), CARE_LOG_HOLD_MS);
    emit('held', entry);
    return true;
  },

  /** Cancel a held log. A log already sending cannot be undone. */
  undo(plantUuid: string, activity: CareActivity): void {
    const key = keyOf(plantUuid, activity);
    const entry = entries.get(key);
    if (!entry || entry.state !== 'held') return;
    if (entry.timer) clearTimeout(entry.timer);
    entries.delete(key);
    emit('undone', entry);
  },

  /**
   * The plant was removed: undo every held log for it, and settle one already
   * sending (its answer is a 404) as undone rather than failed.
   */
  plantRemoved(plantUuid: string): void {
    removedPlants.add(plantUuid);
    Array.from(entries.values())
      .filter((e) => e.plantUuid === plantUuid)
      .forEach((e) => careLogQueue.undo(e.plantUuid, e.activity));
  },

  isPending(plantUuid: string, activity: CareActivity): boolean {
    return entries.has(keyOf(plantUuid, activity));
  },

  /** The most recently held log still waiting, for a toast mounted after it was held. */
  latestHeld(): Omit<CareLogEvent, 'type'> | null {
    const held = Array.from(entries.values()).filter((e) => e.state === 'held');
    const last = held[held.length - 1];
    return last ? { plantUuid: last.plantUuid, activity: last.activity, name: last.name } : null;
  },

  /**
   * Every log held or sending, oldest first: a page mounted after they were
   * queued (Care, after the panel) seeds from this, and their later `sent`,
   * `undone` or `failed` events then match what it seeded.
   */
  pending(): Array<Omit<CareLogEvent, 'type'>> {
    return Array.from(entries.values()).map((e) => ({
      plantUuid: e.plantUuid,
      activity: e.activity,
      name: e.name,
    }));
  },

  subscribe(listener: CareLogListener): () => void {
    listeners.add(listener);
    return () => {
      listeners.delete(listener);
    };
  },

  /** Changes on every event; the snapshot for `useSyncExternalStore`. */
  version(): number {
    return version;
  },
};

/** Tests only: drop every entry, timer, listener and the unload hook. */
export function resetCareLogQueueForTests(): void {
  entries.forEach((entry) => {
    if (entry.timer) clearTimeout(entry.timer);
  });
  entries.clear();
  listeners.clear();
  removedPlants.clear();
  version = 0;
  if (unloadHooked && typeof window !== 'undefined') {
    window.removeEventListener('pagehide', flushOnUnload);
    document.removeEventListener('visibilitychange', flushOnHide);
  }
  unloadHooked = false;
}

/**
 * The 5-second deferred care log behind every "Log watering" and Care check
 * box. A module-level store, so it outlives every page: leaving the panel
 * does NOT flush or drop a held log; its timer keeps running here, the log is
 * sent at 5 s, and whatever page is shown then reloads on `sent`.
 *
 * Closing the tab (`pagehide`) sends every held log at once through
 * `logOnUnload` (fetch keepalive) in the same tick, with the CSRF token
 * `hold` warmed, so a log is never lost. There is no
 * un-log endpoint, so Undo exists only while a log is held, never after.
 */
import { myPlantsService } from './myPlantsService';
import type { CareActivity } from '../types/myPlants';

export const CARE_LOG_HOLD_MS = 5000;

export type CareLogEventType = 'held' | 'sent' | 'undone' | 'failed';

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

function send(key: string): void {
  const entry = entries.get(key);
  if (!entry || entry.state !== 'held') return;
  if (entry.timer) clearTimeout(entry.timer);
  entry.timer = null;
  entry.state = 'sending';
  myPlantsService.log(entry.plantUuid, entry.activity).then(
    (result) => {
      entries.delete(key);
      emit('sent', entry, { logUuid: result.log_uuid });
    },
    (error: unknown) => {
      entries.delete(key);
      emit('failed', entry, { error });
    }
  );
}

/** The tab is going away: send every held log now, keepalive, and forget it. */
function flushOnUnload(): void {
  Array.from(entries.entries()).forEach(([key, entry]) => {
    if (entry.state !== 'held') return; // already on the wire
    if (entry.timer) clearTimeout(entry.timer);
    entries.delete(key);
    // The page is going: nobody is left to show the answer (the service logs a failure).
    myPlantsService.logOnUnload(entry.plantUuid, entry.activity).catch(() => undefined);
    emit('sent', entry);
  });
}

function hookUnload(): void {
  if (unloadHooked || typeof window === 'undefined') return;
  window.addEventListener('pagehide', flushOnUnload);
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
    myPlantsService.warmUnload();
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

  /** Undo every held log for a plant (it is being removed). */
  undoPlant(plantUuid: string): void {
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
  version = 0;
  if (unloadHooked && typeof window !== 'undefined') {
    window.removeEventListener('pagehide', flushOnUnload);
  }
  unloadHooked = false;
}

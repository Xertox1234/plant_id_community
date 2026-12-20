/**
 * The one running web re-scan. A module-level store, like `careLogQueue`: the
 * upload, the 3 s polls and the slow clock outlive the sheet, so closing it
 * never stops a scan, and `onFinish` fires with no sheet mounted.
 *
 * Timers are module-level handles (never React state), cleared on every phase
 * change. Nothing polls in idle, refused, gone, finished or failed.
 */
import { scanJobService, ScanNotActive, ScanRefused } from './scanJobService';
import { MyPlantGone, isDefinitiveAnswer as isDefinitive } from './myPlantsService';
import { logger } from '../utils/logger';
import type { ScanJob, ScanRole } from '../types/scans';

export const POLL_INTERVAL_MS = 3000;
export const POLL_BACKOFF_CAP_MS = 60_000;
const ADOPTED_SLOW_AFTER_SECONDS = 45;
const STORAGE_KEY = 'myPlants.rescanJob';

export type RescanState =
  | { phase: 'idle' }
  | { phase: 'uploading'; plantUuid: string; progress: number }
  | { phase: 'checking'; plantUuid: string | null; job: ScanJob; slow: boolean }
  | { phase: 'finished'; plantUuid: string | null; job: ScanJob; canRetry: boolean }
  | {
      phase: 'failed';
      plantUuid: string | null;
      job: ScanJob | null;
      canRetry: boolean;
      /** The create error (null when a polled job failed). */
      error: Error | null;
    }
  | { phase: 'refused'; plantUuid: string; refusal: ScanRefused }
  | { phase: 'gone'; plantUuid: string };

type Photos = Partial<Record<ScanRole, Blob>>;

const IDLE: RescanState = { phase: 'idle' };

let state: RescanState = IDLE;
let held: Photos = {};
let slowAfterSeconds = ADOPTED_SLOW_AFTER_SECONDS;
let lastPlantUuid: string | null = null;
let pollDelay = POLL_INTERVAL_MS;
let adoptDelay = POLL_INTERVAL_MS;
/** Tries at picking up the scan a 409 named, before the sheet gets a way out. */
const MAX_CONFLICT_ADOPT_TRIES = 4;
let pollTimer: ReturnType<typeof setTimeout> | null = null;
let slowTimer: ReturnType<typeof setTimeout> | null = null;
let adoptTimer: ReturnType<typeof setTimeout> | null = null;
/** Bumped whenever the tracked work changes, so a stale async answer is ignored. */
let runId = 0;
const listeners = new Set<() => void>();
const finishListeners = new Set<(job: ScanJob) => void>();
const firedFor = new Set<string>();

const hasPhotos = () => Object.keys(held).length > 0;

function clearTimers() {
  if (pollTimer) clearTimeout(pollTimer);
  if (slowTimer) clearTimeout(slowTimer);
  if (adoptTimer) clearTimeout(adoptTimer);
  pollTimer = null;
  slowTimer = null;
  adoptTimer = null;
}

function callListeners(calls: Iterable<() => void>) {
  for (const call of calls) {
    try {
      call();
    } catch (error) {
      logger.error('rescanTracker listener threw', { error });
    }
  }
}

function notify() {
  callListeners([...listeners]);
}

function storeJob(jobId: string, plantUuid: string | null) {
  try {
    sessionStorage.setItem(STORAGE_KEY, JSON.stringify({ jobId, plantUuid }));
  } catch {
    /* Safari private mode: the reload path is simply unavailable. */
  }
}

function clearStored() {
  try {
    sessionStorage.removeItem(STORAGE_KEY);
  } catch {
    /* see storeJob */
  }
}

function setState(next: RescanState) {
  clearTimers();
  state = next;
  notify();
}

function startSlowClock() {
  if (slowTimer) clearTimeout(slowTimer);
  const id = runId;
  slowTimer = setTimeout(() => {
    slowTimer = null;
    if (id !== runId || state.phase !== 'checking' || state.slow) return;
    state = { ...state, slow: true };
    notify();
  }, slowAfterSeconds * 1000);
}

function schedulePoll() {
  if (pollTimer) clearTimeout(pollTimer);
  const id = runId;
  pollTimer = setTimeout(() => {
    pollTimer = null;
    void poll(id);
  }, pollDelay);
}

async function poll(id: number) {
  if (id !== runId || state.phase !== 'checking') return;
  const { job, plantUuid } = state;
  let next: ScanJob;
  try {
    next = await scanJobService.get(job.id);
  } catch (error) {
    if (id !== runId || state.phase !== 'checking') return;
    if (isDefinitive(error)) {
      clearStored();
      setState({
        phase: 'failed',
        plantUuid,
        job,
        canRetry: hasPhotos(),
        error: error as Error,
      });
      fireFinish(job);
      return;
    }
    pollDelay = Math.min(pollDelay * 2, POLL_BACKOFF_CAP_MS);
    schedulePoll();
    return;
  }
  if (id !== runId || state.phase !== 'checking') return;
  pollDelay = POLL_INTERVAL_MS;
  handleJob(next, plantUuid);
}

function fireFinish(job: ScanJob) {
  if (firedFor.has(job.id)) return;
  firedFor.add(job.id);
  callListeners([...finishListeners].map((listener) => () => listener(job)));
}

/** Move the state to wherever a job's status says it is. */
function handleJob(job: ScanJob, plantUuid: string | null) {
  switch (job.status) {
    case 'pending':
    case 'processing': {
      storeJob(job.id, plantUuid);
      if (state.phase === 'checking' && state.job.id === job.id) {
        // Same job still running: keep the slow flag and its clock.
        state = { ...state, job };
        notify();
        schedulePoll();
        return;
      }
      setState({ phase: 'checking', plantUuid, job, slow: false });
      startSlowClock();
      schedulePoll();
      return;
    }
    case 'done':
    case 'degraded':
      clearStored();
      setState({
        phase: 'finished',
        plantUuid,
        job,
        canRetry: job.status === 'degraded' && hasPhotos(),
      });
      fireFinish(job);
      return;
    case 'cancelled':
      clearStored();
      setState(IDLE);
      return;
    default:
      // 'failed', and any status this build does not know.
      clearStored();
      setState({ phase: 'failed', plantUuid, job, canRetry: hasPhotos(), error: null });
      fireFinish(job);
  }
}

async function begin(
  plantUuid: string,
  photos: Photos,
  seconds: number,
  retryOf?: string
): Promise<void> {
  const id = ++runId;
  held = photos;
  slowAfterSeconds = seconds;
  lastPlantUuid = plantUuid;
  pollDelay = POLL_INTERVAL_MS;
  adoptDelay = POLL_INTERVAL_MS;
  setState({ phase: 'uploading', plantUuid, progress: 0 });
  try {
    const job = await scanJobService.createRescan(plantUuid, photos, {
      retryOf,
      onProgress: (fraction) => {
        if (id !== runId || state.phase !== 'uploading') return;
        state = { ...state, progress: fraction };
        notify();
      },
    });
    if (id !== runId) return;
    handleJob(job, plantUuid);
  } catch (error) {
    if (id !== runId) return;
    if (error instanceof ScanRefused && error.code === 'scan_in_progress' && error.jobId) {
      await adopt(id, error.jobId, null, plantUuid);
    } else if (error instanceof ScanRefused) {
      setState({ phase: 'refused', plantUuid, refusal: error });
    } else if (error instanceof MyPlantGone) {
      setState({ phase: 'gone', plantUuid });
    } else {
      setState({
        phase: 'failed',
        plantUuid,
        job: null,
        canRetry: hasPhotos(),
        error: error instanceof Error ? error : new Error(String(error)),
      });
    }
  }
}

/** Track a job somebody else (or an earlier page load) started. */
async function adopt(
  id: number,
  jobId: string,
  storedPlant: string | null,
  fallbackPlant?: string,
  tries = 1
) {
  slowAfterSeconds = ADOPTED_SLOW_AFTER_SECONDS;
  pollDelay = POLL_INTERVAL_MS;
  let job: ScanJob;
  try {
    job = await scanJobService.get(jobId);
  } catch (error) {
    if (id !== runId) return;
    if (isDefinitive(error)) {
      if (fallbackPlant) {
        // The running scan is already gone, so a fresh create can succeed.
        setState({
          phase: 'failed',
          plantUuid: fallbackPlant,
          job: null,
          canRetry: hasPhotos(),
          error: error instanceof Error ? error : new Error(String(error)),
        });
      } else {
        clearStored();
      }
    } else if (fallbackPlant && tries >= MAX_CONFLICT_ADOPT_TRIES) {
      // After a 409, don't hold the owner on "uploading" forever (an expired
      // session never recovers here): give the sheet its failed state back.
      setState({
        phase: 'failed',
        plantUuid: fallbackPlant,
        job: null,
        canRetry: hasPhotos(),
        error: error instanceof Error ? error : new Error(String(error)),
      });
    } else {
      // Transient: keep the job and ask again. After a 409 the owner stays on
      // "uploading" (a re-POST would only 409 again); a reload stays idle.
      const waiting = fallbackPlant ? 'uploading' : 'idle';
      adoptTimer = setTimeout(() => {
        adoptTimer = null;
        if (id === runId && state.phase === waiting) {
          void adopt(id, jobId, storedPlant, fallbackPlant, tries + 1);
        }
      }, adoptDelay);
      adoptDelay = Math.min(adoptDelay * 2, POLL_BACKOFF_CAP_MS);
    }
    return;
  }
  if (id !== runId) return;
  // The photos the owner just chose stay in the sheet, not here.
  held = {};
  handleJob(job, fallbackPlant ? (job.plant?.uuid ?? null) : storedPlant);
}

export const rescanTracker = {
  getState: (): RescanState => state,

  subscribe(listener: () => void): () => void {
    listeners.add(listener);
    return () => {
      listeners.delete(listener);
    };
  },

  async start(plantUuid: string, photos: Photos, seconds: number): Promise<void> {
    if (state.phase === 'uploading' || state.phase === 'checking') return;
    await begin(plantUuid, photos, seconds);
  },

  async retry(): Promise<void> {
    if (state.phase !== 'finished' && state.phase !== 'failed') return;
    if (!state.canRetry || !hasPhotos() || !lastPlantUuid) return;
    const retryOf = state.job?.status === 'degraded' ? state.job.id : undefined;
    await begin(lastPlantUuid, held, slowAfterSeconds, retryOf);
  },

  async cancel(): Promise<void> {
    if (state.phase !== 'checking') return;
    const id = runId;
    const { job, plantUuid } = state;
    let answer: ScanJob;
    try {
      answer = await scanJobService.cancel(job.id);
    } catch (error) {
      // Any other rejection propagates and the state is kept. A 409 not_active
      // means the scan finished while Cancel was in flight: ask for its real
      // state now rather than showing a failure until the next poll.
      if (!(error instanceof ScanNotActive)) throw error;
      answer = await scanJobService.get(job.id);
    }
    if (id !== runId || state.phase !== 'checking') return;
    handleJob(answer, plantUuid);
  },

  /** "Wait" on the slow notice: hide it and start the slow clock again. */
  wait(): void {
    if (state.phase !== 'checking') return;
    state = { ...state, slow: false };
    notify();
    startSlowClock();
  },

  /** The sheet's Keep or Dismiss succeeded. */
  decided(scanId?: string): void {
    rescanTracker.forget(scanId);
  },

  onFinish(listener: (job: ScanJob) => void): () => void {
    finishListeners.add(listener);
    return () => {
      finishListeners.delete(listener);
    };
  },

  forget(scanId?: string): void {
    if (scanId !== undefined) {
      const tracked = 'job' in state ? state.job : null;
      if (!tracked || tracked.id !== scanId) return;
    }
    runId += 1;
    clearTimers();
    held = {};
    clearStored();
    if (state.phase === 'idle') return;
    setState(IDLE);
  },

  heldPhotos: (): Photos => held,

  adoptStored(): void {
    if (state.phase !== 'idle') return;
    let stored: { jobId?: unknown; plantUuid?: unknown } | null;
    try {
      const raw = sessionStorage.getItem(STORAGE_KEY);
      stored = raw ? JSON.parse(raw) : null;
    } catch {
      stored = null;
    }
    if (!stored || typeof stored.jobId !== 'string') return;
    const plantUuid = typeof stored.plantUuid === 'string' ? stored.plantUuid : null;
    const id = ++runId;
    adoptDelay = POLL_INTERVAL_MS;
    void adopt(id, stored.jobId, plantUuid);
  },

  __resetForTests(): void {
    clearTimers();
    runId += 1;
    state = IDLE;
    held = {};
    slowAfterSeconds = ADOPTED_SLOW_AFTER_SECONDS;
    lastPlantUuid = null;
    pollDelay = POLL_INTERVAL_MS;
    adoptDelay = POLL_INTERVAL_MS;
    listeners.clear();
    finishListeners.clear();
    firedFor.clear();
    clearStored();
  },
};

rescanTracker.adoptStored();

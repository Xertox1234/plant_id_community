/**
 * An event's photo on its way to the server, or being taken off it. It is sent
 * once the event itself is saved, while the host moves on to its page, so it is
 * kept here rather than in a page: it outlives every one of them until it is
 * saved or given up.
 */
import { EventGone, eventsService } from '../services/eventsService';
import type { EventDetail } from '../types/events';

/** The server's own limits (`IMAGE_*` in wagtail_events/conf.py). */
const TYPES = ['image/jpeg', 'image/png', 'image/gif', 'image/webp'];
const EXTENSION = /\.(jpe?g|png|gif|webp)$/i;
const MAX_BYTES = 10 * 1024 * 1024;
const MAX_SIDE = 10_000;
const MAX_PIXELS = 25_000_000;

/** For a file input. Given these, an iPhone hands over a HEIC photo as a JPEG. */
export const COVER_ACCEPT = TYPES.join(',');

/** Why a file cannot be the photo, or null. */
export function coverProblem(file: File): string | null {
  if (!TYPES.includes(file.type) || !EXTENSION.test(file.name)) {
    return 'That file can’t be used. Pick a JPEG, PNG, GIF or WebP.';
  }
  if (file.size > MAX_BYTES) return 'That photo is over 10 MB. Pick a smaller one.';
  return null;
}

/** The same for its size in pixels, known only once it is on screen. */
export function coverSizeProblem(width: number, height: number): string | null {
  return Math.max(width, height) > MAX_SIDE || width * height > MAX_PIXELS
    ? 'That photo is over 25 megapixels. Pick a smaller one.'
    : null;
}

/** A new photo, or the saved one taken off. */
export type CoverChange = File | 'remove';

export interface CoverUpload {
  /** Let go of once it is saved. */
  change: CoverChange | null;
  sending: boolean;
  error: unknown;
  /** The event as the last of its photos to be saved left it, until it is shown. */
  saved: EventDetail | null;
}

const uploads = new Map<string, CoverUpload>();
/** The latest choice made while another is under way. */
const waiting = new Map<string, CoverChange>();
const listeners = new Set<() => void>();
/** Goes up when an account's photos are forgotten: what was under way is not its successor's. */
let run = 0;

const warn = (e: BeforeUnloadEvent) => e.preventDefault();

function set(slug: string, upload: CoverUpload | null) {
  if (upload) uploads.set(slug, upload);
  else uploads.delete(slug);
  // Closing the tab would lose a photo that is not saved yet.
  if ([...uploads.values()].some((one) => one.change !== null)) {
    window.addEventListener('beforeunload', warn);
  } else {
    window.removeEventListener('beforeunload', warn);
  }
  listeners.forEach((listener) => listener());
}

export const coverUploads = {
  get: (slug: string) => uploads.get(slug),

  subscribe(listener: () => void) {
    listeners.add(listener);
    return () => {
      listeners.delete(listener);
    };
  },

  /** Never rejects: a failure is kept with the photo, to send it again. */
  async send(slug: string, change: CoverChange): Promise<void> {
    const now = uploads.get(slug);
    if (now?.sending) {
      if (now.change === change) waiting.delete(slug);
      else waiting.set(slug, change);
      return;
    }
    const mine = run;
    set(slug, { change, sending: true, error: null, saved: now?.saved ?? null });
    let result: CoverUpload | null;
    try {
      const saved =
        change === 'remove'
          ? await eventsService.removeCover(slug)
          : await eventsService.setCover(slug, change);
      result = { change: null, sending: false, error: null, saved };
    } catch (error) {
      const before = uploads.get(slug)?.saved ?? null;
      result = error instanceof EventGone ? null : { change, sending: false, error, saved: before };
    }
    if (mine !== run) return;
    const later = waiting.get(slug);
    waiting.delete(slug);
    if (result && later) {
      // Another was chosen since. What this one saved is passed on with it: the
      // other can still fail.
      uploads.set(slug, result);
      await coverUploads.send(slug, later);
    } else set(slug, result);
  },

  /** `send` for an event still being published: it does nothing once the photos are forgotten. */
  sender() {
    const mine = run;
    return async (slug: string, change: CoverChange): Promise<void> => {
      if (mine === run) await coverUploads.send(slug, change);
    };
  },

  /** Lets go of every photo, when the account they belong to leaves. */
  forget() {
    run += 1;
    waiting.clear();
    [...uploads.keys()].forEach((slug) => set(slug, null));
  },

  /** The page shows the photo saved: lets go of it, but not of one still to be saved. */
  shown(slug: string) {
    const upload = uploads.get(slug);
    if (upload?.saved) set(slug, upload.change === null ? null : { ...upload, saved: null });
  },

  /** Gives the photo up, or lets go of one that is saved. */
  drop(slug: string) {
    waiting.delete(slug);
    set(slug, null);
  },
};

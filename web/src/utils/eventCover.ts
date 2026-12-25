/**
 * An event's photo on its way to the server. It is sent once the event is live,
 * while the host moves on to its page, so the file is kept here rather than in a
 * page: it outlives every one of them until it is saved or given up.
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

export interface CoverUpload {
  /** Let go of once it is saved. */
  file: File | null;
  sending: boolean;
  error: unknown;
  /** The event as the upload left it. */
  saved: EventDetail | null;
}

const uploads = new Map<string, CoverUpload>();
const listeners = new Set<() => void>();
/** Goes up when an account's photos are forgotten: what was under way is not its successor's. */
let run = 0;

const warn = (e: BeforeUnloadEvent) => e.preventDefault();

function set(slug: string, upload: CoverUpload | null) {
  if (upload) uploads.set(slug, upload);
  else uploads.delete(slug);
  // Closing the tab would lose a photo that is not saved yet.
  if ([...uploads.values()].some((one) => !one.saved)) {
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
  async send(slug: string, file: File): Promise<void> {
    if (uploads.get(slug)?.sending) return;
    const mine = run;
    set(slug, { file, sending: true, error: null, saved: null });
    try {
      const saved = await eventsService.setCover(slug, file);
      if (mine === run) set(slug, { file: null, sending: false, error: null, saved });
    } catch (error) {
      if (mine !== run) return;
      set(slug, error instanceof EventGone ? null : { file, sending: false, error, saved: null });
    }
  },

  /** `send` for an event still being published: it does nothing once the photos are forgotten. */
  sender() {
    const mine = run;
    return async (slug: string, file: File): Promise<void> => {
      if (mine === run) await coverUploads.send(slug, file);
    };
  },

  /** Lets go of every photo, when the account they belong to leaves. */
  forget() {
    run += 1;
    [...uploads.keys()].forEach((slug) => set(slug, null));
  },

  /** Gives the photo up, or lets go of one that is saved. */
  drop: (slug: string) => set(slug, null),
};

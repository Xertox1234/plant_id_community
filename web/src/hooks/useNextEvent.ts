import { useEffect, useState } from 'react';
import { eventsService } from '../services/eventsService';
import { logger } from '../utils/logger';
import type { DateCard } from '../types/events';

/** How long everything else may wait for the next event once it is ready itself. */
const PATIENCE_MS = 1000;

/**
 * The soonest event anywhere, asked for while `wanted`. A failure is the same as
 * no event: what shows it has something else to show. So is an answer that comes
 * too long after the rest is `ready`.
 */
export function useNextEvent(
  wanted: boolean,
  ready = false
): { next: DateCard | null; loading: boolean } {
  const [settled, setSettled] = useState<{ next: DateCard | null } | null>(null);

  useEffect(() => {
    if (!wanted) return;
    let ignore = false;
    const load = async () => {
      let next: DateCard | null = null;
      try {
        next = (await eventsService.list({ when: 'upcoming' })).results[0] ?? null;
      } catch (error) {
        logger.warn('Could not load the next event', { component: 'useNextEvent', error });
      }
      // What has settled stays: it is on the page by now.
      if (!ignore) setSettled((prev) => prev ?? { next });
    };
    void load();
    return () => {
      ignore = true;
      setSettled(null);
    };
  }, [wanted]);

  const loading = wanted && settled === null;
  const hurry = loading && ready;
  useEffect(() => {
    if (!hurry) return;
    const timer = setTimeout(() => setSettled((prev) => prev ?? { next: null }), PATIENCE_MS);
    return () => clearTimeout(timer);
  }, [hurry]);

  return { next: (wanted && settled?.next) || null, loading };
}

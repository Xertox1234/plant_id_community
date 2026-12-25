import { useEffect, useState } from 'react';
import { eventsService } from '../services/eventsService';
import { logger } from '../utils/logger';
import type { DateCard } from '../types/events';

/**
 * The soonest event anywhere, asked for while `wanted`. A failure is the same as
 * no event: what shows it has something else to show.
 */
export function useNextEvent(wanted: boolean): { next: DateCard | null; loading: boolean } {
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
      if (!ignore) setSettled({ next });
    };
    void load();
    return () => {
      ignore = true;
      setSettled(null);
    };
  }, [wanted]);

  return { next: (wanted && settled?.next) || null, loading: wanted && settled === null };
}

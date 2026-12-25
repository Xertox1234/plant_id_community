/**
 * Cancelling an event or one of its dates, and putting it back on: one question
 * at a time, what became of it, and the page and the list behind it kept right.
 */
import { useRef, useState } from 'react';
import { useAnnounce } from '../contexts/AnnouncerContext';
import { eventsService } from '../services/eventsService';
import { dayText } from '../utils/eventDates';
import { hostActionErrorText, hostActionRefusal, isUnconfirmed } from '../utils/eventErrors';
import { findDate, withLaterDates } from '../utils/eventRows';
import type { EventAnswer, EventChange } from './useEvents';
import type { EventDateRow, EventDetail, EventsOutletContext } from '../types/events';

export interface HostAction {
  act: 'cancel' | 'restore';
  /** The date it is about, or null for the whole event. */
  row: EventDateRow | null;
}

interface Options {
  event: EventDetail;
  /** The date on screen, and the one the address asks for. */
  shown: EventDateRow | null;
  dateUuid: string | null;
  list?: EventsOutletContext | null;
  onEventChange: (change: EventChange) => void;
  onReload: () => Promise<EventAnswer>;
  /** Keeps the page on a date that is no longer the next one. */
  onStay: (uuid: string) => void;
}

const send = (slug: string, { act, row }: HostAction): Promise<EventDetail> => {
  if (act === 'cancel') {
    return row ? eventsService.cancelDate(slug, row.uuid) : eventsService.cancel(slug);
  }
  return row ? eventsService.restoreDate(slug, row.uuid) : eventsService.restore(slug);
};

/** Whether the event is as the action would have left it, whoever did that. */
function isDone(event: EventDetail, { act, row }: HostAction): boolean {
  const off = row ? findDate(event, row.uuid)?.cancelled : event.status === 'cancelled';
  return off === (act === 'cancel');
}

function outcome(event: EventDetail, { act, row }: HostAction): string {
  if (act === 'cancel') {
    // Staff may have cancelled all of it meanwhile.
    const what = row && event.status === 'live' ? dayText(row, event, 'short') : event.title;
    return `${what} is cancelled.`;
  }
  if (row) return `${dayText(row, event, 'short')} is back on.`;
  const back = `${event.title} is back on.`;
  if (!event.next_date) {
    return `${back} Its dates were cancelled on their own, so none is on yet.`;
  }
  return event.upcoming_dates.some((one) => one.cancelled)
    ? `${back} Dates cancelled on their own are still off.`
    : back;
}

export function useHostActions({
  event,
  shown,
  dateUuid,
  list,
  onEventChange,
  onReload,
  onStay,
}: Options) {
  const announce = useAnnounce();
  const { slug } = event;
  const [asking, setAsking] = useState<HostAction | null>(null);
  const [sending, setSending] = useState(false);
  const sendingRef = useRef(false);
  const [failure, setFailure] = useState('');
  const [news, setNews] = useState('');
  /** The last action to be over with, whatever came of it. */
  const [ended, setEnded] = useState<HostAction | null>(null);

  const say = (text: string) => {
    setNews(text);
    announce(text);
  };

  // How often each date was written, and the event as a whole, to know a reload
  // that began before the last of those.
  const writesRef = useRef({ event: 0, dates: new Map<string, number>() });
  const wrote = (uuid?: string) => {
    const { dates } = writesRef.current;
    if (uuid) dates.set(uuid, (dates.get(uuid) ?? 0) + 1);
    else writesRef.current.event += 1;
  };

  /** Shows one date in the list as `now` has it, or all of them. */
  const toList = (now: EventDetail, uuid?: string) => {
    if (!list) return;
    const rows = uuid
      ? [findDate(now, uuid)]
      : [now.next_date, ...now.upcoming_dates, ...now.past_dates];
    for (const row of rows) if (row) list.patchRow(row.uuid, row);
    if (uuid && !rows[0]) list.removeRows(slug, uuid);
    list.cancelRows(now);
  };

  /** Loads the event again, for the list too. */
  const refresh = async (uuid: string) => {
    const { event: before, dates } = writesRef.current;
    const beforeDate = dates.get(uuid);
    const now = await onReload();
    if (!now || now === 'gone' || writesRef.current.event !== before) return now;
    if (dates.get(uuid) === beforeDate) toList(now, uuid);
    // Written to since, but its event may be off all the same.
    else if (now.status === 'cancelled') list?.cancelRows(now);
    return now;
  };

  /** An answer lists only some dates: this one has the date acted on and the one shown. */
  const withDates = async (now: EventDetail, uuid?: string): Promise<EventDetail> => {
    const missing = [uuid, shown?.uuid].find((one) => one && !findDate(now, one));
    if (!missing) return now;
    return (await eventsService.get(slug, missing).catch(() => null)) ?? now;
  };

  const ask = (action: HostAction) => {
    setNews('');
    setFailure('');
    setAsking(action);
  };
  const close = () => {
    if (!sendingRef.current) setAsking(null);
  };
  const stop = () => {
    sendingRef.current = false;
    setSending(false);
  };
  const fail = (text: string) => {
    stop();
    setFailure(text);
    announce(text, 'assertive');
  };
  const finish = (action: HostAction, text: string) => {
    stop();
    setAsking(null);
    setEnded(action);
    say(text);
  };

  const run = async () => {
    if (!asking || sendingRef.current) return;
    const { act, row } = asking;
    const uuid = row?.uuid;
    sendingRef.current = true;
    setSending(true);
    setFailure('');
    // The next date can be another one by the time there is an answer.
    if (shown && shown.uuid !== dateUuid) onStay(shown.uuid);

    let now: EventAnswer;
    let error: unknown = null;
    try {
      now = await send(slug, asking);
    } catch (e) {
      const text = hostActionErrorText(e);
      if (text) return fail(text);
      // It may have happened, or someone else was first: the event itself knows.
      error = e;
      now = await onReload();
    }
    if (now === 'gone') return finish(asking, 'This event isn’t available.');
    if (!now) {
      const state = act === 'cancel' ? 'cancelled' : 'back on';
      return fail(`We couldn’t confirm that it’s ${state}. Check your connection, then try again.`);
    }

    const known = await withDates(now, uuid);
    wrote(uuid);
    // Rows loaded past the first 60 are right still, but not after the whole event changed.
    onEventChange((e) => (uuid ? withLaterDates(known, e, uuid) : known));
    toList(known, uuid);
    const day = row && dayText(row, event, 'short');
    if (isDone(known, asking)) {
      // A list that leaves cancelled dates out no longer has it to change.
      if (act === 'restore') void list?.refresh();
      return finish(asking, outcome(known, asking));
    }
    if (uuid && !findDate(known, uuid)) return finish(asking, `${day} was taken off.`);
    if (isUnconfirmed(error)) {
      const still = act === 'cancel' ? 'still on' : 'still cancelled';
      return fail(`That didn’t go through, so it’s ${still}. Try again.`);
    }
    finish(asking, hostActionRefusal(error, act, day ?? 'This event'));
  };

  return {
    asking,
    ask,
    close,
    run: () => void run(),
    sending,
    failure,
    news,
    say,
    clearNews: () => setNews(''),
    ended,
    refresh,
    wrote,
  };
}

export type HostActions = ReturnType<typeof useHostActions>;

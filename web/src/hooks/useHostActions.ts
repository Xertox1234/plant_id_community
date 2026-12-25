/**
 * Cancelling an event or one of its dates, and putting it back on: one question
 * at a time, what became of it, and the page and the list behind it kept right.
 */
import { useEffect, useRef, useState } from 'react';
import { useAnnounce } from '../contexts/AnnouncerContext';
import { EventGone, eventsService } from '../services/eventsService';
import { dayText } from '../utils/eventDates';
import {
  hostActionErrorText,
  hostActionRefusal,
  isForbidden,
  isUnconfirmed,
} from '../utils/eventErrors';
import { findDate, withDate, withLaterDates } from '../utils/eventRows';
import type { EventAnswer, EventChange } from './useEvents';
import type { EventDateRow, EventDetail, EventsOutletContext } from '../types/events';

export interface HostAction {
  act: 'cancel' | 'restore';
  /** The date it is about, or null for the whole event. */
  row: EventDateRow | null;
}

/** What came of an action that is over with. */
export interface HostActionEnd {
  text: string;
  /** The date it put back on. */
  restored: string | null;
}

interface Options {
  event: EventDetail;
  /** The date on screen, and the one the address asks for. */
  shown: EventDateRow | null;
  /** Whether that date has ended. */
  over: boolean;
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

/** `unchecked` is a row of `event` that no answer had: it most likely is so. */
function outcome(
  event: EventDetail,
  { act, row }: HostAction,
  unchecked: EventDateRow | null
): string {
  if (act === 'cancel') {
    // Staff may have cancelled all of it meanwhile.
    const what = row && event.status === 'live' ? dayText(row, event, 'short') : event.title;
    return `${what} is cancelled.`;
  }
  if (row) {
    const back = `${dayText(row, event, 'short')} is back on.`;
    return unchecked ? `${back} Reload the page to check its times.` : back;
  }
  const back = `${event.title} is back on.`;
  if (!event.next_date) {
    return `${back} Its dates were cancelled on their own, so none is on yet.`;
  }
  const told = event.upcoming_dates.filter((one) => one.uuid !== unchecked?.uuid);
  let text = back;
  if (told.some((one) => one.cancelled)) {
    text += ' Dates cancelled on their own are still off.';
  } else if (event.upcoming_dates_count > told.length) {
    // Those not listed may be off as well.
    text += ' Any dates cancelled on their own stay off.';
  }
  if (unchecked) {
    const day = dayText(unchecked, event, 'short');
    text += ` We couldn’t check ${day}. Reload the page to see if it’s back on.`;
  }
  return text;
}

/** An event with the dates that matter to an action, as far as they are known. */
interface WithDates {
  now: EventAnswer;
  /** The date put back on that could not be looked up, and is shown as it most likely is. */
  unchecked: EventDateRow | null;
}

export function useHostActions({
  event,
  shown,
  over,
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
  /** The last action to be over with: the page says it, and finds a place for focus. */
  const [ended, setEnded] = useState<HostActionEnd | null>(null);
  const mountedRef = useRef(false);
  useEffect(() => {
    mountedRef.current = true;
    return () => {
      mountedRef.current = false;
    };
  }, []);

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

  /**
   * An answer lists only some dates: this gives one with the date acted on and the
   * one shown. A date is left out only if an answer that was asked for it lacks it.
   * `now` is null if nothing tells what became of the date acted on.
   */
  const withDates = async (
    now: EventDetail,
    { act, row }: HostAction,
    failed: boolean
  ): Promise<WithDates> => {
    const wanted = [row, shown?.uuid === row?.uuid ? null : shown].filter(
      (one) => one !== null && !findDate(now, one.uuid)
    ) as EventDateRow[];
    let unchecked: EventDateRow | null = null;
    if (!wanted.length) return { now, unchecked };
    const asked = wanted[0].uuid;
    const found: EventAnswer = await eventsService
      .get(slug, asked)
      .catch((e: unknown) => (e instanceof EventGone ? 'gone' : null));
    // The page has to find that out as well.
    if (found === 'gone') return { now: await onReload(), unchecked };

    let known = found ?? now;
    for (const one of wanted) {
      if (findDate(known, one.uuid) || (found && one.uuid === asked)) continue;
      const past = one.uuid === shown?.uuid && over;
      const isActedOn = one.uuid === row?.uuid;
      let as = one;
      if (known.status === 'cancelled') {
        as = { ...one, cancelled: one.cancelled || !past, can_restore: false };
      } else if (isActedOn && failed) {
        return { now: null, unchecked };
      } else if (isActedOn) {
        as = { ...one, cancelled: act === 'cancel', can_restore: act === 'cancel' };
        if (act === 'restore') unchecked = as;
      } else if (!row && act === 'restore' && !past && known.next_date) {
        // It most likely came back with its event.
        as = { ...one, cancelled: false };
        unchecked = as;
      }
      known = withDate(known, as, past);
    }
    return { now: known, unchecked };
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
  const finish = (text: string, restored: string | null = null) => {
    stop();
    setAsking(null);
    setNews(text);
    if (mountedRef.current) setEnded({ text, restored });
    else announce(text);
  };
  const gone = () => {
    stop();
    setAsking(null);
    announce('This event isn’t available.');
  };

  const run = async () => {
    if (!asking || sendingRef.current) return;
    const { act, row } = asking;
    const uuid = row?.uuid;
    sendingRef.current = true;
    setSending(true);
    setFailure('');
    // The same failure again would otherwise not be heard.
    announce('', 'assertive');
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
    if (now === 'gone') return gone();
    if (isForbidden(error)) return finish(hostActionRefusal(error, act, ''));

    const { now: known, unchecked } = now
      ? await withDates(now, asking, error !== null)
      : { now, unchecked: null };
    if (known === 'gone') return gone();
    if (!known) {
      const state = act === 'cancel' ? 'cancelled' : 'back on';
      return fail(`We couldn’t confirm that it’s ${state}. Check your connection, then try again.`);
    }

    wrote(uuid);
    // Rows loaded past the first 60 are right still, but not after the whole event changed.
    onEventChange((e) => (uuid ? withLaterDates(known, e, uuid) : known));
    toList(known, uuid);
    const day = row && dayText(row, event, 'short');
    if (isDone(known, asking)) {
      // A list that leaves cancelled dates out no longer has it to change.
      if (act === 'restore') void list?.refresh();
      return finish(outcome(known, asking, unchecked), act === 'restore' ? uuid : null);
    }
    if (uuid && !findDate(known, uuid)) return finish(`${day} was taken off.`);
    if (isUnconfirmed(error)) {
      const still = act === 'cancel' ? 'still on' : 'still cancelled';
      return fail(`That didn’t go through, so it’s ${still}. Try again.`);
    }
    finish(hostActionRefusal(error, act, day ?? 'This event'));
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

/**
 * The viewer's replies to an event's dates. A reply shows at once, for its own
 * date only, and goes back with a message if it is refused.
 */
import { useCallback, useEffect, useRef, useState } from 'react';
import { useAnnounce } from '../contexts/AnnouncerContext';
import { EventGone, EventRequestError, eventsService } from '../services/eventsService';
import { dayText } from '../utils/eventDates';
import { eventErrorText } from '../utils/eventErrors';
import { findDate } from '../utils/eventRows';
import type { EventAnswer } from './useEvents';
import type { EventDateRow, EventsOutletContext, EventSummary, Reply } from '../types/events';

interface Options {
  event: Pick<EventSummary, 'slug' | 'is_online' | 'all_day' | 'timezone' | 'city'>;
  /** The uuid of the date on screen. */
  shown: string | undefined;
  /** Changes that date in the event as it is by then. */
  onDateChange: (uuid: string, partial: Partial<EventDateRow>) => void;
  /** The list behind, if there is one: it hears what became of a date. */
  list?: EventsOutletContext | null;
  /** Its answer is for the list: null does where there is none. */
  onReload: () => Promise<EventAnswer>;
  /** Keeps the page on a date that is no longer the next one; absent where only that one shows. */
  onStay?: (uuid: string) => void;
}

interface Failure {
  /** Null once the date itself is gone: the message is for whichever shows. */
  date: string | null;
  /** The day it was for, by name. */
  day: string;
  text: string;
}

export function useEventReplies({ event, shown, onDateChange, list, onReload, onStay }: Options) {
  const announce = useAnnounce();
  const [sending, setSending] = useState<Record<string, Reply | null>>({});
  const [failure, setFailure] = useState<Failure | null>(null);
  const busyRef = useRef(new Set<string>());
  // Undefined after unmount too, when a late answer must not move the page.
  const shownRef = useRef(shown);
  useEffect(() => {
    shownRef.current = shown;
    return () => {
      shownRef.current = undefined;
    };
  }, [shown]);

  const settle = (uuid: string) => setSending(({ [uuid]: _done, ...rest }) => rest);

  const change = (uuid: string, partial: Partial<EventDateRow>) => {
    onDateChange(uuid, partial);
    list?.patchRow(uuid, partial);
  };

  /** Pressing the reply already given withdraws it. */
  const send = async (row: EventDateRow, pressed: Reply) => {
    const { uuid } = row;
    if (busyRef.current.has(uuid)) return;
    busyRef.current.add(uuid);
    const reply = row.my_reply === pressed ? null : pressed;
    setSending((prev) => ({ ...prev, [uuid]: reply }));
    setFailure(null);
    try {
      const { attending_count, my_reply } = await eventsService.reply(event.slug, uuid, reply);
      change(uuid, { attending_count, my_reply });
      settle(uuid);
    } catch (error) {
      // Before any reload, which must not show it as given.
      settle(uuid);
      await refuse(row, error);
    } finally {
      busyRef.current.delete(uuid);
    }
  };

  const refuse = async (row: EventDateRow, error: unknown) => {
    const { uuid } = row;
    const day = dayText(row, event, 'long');
    if (error instanceof EventGone) {
      const text = 'The date you replied to was taken off.';
      setFailure({ date: null, day, text });
      announce(text, 'assertive');
      const now = await onReload();
      // With no answer, the refusal is all there is to go by.
      if (now !== 'gone' && !(now && findDate(now, uuid))) list?.removeRows(event.slug, uuid);
      return;
    }
    const code = error instanceof EventRequestError ? error.code : undefined;
    // `not_live`: the whole event was cancelled.
    const closed = ['date_cancelled', 'date_over', 'not_live'].includes(code ?? '');
    const reason = eventErrorText(error);
    const text = closed ? reason : `Your reply was not saved. ${reason}`;
    setFailure({ date: uuid, day, text });
    const elsewhere = shownRef.current !== uuid;
    announce(elsewhere ? `${day}: ${text}` : text, 'assertive');
    if (!closed) return;
    if (!elsewhere) onStay?.(uuid);
    if (code === 'date_cancelled') change(uuid, { cancelled: true });
    const now = await onReload();
    if (code === 'not_live' && now && now !== 'gone') list?.cancelRows(now);
  };

  /** The row with the reply now being sent, if any. */
  const withReply = useCallback(
    (row: EventDateRow): EventDateRow =>
      row.uuid in sending ? { ...row, my_reply: sending[row.uuid] } : row,
    [sending]
  );

  const failureText =
    failure && (failure.date === null || failure.date === shown) ? failure.text : '';
  /** For a move to another date. A message about one date waits there for the reader. */
  const leaveDate = useCallback(() => setFailure((prev) => (prev?.date ? prev : null)), []);

  return { send, withReply, failure, failureText, refusedDate: failure?.date, leaveDate };
}

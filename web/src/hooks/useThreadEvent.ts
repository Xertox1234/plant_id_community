/**
 * The event of the forum thread on screen. The thread page reads its topic for
 * many reasons and at any time, so an answer can be older than a reply given
 * meanwhile, than a newer answer, or than the member now signed in. Held here,
 * apart from the thread, so that none of those undoes what the reader sees.
 */
import { useCallback, useEffect, useRef, useState } from 'react';
import { fetchThread } from '../services/forumService';
import { logger } from '../utils/logger';
import { useViewerId } from './useEvents';
import type { EventDateRow, ThreadEvent } from '../types/events';

interface Shown {
  topicId: number | null;
  /** Whose reply the event carries; see `account` below. */
  account: number;
  /** Read before the app knew who is signed in, and perhaps answered as to a guest. */
  isUnsure: boolean;
  event: ThreadEvent | null;
}

function patchNext(
  event: ThreadEvent | null,
  uuid: string,
  partial: Partial<EventDateRow>
): ThreadEvent | null {
  if (!event || event.status === 'removed' || event.next_date?.uuid !== uuid) return event;
  return { ...event, next_date: { ...event.next_date, ...partial } };
}

const withoutReply = (event: ThreadEvent | null): ThreadEvent | null =>
  event && event.status !== 'removed' && event.next_date
    ? patchNext(event, event.next_date.uuid, { my_reply: null })
    : event;

export function useThreadEvent(topicId: number | null) {
  const viewer = useViewerId();
  // Counts the accounts seen here. Finding out who was signed in all along is no
  // change: the session's cookies had already answered for that member, unless they
  // had expired (`isUnsure`).
  const [known, setKnown] = useState({ viewer, account: 0 });
  if (viewer !== undefined && viewer !== known.viewer) {
    setKnown({ viewer, account: known.account + (known.viewer === undefined ? 0 : 1) });
  }
  const { account } = known;
  const [shown, setShown] = useState<Shown | null>(null);

  const nowRef = useRef({ topicId, account, viewer });
  useEffect(() => {
    nowRef.current = { topicId, account, viewer };
  }, [topicId, account, viewer]);
  // One clock for the reads and the changes, to tell which came first.
  const clockRef = useRef(0);
  const shownReadRef = useRef(0);
  const changesRef = useRef<{ at: number; uuid: string; partial: Partial<EventDateRow> }[]>([]);

  /**
   * Call it as a read of the topic starts, and what it returns with the answer:
   * the topic's event, and its `for_member`.
   */
  const startEventRead = useCallback(() => {
    const at = ++clockRef.current;
    const { topicId: asked, account: asker, viewer: reader } = nowRef.current;
    return (event: ThreadEvent | null, forMember?: boolean) => {
      if (at < shownReadRef.current) return;
      shownReadRef.current = at;
      const since = changesRef.current.filter((change) => change.at > at);
      changesRef.current = since;
      setShown({
        topicId: asked,
        account: asker,
        // A guest has blocked no one, so no event for them is no event for anyone.
        isUnsure: reader === undefined && forMember === false && event !== null,
        event: since.reduce((e, { uuid, partial }) => patchNext(e, uuid, partial), event),
      });
    };
  }, []);

  /** Reads the topic again for its event alone, without counting a view. */
  const rereadEvent = useCallback(async () => {
    if (topicId === null || nowRef.current.topicId !== topicId) return;
    const showEvent = startEventRead();
    try {
      const fresh = await fetchThread(topicId, { peek: true });
      showEvent(fresh.event, fresh.for_member);
    } catch (error) {
      logger.warn('Could not read the event of a thread again', {
        component: 'useThreadEvent',
        error,
        context: { threadId: topicId },
      });
    }
  }, [topicId, startEventRead]);

  const changeDate = useCallback(
    (uuid: string, partial: Partial<EventDateRow>) => {
      // The answer to a reply another member sent.
      if (nowRef.current.account !== account) return;
      changesRef.current.push({ at: ++clockRef.current, uuid, partial });
      setShown((prev) => {
        if (!prev) return prev;
        const event = prev.account === account ? prev.event : withoutReply(prev.event);
        return { ...prev, account, event: patchNext(event, uuid, partial) };
      });
    },
    [account]
  );

  const current = shown?.topicId === topicId ? shown : null;
  // No event counts too: the one before may have blocked its host.
  const isForAnother = !!current && current.account !== account;
  // The session was renewed after the read, so another one is the member's.
  const isGuests = !!current?.isUnsure && typeof viewer === 'number';
  useEffect(() => {
    if (isForAnother || isGuests) void rereadEvent();
  }, [isForAnother, isGuests, account, rereadEvent]);

  return {
    event: (isForAnother ? withoutReply(current.event) : current?.event) ?? null,
    /** For the card's `key`: a reply being sent belongs to one member and thread. */
    eventKey: `${topicId}-${account}`,
    startEventRead,
    rereadEvent,
    changeDate,
  };
}

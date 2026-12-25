/** Picks the forum for an event's thread and starts it there. Open while mounted. */
import { useEffect, useId, useRef, useState, type FormEvent } from 'react';
import { CircleAlert } from 'lucide-react';
import Button from '../ui/Button';
import EventDialog from './EventDialog';
import ForumField from './ForumField';
import { useAnnounce } from '../../contexts/AnnouncerContext';
import type { EventAnswer } from '../../hooks/useEvents';
import { eventsService } from '../../services/eventsService';
import {
  isUnconfirmed,
  noThreadReason,
  threadErrorText,
  threadForumError,
  threadRefusal,
} from '../../utils/eventErrors';
import { NO_FORUM } from '../../utils/eventForm';
import type { EventDetail } from '../../types/events';

interface StartThreadDialogProps {
  slug: string;
  /** The slug of the forum picked to begin with, if any. */
  forum: string;
  onClose: () => void;
  onStarted: (event: EventDetail) => void;
  /** Brings the page's event up to date. */
  onReload: () => Promise<EventAnswer>;
  /** The event can have no thread, and why. */
  onRefused: (text: string) => void;
  /** Whether the host still has the event before them, with this dialog or without. */
  isShown: () => boolean;
}

export default function StartThreadDialog({
  slug,
  forum: picked,
  onClose,
  onStarted,
  onReload,
  onRefused,
  isShown,
}: StartThreadDialogProps) {
  const announce = useAnnounce();
  const id = useId();
  const [forum, setForum] = useState(picked);
  const [forumError, setForumError] = useState('');
  const [failure, setFailure] = useState('');
  const [sending, setSending] = useState(false);
  const sendingRef = useRef(false);
  const mountedRef = useRef(false);
  useEffect(() => {
    mountedRef.current = true;
    return () => {
      mountedRef.current = false;
    };
  }, []);

  const close = () => {
    if (!sendingRef.current) onClose();
  };
  const refuseForum = (text: string) => {
    setForumError(text);
    const picker = document.getElementById(id) as HTMLSelectElement | null;
    // Disabled while there is no list to pick from, and then it takes no focus.
    if (picker && !picker.disabled) picker.focus();
    else announce(text, 'assertive');
  };

  const start = async () => {
    try {
      const now = await eventsService.startThread(slug, forum);
      onStarted(now);
      // It had one already, which its host is not shown.
      const why = now.discussion ? null : noThreadReason(now);
      if (why && isShown()) onRefused(why);
    } catch (error) {
      // Another event's page by now, or another member's.
      if (!mountedRef.current) return;
      const wrongForum = threadForumError(error);
      if (wrongForum) {
        refuseForum(wrongForum);
        return;
      }
      const text = threadErrorText(error);
      if (!text || isUnconfirmed(error)) {
        // The page is out of date, or it may have started: the event itself knows.
        const now = await onReload();
        // Not `mountedRef`: the refresh itself can have closed this dialog.
        if (now === 'gone' || !isShown()) return;
        if (!text) {
          onRefused(threadRefusal(error));
          return;
        }
        const why = now && !now.discussion ? noThreadReason(now) : null;
        if (why) {
          onRefused(why);
          return;
        }
        // The page shows the thread in place of this dialog.
        if (now?.discussion && now.discussion.state !== 'available') return;
      }
      setFailure(text);
      announce(text, 'assertive');
    }
  };
  const submit = async (e: FormEvent) => {
    e.preventDefault();
    if (sendingRef.current) return;
    if (!forum) {
      refuseForum(NO_FORUM);
      return;
    }
    sendingRef.current = true;
    setSending(true);
    setFailure('');
    // The same failure again would otherwise not be heard.
    announce('', 'assertive');
    await start();
    sendingRef.current = false;
    setSending(false);
  };

  return (
    <EventDialog open title="Create a forum thread" onClose={close}>
      <form noValidate onSubmit={(e) => void submit(e)}>
        <p className="mt-2 text-body text-ink-2">
          It opens with your event’s name and description, and shows the event with its reply
          buttons.
        </p>
        <div className="mt-4">
          <ForumField
            id={id}
            value={forum}
            onChange={(next) => {
              // What is shown is what was sent.
              if (sending) return;
              setForum(next);
              setForumError('');
            }}
            error={forumError || undefined}
          />
        </div>
        {failure && (
          <p className="mt-4 flex items-start gap-1.5 text-body font-medium text-ink">
            <CircleAlert className="mt-0.5 h-4 w-4 flex-none text-error" aria-hidden="true" />
            {failure}
          </p>
        )}
        <div className="mt-6 flex flex-wrap justify-end gap-2">
          <Button
            variant="outline"
            className="min-h-11"
            aria-disabled={sending || undefined}
            onClick={close}
          >
            Back
          </Button>
          <Button type="submit" className="min-h-11" loading={sending} loadingText="Creating…">
            Create thread
          </Button>
        </div>
      </form>
    </EventDialog>
  );
}

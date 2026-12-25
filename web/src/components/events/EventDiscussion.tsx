/** Where an event's forum thread is: the way to it, to start one, or why it is not up. */
import type { ReactNode, Ref } from 'react';
import { Link } from 'react-router-dom';
import { ChevronRight, Clock, MessagesSquare, Plus } from 'lucide-react';
import Button from '../ui/Button';
import { THREAD_FAILED, threadFailureText } from '../../utils/eventErrors';
import type { Discussion, ThreadError } from '../../types/events';

const ROW =
  'flex min-h-14 w-full items-center gap-3 rounded-md border border-line-2 bg-surface-2 px-4 py-3 text-left focus:outline-none';
const PRESSABLE =
  'hover:bg-surface-3 focus-visible:ring-2 focus-visible:ring-secondary active:opacity-80';

function Lines({ title, children }: { title: string; children: ReactNode }) {
  return (
    <span className="min-w-0 flex-1 [overflow-wrap:anywhere]">
      <span className="block text-body font-semibold text-ink">{title}</span>{' '}
      <span className="block text-body-sm text-ink-2">{children}</span>
    </span>
  );
}

interface EventDiscussionProps {
  discussion: Discussion;
  /** Why the thread asked for with a new event was not started. */
  failure: ThreadError | null;
  onStart: () => void;
  /** What is shown, to give it focus once the dialog has closed. */
  ref?: Ref<HTMLElement>;
}

export default function EventDiscussion({
  discussion,
  failure,
  onStart,
  ref,
}: EventDiscussionProps) {
  if (discussion.state === 'open') {
    const { url, place, replies } = discussion;
    return (
      <Link ref={ref as Ref<HTMLAnchorElement>} to={url} className={`${ROW} ${PRESSABLE}`}>
        <MessagesSquare className="h-5 w-5 flex-none text-secondary" aria-hidden="true" />
        <Lines title="Talk about it in the forum">
          {place}, {replies.toLocaleString('en-US')} {replies === 1 ? 'reply' : 'replies'}
        </Lines>
        <ChevronRight className="h-4 w-4 flex-none text-ink-3" aria-hidden="true" />
      </Link>
    );
  }
  if (discussion.state !== 'available') {
    const pending = discussion.state === 'pending';
    const Icon = pending ? Clock : MessagesSquare;
    return (
      <div ref={ref as Ref<HTMLDivElement>} tabIndex={-1} className={ROW}>
        <Icon className="h-5 w-5 flex-none text-ink-3" aria-hidden="true" />
        <Lines title={pending ? 'Thread awaiting approval' : 'Thread hidden by a moderator'}>
          {pending
            ? 'A moderator checks it first. Only you see this. Your event is live.'
            : 'Only you see this. Your event is still live.'}
        </Lines>
      </div>
    );
  }
  if (failure) {
    return (
      <div className="rounded-md border border-error/35 bg-error/8 p-4">
        <p className="text-body font-semibold text-ink">{THREAD_FAILED}</p>
        <p className="mt-0.5 text-body text-ink-2">{threadFailureText(failure)}</p>
        <Button
          ref={ref as Ref<HTMLButtonElement>}
          size="sm"
          variant="outline"
          className="mt-3 min-h-11 sm:min-h-9 active:opacity-80"
          onClick={onStart}
        >
          Try again
        </Button>
      </div>
    );
  }
  return (
    <button
      ref={ref as Ref<HTMLButtonElement>}
      type="button"
      onClick={onStart}
      className={`${ROW} ${PRESSABLE}`}
    >
      <MessagesSquare className="h-5 w-5 flex-none text-secondary" aria-hidden="true" />
      <Lines title="Create a forum thread">Give people a place to ask questions</Lines>
      <Plus className="h-4 w-4 flex-none text-ink-3" aria-hidden="true" />
    </button>
  );
}

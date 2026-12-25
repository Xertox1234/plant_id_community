import { useEffect, useRef, useState } from 'react';
import Button from '../ui/Button';
import { SkeletonBlock, SkeletonStatus } from '../forum/ForumSkeleton';
import MemberName from './MemberName';
import type { useAttendees } from '../../hooks/useEvents';
import { useHeldFocus } from '../../hooks/useHeldFocus';

const FIRST = 6;

interface AttendeesProps {
  attendees: ReturnType<typeof useAttendees>;
  /** Everyone attending, those hidden from this viewer included. */
  count: number;
}

/** The names of those attending: six, then all that are loaded, then more pages. */
export default function Attendees({ attendees, count }: AttendeesProps) {
  const { people, error, moreFailed, hasMore, loadingMore, retrying, loadMore, retry } = attendees;
  const [expanded, setExpanded] = useState(false);
  const listRef = useRef<HTMLUListElement>(null);
  const shown = expanded ? people : people?.slice(0, FIRST);
  const length = shown?.length ?? 0;
  const folded = (people?.length ?? 0) - length;

  // A button may go once it has done its work, so focus moves on from it, to the
  // first name that was not there before. Null when no button has been pressed.
  const { heldRef, holder } = useHeldFocus();
  const emptyRef = useRef<HTMLParagraphElement>(null);
  const beforeRef = useRef<string[] | null>(null);
  useEffect(() => {
    const before = beforeRef.current;
    if (!before) return;
    const names = shown?.map((person) => person.username) ?? [];
    // The first page can be replaced while the next is awaited.
    if (loadingMore) beforeRef.current = names;
    if (loadingMore || retrying) return;
    beforeRef.current = null;
    if (!heldRef.current) return;
    const i = names.findIndex((name) => !before.includes(name));
    // Nothing new, as after a failure: focus stays, unless its button went.
    if (i < 0 && document.activeElement !== document.body) return;
    const row = listRef.current?.children[Math.max(i, 0)];
    const target = row?.querySelector('a') ?? (row as HTMLElement | undefined) ?? emptyRef.current;
    target?.focus({ preventScroll: true });
  });
  const awaitNames = () => {
    beforeRef.current = shown?.map((person) => person.username) ?? [];
  };

  const more = () => {
    if (loadingMore) return;
    awaitNames();
    if (folded > 0) setExpanded(true);
    else void loadMore();
  };

  const again = () => {
    awaitNames();
    retry();
  };

  const loading = !people && !error && !retrying;

  return (
    <div className="flex flex-col items-start">
      {loading && (
        <SkeletonStatus label="Loading who’s attending">
          {[24, 32, 28].map((width) => (
            <div key={width} className="flex min-h-11 items-center gap-2.5 sm:min-h-9">
              <SkeletonBlock rounded="pill" className="h-7 w-7 flex-none" />
              <SkeletonBlock className={width === 32 ? 'h-3.5 w-32' : 'h-3.5 w-24'} />
            </div>
          ))}
        </SkeletonStatus>
      )}
      {people?.length === 0 && (
        <p ref={emptyRef} tabIndex={-1} className="text-body text-ink-2 focus:outline-none">
          {count === 0 ? 'No one has said they’re attending yet.' : 'No names to show you here.'}
        </p>
      )}
      {length > 0 && (
        <ul ref={listRef} className="w-full">
          {shown?.map((person, i) => (
            // By position too: more than one can be "[deleted]".
            <li key={`${i}-${person.username}`} tabIndex={-1} className="focus:outline-none">
              <MemberName member={person} size="md" className="text-body text-ink" />
            </li>
          ))}
        </ul>
      )}
      {/* Always mounted, so a screen reader hears each failure. */}
      <p aria-live="polite" className={error ? 'mt-1 text-body text-ink-2' : 'sr-only'}>
        {error &&
          (moreFailed
            ? 'The rest didn’t load.'
            : people
              ? 'These names may be out of date.'
              : 'The names didn’t load.')}
      </p>
      {((error && !moreFailed) || retrying) && (
        <Button
          variant="outline"
          size="sm"
          className="mt-2 min-h-11"
          onClick={again}
          loading={retrying}
          loadingText="Loading…"
          {...holder}
        >
          Try again
        </Button>
      )}
      {(folded > 0 || hasMore) && (
        <button
          type="button"
          onClick={more}
          aria-disabled={loadingMore || undefined}
          {...holder}
          className="min-h-11 rounded-xs text-body-sm font-medium text-primary underline underline-offset-3 focus:outline-none focus-visible:ring-2 focus-visible:ring-secondary active:opacity-80"
        >
          {loadingMore
            ? 'Loading…'
            : moreFailed && folded === 0
              ? 'Try again'
              : hasMore
                ? 'Show more'
                : `Show ${folded} more`}
        </button>
      )}
    </div>
  );
}

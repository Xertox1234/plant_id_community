import { useEffect, useRef, useState } from 'react';
import Button from '../ui/Button';
import { SkeletonBlock, SkeletonStatus } from '../forum/ForumSkeleton';
import MemberName from './MemberName';
import type { useAttendees } from '../../hooks/useEvents';

const FIRST = 6;

interface AttendeesProps {
  attendees: ReturnType<typeof useAttendees>;
  /** Everyone attending, those hidden from this viewer included. */
  count: number;
}

/** The names of those attending: six, then all that are loaded, then more pages. */
export default function Attendees({ attendees, count }: AttendeesProps) {
  const { people, error, moreFailed, hasMore, loadingMore, loadMore, retry } = attendees;
  const [expanded, setExpanded] = useState(false);
  const listRef = useRef<HTMLUListElement>(null);
  const shown = expanded ? people : people?.slice(0, FIRST);
  const length = shown?.length ?? 0;
  const folded = (people?.length ?? 0) - length;

  // The button may go with the last page, so focus moves to the first new name.
  const seenRef = useRef<number | null>(null);
  useEffect(() => {
    if (error) seenRef.current = null;
    const seen = seenRef.current;
    if (seen === null || length <= seen) return;
    seenRef.current = null;
    const row = listRef.current?.children[seen];
    (row?.querySelector('a') ?? (row as HTMLElement | undefined))?.focus({ preventScroll: true });
  }, [length, error]);

  const more = () => {
    seenRef.current = length;
    if (folded > 0) setExpanded(true);
    else void loadMore();
  };

  if (!people && !error) {
    return (
      <SkeletonStatus label="Loading who’s attending">
        {[24, 32, 28].map((width) => (
          <div key={width} className="flex min-h-11 items-center gap-2.5 sm:min-h-9">
            <SkeletonBlock rounded="pill" className="h-7 w-7 flex-none" />
            <SkeletonBlock className={width === 32 ? 'h-3.5 w-32' : 'h-3.5 w-24'} />
          </div>
        ))}
      </SkeletonStatus>
    );
  }

  return (
    <div className="flex flex-col items-start">
      {people?.length === 0 && (
        <p className="text-body text-ink-2">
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
      {error && (
        <p className="mt-1 text-body text-ink-2">
          {moreFailed
            ? 'The rest didn’t load.'
            : people
              ? 'These names may be out of date.'
              : 'The names didn’t load.'}
        </p>
      )}
      {error && !moreFailed && (
        <Button variant="outline" size="sm" className="mt-2 min-h-11" onClick={retry}>
          Try again
        </Button>
      )}
      {(folded > 0 || hasMore) && (
        <button
          type="button"
          onClick={more}
          aria-disabled={loadingMore || undefined}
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

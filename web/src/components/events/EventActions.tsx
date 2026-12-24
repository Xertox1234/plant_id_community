import { useEffect, useRef, useState } from 'react';
import { CalendarPlus, Check, Flag, Link2 } from 'lucide-react';
import { useAnnounce } from '../../contexts/AnnouncerContext';

const ACTION =
  'inline-flex min-h-11 items-center gap-2 rounded-pill px-3 text-body font-medium text-ink-2 hover:bg-surface-2 hover:text-ink focus:outline-none focus-visible:ring-2 focus-visible:ring-secondary active:opacity-80';

interface EventActionsProps {
  /** Absent for a date that is over or cancelled. */
  calendarUrl?: string;
  link: string;
  /** Absent for a viewer who may not report the event. */
  onReport?: () => void;
}

export default function EventActions({ calendarUrl, link, onReport }: EventActionsProps) {
  const announce = useAnnounce();
  // Both hold the link they are about, so a change of date clears them.
  const [copied, setCopied] = useState<string | null>(null);
  const [refused, setRefused] = useState<string | null>(null);
  const timerRef = useRef<ReturnType<typeof setTimeout> | undefined>(undefined);
  const fieldRef = useRef<HTMLInputElement>(null);
  useEffect(() => () => clearTimeout(timerRef.current), []);
  useEffect(() => {
    if (refused) fieldRef.current?.focus();
  }, [refused]);

  const copy = async () => {
    try {
      await navigator.clipboard.writeText(link);
    } catch {
      setRefused(link);
      fieldRef.current?.focus();
      return;
    }
    setRefused(null);
    setCopied(link);
    announce('Link copied');
    clearTimeout(timerRef.current);
    timerRef.current = setTimeout(() => setCopied(null), 2500);
  };

  const done = copied === link;
  const CopyIcon = done ? Check : Link2;
  return (
    <div>
      <div className="-ml-3 flex flex-wrap gap-x-1">
        {calendarUrl && (
          <a href={calendarUrl} className={ACTION}>
            <CalendarPlus className="h-4 w-4" aria-hidden="true" />
            Add to calendar
          </a>
        )}
        <button type="button" onClick={() => void copy()} className={ACTION}>
          <CopyIcon className="h-4 w-4" aria-hidden="true" />
          {done ? 'Copied' : 'Copy link'}
        </button>
        {onReport && (
          <button type="button" onClick={onReport} className={ACTION}>
            <Flag className="h-4 w-4" aria-hidden="true" />
            Report
          </button>
        )}
      </div>
      {refused === link && (
        <label className="mt-2 block">
          <span className="mb-1.5 block text-body font-semibold text-ink">Link to this event</span>
          <input
            ref={fieldRef}
            readOnly
            value={link}
            onFocus={(e) => e.currentTarget.select()}
            className="min-h-11 w-full rounded-sm border border-line-2 bg-surface-2/60 px-3 py-2 text-body-lg text-ink focus:border-primary focus:outline-none focus:ring-2 focus:ring-primary/30 max-sm:text-base"
          />
        </label>
      )}
    </div>
  );
}

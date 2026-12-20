import { useCallback, useEffect, useRef, useState } from 'react';
import { AlertCircle, Check, X } from 'lucide-react';
import Button from '../ui/Button';
import { careLogQueue, type CareLogEvent } from '../../services/careLogQueue';
import { MyPlantGone, MyPlantsWriteError } from '../../services/myPlantsService';
import type { CareActivity } from '../../types/myPlants';

/** How long a failure stays up when nobody is hovering or focusing it. */
const CARE_FAILED_TOAST_MS = 8000;

const GONE_COPY = 'It may have been removed on another device.';
const CONNECTION_COPY = 'Check your connection and try again.';

type Notice =
  | { kind: 'held'; plantUuid: string; activity: CareActivity; name: string; id: number }
  | { kind: 'failed'; message: string; id: number };

let nextId = 1;

function heldNotice(): Notice | null {
  const held = careLogQueue.latestHeld();
  return held ? { kind: 'held', ...held, id: nextId++ } : null;
}

function failureMessage(error: unknown): string {
  if (error instanceof MyPlantGone) return GONE_COPY;
  if (error instanceof MyPlantsWriteError) return error.message;
  return CONNECTION_COPY;
}

const heldCopy = (activity: CareActivity, name: string) =>
  activity === 'watering' ? `Watered ${name}` : `Fed ${name}`;

interface CareLogToastProps {
  /** `dialog`: inside a modal panel (absolute, within its focus trap); `page`: fixed to the viewport. */
  placement?: 'dialog' | 'page';
}

/**
 * The care-log toast: "Watered Monstera · Undo" while the log is held, gone
 * the moment it is sent (there is no undo after that), and the failure if
 * sending fails. The `role="status"` region is always mounted and only its
 * content swaps, so each toast is announced. The failure's timer pauses
 * while the toast is hovered or holds focus.
 */
export default function CareLogToast({ placement = 'page' }: CareLogToastProps) {
  const [notice, setNotice] = useState<Notice | null>(heldNotice);
  const timerRef = useRef<ReturnType<typeof setTimeout> | null>(null);
  // Where focus was when the log was held (the Log button), so Undo can put it back.
  const returnFocusRef = useRef<HTMLElement | null>(null);

  useEffect(
    () =>
      careLogQueue.subscribe((event: CareLogEvent) => {
        if (event.type === 'held') {
          const active = document.activeElement;
          returnFocusRef.current = active instanceof HTMLElement ? active : null;
          setNotice({
            kind: 'held',
            plantUuid: event.plantUuid,
            activity: event.activity,
            name: event.name,
            id: nextId++,
          });
        } else if (event.type === 'failed') {
          setNotice({ kind: 'failed', message: failureMessage(event.error), id: nextId++ });
        } else {
          // sending, sent or undone: a held toast for it goes, since it can no longer
          // be undone (another held log may take its place).
          setNotice((current) =>
            current?.kind === 'held' &&
            current.plantUuid === event.plantUuid &&
            current.activity === event.activity
              ? heldNotice()
              : current
          );
        }
      }),
    []
  );

  const pause = useCallback(() => {
    if (timerRef.current) clearTimeout(timerRef.current);
    timerRef.current = null;
  }, []);
  const arm = useCallback(() => {
    pause();
    timerRef.current = setTimeout(() => setNotice(null), CARE_FAILED_TOAST_MS);
  }, [pause]);

  const failedId = notice?.kind === 'failed' ? notice.id : null;
  useEffect(() => {
    if (failedId === null) return;
    arm();
    return pause;
  }, [failedId, arm, pause]);

  const undo = () => {
    if (notice?.kind !== 'held') return;
    const back = returnFocusRef.current;
    careLogQueue.undo(notice.plantUuid, notice.activity);
    if (back?.isConnected) back.focus({ preventScroll: true });
  };

  const position =
    placement === 'dialog'
      ? 'pointer-events-none absolute inset-x-0 bottom-4 z-10 flex justify-center px-4'
      : 'pointer-events-none fixed inset-x-0 bottom-6 z-40 flex justify-center px-4';

  return (
    <div
      role="status"
      aria-live="polite"
      aria-atomic="true"
      className={notice ? position : 'sr-only'}
    >
      {notice && (
        <div
          key={notice.id}
          className="care-toast-in canopy-card pointer-events-auto flex max-w-md items-center gap-3 rounded-md py-2 pl-3 pr-2 shadow-2"
          onMouseEnter={notice.kind === 'failed' ? pause : undefined}
          onMouseLeave={notice.kind === 'failed' ? arm : undefined}
          onFocus={notice.kind === 'failed' ? pause : undefined}
          onBlur={(event) => {
            if (notice.kind !== 'failed') return;
            if (!event.currentTarget.contains(event.relatedTarget as Node | null)) arm();
          }}
        >
          {notice.kind === 'held' ? (
            <>
              <span
                aria-hidden="true"
                className="care-check-in grid h-7 w-7 flex-none place-items-center rounded-pill bg-primary text-on-primary"
              >
                <Check className="h-4 w-4" strokeWidth={2.5} />
              </span>
              <p className="min-w-0 flex-1 text-body text-ink [overflow-wrap:anywhere]">
                {heldCopy(notice.activity, notice.name)}
              </p>
              <Button variant="outline" size="sm" onClick={undo} className="min-h-11">
                Undo
              </Button>
            </>
          ) : (
            <>
              <AlertCircle aria-hidden="true" className="h-5 w-5 flex-none text-error" />
              <p className="min-w-0 flex-1 text-body text-ink">{notice.message}</p>
              <button
                type="button"
                aria-label="Dismiss"
                onClick={() => setNotice(null)}
                className="inline-flex min-h-11 min-w-11 items-center justify-center rounded-pill text-ink-3 hover:bg-surface-3 focus:outline-none focus-visible:ring-2 focus-visible:ring-secondary"
              >
                <X className="h-4 w-4" aria-hidden="true" />
              </button>
            </>
          )}
        </div>
      )}
    </div>
  );
}

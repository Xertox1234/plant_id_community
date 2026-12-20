/**
 * The web re-scan sheet, raised over the open plant's panel: centred, 560 px
 * wide at md and up, the whole screen below 768 px. It reads the allowance
 * once when it opens and renders the one running re-scan from `useRescan()`;
 * the upload and polling live in `rescanTracker`, so closing it never stops a
 * scan.
 *
 * The sheet is a layer over a modal panel that has its own document-level
 * Escape and Tab handling. Its own handler listens on `window` in the capture
 * phase and stops Escape and Tab there, so the panel never sees them: Escape
 * closes only the sheet and Tab wraps inside it. `useModalFocus` still moves
 * focus in on open and back to the Re-scan button on close.
 */
import { useCallback, useEffect, useId, useRef, useState, type ReactNode } from 'react';
import { createPortal } from 'react-dom';
import { AlertTriangle, CircleCheck, Scan, X } from 'lucide-react';
import Button from '../../ui/Button';
import PhotoSlots from './PhotoSlots';
import RescanResult, { SHEET_BODY, SHEET_FOOT } from './RescanResult';
import { useRescan } from '../../../hooks/useRescan';
import { useModalFocus } from '../../../hooks/useModalFocus';
import { useBodyScrollLock } from '../../../hooks/useBodyScrollLock';
import { rescanTracker, type RescanState } from '../../../services/rescanTracker';
import { ScanPhotoRejected, ScanRefused, scanJobService } from '../../../services/scanJobService';
import { isDefinitiveAnswer } from '../../../services/myPlantsService';
import { allowanceLine, diagnosisLine, refusalMessage } from '../../../utils/scanCopy';
import { prepareScanPhoto, ScanPhotoUnreadable } from '../../../utils/scanPhoto';

import type { ScanAllowance, ScanRole } from '../../../types/scans';

const DEFAULT_SLOW_AFTER_SECONDS = 45;
const BUSY_COPY = "Another scan is still running. Try again when it's done.";
const CANCEL_FAILED = "Couldn't cancel the check. Try again.";
const START_FAILED = "Couldn't start the check. Try again.";
const CHECK_FAILED = "We couldn't check your plant";

const FOCUSABLE =
  'a[href], button:not([disabled]), input:not([disabled]), select:not([disabled]), ' +
  'textarea:not([disabled]), [tabindex]:not([tabindex="-1"])';

type Photos = Partial<Record<ScanRole, Blob>>;

interface RescanSheetProps {
  plantUuid: string;
  plantName: string;
  onClose: () => void;
  onDecided: () => void;
  onGone: () => void;
}

/** An end state nobody can act on any more (ruling 9): left on open and on close. */
function isSpent(s: RescanState): boolean {
  return s.phase === 'refused' || s.phase === 'gone' || (s.phase === 'failed' && !s.canRetry);
}

/** A preview URL for a blob, revoked when it changes or on unmount. */
function usePreview(blob: Blob | undefined): string | null {
  const [url, setUrl] = useState<string | null>(null);
  useEffect(() => {
    if (!blob) {
      setUrl(null);
      return;
    }
    const next = URL.createObjectURL(blob);
    setUrl(next);
    return () => URL.revokeObjectURL(next);
  }, [blob]);
  return url;
}

function Spinner() {
  // Under reduced motion it is a still ring: the label carries the progress.
  return (
    <span
      aria-hidden="true"
      className="h-[18px] w-[18px] flex-none rounded-pill border-[2.5px] border-primary/25 border-t-primary motion-safe:animate-spin"
    />
  );
}

function Notice({ tone, children }: { tone: 'clay' | 'error'; children: ReactNode }) {
  const box =
    tone === 'clay'
      ? 'border-clay/30 bg-pollen/45 dark:bg-pollen/15'
      : 'border-error/30 bg-error/10';
  const icon = tone === 'clay' ? 'text-clay' : 'text-error';
  return (
    <div
      role={tone === 'error' ? 'alert' : 'status'}
      className={`flex flex-1 items-center gap-2.5 rounded-sm border px-3 py-2.5 text-body-sm font-semibold text-ink ${box}`}
    >
      <AlertTriangle aria-hidden="true" className={`h-[17px] w-[17px] flex-none ${icon}`} />
      <p>{children}</p>
    </div>
  );
}

export default function RescanSheet({
  plantUuid,
  plantName,
  onClose,
  onDecided,
  onGone,
}: RescanSheetProps) {
  const rescan = useRescan();
  const { phase } = rescan;
  const dialogRef = useRef<HTMLDivElement>(null);
  const titleRef = useRef<HTMLHeadingElement>(null);
  const titleId = useId();
  const [allowance, setAllowance] = useState<ScanAllowance | null>(null);
  // The sheet owns the chosen photos until Check (ruling 8) and keeps its own
  // copy through a cancel. On open it takes the tracker's held photos only when
  // the tracked scan is this plant's: after a cancel the tracker is idle and
  // cannot say whose photos it holds, so another plant's never pre-fill here.
  const [photos, setPhotos] = useState<Photos>(() => {
    const opened = rescanTracker.getState();
    return opened.phase !== 'idle' && opened.plantUuid === plantUuid
      ? rescanTracker.heldPhotos()
      : {};
  });
  const [preparing, setPreparing] = useState<Partial<Record<ScanRole, boolean>>>({});
  const [slotErrors, setSlotErrors] = useState<Partial<Record<ScanRole, string>>>({});
  const [cancelError, setCancelError] = useState('');
  // The latest choice per slot wins over a slower earlier one.
  const choiceRef = useRef<Partial<Record<ScanRole, number>>>({});
  const mountedRef = useRef(true);

  const onCloseRef = useRef(onClose);
  const onGoneRef = useRef(onGone);
  useEffect(() => {
    onCloseRef.current = onClose;
    onGoneRef.current = onGone;
  }, [onClose, onGone]);
  const close = useCallback(() => onCloseRef.current(), []);

  useModalFocus(true, dialogRef, close);
  useBodyScrollLock(true);

  // Escape and Tab are the sheet's alone while it is open (see the header).
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape') {
        e.stopPropagation();
        onCloseRef.current();
        return;
      }
      if (e.key !== 'Tab') return;
      e.stopPropagation();
      const dialog = dialogRef.current;
      if (!dialog) return;
      const focusables = Array.from(dialog.querySelectorAll<HTMLElement>(FOCUSABLE));
      if (focusables.length === 0) {
        e.preventDefault();
        return;
      }
      const first = focusables[0];
      const last = focusables[focusables.length - 1];
      const active = document.activeElement;
      const inside = active instanceof Node && dialog.contains(active);
      if (e.shiftKey && (active === first || !inside)) {
        e.preventDefault();
        last.focus();
      } else if (!e.shiftKey && (active === last || !inside)) {
        e.preventDefault();
        first.focus();
      }
    };
    window.addEventListener('keydown', onKey, true);
    return () => window.removeEventListener('keydown', onKey, true);
  }, []);

  // Open: read the allowance once, and leave an end state nobody can act on
  // (ruling 9). A finished scan decided elsewhere (the phone, a tile) starts fresh.
  useEffect(() => {
    mountedRef.current = true;
    const opened = rescanTracker.getState();
    if (isSpent(opened)) rescanTracker.forget();
    if (opened.phase === 'finished') {
      const { id } = opened.job;
      scanJobService
        .get(id)
        .then((job) => {
          if (job.decision !== 'undecided') rescanTracker.forget(id);
        })
        .catch((error: unknown) => {
          // A definitive answer (404: erased elsewhere or expired) means the
          // result is dead. Anything else is unknown: keep showing it.
          if (isDefinitiveAnswer(error)) rescanTracker.forget(id);
        });
    }
    scanJobService
      .allowance()
      .then((a) => {
        if (mountedRef.current) setAllowance(a);
      })
      .catch(() => {
        /* No allowance line; the server's answer to Check still wins. */
      });
    return () => {
      mountedRef.current = false;
      if (isSpent(rescanTracker.getState())) rescanTracker.forget();
    };
  }, []);

  const ours = rescan.phase !== 'idle' && rescan.plantUuid === plantUuid;
  // Only a scan actually running for another plant (or a phone's first scan)
  // holds this sheet. Another plant's finished or failed scan does not: Check
  // replaces it in the tracker, and an undecided one waits on the server as
  // that plant's dashed tile.
  const busyElsewhere = !ours && (rescan.phase === 'uploading' || rescan.phase === 'checking');
  // This plant's photo step is open: nothing tracked, or only another plant's end state.
  const free = rescan.phase === 'idle' || (!ours && !busyElsewhere);

  useEffect(() => {
    if (ours && phase === 'gone') onGoneRef.current();
  }, [ours, phase]);

  // A new check (or its end) clears an old Cancel failure.
  const jobId = 'job' in rescan ? rescan.job?.id : undefined;
  useEffect(() => {
    setCancelError('');
  }, [phase, jobId]);

  const choose = useCallback((role: ScanRole, blob: Blob | null) => {
    const token = (choiceRef.current[role] ?? 0) + 1;
    choiceRef.current[role] = token;
    setSlotErrors(({ [role]: _dropped, ...rest }) => rest);
    if (!blob) {
      setPreparing(({ [role]: _p, ...rest }) => rest);
      setPhotos(({ [role]: _old, ...rest }) => rest);
      return;
    }
    setPreparing((p) => ({ ...p, [role]: true }));
    prepareScanPhoto(blob as File)
      .then((prepared) => {
        if (!mountedRef.current || choiceRef.current[role] !== token) return;
        setPhotos((p) => ({ ...p, [role]: prepared }));
      })
      .catch((e: unknown) => {
        if (!mountedRef.current || choiceRef.current[role] !== token) return;
        setPhotos(({ [role]: _old, ...rest }) => rest);
        const message =
          e instanceof ScanPhotoUnreadable ? e.message : new ScanPhotoUnreadable().message;
        setSlotErrors((errs) => ({ ...errs, [role]: message }));
      })
      .finally(() => {
        if (!mountedRef.current || choiceRef.current[role] !== token) return;
        setPreparing(({ [role]: _p, ...rest }) => rest);
      });
  }, []);

  const problemPreview = usePreview(photos.problem);
  const slowAfter = allowance?.slow_after_seconds ?? DEFAULT_SLOW_AFTER_SECONDS;

  // The server said no to a photo: its message shows on that slot until the
  // owner replaces it (the slot still holds the very blob that was sent).
  const errors: Partial<Record<ScanRole, string>> = { ...slotErrors };
  if (ours && rescan.phase === 'failed' && rescan.error instanceof ScanPhotoRejected) {
    const sent = rescanTracker.heldPhotos();
    for (const [role, message] of Object.entries(rescan.error.byRole) as [ScanRole, string][]) {
      if (!errors[role] && photos[role] && photos[role] === sent[role]) errors[role] = message;
    }
  }

  // Which refusal, if any, holds Check off.
  let refusal: string | null = null;
  if (ours && rescan.phase === 'refused') {
    refusal = refusalMessage(rescan.refusal, allowance) ?? START_FAILED;
  } else if (allowance && free) {
    if (allowance.diagnose.remaining <= 0) {
      refusal = refusalMessage(new ScanRefused('allowance_exhausted'), allowance);
    } else if (!allowance.plant_id_available) {
      refusal = refusalMessage(new ScanRefused('plant_id_busy'), allowance);
    }
  }

  const isPreparing = Object.keys(preparing).length > 0;
  const canCheck =
    !busyElsewhere &&
    refusal === null &&
    Boolean(photos.problem) &&
    !isPreparing &&
    (free || (ours && rescan.phase === 'failed'));

  // A phase change can unmount the very control that was focused (Check,
  // Cancel, Change photos, Try again): focus would fall to <body> inside an
  // aria-modal dialog. Park it on the title, which is always there.
  useEffect(() => {
    const dialog = dialogRef.current;
    const active = document.activeElement;
    if (dialog && !(active instanceof Node && dialog.contains(active))) {
      titleRef.current?.focus();
    }
  }, [phase]);

  // One live region that stays mounted: readers announce a text change inside
  // it, but may skip a region that mounts already filled.
  let liveText = '';
  if (ours && rescan.phase === 'uploading') liveText = 'Uploading…';
  else if (ours && rescan.phase === 'checking') liveText = 'Checking your plant…';
  else if (ours && rescan.phase === 'finished') {
    liveText = `Health check: ${diagnosisLine(rescan.job)}`;
  }

  const check = () => {
    if (!canCheck) return;
    setSlotErrors({});
    void rescanTracker.start(plantUuid, photos, slowAfter);
  };

  // Leave a retryable failure for the photo step, keeping the photos it sent.
  const changePhotos = () => {
    setPhotos(rescanTracker.heldPhotos());
    setSlotErrors({});
    rescanTracker.forget();
  };

  const cancel = async () => {
    setCancelError('');
    try {
      await rescanTracker.cancel();
    } catch {
      if (mountedRef.current) setCancelError(CANCEL_FAILED);
    }
  };

  const checkButton = (
    <button
      type="button"
      onClick={check}
      aria-disabled={!canCheck}
      className={`inline-flex min-h-11 items-center justify-center gap-2 rounded-pill px-[22px] text-base font-bold transition-colors focus:outline-none focus-visible:ring-2 focus-visible:ring-secondary focus-visible:ring-offset-2 focus-visible:ring-offset-surface-3 md:ml-auto ${
        canCheck
          ? 'canopy-cta shadow-1 hover:shadow-2'
          : 'cursor-not-allowed bg-primary/25 text-ink-2'
      }`}
    >
      <Scan aria-hidden="true" className="h-[18px] w-[18px]" />
      Check
    </button>
  );

  const failedHard =
    ours &&
    rescan.phase === 'failed' &&
    rescan.canRetry &&
    !(rescan.error instanceof ScanPhotoRejected);

  let content: ReactNode;
  if (ours && rescan.phase === 'gone') {
    content = null;
  } else if (ours && rescan.phase === 'finished') {
    content = (
      <RescanResult
        job={rescan.job}
        plantName={plantName}
        fallbackPhoto={problemPreview}
        canRetry={rescan.canRetry && rescan.job.status === 'degraded'}
        onDecided={onDecided}
      />
    );
  } else if (ours && rescan.phase === 'checking') {
    content = (
      <div className={SHEET_BODY}>
        <div className="flex flex-col items-center px-2 pb-2.5 pt-16 text-center md:pt-7">
          {(rescan.job.cover_photo || problemPreview) && (
            <div className="mb-4 h-[84px] w-16 overflow-hidden rounded-sm shadow-1">
              <img
                src={rescan.job.cover_photo ?? problemPreview ?? undefined}
                alt=""
                className="h-full w-full object-cover"
              />
            </div>
          )}
          <p
            aria-hidden="true"
            className="flex items-center gap-2.5 text-lg font-semibold text-ink"
          >
            <Spinner />
            Checking your plant…
          </p>
          {rescan.slow && (
            <div className="mt-5 flex w-full flex-col gap-3.5 rounded-md border border-line bg-surface-3 px-4 py-3.5 text-left md:flex-row md:items-center">
              <p className="flex-1 text-body-sm text-ink-2">
                This scan is taking a little longer than usual.
              </p>
              <div className="grid grid-cols-2 gap-2 md:flex">
                <Button size="sm" onClick={() => rescanTracker.wait()} className="min-h-11 px-4">
                  Wait
                </Button>
                <Button
                  size="sm"
                  variant="outline"
                  onClick={() => void cancel()}
                  className="min-h-11 px-4"
                >
                  Cancel
                </Button>
              </div>
            </div>
          )}
          <p
            aria-live="polite"
            className={cancelError ? 'mt-3 text-body-sm text-error' : 'sr-only'}
          >
            {cancelError}
          </p>
        </div>
      </div>
    );
  } else if (failedHard) {
    content = (
      <>
        <div className={SHEET_BODY}>
          <div className="flex flex-col items-center px-2 pb-2.5 pt-16 text-center md:pt-7">
            <span className="mb-3 grid h-12 w-12 place-items-center rounded-pill bg-error/10">
              <AlertTriangle aria-hidden="true" className="h-6 w-6 text-error" />
            </span>
            <p role="alert" className="text-lg font-semibold text-ink">
              {rescan.job ? CHECK_FAILED : START_FAILED}
            </p>
          </div>
        </div>
        <div className={`${SHEET_FOOT} md:justify-end`}>
          <div className="grid grid-cols-2 gap-2.5 md:flex">
            <Button variant="outline" onClick={changePhotos} className="min-h-11 md:px-5">
              Change photos
            </Button>
            <Button onClick={() => void rescanTracker.retry()} className="min-h-11 md:px-[22px]">
              Try again
            </Button>
          </div>
        </div>
      </>
    );
  } else {
    // Choosing photos: idle, refused, uploading, a failure the slots answer, or
    // another plant's scan holding the tracker.
    const uploading = ours && rescan.phase === 'uploading';
    const percent = uploading ? Math.round(rescan.progress * 100) : 0;
    let footLead: ReactNode = null;
    if (busyElsewhere) footLead = <Notice tone="clay">{BUSY_COPY}</Notice>;
    else if (refusal) footLead = <Notice tone="clay">{refusal}</Notice>;
    else if (ours && rescan.phase === 'failed' && !(rescan.error instanceof ScanPhotoRejected)) {
      footLead = <Notice tone="error">{rescan.job ? CHECK_FAILED : START_FAILED}</Notice>;
    } else if (allowance) {
      footLead = (
        <p className="flex items-center gap-2 text-body-sm text-ink-2">
          <CircleCheck aria-hidden="true" className="h-4 w-4 flex-none text-ok" />
          {allowanceLine(allowance)}
        </p>
      );
    }
    content = (
      <>
        <div className={SHEET_BODY}>
          <PhotoSlots
            value={photos}
            onChange={choose}
            errors={errors}
            disabled={uploading}
            preparing={preparing}
          />
        </div>
        <div className={SHEET_FOOT}>
          {uploading ? (
            <div className="flex flex-1 flex-col gap-2">
              <p aria-hidden="true" className="flex items-center gap-2.5 font-semibold text-ink">
                <Spinner />
                Uploading…
              </p>
              <div
                role="progressbar"
                aria-label="Upload"
                aria-valuemin={0}
                aria-valuemax={100}
                aria-valuenow={percent}
                className="h-1.5 overflow-hidden rounded-pill bg-line-2/50"
              >
                <div
                  className="h-full rounded-pill bg-primary motion-safe:transition-[width] motion-safe:duration-200"
                  style={{ width: `${percent}%` }}
                />
              </div>
            </div>
          ) : (
            <>
              {footLead}
              {checkButton}
            </>
          )}
        </div>
      </>
    );
  }

  return createPortal(
    <div className="fixed inset-0 z-[60] flex justify-center md:items-center md:p-6">
      <div
        aria-hidden="true"
        className="absolute inset-0 bg-abyss/35"
        onClick={close}
        data-testid="rescan-dim"
      />
      <div
        ref={dialogRef}
        role="dialog"
        aria-modal="true"
        aria-labelledby={titleId}
        className="relative flex h-full w-full flex-col overflow-hidden bg-surface-2 text-ink md:h-auto md:max-h-[min(720px,calc(100dvh-3rem))] md:max-w-[560px] md:rounded-lg md:border md:border-line md:shadow-3"
      >
        <div className="flex items-start justify-between gap-3 px-[18px] pt-4 md:px-6 md:pt-[22px]">
          <h2
            id={titleId}
            ref={titleRef}
            tabIndex={-1}
            className="gt-h2 min-w-0 pt-1 text-ink focus:outline-none focus-visible:ring-2 focus-visible:ring-secondary [overflow-wrap:anywhere]"
          >
            Re-scanning {plantName}
          </h2>
          <button
            type="button"
            data-autofocus
            onClick={close}
            aria-label="Close"
            className="grid h-11 w-11 flex-none place-items-center rounded-pill border border-line-2 bg-surface-2 text-ink-2 transition-colors hover:bg-surface-3 hover:text-ink focus:outline-none focus-visible:ring-2 focus-visible:ring-secondary active:opacity-80"
          >
            <X aria-hidden="true" className="h-4 w-4" />
          </button>
        </div>
        <p role="status" aria-live="polite" className="sr-only">
          {liveText}
        </p>
        {content}
      </div>
    </div>,
    document.body
  );
}

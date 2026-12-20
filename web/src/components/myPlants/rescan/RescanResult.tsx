import { useState } from 'react';
import { AlertTriangle, Check } from 'lucide-react';
import Button from '../../ui/Button';
import PlantPhoto from '../PlantPhoto';
import { myPlantsService } from '../../../services/myPlantsService';
import { rescanTracker } from '../../../services/rescanTracker';
import { diagnosisLine } from '../../../utils/scanCopy';
import type { ScanJob } from '../../../types/scans';

interface RescanResultProps {
  job: ScanJob;
  plantName: string;
  /** A local preview of the Problem photo, shown when the job has no cover yet. */
  fallbackPhoto: string | null;
  /** Try again is offered (a degraded scan whose photos are still held). */
  canRetry: boolean;
  onDecided: () => void;
}

type Decision = 'kept' | 'dismissed';

// The sheet's body and footer bands, shared with RescanSheet.
export const SHEET_BODY =
  'min-h-0 flex-1 overflow-y-auto overscroll-contain px-[18px] py-4 md:px-6 md:pb-[22px] md:pt-[18px]';
export const SHEET_FOOT =
  'flex flex-col gap-3 border-t border-line bg-surface-3 px-[18px] pb-[max(1rem,env(safe-area-inset-bottom))] pt-3.5 md:flex-row md:items-center md:gap-3.5 md:px-6 md:py-3.5';

/**
 * The finished re-scan: its photo, "Health check" and the one-line verdict,
 * then Keep or Dismiss. Both lock while one request is in flight; a failure
 * keeps the result and says why.
 */
export default function RescanResult({
  job,
  plantName,
  fallbackPhoto,
  canRetry,
  onDecided,
}: RescanResultProps) {
  const [pending, setPending] = useState<Decision | null>(null);
  const [error, setError] = useState('');
  const line = diagnosisLine(job);
  const found = job.status === 'done' && job.result?.diagnosis?.state === 'found';

  const decide = async (decision: Decision) => {
    if (pending) return;
    setPending(decision);
    setError('');
    try {
      if (decision === 'kept') await myPlantsService.keepScan(job.id);
      else await myPlantsService.dismissScan(job.id);
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Something went wrong.');
      setPending(null);
      return;
    }
    rescanTracker.decided(job.id);
    onDecided();
  };

  return (
    <>
      <div className={SHEET_BODY}>
        <div className="flex flex-col gap-4 md:flex-row md:items-center md:gap-5">
          <div className="aspect-[6/5] w-full flex-none overflow-hidden rounded-md bg-surface-3 shadow-1 md:aspect-auto md:h-[150px] md:w-[120px]">
            <PlantPhoto src={job.cover_photo ?? fallbackPhoto} toneKey={job.id} eager />
          </div>
          <div className="min-w-0">
            <p className="text-body-sm font-semibold text-ink-3">Health check</p>
            <p className="mt-1.5 flex items-center gap-2.5 font-display text-[1.75rem] font-semibold leading-tight tracking-[-0.02em] text-ink [overflow-wrap:anywhere]">
              {found && (
                <AlertTriangle
                  aria-hidden="true"
                  className="h-[22px] w-[22px] flex-none text-clay"
                />
              )}
              {line}
            </p>
            <p className="mt-2 text-body-sm text-ink-3">
              Keep adds it to {plantName}&apos;s health over time.
            </p>
          </div>
        </div>
        <p aria-live="polite" className={error ? 'mt-4 text-body-sm text-error' : 'sr-only'}>
          {error}
        </p>
      </div>
      <div className={`${SHEET_FOOT} md:justify-end`}>
        {canRetry && (
          <Button
            variant="ghost"
            onClick={() => void rescanTracker.retry()}
            disabled={pending !== null}
            className="min-h-11 md:mr-auto"
          >
            Try again
          </Button>
        )}
        <div className="grid grid-cols-[1fr_1.4fr] gap-2.5 md:flex">
          <Button
            variant="outline"
            onClick={() => void decide('dismissed')}
            loading={pending === 'dismissed'}
            disabled={pending === 'kept'}
            className="min-h-11 md:px-5"
          >
            Dismiss
          </Button>
          <Button
            onClick={() => void decide('kept')}
            loading={pending === 'kept'}
            disabled={pending === 'dismissed'}
            className="min-h-11 gap-2 md:px-6"
          >
            <Check aria-hidden="true" className="h-[18px] w-[18px]" />
            Keep
          </Button>
        </div>
      </div>
    </>
  );
}

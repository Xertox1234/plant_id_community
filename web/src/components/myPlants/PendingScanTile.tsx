import { useState } from 'react';
import Button from '../ui/Button';
import PlantPhoto from './PlantPhoto';
import { myPlantsService } from '../../services/myPlantsService';
import { rescanTracker } from '../../services/rescanTracker';
import type { PendingScan } from '../../types/myPlants';

export type ScanDecision = 'kept' | 'dismissed';

interface PendingScanTileProps {
  /** Only what the tile shows: the panel builds this from a plant's `pending_rescans`. */
  scan: Pick<PendingScan, 'id' | 'cover_photo'>;
  /** "Re-scan of Monstera", or the scan's own plant name. */
  title: string;
  /** Called after the server accepted the decision. */
  onDecided: (scanId: string, decision: ScanDecision) => void;
}

/**
 * A finished scan waiting for Keep or Dismiss. Both buttons lock while one
 * request is in flight; a failure keeps the tile and says why.
 */
export default function PendingScanTile({ scan, title, onDecided }: PendingScanTileProps) {
  const [pending, setPending] = useState<ScanDecision | null>(null);
  const [error, setError] = useState('');

  const decide = async (decision: ScanDecision) => {
    if (pending) return;
    setPending(decision);
    setError('');
    try {
      if (decision === 'kept') await myPlantsService.keepScan(scan.id);
      else await myPlantsService.dismissScan(scan.id);
      // The web re-scan tracker may be holding this very scan (ruling 9).
      rescanTracker.forget(scan.id);
      onDecided(scan.id, decision);
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Something went wrong.');
      setPending(null);
    }
  };

  return (
    <div
      role="group"
      aria-label={title}
      className="flex gap-3 rounded-md border border-dashed border-warn/60 bg-surface-2 p-3"
    >
      <div className="h-16 w-16 flex-none overflow-hidden rounded-sm">
        <PlantPhoto src={scan.cover_photo} toneKey={scan.id} />
      </div>
      <div className="min-w-0 flex-1">
        <p className="line-clamp-2 text-body font-semibold text-ink [overflow-wrap:anywhere]">
          {title}
        </p>
        <div className="mt-2 flex flex-wrap gap-2">
          <Button
            size="sm"
            onClick={() => void decide('kept')}
            loading={pending === 'kept'}
            disabled={pending === 'dismissed'}
            className="min-h-11"
          >
            Keep
          </Button>
          <Button
            size="sm"
            variant="outline"
            onClick={() => void decide('dismissed')}
            loading={pending === 'dismissed'}
            disabled={pending === 'kept'}
            className="min-h-11"
          >
            Dismiss
          </Button>
        </div>
        <p aria-live="polite" className={error ? 'mt-2 text-body-sm text-error' : 'sr-only'}>
          {error}
        </p>
      </div>
    </div>
  );
}

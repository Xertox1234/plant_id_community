import { useId, useState } from 'react';
import { Check } from 'lucide-react';
import PendingScanTile, { type ScanDecision } from './PendingScanTile';
import PlantPhoto from './PlantPhoto';
import { myPlantsService } from '../../services/myPlantsService';
import type { HealthHistoryEntry, PendingRescan } from '../../types/myPlants';
import { COVER_PHOTO_ORDER, HEALTH_DOT, healthTone } from '../../utils/myPlantsLabels';

interface HealthHistoryProps {
  plantUuid: string;
  plantName: string;
  history: HealthHistoryEntry[];
  pendingRescans: PendingRescan[];
  onDecided: (scanId: string, decision: ScanDecision) => void;
}

const shortDate = (iso: string | null) =>
  iso ? new Date(iso).toLocaleDateString(undefined, { month: 'short', day: 'numeric' }) : '—';

/**
 * A scan's thumbnail: tries the scan's photo roles in COVER_PHOTO_ORDER
 * (whole, leaf, problem, flower) and falls back to the placeholder when none
 * loads, never a broken image.
 */
function ScanThumb({ scanUuid }: { scanUuid: string }) {
  const [index, setIndex] = useState(0);
  if (index >= COVER_PHOTO_ORDER.length) return <PlantPhoto src={null} toneKey={scanUuid} />;
  return (
    <img
      key={index}
      src={myPlantsService.scanPhotoUrl(scanUuid, COVER_PHOTO_ORDER[index])}
      alt=""
      loading="lazy"
      decoding="async"
      onError={() => setIndex((i) => i + 1)}
      className="block h-full w-full object-cover"
    />
  );
}

/**
 * "Health over time", newest first: re-scans the phone finished that wait
 * for Keep or Dismiss (dashed), then each recorded health, from a scan or
 * set by hand ("you").
 */
export default function HealthHistory({
  plantUuid,
  plantName,
  history,
  pendingRescans,
  onDecided,
}: HealthHistoryProps) {
  const headingId = useId();
  if (history.length === 0 && pendingRescans.length === 0) return null;

  return (
    <section aria-labelledby={headingId}>
      <h3 id={headingId} className="gt-h3 mb-2.5 text-ink">
        Health over time
      </h3>
      {pendingRescans.length > 0 && (
        <div className="mb-2 flex flex-col gap-2">
          {pendingRescans.map((r) => (
            <PendingScanTile
              key={r.scan_uuid}
              scan={{
                id: r.scan_uuid,
                cover_photo: myPlantsService.scanPhotoUrl(r.scan_uuid, COVER_PHOTO_ORDER[0]),
              }}
              title={`Re-scan of ${plantName}`}
              onDecided={onDecided}
            />
          ))}
        </div>
      )}
      <ul className="flex flex-col">
        {history.map((entry, i) => (
          <li
            key={entry.scan_uuid ?? `${plantUuid}-${entry.finished_at ?? i}`}
            className="flex items-center gap-3 border-t border-line py-2 first:border-t-0"
          >
            <div className="h-11 w-11 flex-none overflow-hidden rounded-sm">
              {entry.source === 'scan' && entry.scan_uuid ? (
                <ScanThumb scanUuid={entry.scan_uuid} />
              ) : (
                <div
                  aria-hidden="true"
                  className="grid h-full w-full place-items-center text-abyss/70"
                  style={{ background: 'var(--gt-tile-sage)' }}
                >
                  <Check className="h-4 w-4" />
                </div>
              )}
            </div>
            <div className="min-w-0 flex-1">
              <p className="text-body-sm text-ink-3">
                {shortDate(entry.finished_at)} · {entry.source === 'scan' ? 'scan' : 'you'}
              </p>
              <p className="flex items-center gap-1.5 text-body text-ink">
                <span
                  aria-hidden="true"
                  className={`h-2 w-2 flex-none rounded-pill ${HEALTH_DOT[healthTone(entry.status)]}`}
                />
                {entry.label || 'Unknown'}
              </p>
            </div>
          </li>
        ))}
      </ul>
    </section>
  );
}

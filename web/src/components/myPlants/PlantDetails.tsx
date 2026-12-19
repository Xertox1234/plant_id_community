import { useEffect, useId, useRef, useState } from 'react';
import { Droplets, Sun, Thermometer } from 'lucide-react';
import Button from '../ui/Button';
import ConfirmDialog from '../ui/ConfirmDialog';
import { DANGER_BUTTON_CLASS } from '../ui/dangerButton';
import AboutSection from './AboutSection';
import HealthHistory from './HealthHistory';
import HealthPicker from './HealthPicker';
import ScheduleSection from './ScheduleSection';
import { myPlantsService } from '../../services/myPlantsService';
import {
  HAND_HEALTH,
  type HandHealth,
  type MyPlantDetail,
  type PlantConditions,
  type PlantHealth,
} from '../../types/myPlants';
import type { RunWrite, WriteOutcome } from './plantWrite';

interface PlantDetailsProps {
  plant: MyPlantDetail;
  name: string;
  runWrite: RunWrite;
  /** Remove the plant (the panel navigates away on success). */
  onRemove: () => Promise<WriteOutcome>;
  /** A scan decision landed: reload the detail and the list. */
  onScanDecided: () => void;
  /** A layer (picker, confirm) opened or closed over the panel. */
  onLayer: (layer: string, open: boolean) => void;
}

const range = (min: number | null, max: number | null, unit: string) => {
  if (min !== null && max !== null) return `${min}–${max} ${unit}`;
  const one = min ?? max;
  return one === null ? '' : `${one} ${unit}`;
};

function Likes({ conditions }: { conditions: PlantConditions | null }) {
  const headingId = useId();
  if (!conditions) return null;
  const items = [
    { key: 'light', icon: Sun, label: 'Light', value: conditions.light.trim() },
    {
      key: 'temp',
      icon: Thermometer,
      label: 'Temp',
      value: range(conditions.temp_min_c, conditions.temp_max_c, '°C'),
    },
    {
      key: 'humidity',
      icon: Droplets,
      label: 'Humidity',
      value: range(conditions.humidity_min, conditions.humidity_max, '%'),
    },
  ].filter((item) => item.value);
  if (items.length === 0) return null;

  return (
    <section aria-labelledby={headingId}>
      <h3 id={headingId} className="gt-h3 mb-2.5 text-ink">
        Likes
      </h3>
      <dl className="grid grid-cols-[repeat(auto-fit,minmax(8rem,1fr))] gap-2">
        {items.map(({ key, icon: Icon, label, value }) => (
          <div key={key} className="rounded-md border border-line bg-surface-2 px-3 py-2">
            <dt className="flex items-center gap-1.5 text-body-sm text-ink-3">
              <Icon aria-hidden="true" className="h-3.5 w-3.5" />
              {label}
            </dt>
            <dd className="text-body font-medium text-ink">{value}</dd>
          </div>
        ))}
      </dl>
    </section>
  );
}

/**
 * The panel's right column below the name: health (picker and the last
 * scan's summary), Likes, Health over time, Schedule, About and Remove. Each
 * section shows its own failure inline; a plant gone from the server is the
 * panel's business (`runWrite`).
 */
export default function PlantDetails({
  plant,
  name,
  runWrite,
  onRemove,
  onScanDecided,
  onLayer,
}: PlantDetailsProps) {
  const [pickedHealth, setPickedHealth] = useState<HandHealth | null>(null);
  const [healthError, setHealthError] = useState('');
  const [confirming, setConfirming] = useState(false);
  const [removing, setRemoving] = useState(false);
  const [removeError, setRemoveError] = useState('');

  const onLayerRef = useRef(onLayer);
  useEffect(() => {
    onLayerRef.current = onLayer;
  }, [onLayer]);
  useEffect(() => {
    onLayerRef.current('confirm', confirming);
  }, [confirming]);
  useEffect(() => () => onLayerRef.current('confirm', false), []);

  // The chosen health shows at once; the server's comes back with the reload.
  const picked = HAND_HEALTH.find((h) => h.value === pickedHealth);
  const health: PlantHealth = picked
    ? { ...plant.health, status: picked.value, label: picked.label, source: 'manual', summary: '' }
    : plant.health;

  const pickHealth = async (status: HandHealth) => {
    setPickedHealth(status);
    setHealthError('');
    const outcome = await runWrite(() => myPlantsService.setHealth(plant.uuid, status));
    setPickedHealth(null);
    if (!outcome.ok) setHealthError(outcome.message);
  };

  const remove = async () => {
    setConfirming(false);
    setRemoving(true);
    setRemoveError('');
    const outcome = await onRemove();
    if (!outcome.ok) {
      setRemoving(false);
      setRemoveError(outcome.message);
    }
  };

  return (
    <div className="flex flex-col gap-6">
      <div>
        <HealthPicker
          health={health}
          onPick={(s) => void pickHealth(s)}
          onOpenChange={(open) => onLayer('health', open)}
        />
        <p aria-live="polite" className={healthError ? 'mt-2 text-body-sm text-error' : 'sr-only'}>
          {healthError}
        </p>
        {health.source === 'scan' && health.summary && (
          <p className="mt-3 rounded-md bg-surface-3 px-3 py-2 text-body text-ink-2">
            {health.summary}
          </p>
        )}
      </div>

      <Likes conditions={plant.conditions} />

      <HealthHistory
        plantUuid={plant.uuid}
        plantName={name}
        history={plant.health_history}
        pendingRescans={plant.pending_rescans}
        onDecided={onScanDecided}
      />

      <ScheduleSection
        care={plant.care}
        save={(body) => runWrite(() => myPlantsService.setSchedule(plant.uuid, body))}
      />

      <AboutSection
        name={plant.common_name}
        notes={plant.notes}
        save={(body) => runWrite(() => myPlantsService.edit(plant.uuid, body))}
        onLayer={onLayer}
      />

      <div className="border-t border-line pt-4">
        <Button
          variant="outline"
          onClick={() => setConfirming(true)}
          loading={removing}
          className={`min-h-11 ${DANGER_BUTTON_CLASS}`}
        >
          Remove plant
        </Button>
        <p aria-live="polite" className={removeError ? 'mt-2 text-body-sm text-error' : 'sr-only'}>
          {removeError}
        </p>
      </div>

      <ConfirmDialog
        open={confirming}
        title={`Remove ${name}?`}
        message="Its photos and scans are erased with it. This can’t be undone."
        confirmLabel="Remove"
        onConfirm={() => void remove()}
        onCancel={() => setConfirming(false)}
      />
    </div>
  );
}

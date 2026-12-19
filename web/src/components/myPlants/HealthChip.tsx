import { ChevronDown } from 'lucide-react';
import type { PlantHealth } from '../../types/myPlants';
import { healthTone, type HealthTone } from '../../utils/myPlantsLabels';

const DOT: Record<HealthTone, string> = {
  ok: 'bg-ok',
  warn: 'bg-warn',
  bad: 'bg-berry',
  unknown: 'bg-ink-3',
};

interface HealthChipProps {
  health: PlantHealth;
  /** Given, the chip is a button (the panel's health picker); else plain text (inside a card link). */
  onClick?: () => void;
}

/**
 * A plant's health: a status dot and the server's label, rendered as sent.
 * Inside a card it must not be interactive (the card is already a link).
 */
export default function HealthChip({ health, onClick }: HealthChipProps) {
  const label = health.label || 'Unknown';
  const dot = (
    <span
      aria-hidden="true"
      className={`h-2 w-2 flex-none rounded-pill ${DOT[healthTone(health.status)]}`}
    />
  );

  if (!onClick) {
    return (
      <span className="inline-flex items-center gap-1.5 text-meta font-medium text-ink-2">
        {dot}
        {label}
      </span>
    );
  }

  return (
    <button
      type="button"
      onClick={onClick}
      aria-label={`Health: ${label}. Set health`}
      className="inline-flex min-h-11 items-center gap-1.5 rounded-pill border border-line bg-surface-2/60 px-3 text-body-sm font-medium text-ink transition-colors hover:border-line-2 hover:bg-surface-2 focus:outline-none focus-visible:ring-2 focus-visible:ring-secondary active:opacity-80"
    >
      {dot}
      {label}
      <ChevronDown aria-hidden="true" className="h-3.5 w-3.5 text-ink-3" />
    </button>
  );
}

import type { ReactNode } from 'react';
import { Minus, Plus } from 'lucide-react';

interface IntervalStepperProps {
  /** "Water every": also the group's accessible name. */
  label: string;
  icon: ReactNode;
  value: number;
  min: number;
  max: number;
  /** The server's interval, not one the owner set: shows "suggested". */
  suggested: boolean;
  onChange: (next: number) => void;
}

const stepButton =
  'grid h-11 w-11 flex-none place-items-center rounded-pill text-ink transition-colors hover:bg-surface-3 focus:outline-none focus-visible:ring-2 focus-visible:ring-secondary active:bg-line aria-disabled:cursor-not-allowed aria-disabled:text-ink-3 aria-disabled:hover:bg-transparent';

const days = (n: number) => (n === 1 ? '1 day' : `${n} days`);

/**
 * "Water every [−] 7 days [+]", clamped to [min, max]. A limit button stays
 * focusable (`aria-disabled`, not `disabled`), so holding focus on − while
 * the value runs down to 1 does not drop focus out of the panel. The value
 * changes in place: no travel, it is clicked many times in a row.
 */
export default function IntervalStepper({
  label,
  icon,
  value,
  min,
  max,
  suggested,
  onChange,
}: IntervalStepperProps) {
  const atMin = value <= min;
  const atMax = value >= max;
  return (
    <div role="group" aria-label={label} className="flex min-h-11 items-center gap-3">
      <span aria-hidden="true" className="flex-none text-ink-3">
        {icon}
      </span>
      <span className="min-w-0 flex-1 text-body text-ink">
        {label}
        {suggested && (
          <span className="ml-2 rounded-pill bg-surface-3 px-2 py-0.5 text-micro font-medium text-ink-2">
            suggested
          </span>
        )}
      </span>
      <div className="flex flex-none items-center rounded-pill border border-line bg-surface-2">
        <button
          type="button"
          aria-label="Fewer days"
          aria-disabled={atMin}
          onClick={() => {
            if (!atMin) onChange(Math.max(min, value - 1));
          }}
          className={stepButton}
        >
          <Minus aria-hidden="true" className="h-4 w-4" />
        </button>
        <span
          aria-live="polite"
          className="min-w-[4.5rem] text-center text-body font-semibold tabular-nums text-ink"
        >
          {days(value)}
        </span>
        <button
          type="button"
          aria-label="More days"
          aria-disabled={atMax}
          onClick={() => {
            if (!atMax) onChange(Math.min(max, value + 1));
          }}
          className={stepButton}
        >
          <Plus aria-hidden="true" className="h-4 w-4" />
        </button>
      </div>
    </div>
  );
}

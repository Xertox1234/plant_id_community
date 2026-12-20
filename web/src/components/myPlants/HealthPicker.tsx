import { useEffect, useId, useRef, useState } from 'react';
import { Check } from 'lucide-react';
import HealthChip from './HealthChip';
import { HAND_HEALTH, type HandHealth, type PlantHealth } from '../../types/myPlants';
import { HEALTH_DOT, healthTone } from '../../utils/myPlantsLabels';

interface HealthPickerProps {
  health: PlantHealth;
  onPick: (status: HandHealth) => void;
  /** Told when the picker opens and closes, so the panel's Escape leaves it alone. */
  onOpenChange?: (open: boolean) => void;
}

/**
 * The panel's health chip, which opens "How is it doing?" with the four
 * hand-set choices, the current one marked. A choice closes the picker at
 * once and the chip shows it while it saves. Escape or a click outside
 * closes it and returns focus to the chip. Opens in place: no travel.
 */
export default function HealthPicker({ health, onPick, onOpenChange }: HealthPickerProps) {
  const [open, setOpen] = useState(false);
  const chipWrapRef = useRef<HTMLDivElement>(null);
  const pickerRef = useRef<HTMLDivElement>(null);
  const titleId = useId();

  const onOpenChangeRef = useRef(onOpenChange);
  useEffect(() => {
    onOpenChangeRef.current = onOpenChange;
  }, [onOpenChange]);
  useEffect(() => {
    onOpenChangeRef.current?.(open);
  }, [open]);
  // Closed by unmount (the plant changed): the panel must not keep thinking it is open.
  useEffect(() => () => onOpenChangeRef.current?.(false), []);

  const close = (refocus: boolean) => {
    setOpen(false);
    if (refocus) chipWrapRef.current?.querySelector('button')?.focus();
  };

  useEffect(() => {
    if (!open) return;
    pickerRef.current
      ?.querySelector<HTMLElement>('[aria-pressed="true"], button')
      ?.focus({ preventScroll: true });
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape') {
        setOpen(false);
        chipWrapRef.current?.querySelector('button')?.focus();
      }
    };
    const onDown = (e: MouseEvent) => {
      const target = e.target as Node;
      if (!pickerRef.current?.contains(target) && !chipWrapRef.current?.contains(target)) {
        setOpen(false);
      }
    };
    document.addEventListener('keydown', onKey);
    document.addEventListener('mousedown', onDown);
    return () => {
      document.removeEventListener('keydown', onKey);
      document.removeEventListener('mousedown', onDown);
    };
  }, [open]);

  return (
    <div className="relative">
      <div ref={chipWrapRef} className="inline-flex">
        <HealthChip health={health} onClick={() => setOpen((o) => !o)} />
      </div>
      {open && (
        <div
          ref={pickerRef}
          role="group"
          aria-labelledby={titleId}
          className="absolute left-0 top-full z-20 mt-2 w-64 rounded-md border border-line bg-surface-2 p-2 shadow-2"
        >
          <p id={titleId} className="px-2 pb-1 pt-1 text-body-sm font-semibold text-ink-2">
            How is it doing?
          </p>
          <ul>
            {HAND_HEALTH.map((choice) => {
              const current = choice.value === health.status;
              return (
                <li key={choice.value}>
                  <button
                    type="button"
                    aria-pressed={current}
                    onClick={() => {
                      close(true);
                      if (!current) onPick(choice.value);
                    }}
                    className="flex min-h-11 w-full items-center gap-2.5 rounded-sm px-2 text-left text-body text-ink transition-colors hover:bg-surface-3 focus:outline-none focus-visible:ring-2 focus-visible:ring-secondary aria-pressed:font-semibold"
                  >
                    <span
                      aria-hidden="true"
                      className={`h-2 w-2 flex-none rounded-pill ${HEALTH_DOT[healthTone(choice.value)]}`}
                    />
                    <span className="flex-1">{choice.label}</span>
                    {current && <Check aria-hidden="true" className="h-4 w-4 text-primary" />}
                  </button>
                </li>
              );
            })}
          </ul>
        </div>
      )}
    </div>
  );
}

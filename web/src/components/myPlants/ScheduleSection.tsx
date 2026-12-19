import { useCallback, useEffect, useId, useRef, useState } from 'react';
import { Bell, Droplet, Leaf } from 'lucide-react';
import IntervalStepper from './IntervalStepper';
import type { PlantCare } from '../../types/myPlants';
import type { WriteOutcome } from './plantWrite';

const STEPPER_DEBOUNCE_MS = 600;
const WATERING_DAYS_RANGE = [1, 60] as const;
const FERTILIZING_DAYS_RANGE = [7, 180] as const;

type ScheduleBody = {
  watering_days?: number;
  fertilizing_days?: number;
  reminders_enabled?: boolean;
};

/**
 * A stepper's value while the owner is changing it. The draft wins over the
 * server value from the first click until the debounced write has settled
 * (and, on success, the reload with it), so a reload that lands meanwhile
 * cannot snap the number back under the owner's finger. A failed write drops
 * the draft, which restores the server's value. A change still waiting when
 * the panel closes is sent then, not dropped.
 */
function useDebouncedInterval(server: number | null, send: (value: number) => Promise<void>) {
  const [draft, setDraft] = useState<number | null>(null);
  const timerRef = useRef<ReturnType<typeof setTimeout> | null>(null);
  const waitingRef = useRef<number | null>(null);
  const seqRef = useRef(0);
  const sendRef = useRef(send);
  useEffect(() => {
    sendRef.current = send;
  }, [send]);

  const flush = useCallback(async () => {
    timerRef.current = null;
    const value = waitingRef.current;
    waitingRef.current = null;
    if (value === null) return;
    const seq = ++seqRef.current;
    await sendRef.current(value);
    // A newer click since: its own write will settle the draft.
    if (seq === seqRef.current && timerRef.current === null) setDraft(null);
  }, []);

  const change = useCallback(
    (value: number) => {
      setDraft(value);
      waitingRef.current = value;
      if (timerRef.current) clearTimeout(timerRef.current);
      timerRef.current = setTimeout(() => void flush(), STEPPER_DEBOUNCE_MS);
    },
    [flush]
  );

  useEffect(
    () => () => {
      if (timerRef.current) {
        clearTimeout(timerRef.current);
        void flush();
      }
    },
    [flush]
  );

  return [draft ?? server, change] as const;
}

interface ScheduleSectionProps {
  care: PlantCare;
  save: (body: ScheduleBody) => Promise<WriteOutcome>;
}

/**
 * "Schedule": Water every (1–60), Fertilize every (7–180, only when set),
 * each marked "suggested" until the owner changes it, and the Reminders
 * switch. A failed write restores the value and says why under the section.
 */
export default function ScheduleSection({ care, save }: ScheduleSectionProps) {
  const headingId = useId();
  const hintId = useId();
  const [error, setError] = useState('');
  const [reminders, setReminders] = useState<boolean | null>(null);

  const send = useCallback(
    async (body: ScheduleBody) => {
      setError('');
      const outcome = await save(body);
      if (!outcome.ok) setError(outcome.message);
    },
    [save]
  );

  const [water, setWater] = useDebouncedInterval(care.watering_days, (v) =>
    send({ watering_days: v })
  );
  const [feed, setFeed] = useDebouncedInterval(care.fertilizing_days, (v) =>
    send({ fertilizing_days: v })
  );

  const remindersOn = reminders ?? care.reminders_enabled;
  const toggleReminders = async () => {
    if (reminders !== null) return; // one change at a time
    const next = !care.reminders_enabled;
    setReminders(next);
    await send({ reminders_enabled: next });
    setReminders(null);
  };

  return (
    <section aria-labelledby={headingId}>
      <h3 id={headingId} className="gt-h3 mb-2 text-ink">
        Schedule
      </h3>
      <div className="flex flex-col gap-1">
        {water !== null && (
          <IntervalStepper
            label="Water every"
            icon={<Droplet className="h-4 w-4" />}
            value={water}
            min={WATERING_DAYS_RANGE[0]}
            max={WATERING_DAYS_RANGE[1]}
            suggested={!care.edited_by_owner}
            onChange={setWater}
          />
        )}
        {feed !== null && (
          <IntervalStepper
            label="Fertilize every"
            icon={<Leaf className="h-4 w-4" />}
            value={feed}
            min={FERTILIZING_DAYS_RANGE[0]}
            max={FERTILIZING_DAYS_RANGE[1]}
            suggested={!care.edited_by_owner}
            onChange={setFeed}
          />
        )}
        <div className="flex min-h-11 items-center gap-3">
          <Bell aria-hidden="true" className="h-4 w-4 flex-none text-ink-3" />
          <div className="min-w-0 flex-1">
            <p className="text-body text-ink">Reminders</p>
            <p id={hintId} className="text-body-sm text-ink-3">
              Reminders go to your phone.
            </p>
          </div>
          <button
            type="button"
            role="switch"
            aria-checked={remindersOn}
            aria-label="Reminders"
            aria-describedby={hintId}
            onClick={() => void toggleReminders()}
            className="grid h-11 w-14 flex-none place-items-center rounded-pill focus:outline-none focus-visible:ring-2 focus-visible:ring-secondary"
          >
            <span
              aria-hidden="true"
              className={`relative h-6 w-11 rounded-pill transition-colors ${
                remindersOn ? 'bg-primary' : 'bg-line-2'
              }`}
            >
              <span
                className={`absolute left-0.5 top-0.5 h-5 w-5 rounded-pill bg-surface shadow-1 motion-safe:transition-transform ${
                  remindersOn ? 'translate-x-5' : 'translate-x-0'
                }`}
              />
            </span>
          </button>
        </div>
      </div>
      <p aria-live="polite" className={error ? 'mt-2 text-body-sm text-error' : 'sr-only'}>
        {error}
      </p>
    </section>
  );
}

import { useId, useState } from 'react';
import { Check, Droplet, Leaf } from 'lucide-react';
import { useLogCare } from '../../hooks/useLogCare';
import type { MyPlantCard, NextTask, PlantCare } from '../../types/myPlants';
import { dueLabel, everyLabel } from '../../utils/myPlantsDates';
import { taskTypeLabel } from '../../utils/myPlantsLabels';

interface PlantActionsProps {
  plant: MyPlantCard;
  /** The detail's schedule; null until the detail has loaded. */
  care: PlantCare | null;
  name: string;
}

const earliest = (tasks: NextTask[], type: string) =>
  tasks
    .filter((t) => t.task_type === type)
    .sort((a, b) => a.scheduled_date.localeCompare(b.scheduled_date))[0];

/**
 * The panel's left column under the photo: **Log watering** and "Next care".
 * Logging is held 5 s in the shared queue (Undo in the toast); while held or
 * sending the button stays focusable but inert (`aria-disabled`) and its
 * drop becomes a filled check. Feeding is logged from the Care page, as on
 * the phone. Other task types (repotting, pruning) are listed without a button.
 */
export default function PlantActions({ plant, care, name }: PlantActionsProps) {
  const { log, pending } = useLogCare();
  const [now] = useState(() => new Date());
  const headingId = useId();
  const watering = pending(plant.uuid, 'watering');

  const water = earliest(plant.next_tasks, 'watering');
  const feed = earliest(plant.next_tasks, 'fertilizing');
  const others = plant.next_tasks
    .filter((t) => t.task_type !== 'watering' && t.task_type !== 'fertilizing')
    .sort((a, b) => a.scheduled_date.localeCompare(b.scheduled_date));

  const rows = [
    { key: 'water', icon: Droplet, verb: 'Water', task: water, days: care?.watering_days ?? null },
    {
      key: 'feed',
      icon: Leaf,
      verb: 'Fertilize',
      task: feed,
      days: care?.fertilizing_days ?? null,
    },
  ].filter((row) => row.task || row.days !== null);

  return (
    <div className="flex flex-col gap-4">
      <button
        type="button"
        aria-disabled={watering}
        onClick={() => {
          if (!watering) log(plant.uuid, 'watering', name);
        }}
        className="canopy-cta inline-flex min-h-11 w-full items-center justify-center gap-2 rounded-pill px-4 py-2 text-base font-semibold shadow-1 transition-colors focus:outline-none focus-visible:ring-2 focus-visible:ring-secondary focus-visible:ring-offset-2 focus-visible:ring-offset-surface aria-disabled:cursor-default"
      >
        {watering ? (
          <span
            aria-hidden="true"
            className="care-check-in grid h-5 w-5 place-items-center rounded-pill bg-on-primary text-primary"
          >
            <Check className="h-3.5 w-3.5" strokeWidth={3} />
          </span>
        ) : (
          <Droplet aria-hidden="true" className="h-5 w-5" />
        )}
        Log watering
      </button>

      {(rows.length > 0 || others.length > 0) && (
        <section aria-labelledby={headingId}>
          <h3 id={headingId} className="mb-1.5 text-body-sm font-semibold text-ink-2">
            Next care
          </h3>
          <ul className="flex flex-col rounded-md border border-line bg-surface-2">
            {rows.map(({ key, icon: Icon, verb, task, days }) => (
              <li
                key={key}
                className="flex items-center gap-2 border-t border-line px-3 py-2.5 first:border-t-0"
              >
                <Icon aria-hidden="true" className="h-4 w-4 flex-none text-ink-3" />
                <span className="text-body font-medium text-ink">{verb}</span>
                <span className="text-body text-ink">
                  {task ? `· ${dueLabel(task.scheduled_date, now)}` : ''}
                </span>
                <span className="ml-auto text-body-sm text-ink-3">{everyLabel(days)}</span>
              </li>
            ))}
            {others.map((task) => (
              <li
                key={task.uuid}
                className="flex items-center gap-2 border-t border-line px-3 py-2.5 first:border-t-0"
              >
                <span className="h-4 w-4 flex-none" aria-hidden="true" />
                <span className="text-body text-ink-2">
                  {taskTypeLabel(task.task_type)} · {dueLabel(task.scheduled_date, now)}
                </span>
              </li>
            ))}
          </ul>
        </section>
      )}
    </div>
  );
}

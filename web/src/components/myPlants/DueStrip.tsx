import { useId } from 'react';
import { Link } from 'react-router-dom';
import { CalendarClock, ChevronRight, Droplet, Sprout } from 'lucide-react';
import type { DueTodayTask } from '../../types/myPlants';
import { plantCount, taskTypeLabel } from '../../utils/myPlantsLabels';

interface DueStripProps {
  due: DueTodayTask[];
}

interface Row {
  type: string;
  plants: Map<string, string>;
}

/** One row per task type, in the order the server lists them; each plant counted once. */
function group(due: DueTodayTask[]): Row[] {
  const rows = new Map<string, Row>();
  for (const task of due) {
    const row = rows.get(task.task_type) ?? { type: task.task_type, plants: new Map() };
    row.plants.set(task.plant_uuid, task.plant_name);
    rows.set(task.task_type, row);
  }
  return [...rows.values()];
}

function TypeIcon({ type }: { type: string }) {
  const Icon = type === 'watering' ? Droplet : type === 'fertilizing' ? Sprout : CalendarClock;
  return <Icon className="h-5 w-5" aria-hidden="true" />;
}

/**
 * "Needs care today": "Water 2 plants" over "Monstera · Peace lily", each row
 * going to the Care page. Renders nothing when nothing is due.
 */
export default function DueStrip({ due }: DueStripProps) {
  const headingId = useId();
  if (due.length === 0) return null;

  return (
    <section aria-labelledby={headingId}>
      <h2 id={headingId} className="gt-h3 mb-2.5 text-ink">
        Needs care today
      </h2>
      <ul className="flex flex-col gap-2">
        {group(due).map((row) => (
          <li key={row.type}>
            <Link
              to="/my-plants/care"
              className="flex min-h-14 items-center gap-3 rounded-lg bg-primary px-4 py-3 text-on-primary shadow-1 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-secondary active:opacity-85 motion-safe:transition-opacity"
            >
              <span className="grid h-10 w-10 flex-none place-items-center rounded-sm bg-on-primary/15">
                <TypeIcon type={row.type} />
              </span>
              <span className="min-w-0 flex-1">
                <span className="block text-body-lg font-semibold">
                  {`${taskTypeLabel(row.type)} ${plantCount(row.plants.size)}`}
                </span>
                <span className="block truncate text-body-sm opacity-85">
                  {[...row.plants.values()].join(' · ')}
                </span>
              </span>
              <ChevronRight className="h-4 w-4 flex-none opacity-80" aria-hidden="true" />
            </Link>
          </li>
        ))}
      </ul>
    </section>
  );
}

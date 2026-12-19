import type { MouseEvent } from 'react';
import { Link } from 'react-router-dom';
import { useMorphNavigate } from '../../hooks/useMorphNavigate';
import HealthChip from './HealthChip';
import PlantPhoto from './PlantPhoto';
import type { MyPlantCard } from '../../types/myPlants';

interface PlantCardProps {
  plant: MyPlantCard;
  /** This plant's panel is open: its photo gives up the transition name to the panel's. */
  open: boolean;
}

/**
 * A grid card: 4:3 photo, name, scientific name (italic, two lines at most)
 * and the health chip. The photo carries `plant-{uuid}` as its view
 * transition name so it morphs into the panel; while the panel is open the
 * name lives there instead, since one name may sit on one element only. The
 * name is mirrored in `data-vt-name` because jsdom drops it from `style`.
 */
export default function PlantCard({ plant, open }: PlantCardProps) {
  const morphTo = useMorphNavigate();
  const vtName = open ? undefined : `plant-${plant.uuid}`;
  const to = `/my-plants/${plant.uuid}`;

  // A plain left click opens the panel inside a View Transition; a modified or
  // middle click keeps the link's own behaviour (new tab, new window).
  const onClick = (e: MouseEvent<HTMLAnchorElement>) => {
    if (e.defaultPrevented || e.button !== 0) return;
    if (e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return;
    e.preventDefault();
    morphTo(to);
  };
  const name = plant.common_name || plant.scientific_name;

  return (
    <Link
      to={to}
      onClick={onClick}
      className="canopy-card block h-full rounded-md shadow-1 hover:border-line-2 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-secondary active:opacity-80 motion-safe:transition-[translate,border-color,opacity] motion-safe:duration-150 motion-safe:hover:-translate-y-0.5"
    >
      <div
        className="plant-photo-vt aspect-[4/3] overflow-hidden"
        style={vtName ? { viewTransitionName: vtName } : undefined}
        data-vt-name={vtName}
      >
        <PlantPhoto src={plant.photo_url} toneKey={plant.uuid} />
      </div>
      <div className="px-3 pb-3 pt-2.5">
        <h3 className="line-clamp-2 font-display text-lead font-semibold leading-tight tracking-tight text-ink [overflow-wrap:anywhere]">
          {name}
        </h3>
        {plant.scientific_name && plant.scientific_name !== name && (
          <p className="mt-0.5 line-clamp-2 text-meta italic text-ink-3 [overflow-wrap:anywhere]">
            {plant.scientific_name}
          </p>
        )}
        <div className="mt-2">
          <HealthChip health={plant.health} />
        </div>
      </div>
    </Link>
  );
}

/**
 * The open plant, as a nested route over the My Plants grid (`/my-plants/:plantUuid`).
 * At md and up a centred panel over the dimmed grid (photo and actions on the
 * left, name, health and sections on the right); below md a full-screen sheet.
 *
 * The photo box carries `plant-{uuid}` as its view-transition name, which the
 * card gives up while this is open, so the photo morphs between them. It
 * shows the list's card at once (the navigation commits before the detail
 * loads), then the detail. Task 5 fills the `actions` and `details` regions.
 */
import { useCallback, useEffect, useId, useRef } from 'react';
import { useOutletContext, useParams } from 'react-router-dom';
import { X } from 'lucide-react';
import Button from '../../components/ui/Button';
import HealthChip from '../../components/myPlants/HealthChip';
import PlantPhoto from '../../components/myPlants/PlantPhoto';
import { SkeletonBlock } from '../../components/forum/ForumSkeleton';
import { useBodyScrollLock } from '../../hooks/useBodyScrollLock';
import { useModalFocus } from '../../hooks/useModalFocus';
import { useMorphNavigate } from '../../hooks/useMorphNavigate';
import { usePlantDetail } from '../../hooks/useMyPlants';
import type { MyPlantsOutletContext } from '../../types/myPlants';

const GONE_COPY = 'It may have been removed on another device.';
const CONNECTION_COPY = 'Check your connection and try again.';

/** The grid card linking to this plant, so focus can go back to it. */
function cardLink(uuid: string): HTMLElement | undefined {
  const href = `/my-plants/${uuid}`;
  return Array.from(document.querySelectorAll<HTMLAnchorElement>('a[href]')).find(
    (a) => a.getAttribute('href') === href
  );
}

export default function PlantPanel() {
  const { plantUuid = '' } = useParams();
  const morphTo = useMorphNavigate();
  const { reloadList, plants } = useOutletContext<MyPlantsOutletContext>();
  const { data, gone, error, reload } = usePlantDetail(plantUuid);
  const dialogRef = useRef<HTMLDivElement>(null);
  const titleId = useId();

  const close = useCallback(() => morphTo('/my-plants'), [morphTo]);

  useModalFocus(true, dialogRef, close);
  useBodyScrollLock(true);

  // Declared after useModalFocus, so this cleanup runs after its restore: on a
  // direct load the restore target is <body>, and the card is the right place.
  useEffect(
    () => () => {
      cardLink(plantUuid)?.focus();
    },
    [plantUuid]
  );

  useEffect(() => {
    if (gone) void reloadList();
  }, [gone, reloadList]);

  const plant = gone ? null : (data ?? plants.find((p) => p.uuid === plantUuid) ?? null);
  const vtName = plant ? `plant-${plant.uuid}` : undefined;
  const name = plant ? plant.common_name.trim() || plant.scientific_name : '';

  let left = null;
  let right;
  if (gone) {
    right = (
      <div className="flex flex-col items-start gap-4 pr-12">
        <h2 id={titleId} className="gt-h2 text-ink">
          Plant not found
        </h2>
        <p className="text-body text-ink-2">{GONE_COPY}</p>
        <Button variant="outline" onClick={close} className="min-h-11">
          Back
        </Button>
      </div>
    );
  } else {
    left = (
      <div className="flex flex-col gap-4 p-4">
        <div
          className="plant-photo-vt aspect-[4/3] overflow-hidden rounded-lg bg-surface-3"
          style={vtName ? { viewTransitionName: vtName } : undefined}
          data-vt-name={vtName}
        >
          {plant && <PlantPhoto src={plant.photo_url} toneKey={plant.uuid} />}
        </div>
        <div data-region="actions" className="plant-panel-rest" />
      </div>
    );
    right = (
      <div className="flex flex-col p-5 md:border-l md:border-line md:px-7 md:py-6">
        {plant ? (
          <>
            <h2 id={titleId} className="gt-h2 pr-12 text-ink [overflow-wrap:anywhere]">
              {name}
            </h2>
            {plant.scientific_name && plant.scientific_name !== name && (
              <p className="mt-1 text-body-sm italic text-ink-3 [overflow-wrap:anywhere]">
                {plant.scientific_name}
              </p>
            )}
            <div className="mt-3">
              <HealthChip health={plant.health} />
            </div>
          </>
        ) : (
          <>
            <h2 id={titleId} className="sr-only">
              Loading plant
            </h2>
            <SkeletonBlock className="h-7 w-2/3" />
            <SkeletonBlock className="mt-2 h-4 w-1/2" />
            <SkeletonBlock rounded="pill" className="mt-4 h-6 w-28" />
          </>
        )}
        {error && !data && (
          <div
            role="alert"
            className="mt-5 rounded-md border border-error/30 bg-error/10 px-4 py-3 text-ink"
          >
            <p>{CONNECTION_COPY}</p>
            <Button variant="outline" onClick={() => void reload()} className="mt-3 min-h-11">
              Retry
            </Button>
          </div>
        )}
        <div data-region="details" className="plant-panel-rest mt-6" />
      </div>
    );
  }

  return (
    <div className="plant-panel-vt fixed inset-0 z-50 flex justify-center md:items-center md:p-6">
      <div
        data-testid="plant-panel-dim"
        aria-hidden="true"
        className="absolute inset-0 bg-abyss/70"
        onClick={close}
      />
      <div
        ref={dialogRef}
        role="dialog"
        aria-modal="true"
        aria-labelledby={titleId}
        className="relative flex h-full w-full flex-col overflow-hidden bg-surface-2 md:h-auto md:max-h-[min(680px,calc(100dvh-3rem))] md:max-w-[860px] md:rounded-xl md:shadow-3"
      >
        {/* Only this inner box scrolls, so the close button (its sibling) stays
            in reach on the full-screen sheet however far the content scrolls. */}
        <div
          data-testid="plant-panel-scroll"
          className={`min-h-0 flex-1 overflow-y-auto overscroll-contain ${
            left ? 'md:grid md:grid-cols-[380px_minmax(0,1fr)]' : 'p-5 md:p-7'
          }`}
        >
          {left}
          {right}
        </div>
        <button
          type="button"
          data-autofocus
          onClick={close}
          aria-label="Close"
          className="absolute right-3 top-3 grid h-11 w-11 place-items-center rounded-pill bg-surface-2/90 text-ink shadow-1 transition-colors hover:bg-surface-3 focus:outline-none focus-visible:ring-2 focus-visible:ring-secondary active:opacity-80 md:right-4 md:top-4"
        >
          <X aria-hidden="true" className="h-5 w-5" />
        </button>
      </div>
    </div>
  );
}

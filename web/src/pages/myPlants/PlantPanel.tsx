/**
 * The open plant, as a nested route over the My Plants grid (`/my-plants/:plantUuid`).
 * At md and up a centred panel over the dimmed grid (photo and actions on the
 * left, name, health and sections on the right); below md a full-screen sheet.
 *
 * The photo box carries `plant-{uuid}` as its view-transition name, which the
 * card gives up while this is open, so the photo morphs between them. It
 * shows the list's card at once (the navigation commits before the detail
 * loads), then the detail. The `actions` region (Log watering, Next care) and
 * the `details` region (health, Likes, history, Schedule, About, Remove) are
 * keyed on the plant, so nothing typed or open carries over to another plant.
 *
 * Writes go through `runWrite`: success reloads the detail and the list; a
 * `MyPlantGone` from any write shows the gone state; any other failure is the
 * section's own inline message. Escape closes an open picker or the Remove
 * question first, never the panel under it.
 */
import { useCallback, useEffect, useId, useRef, useState } from 'react';
import { useNavigate, useOutletContext, useParams } from 'react-router-dom';
import { X } from 'lucide-react';
import Button from '../../components/ui/Button';
import HealthChip from '../../components/myPlants/HealthChip';
import PlantPhoto from '../../components/myPlants/PlantPhoto';
import PlantActions from '../../components/myPlants/PlantActions';
import PlantDetails from '../../components/myPlants/PlantDetails';
import RescanSheet from '../../components/myPlants/rescan/RescanSheet';
import CareLogToast from '../../components/myPlants/CareLogToast';
import type { RunWrite, WriteOutcome } from '../../components/myPlants/plantWrite';
import { SkeletonBlock } from '../../components/forum/ForumSkeleton';
import { useBodyScrollLock } from '../../hooks/useBodyScrollLock';
import { useModalFocus } from '../../hooks/useModalFocus';
import { useMorphNavigate } from '../../hooks/useMorphNavigate';
import { usePlantDetail } from '../../hooks/useMyPlants';
import { careLogQueue } from '../../services/careLogQueue';
import { rescanTracker } from '../../services/rescanTracker';
import { MyPlantGone, MyPlantsWriteError, myPlantsService } from '../../services/myPlantsService';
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
  const { reloadList, reloadScans, plants } = useOutletContext<MyPlantsOutletContext>();
  const navigate = useNavigate();
  const { data, gone: loadGone, error, reload } = usePlantDetail(plantUuid);
  // A write that found the plant gone (the detail itself may still load).
  const [goneUuid, setGoneUuid] = useState<string | null>(null);
  const gone = loadGone || goneUuid === plantUuid;
  const dialogRef = useRef<HTMLDivElement>(null);
  const titleId = useId();
  const goneTitleRef = useRef<HTMLHeadingElement>(null);
  // Layers open over the panel (health picker, Remove question): Escape is theirs.
  const layersRef = useRef(new Set<string>());

  const close = useCallback(() => morphTo('/my-plants'), [morphTo]);
  const closeUnlessLayered = useCallback(() => {
    if (layersRef.current.size === 0) close();
  }, [close]);
  const onLayer = useCallback((layer: string, open: boolean) => {
    if (open) layersRef.current.add(layer);
    else layersRef.current.delete(layer);
  }, []);

  useModalFocus(true, dialogRef, closeUnlessLayered);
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

  // The gone state replaces the panel's content, including the Re-scan button a
  // closing sheet returns focus to. When focus is left outside the dialog,
  // park it on the gone heading.
  useEffect(() => {
    if (!gone) return;
    const dialog = dialogRef.current;
    if (dialog && !dialog.contains(document.activeElement)) goneTitleRef.current?.focus();
  }, [gone]);

  const failure = useCallback(
    (e: unknown): WriteOutcome => {
      if (e instanceof MyPlantGone) {
        setGoneUuid(plantUuid);
        return { ok: false, message: '' };
      }
      return { ok: false, message: e instanceof MyPlantsWriteError ? e.message : CONNECTION_COPY };
    },
    [plantUuid]
  );

  const runWrite = useCallback<RunWrite>(
    async (op) => {
      try {
        await op();
      } catch (e) {
        return failure(e);
      }
      await Promise.all([reload(), reloadList()]);
      return { ok: true, message: '' };
    },
    [failure, reload, reloadList]
  );

  const removePlant = useCallback(async (): Promise<WriteOutcome> => {
    try {
      await myPlantsService.remove(plantUuid);
    } catch (e) {
      // The plant is still there, so a log held for it is still wanted.
      return failure(e);
    }
    // Only now: a log held or sending for it would fail ("removed on another device").
    careLogQueue.plantRemoved(plantUuid);
    void reloadList();
    void navigate('/my-plants');
    return { ok: true, message: '' };
  }, [plantUuid, failure, reloadList, navigate]);

  // The Re-scan sheet is a layer over the panel: its Escape is its own.
  // Keyed by plant: the panel stays mounted across :plantUuid, and a sheet
  // opened on one plant must not stay open (with its photos) on the next.
  const [rescanFor, setRescanFor] = useState<string | null>(null);
  // Leaving the plant forgets the open sheet, so coming back doesn't reopen it.
  const [rescanPlant, setRescanPlant] = useState(plantUuid);
  if (rescanPlant !== plantUuid) {
    setRescanPlant(plantUuid);
    setRescanFor(null);
  }
  const rescanOpen = rescanFor === plantUuid;
  useEffect(() => {
    onLayer('rescan', rescanOpen);
    return () => onLayer('rescan', false);
  }, [onLayer, rescanOpen]);
  const openRescan = useCallback(() => setRescanFor(plantUuid), [plantUuid]);
  const closeRescan = useCallback(() => setRescanFor(null), []);

  // A re-scan of this plant ended (done, degraded or failed; a cancel fires
  // nothing): its health and pending tile may have changed.
  useEffect(
    () =>
      rescanTracker.onFinish((job) => {
        if (job.plant?.uuid === plantUuid) void reload();
      }),
    [plantUuid, reload]
  );

  const onScanDecided = useCallback(() => {
    void reload();
    void reloadList();
    void reloadScans(); // the page's New scans strip lists the same scan
  }, [reload, reloadList, reloadScans]);

  const onRescanDecided = useCallback(() => {
    setRescanFor(null);
    onScanDecided();
  }, [onScanDecided]);
  const onRescanGone = useCallback(() => {
    setRescanFor(null);
    setGoneUuid(plantUuid);
  }, [plantUuid]);

  const plant = gone ? null : (data ?? plants.find((p) => p.uuid === plantUuid) ?? null);
  const vtName = plant ? `plant-${plant.uuid}` : undefined;
  const name = plant ? plant.common_name.trim() || plant.scientific_name : '';

  let left = null;
  let right;
  if (gone) {
    right = (
      <div className="flex flex-col items-start gap-4 pr-12">
        <h2
          id={titleId}
          ref={goneTitleRef}
          tabIndex={-1}
          className="gt-h2 text-ink focus:outline-none focus-visible:ring-2 focus-visible:ring-secondary"
        >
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
          className="plant-photo-vt plant-panel-photo-vt aspect-[4/3] overflow-hidden rounded-lg bg-surface-3"
          style={vtName ? { viewTransitionName: vtName } : undefined}
          data-vt-name={vtName}
        >
          {plant && <PlantPhoto src={plant.photo_url} toneKey={plant.uuid} eager />}
        </div>
        <div data-region="actions" className="plant-panel-rest">
          {plant && (
            <PlantActions
              key={plant.uuid}
              plant={plant}
              care={data && data.uuid === plant.uuid ? data.care : null}
              name={name}
              onRescan={openRescan}
            />
          )}
        </div>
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
            {!data && (
              <div className="mt-3">
                <HealthChip health={plant.health} />
              </div>
            )}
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
        <div data-region="details" className="plant-panel-rest mt-3">
          {data && (
            <PlantDetails
              key={data.uuid}
              plant={data}
              name={name}
              runWrite={runWrite}
              onRemove={removePlant}
              onScanDecided={onScanDecided}
              onLayer={onLayer}
            />
          )}
        </div>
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
        {/* Inside the dialog, so Undo is within its focus trap. */}
        <CareLogToast placement="dialog" />
        {rescanOpen && plant && (
          <RescanSheet
            key={plant.uuid}
            plantUuid={plant.uuid}
            plantName={name}
            onClose={closeRescan}
            onDecided={onRescanDecided}
            onGone={onRescanGone}
          />
        )}
      </div>
    </div>
  );
}

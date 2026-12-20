/**
 * My Plants: the owner's plants as a grid of photo cards, with search, the
 * "Needs care today" strip and the "New scans" strip (scans the phone
 * finished that wait for Keep or Dismiss). The open plant is a nested route
 * rendered through the <Outlet>, so the grid stays mounted under its panel.
 */
import { useCallback, useEffect, useId, useMemo, useRef, useState } from 'react';
import { Outlet, useParams } from 'react-router-dom';
import { Search } from 'lucide-react';
import PageMeta from '../../components/PageMeta';
import Button from '../../components/ui/Button';
import ButtonLink from '../../components/ui/ButtonLink';
import Card from '../../components/ui/Card';
import { SkeletonBlock, SkeletonStatus } from '../../components/forum/ForumSkeleton';
import PlantCard from '../../components/myPlants/PlantCard';
import DueStrip from '../../components/myPlants/DueStrip';
import CareLogToast from '../../components/myPlants/CareLogToast';
import PendingScanTile, { type ScanDecision } from '../../components/myPlants/PendingScanTile';
import { useMyPlantsList } from '../../hooks/useMyPlants';
import { useMorphCommitSignal } from '../../hooks/useMorphNavigate';
import { myPlantsService } from '../../services/myPlantsService';
import { rescanTracker } from '../../services/rescanTracker';
import type { MyPlantCard, MyPlantsOutletContext, PendingScan } from '../../types/myPlants';

const SKELETON_CARDS = 8;
const CONNECTION_COPY = 'Check your connection and try again.';

/** "Re-scan of Monstera" for a re-scan of a plant still in the list; else the scan's own plant name. */
function scanTitle(scan: PendingScan, plants: MyPlantCard[]): string {
  const ref = scan.plant;
  const plant = ref && ref.is_active ? plants.find((p) => p.uuid === ref.uuid) : undefined;
  if (plant) return `Re-scan of ${plant.common_name.trim() || plant.scientific_name}`;
  const name = scan.result?.plant_name;
  return typeof name === 'string' && name.trim() ? name : 'New scan';
}

function matches(plant: MyPlantCard, query: string): boolean {
  const q = query.trim().toLowerCase();
  if (!q) return true;
  return (
    plant.common_name.toLowerCase().includes(q) || plant.scientific_name.toLowerCase().includes(q)
  );
}

function GridSkeleton() {
  return (
    <SkeletonStatus label="Loading your plants">
      <div className="grid grid-cols-2 gap-4 sm:grid-cols-3 xl:grid-cols-4">
        {Array.from({ length: SKELETON_CARDS }, (_, i) => (
          <Card key={i} className="shadow-1">
            {/* The photo box is square-cornered; the card's own radius clips it. */}
            <div className="aspect-[4/3] w-full bg-surface-3 motion-safe:animate-pulse" />
            <div className="px-3 pb-3 pt-2.5">
              <SkeletonBlock className="h-5 w-3/4" />
              <SkeletonBlock className="mt-1.5 h-3 w-1/2" />
              <SkeletonBlock rounded="pill" className="mt-3 h-3 w-20 max-w-full" />
            </div>
          </Card>
        ))}
      </div>
    </SkeletonStatus>
  );
}

export default function MyPlantsPage() {
  const { plantUuid } = useParams();
  const { data, error, loading, reload } = useMyPlantsList();
  // The card ↔ panel morph waits for this page to commit the new location.
  useMorphCommitSignal();
  const [query, setQuery] = useState('');
  const [retrying, setRetrying] = useState(false);
  const [scans, setScans] = useState<PendingScan[]>([]);
  const plantsHeadingId = useId();
  const scansHeadingId = useId();

  // Scans finished elsewhere: a failed load just hides the strip. Reloaded on
  // window focus (like the list) and when the open panel decides a re-scan,
  // so a tile already decided does not stay (its Keep would answer 409).
  // Only the newest load lands; an unmount ignores whatever is in flight.
  // A scan decided on this page never comes back: a load already in flight
  // may have read it before the decision landed.
  const scansLoadRef = useRef(0);
  const decidedRef = useRef(new Set<string>());
  const reloadScans = useCallback(async () => {
    const id = ++scansLoadRef.current;
    let found: PendingScan[];
    try {
      found = await myPlantsService.undecidedScans();
    } catch {
      found = [];
    }
    if (id === scansLoadRef.current) setScans(found.filter((s) => !decidedRef.current.has(s.id)));
  }, []);

  useEffect(() => {
    void reloadScans();
    const onFocus = () => void reloadScans();
    window.addEventListener('focus', onFocus);
    return () => {
      window.removeEventListener('focus', onFocus);
      scansLoadRef.current += 1;
    };
  }, [reloadScans]);

  // A re-scan ended (the sheet may be closed): its plant's health and the
  // dashed tile under it changed, and so may the New scans strip.
  useEffect(
    () =>
      rescanTracker.onFinish(() => {
        void reload();
        void reloadScans();
      }),
    [reload, reloadScans]
  );

  const onDecided = useCallback(
    (scanId: string, decision: ScanDecision) => {
      decidedRef.current.add(scanId);
      setScans((current) => current.filter((s) => s.id !== scanId));
      // A kept scan becomes (or updates) a plant.
      if (decision === 'kept') void reload();
    },
    [reload]
  );

  const retry = async () => {
    setRetrying(true);
    await reload();
    setRetrying(false);
  };

  const plants = useMemo(() => data?.results ?? [], [data]);
  const outletContext = useMemo<MyPlantsOutletContext>(
    () => ({ reloadList: reload, reloadScans, plants }),
    [reload, reloadScans, plants]
  );

  const shown = plants.filter((p) => matches(p, query));
  const failed = error !== null && data === null;

  let body;
  if (loading) {
    body = <GridSkeleton />;
  } else if (failed) {
    body = (
      <div className="rounded-md border border-error/30 bg-error/10 px-4 py-3 text-ink">
        <p>{CONNECTION_COPY}</p>
        <Button
          variant="outline"
          onClick={() => void retry()}
          loading={retrying}
          className="mt-3 min-h-11"
        >
          Retry
        </Button>
      </div>
    );
  } else if (plants.length === 0) {
    body = (
      <div className="flex flex-col items-center rounded-lg border border-dashed border-line-2 px-6 py-12 text-center">
        <h2 className="gt-h2 text-ink">No plants yet</h2>
        <p className="mt-2 text-body-lg text-ink-2">
          <span className="block">Take a photo of a plant to learn its name.</span>
          <span className="block">The ones you keep live here.</span>
        </p>
        <ButtonLink to="/identify" className="mt-5 min-h-11">
          Identify a plant
        </ButtonLink>
      </div>
    );
  } else {
    body = (
      <section aria-labelledby={plantsHeadingId}>
        <h2 id={plantsHeadingId} className="gt-h3 mb-2.5 text-ink">
          Your plants
        </h2>
        <ul
          aria-labelledby={plantsHeadingId}
          className="grid grid-cols-2 gap-4 sm:grid-cols-3 xl:grid-cols-4"
        >
          {shown.map((plant) => (
            <li key={plant.uuid} className="min-w-0">
              <PlantCard plant={plant} open={plant.uuid === plantUuid} />
            </li>
          ))}
        </ul>
        {shown.length === 0 && (
          <p className="py-8 text-center text-body text-ink-2">{`No plants match “${query.trim()}”`}</p>
        )}
      </section>
    );
  }

  return (
    <div className="mx-auto max-w-7xl px-4 py-8 sm:px-6 lg:px-8">
      <PageMeta title="My Plants · Houseplant MD" />

      {/* Narrow: one column, in the phone's order. Wide (lg): the plants on the
          left, "Needs care today" and "New scans" stacked in a rail on the right. */}
      <div className="grid items-start gap-6 lg:grid-cols-[minmax(0,1fr)_20rem] lg:grid-rows-[auto_auto_1fr] lg:gap-x-8">
        <header className="lg:col-start-1 lg:row-start-1">
          <h1 className="gt-h1 text-ink md:text-hero">My Plants</h1>
          {plants.length > 0 && (
            <label className="mt-4 flex h-11 max-w-md items-center gap-2.5 rounded-md border border-line bg-surface-2 px-3.5 text-ink-3 focus-within:border-primary focus-within:ring-2 focus-within:ring-primary/30">
              <Search className="h-4 w-4 flex-none" aria-hidden="true" />
              <input
                type="search"
                aria-label="Search your plants"
                placeholder="Search your plants"
                value={query}
                onChange={(e) => setQuery(e.target.value)}
                className="min-w-0 flex-1 bg-transparent text-body text-ink placeholder:text-ink-3 focus:outline-none"
              />
            </label>
          )}
        </header>

        {data && data.due_today.length > 0 && (
          <div className="lg:col-start-2 lg:row-span-2 lg:row-start-1">
            <DueStrip due={data.due_today} />
          </div>
        )}

        <div className="min-w-0 lg:col-start-1 lg:row-span-2 lg:row-start-2">{body}</div>

        {scans.length > 0 && (
          <section aria-labelledby={scansHeadingId} className="lg:col-start-2 lg:row-start-3">
            <div className="mb-2.5 flex items-baseline justify-between gap-3">
              <h2 id={scansHeadingId} className="gt-h3 text-ink">
                New scans
              </h2>
              <span className="text-body-sm text-ink-3">keep or dismiss</span>
            </div>
            <ul className="flex flex-col gap-2">
              {scans.map((scan) => (
                <li key={scan.id}>
                  <PendingScanTile
                    scan={scan}
                    title={scanTitle(scan, plants)}
                    onDecided={onDecided}
                  />
                </li>
              ))}
            </ul>
          </section>
        )}
      </div>

      <Outlet context={outletContext} />
      {/* A log held in the panel keeps its Undo (and any failure shows) after
          the panel closes; while it is open the panel shows its own toast. */}
      {!plantUuid && <CareLogToast />}
    </div>
  );
}

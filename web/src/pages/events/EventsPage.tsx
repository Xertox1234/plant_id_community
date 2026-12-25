/**
 * Events: every date as a timeline by day, filtered from the query string so a
 * filtered list can be shared and survives a reload. An event opened from it is
 * a nested route: a panel beside the list on wide screens, a page in its place
 * on narrow ones, where the list stays mounted and hidden so that Back returns
 * to the same rows at the same place.
 */
import {
  useEffect,
  useId,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type ReactNode,
} from 'react';
import { Outlet, useLocation, useMatch, useNavigate, useSearchParams } from 'react-router-dom';
import { Plus } from 'lucide-react';
import PageMeta from '../../components/PageMeta';
import Button from '../../components/ui/Button';
import ButtonLink from '../../components/ui/ButtonLink';
import Card from '../../components/ui/Card';
import { EVENT_COVER_BOX } from '../../components/ui/dimensions';
import { SkeletonBlock, SkeletonStatus } from '../../components/forum/ForumSkeleton';
import EventCard from '../../components/events/EventCard';
import EventFilters from '../../components/events/EventFilters';
import EventPanel from './EventPanel';
import { useAuth } from '../../contexts/AuthContext';
import { useEventList, useEventOptions } from '../../hooks/useEvents';
import { useMediaQuery } from '../../hooks/useMediaQuery';
import { EventRequestError } from '../../services/eventsService';
import { dayHeading, dayKey, isHappeningNow } from '../../utils/eventDates';
import { datePath } from '../../utils/eventRows';
import type {
  DateCard,
  EventFilters as Filters,
  EventsOutletContext,
  OpenedFromList,
} from '../../types/events';

const WHEN: [Filters['when'], string][] = [
  ['upcoming', 'Upcoming'],
  ['past', 'Past'],
];

function readFilters(params: URLSearchParams, signedIn: boolean): Filters {
  const mine = params.get('mine');
  return {
    when: params.get('when') === 'past' ? 'past' : 'upcoming',
    category: params.get('category') || undefined,
    city: params.get('city') || undefined,
    mine: signedIn && (mine === 'attending' || mine === 'hosting') ? mine : undefined,
  };
}

interface Timeline {
  live: DateCard[];
  days: [string, DateCard[]][];
}

/**
 * Rows by the day they are shown under. The API orders by instant, and two
 * zones can put one instant on two days, so the days are sorted here. So are the
 * rows of a day: a host can change a date's time while the list is open.
 */
function timeline(rows: DateCard[], when: Filters['when'], now: Date): Timeline {
  const live: DateCard[] = [];
  const days = new Map<string, DateCard[]>();
  for (const row of rows) {
    if (when === 'upcoming' && isHappeningNow(row, now)) {
      live.push(row);
      continue;
    }
    const key = dayKey(row);
    const day = days.get(key);
    if (day) day.push(row);
    else days.set(key, [row]);
  }
  const way = when === 'past' ? -1 : 1;
  for (const day of days.values()) {
    day.sort((a, b) => way * (Date.parse(a.starts_at) - Date.parse(b.starts_at)));
  }
  return { live, days: [...days].sort(([a], [b]) => way * a.localeCompare(b)) };
}

/** Title and text for a list with nothing in it and no category or city chosen. */
function emptyCopy({ when, mine }: Filters): [string, string] {
  const past = when === 'past';
  if (mine === 'attending') {
    return past
      ? ['No past events you attended', 'Events you went to are kept here.']
      : ['You’re not attending anything yet', 'Events you say you’re attending show up here.'];
  }
  if (mine === 'hosting') {
    return past
      ? ['No past events you hosted', 'Your events move here once they are over.']
      : ['You have no events coming up', 'Events you host show up here.'];
  }
  return past
    ? ['No past events', 'Events move here once they are over.']
    : ['No events coming up', 'Markets, plant swaps and store sales show up here.'];
}

/** Where the reader is in the list while an event is open. */
interface Place {
  /** The row first opened. */
  opened: string;
  /** The last row shown, and the rows as they were with it. */
  uuid: string;
  among: DateCard[];
}

const STAY = { preventScroll: true };
const cardLink = (uuid: string) => document.getElementById(`event-date-${uuid}`);

interface RowProps {
  title: string;
  sub?: string;
  live?: boolean;
  children: ReactNode;
}

const ROW = 'relative grid gap-3 pb-8 pl-6 sm:grid-cols-[112px_minmax(0,1fr)] sm:gap-10 sm:pl-0';
const LINE = 'absolute bottom-0 left-[4px] top-3 w-px bg-line-2 sm:left-[131px]';
const DOT = 'absolute left-0 top-[7px] h-[9px] w-[9px] rounded-full sm:left-[127px]';

/** A day on the timeline: its heading, a dot on the line, and its cards. */
function TimelineRow({ title, sub, live = false, children }: RowProps) {
  const headingId = useId();
  return (
    <section className={ROW}>
      <div className={LINE} aria-hidden="true" />
      <span className={`${DOT} ${live ? 'bg-tertiary' : 'bg-secondary'}`} aria-hidden="true" />
      <h2 id={headingId} className="sm:sticky sm:top-24 sm:self-start">
        <span className="block text-body-lg font-semibold text-ink max-sm:inline">{title}</span>
        {sub && <span className="text-body-sm font-normal text-ink-3"> {sub}</span>}
      </h2>
      <ul aria-labelledby={headingId} className="flex min-w-0 flex-col gap-3">
        {children}
      </ul>
    </section>
  );
}

function ListSkeleton() {
  return (
    <SkeletonStatus label="Loading events">
      {[1, 2, 1].map((cards, i) => (
        <div key={i} className={ROW}>
          <div className={LINE} />
          <span className={`${DOT} bg-line-2`} />
          <SkeletonBlock className="h-5 w-16" />
          <div className="flex min-w-0 flex-col gap-3">
            {Array.from({ length: cards }, (_, card) => (
              <Card key={card} className="@container shadow-1">
                <div className="grid grid-cols-[minmax(0,1fr)_auto] gap-4 p-3.5 sm:p-4">
                  <div>
                    <SkeletonBlock className="h-3 w-20" />
                    <SkeletonBlock className="mt-2 h-5 w-3/4" />
                    <SkeletonBlock className="mt-3 h-3 w-2/3" />
                    <SkeletonBlock className="mt-3 h-3 w-1/3" />
                    <SkeletonBlock className="mt-4 h-3 w-24 max-w-full" />
                  </div>
                  <SkeletonBlock rounded="sm" className={EVENT_COVER_BOX} />
                </div>
              </Card>
            ))}
          </div>
        </div>
      ))}
    </SkeletonStatus>
  );
}

function Empty({ title, text, children }: { title: string; text: string; children?: ReactNode }) {
  return (
    <div className="flex flex-col items-center rounded-lg border border-dashed border-line-2 px-6 py-12 text-center">
      <h2 className="gt-h2 text-ink">{title}</h2>
      <p className="mt-2 max-w-sm text-balance text-body-lg text-ink-2">{text}</p>
      {children}
    </div>
  );
}

type View = 'list' | 'panel' | 'page';

/**
 * Opens a page at its top, and the list again where the reader left it. The
 * browser's own attempt comes while the page is still there, often too short.
 */
function useListScroll(paged: boolean, search: string | undefined) {
  const leftRef = useRef<{ search?: string; top: number } | null>(null);
  const wasPagedRef = useRef(paged);
  useLayoutEffect(() => {
    if (wasPagedRef.current !== paged) {
      wasPagedRef.current = paged;
      const left = leftRef.current;
      window.scrollTo(0, !paged && left?.search === search ? (left?.top ?? 0) : 0);
    }
    if (paged) return;
    // Kept as it changes: once the list is hidden, the window has already moved.
    const keep = () => {
      leftRef.current = { search, top: window.scrollY };
    };
    // A filter chosen or a place restored since may not scroll at all.
    keep();
    window.addEventListener('scroll', keep, { passive: true });
    return () => window.removeEventListener('scroll', keep);
  }, [paged, search]);
}

export default function EventsPage() {
  const location = useLocation();
  const slug = useMatch('/events/:slug')?.params.slug;
  const wide = useMediaQuery('(min-width: 1024px)');
  const from = slug === undefined ? null : (location.state as OpenedFromList | null);
  const search = slug === undefined ? location.search : from?.list;
  const view: View =
    slug === undefined ? 'list' : wide && from?.panel && search !== undefined ? 'panel' : 'page';
  useListScroll(view === 'page', search);

  // A page reloaded in the browser has no list to keep, so none is loaded under it.
  const [listed, setListed] = useState(view !== 'page');
  if (!listed && view !== 'page') setListed(true);

  if (search === undefined || !listed) return <Outlet />;
  return <EventList search={search} view={view} slug={slug} wide={wide} />;
}

interface EventListProps {
  /** The list's query string, which is not in the URL while an event is open. */
  search: string;
  view: View;
  slug: string | undefined;
  wide: boolean;
}

function EventList({ search, view, slug, wide }: EventListProps) {
  const { user, isAuthenticated } = useAuth();
  const navigate = useNavigate();
  const { state } = useLocation();
  const [params, setParams] = useSearchParams();
  const filters = readFilters(new URLSearchParams(search), isAuthenticated);
  const { when, category, city, mine } = filters;
  const { options, loading: optionsLoading } = useEventOptions();
  const list = useEventList(filters);
  const { rows, loadedAt, error, firstAdded, reload } = list;
  const { patchRow, removeRows, cancelRows, patchEvent, refresh, catchUp } = list;
  const [retrying, setRetrying] = useState(false);

  const change = (changes: Partial<Filters>) => {
    setParams((prev) => {
      const next = new URLSearchParams(prev);
      for (const [name, value] of Object.entries(changes)) {
        if (value && value !== 'upcoming') next.set(name, value);
        else next.delete(name);
      }
      return next;
    });
  };

  const retry = async () => {
    setRetrying(true);
    await reload();
    setRetrying(false);
  };

  // "Show more" may vanish with the last page, so focus moves on to the first
  // card it added, unless the reader has opened an event meanwhile.
  const viewRef = useRef(view);
  useEffect(() => {
    viewRef.current = view;
  }, [view]);
  useEffect(() => {
    if (firstAdded && viewRef.current === 'list') cardLink(firstAdded)?.focus(STAY);
  }, [firstAdded]);

  // Back from an event whose change the list could not take in.
  useEffect(() => {
    if (view === 'list') void catchUp();
  }, [view, catchUp]);

  const { live, days } = useMemo(
    () => (loadedAt ? timeline(rows, when, loadedAt) : { live: [], days: [] }),
    [rows, when, loadedAt]
  );
  const outletContext = useMemo<EventsOutletContext>(
    () => ({ patchRow, removeRows, cancelRows, patchEvent, refresh }),
    [patchRow, removeRows, cancelRows, patchEvent, refresh]
  );

  // The rows as they are on screen, and the one the open event is at. A date
  // that is not among them, or a row that has gone, leaves the place as it was.
  const order = useMemo(() => [...live, ...days.flatMap(([, some]) => some)], [live, days]);
  const [place, setPlace] = useState<Place | null>(null);
  const date = slug === undefined ? null : params.get('date');
  const index = order.findIndex((row) => row.uuid === date);
  if (date && index >= 0 && (place?.uuid !== date || place.among !== order)) {
    setPlace({ opened: place?.opened ?? date, uuid: date, among: order });
  }
  const at = index >= 0 ? index : order.findIndex((row) => row.uuid === place?.uuid);
  // Where a row that has gone was: after those still here that came before it.
  const gap = useMemo(() => {
    if (!place) return 0;
    const i = place.among.findIndex((row) => row.uuid === place.uuid);
    const before = new Set(place.among.slice(0, i).map((row) => row.uuid));
    return order.filter((row) => before.has(row.uuid)).length;
  }, [place, order]);
  const [previous, next] = at >= 0 ? [order[at - 1], order[at + 1]] : [order[gap - 1], order[gap]];
  const nearest = place ? (next ?? previous)?.uuid : undefined;

  // Back on the list, by whichever way: focus goes to the card last shown, or
  // as near to it as there still is one.
  const headingRef = useRef<HTMLHeadingElement>(null);
  const leftRef = useRef(false);
  useEffect(() => {
    if (view !== 'list') leftRef.current = true;
    if (view !== 'list' || !leftRef.current) return;
    leftRef.current = false;
    const card =
      (place && (cardLink(place.uuid) ?? cardLink(place.opened))) ??
      (nearest ? cardLink(nearest) : null) ??
      headingRef.current;
    card?.focus(STAY);
    // It can be out of sight after stepping far, or when the window has changed
    // size. Looked at a frame later: on Back the browser scrolls once more itself.
    requestAnimationFrame(() => {
      const box = card?.getBoundingClientRect();
      if (box && (box.bottom < 0 || box.top > window.innerHeight)) {
        card?.scrollIntoView({ block: 'center' });
      }
    });
    setPlace(null);
  }, [view, place, nearest]);

  // A card with focus can be taken off, by an answer that comes after its event
  // was closed. The browser tells no one, so the last card focused is kept here.
  const focusedRef = useRef<string | null>(null);
  const orderRef = useRef(order);
  useEffect(() => {
    const before = orderRef.current;
    orderRef.current = order;
    const focused = focusedRef.current;
    if (focused === null || order.some((row) => row.uuid === focused)) return;
    focusedRef.current = null;
    // Not a card taken off, but another list on its way.
    if (!loadedAt) return;
    const i = before.findIndex((row) => row.uuid === focused);
    const left = new Set(order.map((row) => row.uuid));
    const near = [...before.slice(i + 1), ...before.slice(0, i).reverse()].find((row) =>
      left.has(row.uuid)
    );
    (near ? cardLink(near.uuid) : headingRef.current)?.focus(STAY);
  }, [order, loadedAt]);

  const open = (row: DateCard) => {
    const from: OpenedFromList = wide ? { panel: true, list: search } : { list: search };
    void navigate(datePath(row), { state: from });
  };

  // The API refuses a value it could never match, such as a mistyped category.
  const filterRefused = error instanceof EventRequestError && error.status === 400;
  // Every row loaded so far can go while there are more to load.
  const hasRows = rows.length > 0 || list.hasMore;
  const moreFailed = error !== null && hasRows;
  const cards = (some: DateCard[], now: Date) =>
    some.map((row) => (
      <li key={row.uuid}>
        <EventCard
          row={row}
          now={now}
          onOpen={() => open(row)}
          hosting={mine === 'hosting' || (!!user && row.event.host.username === user.username)}
        />
      </li>
    ));

  let body;
  if (!loadedAt) {
    body = <ListSkeleton />;
  } else if (hasRows) {
    body = (
      <>
        {live.length > 0 && (
          <TimelineRow title="Happening now" live>
            {cards(live, loadedAt)}
          </TimelineRow>
        )}
        {days.map(([key, some]) => {
          const { date, weekday } = dayHeading(key, loadedAt);
          return (
            <TimelineRow key={key} title={date} sub={weekday}>
              {cards(some, loadedAt)}
            </TimelineRow>
          );
        })}
        {list.hasMore && (
          <div className="flex justify-center">
            <Button
              variant="outline"
              className="min-h-11"
              onClick={() => void list.loadMore()}
              loading={list.loadingMore}
              loadingText="Loading…"
            >
              Show more
            </Button>
          </div>
        )}
      </>
    );
  } else if (error && !filterRefused) {
    body = (
      <div className="rounded-md border border-error/30 bg-error/10 px-4 py-3 text-ink">
        <p>{error.message}</p>
        <Button
          variant="outline"
          className="mt-3 min-h-11"
          onClick={() => void retry()}
          loading={retrying}
        >
          Try again
        </Button>
      </div>
    );
  } else if (category || city) {
    body = (
      <Empty
        title="No events match"
        text={`Try another city or clear the filters to see ${
          when === 'past' ? 'every past event' : 'everything coming up'
        }.`}
      >
        <Button
          variant="outline"
          className="mt-5 min-h-11"
          onClick={() => change({ category: undefined, city: undefined, mine: undefined })}
        >
          Clear filters
        </Button>
      </Empty>
    );
  } else {
    const [title, text] = emptyCopy(filters);
    body = <Empty title={title} text={text} />;
  }

  const page = (
    <div hidden={view === 'page'} className="mx-auto max-w-4xl px-4 py-8 sm:px-6">
      {/* An open event has its own: with two, the first in the document counts. */}
      {view === 'list' && (
        <PageMeta
          title="Events · Houseplant MD"
          description="Plant markets, swaps, store sales and online talks, day by day."
        />
      )}
      <div className="flex flex-wrap items-center justify-between gap-4">
        <h1
          ref={headingRef}
          tabIndex={-1}
          className="gt-h1 text-ink focus:outline-none md:text-hero"
        >
          Events
        </h1>
        <div className="flex flex-wrap items-center gap-3">
          <div
            role="group"
            aria-label="When"
            className="flex rounded-pill border border-line bg-surface-2/60 p-1"
          >
            {WHEN.map(([value, label]) => (
              <button
                key={value}
                type="button"
                aria-pressed={value === when}
                onClick={() => value !== when && change({ when: value })}
                className={`min-h-11 rounded-pill px-4 text-body-sm font-semibold focus:outline-none focus-visible:ring-2 focus-visible:ring-secondary sm:min-h-9 ${
                  value === when ? 'bg-primary text-on-primary' : 'text-ink-2 hover:text-ink'
                }`}
              >
                {label}
              </button>
            ))}
          </div>
          {isAuthenticated && options?.can_create && (
            <ButtonLink to="/events/new" state={{ list: search }} className="min-h-11">
              <Plus className="-ml-0.5 mr-1.5 h-4 w-4" aria-hidden="true" />
              Create event
            </ButtonLink>
          )}
        </div>
      </div>
      {isAuthenticated && options && !options.can_create && (
        <p className="mt-4 text-body text-ink-2">
          Want to list a market or a sale? Hosting events comes with a premium account.
        </p>
      )}
      <EventFilters
        filters={filters}
        options={options}
        loading={optionsLoading}
        signedIn={isAuthenticated}
        onChange={change}
      />
      <div
        className="mt-8"
        onFocus={(e) => {
          focusedRef.current = e.target.id.match(/^event-date-(.+)/)?.[1] ?? null;
        }}
        onBlur={(e) => {
          // Still the active element when it is the window that lost focus.
          if (document.activeElement !== e.target) focusedRef.current = null;
        }}
      >
        {body}
      </div>
      {/* Always mounted, so a screen reader hears a failed "Show more". */}
      <p
        aria-live="polite"
        className={moreFailed ? 'mt-3 text-center text-body text-error' : 'sr-only'}
      >
        {moreFailed && error?.message}
      </p>
    </div>
  );

  return (
    <>
      {page}
      {view === 'panel' && slug !== undefined ? (
        <EventPanel
          slug={slug}
          previous={previous}
          next={next}
          onStep={(row) => void navigate(datePath(row), { replace: true, state })}
          onClose={() => void navigate(`/events${search}`)}
          list={outletContext}
        />
      ) : (
        <Outlet context={outletContext} />
      )}
    </>
  );
}

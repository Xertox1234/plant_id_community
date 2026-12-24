/**
 * Events: every date as a timeline by day, filtered from the query string so a
 * filtered list can be shared and survives a reload. An open event will be a
 * nested route over the list, rendered through the <Outlet>.
 */
import { useEffect, useId, useMemo, useRef, useState, type ReactNode } from 'react';
import { Outlet, useSearchParams } from 'react-router-dom';
import PageMeta from '../../components/PageMeta';
import Button from '../../components/ui/Button';
import Card from '../../components/ui/Card';
import { EVENT_COVER_BOX } from '../../components/ui/dimensions';
import { SkeletonBlock, SkeletonStatus } from '../../components/forum/ForumSkeleton';
import EventCard from '../../components/events/EventCard';
import EventFilters from '../../components/events/EventFilters';
import { useAuth } from '../../contexts/AuthContext';
import { useEventList, useEventOptions } from '../../hooks/useEvents';
import { EventRequestError } from '../../services/eventsService';
import { dayHeading, dayKey, isHappeningNow } from '../../utils/eventDates';
import type { DateCard, EventFilters as Filters, EventsOutletContext } from '../../types/events';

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
 * zones can put one instant on two days, so the days are sorted here.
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
  const sorted = [...days].sort(([a], [b]) => a.localeCompare(b));
  return { live, days: when === 'past' ? sorted.reverse() : sorted };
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

export default function EventsPage() {
  const { user, isAuthenticated } = useAuth();
  const [params, setParams] = useSearchParams();
  const filters = readFilters(params, isAuthenticated);
  const { when, category, city, mine } = filters;
  const { options, loading: optionsLoading } = useEventOptions();
  const list = useEventList(filters);
  const { rows, loadedAt, error, patchRow, reload } = list;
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
  // card it added. A failure or another list ends the wait, or a later load
  // would take focus from wherever the reader has gone.
  const lastSeenRef = useRef<string | null>(null);
  const showMore = () => {
    lastSeenRef.current = rows.at(-1)?.uuid ?? null;
    void list.loadMore();
  };
  useEffect(() => {
    const seen = rows.findIndex((row) => row.uuid === lastSeenRef.current);
    const added = seen < 0 ? undefined : rows[seen + 1];
    if (seen < 0 || error || added) lastSeenRef.current = null;
    if (added) document.getElementById(`event-date-${added.uuid}`)?.focus({ preventScroll: true });
  }, [rows, error]);

  const { live, days } = useMemo(
    () => (loadedAt ? timeline(rows, when, loadedAt) : { live: [], days: [] }),
    [rows, when, loadedAt]
  );
  const outletContext = useMemo<EventsOutletContext>(
    () => ({ rows, patchRow, reload }),
    [rows, patchRow, reload]
  );

  // The API refuses a value it could never match, such as a mistyped category.
  const filterRefused = error instanceof EventRequestError && error.status === 400;
  const moreFailed = error !== null && rows.length > 0;
  const cards = (some: DateCard[], now: Date) =>
    some.map((row) => (
      <li key={row.uuid}>
        <EventCard
          row={row}
          now={now}
          hosting={mine === 'hosting' || (!!user && row.event.host.username === user.username)}
        />
      </li>
    ));

  let body;
  if (!loadedAt) {
    body = <ListSkeleton />;
  } else if (rows.length > 0) {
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
              onClick={showMore}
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

  return (
    <div className="mx-auto max-w-4xl px-4 py-8 sm:px-6">
      <PageMeta
        title="Events · Houseplant MD"
        description="Plant markets, swaps, store sales and online talks, day by day."
      />
      <div className="flex flex-wrap items-center justify-between gap-4">
        <h1 className="gt-h1 text-ink md:text-hero">Events</h1>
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
      </div>
      <EventFilters
        filters={filters}
        options={options}
        loading={optionsLoading}
        signedIn={isAuthenticated}
        onChange={change}
      />
      <div className="mt-8">{body}</div>
      {/* Always mounted, so a screen reader hears a failed "Show more". */}
      <p
        aria-live="polite"
        className={moreFailed ? 'mt-3 text-center text-body text-error' : 'sr-only'}
      >
        {moreFailed && error?.message}
      </p>
      <Outlet context={outletContext} />
    </div>
  );
}

/**
 * Care (artboard 3; a page on the web): what is due Today (the list's
 * `due_today`, the same source as the grid's strip, so the counts agree),
 * what is Upcoming in the next two weeks (each card's `next_tasks`) and what
 * was Done (`done_recent` plus the logs held or sent from this tab). Ticking
 * a watering or feeding row holds the log in the shared 5 s queue; the row
 * slides toward Done and shows there at once, and Undo puts it back.
 */
import {
  useCallback,
  useEffect,
  useId,
  useMemo,
  useRef,
  useState,
  type KeyboardEvent,
  type ReactNode,
} from 'react';
import { Link } from 'react-router-dom';
import { CalendarClock, Check, ChevronLeft, Droplet, Sprout } from 'lucide-react';
import PageMeta from '../../components/PageMeta';
import Button from '../../components/ui/Button';
import { SkeletonBlock, SkeletonStatus } from '../../components/forum/ForumSkeleton';
import PlantPhoto from '../../components/myPlants/PlantPhoto';
import CareLogToast from '../../components/myPlants/CareLogToast';
import { useMyPlantsList } from '../../hooks/useMyPlants';
import { useLogCare } from '../../hooks/useLogCare';
import { careLogQueue } from '../../services/careLogQueue';
import { bucket, daysUntil, dueLabel } from '../../utils/myPlantsDates';
import { taskTypeLabel } from '../../utils/myPlantsLabels';
import type { CareActivity, MyPlantCard, MyPlantList } from '../../types/myPlants';

const CONNECTION_COPY = 'Check your connection and try again.';
/** How long a ticked row takes to leave Today (the `.care-row-out` animation). */
const ROW_EXIT_MS = 200;
/** How often the page checks whether the local date has changed. */
const DAY_CHECK_MS = 60_000;

type TabKey = 'today' | 'upcoming' | 'done';
const TABS: TabKey[] = ['today', 'upcoming', 'done'];

/** The task types a Care row can log, and what each logs. */
const LOGGABLE: Record<string, CareActivity> = { watering: 'watering', fertilizing: 'fertilizing' };

const keyOf = (plantUuid: string, activity: string) => `${plantUuid}:${activity}`;

/** "Sun, Dec 21" in the viewer's locale. */
const shortDate = (iso: string) =>
  new Date(iso).toLocaleDateString(undefined, { weekday: 'short', month: 'short', day: 'numeric' });

function doneVerb(activity: string): string {
  if (activity === 'watering') return 'Watered';
  if (activity === 'fertilizing') return 'Fed';
  return taskTypeLabel(activity);
}

function doneDay(iso: string, now: Date): string {
  const n = daysUntil(iso, now);
  if (n === 0) return 'Today';
  if (n === -1) return 'Yesterday';
  return shortDate(iso);
}

/** A log held or sent from this tab, newest last. */
interface SessionLog {
  id: number;
  plantUuid: string;
  activity: CareActivity;
  name: string;
  at: string;
  logUuid?: string;
  state: 'held' | 'sent';
}

interface Row {
  key: string;
  /** Today rows Care can log: the plant + activity the check box logs. */
  logKey?: string;
  plantUuid: string;
  name: string;
  taskType: string;
  meta: string;
  late?: boolean;
  date: string;
}

function TypeIcon({ type }: { type: string }) {
  const Icon = type === 'watering' ? Droplet : type === 'fertilizing' ? Sprout : CalendarClock;
  return <Icon className="h-3.5 w-3.5 flex-none" aria-hidden="true" />;
}

/** The logs this tab has held or sent, kept in step with the shared queue. */
function useSessionLogs(): SessionLog[] {
  const nextIdRef = useRef(1);
  // Logs queued on another page moments ago (the panel, then here) count too,
  // held or already on the wire; their `sent` settles them like any other.
  const [logs, setLogs] = useState<SessionLog[]>(() => {
    const at = new Date().toISOString();
    return careLogQueue
      .pending()
      .map((p, i) => ({ ...p, id: -(i + 1), at, state: 'held' as const }));
  });

  useEffect(
    () =>
      careLogQueue.subscribe((event) => {
        if (event.type === 'held') {
          const log: SessionLog = {
            id: nextIdRef.current++,
            plantUuid: event.plantUuid,
            activity: event.activity,
            name: event.name,
            at: new Date().toISOString(),
            state: 'held',
          };
          setLogs((current) => [...current, log]);
          return;
        }
        if (event.type === 'sending') return; // still on its way: it stays as it is
        setLogs((current) => {
          // The newest held log for this plant and activity is the one settling.
          let index = -1;
          current.forEach((l, i) => {
            if (
              l.state === 'held' &&
              l.plantUuid === event.plantUuid &&
              l.activity === event.activity
            )
              index = i;
          });
          if (index === -1) return current;
          if (event.type === 'sent') {
            const sent: SessionLog = { ...current[index], state: 'sent', logUuid: event.logUuid };
            return current.map((l, i) => (i === index ? sent : l));
          }
          // undone or failed: it never happened.
          return current.filter((_, i) => i !== index);
        });
      }),
    []
  );

  return logs;
}

/**
 * Which Today rows to keep off the list because their log is in the queue.
 * Keyed by plant + activity, as the queue is (one held log per pair), and
 * naming the ticked task when this page ticked it: two open waterings for
 * one plant then hide one row, not both. A log held elsewhere (the panel)
 * names no task, so the earliest due row for it hides: the server completes
 * the earliest. Undone or failed: shown again at once. Sent: hidden until
 * the list reloads (`sent` triggers it), then the server's list decides; so
 * after a reload the row gone may be the earliest, not the one ticked.
 */
interface HiddenLog {
  task: string | null;
  /** The list shown when the log was sent; a newer list ends the hiding. */
  sentWith?: MyPlantList | null;
}

function useHiddenLogs(list: MyPlantList | null) {
  const [hidden, setHidden] = useState<ReadonlyMap<string, HiddenLog>>(
    () =>
      new Map(
        careLogQueue
          .pending()
          .map((p): [string, HiddenLog] => [keyOf(p.plantUuid, p.activity), { task: null }])
      )
  );
  const listRef = useRef(list);
  useEffect(() => {
    listRef.current = list;
  }, [list]);

  useEffect(
    () =>
      careLogQueue.subscribe((event) => {
        if (event.type === 'sending') return; // still hidden until it settles
        const key = keyOf(event.plantUuid, event.activity);
        setHidden((current) => {
          const entry = current.get(key);
          if (event.type === 'held') {
            if (entry && entry.sentWith === undefined) return current;
            return new Map(current).set(key, { task: null });
          }
          if (!entry) return current;
          const next = new Map(current);
          if (event.type === 'sent') next.set(key, { ...entry, sentWith: listRef.current });
          else next.delete(key);
          return next;
        });
      }),
    []
  );

  // A reload after a send: drop what it settled.
  useEffect(() => {
    setHidden((current) => {
      const stale = Array.from(current.entries()).filter(
        ([, e]) => e.sentWith !== undefined && e.sentWith !== list
      );
      if (stale.length === 0) return current;
      const next = new Map(current);
      stale.forEach(([key]) => next.delete(key));
      return next;
    });
  }, [list]);

  const hide = useCallback((key: string, task: string) => {
    setHidden((current) => new Map(current).set(key, { task }));
  }, []);

  const tasks = useCallback(
    (shown: MyPlantList | null): ReadonlySet<string> => {
      const out = new Set<string>();
      hidden.forEach((entry, key) => {
        if (entry.sentWith !== undefined && entry.sentWith !== shown) return;
        if (entry.task) {
          out.add(entry.task);
          return;
        }
        const earliest = (shown?.due_today ?? [])
          .filter((t) => LOGGABLE[t.task_type] && keyOf(t.plant_uuid, t.task_type) === key)
          .sort((a, b) => Date.parse(a.scheduled_date) - Date.parse(b.scheduled_date))[0];
        if (earliest) out.add(earliest.task_uuid);
      });
      return out;
    },
    [hidden]
  );

  return useMemo(() => ({ hide, tasks }), [hide, tasks]);
}

/** Today's date, re-read on focus and once a minute; a new object only when the day changes. */
function useLocalDay(): Date {
  const [now, setNow] = useState(() => new Date());
  const intervalRef = useRef<ReturnType<typeof setInterval> | null>(null);

  useEffect(() => {
    const check = () =>
      setNow((prev) => {
        const next = new Date();
        return next.toDateString() === prev.toDateString() ? prev : next;
      });
    window.addEventListener('focus', check);
    intervalRef.current = setInterval(check, DAY_CHECK_MS);
    return () => {
      window.removeEventListener('focus', check);
      if (intervalRef.current) clearInterval(intervalRef.current);
      intervalRef.current = null;
    };
  }, []);

  return now;
}

interface CareRowProps {
  row: Row;
  photo: string | null;
  /** The check box (Today), the done mark (Done), or nothing (Upcoming, or a type Care cannot log). */
  end?: ReactNode;
  leaving?: boolean;
}

function CareRow({ row, photo, end, leaving = false }: CareRowProps) {
  return (
    <li
      data-care-row={row.logKey}
      data-care-task={row.key}
      className={leaving ? 'care-row-out' : undefined}
    >
      <div className="flex items-center gap-3 rounded-lg border border-line bg-surface-2 p-2.5">
        <Link
          to={`/my-plants/${row.plantUuid}`}
          className="flex min-h-12 min-w-0 flex-1 items-center gap-3 rounded-md focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-secondary"
        >
          <span className="h-12 w-12 flex-none overflow-hidden rounded-sm">
            <PlantPhoto src={photo} toneKey={row.plantUuid} />
          </span>
          <span className="min-w-0">
            <span className="block truncate text-body-lg font-semibold text-ink">{row.name}</span>
            <span
              className={`mt-0.5 flex items-center gap-1.5 text-meta ${
                row.late ? 'font-medium text-berry' : 'text-ink-3'
              }`}
            >
              <TypeIcon type={row.taskType} />
              <span className="truncate">{row.meta}</span>
            </span>
          </span>
        </Link>
        {end}
      </div>
    </li>
  );
}

interface GroupProps {
  title: string;
  rows: Row[];
  render: (row: Row) => ReactNode;
}

function Group({ title, rows, render }: GroupProps) {
  const id = useId();
  if (rows.length === 0) return null;
  return (
    <section className="mt-5 first:mt-0">
      <h2
        id={id}
        className="mx-0.5 mb-2 text-meta font-semibold uppercase tracking-wide text-ink-3"
      >
        {title}
      </h2>
      <ul aria-labelledby={id} className="flex flex-col gap-2">
        {rows.map(render)}
      </ul>
    </section>
  );
}

function Empty({ title, body }: { title: string; body?: string }) {
  return (
    <div className="flex flex-col items-center rounded-lg border border-dashed border-line-2 px-6 py-10 text-center">
      <p className="gt-h3 text-ink">{title}</p>
      {body && <p className="mt-1.5 text-body text-ink-2">{body}</p>}
    </div>
  );
}

function ListSkeleton() {
  return (
    <SkeletonStatus label="Loading your care list">
      <div className="flex flex-col gap-2">
        {Array.from({ length: 3 }, (_, i) => (
          <div
            key={i}
            className="flex items-center gap-3 rounded-lg border border-line bg-surface-2 p-2.5"
          >
            <SkeletonBlock className="h-12 w-12" />
            <div className="flex-1">
              <SkeletonBlock className="h-4 w-1/2" />
              <SkeletonBlock className="mt-1.5 h-3 w-1/3" />
            </div>
          </div>
        ))}
      </div>
    </SkeletonStatus>
  );
}

export default function CarePage() {
  const { data, error, loading, reload } = useMyPlantsList();
  const { log, pending } = useLogCare();
  const sessionLogs = useSessionLogs();
  const now = useLocalDay();
  // A new local day changes what is due: fetch the list again (not on mount,
  // where the list hook already loads).
  const firstDayRef = useRef(now);
  useEffect(() => {
    if (now !== firstDayRef.current) void reload();
  }, [now, reload]);
  const [tab, setTab] = useState<TabKey>('today');
  const [retrying, setRetrying] = useState(false);
  /** Today rows (by task uuid) checked moments ago, playing their exit. */
  const [leaving, setLeaving] = useState<ReadonlySet<string>>(new Set());
  const hiddenLogs = useHiddenLogs(data);
  const { hide } = hiddenLogs;
  /** Plant + activity → the task row last ticked for it, for Undo's focus. */
  const tickedRowRef = useRef(new Map<string, string>());
  const leaveTimersRef = useRef(new Map<string, ReturnType<typeof setTimeout>>());
  const tabRefs = useRef<Partial<Record<TabKey, HTMLButtonElement | null>>>({});
  const todayPanelRef = useRef<HTMLDivElement | null>(null);
  const baseId = useId();

  useEffect(() => {
    const timers = leaveTimersRef.current;
    return () => {
      timers.forEach((t) => clearTimeout(t));
      timers.clear();
    };
  }, []);

  // Undo after a row has left: the toast's Undo had nowhere to send focus back
  // (the check box it came from is gone), so put it on the row's new check box.
  useEffect(() => {
    let frame = 0;
    const unsubscribe = careLogQueue.subscribe((event) => {
      if (event.type !== 'undone') return;
      const key = keyOf(event.plantUuid, event.activity);
      cancelAnimationFrame(frame);
      frame = requestAnimationFrame(() => {
        const active = document.activeElement;
        // Focus parked on the list (its row left) counts as nowhere too.
        const parked = active === todayPanelRef.current;
        if (active && active !== document.body && active.isConnected && !parked) return;
        // Only on Today: a check box in a hidden panel cannot take focus.
        if (todayPanelRef.current?.hidden) return;
        const task = tickedRowRef.current.get(key);
        const panel = todayPanelRef.current;
        const box =
          (task &&
            panel?.querySelector<HTMLElement>(`[data-care-task="${task}"] [role="checkbox"]`)) ||
          panel?.querySelector<HTMLElement>(`[data-care-row="${key}"] [role="checkbox"]`);
        (box ?? todayPanelRef.current)?.focus({ preventScroll: true });
      });
    });
    return () => {
      cancelAnimationFrame(frame);
      unsubscribe();
    };
  }, []);

  const list: MyPlantList | null = data;
  const plants = useMemo(() => list?.results ?? [], [list]);
  const photoOf = useMemo(() => {
    const byUuid = new Map<string, MyPlantCard>(plants.map((p) => [p.uuid, p]));
    return (uuid: string) => byUuid.get(uuid)?.photo_url ?? null;
  }, [plants]);

  /** Today rows whose log is held or sending (or sent, until the list reloads). */
  const hiddenTasks = useMemo(() => hiddenLogs.tasks(list), [hiddenLogs, list]);

  const todayRows = useMemo(() => {
    const rows: Row[] = (list?.due_today ?? [])
      .filter((t) => !hiddenTasks.has(t.task_uuid) || leaving.has(t.task_uuid))
      .map((t) => ({
        key: t.task_uuid,
        logKey: LOGGABLE[t.task_type] ? keyOf(t.plant_uuid, t.task_type) : undefined,
        plantUuid: t.plant_uuid,
        name: t.plant_name,
        taskType: t.task_type,
        meta: `${taskTypeLabel(t.task_type)} · ${dueLabel(t.scheduled_date, now)}`,
        bucket: bucket(t.scheduled_date, now),
        date: t.scheduled_date,
      }))
      // Local days decide: a task the server counts as due but that falls on
      // the viewer's tomorrow belongs under Upcoming, not here.
      .filter((r) => r.bucket === 'late' || r.bucket === 'today')
      .map(({ bucket: b, ...r }) => ({ ...r, late: b === 'late' }))
      .sort((a, b) => Date.parse(a.date) - Date.parse(b.date));
    return { late: rows.filter((r) => r.late), today: rows.filter((r) => !r.late) };
  }, [list, hiddenTasks, leaving, now]);

  const todayCount = [...todayRows.late, ...todayRows.today].filter(
    (r) => !leaving.has(r.key)
  ).length;

  const upcomingRows = useMemo(() => {
    const rows = plants
      .flatMap((p) =>
        p.next_tasks.map((t) => ({
          key: t.uuid,
          plantUuid: p.uuid,
          name: p.common_name.trim() || p.scientific_name,
          taskType: t.task_type,
          meta: `${taskTypeLabel(t.task_type)} · ${shortDate(t.scheduled_date)}`,
          date: t.scheduled_date,
          bucket: bucket(t.scheduled_date, now),
        }))
      )
      .sort((a, b) => Date.parse(a.date) - Date.parse(b.date));
    return {
      week: rows.filter((r) => r.bucket === 'week'),
      later: rows.filter((r) => r.bucket === 'later'),
    };
  }, [plants, now]);

  const doneRows = useMemo(() => {
    const server = list?.done_recent ?? [];
    const serverIds = new Set(server.map((d) => d.log_uuid));
    const rows: Row[] = [
      // A sent log the server already lists shows once, as the server's.
      ...sessionLogs
        .filter((l) => !(l.logUuid && serverIds.has(l.logUuid)))
        .map((l) => ({ ...l, key: `s-${l.id}`, date: l.at })),
      ...server.map((d) => ({
        key: d.log_uuid,
        plantUuid: d.plant_uuid,
        name: d.plant_name,
        activity: d.activity_type,
        date: d.log_date,
      })),
    ].map((d) => ({
      key: d.key,
      plantUuid: d.plantUuid,
      name: d.name,
      taskType: d.activity,
      meta: `${doneVerb(d.activity)} · ${doneDay(d.date, now)}`,
      date: d.date,
    }));
    return rows.sort((a, b) => Date.parse(b.date) - Date.parse(a.date));
  }, [list, sessionLogs, now]);

  const tick = useCallback(
    (row: Row) => {
      const activity = LOGGABLE[row.taskType];
      if (!activity) return;
      // One log per plant and activity is held at a time: a sibling row's
      // tick (two open waterings) is refused, so it must not leave as logged.
      if (pending(row.plantUuid, activity)) return;
      if (!log(row.plantUuid, activity, row.name)) return;
      const logKey = keyOf(row.plantUuid, activity);
      // After `log`: its `held` event already hid this plant and activity
      // without a task; this names the row that was ticked.
      hide(logKey, row.key);
      tickedRowRef.current.set(logKey, row.key);
      const key = row.key;
      setLeaving((current) => new Set(current).add(key));
      const timers = leaveTimersRef.current;
      const old = timers.get(key);
      if (old) clearTimeout(old);
      timers.set(
        key,
        setTimeout(() => {
          timers.delete(key);
          // Focus was on the row that is leaving: keep it in the list, not on <body>.
          const active = document.activeElement;
          if (active instanceof HTMLElement && active.closest(`[data-care-task="${key}"]`)) {
            todayPanelRef.current?.focus({ preventScroll: true });
          }
          setLeaving((current) => {
            const next = new Set(current);
            next.delete(key);
            return next;
          });
        }, ROW_EXIT_MS)
      );
    },
    [log, pending, hide]
  );

  const onTabKey = (event: KeyboardEvent<HTMLDivElement>) => {
    const at = TABS.indexOf(tab);
    let next: number;
    if (event.key === 'ArrowRight') next = (at + 1) % TABS.length;
    else if (event.key === 'ArrowLeft') next = (at - 1 + TABS.length) % TABS.length;
    else if (event.key === 'Home') next = 0;
    else if (event.key === 'End') next = TABS.length - 1;
    else return;
    event.preventDefault();
    setTab(TABS[next]);
    tabRefs.current[TABS[next]]?.focus();
  };

  const retry = async () => {
    setRetrying(true);
    await reload();
    setRetrying(false);
  };

  const tabLabel: Record<TabKey, string> = {
    today: `Today · ${loading ? '…' : todayCount}`,
    upcoming: 'Upcoming',
    done: 'Done',
  };
  const tabId = (key: TabKey) => `${baseId}-tab-${key}`;
  const panelId = (key: TabKey) => `${baseId}-panel-${key}`;

  const checkBox = (row: Row) => {
    if (!row.logKey) return null;
    const checked = leaving.has(row.key);
    return (
      <button
        type="button"
        role="checkbox"
        aria-checked={checked}
        aria-label={`${taskTypeLabel(row.taskType)} ${row.name}`}
        // aria-disabled, not disabled: disabling the focused box drops focus
        // to <body> before the row's exit timer can rescue it.
        aria-disabled={checked}
        onClick={() => {
          if (!checked) tick(row);
        }}
        className={`grid h-11 w-11 flex-none place-items-center rounded-md border-2 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-secondary motion-safe:transition-colors ${
          checked
            ? 'border-primary bg-primary text-on-primary'
            : 'border-line-2 bg-surface text-primary/40 hover:border-primary hover:text-primary'
        }`}
      >
        <Check className="h-5 w-5" strokeWidth={2.5} aria-hidden="true" />
      </button>
    );
  };

  const doneMark = (
    <span
      aria-hidden="true"
      className="grid h-11 w-11 flex-none place-items-center rounded-md bg-primary text-on-primary"
    >
      <Check className="h-5 w-5" strokeWidth={2.5} />
    </span>
  );

  let panels;
  if (loading) {
    panels = <ListSkeleton />;
  } else if (error !== null && data === null) {
    panels = (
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
  } else {
    const panelProps = (key: TabKey) => ({
      id: panelId(key),
      role: 'tabpanel',
      'aria-labelledby': tabId(key),
      hidden: tab !== key,
      tabIndex: 0,
      className:
        'rounded-lg focus-visible:outline-2 focus-visible:outline-offset-4 focus-visible:outline-secondary',
    });
    panels = (
      <>
        <div {...panelProps('today')} ref={todayPanelRef}>
          {todayCount === 0 && leaving.size === 0 ? (
            <Empty title="Nothing due today" body="What comes next is under Upcoming." />
          ) : (
            <>
              <Group
                title="Late"
                rows={todayRows.late}
                render={(row) => (
                  <CareRow
                    key={row.key}
                    row={row}
                    photo={photoOf(row.plantUuid)}
                    end={checkBox(row)}
                    leaving={leaving.has(row.key)}
                  />
                )}
              />
              <Group
                title="Today"
                rows={todayRows.today}
                render={(row) => (
                  <CareRow
                    key={row.key}
                    row={row}
                    photo={photoOf(row.plantUuid)}
                    end={checkBox(row)}
                    leaving={leaving.has(row.key)}
                  />
                )}
              />
            </>
          )}
        </div>
        <div {...panelProps('upcoming')}>
          {upcomingRows.week.length + upcomingRows.later.length === 0 ? (
            <Empty title="Nothing due in the next two weeks" />
          ) : (
            <>
              <Group
                title="This week"
                rows={upcomingRows.week}
                render={(row) => <CareRow key={row.key} row={row} photo={photoOf(row.plantUuid)} />}
              />
              <Group
                title="Later"
                rows={upcomingRows.later}
                render={(row) => <CareRow key={row.key} row={row} photo={photoOf(row.plantUuid)} />}
              />
            </>
          )}
        </div>
        <div {...panelProps('done')}>
          {doneRows.length === 0 ? (
            <Empty
              title="Nothing logged this week"
              body="Tick a plant under Today and it shows here."
            />
          ) : (
            <ul className="flex flex-col gap-2">
              {doneRows.map((row) => (
                <CareRow key={row.key} row={row} photo={photoOf(row.plantUuid)} end={doneMark} />
              ))}
            </ul>
          )}
        </div>
      </>
    );
  }

  return (
    <div className="mx-auto max-w-3xl px-4 py-8 sm:px-6 lg:px-8">
      <PageMeta title="Care · Houseplant MD" />
      <Link
        to="/my-plants"
        className="inline-flex min-h-11 items-center gap-1 text-body-sm font-medium text-ink-2 hover:text-ink focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-secondary"
      >
        <ChevronLeft aria-hidden="true" className="h-4 w-4" />
        My Plants
      </Link>
      <h1 className="gt-h1 mt-2 text-ink md:text-hero">Care</h1>

      <div
        role="tablist"
        aria-label="Care"
        onKeyDown={onTabKey}
        className="mb-5 mt-4 grid max-w-md grid-cols-3 gap-1 rounded-md border border-line bg-surface-3 p-1"
      >
        {TABS.map((key) => {
          const selected = tab === key;
          return (
            <button
              key={key}
              ref={(el) => {
                tabRefs.current[key] = el;
              }}
              id={tabId(key)}
              type="button"
              role="tab"
              aria-selected={selected}
              aria-controls={panelId(key)}
              tabIndex={selected ? 0 : -1}
              onClick={() => setTab(key)}
              className={`min-h-11 rounded-sm px-2 text-body-sm font-semibold focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-secondary motion-safe:transition-colors ${
                selected ? 'bg-surface-2 text-ink shadow-1' : 'text-ink-3 hover:text-ink'
              }`}
            >
              {tabLabel[key]}
            </button>
          );
        })}
      </div>

      {panels}
      <CareLogToast />
    </div>
  );
}

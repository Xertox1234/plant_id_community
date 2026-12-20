import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { act, fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter, Route, Routes, useLocation } from 'react-router-dom';
import CarePage from './CarePage';
import { careLogQueue, resetCareLogQueueForTests } from '../../services/careLogQueue';
import type { DoneRecent, DueTodayTask, MyPlantCard, MyPlantList } from '../../types/myPlants';

const svc = vi.hoisted(() => ({
  list: vi.fn(),
  log: vi.fn(),
  logOnUnload: vi.fn(() => Promise.resolve({})),
  warmUnload: vi.fn(),
}));

// Keep the real error classes: the list hook branches on `instanceof`.
vi.mock('../../services/myPlantsService', async () => {
  const actual = await vi.importActual<typeof import('../../services/myPlantsService')>(
    '../../services/myPlantsService'
  );
  return { ...actual, myPlantsService: svc };
});

/** Noon, `n` local days from today. */
const inDays = (n: number, hour = 12) => {
  const now = new Date();
  return new Date(now.getFullYear(), now.getMonth(), now.getDate() + n, hour).toISOString();
};

/** The page's own short date ("Sun, Dec 21"), computed the same way. */
const shortDate = (iso: string) =>
  new Date(iso).toLocaleDateString(undefined, { weekday: 'short', month: 'short', day: 'numeric' });

const card = (uuid: string, name: string, over: Partial<MyPlantCard> = {}): MyPlantCard => ({
  uuid,
  common_name: name,
  scientific_name: `${name} sp.`,
  photo_url: null,
  health: { status: 'healthy', label: 'Healthy', source: 'default', summary: '', updated_at: null },
  next_tasks: [],
  added_at: '2026-12-01T10:00:00Z',
  ...over,
});

const due = (task: string, plant: MyPlantCard, when: string, type = 'watering'): DueTodayTask => ({
  task_uuid: task,
  plant_uuid: plant.uuid,
  plant_name: plant.common_name,
  task_type: type,
  scheduled_date: when,
});

const done = (log: string, plant: MyPlantCard, when: string, type = 'watering'): DoneRecent => ({
  log_uuid: log,
  plant_uuid: plant.uuid,
  plant_name: plant.common_name,
  activity_type: type,
  log_date: when,
});

const MONSTERA = card('p-1', 'Monstera', { photo_url: 'https://img.test/monstera.webp' });
const LILY = card('p-2', 'Peace lily');
const SNAKE = card('p-3', 'Snake plant');

function Where() {
  const { pathname } = useLocation();
  return <span data-testid="where">{pathname}</span>;
}

const renderPage = () =>
  render(
    <MemoryRouter initialEntries={['/my-plants/care']}>
      <Routes>
        <Route path="/my-plants/care" element={<CarePage />} />
        <Route path="/my-plants/:plantUuid" element={<p>panel</p>} />
      </Routes>
      <Where />
    </MemoryRouter>
  );

async function openTab(name: RegExp | string) {
  const tab = await screen.findByRole('tab', { name });
  fireEvent.click(tab);
  return screen.getByRole('tabpanel', { name: tab.textContent ?? '' });
}

beforeEach(() => {
  resetCareLogQueueForTests();
  svc.list.mockReset();
  svc.log.mockReset().mockResolvedValue({ log_uuid: 'l-new', next_scheduled_date: null });
  svc.logOnUnload.mockReset().mockResolvedValue({});
});

afterEach(() => {
  resetCareLogQueueForTests();
  vi.useRealTimers();
});

describe('CarePage', () => {
  it('buckets by local day', async () => {
    const list: MyPlantList = {
      due_today: [
        due('t-1', LILY, inDays(-1)),
        due('t-2', MONSTERA, inDays(0)),
        due('t-3', SNAKE, inDays(0), 'repotting'),
      ],
      done_recent: [],
      results: [
        card('p-1', 'Monstera', {
          photo_url: MONSTERA.photo_url,
          next_tasks: [
            { uuid: 'n-1', task_type: 'watering', scheduled_date: inDays(7) },
            { uuid: 'n-2', task_type: 'fertilizing', scheduled_date: inDays(8) },
          ],
        }),
        card('p-2', 'Peace lily', {
          next_tasks: [
            { uuid: 'n-3', task_type: 'watering', scheduled_date: inDays(14) },
            { uuid: 'n-4', task_type: 'watering', scheduled_date: inDays(15) },
          ],
        }),
        SNAKE,
      ],
    };
    svc.list.mockResolvedValue(list);
    renderPage();

    expect(await screen.findByRole('heading', { level: 1, name: 'Care' })).toBeInTheDocument();
    expect(screen.getByRole('link', { name: /My Plants/ })).toHaveAttribute('href', '/my-plants');

    const today = await screen.findByRole('tabpanel', { name: 'Today · 3' });
    const late = within(today).getByRole('list', { name: 'Late' });
    expect(within(late).getByText('Peace lily')).toBeInTheDocument();
    expect(within(late).getByText('Water · was due yesterday')).toBeInTheDocument();
    expect(within(late).getByRole('checkbox', { name: 'Water Peace lily' })).toBeInTheDocument();

    const due0 = within(today).getByRole('list', { name: 'Today' });
    expect(within(due0).getByText('Water · Today')).toBeInTheDocument();
    expect(within(due0).getByText('Repot · Today')).toBeInTheDocument();
    // Only watering and feeding are logged here: the repot row has no check box.
    expect(within(due0).getAllByRole('checkbox')).toHaveLength(1);
    // The thumbnail comes from the plant's card.
    expect(due0.querySelector('img')).toHaveAttribute('src', 'https://img.test/monstera.webp');

    const upcoming = await openTab('Upcoming');
    const week = within(upcoming).getByRole('list', { name: 'This week' });
    expect(within(week).getByText(`Water · ${shortDate(inDays(7))}`)).toBeInTheDocument();
    const later = within(upcoming).getByRole('list', { name: 'Later' });
    expect(within(later).getByText(`Fertilize · ${shortDate(inDays(8))}`)).toBeInTheDocument();
    expect(within(later).getByText(`Water · ${shortDate(inDays(14))}`)).toBeInTheDocument();
    // Beyond two weeks is not shown.
    expect(within(upcoming).queryByText(`Water · ${shortDate(inDays(15))}`)).toBeNull();
  });

  it('day buckets move when the date changes', async () => {
    vi.useFakeTimers({ shouldAdvanceTime: true });
    vi.setSystemTime(new Date(2026, 11, 20, 23, 59, 30));
    svc.list.mockResolvedValue({
      due_today: [due('t-1', LILY, new Date(2026, 11, 20, 9).toISOString())],
      done_recent: [],
      results: [LILY],
    });
    renderPage();
    const today = await screen.findByRole('tabpanel', { name: 'Today · 1' });
    expect(within(today).getByText('Water · Today')).toBeInTheDocument();

    expect(svc.list).toHaveBeenCalledTimes(1);

    await act(async () => {
      await vi.advanceTimersByTimeAsync(60_000);
    });
    expect(within(today).getByRole('list', { name: 'Late' })).toBeInTheDocument();
    expect(within(today).getByText('Water · was due yesterday')).toBeInTheDocument();
    // A new day: what is due has changed, so the list is fetched again.
    await waitFor(() => expect(svc.list).toHaveBeenCalledTimes(2));
  });

  it('splits Today from Upcoming at local midnight', async () => {
    vi.useFakeTimers({ shouldAdvanceTime: true });
    vi.setSystemTime(new Date(2026, 11, 20, 22, 0));
    const lateTonight = new Date(2026, 11, 20, 23, 30).toISOString();
    const pastMidnight = new Date(2026, 11, 21, 0, 30).toISOString();
    svc.list.mockResolvedValue({
      // A UTC-day server could list both; Care goes by the viewer's local day.
      due_today: [due('t-1', LILY, lateTonight), due('t-2', MONSTERA, pastMidnight)],
      done_recent: [],
      results: [
        card('p-2', 'Peace lily', {
          next_tasks: [{ uuid: 't-1', task_type: 'watering', scheduled_date: lateTonight }],
        }),
        card('p-1', 'Monstera', {
          next_tasks: [{ uuid: 't-2', task_type: 'watering', scheduled_date: pastMidnight }],
        }),
      ],
    });
    renderPage();

    const today = await screen.findByRole('tabpanel', { name: 'Today · 1' });
    const due0 = within(today).getByRole('list', { name: 'Today' });
    expect(within(due0).getByText('Peace lily')).toBeInTheDocument();
    expect(within(today).queryByText('Monstera')).toBeNull();

    const upcoming = await openTab('Upcoming');
    const week = within(upcoming).getByRole('list', { name: 'This week' });
    expect(within(week).getByText('Monstera')).toBeInTheDocument();
    expect(within(week).getByText(`Water · ${shortDate(pastMidnight)}`)).toBeInTheDocument();
    expect(within(upcoming).queryByText('Peace lily')).toBeNull();
  });

  it('a double click on a check box logs once', async () => {
    vi.useFakeTimers({ shouldAdvanceTime: true });
    svc.list.mockResolvedValue({
      due_today: [due('t-1', LILY, inDays(0))],
      done_recent: [],
      results: [LILY],
    });
    renderPage();
    const today = await screen.findByRole('tabpanel', { name: 'Today · 1' });
    const box = within(today).getByRole('checkbox', { name: 'Water Peace lily' });

    fireEvent.click(box);
    // aria-disabled, not disabled: a disabled box would drop focus to <body>.
    expect(box).toHaveAttribute('aria-disabled', 'true');
    expect(box).not.toBeDisabled();
    expect(box).toHaveAttribute('aria-checked', 'true');
    fireEvent.click(box);

    await act(async () => {
      await vi.advanceTimersByTimeAsync(5000);
    });
    expect(svc.log).toHaveBeenCalledTimes(1);
    expect(svc.log).toHaveBeenCalledWith('p-2', 'watering');
  });

  it('Undo after the row has left puts focus on its check box again', async () => {
    vi.useFakeTimers({ shouldAdvanceTime: true });
    svc.list.mockResolvedValue({
      due_today: [due('t-1', LILY, inDays(0)), due('t-2', MONSTERA, inDays(0), 'fertilizing')],
      done_recent: [],
      results: [MONSTERA, LILY],
    });
    renderPage();
    const today = await screen.findByRole('tabpanel', { name: 'Today · 2' });
    const box = within(today).getByRole('checkbox', { name: 'Fertilize Monstera' });
    box.focus();
    fireEvent.click(box);
    await waitFor(() => expect(within(today).queryByText('Monstera')).toBeNull());
    expect(box.isConnected).toBe(false);

    fireEvent.click(await screen.findByRole('button', { name: 'Undo' }));
    await waitFor(() =>
      expect(screen.getByRole('checkbox', { name: 'Fertilize Monstera' })).toHaveFocus()
    );
  });

  it('checking a row logs it, and it shows under Done', async () => {
    vi.useFakeTimers({ shouldAdvanceTime: true });
    svc.list.mockResolvedValue({
      due_today: [due('t-1', LILY, inDays(0)), due('t-2', MONSTERA, inDays(0), 'fertilizing')],
      done_recent: [],
      results: [MONSTERA, LILY],
    });
    svc.log.mockResolvedValue({ log_uuid: 'l-9', next_scheduled_date: null });
    renderPage();
    const today = await screen.findByRole('tabpanel', { name: 'Today · 2' });

    fireEvent.click(within(today).getByRole('checkbox', { name: 'Fertilize Monstera' }));
    // The toast is mounted on this page, with Undo.
    expect(await screen.findByText('Fed Monstera')).toBeInTheDocument();
    await waitFor(() => expect(within(today).queryByText('Monstera')).toBeNull());
    expect(screen.getByRole('tab', { name: 'Today · 1' })).toBeInTheDocument();

    let doneTab = await openTab('Done');
    expect(within(doneTab).getByText('Monstera')).toBeInTheDocument();
    expect(within(doneTab).getByText('Fed · Today')).toBeInTheDocument();

    // Undo while held: it leaves Done and is due again.
    fireEvent.click(screen.getByRole('button', { name: 'Undo' }));
    expect(within(doneTab).queryByText('Monstera')).toBeNull();
    expect(screen.getByRole('tab', { name: 'Today · 2' })).toBeInTheDocument();
    expect(svc.log).not.toHaveBeenCalled();

    // Log the lily for real: the server's copy of the same log shows once.
    const todayAgain = await openTab(/Today/);
    fireEvent.click(within(todayAgain).getByRole('checkbox', { name: 'Water Peace lily' }));
    svc.list.mockResolvedValue({
      due_today: [due('t-2', MONSTERA, inDays(0), 'fertilizing')],
      done_recent: [done('l-9', LILY, new Date().toISOString())],
      results: [MONSTERA, LILY],
    });
    await act(async () => {
      await vi.advanceTimersByTimeAsync(5000);
    });
    expect(svc.log).toHaveBeenCalledWith('p-2', 'watering');
    await waitFor(() => expect(svc.list).toHaveBeenCalledTimes(2));

    doneTab = await openTab('Done');
    await waitFor(() => expect(within(doneTab).getAllByText('Peace lily')).toHaveLength(1));
    expect(within(doneTab).getByText('Watered · Today')).toBeInTheDocument();
  });

  it('a sent log stops hiding: a later due row for the same plant shows after the reload', async () => {
    vi.useFakeTimers({ shouldAdvanceTime: true });
    svc.list.mockResolvedValueOnce({
      due_today: [due('t-1', LILY, inDays(0))],
      done_recent: [],
      results: [LILY],
    });
    let answer: (list: MyPlantList) => void = () => undefined;
    svc.list.mockImplementationOnce(
      () =>
        new Promise<MyPlantList>((resolve) => {
          answer = resolve;
        })
    );
    renderPage();
    const today = await screen.findByRole('tabpanel', { name: 'Today · 1' });
    fireEvent.click(within(today).getByRole('checkbox', { name: 'Water Peace lily' }));
    await act(async () => {
      await vi.advanceTimersByTimeAsync(5000);
    });
    expect(svc.log).toHaveBeenCalledTimes(1);
    await waitFor(() => expect(svc.list).toHaveBeenCalledTimes(2));

    // Sent, but the reload has not answered: the ticked row stays off Today.
    expect(within(today).queryByText('Peace lily')).toBeNull();
    expect(screen.getByRole('tab', { name: 'Today · 0' })).toBeInTheDocument();

    // The reload lists a new due watering for the lily (a new day, a short
    // schedule): it is not the one just logged, so it shows.
    await act(async () => {
      answer({
        due_today: [due('t-9', LILY, inDays(0))],
        done_recent: [done('l-new', LILY, new Date().toISOString())],
        results: [LILY],
      });
    });
    expect(await screen.findByRole('tab', { name: 'Today · 1' })).toBeInTheDocument();
    expect(within(today).getByRole('checkbox', { name: 'Water Peace lily' })).toBeInTheDocument();
  });

  it('two waterings due for one plant: ticking one hides only that one', async () => {
    vi.useFakeTimers({ shouldAdvanceTime: true });
    svc.list.mockResolvedValue({
      due_today: [due('t-late', LILY, inDays(-1)), due('t-now', LILY, inDays(0))],
      done_recent: [],
      results: [LILY],
    });
    renderPage();
    const today = await screen.findByRole('tabpanel', { name: 'Today · 2' });
    const late = within(today).getByRole('list', { name: 'Late' });
    fireEvent.click(within(late).getByRole('checkbox', { name: 'Water Peace lily' }));
    await act(async () => {
      await vi.advanceTimersByTimeAsync(300);
    });

    expect(within(today).queryByRole('list', { name: 'Late' })).toBeNull();
    const due0 = within(today).getByRole('list', { name: 'Today' });
    const other = within(due0).getByRole('checkbox', { name: 'Water Peace lily' });
    expect(other).toHaveAttribute('aria-checked', 'false');
    expect(screen.getByRole('tab', { name: 'Today · 1' })).toBeInTheDocument();

    // One log per plant and activity is held at a time: the sibling's tick
    // is refused, so it does not leave as if logged.
    fireEvent.click(other);
    await act(async () => {
      await vi.advanceTimersByTimeAsync(300);
    });
    expect(within(due0).getByRole('checkbox', { name: 'Water Peace lily' })).toHaveAttribute(
      'aria-checked',
      'false'
    );
    await act(async () => {
      await vi.advanceTimersByTimeAsync(5000);
    });
    expect(svc.log).toHaveBeenCalledTimes(1);
  });

  it('a log held on another page hides only the earliest due row for it', async () => {
    svc.list.mockResolvedValue({
      due_today: [due('t-late', LILY, inDays(-1)), due('t-now', LILY, inDays(0))],
      done_recent: [],
      results: [LILY],
    });
    careLogQueue.hold('p-2', 'watering', 'Peace lily');
    renderPage();
    const today = await screen.findByRole('tabpanel', { name: 'Today · 1' });
    expect(within(today).queryByRole('list', { name: 'Late' })).toBeNull();
    expect(within(today).getByRole('list', { name: 'Today' })).toBeInTheDocument();
  });

  it('every log already in the queue on mount is hidden from Today and shown in Done', async () => {
    vi.useFakeTimers({ shouldAdvanceTime: true });
    svc.list.mockResolvedValue({
      due_today: [
        due('t-1', LILY, inDays(0)),
        due('t-2', MONSTERA, inDays(0)),
        due('t-3', SNAKE, inDays(0), 'fertilizing'),
      ],
      done_recent: [],
      results: [MONSTERA, LILY, SNAKE],
    });
    let land: (v: { log_uuid: string; next_scheduled_date: null }) => void = () => undefined;
    svc.log.mockImplementationOnce(
      () =>
        new Promise((resolve) => {
          land = resolve;
        })
    );
    // Held on other pages before Care mounts: one already on the wire, two held.
    careLogQueue.hold('p-2', 'watering', 'Peace lily');
    await act(async () => {
      await vi.advanceTimersByTimeAsync(5000);
    });
    expect(svc.log).toHaveBeenCalledWith('p-2', 'watering'); // sending, not settled
    careLogQueue.hold('p-1', 'watering', 'Monstera');
    careLogQueue.hold('p-3', 'fertilizing', 'Snake plant');

    renderPage();
    const today = await screen.findByRole('tabpanel', { name: 'Today · 0' });
    expect(within(today).queryByRole('checkbox')).toBeNull();

    const doneTab = await openTab('Done');
    expect(within(doneTab).getByText('Peace lily')).toBeInTheDocument();
    expect(within(doneTab).getByText('Monstera')).toBeInTheDocument();
    expect(within(doneTab).getByText('Snake plant')).toBeInTheDocument();

    // The one sending lands: it stays in Done (sent, not dropped).
    await act(async () => {
      land({ log_uuid: 'l-sent', next_scheduled_date: null });
    });
    expect(within(doneTab).getByText('Peace lily')).toBeInTheDocument();
  });

  it('Done lists done_recent newest first', async () => {
    svc.list.mockResolvedValue({
      due_today: [],
      done_recent: [
        done('l-1', LILY, inDays(-3)),
        done('l-2', MONSTERA, inDays(0), 'fertilizing'),
        done('l-3', SNAKE, inDays(-1)),
      ],
      results: [MONSTERA, LILY, SNAKE],
    });
    renderPage();
    const doneTab = await openTab('Done');
    const items = within(doneTab).getAllByRole('listitem');
    expect(items.map((li) => li.textContent)).toEqual([
      expect.stringContaining('Monstera'),
      expect.stringContaining('Snake plant'),
      expect.stringContaining('Peace lily'),
    ]);
    expect(within(items[0]).getByText('Fed · Today')).toBeInTheDocument();
    expect(within(items[1]).getByText('Watered · Yesterday')).toBeInTheDocument();
    expect(within(items[2]).getByText(`Watered · ${shortDate(inDays(-3))}`)).toBeInTheDocument();
  });

  it('shows all three empty states', async () => {
    svc.list.mockResolvedValue({ due_today: [], done_recent: [], results: [MONSTERA] });
    renderPage();
    const today = await screen.findByRole('tabpanel', { name: 'Today · 0' });
    expect(within(today).getByText('Nothing due today')).toBeInTheDocument();
    expect(within(today).getByText('What comes next is under Upcoming.')).toBeInTheDocument();

    const upcoming = await openTab('Upcoming');
    expect(within(upcoming).getByText('Nothing due in the next two weeks')).toBeInTheDocument();

    const doneTab = await openTab('Done');
    expect(within(doneTab).getByText('Nothing logged this week')).toBeInTheDocument();
    expect(
      within(doneTab).getByText('Tick a plant under Today and it shows here.')
    ).toBeInTheDocument();
  });

  it('tabs move with arrow keys', async () => {
    svc.list.mockResolvedValue({ due_today: [], done_recent: [], results: [] });
    renderPage();
    const user = userEvent;
    const todayTab = await screen.findByRole('tab', { name: 'Today · 0' });
    const upcomingTab = screen.getByRole('tab', { name: 'Upcoming' });
    const doneTab = screen.getByRole('tab', { name: 'Done' });
    expect(screen.getByRole('tablist', { name: 'Care' })).toBeInTheDocument();
    expect(todayTab).toHaveAttribute('aria-selected', 'true');
    expect(todayTab).toHaveAttribute('tabindex', '0');
    expect(upcomingTab).toHaveAttribute('tabindex', '-1');

    todayTab.focus();
    await user.keyboard('{ArrowRight}');
    expect(upcomingTab).toHaveFocus();
    expect(upcomingTab).toHaveAttribute('aria-selected', 'true');
    expect(upcomingTab).toHaveAttribute('tabindex', '0');
    expect(todayTab).toHaveAttribute('tabindex', '-1');
    expect(screen.getByRole('tabpanel', { name: 'Upcoming' })).toBeInTheDocument();

    await user.keyboard('{ArrowRight}');
    expect(doneTab).toHaveFocus();
    await user.keyboard('{ArrowRight}');
    expect(todayTab).toHaveFocus();
    await user.keyboard('{ArrowLeft}');
    expect(doneTab).toHaveFocus();
    await user.keyboard('{Home}');
    expect(todayTab).toHaveFocus();
    await user.keyboard('{End}');
    expect(doneTab).toHaveFocus();
    expect(doneTab).toHaveAttribute('aria-selected', 'true');
  });

  it('row opens the plant panel', async () => {
    svc.list.mockResolvedValue({
      due_today: [due('t-1', MONSTERA, inDays(0))],
      done_recent: [],
      results: [MONSTERA],
    });
    renderPage();
    const today = await screen.findByRole('tabpanel', { name: 'Today · 1' });
    const link = within(today).getByRole('link', { name: /Monstera/ });
    expect(link).toHaveAttribute('href', '/my-plants/p-1');
    await userEvent.click(link);
    expect(screen.getByTestId('where')).toHaveTextContent('/my-plants/p-1');
  });
});

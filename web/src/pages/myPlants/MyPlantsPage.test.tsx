import { describe, it, expect, vi, beforeEach } from 'vitest';
import { act, fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter, Route, Routes, useOutletContext, useParams } from 'react-router-dom';
import MyPlantsPage from './MyPlantsPage';
import type { MyPlantCard, MyPlantList, PendingScan } from '../../types/myPlants';

const tr = vi.hoisted(() => {
  const finish = new Set<(job: unknown) => void>();
  return {
    emitFinish: (job: unknown) => finish.forEach((l) => l(job)),
    forget: vi.fn(),
    onFinish: (l: (job: unknown) => void) => {
      finish.add(l);
      return () => {
        finish.delete(l);
      };
    },
  };
});
vi.mock('../../services/rescanTracker', () => ({
  rescanTracker: { forget: tr.forget, onFinish: tr.onFinish },
}));

const svc = vi.hoisted(() => ({
  list: vi.fn(),
  undecidedScans: vi.fn(),
  keepScan: vi.fn(),
  dismissScan: vi.fn(),
}));

// Keep the real error classes: the list hook branches on `instanceof`.
vi.mock('../../services/myPlantsService', async () => {
  const actual = await vi.importActual<typeof import('../../services/myPlantsService')>(
    '../../services/myPlantsService'
  );
  return { ...actual, myPlantsService: svc };
});

const card = (uuid: string, common: string, scientific: string): MyPlantCard => ({
  uuid,
  common_name: common,
  scientific_name: scientific,
  photo_url: null,
  health: { status: 'healthy', label: 'Healthy', source: 'default', summary: '', updated_at: null },
  next_tasks: [],
  added_at: '2026-12-01T10:00:00Z',
});

const PLANTS = [
  card('p-1', 'Monstera', 'Monstera deliciosa'),
  card('p-2', 'Peace lily', 'Spathiphyllum wallisii'),
  card('p-3', 'Snake plant', 'Dracaena trifasciata'),
];

const due = (task: string, plant: MyPlantCard, type = 'watering') => ({
  task_uuid: task,
  plant_uuid: plant.uuid,
  plant_name: plant.common_name,
  task_type: type,
  scheduled_date: '2026-12-19',
});

const LIST: MyPlantList = {
  due_today: [due('t-1', PLANTS[0]), due('t-2', PLANTS[1])],
  done_recent: [],
  results: PLANTS,
};

const scan = (id: string, over: Partial<PendingScan> = {}): PendingScan => ({
  id,
  mode: 'identify',
  status: 'done',
  created_at: '2026-12-19T09:00:00Z',
  finished_at: '2026-12-19T09:01:00Z',
  result: { plant_name: 'Fiddle-leaf fig' },
  cover_photo: null,
  plant: null,
  ...over,
});

function Child() {
  const { plantUuid } = useParams();
  const { reloadList } = useOutletContext<{ reloadList: () => Promise<void> }>();
  return <p data-testid="child">{`child ${plantUuid} ${typeof reloadList}`}</p>;
}

const renderPage = (path = '/my-plants') =>
  render(
    <MemoryRouter initialEntries={[path]}>
      <Routes>
        <Route path="/my-plants" element={<MyPlantsPage />}>
          <Route path=":plantUuid" element={<Child />} />
        </Route>
      </Routes>
    </MemoryRouter>
  );

beforeEach(() => {
  svc.list.mockResolvedValue(LIST);
  svc.undecidedScans.mockResolvedValue([]);
  svc.keepScan.mockResolvedValue(scan('s-1'));
  svc.dismissScan.mockResolvedValue(scan('s-1'));
});

describe('MyPlantsPage', () => {
  it('renders cards and the due strip from the list', async () => {
    renderPage();
    expect(await screen.findByRole('heading', { level: 1, name: 'My Plants' })).toBeInTheDocument();
    const grid = await screen.findByRole('list', { name: 'Your plants' });
    expect(within(grid).getAllByRole('link')).toHaveLength(3);
    expect(within(grid).getByText('Monstera')).toBeInTheDocument();
    expect(within(grid).getByText('Dracaena trifasciata')).toBeInTheDocument();

    const strip = screen.getByRole('region', { name: 'Needs care today' });
    const row = within(strip).getByRole('link', { name: /Water 2 plants/ });
    expect(row).toHaveAttribute('href', '/my-plants/care');
    expect(within(row).getByText('Monstera · Peace lily')).toBeInTheDocument();
  });

  it('due strip names other task types and counts one plant', async () => {
    svc.list.mockResolvedValue({
      ...LIST,
      due_today: [due('t-1', PLANTS[0]), due('t-3', PLANTS[2], 'repotting')],
    });
    renderPage();
    const strip = await screen.findByRole('region', { name: 'Needs care today' });
    expect(within(strip).getByText('Water 1 plant')).toBeInTheDocument();
    expect(within(strip).getByText('Repot 1 plant')).toBeInTheDocument();
    expect(within(strip).getByText('Snake plant')).toBeInTheDocument();
  });

  it('search filters by common and scientific name', async () => {
    renderPage();
    const grid = await screen.findByRole('list', { name: 'Your plants' });
    const search = screen.getByRole('searchbox', { name: 'Search your plants' });

    await userEvent.type(search, 'LILY');
    expect(within(grid).getAllByRole('link')).toHaveLength(1);
    expect(within(grid).getByText('Peace lily')).toBeInTheDocument();

    await userEvent.clear(search);
    await userEvent.type(search, 'dracaena');
    expect(within(grid).getAllByRole('link')).toHaveLength(1);
    expect(within(grid).getByText('Snake plant')).toBeInTheDocument();

    await userEvent.clear(search);
    await userEvent.type(search, 'cactus');
    expect(within(grid).queryAllByRole('link')).toHaveLength(0);
    expect(screen.getByText('No plants match “cactus”')).toBeInTheDocument();
  });

  it('due strip hidden when nothing is due', async () => {
    svc.list.mockResolvedValue({ ...LIST, due_today: [] });
    renderPage();
    await screen.findByRole('list', { name: 'Your plants' });
    expect(screen.queryByRole('region', { name: 'Needs care today' })).toBeNull();
    expect(screen.queryByText('Needs care today')).toBeNull();
  });

  it('empty state', async () => {
    svc.list.mockResolvedValue({ due_today: [], done_recent: [], results: [] });
    renderPage();
    expect(await screen.findByText('No plants yet')).toBeInTheDocument();
    expect(screen.getByText('Take a photo of a plant to learn its name.')).toBeInTheDocument();
    expect(screen.getByText('The ones you keep live here.')).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Identify a plant' })).toHaveAttribute(
      'href',
      '/identify'
    );
  });

  it('shows skeletons while loading, then the grid', async () => {
    let resolve: (v: MyPlantList) => void = () => undefined;
    svc.list.mockReturnValue(new Promise<MyPlantList>((r) => (resolve = r)));
    renderPage();
    expect(screen.getByRole('status', { name: 'Loading your plants' })).toBeInTheDocument();
    resolve(LIST);
    await screen.findByRole('list', { name: 'Your plants' });
    expect(screen.queryByRole('status', { name: 'Loading your plants' })).toBeNull();
  });

  it('a failed load says so and Retry reloads', async () => {
    svc.list.mockRejectedValueOnce(new Error('Check your connection and try again.'));
    renderPage();
    expect(await screen.findByText('Check your connection and try again.')).toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'Retry' }));
    await screen.findByRole('list', { name: 'Your plants' });
    expect(svc.list).toHaveBeenCalledTimes(2);
  });

  it('New scans tile keeps and dismisses', async () => {
    svc.undecidedScans.mockResolvedValue([
      scan('s-1', { plant: { uuid: 'p-1', is_active: true } }),
      scan('s-2'),
    ]);
    renderPage();
    const strip = await screen.findByRole('region', { name: 'New scans' });
    const rescan = within(strip).getByRole('group', { name: 'Re-scan of Monstera' });
    const fresh = within(strip).getByRole('group', { name: 'Fiddle-leaf fig' });

    await userEvent.click(within(rescan).getByRole('button', { name: 'Keep' }));
    await waitFor(() => expect(svc.keepScan).toHaveBeenCalledWith('s-1'));
    await waitFor(() => expect(svc.list).toHaveBeenCalledTimes(2));
    await waitFor(() =>
      expect(within(strip).queryByRole('group', { name: 'Re-scan of Monstera' })).toBeNull()
    );

    await userEvent.click(within(fresh).getByRole('button', { name: 'Dismiss' }));
    await waitFor(() => expect(svc.dismissScan).toHaveBeenCalledWith('s-2'));
    await waitFor(() => expect(screen.queryByRole('region', { name: 'New scans' })).toBeNull());
  });

  it('a failed keep keeps the tile and shows the message', async () => {
    const { MyPlantsWriteError } = await import('../../services/myPlantsService');
    svc.undecidedScans.mockResolvedValue([scan('s-2')]);
    svc.keepScan.mockRejectedValue(
      new MyPlantsWriteError('offline', 'Check your connection and try again.')
    );
    renderPage();
    const tile = await screen.findByRole('group', { name: 'Fiddle-leaf fig' });
    await userEvent.click(within(tile).getByRole('button', { name: 'Keep' }));
    expect(
      await within(tile).findByText('Check your connection and try again.')
    ).toBeInTheDocument();
    expect(screen.getByRole('group', { name: 'Fiddle-leaf fig' })).toBeInTheDocument();
  });

  it('New scans reloads on window focus: a scan decided elsewhere leaves the strip', async () => {
    svc.undecidedScans.mockResolvedValue([scan('s-2')]);
    renderPage();
    await screen.findByRole('region', { name: 'New scans' });
    const before = svc.undecidedScans.mock.calls.length;

    svc.undecidedScans.mockResolvedValue([]);
    fireEvent.focus(window);
    await waitFor(() => expect(screen.queryByRole('region', { name: 'New scans' })).toBeNull());
    expect(svc.undecidedScans.mock.calls.length).toBe(before + 1);
  });

  it('a reload already in flight when a tile is decided does not bring the tile back', async () => {
    svc.undecidedScans.mockResolvedValue([scan('s-2')]);
    renderPage();
    const tile = await screen.findByRole('group', { name: 'Fiddle-leaf fig' });

    // A focus reload starts, and its answer (read before the decision) is slow.
    let answer: (scans: PendingScan[]) => void = () => undefined;
    svc.undecidedScans.mockImplementationOnce(
      () => new Promise<PendingScan[]>((resolve) => (answer = resolve))
    );
    fireEvent.focus(window);

    await userEvent.click(within(tile).getByRole('button', { name: 'Dismiss' }));
    await waitFor(() => expect(screen.queryByRole('region', { name: 'New scans' })).toBeNull());

    await act(async () => answer([scan('s-2')]));
    expect(screen.queryByRole('region', { name: 'New scans' })).toBeNull();
  });

  it('a failed undecided-scans load hides the strip and keeps the grid', async () => {
    svc.undecidedScans.mockRejectedValue(new Error('nope'));
    renderPage();
    await screen.findByRole('list', { name: 'Your plants' });
    expect(screen.queryByRole('region', { name: 'New scans' })).toBeNull();
  });

  it('renders the nested plant route through the outlet; the open card drops the transition name', async () => {
    const { container } = renderPage('/my-plants/p-2');
    expect(await screen.findByTestId('child')).toHaveTextContent('child p-2 function');
    await screen.findByRole('list', { name: 'Your plants' });
    expect(container.querySelector('[data-vt-name="plant-p-2"]')).toBeNull();
    expect(container.querySelector('[data-vt-name="plant-p-1"]')).not.toBeNull();
  });

  it('list reloads when the tracked scan finishes', async () => {
    renderPage();
    await screen.findByRole('list', { name: 'Your plants' });
    const lists = svc.list.mock.calls.length;
    const scansLoaded = svc.undecidedScans.mock.calls.length;
    act(() => tr.emitFinish({ id: 's-1' }));
    await waitFor(() => expect(svc.list.mock.calls.length).toBe(lists + 1));
    await waitFor(() => expect(svc.undecidedScans.mock.calls.length).toBe(scansLoaded + 1));
  });

  it('deciding the tracked scan on a tile forgets it', async () => {
    svc.undecidedScans.mockResolvedValue([scan('s-1')]);
    renderPage();
    const tile = await screen.findByRole('group', { name: 'Fiddle-leaf fig' });
    await userEvent.click(within(tile).getByRole('button', { name: 'Keep' }));
    await waitFor(() => expect(tr.forget).toHaveBeenCalledWith('s-1'));
    expect(svc.keepScan).toHaveBeenCalledWith('s-1');
  });
});

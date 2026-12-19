import { describe, it, expect, vi, beforeEach } from 'vitest';
import { render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter, Route, Routes, useLocation } from 'react-router-dom';
import MyPlantsPage from './MyPlantsPage';
import PlantPanel from './PlantPanel';
import CarePage from './CarePage';
import { MyPlantGone } from '../../services/myPlantsService';
import type { MyPlantCard, MyPlantDetail, MyPlantList } from '../../types/myPlants';

const svc = vi.hoisted(() => ({
  list: vi.fn(),
  get: vi.fn(),
  undecidedScans: vi.fn(),
}));

// Keep the real error classes: the hooks branch on `instanceof`.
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
  photo_url: `https://img.test/${uuid}.webp`,
  health: {
    status: 'fair',
    label: 'Needs attention',
    source: 'scan',
    summary: '',
    updated_at: null,
  },
  next_tasks: [],
  added_at: '2026-12-01T10:00:00Z',
});

const PLANTS = [
  card('p-1', 'Monstera', 'Monstera deliciosa'),
  card('p-2', 'Peace lily', 'Spathiphyllum wallisii'),
];

const LIST: MyPlantList = { due_today: [], done_recent: [], results: PLANTS };

const detail = (c: MyPlantCard): MyPlantDetail => ({
  ...c,
  notes: '',
  care: {
    watering_days: 7,
    fertilizing_days: 30,
    reminders_enabled: true,
    edited_by_owner: false,
    suggested: null,
  },
  conditions: null,
  recent_care: [],
  health_history: [],
  pending_rescans: [],
});

function Where() {
  const { pathname } = useLocation();
  return <output data-testid="where">{pathname}</output>;
}

const renderAt = (path: string) =>
  render(
    <MemoryRouter initialEntries={[path]}>
      <Routes>
        <Route path="/my-plants" element={<MyPlantsPage />}>
          <Route path=":plantUuid" element={<PlantPanel />} />
        </Route>
        <Route path="/my-plants/care" element={<CarePage />} />
      </Routes>
      <Where />
    </MemoryRouter>
  );

beforeEach(() => {
  svc.list.mockReset().mockResolvedValue(LIST);
  svc.undecidedScans.mockReset().mockResolvedValue([]);
  svc.get.mockReset().mockImplementation((uuid: string) => {
    const found = PLANTS.find((p) => p.uuid === uuid);
    return found ? Promise.resolve(detail(found)) : Promise.reject(new MyPlantGone());
  });
});

describe('PlantPanel', () => {
  it('opens with the plant name, health and photo for /my-plants/:uuid', async () => {
    renderAt('/my-plants/p-1');
    const dialog = await screen.findByRole('dialog', { name: 'Monstera' });
    expect(dialog).toHaveAttribute('aria-modal', 'true');
    expect(within(dialog).getByText('Monstera deliciosa')).toBeInTheDocument();
    expect(within(dialog).getByText('Needs attention')).toBeInTheDocument();
    expect(dialog.querySelector('img[src="https://img.test/p-1.webp"]')).not.toBeNull();
    expect(dialog.querySelector('[data-region="actions"]')).not.toBeNull();
    expect(dialog.querySelector('[data-region="details"]')).not.toBeNull();
    await waitFor(() => expect(svc.get).toHaveBeenCalledWith('p-1'));
  });

  it('Esc, ✕ and the dim close to /my-plants', async () => {
    renderAt('/my-plants/p-1');

    await screen.findByRole('dialog', { name: 'Monstera' });
    await userEvent.keyboard('{Escape}');
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull());
    expect(screen.getByTestId('where')).toHaveTextContent(/^\/my-plants$/);

    await userEvent.click(await screen.findByRole('link', { name: /Monstera/ }));
    const dialog = await screen.findByRole('dialog', { name: 'Monstera' });
    await userEvent.click(within(dialog).getByRole('button', { name: 'Close' }));
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull());
    expect(screen.getByTestId('where')).toHaveTextContent(/^\/my-plants$/);

    await userEvent.click(await screen.findByRole('link', { name: /Monstera/ }));
    const again = await screen.findByRole('dialog', { name: 'Monstera' });
    // A click inside the panel does not close it; a click on the dim does.
    await userEvent.click(within(again).getByText('Monstera deliciosa'));
    expect(screen.getByRole('dialog')).toBeInTheDocument();
    await userEvent.click(screen.getByTestId('plant-panel-dim'));
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull());
    expect(screen.getByTestId('where')).toHaveTextContent(/^\/my-plants$/);
  });

  it('focus moves into the dialog and back to the card', async () => {
    renderAt('/my-plants');
    const link = await screen.findByRole('link', { name: /Monstera/ });
    await userEvent.click(link);

    const dialog = await screen.findByRole('dialog', { name: 'Monstera' });
    await waitFor(() => expect(dialog).toContainElement(document.activeElement as HTMLElement));

    await userEvent.keyboard('{Escape}');
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull());
    expect(screen.getByRole('link', { name: /Monstera/ })).toHaveFocus();
  });

  it('a direct load returns focus to the card too', async () => {
    renderAt('/my-plants/p-2');
    await screen.findByRole('dialog', { name: 'Peace lily' });
    await screen.findByRole('link', { name: /Monstera/ });
    await userEvent.keyboard('{Escape}');
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull());
    expect(screen.getByRole('link', { name: /Peace lily/ })).toHaveFocus();
  });

  it('unknown uuid shows the gone state and reloads the list', async () => {
    renderAt('/my-plants/nope');
    const dialog = await screen.findByRole('dialog');
    expect(
      await within(dialog).findByText('It may have been removed on another device.')
    ).toBeInTheDocument();
    // Once on mount, once more because the plant is gone.
    await waitFor(() => expect(svc.list).toHaveBeenCalledTimes(2));

    await userEvent.click(within(dialog).getByRole('button', { name: 'Back' }));
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull());
    expect(screen.getByTestId('where')).toHaveTextContent(/^\/my-plants$/);
  });

  it('a failed load offers Retry', async () => {
    svc.get.mockRejectedValueOnce(new Error('Network Error'));
    renderAt('/my-plants/p-1');
    const dialog = await screen.findByRole('dialog', { name: 'Monstera' });
    await userEvent.click(await within(dialog).findByRole('button', { name: 'Retry' }));
    await waitFor(() => expect(svc.get).toHaveBeenCalledTimes(2));
    await waitFor(() => expect(within(dialog).queryByRole('button', { name: 'Retry' })).toBeNull());
  });

  it('panel photo has the transition name and the open card does not', async () => {
    renderAt('/my-plants/p-1');
    const dialog = await screen.findByRole('dialog', { name: 'Monstera' });
    await screen.findByRole('link', { name: /Monstera/ });

    const named = document.querySelectorAll('[data-vt-name="plant-p-1"]');
    expect(named).toHaveLength(1);
    expect(dialog).toContainElement(named[0] as HTMLElement);
    // The other card keeps its own name.
    expect(document.querySelectorAll('[data-vt-name="plant-p-2"]')).toHaveLength(1);
  });

  it('the close button stays put while the panel content scrolls', async () => {
    renderAt('/my-plants/p-1');
    const dialog = await screen.findByRole('dialog', { name: 'Monstera' });
    const scroller = within(dialog).getByTestId('plant-panel-scroll');
    expect(scroller.className).toMatch(/overflow-y-auto/);
    expect(dialog.className).not.toMatch(/overflow-y-auto/);
    expect(scroller).not.toContainElement(within(dialog).getByRole('button', { name: 'Close' }));
  });

  it('/my-plants/care is the Care page, not a plant uuid', async () => {
    renderAt('/my-plants/care');
    expect(await screen.findByRole('heading', { level: 1, name: 'Care' })).toBeInTheDocument();
    expect(screen.getByRole('link', { name: /My Plants/ })).toHaveAttribute('href', '/my-plants');
    expect(screen.queryByRole('dialog')).toBeNull();
    expect(svc.get).not.toHaveBeenCalled();
  });
});

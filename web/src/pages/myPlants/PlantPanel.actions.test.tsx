import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { act, fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter, Route, Routes, useLocation } from 'react-router-dom';
import MyPlantsPage from './MyPlantsPage';
import PlantPanel from './PlantPanel';
import { MyPlantGone, MyPlantsWriteError } from '../../services/myPlantsService';
import { careLogQueue, resetCareLogQueueForTests } from '../../services/careLogQueue';
import type { MyPlantCard, MyPlantDetail, MyPlantList } from '../../types/myPlants';

const svc = vi.hoisted(() => ({
  list: vi.fn(),
  get: vi.fn(),
  undecidedScans: vi.fn(),
  setHealth: vi.fn(),
  setSchedule: vi.fn(),
  edit: vi.fn(),
  remove: vi.fn(),
  keepScan: vi.fn(),
  dismissScan: vi.fn(),
  log: vi.fn(),
  logOnUnload: vi.fn(() => Promise.resolve({})),
  warmUnload: vi.fn(),
  scanPhotoUrl: (scan: string, role: string) => `https://api.test/scans/${scan}/photos/${role}/`,
}));

// Keep the real error classes: the panel branches on `instanceof`.
vi.mock('../../services/myPlantsService', async () => {
  const actual = await vi.importActual<typeof import('../../services/myPlantsService')>(
    '../../services/myPlantsService'
  );
  return { ...actual, myPlantsService: svc };
});

const inDays = (n: number) => {
  const now = new Date();
  return new Date(now.getFullYear(), now.getMonth(), now.getDate() + n, 12).toISOString();
};

const CARD: MyPlantCard = {
  uuid: 'p-1',
  common_name: 'Monstera',
  scientific_name: 'Monstera deliciosa',
  photo_url: null,
  health: { status: 'healthy', label: 'Healthy', source: 'manual', summary: '', updated_at: null },
  next_tasks: [{ uuid: 't-1', task_type: 'watering', scheduled_date: inDays(0) }],
  added_at: '2026-12-01T10:00:00Z',
};

const LIST: MyPlantList = { due_today: [], done_recent: [], results: [CARD] };

function makeDetail(over: Partial<MyPlantDetail> = {}): MyPlantDetail {
  return {
    ...CARD,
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
    ...over,
  };
}

function Where() {
  const { pathname } = useLocation();
  return <span data-testid="where">{pathname}</span>;
}

const renderPanel = () =>
  render(
    <MemoryRouter initialEntries={['/my-plants/p-1']}>
      <Routes>
        <Route path="/my-plants" element={<MyPlantsPage />}>
          <Route path=":plantUuid" element={<PlantPanel />} />
        </Route>
      </Routes>
      <Where />
    </MemoryRouter>
  );

/** The panel once its detail (not just the list card) has loaded. */
async function openPanel() {
  renderPanel();
  const dialog = await screen.findByRole('dialog', { name: 'Monstera' });
  await within(dialog).findByText('Schedule');
  return dialog;
}

let detail: MyPlantDetail;

beforeEach(() => {
  resetCareLogQueueForTests();
  detail = makeDetail();
  svc.list.mockReset().mockResolvedValue(LIST);
  svc.undecidedScans.mockReset().mockResolvedValue([]);
  svc.get.mockReset().mockImplementation(() => Promise.resolve(detail));
  svc.setHealth.mockReset().mockResolvedValue(CARD);
  svc.setSchedule.mockReset().mockImplementation(() => Promise.resolve(detail));
  svc.edit.mockReset().mockImplementation(() => Promise.resolve(detail));
  svc.remove.mockReset().mockResolvedValue(undefined);
  svc.keepScan.mockReset().mockResolvedValue({});
  svc.dismissScan.mockReset().mockResolvedValue({});
  svc.log.mockReset().mockResolvedValue({ log_uuid: 'l-1', next_scheduled_date: null });
  svc.logOnUnload.mockReset().mockResolvedValue({});
});

afterEach(() => {
  resetCareLogQueueForTests();
  vi.useRealTimers();
});

describe('PlantPanel actions', () => {
  it('health picker sets status', async () => {
    const user = userEvent;
    const dialog = await openPanel();

    await user.click(within(dialog).getByRole('button', { name: /Health: Healthy/ }));
    const picker = within(dialog).getByRole('group', { name: 'How is it doing?' });
    expect(within(picker).getByRole('button', { name: 'Healthy' })).toHaveAttribute(
      'aria-pressed',
      'true'
    );
    expect(within(picker).getByRole('button', { name: 'Needs attention' })).toHaveAttribute(
      'aria-pressed',
      'false'
    );

    await user.click(within(picker).getByRole('button', { name: 'Needs attention' }));
    expect(svc.setHealth).toHaveBeenCalledWith('p-1', 'fair');
    await waitFor(() => expect(svc.get).toHaveBeenCalledTimes(2));
    await waitFor(() => expect(svc.list).toHaveBeenCalledTimes(2));
  });

  it('Escape closes the health picker, not the panel', async () => {
    const user = userEvent;
    const dialog = await openPanel();
    await user.click(within(dialog).getByRole('button', { name: /Health: Healthy/ }));
    await user.keyboard('{Escape}');
    expect(within(dialog).queryByRole('group', { name: 'How is it doing?' })).toBeNull();
    expect(screen.getByTestId('where')).toHaveTextContent('/my-plants/p-1');
  });

  it('stepper clamps to 1–60 and sends one PATCH after 600 ms', async () => {
    detail = makeDetail({
      care: { ...makeDetail().care, watering_days: 2 },
    });
    vi.useFakeTimers({ shouldAdvanceTime: true });
    const dialog = await openPanel();
    const water = within(dialog).getByRole('group', { name: 'Water every' });

    // fireEvent, not userEvent: userEvent's own waits would run the debounce clock.
    const fewer = within(water).getByRole('button', { name: 'Fewer days' });
    fireEvent.click(fewer);
    fireEvent.click(fewer);
    fireEvent.click(fewer);
    expect(water).toHaveTextContent('1 day');
    expect(fewer).toHaveAttribute('aria-disabled', 'true');

    await act(async () => {
      await vi.advanceTimersByTimeAsync(550);
    });
    expect(svc.setSchedule).not.toHaveBeenCalled();
    await act(async () => {
      await vi.advanceTimersByTimeAsync(50);
    });
    expect(svc.setSchedule).toHaveBeenCalledTimes(1);
    expect(svc.setSchedule).toHaveBeenCalledWith('p-1', { watering_days: 1 });
  });

  it('the + side stops at 60', async () => {
    detail = makeDetail({ care: { ...makeDetail().care, watering_days: 59 } });
    const user = userEvent;
    const dialog = await openPanel();
    const water = within(dialog).getByRole('group', { name: 'Water every' });
    const more = within(water).getByRole('button', { name: 'More days' });
    await user.click(more);
    await user.click(more);
    expect(water).toHaveTextContent('60 days');
    expect(more).toHaveAttribute('aria-disabled', 'true');
    await waitFor(() => expect(svc.setSchedule).toHaveBeenCalledWith('p-1', { watering_days: 60 }));
    expect(svc.setSchedule).toHaveBeenCalledTimes(1);
  });

  it('fertilize row hidden when fertilizing_days is null', async () => {
    detail = makeDetail({ care: { ...makeDetail().care, fertilizing_days: null } });
    const dialog = await openPanel();
    expect(within(dialog).getByRole('group', { name: 'Water every' })).toBeInTheDocument();
    expect(within(dialog).queryByRole('group', { name: 'Fertilize every' })).toBeNull();
  });

  it('shows "suggested" until the owner edits the schedule', async () => {
    const dialog = await openPanel();
    expect(within(dialog).getAllByText('suggested')).toHaveLength(2);
  });

  it('remove confirms then navigates', async () => {
    const user = userEvent;
    const dialog = await openPanel();

    await user.click(within(dialog).getByRole('button', { name: 'Remove plant' }));
    const confirm = screen.getByRole('dialog', { name: 'Remove Monstera?' });
    expect(confirm).toHaveTextContent(
      'Its photos and scans are erased with it. This can’t be undone.'
    );
    // Escape cancels the question, not the panel underneath.
    await user.keyboard('{Escape}');
    expect(screen.queryByRole('dialog', { name: 'Remove Monstera?' })).toBeNull();
    expect(screen.getByTestId('where')).toHaveTextContent('/my-plants/p-1');
    expect(svc.remove).not.toHaveBeenCalled();

    await user.click(within(dialog).getByRole('button', { name: 'Remove plant' }));
    await user.click(
      within(screen.getByRole('dialog', { name: 'Remove Monstera?' })).getByRole('button', {
        name: 'Remove',
      })
    );
    expect(svc.remove).toHaveBeenCalledWith('p-1');
    await waitFor(() => expect(screen.getByTestId('where')).toHaveTextContent(/^\/my-plants$/));
    await waitFor(() => expect(svc.list).toHaveBeenCalledTimes(2));
  });

  it('removing a plant drops its held log', async () => {
    const user = userEvent;
    const dialog = await openPanel();
    await user.click(within(dialog).getByRole('button', { name: 'Log watering' }));
    expect(careLogQueue.isPending('p-1', 'watering')).toBe(true);

    await user.click(within(dialog).getByRole('button', { name: 'Remove plant' }));
    await user.click(
      within(screen.getByRole('dialog', { name: 'Remove Monstera?' })).getByRole('button', {
        name: 'Remove',
      })
    );
    await waitFor(() => expect(careLogQueue.isPending('p-1', 'watering')).toBe(false));
  });

  it('a log already sending when the plant is removed does not report it as gone', async () => {
    vi.useFakeTimers({ shouldAdvanceTime: true });
    let refuse: (e: unknown) => void = () => undefined;
    svc.log.mockImplementationOnce(
      () =>
        new Promise((_, reject) => {
          refuse = reject;
        })
    );
    const user = userEvent;
    const dialog = await openPanel();
    await user.click(within(dialog).getByRole('button', { name: 'Log watering' }));
    await act(async () => {
      await vi.advanceTimersByTimeAsync(5000);
    });
    expect(svc.log).toHaveBeenCalledWith('p-1', 'watering'); // on the wire

    await user.click(within(dialog).getByRole('button', { name: 'Remove plant' }));
    await user.click(
      within(screen.getByRole('dialog', { name: 'Remove Monstera?' })).getByRole('button', {
        name: 'Remove',
      })
    );
    await waitFor(() => expect(screen.getByTestId('where')).toHaveTextContent(/^\/my-plants$/));

    // The server answers the log after the removal: 404.
    await act(async () => refuse(new MyPlantGone()));
    expect(careLogQueue.isPending('p-1', 'watering')).toBe(false);
    expect(screen.queryByText('It may have been removed on another device.')).toBeNull();
  });

  it('a failed remove keeps the held log', async () => {
    svc.remove.mockRejectedValue(new MyPlantsWriteError('server', 'Could not remove it.'));
    const user = userEvent;
    const dialog = await openPanel();
    await user.click(within(dialog).getByRole('button', { name: 'Log watering' }));
    expect(careLogQueue.isPending('p-1', 'watering')).toBe(true);

    await user.click(within(dialog).getByRole('button', { name: 'Remove plant' }));
    await user.click(
      within(screen.getByRole('dialog', { name: 'Remove Monstera?' })).getByRole('button', {
        name: 'Remove',
      })
    );
    await waitFor(() => expect(svc.remove).toHaveBeenCalledWith('p-1'));
    await waitFor(() => expect(screen.getByText('Could not remove it.')).toBeInTheDocument());
    expect(careLogQueue.isPending('p-1', 'watering')).toBe(true);
    expect(screen.getByTestId('where')).toHaveTextContent('/my-plants/p-1');
  });

  it("deciding a re-scan in the panel refreshes the page's New scans strip", async () => {
    const rescan = {
      id: 's-9',
      mode: 'identify',
      status: 'done',
      created_at: '2026-12-19T09:00:00Z',
      finished_at: '2026-12-19T09:01:00Z',
      result: { plant_name: 'Monstera' },
      cover_photo: null,
      plant: { uuid: 'p-1', is_active: true },
    };
    svc.undecidedScans.mockResolvedValue([rescan]);
    detail = makeDetail({
      pending_rescans: [{ scan_uuid: 's-9', created_at: '2026-12-19T09:00:00Z' }],
    });
    const dialog = await openPanel();
    expect(await screen.findByRole('region', { name: 'New scans' })).toBeInTheDocument();

    svc.undecidedScans.mockResolvedValue([]);
    const tile = within(dialog).getByRole('group', { name: 'Re-scan of Monstera' });
    await userEvent.click(within(tile).getByRole('button', { name: 'Keep' }));
    expect(svc.keepScan).toHaveBeenCalledWith('s-9');
    // The strip's stale tile would answer Keep with 409.
    await waitFor(() => expect(screen.queryByRole('region', { name: 'New scans' })).toBeNull());
  });

  it('pending re-scan keep reloads detail', async () => {
    detail = makeDetail({
      pending_rescans: [{ scan_uuid: 's-9', created_at: '2026-12-19T09:00:00Z' }],
    });
    const user = userEvent;
    const dialog = await openPanel();

    const tile = within(dialog).getByRole('group', { name: 'Re-scan of Monstera' });
    await user.click(within(tile).getByRole('button', { name: 'Keep' }));
    expect(svc.keepScan).toHaveBeenCalledWith('s-9');
    await waitFor(() => expect(svc.get).toHaveBeenCalledTimes(2));
  });

  it('removed elsewhere shows the gone state', async () => {
    svc.setHealth.mockRejectedValue(new MyPlantGone());
    const user = userEvent;
    const dialog = await openPanel();

    await user.click(within(dialog).getByRole('button', { name: /Health: Healthy/ }));
    await user.click(within(dialog).getByRole('button', { name: 'Struggling' }));

    expect(await within(dialog).findByText('Plant not found')).toBeInTheDocument();
    expect(dialog).toHaveTextContent('It may have been removed on another device.');
    expect(within(dialog).getByRole('button', { name: 'Back' })).toBeInTheDocument();
    await waitFor(() => expect(svc.list).toHaveBeenCalledTimes(2));
  });

  it('edit name saves', async () => {
    const user = userEvent;
    const dialog = await openPanel();

    await user.click(within(dialog).getByRole('button', { name: 'Edit name' }));
    const field = within(dialog).getByRole('textbox', { name: 'Name' });
    await user.clear(field);
    await user.type(field, 'Monty');
    await user.click(within(dialog).getByRole('button', { name: 'Save' }));

    expect(svc.edit).toHaveBeenCalledWith('p-1', { common_name: 'Monty' });
    await waitFor(() => expect(svc.get).toHaveBeenCalledTimes(2));
    expect(within(dialog).queryByRole('textbox', { name: 'Name' })).toBeNull();
  });

  it('edit notes cancels without saving', async () => {
    const user = userEvent;
    const dialog = await openPanel();
    await user.click(within(dialog).getByRole('button', { name: 'Edit notes' }));
    await user.type(within(dialog).getByRole('textbox', { name: 'Notes' }), 'by the window');
    await user.click(within(dialog).getByRole('button', { name: 'Cancel' }));
    expect(svc.edit).not.toHaveBeenCalled();
    expect(within(dialog).queryByRole('textbox', { name: 'Notes' })).toBeNull();
  });

  it('Escape while editing cancels the edit, not the panel', async () => {
    const user = userEvent;
    const dialog = await openPanel();
    await user.click(within(dialog).getByRole('button', { name: 'Edit notes' }));
    await user.type(within(dialog).getByRole('textbox', { name: 'Notes' }), 'by the window');

    await user.keyboard('{Escape}');
    expect(within(dialog).queryByRole('textbox', { name: 'Notes' })).toBeNull();
    expect(screen.getByTestId('where')).toHaveTextContent('/my-plants/p-1');
    expect(svc.edit).not.toHaveBeenCalled();
    expect(within(dialog).getByRole('button', { name: 'Edit notes' })).toHaveFocus();

    // With the field closed, Escape closes the panel again.
    await user.keyboard('{Escape}');
    await waitFor(() => expect(screen.getByTestId('where')).toHaveTextContent(/^\/my-plants$/));
  });

  it('Escape in the editor never reaches the document, whatever the effect timing', async () => {
    // In a real browser a microtask checkpoint between listeners can commit
    // the closed field (and drop its layer) before the panel's document
    // listener runs; jsdom never does. So the field must stop the event.
    const user = userEvent;
    const dialog = await openPanel();
    await user.click(within(dialog).getByRole('button', { name: 'Edit notes' }));
    const seen: string[] = [];
    const spy = (e: KeyboardEvent) => seen.push(e.key);
    document.addEventListener('keydown', spy);
    try {
      await user.keyboard('{Escape}');
    } finally {
      document.removeEventListener('keydown', spy);
    }
    expect(within(dialog).queryByRole('textbox', { name: 'Notes' })).toBeNull();
    expect(seen).not.toContain('Escape');
  });

  it('failed schedule write restores and says so', async () => {
    svc.setSchedule.mockRejectedValue(
      new MyPlantsWriteError('rate_limited', 'Too many changes. Try again in a minute.')
    );
    vi.useFakeTimers({ shouldAdvanceTime: true });
    const user = userEvent;
    const dialog = await openPanel();
    const water = within(dialog).getByRole('group', { name: 'Water every' });

    await user.click(within(water).getByRole('button', { name: 'More days' }));
    expect(water).toHaveTextContent('8 days');
    await act(async () => {
      await vi.advanceTimersByTimeAsync(600);
    });

    expect(svc.setSchedule).toHaveBeenCalledWith('p-1', { watering_days: 8 });
    await waitFor(() => expect(water).toHaveTextContent('7 days'));
    expect(dialog).toHaveTextContent('Too many changes. Try again in a minute.');
  });

  it('other task types show without a button', async () => {
    detail = makeDetail({
      next_tasks: [
        { uuid: 't-1', task_type: 'watering', scheduled_date: inDays(0) },
        { uuid: 't-2', task_type: 'repotting', scheduled_date: inDays(5) },
      ],
    });
    const dialog = await openPanel();
    const next = within(dialog).getByRole('region', { name: 'Next care' });
    expect(next).toHaveTextContent('Water');
    expect(next).toHaveTextContent('Today');
    expect(next).toHaveTextContent('every 7 days');
    expect(next).toHaveTextContent('Repot');
    expect(next).toHaveTextContent('In 5 days');
    expect(within(next).queryByRole('button')).toBeNull();
  });

  it('Log watering holds the log, shows the toast and locks until sent', async () => {
    vi.useFakeTimers({ shouldAdvanceTime: true });
    const user = userEvent;
    const dialog = await openPanel();
    const button = within(dialog).getByRole('button', { name: 'Log watering' });

    await user.click(button);
    await user.click(button);
    expect(button).toHaveAttribute('aria-disabled', 'true');
    expect(within(dialog).getByRole('status')).toHaveTextContent('Watered Monstera');
    expect(within(dialog).getByRole('button', { name: 'Undo' })).toBeInTheDocument();

    await act(async () => {
      await vi.advanceTimersByTimeAsync(5000);
    });
    expect(svc.log).toHaveBeenCalledTimes(1);
    expect(svc.log).toHaveBeenCalledWith('p-1', 'watering');
    await waitFor(() => expect(svc.get).toHaveBeenCalledTimes(2));
    expect(button).not.toHaveAttribute('aria-disabled', 'true');
  });

  it('shows likes, the scan summary and the health history', async () => {
    detail = makeDetail({
      health: {
        status: 'fair',
        label: 'Needs attention',
        source: 'scan',
        summary: 'Leaf yellowing, likely from overwatering.',
        updated_at: null,
      },
      conditions: {
        light: 'Bright, indirect',
        temp_min_c: 18,
        temp_max_c: 27,
        humidity_min: 60,
        humidity_max: 80,
      },
      health_history: [
        {
          scan_uuid: 's-1',
          finished_at: '2026-12-03T10:00:00Z',
          status: 'fair',
          label: 'Needs attention',
          summary: '',
          source: 'scan',
        },
        {
          scan_uuid: null,
          finished_at: '2026-11-20T10:00:00Z',
          status: 'healthy',
          label: 'Healthy',
          summary: '',
          source: 'manual',
        },
      ],
    });
    const dialog = await openPanel();

    expect(dialog).toHaveTextContent('Leaf yellowing, likely from overwatering.');
    const likes = within(dialog).getByRole('region', { name: 'Likes' });
    expect(likes).toHaveTextContent('Bright, indirect');
    expect(likes).toHaveTextContent('18–27 °C');
    expect(likes).toHaveTextContent('60–80 %');

    const history = within(dialog).getByRole('region', { name: 'Health over time' });
    const items = within(history).getAllByRole('listitem');
    expect(items[0]).toHaveTextContent('scan');
    expect(items[0]).toHaveTextContent('Needs attention');
    expect(items[0].querySelector('img')).toHaveAttribute(
      'src',
      'https://api.test/scans/s-1/photos/whole/'
    );
    expect(items[1]).toHaveTextContent('you');
    expect(items[1]).toHaveTextContent('Healthy');
  });

  it('hides Likes when the conditions are empty', async () => {
    detail = makeDetail({
      conditions: {
        light: '',
        temp_min_c: null,
        temp_max_c: null,
        humidity_min: null,
        humidity_max: null,
      },
    });
    const dialog = await openPanel();
    expect(within(dialog).queryByRole('region', { name: 'Likes' })).toBeNull();
  });
});

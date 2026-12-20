import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { act, render, screen } from '@testing-library/react';
import { careLogQueue, resetCareLogQueueForTests, type CareLogEvent } from './careLogQueue';
import { myPlantsService, MyPlantGone } from './myPlantsService';
import CareLogToast from '../components/myPlants/CareLogToast';
import { useLogCare } from '../hooks/useLogCare';
import { useMyPlantsList } from '../hooks/useMyPlants';
import type { MyPlantList } from '../types/myPlants';
import { clearCsrfToken } from '../utils/csrf';

vi.mock('./myPlantsService', async (orig) => {
  const actual = await orig<typeof import('./myPlantsService')>();
  return {
    ...actual,
    myPlantsService: {
      log: vi.fn(),
      logOnUnload: vi.fn(() => Promise.resolve({})),
      warmUnload: vi.fn(),
      list: vi.fn(),
      get: vi.fn(),
    },
  };
});

const LIST: MyPlantList = { due_today: [], done_recent: [], results: [] };

beforeEach(() => {
  vi.useFakeTimers();
  resetCareLogQueueForTests();
  // The token `hold` warms is in hand by the time the tab hides (the cold
  // case is careLogQueue.unload.test.ts).
  clearCsrfToken();
  const meta = document.createElement('meta');
  meta.name = 'csrf-token';
  meta.content = 'test-token';
  document.head.appendChild(meta);
  vi.mocked(myPlantsService.log)
    .mockReset()
    .mockResolvedValue({ log_uuid: 'log-1', next_scheduled_date: null });
  vi.mocked(myPlantsService.logOnUnload).mockReset().mockResolvedValue({});
  vi.mocked(myPlantsService.list).mockReset().mockResolvedValue(LIST);
});

afterEach(() => {
  resetCareLogQueueForTests();
  setVisibility('visible');
  document.head.querySelector('meta[name="csrf-token"]')?.remove();
  clearCsrfToken();
  vi.useRealTimers();
});

/** jsdom's document is always visible: stand in for a tab going to the background and back. */
function setVisibility(state: DocumentVisibilityState): void {
  Object.defineProperty(document, 'visibilityState', { configurable: true, get: () => state });
  document.dispatchEvent(new Event('visibilitychange'));
}

/** A keepalive answer the test settles by hand. */
function deferUnload() {
  let resolve: (v: { log_uuid?: string }) => void = () => undefined;
  let reject: (e: unknown) => void = () => undefined;
  vi.mocked(myPlantsService.logOnUnload).mockImplementationOnce(
    () =>
      new Promise((res, rej) => {
        resolve = res;
        reject = rej;
      })
  );
  return { resolve: (v: { log_uuid?: string }) => resolve(v), reject: (e: unknown) => reject(e) };
}

describe('careLogQueue', () => {
  it('sends after 5 s', async () => {
    const events: CareLogEvent[] = [];
    careLogQueue.subscribe((e) => events.push(e));

    expect(careLogQueue.hold('p-1', 'watering', 'Monstera')).toBe(true);
    expect(careLogQueue.isPending('p-1', 'watering')).toBe(true);
    await vi.advanceTimersByTimeAsync(4999);
    expect(myPlantsService.log).not.toHaveBeenCalled();

    await vi.advanceTimersByTimeAsync(1);
    expect(myPlantsService.log).toHaveBeenCalledWith('p-1', 'watering');
    expect(careLogQueue.isPending('p-1', 'watering')).toBe(false);
    expect(events.map((e) => e.type)).toEqual(['held', 'sending', 'sent']);
    expect(events[2]).toMatchObject({ plantUuid: 'p-1', logUuid: 'log-1', name: 'Monstera' });
  });

  it('undo cancels', async () => {
    const events: CareLogEvent[] = [];
    careLogQueue.subscribe((e) => events.push(e));

    careLogQueue.hold('p-1', 'watering', 'Monstera');
    await vi.advanceTimersByTimeAsync(3000);
    careLogQueue.undo('p-1', 'watering');
    await vi.advanceTimersByTimeAsync(10_000);

    expect(myPlantsService.log).not.toHaveBeenCalled();
    expect(careLogQueue.isPending('p-1', 'watering')).toBe(false);
    expect(events.map((e) => e.type)).toEqual(['held', 'undone']);
  });

  it('a second click while pending sends nothing', async () => {
    let finish: (v: { log_uuid: string; next_scheduled_date: null }) => void = () => undefined;
    vi.mocked(myPlantsService.log).mockImplementation(
      () => new Promise((resolve) => (finish = resolve))
    );

    expect(careLogQueue.hold('p-1', 'watering', 'Monstera')).toBe(true);
    expect(careLogQueue.hold('p-1', 'watering', 'Monstera')).toBe(false); // held
    await vi.advanceTimersByTimeAsync(5000);
    expect(careLogQueue.hold('p-1', 'watering', 'Monstera')).toBe(false); // sending
    careLogQueue.undo('p-1', 'watering'); // too late: already on the wire
    await vi.advanceTimersByTimeAsync(10_000);
    expect(myPlantsService.log).toHaveBeenCalledTimes(1);

    finish({ log_uuid: 'log-1', next_scheduled_date: null });
    await vi.advanceTimersByTimeAsync(0);
    // Another plant, or the same one once settled, holds again.
    expect(careLogQueue.hold('p-2', 'watering', 'Peace lily')).toBe(true);
    expect(careLogQueue.hold('p-1', 'watering', 'Monstera')).toBe(true);
  });

  it('a failed send reports the error and frees the slot', async () => {
    const boom = new Error('nope');
    vi.mocked(myPlantsService.log).mockRejectedValue(boom);
    const events: CareLogEvent[] = [];
    careLogQueue.subscribe((e) => events.push(e));

    careLogQueue.hold('p-1', 'fertilizing', 'Monstera');
    await vi.advanceTimersByTimeAsync(5000);

    expect(events.map((e) => e.type)).toEqual(['held', 'sending', 'failed']);
    expect(events[2]).toMatchObject({ type: 'failed', activity: 'fertilizing', error: boom });
    expect(careLogQueue.isPending('p-1', 'fertilizing')).toBe(false);
  });

  it('pending log flushes on pagehide', async () => {
    careLogQueue.hold('p-1', 'watering', 'Monstera');
    await vi.advanceTimersByTimeAsync(1000);

    window.dispatchEvent(new Event('pagehide'));
    expect(myPlantsService.logOnUnload).toHaveBeenCalledTimes(1);
    expect(myPlantsService.logOnUnload).toHaveBeenCalledWith('p-1', 'watering');

    await vi.advanceTimersByTimeAsync(10_000);
    expect(myPlantsService.log).not.toHaveBeenCalled();
    expect(careLogQueue.isPending('p-1', 'watering')).toBe(false);
  });

  it('a hidden tab sends held logs at once with keepalive; they settle from the answer, once', async () => {
    const events: CareLogEvent[] = [];
    careLogQueue.subscribe((e) => events.push(e));
    const answer = deferUnload();

    careLogQueue.hold('p-1', 'watering', 'Monstera');
    await vi.advanceTimersByTimeAsync(1000);
    setVisibility('hidden');

    // In the same tick: a backgrounded tab's timers pause, and it may be discarded.
    expect(myPlantsService.logOnUnload).toHaveBeenCalledTimes(1);
    expect(myPlantsService.logOnUnload).toHaveBeenCalledWith('p-1', 'watering');
    expect(events.map((e) => e.type)).toEqual(['held', 'sending']);
    expect(careLogQueue.isPending('p-1', 'watering')).toBe(true);
    careLogQueue.undo('p-1', 'watering'); // on the wire: no undo
    expect(careLogQueue.latestHeld()).toBeNull();

    // Back in the foreground before the answer: nothing is sent again.
    setVisibility('visible');
    await vi.advanceTimersByTimeAsync(10_000);
    window.dispatchEvent(new Event('pagehide'));
    expect(myPlantsService.log).not.toHaveBeenCalled();
    expect(myPlantsService.logOnUnload).toHaveBeenCalledTimes(1);

    await act(async () => answer.resolve({ log_uuid: 'k-1' }));
    expect(events.map((e) => e.type)).toEqual(['held', 'sending', 'sent']);
    expect(events[2]).toMatchObject({ plantUuid: 'p-1', logUuid: 'k-1' });
    expect(careLogQueue.isPending('p-1', 'watering')).toBe(false);
  });

  it('a hidden-tab send that fails is reported as failed', async () => {
    const events: CareLogEvent[] = [];
    careLogQueue.subscribe((e) => events.push(e));
    const answer = deferUnload();
    careLogQueue.hold('p-1', 'fertilizing', 'Monstera');
    setVisibility('hidden');

    const gone = new MyPlantGone();
    await act(async () => answer.reject(gone));
    expect(events.map((e) => e.type)).toEqual(['held', 'sending', 'failed']);
    expect(events[2].error).toBe(gone);
    expect(careLogQueue.isPending('p-1', 'fertilizing')).toBe(false);
  });

  it('a hidden-tab send reloads the list only once the POST has answered', async () => {
    function GridHarness() {
      const { data } = useMyPlantsList();
      return <p>{data ? 'loaded' : 'loading'}</p>;
    }
    render(<GridHarness />);
    await act(async () => {
      await vi.advanceTimersByTimeAsync(0);
    });
    expect(myPlantsService.list).toHaveBeenCalledTimes(1);
    const answer = deferUnload();

    careLogQueue.hold('p-1', 'watering', 'Monstera');
    act(() => setVisibility('hidden'));
    await act(async () => {
      await vi.advanceTimersByTimeAsync(0);
    });
    expect(myPlantsService.list).toHaveBeenCalledTimes(1);

    await act(async () => answer.resolve({ log_uuid: 'k-2' }));
    expect(myPlantsService.list).toHaveBeenCalledTimes(2);
  });

  it('the toast stops offering Undo the moment the log is on the wire', async () => {
    deferUnload();
    render(<CareLogToast />);
    act(() => {
      careLogQueue.hold('p-1', 'watering', 'Monstera');
    });
    expect(screen.getByRole('button', { name: 'Undo' })).toBeInTheDocument();

    act(() => setVisibility('hidden'));
    expect(screen.queryByRole('button', { name: 'Undo' })).toBeNull();
    expect(screen.queryByText('Watered Monstera')).toBeNull();
  });

  it('in-app unmount sends through the shared queue and the list reloads when it settles', async () => {
    function PanelHarness() {
      const { log } = useLogCare();
      return (
        <button type="button" onClick={() => log('p-1', 'watering', 'Monstera')}>
          Log watering
        </button>
      );
    }
    function GridHarness() {
      const { data } = useMyPlantsList();
      return <p>{data ? 'loaded' : 'loading'}</p>;
    }

    const panel = render(<PanelHarness />);
    act(() => panel.getByRole('button', { name: 'Log watering' }).click());
    panel.unmount(); // closing the panel neither flushes nor drops the log

    render(<GridHarness />);
    await act(async () => {
      await vi.advanceTimersByTimeAsync(0);
    });
    expect(myPlantsService.list).toHaveBeenCalledTimes(1);
    expect(myPlantsService.log).not.toHaveBeenCalled();

    await act(async () => {
      await vi.advanceTimersByTimeAsync(5000);
    });
    expect(myPlantsService.log).toHaveBeenCalledTimes(1);
    expect(myPlantsService.list).toHaveBeenCalledTimes(2);
  });

  it('the list hook stops listening once unmounted', async () => {
    function GridHarness() {
      useMyPlantsList();
      return null;
    }
    const grid = render(<GridHarness />);
    await act(async () => {
      await vi.advanceTimersByTimeAsync(0);
    });
    grid.unmount();

    careLogQueue.hold('p-1', 'watering', 'Monstera');
    await act(async () => {
      await vi.advanceTimersByTimeAsync(5000);
    });
    expect(myPlantsService.log).toHaveBeenCalledTimes(1);
    expect(myPlantsService.list).toHaveBeenCalledTimes(1);
  });
});

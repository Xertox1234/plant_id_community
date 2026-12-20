import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { act, render, screen } from '@testing-library/react';
import { useLogCare } from './useLogCare';
import CareLogToast from '../components/myPlants/CareLogToast';
import { careLogQueue, resetCareLogQueueForTests } from '../services/careLogQueue';
import { MyPlantGone, MyPlantsWriteError, myPlantsService } from '../services/myPlantsService';
import type { CareActivity } from '../types/myPlants';

vi.mock('../services/myPlantsService', async (orig) => {
  const actual = await orig<typeof import('../services/myPlantsService')>();
  return {
    ...actual,
    myPlantsService: {
      log: vi.fn(),
      logOnUnload: vi.fn(() => Promise.resolve({})),
      warmUnload: vi.fn(),
    },
  };
});

function Harness({ activity = 'watering' }: { activity?: CareActivity }) {
  const { log, pending } = useLogCare();
  return (
    <>
      <button type="button" onClick={() => log('p-1', activity, 'Monstera')}>
        Log
      </button>
      <span data-testid="pending">{String(pending('p-1', activity))}</span>
      <CareLogToast />
    </>
  );
}

const advance = (ms: number) =>
  act(async () => {
    await vi.advanceTimersByTimeAsync(ms);
  });

beforeEach(() => {
  vi.useFakeTimers();
  resetCareLogQueueForTests();
  vi.mocked(myPlantsService.log)
    .mockReset()
    .mockResolvedValue({ log_uuid: 'log-1', next_scheduled_date: null });
});

afterEach(() => {
  resetCareLogQueueForTests();
  vi.useRealTimers();
});

describe('useLogCare', () => {
  it('holds the log, shows "Watered {name}" with Undo, and clears both once sent', async () => {
    render(<Harness />);
    // The live region is mounted and empty before anything happens.
    expect(screen.getByRole('status')).toHaveTextContent('');

    act(() => screen.getByRole('button', { name: 'Log' }).click());
    expect(screen.getByTestId('pending')).toHaveTextContent('true');
    expect(screen.getByRole('status')).toHaveTextContent('Watered Monstera');
    expect(screen.getByRole('button', { name: 'Undo' })).toBeInTheDocument();

    await advance(5000);
    expect(myPlantsService.log).toHaveBeenCalledTimes(1);
    expect(screen.getByTestId('pending')).toHaveTextContent('false');
    expect(screen.queryByRole('button', { name: 'Undo' })).toBeNull();
    expect(screen.getByRole('status')).toHaveTextContent('');
  });

  it('says "Fed {name}" for feeding', () => {
    render(<Harness activity="fertilizing" />);
    act(() => screen.getByRole('button', { name: 'Log' }).click());
    expect(screen.getByRole('status')).toHaveTextContent('Fed Monstera');
  });

  it('Undo cancels the log and clears the toast', async () => {
    render(<Harness />);
    act(() => screen.getByRole('button', { name: 'Log' }).click());
    act(() => screen.getByRole('button', { name: 'Undo' }).click());

    expect(screen.getByTestId('pending')).toHaveTextContent('false');
    expect(screen.getByRole('status')).toHaveTextContent('');
    await advance(10_000);
    expect(myPlantsService.log).not.toHaveBeenCalled();
  });

  it('a toast mounted after the log was held still offers Undo', () => {
    careLogQueue.hold('p-1', 'watering', 'Monstera');
    render(<CareLogToast />);
    expect(screen.getByRole('status')).toHaveTextContent('Watered Monstera');
    act(() => screen.getByRole('button', { name: 'Undo' }).click());
    expect(careLogQueue.isPending('p-1', 'watering')).toBe(false);
  });

  it('a plant removed elsewhere says so', async () => {
    vi.mocked(myPlantsService.log).mockRejectedValue(new MyPlantGone());
    render(<Harness />);
    act(() => screen.getByRole('button', { name: 'Log' }).click());
    await advance(5000);
    expect(screen.getByRole('status')).toHaveTextContent(
      'It may have been removed on another device.'
    );
  });

  it('another failure shows its own message, until dismissed', async () => {
    vi.mocked(myPlantsService.log).mockRejectedValue(
      new MyPlantsWriteError('rate_limited', 'Too many changes. Try again in a minute.')
    );
    render(<Harness />);
    act(() => screen.getByRole('button', { name: 'Log' }).click());
    await advance(5000);
    expect(screen.getByRole('status')).toHaveTextContent(
      'Too many changes. Try again in a minute.'
    );

    act(() => screen.getByRole('button', { name: 'Dismiss' }).click());
    expect(screen.getByRole('status')).toHaveTextContent('');
  });
});

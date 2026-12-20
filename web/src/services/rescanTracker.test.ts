import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import type { ScanJob } from '../types/scans';

vi.mock('./scanJobService', async () => {
  class ScanRefused extends Error {
    code: string;
    kind?: string;
    jobId?: string;
    constructor(code: string, extra: { kind?: string; jobId?: string } = {}) {
      super(`Scan refused: ${code}`);
      this.code = code;
      this.kind = extra.kind;
      this.jobId = extra.jobId;
    }
  }
  class ScanNotActive extends Error {}
  return {
    ScanRefused,
    ScanNotActive,
    scanJobService: {
      allowance: vi.fn(),
      createRescan: vi.fn(),
      get: vi.fn(),
      cancel: vi.fn(),
    },
  };
});

import { scanJobService, ScanNotActive, ScanRefused } from './scanJobService';
import { MyPlantGone, MyPlantsWriteError } from './myPlantsService';
import { rescanTracker } from './rescanTracker';
import { logger } from '../utils/logger';

const create = vi.mocked(scanJobService.createRescan);
const get = vi.mocked(scanJobService.get);
const cancel = vi.mocked(scanJobService.cancel);

const job = (over: Partial<ScanJob> = {}): ScanJob => ({
  id: 'j-1',
  mode: 'diagnose',
  status: 'pending',
  charged_as: 'diagnose',
  result: null,
  cover_photo: null,
  created_at: '2026-12-19T10:00:00Z',
  decision: 'undecided',
  plant: { uuid: 'p-1', is_active: true },
  ...over,
});

const photos = { problem: new Blob(['a']), leaf: new Blob(['b']) };
const settle = () => vi.advanceTimersByTimeAsync(0);

beforeEach(() => {
  vi.useFakeTimers();
  rescanTracker.__resetForTests();
  create.mockReset();
  get.mockReset();
  cancel.mockReset();
});

afterEach(() => {
  rescanTracker.__resetForTests();
  vi.useRealTimers();
});

describe('rescanTracker', () => {
  it('start uploads, then polls every 3 s until done', async () => {
    create.mockResolvedValue(job());
    get
      .mockResolvedValueOnce(job({ status: 'processing' }))
      .mockResolvedValueOnce(job({ status: 'done' }));
    const phases: string[] = [];
    rescanTracker.subscribe(() => phases.push(rescanTracker.getState().phase));

    await rescanTracker.start('p-1', photos, 45);
    expect(create).toHaveBeenCalledWith('p-1', photos, expect.objectContaining({}));
    expect(rescanTracker.getState().phase).toBe('checking');

    await vi.advanceTimersByTimeAsync(2999);
    expect(get).not.toHaveBeenCalled();
    await vi.advanceTimersByTimeAsync(1);
    expect(get).toHaveBeenCalledTimes(1);
    expect(rescanTracker.getState().phase).toBe('checking');
    await vi.advanceTimersByTimeAsync(3000);
    expect(get).toHaveBeenCalledTimes(2);
    expect(rescanTracker.getState().phase).toBe('finished');
    expect(phases[0]).toBe('uploading');
    expect(phases).toContain('checking');
    expect(phases[phases.length - 1]).toBe('finished');
  });

  it('handles an already-terminal create response without waiting', async () => {
    create.mockResolvedValue(job({ status: 'done' }));
    await rescanTracker.start('p-1', photos, 45);
    expect(rescanTracker.getState().phase).toBe('finished');
    await vi.advanceTimersByTimeAsync(10_000);
    expect(get).not.toHaveBeenCalled();
  });

  it('goes slow after slow_after_seconds; wait() resets it', async () => {
    create.mockResolvedValue(job());
    get.mockResolvedValue(job({ status: 'processing' }));
    await rescanTracker.start('p-1', photos, 45);
    const slow = () => {
      const s = rescanTracker.getState();
      return s.phase === 'checking' && s.slow;
    };
    await vi.advanceTimersByTimeAsync(44_000);
    expect(slow()).toBe(false);
    await vi.advanceTimersByTimeAsync(1000);
    expect(slow()).toBe(true);
    rescanTracker.wait();
    expect(slow()).toBe(false);
    await vi.advanceTimersByTimeAsync(44_000);
    expect(slow()).toBe(false);
    await vi.advanceTimersByTimeAsync(1000);
    expect(slow()).toBe(true);
  });

  it('poll failures back off and recover', async () => {
    create.mockResolvedValue(job());
    const at: number[] = [];
    let t = 0;
    get.mockImplementation(() => {
      at.push(t);
      return at.length <= 3
        ? Promise.reject(new Error('net'))
        : Promise.resolve(job({ status: 'processing' }));
    });
    await rescanTracker.start('p-1', photos, 45);
    for (let i = 0; i < 60; i++) {
      t += 1;
      await vi.advanceTimersByTimeAsync(1000);
    }
    // 3 s, then +6, +12 (rejected), +24 (success), then back to +3.
    expect(at.slice(0, 5)).toEqual([3, 9, 21, 45, 48]);
    expect(rescanTracker.getState().phase).toBe('checking');
  });

  it('caps the backoff at 60 s', async () => {
    create.mockResolvedValue(job());
    get.mockRejectedValue(new Error('net'));
    await rescanTracker.start('p-1', photos, 45);
    // delays: 3, 6, 12, 24, 48, 60, 60 → 6th and 7th gaps are 60 s
    await vi.advanceTimersByTimeAsync(3000 + 6000 + 12_000 + 24_000 + 48_000);
    expect(get).toHaveBeenCalledTimes(5);
    await vi.advanceTimersByTimeAsync(59_999);
    expect(get).toHaveBeenCalledTimes(5);
    await vi.advanceTimersByTimeAsync(1);
    expect(get).toHaveBeenCalledTimes(6);
    await vi.advanceTimersByTimeAsync(60_000);
    expect(get).toHaveBeenCalledTimes(7);
  });

  it('start while active is ignored', async () => {
    let resolve!: (j: ScanJob) => void;
    create.mockReturnValue(new Promise<ScanJob>((r) => (resolve = r)));
    const first = rescanTracker.start('p-1', photos, 45);
    expect(rescanTracker.getState().phase).toBe('uploading');
    await rescanTracker.start('p-1', photos, 45);
    expect(create).toHaveBeenCalledTimes(1);
    resolve(job());
    await first;
    await rescanTracker.start('p-1', photos, 45);
    expect(create).toHaveBeenCalledTimes(1);
  });

  it('reports upload progress', async () => {
    let resolve!: (j: ScanJob) => void;
    create.mockImplementation((_p, _f, opts) => {
      opts?.onProgress?.(0.5);
      return new Promise<ScanJob>((r) => (resolve = r));
    });
    const p = rescanTracker.start('p-1', photos, 45);
    expect(rescanTracker.getState()).toMatchObject({ phase: 'uploading', progress: 0.5 });
    resolve(job({ status: 'done' }));
    await p;
  });

  it('409 adopts the running job', async () => {
    create.mockRejectedValue(new ScanRefused('scan_in_progress', { jobId: 'j-9' }));
    get.mockResolvedValue(job({ id: 'j-9', status: 'processing', plant: null }));
    await rescanTracker.start('p-1', photos, 45);
    expect(get).toHaveBeenCalledWith('j-9');
    expect(rescanTracker.getState()).toMatchObject({
      phase: 'checking',
      plantUuid: null,
      job: { id: 'j-9' },
    });
    expect(rescanTracker.heldPhotos()).toEqual({});
  });

  it('409 adoption takes the plant from the job', async () => {
    create.mockRejectedValue(new ScanRefused('scan_in_progress', { jobId: 'j-9' }));
    get.mockResolvedValue(
      job({ id: 'j-9', status: 'processing', plant: { uuid: 'p-7', is_active: true } })
    );
    await rescanTracker.start('p-1', photos, 45);
    expect(rescanTracker.getState()).toMatchObject({ phase: 'checking', plantUuid: 'p-7' });
  });

  it('refusal is held', async () => {
    create.mockRejectedValue(new ScanRefused('allowance_exhausted', { kind: 'diagnose' }));
    await rescanTracker.start('p-1', photos, 45);
    expect(rescanTracker.getState()).toMatchObject({ phase: 'refused', plantUuid: 'p-1' });
    await vi.advanceTimersByTimeAsync(10_000);
    expect(get).not.toHaveBeenCalled();
  });

  it('gone', async () => {
    create.mockRejectedValue(new MyPlantGone());
    await rescanTracker.start('p-1', photos, 45);
    expect(rescanTracker.getState()).toMatchObject({ phase: 'gone', plantUuid: 'p-1' });
  });

  it('any other create error is a failed state that can retry, carrying the error', async () => {
    const err = new Error('network');
    create.mockRejectedValue(err);
    await rescanTracker.start('p-1', photos, 45);
    expect(rescanTracker.getState()).toMatchObject({
      phase: 'failed',
      job: null,
      canRetry: true,
      error: err,
    });
    expect(rescanTracker.heldPhotos()).toBe(photos);
  });

  it('degraded retry sends retry_of and plant', async () => {
    create.mockResolvedValueOnce(job({ status: 'degraded' }));
    await rescanTracker.start('p-1', photos, 45);
    expect(rescanTracker.getState()).toMatchObject({ phase: 'finished', canRetry: true });
    create.mockResolvedValueOnce(job({ id: 'j-2' }));
    await rescanTracker.retry();
    expect(create).toHaveBeenLastCalledWith(
      'p-1',
      photos,
      expect.objectContaining({ retryOf: 'j-1' })
    );
    expect(rescanTracker.getState().phase).toBe('checking');
  });

  it('a done scan cannot retry', async () => {
    create.mockResolvedValueOnce(job({ status: 'done' }));
    await rescanTracker.start('p-1', photos, 45);
    expect(rescanTracker.getState()).toMatchObject({ phase: 'finished', canRetry: false });
  });

  it('failed retry resends without retry_of', async () => {
    create.mockResolvedValueOnce(job({ status: 'failed' }));
    await rescanTracker.start('p-1', photos, 45);
    expect(rescanTracker.getState()).toMatchObject({
      phase: 'failed',
      canRetry: true,
      error: null,
    });
    create.mockResolvedValueOnce(job({ id: 'j-2' }));
    await rescanTracker.retry();
    const opts = create.mock.calls[1][2];
    expect(opts?.retryOf).toBeUndefined();
    expect(create.mock.calls[1][1]).toBe(photos);
  });

  it('cancelled returns to idle and keeps photos', async () => {
    create.mockResolvedValue(job());
    cancel.mockResolvedValue(job({ status: 'cancelled' }));
    await rescanTracker.start('p-1', photos, 45);
    await rescanTracker.cancel();
    expect(rescanTracker.getState().phase).toBe('idle');
    expect(rescanTracker.heldPhotos()).toBe(photos);
    await vi.advanceTimersByTimeAsync(10_000);
    expect(get).not.toHaveBeenCalled();
  });

  it('a poll that finds the job cancelled elsewhere goes idle with photos kept', async () => {
    create.mockResolvedValue(job());
    get.mockResolvedValue(job({ status: 'cancelled' }));
    await rescanTracker.start('p-1', photos, 45);
    await vi.advanceTimersByTimeAsync(3000);
    expect(rescanTracker.getState().phase).toBe('idle');
    expect(rescanTracker.heldPhotos()).toBe(photos);
  });

  it('cancel answered with done goes to finished', async () => {
    create.mockResolvedValue(job());
    cancel.mockResolvedValue(job({ status: 'done' }));
    await rescanTracker.start('p-1', photos, 45);
    await rescanTracker.cancel();
    expect(rescanTracker.getState().phase).toBe('finished');
  });

  it('cancel answered with failed goes to failed', async () => {
    create.mockResolvedValue(job());
    cancel.mockResolvedValue(job({ status: 'failed' }));
    await rescanTracker.start('p-1', photos, 45);
    await rescanTracker.cancel();
    expect(rescanTracker.getState().phase).toBe('failed');
  });

  it('a failed cancel keeps the state and throws', async () => {
    create.mockResolvedValue(job());
    get.mockResolvedValue(job({ status: 'processing' }));
    cancel.mockRejectedValue(new Error('net'));
    await rescanTracker.start('p-1', photos, 45);
    await expect(rescanTracker.cancel()).rejects.toThrow('net');
    expect(rescanTracker.getState().phase).toBe('checking');
  });

  it('decided(otherId) does not drop a different tracked scan; decided(trackedId) does', async () => {
    create.mockResolvedValue(job({ status: 'done' }));
    await rescanTracker.start('p-1', photos, 45);
    rescanTracker.decided('other');
    expect(rescanTracker.getState().phase).toBe('finished');
    rescanTracker.decided('j-1');
    expect(rescanTracker.getState().phase).toBe('idle');
  });

  it('a cancel that finds the scan no longer active polls at once instead of throwing', async () => {
    create.mockResolvedValue(job());
    get.mockResolvedValue(job({ status: 'done' }));
    cancel.mockRejectedValue(new ScanNotActive());
    await rescanTracker.start('p-1', photos, 45);
    await expect(rescanTracker.cancel()).resolves.toBeUndefined();
    expect(get).toHaveBeenCalledWith('j-1');
    expect(rescanTracker.getState().phase).toBe('finished');
  });

  it('forget(otherId) does nothing; forget(trackedId) returns to idle', async () => {
    create.mockResolvedValue(job({ status: 'done' }));
    await rescanTracker.start('p-1', photos, 45);
    rescanTracker.forget('other');
    expect(rescanTracker.getState().phase).toBe('finished');
    rescanTracker.forget('j-1');
    expect(rescanTracker.getState().phase).toBe('idle');
    expect(rescanTracker.heldPhotos()).toEqual({});
  });

  it('decided() goes idle and drops the photos', async () => {
    create.mockResolvedValue(job({ status: 'done' }));
    await rescanTracker.start('p-1', photos, 45);
    rescanTracker.decided();
    expect(rescanTracker.getState().phase).toBe('idle');
    expect(rescanTracker.heldPhotos()).toEqual({});
  });

  it('start replaces a finished state', async () => {
    create.mockResolvedValueOnce(job({ status: 'done' }));
    await rescanTracker.start('p-1', photos, 45);
    create.mockResolvedValueOnce(job({ id: 'j-2' }));
    await rescanTracker.start('p-1', photos, 45);
    expect(create).toHaveBeenCalledTimes(2);
    expect(rescanTracker.getState()).toMatchObject({ phase: 'checking', job: { id: 'j-2' } });
  });

  it('stores the job in sessionStorage on 201 and clears it when it ends', async () => {
    create.mockResolvedValue(job());
    get.mockResolvedValue(job({ status: 'done' }));
    await rescanTracker.start('p-1', photos, 45);
    expect(JSON.parse(sessionStorage.getItem('myPlants.rescanJob') ?? 'null')).toEqual({
      jobId: 'j-1',
      plantUuid: 'p-1',
    });
    await vi.advanceTimersByTimeAsync(3000);
    expect(sessionStorage.getItem('myPlants.rescanJob')).toBeNull();
  });

  it('adoptStored picks up a stored job after a reload', async () => {
    sessionStorage.setItem(
      'myPlants.rescanJob',
      JSON.stringify({ jobId: 'j-5', plantUuid: 'p-2' })
    );
    get.mockResolvedValue(job({ id: 'j-5', status: 'processing' }));
    rescanTracker.adoptStored();
    await settle();
    expect(get).toHaveBeenCalledWith('j-5');
    expect(rescanTracker.getState()).toMatchObject({ phase: 'checking', plantUuid: 'p-2' });
    get.mockResolvedValue(job({ id: 'j-5', status: 'done' }));
    await vi.advanceTimersByTimeAsync(3000);
    expect(rescanTracker.getState()).toMatchObject({ phase: 'finished', canRetry: false });
  });

  it('adopted jobs use a 45 s slow clock', async () => {
    sessionStorage.setItem('myPlants.rescanJob', JSON.stringify({ jobId: 'j-5', plantUuid: null }));
    get.mockResolvedValue(job({ id: 'j-5', status: 'processing' }));
    rescanTracker.adoptStored();
    await vi.advanceTimersByTimeAsync(44_000);
    expect(rescanTracker.getState()).toMatchObject({ phase: 'checking', slow: false });
    await vi.advanceTimersByTimeAsync(1000);
    expect(rescanTracker.getState()).toMatchObject({ phase: 'checking', slow: true });
  });

  it('adoptStored ignores garbage in storage', async () => {
    sessionStorage.setItem('myPlants.rescanJob', 'not json');
    rescanTracker.adoptStored();
    expect(rescanTracker.getState().phase).toBe('idle');
    expect(get).not.toHaveBeenCalled();
  });

  it('adoptStored keeps the stored job through a flaky reload and adopts it on retry', async () => {
    sessionStorage.setItem(
      'myPlants.rescanJob',
      JSON.stringify({ jobId: 'j-5', plantUuid: 'p-2' })
    );
    get
      .mockRejectedValueOnce(new Error('net'))
      .mockRejectedValueOnce(new MyPlantsWriteError('server', 'x'))
      .mockResolvedValue(job({ id: 'j-5', status: 'processing' }));
    rescanTracker.adoptStored();
    await settle();
    expect(get).toHaveBeenCalledTimes(1);
    expect(rescanTracker.getState().phase).toBe('idle');
    expect(sessionStorage.getItem('myPlants.rescanJob')).not.toBeNull();
    await vi.advanceTimersByTimeAsync(3000);
    expect(get).toHaveBeenCalledTimes(2);
    expect(rescanTracker.getState().phase).toBe('idle');
    await vi.advanceTimersByTimeAsync(5999);
    expect(get).toHaveBeenCalledTimes(2);
    await vi.advanceTimersByTimeAsync(1);
    expect(get).toHaveBeenCalledTimes(3);
    expect(rescanTracker.getState()).toMatchObject({ phase: 'checking', plantUuid: 'p-2' });
    await vi.advanceTimersByTimeAsync(3000);
    expect(get).toHaveBeenCalledTimes(4);
  });

  it('adoptStored with a 404 clears storage, stays idle and stops asking', async () => {
    sessionStorage.setItem('myPlants.rescanJob', JSON.stringify({ jobId: 'j-5', plantUuid: null }));
    get.mockRejectedValue(new MyPlantsWriteError('invalid', 'Not found', 404));
    rescanTracker.adoptStored();
    await settle();
    expect(rescanTracker.getState().phase).toBe('idle');
    expect(sessionStorage.getItem('myPlants.rescanJob')).toBeNull();
    await vi.advanceTimersByTimeAsync(120_000);
    expect(get).toHaveBeenCalledTimes(1);
  });

  it('forget stops the adopt retry loop', async () => {
    sessionStorage.setItem('myPlants.rescanJob', JSON.stringify({ jobId: 'j-5', plantUuid: null }));
    get.mockRejectedValue(new Error('net'));
    rescanTracker.adoptStored();
    await settle();
    rescanTracker.forget();
    await vi.advanceTimersByTimeAsync(120_000);
    expect(get).toHaveBeenCalledTimes(1);
  });

  it('a 404 while polling fails the scan, clears storage and fires onFinish once', async () => {
    create.mockResolvedValue(job());
    const err = new MyPlantsWriteError('invalid', 'Not found', 404);
    get.mockRejectedValue(err);
    const onFinish = vi.fn();
    rescanTracker.onFinish(onFinish);
    await rescanTracker.start('p-1', photos, 45);
    await vi.advanceTimersByTimeAsync(3000);
    expect(rescanTracker.getState()).toMatchObject({
      phase: 'failed',
      job: { id: 'j-1' },
      error: err,
      canRetry: true,
    });
    expect(sessionStorage.getItem('myPlants.rescanJob')).toBeNull();
    expect(onFinish).toHaveBeenCalledTimes(1);
    await vi.advanceTimersByTimeAsync(120_000);
    expect(get).toHaveBeenCalledTimes(1);
  });

  it('a 401 or 403 while polling is not the scan: keeps polling and the stored job', async () => {
    create.mockResolvedValue(job());
    const onFinish = vi.fn();
    rescanTracker.onFinish(onFinish);
    get
      .mockRejectedValueOnce(new MyPlantsWriteError('invalid', 'Not authenticated', 401))
      .mockRejectedValueOnce(new MyPlantsWriteError('invalid', 'CSRF', 403))
      .mockResolvedValue(job({ status: 'done' }));
    await rescanTracker.start('p-1', photos, 45);
    await vi.advanceTimersByTimeAsync(3000);
    expect(rescanTracker.getState().phase).toBe('checking');
    expect(sessionStorage.getItem('myPlants.rescanJob')).not.toBeNull();
    expect(onFinish).not.toHaveBeenCalled();
    await vi.advanceTimersByTimeAsync(6000);
    expect(rescanTracker.getState().phase).toBe('checking');
    await vi.advanceTimersByTimeAsync(12_000);
    expect(rescanTracker.getState().phase).toBe('finished');
    expect(onFinish).toHaveBeenCalledTimes(1);
  });

  it('adoptStored through a 401 keeps the stored job and retries', async () => {
    sessionStorage.setItem('myPlants.rescanJob', JSON.stringify({ jobId: 'j-5', plantUuid: null }));
    get
      .mockRejectedValueOnce(new MyPlantsWriteError('invalid', 'Not authenticated', 401))
      .mockResolvedValue(job({ id: 'j-5', status: 'processing' }));
    rescanTracker.adoptStored();
    await settle();
    expect(sessionStorage.getItem('myPlants.rescanJob')).not.toBeNull();
    await vi.advanceTimersByTimeAsync(3000);
    expect(rescanTracker.getState()).toMatchObject({ phase: 'checking', job: { id: 'j-5' } });
  });

  it('a 409 whose adopt GET fails transiently retries the GET, never offers a re-POST', async () => {
    create.mockRejectedValue(new ScanRefused('scan_in_progress', { jobId: 'j-9' }));
    get
      .mockRejectedValueOnce(new MyPlantsWriteError('server', 'x'))
      .mockRejectedValueOnce(new Error('net'))
      .mockResolvedValue(job({ id: 'j-9', status: 'processing', plant: null }));
    await rescanTracker.start('p-1', photos, 45);
    expect(rescanTracker.getState().phase).not.toBe('failed');
    expect(rescanTracker.getState()).not.toMatchObject({ canRetry: true });
    await vi.advanceTimersByTimeAsync(3000);
    expect(get).toHaveBeenCalledTimes(2);
    expect(rescanTracker.getState().phase).not.toBe('failed');
    await vi.advanceTimersByTimeAsync(6000);
    expect(get).toHaveBeenCalledTimes(3);
    expect(rescanTracker.getState()).toMatchObject({ phase: 'checking', job: { id: 'j-9' } });
    expect(create).toHaveBeenCalledTimes(1);
    expect(rescanTracker.heldPhotos()).toEqual({});
  });

  it('a 409 whose adopt GET keeps failing gives up after 4 tries with a way out', async () => {
    create.mockRejectedValue(new ScanRefused('scan_in_progress', { jobId: 'j-9' }));
    get.mockRejectedValue(new MyPlantsWriteError('invalid', 'Not authenticated', 401));
    await rescanTracker.start('p-1', photos, 45);
    await vi.advanceTimersByTimeAsync(3000 + 6000);
    expect(get).toHaveBeenCalledTimes(3);
    expect(rescanTracker.getState().phase).toBe('uploading');
    await vi.advanceTimersByTimeAsync(12000);
    expect(get).toHaveBeenCalledTimes(4);
    expect(rescanTracker.getState()).toMatchObject({
      phase: 'failed',
      plantUuid: 'p-1',
      job: null,
      canRetry: true,
    });
    await vi.advanceTimersByTimeAsync(120000);
    expect(get).toHaveBeenCalledTimes(4);
  });

  it('ignores a get that resolves after forget()', async () => {
    create.mockResolvedValue(job());
    let resolve!: (j: ScanJob) => void;
    get.mockReturnValue(new Promise<ScanJob>((r) => (resolve = r)));
    const onFinish = vi.fn();
    rescanTracker.onFinish(onFinish);
    await rescanTracker.start('p-1', photos, 45);
    await vi.advanceTimersByTimeAsync(3000);
    rescanTracker.forget();
    resolve(job({ status: 'done' }));
    await settle();
    expect(rescanTracker.getState().phase).toBe('idle');
    expect(onFinish).not.toHaveBeenCalled();
  });

  it('ignores a cancel answer that resolves after a new start()', async () => {
    create.mockResolvedValueOnce(job());
    let resolveCancel!: (j: ScanJob) => void;
    cancel.mockReturnValue(new Promise<ScanJob>((r) => (resolveCancel = r)));
    await rescanTracker.start('p-1', photos, 45);
    const pending = rescanTracker.cancel();
    rescanTracker.forget();
    create.mockResolvedValueOnce(job({ id: 'j-2' }));
    await rescanTracker.start('p-1', photos, 45);
    resolveCancel(job({ status: 'cancelled' }));
    await pending;
    expect(rescanTracker.getState()).toMatchObject({ phase: 'checking', job: { id: 'j-2' } });
  });

  it('ignores a create that resolves after forget()', async () => {
    let resolve!: (j: ScanJob) => void;
    create.mockReturnValue(new Promise<ScanJob>((r) => (resolve = r)));
    const p = rescanTracker.start('p-1', photos, 45);
    rescanTracker.forget();
    resolve(job());
    await p;
    expect(rescanTracker.getState().phase).toBe('idle');
    expect(sessionStorage.getItem('myPlants.rescanJob')).toBeNull();
    await vi.advanceTimersByTimeAsync(10_000);
    expect(get).not.toHaveBeenCalled();
  });

  it('one throwing listener does not skip the others or the caller', async () => {
    const errSpy = vi.spyOn(logger, 'error').mockImplementation(() => {});
    create.mockResolvedValue(job({ status: 'done' }));
    const good = vi.fn();
    const goodFinish = vi.fn();
    rescanTracker.subscribe(() => {
      throw new Error('boom');
    });
    rescanTracker.subscribe(good);
    rescanTracker.onFinish(() => {
      throw new Error('boom');
    });
    rescanTracker.onFinish(goodFinish);
    await rescanTracker.start('p-1', photos, 45);
    expect(rescanTracker.getState().phase).toBe('finished');
    expect(good).toHaveBeenCalled();
    expect(goodFinish).toHaveBeenCalledTimes(1);
    expect(errSpy).toHaveBeenCalled();
    errSpy.mockRestore();
  });

  it('finishes after the sheet unsubscribes, firing onFinish once', async () => {
    create.mockResolvedValue(job());
    get.mockResolvedValue(job({ status: 'done' }));
    const onFinish = vi.fn();
    rescanTracker.onFinish(onFinish);
    const unsub = rescanTracker.subscribe(() => {});
    await rescanTracker.start('p-1', photos, 45);
    unsub();
    await vi.advanceTimersByTimeAsync(10_000);
    expect(rescanTracker.getState().phase).toBe('finished');
    expect(onFinish).toHaveBeenCalledTimes(1);
    expect(onFinish).toHaveBeenCalledWith(expect.objectContaining({ id: 'j-1' }));
  });

  it('onFinish does not fire on cancelled', async () => {
    create.mockResolvedValue(job());
    cancel.mockResolvedValue(job({ status: 'cancelled' }));
    const onFinish = vi.fn();
    rescanTracker.onFinish(onFinish);
    await rescanTracker.start('p-1', photos, 45);
    await rescanTracker.cancel();
    expect(onFinish).not.toHaveBeenCalled();
  });

  it('unknown status reads as failed', async () => {
    create.mockResolvedValue(job());
    get.mockResolvedValue(job({ status: 'exploded' as ScanJob['status'] }));
    await rescanTracker.start('p-1', photos, 45);
    await vi.advanceTimersByTimeAsync(3000);
    expect(rescanTracker.getState()).toMatchObject({ phase: 'failed' });
  });
});

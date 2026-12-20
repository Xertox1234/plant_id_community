import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { getCsrfToken } from '../utils/csrf';
import {
  CSRF_FAILED_BODY,
  fullUrl,
  httpError,
  installAdapter,
  ok,
  restoreAdapter,
  type AdapterMock,
} from '../tests/apiClientHarness';
import { MyPlantGone, MyPlantsWriteError } from './myPlantsService';
import { scanJobService, ScanNotActive, ScanPhotoRejected, ScanRefused } from './scanJobService';

vi.mock('../utils/csrf', () => ({
  getCsrfToken: vi.fn(),
  peekCsrfToken: vi.fn(),
  clearCsrfToken: vi.fn(),
  refreshCsrfToken: vi.fn(),
}));
vi.mock('../utils/logger', () => ({
  logger: { debug: vi.fn(), info: vi.fn(), warn: vi.fn(), error: vi.fn() },
}));

const SCANS = '/api/v1/plant-identification/scans/';
const photo = () => new Blob(['x'], { type: 'image/jpeg' });

describe('scanJobService', () => {
  let adapter: AdapterMock;

  beforeEach(() => {
    vi.mocked(getCsrfToken).mockResolvedValue('csrf-123');
    adapter = installAdapter();
  });
  afterEach(() => {
    restoreAdapter();
    vi.restoreAllMocks();
  });

  const failWith = (status: number, body: unknown) =>
    adapter.mockImplementation(async (config) => {
      throw httpError(config, status, body);
    });

  it('create sends multipart, not JSON', async () => {
    adapter.mockImplementation(async (config) => ok(config, { id: 'j-1' }, 201));
    await scanJobService.createRescan('p-1', { problem: photo(), whole: photo() });
    const config = adapter.mock.calls[0][0];
    expect(config.method).toBe('post');
    expect(fullUrl(config)).toMatch(new RegExp(`${SCANS}$`));
    expect(config.data instanceof FormData).toBe(true);
    const data = config.data as FormData;
    expect(data.get('mode')).toBe('diagnose');
    expect(data.get('plant')).toBe('p-1');
    expect(Number.isFinite(Number(data.get('utc_offset_minutes')))).toBe(true);
    expect(typeof data.get('utc_offset_minutes')).toBe('string');
    const problem = data.get('problem') as File;
    expect(problem.name).toBe('problem.jpg');
    expect(problem.type).toBe('image/jpeg');
    expect((data.get('whole') as File).name).toBe('whole.jpg');
    expect(data.has('leaf')).toBe(false);
    expect(data.has('retry_of')).toBe(false);
    expect(config.headers.get('X-Scan-Decisions')).toBe('1');
    expect(config.timeout).toBe(120000);
  });

  it('create sends retry_of only when given', async () => {
    adapter.mockImplementation(async (config) => ok(config, { id: 'j-2' }, 201));
    await scanJobService.createRescan('p-1', { problem: photo() }, { retryOf: 'j-1' });
    expect((adapter.mock.calls[0][0].data as FormData).get('retry_of')).toBe('j-1');
  });

  it('create maps plant_not_found to MyPlantGone', async () => {
    failWith(404, { code: 'plant_not_found' });
    await expect(scanJobService.createRescan('p-1', { problem: photo() })).rejects.toBeInstanceOf(
      MyPlantGone
    );
  });

  it('create maps allowance_exhausted to ScanRefused', async () => {
    failWith(429, { code: 'allowance_exhausted', kind: 'diagnose' });
    const error = await scanJobService
      .createRescan('p-1', { problem: photo() })
      .catch((e: unknown) => e);
    expect(error).toBeInstanceOf(ScanRefused);
    expect((error as ScanRefused).code).toBe('allowance_exhausted');
    expect((error as ScanRefused).kind).toBe('diagnose');
  });

  it('create maps plant_id_busy to ScanRefused', async () => {
    failWith(503, { code: 'plant_id_busy' });
    const error = await scanJobService
      .createRescan('p-1', { problem: photo() })
      .catch((e: unknown) => e);
    expect(error).toBeInstanceOf(ScanRefused);
    expect((error as ScanRefused).code).toBe('plant_id_busy');
  });

  it('create maps scan_in_progress to ScanRefused with the job id', async () => {
    failWith(409, { code: 'scan_in_progress', job_id: 'j-9' });
    const error = await scanJobService
      .createRescan('p-1', { problem: photo() })
      .catch((e: unknown) => e);
    expect(error).toBeInstanceOf(ScanRefused);
    expect((error as ScanRefused).code).toBe('scan_in_progress');
    expect((error as ScanRefused).jobId).toBe('j-9');
  });

  it('create maps a burst 429 without a code to rate_limited', async () => {
    failWith(429, { detail: 'Request was throttled.' });
    const error = await scanJobService
      .createRescan('p-1', { problem: photo() })
      .catch((e: unknown) => e);
    expect(error).toBeInstanceOf(MyPlantsWriteError);
    expect((error as MyPlantsWriteError).kind).toBe('rate_limited');
  });

  it('create maps a role-keyed 400 to ScanPhotoRejected', async () => {
    failWith(400, {
      error: true,
      code: 'invalid',
      message: 'Invalid input.',
      status_code: 400,
      errors: { problem: ['Not a readable image.'] },
    });
    const error = await scanJobService
      .createRescan('p-1', { problem: photo() })
      .catch((e: unknown) => e);
    expect(error).toBeInstanceOf(ScanPhotoRejected);
    expect((error as ScanPhotoRejected).byRole.problem).toBe('Not a readable image.');
  });

  it('create maps a 400 without a role key to MyPlantsWriteError invalid', async () => {
    failWith(400, { code: 'invalid', message: 'Bad.', errors: { plant: ['Unknown.'] } });
    const error = await scanJobService
      .createRescan('p-1', { problem: photo() })
      .catch((e: unknown) => e);
    expect(error).toBeInstanceOf(MyPlantsWriteError);
    expect((error as MyPlantsWriteError).kind).toBe('invalid');
  });

  it('create reports upload progress', async () => {
    adapter.mockImplementation(async (config) => {
      config.onUploadProgress?.({ loaded: 5, bytes: 5, lengthComputable: true, progress: 0.5 });
      return ok(config, { id: 'j-1' }, 201);
    });
    const onProgress = vi.fn();
    await scanJobService.createRescan('p-1', { problem: photo() }, { onProgress });
    expect(onProgress).toHaveBeenCalledWith(0.5);
  });

  it('cancel maps a 409 not_active to ScanNotActive', async () => {
    failWith(409, { code: 'not_active' });
    await expect(scanJobService.cancel('j-1')).rejects.toBeInstanceOf(ScanNotActive);
  });

  it('cancel keeps other 409s as a plain write error', async () => {
    failWith(409, { code: 'something_else' });
    const error = await scanJobService.cancel('j-1').catch((e: unknown) => e);
    expect(error).not.toBeInstanceOf(ScanNotActive);
    expect(error).toBeInstanceOf(MyPlantsWriteError);
  });

  it('the multipart create survives the CSRF refresh-and-retry', async () => {
    let calls = 0;
    adapter.mockImplementation(async (config) => {
      calls += 1;
      if (calls === 1) throw httpError(config, 403, CSRF_FAILED_BODY);
      return ok(config, { id: 'j-1' }, 201);
    });
    await scanJobService.createRescan('p-1', { problem: photo() });
    expect(adapter).toHaveBeenCalledTimes(2);
    const retried = adapter.mock.calls[1][0];
    expect(retried.data instanceof FormData).toBe(true);
    expect((retried.data as FormData).get('plant')).toBe('p-1');
    expect((retried.data as FormData).get('problem')).toBeInstanceOf(File);
    const type = retried.headers.get('Content-Type');
    expect(type === undefined || type === null || !String(type).includes('application/json')).toBe(
      true
    );
  });

  it('get 404 is not MyPlantGone', async () => {
    failWith(404, { code: 'not_found' });
    const error = await scanJobService.get('j-1').catch((e: unknown) => e);
    expect(error).not.toBeInstanceOf(MyPlantGone);
    expect(error).toBeInstanceOf(MyPlantsWriteError);
  });

  it('get and cancel hit the job URLs', async () => {
    adapter.mockImplementation(async (config) => ok(config, { id: 'j-1' }));
    await scanJobService.get('j-1');
    await scanJobService.cancel('j-1');
    expect(fullUrl(adapter.mock.calls[0][0])).toMatch(new RegExp(`${SCANS}j-1/$`));
    expect(adapter.mock.calls[1][0].method).toBe('post');
    expect(fullUrl(adapter.mock.calls[1][0])).toMatch(new RegExp(`${SCANS}j-1/cancel/$`));
  });

  it('allowance sends utc_offset_minutes', async () => {
    adapter.mockImplementation(async (config) => ok(config, { is_premium: false }));
    vi.spyOn(Date.prototype, 'getTimezoneOffset').mockReturnValue(420);
    await scanJobService.allowance();
    expect(fullUrl(adapter.mock.calls[0][0])).toContain(
      `${SCANS}allowance/?utc_offset_minutes=-420`
    );
  });
});

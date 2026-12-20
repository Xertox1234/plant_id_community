import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { getCsrfToken, peekCsrfToken } from '../utils/csrf';
import {
  fullUrl,
  httpError,
  installAdapter,
  ok,
  restoreAdapter,
  type AdapterMock,
} from '../tests/apiClientHarness';
import { AxiosError } from 'axios';
import { myPlantsService, MyPlantGone, MyPlantsWriteError } from './myPlantsService';

vi.mock('../utils/csrf', () => ({
  getCsrfToken: vi.fn(),
  peekCsrfToken: vi.fn(),
  clearCsrfToken: vi.fn(),
  refreshCsrfToken: vi.fn(),
}));
vi.mock('../utils/logger', () => ({
  logger: { debug: vi.fn(), info: vi.fn(), warn: vi.fn(), error: vi.fn() },
}));

const UUID = '11111111-1111-1111-1111-111111111111';
const BASE = '/api/v1/calendar/api/my-plants/';

describe('myPlantsService', () => {
  let adapter: AdapterMock;

  beforeEach(() => {
    vi.mocked(getCsrfToken).mockResolvedValue('csrf-123');
    adapter = installAdapter();
  });
  afterEach(() => {
    restoreAdapter();
    vi.restoreAllMocks();
  });

  it('list sends the utc offset, computed per call', async () => {
    adapter.mockImplementation(async (config) =>
      ok(config, { due_today: [], done_recent: [], results: [] })
    );
    vi.spyOn(Date.prototype, 'getTimezoneOffset').mockReturnValue(420);
    await myPlantsService.list();
    expect(fullUrl(adapter.mock.calls[0][0])).toContain(`${BASE}?utc_offset_minutes=-420`);
    vi.spyOn(Date.prototype, 'getTimezoneOffset').mockReturnValue(-60);
    await myPlantsService.list();
    expect(fullUrl(adapter.mock.calls[1][0])).toContain('utc_offset_minutes=60');
  });

  it('log POSTs the activity with the CSRF header', async () => {
    adapter.mockImplementation(async (config) =>
      ok(config, { log_uuid: 'l', next_scheduled_date: null })
    );
    await expect(myPlantsService.log(UUID, 'watering')).resolves.toEqual({
      log_uuid: 'l',
      next_scheduled_date: null,
    });
    const config = adapter.mock.calls[0][0];
    expect(config.method).toBe('post');
    expect(fullUrl(config)).toMatch(new RegExp(`${BASE}${UUID}/log/$`));
    expect(config.headers.get('X-CSRFToken')).toBe('csrf-123');
    expect(JSON.parse(config.data)).toEqual({ activity: 'watering' });
  });

  it('setSchedule PATCHes the schedule', async () => {
    adapter.mockImplementation(async (config) => ok(config, { uuid: UUID }));
    await myPlantsService.setSchedule(UUID, { watering_days: 5 });
    const config = adapter.mock.calls[0][0];
    expect(config.method).toBe('patch');
    expect(fullUrl(config)).toMatch(new RegExp(`${BASE}${UUID}/schedule/$`));
  });

  it('create POSTs to the collection and edit PATCHes the plant', async () => {
    adapter.mockImplementation(async (config) => ok(config, { uuid: UUID }, 201));
    await myPlantsService.create({ common_name: 'Fern' });
    expect(adapter.mock.calls[0][0].method).toBe('post');
    expect(fullUrl(adapter.mock.calls[0][0])).toMatch(new RegExp(`${BASE}$`));
    await myPlantsService.edit(UUID, { notes: 'n' });
    expect(adapter.mock.calls[1][0].method).toBe('patch');
    expect(fullUrl(adapter.mock.calls[1][0])).toMatch(new RegExp(`${BASE}${UUID}/$`));
  });

  it('setHealth POSTs health; remove POSTs remove', async () => {
    adapter.mockImplementation(async (config) =>
      ok(config, { uuid: UUID, common_name: 'Fern', health: { status: 'fair' }, next_tasks: [] })
    );
    await expect(myPlantsService.setHealth(UUID, 'fair')).resolves.toMatchObject({
      health: { status: 'fair' },
    });
    expect(fullUrl(adapter.mock.calls[0][0])).toMatch(new RegExp(`${UUID}/health/$`));
    expect(JSON.parse(adapter.mock.calls[0][0].data)).toEqual({ status: 'fair' });
    await myPlantsService.remove(UUID);
    expect(adapter.mock.calls[1][0].method).toBe('post');
    expect(fullUrl(adapter.mock.calls[1][0])).toMatch(new RegExp(`${UUID}/remove/$`));
  });

  it('keepScan and dismissScan POST; undecidedScans GETs', async () => {
    adapter.mockImplementation(async (config) => ok(config, []));
    await myPlantsService.keepScan('s1');
    expect(adapter.mock.calls[0][0].method).toBe('post');
    expect(fullUrl(adapter.mock.calls[0][0])).toMatch(
      /\/api\/v1\/plant-identification\/scans\/s1\/keep\/$/
    );
    await myPlantsService.dismissScan('s1');
    expect(fullUrl(adapter.mock.calls[1][0])).toMatch(/scans\/s1\/dismiss\/$/);
    await myPlantsService.undecidedScans();
    expect(adapter.mock.calls[2][0].method).toBe('get');
    expect(fullUrl(adapter.mock.calls[2][0])).toMatch(/scans\/\?decision=undecided$/);
  });

  it('scanPhotoUrl builds the authenticated stream url', () => {
    expect(myPlantsService.scanPhotoUrl('s1', 'whole')).toMatch(
      /\/api\/v1\/plant-identification\/scans\/s1\/photos\/whole\/$/
    );
  });

  it('a 404 on get and log rejects with MyPlantGone', async () => {
    adapter.mockImplementation(async (config) => {
      throw httpError(config, 404, {});
    });
    await expect(myPlantsService.get(UUID)).rejects.toBeInstanceOf(MyPlantGone);
    await expect(myPlantsService.log(UUID, 'watering')).rejects.toBeInstanceOf(MyPlantGone);
  });

  it('a 404 outside plant scope is a write error, not MyPlantGone', async () => {
    adapter.mockImplementation(async (config) => {
      throw httpError(config, 404, { message: 'Not found.' });
    });
    for (const call of [
      () => myPlantsService.keepScan('s1'),
      () => myPlantsService.dismissScan('s1'),
      () => myPlantsService.create({ common_name: 'Fern' }),
    ]) {
      const err = await call().catch((e) => e);
      expect(err).not.toBeInstanceOf(MyPlantGone);
      expect(err).toBeInstanceOf(MyPlantsWriteError);
      expect(err.kind).toBe('invalid');
    }
    await expect(myPlantsService.undecidedScans()).rejects.not.toBeInstanceOf(MyPlantGone);
  });

  it('a 404 on the list is a write error, not MyPlantGone (the grid must show an error)', async () => {
    adapter.mockImplementation(async (config) => {
      throw httpError(config, 404, { message: 'Not found.' });
    });
    const err = await myPlantsService.list().catch((e) => e);
    expect(err).not.toBeInstanceOf(MyPlantGone);
    expect(err).toBeInstanceOf(MyPlantsWriteError);
  });

  it('a 429 on setSchedule is a rate_limited write error with its message', async () => {
    adapter.mockImplementation(async (config) => {
      throw httpError(config, 429, {});
    });
    const err = await myPlantsService.setSchedule(UUID, {}).catch((e) => e);
    expect(err).toBeInstanceOf(MyPlantsWriteError);
    expect(err.kind).toBe('rate_limited');
    expect(err.message).toBe('Too many changes. Try again in a minute.');
  });

  it('a network error is offline; a 5xx is server; a 400 is invalid with the field message', async () => {
    adapter.mockImplementation(async (config) => {
      throw new AxiosError('Network Error', 'ERR_NETWORK', config);
    });
    let err = await myPlantsService.setSchedule(UUID, {}).catch((e) => e);
    expect(err.kind).toBe('offline');
    expect(err.message).toBe('Check your connection and try again.');

    adapter.mockImplementation(async (config) => {
      throw httpError(config, 503, {});
    });
    err = await myPlantsService.log(UUID, 'watering').catch((e) => e);
    expect(err.kind).toBe('server');

    adapter.mockImplementation(async (config) => {
      throw httpError(config, 400, { watering_days: ['Ensure this value is >= 1.'] });
    });
    err = await myPlantsService.setSchedule(UUID, { watering_days: 0 }).catch((e) => e);
    expect(err.kind).toBe('invalid');
    expect(err.message).toContain('Ensure this value is >= 1.');
  });

  it('logOnUnload fires a keepalive POST to the same url, synchronously, as a CORS-simple request', () => {
    // No custom header and a form body: a keepalive request that needs a
    // preflight is not reliably sent cross-origin. The token rides in the form.
    vi.mocked(peekCsrfToken).mockReturnValue('csrf-123');
    const fetchMock = vi
      .fn()
      .mockResolvedValue(new Response('{"log_uuid":"l-1"}', { status: 201 }));
    vi.stubGlobal('fetch', fetchMock);
    void myPlantsService.logOnUnload(UUID, 'fertilizing');
    expect(fetchMock).toHaveBeenCalledTimes(1);
    const [url, init] = fetchMock.mock.calls[0];
    expect(String(url)).toMatch(new RegExp(`${BASE}${UUID}/log/$`));
    expect(init.keepalive).toBe(true);
    expect(init.method).toBe('POST');
    expect(init.credentials).toBe('include');
    expect(init.headers).toEqual({ Accept: 'application/json' });
    expect(init.body).toBeInstanceOf(URLSearchParams);
    expect(Object.fromEntries(init.body)).toEqual({
      activity: 'fertilizing',
      csrfmiddlewaretoken: 'csrf-123',
    });
    vi.unstubAllGlobals();
  });

  it('logOnUnload resolves with the log on 201 and rejects with the cause otherwise, logging it', async () => {
    vi.mocked(peekCsrfToken).mockReturnValue('csrf-123');
    const fetchMock = vi.fn();
    vi.stubGlobal('fetch', fetchMock);

    fetchMock.mockResolvedValueOnce(new Response('{"log_uuid":"l-1"}', { status: 201 }));
    await expect(myPlantsService.logOnUnload(UUID, 'watering')).resolves.toEqual({
      log_uuid: 'l-1',
    });

    fetchMock.mockResolvedValueOnce(new Response('{}', { status: 404 }));
    await expect(myPlantsService.logOnUnload(UUID, 'watering')).rejects.toBeInstanceOf(MyPlantGone);

    fetchMock.mockResolvedValueOnce(new Response('{"detail":"CSRF Failed"}', { status: 403 }));
    const forbidden = await myPlantsService.logOnUnload(UUID, 'watering').catch((e) => e);
    expect(forbidden).toBeInstanceOf(MyPlantsWriteError);

    fetchMock.mockRejectedValueOnce(new TypeError('Failed to fetch'));
    const offline = await myPlantsService.logOnUnload(UUID, 'watering').catch((e) => e);
    expect(offline).toBeInstanceOf(MyPlantsWriteError);
    expect(offline.kind).toBe('offline');

    const { logger } = await import('../utils/logger');
    expect(logger.warn).toHaveBeenCalledWith(
      expect.stringContaining('Keepalive care log failed'),
      expect.anything()
    );
    vi.unstubAllGlobals();
  });
});

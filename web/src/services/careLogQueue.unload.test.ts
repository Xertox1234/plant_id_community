/**
 * Closing the tab with a held log, end to end through the real queue, service
 * and CSRF cache (final review I1). Only `fetch` is stubbed.
 *
 * A returning user's tab has no CSRF token cached: nothing warms it at boot.
 * The unload send must still go out INSIDE the `pagehide` dispatch, because a
 * page being torn down never runs an awaited continuation.
 */
import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { careLogQueue, resetCareLogQueueForTests } from './careLogQueue';
import { clearCsrfToken } from '../utils/csrf';
import { logger } from '../utils/logger';

const PLANT = '22222222-2222-2222-2222-222222222222';
const LOG_URL = new RegExp(`/api/v1/calendar/api/my-plants/${PLANT}/log/$`);

type FetchArgs = [RequestInfo | URL, RequestInit | undefined];

const logPosts = (fetchMock: ReturnType<typeof vi.fn>) =>
  (fetchMock.mock.calls as FetchArgs[]).filter(([url]) => LOG_URL.test(String(url)));

let fetchMock: ReturnType<typeof vi.fn>;

beforeEach(() => {
  resetCareLogQueueForTests();
  clearCsrfToken();
  document.head.querySelector('meta[name="csrf-token"]')?.remove();
  fetchMock = vi.fn((url: RequestInfo | URL) =>
    Promise.resolve(
      String(url).endsWith('/api/csrf/')
        ? new Response(JSON.stringify({ csrfToken: 'warm-token' }), { status: 200 })
        : new Response('{}', { status: 201 })
    )
  );
  vi.stubGlobal('fetch', fetchMock);
});

afterEach(() => {
  resetCareLogQueueForTests();
  clearCsrfToken();
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
});

describe('careLogQueue unload flush (cold CSRF cache)', () => {
  it('sends the log POST synchronously inside pagehide, with the token warmed at hold', async () => {
    careLogQueue.hold(PLANT, 'watering', 'Monstera');
    // Let the warm-up GET (started at hold) settle, as it would in the 5 s window.
    for (let i = 0; i < 3; i += 1) await new Promise((resolve) => setTimeout(resolve, 0));

    window.dispatchEvent(new Event('pagehide'));

    // Synchronously: no microtask has run since dispatchEvent returned.
    const posts = logPosts(fetchMock);
    expect(posts).toHaveLength(1);
    const [, init] = posts[0];
    expect(init?.method).toBe('POST');
    expect(init?.keepalive).toBe(true);
    expect(init?.credentials).toBe('include');
    // CORS-simple: no custom header; the token rides in the form body.
    expect(init?.headers).toEqual({ Accept: 'application/json' });
    expect(Object.fromEntries(init?.body as URLSearchParams)).toEqual({
      activity: 'watering',
      csrfmiddlewaretoken: 'warm-token',
    });
  });

  it('with no token by unload, still sends the POST at once and logs a warning', () => {
    // The warm-up GET never answers (offline, or the tab closes at once).
    fetchMock.mockImplementation((url: RequestInfo | URL) =>
      String(url).endsWith('/api/csrf/')
        ? new Promise<Response>(() => undefined)
        : Promise.resolve(new Response('{}', { status: 201 }))
    );
    const warn = vi.spyOn(logger, 'warn');

    careLogQueue.hold(PLANT, 'fertilizing', 'Monstera');
    window.dispatchEvent(new Event('pagehide'));

    const posts = logPosts(fetchMock);
    expect(posts).toHaveLength(1);
    expect(posts[0][1]?.keepalive).toBe(true);
    expect((posts[0][1]?.body as URLSearchParams).has('csrfmiddlewaretoken')).toBe(false);
    expect(warn).toHaveBeenCalledWith(expect.stringContaining('no CSRF token'), expect.anything());
  });
});

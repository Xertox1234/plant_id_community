/**
 * The shared `/api/csrf/` GET: callers on a cold cache share one request, and
 * a refresh or a clear never hands back the GET that was already in flight.
 */
import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { clearCsrfToken, getCsrfToken, refreshCsrfToken } from './csrf';

let fetchMock: ReturnType<typeof vi.fn>;
const csrfGets = () => fetchMock.mock.calls.filter(([url]) => String(url).endsWith('/api/csrf/'));

beforeEach(() => {
  clearCsrfToken();
  document.head.querySelector('meta[name="csrf-token"]')?.remove();
  // The GET never answers: it is still in flight for every call below.
  fetchMock = vi.fn(() => new Promise<Response>(() => undefined));
  vi.stubGlobal('fetch', fetchMock);
});

afterEach(() => {
  clearCsrfToken();
  vi.unstubAllGlobals();
});

describe('csrf token GET', () => {
  it('two callers on a cold cache share one GET', () => {
    void getCsrfToken();
    void getCsrfToken();
    expect(csrfGets()).toHaveLength(1);
  });

  it('a refresh while a GET is in flight asks again', () => {
    void getCsrfToken();
    void refreshCsrfToken();
    expect(csrfGets()).toHaveLength(2);
  });

  it('a clear while a GET is in flight makes the next caller ask again', () => {
    void getCsrfToken();
    clearCsrfToken();
    void getCsrfToken();
    expect(csrfGets()).toHaveLength(2);
  });
});

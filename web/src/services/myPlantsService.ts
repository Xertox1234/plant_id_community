/**
 * My Plants API: the owner's plants, care logging, schedule and kept scans.
 *
 * Failures surface as two classes so panels show one message per cause:
 * `MyPlantGone` (the plant is gone, 404) and `MyPlantsWriteError` (everything
 * else that went wrong with a write, by `kind`).
 */
import axios from 'axios';
import apiClient from '../utils/httpClient';
import { getCsrfToken, peekCsrfToken } from '../utils/csrf';
import { logger } from '../utils/logger';
import { httpErrorMessage } from '../utils/httpError';
import { API_ORIGIN } from '@/config/api';
import type {
  CareActivity,
  HandHealth,
  MyPlantCard,
  MyPlantDetail,
  MyPlantList,
  PendingScan,
} from '../types/myPlants';

const PLANTS = '/api/v1/calendar/api/my-plants/';
const SCANS = '/api/v1/plant-identification/scans/';

export class MyPlantGone extends Error {
  constructor() {
    super('This plant is no longer in your collection.');
    this.name = 'MyPlantGone';
  }
}

export type WriteErrorKind = 'rate_limited' | 'offline' | 'server' | 'invalid';

const CONNECTION_MESSAGE = 'Check your connection and try again.';

export class MyPlantsWriteError extends Error {
  readonly kind: WriteErrorKind;
  /** The HTTP status when the server answered (absent offline). */
  readonly status?: number;

  constructor(kind: WriteErrorKind, message: string, status?: number) {
    super(message);
    this.name = 'MyPlantsWriteError';
    this.kind = kind;
    this.status = status;
  }
}

/** `plantScoped`: a 404 means this plant is gone. Elsewhere (scans, create) it is just a failed request. */
export function translateWriteError(error: unknown, plantScoped: boolean): unknown {
  if (!axios.isAxiosError(error) || axios.isCancel(error)) return error;
  const response = error.response;
  if (!response) return new MyPlantsWriteError('offline', CONNECTION_MESSAGE);
  if (response.status === 404 && plantScoped) return new MyPlantGone();
  if (response.status === 429) {
    return new MyPlantsWriteError('rate_limited', 'Too many changes. Try again in a minute.', 429);
  }
  if (response.status >= 500)
    return new MyPlantsWriteError('server', CONNECTION_MESSAGE, response.status);
  return new MyPlantsWriteError(
    'invalid',
    httpErrorMessage(response.data, response.status),
    response.status
  );
}

/**
 * A definitive answer from a scan read: the scan itself is gone (404, or 410).
 * A 401/403 is the session or CSRF, not the scan's state, so it stays
 * retryable with offline, 5xx and 429.
 */
export const isDefinitiveAnswer = (error: unknown): boolean =>
  error instanceof MyPlantsWriteError &&
  error.kind === 'invalid' &&
  (error.status === 404 || error.status === 410);

async function call<T>(request: Promise<{ data: T }>, plantScoped = true): Promise<T> {
  try {
    return (await request).data;
  } catch (error) {
    throw translateWriteError(error, plantScoped);
  }
}

const plantUrl = (uuid: string, action = '') => `${PLANTS}${uuid}/${action}`;

export const myPlantsService = {
  list(): Promise<MyPlantList> {
    // Per call, not at module load: the offset changes with DST and travel.
    const utc_offset_minutes = -new Date().getTimezoneOffset();
    // Not plant-scoped: a 404 here is a failed load, not a removed plant.
    return call(apiClient.get<MyPlantList>(PLANTS, { params: { utc_offset_minutes } }), false);
  },

  get(uuid: string): Promise<MyPlantDetail> {
    return call(apiClient.get<MyPlantDetail>(plantUrl(uuid)));
  },

  create(body: { common_name: string; scientific_name?: string }): Promise<MyPlantDetail> {
    return call(apiClient.post<MyPlantDetail>(PLANTS, body), false);
  },

  log(
    uuid: string,
    activity: CareActivity
  ): Promise<{ log_uuid: string; next_scheduled_date: string | null }> {
    return call(
      apiClient.post<{ log_uuid: string; next_scheduled_date: string | null }>(
        plantUrl(uuid, 'log/'),
        { activity }
      )
    );
  },

  /**
   * Fill the CSRF cache now, while a log is held, so `logOnUnload` has the
   * token in hand at `pagehide` (nothing warms it at boot). Resolves when the
   * token is known (null if it could not be read).
   */
  warmUnload(): Promise<string | null> {
    return getCsrfToken();
  },

  /**
   * Log for a tab being hidden or closed: `keepalive` lets it outlive the page.
   * Sent in the same tick: a page being torn down never runs an awaited
   * continuation, so the token is read from the cache (`warmUnload`), not
   * fetched.
   *
   * A CORS "simple" request on purpose: a form body with the token in
   * `csrfmiddlewaretoken` and no custom header. The API is on another origin
   * in production, and a keepalive request that needs a preflight (a JSON
   * body, `X-CSRFToken`) is not reliably sent there. CSRF is still enforced:
   * Django reads the form field (pinned by the backend's
   * `test_my_plants_unload_log.py`). With no token yet (the warm-up GET has
   * not answered), the POST still goes and the server refuses it (403).
   *
   * Resolves with the log when the page lives to read the answer; rejects
   * with `MyPlantGone` (404) or `MyPlantsWriteError`, and logs every failure,
   * since a closing page cannot show it.
   */
  logOnUnload(uuid: string, activity: CareActivity): Promise<{ log_uuid?: string }> {
    const token = peekCsrfToken();
    if (!token) {
      logger.warn('[MyPlants] Unload log sent with no CSRF token; the server will refuse it', {
        component: 'myPlantsService',
        context: { activity },
      });
    }
    const body = new URLSearchParams({ activity });
    if (token) body.set('csrfmiddlewaretoken', token);
    const failed = (error: Error, status?: number) => {
      logger.warn('[MyPlants] Keepalive care log failed', {
        component: 'myPlantsService',
        context: { activity, status },
        error,
      });
      return Promise.reject(error);
    };
    return fetch(`${API_ORIGIN}${plantUrl(uuid, 'log/')}`, {
      method: 'POST',
      keepalive: true,
      credentials: 'include',
      headers: { Accept: 'application/json' },
      body,
    }).then(
      async (response) => {
        const data: unknown = await response.json().catch(() => ({}));
        if (response.ok) {
          const logUuid = (data as { log_uuid?: unknown }).log_uuid;
          return typeof logUuid === 'string' ? { log_uuid: logUuid } : {};
        }
        if (response.status === 404) return failed(new MyPlantGone(), 404);
        if (response.status === 429) {
          return failed(
            new MyPlantsWriteError('rate_limited', 'Too many changes. Try again in a minute.'),
            429
          );
        }
        if (response.status >= 500) {
          return failed(new MyPlantsWriteError('server', CONNECTION_MESSAGE), response.status);
        }
        return failed(
          new MyPlantsWriteError('invalid', httpErrorMessage(data, response.status)),
          response.status
        );
      },
      () => failed(new MyPlantsWriteError('offline', CONNECTION_MESSAGE))
    );
  },

  setHealth(uuid: string, status: HandHealth): Promise<MyPlantCard> {
    return call(apiClient.post<MyPlantCard>(plantUrl(uuid, 'health/'), { status }));
  },

  setSchedule(
    uuid: string,
    body: { watering_days?: number; fertilizing_days?: number; reminders_enabled?: boolean }
  ): Promise<MyPlantDetail> {
    return call(apiClient.patch<MyPlantDetail>(plantUrl(uuid, 'schedule/'), body));
  },

  edit(uuid: string, body: { common_name?: string; notes?: string }): Promise<MyPlantDetail> {
    return call(apiClient.patch<MyPlantDetail>(plantUrl(uuid), body));
  },

  async remove(uuid: string): Promise<void> {
    await call(apiClient.post(plantUrl(uuid, 'remove/')));
  },

  undecidedScans(): Promise<PendingScan[]> {
    return call(apiClient.get<PendingScan[]>(SCANS, { params: { decision: 'undecided' } }), false);
  },

  keepScan(scanUuid: string): Promise<PendingScan> {
    return call(apiClient.post<PendingScan>(`${SCANS}${scanUuid}/keep/`), false);
  },

  dismissScan(scanUuid: string): Promise<PendingScan> {
    return call(apiClient.post<PendingScan>(`${SCANS}${scanUuid}/dismiss/`), false);
  },

  scanPhotoUrl(scanUuid: string, role: string): string {
    return `${API_ORIGIN}${SCANS}${scanUuid}/photos/${role}/`;
  },
};

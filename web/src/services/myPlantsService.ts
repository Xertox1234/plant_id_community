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

  constructor(kind: WriteErrorKind, message: string) {
    super(message);
    this.name = 'MyPlantsWriteError';
    this.kind = kind;
  }
}

/** `plantScoped`: a 404 means this plant is gone. Elsewhere (scans, create) it is just a failed request. */
function translate(error: unknown, plantScoped: boolean): unknown {
  if (!axios.isAxiosError(error) || axios.isCancel(error)) return error;
  const response = error.response;
  if (!response) return new MyPlantsWriteError('offline', CONNECTION_MESSAGE);
  if (response.status === 404 && plantScoped) return new MyPlantGone();
  if (response.status === 429) {
    return new MyPlantsWriteError('rate_limited', 'Too many changes. Try again in a minute.');
  }
  if (response.status >= 500) return new MyPlantsWriteError('server', CONNECTION_MESSAGE);
  return new MyPlantsWriteError('invalid', httpErrorMessage(response.data, response.status));
}

async function call<T>(request: Promise<{ data: T }>, plantScoped = true): Promise<T> {
  try {
    return (await request).data;
  } catch (error) {
    throw translate(error, plantScoped);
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
   * token in hand at `pagehide` (nothing warms it at boot).
   */
  warmUnload(): void {
    void getCsrfToken();
  },

  /**
   * Fire-and-forget log for page unload: `keepalive` lets it outlive the page.
   * Sent in the same tick: a page being torn down never runs an awaited
   * continuation, so the token is read from the cache (`warmUnload`), not
   * fetched. With no token yet (the warm-up GET has not answered), the POST
   * still goes, the server refuses it (403 CSRF) and that log is lost; it is
   * logged here, since nothing on a closing page can show it.
   */
  logOnUnload(uuid: string, activity: CareActivity): void {
    const token = peekCsrfToken();
    if (!token) {
      logger.warn('[MyPlants] Unload log sent with no CSRF token; the server will refuse it', {
        component: 'myPlantsService',
        context: { activity },
      });
    }
    fetch(`${API_ORIGIN}${plantUrl(uuid, 'log/')}`, {
      method: 'POST',
      keepalive: true,
      credentials: 'include',
      headers: {
        'Content-Type': 'application/json',
        Accept: 'application/json',
        ...(token && { 'X-CSRFToken': token }),
      },
      body: JSON.stringify({ activity }),
    }).catch(() => undefined);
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

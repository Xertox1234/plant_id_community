/**
 * Scan 2.0 jobs for a web re-scan: multipart create, poll, cancel, allowance.
 *
 * Create failures surface as `ScanRefused` (the server said no: allowance,
 * Plant.id busy, another scan running), `ScanPhotoRejected` (a 400 keyed by
 * photo role), `MyPlantGone` (the plant is gone) or `MyPlantsWriteError`.
 */
import axios from 'axios';
import apiClient from '../utils/httpClient';
import { DIAGNOSE_ROLES, type ScanAllowance, type ScanJob, type ScanRole } from '../types/scans';
import { translateWriteError } from './myPlantsService';

const SCANS = '/api/v1/plant-identification/scans/';
const CREATE_TIMEOUT_MS = 120_000;

export type ScanRefusalCode = 'allowance_exhausted' | 'plant_id_busy' | 'scan_in_progress';

const REFUSAL_CODES: readonly string[] = [
  'allowance_exhausted',
  'plant_id_busy',
  'scan_in_progress',
];

export class ScanRefused extends Error {
  readonly code: ScanRefusalCode;
  readonly kind?: string;
  readonly jobId?: string;

  constructor(code: ScanRefusalCode, extra: { kind?: string; jobId?: string } = {}) {
    super(`Scan refused: ${code}`);
    this.name = 'ScanRefused';
    this.code = code;
    this.kind = extra.kind;
    this.jobId = extra.jobId;
  }
}

export class ScanPhotoRejected extends Error {
  readonly byRole: Partial<Record<ScanRole, string>>;

  constructor(byRole: Partial<Record<ScanRole, string>>) {
    super('A photo was rejected.');
    this.name = 'ScanPhotoRejected';
    this.byRole = byRole;
  }
}

/** Cancel found the scan already over (409 `not_active`): it finished first. */
export class ScanNotActive extends Error {
  constructor() {
    super('The scan is no longer running.');
    this.name = 'ScanNotActive';
  }
}

const isRecord = (value: unknown): value is Record<string, unknown> =>
  typeof value === 'object' && value !== null;

function firstMessage(value: unknown): string | null {
  if (typeof value === 'string') return value;
  if (Array.isArray(value) && typeof value[0] === 'string') return value[0];
  return null;
}

function translateCreate(error: unknown): unknown {
  if (axios.isAxiosError(error) && error.response) {
    const { status, data } = error.response;
    const body = isRecord(data) ? data : {};
    const code = typeof body.code === 'string' ? body.code : '';
    if ((status === 409 || status === 429 || status === 503) && REFUSAL_CODES.includes(code)) {
      return new ScanRefused(code as ScanRefusalCode, {
        kind: typeof body.kind === 'string' ? body.kind : undefined,
        jobId: typeof body.job_id === 'string' ? body.job_id : undefined,
      });
    }
    if (status === 400 && isRecord(body.errors)) {
      const byRole: Partial<Record<ScanRole, string>> = {};
      for (const role of DIAGNOSE_ROLES) {
        const message = firstMessage(body.errors[role]);
        if (message) byRole[role] = message;
      }
      if (Object.keys(byRole).length > 0) return new ScanPhotoRejected(byRole);
    }
  }
  // A 404 on create is the plant (`plant_not_found`).
  return translateWriteError(error, true);
}

async function run<T>(request: Promise<{ data: T }>, translate: (e: unknown) => unknown) {
  try {
    return (await request).data;
  } catch (error) {
    throw translate(error);
  }
}

const notPlantScoped = (error: unknown) => translateWriteError(error, false);

function translateCancel(error: unknown): unknown {
  if (
    axios.isAxiosError(error) &&
    error.response?.status === 409 &&
    isRecord(error.response.data) &&
    error.response.data.code === 'not_active'
  ) {
    return new ScanNotActive();
  }
  return notPlantScoped(error);
}

export const scanJobService = {
  allowance(): Promise<ScanAllowance> {
    const utc_offset_minutes = -new Date().getTimezoneOffset();
    return run(
      apiClient.get<ScanAllowance>(`${SCANS}allowance/`, { params: { utc_offset_minutes } }),
      notPlantScoped
    );
  },

  createRescan(
    plantUuid: string,
    photos: Partial<Record<ScanRole, Blob>>,
    opts: { retryOf?: string; onProgress?: (fraction: number) => void } = {}
  ): Promise<ScanJob> {
    const form = new FormData();
    form.append('mode', 'diagnose');
    form.append('utc_offset_minutes', String(-new Date().getTimezoneOffset()));
    form.append('plant', plantUuid);
    if (opts.retryOf) form.append('retry_of', opts.retryOf);
    for (const role of DIAGNOSE_ROLES) {
      const blob = photos[role];
      if (blob) form.append(role, new File([blob], `${role}.jpg`, { type: 'image/jpeg' }));
    }
    const { onProgress } = opts;
    return run(
      apiClient.post<ScanJob>(SCANS, form, {
        // Not the instance's JSON default, which would stringify the FormData;
        // axios drops this header so the browser adds the multipart boundary.
        headers: { 'Content-Type': 'multipart/form-data', 'X-Scan-Decisions': '1' },
        timeout: CREATE_TIMEOUT_MS,
        onUploadProgress: onProgress
          ? (event) => {
              if (typeof event.progress === 'number') onProgress(event.progress);
            }
          : undefined,
      }),
      translateCreate
    );
  },

  get(id: string): Promise<ScanJob> {
    return run(apiClient.get<ScanJob>(`${SCANS}${id}/`), notPlantScoped);
  },

  cancel(id: string): Promise<ScanJob> {
    return run(apiClient.post<ScanJob>(`${SCANS}${id}/cancel/`), translateCancel);
  },
};

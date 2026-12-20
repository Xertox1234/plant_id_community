/** Scan 2.0 job shapes (the API of `apps/plant_identification/api/scan_views.py`). */

export type ScanRole = 'problem' | 'leaf' | 'whole' | 'flower';

export const DIAGNOSE_ROLES: readonly ScanRole[] = ['problem', 'leaf', 'whole', 'flower'];

export type ScanStatus = 'pending' | 'processing' | 'done' | 'degraded' | 'failed' | 'cancelled';

export interface ScanDiagnosis {
  state: string;
  name: string | null;
  probability: number | null;
  description: string | null;
}

export interface ScanJob {
  id: string;
  mode: 'diagnose' | 'identify';
  status: ScanStatus;
  charged_as: string;
  result: {
    plant_name: string;
    scientific_name: string;
    diagnosis: ScanDiagnosis | null;
  } | null;
  cover_photo: string | null;
  created_at: string;
  decision: string;
  plant: { uuid: string; is_active: boolean } | null;
}

export interface ScanAllowance {
  is_premium: boolean;
  diagnose: { remaining: number; limit: number };
  resets_at: string;
  plant_id_available: boolean;
  slow_after_seconds: number;
  premium_diagnose_limit: number;
}

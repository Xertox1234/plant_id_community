/**
 * My Plants API shapes. Field names are the backend serializers' own
 * (apps/garden_calendar/api/my_plants_serializers.py and
 * apps/plant_identification/api/scan_serializers.py); render `health.label`
 * as sent, never re-map it.
 */

export type CareActivity = 'watering' | 'fertilizing';

export type HandHealth = 'thriving' | 'healthy' | 'fair' | 'struggling';

/** The hand-set health choices, in display order. */
export const HAND_HEALTH: ReadonlyArray<{ value: HandHealth; label: string }> = [
  { value: 'thriving', label: 'Thriving' },
  { value: 'healthy', label: 'Healthy' },
  { value: 'fair', label: 'Needs attention' },
  { value: 'struggling', label: 'Struggling' },
];

export interface PlantHealth {
  status: string;
  label: string;
  /** default, scan or manual */
  source: string;
  summary: string;
  updated_at: string | null;
}

export interface NextTask {
  uuid: string;
  task_type: string;
  scheduled_date: string;
}

export interface DueTodayTask {
  task_uuid: string;
  plant_uuid: string;
  plant_name: string;
  task_type: string;
  scheduled_date: string;
}

export interface DoneRecent {
  log_uuid: string;
  plant_uuid: string;
  plant_name: string;
  activity_type: string;
  log_date: string;
}

export interface MyPlantCard {
  uuid: string;
  common_name: string;
  scientific_name: string;
  photo_url: string | null;
  health: PlantHealth;
  next_tasks: NextTask[];
  added_at: string;
}

export interface PlantCare {
  watering_days: number | null;
  fertilizing_days: number | null;
  reminders_enabled: boolean;
  edited_by_owner: boolean;
  suggested: { watering_days: number; fertilizing_days: number | null } | null;
}

export interface PlantConditions {
  light: string;
  temp_min_c: number | null;
  temp_max_c: number | null;
  humidity_min: number | null;
  humidity_max: number | null;
}

export interface RecentCare {
  uuid: string;
  activity_type: string;
  notes: string;
  log_date: string;
}

export interface HealthHistoryEntry {
  scan_uuid: string | null;
  finished_at: string | null;
  status: string;
  label: string;
  summary: string;
  source: 'scan' | 'manual';
}

export interface PendingRescan {
  scan_uuid: string;
  created_at: string;
}

export interface MyPlantDetail extends MyPlantCard {
  notes: string;
  care: PlantCare;
  conditions: PlantConditions | null;
  recent_care: RecentCare[];
  health_history: HealthHistoryEntry[];
  pending_rescans: PendingRescan[];
}

export interface MyPlantList {
  due_today: DueTodayTask[];
  done_recent: DoneRecent[];
  results: MyPlantCard[];
}

/** A scan from `GET scans/?decision=undecided` (the scan serializer's names). */
export interface PendingScan {
  id: string;
  mode: string;
  status: string;
  created_at: string;
  finished_at: string | null;
  result: Record<string, unknown> | null;
  cover_photo: string | null;
  plant: { uuid: string; is_active: boolean } | null;
}

/** What the My Plants page hands its nested plant route through `<Outlet context>`. */
export interface MyPlantsOutletContext {
  reloadList: () => Promise<void>;
  /** Reload the page's "New scans" strip (the panel decided a re-scan). */
  reloadScans: () => Promise<void>;
  /** The list's cards: the panel shows its plant from these before the detail loads. */
  plants: MyPlantCard[];
}

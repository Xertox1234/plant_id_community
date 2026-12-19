/**
 * Display words for My Plants, shared by the grid, the Care page and the
 * panel. The verbs match the phone ("Water", "Fertilize").
 */

const TASK_VERBS: Record<string, string> = {
  watering: 'Water',
  fertilizing: 'Fertilize',
  repotting: 'Repot',
  pruning: 'Prune',
};

/** "watering" → "Water"; an unknown type keeps its name, first letter capitalized. */
export function taskTypeLabel(taskType: string): string {
  const known = TASK_VERBS[taskType];
  if (known) return known;
  const words = taskType.replace(/_/g, ' ');
  return words.charAt(0).toUpperCase() + words.slice(1);
}

/** "1 plant", "2 plants". */
export function plantCount(n: number): string {
  return n === 1 ? '1 plant' : `${n} plants`;
}

export type HealthTone = 'ok' | 'warn' | 'bad' | 'unknown';

/** The phone's grouping: well, wants a look, bad; anything else is unknown. */
export function healthTone(status: string): HealthTone {
  switch (status) {
    case 'thriving':
    case 'healthy':
      return 'ok';
    case 'fair':
    case 'diseased':
    case 'pest_damage':
      return 'warn';
    case 'struggling':
    case 'dying':
    case 'dead':
      return 'bad';
    default:
      return 'unknown';
  }
}

export type PlaceholderTone = 'sage' | 'pollen' | 'bloom' | 'orchid';
const TONES: PlaceholderTone[] = ['sage', 'pollen', 'bloom', 'orchid'];

/** A stable accent for a photo-less plant, so a card keeps its colour across reloads. */
export function placeholderTone(key: string): PlaceholderTone {
  let h = 0;
  for (let i = 0; i < key.length; i++) h = (h * 31 + key.charCodeAt(i)) | 0;
  return TONES[Math.abs(h) % TONES.length];
}

/**
 * Log watering or feeding through the shared 5 s queue (`careLogQueue`).
 * `pending` re-renders when any log changes state, so a button can lock
 * while its own log is held or sending.
 *
 * The toast ("Watered {name}" · Undo, or the failure) is `<CareLogToast />`,
 * which listens to the same queue: mount it on every page that logs, inside
 * any modal (the panel's focus trap would otherwise keep Undo out of reach).
 */
import { useCallback, useSyncExternalStore } from 'react';
import { careLogQueue } from '../services/careLogQueue';
import type { CareActivity } from '../types/myPlants';

const subscribe = (onChange: () => void) => careLogQueue.subscribe(onChange);
const snapshot = () => careLogQueue.version();

export function useLogCare(): {
  /** False (nothing held) when this plant and activity is already held or sending. */
  log: (plantUuid: string, activity: CareActivity, name: string) => boolean;
  pending: (plantUuid: string, activity: CareActivity) => boolean;
} {
  const version = useSyncExternalStore(subscribe, snapshot, snapshot);

  const log = useCallback(
    (plantUuid: string, activity: CareActivity, name: string) =>
      careLogQueue.hold(plantUuid, activity, name),
    []
  );

  // Recreated when the queue changes, so a memoised child sees the new answer.
  const pending = useCallback(
    (plantUuid: string, activity: CareActivity) =>
      version >= 0 && careLogQueue.isPending(plantUuid, activity),
    [version]
  );

  return { log, pending };
}

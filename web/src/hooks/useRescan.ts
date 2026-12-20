import { useSyncExternalStore } from 'react';
import { rescanTracker, type RescanState } from '../services/rescanTracker';

/** The one running re-scan, live. The tracker keeps working with no subscriber. */
export function useRescan(): RescanState & { tracker: typeof rescanTracker } {
  const state = useSyncExternalStore(rescanTracker.subscribe, rescanTracker.getState);
  return { ...state, tracker: rescanTracker };
}

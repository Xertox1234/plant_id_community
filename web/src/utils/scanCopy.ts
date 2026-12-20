/** Scan copy. `diagnosisLine` follows the phone's `scanDiagnosisLine`
 * (`short_scan_card.dart`) except that a diagnose-mode job with no diagnosis
 * reads "Health check didn't run" (a web re-scan is always a health check). */
import type { ScanRefused } from '../services/scanJobService';
import type { ScanAllowance, ScanJob } from '../types/scans';

const NOT_RUN = "Health check didn't run";

/** The one-line verdict of a finished scan. */
export function diagnosisLine(job: ScanJob): string {
  const d = job.result?.diagnosis;
  if (job.status === 'degraded') return NOT_RUN;
  if (job.mode === 'identify') return 'Identified only';
  if (!d) return NOT_RUN;
  const name = d.name?.trim();
  if (d.state === 'found' && name) return name;
  if (d.state === 'healthy') return 'Looks healthy';
  // `unavailable`, or a state a newer server adds: no health claim.
  return NOT_RUN;
}

/** Copy for a refused create; null for `scan_in_progress` (the tracker adopts
 * the running scan instead). With no allowance read, an exhausted check reads
 * as not-premium with the limit unknown, so no premium suffix. */
export function refusalMessage(e: ScanRefused, allowance: ScanAllowance | null): string | null {
  switch (e.code) {
    case 'scan_in_progress':
      return null;
    case 'plant_id_busy':
      return 'Plant checks are busy right now, try again later';
    case 'allowance_exhausted': {
      if (!allowance) return 'No checks left today';
      if (!allowance.is_premium) {
        return `No checks left today · Go premium for ${allowance.premium_diagnose_limit}`;
      }
      const time = new Date(allowance.resets_at).toLocaleTimeString([], {
        hour: 'numeric',
        minute: '2-digit',
      });
      return `You've used today's ${allowance.diagnose.limit} checks. More at ${time}.`;
    }
    default:
      return "Couldn't start the check. Try again.";
  }
}

export function allowanceLine(a: ScanAllowance): string {
  const n = a.diagnose.remaining;
  return `${n} ${n === 1 ? 'check' : 'checks'} left today`;
}

import { describe, expect, it } from 'vitest';
import { ScanRefused } from '../services/scanJobService';
import type { ScanAllowance, ScanJob } from '../types/scans';
import { allowanceLine, diagnosisLine, refusalMessage } from './scanCopy';

function job(over: Partial<ScanJob>): ScanJob {
  return {
    id: 's1',
    mode: 'diagnose',
    status: 'done',
    charged_as: 'diagnose',
    result: null,
    cover_photo: null,
    created_at: '2026-12-19T00:00:00Z',
    decision: 'undecided',
    plant: null,
    ...over,
  };
}

function withDiagnosis(
  status: ScanJob['status'],
  diagnosis: { state: string; name: string | null } | null
): ScanJob {
  return job({
    status,
    result: {
      plant_name: 'Monstera',
      scientific_name: 'Monstera deliciosa',
      diagnosis: diagnosis && { ...diagnosis, probability: null, description: null },
    },
  });
}

describe('diagnosisLine', () => {
  it('degraded reads as not run, whatever the result holds', () => {
    expect(diagnosisLine(withDiagnosis('degraded', { state: 'found', name: 'Leaf spot' }))).toBe(
      "Health check didn't run"
    );
  });
  it('names a found problem', () => {
    expect(diagnosisLine(withDiagnosis('done', { state: 'found', name: 'Leaf spot' }))).toBe(
      'Leaf spot'
    );
  });
  it('healthy', () => {
    expect(diagnosisLine(withDiagnosis('done', { state: 'healthy', name: null }))).toBe(
      'Looks healthy'
    );
  });
  it('unavailable, unknown state, found without a name, or null diagnosis', () => {
    expect(diagnosisLine(withDiagnosis('done', { state: 'unavailable', name: null }))).toBe(
      "Health check didn't run"
    );
    expect(diagnosisLine(withDiagnosis('done', { state: 'newer', name: 'X' }))).toBe(
      "Health check didn't run"
    );
    expect(diagnosisLine(withDiagnosis('done', { state: 'found', name: '  ' }))).toBe(
      "Health check didn't run"
    );
    expect(diagnosisLine(withDiagnosis('done', null))).toBe("Health check didn't run");
  });
});

const allowance = (over: Partial<ScanAllowance> = {}): ScanAllowance => ({
  is_premium: false,
  diagnose: { remaining: 0, limit: 1 },
  resets_at: '2026-12-19T15:30:00Z',
  plant_id_available: true,
  slow_after_seconds: 45,
  premium_diagnose_limit: 3,
  ...over,
});

describe('refusalMessage', () => {
  const exhausted = new ScanRefused('allowance_exhausted');
  it('free exhausted offers premium', () => {
    expect(refusalMessage(exhausted, allowance())).toBe('No checks left today · Go premium for 3');
  });
  it('premium exhausted names the limit and the local reset time', () => {
    const a = allowance({ is_premium: true, diagnose: { remaining: 0, limit: 3 } });
    const time = new Date(a.resets_at).toLocaleTimeString([], {
      hour: 'numeric',
      minute: '2-digit',
    });
    expect(refusalMessage(exhausted, a)).toBe(`You've used today's 3 checks. More at ${time}.`);
  });
  it('exhausted with no allowance read is treated as not premium, limit unknown', () => {
    expect(refusalMessage(exhausted, null)).toBe('No checks left today');
  });
  it('busy', () => {
    expect(refusalMessage(new ScanRefused('plant_id_busy'), allowance())).toBe(
      'Plant checks are busy right now, try again later'
    );
  });
  it('scan_in_progress is null (handled by adopting the running scan)', () => {
    expect(refusalMessage(new ScanRefused('scan_in_progress', { jobId: 'j' }), null)).toBeNull();
  });
});

describe('allowanceLine', () => {
  it('singular and plural', () => {
    expect(allowanceLine(allowance({ diagnose: { remaining: 1, limit: 3 } }))).toBe(
      '1 check left today'
    );
    expect(allowanceLine(allowance({ diagnose: { remaining: 2, limit: 3 } }))).toBe(
      '2 checks left today'
    );
  });
});

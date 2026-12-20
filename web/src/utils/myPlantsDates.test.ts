import { describe, it, expect, vi, afterEach } from 'vitest';
import { bucket, daysUntil, dueLabel, everyLabel } from './myPlantsDates';

// Local-time constructors keep these true in any TZ.
const local = (y: number, m: number, d: number, h = 0, min = 0) =>
  new Date(y, m - 1, d, h, min).toISOString();

describe('myPlantsDates', () => {
  afterEach(() => {
    vi.useRealTimers();
  });

  it('dueLabel uses local days', () => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date(2026, 11, 20, 22, 0));
    const now = new Date();
    expect(dueLabel(local(2026, 12, 20, 23, 30), now)).toBe('Today');
    expect(dueLabel(local(2026, 12, 21, 0, 30), now)).toBe('Tomorrow');
  });

  it('labels the other days', () => {
    const now = new Date(2026, 11, 20, 9, 0);
    expect(dueLabel(local(2026, 12, 23), now)).toBe('In 3 days');
    expect(dueLabel(local(2026, 12, 19), now)).toBe('was due yesterday');
    expect(dueLabel(local(2026, 12, 18), now)).toBe('2 days late');
  });

  it('daysUntil counts local calendar days', () => {
    const now = new Date(2026, 11, 20, 22, 0);
    expect(daysUntil(local(2026, 12, 20, 1), now)).toBe(0);
    expect(daysUntil(local(2026, 12, 27, 23), now)).toBe(7);
    expect(daysUntil(local(2026, 12, 18, 23), now)).toBe(-2);
  });

  it('everyLabel', () => {
    expect(everyLabel(1)).toBe('every day');
    expect(everyLabel(7)).toBe('every 7 days');
    expect(everyLabel(null)).toBe('');
  });

  it("bucket returns the phone's buckets at the edges", () => {
    const now = new Date(2026, 11, 20, 9, 0);
    const at = (n: number) => local(2026, 12, 20 + n);
    expect(bucket(at(-1), now)).toBe('late');
    expect(bucket(at(0), now)).toBe('today');
    expect(bucket(at(1), now)).toBe('week');
    expect(bucket(at(7), now)).toBe('week');
    expect(bucket(at(8), now)).toBe('later');
    expect(bucket(at(14), now)).toBe('later');
    expect(bucket(at(15), now)).toBe('beyond');
  });
});

/* Targets: shared types and rules for the Managers -> Targets page and the Dashboard -> Targets page. */
import type { TextKey } from '../../lib/i18n';

export type TargetRow = {
  target_id: number; target_year: number; department_id: number; measure_id: number; measure_code: string; measure_name: string;
  segment_id: number | null; segment_name: string | null; target_value: number; notes: string | null;
  created_at: string; created_by: string | null; modified_at: string | null; modified_by: string | null;
  changes_count: number; is_locked: boolean;
};
export type TargetChange = { id: number; target_id: number; old_value: number | null; new_value: number; reason: string | null; changed_at: string; changed_by: string | null };
export type TargetEvent = { measure_id: number; department_id: number; segment_id: number | null; event_date: string; event_year: number; round_id: number; enrollment_id: number | null };

/** The Service measures (same ids as lkp.target_measures). */
export const MEASURES: { id: number; label: TextKey; hint: TextKey }[] = [
  { id: 1, label: 'tgtRounds', hint: 'tgtRoundsHint' },
  { id: 2, label: 'tgtReach', hint: 'tgtReachHint' },
  { id: 3, label: 'tgtAttending', hint: 'tgtAttendingHint' },
  { id: 4, label: 'tgtGraduated', hint: 'tgtGraduatedHint' },
];
export const SERVICE = 1;

/** How much of the year target should be done by `day` (yyyy-mm-dd), by quarters:
 *  exactly 25% on 1 April, 50% on 1 July, 75% on 1 October, 100% at the end of the year. */
export function paceShare(year: number, day: string): number {
  const y = Number(day.slice(0, 4));
  if (year < y) return 1;
  if (year > y) return 0;
  const d = new Date(`${day}T00:00:00Z`);
  const q = Math.floor(d.getUTCMonth() / 3);                       // 0..3
  const qStart = Date.UTC(year, q * 3, 1);
  const qEnd = Date.UTC(year, q * 3 + 3, 1);
  const inQ = (d.getTime() - qStart + 86_400_000) / (qEnd - qStart); // the day itself counts as passed
  return Math.min(1, (q + inQ) / 4);
}

export type Status = 'reached' | 'onTrack' | 'behind' | 'noTarget';
export function statusOf(actual: number, target: number | null, expected: number): Status {
  if (target == null) return 'noTarget';
  if (actual >= target && target > 0) return 'reached';
  if (actual >= Math.floor(expected)) return 'onTrack';
  return 'behind';
}
export const statusText: Record<Status, { key: TextKey; icon: string }> = {
  reached: { key: 'tgtReached', icon: '★' },
  onTrack: { key: 'tgtOnTrack', icon: '✓' },
  behind: { key: 'tgtBehind', icon: '⚠' },
  noTarget: { key: 'tgtNoTarget', icon: '–' },
};

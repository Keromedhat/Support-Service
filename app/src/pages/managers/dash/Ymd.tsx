import { useMemo, useState } from 'react';
import { useI18n } from '../../../lib/i18n';
import { Slicer } from './charts';

const pad = (n: number) => String(n).padStart(2, '0');

/** The three filters every dashboard carries: year, month, day. */
export type Ymd = { year: string; month: string; day: string; from: string; to: string; any: boolean };

export function useYmd(defaultYear = true): [Ymd, (patch: Partial<{ year: string; month: string; day: string }>) => void] {
  const [year, setYear] = useState(defaultYear ? String(new Date().getFullYear()) : '');
  const [month, setMonth] = useState('');
  const [day, setDay] = useState('');

  const value = useMemo<Ymd>(() => {
    const y = Number(year);
    const m = Number(month);
    const d = Number(day);
    if (year && month && day) {
      const iso = `${year}-${pad(m)}-${pad(d)}`;
      return { year, month, day, from: iso, to: iso, any: true };
    }
    if (year && month) {
      const last = new Date(y, m, 0).getDate();
      return { year, month, day, from: `${year}-${pad(m)}-01`, to: `${year}-${pad(m)}-${pad(last)}`, any: true };
    }
    if (year) return { year, month, day, from: `${year}-01-01`, to: `${year}-12-31`, any: true };
    return { year, month, day, from: '2000-01-01', to: '2100-12-31', any: false };
  }, [year, month, day]);

  const set = (patch: Partial<{ year: string; month: string; day: string }>) => {
    if (patch.year !== undefined) { setYear(patch.year); if (!patch.year) { setMonth(''); setDay(''); } }
    if (patch.month !== undefined) { setMonth(patch.month); if (!patch.month) setDay(''); }
    if (patch.day !== undefined) setDay(patch.day);
  };
  return [value, set];
}

/** The year / month / day slicers, in one row. */
export function YmdSlicers({ period, years, set, compact = false, hideReset = false }:
  { period: Ymd; years?: number[]; set: (patch: Partial<{ year: string; month: string; day: string }>) => void; compact?: boolean; hideReset?: boolean }) {
  const { t, lang } = useI18n();
  const yearOpts: [string, string][] = [...new Set([new Date().getFullYear(), ...(years ?? [])])]
    .sort((a, b) => b - a).map((y) => [String(y), String(y)]);
  const monthOpts: [string, string][] = Array.from({ length: 12 }, (_, i) => {
    const m = i + 1;
    return [String(m), new Date(2000, i, 1).toLocaleDateString(lang === 'ar' ? 'ar-EG' : 'en-GB', { month: 'long' })];
  });
  const dayOpts: [string, string][] = Array.from({ length: 31 }, (_, i) => [String(i + 1), String(i + 1)]);

  return (
    <div className="bi-slicers">
      <Slicer label={t('dashYear')} value={period.year} onChange={(v) => set({ year: v })} options={yearOpts} allText={t('dashAllYears')} />
      <Slicer label={t('dashMonth')} value={period.month} onChange={(v) => set({ month: v })} options={monthOpts} allText={t('dashAllMonths')} />
      {!compact && <Slicer label={t('dashDay')} value={period.day} onChange={(v) => set({ day: v })} options={dayOpts} allText={t('dashAllDays')} />}
      {!hideReset && period.any && (
        <button type="button" className="bi-reset" onClick={() => set({ year: '', month: '', day: '' })}>{t('dashClearFilters')}</button>
      )}
    </div>
  );
}

/** Is this ISO date inside the period? (a null date is out) */
export function inPeriod(period: Ymd, iso: string | null | undefined): boolean {
  if (!iso) return false;
  const d = String(iso).slice(0, 10);
  return d >= period.from && d <= period.to;
}

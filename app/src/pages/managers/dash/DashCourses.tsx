import { useMemo, useState } from 'react';
import { Link } from 'react-router-dom';
import { useFormat, useLoad, useListText } from '../../../lib/data';
import { countNewCoursePeople } from '../../../lib/newcomers';
import { useI18n } from '../../../lib/i18n';
import { isCombinedViewer, useAuth } from '../../../lib/auth';
import { Notice, Spinner } from '../../../components/ui';
import type { EnrollmentRow, RoundRow } from '../../service/common';
import { BarList, C, ColumnChart, fetchAll, Group, Kpi, Slicer, Visual, type BarItem } from './charts';
import { monthShort } from './DashFrame';
import { inPeriod, useYmd, YmdSlicers } from './Ymd';

const yearOf = (d: string | null | undefined) => (d ? Number(d.slice(0, 4)) : null);

/** Page 1: courses and content. A round counts in the year it starts. */
export function DashCourses() {
  const { t, lang } = useI18n();
  const { me } = useAuth();
  const f = useFormat();
  const lt = useListText();
  const [period, setPeriod] = useYmd(true);
  const year = period.year;
  const [segment, setSegment] = useState('');
  const [type, setType] = useState('');
  const [course, setCourse] = useState('');

  const { data, loading, error } = useLoad(async () => {
    const [rounds, enr, newcomers] = await Promise.all([
      fetchAll<RoundRow>('round_summary', (q) => q.eq('is_active', true)),
      fetchAll<EnrollmentRow>('enrollment_balances'),
      countNewCoursePeople(),
    ]);
    // the newcomers card has its own fixed floor (1/1/2027), so the year and the slicers do not change it
    return { rounds, enr, newPeople: newcomers.count };
  }, []);

  const v = useMemo(() => {
    if (!data) return null;
    const rounds = data.rounds.filter((r) =>
      inPeriod(period, r.start_date) && (!segment || r.segment_name === segment)
      && (!type || r.content_type === type) && (!course || String(r.content_id) === course));
    const ids = new Set(rounds.map((r) => r.round_id));
    const enr = data.enr.filter((e) => ids.has(e.round_id));
    const active = enr.filter((e) => e.status_id !== 5);
    const grad = enr.filter((e) => e.status_id === 4).length;
    const canc = enr.filter((e) => e.status_id === 5).length;
    const withCap = rounds.filter((r) => r.max_capacity);
    const seats = withCap.reduce((a, r) => a + Number(r.max_capacity), 0);
    const taken = withCap.reduce((a, r) => a + r.confirmed_count + r.attending_count + r.graduated_count, 0);
    const roundById = new Map(data.rounds.map((r) => [r.round_id, r]));

    const group = (key: (e: EnrollmentRow) => [string, string] | null): BarItem[] => {
      const m = new Map<string, BarItem>();
      for (const e of active) {
        const k = key(e); if (!k) continue;
        const it = m.get(k[0]) ?? { key: k[0], label: k[1], value: 0 };
        it.value += 1; m.set(k[0], it);
      }
      return [...m.values()];
    };
    const byCourse = group((e) => { const r = roundById.get(e.round_id); return r ? [String(r.content_id), r.content_name] : null; });
    const bySegment = group((e) => { const r = roundById.get(e.round_id); return r ? [r.segment_name, lt('segment_types', r.segment_name)] : null; });
    const byStatus = new Map<number, BarItem>();
    for (const e of enr) {
      const it = byStatus.get(e.status_id) ?? { key: String(e.status_id), label: lt('enrollment_statuses', e.enrollment_status), value: 0 };
      it.value += 1; byStatus.set(e.status_id, it);
    }
    const roundStatus = new Map<number, BarItem>();
    for (const r of rounds) {
      const it = roundStatus.get(r.round_status_id) ?? { key: String(r.round_status_id), label: lt('round_statuses', r.round_status), value: 0 };
      it.value += 1; roundStatus.set(r.round_status_id, it);
    }

    // applications per month (by the date people applied), same slicers except the round year
    const appl = data.enr.filter((e) => {
      const r = roundById.get(e.round_id);
      return r && r.is_active && (!segment || r.segment_name === segment) && (!type || r.content_type === type) && (!course || String(r.content_id) === course);
    });
    let labels: string[]; let values: number[];
    if (year) {
      labels = Array.from({ length: 12 }, (_, i) => monthShort(i + 1, lang));
      values = Array(12).fill(0);
      for (const e of appl) if (yearOf(e.applied_at) === Number(year)) values[Number(e.applied_at.slice(5, 7)) - 1] += 1;
    } else {
      const ys = [...new Set(appl.map((e) => yearOf(e.applied_at)!))].sort();
      labels = ys.map(String); values = ys.map((y) => appl.filter((e) => yearOf(e.applied_at) === y).length);
    }

    return { rounds, enrolled: active.length, grad, canc, total: enr.length, seats, taken, byCourse, bySegment,
             byStatus: [...byStatus.values()], roundStatus: [...roundStatus.values()], labels, values,
             courses: new Set(rounds.map((r) => r.content_id)).size };
  }, [data, period.from, period.to, segment, type, course, lang, lt]);

  const opts = (k: (r: RoundRow) => [string, string]) => {
    const m = new Map<string, string>(); for (const r of data?.rounds ?? []) { const [a, b] = k(r); m.set(a, b); }
    return [...m.entries()].sort((a, b) => a[1].localeCompare(b[1]));
  };
  const years: [string, string][] = [...new Set([new Date().getFullYear(), ...(data?.rounds ?? []).map((r) => yearOf(r.start_date)).filter((y): y is number => y != null)])]
    .sort((a, b) => b - a).map((y): [string, string] => [String(y), String(y)]);
  const pct = (a: number, b: number) => (b > 0 ? `${Math.round((a / b) * 100)}%` : '—');
  const anyFilter = Boolean(segment || type || course);
  const toggle = (cur: string, set: (v: string) => void) => (k: string) => set(cur === k ? '' : k);

  return (
    <>
      <header className="bi-head">
        <div>
          <h1 className="bi-head__title">{t(isCombinedViewer(me) ? 'navService' : 'dashPageCourses')}</h1>
          <p className="bi-head__sub">{t('dashCoursesPageHint')}</p>
        </div>
        <div className="bi-slicers">
        <YmdSlicers period={period} years={years.map(([y]) => Number(y))} set={setPeriod} />
        <Slicer label={t('segment')} value={segment} onChange={setSegment} options={opts((r) => [r.segment_name, lt('segment_types', r.segment_name)])} allText={t('allSegments')} />
        <Slicer label={t('contentType')} value={type} onChange={setType} options={opts((r) => [r.content_type, lt('content_types', r.content_type)])} allText={t('allTypes')} />
        <Slicer label={t('course')} value={course} onChange={setCourse} options={opts((r) => [String(r.content_id), r.content_name])} allText={t('dashAllCourses')} />
        {anyFilter && <button type="button" className="bi-reset" onClick={() => { setSegment(''); setType(''); setCourse(''); }}>{t('dashClearFilters')}</button>}
      </div>
      </header>

      {error && <Notice kind="error">{error}</Notice>}
      {error ? null : !v || loading ? <Spinner /> : (
        <>
          {/* 1. the headline: the three figures the page is about */}
          <div className="bi-kpis bi-kpis--lead">
            <Kpi label={t('dashCoursesKpi')} value={f.number(v.courses)} accent={C.one} />
            <Kpi label={t('statRounds')} value={f.number(v.rounds.length)} accent={C.one} />
            <Kpi label={t('statEnrolled')} value={f.number(v.enrolled)} sub={v.rounds.length ? t('dashPerRound', { n: (v.enrolled / v.rounds.length).toFixed(1) }) : undefined} accent={C.one} />
            <Kpi label={t('dashNewPeople')} value={data?.newPeople == null ? '—' : f.number(data.newPeople)}
                 sub={t('dashNewPeopleSub')} accent={C.one} />
          </div>
          <div className="bi-kpis bi-kpis--secondary">
            <Kpi label={t('statGraduated')} value={f.number(v.grad)} sub={t('dashRateOf', { p: pct(v.grad, v.enrolled) })} accent={C.one} />
            <Kpi label={t('statCancelled')} value={f.number(v.canc)} sub={t('dashRateOf', { p: pct(v.canc, v.total) })} accent={C.one} />
            <Kpi label={t('dashFillRate')} value={pct(v.taken, v.seats)} sub={v.seats ? t('dashSeats', { n: v.taken, max: v.seats }) : t('dashNoCapacity')} accent={C.one} />
          </div>

          {/* 2. the main movement, then the breakdown, then the rounds list: one block each */}
          <Group title={t('dashGroupActivity')}>
          <div className="bi-grid">
            <Visual title={year ? t('dashApplPerMonth', { y: year }) : t('dashApplPerYear')} sub={t('dashApplHint')} span={8}>
              <ColumnChart labels={v.labels} series={[{ name: t('dashApplications'), color: C.one, values: v.values }]} format={(x) => f.number(x)} emptyText={t('dashNoData')} />
            </Visual>
            <Visual title={t('dashByCourse')} sub={t('dashClickToFilter')} span={4}>
              <BarList items={v.byCourse} color={C.one} format={(x) => f.number(x)} selected={course} onPick={toggle(course, setCourse)} emptyText={t('dashNoData')} />
            </Visual>
          </div>
          </Group>

          <Group title={t('dashGroupBreakdown')}>
          <div className="bi-grid">
            <Visual title={t('dashBySegment')} sub={t('dashClickToFilter')} span={6}>
              <BarList items={v.bySegment} color={C.one} format={(x) => f.number(x)} selected={segment} onPick={toggle(segment, setSegment)} emptyText={t('dashNoData')} />
            </Visual>
            <Visual title={t('dashEnrollmentStatus')} span={6}>
              <BarList items={v.byStatus} color={C.one} format={(x) => f.number(x)} emptyText={t('dashNoData')} />
            </Visual>
          </div>
          </Group>

          <Group title={t('dashGroupRounds')}>
          <div className="bi-grid">
            <Visual title={t('dashRoundsTable')} span={12}>
              {v.rounds.length === 0 ? <p className="bi-empty">{t('dashNoData')}</p> : (
                <div className="bi-scroll">
                  <table className="bi-table">
                    <thead><tr><th>{t('course')}</th><th>{t('dashRound')}</th><th>{t('dashStart')}</th><th className="hide-sm">{t('leader')}</th>
                      <th className="num">{t('statEnrolled')}</th><th className="num">{t('statGraduated')}</th><th className="num">{t('dashFillRate')}</th><th>{t('status')}</th></tr></thead>
                    <tbody>
                      {[...v.rounds].sort((a, b) => (b.start_date ?? '').localeCompare(a.start_date ?? '')).map((r) => {
                        const tk = r.confirmed_count + r.attending_count + r.graduated_count;
                        return (
                          <tr key={r.round_id}>
                            <td><Link to={`/service/rounds/${r.round_id}`}>{r.content_name}</Link></td>
                            <td>{r.round_number}</td>
                            <td>{f.date(r.start_date)}</td>
                            <td className="hide-sm">{r.leader_name ?? '—'}</td>
                            <td className="num">{r.applied_count + tk}</td>
                            <td className="num">{r.graduated_count}</td>
                            <td className="num">{r.max_capacity ? pct(tk, r.max_capacity) : '—'}</td>
                            <td>{lt('round_statuses', r.round_status)}</td>
                          </tr>
                        );
                      })}
                    </tbody>
                  </table>
                </div>
              )}
            </Visual>
          </div>
          </Group>
        </>
      )}
    </>
  );
}

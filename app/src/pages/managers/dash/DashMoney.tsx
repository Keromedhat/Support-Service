import { useMemo, useState } from 'react';
import { useFormat, useLoad, useListText } from '../../../lib/data';
import { useI18n } from '../../../lib/i18n';
import { Notice, Spinner } from '../../../components/ui';
import type { EnrollmentRow } from '../../service/common';
import { BarList, C, ColumnChart, fetchAll, Kpi, Slicer, Visual, type BarItem } from './charts';
import { monthShort } from './DashFrame';

type Entry = { ledger_entry_id: number; entry_date: string; entry_year: number; entry_month: number; department_id: number; department: string;
  cash_flow_type_id: number; amount: number; level1_name: string; level2_name: string; level3_name: string; payment_method: string;
  enrollment_id: number | null; counselling_session_id: number | null; content_name: string | null };

/** Page 2: money. Every receipt that is not voided, by the receipt's date. */
export function DashMoney() {
  const { t, lang } = useI18n();
  const f = useFormat();
  const lt = useListText();
  const [year, setYear] = useState(String(new Date().getFullYear()));
  const [dept, setDept] = useState('');
  const [method, setMethod] = useState('');
  const [item, setItem] = useState('');

  const { data, loading, error } = useLoad(async () => {
    const [entries, owing] = await Promise.all([
      fetchAll<Entry>('receipts', (q) => q.eq('is_voided', false)),
      fetchAll<EnrollmentRow>('enrollment_balances', (q) => q.neq('status_id', 5).gt('balance_due', 0)),
    ]);
    return { entries, owing };
  }, []);

  const v = useMemo(() => {
    if (!data) return null;
    const base = data.entries.filter((e) => (!dept || String(e.department_id) === dept) && (!method || e.payment_method === method));
    const rows = base.filter((e) => (!year || e.entry_year === Number(year)) && (!item || e.level3_name === item));
    const sum = (list: Entry[], flow: number) => list.filter((e) => e.cash_flow_type_id === flow).reduce((a, e) => a + Number(e.amount), 0);
    const cashIn = sum(rows, 1), cashOut = sum(rows, 2);
    const course = rows.filter((e) => e.enrollment_id != null);
    const courseNet = sum(course, 1) - sum(course, 2);
    const refunds = sum(course, 2);

    const group = (list: Entry[], key: (e: Entry) => [string, string], signed = false): BarItem[] => {
      const m = new Map<string, BarItem>();
      for (const e of list) {
        const [k, l] = key(e);
        const it = m.get(k) ?? { key: k, label: l, value: 0 };
        it.value += signed && e.cash_flow_type_id === 2 ? -Number(e.amount) : Number(e.amount);
        m.set(k, it);
      }
      return [...m.values()];
    };
    const ins = rows.filter((e) => e.cash_flow_type_id === 1);
    const outs = rows.filter((e) => e.cash_flow_type_id === 2);

    // per month of the year (or per year when "all years"); the item slicer applies, the year is the axis
    const axis = base.filter((e) => !item || e.level3_name === item);
    let labels: string[], inV: number[], outV: number[];
    if (year) {
      labels = Array.from({ length: 12 }, (_, i) => monthShort(i + 1, lang));
      inV = Array(12).fill(0); outV = Array(12).fill(0);
      for (const e of axis) if (e.entry_year === Number(year)) (e.cash_flow_type_id === 1 ? inV : outV)[e.entry_month - 1] += Number(e.amount);
    } else {
      const ys = [...new Set(axis.map((e) => e.entry_year))].sort();
      labels = ys.map(String);
      inV = ys.map((y) => sum(axis.filter((e) => e.entry_year === y), 1));
      outV = ys.map((y) => sum(axis.filter((e) => e.entry_year === y), 2));
    }

    const owed = data.owing.reduce((a, e) => a + Number(e.balance_due), 0);
    return {
      cashIn, cashOut, courseNet, refunds, count: rows.length, owed, owedPeople: data.owing.length, labels, inV, outV,
      inByItem: group(ins, (e) => [e.level3_name, e.level3_name]),
      outByItem: group(outs, (e) => [e.level3_name, e.level3_name]),
      byMethod: group(ins, (e) => [e.payment_method, lt('payment_methods', e.payment_method)]),
      byDept: group(rows, (e) => [String(e.department_id), lt('departments', e.department)], true),
      byCourse: group(course, (e) => [e.content_name ?? '—', e.content_name ?? '—'], true),
    };
  }, [data, year, dept, method, item, lang, lt]);

  const years = [...new Set([new Date().getFullYear(), ...(data?.entries ?? []).map((e) => e.entry_year)])].sort((a, b) => b - a)
    .map((y): [string, string] => [String(y), String(y)]);
  const depts = [...new Map((data?.entries ?? []).map((e) => [String(e.department_id), lt('departments', e.department)])).entries()];
  const methods = [...new Map((data?.entries ?? []).map((e) => [e.payment_method, lt('payment_methods', e.payment_method)])).entries()];
  const toggle = (cur: string, set: (v: string) => void) => (k: string) => set(cur === k ? '' : k);
  const money = (x: number) => f.money(x);

  return (
    <>
      <header className="bi-head">
        <div>
          <h1 className="bi-head__title">{t('dashPageMoney')}</h1>
          <p className="bi-head__sub">{t('dashMoneyPageHint')}</p>
        </div>
        <div className="bi-slicers">
        <Slicer label={t('dashYear')} value={year} onChange={setYear} options={years} allText={t('dashAllYears')} />
        <Slicer label={t('department')} value={dept} onChange={setDept} options={depts} allText={t('allDepartments')} />
        <Slicer label={t('paymentMethod')} value={method} onChange={setMethod} options={methods} allText={t('allMethods')} />
        {item && <span className="bi-chip">{item}<button type="button" onClick={() => setItem('')} aria-label={t('dashClearFilters')}>×</button></span>}
        {(dept || method || item) && <button type="button" className="bi-reset" onClick={() => { setDept(''); setMethod(''); setItem(''); }}>{t('dashClearFilters')}</button>}
      </div>
      </header>

      {error && <Notice kind="error">{error}</Notice>}
      {error ? null : !v || loading ? <Spinner /> : (
        <>
          <div className="bi-kpis">
            <Kpi label={t('moneyInTotal')} value={money(v.cashIn)} accent={C.in} />
            <Kpi label={t('moneyOutTotal')} value={money(v.cashOut)} accent={C.out} />
            <Kpi label={t('netOfPeriod')} value={money(v.cashIn - v.cashOut)} accent={C.one} />
            <Kpi label={t('dashCourseMoney')} value={money(v.courseNet)} sub={t('dashRefundsN', { v: money(v.refunds) })} accent={C.one} />
            <Kpi label={t('receiptsCount')} value={f.number(v.count)} accent={C.one} />
            <Kpi label={t('statRemaining')} value={money(v.owed)} sub={t('dashOwedToday', { n: v.owedPeople })} accent={C.one} />
          </div>

          <div className="bi-grid">
            <Visual title={year ? t('dashInOutPerMonth', { y: year }) : t('dashInOutPerYear')} span={8}>
              <ColumnChart labels={v.labels} format={money} emptyText={t('dashNoData')}
                series={[{ name: t('moneyInTotal'), color: C.in, values: v.inV }, { name: t('moneyOutTotal'), color: C.out, values: v.outV }]} />
            </Visual>
            <Visual title={t('dashInByItem')} sub={t('dashClickToFilter')} span={4}>
              <BarList items={v.inByItem} color={C.in} format={money} selected={item} onPick={toggle(item, setItem)} emptyText={t('dashNoData')} />
            </Visual>
            <Visual title={t('dashOutByItem')} sub={t('dashClickToFilter')} span={3}>
              <BarList items={v.outByItem} color={C.out} format={money} selected={item} onPick={toggle(item, setItem)} emptyText={t('dashNoData')} />
            </Visual>
            <Visual title={t('dashCourseMoneyByCourse')} sub={t('dashAfterRefunds')} span={3}>
              <BarList items={v.byCourse} color={C.one} format={money} emptyText={t('dashNoData')} />
            </Visual>
            <Visual title={t('dashInByMethod')} sub={t('dashClickToFilter')} span={3}>
              <BarList items={v.byMethod} color={C.in} format={money} selected={method} onPick={toggle(method, setMethod)} emptyText={t('dashNoData')} />
            </Visual>
            <Visual title={t('dashNetByDept')} sub={t('dashClickToFilter')} span={3}>
              <BarList items={v.byDept} color={C.one} format={money} selected={dept} onPick={toggle(dept, setDept)} emptyText={t('dashNoData')} />
            </Visual>
          </div>
        </>
      )}
    </>
  );
}

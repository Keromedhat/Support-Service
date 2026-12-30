import { useEffect, useMemo, useState } from 'react';
import { Link } from 'react-router-dom';
import { supabase } from '../../../lib/supabase';
import { useFormat } from '../../../lib/data';
import { countNewBeneficiaries, countNewCoursePeople } from '../../../lib/newcomers';
import { Notice, Spinner } from '../../../components/ui';
import { useI18n } from '../../../lib/i18n';
import { isCombinedViewer, useAuth } from '../../../lib/auth';
import { C, ColumnChart, Group, Kpi, Visual } from './charts';
import { monthShort } from './DashFrame';
import { useYmd, YmdSlicers } from './Ymd';

type Money = {
  service_income?: number; service_expense?: number;
  counselling_income?: number; counselling_expense?: number;
  shared_expense?: number;
  counselling_outstanding?: number; courses_outstanding?: number;
};
type Report = { ok: boolean; msg?: string; money?: Money; counselling?: { attended?: number; active_counsellors?: number } };
type Month = {
  month: string; service_income: number; service_expense: number;
  counselling_income: number; counselling_expense: number; shared_expense: number; sessions_attended: number;
};

const n = (v: unknown) => Number(v ?? 0) || 0;

/**
 * The combined report (Overview Dashboard): the two lines in one set of numbers.
 *   1. four revenue cards, each the two lines together, with the two parts under it
 *   2. the expenses, the sessions that took place and the counsellors
 *   3. four charts over the months: revenue and expenses together, then each line alone, then the sessions
 * Everything comes from the database (api.combined_report + api.combined_monthly).
 */
export function CombinedReport() {
  const { lang, t } = useI18n();
  const { me } = useAuth();
  const f = useFormat();
  const ar = lang === 'ar';
  const [period, setPeriod] = useYmd(true);
  const from = period.from;
  const to = period.to;
  const [r, setR] = useState<Report | null>(null);
  const [months, setMonths] = useState<Month[]>([]);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [pendingApplications, setPendingApplications] = useState(0);
  const [newPeople, setNewPeople] = useState<{ courses: number | null; counselling: number | null } | null>(null);

  useEffect(() => { void load(); /* eslint-disable-next-line react-hooks/exhaustive-deps */ }, [from, to]);

  const load = async () => {
    setBusy(true);
    const [report, monthly, courseApplications, counsellingApplications, cnsNew, coursesNew] = await Promise.all([
      supabase.rpc('combined_report', { p_from: from, p_to: to }),
      supabase.rpc('combined_monthly', { p_from: from, p_to: to }),
      supabase.from('public_course_submissions').select('submission_id', { count: 'exact', head: true }).eq('processing_status', 'Pending'),
      supabase.from('counselling_submissions').select('submission_id', { count: 'exact', head: true }).eq('processing_status', 'Pending'),
      countNewBeneficiaries(),
      countNewCoursePeople(),
    ]);
    setBusy(false);
    // each line counts its own new people; the card shows both together and the split underneath
    setNewPeople({ counselling: cnsNew.count, courses: coursesNew.count });
    const rep = report.error ? { ok: false, msg: report.error.message } : (report.data as Report);
    setR(rep);
    setError(report.error?.message ?? monthly.error?.message ?? courseApplications.error?.message ?? counsellingApplications.error?.message ?? '');
    setPendingApplications((courseApplications.count ?? 0) + (counsellingApplications.count ?? 0));
    const m = monthly.data as { ok?: boolean; months?: Month[] } | null;
    setMonths(m?.ok === false ? [] : (m?.months ?? []));
  };

  const money = r?.money ?? {};
  const revService = n(money.service_income);
  const revCns = n(money.counselling_income);
  const expService = n(money.service_expense);
  const expCns = n(money.counselling_expense);
  const expShared = n(money.shared_expense);
  const outService = n(money.courses_outstanding);
  const outCns = n(money.counselling_outstanding);
  const newCourses = newPeople?.courses ?? null;
  const newCns = newPeople?.counselling ?? null;
  const newPeopleTotal = newCourses == null || newCns == null ? null : newCourses + newCns;
  const sessions = n(r?.counselling?.attended);
  const counsellors = n(r?.counselling?.active_counsellors);

  const labels = useMemo(() => months.map((m) => monthShort(Number(m.month.slice(5, 7)), lang)), [months, lang]);
  const series = useMemo(() => ({
    income: months.map((m) => n(m.service_income) + n(m.counselling_income)),
    expense: months.map((m) => n(m.service_expense) + n(m.counselling_expense) + n(m.shared_expense)),
    serviceIn: months.map((m) => n(m.service_income)),
    serviceOut: months.map((m) => n(m.service_expense)),
    cnsIn: months.map((m) => n(m.counselling_income)),
    cnsOut: months.map((m) => n(m.counselling_expense)),
    sessions: months.map((m) => n(m.sessions_attended)),
  }), [months]);

  const L = {
    revenue: ar ? 'الإيرادات' : 'Revenue',
    expenses: ar ? 'المصروفات' : 'Expenses',
    service: ar ? 'المساندة' : 'Support service',
    counselling: ar ? 'المشورة' : 'Counselling',
    shared: ar ? 'مشتركة' : 'Shared',
    totalRevenue: ar ? 'إجمالي الإيرادات (المساندة + المشورة)' : 'Total revenue (both)',
    serviceRevenue: ar ? 'إيرادات المساندة (الكورسات)' : 'Support service revenue (courses)',
    counsellingRevenue: ar ? 'إيرادات المشورة (الجلسات)' : 'Counselling revenue (sessions)',
    outstanding: ar ? 'المتأخرات (المساندة + المشورة)' : 'Outstanding (both)',
    totalExpenses: ar ? 'إجمالي المصروفات' : 'Total expenses',
    serviceExpenses: ar ? 'مصروفات المساندة' : 'Support service expenses',
    counsellingExpenses: ar ? 'مصروفات المشورة' : 'Counselling expenses',
    sessionsCount: ar ? 'عدد الجلسات اللي اتاخدت' : 'Sessions taken',
    counsellorsCount: ar ? 'عدد المشيرين' : 'Counsellors',
    newPeople: ar ? 'الجدد' : 'New people',
    newPeopleSub: ar ? 'من 1/1/2027' : 'since 1/1/2027',
    chartBoth: ar ? 'الإيرادات والمصروفات شهريًا (المساندة + المشورة)' : 'Revenue and expenses per month (both)',
    chartService: ar ? 'المساندة شهريًا' : 'Support service per month',
    chartCounselling: ar ? 'المشورة شهريًا' : 'Counselling per month',
    chartSessions: ar ? 'عدد الجلسات شهريًا' : 'Sessions per month',
    noData: t('dashNoData'),
  };

  const pair = (a: string, b: string) => `${L.service} ${a} · ${L.counselling} ${b}`;
  // the newcomers card: both lines together, with each line's own figure underneath
  const newPeopleSub = `${L.newPeopleSub} · ${pair(newCourses == null ? '—' : f.number(newCourses),
                                                 newCns == null ? '—' : f.number(newCns))}`;

  return (
    <>
      <header className="bi-head">
        <div>
          <h1 className="bi-head__title">{isCombinedViewer(me) ? t('navCombined') : (ar ? 'التقرير المجمّع' : 'Combined report')}</h1>
          <p className="bi-head__sub">{ar ? 'المساندة والمشورة في مجموعة أرقام واحدة، من خزانة واحدة وجدول ناس واحد.'
                                            : 'Support service and counselling in one set of numbers, from one cash book and one people table.'}</p>
        </div>
        <div className="row" style={{ gap: 8, flexWrap: 'wrap' }}>
          {me?.is_manager && <Link className="btn btn--ghost btn--small" to="/managers/applications">{ar ? 'طلبات جديدة' : 'New applications'} · {f.number(pendingApplications)}</Link>}
          <YmdSlicers period={period} set={setPeriod} />
        </div>
      </header>

      {error && <Notice kind="error">{error}</Notice>}
      {busy && !r ? <Spinner /> : (
        <>
          {/* 1. the four revenue cards: each one the two lines together */}
          <Group title={L.revenue}>
            <div className="bi-kpis bi-kpis--lead">
              <Kpi label={L.totalRevenue} value={f.money(revService + revCns)} sub={pair(f.money(revService), f.money(revCns))} />
              <Kpi label={L.serviceRevenue} value={f.money(revService)} sub={`${L.service} · ${ar ? 'كورسات' : 'courses'}`} />
              <Kpi label={L.counsellingRevenue} value={f.money(revCns)} sub={`${L.counselling} · ${ar ? 'جلسات' : 'sessions'}`} />
              <Kpi label={L.outstanding} value={f.money(outService + outCns)} sub={pair(f.money(outService), f.money(outCns))} />
            </div>
          </Group>

          {/* 2. the expenses, the sessions and the counsellors */}
          <Group title={ar ? 'المصروفات والجلسات' : 'Expenses and sessions'}>
            <div className="bi-kpis bi-kpis--secondary">
              <Kpi label={L.totalExpenses} value={f.money(expService + expCns + expShared)}
                   sub={`${L.service} ${f.money(expService)} · ${L.counselling} ${f.money(expCns)} · ${L.shared} ${f.money(expShared)}`} />
              <Kpi label={L.serviceExpenses} value={f.money(expService)} />
              <Kpi label={L.counsellingExpenses} value={f.money(expCns)} />
              <Kpi label={L.sessionsCount} value={f.number(sessions)} />
              <Kpi label={L.counsellorsCount} value={f.number(counsellors)} />
              <Kpi label={L.newPeople} value={newPeopleTotal == null ? '—' : f.number(newPeopleTotal)} sub={newPeopleSub} />
            </div>
          </Group>

          {/* 3. the four charts over the months */}
          <Group title={ar ? 'الشارتات' : 'Charts'}>
            <div className="bi-grid">
              <Visual title={L.chartBoth} span={6}>
                <ColumnChart labels={labels}
                             series={[{ name: L.revenue, color: C.in, values: series.income },
                                      { name: L.expenses, color: C.out, values: series.expense }]}
                             format={(v) => f.money(v)} emptyText={L.noData} />
              </Visual>
              <Visual title={L.chartService} span={6}>
                <ColumnChart labels={labels}
                             series={[{ name: L.revenue, color: C.in, values: series.serviceIn },
                                      { name: L.expenses, color: C.out, values: series.serviceOut }]}
                             format={(v) => f.money(v)} emptyText={L.noData} />
              </Visual>
              <Visual title={L.chartCounselling} span={6}>
                <ColumnChart labels={labels}
                             series={[{ name: L.revenue, color: C.in, values: series.cnsIn },
                                      { name: L.expenses, color: C.out, values: series.cnsOut }]}
                             format={(v) => f.money(v)} emptyText={L.noData} />
              </Visual>
              <Visual title={L.chartSessions} span={6}>
                <ColumnChart labels={labels}
                             series={[{ name: L.sessionsCount, color: C.one, values: series.sessions }]}
                             format={(v) => f.number(v)} emptyText={L.noData} />
              </Visual>
            </div>
          </Group>
        </>
      )}
    </>
  );
}

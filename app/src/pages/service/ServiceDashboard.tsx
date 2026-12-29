import { useMemo, useState } from 'react';
import { Link } from 'react-router-dom';
import { useFormat, useLoad, useListText } from '../../lib/data';
import { supabase } from '../../lib/supabase';
import { useI18n } from '../../lib/i18n';
import { useAuth } from '../../lib/auth';
import { Empty, Notice, Spinner, Stat } from '../../components/ui';
import { Icon, icons } from '../../components/Layout';
import { CourseForm, type ContentRow } from '../managers/CourseForm';
import { ServiceTabs, type EnrollmentRow } from './common';
import { useYmd, YmdSlicers, inPeriod } from '../managers/dash/Ymd';

type Cash = { entry_date: string; cash_flow_type_id: number; amount: number };
type Person = { person_id: number; full_name: string; person_code: string; created_at: string };

/**
 * The Support Service home: the old combined home, on the merged system.
 *   1. money in / money out for the period, with the figures under them
 *   2. the courses, with "+ new course" at the start of the row
 *   3. the people, newest first
 *   4. who is late with money and who is not
 * Everything is read from the same views the other Service screens read.
 */
export function ServiceDashboard() {
  const { t } = useI18n();
  const f = useFormat();
  const lt = useListText();
  const { me } = useAuth();
  const [period, set] = useYmd(true);
  const [adding, setAdding] = useState(false);

  const { data, loading, error, reload } = useLoad(async () => {
    const [enr, cash, courses, people, applications] = await Promise.all([
      supabase.from('enrollment_balances').select('*').limit(5000),
      supabase.from('cash_book_service').select('entry_date, cash_flow_type_id, amount').limit(5000),
      supabase.from('content_list').select('*').eq('is_active', true).order('content_name'),
      supabase.from('person_directory').select('person_id, full_name, person_code, created_at').eq('is_active', true)
        .order('created_at', { ascending: false }).limit(12),
      supabase.from('public_course_submissions').select('submission_id', { count: 'exact', head: true }).eq('processing_status', 'Pending'),
    ]);
    if (enr.error) throw enr.error;
    if (applications.error) throw applications.error;
    return {
      enr: (enr.data ?? []) as unknown as EnrollmentRow[],
      cash: (cash.data ?? []) as unknown as Cash[],
      courses: (courses.data ?? []) as unknown as ContentRow[],
      people: (people.data ?? []) as unknown as Person[],
      pendingApplications: applications.count ?? 0,
    };
  }, []);

  const v = useMemo(() => {
    if (!data) return null;
    const cash = data.cash.filter((c) => inPeriod(period, c.entry_date));
    const inSum = cash.filter((c) => c.cash_flow_type_id === 1).reduce((a, c) => a + Number(c.amount), 0);
    const outSum = cash.filter((c) => c.cash_flow_type_id === 2).reduce((a, c) => a + Number(c.amount), 0);
    const enr = data.enr.filter((e) => inPeriod(period, e.applied_at));
    const active = enr.filter((e) => e.status_id !== 5);
    const late = active.filter((e) => Number(e.balance_due ?? 0) > 0);
    const due = late.reduce((a, e) => a + Number(e.balance_due ?? 0), 0);
    return { inSum, outSum, net: inSum - outSum, requests: enr.length, active: active.length, late, due };
  }, [data, period.from, period.to]);

  return (
    <>
      <ServiceTabs />
      <header className="page__head page__head--row page__head--line">
        <div>
          <h1 className="h1">{t('dashServiceTitle')}</h1>
          <p className="muted">{t('dashServiceHint')}</p>
        </div>
        <div className="row" style={{ gap: 10, flexWrap: 'wrap' }}>
          <Link className="btn btn--ghost btn--small" to="/service/applications">{t('navApplicationsService')} · {f.number(data?.pendingApplications ?? 0)}</Link>
          <YmdSlicers period={period} set={set} />
        </div>
      </header>

      {error && <Notice kind="error">{error}</Notice>}
      {!v || loading ? <Spinner /> : (
        <>
          {/* 1. the money block: the three figures the page is about, then the quieter ones */}
          <div className="stats stats--lead">
            <Stat label={t('dashCashIn')} value={f.money(v.inSum)} />
            <Stat label={t('dashCashOut')} value={f.money(v.outSum)} />
            <Stat label={t('dashNet')} value={f.money(v.net)} />
          </div>
          <div className="stats stats--secondary">
            <Stat label={t('dashNewRequests')} value={f.number(v.requests)} />
            <Stat label={t('dashActiveBookings')} value={f.number(v.active)} />
            <Stat label={t('dashDueTotal')} value={f.money(v.due)} />
          </div>

          {/* 2. the courses, with the add button first */}
          <section className="card pad dash-sec">
            <div className="row" style={{ justifyContent: 'space-between', marginBottom: '.8rem' }}>
              <h2 className="h2" style={{ margin: 0 }}>{t('coursesTitle')}</h2>
              {me?.can_manage_courses && (
                <button className="btn btn--primary btn--small" onClick={() => setAdding(true)}>+ {t('newCourse')}</button>
              )}
            </div>
            {(data?.courses ?? []).length === 0 ? <Empty>{t('noRoundsYet')}</Empty> : (
              <div className="ccards">
                {(data?.courses ?? []).map((c) => (
                  <Link key={c.content_id} to="/service/courses" className="ccard">
                    <span className="ccard__icon"><Icon d={icons.courses} size={18} /></span>
                    <span className="ccard__name">{c.content_name}</span>
                    <span className="rcard__arrow" aria-hidden="true"><span className="flip">→</span></span>
                  </Link>
                ))}
              </div>
            )}
          </section>

          {/* 3. the people */}
          <section className="card pad mt dash-sec">
            <div className="row" style={{ justifyContent: 'space-between', marginBottom: '.8rem' }}>
              <h2 className="h2" style={{ margin: 0 }}>{t('people')}</h2>
              <Link className="btn btn--ghost btn--small" to="/service/people">{t('open')}</Link>
            </div>
            {(data?.people ?? []).length === 0 ? <Empty>{t('noPeopleYet')}</Empty> : (
              <div className="chip-row">
                {(data?.people ?? []).map((p) => (
                  <Link key={p.person_id} to={`/service/people/${p.person_id}`} className="chip chip--link">{p.full_name}</Link>
                ))}
              </div>
            )}
          </section>

          {/* 4. late with money, and not late */}
          <section className="card pad mt dash-sec">
            <h2 className="h2" style={{ marginTop: 0 }}>{t('dashLateTitle')}</h2>
            <div className="row" style={{ gap: '2rem', alignItems: 'flex-start' }}>
              <div>
                <div className="muted small">{t('dashLateN', { n: v.late.length })}</div>
                {v.late.slice(0, 6).map((e) => (
                  <div key={e.enrollment_id} className="row" style={{ justifyContent: 'space-between', gap: '1rem' }}>
                    <Link to={`/service/people/${e.person_id}`}>{e.full_name}</Link>
                    <strong>{f.money(Number(e.balance_due ?? 0))}</strong>
                  </div>
                ))}
                {v.late.length === 0 && <p className="muted small">{t('dashNoData')}</p>}
              </div>
              <div>
                <div className="muted small">{t('dashNotLateN', { n: v.active - v.late.length })}</div>
                <p className="muted small">{t('dashNotLateHint')}</p>
              </div>
            </div>
          </section>
        </>
      )}

      {adding && (
        <CourseForm onClose={() => setAdding(false)} onSaved={async () => { setAdding(false); await reload(); }} />
      )}
    </>
  );
}

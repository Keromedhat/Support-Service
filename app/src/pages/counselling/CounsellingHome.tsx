import { supabase } from '../../lib/supabase';
import { todayISO, useLoad } from '../../lib/data';
import { Chip, Empty, Spinner } from '../../components/ui';
import { Link } from 'react-router-dom';
import { CounsellingTabs, STATUS, useL, type CnsSession } from './common';

/** The centre's home: today and the coming week, plus the month's money. */
export function CounsellingHome() {
  const { L, f, ar } = useL();
  // the month so far: from the first of the month to today (never "-31": February has no 31st)
  const todayStr = todayISO();
  const monthStart = `${todayStr.slice(0, 7)}-01`;

  const { data, loading, error } = useLoad(async () => {
    const [today, money, beneficiaries, waiting, violations] = await Promise.all([
      supabase.from('cns_sessions').select('*').gte('session_date', monthStart).lte('session_date', todayStr).order('starts_at').limit(1000),
      supabase.from('cns_money').select('*').gte('entry_date', monthStart).lte('entry_date', todayStr),
      supabase.from('cns_beneficiaries').select('beneficiary_id', { count: 'exact', head: true }).eq('is_active', true),
      supabase.from('cns_waiting').select('waiting_id', { count: 'exact', head: true }).eq('status', 'waiting'),
      supabase.from('cns_violations').select('violation_id', { count: 'exact', head: true }).eq('is_active', true),
    ]);
    const list = (today.data as CnsSession[]) ?? [];
    const moneyRows = (money.data as { cash_flow_type_id: number; amount: number; is_voided: boolean }[]) ?? [];
    const nowIso = new Date().toISOString();
    const upcoming = list.filter((s) => (s.status === 'held' || s.status === 'confirmed') && s.starts_at > nowIso);
    return {
      upcoming,
      attendedMonth: list.filter((s) => s.status === 'attended').length,
      noShowMonth: list.filter((s) => s.status === 'no_show').length,
      income: moneyRows.filter((m) => m.cash_flow_type_id === 1 && !m.is_voided).reduce((a, m) => a + Number(m.amount), 0),
      expense: moneyRows.filter((m) => m.cash_flow_type_id === 2 && !m.is_voided).reduce((a, m) => a + Number(m.amount), 0),
      beneficiaries: beneficiaries.count ?? 0,
      waiting: waiting.count ?? 0,
      banned: violations.count ?? 0,
      err: today.error?.message ?? '',
    };
  }, []);

  return (
    <>
      <CounsellingTabs />
      <header className="page__head">
        <h1 className="h1">{L('المركز', 'The centre')}</h1>
        <p className="muted">{L('نظرة سريعة: الجلسات الجاية، أرقام الشهر، والمستفيدين.', 'At a glance: the coming sessions, this month, and the people.')}</p>
      </header>
      {(error || data?.err) && <p className="notice notice--error">{error || data?.err}</p>}
      {loading && !data ? <Spinner /> : (
        <>
          <div className="stats">
            <div className="stat"><span className="stat__label">{L('مستفيدون', 'Beneficiaries')}</span><span className="stat__value">{f.number(data?.beneficiaries ?? 0)}</span></div>
            <div className="stat"><span className="stat__label">{L('جلسات قادمة', 'Upcoming')}</span><span className="stat__value">{f.number(data?.upcoming.length ?? 0)}</span></div>
            <div className="stat"><span className="stat__label">{L('حضر (الشهر)', 'Attended (month)')}</span><span className="stat__value">{f.number(data?.attendedMonth ?? 0)}</span></div>
            <div className="stat"><span className="stat__label">{L('لم يحضر', 'No-show')}</span><span className="stat__value">{f.number(data?.noShowMonth ?? 0)}</span></div>
            <div className="stat"><span className="stat__label">{L('داخل الشهر', 'Income')}</span><span className="stat__value">{f.money(data?.income ?? 0)}</span></div>
            <div className="stat"><span className="stat__label">{L('خارج الشهر', 'Expenses')}</span><span className="stat__value">{f.money(data?.expense ?? 0)}</span></div>
            <div className="stat"><span className="stat__label">{L('في الانتظار', 'Waiting')}</span><span className="stat__value">{f.number(data?.waiting ?? 0)}</span></div>
            <div className="stat"><span className="stat__label">{L('موقوفون بمخالفة', 'Banned')}</span><span className="stat__value">{f.number(data?.banned ?? 0)}</span></div>
          </div>

          <div className="card card--flush">
            <div className="card-bar"><b>{L('الجلسات القادمة', 'Coming sessions')}</b><Link className="btn btn--ghost btn--small" to="/counselling/sessions">{L('كل الجلسات', 'All sessions')}</Link></div>
            {(data?.upcoming.length ?? 0) === 0 ? <Empty>{L('لا توجد جلسات قادمة', 'No coming sessions')}</Empty> : (
              <table className="table">
                <thead><tr><th>{L('الوقت', 'When')}</th><th>{L('المستفيد', 'Beneficiary')}</th><th>{L('المشير', 'Counsellor')}</th><th>{L('الحالة', 'Status')}</th></tr></thead>
                <tbody>
                  {data!.upcoming.slice(0, 12).map((s) => {
                    const st = STATUS[s.status] ?? { ar: s.status, en: s.status, tone: 'grey' };
                    return (
                      <tr key={s.booking_id}>
                        <td><bdi className="mono">{f.dateTime(s.starts_at)}</bdi></td>
                        <td>{s.beneficiary_name}</td>
                        <td>{s.therapist_name}</td>
                        <td><Chip tone={st.tone as never}>{ar ? st.ar : st.en}</Chip></td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            )}
          </div>
        </>
      )}
    </>
  );
}

import { useState } from 'react';
import { Link, useParams } from 'react-router-dom';
import { supabase } from '../../lib/supabase';
import { useAuth } from '../../lib/auth';
import { RoundForm } from '../managers/RoundForm';
import { rows, useFormat, useListText, useLoad } from '../../lib/data';
import { useI18n } from '../../lib/i18n';
import { Avatar, Empty, Notice, SearchBox, Spinner, Stat } from '../../components/ui';
import { Icon, icons } from '../../components/Layout';
import { EnrollDrawer } from './EnrollDrawer';
import { EnrollmentPanel } from './EnrollmentPanel';
import { exportRound } from './roundExport';
import { closeEndedRounds, EnrollmentStatus, joinBlock, PaymentStatus, RoundStatus, ServiceTabs, type EnrollmentRow, type RoundRow } from './common';

type StatusFilter = 'active' | 'applied' | 'cancelled' | 'all';

export function RoundPage() {
  const { id } = useParams();
  const roundId = Number(id);
  const { t, lang } = useI18n();
  const { me } = useAuth();
  const f = useFormat();
  const lt = useListText();
  const [enrolling, setEnrolling] = useState(false);
  const [editingRound, setEditingRound] = useState(false);
  const [message, setMessage] = useState('');
  const [openEnrollment, setOpenEnrollment] = useState<number | null>(null);
  const [filter, setFilter] = useState<StatusFilter>('active');
  const [q, setQ] = useState('');
  const [exporting, setExporting] = useState(false);
  const [exportError, setExportError] = useState('');

  const { data, loading, error, reload } = useLoad(async () => {
    await closeEndedRounds();
    const [r, e] = await Promise.all([
      supabase.from('round_summary').select('*').eq('round_id', roundId).maybeSingle(),
      supabase.from('enrollment_balances').select('*').eq('round_id', roundId).order('full_name'),
    ]);
    return { round: rows<RoundRow | null>(r), enrollments: rows<EnrollmentRow[]>(e) };
  }, [roundId]);

  if (loading && !data) return <><ServiceTabs /><Spinner /></>;
  if (error) return <><ServiceTabs /><Notice kind="error">{error}</Notice></>;
  const r = data?.round;
  if (!r) return <><ServiceTabs /><div className="card empty"><p>{t('roundNotFound')}</p><Link className="btn btn--ghost" to="/service/courses">{t('coursesTitle')}</Link></div></>;

  const s = q.trim().toLowerCase();
  const list = data!.enrollments.filter((e) =>
    (filter === 'all' || (filter === 'active' && [2, 3, 4].includes(e.status_id)) || (filter === 'applied' && e.status_id === 1) || (filter === 'cancelled' && e.status_id === 5))
    && (!s || `${e.full_name} ${e.person_code}`.toLowerCase().includes(s)));
  const counts = {
    active: data!.enrollments.filter((e) => [2, 3, 4].includes(e.status_id)).length,
    applied: data!.enrollments.filter((e) => e.status_id === 1).length,
    cancelled: data!.enrollments.filter((e) => e.status_id === 5).length,
    all: data!.enrollments.length,
  };
  const full = r.seats_left != null && r.seats_left <= 0;
  // nobody can be added: planned, ended, completed / cancelled, or full
  const whyNot = joinBlock(r, t, f.date) ?? (full ? t('roundIsFull') : null);

  /** The list as shown (filter + search) -> an Excel file with contact data and the online form answers. */
  async function toExcel() {
    setExporting(true); setExportError('');
    try {
      await exportRound(r!, list, {
        n: '#', code: t('xlsClientId'), nameAr: t('xlsNameAr'), nameEn: t('xlsNameEn'), guardian: t('xlsGuardian'), mobile: t('xlsMobile'), email: t('xlsEmail'),
        birth: t('xlsBirth'), age: t('xlsAge'), gender: t('xlsGender'), status: t('status'), applied: t('xlsApplied'), confirmed: t('xlsConfirmed'),
        price: t('price'), paid: t('paid'), balance: t('balanceDue'), payment: t('payment'), male: t('xlsMale'), female: t('xlsFemale'),
        yes: t('yes'), no: t('no'), round: t('xlsRound'), byClient: t('cancelledByClient'), byService: t('cancelledByService'),
      }, lang === 'ar');
    } catch (e) {
      setExportError(e instanceof Error ? e.message : String(e));
    }
    setExporting(false);
  }

  return (
    <>
      <ServiceTabs />
      <header className="page__head page__head--row page__head--line rhead">
        <div>
          <Link to="/service/courses" className="back back--blue"><span className="flip">←</span> {t('coursesTitle')}</Link>
          <div className="row rhead__meta"><span className="muted small"><span className="mono">{r.content_code}</span> · {lt('segment_types', r.segment_name)} · {lt('content_types', r.content_type)}</span><RoundStatus id={r.round_status_id} name={r.round_status} /></div>
          <h1 className="h1 h1--big">{r.content_name}</h1>
          <p className="muted">{t('roundN', { n: r.round_number })} · {f.date(r.start_date)} → {f.date(r.end_date)}{r.leader_name ? ` · ${t('leader')}: ${r.leader_name}` : ''}</p>
        </div>
        <div className="rhead__actions">
          <div className="row">
            {me?.is_manager && <button className="btn btn--ghost btn--small" onClick={() => setEditingRound(true)}><Icon d={icons.edit} size={16} /> {t('editRound')}</button>}
            <button className="btn btn--primary btn--small" onClick={() => setEnrolling(true)} disabled={Boolean(whyNot)} title={whyNot ?? undefined}>
              <Icon d={icons.userPlus} size={16} /> {t('addToRound')}
            </button>
          </div>
          {whyNot && <span className="small text-red">{whyNot}</span>}
        </div>
      </header>
      {message && <Notice kind="success">{message}</Notice>}
      {exportError && <Notice kind="error">{exportError}</Notice>}

      <div className="stats stats--cards">
        <Stat label={t('price')} value={f.money(r.price)} />
        <div className="stat">
          <div className="stat__label">{t('seats')}</div>
          <div className="stat__row">
            <div className="stat__value">{r.max_capacity ? <span dir="ltr">{r.max_capacity - (r.seats_left ?? 0)} / {r.max_capacity}</span> : t('noSeatLimit')}</div>
            {full && <span className="tag">{t('homeFull')}</span>}
          </div>
        </div>
        <Stat label={t('collected')} value={f.money(r.total_collected - r.total_refunded)} tone="green" />
        <Stat label={t('outstanding')} value={f.money(r.outstanding_balance)} tone={r.outstanding_balance > 0 ? 'red' : undefined} />
      </div>

      <div className="card card--flush">
        <div className="card-bar">
          <div className="tabs-pill" role="radiogroup">
            {(['active', 'applied', 'cancelled', 'all'] as StatusFilter[]).map((x) => (
              <button key={x} type="button" role="radio" aria-checked={filter === x} className={filter === x ? 'is-on' : ''} onClick={() => setFilter(x)}>
                {t(x === 'active' ? 'fEnrolled' : x === 'applied' ? 'fRequests' : x === 'cancelled' ? 'fCancelled' : 'filterAll')} <span className="count">{counts[x]}</span>
              </button>
            ))}
          </div>
          <div className="row card-bar__end">
            <SearchBox value={q} onChange={setQ} placeholder={t('searchInRound')} />
            <button className="btn btn--ghost btn--small" onClick={toExcel} disabled={exporting || list.length === 0} title={t('xlsHint')}>
              <Icon d={icons.sheet} size={16} /> {exporting ? t('xlsBusy') : t('xlsExport')}
            </button>
          </div>
        </div>
        {list.length === 0 ? <Empty>{counts.all === 0 ? t('noOneEnrolled') : t('noMatches')}</Empty> : (
          <div className="table-wrap">
          <table className="table">
            <thead><tr><th>{t('name')}</th><th>{t('status')}</th><th className="hide-sm">{t('appliedAtCol')}</th><th className="hide-sm">{t('payment')}</th><th className="num">{t('paid')}</th><th className="num">{t('balanceDue')}</th></tr></thead>
            <tbody>
              {list.map((e) => (
                <tr key={e.enrollment_id} className="table__link" onClick={() => setOpenEnrollment(e.enrollment_id)}>
                  <td><span className="who"><Avatar name={e.full_name} /><span><strong>{e.full_name}</strong><span className="muted small mono who__sub">{e.person_code}</span></span></span></td>
                  <td><EnrollmentStatus id={e.status_id} name={e.enrollment_status} by={e.cancelled_by} /></td>
                  <td className="hide-sm small nowrap muted">{f.dateTime(e.applied_at)}</td>
                  <td className="hide-sm"><PaymentStatus name={e.payment_status} /></td>
                  <td className="num">{f.money(e.net_paid)}</td>
                  <td className={`num${e.balance_due > 0 ? ' text-red strong' : ' muted'}`}>{f.money(e.balance_due)}</td>
                </tr>
              ))}
            </tbody>
          </table>
          </div>
        )}
      </div>
      {r.notes && <p className="muted small">{t('notes')}: {r.notes}</p>}

      {editingRound && <RoundForm existing={r} courseName={r.content_name} onClose={() => setEditingRound(false)}
                                  onSaved={(msg) => { setEditingRound(false); setMessage(msg); reload(); }} />}
      {enrolling && <EnrollDrawer round={r} onClose={() => setEnrolling(false)} onDone={(eid) => { setEnrolling(false); reload(); setOpenEnrollment(eid); }} />}
      {openEnrollment != null && <EnrollmentPanel enrollmentId={openEnrollment} onClose={() => setOpenEnrollment(null)} onChanged={reload} />}
    </>
  );
}

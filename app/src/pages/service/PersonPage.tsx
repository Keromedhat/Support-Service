import { useState } from 'react';
import { Link, useNavigate, useParams } from 'react-router-dom';
import { callRule, supabase } from '../../lib/supabase';
import { useAuth } from '../../lib/auth';
import { rows, useFormat, useLoad } from '../../lib/data';
import { useI18n } from '../../lib/i18n';
import { Chip, Empty, Notice, Spinner, Stat } from '../../components/ui';
import { PersonForm } from './PersonForm';
import { PersonDelete } from './PersonDelete';
import { EditInfo, Money, useEdits, type CashRow } from '../../components/money';
import { EnrollDrawer } from './EnrollDrawer';
import { EnrollmentPanel } from './EnrollmentPanel';
import { EnrollmentStatus, PaymentStatus, roundTitle, ServiceTabs, type EnrollmentRow, type PersonRow } from './common';

type Profile = PersonRow & {
  address: string | null; role_list: string | null; total_enrollments: number; graduated_count: number; active_count: number;
  cancelled_count: number; total_net_price: number; total_net_paid: number; total_balance_due: number; person_joined_at: string | null;
};

export function PersonPage() {
  const { id } = useParams();
  const nav = useNavigate();
  const personId = Number(id);
  const { t, codeText } = useI18n();
  const { me } = useAuth();
  const f = useFormat();
  const [roleError, setRoleError] = useState('');
  const [editing, setEditing] = useState(false);
  const [deleting, setDeleting] = useState(false);
  const [enrolling, setEnrolling] = useState(false);
  const [openEnrollment, setOpenEnrollment] = useState<number | null>(null);
  const [message, setMessage] = useState('');

  const { data, loading, error, reload } = useLoad(async () => {
    const [p, e, kids, names] = await Promise.all([
      supabase.from('person_profile').select('*').eq('person_id', personId).maybeSingle(),
      supabase.from('enrollment_balances').select('*').eq('person_id', personId).order('applied_at', { ascending: false }),
      supabase.from('person_directory').select('person_id, full_name, person_code, age_years').eq('guardian_person_id', personId).order('full_name'),
      supabase.from('person_directory').select('name_ar, name_en').eq('person_id', personId).maybeSingle(),
    ]);
    const enrollments = rows<EnrollmentRow[]>(e);
    // every receipt of this person's enrollments (course payments and refunds)
    const ids = enrollments.map((x) => x.enrollment_id);
    const pays = ids.length === 0 ? [] : rows<CashRow[]>(await supabase.from('cash_book_service').select('*').in('enrollment_id', ids)
      .order('entry_date', { ascending: false }).order('ledger_entry_id', { ascending: false }));
    return {
      person: rows<Profile | null>(p),
      enrollments,
      payments: pays,
      children: rows<{ person_id: number; full_name: string; person_code: string; age_years: number | null }[]>(kids),
      // before migration 19 the two name columns do not exist: the page still works, without them
      names: names.error ? null : rows<{ name_ar: string | null; name_en: string | null } | null>(names),
    };
  }, [personId]);
  const edits = useEdits((data?.payments ?? []).map((x) => x.ledger_entry_id));

  // (hooks above every early return)
  if (loading && !data) return <><ServiceTabs /><Spinner /></>;
  if (error) return <><ServiceTabs /><Notice kind="error">{error}</Notice></>;
  const p = data?.person;
  if (!p) return <><ServiceTabs /><div className="card empty"><p>{t('personNotFound')}</p><Link className="btn btn--ghost" to="/service/people">{t('people')}</Link></div></>;

  return (
    <>
      <ServiceTabs />
      <Link to="/service/people" className="back"><span className="flip">←</span> {t('people')}</Link>
      <header className="page__head page__head--row">
        <div>
          <h1 className="h1">{p.full_name} {!p.is_active && <Chip tone="grey">{t('inactive')}</Chip>}</h1>
          {data!.names && <p className="person-names"><span lang="ar" dir="rtl">{data!.names.name_ar ?? '—'}</span> · <span lang="en" dir="ltr">{data!.names.name_en ?? '—'}</span>
            {(!data!.names.name_ar || !data!.names.name_en) && <span className="small text-amber"> · {t('nameMissingOther')}</span>}</p>}
          <p className="muted"><span className="mono">{p.person_code}</span> · {p.is_dependent ? t('childBaby') : t('adult')}
            {p.age_years != null && <> · {t('ageYears', { n: p.age_years })}</>}</p>
        </div>
        <div className="row">
          {me?.is_manager && (
            <button className="btn btn--danger-ghost" onClick={() => setDeleting(true)}>{t('deletePerson')}</button>
          )}
          <button className="btn btn--ghost" onClick={() => setEditing(true)}>{t('edit')}</button>
          <button className="btn btn--primary" onClick={() => setEnrolling(true)}>+ {t('enrollInRound')}</button>
        </div>
      </header>
      {message && <Notice kind="success">{message}</Notice>}

      <div className="stats">
        <Stat label={t('enrollmentsCount')} value={p.total_enrollments} />
        <Stat label={t('activeNow')} value={p.active_count} />
        <Stat label={t('graduated')} value={p.graduated_count} />
        <Stat label={t('balanceDue')} value={f.money(p.total_balance_due)} tone={p.total_balance_due > 0 ? 'red' : undefined} />
      </div>

      <div className="cols">
        <section className="card">
          <h2 className="h2">{t('details')}</h2>
          <dl className="details">
            <dt>{t('mobile')}</dt><dd><bdi className="mono">{p.contact_mobile ?? '—'}</bdi>{p.is_dependent && p.contact_mobile ? <span className="muted small"> ({t('guardiansMobile')})</span> : null}</dd>
            {p.is_dependent && <><dt>{t('guardian')}</dt><dd>{p.guardian_person_id ? <Link to={`/service/people/${p.guardian_person_id}`}>{p.guardian_name}</Link> : '—'}</dd></>}
            <dt>{t('email')}</dt><dd>{p.email ?? '—'}</dd>
            <dt>{t('birthDate')}</dt><dd>{f.date(p.birth_date)}</dd>
            <dt>{t('gender')}</dt><dd>{p.gender === 'M' ? t('male') : p.gender === 'F' ? t('female') : '—'}</dd>
            <dt>{t('address')}</dt><dd>{p.address ?? '—'}</dd>
            <dt>{t('roles')}</dt><dd>{p.role_list ?? '—'}
              {me?.is_manager && !p.is_dependent && p.is_active && !(p.role_list ?? '').includes('Instructor') && (
                <> <button type="button" className="btn btn--ghost btn--small" onClick={async () => {
                  setRoleError('');
                  const r = await callRule('person_assign_role', { p_person_id: p.person_id, p_role_name: 'Instructor' });
                  if (!r.ok) return setRoleError(codeText(r.code, r.msg));
                  setMessage(t('instructorAdded')); reload();
                }}>+ {t('makeInstructor')}</button></>
              )}
              {roleError && <div className="small text-red">{roleError}</div>}
            </dd>
            <dt>{t('joined')}</dt><dd>{f.date(p.person_joined_at)}</dd>
          </dl>
          {data!.children.length > 0 && (
            <>
              <h3 className="h3">{t('children')}</h3>
              <ul className="plain">
                {data!.children.map((c) => (
                  <li key={c.person_id}><Link to={`/service/people/${c.person_id}`}>{c.full_name}</Link> <span className="muted small">{c.person_code}{c.age_years != null ? ` · ${t('ageYears', { n: c.age_years })}` : ''}</span></li>
                ))}
              </ul>
            </>
          )}
        </section>

        <section className="card card--flush">
          <h2 className="h2 pad-x">{t('enrollments')}</h2>
          {data!.enrollments.length === 0 ? <Empty>{t('noEnrollmentsYet')}</Empty> : (
            <table className="table">
              <thead><tr><th>{t('round')}</th><th>{t('status')}</th><th>{t('payment')}</th><th className="num">{t('balanceDue')}</th></tr></thead>
              <tbody>
                {data!.enrollments.map((e) => (
                  <tr key={e.enrollment_id} className="table__link" onClick={() => setOpenEnrollment(e.enrollment_id)}>
                    <td><span className="strong">{roundTitle(e, t)}</span><div className="muted small">{f.date(e.start_date)}</div></td>
                    <td><EnrollmentStatus id={e.status_id} name={e.enrollment_status} by={e.cancelled_by} /></td>
                    <td><PaymentStatus name={e.payment_status} /></td>
                    <td className="num">{f.money(e.balance_due)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
        </section>
      </div>

      {data!.enrollments.length > 0 && (
        <section className="card card--flush mt">
          <h2 className="h2 pad-x">{t('cashDetails')}</h2>
          {data!.enrollments.map((e) => {
            const pays = data!.payments.filter((x) => x.enrollment_id === e.enrollment_id);
            return (
              <div key={e.enrollment_id} className="pay-group">
                <div className="row spread">
                  <div>
                    <strong>{roundTitle(e, t)}</strong> <span className="muted small">{e.content_type}</span>
                    <div className="small muted">
                      {t('price')}: {f.money(e.net_price)} · {t('paid')}: {f.money(e.net_paid)} · {t('balanceDue')}: <span className={e.balance_due > 0 ? 'text-red' : ''}>{f.money(e.balance_due)}</span>
                    </div>
                  </div>
                  <div className="row">
                    <PaymentStatus name={e.payment_status} />
                    <button type="button" className="btn btn--ghost btn--small" onClick={() => setOpenEnrollment(e.enrollment_id)}>{t('payOrRefund')}</button>
                  </div>
                </div>
                {pays.length === 0 ? <p className="muted small">{t('noPaymentsYet')}</p> : (
                  <table className="table table--inner">
                    <tbody>
                      {pays.map((x) => (
                        <tr key={x.ledger_entry_id}>
                          <td>{f.date(x.entry_date)}</td>
                          <td className="mono">{x.receipt_number}<EditInfo edits={edits.data?.[x.ledger_entry_id]} /></td>
                          <td className="hide-sm">{x.payment_method}</td>
                          <td className="num"><Money amount={x.amount} flow={x.cash_flow_type_id} /></td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                )}
              </div>
            );
          })}
        </section>
      )}

      {deleting && (
        <PersonDelete personId={p.person_id} personName={p.full_name}
                      attached={{ enrollments: data!.enrollments.length, receipts: data!.payments.length,
                                  paid: data!.payments.reduce((sum, x) => sum + Number(x.signed_amount), 0) }}
                      onClose={() => setDeleting(false)}
                      onDeleted={(m) => { setDeleting(false); nav('/service/people', { state: { message: m } }); }}
                      onChanged={(m) => { setDeleting(false); setMessage(m); reload(); }} />
      )}
      {editing && (
        <PersonForm existing={{ ...p, address: p.address, name_ar: data!.names?.name_ar, name_en: data!.names?.name_en }} onClose={() => setEditing(false)}
                    onSaved={(_, msg) => { setEditing(false); setMessage(msg); reload(); }} />
      )}
      {enrolling && (
        <EnrollDrawer person={p} onClose={() => setEnrolling(false)}
                      onDone={(enrollmentId) => { setEnrolling(false); reload(); setOpenEnrollment(enrollmentId); }} />
      )}
      {openEnrollment != null && (
        <EnrollmentPanel enrollmentId={openEnrollment} onClose={() => setOpenEnrollment(null)} onChanged={reload} />
      )}
    </>
  );
}

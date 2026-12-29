import { useState, type FormEvent } from 'react';
import { Link } from 'react-router-dom';
import { callRule, supabase } from '../../lib/supabase';
import { itemName, rows, todayISO, useData, useFormat, useListText, useLoad } from '../../lib/data';
import { useI18n, type TextKey } from '../../lib/i18n';
import { useAuth } from '../../lib/auth';
import { Chip, Drawer, Empty, Field, Notice, SelectField, Spinner, Stat, TextAreaField } from '../../components/ui';
import { Icon, icons } from '../../components/Layout';
import { EnrollmentStatus, PaymentStatus, roundTitle, type EnrollmentRow } from './common';
import { FormAnswers, type FormAnswer } from './answers';
import { withoutRoot } from '../../lib/categoryPath';

type Payment = {
  ledger_entry_id: number; entry_date: string; cash_flow_type_id: number; amount: number; payment_method: string;
  receipt_number: string; notes: string | null; created_by: string | null; responsible_staff: string | null; full_path: string;
};
type Discount = { request_id: number; status: string; original_price: number; requested_price: number; reason: string; requested_at: string; requested_by: string | null; decided_by: string | null; decision_note: string | null };
type History = { id: number; from_status: string | null; to_status: string; changed_at: string; changed_by: string | null; reason: string | null; cancelled_by?: string | null };
type Category = { category_id: number; full_path: string; level3_name: string };

/** Status changes allowed by the database (from -> to). */
const moves: Record<number, { to: number; label: TextKey; primary?: boolean }[]> = {
  1: [{ to: 2, label: 'actConfirm', primary: true }],
  2: [{ to: 3, label: 'actStartAttending', primary: true }],
  3: [{ to: 4, label: 'actGraduate', primary: true }],
};

type Mode = null | 'pay' | 'refund' | 'discount' | 'cancel' | 'price' | { voidId: number };
type PriceChange = { id: number; old_price: number; new_price: number; old_net_price: number; new_net_price: number; whole_round: boolean;
                     reason: string; changed_at: string; changed_by: string | null };

export function EnrollmentPanel({ enrollmentId, onClose, onChanged }: { enrollmentId: number; onClose: () => void; onChanged: () => void }) {
  const { t, lang, codeText } = useI18n();
  const f = useFormat();
  const lt = useListText();
  const { me } = useAuth();
  const { list, setting } = useData();
  const [mode, setMode] = useState<Mode>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [message, setMessage] = useState('');

  // form values
  const [amount, setAmount] = useState('');
  const [method, setMethod] = useState('');
  const [receipt, setReceipt] = useState('');
  const [date, setDate] = useState(todayISO(setting('TimeZone', 'Africa/Cairo')));
  const [categoryId, setCategoryId] = useState('');
  const [text, setText] = useState('');   // notes / reason
  const [cancelBy, setCancelBy] = useState<'' | 'Client' | 'Service'>('');   // who cancelled

  const { data, loading, error: loadError, reload } = useLoad(async () => {
    const e = rows<EnrollmentRow | null>(await supabase.from('enrollment_balances').select('*').eq('enrollment_id', enrollmentId).maybeSingle());
    if (!e) return null;
    const [round, pays, disc, hist, prices, ans, contact] = await Promise.all([
      supabase.from('round_summary').select('content_id').eq('round_id', e.round_id).maybeSingle(),
      supabase.from('cash_book_service').select('*').eq('enrollment_id', enrollmentId).order('entry_date', { ascending: false }).order('ledger_entry_id', { ascending: false }),
      supabase.from('discount_requests').select('*').eq('enrollment_id', enrollmentId).order('requested_at', { ascending: false }),
      supabase.from('enrollment_status_history').select('*').eq('enrollment_id', enrollmentId).order('changed_at', { ascending: false }),
      supabase.from('enrollment_price_changes').select('*').eq('enrollment_id', enrollmentId).order('changed_at', { ascending: false }),
      supabase.from('enrollment_answers').select('answers').eq('enrollment_id', enrollmentId).maybeSingle(),
      supabase.from('person_directory').select('contact_mobile, is_dependent, guardian_name').eq('person_id', e.person_id).maybeSingle(),
    ]);
    const contentId = (rows<{ content_id: number } | null>(round))?.content_id;
    const cats = contentId == null ? [] : rows<(Category & { cash_flow_type_id: number })[]>(
      await supabase.from('category_paths').select('category_id, full_path, level3_name, cash_flow_type_id').eq('content_id', contentId).eq('is_selectable', true));
    return { e, payments: rows<Payment[]>(pays), discounts: rows<Discount[]>(disc), history: rows<History[]>(hist), prices: rows<PriceChange[]>(prices), cats,
             // before migration 18 the answers view is missing: then simply no answers
             answers: ans.error ? [] : ((ans.data as { answers: FormAnswer[] } | null)?.answers ?? []),
             // the number to call (a child: the parent's number)
             contact: contact.error ? null : (contact.data as { contact_mobile: string | null; is_dependent: boolean; guardian_name: string | null } | null) };
  }, [enrollmentId]);

  const e = data?.e;
  const flow = mode === 'refund' ? 2 : 1;
  const cats = (data?.cats ?? []).filter((c) => c.cash_flow_type_id === flow);
  const pending = data?.discounts.find((d) => d.status === 'Pending');
  const methods = list('payment_methods');
  const maxAmount = e ? Math.max(0, mode === 'refund' ? e.net_paid : e.balance_due) : 0;
  const today = todayISO(setting('TimeZone', 'Africa/Cairo'));
  /** Why a status button is not allowed yet (same rule as the database), or '' */
  const blockedWhy = (to: number) => {
    if (!e) return '';
    if (to === 3 && (!e.start_date || today < e.start_date)) return e.start_date ? t('notStartedYet', { d: f.date(e.start_date) }) : t('noStartDate');
    if (to === 4 && (!e.end_date || today < e.end_date)) return e.end_date ? t('notEndedYet', { d: f.date(e.end_date) }) : t('noEndDate');
    return '';
  };

  function open(m: Mode) {
    setMode(m); setError(''); setMessage(''); setText(''); setCancelBy(''); setReceipt(''); setDate(today);
    setMethod(String(methods[0]?.id ?? ''));
    if (m === 'pay') setAmount(e && e.balance_due > 0 ? String(e.balance_due) : '');
    else if (m === 'refund') setAmount(e ? String(e.net_paid) : '');
    else if (m === 'discount') setAmount('');
    else if (m === 'price') setAmount(e ? String(e.agreed_price) : '');
    setCategoryId('');
  }

  async function finish(r: { ok: boolean; code?: string; msg?: string; remaining?: unknown; available?: unknown }, okText: string) {
    setBusy(false);
    if (!r.ok) {
      if (r.code === 'exceeds_due') return setError(t('errExceedsDue', { n: f.money(Number(r.remaining)) }));
      if (r.code === 'refund_too_high') return setError(t('errRefundTooHigh', { n: f.money(Number(r.available)) }));
      return setError(codeText(r.code, r.msg));
    }
    setMode(null); setMessage(okText);
    await reload(); onChanged();
  }

  async function changeStatus(to: number) {
    setBusy(true); setError(''); setMessage('');
    await finish(await callRule('enrollment_change_status', { p_enrollment_id: enrollmentId, p_new_status_id: to, p_reason: to === 5 ? text : null, p_cancelled_by: to === 5 ? cancelBy : null }), t('statusChanged'));
  }

  async function submitMoney(ev: FormEvent) {
    ev.preventDefault();
    if (!e) return;
    const cat = categoryId || (cats.length === 1 ? String(cats[0].category_id) : '');
    if (!cat) return setError(cats.length === 0 ? t('errNoCategory') : t('errChooseCategory'));
    if (!(Number(amount) > 0)) return setError(codeText('amount_invalid'));
    if (Number(amount) > maxAmount) return setError(mode === 'refund' ? t('errRefundTooHigh', { n: f.money(maxAmount) }) : t('errExceedsDue', { n: f.money(maxAmount) }));
    if (!receipt.trim()) return setError(codeText('receipt_required'));
    if (!date) return setError(codeText('date_required'));
    setBusy(true); setError('');
    await finish(await callRule('ledger_create', {
      p_category_id: Number(cat), p_amount: Number(amount), p_payment_method_id: Number(method), p_receipt_number: receipt,
      p_entry_date: date, p_enrollment_id: enrollmentId, p_notes: text || null,
    }), mode === 'refund' ? t('refundSaved') : t('paymentSaved'));
  }

  async function submitDiscount(ev: FormEvent) {
    ev.preventDefault();
    if (amount === '' || Number(amount) < 0) return setError(codeText('price_invalid'));
    if (!text.trim()) return setError(codeText('reason_required'));
    setBusy(true); setError('');
    await finish(await callRule('discount_request', { p_enrollment_id: enrollmentId, p_requested_price: Number(amount), p_reason: text }), t('discountSent'));
  }

  async function submitPrice(ev: FormEvent) {
    ev.preventDefault();
    if (!e) return;
    if (amount === '' || isNaN(Number(amount)) || Number(amount) < 0) return setError(codeText('new_price_invalid'));
    const newNet = Number(amount) - Math.min(e.discount_amount, Number(amount));
    if (newNet < e.net_paid) return setError(t('errPriceBelowPaid', { n: f.money(e.net_paid) }));
    if (!text.trim()) return setError(codeText('reason_required'));
    setBusy(true); setError('');
    await finish(await callRule('enrollment_change_price', { p_enrollment_id: enrollmentId, p_new_price: Number(amount), p_reason: text }), t('priceChanged'));
  }

  async function submitVoid(ev: FormEvent, id: number) {
    ev.preventDefault();
    if (!text.trim()) return setError(codeText('reason_required'));
    setBusy(true); setError('');
    await finish(await callRule('ledger_void', { p_ledger_entry_id: id, p_void_reason: text }), t('entryVoided'));
  }

  const moneyForm = (
    <form className="subform" onSubmit={submitMoney} noValidate>
      <h3 className="h3">{mode === 'refund' ? t('recordRefund') : t('recordPayment')}</h3>
      {cats.length > 1 && (
        <SelectField label={t('financeCategory')} value={categoryId} onChange={(x) => setCategoryId(x.target.value)} placeholder={t('choose')}
                     options={cats.map((c) => [c.category_id, withoutRoot(c.full_path)])} />
      )}
      {cats.length === 0 && <Notice kind="error">{t('errNoCategory')}</Notice>}
      <div className="grid2">
        <Field label={t('amount') + ' *'} type="number" min="0" max={maxAmount} step="0.01" inputMode="decimal" value={amount}
               hint={mode === 'refund' ? t('maxRefund', { n: f.money(maxAmount) }) : t('leftToPay', { n: f.money(maxAmount) })}
               aria-invalid={Number(amount) > maxAmount} onChange={(x) => setAmount(x.target.value)} dir="ltr" autoFocus />
        <SelectField label={t('paymentMethod')} value={method} onChange={(x) => setMethod(x.target.value)}
                     options={methods.map((m) => [m.id, itemName(m, lang)])} />
      </div>
      <div className="grid2">
        <Field label={t('receiptNumber') + ' *'} value={receipt} onChange={(x) => setReceipt(x.target.value)} dir="ltr" required />
        <Field label={t('date') + ' *'} type="date" value={date} onChange={(x) => setDate(x.target.value)} required />
      </div>
      <TextAreaField label={t('notesOptional')} value={text} onChange={(x) => setText(x.target.value)} rows={2} />
      <div className="row">
        <button className="btn btn--primary" disabled={busy || cats.length === 0}>{busy ? t('saving') : t('save')}</button>
        <button type="button" className="btn btn--ghost" onClick={() => setMode(null)}>{t('cancel')}</button>
      </div>
    </form>
  );

  return (
    <Drawer title={e ? e.full_name : t('enrollment')} subtitle={e ? roundTitle(e, t) : undefined} onClose={onClose} wide>
      {loading && !data ? <Spinner /> : loadError ? <Notice kind="error">{loadError}</Notice> : !e ? <Notice kind="error">{codeText('enrollment_not_found')}</Notice> : (
        <>
          {message && <Notice kind="success">{message}</Notice>}
          {error && <Notice kind="error">{error}</Notice>}

          {data!.contact?.contact_mobile && (
            <div className="phone-line">
              <Icon d={icons.phone} size={15} />
              <span className="muted">{t('mobile')}:</span>
              <bdi className="phone-line__num" dir="ltr">{data!.contact.contact_mobile}</bdi>
              {data!.contact.is_dependent && data!.contact.guardian_name && <span className="muted small">{t('phoneOfParent', { name: data!.contact.guardian_name })}</span>}
            </div>
          )}

          <div className="row enr-links">
            <Link className="btn btn--ghost btn--tiny" to={`/service/people/${e.person_id}`} onClick={onClose}><Icon d={icons.user} size={14} /> {t('openPerson')}</Link>
            <Link className="btn btn--ghost btn--tiny" to={`/service/rounds/${e.round_id}`} onClick={onClose}><Icon d={icons.group} size={14} /> {t('openRound')}</Link>
          </div>
          <div className="row spread enr-status">
            <div className="row">
              <EnrollmentStatus id={e.status_id} name={e.enrollment_status} by={e.cancelled_by} />
              <PaymentStatus name={e.payment_status} />
            </div>
            <span className="muted small">{t('appliedAtLine', { d: f.dateTime(e.applied_at) })}</span>
          </div>

          <div className="stats stats--compact stats--panel">
            <Stat label={t('price')} value={f.money(e.net_price)} />
            <Stat label={t('paid')} value={f.money(e.net_paid)} tone={e.net_paid > 0 ? 'green' : undefined} />
            <div className={`stat${e.balance_due > 0 ? ' stat--red stat--alert' : ''}`}><div className="stat__label">{t('balanceDue')}</div><div className="stat__value">{f.money(e.balance_due)}</div></div>
          </div>
          {e.discount_amount > 0 && (
            <p className="muted small">{t('discountApplied', { n: f.money(e.discount_amount), price: f.money(e.agreed_price) })}{e.discount_reason ? ` — ${e.discount_reason}` : ''}</p>
          )}

          {/* actions */}
          {mode === null && (
            <div className="enr-actions">
              <div className="enr-main">
                {(moves[e.status_id] ?? []).filter((m) => m.primary).map((m) => {
                  const why = blockedWhy(m.to);
                  return (
                    <span key={m.to} className="action-with-hint">
                      <button className="btn btn--primary btn--deep" disabled={busy || Boolean(why)} title={why || undefined}
                              onClick={() => changeStatus(m.to)}><Icon d={icons.checkCircle} size={17} /> {t(m.label)}</button>
                      {why && <span className="small muted">{why}</span>}
                    </span>
                  );
                })}
                {e.status_id !== 5 && e.balance_due > 0 && <button className="btn btn--primary" onClick={() => open('pay')}><Icon d={icons.money} size={17} /> {t('recordPayment')}</button>}
              </div>
              <div className="enr-more">
                {(moves[e.status_id] ?? []).filter((m) => !m.primary).map((m) => {
                  const why = blockedWhy(m.to);
                  return <button key={m.to} className="btn btn--ghost btn--small" disabled={busy || Boolean(why)} title={why || undefined} onClick={() => changeStatus(m.to)}>{t(m.label)}</button>;
                })}
                {e.net_paid > 0 && <button className="btn btn--ghost btn--small" onClick={() => open('refund')}>{t('recordRefund')}</button>}
                {[1, 2, 3].includes(e.status_id) && !pending && <button className="btn btn--ghost btn--small" onClick={() => open('discount')}>{t('requestDiscount')}</button>}
                {me?.is_manager && [1, 2, 3].includes(e.status_id) && !pending && <button className="btn btn--ghost btn--small" onClick={() => open('price')}>{t('changePrice')}</button>}
                {[1, 2, 3].includes(e.status_id) && (['Client', 'Service'] as const).map((w) => (
                  <button key={w} className="btn btn--danger-ghost btn--small" onClick={() => { open('cancel'); setCancelBy(w); }}>
                    {t(w === 'Client' ? 'cancelledByClient' : 'cancelledByService')}
                  </button>
                ))}
              </div>
            </div>
          )}

          {mode === 'price' && (
            <form className="subform" onSubmit={submitPrice} noValidate>
              <h3 className="h3">{t('changePrice')}</h3>
              <p className="muted small">{t('changePriceHint', { price: f.money(e.agreed_price), paid: f.money(e.net_paid) })}</p>
              {e.discount_amount > 0 && <p className="muted small">{t('discountKept', { n: f.money(e.discount_amount) })}</p>}
              <Field label={t('newPrice') + ' *'} type="number" min="0" step="0.01" inputMode="decimal" value={amount} onChange={(x) => setAmount(x.target.value)} dir="ltr" autoFocus
                     hint={amount !== '' && !isNaN(Number(amount)) ? t('newStillToPay', { n: f.money(Math.max(0, Number(amount) - Math.min(e.discount_amount, Number(amount)) - e.net_paid)) }) : undefined} />
              <TextAreaField label={t('reason') + ' *'} value={text} onChange={(x) => setText(x.target.value)} rows={2} />
              <div className="row">
                <button className="btn btn--primary" disabled={busy}>{busy ? t('saving') : t('save')}</button>
                <button type="button" className="btn btn--ghost" onClick={() => setMode(null)}>{t('cancel')}</button>
              </div>
            </form>
          )}

          {(mode === 'pay' || mode === 'refund') && moneyForm}

          {mode === 'discount' && (
            <form className="subform" onSubmit={submitDiscount} noValidate>
              <h3 className="h3">{t('requestDiscount')}</h3>
              <p className="muted small">{t('discountHint', { price: f.money(e.net_price) })}</p>
              <Field label={t('newPrice')} type="number" min="0" step="0.01" inputMode="decimal" value={amount} onChange={(x) => setAmount(x.target.value)} dir="ltr" autoFocus />
              <TextAreaField label={t('reason')} value={text} onChange={(x) => setText(x.target.value)} rows={2} />
              <div className="row">
                <button className="btn btn--primary" disabled={busy}>{busy ? t('saving') : t('sendRequest')}</button>
                <button type="button" className="btn btn--ghost" onClick={() => setMode(null)}>{t('cancel')}</button>
              </div>
            </form>
          )}

          {mode === 'cancel' && (
            <form className="subform subform--danger" onSubmit={(ev) => { ev.preventDefault(); if (!cancelBy) { setError(codeText('cancel_side_required')); return; } if (!text.trim()) { setError(codeText('reason_required')); return; } changeStatus(5); }} noValidate>
              <h3 className="h3">{t('cancelEnrollment')}</h3>
              <p className="muted small">{e.net_paid > 0 ? t('cancelPaidHint', { n: f.money(e.net_paid) }) : t('cancelHint')}</p>
              <div className="field">
                <span className="field__label">{t('cancelWho')} *</span>
                <div className="pick-row" role="radiogroup" aria-label={t('cancelWho')}>
                  {(['Client', 'Service'] as const).map((w) => (
                    <button key={w} type="button" role="radio" aria-checked={cancelBy === w} className={`pick${cancelBy === w ? ' is-on' : ''}`} onClick={() => setCancelBy(w)}>
                      {t(w === 'Client' ? 'cancelledByClient' : 'cancelledByService')}
                    </button>
                  ))}
                </div>
              </div>
              <TextAreaField label={t('reason') + ' *'} value={text} onChange={(x) => setText(x.target.value)} rows={2} />
              <div className="row">
                <button className="btn btn--danger" disabled={busy}>{busy ? t('saving') : t('actCancel')}</button>
                <button type="button" className="btn btn--ghost" onClick={() => setMode(null)}>{t('keepIt')}</button>
              </div>
            </form>
          )}

          {pending && (
            <Notice kind="info">{t('discountPending', { price: f.money(pending.requested_price), by: pending.requested_by ?? '' })}</Notice>
          )}

          <FormAnswers answers={data!.answers} />

          {/* payments */}
          <h3 className="h3">{t('payments')}</h3>
          {data!.payments.length === 0 ? <Empty>{t('noPaymentsYet')}</Empty> : (
            <div className="list">
              {data!.payments.map((p) => (
                <div key={p.ledger_entry_id} className="list__item">
                  <div className="list__main">
                    <div><strong className={p.cash_flow_type_id === 2 ? 'text-red' : 'text-green'}>{p.cash_flow_type_id === 2 ? '−' : '+'}{f.money(p.amount)}</strong>
                      <span className="muted small"> · {lt('payment_methods', p.payment_method)} · {t('receiptShort')} <bdi className="mono">{p.receipt_number}</bdi></span></div>
                    <div className="muted small">{f.date(p.entry_date)} · {p.created_by ?? ''}{p.notes ? ` · ${p.notes}` : ''}</div>
                  </div>
                  {mode === null && <button className="btn btn--ghost btn--small" onClick={() => open({ voidId: p.ledger_entry_id })}>{t('void')}</button>}
                  {typeof mode === 'object' && mode?.voidId === p.ledger_entry_id && (
                    <form className="subform subform--danger list__form" onSubmit={(ev) => submitVoid(ev, p.ledger_entry_id)} noValidate>
                      <p className="small">{t('voidHint')}</p>
                      <Field label={t('reason')} value={text} onChange={(x) => setText(x.target.value)} autoFocus />
                      <div className="row">
                        <button className="btn btn--danger btn--small" disabled={busy}>{t('void')}</button>
                        <button type="button" className="btn btn--ghost btn--small" onClick={() => setMode(null)}>{t('cancel')}</button>
                      </div>
                    </form>
                  )}
                </div>
              ))}
            </div>
          )}

          {/* discount requests */}
          {data!.discounts.length > 0 && (
            <>
              <h3 className="h3">{t('discountRequests')}</h3>
              <div className="list">
                {data!.discounts.map((d) => (
                  <div key={d.request_id} className="list__item">
                    <div className="list__main">
                      <div><Chip tone={d.status === 'Approved' ? 'green' : d.status === 'Rejected' ? 'red' : 'amber'}>{t(d.status === 'Approved' ? 'approved' : d.status === 'Rejected' ? 'rejected' : 'pending')}</Chip>
                        {' '}{f.money(d.original_price)} → <strong>{f.money(d.requested_price)}</strong></div>
                      <div className="muted small">{f.date(d.requested_at)} · {d.requested_by ?? ''} · {d.reason}{d.decision_note ? ` · ${d.decided_by ?? ''}: ${d.decision_note}` : ''}</div>
                    </div>
                  </div>
                ))}
              </div>
            </>
          )}

          {/* price changes */}
          {data!.prices.length > 0 && (
            <>
              <h3 className="h3">{t('priceHistory')}</h3>
              <div className="list">
                {data!.prices.map((c) => (
                  <div key={c.id} className="list__item">
                    <div className="list__main">
                      <div><span className="edit-log__old">{f.money(c.old_net_price)}</span> <span className="flip">→</span> <strong>{f.money(c.new_net_price)}</strong>
                        {c.whole_round && <> <Chip tone="blue">{t('wholeRound')}</Chip></>}</div>
                      <div className="muted small">{f.dateTime(c.changed_at)} · {c.changed_by ?? ''} · {c.reason}</div>
                    </div>
                  </div>
                ))}
              </div>
            </>
          )}

          {/* history */}
          <h3 className="h3">{t('statusHistory')}</h3>
          <ol className="timeline">
            {data!.history.map((h) => (
              <li key={h.id}>
                <strong>{h.cancelled_by === 'Client' ? t('cancelledByClient') : h.cancelled_by === 'Service' ? t('cancelledByService') : lt('enrollment_statuses', h.to_status)}</strong>
                <span className="muted small"> · {f.dateTime(h.changed_at)} · {h.changed_by ?? ''}</span>
                {h.reason && <div className="small">{h.reason}</div>}
              </li>
            ))}
          </ol>
          {me && <p className="muted small">{t('enrollmentId', { n: e.enrollment_id })}</p>}
        </>
      )}
    </Drawer>
  );
}

import { useState, type FormEvent, type ReactNode } from 'react';
import { Link, useParams } from 'react-router-dom';
import { callRule, supabase } from '../../lib/supabase';
import { itemName, rows, todayISO, useData, useFormat, useLoad } from '../../lib/data';
import { useI18n } from '../../lib/i18n';
import { Chip, Drawer, Field, Notice, SelectField, Spinner, TextAreaField } from '../../components/ui';
import { EditInfo, EditLogPopup, Money, useEdits } from '../../components/money';
import type { ReceiptRow } from './Payments';
import { withoutRoot } from '../../lib/categoryPath';

/** Managers: one receipt with all its data. Edit (with a reason, logged) or void. An "i" beside a field shows its edits. */
export function ReceiptPage() {
  const { id } = useParams();
  const entryId = Number(id);
  const { t } = useI18n();
  const f = useFormat();
  const [editing, setEditing] = useState(false);
  const [voiding, setVoiding] = useState(false);
  const [allLog, setAllLog] = useState(false);
  const [message, setMessage] = useState('');

  const { data, loading, error, reload } = useLoad(async () =>
    rows<ReceiptRow | null>(await supabase.from('receipts').select('*').eq('ledger_entry_id', entryId).maybeSingle()), [entryId]);
  const edits = useEdits([entryId]);
  const log = edits.data?.[entryId];

  function saved(msg: string) { setEditing(false); setVoiding(false); setMessage(msg); reload(); edits.reload(); }

  if (loading && !data) return <Spinner />;
  if (error) return <Notice kind="error">{error}</Notice>;
  const r = data;
  if (!r) return <div className="card empty"><p>{t('receiptNotFound')}</p><Link className="btn btn--ghost" to="/managers/payments">{t('paymentsTitle')}</Link></div>;
  const line = (label: string, value: ReactNode, field?: string) => (
    <><dt>{label}</dt><dd>{value}{field && <EditInfo edits={log} field={field} />}</dd></>
  );

  return (
    <>
      <Link to="/managers/payments" className="back"><span className="flip">←</span> {t('paymentsTitle')}</Link>
      <header className="page__head page__head--row">
        <div>
          <div className="row">
            <Chip tone={r.cash_flow_type_id === 1 ? 'green' : 'red'}>{r.cash_flow_type_id === 1 ? t('moneyIn') : t('moneyOut')}</Chip>
            <span className="muted small">{r.department}</span>
            {r.is_voided && <Chip tone="grey">{t('voided')}</Chip>}
            {r.edits_count > 0 && <button type="button" className="chip chip--amber chip--button" onClick={() => setAllLog(true)}>{t('editedN', { n: r.edits_count })}</button>}
          </div>
          <h1 className="h1">{t('receiptNo')} <span className="mono">{r.receipt_number}</span></h1>
          <p className="h2"><Money amount={r.amount} flow={r.cash_flow_type_id} /></p>
        </div>
        {!r.is_voided && (
          <div className="row">
            <button className="btn btn--primary" onClick={() => setEditing(true)}>{t('edit')}</button>
            <button className="btn btn--danger-ghost" onClick={() => setVoiding(true)}>{t('void')}</button>
          </div>
        )}
      </header>
      {message && <Notice kind="success">{message}</Notice>}
      {r.is_voided && <Notice kind="info">{t('voidedInfo', { by: r.voided_by ?? '—', at: f.dateTime(r.voided_at), reason: r.void_reason ?? '' })}</Notice>}

      <div className="cols">
        <section className="card">
          <h2 className="h2">{t('receiptDetails')}</h2>
          <dl className="details">
            {line(t('amount'), f.money(r.amount), 'amount')}
            {line(t('date'), f.date(r.entry_date), 'entry_date')}
            {line(t('paymentMethod'), r.payment_method, 'payment_method')}
            {line(t('receiptNumber'), <span className="mono">{r.receipt_number}</span>, 'receipt_number')}
            {line(r.cash_flow_type_id === 1 ? t('receivedFrom') : t('paidTo'),
                  r.counterparty_person_id ? <Link to={`/service/people/${r.counterparty_person_id}`}>{r.counterparty_name}</Link> : r.counterparty_name ?? '—', 'counterparty_name')}
            {line(t('notes'), r.notes ?? '—', 'notes')}
          </dl>
        </section>
        <section className="card">
          <h2 className="h2">{t('belongsTo')}</h2>
          <dl className="details">
            {line(t('financeCategory'), withoutRoot(r.full_path))}
            {r.round_id && line(t('round'), <Link to={`/service/rounds/${r.round_id}`}>{r.content_name} · {t('roundN', { n: r.round_number ?? '' })}</Link>)}
            {r.enrollment_id && line(t('enrollment'), t('enrollmentId', { n: r.enrollment_id }))}
            {r.person_code && line(t('person'), <Link to={`/service/people/${r.counterparty_person_id}`}>{r.person_name} ({r.person_code})</Link>)}
            {line(t('responsible'), r.responsible_staff)}
            {line(t('enteredBy'), `${r.created_by ?? '—'} · ${f.dateTime(r.created_at)}`)}
            {r.last_edited_at && line(t('lastEdited'), f.dateTime(r.last_edited_at))}
          </dl>
          <p className="muted small">{t('belongsToHint')}</p>
        </section>
      </div>

      {editing && <EditReceipt r={r} onClose={() => setEditing(false)} onSaved={saved} />}
      {voiding && <VoidReceipt r={r} onClose={() => setVoiding(false)} onSaved={saved} />}
      {allLog && log && <EditLogPopup edits={log} onClose={() => setAllLog(false)} />}
    </>
  );
}

function EditReceipt({ r, onClose, onSaved }: { r: ReceiptRow; onClose: () => void; onSaved: (msg: string) => void }) {
  const { t, lang, codeText } = useI18n();
  const { list, setting } = useData();
  const [amount, setAmount] = useState(String(r.amount));
  const [date, setDate] = useState(r.entry_date);
  const [method, setMethod] = useState(String(r.payment_method_id));
  const [receipt, setReceipt] = useState(r.receipt_number);
  const [who, setWho] = useState(r.counterparty_name ?? '');
  const [notes, setNotes] = useState(r.notes ?? '');
  const [reason, setReason] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');

  async function submit(e: FormEvent) {
    e.preventDefault();
    if (!amount || isNaN(Number(amount)) || Number(amount) <= 0) return setError(codeText('amount_invalid'));
    if (!date) return setError(codeText('date_required'));
    if (!receipt.trim()) return setError(codeText('receipt_required'));
    if (!reason.trim()) return setError(t('editReasonRequired'));
    setError(''); setBusy(true);
    const res = await callRule('ledger_update', {
      p_ledger_entry_id: r.ledger_entry_id, p_reason: reason.trim(), p_amount: Number(amount), p_entry_date: date,
      p_payment_method_id: Number(method), p_receipt_number: receipt.trim(), p_counterparty_name: who.trim(), p_notes: notes.trim(),
    });
    setBusy(false);
    if (!res.ok) return setError(res.code === 'nothing_changed' ? t('nothingChanged') : codeText(res.code, res.msg));
    onSaved(t('receiptUpdated'));
  }

  return (
    <Drawer title={t('editReceipt')} subtitle={`${t('receiptNo')} ${r.receipt_number}`} onClose={onClose}>
      <form onSubmit={submit} noValidate>
        {error && <Notice kind="error">{error}</Notice>}
        <div className="grid2">
          <Field label={t('amount') + ' *'} value={amount} onChange={(e) => setAmount(e.target.value)} inputMode="decimal" dir="ltr" />
          <Field label={t('date') + ' *'} type="date" value={date} max={todayISO(setting('TimeZone', 'Africa/Cairo'))} onChange={(e) => setDate(e.target.value)} />
        </div>
        <div className="grid2">
          <SelectField label={t('paymentMethod') + ' *'} value={method} onChange={(e) => setMethod(e.target.value)}
                       options={list('payment_methods').map((x): [number, string] => [x.id, itemName(x, lang)])} />
          <Field label={t('receiptNumber') + ' *'} value={receipt} onChange={(e) => setReceipt(e.target.value)} dir="ltr" />
        </div>
        <Field label={r.cash_flow_type_id === 1 ? t('receivedFrom') : t('paidTo')} value={who} onChange={(e) => setWho(e.target.value)} />
        <TextAreaField label={t('notesOptional')} value={notes} onChange={(e) => setNotes(e.target.value)} rows={2} />
        <TextAreaField label={t('editReason') + ' *'} value={reason} onChange={(e) => setReason(e.target.value)} rows={2} />
        <p className="muted small">{t('editLoggedHint')}</p>
        <div className="row drawer__actions">
          <button className="btn btn--primary" disabled={busy}>{busy ? t('saving') : t('save')}</button>
          <button type="button" className="btn btn--ghost" onClick={onClose}>{t('cancel')}</button>
        </div>
      </form>
    </Drawer>
  );
}

function VoidReceipt({ r, onClose, onSaved }: { r: ReceiptRow; onClose: () => void; onSaved: (msg: string) => void }) {
  const { t, codeText } = useI18n();
  const [reason, setReason] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  async function submit(e: FormEvent) {
    e.preventDefault();
    if (!reason.trim()) return setError(codeText('reason_required'));
    setBusy(true); setError('');
    const res = await callRule('ledger_void', { p_ledger_entry_id: r.ledger_entry_id, p_void_reason: reason.trim() });
    setBusy(false);
    if (!res.ok) return setError(codeText(res.code, res.msg));
    onSaved(t('entryVoided'));
  }
  return (
    <Drawer title={t('void')} subtitle={`${t('receiptNo')} ${r.receipt_number}`} onClose={onClose}>
      <form onSubmit={submit} noValidate>
        {error && <Notice kind="error">{error}</Notice>}
        <p className="muted">{t('voidHint')}</p>
        <TextAreaField label={t('reason') + ' *'} value={reason} onChange={(e) => setReason(e.target.value)} rows={2} autoFocus />
        <div className="row drawer__actions">
          <button className="btn btn--danger" disabled={busy}>{busy ? t('saving') : t('void')}</button>
          <button type="button" className="btn btn--ghost" onClick={onClose}>{t('cancel')}</button>
        </div>
      </form>
    </Drawer>
  );
}

import { useState, type FormEvent } from 'react';
import { Link } from 'react-router-dom';
import { callRule, supabase } from '../../lib/supabase';
import { itemName, rows, todayISO, useData, useFormat, useLoad } from '../../lib/data';
import { useI18n } from '../../lib/i18n';
import { Drawer, Empty, Field, Notice, SelectField, Spinner, Stat, TextAreaField } from '../../components/ui';
import { EditInfo, Money, useEdits, type CashRow } from '../../components/money';
import { ServiceTabs } from './common';
import { rootName } from '../../lib/categoryPath';

function addDays(iso: string, n: number) {
  const d = new Date(`${iso}T12:00:00`);
  d.setDate(d.getDate() + n);
  // the local day, written the same way todayISO writes it (never shifted by the UTC offset)
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
}

/** The cash book of one day for one department (1 = Service: course payments too; 2 = Counselling).
    Both write to the same cash book table; the department column tells them apart. */
export function CashBook({ dept = 1 }: { dept?: 1 | 2 }) {
  const { t } = useI18n();
  const f = useFormat();
  const { setting } = useData();
  const today = todayISO(setting('TimeZone', 'Africa/Cairo'));
  const [day, setDay] = useState(today);
  const [adding, setAdding] = useState<1 | 2 | null>(null);
  const [message, setMessage] = useState('');

  const { data, loading, error, reload } = useLoad(async () =>
    rows<CashRow[]>(await supabase.from(dept === 2 ? 'cash_book_counselling' : 'cash_book_service').select('*').eq('entry_date', day)
      .order('created_at', { ascending: false })), [day, dept]);
  const edits = useEdits((data ?? []).map((r) => r.ledger_entry_id));

  const list = data ?? [];
  const totalIn = list.filter((r) => r.cash_flow_type_id === 1).reduce((a, r) => a + Number(r.amount), 0);
  const totalOut = list.filter((r) => r.cash_flow_type_id === 2).reduce((a, r) => a + Number(r.amount), 0);
  const byMethod = Object.entries(list.reduce<Record<string, number>>((a, r) => {
    a[r.payment_method] = (a[r.payment_method] ?? 0) + Number(r.signed_amount); return a;
  }, {}));

  return (
    <>
      {dept === 1 && <ServiceTabs />}
      <header className="page__head page__head--row">
        <div>
          <h1 className="h1">{t(dept === 2 ? 'cashTitleCns' : 'cashTitle')}</h1>
          <p className="muted">{t(dept === 2 ? 'cashHintCns' : 'cashHint')}</p>
        </div>
        <div className="row">
          <button className="btn btn--primary" onClick={() => setAdding(1)}>+ {t('moneyIn')}</button>
          <button className="btn btn--danger-ghost" onClick={() => setAdding(2)}>− {t('moneyOut')}</button>
        </div>
      </header>
      {message && <Notice kind="success">{message}</Notice>}

      <div className="toolbar">
        <button type="button" className="btn btn--ghost btn--small" onClick={() => setDay(addDays(day, -1))} aria-label={t('prevDay')}><span className="flip">←</span></button>
        <label className="field field--inline">
          <span className="sr-only">{t('date')}</span>
          <input className="field__input" type="date" value={day} max={today} onChange={(e) => e.target.value && setDay(e.target.value)} />
        </label>
        <button type="button" className="btn btn--ghost btn--small" onClick={() => setDay(addDays(day, 1))} disabled={day >= today} aria-label={t('nextDay')}><span className="flip">→</span></button>
        {day !== today && <button type="button" className="btn btn--ghost btn--small" onClick={() => setDay(today)}>{t('today')}</button>}
        <strong>{f.date(day)}</strong>
      </div>

      <div className="stats">
        <Stat label={t('moneyInTotal')} value={f.money(totalIn)} tone="green" />
        <Stat label={t('moneyOutTotal')} value={f.money(totalOut)} tone={totalOut > 0 ? 'red' : undefined} />
        <Stat label={t('netOfDay')} value={f.money(totalIn - totalOut)} />
        <Stat label={t('receiptsCount')} value={list.length} />
      </div>
      {byMethod.length > 0 && (
        <p className="muted small">{t('byMethod')}: {byMethod.map(([m, v]) => `${m} ${f.money(v)}`).join(' · ')}</p>
      )}

      {error && <Notice kind="error">{error}</Notice>}
      <div className="card card--flush">
        {loading && !data ? <div className="pad"><Spinner /></div> : list.length === 0 ? <Empty>{t('noReceiptsDay')}</Empty> : (
          <table className="table">
            <thead>
              <tr><th className="hide-sm">{t('time')}</th><th>{t('receiptNumber')}</th><th>{t('forWhat')}</th><th className="hide-sm">{t('counterparty')}</th>
                  <th className="hide-sm">{t('paymentMethod')}</th><th className="num">{t('amount')}</th><th className="hide-sm">{t('by')}</th></tr>
            </thead>
            <tbody>
              {list.map((r) => (
                <tr key={r.ledger_entry_id}>
                  <td className="hide-sm muted">{new Date(r.created_at).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' })}</td>
                  <td className="mono">{r.receipt_number}<EditInfo edits={edits.data?.[r.ledger_entry_id]} /></td>
                  <td>
                    {r.round_id ? `${r.content_name} · ${t('roundN', { n: r.round_number ?? '' })}` : r.level3_name}
                    <div className="muted small">{r.round_id ? r.level2_name : r.level1_name}</div>
                  </td>
                  <td className="hide-sm">{r.counterparty_person_id && dept === 1 ? <Link to={`/service/people/${r.counterparty_person_id}`}>{r.counterparty_name}</Link> : r.counterparty_name ?? '—'}</td>
                  <td className="hide-sm">{r.payment_method}</td>
                  <td className="num"><Money amount={r.amount} flow={r.cash_flow_type_id} /></td>
                  <td className="hide-sm muted small">{r.responsible_staff}</td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>
      {dept === 1 && <p className="muted small">{t('cashCourseHint')}</p>}

      {adding && <OtherMoneyForm dept={dept} flow={adding} onClose={() => setAdding(null)}
                                 onSaved={(msg, d) => { setAdding(null); setMessage(msg); if (d !== day) setDay(d); else reload(); }} />}
    </>
  );
}

type CategoryOption = {
  category_id: number; full_path: string; level0_id: number; level0_name: string; level1_id: number; level1_name: string;
  level2_id: number; level2_name: string; level3_name: string; content_id: number | null;
};
type RoundOption = { round_id: number; round_number: number; start_date: string | null };

/** Money in / out that is not for a course or a person (snacks, supplies, ...). */
function OtherMoneyForm({ dept, flow, onClose, onSaved }: { dept: 1 | 2; flow: 1 | 2; onClose: () => void; onSaved: (msg: string, day: string) => void }) {
  const { t, lang, codeText } = useI18n();
  const { list, setting } = useData();
  const today = todayISO(setting('TimeZone', 'Africa/Cairo'));
  const [l1, setL1] = useState('');
  const [l2, setL2] = useState('');
  const [category, setCategory] = useState('');
  const [round, setRound] = useState('');
  const [amount, setAmount] = useState('');
  const [method, setMethod] = useState('1');
  const [receipt, setReceipt] = useState('');
  const [date, setDate] = useState(today);
  const [who, setWho] = useState('');
  const [notes, setNotes] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');

  // The finance tree, chosen level by level, with the same names as the cash Excel sheet:
  // general item -> total item -> item -> item classification.
  const cats = useLoad(async () => {
    let q = supabase.from('category_paths')
      .select('category_id, full_path, level0_id, level0_name, level1_id, level1_name, level2_id, level2_name, level3_name, content_id')
      .eq('department_id', dept).eq('cash_flow_type_id', flow).eq('is_selectable', true).eq('is_counsellor_row', false);
    // money in for a course is taken on the person / round page; money out (an expense) may be for one round of a course
    if (flow === 1) q = q.is('content_id', null);
    return rows<CategoryOption[]>(await q.order('full_path'));
  }, [flow, dept]);

  // an expense for a course belongs to one round of that course
  const courseId = (cats.data ?? []).find((c) => String(c.category_id) === category)?.content_id ?? null;
  const rounds = useLoad(async () => courseId == null ? [] :
    rows<RoundOption[]>(await supabase.from('round_summary').select('round_id, round_number, start_date').eq('content_id', courseId)
      .order('round_number', { ascending: false })), [courseId]);

  async function submit(e: FormEvent) {
    e.preventDefault();
    if (!category) return setError(t('errChooseCategory'));
    if (courseId != null && !round) return setError(t('errChooseRound'));
    if (!amount || isNaN(Number(amount)) || Number(amount) <= 0) return setError(codeText('amount_invalid'));
    if (!receipt.trim()) return setError(codeText('receipt_required'));
    if (!date) return setError(codeText('date_required'));
    setError(''); setBusy(true);
    const r = await callRule('ledger_create', {
      p_category_id: Number(category), p_amount: Number(amount), p_payment_method_id: Number(method), p_receipt_number: receipt.trim(),
      p_entry_date: date, p_department_id: dept, p_round_id: courseId != null ? Number(round) : null, p_counterparty_name: who.trim() || null, p_notes: notes.trim() || null,
    });
    setBusy(false);
    if (!r.ok) return setError(codeText(r.code, r.msg));
    onSaved(flow === 1 ? t('moneyInSaved') : t('moneyOutSaved'), date);
  }

  const all = cats.data ?? [];
  const uniq = (xs: [number, string][]) => [...new Map(xs).entries()];
  const lv1 = uniq(all.map((c): [number, string] => [c.level1_id, c.level1_name]));
  const lv2 = uniq(all.filter((c) => String(c.level1_id) === l1).map((c): [number, string] => [c.level2_id, c.level2_name]));
  const lv3 = all.filter((c) => String(c.level2_id) === l2).map((c): [number, string] => [c.category_id, c.level3_name]);
  const options = lv1;
  return (
    <Drawer title={flow === 1 ? t('moneyIn') : t('moneyOut')} subtitle={flow === 1 ? t('otherMoneyHint') : t('otherMoneyHintOut')} onClose={onClose}>
      <form onSubmit={submit} noValidate>
        {error && <Notice kind="error">{error}</Notice>}
        {cats.loading ? <Spinner /> : all.length === 0 ? <Notice kind="info">{t('noOtherCategories')}</Notice> : (<>
          <div className="grid2">
            <SelectField label={t('catLevel0')} value={String(all[0].level0_id)} disabled options={[[all[0].level0_id, rootName(all[0].level0_name, lang === 'ar')]]} />
            <SelectField label={t('catLevel1') + ' *'} value={l1} placeholder={t('choose')} options={lv1}
                         onChange={(e) => { setL1(e.target.value); setL2(''); setCategory(''); setRound(''); }} />
          </div>
          <div className="grid2">
            <SelectField label={t('catLevel2') + ' *'} value={l2} placeholder={t('choose')} options={lv2} disabled={!l1}
                         onChange={(e) => { setL2(e.target.value); setCategory(''); setRound(''); }} />
            <SelectField label={t('catLevel3') + ' *'} value={category} placeholder={t('choose')} options={lv3} disabled={!l2}
                         onChange={(e) => { setCategory(e.target.value); setRound(''); }} />
          </div>
          {courseId != null && (rounds.loading ? <Spinner /> :
            <SelectField label={t('roundForExpense') + ' *'} value={round} placeholder={t('choose')} onChange={(e) => setRound(e.target.value)}
                         options={(rounds.data ?? []).map((r): [number, string] => [r.round_id, t('roundN', { n: r.round_number }) + (r.start_date ? ` (${r.start_date})` : '')])} />)}
        </>)}
        <div className="grid2">
          <Field label={t('amount') + ' *'} value={amount} onChange={(e) => setAmount(e.target.value)} inputMode="decimal" dir="ltr" required autoFocus />
          <SelectField label={t('paymentMethod') + ' *'} value={method} onChange={(e) => setMethod(e.target.value)}
                       options={list('payment_methods').map((x): [number, string] => [x.id, itemName(x, lang)])} />
        </div>
        <div className="grid2">
          <Field label={t('receiptNumber') + ' *'} value={receipt} onChange={(e) => setReceipt(e.target.value)} dir="ltr" required />
          <Field label={t('date') + ' *'} type="date" value={date} max={today} onChange={(e) => setDate(e.target.value)} required />
        </div>
        <Field label={flow === 1 ? t('receivedFrom') : t('paidTo')} value={who} onChange={(e) => setWho(e.target.value)} />
        <TextAreaField label={t('notesOptional')} value={notes} onChange={(e) => setNotes(e.target.value)} rows={2} />
        <div className="row drawer__actions">
          <button className="btn btn--primary" disabled={busy || options.length === 0}>{busy ? t('saving') : t('save')}</button>
          <button type="button" className="btn btn--ghost" onClick={onClose}>{t('cancel')}</button>
        </div>
      </form>
    </Drawer>
  );
}

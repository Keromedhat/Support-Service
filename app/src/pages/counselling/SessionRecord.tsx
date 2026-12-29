import { useState } from 'react';
import { Link } from 'react-router-dom';
import { supabase } from '../../lib/supabase';
import { itemName, useData, useLoad } from '../../lib/data';
import { Field, Notice, SearchSelect, SelectField, Spinner, TextAreaField } from '../../components/ui';
import { useAsk } from '../../components/prompt';
import { answerNotice, callCns, PaymentDialog, useL, type CnsSession, type Msg } from './common';

type Therapist = {
  therapist_id: string; full_name: string; phone: string | null; accepts_individual: boolean; accepts_couple: boolean;
  price_individual: number | null; price_couple: number | null;
};
type Beneficiary = { beneficiary_id: string; full_name: string; person_code: string | null; phone: string | null };

/** The local date and time as the datetime box wants it ("2026-12-29T18:30"), from now. */
function nowLocal() {
  const d = new Date();
  const p = (n: number) => String(n).padStart(2, '0');
  return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())}T${p(d.getHours())}:${p(d.getMinutes())}`;
}

/**
 * Recording a session on the accounts screen: it happened, it did not, or it was cancelled.
 * The session is a real booking row (the dashboard, the beneficiaries and the report read it like any
 * other), and the money taken here is a real payment on it.
 */
export function SessionRecord({ onSaved }: { onSaved: (msg: Msg) => void }) {
  const { L, ar, lang } = useL();
  const ask = useAsk();
  const { list } = useData();
  const [therapist, setTherapist] = useState('');
  const [type, setType] = useState<'individual' | 'couple'>('individual');
  const [when, setWhen] = useState(nowLocal());
  const [duration, setDuration] = useState('60');
  const [who, setWho] = useState('');                 // an existing beneficiary, or '' for a new one
  const [newName, setNewName] = useState('');
  const [newPhone, setNewPhone] = useState('');
  const [price, setPrice] = useState('');
  const [paid, setPaid] = useState('');
  const [method, setMethod] = useState('cash');
  const [note, setNote] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');

  const [paying, setPaying] = useState<CnsSession | null>(null);

  const { data, loading, reload } = useLoad(async () => {
    const [t, b, s] = await Promise.all([
      supabase.from('cns_therapists').select('therapist_id,full_name,phone,accepts_individual,accepts_couple,price_individual,price_couple,is_active').eq('is_active', true).order('full_name'),
      supabase.from('cns_beneficiaries').select('beneficiary_id,full_name,person_code,phone').eq('is_active', true).order('full_name').limit(2000),
      supabase.from('cns_sessions').select('*').eq('status', 'attended').order('starts_at', { ascending: false }).limit(100),
    ]);
    return {
      therapists: (t.data as Therapist[]) ?? [],
      beneficiaries: (b.data as Beneficiary[]) ?? [],
      // sessions that were attended and still owe money: a part payment is finished from here
      owing: ((s.data as CnsSession[]) ?? []).filter((x) => Number(x.remaining ?? 0) > 0),
      loadError: t.error?.message ?? b.error?.message ?? s.error?.message ?? '',
    };
  }, []);

  const chosen = (data?.therapists ?? []).find((t) => t.therapist_id === therapist);
  // the counsellor's own price for the type chosen, until he types another one
  const suggested = chosen ? (type === 'couple' ? chosen.price_couple : chosen.price_individual) : null;

  const pickTherapist = (id: string) => {
    setTherapist(id);
    const t = (data?.therapists ?? []).find((x) => x.therapist_id === id);
    const p = t ? (type === 'couple' ? t.price_couple : t.price_individual) : null;
    setPrice(p == null ? '' : String(p));
    setPaid(p == null ? '' : String(p));
    const okIndividual = t?.accepts_individual ?? true;
    const okCouple = t?.accepts_couple ?? true;
    if (type === 'individual' && !okIndividual && okCouple) setType('couple');
    if (type === 'couple' && !okCouple && okIndividual) setType('individual');
  };

  const pickType = (v: 'individual' | 'couple') => {
    setType(v);
    const p = chosen ? (v === 'couple' ? chosen.price_couple : chosen.price_individual) : null;
    setPrice(p == null ? '' : String(p));
    setPaid(p == null ? '' : String(p));
  };

  const record = async (outcome: 'attended' | 'no_show' | 'cancelled') => {
    setError('');
    if (!therapist) return setError(L('اختار المشير', 'Choose the counsellor'));
    if (!when) return setError(L('التاريخ والوقت مطلوبين', 'The date and time are required'));
    if (!who && !newName.trim()) return setError(L('اختار مستفيد أو اكتب اسمه', 'Choose a beneficiary or write the name'));
    if (outcome === 'attended' && !Number(price)) return setError(L('اكتب سعر الجلسة', 'Write the session price'));
    if (outcome === 'attended' && Number(paid) > Number(price)) return setError(L('المدفوع أكبر من السعر', 'The paid amount is more than the price'));

    let reason: string | null = null;
    if (outcome === 'cancelled') {
      reason = await ask({ title: L('سبب الإلغاء', 'Why was it cancelled'), label: L('السبب', 'Reason'), multiline: true });
      if (reason == null) return;
    }

    setBusy(true);
    const r = await callCns('cns_session_record', {
      p_therapist_id: therapist,
      p_beneficiary_id: who || null,
      p_session_type: type,
      p_starts_at: new Date(when).toISOString(),
      p_duration: Number(duration) || 60,
      p_outcome: outcome,
      p_price: outcome === 'attended' ? Number(price) : null,
      p_paid: outcome === 'attended' ? (Number(paid) || 0) : 0,
      p_method: method,
      p_beneficiary_name: who ? null : newName.trim(),
      p_beneficiary_phone: who ? null : (newPhone.trim() || null),
      p_reason: reason,
      p_note: note.trim() || null,
    });
    setBusy(false);
    if (!r.ok) return setError(String(r.msg ?? answerNotice(r, ar).text));
    onSaved(answerNotice(r, ar));
    setNote(''); setNewName(''); setNewPhone(''); setWho('');
    void reload();
  };

  const therapists = data?.therapists ?? [];
  const typeOptions: ['individual' | 'couple', string][] = [];
  if (chosen?.accepts_individual !== false) typeOptions.push(['individual', L('فردي', 'Individual')]);
  if (chosen?.accepts_couple !== false) typeOptions.push(['couple', L('زوجي', 'Couple')]);

  return (
    <div className="card pad">
      <h3 className="h3">{L('تسجيل جلسة', 'Record a session')}</h3>
      <p className="muted small">
        {L('الجلسة بتتسجل هنا كجلسة حقيقية، فبتظهر في لوحة المركز والمستفيدين والتقرير، والفلوس بتتسجل على حسابها.',
           'The session is recorded as a real session, so it shows on the centre dashboard, the beneficiaries and the report, and the money is recorded with it.')}
      </p>
      {data?.loadError && <Notice kind="error">{data.loadError}</Notice>}
      {loading && !data ? <Spinner /> : therapists.length === 0 ? (
        <Notice kind="info">
          {L('مفيش مشيرين مسجلين لسه. ضيف المشيرين الأول من صفحة المشيرين وبعدين ارجع هنا.',
             'No counsellors yet. Add them from the Counsellors screen first, then come back here.')}
          {' '}<Link to="/counselling/counsellors">{L('صفحة المشيرين', 'Counsellors')}</Link>
        </Notice>
      ) : (
        <>
          {error && <Notice kind="error">{error}</Notice>}
          <div className="grid2">
            <SearchSelect label={L('المشير', 'Counsellor') + ' *'} value={therapist}
                          placeholder={L('اكتب اسم المشير أو افتح القايمة', 'Type the counsellor or open the list')}
                          onChange={pickTherapist}
                          options={therapists.map((t) => ({ value: t.therapist_id, label: t.full_name, sub: t.phone ?? '' }))} />
            <SelectField label={L('نوع الجلسة', 'Session type')} value={type}
                         onChange={(e) => pickType(e.target.value as 'individual' | 'couple')}
                         options={typeOptions} />
          </div>
          <div className="grid2">
            <Field label={L('التاريخ والوقت', 'Date and time') + ' *'} type="datetime-local" value={when} onChange={(e) => setWhen(e.target.value)} />
            <Field label={L('المدة (دقيقة)', 'Length (minutes)')} type="number" min="30" max="480" step="15" value={duration}
                   onChange={(e) => setDuration(e.target.value)} dir="ltr" />
          </div>
          <div className="grid2">
            <SearchSelect label={L('المستفيد', 'Beneficiary')} value={who}
                          placeholder={L('اكتب اسم المستفيد أو افتح القايمة', 'Type the beneficiary or open the list')}
                          onChange={(v) => setWho(v)}
                          options={(data?.beneficiaries ?? []).map((b) => ({
                            value: b.beneficiary_id, label: b.full_name,
                            sub: [b.person_code, b.phone].filter(Boolean).join(' · '),
                          }))}
                          emptyLabel={L('مستفيد جديد — سيبها فاضية واكتب اسمه تحت', 'A new beneficiary - leave it empty and write the name below')}
                          createLabel={(q) => L(`مستفيد جديد اسمه «${q}»`, `A new beneficiary called "${q}"`)}
                          onCreate={(q) => { setWho(''); setNewName(q); }}
                          hint={L('لو مش لاقيه، اكتب اسمه وهيتعمل مستفيد جديد بالاسم ده.',
                                  'When the name is not there, typing it offers a new beneficiary with that name.')} />
            <Field label={L('ملاحظات', 'Notes')} value={note} onChange={(e) => setNote(e.target.value)} />
          </div>
          {!who && (
            <div className="grid2">
              <Field label={L('اسم المستفيد الجديد', 'New beneficiary name')} value={newName} onChange={(e) => setNewName(e.target.value)} />
              <Field label={L('تليفونه', 'Phone')} value={newPhone} onChange={(e) => setNewPhone(e.target.value)} dir="ltr" inputMode="tel" />
            </div>
          )}
          <div className="grid2">
            <Field label={L('سعر الجلسة', 'Session price')} value={price} onChange={(e) => setPrice(e.target.value)} inputMode="decimal" dir="ltr"
                   hint={suggested == null ? L('المشير مالوش سعر متسجل، اكتب السعر.', 'This counsellor has no price set - write it.') : undefined} />
            <Field label={L('المدفوع', 'Paid')} value={paid} onChange={(e) => setPaid(e.target.value)} inputMode="decimal" dir="ltr"
                   hint={L('كامل أو جزء، وسيبها صفر لو مدفعش.', 'All or part of it; leave it zero when nothing was paid.')} />
          </div>
          <SelectField label={L('طريقة الدفع', 'Payment method')} value={method} onChange={(e) => setMethod(e.target.value)}
                       options={list('payment_methods').map((x): [string, string] => [x.name.toLowerCase(), itemName(x, lang)])} />
          <div className="row" style={{ gap: 8, marginTop: 12, flexWrap: 'wrap' }}>
            <button className="btn btn--primary" disabled={busy} onClick={() => record('attended')}>
              {L('حضرت — سجّل الجلسة والفلوس', 'Attended - record it and the money')}</button>
            <button className="btn btn--ghost" disabled={busy} onClick={() => record('no_show')}>
              {L('لم يحضر', 'No show')}</button>
            <button className="btn btn--ghost" disabled={busy} onClick={() => record('cancelled')}>
              {L('ملغاة', 'Cancelled')}</button>
          </div>
          <p className="muted small" style={{ marginTop: 8 }}>
            {L('«لم يحضر» و«ملغاة» بيتسجلوا بالحالة بس، من غير فلوس. الإلغاء بيسألك عن السبب.',
               'No show and cancelled are recorded with the status only, and no money. Cancelling asks you for the reason.')}
          </p>

          {(data?.owing ?? []).length > 0 && (
            <>
              <h3 className="h3" style={{ marginTop: 18 }}>{L('جلسات عليها متأخرات', 'Sessions still owing')}</h3>
              <p className="muted small">{L('لو المستفيد دفع جزء وقت الجلسة، سجّل الباقي من هنا.', 'When only part was paid at the session, take the rest here.')}</p>
              <table className="table">
                <thead><tr><th>{L('التاريخ', 'Date')}</th><th>{L('المستفيد', 'Beneficiary')}</th><th>{L('المشير', 'Counsellor')}</th>
                  <th>{L('السعر', 'Price')}</th><th>{L('المدفوع', 'Paid')}</th><th>{L('الباقي', 'Remaining')}</th><th /></tr></thead>
                <tbody>
                  {(data!.owing).map((x) => (
                    <tr key={x.booking_id}>
                      <td className="muted small">{String(x.starts_at).slice(0, 10)}</td>
                      <td>{x.beneficiary_name}</td>
                      <td>{x.therapist_name}</td>
                      <td>{x.amount_due}</td>
                      <td>{x.paid}</td>
                      <td><b>{x.remaining}</b></td>
                      <td className="row" style={{ justifyContent: 'flex-end' }}>
                        <button className="btn btn--ghost btn--small" onClick={() => setPaying(x)}>{L('سجّل دفع', 'Take payment')}</button>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </>
          )}

          {paying && (
            <PaymentDialog bookingId={paying.booking_id} due={Number(paying.amount_due ?? 0)} remaining={Number(paying.remaining ?? 0)}
                           onClose={() => setPaying(null)}
                           onDone={(m) => { setPaying(null); onSaved(m); void reload(); }} />
          )}
        </>
      )}
    </div>
  );
}

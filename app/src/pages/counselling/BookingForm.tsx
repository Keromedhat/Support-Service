import { useMemo, useState } from 'react';
import { supabase } from '../../lib/supabase';
import { useLoad } from '../../lib/data';
import { Notice, SearchBox, Spinner } from '../../components/ui';
import { useDrawerPrint } from '../../components/print';
import { callCns, answerNotice, cairoISO, SESSION_TYPE, useL, type CnsBeneficiary, type CnsTherapist, type Msg } from './common';
import { cnsErrorText } from '../../lib/cnsErrors';

type Match = { therapist_id: string; full_name: string; hourly_price: number | null };
type Slot = { slot_start: string; slot_end: string };

/**
 * A new booking, made in the app the way the centre makes it: pick the beneficiary, then only the
 * counsellors the centre's own filter allows (age, marital status, session type), then only the slots
 * that counsellor is actually free in - and the centre's booking rule does the rest.
 */
export function BookingForm({ onClose, onSaved, initialBeneficiary }: { onClose: () => void; onSaved: () => void; initialBeneficiary?: string }) {
  useDrawerPrint();
  const { L, ar, f } = useL();
  const [q, setQ] = useState('');
  const [beneficiary, setBeneficiary] = useState(initialBeneficiary ?? '');
  const [type, setType] = useState<'individual' | 'couple'>('individual');
  const [date, setDate] = useState(() => new Date(Date.now() + 86400000).toISOString().slice(0, 10));
  const [duration, setDuration] = useState('60');
  const [therapist, setTherapist] = useState('');
  const [time, setTime] = useState('');
  const [showAll, setShowAll] = useState(false);
  const [slots, setSlots] = useState<Slot[] | null>(null);
  const [slotsBusy, setSlotsBusy] = useState(false);
  const [busy, setBusy] = useState(false);
  const [msg, setMsg] = useState<Msg>(null);
  const [confirmNow, setConfirmNow] = useState(true);

  const { data } = useLoad(async () => {
    const ben = await supabase.from('cns_beneficiaries')
      .select('beneficiary_id,full_name,phone,age,is_married,is_banned,is_active')
      .eq('is_active', true).order('full_name').limit(1000);
    return { beneficiaries: (ben.data as CnsBeneficiary[]) ?? [] };
  }, []);

  const chosen = (data?.beneficiaries ?? []).find((b) => b.beneficiary_id === beneficiary);
  const list = useMemo(() => {
    const all = data?.beneficiaries ?? [];
    const t = q.trim().toLowerCase();
    return (t ? all.filter((b) => `${b.full_name} ${b.phone ?? ''}`.toLowerCase().includes(t)) : all).slice(0, 60);
  }, [data, q]);

  // who the centre says can take this session
  const [matches, setMatches] = useState<Match[] | null>(null);
  const [allCounsellors, setAllCounsellors] = useState<CnsTherapist[]>([]);
  const loadTherapists = async () => {
    setMatches(null); setTherapist(''); setTime(''); setSlots(null);
    if (!beneficiary) return;
    if (showAll) {
      const r = await supabase.from('cns_therapists').select('*').eq('is_active', true).order('full_name');
      setAllCounsellors((r.data as CnsTherapist[]) ?? []);
      setMatches(((r.data as CnsTherapist[]) ?? []).map((t) => ({ therapist_id: t.therapist_id, full_name: t.full_name, hourly_price: t.price_individual })));
      return;
    }
    const r = await callCns('cns_matching_therapists', {
      p_beneficiary_id: beneficiary, p_session_type: type, p_starts_at: cairoISO(date, '10:00'),
    });
    setMatches(r.ok ? ((r.rows as Match[]) ?? []) : []);
    if (!r.ok) setMsg(answerNotice(r, ar));
  };

  const loadSlots = async (th: string) => {
    setSlotsBusy(true); setSlots(null); setTime('');
    const r = await callCns('cns_free_slots', { p_therapist_id: th, p_from: date, p_to: date, p_duration: Number(duration), p_step: 30 });
    setSlotsBusy(false);
    setSlots(r.ok ? ((r.rows as Slot[]) ?? []) : []);
    if (!r.ok) setMsg(answerNotice(r, ar));
  };

  const save = async () => {
    setBusy(true); setMsg(null);
    const r = await callCns('cns_booking_create', {
      p_beneficiary_id: beneficiary, p_therapist_id: therapist, p_session_type: type,
      p_starts_at: cairoISO(date, time), p_duration: Number(duration),
    });
    if (r.ok && confirmNow) {
      const c = await callCns('cns_booking_confirm', { p_booking_id: String(r.booking_id) });
      setBusy(false);
      if (!c.ok) { setMsg(answerNotice(c, ar)); onSaved(); return; }
    } else setBusy(false);
    const n = answerNotice(r, ar);
    setMsg(n);
    if (r.ok) { onSaved(); onClose(); }
  };

  const timeOf = (iso: string) => new Intl.DateTimeFormat('en-GB', { timeZone: 'Africa/Cairo', hour: '2-digit', minute: '2-digit' }).format(new Date(iso));

  return (
    <div className="drawer" role="dialog" aria-modal="true">
      <div className="drawer__scrim" onClick={onClose} />
      <section className="drawer__panel drawer__panel--wide">
        <header className="drawer__head">
          <div><h2 className="drawer__title">{L('حجز جديد', 'New booking')}</h2>
            <div className="muted small">{L('المستفيد ← المشير ← الميعاد', 'Beneficiary → counsellor → slot')}</div></div>
          <button className="drawer__close" onClick={onClose} aria-label={L('إغلاق', 'Close')}>×</button>
        </header>
        <div className="drawer__body">
          {msg && <Notice kind={msg.kind}>{msg.text}</Notice>}

          <h3 className="h3">{L('١. المستفيد', '1. The beneficiary')}</h3>
          <SearchBox value={q} onChange={setQ} placeholder={L('ابحث بالاسم أو الموبايل', 'Search by name or mobile')} />
          <div className="field">
            <select className="field__input field__select" value={beneficiary}
                    onChange={(e) => { setBeneficiary(e.target.value); setMatches(null); setSlots(null); setTherapist(''); setTime(''); }}>
              <option value="">{L('اختر المستفيد', 'Choose the beneficiary')}</option>
              {list.map((b) => (
                <option key={b.beneficiary_id} value={b.beneficiary_id}>
                  {b.full_name}{b.phone ? ` — ${b.phone}` : ''}{b.is_banned ? L(' (موقوف)', ' (banned)') : ''}
                </option>
              ))}
            </select>
          </div>
          {chosen && (chosen.age == null || chosen.is_married == null) && (
            <Notice kind="info">{L('السن أو الحالة الاجتماعية مش متسجلين للمستفيد، فممكن بعض المشيرين ميتعرضوش. سجّلهم من ملفه لو محتاج.',
                                    'The age or marital status is not recorded, so some counsellors will not be offered. Fill them in from the beneficiary file if needed.')}</Notice>
          )}

          <h3 className="h3">{L('٢. نوع الجلسة والميعاد', '2. Session type and day')}</h3>
          <div className="grid2">
            <label className="field"><span className="field__label">{L('النوع', 'Type')}</span>
              <select className="field__input field__select" value={type}
                      onChange={(e) => { setType(e.target.value as 'individual' | 'couple'); setMatches(null); setSlots(null); setTherapist(''); }}>
                <option value="individual">{L(SESSION_TYPE.individual.ar, SESSION_TYPE.individual.en)}</option>
                <option value="couple">{L(SESSION_TYPE.couple.ar, SESSION_TYPE.couple.en)}</option>
              </select></label>
            <label className="field"><span className="field__label">{L('اليوم', 'Day')}</span>
              <input className="field__input" type="date" value={date}
                     onChange={(e) => { setDate(e.target.value); setSlots(null); setTime(''); }} /></label>
            <label className="field"><span className="field__label">{L('المدة (دقيقة)', 'Minutes')}</span>
              <input className="field__input" inputMode="numeric" value={duration}
                     onChange={(e) => { setDuration(e.target.value); setSlots(null); setTime(''); }} /></label>
          </div>

          <h3 className="h3">{L('٣. المشير', '3. The counsellor')}</h3>
          <div className="row" style={{ gap: 8, flexWrap: 'wrap' }}>
            <button className="btn btn--primary btn--small" disabled={!beneficiary} onClick={loadTherapists}>
              {L('اعرض المشيرين المتاحين', 'Show the counsellors')}</button>
            <label className="row small" style={{ gap: 6 }}>
              <input type="checkbox" checked={showAll} onChange={(e) => { setShowAll(e.target.checked); setMatches(null); }} />
              {L('اعرض كل المشيرين (اختيار يدوي)', 'Show every counsellor (pick by hand)')}
            </label>
          </div>
          {matches === null ? (
            <p className="muted small">{L('اختار المستفيد واضغط الزرار، والمركز هو اللي يحدد مين ينفع للجلسة دي.',
                                            'Choose the beneficiary and press the button; the centre decides who can take this session.')}</p>
          ) : matches.length === 0 ? (
            <Notice kind="error">{L('مفيش مشير مطابق لقواعد المركز للجلسة دي. جرّب "اعرض كل المشيرين" أو راجع سن المستفيد.',
                                    'No counsellor matches the centre rules for this session. Try "show every counsellor", or check the age.')}</Notice>
          ) : (
            <div className="grid2">
              {matches.map((t) => (
                <button key={t.therapist_id} type="button"
                        className={`btn ${therapist === t.therapist_id ? 'btn--primary' : 'btn--ghost'}`}
                        style={{ justifyContent: 'space-between' }}
                        onClick={() => { setTherapist(t.therapist_id); void loadSlots(t.therapist_id); }}>
                  <span>{t.full_name}</span>
                  <span className="muted small">{t.hourly_price != null ? f.money(t.hourly_price) : L('بدون سعر', 'no price')}</span>
                </button>
              ))}
            </div>
          )}

          {therapist && (
            <>
              <h3 className="h3">{L('٤. الميعاد المتاح', '4. A free slot')}</h3>
              {slotsBusy ? <Spinner /> : !slots || slots.length === 0 ? (
                <Notice kind="info">{L('مفيش مواعيد فاضية للمشير في اليوم ده.', 'The counsellor has no free slot that day.')}</Notice>
              ) : (
                <div className="row" style={{ gap: 6, flexWrap: 'wrap' }}>
                  {slots.map((s) => (
                    <button key={s.slot_start} type="button"
                            className={`btn btn--small ${time === timeOf(s.slot_start) ? 'btn--primary' : 'btn--ghost'}`}
                            onClick={() => setTime(timeOf(s.slot_start))}>{timeOf(s.slot_start)}</button>
                  ))}
                </div>
              )}
            </>
          )}

          <label className="row small" style={{ gap: 6, marginTop: 12 }}>
            <input type="checkbox" checked={confirmNow} onChange={(e) => setConfirmNow(e.target.checked)} />
            {L('أكد الحجز فوراً (بدون تأكيد يفضل محجوز ٣٠ دقيقة بس)', 'Confirm it now (unconfirmed holds for 30 minutes only)')}
          </label>

          <div className="row" style={{ justifyContent: 'flex-end', marginTop: 12 }}>
            <button className="btn btn--primary" disabled={busy || !beneficiary || !therapist || !time} onClick={save}>
              {L('احجز', 'Book')}</button>
          </div>
          <p className="muted small">{cnsErrorText('OUTSIDE_AVAILABILITY', null, ar) + ' ' + L('المركز بيرفض أي وقت بره مواعيد المشير أو محجوز.', 'The centre refuses a time outside the counsellor hours or already taken.')}</p>
        </div>
      </section>
    </div>
  );
}

import { useEffect, useMemo, useState } from 'react';
import { supabase } from '../../lib/supabase';
import { todayISO, useLoad } from '../../lib/data';
import { Chip, Empty, Notice, SearchBox, Spinner } from '../../components/ui';
import { Icon, icons } from '../../components/Layout';
import { BookingForm } from './BookingForm';
import { PrintHead, printPage, useDrawerPrint } from '../../components/print';
import { useAsk } from '../../components/prompt';
import {
  answerNotice, callCns, CancelDialog, cairoISO, CounsellingTabs, downloadCsv, Pager, PaymentDialog, PeriodBar,
  SESSION_TYPE, STATUS, useAutoRefresh, useL, usePeriod, type CnsBeneficiary, type CnsSession, type CnsTherapist, type Msg,
} from './common';

type Tab = 'sessions' | 'waiting' | 'affected';
type Waiting = { waiting_id: string; beneficiary_id: string; beneficiary_name: string; therapist_id: string; therapist_name: string; session_type: string; kind: string; status: string; created_at: string; note: string | null };
const PAGE = 25;

/** The centre's sessions and bookings in one screen: the sessions, the waiting list, and the people
 *  a counsellor's apology affected. */
export function Sessions() {
  useDrawerPrint();
  const { L, f, ar } = useL();
  const ask = useAsk();
  const [tab, setTab] = useState<Tab>('sessions');
  const [q, setQ] = useState('');
  const [status, setStatus] = useState('');
  const [page, setPage] = useState(1);
  const [busy, setBusy] = useState('');
  const [msg, setMsg] = useState<Msg>(null);
  const [booking, setBooking] = useState(false);
  const [pay, setPay] = useState<CnsSession | null>(null);
  const [cancel, setCancel] = useState<CnsSession | null>(null);
  const [move, setMove] = useState<CnsSession | null>(null);
  const [adding, setAdding] = useState(false);
  const period = usePeriod(30);

  const { data, loading, error, reload } = useLoad(async () => {
    const [sessions, waiting] = await Promise.all([
      supabase.from('cns_sessions').select('*')
        .gte('session_date', period.from).lte('session_date', period.to)
        .order('starts_at', { ascending: false }).limit(2000),
      supabase.from('cns_waiting').select('*').order('created_at', { ascending: true }).limit(400),
    ]);
    return {
      sessions: (sessions.data as CnsSession[]) ?? [],
      waiting: (waiting.data as Waiting[]) ?? [],
      loadError: sessions.error?.message ?? waiting.error?.message ?? '',
    };
  }, [period.from, period.to, tab]);
  useAutoRefresh(reload, 60000);

  useEffect(() => { setPage(1); }, [q, status, period.from, period.to, tab]);

  const act = async (name: string, args: Record<string, unknown>, label: string) => {
    setBusy(label); setMsg(null);
    const r = await callCns(name, args);
    setBusy('');
    setMsg(answerNotice(r, ar));
    if (r.ok) await reload();
    return r;
  };

  const statusOf = (s: string) => STATUS[s] ?? { ar: s, en: s, tone: 'grey' };
  const timeOf = (iso: string) => new Date(iso).toLocaleTimeString('en-GB', { timeZone: 'Africa/Cairo', hour: '2-digit', minute: '2-digit' });
  const filtered = useMemo(() => (data?.sessions ?? []).filter((s) =>
    (!status || s.status === status) &&
    (!q.trim() || `${s.beneficiary_name} ${s.therapist_name} ${s.beneficiary_phone ?? ''}`.toLowerCase().includes(q.trim().toLowerCase()))),
    [data, q, status]);
  const pages = Math.max(1, Math.ceil(filtered.length / PAGE));
  const pageRows = filtered.slice((page - 1) * PAGE, page * PAGE);

  const exportCsv = () => downloadCsv(
    `counselling-sessions-${period.from}-${period.to}.csv`,
    [L('الوقت', 'When'), L('المستفيد', 'Beneficiary'), L('الموبايل', 'Mobile'), L('المشير', 'Counsellor'), L('النوع', 'Type'),
     L('الحالة', 'Status'), L('المصدر', 'Source'), L('المطلوب', 'Due'), L('المدفوع', 'Paid'), L('المتبقي', 'Remaining'), L('السبب', 'Reason')],
    filtered.map((s) => [f.dateTime(s.starts_at), s.beneficiary_name, s.beneficiary_phone ?? '', s.therapist_name,
      (ar ? SESSION_TYPE[s.session_type]?.ar : SESSION_TYPE[s.session_type]?.en) ?? s.session_type,
      ar ? statusOf(s.status).ar : statusOf(s.status).en, s.source ?? '', s.amount_due ?? '', s.paid ?? 0,
      s.remaining ?? '', s.cancel_reason ?? '']));

  return (
    <>
      <CounsellingTabs />
      <header className="page__head page__head--row page__head--line">
        <div>
          <h1 className="h1">{L('الجلسات والحجوزات', 'Sessions & bookings')}</h1>
          <p className="muted">{L('كل جلسة في صف واحد: الوقت والمستفيد والمشير والحالة والمبلغ، وكل زرار بيفتح الإجراء بتاعه.',
                                   'One row per session: time, beneficiary, counsellor, status and money - each button opens its own step.')}</p>
        </div>
        <button className="btn btn--primary btn--small" onClick={() => setBooking(true)}>
          <Icon d={icons.calendar} size={17} /> {L('حجز جديد', 'New booking')}</button>
      </header>

      <PrintHead title={L('الجلسات والحجوزات', 'Sessions & bookings')} subtitle={`${L('من', 'From')} ${period.from} ${L('إلى', 'To')} ${period.to}`} />
      {(error || data?.loadError) && <Notice kind="error">{error || data?.loadError}</Notice>}
      {msg && <Notice kind={msg.kind}>{msg.text}</Notice>}

      <div className="tabs" role="tablist">
        {([['sessions', 'الجلسات', 'Sessions'], ['waiting', 'قائمة الانتظار', 'Waiting list'], ['affected', 'متأثرون بإلغاء', 'Affected by a cancellation']] as [Tab, string, string][])
          .map(([k, a, e]) => (
            <button key={k} role="tab" aria-selected={tab === k} className={`tabs__item${tab === k ? ' active' : ''}`} onClick={() => setTab(k)}>{L(a, e)}</button>
          ))}
      </div>

      {tab !== 'waiting' && (
        <div className="card card--flush">
          <div className="card-bar" style={{ flexWrap: 'wrap', gap: 8 }}>
            <SearchBox value={q} onChange={setQ} placeholder={L('ابحث بالاسم أو الموبايل', 'Search by name or mobile')} />
            <select className="field__input field__select" style={{ maxWidth: 190 }} value={status} onChange={(e) => setStatus(e.target.value)}>
              <option value="">{L('كل الحالات', 'Every status')}</option>
              {Object.entries(STATUS).map(([k, v]) => <option key={k} value={k}>{L(v.ar, v.en)}</option>)}
            </select>
            <PeriodBar period={period} />
            <span className="row" style={{ marginInlineStart: 'auto', gap: 6 }}>
              <button className="btn btn--ghost btn--small" onClick={exportCsv}>{L('CSV', 'CSV')}</button>
              <button className="btn btn--ghost btn--small" onClick={printPage}>{L('طباعة', 'Print')}</button>
              <button className="btn btn--ghost btn--small" onClick={() => void reload()}>{L('تحديث', 'Refresh')}</button>
            </span>
          </div>

          {loading && !data ? <div className="pad"><Spinner /></div> : pageRows.length === 0 ? <Empty>{L('لا توجد جلسات في المدة دي', 'No sessions in this period')}</Empty> : (
            <>
              <div className="cns-slist">
                {pageRows.map((s) => {
                  const st = statusOf(s.status);
                  const due = Number(s.amount_due ?? 0), paid = Number(s.paid ?? 0), rem = Number(s.remaining ?? 0);
                  const b = busy === s.booking_id;
                  return (
                    <article key={s.booking_id} className={`cns-srow st-${s.status}`}>
                      <div className="cns-srow__time">
                        <b>{timeOf(s.starts_at)}</b>
                        <small>{L('حتى', 'to')} {timeOf(s.ends_at)}</small>
                        <small>{s.room_name}</small>
                      </div>
                      <div className="cns-srow__main">
                        <h3>{s.beneficiary_name}
                          {s.beneficiary_age ? <small> {s.beneficiary_age} {L('سنة', 'y')}</small> : null}</h3>
                        <div className="cns-srow__meta">
                          {L('مع', 'with')} {s.therapist_name} · {L('جلسة', 'session')} {ar ? (SESSION_TYPE[s.session_type]?.ar ?? s.session_type) : s.session_type} · {Number(s.duration_minutes ?? 0) / 60} {L('ساعة', 'h')}
                          {s.beneficiary_phone && <> · <bdi className="mono">{s.beneficiary_phone}</bdi></>}
                        </div>
                        {s.status === 'attended' && (
                          <div className="cns-srow__money">
                            <span>{L('المستحق', 'Due')} <b>{f.money(due)}</b></span>
                            <span>{L('دفع المستفيد', 'Paid')} <b>{f.money(paid)}</b></span>
                            <span className={rem <= 0 ? 'rem zero' : 'rem'}>{L('المتبقي', 'Left')} <b>{f.money(rem)}</b></span>
                            {Number(s.funded ?? 0) > 0 && <span>{L('منهم', 'incl.')} {f.money(Number(s.funded))} {L('من التبرعات', 'from donations')}</span>}
                          </div>
                        )}
                        {(s.cancel_reason || s.is_late_cancel) && (
                          <div className="cns-srow__meta">
                            {s.cancel_reason}{s.is_late_cancel && <span> {L('إلغاء متأخر', 'late cancel')}</span>}
                          </div>
                        )}
                      </div>
                      <div className="cns-srow__status"><Chip tone={st.tone as never}>{ar ? st.ar : st.en}</Chip></div>
                      <div className="cns-srow__acts">
                        {s.status === 'held' && <button className="btn btn--primary btn--small" disabled={b} onClick={() => act('cns_booking_confirm', { p_booking_id: s.booking_id }, s.booking_id)}>{L('تأكيد', 'Confirm')}</button>}
                        {s.status === 'confirmed' && <>
                          <button className="btn btn--ok btn--small" disabled={b} onClick={() => act('cns_booking_attend', { p_booking_id: s.booking_id, p_attended: true }, s.booking_id)}>{L('حضر', 'Attended')}</button>
                          <button className="btn btn--no btn--small" disabled={b} onClick={() => act('cns_booking_attend', { p_booking_id: s.booking_id, p_attended: false }, s.booking_id)}>{L('لم يحضر', 'No-show')}</button>
                        </>}
                        {s.status === 'attended' && <button className="btn btn--ghost btn--small" disabled={b} onClick={() => setPay(s)}>{L('تسجيل دفع', 'Payment')}</button>}
                        {['held', 'confirmed'].includes(s.status) && <>
                          <button className="btn btn--ghost btn--small" disabled={b} onClick={() => setMove(s)}>{L('تأجيل', 'Move')}</button>
                          <button className="btn btn--ghost btn--small" disabled={b} onClick={() => setCancel(s)}>{L('إلغاء', 'Cancel')}</button>
                        </>}
                        {['attended', 'no_show'].includes(s.status) && (
                          <button className="btn btn--ghost btn--small" disabled={b}
                                  onClick={async () => {
                                    const reason = await ask({ title: L('سبب تصحيح الحضور', 'Reason for the correction'), label: L('السبب', 'Reason'), multiline: true });
                                    if (reason == null) return;
                                    const to = s.status === 'attended' ? 'no_show' : 'attended';
                                    const r = await callCns('cns_attendance_correct', { p_booking_id: s.booking_id, p_to: to, p_reason: reason || 'تصحيح' });
                                    if (!r.ok) { setMsg(answerNotice(r, ar)); return; }
                                    setMsg({ kind: 'success', text: L('اتصحح الحضور.', 'Attendance corrected.') });
                                    await reload();
                                  }}>
                            {L('تصحيح الحضور', 'Fix attendance')}
                          </button>
                        )}
                      </div>
                    </article>
                  );
                })}
              </div>
              <Pager page={page} pages={pages} onPage={setPage} total={filtered.length} />
            </>
          )}
        </div>
      )}

      {tab === 'waiting' && (
        <div className="card card--flush">
          <div className="card-bar">
            <button className="btn btn--primary btn--small" onClick={() => setAdding(true)}>{L('أضف للانتظار', 'Add to the waiting list')}</button>
          </div>
          {loading && !data ? <div className="pad"><Spinner /></div> : (data?.waiting ?? []).length === 0 ? <Empty>{L('قائمة الانتظار فاضية', 'The waiting list is empty')}</Empty> : (
            <div className="cns-tlist">
              {data!.waiting.map((w) => (
                <div key={w.waiting_id} className="cns-trow">
                  <div>
                    <b>{w.beneficiary_name}</b> <Chip tone="blue">{w.status}</Chip>
                    <div className="cns-trow__meta">
                      {L('عند', 'with')} {w.therapist_name} · {w.kind === 'returning' ? L('عائد', 'Returning') : L('جديد', 'New')} · {L('من', 'since')} {f.date(w.created_at)}
                    </div>
                  </div>
                  <div className="cns-trow__acts">
                    {w.status === 'waiting' && <button className="btn btn--ghost btn--small" disabled={busy === w.waiting_id}
                      onClick={() => act('cns_waiting_set_status', { p_waiting_id: w.waiting_id, p_status: 'offered' }, w.waiting_id)}>{L('اعرض عليه موعد', 'Offer a slot')}</button>}
                    <button className="btn btn--primary btn--small" disabled={busy === w.waiting_id}
                            onClick={async () => {
                              const day = await ask({ title: L('يوم الحجز', 'Booking day'), label: L('اليوم', 'Day'), type: 'date', defaultValue: todayISO(), required: true });
                              if (!day) return;
                              const r = await callCns('cns_free_slots', { p_therapist_id: w.therapist_id, p_from: day, p_to: day, p_duration: 60, p_step: 30 });
                              const slots = (r.rows as { slot_start: string }[]) ?? [];
                              if (!slots.length) { setMsg({ kind: 'error', text: L('مفيش مواعيد فاضية للمشير في اليوم ده.', 'No free slot that day.') }); return; }
                              const list = slots.slice(0, 20).map((s, i) => `${i + 1}) ${new Date(s.slot_start).toLocaleTimeString('en-GB', { timeZone: 'Africa/Cairo', hour: '2-digit', minute: '2-digit' })}`).join('\n');
                              const pick = await ask({
                                title: L('اختار الميعاد', 'Pick a slot'),
                                label: L('اكتب رقم الميعاد من القائمة', 'Write the slot number from the list'),
                                hint: list, defaultValue: '1', type: 'number', min: 1, max: slots.slice(0, 20).length, required: true,
                              });
                              const idx = Number(pick) - 1;
                              if (!slots[idx]) return;
                              await act('cns_waiting_book', { p_waiting_id: w.waiting_id, p_starts_at: slots[idx].slot_start, p_duration: 60 }, w.waiting_id);
                            }}>{L('احجز', 'Book')}</button>
                    <button className="btn btn--ghost btn--small" disabled={busy === w.waiting_id}
                            onClick={() => act('cns_waiting_remove', { p_waiting_id: w.waiting_id }, w.waiting_id)}>{L('شيله', 'Remove')}</button>
                  </div>
                </div>
              ))}
            </div>
          )}
        </div>
      )}

      {tab === 'affected' && (
        <div className="card card--flush">
          <div className="card-bar"><PeriodBar period={period} /></div>
          {loading && !data ? <div className="pad"><Spinner /></div> : (data?.sessions ?? []).filter((s) => s.status === 'cancelled_by_therapist').length === 0
            ? <Empty>{L('محدش اتأثر بإلغاء من مشير في المدة دي', 'No beneficiary was affected by a counsellor cancellation in this period')}</Empty> : (
            <div className="cns-tlist">
              {data!.sessions.filter((s) => s.status === 'cancelled_by_therapist').map((s) => (
                <div key={s.booking_id} className="cns-trow">
                  <div>
                    <b>{s.beneficiary_name}</b>
                    <div className="cns-trow__meta">
                      {L('اعتذار', 'Apology from')} {s.therapist_name} · {L('الجلسة كانت', 'session was')} {f.dateTime(s.starts_at)}
                      {s.beneficiary_phone && <> · <bdi className="mono">{s.beneficiary_phone}</bdi></>}
                      {s.cancel_reason && <> · {s.cancel_reason}</>}
                    </div>
                  </div>
                  <div className="cns-trow__acts">
                    <button className="btn btn--primary btn--small" onClick={() => setBooking(true)}>{L('احجز له من تاني', 'Book again')}</button>
                  </div>
                </div>
              ))}
            </div>
          )}
        </div>
      )}

      {booking && <BookingForm onClose={() => setBooking(false)} onSaved={async () => { await reload(); }} />}
      {pay && <PaymentDialog bookingId={pay.booking_id} due={Number(pay.amount_due ?? 0)} remaining={Number(pay.remaining ?? 0)}
                             onClose={() => setPay(null)} onDone={(m) => { setMsg(m); void reload(); }} />}
      {cancel && <CancelDialog session={cancel} onClose={() => setCancel(null)} onDone={(m) => { setMsg(m); void reload(); }} />}
      {move && <RescheduleDialog session={move} onClose={() => setMove(null)} onDone={(m) => { setMsg(m); void reload(); }} />}
      {adding && <AddWaitingDialog onClose={() => setAdding(false)} onDone={async (m) => { setMsg(m); setAdding(false); await reload(); }} />}

      <p className="muted small"><Icon d={icons.info} size={14} /> {L('الإلغاء المتأخر (أقل من ٢٤ ساعة) أو عدم الحضور بيسجل مخالفة وإيقاف أسبوع، زي قاعدة المركز بالظبط.',
                                                            'A late cancellation (under 24 hours) or a no-show records a violation and a one-week ban - the centre rule, unchanged.')}</p>
    </>
  );
}

/** Move a booking to another slot of the same counsellor. */
function RescheduleDialog({ session, onClose, onDone }: { session: CnsSession; onClose: () => void; onDone: (m: Msg) => void }) {
  const { L, ar } = useL();
  const [day, setDay] = useState(session.session_date);
  const [slots, setSlots] = useState<{ slot_start: string }[] | null>(null);
  const [busy, setBusy] = useState(false);
  const [msg, setMsg] = useState<Msg>(null);
  const timeOf = (iso: string) => new Date(iso).toLocaleTimeString('en-GB', { timeZone: 'Africa/Cairo', hour: '2-digit', minute: '2-digit' });

  const load = async () => {
    setSlots(null);
    const r = await callCns('cns_free_slots', { p_therapist_id: session.therapist_id, p_from: day, p_to: day, p_duration: session.duration_minutes, p_step: 30 });
    setSlots(r.ok ? ((r.rows as { slot_start: string }[]) ?? []) : []);
  };
  const save = async (iso: string) => {
    setBusy(true);
    const r = await callCns('cns_booking_reschedule', { p_booking_id: session.booking_id, p_starts_at: iso, p_duration: session.duration_minutes });
    setBusy(false);
    const n = answerNotice(r, ar);
    setMsg(n);
    if (r.ok) { onDone(n); onClose(); }
  };

  return (
    <div className="drawer" role="dialog" aria-modal="true">
      <div className="drawer__scrim" onClick={onClose} />
      <section className="drawer__panel">
        <header className="drawer__head">
          <div><h2 className="drawer__title">{L('تأجيل الجلسة', 'Move the session')}</h2>
            <div className="muted small">{session.beneficiary_name} — {session.therapist_name}</div></div>
          <button className="drawer__close" onClick={onClose} aria-label={L('إغلاق', 'Close')}>×</button>
        </header>
        <div className="drawer__body">
          {msg && <Notice kind={msg.kind}>{msg.text}</Notice>}
          <div className="row" style={{ gap: 8, alignItems: 'flex-end' }}>
            <label className="field" style={{ maxWidth: 180 }}><span className="field__label">{L('اليوم', 'Day')}</span>
              <input className="field__input" type="date" value={day} onChange={(e) => { setDay(e.target.value); setSlots(null); }} /></label>
            <button className="btn btn--primary btn--small" onClick={load}>{L('اعرض المواعيد', 'Show slots')}</button>
          </div>
          {slots && (slots.length === 0 ? <Notice kind="info">{L('مفيش مواعيد فاضية في اليوم ده.', 'No free slot that day.')}</Notice> : (
            <div className="row" style={{ gap: 6, flexWrap: 'wrap' }}>
              {slots.map((s) => (
                <button key={s.slot_start} className="btn btn--ghost btn--small" disabled={busy} onClick={() => save(s.slot_start)}>{timeOf(s.slot_start)}</button>
              ))}
            </div>
          ))}
        </div>
      </section>
    </div>
  );
}

/** Put a beneficiary on a counsellor's waiting list. */
function AddWaitingDialog({ onClose, onDone }: { onClose: () => void; onDone: (m: Msg) => void }) {
  const { L, ar } = useL();
  const [q, setQ] = useState('');
  const [beneficiary, setBeneficiary] = useState('');
  const [therapist, setTherapist] = useState('');
  const [type, setType] = useState<'individual' | 'couple'>('individual');
  const [busy, setBusy] = useState(false);
  const [msg, setMsg] = useState<Msg>(null);

  const { data } = useLoad(async () => {
    const [ben, th] = await Promise.all([
      supabase.from('cns_beneficiaries').select('beneficiary_id,full_name,phone').eq('is_active', true).order('full_name').limit(1000),
      supabase.from('cns_therapists').select('therapist_id,full_name').eq('is_active', true).order('full_name'),
    ]);
    return { beneficiaries: (ben.data as CnsBeneficiary[]) ?? [], counsellors: (th.data as CnsTherapist[]) ?? [] };
  }, []);

  const list = (data?.beneficiaries ?? []).filter((b) => !q.trim() || `${b.full_name} ${b.phone ?? ''}`.toLowerCase().includes(q.toLowerCase())).slice(0, 60);
  const save = async () => {
    setBusy(true);
    const r = await callCns('cns_waiting_add', { p_beneficiary_id: beneficiary, p_therapist_id: therapist, p_session_type: type });
    setBusy(false);
    const n = answerNotice(r, ar);
    setMsg(n);
    if (r.ok) onDone(n);
  };

  return (
    <div className="drawer" role="dialog" aria-modal="true">
      <div className="drawer__scrim" onClick={onClose} />
      <section className="drawer__panel">
        <header className="drawer__head">
          <div><h2 className="drawer__title">{L('أضف لقائمة الانتظار', 'Add to the waiting list')}</h2></div>
          <button className="drawer__close" onClick={onClose} aria-label={L('إغلاق', 'Close')}>×</button>
        </header>
        <div className="drawer__body">
          {msg && <Notice kind={msg.kind}>{msg.text}</Notice>}
          <SearchBox value={q} onChange={setQ} placeholder={L('ابحث بالاسم أو الموبايل', 'Search by name or mobile')} />
          <label className="field"><span className="field__label">{L('المستفيد', 'Beneficiary')}</span>
            <select className="field__input field__select" value={beneficiary} onChange={(e) => setBeneficiary(e.target.value)}>
              <option value="">{L('اختر', 'Choose')}</option>
              {list.map((b) => <option key={b.beneficiary_id} value={b.beneficiary_id}>{b.full_name}{b.phone ? ` — ${b.phone}` : ''}</option>)}
            </select></label>
          <label className="field"><span className="field__label">{L('المشير', 'Counsellor')}</span>
            <select className="field__input field__select" value={therapist} onChange={(e) => setTherapist(e.target.value)}>
              <option value="">{L('اختر', 'Choose')}</option>
              {data?.counsellors.map((t) => <option key={t.therapist_id} value={t.therapist_id}>{t.full_name}</option>)}
            </select></label>
          <label className="field"><span className="field__label">{L('النوع', 'Type')}</span>
            <select className="field__input field__select" value={type} onChange={(e) => setType(e.target.value as 'individual' | 'couple')}>
              <option value="individual">{L('فردي', 'Individual')}</option>
              <option value="couple">{L('زوجي', 'Couple')}</option>
            </select></label>
          <div className="row" style={{ justifyContent: 'flex-end' }}>
            <button className="btn btn--primary" disabled={busy || !beneficiary || !therapist} onClick={save}>{L('أضف', 'Add')}</button>
          </div>
        </div>
      </section>
    </div>
  );
}

import { useState } from 'react';
import { supabase } from '../../lib/supabase';
import { todayISO, useLoad } from '../../lib/data';
import { Chip, Notice, Spinner } from '../../components/ui';
import { useAsk } from '../../components/prompt';
import { PrintHead, printPage, useDrawerPrint } from '../../components/print';
import { answerNotice, callCns, cairoISO, CnsAvatar, dependentsList, historyRefusal, PHOTO_BUCKET, sessionFlagNames, sessionKindOf, SHARE_OPTIONS, useL, type CnsSessionKind, type Msg } from './common';

type Price = { id: number; session_type: string; hourly_price: number; effective_from: string; reason: string | null };
type Slot = { availability_id: string; kind: string; weekday: number | null; on_date: string | null; start_time: string | null; end_time: string | null; location_name: string | null; is_active: boolean };
type Detail = {
  therapist_id: string; full_name: string; phone: string | null; share_percent: number | null; accepts_individual: boolean;
  accepts_couple: boolean; married_only: boolean; min_age: number | null; max_age: number | null; is_active: boolean;
  archived_at: string | null; notes: string | null; price_individual: number | null; price_couple: number | null;
  slots_count: number; attended_total: number; upcoming_total: number; earned_total: number; paid_total: number;
};
const DAYS = ['الأحد', 'الاثنين', 'الثلاثاء', 'الأربعاء', 'الخميس', 'الجمعة', 'السبت'];

/** One counsellor's file: details, prices, slots, exceptions and an apology. */
export function CounsellorDetail({ therapistId, onClose, onChanged }:
  { therapistId: string; onClose: () => void; onChanged: (m: Msg) => void }) {
  useDrawerPrint();
  const { L, ar, f } = useL();
  const ask = useAsk();
  const [busy, setBusy] = useState(false);
  const [msg, setMsg] = useState<Msg>(null);
  const [edit, setEdit] = useState<{ full_name: string; phone: string; share: string; married_only: boolean; accepts_individual: boolean; accepts_couple: boolean; min_age: string; max_age: string; notes: string; description: string } | null>(null);
  const [photoPath, setPhotoPath] = useState<string | null>(null);
  const [uploading, setUploading] = useState(false);
  // the counts the safe delete refused on: the force path is only offered after that refusal
  const [refused, setRefused] = useState<Record<string, unknown> | null>(null);
  const [price, setPrice] = useState({ type: 'individual', amount: '', from: todayISO(), reason: '' });
  const [slot, setSlot] = useState({ kind: 'weekly', weekday: '0', on_date: '', start: '09:00', end: '17:00' });
  const [apology, setApology] = useState({ from: '', to: '', reason: '' });
  const [affected, setAffected] = useState<number | null>(null);
  // the browser's own date (the centre works in Cairo): toISOString() alone would be the UTC day
  const today = new Date(Date.now() - new Date().getTimezoneOffset() * 60000).toISOString().slice(0, 10);

  const { data, loading, error, reload } = useLoad(async () => {
    const [me, prices, slots, perms, profile] = await Promise.all([
      supabase.from('cns_therapist_detail').select('*').eq('therapist_id', therapistId).single(),
      supabase.from('cns_therapist_prices').select('*').eq('therapist_id', therapistId).order('effective_from', { ascending: false }),
      supabase.from('cns_availability').select('*').eq('therapist_id', therapistId).order('on_date', { ascending: false }),
      supabase.from('cns_my_permissions').select('*').single(),
      supabase.from('cns_therapists').select('description,photo_path').eq('therapist_id', therapistId).single(),
    ]);
    return {
      me: me.data as Detail | null, prices: (prices.data as Price[]) ?? [], slots: (slots.data as Slot[]) ?? [],
      perms: perms.data as { can_archive_counsellors: boolean } | null,
      profile: profile.data as { description: string | null; photo_path: string | null } | null,
      loadError: me.error?.message ?? '',
    };
  }, [therapistId]);

  if (data?.me && !edit) {
    setEdit({
      full_name: data.me.full_name ?? '', phone: data.me.phone ?? '', share: String(data.me.share_percent ?? 100),
      married_only: data.me.married_only, accepts_individual: data.me.accepts_individual, accepts_couple: data.me.accepts_couple,
      min_age: data.me.min_age == null ? '' : String(data.me.min_age), max_age: data.me.max_age == null ? '' : String(data.me.max_age),
      notes: data.me.notes ?? '', description: data.profile?.description ?? '',
    });
    setPhotoPath(data.profile?.photo_path ?? null);
    // open the price form on the type this counsellor takes but has no price for
    const missing = data.me.accepts_couple && data.me.price_couple == null ? 'couple'
      : data.me.accepts_individual && data.me.price_individual == null ? 'individual' : null;
    if (missing) setPrice((p) => ({ ...p, type: missing }));
  }

  const run = async (name: string, args: Record<string, unknown>) => {
    setBusy(true);
    const r = await callCns(name, args);
    setBusy(false);
    const n = answerNotice(r, ar);
    setMsg(n);
    if (r.ok) { await reload(); onChanged(n); }
    return r;
  };

  /* الحذف النهائي: مش بيرجع، فبيتأكد بالاسم مكتوب. المركز نفسه بيرفض لو المشير عليه جلسات أو فلوس،
     وبيرجّع الأرقام عشان الشاشة تقول اللي متعلق بيه بالظبط. */
  const remove = async () => {
    const name = data?.me?.full_name ?? '';
    const typed = await ask({
      title: L('حذف المشير نهائي', 'Delete the counsellor for good'),
      label: L('اكتب اسم المشير زي ما هو مكتوب', 'Type the counsellor name exactly'),
      hint: L('الحذف مش بيرجع تاني. لو عليه جلسات أو فلوس، المركز هيرفض ويقولك عليه إيه.',
              'This cannot be undone. If the record has sessions or money, it is refused and you are told what is attached.'),
      placeholder: name,
      required: true,
      confirm: L('احذف نهائي', 'Delete for good'),
    });
    if (typed == null) return;
    if (typed.trim() !== name.trim()) {
      setMsg({ kind: 'error', text: L('الاسم مش مطابق، مفيش حذف.', 'The name does not match, so nothing was deleted.') });
      return;
    }
    setBusy(true);
    const r = await callCns('cns_counsellor_delete', { p_therapist_id: therapistId });
    setBusy(false);
    if (r.ok) {
      onChanged({ kind: 'success', text: L('المشير اتحذف نهائي.', 'The counsellor was deleted for good.') });
      onClose();
      return;
    }
    if (r.code === 'HAS_HISTORY') { setRefused(r); setMsg({ kind: 'error', text: historyRefusal(r, ar, f.money) }); return; }
    setMsg({ kind: 'error', text: answerNotice(r, ar).text });
  };

  /* The force path: offered only after the safe delete refuses. Two confirmations - the name typed,
     then the word, in a question that says exactly what is going. */
  const forceRemove = async () => {
    const name = data?.me?.full_name ?? '';
    const typed = await ask({
      title: L('حذف قسري — كل حاجة هتتشال', 'Force delete - everything goes'),
      label: L('اكتب اسم المشير زي ما هو مكتوب', 'Type the counsellor name exactly'),
      hint: L('ده مش الحذف العادي: بيمسح الجلسات والفلوس كمان.', 'This is not the usual delete: sessions and money go too.'),
      placeholder: name, required: true, confirm: L('التالي', 'Next'),
    });
    if (typed == null) return;
    if (typed.trim() !== name.trim()) {
      setMsg({ kind: 'error', text: L('الاسم مش مطابق، مفيش حذف.', 'The name does not match, so nothing was deleted.') });
      return;
    }
    const word = await ask({
      title: L('هيتشال معاه: ' + dependentsList(refused ?? {}, ar, f.money) + '. اكتب «احذف» عشان تأكد.',
               'It destroys: ' + dependentsList(refused ?? {}, ar, f.money) + '. Type DELETE to confirm.'),
      label: L('اكتب الكلمة', 'Type the word'),
      hint: L('مش بيرجع. مفيش تراجع بعد دي.', 'It cannot be undone. There is no way back after this.'),
      required: true, confirm: L('احذف قسري نهائي', 'Delete for good'),
    });
    if (word == null) return;
    if (word.trim() !== (ar ? 'احذف' : 'DELETE')) {
      setMsg({ kind: 'error', text: L('الكلمة مش مطابقة، مفيش حذف.', 'The word does not match, so nothing was deleted.') });
      return;
    }
    setBusy(true);
    const r = await callCns('cns_counsellor_force_delete', { p_therapist_id: therapistId, p_confirm_name: name });
    setBusy(false);
    if (r.ok) {
      onChanged({ kind: 'success', text: L('المشير اتحذف، ومعاه كل اللي كان متعلق بيه.', 'The counsellor and everything attached were deleted.') });
      onClose();
      return;
    }
    setMsg({ kind: 'error', text: answerNotice(r, ar).text });
  };

  return (
    <div className="drawer" role="dialog" aria-modal="true">
      <div className="drawer__scrim" onClick={onClose} />
      <section className="drawer__panel drawer__panel--wide">
        <header className="drawer__head">
          <div className="row" style={{ gap: 10, alignItems: 'center' }}>
            <CnsAvatar path={photoPath} name={data?.me?.full_name ?? '?'} size={46} />
            <div><h2 className="drawer__title">{data?.me?.full_name ?? L('ملف المشير', 'Counsellor file')}</h2>
              <div className="muted small">{data?.me?.is_active ? L('نشط', 'Active') : L('غير نشط', 'Inactive')}</div></div>
          </div>
          <span className="row" style={{ gap: 6 }}>
            <button className="btn btn--ghost btn--small no-print" onClick={printPage}>{L('طباعة', 'Print')}</button>
            <button className="drawer__close" onClick={onClose} aria-label={L('إغلاق', 'Close')}>×</button>
          </span>
        </header>
        <div className="drawer__body">
          <PrintHead title={L('ملف المشير', 'Counsellor file')} subtitle={data?.me?.full_name ?? ''} />
          {(error || data?.loadError) && <Notice kind="error">{error || data?.loadError}</Notice>}
          {msg && <Notice kind={msg.kind}>{msg.text}</Notice>}
          {loading && !data ? <Spinner /> : !data?.me ? <Notice kind="error">{L('المشير مش موجود.', 'Counsellor not found.')}</Notice> : (
            <>
              <div className="row" style={{ gap: 8, flexWrap: 'wrap' }}>
                <Chip tone="blue">{L('حضر', 'Attended')}: {f.number(data.me.attended_total)}</Chip>
                <Chip tone="amber">{L('قادم', 'Upcoming')}: {f.number(data.me.upcoming_total)}</Chip>
                <Chip tone="green">{L('مستحق', 'Earned')}: {f.money(data.me.earned_total)}</Chip>
                <Chip tone="neutral">{L('اتسدد', 'Paid')}: {f.money(data.me.paid_total)}</Chip>
                <Chip tone="grey">{L('المواعيد', 'Slots')}: {f.number(data.me.slots_count)}</Chip>
              </div>

              <h3 className="h3">{L('الصورة والوصف', 'Photo and description')}</h3>
              <div className="cns-photo">
                <CnsAvatar path={photoPath} name={edit?.full_name ?? '?'} size={76} />
                <div className="cns-photo__side">
                  <div className="row" style={{ gap: 6, flexWrap: 'wrap' }}>
                    <label className="btn btn--ghost btn--small" style={{ cursor: 'pointer', margin: 0 }}>
                      {uploading ? L('بيترفع…', 'Uploading…')
                        : photoPath ? L('تغيير الصورة', 'Replace the photo') : L('اختار صورة', 'Choose a photo')}
                      <input type="file" accept="image/*" hidden disabled={uploading}
                             onChange={async (e) => {
                               const file = e.target.files?.[0];
                               if (!file) return;
                               setUploading(true);
                               const ext = (file.name.split('.').pop() || 'jpg').toLowerCase();
                               const path = `counsellors/${Date.now()}-${Math.random().toString(36).slice(2, 8)}.${ext}`;
                               const { error: upErr } = await supabase.storage.from(PHOTO_BUCKET)
                                 .upload(path, file, { contentType: file.type || 'image/jpeg', upsert: false });
                               setUploading(false);
                               if (upErr) { setMsg({ kind: 'error', text: upErr.message }); return; }
                               setPhotoPath(path);
                               setMsg({ kind: 'success', text: L('الصورة اترفعت، اضغط حفظ.', 'Photo uploaded - press Save.') });
                             }} />
                    </label>
                    {photoPath && <button type="button" className="btn btn--ghost btn--small" disabled={uploading}
                                          onClick={() => setPhotoPath('')}>{L('شيل الصورة', 'Remove')}</button>}
                  </div>
                  <span className="muted small">{L('JPG أو PNG، لحد 5 ميجا.', 'JPG or PNG, up to 5 MB.')}</span>
                </div>
              </div>
              <label className="field"><span className="field__label">{L('نبذة عن المشير', 'About the counsellor')}</span>
                <textarea className="field__input field__textarea" rows={3} value={edit?.description ?? ''}
                          onChange={(e) => setEdit({ ...edit!, description: e.target.value })}
                          placeholder={L('التخصص، الخبرة، وطريقة العمل…', 'Specialty, experience, how they work…')} /></label>

              <h3 className="h3">{L('البيانات', 'The details')}</h3>
              <div className="grid2">
                <label className="field"><span className="field__label">{L('الاسم', 'Name')}</span>
                  <input className="field__input" value={edit?.full_name ?? ''} onChange={(e) => setEdit({ ...edit!, full_name: e.target.value })} /></label>
                <label className="field"><span className="field__label">{L('الموبايل', 'Phone')}</span>
                  <input className="field__input" value={edit?.phone ?? ''} onChange={(e) => setEdit({ ...edit!, phone: e.target.value })} /></label>
                <label className="field"><span className="field__label">{L('نسبة المشير %', 'Counsellor share %')}</span>
                  <select className="field__input field__select" value={edit?.share ?? ''}
                          onChange={(e) => setEdit({ ...edit!, share: e.target.value })}>
                    {!SHARE_OPTIONS.map(String).includes(edit?.share ?? '') && (
                      <option value={edit?.share ?? ''}>
                        {edit?.share ? `${edit.share}% (${L('الحالي', 'current')})` : L('غير محدد', 'Not set')}
                      </option>
                    )}
                    {SHARE_OPTIONS.map((v) => <option key={v} value={String(v)}>{v}%</option>)}
                  </select>
                  <span className="muted small">{L('0% يعني الجلسة كلها للمركز.', '0% means the session belongs to the centre.')}</span></label>
                <label className="field"><span className="field__label">{L('السن من / إلى', 'Age from / to')}</span>
                  <span className="row" style={{ gap: 6 }}>
                    <input className="field__input" inputMode="numeric" value={edit?.min_age ?? ''} onChange={(e) => setEdit({ ...edit!, min_age: e.target.value })} />
                    <input className="field__input" inputMode="numeric" value={edit?.max_age ?? ''} onChange={(e) => setEdit({ ...edit!, max_age: e.target.value })} />
                  </span></label>
              </div>
              <div className="field">
                <span className="field__label">{L('نوع الجلسات', 'Session type')}</span>
                <div className="segmented" role="radiogroup" aria-label={L('نوع الجلسات', 'Session type')}>
                  {([['individual', L('فردية فقط', 'Individual only')],
                     ['couple', L('زوجية فقط', 'Couple only')],
                     ['both', L('الاتنين معا', 'Both')]] as [CnsSessionKind, string][]).map(([kind, label]) => {
                    const on = edit ? sessionKindOf(edit.accepts_individual, edit.accepts_couple) === kind : false;
                    return (
                      <button key={kind} type="button" role="radio" aria-checked={on} className={on ? 'is-on' : ''}
                              onClick={() => {
                                const f = sessionFlagNames(kind);
                                setEdit({ ...edit!, ...f });
                                // after switching, point the price form at a type they now take with no price
                                if (f.accepts_couple && data.me!.price_couple == null) setPrice((p) => ({ ...p, type: 'couple' }));
                                else if (f.accepts_individual && data.me!.price_individual == null) setPrice((p) => ({ ...p, type: 'individual' }));
                              }}>{label}</button>
                    );
                  })}
                </div>
                <span className="muted small">{L('ده اللي بيحدد أنواع الجلسات اللي المشير بيستقبلها.', 'This decides which session types the counsellor can take.')}</span>
              </div>
              <label className="row small" style={{ gap: 6 }}>
                <input type="checkbox" checked={!!edit?.married_only}
                       onChange={(e) => setEdit({ ...edit!, married_only: e.target.checked })} />
                {L('المستفيدين المتزوجين فقط', 'Married beneficiaries only')}
                <span className="muted">{L('(شرط على المستفيد، مش نوع جلسة)', '(a condition on the beneficiary, not a session type)')}</span>
              </label>
              <label className="field"><span className="field__label">{L('ملاحظات', 'Notes')}</span>
                <textarea className="field__input field__textarea" rows={2} value={edit?.notes ?? ''} onChange={(e) => setEdit({ ...edit!, notes: e.target.value })} /></label>
              <div className="row" style={{ gap: 8, justifyContent: 'flex-end', flexWrap: 'wrap' }}>
                <button className="btn btn--ghost btn--small" disabled={busy}
                        onClick={() => run('cns_counsellor_set_active', { p_therapist_id: therapistId, p_active: !data.me!.is_active })}>
                  {data.me.is_active ? L('أوقف المشير', 'Deactivate') : L('فعّل المشير', 'Activate')}</button>
                <button className="btn btn--ghost btn--small" disabled={busy || !data.perms?.can_archive_counsellors}
                        onClick={() => run('cns_archive', { p_kind: 'counsellor', p_id: therapistId, p_archived: !data.me!.archived_at })}>
                  {data.me.archived_at ? L('استعادة', 'Restore') : L('أرشفة', 'Archive')}</button>
                <button className="btn btn--primary btn--small" disabled={busy}
                        onClick={() => run('cns_counsellor_update', {
                          p_therapist_id: therapistId, p_full_name: edit?.full_name || null, p_phone: edit?.phone || null,
                          p_share_percent: edit?.share ? Number(edit.share) : null, p_married_only: edit?.married_only,
                          p_accepts_couple: edit?.accepts_couple, p_accepts_individual: edit?.accepts_individual,
                          p_min_age: edit?.min_age ? Number(edit.min_age) : null,
                          p_max_age: edit?.max_age ? Number(edit.max_age) : null, p_notes: edit?.notes || null,
                          p_description: edit?.description ?? '', p_photo_path: photoPath,
                        })}>{L('حفظ', 'Save')}</button>
              </div>

              {/* الحذف النهائي لوحده تحت، بعيد عن زرار الحفظ — مش عايزين ضغطة غلط تمسح مشير */}
              <div className="row" style={{ gap: 8, alignItems: 'center', flexWrap: 'wrap', marginTop: 10 }}>
                <button className="btn btn--danger-ghost btn--small" disabled={busy || !data.perms?.can_archive_counsellors}
                        title={data.perms?.can_archive_counsellors ? L('حذف نهائي — مش بيرجع', 'Delete for good — cannot be undone')
                                                                   : L('مش معاك صلاحية الأرشفة', 'No archive permission')}
                        onClick={remove}>
                  {L('حذف نهائي', 'Delete for good')}</button>
                <span className="muted small">{L('الحذف النهائي مش بيرجع. لو المشير عليه جلسات أو فلوس، المركز هيرفض ويقولك عليه إيه — استخدم الأرشفة.',
                                                     'A permanent delete cannot be undone. If the counsellor has sessions or money, it is refused and you are told what is attached — use Archive.')}</span>
              </div>
              {refused && (
                <div className="notice notice--error" style={{ marginTop: 10 }}>
                  <div><b>{L('حذف قسري', 'Force delete')}</b></div>
                  <p className="small" style={{ margin: '4px 0 8px' }}>
                    {L('لو لازم يتشال رغم إن عليه تاريخ، الحذف القسري بيمسح معاه: ',
                       'If it has to go even though it has history, a force delete destroys: ')}
                    {dependentsList(refused, ar, f.money)}
                    {L(' — ومش بيرجع.', ' — and it cannot be undone.')}
                  </p>
                  <button className="btn btn--danger btn--small" disabled={busy || !data.perms?.can_archive_counsellors}
                          onClick={forceRemove}>{L('حذف قسري نهائي', 'Force delete')}</button>
                </div>
              )}

              <h3 className="h3">{L('الأسعار', 'Prices')}</h3>
              <p className="muted small">{L('السعر الحالي', 'Today')}: {L('فردي', 'Individual')} {data.me.price_individual != null ? f.money(data.me.price_individual) : '—'} — {L('زوجي', 'Couple')} {data.me.price_couple != null ? f.money(data.me.price_couple) : '—'}</p>
              {(() => {
                // a type this counsellor takes with no price saved: the booking screens drop them silently
                const missing = [
                  data.me!.accepts_individual && data.me!.price_individual == null ? L('فردية', 'individual') : null,
                  data.me!.accepts_couple && data.me!.price_couple == null ? L('زوجية', 'couple') : null,
                ].filter((x): x is string => Boolean(x));
                if (missing.length === 0) return null;
                return (
                  <Notice kind="info">
                    {L('مفيش سعر محفوظ لجلسات ', 'No saved price for ')}{missing.join(L(' و', ' and '))}
                    {L(' — المشير مش هيظهر في حجز الجلسات دي، ومش هيبان بسعر على الموقع العام، لحد ما تحدّد سعر.',
                       ' — the counsellor does not appear when booking those sessions and shows no price on the public site until you set one.')}
                  </Notice>
                );
              })()}
              <div className="row" style={{ gap: 8, flexWrap: 'wrap', alignItems: 'flex-end' }}>
                <label className="field" style={{ maxWidth: 150 }}><span className="field__label">{L('النوع', 'Type')}</span>
                  <select className="field__input field__select" value={price.type} onChange={(e) => setPrice({ ...price, type: e.target.value })}>
                    <option value="individual">{L('فردي', 'Individual')}</option>
                    <option value="couple">{L('زوجي', 'Couple')}</option>
                  </select></label>
                <label className="field" style={{ maxWidth: 130 }}><span className="field__label">{L('السعر', 'Price')}</span>
                  <input className="field__input" inputMode="decimal" value={price.amount} onChange={(e) => setPrice({ ...price, amount: e.target.value })} /></label>
                <label className="field" style={{ maxWidth: 170 }}><span className="field__label">{L('من تاريخ', 'From')}</span>
                  <input className="field__input" type="date" value={price.from} onChange={(e) => setPrice({ ...price, from: e.target.value })} /></label>
                <label className="field" style={{ maxWidth: 200 }}><span className="field__label">{L('السبب', 'Reason')}</span>
                  <input className="field__input" value={price.reason} onChange={(e) => setPrice({ ...price, reason: e.target.value })} /></label>
                <button className="btn btn--primary btn--small" disabled={busy || !price.amount}
                        onClick={async () => { await run('cns_price_set', { p_therapist_id: therapistId, p_session_type: price.type, p_price: Number(price.amount), p_effective_from: price.from, p_reason: price.reason || null }); setPrice({ ...price, amount: '', reason: '' }); }}>
                  {L('أضف سعر', 'Add a price')}</button>
              </div>
              {data.prices.length > 0 && (
                <table className="table">
                  <thead><tr><th>{L('النوع', 'Type')}</th><th>{L('السعر', 'Price')}</th><th>{L('من', 'From')}</th><th>{L('السبب', 'Reason')}</th></tr></thead>
                  <tbody>{data.prices.map((p, _i, all) => {
                    // the latest row per type that has already started is the price in force today
                    const current = p.effective_from <= today
                      && !all.some((q) => q.session_type === p.session_type && q.effective_from <= today && q.effective_from > p.effective_from);
                    return (
                    <tr key={p.id}><td>{p.session_type === 'couple' ? L('زوجي', 'Couple') : L('فردي', 'Individual')}</td>
                      <td>{f.money(p.hourly_price)}</td><td className="muted small">{f.date(p.effective_from)}</td>
                      <td className="muted small">{current ? <Chip tone="blue">{L('الساري', 'In force')}</Chip> : (p.reason ?? '—')}</td></tr>
                    );
                  })}</tbody>
                </table>
              )}

              <h3 className="h3">{L('المواعيد والاستثناءات', 'Slots and exceptions')}</h3>
              <div className="row" style={{ gap: 8, flexWrap: 'wrap', alignItems: 'flex-end' }}>
                <label className="field" style={{ maxWidth: 160 }}><span className="field__label">{L('النوع', 'Kind')}</span>
                  <select className="field__input field__select" value={slot.kind} onChange={(e) => setSlot({ ...slot, kind: e.target.value })}>
                    <option value="weekly">{L('أسبوعي', 'Weekly')}</option>
                    <option value="exception_open">{L('فتح يوم', 'Open a day')}</option>
                    <option value="exception_off">{L('إغلاق يوم', 'Close a day')}</option>
                  </select></label>
                {slot.kind === 'weekly' ? (
                  <label className="field" style={{ maxWidth: 150 }}><span className="field__label">{L('اليوم', 'Day')}</span>
                    <select className="field__input field__select" value={slot.weekday} onChange={(e) => setSlot({ ...slot, weekday: e.target.value })}>
                      {DAYS.map((d, i) => <option key={i} value={String(i)}>{d}</option>)}
                    </select></label>
                ) : (
                  <label className="field" style={{ maxWidth: 170 }}><span className="field__label">{L('التاريخ', 'Date')}</span>
                    <input className="field__input" type="date" value={slot.on_date} onChange={(e) => setSlot({ ...slot, on_date: e.target.value })} /></label>
                )}
                {slot.kind !== 'exception_off' && <>
                  <label className="field" style={{ maxWidth: 120 }}><span className="field__label">{L('من', 'From')}</span>
                    <input className="field__input" type="time" value={slot.start} onChange={(e) => setSlot({ ...slot, start: e.target.value })} /></label>
                  <label className="field" style={{ maxWidth: 120 }}><span className="field__label">{L('إلى', 'To')}</span>
                    <input className="field__input" type="time" value={slot.end} onChange={(e) => setSlot({ ...slot, end: e.target.value })} /></label>
                </>}
                <button className="btn btn--primary btn--small" disabled={busy}
                        onClick={() => run('cns_availability_add', {
                          p_therapist_id: therapistId, p_location_id: null,
                          p_kind: slot.kind, p_weekday: slot.kind === 'weekly' ? Number(slot.weekday) : null,
                          p_on_date: slot.kind === 'weekly' ? null : slot.on_date || null,
                          p_start_time: slot.kind === 'exception_off' ? null : slot.start,
                          p_end_time: slot.kind === 'exception_off' ? null : slot.end,
                        })}>{L('أضف', 'Add')}</button>
              </div>
              <table className="table">
                <thead><tr><th>{L('النوع', 'Kind')}</th><th>{L('اليوم', 'Day')}</th><th>{L('الوقت', 'Time')}</th><th /></tr></thead>
                <tbody>
                  {data.slots.length === 0 ? <tr><td colSpan={4} className="muted">{L('مفيش مواعيد', 'No slots')}</td></tr>
                    : data.slots.map((s) => (
                      <tr key={s.availability_id}>
                        <td>{s.kind === 'weekly' ? L('أسبوعي', 'Weekly') : s.kind === 'exception_open' ? L('فتح يوم', 'Open day') : L('إغلاق يوم', 'Closed day')}</td>
                        <td>{s.kind === 'weekly' ? DAYS[s.weekday ?? 0] : f.date(s.on_date)}</td>
                        <td className="mono">{s.start_time ? `${s.start_time.slice(0, 5)} — ${(s.end_time ?? '').slice(0, 5)}` : '—'}</td>
                        <td className="row" style={{ justifyContent: 'flex-end' }}>
                          <button className="btn btn--ghost btn--small" disabled={busy}
                                  onClick={() => run('cns_availability_remove', { p_availability_id: s.availability_id })}>{L('شيل', 'Remove')}</button>
                        </td>
                      </tr>
                    ))}
                </tbody>
              </table>

              <h3 className="h3">{L('اعتذار المشير', 'The counsellor apology')}</h3>
              <p className="muted small">{L('الاعتذار بيلغي كل حجوزات المشير في المدة دي ويظهر المتأثرين في تبويب "متأثرون بإلغاء".',
                                              'An apology cancels every booking in that window; the affected people appear under "Affected by a cancellation".')}</p>
              <div className="grid2">
                <label className="field"><span className="field__label">{L('من', 'From')}</span>
                  <input className="field__input" type="datetime-local" value={apology.from} onChange={(e) => setApology({ ...apology, from: e.target.value })} /></label>
                <label className="field"><span className="field__label">{L('إلى', 'To')}</span>
                  <input className="field__input" type="datetime-local" value={apology.to} onChange={(e) => setApology({ ...apology, to: e.target.value })} /></label>
              </div>
              <label className="field"><span className="field__label">{L('السبب', 'Reason')}</span>
                <input className="field__input" value={apology.reason} onChange={(e) => setApology({ ...apology, reason: e.target.value })} /></label>
              <div className="row" style={{ justifyContent: 'flex-end' }}>
                <button className="btn btn--danger btn--small" disabled={busy || !apology.from || !apology.to}
                        onClick={async () => {
                          const from = apology.from.replace('T', ' ');
                          const to = apology.to.replace('T', ' ');
                          const r = await run('cns_therapist_apology', {
                            p_therapist_id: therapistId,
                            p_from: cairoISO(from.slice(0, 10), from.slice(11, 16)),
                            p_to: cairoISO(to.slice(0, 10), to.slice(11, 16)),
                            p_reason: apology.reason || null,
                          });
                          const rows = (r.affected as unknown[]) ?? [];
                          setAffected(r.ok ? rows.length : null);
                        }}>{L('سجّل الاعتذار', 'Record the apology')}</button>
              </div>
              {affected != null && <Notice kind="success">{L(`اتلغى ${affected} حجز متأثر بالاعتذار.`, `${affected} affected booking(s) were cancelled.`)}</Notice>}
            </>
          )}
        </div>
      </section>
    </div>
  );
}

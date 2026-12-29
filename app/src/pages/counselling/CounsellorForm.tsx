import { useState } from 'react';
import { supabase } from '../../lib/supabase';
import { useLoad } from '../../lib/data';
import { Notice } from '../../components/ui';
import { useDrawerPrint } from '../../components/print';
import { callCns, CnsAvatar, PHOTO_BUCKET, sessionFlags, sessionKindOf, SHARE_OPTIONS, useL, type CnsSessionKind, type CnsTherapist } from './common';

type Slot = { availability_id: string; location_name: string; kind: string; weekday: number | null; on_date: string | null; start_time: string | null; end_time: string | null; is_active: boolean };
type Price = { price_id: string; session_type: string; hourly_price: number; effective_from: string };

const DAYS_AR = ['الأحد', 'الاثنين', 'الثلاثاء', 'الأربعاء', 'الخميس', 'الجمعة', 'السبت'];
const DAYS_EN = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'];

/** Add a counsellor, or edit one: phone, prices, working slots, and the switch that makes them bookable. */
export function CounsellorForm({ therapist, onClose, onSaved }: { therapist?: CnsTherapist; onClose: () => void; onSaved: () => void }) {
  useDrawerPrint();
  const { L, f } = useL();
  const edit = Boolean(therapist);
  const [form, setForm] = useState({
    name: therapist?.full_name ?? '', phone: therapist?.phone ?? '',
    priceI: therapist?.price_individual ? String(therapist.price_individual) : '',
    priceC: therapist?.price_couple ? String(therapist.price_couple) : '',
    share: therapist?.share_percent != null ? String(therapist.share_percent) : '100',
    individual: therapist?.accepts_individual ?? true,
    couple: therapist?.accepts_couple ?? false, married: therapist?.married_only ?? false,
    minAge: therapist?.min_age ? String(therapist.min_age) : '', maxAge: therapist?.max_age ? String(therapist.max_age) : '',
  });
  const [slot, setSlot] = useState({ location: '', weekday: '1', from: '10:00', to: '18:00' });
  const [msg, setMsg] = useState<{ kind: 'error' | 'success'; text: string } | null>(null);
  const [busy, setBusy] = useState(false);
  const [description, setDescription] = useState(therapist?.description ?? '');
  const [photoPath, setPhotoPath] = useState<string | null>(therapist?.photo_path ?? null);
  // merge_76: the specialty is saved by its own rule (api.cns_counsellor_specialty_set)
  const [specialty, setSpecialty] = useState<string>(therapist?.specialty ?? 'counseling');
  const [uploading, setUploading] = useState(false);

  const { data, reload } = useLoad(async () => {
    const [locations, slots, prices] = await Promise.all([
      supabase.from('cns_locations').select('*'),
      therapist ? supabase.from('cns_availability').select('*').eq('therapist_id', therapist.therapist_id).eq('is_active', true) : Promise.resolve({ data: [] }),
      therapist ? supabase.from('cns_prices').select('*').eq('therapist_id', therapist.therapist_id).order('effective_from', { ascending: false }) : Promise.resolve({ data: [] }),
    ]);
    return {
      locations: (locations.data as { id: string; name: string }[]) ?? [],
      slots: (slots.data as Slot[]) ?? [],
      prices: (prices.data as Price[]) ?? [],
    };
  }, [therapist?.therapist_id]);

  const run = async (name: string, args: Record<string, unknown>) => {
    setBusy(true); setMsg(null);
    const r = await callCns(name, args);
    setBusy(false);
    setMsg(r.ok ? { kind: 'success', text: String(r.msg ?? '') } : { kind: 'error', text: String(r.msg ?? '') });
    if (r.ok) await reload();
    return r;
  };

  /** Put the chosen picture in the photo bucket and keep its path; the counsellor row points at it. */
  const uploadPhoto = async (file: File | undefined) => {
    if (!file) return;
    setUploading(true); setMsg(null);
    const ext = (file.name.split('.').pop() || 'jpg').toLowerCase();
    const path = `counsellors/${Date.now()}-${Math.random().toString(36).slice(2, 8)}.${ext}`;
    const { error: upErr } = await supabase.storage.from(PHOTO_BUCKET)
      .upload(path, file, { contentType: file.type || 'image/jpeg', upsert: false });
    setUploading(false);
    if (upErr) { setMsg({ kind: 'error', text: upErr.message }); return; }
    setPhotoPath(path);
  };

  const save = async () => {
    if (!edit) {
      const r = await run('cns_counsellor_create', {
        p_full_name: form.name, p_phone: form.phone,
        p_price_individual: form.individual && form.priceI ? Number(form.priceI) : null,
        p_price_couple: form.couple && form.priceC ? Number(form.priceC) : null,
        p_share_percent: form.share ? Number(form.share) : 100,
        p_accepts_couple: form.couple, p_accepts_individual: form.individual, p_married_only: form.married,
        p_min_age: form.minAge ? Number(form.minAge) : null, p_max_age: form.maxAge ? Number(form.maxAge) : null,
        p_description: description, p_photo_path: photoPath,
      });
      if (r.ok) {
        if (specialty !== 'counseling') {
          const made = r as unknown as { therapist_id?: string };
          if (made.therapist_id) {
            await callCns('cns_counsellor_specialty_set', { p_therapist_id: made.therapist_id, p_specialty: specialty });
          }
        }
        onSaved();
      }
    } else {
      const r = await run('cns_counsellor_update', {
        p_therapist_id: therapist!.therapist_id, p_full_name: form.name, p_phone: form.phone,
        p_share_percent: form.share ? Number(form.share) : null,
        p_accepts_couple: form.couple, p_accepts_individual: form.individual, p_married_only: form.married,
        p_min_age: form.minAge ? Number(form.minAge) : null, p_max_age: form.maxAge ? Number(form.maxAge) : null,
        p_description: description, p_photo_path: photoPath,
      });
      if (r.ok) {
        // cns_counsellor_update does not carry prices: a price typed here is saved through cns_price_set,
        // and only for a session type the counsellor actually takes
        const jobs: Promise<unknown>[] = [];
        const id = therapist!.therapist_id;
        if (form.individual && form.priceI && Number(form.priceI) !== therapist!.price_individual) {
          jobs.push(callCns('cns_price_set', { p_therapist_id: id, p_session_type: 'individual', p_price: Number(form.priceI), p_reason: 'تعديل من ملف المشير' }));
        }
        if (form.couple && form.priceC && Number(form.priceC) !== therapist!.price_couple) {
          jobs.push(callCns('cns_price_set', { p_therapist_id: id, p_session_type: 'couple', p_price: Number(form.priceC), p_reason: 'تعديل من ملف المشير' }));
        }
        if (jobs.length > 0) await Promise.all(jobs);
        if (specialty !== (therapist!.specialty ?? '')) {
          const sp = await callCns('cns_counsellor_specialty_set', { p_therapist_id: id, p_specialty: specialty });
          if (!sp.ok) { setMsg({ kind: 'error', text: String(sp.msg ?? '') }); return; }
        }
        await reload();
        onSaved();
      }
    }
  };

  return (
    <div className="drawer" role="dialog" aria-modal="true">
      <div className="drawer__scrim" onClick={onClose} />
      <div className="drawer__panel drawer__panel--wide">
      <div className="drawer__head">
        <b>{edit ? L('تعديل المشير', 'Edit counsellor') : L('مشير جديد', 'New counsellor')}</b>
        <button className="btn btn--ghost btn--small" onClick={onClose}>{L('إغلاق', 'Close')}</button>
      </div>
      <div className="drawer__body">
        {msg && <Notice kind={msg.kind}>{msg.text}</Notice>}

        <div className="cns-photo">
          <CnsAvatar path={photoPath} name={form.name || '?'} size={76} />
          <div className="cns-photo__side">
            <span className="field__label">{L('صورة المشير', "Counsellor's photo")}</span>
            <div className="row" style={{ gap: 6, flexWrap: 'wrap' }}>
              <label className="btn btn--ghost btn--small" style={{ cursor: 'pointer', margin: 0 }}>
                {uploading ? L('بيترفع…', 'Uploading…')
                  : photoPath ? L('تغيير الصورة', 'Replace the photo') : L('اختار صورة', 'Choose a photo')}
                <input type="file" accept="image/*" hidden disabled={uploading}
                       onChange={(e) => void uploadPhoto(e.target.files?.[0])} />
              </label>
              {photoPath && <button type="button" className="btn btn--ghost btn--small" disabled={uploading}
                                        onClick={() => setPhotoPath('')}>{L('شيل الصورة', 'Remove')}</button>}
            </div>
            <span className="muted small">{L('JPG أو PNG، لحد 5 ميجا.', 'JPG or PNG, up to 5 MB.')}</span>
          </div>
        </div>
        <label className="field"><span className="field__label">{L('نبذة عن المشير', 'About the counsellor')}</span>
          <textarea className="field__input field__textarea" rows={3} value={description}
                    onChange={(e) => setDescription(e.target.value)}
                    placeholder={L('التخصص، الخبرة، وطريقة العمل…', 'Specialty, experience, how they work…')} /></label>

        <div className="grid2">
          <label className="field"><span className="field__label">{L('الاسم', 'Name')}</span>
            <input className="field__input" value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
          <label className="field"><span className="field__label">{L('التخصص', 'Specialty')}</span>
            <select className="field__input field__select" value={specialty} onChange={(e) => setSpecialty(e.target.value)}>
              <option value="counseling">{L('استشارات', 'Counselling')}</option>
              <option value="mental_health">{L('صحة نفسية', 'Mental health')}</option>
              <option value="nutrition">{L('تغذية', 'Nutrition')}</option>
            </select></label>
          <label className="field"><span className="field__label">{L('الموبايل', 'Mobile')}</span>
            <input className="field__input" dir="ltr" value={form.phone} onChange={(e) => setForm({ ...form, phone: e.target.value })} /></label>
          {form.individual && (
            <label className="field"><span className="field__label">{L('سعر الفردي', 'Individual price')}</span>
              <input className="field__input" inputMode="numeric" value={form.priceI} onChange={(e) => setForm({ ...form, priceI: e.target.value })} /></label>)}
          {form.couple && (
            <label className="field"><span className="field__label">{L('سعر الزوجي', 'Couple price')}</span>
              <input className="field__input" inputMode="numeric" value={form.priceC} onChange={(e) => setForm({ ...form, priceC: e.target.value })} /></label>)}
          <label className="field"><span className="field__label">{L('نسبة المشير %', 'Counsellor share %')}</span>
            <select className="field__input field__select" value={form.share} onChange={(e) => setForm({ ...form, share: e.target.value })}>
              {!SHARE_OPTIONS.map(String).includes(form.share) && (
                <option value={form.share}>{form.share === '' ? L('غير محدد', 'Not set') : `${form.share}% (${L('الحالي', 'current')})`}</option>
              )}
              {SHARE_OPTIONS.map((v) => <option key={v} value={String(v)}>{v}%</option>)}
            </select>
            <span className="muted small">{L('0% يعني الجلسة كلها للمركز.', '0% means the session belongs to the centre.')}</span></label>
          <label className="field"><span className="field__label">{L('من سن / إلى سن', 'Min / max age')}</span>
            <span className="row">
              <input className="field__input" style={{ width: 90 }} value={form.minAge} onChange={(e) => setForm({ ...form, minAge: e.target.value })} />
              <input className="field__input" style={{ width: 90 }} value={form.maxAge} onChange={(e) => setForm({ ...form, maxAge: e.target.value })} />
            </span></label>
        </div>
        <div className="field">
          <span className="field__label">{L('نوع الجلسات', 'Session type')}</span>
          <div className="segmented" role="radiogroup" aria-label={L('نوع الجلسات', 'Session type')}>
            {([['individual', L('فردية فقط', 'Individual only')],
               ['couple', L('زوجية فقط', 'Couple only')],
               ['both', L('الاتنين معا', 'Both')]] as [CnsSessionKind, string][]).map(([kind, label]) => {
              const on = sessionKindOf(form.individual, form.couple) === kind;
              return (
                <button key={kind} type="button" role="radio" aria-checked={on} className={on ? 'is-on' : ''}
                        onClick={() => { const f = sessionFlags(kind);
                          setForm({ ...form, ...f, priceI: f.individual ? form.priceI : '', priceC: f.couple ? form.priceC : '' }); }}>{label}</button>
              );
            })}
          </div>
          <span className="muted small">{L('ده اللي بيحدد أنواع الجلسات اللي المشير بيستقبلها.', 'This decides which session types the counsellor can take.')}</span>
        </div>
        <label className="row small" style={{ gap: 6 }}>
          <input type="checkbox" checked={form.married} onChange={(e) => setForm({ ...form, married: e.target.checked })} />
          {L('المستفيدين المتزوجين فقط', 'Married beneficiaries only')}
          <span className="muted">{L('(شرط على المستفيد، مش نوع جلسة)', '(a condition on the beneficiary, not a session type)')}</span>
        </label>
        <div className="row" style={{ justifyContent: 'flex-end' }}>
          <button className="btn btn--primary btn--small" disabled={busy || !form.name.trim() || !form.phone.trim()} onClick={save}>
            {edit ? L('حفظ', 'Save') : L('إضافة المشير', 'Add counsellor')}</button>
        </div>

        {edit && (
          <>
            <h3 className="h3">{L('الأسعار', 'Prices')}</h3>
            <div className="card card--flush">
              <table className="table">
                <tbody>
                  {data?.prices.map((p) => (
                    <tr key={p.price_id}>
                      <td>{p.session_type === 'couple' ? L('زوجي', 'Couple') : L('فردي', 'Individual')}</td>
                      <td>{f.money(p.hourly_price)}</td>
                      <td className="muted small">{L('من', 'from')} {f.date(p.effective_from)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
            <div className="row">
              <input className="field__input" style={{ width: 120 }} inputMode="numeric" placeholder={L('سعر جديد', 'New price')} id="newPrice" />
              <select className="field__input field__select" style={{ width: 140 }} id="newPriceType">
                <option value="individual">{L('فردي', 'Individual')}</option>
                <option value="couple">{L('زوجي', 'Couple')}</option>
              </select>
              <button className="btn btn--ghost btn--small" disabled={busy} onClick={() => {
                const el = document.getElementById('newPrice') as HTMLInputElement | null;
                const ty = document.getElementById('newPriceType') as HTMLSelectElement | null;
                if (!el?.value) return;
                run('cns_price_set', { p_therapist_id: therapist!.therapist_id, p_session_type: ty?.value ?? 'individual', p_price: Number(el.value) });
                el.value = '';
              }}>{L('أضف سعر', 'Add price')}</button>
            </div>

            <h3 className="h3">{L('المواعيد', 'Working slots')}</h3>
            <div className="card card--flush">
              <table className="table">
                <tbody>
                  {(data?.slots ?? []).map((s) => (
                    <tr key={s.availability_id}>
                      <td>{s.kind === 'weekly' ? (L('كل ', 'Every ') + (L('', '') + (L(DAYS_AR[s.weekday ?? 0], DAYS_EN[s.weekday ?? 0])))) : f.date(s.on_date)}</td>
                      <td><bdi className="mono">{s.start_time?.slice(0, 5)} — {s.end_time?.slice(0, 5)}</bdi></td>
                      <td className="muted small">{s.location_name}</td>
                      <td className="row" style={{ justifyContent: 'flex-end' }}>
                        <button className="btn btn--ghost btn--small" disabled={busy}
                                onClick={() => run('cns_availability_remove', { p_availability_id: s.availability_id })}>{L('حذف', 'Remove')}</button>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
            <div className="row">
              <select className="field__input field__select" style={{ width: 150 }} value={slot.location} onChange={(e) => setSlot({ ...slot, location: e.target.value })}>
                <option value="">{L('المكان', 'Location')}</option>
                {data?.locations.map((l) => <option key={l.id} value={l.id}>{l.name}</option>)}
              </select>
              <select className="field__input field__select" style={{ width: 130 }} value={slot.weekday} onChange={(e) => setSlot({ ...slot, weekday: e.target.value })}>
                {DAYS_AR.map((d, i) => <option key={i} value={String(i)}>{L(d, DAYS_EN[i])}</option>)}
              </select>
              <input className="field__input" style={{ width: 100 }} type="time" value={slot.from} onChange={(e) => setSlot({ ...slot, from: e.target.value })} />
              <input className="field__input" style={{ width: 100 }} type="time" value={slot.to} onChange={(e) => setSlot({ ...slot, to: e.target.value })} />
              <button className="btn btn--ghost btn--small" disabled={busy || !slot.location}
                      onClick={() => run('cns_availability_add', {
                        p_therapist_id: therapist!.therapist_id, p_location_id: slot.location, p_kind: 'weekly',
                        p_weekday: Number(slot.weekday), p_start_time: slot.from, p_end_time: slot.to,
                      })}>{L('أضف موعد', 'Add slot')}</button>
            </div>

            <div className="row" style={{ justifyContent: 'flex-end' }}>
              <button className={`btn btn--small ${therapist!.is_active ? 'btn--ghost' : 'btn--primary'}`} disabled={busy}
                      onClick={() => run('cns_counsellor_set_active', { p_therapist_id: therapist!.therapist_id, p_active: !therapist!.is_active })}>
                {therapist!.is_active ? L('إيقاف المشير', 'Deactivate') : L('تفعيل المشير', 'Activate')}
              </button>
            </div>
          </>
        )}
      </div>
      </div>
    </div>
  );
}

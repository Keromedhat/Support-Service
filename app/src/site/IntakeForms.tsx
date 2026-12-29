import { useEffect, useMemo, useRef, useState, type FormEvent } from 'react';
import { db, useLang, useShow } from './core';
import { Modal } from './Modal';

/* The two forms a visitor fills for the counselling centre - asking for a session, and applying to
   join as a counsellor. Both open as a dialog over the page the visitor was reading (the counsellors'
   list or a counsellor's own page), so the list is never lost. The rules on Send are the centre's own:
   api.public_counselling_request / api.public_counsellor_application - nothing is booked or created
   from here, the request waits for staff. */

type Result = { ok?: boolean; code?: string; msg?: string };
type Row = {
  counsellor_id: string; full_name: string; specialty_ar: string; specialty_en: string;
  accepts_individual: boolean; accepts_couple: boolean; married_only: boolean;
  price_individual: number | null; price_couple: number | null;
};
const responseId = () => globalThis.crypto?.randomUUID?.() ?? `r-${Date.now()}-${Math.random().toString(36).slice(2)}`;

/** The mobile as the centre reads it: 01xxxxxxxxx (Egyptian), also accepting +20 / 0020 / Arabic digits. */
function egyptianMobile(raw: string): string | null {
  let s = raw.replace(/[\u0660-\u0669]/g, (d) => String(d.charCodeAt(0) - 0x0660))
             .replace(/[\u06F0-\u06F9]/g, (d) => String(d.charCodeAt(0) - 0x06F0))
             .replace(/[^\d+]/g, '');
  if (s.startsWith('+')) s = s.slice(1);
  else if (s.startsWith('00')) s = s.slice(2);
  if (s.startsWith('20')) s = '0' + s.slice(2);
  return /^01[0125]\d{8}$/.test(s) ? s : null;
}
const words = (s: string) => s.trim().split(/\s+/).filter(Boolean).length;
const AR_NAME = /^[\u0600-\u06FF\s.'-]+$/;
const EN_NAME = /^[A-Za-z\s.'-]+$/;
const EMAIL = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;

/** The counsellors the public view may show, for the form's own picker. */
async function loadForForm(): Promise<Row[]> {
  const { data, error } = await db.from('public_counsellors').select('*').order('full_name');
  if (error) return [];
  return (data ?? []) as Row[];
}

type Bad = Record<string, string>;

export function SessionRequestModal({ onClose, initialCounsellor }: { onClose: () => void; initialCounsellor?: string | null }) {
  const { lang } = useLang();
  const show = useShow();
  const L = (ar: string, en: string) => (lang === 'ar' ? ar : en);
  const [rows, setRows] = useState<Row[]>([]);
  const [names, setNames] = useState({ ar: '', en: '' });
  const [mobile, setMobile] = useState('');
  const [email, setEmail] = useState('');
  const [age, setAge] = useState('');
  const [married, setMarried] = useState('');
  const [sessionType, setSessionType] = useState<'individual' | 'couple'>('individual');
  const [counsellorId, setCounsellorId] = useState(initialCounsellor ?? '');
  const [message, setMessage] = useState('');
  const [bad, setBad] = useState<Bad>({});
  const [busy, setBusy] = useState(false);
  const [result, setResult] = useState<'sent' | 'failed' | null>(null);
  const [token] = useState(responseId);
  const form = useRef<HTMLFormElement>(null);

  useEffect(() => { loadForForm().then(setRows).catch(() => setRows([])); }, []);

  // only the counsellors who actually take the type the visitor asked for
  const choices = useMemo(
    () => rows.filter((c) => (sessionType === 'couple' ? c.accepts_couple : c.accepts_individual)),
    [rows, sessionType],
  );
  const picked = choices.find((c) => c.counsellor_id === counsellorId) ?? null;
  const pickedPrice = picked ? (sessionType === 'couple' ? picked.price_couple : picked.price_individual) : null;

  // a counsellor chosen on their own page who does not take this type is dropped, with a line saying why
  useEffect(() => {
    if (counsellorId && !choices.some((c) => c.counsellor_id === counsellorId)) setCounsellorId('');
  }, [choices, counsellorId]);

  function check(): Bad {
    const e: Bad = {};
    const ar = names.ar.trim(), en = names.en.trim();
    if (!ar) e.ar = L('اكتب الاسم بالكامل بالعربي.', 'Write the full name in Arabic.');
    else if (!AR_NAME.test(ar)) e.ar = L('الاسم بالعربي بحروف عربية.', 'The Arabic name must be in Arabic letters.');
    else if (words(ar) < 2) e.ar = L('اكتب الاسم الأول واسم العائلة.', 'Write the first name and the family name.');
    if (!en) e.en = L('اكتب الاسم بالكامل بالإنجليزي.', 'Write the full name in English.');
    else if (!EN_NAME.test(en)) e.en = L('الاسم بالإنجليزي بحروف إنجليزية.', 'The English name must be in English letters.');
    else if (words(en) < 2) e.en = L('اكتب الاسم الأول واسم العائلة.', 'Write the first name and the family name.');
    if (!mobile.trim()) e.mobile = L('اكتب رقم الموبايل.', 'Write the mobile number.');
    else if (!egyptianMobile(mobile)) e.mobile = L('رقم مصري زي 01012345678.', 'An Egyptian number like 01012345678.');
    if (email.trim() && !EMAIL.test(email.trim())) e.email = L('راجع صيغة البريد.', 'Check the e-mail address.');
    if (age && (Number(age) < 1 || Number(age) > 120)) e.age = L('السن بين 1 و120.', 'The age is between 1 and 120.');
    if (picked?.married_only && married === 'no') {
      e.married = L('المشير ده بيستقبل المتزوجين فقط. اختار «رشّحولي الأنسب» أو غيّر الحالة.', 'This counsellor sees married beneficiaries only. Choose "recommend someone" or change the status.');
    }
    return e;
  }

  async function submit(ev: FormEvent<HTMLFormElement>) {
    ev.preventDefault();
    const e = check();
    setBad(e);
    if (Object.keys(e).length) {
      const first = form.current?.querySelector<HTMLElement>('.is-bad .s-input, .is-bad input, .is-bad select');
      first?.focus();
      return;
    }
    setBusy(true); setResult(null);
    const { data, error } = await db.rpc('public_counselling_request', {
      p_response_id: token, p_name_ar: names.ar.trim(), p_name_en: names.en.trim(), p_mobile: egyptianMobile(mobile) ?? mobile.trim(),
      p_email: email.trim() || null, p_age: age ? Number(age) : null,
      p_is_married: married === '' ? null : married === 'yes',
      p_counsellor_id: counsellorId || null, p_session_type: sessionType, p_message: message.trim() || null,
    });
    setBusy(false);
    setResult(!error && (data as Result | null)?.ok ? 'sent' : 'failed');
  }

  const close = onClose;
  const field = (k: string) => `s-field${bad[k] ? ' is-bad' : ''}`;

  return (
    <Modal
      title={L('طلب جلسة مشورة', 'Request a counselling session')}
      subtitle={L('ابعت طلبك، وفريق المشورة هيتواصل معاك لتأكيد التفاصيل والموعد.', 'Send a request and the counselling team will contact you to confirm the details and a time.')}
      closeLabel={L('إغلاق', 'Close')}
      onClose={close}
      wide
      footer={result === 'sent' ? (
        <div className="s-modal__actions"><button type="button" className="s-btn" onClick={close}>{L('تمام، اقفل', 'Done, close')}</button></div>
      ) : (
        <>
          <p className="s-modal__note">{L('الطلب مش حجز مؤكد. الإدارة هتراجعه وتتواصل معاك.', 'This is a request, not a confirmed booking. Staff will review it and contact you.')}</p>
          <div className="s-modal__actions">
            <button type="button" className="s-btn s-btn--ghost" onClick={close}>{L('إلغاء', 'Cancel')}</button>
            <button type="submit" form="session-request" className="s-btn" disabled={busy}>
              {busy ? L('جاري الإرسال…', 'Sending…') : L('إرسال طلب الجلسة', 'Send session request')}
            </button>
          </div>
        </>
      )}
    >
      {result === 'sent' ? (
        <div className="s-done">
          <div className="s-done__icon" aria-hidden="true">✓</div>
          <h3>{L('وصل طلبك', 'Your request was received')}</h3>
          <p>{L('فريق المشورة هيتواصل معاك على الموبايل اللي كتبته لتأكيد التفاصيل والموعد.', 'The counselling team will call the mobile you gave to confirm the details and a time.')}</p>
        </div>
      ) : (
        <form id="session-request" ref={form} noValidate onSubmit={submit}>
          {result === 'failed' && (
            <div className="s-intake__notice is-error" role="alert">
              {L('الطلب ما اتبعتش. راجع البيانات وجرب تاني.', 'The request was not sent. Check the details and try again.')}
            </div>
          )}

          <fieldset className="s-fs">
            <legend>{L('١. بياناتك', '1. Your details')}</legend>
            <div className="s-grid2">
              <label className={field('ar')}>
                <span className="s-field__label">{L('الاسم بالكامل بالعربي', 'Full name in Arabic')}<span className="s-req"> *</span></span>
                <input className="s-input" dir="rtl" lang="ar" autoComplete="name" maxLength={150} value={names.ar}
                       onChange={(e) => { setNames((s) => ({ ...s, ar: e.target.value })); setBad((b) => ({ ...b, ar: '' })); }} />
                {bad.ar && <span className="s-err">{bad.ar}</span>}
              </label>
              <label className={field('en')}>
                <span className="s-field__label">{L('الاسم بالكامل بالإنجليزي', 'Full name in English')}<span className="s-req"> *</span></span>
                <input className="s-input" dir="ltr" lang="en" autoComplete="name" maxLength={150} value={names.en}
                       onChange={(e) => { setNames((s) => ({ ...s, en: e.target.value })); setBad((b) => ({ ...b, en: '' })); }} />
                {bad.en && <span className="s-err">{bad.en}</span>}
              </label>
              <label className={field('mobile')}>
                <span className="s-field__label">{L('رقم الموبايل', 'Mobile number')}<span className="s-req"> *</span></span>
                <input className="s-input" type="tel" inputMode="tel" dir="ltr" autoComplete="tel" maxLength={20} value={mobile}
                       onChange={(e) => { setMobile(e.target.value); setBad((b) => ({ ...b, mobile: '' })); }} />
                {bad.mobile ? <span className="s-err">{bad.mobile}</span> : <span className="s-hint">{L('مثال: 01012345678', 'For example: 01012345678')}</span>}
              </label>
              <label className={field('email')}>
                <span className="s-field__label">{L('البريد الإلكتروني (اختياري)', 'E-mail (optional)')}</span>
                <input className="s-input" type="email" dir="ltr" autoComplete="email" maxLength={150} value={email}
                       onChange={(e) => { setEmail(e.target.value); setBad((b) => ({ ...b, email: '' })); }} />
                {bad.email && <span className="s-err">{bad.email}</span>}
              </label>
              <label className={field('age')}>
                <span className="s-field__label">{L('السن (اختياري)', 'Age (optional)')}</span>
                <input className="s-input" type="number" inputMode="numeric" min={1} max={120} value={age}
                       onChange={(e) => { setAge(e.target.value); setBad((b) => ({ ...b, age: '' })); }} />
                {bad.age && <span className="s-err">{bad.age}</span>}
              </label>
              <div className={field('married')}>
                <span className="s-field__label">{L('الحالة الاجتماعية (اختياري)', 'Marital status (optional)')}</span>
                <select className="s-input" value={married} onChange={(e) => { setMarried(e.target.value); setBad((b) => ({ ...b, married: '' })); }}>
                  <option value="">{L('اختار', 'Choose')}</option>
                  <option value="yes">{L('متزوج', 'Married')}</option>
                  <option value="no">{L('غير متزوج', 'Not married')}</option>
                </select>
                {bad.married && <span className="s-err">{bad.married}</span>}
              </div>
            </div>
          </fieldset>

          <fieldset className="s-fs">
            <legend>{L('٢. الجلسة', '2. The session')}</legend>
            <div className="s-grid2">
              <div className="s-span2">
                <span className="s-field__label">{L('نوع الجلسة', 'Session type')}</span>
                <div className="s-seg" role="radiogroup" aria-label={L('نوع الجلسة', 'Session type')} style={{ marginTop: '.35rem' }}>
                  {([['individual', L('فردية', 'Individual')], ['couple', L('زوجية', 'Couples')]] as const).map(([k, label]) => (
                    <button key={k} type="button" role="radio" aria-checked={sessionType === k} className={sessionType === k ? 'is-on' : ''}
                            onClick={() => setSessionType(k)}>{label}</button>
                  ))}
                </div>
              </div>
              <label className="s-span2 s-field">
                <span className="s-field__label">{L('مشير محدد (اختياري)', 'Preferred counsellor (optional)')}</span>
                <select className="s-input" value={counsellorId} onChange={(e) => setCounsellorId(e.target.value)}>
                  <option value="">{L('رشّحولي الأنسب', 'Please recommend someone')}</option>
                  {choices.map((c) => (
                    <option key={c.counsellor_id} value={c.counsellor_id}>
                      {c.full_name} · {lang === 'ar' ? c.specialty_ar : c.specialty_en}
                      {c.married_only ? L(' · متزوجين فقط', ' · married only') : ''}
                    </option>
                  ))}
                </select>
                {choices.length === 0
                  ? <span className="s-hint">{L('مفيش مشير متاح للنوع ده دلوقتي - اكتب طلبك وفريق المشورة هيحدد الأنسب.', 'No counsellor takes this type right now - send the request and the team will pick the right one.')}</span>
                  : pickedPrice != null
                    ? <span className="s-price-hint">{L('سعر الجلسة', 'Session price')}: {show.money(pickedPrice)}</span>
                    : <span className="s-hint">{L('السعر بيتحدد مع فريق المشورة.', 'The team confirms the price with you.')}</span>}
              </label>
            </div>
          </fieldset>

          <fieldset className="s-fs">
            <legend>{L('٣. كلام إضافي (اختياري)', '3. Anything else (optional)')}</legend>
            <label className="s-field">
              <span className="s-field__label">{L('معلومات تساعدنا نتابع طلبك', 'Anything that helps us follow up')}</span>
              <textarea className="s-input" maxLength={1000} value={message} onChange={(e) => setMessage(e.target.value)} />
            </label>
          </fieldset>
        </form>
      )}
    </Modal>
  );
}

export function CounsellorApplicationModal({ onClose }: { onClose: () => void }) {
  const { lang } = useLang();
  const L = (ar: string, en: string) => (lang === 'ar' ? ar : en);
  const [names, setNames] = useState({ ar: '', en: '' });
  const [mobile, setMobile] = useState('');
  const [email, setEmail] = useState('');
  const [specialty, setSpecialty] = useState('counseling');
  const [experience, setExperience] = useState('');
  const [qualifications, setQualifications] = useState('');
  const [message, setMessage] = useState('');
  const [bad, setBad] = useState<Bad>({});
  const [busy, setBusy] = useState(false);
  const [result, setResult] = useState<'sent' | 'failed' | null>(null);
  const [token] = useState(responseId);
  const form = useRef<HTMLFormElement>(null);

  function check(): Bad {
    const e: Bad = {};
    const ar = names.ar.trim(), en = names.en.trim();
    if (!ar) e.ar = L('اكتب الاسم بالكامل بالعربي.', 'Write the full name in Arabic.');
    else if (!AR_NAME.test(ar)) e.ar = L('الاسم بالعربي بحروف عربية.', 'The Arabic name must be in Arabic letters.');
    else if (words(ar) < 2) e.ar = L('اكتب الاسم الأول واسم العائلة.', 'Write the first name and the family name.');
    if (!en) e.en = L('اكتب الاسم بالكامل بالإنجليزي.', 'Write the full name in English.');
    else if (!EN_NAME.test(en)) e.en = L('الاسم بالإنجليزي بحروف إنجليزية.', 'The English name must be in English letters.');
    else if (words(en) < 2) e.en = L('اكتب الاسم الأول واسم العائلة.', 'Write the first name and the family name.');
    if (!mobile.trim()) e.mobile = L('اكتب رقم الموبايل.', 'Write the mobile number.');
    else if (!egyptianMobile(mobile)) e.mobile = L('رقم مصري زي 01012345678.', 'An Egyptian number like 01012345678.');
    if (!email.trim()) e.email = L('اكتب البريد الإلكتروني.', 'Write the e-mail address.');
    else if (!EMAIL.test(email.trim())) e.email = L('راجع صيغة البريد.', 'Check the e-mail address.');
    if (experience === '' || Number(experience) < 0 || Number(experience) > 70) e.experience = L('سنوات الخبرة من 0 لـ 70.', 'Years of experience from 0 to 70.');
    if (!qualifications.trim()) e.qualifications = L('اكتب المؤهلات والتدريب.', 'Write the qualifications and training.');
    return e;
  }

  async function submit(ev: FormEvent<HTMLFormElement>) {
    ev.preventDefault();
    const e = check();
    setBad(e);
    if (Object.keys(e).length) {
      form.current?.querySelector<HTMLElement>('.is-bad .s-input, .is-bad input, .is-bad select, .is-bad textarea')?.focus();
      return;
    }
    setBusy(true); setResult(null);
    const { data, error } = await db.rpc('public_counsellor_application', {
      p_response_id: token, p_name_ar: names.ar.trim(), p_name_en: names.en.trim(), p_mobile: egyptianMobile(mobile) ?? mobile.trim(),
      p_email: email.trim(), p_specialty: specialty, p_experience_years: Number(experience),
      p_qualifications: qualifications.trim(), p_message: message.trim() || null,
    });
    setBusy(false);
    setResult(!error && (data as Result | null)?.ok ? 'sent' : 'failed');
  }

  const close = onClose;
  const field = (k: string) => `s-field${bad[k] ? ' is-bad' : ''}`;

  return (
    <Modal
      title={L('تقديم للانضمام كمشير', 'Apply to join as a counsellor')}
      subtitle={L('ابعت بياناتك وخبرتك، وفريق المشورة هيراجع الطلب ويتواصل معاك.', 'Share your details and experience. The counselling team will review the application and contact you.')}
      closeLabel={L('إغلاق', 'Close')}
      onClose={close}
      wide
      footer={result === 'sent' ? (
        <div className="s-modal__actions"><button type="button" className="s-btn" onClick={close}>{L('تمام، اقفل', 'Done, close')}</button></div>
      ) : (
        <>
          <p className="s-modal__note">{L('التقديم لا ينشئ حسابًا أو ملف مشير تلقائيًا؛ الطلب بيتراجع من الإدارة.', 'Applying does not create an account or counsellor profile. Staff will review the application.')}</p>
          <div className="s-modal__actions">
            <button type="button" className="s-btn s-btn--ghost" onClick={close}>{L('إلغاء', 'Cancel')}</button>
            <button type="submit" form="counsellor-apply" className="s-btn" disabled={busy}>
              {busy ? L('جاري الإرسال…', 'Sending…') : L('إرسال طلب الانضمام', 'Send application')}
            </button>
          </div>
        </>
      )}
    >
      {result === 'sent' ? (
        <div className="s-done">
          <div className="s-done__icon" aria-hidden="true">✓</div>
          <h3>{L('وصل طلبك', 'Your application was received')}</h3>
          <p>{L('شكرًا لاهتمامك. فريق المشورة هيراجع الطلب ويتواصل معاك.', 'Thank you for your interest. The counselling team will review it and contact you.')}</p>
        </div>
      ) : (
        <form id="counsellor-apply" ref={form} noValidate onSubmit={submit}>
          {result === 'failed' && (
            <div className="s-intake__notice is-error" role="alert">
              {L('الطلب ما اتبعتش. راجع البيانات وجرب تاني.', 'The application was not sent. Check the details and try again.')}
            </div>
          )}
          <fieldset className="s-fs">
            <legend>{L('١. بياناتك', '1. Your details')}</legend>
            <div className="s-grid2">
              <label className={field('ar')}>
                <span className="s-field__label">{L('الاسم بالكامل بالعربي', 'Full name in Arabic')}<span className="s-req"> *</span></span>
                <input className="s-input" dir="rtl" lang="ar" autoComplete="name" maxLength={150} value={names.ar}
                       onChange={(e) => { setNames((s) => ({ ...s, ar: e.target.value })); setBad((b) => ({ ...b, ar: '' })); }} />
                {bad.ar && <span className="s-err">{bad.ar}</span>}
              </label>
              <label className={field('en')}>
                <span className="s-field__label">{L('الاسم بالكامل بالإنجليزي', 'Full name in English')}<span className="s-req"> *</span></span>
                <input className="s-input" dir="ltr" lang="en" autoComplete="name" maxLength={150} value={names.en}
                       onChange={(e) => { setNames((s) => ({ ...s, en: e.target.value })); setBad((b) => ({ ...b, en: '' })); }} />
                {bad.en && <span className="s-err">{bad.en}</span>}
              </label>
              <label className={field('mobile')}>
                <span className="s-field__label">{L('رقم الموبايل', 'Mobile number')}<span className="s-req"> *</span></span>
                <input className="s-input" type="tel" inputMode="tel" dir="ltr" autoComplete="tel" maxLength={20} value={mobile}
                       onChange={(e) => { setMobile(e.target.value); setBad((b) => ({ ...b, mobile: '' })); }} />
                {bad.mobile ? <span className="s-err">{bad.mobile}</span> : <span className="s-hint">{L('مثال: 01012345678', 'For example: 01012345678')}</span>}
              </label>
              <label className={field('email')}>
                <span className="s-field__label">{L('البريد الإلكتروني', 'E-mail')}<span className="s-req"> *</span></span>
                <input className="s-input" type="email" dir="ltr" autoComplete="email" maxLength={150} value={email}
                       onChange={(e) => { setEmail(e.target.value); setBad((b) => ({ ...b, email: '' })); }} />
                {bad.email && <span className="s-err">{bad.email}</span>}
              </label>
            </div>
          </fieldset>
          <fieldset className="s-fs">
            <legend>{L('٢. الخبرة', '2. Experience')}</legend>
            <div className="s-grid2">
              <label className="s-field">
                <span className="s-field__label">{L('التخصص', 'Specialty')}</span>
                <select className="s-input" value={specialty} onChange={(e) => setSpecialty(e.target.value)}>
                  <option value="counseling">{L('استشارات', 'Counselling')}</option>
                  <option value="mental_health">{L('صحة نفسية', 'Mental health')}</option>
                  <option value="nutrition">{L('تغذية', 'Nutrition')}</option>
                </select>
              </label>
              <label className={field('experience')}>
                <span className="s-field__label">{L('سنوات الخبرة', 'Years of experience')}<span className="s-req"> *</span></span>
                <input className="s-input" type="number" inputMode="numeric" min={0} max={70} value={experience}
                       onChange={(e) => { setExperience(e.target.value); setBad((b) => ({ ...b, experience: '' })); }} />
                {bad.experience && <span className="s-err">{bad.experience}</span>}
              </label>
              <label className={`${field('qualifications')} s-span2`}>
                <span className="s-field__label">{L('المؤهلات والتدريب', 'Qualifications and training')}<span className="s-req"> *</span></span>
                <textarea className="s-input" maxLength={1000} value={qualifications}
                          onChange={(e) => { setQualifications(e.target.value); setBad((b) => ({ ...b, qualifications: '' })); }} />
                {bad.qualifications && <span className="s-err">{bad.qualifications}</span>}
              </label>
              <label className="s-field s-span2">
                <span className="s-field__label">{L('رسالة إضافية (اختياري)', 'Additional message (optional)')}</span>
                <textarea className="s-input" maxLength={1500} value={message} onChange={(e) => setMessage(e.target.value)} />
              </label>
            </div>
          </fieldset>
        </form>
      )}
    </Modal>
  );
}

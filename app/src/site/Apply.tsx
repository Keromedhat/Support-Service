/* =====================================================================================
   Applying to a course — the OLD site's own sheet, in two steps:
     1. first time, or already registered (Client ID + mobile)
     2. the applicant's details, the child's details when the course is for children,
        and the course's own questions
   The sheet markup and classes are the old page's (legacy.css), and its texts are in
   applyTexts.ts. What happens on Send is the centre's own rule: api.public_course_apply
   -> stg.receive_course_application, so the request is saved in stg.form_submissions and
   the person/enrollment is created in the "Applied" state for staff to confirm.
   ===================================================================================== */
import { useRef, useState, type ChangeEvent } from 'react';
import { db, isChildCourse, useLang, useShow, type Course, type Question, type Round } from './core';
import { AP, type Bi } from './applyTexts';

const pick = (b: Bi, lang: string) => (lang === 'ar' ? b.ar : b.en);
const words = (s: string) => s.trim().split(/\s+/).filter(Boolean).length;
const AR_NAME = /^[\u0600-\u06FF\s.'-]+$/;
const EN_NAME = /^[A-Za-z\s.'-]+$/;

/** The mobile as the centre reads it: 01xxxxxxxxx (Egyptian), also accepting +20 / 0020. */
function egyptianMobile(raw: string): string | null {
  let s = raw.replace(/[\u0660-\u0669]/g, (d) => String(d.charCodeAt(0) - 0x0660))
             .replace(/[\u06F0-\u06F9]/g, (d) => String(d.charCodeAt(0) - 0x06F0))
             .replace(/[^\d+]/g, '');
  if (s.startsWith('+')) s = s.slice(1);
  else if (s.startsWith('00')) s = s.slice(2);
  if (s.startsWith('20')) s = '0' + s.slice(2);
  return /^01[0125]\d{8}$/.test(s) ? s : null;
}

type Form = {
  client: string;
  nameAr: string; nameEn: string; mobile: string; birth: string; gender: string; email: string; address: string;
  forChild: boolean; childAr: string; childEn: string; childBirth: string; childGender: string;
};
const EMPTY: Form = {
  client: '', nameAr: '', nameEn: '', mobile: '', birth: '', gender: '', email: '', address: '',
  forChild: false, childAr: '', childEn: '', childBirth: '', childGender: '',
};

export function ApplySheet({ course, round, onClose }: { course: Course; round: Round; onClose: () => void }) {
  const { lang, t } = useLang();
  const show = useShow();
  const [step, setStep] = useState<1 | 2>(1);
  const [returning, setReturning] = useState(false);
  const [f, setF] = useState<Form>(EMPTY);
  const [ans, setAns] = useState<Record<string, unknown>>({});
  const [bad, setBad] = useState<Record<string, string>>({});
  const [busy, setBusy] = useState(false);
  const [done, setDone] = useState<{ code: string | null; known: boolean } | null>(null);
  const [copied, setCopied] = useState(false);
  const responseId = useRef<string>((globalThis.crypto?.randomUUID?.() ?? `r-${Date.now()}-${Math.random().toString(36).slice(2)}`));

  const child = isChildCourse(course);
  const set = (k: keyof Form) => (e: ChangeEvent<HTMLInputElement>) =>
    setF((s) => ({ ...s, [k]: e.target.value }));
  const err = (k: string) => bad[k];
  const clearBad = (k: string) => setBad((b) => { const n = { ...b }; delete n[k]; return n; });

  const fail = (map: Record<string, string>) => { setBad(map); return false; };

  /* the same rules the centre applies, checked here first so the visitor is not sent round a trip */
  function checkStep2(): boolean {
    const e: Record<string, string> = {};
    if (returning) {
      if (!f.client.trim()) e.client = pick(AP.e.client_code_required, lang);
      const m = egyptianMobile(f.mobile);
      if (!m) e.mobile = pick(AP.e.mobile_invalid, lang);
    } else {
      const ar = f.nameAr.trim(), en = f.nameEn.trim();
      if (!ar) e.nameAr = pick(AP.e.name_ar_required, lang);
      else if (!AR_NAME.test(ar)) e.nameAr = pick(AP.e.name_ar_not_arabic, lang);
      else if (words(ar) < 3) e.nameAr = pick(AP.e.name_ar_three_parts, lang);
      if (!en) e.nameEn = pick(AP.e.name_en_required, lang);
      else if (!EN_NAME.test(en)) e.nameEn = pick(AP.e.name_en_not_english, lang);
      else if (words(en) < 3) e.nameEn = pick(AP.e.name_en_three_parts, lang);
      const m = egyptianMobile(f.mobile);
      if (!m) e.mobile = pick(AP.e.mobile_invalid, lang);
      if (!f.birth) e.birth = pick(AP.e.birth_date_required, lang);
      else if (new Date(f.birth) > new Date()) e.birth = pick(AP.e.birth_date_invalid, lang);
      if (!f.gender) e.gender = pick(AP.e.gender_required, lang);
      if (f.email.trim() && !/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(f.email.trim())) e.email = pick(AP.e.email_invalid, lang);
      if (child && f.forChild) {
        const car = f.childAr.trim(), cen = f.childEn.trim();
        if (!car) e.childAr = pick(AP.e.child_name_ar_required, lang);
        else if (!AR_NAME.test(car)) e.childAr = pick(AP.e.child_name_ar_not_arabic, lang);
        else if (words(car) < 3) e.childAr = pick(AP.e.child_name_ar_three_parts, lang);
        if (!cen) e.childEn = pick(AP.e.child_name_en_required, lang);
        else if (!EN_NAME.test(cen)) e.childEn = pick(AP.e.child_name_en_not_english, lang);
        else if (words(cen) < 3) e.childEn = pick(AP.e.child_name_en_three_parts, lang);
        if (!f.childBirth) e.childBirth = pick(AP.e.birth_date_required, lang);
        if (!f.childGender) e.childGender = pick(AP.e.gender_required, lang);
      }
    }
    for (const q of course.questions) {
      const v = ans[q.id];
      const empty = v === undefined || v === null || v === '' || (Array.isArray(v) && v.length === 0);
      if (q.required && empty) e[`q-${q.id}`] = pick(AP.e.answer_required, lang).replace('{q}', q.text);
    }
    if (Object.keys(e).length) return fail(e);
    return true;
  }

  async function submit() {
    if (!checkStep2()) return;
    setBusy(true);
    const answers: Record<string, unknown> = {};
    for (const q of course.questions) {
      const v = ans[q.id];
      if (v === undefined || v === null || v === '') continue;
      answers[q.id] = v;
    }
    const { data, error } = await db.rpc('public_course_apply', {
      p_response_id: responseId.current,
      p_round_id: round.round_id,
      p_client_code: returning ? f.client.trim().toUpperCase() : null,
      p_applicant_name: returning ? null : f.nameEn.trim(),
      p_applicant_name_ar: returning ? null : f.nameAr.trim(),
      p_applicant_mobile: f.mobile.trim(),
      p_applicant_email: returning ? null : (f.email.trim() || null),
      p_applicant_birth_date: returning ? null : (f.birth || null),
      p_applicant_gender: returning ? null : (f.gender || null),
      p_applicant_address: returning ? null : (f.address.trim() || null),
      p_participant_is_dependent: child && f.forChild,
      p_participant_name: child && f.forChild ? f.childEn.trim() : null,
      p_participant_name_ar: child && f.forChild ? f.childAr.trim() : null,
      p_participant_birth_date: child && f.forChild ? (f.childBirth || null) : null,
      p_participant_gender: child && f.forChild ? (f.childGender || null) : null,
      p_answers: answers,
    });
    setBusy(false);
    if (error) { setBad({ form: pick(AP.e.error, lang) }); return; }
    const r = (data ?? {}) as { ok?: boolean; code?: string; question_id?: number; client_code?: string | null; known_client?: boolean };
    if (r.ok) { setDone({ code: r.client_code ?? null, known: !!r.known_client }); return; }
    const code = r.code ?? 'error';
    const known = AP.e[code];
    const msg = known ? pick(known, lang) : pick(AP.e.error, lang);
    if (code === 'answer_required' || code === 'answer_invalid') {
      const q = course.questions.find((x) => x.id === r.question_id);
      setBad({ form: msg, ...(q ? { [`q-${q.id}`]: msg } : {}) });
    } else {
      setBad({ form: msg });
    }
  }

  const question = (q: Question) => {
    const v = ans[q.id];
    const setV = (val: unknown) => setAns((s) => ({ ...s, [q.id]: val }));
    const cls = bad[`q-${q.id}`] ? 's-field is-bad' : 's-field';
    return (
      <label className={cls} key={q.id} id={`q-${q.id}`}>
        <span className="s-field__label">{q.text}{q.required && <span className="s-req" aria-label="*"> *</span>}</span>
        {q.help && <span className="s-hint">{q.help}</span>}
        {q.type === 'long'
          ? <textarea className="s-input" rows={3} maxLength={3000} value={(v as string) ?? ''} onChange={(e) => setV(e.target.value)} />
          : q.type === 'single'
            ? <div className="s-options" role="radiogroup" aria-label={q.text}>
                {q.options.map((o) => (
                  <label key={o} className={`s-option${v === o ? ' is-on' : ''}`}>
                    <input type="radio" name={`q${q.id}`} checked={v === o} onChange={() => setV(o)} /> {o}
                  </label>
                ))}
              </div>
            : q.type === 'multi'
              ? <div className="s-options">
                  {q.options.map((o) => {
                    const arr = Array.isArray(v) ? (v as string[]) : [];
                    return (
                      <label key={o} className={`s-option${arr.includes(o) ? ' is-on' : ''}`}>
                        <input type="checkbox" checked={arr.includes(o)} onChange={(e) => setV(e.target.checked ? [...arr, o] : arr.filter((x) => x !== o))} /> {o}
                      </label>
                    );
                  })}
                </div>
              : q.type === 'yesno'
                ? <div className="s-seg">
                    <button type="button" className={v === true ? 'is-on' : ''} aria-pressed={v === true} onClick={() => setV(true)}>{pick(AP.yes, lang)}</button>
                    <button type="button" className={v === false ? 'is-on' : ''} aria-pressed={v === false} onClick={() => setV(false)}>{pick(AP.no, lang)}</button>
                  </div>
                : <input className="s-input" type={q.type === 'date' ? 'date' : q.type === 'number' ? 'number' : 'text'}
                         maxLength={300} value={(v as string) ?? ''} onChange={(e) => setV(q.type === 'number' ? (e.target.value === '' ? '' : Number(e.target.value)) : e.target.value)} />}
        {bad[`q-${q.id}`] && <span className="s-err">{bad[`q-${q.id}`]}</span>}
      </label>
    );
  };

  return (
    <div className="s-sheet" role="dialog" aria-modal="true" aria-label={pick(AP.title, lang)}>
      <div className="s-sheet__scrim" onClick={onClose} />
      <div className="s-sheet__panel">
        <header className="s-sheet__head">
          <div className="s-sheet__title"><h2>{pick(AP.title, lang)}</h2></div>
          <button type="button" className="s-iconbtn" aria-label={pick(AP.close, lang)} onClick={onClose}>×</button>
        </header>
        <div className="s-sheet__sum">
          <div>
            <strong>{course.content_name}</strong>
            <span>{[round.start_date ? show.date(round.start_date) : '', t('round', { n: round.round_number })].filter(Boolean).join(' · ')}</span>
          </div>
        </div>

        <div className="s-sheet__body">
          {done ? (
            <div className="s-done">
              <div className="s-done__icon" aria-hidden="true">✓</div>
              <h3>{pick(AP.doneTitle, lang)}</h3>
              <p>{pick(AP.doneText, lang)}</p>
              {done.code && (
                <div className="s-code">
                  <span>{pick(AP.yourCode, lang)}</span>
                  <strong dir="ltr">{done.code}</strong>
                  <button type="button" className="s-btn s-btn--ghost"
                          onClick={() => { navigator.clipboard?.writeText(done.code!).then(() => setCopied(true)).catch(() => {}); }}>
                    {copied ? pick(AP.copied, lang) : pick(AP.copy, lang)}
                  </button>
                  <p>{pick(AP.yourCodeHint, lang)}</p>
                </div>
              )}
              {done.known && <p className="s-note">{pick(AP.knownClient, lang)}</p>}
              <button type="button" className="s-btn" onClick={onClose}>{pick(AP.backToCourses, lang)}</button>
            </div>
          ) : step === 1 ? (
            <div className="s-step1">
              <h3 className="s-q">{pick(AP.firstQ, lang)}</h3>
              <p className="s-muted s-small">{pick(AP.firstHint, lang)}</p>
              <div className="s-pick" role="radiogroup" aria-label={pick(AP.firstQ, lang)}>
                <button type="button" className={`s-pickcard${returning === false ? ' is-on' : ''}`} role="radio" aria-checked={returning === false}
                        onClick={() => { setReturning(false); setBad({}); setStep(2); }}>
                  <span className="s-pickcard__icon" aria-hidden="true">
                    <svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round"><path d="M3 20v-1a6 6 0 0 1 12 0v1M9 11a4 4 0 1 0 0-8 4 4 0 0 0 0 8zM19 8v6M16 11h6" /></svg>
                  </span>
                  <span className="s-pickcard__text"><strong>{pick(AP.newTitle, lang)}</strong><span>{pick(AP.newSub, lang)}</span></span>
                  <span className="s-pickcard__radio" aria-hidden="true" />
                </button>
                <button type="button" className={`s-pickcard${returning ? ' is-on' : ''}`} role="radio" aria-checked={returning}
                        onClick={() => { setReturning(true); setBad({}); setStep(2); }}>
                  <span className="s-pickcard__icon" aria-hidden="true">
                    <svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round"><path d="M4 5h16v14H4zM8 10a2 2 0 1 0 4 0 2 2 0 0 0-4 0M6.5 16a3.5 3.5 0 0 1 7 0M15 9h3M15 13h3" /></svg>
                  </span>
                  <span className="s-pickcard__text"><strong>{pick(AP.retTitle, lang)}</strong><span>{pick(AP.retSub, lang)}</span></span>
                  <span className="s-pickcard__radio" aria-hidden="true" />
                </button>
              </div>
            </div>
          ) : (
            <form noValidate onSubmit={(e) => { e.preventDefault(); void submit(); }}>
              <fieldset className="s-fs">
                <legend>{pick(AP.personal, lang)}</legend>
                {returning ? (
                  <>
                    <label className={`s-field${err('client') ? ' is-bad' : ''}`} id="f-client">
                      <span className="s-field__label">{pick(AP.clientCode, lang)}<span className="s-req" aria-label="*"> *</span></span>
                      <input className="s-input" dir="ltr" autoComplete="off" maxLength={40} value={f.client}
                             onChange={(e) => { set('client')(e); clearBad('client'); }} />
                      <span className="s-hint">{pick(AP.clientHint, lang)}</span>
                      {err('client') && <span className="s-err">{err('client')}</span>}
                    </label>
                    <label className={`s-field${err('mobile') ? ' is-bad' : ''}`} id="f-mobile">
                      <span className="s-field__label">{pick(AP.mobile, lang)}<span className="s-req" aria-label="*"> *</span></span>
                      <input className="s-input" inputMode="tel" dir="ltr" autoComplete="tel" value={f.mobile}
                             onChange={(e) => { set('mobile')(e); clearBad('mobile'); }} />
                      <span className="s-hint">{pick(AP.mobileHint, lang)}</span>
                      {err('mobile') && <span className="s-err">{err('mobile')}</span>}
                    </label>
                  </>
                ) : (
                  <>
                    <label className={`s-field${err('nameAr') ? ' is-bad' : ''}`} id="f-nameAr">
                      <span className="s-field__label">{pick(AP.nameAr, lang)}<span className="s-req" aria-label="*"> *</span></span>
                      <input className="s-input" dir="rtl" lang="ar" autoComplete="name" maxLength={150} value={f.nameAr}
                             onChange={(e) => { set('nameAr')(e); clearBad('nameAr'); }} />
                      <span className="s-hint">{pick(AP.nameHint, lang)}</span>
                      {err('nameAr') && <span className="s-err">{err('nameAr')}</span>}
                    </label>
                    <label className={`s-field${err('nameEn') ? ' is-bad' : ''}`} id="f-nameEn">
                      <span className="s-field__label">{pick(AP.nameEn, lang)}<span className="s-req" aria-label="*"> *</span></span>
                      <input className="s-input" dir="ltr" lang="en" autoComplete="name" maxLength={150} value={f.nameEn}
                             onChange={(e) => { set('nameEn')(e); clearBad('nameEn'); }} />
                      <span className="s-hint">{pick(AP.nameHint, lang)}</span>
                      {err('nameEn') && <span className="s-err">{err('nameEn')}</span>}
                    </label>
                    <label className={`s-field${err('mobile') ? ' is-bad' : ''}`} id="f-mobile">
                      <span className="s-field__label">{pick(AP.mobile, lang)}<span className="s-req" aria-label="*"> *</span></span>
                      <input className="s-input" type="tel" inputMode="tel" dir="ltr" autoComplete="tel" value={f.mobile}
                             onChange={(e) => { set('mobile')(e); clearBad('mobile'); }} />
                      <span className="s-hint">{pick(AP.mobileHint, lang)}</span>
                      {err('mobile') && <span className="s-err">{err('mobile')}</span>}
                    </label>
                    <div className="s-two">
                      <label className={`s-field${err('birth') ? ' is-bad' : ''}`} id="f-birth">
                        <span className="s-field__label">{pick(AP.birth, lang)}<span className="s-req" aria-label="*"> *</span></span>
                        <input className="s-input" type="date" value={f.birth} onChange={(e) => { set('birth')(e); clearBad('birth'); }} />
                        {err('birth') && <span className="s-err">{err('birth')}</span>}
                      </label>
                      <div className={`s-field${err('gender') ? ' is-bad' : ''}`} id="f-gender" role="radiogroup" aria-label={pick(AP.gender, lang)}>
                        <span className="s-field__label">{pick(AP.gender, lang)}<span className="s-req"> *</span></span>
                        <div className="s-seg">
                          <button type="button" role="radio" aria-checked={f.gender === 'F'} className={f.gender === 'F' ? 'is-on' : ''}
                                  onClick={() => { setF((s) => ({ ...s, gender: 'F' })); clearBad('gender'); }}>{pick(AP.female, lang)}</button>
                          <button type="button" role="radio" aria-checked={f.gender === 'M'} className={f.gender === 'M' ? 'is-on' : ''}
                                  onClick={() => { setF((s) => ({ ...s, gender: 'M' })); clearBad('gender'); }}>{pick(AP.male, lang)}</button>
                        </div>
                        {err('gender') && <span className="s-err">{err('gender')}</span>}
                      </div>
                    </div>
                  </>
                )}
              </fieldset>

              {!returning && (
                <fieldset className="s-fs">
                  <legend>{pick(AP.contact, lang)}</legend>
                  <label className={`s-field${err('email') ? ' is-bad' : ''}`} id="f-email">
                    <span className="s-field__label">{pick(AP.email, lang)}</span>
                    <input className="s-input" type="email" dir="ltr" autoComplete="email" maxLength={150} value={f.email}
                           onChange={(e) => { set('email')(e); clearBad('email'); }} />
                    {err('email') && <span className="s-err">{err('email')}</span>}
                  </label>
                  <label className="s-field" id="f-address">
                    <span className="s-field__label">{pick(AP.address, lang)}</span>
                    <input className="s-input" autoComplete="address-level2" maxLength={300} value={f.address} onChange={set('address')} />
                  </label>
                </fieldset>
              )}

              {child && !returning && (
                <fieldset className="s-fs">
                  <legend>{pick(AP.childBox, lang)}</legend>
                  <div className="s-field" role="radiogroup" aria-label={pick(AP.childFor, lang)}>
                    <span className="s-field__label">{pick(AP.childFor, lang)}</span>
                    <div className="s-seg">
                      <button type="button" role="radio" aria-checked={f.forChild} className={f.forChild ? 'is-on' : ''} onClick={() => setF((s) => ({ ...s, forChild: true }))}>{pick(AP.yes, lang)}</button>
                      <button type="button" role="radio" aria-checked={!f.forChild} className={!f.forChild ? 'is-on' : ''} onClick={() => setF((s) => ({ ...s, forChild: false }))}>{pick(AP.no, lang)}</button>
                    </div>
                    <span className="s-hint">{pick(AP.childForHint, lang)}</span>
                  </div>
                  {f.forChild && (
                    <>
                      <label className={`s-field${err('childAr') ? ' is-bad' : ''}`} id="f-childAr">
                        <span className="s-field__label">{pick(AP.nameAr, lang)}<span className="s-req" aria-label="*"> *</span></span>
                        <input className="s-input" dir="rtl" lang="ar" maxLength={150} value={f.childAr}
                               onChange={(e) => { set('childAr')(e); clearBad('childAr'); }} />
                        <span className="s-hint">{pick(AP.nameHint, lang)}</span>
                        {err('childAr') && <span className="s-err">{err('childAr')}</span>}
                      </label>
                      <label className={`s-field${err('childEn') ? ' is-bad' : ''}`} id="f-childEn">
                        <span className="s-field__label">{pick(AP.nameEn, lang)}<span className="s-req" aria-label="*"> *</span></span>
                        <input className="s-input" dir="ltr" lang="en" maxLength={150} value={f.childEn}
                               onChange={(e) => { set('childEn')(e); clearBad('childEn'); }} />
                        <span className="s-hint">{pick(AP.nameHint, lang)}</span>
                        {err('childEn') && <span className="s-err">{err('childEn')}</span>}
                      </label>
                      <div className="s-two">
                        <label className={`s-field${err('childBirth') ? ' is-bad' : ''}`} id="f-childBirth">
                          <span className="s-field__label">{pick(AP.birth, lang)}<span className="s-req" aria-label="*"> *</span></span>
                          <input className="s-input" type="date" value={f.childBirth} onChange={(e) => { set('childBirth')(e); clearBad('childBirth'); }} />
                          {err('childBirth') && <span className="s-err">{err('childBirth')}</span>}
                        </label>
                        <div className={`s-field${err('childGender') ? ' is-bad' : ''}`} role="radiogroup" aria-label={pick(AP.gender, lang)}>
                          <span className="s-field__label">{pick(AP.gender, lang)}<span className="s-req"> *</span></span>
                          <div className="s-seg">
                            <button type="button" role="radio" aria-checked={f.childGender === 'F'} className={f.childGender === 'F' ? 'is-on' : ''}
                                    onClick={() => { setF((s) => ({ ...s, childGender: 'F' })); clearBad('childGender'); }}>{pick(AP.female, lang)}</button>
                            <button type="button" role="radio" aria-checked={f.childGender === 'M'} className={f.childGender === 'M' ? 'is-on' : ''}
                                    onClick={() => { setF((s) => ({ ...s, childGender: 'M' })); clearBad('childGender'); }}>{pick(AP.male, lang)}</button>
                          </div>
                          {err('childGender') && <span className="s-err">{err('childGender')}</span>}
                        </div>
                      </div>
                    </>
                  )}
                </fieldset>
              )}

              {course.questions.length > 0 && (
                <fieldset className="s-fs">
                  <legend>{pick(AP.questions, lang)}</legend>
                  {course.questions.map(question)}
                </fieldset>
              )}

              <p className="s-muted s-small">{pick(AP.note, lang)}</p>
              {bad.form && <p className="s-err s-err--block">{bad.form}</p>}
              <button className="s-btn s-btn--block s-btn--big" disabled={busy} type="submit">
                {busy ? pick(AP.sending, lang) : pick(AP.send, lang)}
              </button>
              <button type="button" className="s-btn s-btn--ghost s-btn--block s-apply__back" onClick={() => { setBad({}); setStep(1); }}>
                {pick(AP.back, lang)}
              </button>
            </form>
          )}
        </div>

        <footer className="s-sheet__foot">
          <span>{pick(AP.stepOf, lang).replace('{n}', done ? '2' : String(step))}</span>
          <span className="s-sheet__brand">{t('siteName')}</span>
        </footer>
      </div>
    </div>
  );
}

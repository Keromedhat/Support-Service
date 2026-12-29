import { useState, type FormEvent } from 'react';
import { callRule } from '../../lib/supabase';
import { todayISO } from '../../lib/data';
import { useI18n } from '../../lib/i18n';
import { Drawer, Field, Notice, SelectField, TextAreaField } from '../../components/ui';
import { PersonPicker, type PersonRow } from './common';

type Existing = {
  person_id: number; full_name: string; is_dependent: boolean; contact_mobile: string | null; email: string | null;
  birth_date: string | null; gender: string | null; address?: string | null; guardian_name?: string | null;
  name_ar?: string | null; name_en?: string | null;
};

/** A full name has at least 3 parts (first, father, grandfather). Same rule as the database. */
export function nameOk(n: string) {
  return n.trim().split(/\s+/).filter(Boolean).length >= 3;
}

/** Same letter rules as the database: Arabic letters only / English letters only. */
export const isArabicName = (n: string) => /^[؀-ۿ .'-]+$/.test(n.trim());
export const isEnglishName = (n: string) => /^[A-Za-z .'-]+$/.test(n.trim());

/** The two name boxes (Arabic + English), each at least 3 names. */
export function nameError(ar: string, en: string, codeText: (c: string) => string, prefix = ''): string {
  if (!ar.trim()) return codeText(prefix + 'name_ar_required');
  if (!en.trim()) return codeText(prefix + 'name_en_required');
  if (!isArabicName(ar)) return codeText(prefix + 'name_ar_not_arabic');
  if (!isEnglishName(en)) return codeText(prefix + 'name_en_not_english');
  if (!nameOk(ar)) return codeText(prefix + 'name_ar_three_parts');
  if (!nameOk(en)) return codeText(prefix + 'name_en_three_parts');
  return '';
}

/** Add a new person, or edit one (existing). onSaved gets the person id. */
export function PersonForm({ existing, onClose, onSaved }:
  { existing?: Existing; onClose: () => void; onSaved: (personId: number, message: string) => void }) {
  const { t, codeText } = useI18n();
  const editing = Boolean(existing);
  const [isChild, setIsChild] = useState(existing?.is_dependent ?? false);
  const [guardian, setGuardian] = useState<PersonRow | null>(null);
  const [nameAr, setNameAr] = useState(existing?.name_ar ?? '');
  const [nameEn, setNameEn] = useState(existing?.name_en ?? '');
  const [mobile, setMobile] = useState(existing && !existing.is_dependent ? existing.contact_mobile ?? '' : '');
  const [email, setEmail] = useState(existing?.email ?? '');
  const [nationalId, setNationalId] = useState('');
  const [birth, setBirth] = useState(existing?.birth_date ?? '');
  const [gender, setGender] = useState(existing?.gender ?? '');
  const [address, setAddress] = useState(existing?.address ?? '');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');

  async function submit(e: FormEvent) {
    e.preventDefault();
    setError('');
    const child = editing ? existing!.is_dependent : isChild;
    const nameProblem = nameError(nameAr, nameEn, (c) => codeText(c));
    if (nameProblem) return setError(nameProblem);
    if (!editing && isChild && !guardian) return setError(codeText('guardian_required'));
    if (!child && !mobile.trim()) return setError(codeText('mobile_required'));
    if (!birth) return setError(codeText('birth_date_required'));
    if (birth > todayISO()) return setError(codeText('birth_date_invalid'));
    if (!gender) return setError(codeText('gender_required'));
    setBusy(true);
    const r = editing
      ? await callRule('person_update', {
          p_person_id: existing!.person_id, p_name_ar: nameAr, p_name_en: nameEn, p_mobile: existing!.is_dependent ? null : mobile || null,
          p_email: email || null, p_national_id: nationalId || null, p_birth_date: birth || null, p_gender: gender || null,
          p_address: address || null })
      : await callRule('person_create', {
          p_name_ar: nameAr, p_name_en: nameEn, p_mobile: isChild ? null : mobile, p_is_dependent: isChild,
          p_guardian_person_id: isChild ? guardian?.person_id : null, p_email: email || null, p_national_id: nationalId || null,
          p_birth_date: birth || null, p_gender: gender || null, p_address: address || null });
    setBusy(false);
    if (!r.ok) return setError(codeText(r.code, r.msg));
    const id = editing ? existing!.person_id : Number(r.person_id);
    const msg = editing ? t('personSaved') : r.is_new === false ? t('personExists', { code: String(r.person_code) }) : t('personCreated', { code: String(r.person_code) });
    onSaved(id, msg);
  }

  return (
    <Drawer title={editing ? t('editPerson') : t('addPerson')} subtitle={editing ? existing!.full_name : undefined} onClose={onClose}>
      <form onSubmit={submit} noValidate>
        {error && <Notice kind="error">{error}</Notice>}

        {!editing && (
          <div className="segmented" role="radiogroup" aria-label={t('personKind')}>
            <button type="button" role="radio" aria-checked={!isChild} className={!isChild ? 'is-on' : ''} onClick={() => setIsChild(false)}>{t('adult')}</button>
            <button type="button" role="radio" aria-checked={isChild} className={isChild ? 'is-on' : ''} onClick={() => setIsChild(true)}>{t('childBaby')}</button>
          </div>
        )}

        {!editing && isChild && (
          <div className="field">
            <span className="field__label">{t('guardian')}</span>
            {guardian ? (
              <div className="picked">
                <span><strong>{guardian.full_name}</strong> <span className="muted small">{guardian.person_code} · <bdi>{guardian.contact_mobile}</bdi></span></span>
                <button type="button" className="btn btn--ghost btn--small" onClick={() => setGuardian(null)}>{t('change')}</button>
              </div>
            ) : <PersonPicker adultsOnly onPick={setGuardian} />}
            <span className="field__hint">{t('guardianHint')}</span>
          </div>
        )}
        {editing && existing!.is_dependent && existing!.guardian_name && (
          <p className="muted small">{t('childOf', { name: existing!.guardian_name })}</p>
        )}

        <Field label={t('nameArabic') + ' *'} hint={nameAr.trim() && !nameOk(nameAr) ? t('nameThreeHint') : t('nameArabicRule')} value={nameAr}
               onChange={(e) => setNameAr(e.target.value)} autoFocus={!isChild} required dir="rtl" lang="ar"
               aria-invalid={Boolean(nameAr.trim()) && (!nameOk(nameAr) || !isArabicName(nameAr))} />
        <Field label={t('nameEnglish') + ' *'} hint={nameEn.trim() && !nameOk(nameEn) ? t('nameThreeHint') : t('nameEnglishRule')} value={nameEn}
               onChange={(e) => setNameEn(e.target.value)} required dir="ltr" lang="en"
               aria-invalid={Boolean(nameEn.trim()) && (!nameOk(nameEn) || !isEnglishName(nameEn))} />
        {!(editing ? existing!.is_dependent : isChild) && (
          <Field label={t('mobile') + ' *'} hint={t('mobileHint')} value={mobile} onChange={(e) => setMobile(e.target.value)}
                 inputMode="tel" dir="ltr" required={!editing} />
        )}
        <div className="grid2">
          <Field label={t('birthDate') + ' *'} type="date" value={birth} max={todayISO()} onChange={(e) => setBirth(e.target.value)} required />
          <SelectField label={t('gender') + ' *'} value={gender} required onChange={(e) => setGender(e.target.value)} placeholder="—"
                       options={[['M', t('male')], ['F', t('female')]]} />
        </div>
        <Field label={t('emailOptional')} type="email" value={email} onChange={(e) => setEmail(e.target.value)} dir="ltr" />
        <Field label={t('nationalIdOptional')} hint={editing ? t('nationalIdEditHint') : t('nationalIdHint')} value={nationalId}
               onChange={(e) => setNationalId(e.target.value)} inputMode="numeric" dir="ltr" autoComplete="off" />
        <TextAreaField label={t('addressOptional')} value={address ?? ''} onChange={(e) => setAddress(e.target.value)} rows={2} />

        <div className="row drawer__actions">
          <button className="btn btn--primary" disabled={busy}>{busy ? t('saving') : t('save')}</button>
          <button type="button" className="btn btn--ghost" onClick={onClose}>{t('cancel')}</button>
        </div>
      </form>
    </Drawer>
  );
}

import { useState } from 'react';
import { callRule } from '../../lib/supabase';
import { Drawer, Field, Notice, SelectField } from '../../components/ui';
import { useL } from './common';

/**
 * A new beneficiary (مستفيد جديد).
 * The centre's own rule (api.cns_beneficiary_create) decides: the name is required, the phone is optional,
 * and nothing else is filled in for the user. Used by the centre's screen and by the Support Service
 * accounts that were given the "add beneficiaries" permission.
 */
export function BeneficiaryForm({ onClose, onSaved }: { onClose: () => void; onSaved: () => void }) {
  const { L } = useL();
  const [name, setName] = useState('');
  const [phone, setPhone] = useState('');
  const [age, setAge] = useState('');
  const [married, setMarried] = useState('');
  const [guardian, setGuardian] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');

  async function save() {
    setError('');
    if (!name.trim()) { setError(L('الاسم مطلوب.', 'The name is required.')); return; }
    setBusy(true);
    const r = await callRule('cns_beneficiary_create', {
      p_full_name: name.trim(),
      p_phone: phone.trim() || null,
      p_age: age.trim() === '' ? null : Number(age),
      p_is_married: married === '' ? null : married === 'yes',
      p_guardian: guardian.trim() || null,
    });
    setBusy(false);
    if (!r.ok) { setError(r.msg ?? L('لم يتم الحفظ.', 'Not saved.')); return; }
    onSaved();
  }

  return (
    <Drawer title={L('مستفيد جديد', 'New beneficiary')}
            subtitle={L('اكتب البيانات المعروفة فقط. الباقي يتكمّل من ملف المستفيد.', 'Type only what is known. The rest is completed in the beneficiary file.')}
            onClose={onClose}>
      {error && <Notice kind="error">{error}</Notice>}
      <Field label={L('الاسم', 'Name')} value={name} onChange={(e) => setName(e.target.value)} autoFocus required />
      <Field label={L('الموبايل', 'Mobile')} value={phone} onChange={(e) => setPhone(e.target.value)} inputMode="tel" dir="ltr"
             hint={L('اختياري. بأي صيغة.', 'Optional. Any format.')} />
      <Field label={L('السن', 'Age')} value={age} onChange={(e) => setAge(e.target.value.replace(/[^\d]/g, ''))} inputMode="numeric" />
      <SelectField label={L('متزوج؟', 'Married?')} value={married} onChange={(e) => setMarried(e.target.value)}
                   placeholder={L('غير محدد', 'Not stated')}
                   options={[['yes', L('متزوج', 'Married')], ['no', L('غير متزوج', 'Not married')]] as [string, string][]} />
      <Field label={L('ولي الأمر', 'Guardian')} value={guardian} onChange={(e) => setGuardian(e.target.value)}
             hint={L('لو المستفيد قاصر.', 'For a minor.')} />
      <div className="row row--end">
        <button className="btn btn--ghost" type="button" onClick={onClose}>{L('إلغاء', 'Cancel')}</button>
        <button className="btn btn--primary" type="button" onClick={save} disabled={busy}>
          {busy ? L('جارٍ الحفظ…', 'Saving…') : L('حفظ', 'Save')}
        </button>
      </div>
    </Drawer>
  );
}

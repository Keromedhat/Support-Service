import { useState } from 'react';
import { callRule, supabase } from '../../lib/supabase';
import { Drawer, Field, Notice, SearchSelect, SelectField } from '../../components/ui';
import { useLoad } from '../../lib/data';
import { useL, type Msg } from './common';

type Cns = { therapist_id: string; full_name: string; person_code: string | null; accepts_individual: boolean; accepts_couple: boolean };

/**
 * A new beneficiary (مستفيد جديد).
 * The centre's own rule (api.cns_beneficiary_create) decides: the name is required, the phone is optional,
 * and nothing else is filled in for the user. Used by the centre's screen and by the Support Service
 * accounts that were given the "add beneficiaries" permission.
 *
 * A counsellor may be picked here. Saving then puts the new person on that counsellor's waiting list
 * straight away (bottom of the queue, today's date) through api.cns_waiting_add - the same list the
 * waiting screen shows. It is optional: with no counsellor picked, nothing is added and the person can
 * be put on a list later from the waiting screen. Editing an existing beneficiary never touches the
 * waiting list - moving someone between counsellors is his explicit action, not a side effect of a save.
 */
export function BeneficiaryForm({ onClose, onSaved }: { onClose: () => void; onSaved: (m?: Msg) => void }) {
  const { L } = useL();
  const [name, setName] = useState('');
  const [phone, setPhone] = useState('');
  const [age, setAge] = useState('');
  const [married, setMarried] = useState('');
  const [guardian, setGuardian] = useState('');
  const [counsellor, setCounsellor] = useState('');
  const [type, setType] = useState<'individual' | 'couple'>('individual');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');

  // the counsellors he can pick: active, and only those who take the session type he chose
  const { data: counsellors } = useLoad(async () => {
    const r = await supabase.from('cns_therapists')
      .select('therapist_id,full_name,person_code,accepts_individual,accepts_couple')
      .eq('is_active', true).order('full_name').limit(500);
    return ((r.data as Cns[]) ?? []);
  }, []);

  const choices = (counsellors ?? []).filter((c) => (type === 'couple' ? c.accepts_couple : c.accepts_individual));
  const picked = choices.find((c) => c.therapist_id === counsellor) ?? null;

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
    if (!r.ok) { setBusy(false); setError(r.msg ?? L('لم يتم الحفظ.', 'Not saved.')); return; }

    // the person is saved; a counsellor picked means a place at the bottom of that counsellor's queue
    if (counsellor) {
      const id = String(r.beneficiary_id ?? '');
      const w = await callRule('cns_waiting_add', {
        p_beneficiary_id: id, p_therapist_id: counsellor, p_session_type: type,
      });
      setBusy(false);
      if (!w.ok) {
        // the save stands; close the form and refresh the list so retrying cannot create a duplicate
        onSaved({ kind: 'error', text: L(`اتضاف المستفيد، بس ماقدرش يدخل قايمة الانتظار: ${w.msg ?? ''}. ضيفه من شاشة قائمة الانتظار.`,
                                             `The beneficiary was added, but the waiting list refused: ${w.msg ?? ''}. Add them from the waiting screen.`) });
        return;
      }
      onSaved({ kind: 'success', text: L(`اتضاف المستفيد ودخل قايمة انتظار ${picked?.full_name ?? ''}.`,
                                         `Beneficiary added and put on ${picked?.full_name ?? ''}'s waiting list.`) });
      return;
    }
    setBusy(false);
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

      <h3 className="h3" style={{ marginTop: 14 }}>{L('قائمة الانتظار', 'Waiting list')}</h3>
      <p className="muted small" style={{ marginTop: -6 }}>
        {L('لو عايز المستفيد يستنى عند مشير، اختاره هنا. من غير اختيار، مش هيدخل أي قايمة.',
           'Pick a counsellor if this person should wait for one. With none picked, no list is touched.')}</p>
      <div className="grid2" style={{ alignItems: 'start' }}>
      <SelectField label={L('نوع الجلسة', 'Session type')} value={type} onChange={(e) => {
        const t = e.target.value as 'individual' | 'couple';
        setType(t);
        // a counsellor who does not take this type cannot stay picked
        if (counsellor) {
          const c = (counsellors ?? []).find((x) => x.therapist_id === counsellor);
          if (c && (t === 'couple' ? !c.accepts_couple : !c.accepts_individual)) setCounsellor('');
        }
      }} options={[['individual', L('فردية', 'Individual')], ['couple', L('زوجية', 'Couple')]]} />
      <SearchSelect label={L('المشير', 'Counsellor')} value={counsellor} onChange={setCounsellor}
                    placeholder={L('من غير قايمة انتظار', 'No waiting list')}
                    hint={L('اختياري.', 'Optional.')}
                    options={choices.map((c) => ({
                      value: c.therapist_id, label: c.full_name, sub: c.person_code ?? undefined,
                    }))} />
      </div>
      {picked && (
        <Notice kind="info">
          {L(`هيدخل آخر قايمة ${picked.full_name} بتاريخ النهارده.`,
             `Added to the bottom of ${picked.full_name}'s list, dated today.`)}
        </Notice>
      )}

      <div className="row row--end">
        <button className="btn btn--ghost" type="button" onClick={onClose}>{L('إلغاء', 'Cancel')}</button>
        <button className="btn btn--primary" type="button" onClick={save} disabled={busy}>
          {busy ? L('جارٍ الحفظ…', 'Saving…') : L('حفظ', 'Save')}
        </button>
      </div>
    </Drawer>
  );
}

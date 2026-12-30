import { useState } from 'react';
import { callRule } from '../../lib/supabase';
import { useFormat } from '../../lib/data';
import { useI18n } from '../../lib/i18n';
import { Drawer, Field, Notice } from '../../components/ui';

/* What is attached to a person, as the database counts it (core.person_dependents).
   The screen may already know part of it (the person's file loads the enrolments and the receipts),
   so it can pass it in and the warning shows before anything is asked. */
export type PersonAttached = {
  enrollments?: number; active?: number; receipts?: number; paid?: number; attendance?: number;
  applications?: number; counselling?: number; staff?: number; instructor?: number;
  children?: number; categories?: number; attachments?: number;
};

/** true when one of these records is why the person cannot be deleted */
export function hasRecords(a?: PersonAttached | null) {
  if (!a) return false;
  return (a.enrollments ?? 0) > 0 || (a.receipts ?? 0) > 0 || (a.counselling ?? 0) > 0
      || (a.staff ?? 0) > 0 || (a.instructor ?? 0) > 0 || (a.children ?? 0) > 0 || (a.categories ?? 0) > 0;
}

/* Delete a person for good - or, when the person has course or money records, say so and offer
   to deactivate instead. The rule in the database checks everything again: the screen never decides.
   The person's name has to be typed, the same way the other deletes in the system ask for it. */
export function PersonDelete({ personId, personName, attached, onClose, onDeleted, onChanged }:
  { personId: number; personName: string;
    attached?: PersonAttached;                 // what the screen already knows
    onClose: () => void;
    onDeleted: (message: string) => void;      // the row is gone
    onChanged?: (message: string) => void }) { // deactivated instead
  const { t, codeText } = useI18n();
  const f = useFormat();
  const [typed, setTyped] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [refused, setRefused] = useState<PersonAttached | null>(null);

  const shown = refused ?? attached ?? null;
  const blocked = hasRecords(shown);
  const matches = typed.trim() !== '' && typed.trim() === personName.trim();

  async function remove() {
    if (!matches) { setError(t('deleteNameMismatch')); return; }
    setBusy(true); setError('');
    const r = await callRule('person_delete', { p_person_id: personId });
    setBusy(false);
    if (r.ok) { onDeleted(t('personDeleted', { name: personName })); return; }
    if (r.code === 'HAS_HISTORY') { setRefused((r.dependents ?? {}) as PersonAttached); return; }
    setError(codeText(r.code, r.msg));
  }

  async function deactivate() {
    setBusy(true); setError('');
    const r = await callRule('person_update', { p_person_id: personId, p_is_active: false });
    setBusy(false);
    if (!r.ok) { setError(codeText(r.code, r.msg)); return; }
    onChanged?.(t('personDeactivated', { name: personName }));
  }

  return (
    <Drawer title={t('deletePersonTitle', { name: personName })} subtitle={t('deletePersonSubtitle')} onClose={onClose}>
      {error && <Notice kind="error">{error}</Notice>}

      {blocked ? (
        <>
          <Notice kind="error">{t('deletePersonRecords')}</Notice>
          <ul className="plain small">
            {(shown?.enrollments ?? 0) > 0 && <li>{t('deleteHasEnrollments', { n: shown!.enrollments! })}</li>}
            {(shown?.receipts ?? 0) > 0 && <li>{t('deleteHasReceipts', { n: shown!.receipts!, paid: f.money(shown!.paid ?? 0) })}</li>}
            {(shown?.counselling ?? 0) > 0 && <li>{t('deleteHasCounselling')}</li>}
            {(shown?.staff ?? 0) > 0 && <li>{t('deleteHasStaff')}</li>}
            {(shown?.instructor ?? 0) > 0 && <li>{t('deleteHasInstructor')}</li>}
            {(shown?.children ?? 0) > 0 && <li>{t('deleteHasChildren', { n: shown!.children! })}</li>}
          </ul>
          <p className="muted small">{t('deactivatePersonHint')}</p>
          <div className="row drawer__actions">
            <button type="button" className="btn btn--primary" disabled={busy} onClick={deactivate}>
              {busy ? t('saving') : t('deactivatePerson')}
            </button>
            <button type="button" className="btn btn--ghost" onClick={onClose}>{t('cancel')}</button>
          </div>
        </>
      ) : (
        <>
          <p className="muted small">{t('deletePersonNothing')}</p>
          <Field label={t('deleteTypeName')} value={typed} onChange={(e) => { setTyped(e.target.value); setError(''); }}
                 placeholder={personName} autoFocus required />
          <div className="row drawer__actions">
            <button type="button" className="btn btn--danger" disabled={busy || !matches} onClick={remove}>
              {busy ? t('saving') : t('deleteForGood')}
            </button>
            <button type="button" className="btn btn--ghost" onClick={onClose}>{t('cancel')}</button>
          </div>
        </>
      )}
    </Drawer>
  );
}

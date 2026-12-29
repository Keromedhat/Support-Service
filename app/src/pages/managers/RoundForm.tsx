import { useState, type FormEvent } from 'react';
import { callRule, type RuleResult } from '../../lib/supabase';
import { itemName, useData } from '../../lib/data';
import { useI18n } from '../../lib/i18n';
import { useAuth } from '../../lib/auth';
import { Drawer, Field, Notice, SelectField, TextAreaField } from '../../components/ui';
import { useFilterLists } from '../service/Rounds';
import { PersonPicker, type RoundRow } from '../service/common';

type PickedLeader = { person_id: number; full_name: string; person_code: string };

/** The round fields, as typed in the form (text). newLeader = a person who is not an instructor yet. */
export type RoundValues = {
  number: string; price: string; start: string; end: string; leader: string; capacity: string; sessions: string; minutes: string;
  formText: string; status: string; notes: string; hidden: boolean; newLeader: PickedLeader | null;
};

export function emptyRound(formText = '', number = 1): RoundValues {
  return { number: String(number), price: '', start: '', end: '', leader: '', capacity: '', sessions: '', minutes: '', formText,
           status: '2', notes: '', hidden: false, newLeader: null };
}

function fromRow(r: RoundRow): RoundValues {
  const s = (v: number | string | null) => (v == null ? '' : String(v));
  return {
    number: String(r.round_number), price: s(r.price), start: r.start_date ?? '', end: r.end_date ?? '', leader: s(r.leader_person_id),
    capacity: s(r.max_capacity), sessions: s(r.sessions_count), minutes: s(r.session_duration_minutes), formText: r.form_choice_label ?? '',
    status: String(r.round_status_id), notes: r.notes ?? '', hidden: !r.is_active, newLeader: null,
  };
}

const whole = (v: string) => v === '' || (/^\d+$/.test(v) && Number(v) > 0);
const num = (v: string) => (v === '' ? null : Number(v));

/** A leader chosen from all people gets the Instructor role first. Returns an error result, or null when fine. */
export async function ensureLeader(v: RoundValues): Promise<RuleResult | null> {
  if (!v.newLeader || String(v.newLeader.person_id) !== v.leader) return null;
  const r = await callRule('person_assign_role', { p_person_id: v.newLeader.person_id, p_role_name: 'Instructor' });
  return r.ok ? null : r;
}

/** Checks the screen can do before asking the database (the database checks again). Returns the error text or ''. */
export function checkRound(v: RoundValues, t: ReturnType<typeof useI18n>['t']): string {
  if (!/^\d+$/.test(v.number) || Number(v.number) < 1) return t('errRoundNumber');
  if (v.price.trim() === '' || isNaN(Number(v.price)) || Number(v.price) < 0) return t('errPriceRequired');
  if (v.start && v.end && v.end < v.start) return t('errDates');
  if (!whole(v.capacity) || !whole(v.sessions) || !whole(v.minutes)) return t('errWholeNumber');
  return '';
}

/** The values for create_round / create_course_with_first_round. */
export function roundArgs(v: RoundValues) {
  return {
    p_price: Number(v.price), p_leader_person_id: num(v.leader), p_start_date: v.start || null, p_end_date: v.end || null,
    p_max_capacity: num(v.capacity), p_sessions_count: num(v.sessions), p_session_duration_minutes: num(v.minutes),
    p_form_choice_label: v.formText.trim() || null, p_round_status_id: Number(v.status),
  };
}

/** Database answers whose general text belongs to another screen. */
export function roundError(r: RuleResult, t: ReturnType<typeof useI18n>['t'], codeText: ReturnType<typeof useI18n>['codeText']) {
  if (r.code === 'price_invalid') return t('errPriceRequired');
  if (r.code === 'status_invalid') return r.msg ?? codeText('error');
  return codeText(r.code, r.msg);
}

/**
 * The round part of a form. isNew = only Planned / Open / Running can be chosen.
 * lastNumber = the highest round number of the course (shown, so the manager decides the new number); undefined = no number field.
 */
export function RoundFields({ v, set, isNew, editing, lastNumber }:
  { v: RoundValues; set: (v: RoundValues) => void; isNew: boolean; editing?: RoundRow; lastNumber?: number }) {
  const { t, lang } = useI18n();
  const { list } = useData();
  // the price of an existing round: managers only (a receptionist with the courses permission sees it, cannot change it)
  const { me } = useAuth();
  const priceLocked = Boolean(editing) && !me?.is_manager;
  const { data: lists } = useFilterLists();
  const [picking, setPicking] = useState(false);
  const ch = (k: keyof RoundValues) => (e: { target: { value: string } }) => set({ ...v, [k]: e.target.value });
  const statuses = list('round_statuses', false).filter((s) => !isNew || [1, 2, 3].includes(s.id));
  const leaders = (lists?.leaders ?? []).filter((l) => l.is_active || String(l.person_id) === v.leader);
  const hasLeader = Boolean(editing?.leader_person_id);
  const leaderOptions: [number | string, string][] = leaders.map((l): [number, string] => [l.person_id, `${l.full_name} (${l.person_code})`]);
  if (v.newLeader && !leaders.some((l) => l.person_id === v.newLeader!.person_id)) {
    leaderOptions.push([v.newLeader.person_id, `${v.newLeader.full_name} (${v.newLeader.person_code})`]);
  }
  leaderOptions.push(['__pick', t('chooseOtherLeader')]);

  return (
    <>
      {lastNumber !== undefined && (
        <div className="grid2">
          <Field label={t('roundNumber') + ' *'} value={v.number} onChange={ch('number')} inputMode="numeric" dir="ltr" required
                 hint={lastNumber > 0 ? t('lastRoundN', { n: lastNumber }) : t('lastRoundNone')}
                 aria-invalid={!/^\d+$/.test(v.number) || Number(v.number) < 1} />
        </div>
      )}
      <div className="grid2">
        <Field label={t('price') + ' *'} hint={priceLocked ? t('permPriceManagers') : editing ? t('priceHint') : undefined} value={v.price} onChange={ch('price')} readOnly={priceLocked}
               inputMode="decimal" dir="ltr" required aria-invalid={v.price !== '' && (isNaN(Number(v.price)) || Number(v.price) < 0)} />
        <SelectField label={t('roundStatus') + ' *'} value={v.status} onChange={ch('status')}
                     options={statuses.map((s): [number, string] => [s.id, itemName(s, lang)])} />
      </div>
      <div className="grid2">
        <Field label={t('startDate')} type="date" value={v.start} onChange={ch('start')} />
        <Field label={t('endDate')} type="date" value={v.end} min={v.start || undefined} onChange={ch('end')}
               aria-invalid={Boolean(v.start && v.end && v.end < v.start)} />
      </div>
      <SelectField label={t('leaderOptional')} value={picking ? '__pick' : v.leader}
                   hint={v.newLeader && String(v.newLeader.person_id) === v.leader ? t('newLeaderNote', { name: v.newLeader.full_name }) : t('leaderHint')}
                   onChange={(e) => { if (e.target.value === '__pick') setPicking(true); else { setPicking(false); set({ ...v, leader: e.target.value }); } }}
                   placeholder={hasLeader ? undefined : t('noLeader')} options={leaderOptions} />
      {picking && (
        <div className="subform">
          <PersonPicker adultsOnly onPick={(p) => {
            const isInstructor = leaders.some((l) => l.person_id === p.person_id);
            set({ ...v, leader: String(p.person_id), newLeader: isInstructor ? v.newLeader : { person_id: p.person_id, full_name: p.full_name, person_code: p.person_code } });
            setPicking(false);
          }} />
          <button type="button" className="btn btn--ghost btn--small mt" onClick={() => setPicking(false)}>{t('cancel')}</button>
        </div>
      )}
      <div className="grid3">
        <Field label={t('maxCapacity')} hint={t('maxCapacityHint')} value={v.capacity} onChange={ch('capacity')} inputMode="numeric" dir="ltr" />
        <Field label={t('sessionsCount')} value={v.sessions} onChange={ch('sessions')} inputMode="numeric" dir="ltr" />
        <Field label={t('sessionMinutes')} value={v.minutes} onChange={ch('minutes')} inputMode="numeric" dir="ltr" />
      </div>
      <Field label={t('formText')} hint={t('formTextHint')} value={v.formText} onChange={ch('formText')} />
      <TextAreaField label={t('notesOptional')} value={v.notes} onChange={ch('notes')} rows={2} />
      {editing && (
        <label className="check"><input type="checkbox" checked={v.hidden} onChange={(e) => set({ ...v, hidden: e.target.checked })} /> {t('hideRound')}</label>
      )}
    </>
  );
}

/** New round of a course (contentId + nextNumber), or edit a round (existing). */
export function RoundForm({ contentId, courseName, lastNumber = 0, existing, onClose, onSaved }:
  { contentId?: number; courseName: string; lastNumber?: number; existing?: RoundRow; onClose: () => void; onSaved: (msg: string, roundId: number) => void }) {
  const { t, codeText } = useI18n();
  const [v, setV] = useState<RoundValues>(existing ? fromRow(existing) : emptyRound(courseName, lastNumber + 1));
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  // a new price for a round that already has people: new enrollments only, or everybody?
  const [applyToEnrolled, setApplyToEnrolled] = useState(false);
  const [priceReason, setPriceReason] = useState('');
  const enrolledNow = existing ? existing.applied_count + existing.confirmed_count + existing.attending_count : 0;
  const priceChanged = Boolean(existing) && v.price.trim() !== '' && Number(v.price) !== Number(existing!.price);

  async function submit(e: FormEvent) {
    e.preventDefault();
    const bad = checkRound(v, t);
    if (bad) return setError(bad);
    if (priceChanged && applyToEnrolled && !priceReason.trim()) return setError(t('priceReasonRequired'));
    setError(''); setBusy(true);
    const leaderError = await ensureLeader(v);
    if (leaderError) { setBusy(false); return setError(codeText(leaderError.code, leaderError.msg)); }
    let r: RuleResult;
    if (existing) {
      const a = roundArgs(v);
      // the price first (all or nothing, also for the enrolled people), then the other fields
      if (priceChanged) {
        const pr = await callRule('round_change_price', { p_round_id: existing.round_id, p_new_price: a.p_price,
                                                          p_apply_to_enrolled: applyToEnrolled && enrolledNow > 0, p_reason: priceReason.trim() || null });
        if (!pr.ok) { setBusy(false); return setError(pr.code === 'below_paid' ? t('errRoundBelowPaid', { name: String(pr.person ?? ''), n: String(pr.paid ?? '') }) : codeText(pr.code, pr.msg)); }
      }
      r = await callRule('round_update', {
        p_round_id: existing.round_id, p_price: null, p_round_status_id: a.p_round_status_id, p_leader_person_id: a.p_leader_person_id,
        p_start_date: a.p_start_date, p_end_date: a.p_end_date, p_max_capacity: a.p_max_capacity, p_sessions_count: a.p_sessions_count,
        p_session_duration_minutes: a.p_session_duration_minutes, p_form_choice_label: a.p_form_choice_label,
        p_clear_form_choice: !a.p_form_choice_label && Boolean(existing.form_choice_label),
        p_is_active: !v.hidden, p_notes: v.notes.trim(),
      });
    } else {
      r = await callRule('round_create', { p_content_id: contentId, ...roundArgs(v), p_round_number: Number(v.number), p_notes: v.notes.trim() || null });
    }
    setBusy(false);
    if (!r.ok) return setError(roundError(r, t, codeText));
    onSaved(existing ? t('saved') : t('roundCreated', { n: String(r.round_number) }), existing ? existing.round_id : Number(r.round_id));
  }

  return (
    <Drawer title={existing ? t('editRound') : t('newRound')} wide
            subtitle={existing ? `${courseName} · ${t('roundN', { n: existing.round_number })}` : `${courseName} · ${lastNumber > 0 ? t('lastRoundN', { n: lastNumber }) : t('lastRoundNone')}`}
            onClose={onClose}>
      <form onSubmit={submit} noValidate>
        {error && <Notice kind="error">{error}</Notice>}
        <RoundFields v={v} set={setV} isNew={!existing} editing={existing} lastNumber={existing ? undefined : lastNumber} />
        {priceChanged && enrolledNow > 0 && (
          <div className="subform">
            <h3 className="h3">{t('priceForEnrolled', { n: enrolledNow })}</h3>
            <div className="choice-list">
              <label className="check"><input type="radio" name="applyPrice" checked={!applyToEnrolled} onChange={() => setApplyToEnrolled(false)} /> {t('priceNewOnly')}</label>
              <label className="check"><input type="radio" name="applyPrice" checked={applyToEnrolled} onChange={() => setApplyToEnrolled(true)} /> {t('priceAlsoEnrolled', { n: enrolledNow })}</label>
            </div>
            {applyToEnrolled && (
              <>
                <p className="muted small">{t('priceAlsoEnrolledHint')}</p>
                <TextAreaField label={t('reason') + ' *'} value={priceReason} onChange={(e) => setPriceReason(e.target.value)} rows={2} />
              </>
            )}
          </div>
        )}
        <div className="row drawer__actions">
          <button className="btn btn--primary" disabled={busy}>{busy ? t('saving') : t('save')}</button>
          <button type="button" className="btn btn--ghost" onClick={onClose}>{t('cancel')}</button>
        </div>
      </form>
    </Drawer>
  );
}

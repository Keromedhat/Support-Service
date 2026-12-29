import { useState } from 'react';
import { callRule, supabase } from '../../lib/supabase';
import { rows, useFormat, useLoad } from '../../lib/data';
import { useI18n } from '../../lib/i18n';
import { Chip, Drawer, Notice, SearchBox, Spinner, TextAreaField } from '../../components/ui';
import { PersonForm } from './PersonForm';
import { closeEndedRounds, joinBlock, PersonPicker, RoundStatus, roundTitle, type PersonRow, type RoundRow } from './common';

/**
 * Enroll someone.
 *  - from a person's page: `person` is given, choose the round
 *  - from a round's page:  `round` is given, choose (or add) the person
 * Not allowed (greyed out, with the reason): a round the person is already in, a full round.
 * onDone gets the enrollment id.
 */
export function EnrollDrawer({ person, round, onClose, onDone }:
  { person?: { person_id: number; full_name: string }; round?: RoundRow; onClose: () => void; onDone: (enrollmentId: number) => void }) {
  const { t, codeText } = useI18n();
  const f = useFormat();
  const [pickedPerson, setPickedPerson] = useState<{ person_id: number; full_name: string } | null>(person ?? null);
  const [pickedRound, setPickedRound] = useState<RoundRow | null>(round ?? null);
  const [addingPerson, setAddingPerson] = useState(false);
  const [roundQ, setRoundQ] = useState('');
  const [notes, setNotes] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');

  // rounds to choose from (only when starting from a person)
  const rounds = useLoad(async () => {
    if (round) return [] as RoundRow[];
    await closeEndedRounds();
    const list = rows<RoundRow[]>(await supabase.from('round_summary').select('*').eq('is_active', true)
      .in('round_status_id', [2, 3]).order('start_date', { ascending: true, nullsFirst: false }));
    return list.filter((r) => !joinBlock(r, t, f.date));    // only Open / Running rounds that have not ended
  }, [round?.round_id]);

  // who is already in which round (cancelled enrollments do not count)
  const taken = useLoad(async () => {
    let q = supabase.from('enrollment_balances').select('person_id, round_id, enrollment_id').neq('status_id', 5);
    if (round) q = q.eq('round_id', round.round_id);
    else if (person) q = q.eq('person_id', person.person_id);
    else return [] as { person_id: number; round_id: number; enrollment_id: number }[];
    return rows<{ person_id: number; round_id: number; enrollment_id: number }[]>(await q);
  }, [round?.round_id, person?.person_id]);

  const takenList = taken.data ?? [];
  const peopleInRound = round ? takenList.map((x) => x.person_id) : [];
  const roundsOfPerson = person ? takenList.map((x) => x.round_id) : [];
  const isFull = (r: RoundRow) => r.seats_left != null && r.seats_left <= 0;

  // the chosen pair is not allowed?
  const already = pickedPerson && pickedRound
    ? takenList.find((x) => x.person_id === pickedPerson.person_id && x.round_id === pickedRound.round_id) : undefined;
  const blocked = pickedRound ? joinBlock(pickedRound, t, f.date) : null;
  const full = pickedRound ? isFull(pickedRound) || Boolean(blocked) : false;

  const roundList = (rounds.data ?? []).filter((r) =>
    !roundQ.trim() || `${r.content_name} ${r.content_code} ${r.form_choice_label ?? ''}`.toLowerCase().includes(roundQ.trim().toLowerCase()));

  async function save() {
    if (!pickedPerson || !pickedRound || already || full) return;
    setBusy(true); setError('');
    const r = await callRule('enrollment_create', { p_person_id: pickedPerson.person_id, p_round_id: pickedRound.round_id, p_notes: notes || null });
    setBusy(false);
    if (r.ok) return onDone(Number(r.enrollment_id));
    setError(codeText(r.code, r.msg));
  }

  if (addingPerson) {
    return <PersonForm onClose={() => setAddingPerson(false)}
                       onSaved={async (id) => {
                         const p = await supabase.from('person_directory').select('person_id, full_name').eq('person_id', id).maybeSingle();
                         setPickedPerson((p.data as PersonRow | null) ?? { person_id: id, full_name: '' });
                         setAddingPerson(false);
                       }} />;
  }

  return (
    <Drawer title={t('enrollTitle')} onClose={onClose} wide={!pickedRound}>
      {error && <Notice kind="error">{error}</Notice>}
      {blocked ? <Notice kind="error">{blocked}</Notice> : round && isFull(round) && <Notice kind="error">{t('roundIsFull')}</Notice>}

      {/* 1. the person */}
      <div className="step">
        <div className="step__label">{t('person')}</div>
        {pickedPerson ? (
          <div className="picked">
            <strong>{pickedPerson.full_name}</strong>
            {!person && <button type="button" className="btn btn--ghost btn--small" onClick={() => setPickedPerson(null)}>{t('change')}</button>}
          </div>
        ) : (
          <>
            <PersonPicker onPick={setPickedPerson} disabledIds={peopleInRound} disabledHint={t('alreadyInRound')} />
            <button type="button" className="btn btn--ghost btn--small mt" onClick={() => setAddingPerson(true)}>+ {t('addNewPerson')}</button>
          </>
        )}
      </div>

      {/* 2. the round */}
      <div className="step">
        <div className="step__label">{t('round')}</div>
        {pickedRound ? (
          <div className="picked">
            <span><strong>{roundTitle(pickedRound, t)}</strong>
              <span className="muted small"> · {f.money(pickedRound.price)} · {f.date(pickedRound.start_date)}</span></span>
            {!round && <button type="button" className="btn btn--ghost btn--small" onClick={() => setPickedRound(null)}>{t('change')}</button>}
          </div>
        ) : (
          <>
            <SearchBox value={roundQ} onChange={setRoundQ} placeholder={t('searchRounds')} />
            {rounds.loading || taken.loading ? <Spinner /> : roundList.length === 0 ? <p className="muted small">{t('noOpenRounds')}</p> : (
              <div className="choice-list">
                {roundList.map((r) => {
                  const inIt = roundsOfPerson.includes(r.round_id);
                  const off = inIt || isFull(r);
                  return (
                    <button type="button" key={r.round_id} className="choice" disabled={off} onClick={() => setPickedRound(r)}
                            title={inIt ? t('alreadyEnrolledHint') : isFull(r) ? t('roundIsFull') : undefined}>
                      <span className="choice__main">
                        <strong>{roundTitle(r, t)}</strong>
                        <span className="muted small">{r.content_type} · {f.date(r.start_date)} · {f.money(r.price)}</span>
                      </span>
                      <span className="choice__side">
                        {inIt ? <Chip tone="blue">{t('alreadyEnrolled')}</Chip>
                          : isFull(r) ? <Chip tone="red">{t('full')}</Chip>
                          : <RoundStatus id={r.round_status_id} name={r.round_status} />}
                        <span className="small muted">{r.seats_left == null ? t('noSeatLimit') : t('seatsLeft', { n: r.seats_left })}</span>
                      </span>
                    </button>
                  );
                })}
              </div>
            )}
          </>
        )}
      </div>

      {pickedPerson && pickedRound && (
        <>
          {already && <Notice kind="info">{t('alreadyEnrolledHint')}</Notice>}
          {!already && !full && (
            <>
              <TextAreaField label={t('notesOptional')} value={notes} onChange={(e) => setNotes(e.target.value)} rows={2} />
              <p className="muted small">{t('enrollHint', { price: f.money(pickedRound.price) })}</p>
            </>
          )}
          <div className="row drawer__actions">
            <button className="btn btn--primary" onClick={save} disabled={busy || Boolean(already) || full}
                    title={already ? t('alreadyEnrolledHint') : full ? t('roundIsFull') : undefined}>
              {busy ? t('saving') : t('enroll')}
            </button>
            {already && <button type="button" className="btn btn--ghost" onClick={() => onDone(already.enrollment_id)}>{t('openEnrollment')}</button>}
            <button type="button" className="btn btn--ghost" onClick={onClose}>{t('cancel')}</button>
          </div>
        </>
      )}
    </Drawer>
  );
}

import { useState, type FormEvent } from 'react';
import { callRule } from '../../lib/supabase';
import { itemName, useData } from '../../lib/data';
import { useI18n } from '../../lib/i18n';
import { Drawer, Field, Notice, SelectField, TextAreaField } from '../../components/ui';
import { RoundFields, checkRound, emptyRound, ensureLeader, roundArgs, roundError, type RoundValues } from './RoundForm';

export type ContentRow = {
  content_id: number; content_code: string; content_name: string; content_type_id: number; content_type: string;
  segment_id: number; segment_name: string; description: string | null; is_active: boolean; created_at: string;
  rounds_count: number; current_rounds: number; last_round_number: number; last_start_date: string | null;
};

/** New course (with its first round, saved together), or edit a course (existing). */
export function CourseForm({ existing, onClose, onSaved }:
  { existing?: ContentRow; onClose: () => void; onSaved: (msg: string, contentId: number) => void }) {
  const { t, lang, codeText } = useI18n();
  const { list } = useData();
  const [name, setName] = useState(existing?.content_name ?? '');
  const [type, setType] = useState(existing ? String(existing.content_type_id) : '1');
  const [segment, setSegment] = useState(existing ? String(existing.segment_id) : '');
  const [description, setDescription] = useState(existing?.description ?? '');
  const [hidden, setHidden] = useState(existing ? !existing.is_active : false);
  const [round, setRound] = useState<RoundValues>(emptyRound());
  const [formTextTouched, setFormTextTouched] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');

  // the form text follows the course name until the manager changes it
  function setRoundValues(v: RoundValues) {
    if (v.formText !== round.formText) setFormTextTouched(true);
    setRound(v);
  }
  function changeName(n: string) {
    setName(n);
    if (!existing && !formTextTouched) setRound({ ...round, formText: n });
  }

  async function submit(e: FormEvent) {
    e.preventDefault();
    if (!name.trim()) return setError(codeText('name_required'));
    if (!type || !segment) return setError(t('errChooseTypeSeg'));
    if (!existing) {
      const bad = checkRound(round, t);
      if (bad) return setError(bad);
    }
    setError(''); setBusy(true);
    if (!existing) {
      const leaderError = await ensureLeader(round);
      if (leaderError) { setBusy(false); return setError(codeText(leaderError.code, leaderError.msg)); }
    }
    const r = existing
      ? await callRule('content_update', {
          p_content_id: existing.content_id, p_content_name: name.trim(), p_segment_id: Number(segment),
          p_description: description.trim(), p_is_active: !hidden })
      : await callRule('course_create_with_first_round', {
          p_content_name: name.trim(), p_content_type_id: Number(type), p_segment_id: Number(segment),
          p_description: description.trim() || null, ...roundArgs(round) });
    setBusy(false);
    if (!r.ok) return setError(roundError(r, t, codeText));
    onSaved(existing ? t('saved') : t('courseCreated', { code: String(r.content_code) }), existing ? existing.content_id : Number(r.content_id));
  }

  return (
    <Drawer title={existing ? t('editCourse') : t('newCourse')} subtitle={existing ? existing.content_code : t('newCourseHint')} wide onClose={onClose}>
      <form onSubmit={submit} noValidate>
        {error && <Notice kind="error">{error}</Notice>}
        <Field label={t('courseName') + ' *'} value={name} onChange={(e) => changeName(e.target.value)} autoFocus required />
        <div className="grid2">
          <SelectField label={t('contentType') + ' *'} value={type} onChange={(e) => setType(e.target.value)} disabled={Boolean(existing)}
                       options={list('content_types', !existing).map((x): [number, string] => [x.id, itemName(x, lang)])} />
          <SelectField label={t('segment') + ' *'} value={segment} onChange={(e) => setSegment(e.target.value)} placeholder="—" required
                       options={list('segment_types', !existing).map((x): [number, string] => [x.id, itemName(x, lang)])} />
        </div>
        <TextAreaField label={t('description')} value={description} onChange={(e) => setDescription(e.target.value)} rows={2} />
        {existing && (
          <label className="check"><input type="checkbox" checked={hidden} onChange={(e) => setHidden(e.target.checked)} /> {t('hideCourse')}</label>
        )}

        {!existing && (
          <fieldset className="subform">
            <legend className="h3">{t('firstRound')}</legend>
            <RoundFields v={round} set={setRoundValues} isNew />
          </fieldset>
        )}

        <div className="row drawer__actions">
          <button className="btn btn--primary" disabled={busy}>{busy ? t('saving') : t('save')}</button>
          <button type="button" className="btn btn--ghost" onClick={onClose}>{t('cancel')}</button>
        </div>
      </form>
    </Drawer>
  );
}

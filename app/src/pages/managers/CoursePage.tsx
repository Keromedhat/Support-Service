import { useState } from 'react';
import { Link, useNavigate, useParams } from 'react-router-dom';
import { callRule, supabase } from '../../lib/supabase';
import { IMAGE_BUCKET } from '../../lib/images';
import { rows, useFormat, useLoad } from '../../lib/data';
import { useI18n } from '../../lib/i18n';
import { Chip, Drawer, Empty, Notice, Spinner, Stat } from '../../components/ui';
import { closeEndedRounds, RoundStatus, type RoundRow } from '../service/common';
import { CourseForm, type ContentRow } from './CourseForm';
import { courseRights, ManagerTabs, useCourseBase } from './Courses';
import { useAuth } from '../../lib/auth';
import { RoundForm } from './RoundForm';

export function CoursePage() {
  const { id } = useParams();
  const contentId = Number(id);
  const nav = useNavigate();
  const { t, codeText } = useI18n();
  const base = useCourseBase();
  const { canCourses, canRounds } = courseRights(useAuth().me);
  const f = useFormat();
  const [editingCourse, setEditingCourse] = useState(false);
  const [newRound, setNewRound] = useState(false);
  const [editRound, setEditRound] = useState<RoundRow | null>(null);
  const [message, setMessage] = useState('');
  const [deleting, setDeleting] = useState(false);
  const [deleteProblem, setDeleteProblem] = useState('');
  const [deleteBusy, setDeleteBusy] = useState(false);

  const { data, loading, error, reload } = useLoad(async () => {
    await closeEndedRounds();
    const [c, r] = await Promise.all([
      supabase.from('content_list').select('*').eq('content_id', contentId).maybeSingle(),
      supabase.from('round_summary').select('*').eq('content_id', contentId).order('round_number', { ascending: false }),
    ]);
    return { course: rows<ContentRow | null>(c), rounds: rows<RoundRow[]>(r) };
  }, [contentId]);

  function saved(msg: string) {
    setEditingCourse(false); setNewRound(false); setEditRound(null);
    setMessage(msg); reload();
  }

  /** A course made by mistake goes for good; anything with money or attendance is refused by the rule
      and the manager is told to hide it instead. The page images go with it. */
  async function removeCourse() {
    setDeleteProblem(''); setDeleteBusy(true);
    const r = await callRule('content_delete', { p_content_id: contentId });
    setDeleteBusy(false);
    if (!r.ok) return setDeleteProblem(codeText(r.code, r.msg));
    const images = Array.isArray(r.images) ? (r.images as string[]).filter(Boolean) : [];
    if (images.length) await supabase.storage.from(IMAGE_BUCKET).remove(images);
    nav(`${base}/courses`);
  }

  if (loading && !data) return <><ManagerTabs /><Spinner /></>;
  if (error) return <><ManagerTabs /><Notice kind="error">{error}</Notice></>;
  const c = data?.course;
  if (!c) return <><ManagerTabs /><div className="card empty"><p>{t('courseNotFound')}</p><Link className="btn btn--ghost" to={`${base}/courses`}>{t('courses')}</Link></div></>;
  const rs = data!.rounds;
  const collected = rs.reduce((a, r) => a + Number(r.total_collected) - Number(r.total_refunded), 0);
  const outstanding = rs.reduce((a, r) => a + Number(r.outstanding_balance), 0);
  const people = rs.reduce((a, r) => a + r.confirmed_count + r.attending_count + r.graduated_count, 0);

  return (
    <>
      <ManagerTabs />
      <Link to={`${base}/courses`} className="back"><span className="flip">←</span> {t('courses')}</Link>
      <header className="page__head page__head--row">
        <div>
          <div className="row"><span className="muted small">{c.content_type} · {c.segment_name} · <span className="mono">{c.content_code}</span></span>{!c.is_active && <Chip tone="grey">{t('hidden')}</Chip>}</div>
          <h1 className="h1">{c.content_name}</h1>
          {c.description && <p className="muted">{c.description}</p>}
        </div>
        <div className="row">
          {canCourses && <button className="btn btn--ghost" onClick={() => setEditingCourse(true)}>{t('editCourse')}</button>}
          {canCourses && <button className="btn btn--ghost btn--danger" onClick={() => { setDeleteProblem(''); setDeleting(true); }}>{t('deleteCourse')}</button>}
          {canRounds && (
            <div className="action-with-hint">
              <button className="btn btn--primary" onClick={() => setNewRound(true)} disabled={!c.is_active}>+ {t('newRound')}</button>
            </div>
          )}
        </div>
      </header>
      {message && <Notice kind="success">{message}</Notice>}

      <div className="stats">
        <Stat label={t('rounds')} value={c.rounds_count} />
        <Stat label={t('fEnrolled')} value={people} />
        <Stat label={t('collected')} value={f.money(collected)} tone="green" />
        <Stat label={t('outstanding')} value={f.money(outstanding)} tone={outstanding > 0 ? 'red' : undefined} />
      </div>

      <div className="row spread">
        <h2 className="h2">{t('rounds')} <span className="muted small">· {c.last_round_number > 0 ? t('lastRoundN', { n: c.last_round_number }) : t('lastRoundNone')}</span></h2>
        <Link to={`${base}/rounds?course=${c.content_id}&status=all`} className="small">{t('seeRounds')} <span className="flip">→</span></Link>
      </div>
      <div className="card card--flush">
        {rs.length === 0 ? <Empty>{t('noRoundsInCourse')}</Empty> : (
          <table className="table">
            <thead>
              <tr><th>{t('round')}</th><th>{t('status')}</th><th className="hide-sm">{t('startDate')}</th><th className="hide-sm">{t('leader')}</th>
                  <th>{t('seats')}</th><th className="hide-sm">{t('price')}</th><th></th></tr>
            </thead>
            <tbody>
              {rs.map((r) => {
                const taken = r.confirmed_count + r.attending_count + r.graduated_count;
                return (
                  <tr key={r.round_id}>
                    <td>
                      <strong>{t('roundN', { n: r.round_number })}</strong>
                      {r.form_choice_label && <div className="muted small">{r.form_choice_label}</div>}
                      {!r.is_active && <Chip tone="grey">{t('hidden')}</Chip>}
                    </td>
                    <td><RoundStatus id={r.round_status_id} name={r.round_status} /></td>
                    <td className="hide-sm">{f.date(r.start_date)} → {f.date(r.end_date)}</td>
                    <td className="hide-sm">{r.leader_name ?? '—'}</td>
                    <td>{r.max_capacity ? `${taken} / ${r.max_capacity}` : taken}</td>
                    <td className="hide-sm">{f.money(r.price)}</td>
                    <td>
                      <div className="row">
                        {canRounds && <button className="btn btn--ghost btn--small" onClick={() => setEditRound(r)}>{t('edit')}</button>}
                        {r.is_active && <Link className="btn btn--ghost btn--small" to={`/service/rounds/${r.round_id}`}>{t('openInService')}</Link>}
                      </div>
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        )}
      </div>

      {editingCourse && <CourseForm existing={c} onClose={() => setEditingCourse(false)} onSaved={saved} />}
      {newRound && <RoundForm contentId={c.content_id} courseName={c.content_name} lastNumber={c.last_round_number}
                              onClose={() => setNewRound(false)} onSaved={saved} />}
      {editRound && <RoundForm existing={editRound} courseName={c.content_name} onClose={() => setEditRound(null)} onSaved={saved} />}
      {deleting && (
        <Drawer title={t('deleteCourse')} subtitle={c.content_name} onClose={() => setDeleting(false)}>
          {deleteProblem && <Notice kind="error">{deleteProblem}</Notice>}
          <p className="muted">{t('deleteCourseHint')}</p>
          <div className="row drawer__actions">
            <button type="button" className="btn btn--danger" disabled={deleteBusy} onClick={removeCourse}>
              {deleteBusy ? t('saving') : t('deleteCourseConfirm')}
            </button>
            <button type="button" className="btn btn--ghost" onClick={() => setDeleting(false)}>{t('cancel')}</button>
          </div>
        </Drawer>
      )}
    </>
  );
}

import { useState } from 'react';
import { Link, useNavigate } from 'react-router-dom';
import { supabase } from '../../lib/supabase';
import { itemName, rows, useData, useFormat, useLoad } from '../../lib/data';
import { useI18n } from '../../lib/i18n';
import { Chip, Empty, Notice, SearchBox, SelectField, Spinner } from '../../components/ui';
import { CourseForm, type ContentRow } from './CourseForm';
import { RoundForm } from './RoundForm';
import { CourseRounds } from '../service/CoursesView';
import { closeEndedRounds } from '../service/common';
import { useAuth } from '../../lib/auth';
import { usePart } from '../../components/Layout';
import { HubTabs, HUB } from '../../components/hub';

/** The Managers' pages are in the top bar (Layout), so the pages show no tabs of their own. */
export function ManagerTabs() {
  return null;
}

/** Where these course pages live: Managers part, or the Course pages part (receptionists with the courses permission). */
export function useCourseBase(): string {
  return usePart() === 'Pages' ? '/pages' : '/managers';
}

/** Which course buttons this user gets (managers: all; before migration 23 the rounds switch is missing: then as courses). */
export function courseRights(me: { is_manager?: boolean; can_manage_courses?: boolean; can_manage_rounds?: boolean } | null | undefined) {
  const canCourses = Boolean(me?.is_manager || me?.can_manage_courses);
  const canRounds = Boolean(me?.is_manager || (me?.can_manage_rounds ?? me?.can_manage_courses));
  return { canCourses, canRounds };
}

type CourseStats = { content_id: number; rounds_count: number; open_rounds: number; enrolled_count: number; people_count: number;
                     graduated_count: number; cancelled_count: number; money_in: number; money_remaining: number };

/** Managers: the same structure as the receptionists (course card -> side panel with its rounds -> round page),
 *  plus numbers on every card and the buttons to add courses and rounds. */
export function Courses() {
  const { t, lang } = useI18n();
  const f = useFormat();
  const nav = useNavigate();
  const base = useCourseBase();
  const { me } = useAuth();
  const isManager = Boolean(me?.is_manager);   // the numbers (money too) are for managers only
  const { canCourses, canRounds } = courseRights(me);
  const { list } = useData();
  const [q, setQ] = useState('');
  const [type, setType] = useState('');
  const [segment, setSegment] = useState('');
  const [showHidden, setShowHidden] = useState(false);
  const [adding, setAdding] = useState(false);
  const [open, setOpen] = useState<ContentRow | null>(null);
  const [newRoundFor, setNewRoundFor] = useState<ContentRow | null>(null);

  const { data, loading, error } = useLoad(async () => {
    await closeEndedRounds();
    const [courses, stats] = await Promise.all([
      supabase.from('content_list').select('*').order('content_name'),
      supabase.from('course_stats').select('*'),
    ]);
    const byId = new Map(rows<CourseStats[]>(stats).map((s) => [s.content_id, s]));
    return rows<ContentRow[]>(courses).map((c) => ({ c, s: byId.get(c.content_id) }));
  }, []);

  const s = q.trim().toLowerCase();
  const shown = (data ?? []).filter(({ c }) =>
    (showHidden || c.is_active) && (!type || String(c.content_type_id) === type) && (!segment || String(c.segment_id) === segment)
    && (!s || `${c.content_name} ${c.content_code}`.toLowerCase().includes(s)));

  return (
    <>
      {base === '/managers' && <HubTabs items={HUB.courses} label="courses" />}
      <header className="page__head page__head--row">
        <div>
          <h1 className="h1">{t('courses')}</h1>
          <p className="muted">{t('coursesManagerHint')}</p>
        </div>
        {canCourses && <button className="btn btn--primary" onClick={() => setAdding(true)}>+ {t('newCourse')}</button>}
      </header>

      <div className="toolbar">
        <SearchBox value={q} onChange={setQ} placeholder={t('searchCourses')} />
        <label className="check"><input type="checkbox" checked={showHidden} onChange={(e) => setShowHidden(e.target.checked)} /> {t('showHidden')}</label>
      </div>
      <div className="filters">
        <SelectField label={t('contentType')} value={type} onChange={(e) => setType(e.target.value)} placeholder={t('allTypes')}
                     options={list('content_types', false).map((x): [number, string] => [x.id, itemName(x, lang)])} />
        <SelectField label={t('segment')} value={segment} onChange={(e) => setSegment(e.target.value)} placeholder={t('allSegments')}
                     options={list('segment_types', false).map((x): [number, string] => [x.id, itemName(x, lang)])} />
      </div>

      {error && <Notice kind="error">{error}</Notice>}
      {loading && !data ? <Spinner /> : shown.length === 0 ? <div className="card"><Empty>{(data?.length ?? 0) ? t('noMatches') : t('noCoursesYet')}</Empty></div> : (
        <div className="round-grid">
          {shown.map(({ c, s: st }) => (
            <button type="button" key={c.content_id} className="course-card mcourse" onClick={() => setOpen(c)} aria-haspopup="dialog">
              <span className="mcourse__head">
                <span>
                  <span className="course-card__name">{c.content_name}</span>
                  <span className="muted small mcourse__sub">{c.content_type} · {c.segment_name}</span>
                </span>
                <span className="choice__arrow" aria-hidden="true"><span className="flip">→</span></span>
              </span>
              {!c.is_active && <Chip tone="grey">{t('hidden')}</Chip>}
              {isManager && <span className="mcourse__stats">
                <span className="mstat"><span className="mstat__v">{st?.enrolled_count ?? 0}</span><span className="mstat__l">{t('statEnrolled')}</span></span>
                <span className="mstat"><span className="mstat__v">{st?.graduated_count ?? 0}</span><span className="mstat__l">{t('statGraduated')}</span></span>
                <span className="mstat"><span className="mstat__v">{st?.rounds_count ?? 0}</span><span className="mstat__l">{t('statRounds')}{st && st.open_rounds > 0 ? ` · ${t('statOpenN', { n: st.open_rounds })}` : ''}</span></span>
                <span className="mstat mstat--in"><span className="mstat__v">{f.money(st?.money_in ?? 0)}</span><span className="mstat__l">{t('statMoneyIn')}</span></span>
                <span className="mstat mstat--due"><span className="mstat__v">{f.money(st?.money_remaining ?? 0)}</span><span className="mstat__l">{t('statRemaining')}</span></span>
                {st && st.cancelled_count > 0 && <span className="mstat"><span className="mstat__v">{st.cancelled_count}</span><span className="mstat__l">{t('statCancelled')}</span></span>}
              </span>}
            </button>
          ))}
        </div>
      )}

      {open && (
        <CourseRounds course={open} withHidden onClose={() => setOpen(null)}
          actions={<>
            {canRounds && <button className="btn btn--primary btn--small" onClick={() => { setNewRoundFor(open); setOpen(null); }}>+ {t('newRound')}</button>}
            <Link className="btn btn--ghost btn--small" to={`${base}/courses/${open.content_id}`}>{t('courseSettings')}</Link>
          </>} />
      )}
      {newRoundFor && (
        <RoundForm contentId={newRoundFor.content_id} courseName={newRoundFor.content_name} lastNumber={newRoundFor.last_round_number}
                   onClose={() => setNewRoundFor(null)} onSaved={(_m, id) => { setNewRoundFor(null); nav(`/service/rounds/${id}`); }} />
      )}
      {adding && <CourseForm onClose={() => setAdding(false)} onSaved={(_m, id) => { setAdding(false); nav(`${base}/courses/${id}`); }} />}
    </>
  );
}

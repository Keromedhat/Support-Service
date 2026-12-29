import { useState } from 'react';
import { Link } from 'react-router-dom';
import { supabase } from '../../lib/supabase';
import { itemName, rows, useData, useFormat, useLoad } from '../../lib/data';
import { useI18n } from '../../lib/i18n';
import { useAuth } from '../../lib/auth';
import { Chip, Drawer, Empty, Notice, SearchBox, SelectField, Spinner } from '../../components/ui';
import { Icon, icons } from '../../components/Layout';
import { closeEndedRounds, RoundStatus, ServiceTabs, type RoundRow } from './common';
import { CourseForm, type ContentRow } from '../managers/CourseForm';

/** Service: every course as a card. Choosing one opens a side panel with all its rounds. */
export function CoursesView() {
  const { t, lang } = useI18n();
  const { me } = useAuth();
  const [adding, setAdding] = useState(false);
  const { list } = useData();
  const [q, setQ] = useState('');
  const [type, setType] = useState('');
  const [segment, setSegment] = useState('');
  const [open, setOpen] = useState<ContentRow | null>(null);

  const { data, loading, error, reload } = useLoad(async () => {
    await closeEndedRounds();
    return rows<ContentRow[]>(await supabase.from('content_list').select('*').eq('is_active', true).order('content_name'));
  }, []);

  const s = q.trim().toLowerCase();
  const shown = (data ?? []).filter((c) =>
    (!type || String(c.content_type_id) === type) && (!segment || String(c.segment_id) === segment)
    && (!s || `${c.content_name} ${c.content_code}`.toLowerCase().includes(s)));

  return (
    <>
      <ServiceTabs />
      <header className="page__head page__head--row page__head--line">
        <div>
          <h1 className="h1">{t('coursesTitle')} {data && <span className="count-pill">{data.length}</span>}</h1>
          <p className="muted">{t('coursesServiceHint')}</p>
        </div>
        {me?.can_manage_courses && (
          <button className="btn btn--primary btn--small" onClick={() => setAdding(true)}>+ {t('newCourse')}</button>
        )}
      </header>

      <div className="card filter-card">
        <div className="field filter-card__search">
          <span className="field__label">{t('searchLabel')}</span>
          <SearchBox value={q} onChange={setQ} placeholder={t('searchCourses')} />
        </div>
        <SelectField label={t('contentType')} value={type} onChange={(e) => setType(e.target.value)} placeholder={t('allTypes')}
                     options={list('content_types', false).map((x): [number, string] => [x.id, itemName(x, lang)])} />
        <SelectField label={t('segment')} value={segment} onChange={(e) => setSegment(e.target.value)} placeholder={t('allSegments')}
                     options={list('segment_types', false).map((x): [number, string] => [x.id, itemName(x, lang)])} />
      </div>

      {error && <Notice kind="error">{error}</Notice>}
      {loading && !data ? <Spinner /> : shown.length === 0 ? <div className="card"><Empty>{(data?.length ?? 0) ? t('noMatches') : t('noRoundsYet')}</Empty></div> : (
        <div className="ccards">
          {shown.map((c) => (
            <button type="button" key={c.content_id} className="ccard" onClick={() => setOpen(c)} aria-haspopup="dialog">
              <span className="ccard__icon"><Icon d={icons.courses} size={18} /></span>
              <span className="ccard__name">{c.content_name}</span>
              <span className="rcard__arrow" aria-hidden="true"><span className="flip">→</span></span>
            </button>
          ))}
        </div>
      )}

      {adding && (
        <CourseForm onClose={() => setAdding(false)} onSaved={async () => { setAdding(false); await reload(); }} />
      )}

      {open && <CourseRounds course={open} onClose={() => setOpen(null)} />}
    </>
  );
}

/** The side panel: all rounds of one course, newest first, each with an arrow to its page. Managers add their own buttons (actions) and also see hidden rounds. */
export function CourseRounds({ course, onClose, actions, withHidden = false }: { course: ContentRow; onClose: () => void; actions?: React.ReactNode; withHidden?: boolean }) {
  const { t } = useI18n();
  const f = useFormat();
  const { data, loading, error } = useLoad(async () => {
    let query = supabase.from('round_summary').select('*').eq('content_id', course.content_id);
    if (!withHidden) query = query.eq('is_active', true);
    return rows<RoundRow[]>(await query.order('round_number', { ascending: false }));
  }, [course.content_id, withHidden]);

  return (
    <Drawer title={course.content_name} subtitle={`${course.content_type} · ${course.segment_name} · ${course.content_code}`} onClose={onClose}>
      {actions && <div className="row drawer__top-actions">{actions}</div>}
      {error && <Notice kind="error">{error}</Notice>}
      {loading && !data ? <Spinner /> : (data ?? []).length === 0 ? <p className="muted">{t('noRoundsInCourseService')}</p> : (
        <div className="choice-list">
          {data!.map((r) => {
            const taken = r.confirmed_count + r.attending_count + r.graduated_count;
            return (
              <Link key={r.round_id} to={`/service/rounds/${r.round_id}`} className="choice">
                <span className="choice__main">
                  <strong>{t('roundN', { n: r.round_number })}</strong>
                  <span className="muted small">{f.date(r.start_date)} → {f.date(r.end_date)}{r.leader_name ? ` · ${r.leader_name}` : ''}</span>
                  <span className="muted small">
                    {r.max_capacity ? t('seatsTaken', { n: taken, max: r.max_capacity }) : t('enrolledN', { n: taken })}
                    {r.applied_count > 0 ? ` · ${t('newRequestsN', { n: r.applied_count })}` : ''}
                  </span>
                </span>
                <span className="choice__side">
                  {!r.is_active && <Chip tone="grey">{t('hidden')}</Chip>}
                  <RoundStatus id={r.round_status_id} name={r.round_status} />
                  <span className="choice__arrow" aria-hidden="true"><span className="flip">→</span></span>
                </span>
              </Link>
            );
          })}
        </div>
      )}
    </Drawer>
  );
}

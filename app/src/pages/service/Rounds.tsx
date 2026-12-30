import { Link, useLocation, useSearchParams } from 'react-router-dom';
import { supabase } from '../../lib/supabase';
import { itemName, rows, useData, useFormat, useLoad } from '../../lib/data';
import { useI18n } from '../../lib/i18n';
import { Empty, Notice, SearchBox, SelectField, Spinner } from '../../components/ui';
import { closeEndedRounds, RoundStatus, type RoundRow } from './common';
import { HubTabs, HUB } from '../../components/hub';

export type CourseOption = { content_id: number; content_code: string; content_name: string; segment_id: number; content_type_id: number; is_active: boolean };
export type LeaderOption = { person_id: number; full_name: string; person_code: string; is_active: boolean };

/** The courses and leaders for the filter dropdowns (Service and Managers). */
export function useFilterLists() {
  return useLoad(async () => {
    const [c, l] = await Promise.all([
      supabase.from('content_list').select('content_id, content_code, content_name, segment_id, content_type_id, is_active').order('content_name'),
      supabase.from('instructors').select('person_id, full_name, person_code, is_active').order('full_name'),
    ]);
    return { courses: rows<CourseOption[]>(c), leaders: rows<LeaderOption[]>(l) };
  }, []);
}

/** Status filter values: 'current' = Planned + Open + Running, 'all', or one status id. */
function statusIds(v: string): number[] | null {
  if (v === 'all') return null;
  if (v === 'current' || !v) return [1, 2, 3];
  return [Number(v)];
}

export function Rounds() {
  const { t, lang } = useI18n();
  const f = useFormat();
  const { list } = useData();
  const [sp, setSp] = useSearchParams();
  const course = sp.get('course') ?? '';
  const segment = sp.get('segment') ?? '';
  const leader = sp.get('leader') ?? '';
  const status = sp.get('status') ?? 'current';
  const q = sp.get('q') ?? '';
  const inManagers = useLocation().pathname.startsWith('/managers');

  /** Change one filter and keep the others (kept in the address, so Back and links work). */
  function set(key: string, value: string) {
    const next = new URLSearchParams(sp);
    if (value) next.set(key, value); else next.delete(key);
    if (key === 'segment' && value && course) {
      const c = lists?.courses.find((x) => String(x.content_id) === course);
      if (c && String(c.segment_id) !== value) next.delete('course');
    }
    setSp(next, { replace: true });
  }

  const { data: lists } = useFilterLists();
  const { data, loading, error } = useLoad(async () => {
    await closeEndedRounds();
    let query = supabase.from('round_summary').select('*').eq('is_active', true);
    const ids = statusIds(status);
    if (ids) query = query.in('round_status_id', ids);
    if (course) query = query.eq('content_id', Number(course));
    if (segment) query = query.eq('segment_id', Number(segment));
    if (leader === 'none') query = query.is('leader_person_id', null);
    else if (leader) query = query.eq('leader_person_id', Number(leader));
    query = status === 'current'
      ? query.order('start_date', { ascending: true, nullsFirst: false })
      : query.order('start_date', { ascending: false, nullsFirst: false });
    return rows<RoundRow[]>(await query.order('round_number', { ascending: false }).limit(300));
  }, [status, course, segment, leader]);

  const s = q.trim().toLowerCase();
  const shown = (data ?? []).filter((r) => !s || `${r.content_name} ${r.content_code} ${r.leader_name ?? ''} ${r.form_choice_label ?? ''}`.toLowerCase().includes(s));
  const courseOptions = (lists?.courses ?? []).filter((c) => !segment || String(c.segment_id) === segment)
    .map((c): [number, string] => [c.content_id, `${c.content_name} (${c.content_code})`]);
  const filtered = Boolean(course || segment || leader || q || status !== 'current');

  return (
    <>
      {inManagers && <HubTabs items={HUB.courses} label="courses" />}
      <header className="page__head">
        <h1 className="h1">{t('rounds')}</h1>
        <p className="muted">{t('roundsHint')}</p>
      </header>

      <div className="toolbar">
        <SearchBox value={q} onChange={(v) => set('q', v)} placeholder={t('searchRounds')} />
      </div>
      <div className="filters">
        <SelectField label={t('status')} value={status} onChange={(e) => set('status', e.target.value === 'current' ? '' : e.target.value)}
                     options={[['current', t('stCurrent')],
                               ...list('round_statuses', false).map((x): [number, string] => [x.id, itemName(x, lang)]),
                               ['all', t('stAll')]]} />
        <SelectField label={t('course')} value={course} onChange={(e) => set('course', e.target.value)} placeholder={t('allCourses')} options={courseOptions} />
        <SelectField label={t('segment')} value={segment} onChange={(e) => set('segment', e.target.value)} placeholder={t('allSegments')}
                     options={list('segment_types', false).map((x): [number, string] => [x.id, itemName(x, lang)])} />
        <SelectField label={t('leader')} value={leader} onChange={(e) => set('leader', e.target.value)} placeholder={t('allLeaders')}
                     options={[...(lists?.leaders ?? []).map((x): [number | string, string] => [x.person_id, x.full_name]), ['none', t('noLeader')]]} />
      </div>
      <div className="row spread small filters__foot">
        <span className="muted">{loading ? '' : t('shownN', { n: shown.length })}</span>
        {filtered && <button type="button" className="btn btn--ghost btn--small" onClick={() => setSp(new URLSearchParams(), { replace: true })}>{t('clearFilters')}</button>}
      </div>

      {error && <Notice kind="error">{error}</Notice>}
      {loading && !data ? <Spinner /> : shown.length === 0 ? <div className="card"><Empty>{filtered ? t('noMatches') : t('noRoundsYet')}</Empty></div> : (
        <div className="round-grid">
          {shown.map((r) => {
            const taken = r.confirmed_count + r.attending_count + r.graduated_count;
            const pct = r.max_capacity ? Math.min(100, Math.round((taken / r.max_capacity) * 100)) : null;
            return (
              <Link key={r.round_id} to={`/service/rounds/${r.round_id}`} className="round-card">
                <div className="row spread">
                  <span className="muted small">{r.content_type} · {r.segment_name}</span>
                  <RoundStatus id={r.round_status_id} name={r.round_status} />
                </div>
                <div className="round-card__title">{r.content_name}</div>
                <div className="muted small">{t('roundN', { n: r.round_number })} · {f.date(r.start_date)}{r.leader_name ? ` · ${r.leader_name}` : ''}</div>
                <div className="round-card__seats">
                  <div className="row spread small">
                    <span>{r.max_capacity ? t('seatsTaken', { n: taken, max: r.max_capacity }) : t('enrolledN', { n: taken })}</span>
                    {r.applied_count > 0 && <span className="text-amber">{t('newRequestsN', { n: r.applied_count })}</span>}
                  </div>
                  {pct != null && <div className="bar"><span style={{ width: `${pct}%` }} className={pct >= 100 ? 'bar--full' : ''} /></div>}
                </div>
                <div className="row spread small">
                  <span className="muted">{f.money(r.price)}</span>
                  {r.outstanding_balance > 0 && <span className="text-red">{t('outstandingN', { n: f.money(r.outstanding_balance) })}</span>}
                </div>
              </Link>
            );
          })}
        </div>
      )}
    </>
  );
}

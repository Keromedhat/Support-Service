import { useState } from 'react';
import { callRule, supabase } from '../../lib/supabase';
import { rows, useLoad } from '../../lib/data';
import { useI18n } from '../../lib/i18n';
import { Empty, Notice, Spinner } from '../../components/ui';
import { HubTabs, HUB } from '../../components/hub';

type Row = {
  staff_id: number; full_name: string; username: string; access_role: string | null;
  can_use_service_app: boolean; can_use_counselling_app: boolean;
  can_manage_courses: boolean; can_manage_rounds: boolean; can_edit_course_pages: boolean;
  can_add_people: boolean; can_book_course: boolean;
};

type Perm = 'can_manage_courses' | 'can_manage_rounds' | 'can_edit_course_pages'
           | 'can_add_people' | 'can_book_course';

/** The five switches, in the order shown. */
const PERMS: { key: Perm; title: string; text: string }[] = [
  { key: 'can_manage_courses',    title: 'permCourses', text: 'permCoursesText' },
  { key: 'can_manage_rounds',     title: 'permRounds',  text: 'permRoundsText' },
  { key: 'can_edit_course_pages', title: 'permPages',   text: 'permPagesText' },
  { key: 'can_add_people',        title: 'permPeople',  text: 'permPeopleText' },
  { key: 'can_book_course',       title: 'permBook',    text: 'permBookText' },
];

/**
 * Managers -> Permissions: one card per account, one switch per permission.
 * The four Support Service accounts are the usual case. A switch saves at once.
 * Managers are not listed: a manager already has everything.
 */
export function Permissions() {
  const { t, codeText } = useI18n();
  const [busy, setBusy] = useState('');          // "staffId:perm" being saved
  const [message, setMessage] = useState('');
  const [problem, setProblem] = useState('');

  const { data, loading, error, reload } = useLoad(async () =>
    rows<Row[]>(await supabase.from('staff_list')
      .select('staff_id, full_name, username, access_role, can_use_service_app, can_use_counselling_app, can_manage_courses, can_manage_rounds, can_edit_course_pages, can_add_people, can_book_course')
      .eq('is_active', true).neq('user_level_id', 1).order('full_name')), []);

  async function flip(s: Row, perm: Perm) {
    const next = { ...s, [perm]: !s[perm] };
    setBusy(`${s.staff_id}:${perm}`); setMessage(''); setProblem('');
    const r = await callRule('staff_permissions_set', {
      p_staff_id: s.staff_id,
      p_manage_courses: next.can_manage_courses,
      p_manage_rounds: next.can_manage_rounds,
      p_course_pages: next.can_edit_course_pages,
      p_add_people: next.can_add_people,
      p_book_course: next.can_book_course,
    });
    setBusy('');
    if (!r.ok) setProblem(codeText(r.code, r.msg));
    else setMessage(t('permSaved', { name: s.full_name }));
    reload();
  }

  const list = (data ?? []).filter((s) => s.can_use_service_app || s.can_use_counselling_app);

  return (
    <>
      <HubTabs items={HUB.staff} label="staffTab" />
      <header className="page__head">
        <h1 className="h1">{t('permTitle')}</h1>
        <p className="muted">{t('permHint')}</p>
      </header>
      {message && <Notice kind="success">{message}</Notice>}
      {(problem || error) && <Notice kind="error">{problem || error}</Notice>}

      {loading && !data ? <Spinner /> : list.length === 0 ? <div className="card"><Empty>{t('permNobody')}</Empty></div> : (
        <div className="perm-list">
          {list.map((s) => {
            return (
              <section key={s.staff_id} className="card perm-card">
                <h2 className="perm-card__name">
                  {s.full_name} <span className="muted small mono">{s.username}</span>
                  <span className="muted small"> · {s.can_use_service_app && s.can_use_counselling_app
                    ? t('permBothParts') : s.can_use_counselling_app ? t('permCentreOnly') : t('permServiceOnly')}</span>
                </h2>
                {PERMS.map((p) => {
                  const on = Boolean(s[p.key]);
                  const id = `perm-${s.staff_id}-${p.key}`;
                  return (
                    <div key={p.key} className="perm-row">
                      <div className="perm-row__text">
                        <label htmlFor={id} className="perm-row__title">{t(p.title as never)}</label>
                        <p className="perm-row__desc">{t(p.text as never)}</p>
                      </div>
                      <button id={id} type="button" role="switch" aria-checked={on} className={`toggle${on ? ' is-on' : ''}`}
                              disabled={busy !== ''} onClick={() => flip(s, p.key)}>
                        <span className="toggle__knob" aria-hidden="true" />
                        <span className="sr-only">{on ? t('permOn') : t('permOff')}</span>
                      </button>
                    </div>
                  );
                })}
              </section>
            );
          })}
        </div>
      )}
      <p className="muted small mt">{t('permNote')}</p>
    </>
  );
}

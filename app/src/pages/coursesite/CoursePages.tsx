import { useState } from 'react';
import { Link } from 'react-router-dom';
import { supabase } from '../../lib/supabase';
import { rows, useLoad } from '../../lib/data';
import { useAuth } from '../../lib/auth';
import { useI18n } from '../../lib/i18n';
import { imageUrl } from '../../lib/images';
import { Chip, Empty, Notice, SearchBox, Spinner } from '../../components/ui';

export type PageRow = {
  content_id: number; content_name: string; content_code: string; segment_id: number; segment_name: string; content_type: string;
  is_active: boolean; headline: string | null; summary: string | null; description: string | null; audience: string | null;
  cover_path: string | null; gallery: string[]; is_published: boolean; published_at: string | null; published_by: string | null;
  has_draft_changes: boolean; modified_at: string | null; modified_by: string | null; questions_count: number;
  can_edit?: boolean; can_publish?: boolean;   // this user's permissions on the course (migration 22)
};

/** The publish state of a course page, as a chip. */
export function PageState({ p }: { p: Pick<PageRow, 'is_published' | 'has_draft_changes'> }) {
  const { t } = useI18n();
  if (!p.is_published) return <Chip tone="grey">{t('pgNotPublished')}</Chip>;
  return <>{<Chip tone="green">{t('pgPublished')}</Chip>} {p.has_draft_changes && <Chip tone="amber">{t('pgDraftChanges')}</Chip>}</>;
}

/** "Course pages": every course the user may edit, with its publish state. */
export function CoursePages() {
  const { t } = useI18n();
  const { me } = useAuth();
  const [q, setQ] = useState('');
  const { data, loading, error } = useLoad(async () =>
    rows<PageRow[]>(await supabase.from('course_pages').select('*').eq('is_active', true).order('content_name')), []);
  const s = q.trim().toLowerCase();
  const list = (data ?? []).filter((p) => !s || p.content_name.toLowerCase().includes(s) || p.content_code.toLowerCase().includes(s));
  const onlyInstructor = me?.is_instructor && !me.is_manager && !me.can_use_service_app;

  return (
    <>
      <header className="page__head">
        <h1 className="h1">{t('pgTitle')}</h1>
        <p className="muted">{onlyInstructor ? t('pgHintInstructor') : t('pgHint')}</p>
      </header>
      <div className="toolbar"><SearchBox value={q} onChange={setQ} placeholder={t('searchCourses')} /></div>
      {error && <Notice kind="error">{error}</Notice>}
      {loading && !data ? <Spinner /> : list.length === 0 ? <div className="card"><Empty>{t('pgNone')}</Empty></div> : (
        <div className="pg-grid">
          {list.map((p) => {
            const cover = imageUrl(p.cover_path);
            return (
              <Link key={p.content_id} to={`/pages/${p.content_id}`} className="pg-card">
                <div className="pg-card__img">{cover ? <img src={cover} alt="" loading="lazy" /> : <span>{p.content_name.charAt(0)}</span>}</div>
                <div className="pg-card__body">
                  <strong>{p.content_name}</strong>
                  <span className="muted small">{p.segment_name} · {t('pgQuestionsN', { n: p.questions_count })}</span>
                  <div className="row"><PageState p={p} /></div>
                </div>
              </Link>
            );
          })}
        </div>
      )}
    </>
  );
}

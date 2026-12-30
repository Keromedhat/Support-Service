import { useEffect, useRef, useState, type FormEvent } from 'react';
import { Link, useParams } from 'react-router-dom';
import { callRule, supabase } from '../../lib/supabase';
import { rows, useFormat, useLoad } from '../../lib/data';
import { useI18n, type TextKey } from '../../lib/i18n';
import { imageUrl, uploadCourseImage } from '../../lib/images';
import { Chip, Drawer, Empty, Field, Notice, SelectField, Spinner, TextAreaField } from '../../components/ui';
import { PageState, type PageRow } from './CoursePages';

export type QType = 'short' | 'long' | 'single' | 'multi' | 'yesno' | 'date' | 'number';
export const QTYPES: [QType, TextKey][] = [
  ['short', 'qtShort'], ['long', 'qtLong'], ['single', 'qtSingle'], ['multi', 'qtMulti'], ['yesno', 'qtYesno'], ['date', 'qtDate'], ['number', 'qtNumber'],
];
type Question = {
  question_id: number; content_id: number; sort_order: number; question_text: string; help_text: string | null; question_type: QType;
  options: string[]; is_required: boolean; is_active: boolean;
};
type Draft = { headline: string; summary: string; audience: string; description: string; cover: string | null; gallery: string[] };

const draftOf = (p: PageRow): Draft => ({
  headline: p.headline ?? '', summary: p.summary ?? '', audience: p.audience ?? '', description: p.description ?? '',
  cover: p.cover_path, gallery: p.gallery ?? [],
});
const same = (a: Draft, b: Draft) => JSON.stringify(a) === JSON.stringify(b);

/** "Course pages" -> one course: the page text, images, the extra questions, Publish. */
export function CoursePageEditor() {
  const id = Number(useParams().id);
  const { t, codeText } = useI18n();
  const f = useFormat();
  const { data, loading, error, reload } = useLoad(async () => {
    const [p, q] = await Promise.all([
      supabase.from('course_pages').select('*').eq('content_id', id).maybeSingle(),
      supabase.from('course_questions').select('*').eq('content_id', id).order('sort_order').order('question_id'),
    ]);
    return { page: rows<PageRow | null>(p), questions: rows<Question[]>(q) };
  }, [id]);

  const [draft, setDraft] = useState<Draft | null>(null);
  const [busy, setBusy] = useState(false);
  const [msg, setMsg] = useState<{ kind: 'error' | 'success'; text: string } | null>(null);
  const [editQ, setEditQ] = useState<Question | 'new' | null>(null);
  const [showRemoved, setShowRemoved] = useState(false);

  useEffect(() => { if (data?.page) setDraft(draftOf(data.page)); }, [data?.page]);

  if (loading && !data) return <Spinner />;
  if (error) return <Notice kind="error">{error}</Notice>;
  const page = data?.page;
  if (!page || !draft) return <div className="card"><Empty>{t('pgNone')}</Empty></div>;

  const dirty = !same(draft, draftOf(page));
  const questions = (data?.questions ?? []).filter((q) => showRemoved || q.is_active);
  const active = (data?.questions ?? []).filter((q) => q.is_active);
  const set = (k: keyof Draft, v: Draft[keyof Draft]) => setDraft({ ...draft, [k]: v } as Draft);

  async function saveDraft(): Promise<boolean> {
    const r = await callRule('course_page_save', {
      p_content_id: id, p_headline: draft!.headline, p_summary: draft!.summary, p_description: draft!.description,
      p_audience: draft!.audience, p_cover_path: draft!.cover, p_gallery: draft!.gallery,
    });
    if (!r.ok) { setMsg({ kind: 'error', text: codeText(r.code, r.msg) }); return false; }
    return true;
  }
  async function onSave(e?: FormEvent) {
    e?.preventDefault();
    setBusy(true); setMsg(null);
    if (await saveDraft()) { setMsg({ kind: 'success', text: t('pgSaved') }); reload(); }
    setBusy(false);
  }
  async function publish(on: boolean) {
    setBusy(true); setMsg(null);
    if (on && dirty && !(await saveDraft())) return setBusy(false);
    const r = await callRule('course_page_publish', { p_content_id: id, p_publish: on });
    setBusy(false);
    if (!r.ok) return setMsg({ kind: 'error', text: codeText(r.code, r.msg) });
    setMsg({ kind: 'success', text: on ? t('pgPublishedOk') : t('pgUnpublishedOk') });
    reload();
  }
  async function saveQuestion(q: Question, changes: Partial<Question>) {
    const x = { ...q, ...changes };
    const r = await callRule('course_question_save', {
      p_question_id: x.question_id, p_content_id: id, p_text: x.question_text, p_help: x.help_text, p_type: x.question_type,
      p_options: x.options, p_required: x.is_required, p_sort_order: x.sort_order, p_is_active: x.is_active,
    });
    if (!r.ok) setMsg({ kind: 'error', text: codeText(r.code, r.msg) });
    return r.ok;
  }
  async function move(q: Question, dir: -1 | 1) {
    const i = active.findIndex((x) => x.question_id === q.question_id);
    if (!active[i + dir]) return;
    setBusy(true);
    // give every active question a clean order (1, 2, 3 ...) with the two swapped
    const order = active.map((x) => x.question_id);
    [order[i], order[i + dir]] = [order[i + dir], order[i]];
    for (const [n, qid] of order.entries()) {
      const row = active.find((x) => x.question_id === qid)!;
      if (row.sort_order !== n + 1 && !(await saveQuestion(row, { sort_order: n + 1 }))) break;
    }
    setBusy(false);
    reload();
  }
  /** A course that was made before the usual questions existed: put them on its form in one press. */
  async function addDefaults() {
    setBusy(true); setMsg(null);
    const r = await callRule('course_questions_default', { p_content_id: id });
    setBusy(false);
    setMsg({ kind: r.ok ? 'success' : 'error', text: r.ok ? t('pgDefaultQuestionsOk') : codeText(r.code, r.msg) });
    if (r.ok) reload();
  }

  async function toggle(q: Question) {
    setBusy(true);
    await saveQuestion(q, { is_active: !q.is_active });
    setBusy(false);
    reload();
  }

  const typeName = (ty: QType) => t(QTYPES.find(([k]) => k === ty)![1]);
  // the permissions of this user on this course (before migration 22 the view has no such columns: then both allowed)
  const canEdit = page.can_edit ?? true;
  const canPublish = page.can_publish ?? true;

  const siteUrl = (import.meta.env.VITE_SITE_URL as string | undefined)?.replace(/\/$/, '');

  return (
    <>
      <p className="small"><Link to="/pages">← {t('pgBack')}</Link></p>
      <header className="page__head page__head--row">
        <div>
          <h1 className="h1">{page.content_name} <PageState p={page} /></h1>
          <p className="muted">{page.segment_name} · {page.content_type}
            {page.published_at && <> · {t('pgLastPublished', { when: f.dateTime(page.published_at), who: page.published_by ?? '—' })}</>}</p>
        </div>
        <div className="row">
          {siteUrl && page.is_published && <a className="btn btn--ghost" href={`${siteUrl}/course/${id}`} target="_blank" rel="noreferrer">{t('pgViewOnSite')}</a>}
          {canPublish && page.is_published && <button className="btn btn--ghost" disabled={busy} onClick={() => publish(false)}>{t('pgUnpublish')}</button>}
          {canPublish && (
            <button className="btn btn--primary" disabled={busy || (page.is_published && !page.has_draft_changes && !dirty)} onClick={() => publish(true)}>
              {page.is_published ? t('pgPublishAgain') : t('pgPublish')}
            </button>
          )}
        </div>
      </header>
      {msg && <Notice kind={msg.kind}>{msg.text}</Notice>}
      {!canEdit && <Notice kind="info">{t('permOnlyPublish')}</Notice>}
      {canEdit && !canPublish && <Notice kind="info">{t('permOnlyEdit')}</Notice>}

      <div className="pg-edit">
        <form className="card" onSubmit={onSave} noValidate>
          <fieldset className="plain-fieldset" disabled={!canEdit}>
          <h2 className="h2">{t('pgSectionText')}</h2>
          <Field label={t('pgHeadline')} value={draft.headline} maxLength={150} onChange={(e) => set('headline', e.target.value)} />
          <TextAreaField label={t('pgSummary')} value={draft.summary} rows={2} maxLength={400} onChange={(e) => set('summary', e.target.value)} />
          <TextAreaField label={t('pgAudience')} value={draft.audience} rows={2} maxLength={400} onChange={(e) => set('audience', e.target.value)} />
          <TextAreaField label={t('pgDescription')} hint={t('pgDescriptionHint')} value={draft.description} rows={9} maxLength={8000}
                         onChange={(e) => set('description', e.target.value)} />
          <h2 className="h2">{t('pgSectionImages')}</h2>
          <Images contentId={id} draft={draft} onChange={setDraft} onError={(text) => setMsg({ kind: 'error', text })} />
          <div className="row pg-save">
            <button className="btn btn--primary" disabled={busy || !dirty}>{busy ? t('saving') : t('pgSaveDraft')}</button>
            {dirty && <span className="small text-amber">{t('pgUnsaved')}</span>}
          </div>
          </fieldset>
        </form>

        <section className="card">
          <div className="row pg-qhead">
            <h2 className="h2">{t('pgSectionForm')}</h2>
            {canEdit && <div className="row">
              {active.length === 0 && <button className="btn btn--ghost btn--small" disabled={busy} onClick={() => void addDefaults()}>{t('pgDefaultQuestions')}</button>}
              <button className="btn btn--ghost btn--small" onClick={() => setEditQ('new')}>+ {t('pgAddQuestion')}</button>
            </div>}
          </div>
          <p className="muted small">{t('pgFormHint')}</p>
          {questions.length === 0 ? <Empty>{t('pgNoQuestions')}</Empty> : (
            <ol className="pg-qs">
              {questions.map((q) => {
                const i = active.findIndex((x) => x.question_id === q.question_id);
                return (
                  <li key={q.question_id} className={q.is_active ? '' : 'is-off'}>
                    <div className="pg-q__text">
                      <strong>{q.question_text}</strong>
                      <div className="row small">
                        <Chip tone="blue">{typeName(q.question_type)}</Chip>
                        {q.is_required && <Chip tone="amber">{t('pgRequiredChip')}</Chip>}
                        {!q.is_active && <Chip tone="grey">{t('pgRemoved')}</Chip>}
                        {q.options.length > 0 && <span className="muted">{q.options.join(' · ')}</span>}
                      </div>
                    </div>
                    {canEdit && <div className="pg-q__tools">
                      {q.is_active ? <>
                        <button className="icon-btn" title={t('pgMoveUp')} aria-label={t('pgMoveUp')} disabled={busy || i === 0} onClick={() => move(q, -1)}>↑</button>
                        <button className="icon-btn" title={t('pgMoveDown')} aria-label={t('pgMoveDown')} disabled={busy || i === active.length - 1} onClick={() => move(q, 1)}>↓</button>
                        <button className="btn btn--ghost btn--small" disabled={busy} onClick={() => setEditQ(q)}>{t('edit')}</button>
                        <button className="btn btn--ghost btn--small" disabled={busy} onClick={() => toggle(q)}>{t('pgRemove')}</button>
                      </> : <button className="btn btn--ghost btn--small" disabled={busy} onClick={() => toggle(q)}>{t('pgRestore')}</button>}
                    </div>}
                  </li>
                );
              })}
            </ol>
          )}
          <label className="check small mt"><input type="checkbox" checked={showRemoved} onChange={(e) => setShowRemoved(e.target.checked)} /> {t('pgShowRemoved')}</label>
          <p className="muted small mt">{t('pgFormNote')}</p>
        </section>
      </div>

      {editQ && <QuestionForm contentId={id} q={editQ === 'new' ? null : editQ} onClose={() => setEditQ(null)}
                              onSaved={() => { setEditQ(null); reload(); }} />}
    </>
  );
}

/** The main image + the gallery. Images are uploaded at once; the draft keeps only their paths (saved with "Save draft"). */
function Images({ contentId, draft, onChange, onError }:
  { contentId: number; draft: Draft; onChange: (d: Draft) => void; onError: (text: string) => void }) {
  const { t } = useI18n();
  const [uploading, setUploading] = useState<'cover' | 'gallery' | null>(null);
  const coverInput = useRef<HTMLInputElement>(null);
  const galleryInput = useRef<HTMLInputElement>(null);

  async function add(files: FileList | null, where: 'cover' | 'gallery') {
    if (!files?.length) return;
    setUploading(where);
    let d = draft;
    for (const file of Array.from(files).slice(0, where === 'cover' ? 1 : 12 - draft.gallery.length)) {
      const r = await uploadCourseImage(contentId, file);
      if ('error' in r) { onError(r.type ? t('pgImageType') : t('pgImageFailed', { msg: r.error })); break; }
      d = where === 'cover' ? { ...d, cover: r.path } : { ...d, gallery: [...d.gallery, r.path] };
    }
    onChange(d);
    setUploading(null);
  }

  const cover = imageUrl(draft.cover);
  return (
    <>
      <div className="field">
        <span className="field__label">{t('pgCover')}</span>
        <div className="pg-cover">
          {cover ? <img src={cover} alt="" /> : <span className="muted small">{t('pgImageHint')}</span>}
        </div>
        <div className="row">
          <button type="button" className="btn btn--ghost btn--small" disabled={!!uploading} onClick={() => coverInput.current?.click()}>
            {uploading === 'cover' ? t('pgUploading') : cover ? t('pgReplace') : t('pgChooseCover')}
          </button>
          {cover && <button type="button" className="btn btn--ghost btn--small" onClick={() => onChange({ ...draft, cover: null })}>{t('pgRemove')}</button>}
        </div>
        <input ref={coverInput} type="file" accept="image/jpeg,image/png,image/webp" hidden
               onChange={(e) => { add(e.target.files, 'cover'); e.target.value = ''; }} />
      </div>
      <div className="field">
        <span className="field__label">{t('pgGallery')}</span>
        <div className="pg-gallery">
          {draft.gallery.map((path) => (
            <div key={path} className="pg-thumb">
              <img src={imageUrl(path)!} alt="" loading="lazy" />
              <button type="button" aria-label={t('pgRemove')} title={t('pgRemove')}
                      onClick={() => onChange({ ...draft, gallery: draft.gallery.filter((x) => x !== path) })}>×</button>
            </div>
          ))}
          {draft.gallery.length < 12 && (
            <button type="button" className="pg-thumb pg-thumb--add" disabled={!!uploading} onClick={() => galleryInput.current?.click()}>
              {uploading === 'gallery' ? t('pgUploading') : `+ ${t('pgAddImage')}`}
            </button>
          )}
        </div>
        <span className="field__hint">{t('pgImageHint')}</span>
        <input ref={galleryInput} type="file" accept="image/jpeg,image/png,image/webp" multiple hidden
               onChange={(e) => { add(e.target.files, 'gallery'); e.target.value = ''; }} />
      </div>
    </>
  );
}

function QuestionForm({ contentId, q, onClose, onSaved }: { contentId: number; q: Question | null; onClose: () => void; onSaved: () => void }) {
  const { t, codeText } = useI18n();
  const [text, setText] = useState(q?.question_text ?? '');
  const [help, setHelp] = useState(q?.help_text ?? '');
  const [type, setType] = useState<QType>(q?.question_type ?? 'short');
  const [options, setOptions] = useState((q?.options ?? []).join('\n'));
  const [required, setRequired] = useState(q?.is_required ?? false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const withOptions = type === 'single' || type === 'multi';

  async function submit(e: FormEvent) {
    e.preventDefault();
    if (!text.trim()) return setError(codeText('question_required'));
    const opts = options.split('\n').map((x) => x.trim()).filter(Boolean);
    if (withOptions && new Set(opts).size < 2) return setError(codeText('options_required'));
    setBusy(true); setError('');
    const r = await callRule('course_question_save', {
      p_question_id: q?.question_id ?? null, p_content_id: contentId, p_text: text, p_help: help, p_type: type,
      p_options: withOptions ? opts : [], p_required: required, p_sort_order: q?.sort_order ?? null, p_is_active: true,
    });
    setBusy(false);
    if (!r.ok) return setError(codeText(r.code, r.msg));
    onSaved();
  }

  return (
    <Drawer title={q ? t('pgEditQuestion') : t('pgAddQuestion')} onClose={onClose}>
      <form onSubmit={submit} noValidate>
        {error && <Notice kind="error">{error}</Notice>}
        <Field label={t('pgQuestion')} value={text} maxLength={300} onChange={(e) => setText(e.target.value)} autoFocus />
        <Field label={t('pgQuestionHelp')} value={help} maxLength={300} onChange={(e) => setHelp(e.target.value)} />
        <SelectField label={t('pgQuestionType')} value={type} onChange={(e) => setType(e.target.value as QType)}
                     options={QTYPES.map(([k, label]) => [k, t(label)])} />
        {withOptions && <TextAreaField label={t('pgOptions')} value={options} rows={6} onChange={(e) => setOptions(e.target.value)} />}
        <label className="check"><input type="checkbox" checked={required} onChange={(e) => setRequired(e.target.checked)} /> {t('pgRequired')}</label>
        <div className="row drawer__actions">
          <button className="btn btn--primary" disabled={busy}>{busy ? t('saving') : t('save')}</button>
          <button type="button" className="btn btn--ghost" onClick={onClose}>{t('cancel')}</button>
        </div>
      </form>
    </Drawer>
  );
}

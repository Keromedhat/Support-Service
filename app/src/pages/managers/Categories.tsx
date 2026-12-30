import { useState, type FormEvent } from 'react';
import { callRule, supabase } from '../../lib/supabase';
import { itemName, rows, useData, useLoad } from '../../lib/data';
import { useI18n } from '../../lib/i18n';
import { Chip, Drawer, Empty, Field, Notice, SelectField, Spinner } from '../../components/ui';
import { HubTabs, HUB } from '../../components/hub';

/** A row of api.categories (managers only). Level 0 = Revenue / Expense (fixed); levels 1-3 are made here. */
type Cat = {
  id: number; parent_id: number | null; level_no: number; cash_flow_type_id: number; category_name: string; sort_order: number;
  is_active: boolean; auto_fill_content_type_id: number | null; auto_fill_counsellors: boolean;
  content_id: number | null; linked_person_id: number | null;
  /** merge_74: which manual items the receptionists see, and the list of course types an automatic item fills. */
  show_to_reception?: boolean; auto_fill_content_type_ids?: number[] | null;
};

/** The titles of the levels, the same words as the columns of the old cash sheet. */
const LEVEL_KEY = ['catLevel0', 'catLevel1', 'catLevel2', 'catLevel3'] as const;

/** Managers -> Finance categories: the 4-level tree the receptionists choose from on every receipt. */
/** The cash tree of one department: 1 = Service (default), 2 = Counselling. */
export function Categories({ dept = 1 }: { dept?: 1 | 2 }) {
  const { t } = useI18n();
  const [open, setOpen] = useState<Set<number>>(new Set());
  const [showHidden, setShowHidden] = useState(false);
  const [adding, setAdding] = useState<Cat | null>(null);     // add a child under this row
  const [editing, setEditing] = useState<Cat | null>(null);
  const [message, setMessage] = useState('');
  const [problem, setProblem] = useState('');

  const { data, loading, error, reload } = useLoad(async () =>
    rows<Cat[]>(await supabase.from('categories').select('id, parent_id, level_no, cash_flow_type_id, category_name, sort_order, is_active, auto_fill_content_type_id, auto_fill_counsellors, content_id, linked_person_id, show_to_reception')
      .eq('department_id', dept).order('sort_order').order('category_name')), [dept]);

  const all = data ?? [];
  const kids = (id: number | null) => all.filter((c) => c.parent_id === id && (showHidden || c.is_active));
  const roots = all.filter((c) => c.level_no === 0);
  const toggle = (id: number) => setOpen((s) => { const n = new Set(s); if (n.has(id)) n.delete(id); else n.add(id); return n; });

  async function setActive(c: Cat, on: boolean) {
    setMessage(''); setProblem('');
    const r = await callRule('category_update', { p_category_id: c.id, p_is_active: on });
    if (!r.ok) return setProblem(codeOf(r));
    setMessage(on ? t('catShownAgain', { name: c.category_name }) : t('catHiddenNow', { name: c.category_name }));
    reload();
  }
  const { codeText } = useI18n();
  const codeOf = (r: { code?: string; msg?: string }) => codeText(r.code, r.msg);

  // merge_74: show / hide a manual level-3 item for the receptionists
  async function setReception(c: Cat, show: boolean) {
    setMessage(''); setProblem('');
    const r = await callRule('category_reception_set', { p_category_id: c.id, p_show: show });
    if (!r.ok) return setProblem(codeOf(r));
    setMessage(show ? t('catRecShownNow', { name: c.category_name }) : t('catRecHiddenNow', { name: c.category_name }));
    reload();
  }

  // merge_74: delete an item made by mistake, with everything inside it
  const [deleting, setDeleting] = useState<Cat | null>(null);
  const [delBusy, setDelBusy] = useState(false);
  const inside = (id: number): number => all.filter((k) => k.parent_id === id).reduce((n, k) => n + 1 + inside(k.id), 0);
  async function doDelete() {
    if (!deleting) return;
    setMessage(''); setProblem(''); setDelBusy(true);
    const r = await callRule('category_delete', { p_category_id: deleting.id });
    setDelBusy(false);
    const name = deleting.category_name;
    setDeleting(null);
    if (!r.ok) return setProblem(codeOf(r));
    setMessage(t('catDeleted', { name }));
    reload();
  }

  function Node({ c }: { c: Cat }) {
    const children = kids(c.id);
    const isOpen = open.has(c.id) || c.level_no === 0;
    const auto = c.auto_fill_counsellors || c.auto_fill_content_type_id != null;
    const fromSource = c.content_id != null || c.linked_person_id != null;
    const manual3 = c.level_no === 3 && !fromSource;      // only these appear in the receptionists' list
    return (
      <li className={`cat${c.is_active ? '' : ' cat--off'}`}>
        <div className={`cat__row cat__row--l${c.level_no}`}>
          {c.level_no > 0 && c.level_no < 3
            ? <button type="button" className="cat__arrow" aria-expanded={isOpen} aria-label={c.category_name} onClick={() => toggle(c.id)}>
                <span className={isOpen ? 'cat__chev is-open' : 'cat__chev'} aria-hidden="true">›</span>
              </button>
            : <span className="cat__arrow" aria-hidden="true" />}
          <span className="cat__name">
            {c.category_name}
            <span className="cat__level muted small">{t(LEVEL_KEY[c.level_no])}</span>
            {c.level_no > 0 && c.level_no < 3 && <span className="muted small"> · {t('catChildrenN', { n: kids(c.id).length })}</span>}
          </span>
          <span className="cat__chips">
            {auto && <Chip tone="blue">{c.auto_fill_counsellors ? t('catAutoCounsellors') : t('catAutoCourses')}</Chip>}
            {fromSource && <Chip tone="neutral">{t('catAutomatic')}</Chip>}
            {!c.is_active && <Chip tone="grey">{t('catOffChip')}</Chip>}
            {manual3 && (c.show_to_reception === false
              ? <Chip tone="grey">{t('catRecHidden')}</Chip>
              : <Chip tone="green">{t('catRecShown')}</Chip>)}
          </span>
          <span className="cat__tools">
            {manual3 && c.is_active && (
              <button type="button" className="btn btn--ghost btn--small" onClick={() => setReception(c, c.show_to_reception === false)}>
                {c.show_to_reception === false ? t('catRecShow') : t('catRecHide')}
              </button>
            )}
            {c.level_no < 3 && c.is_active && (
              <button type="button" className="btn btn--ghost btn--small" onClick={() => { setAdding(c); setOpen((s) => new Set(s).add(c.id)); }}>
                + {t(LEVEL_KEY[c.level_no + 1])}
              </button>
            )}
            {c.level_no > 0 && <button type="button" className="btn btn--ghost btn--small" onClick={() => setEditing(c)}>{t('edit')}</button>}
            {c.level_no > 0 && (c.is_active
              ? <button type="button" className="btn btn--ghost btn--small" onClick={() => setActive(c, false)}>{t('catHide')}</button>
              : <button type="button" className="btn btn--ghost btn--small" onClick={() => setActive(c, true)}>{t('catShow')}</button>)}
            {c.level_no > 0 && !fromSource && (
              <button type="button" className="btn btn--danger-ghost btn--small" onClick={() => setDeleting(c)}>{t('catDelete')}</button>
            )}
          </span>
        </div>
        {isOpen && children.length > 0 && <ul className="cat__kids">{children.map((k) => <Node key={k.id} c={k} />)}</ul>}
        {isOpen && children.length === 0 && c.level_no < 3 && <p className="cat__empty muted small">{t('catNothingYet')}</p>}
      </li>
    );
  }

  return (
    <>
      <HubTabs items={HUB.categories} label="catTab" />
      <header className="page__head">
        <h1 className="h1">{t(dept === 2 ? 'catTitleCns' : 'catTitle')}</h1>
        <p className="muted">{t(dept === 2 ? 'catHintCns' : 'catHint')}</p>
      </header>
      {message && <Notice kind="success">{message}</Notice>}
      {(problem || error) && <Notice kind="error">{problem || error}</Notice>}
      <div className="toolbar">
        <label className="check"><input type="checkbox" checked={showHidden} onChange={(e) => setShowHidden(e.target.checked)} /> {t('catShowHidden')}</label>
        <button type="button" className="btn btn--ghost btn--small" onClick={() => setOpen(new Set(all.map((c) => c.id)))}>{t('catOpenAll')}</button>
        <button type="button" className="btn btn--ghost btn--small" onClick={() => setOpen(new Set())}>{t('catCloseAll')}</button>
      </div>

      {loading && !data ? <Spinner /> : roots.length === 0 ? <div className="card"><Empty>{t('catNoRoots')}</Empty></div> : (
        <div className="cat-cols">
          {roots.map((r) => (
            <section key={r.id} className={`card cat-root cat-root--${r.cash_flow_type_id === 1 ? 'in' : 'out'}`}>
              <ul className="cat__kids cat__kids--top"><Node c={r} /></ul>
            </section>
          ))}
        </div>
      )}
      <p className="muted small mt">{t('catNote')}</p>

      {adding && <CatForm dept={dept} parent={adding} onClose={() => setAdding(null)}
                          onSaved={(m) => { setAdding(null); setMessage(m); setProblem(''); reload(); }} />}
      {editing && <CatForm dept={dept} existing={editing} onClose={() => setEditing(null)}
                           onSaved={(m) => { setEditing(null); setMessage(m); setProblem(''); reload(); }} />}
      {deleting && (
        <Drawer title={t('catDeleteTitle', { name: deleting.category_name })} onClose={() => setDeleting(null)}>
          <Notice kind="error">
            {inside(deleting.id) > 0 ? t('catDeleteWithInside', { n: inside(deleting.id) }) : t('catDeleteOne')}
          </Notice>
          <p className="muted small">{t('catDeleteRule')}</p>
          <div className="row drawer__actions">
            <button type="button" className="btn btn--danger" disabled={delBusy} onClick={doDelete}>
              {delBusy ? t('saving') : t('catDeleteYes')}
            </button>
            <button type="button" className="btn btn--ghost" onClick={() => setDeleting(null)}>{t('cancel')}</button>
          </div>
        </Drawer>
      )}
    </>
  );
}

/** Add a child under "parent", or change "existing" (name and order). */
function CatForm({ dept, parent, existing, onClose, onSaved }:
  { dept: 1 | 2; parent?: Cat; existing?: Cat; onClose: () => void; onSaved: (msg: string) => void }) {
  const { t, lang, codeText } = useI18n();
  const { list } = useData();
  const level = existing ? existing.level_no : parent!.level_no + 1;
  // a line made automatically for a course / counsellor takes its name from there
  const nameLocked = Boolean(existing && (existing.content_id != null || existing.linked_person_id != null));
  const [name, setName] = useState(existing?.category_name ?? '');
  const [order, setOrder] = useState(String(existing?.sort_order ?? 0));
  const [auto, setAuto] = useState('');            // level 2, new only: '' | 'c:<content type>' | 'counsellors'
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);

  async function submit(e: FormEvent) {
    e.preventDefault();
    if (!nameLocked && !name.trim()) return setError(codeText('name_required'));
    if (!/^-?\d+$/.test(order.trim())) return setError(t('catOrderNumber'));
    setBusy(true); setError('');
    const r = existing
      ? await callRule('category_update', { p_category_id: existing.id, p_category_name: nameLocked || name.trim() === existing.category_name ? null : name.trim(), p_sort_order: Number(order) })
      : await callRule('category_create', {
          p_parent_id: parent!.id, p_category_name: name.trim(), p_sort_order: Number(order),
          p_auto_fill_content_type_id: auto.startsWith('c:') ? Number(auto.slice(2)) : null, p_auto_fill_counsellors: auto === 'counsellors',
        });
    setBusy(false);
    if (!r.ok) return setError(codeText(r.code, r.msg));
    onSaved(existing ? t('saved') : t('catAdded', { name: name.trim() }));
  }

  return (
    <Drawer title={existing ? t('catEditTitle', { name: existing.category_name }) : t('catAddTitle', { level: t(LEVEL_KEY[level]) })}
            subtitle={parent ? t('catUnder', { name: parent.category_name }) : undefined} onClose={onClose}>
      <form onSubmit={submit} noValidate>
        {error && <Notice kind="error">{error}</Notice>}
        <Field label={t('name') + ' *'} value={name} onChange={(e) => setName(e.target.value)} maxLength={120} autoFocus disabled={nameLocked}
               hint={nameLocked ? t('catNameFromCourse') : undefined} />
        <Field label={t('catOrder')} hint={t('catOrderHint')} value={order} onChange={(e) => setOrder(e.target.value)} inputMode="numeric" dir="ltr" />
        {!existing && level === 2 && (
          <SelectField label={t('catAutoLabel')} hint={t('catAutoHint')} value={auto} onChange={(e) => setAuto(e.target.value)} placeholder={t('catAutoNone')}
                       options={dept === 2 ? [['counsellors', t('catAutoCounsellors')]]
                                 : list('content_types', true).map((x): [string, string] => [`c:${x.id}`, t('catAutoFromType', { type: itemName(x, lang) })])} />
        )}
        <div className="row mt">
          <button className="btn btn--primary" disabled={busy}>{busy ? t('saving') : t('save')}</button>
          <button type="button" className="btn btn--ghost" onClick={onClose}>{t('cancel')}</button>
        </div>
      </form>
    </Drawer>
  );
}

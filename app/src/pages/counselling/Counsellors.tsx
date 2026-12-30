import { useMemo, useState } from 'react';
import { useSearchParams } from 'react-router-dom';
import { supabase } from '../../lib/supabase';
import { useLoad } from '../../lib/data';
import { Chip, Empty, Notice, SearchBox, Spinner } from '../../components/ui';
import { Icon, icons } from '../../components/Layout';
import { CounsellorDetail } from './CounsellorDetail';
import { CounsellorForm } from './CounsellorForm';
import { CnsAvatar, CounsellingTabs, downloadCsv, useL, type CnsTherapist, type Msg } from './common';

/** The centre's counsellors: their files, prices, slots and apologies. */
export function Counsellors() {
  const { L, f } = useL();
  const [q, setQ] = useState('');
  const [filter, setFilter] = useState<'active' | 'inactive' | 'archived'>('active');
  const [sp] = useSearchParams();
  const [open, setOpen] = useState<string | null>(sp.get('file'));
  const [adding, setAdding] = useState(false);
  const [msg, setMsg] = useState<Msg>(null);

  const { data, loading, error, reload } = useLoad(async () => {
    const r = await supabase.from('cns_therapists').select('*').order('full_name');
    return { rows: (r.data as CnsTherapist[]) ?? [], loadError: r.error?.message ?? '' };
  }, []);

  const rows = useMemo(() => (data?.rows ?? []).filter((t) => {
    if (filter === 'archived') return !!t.archived_at;
    if (filter === 'active') return t.is_active && !t.archived_at;
    return !t.is_active && !t.archived_at;
  }).filter((t) => !q.trim() || `${t.full_name} ${t.phone ?? ''}`.toLowerCase().includes(q.trim().toLowerCase())), [data, q, filter]);

  return (
    <>
      <CounsellingTabs />
      <header className="page__head page__head--row page__head--line">
        <div>
          <h1 className="h1">{L('المشيرين', 'Counsellors')}</h1>
          <p className="muted">{L('لكل مشير ملف: أسعاره ومواعيده واستثناءاته واعتذاراته وحسابه مع المركز.',
                                   'Each counsellor has a file: prices, slots, exceptions, apologies and the account with the centre.')}</p>
        </div>
        <span className="row" style={{ gap: 6 }}>
          <button className="btn btn--ghost btn--small" onClick={() => downloadCsv('counsellors.csv',
            [L('الاسم', 'Name'), L('الموبايل', 'Mobile'), L('فردي', 'Individual'), L('زوجي', 'Couple'), L('النسبة', 'Share'),
             L('مواعيد', 'Slots'), L('جلسات', 'Attended'), L('قادم', 'Upcoming'), L('نشط', 'Active')],
            rows.map((t) => [t.full_name, t.phone ?? '', t.price_individual ?? '', t.price_couple ?? '', t.share_percent ?? '',
              t.slots_count, t.sessions_attended, t.upcoming_count, t.is_active ? 'نعم' : 'لا']))}>
            {L('CSV', 'CSV')}</button>
        </span>
      </header>

      {(error || data?.loadError) && <Notice kind="error">{error || data?.loadError}</Notice>}
      {msg && <Notice kind={msg.kind}>{msg.text}</Notice>}

      <div className="cns-search">
        <SearchBox value={q} onChange={setQ} placeholder={L('ابحث بالاسم أو الموبايل', 'Search by name or mobile')} />
      </div>
      <div className="cns-chips">
        {([['active', L('النشطون', 'Active')], ['inactive', L('غير النشطين', 'Inactive')], ['archived', L('المؤرشفون', 'Archived')]] as const).map(([k, label]) => (
          <button key={k} type="button" className={`cns-chip${filter === k ? ' is-on' : ''}`} onClick={() => setFilter(k)}>
            {label} <span>({f.number((data?.rows ?? []).filter((t) => k === 'archived' ? !!t.archived_at
              : k === 'active' ? t.is_active && !t.archived_at : !t.is_active && !t.archived_at).length)})</span>
          </button>
        ))}
      </div>
      <button className="btn btn--primary cns-add" onClick={() => setAdding(true)}>
        <Icon d={icons.group} size={16} /> {L('إضافة مشير', 'Add counsellor')}
      </button>

      {loading && !data ? <div className="pad"><Spinner /></div> : rows.length === 0 ? <Empty>{L('مفيش مشيرين', 'No counsellors')}</Empty> : (
        <div className="cns-cards">
          {rows.map((t) => (
            <article key={t.therapist_id} className="cns-card">
              <header className="cns-card__head">
                <CnsAvatar path={t.photo_path} name={t.full_name} size={44} />
                <div className="cns-card__who">
                  <b>{t.full_name}</b>
                  <span className="muted">{t.specialty || (t.phone ?? '')}</span>
                </div>
                {!t.is_active && <Chip tone="grey">{L('موقوف', 'Inactive')}</Chip>}
              </header>
              {t.description && <p className="cns-card__desc">{t.description}</p>}
              <div className="cns-card__chips">
                <span className="chip chip--blue">
                  {t.accepts_individual && t.accepts_couple ? L('فردية وزوجية', 'Individual and couple')
                    : t.accepts_couple ? L('زوجية فقط', 'Couple only') : L('فردية فقط', 'Individual only')}
                </span>
                {t.married_only && <span className="chip chip--amber">{L('متزوجين فقط', 'Married only')}</span>}
                {/* a type they take with no price saved: the booking screens drop them for that type */}
                {t.accepts_individual && t.price_individual == null && (
                  <span className="chip chip--amber">{L('بدون سعر فردي', 'No individual price')}</span>)}
                {t.accepts_couple && t.price_couple == null && (
                  <span className="chip chip--amber">{L('بدون سعر زوجي', 'No couple price')}</span>)}
              </div>
              <dl className="cns-card__rows">
                <div><dt>{L('فردي', 'Individual')}</dt><dd>{t.price_individual != null ? f.money(t.price_individual) : '—'}</dd></div>
                <div><dt>{L('زوجي', 'Couple')}</dt><dd>{t.price_couple != null ? f.money(t.price_couple) : '—'}</dd></div>
                <div><dt>{L('نسبة المشير', 'Counsellor share')}</dt><dd>{t.share_percent != null ? `${t.share_percent}%` : '—'}</dd></div>
                <div><dt>{L('جلسات / قادم', 'Attended / upcoming')}</dt><dd><span dir="ltr">{f.number(t.sessions_attended)} / {f.number(t.upcoming_count)}</span></dd></div>
              </dl>
              <button type="button" className="cns-card__more" onClick={() => setOpen(t.therapist_id)}>{L('عرض التفاصيل ←', 'Open the file →')}</button>
            </article>
          ))}
        </div>
      )}

      {open && <CounsellorDetail therapistId={open} onClose={() => setOpen(null)} onChanged={async (m) => { setMsg(m); await reload(); }} />}
      {adding && <CounsellorForm onClose={() => setAdding(false)} onSaved={async () => { setMsg({ kind: 'success', text: L('اتضاف المشير.', 'Counsellor added.') }); setAdding(false); await reload(); }} />}
    </>
  );
}

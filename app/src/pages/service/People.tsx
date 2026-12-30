import { useEffect, useState } from 'react';
import { Link, useLocation, useNavigate } from 'react-router-dom';
import { supabase } from '../../lib/supabase';
import { personSearch, rows, useFormat, useLoad } from '../../lib/data';
import { useAuth } from '../../lib/auth';
import { useI18n } from '../../lib/i18n';
import { Avatar, Chip, Empty, Notice, SearchBox, Spinner, useDebounced } from '../../components/ui';
import { Icon, icons } from '../../components/Layout';
import { PersonForm } from './PersonForm';
import { PersonDelete } from './PersonDelete';
import { ServiceTabs, type PersonRow } from './common';

const PAGE = 50;

export function People() {
  const { t } = useI18n();
  const { me } = useAuth();
  const f = useFormat();
  const nav = useNavigate();
  const loc = useLocation();
  const [q, setQ] = useState('');
  const [showInactive, setShowInactive] = useState(false);
  const [adding, setAdding] = useState(false);
  const [deleting, setDeleting] = useState<PersonRow | null>(null);
  // the message of a screen we came back from (a person was deleted)
  const [message, setMessage] = useState<string>((loc.state as { message?: string } | null)?.message ?? '');
  const dq = useDebounced(q);

  useEffect(() => {
    if ((loc.state as { message?: string } | null)?.message) nav('.', { replace: true, state: null });
  }, [loc.state, nav]);

  const { data, loading, error, reload } = useLoad(async () => {
    let query = supabase.from('person_directory').select('*', { count: 'exact' }).order('created_at', { ascending: false }).limit(PAGE);
    if (dq.trim()) {
      query = query.or(personSearch(dq, true)).order('full_name');
    }
    if (!showInactive) query = query.eq('is_active', true);
    const r = await query;
    return { list: rows<PersonRow[]>(r), count: r.count ?? 0 };
  }, [dq, showInactive]);

  return (
    <>
      <ServiceTabs />
      <header className="page__head page__head--row page__head--line">
        <div>
          <h1 className="h1">{t('people')}</h1>
          <p className="muted">{t('peopleHint')}</p>
        </div>
        <button className="btn btn--primary btn--small" onClick={() => setAdding(true)}><Icon d={icons.userPlus} size={17} /> {t('addPerson')}</button>
      </header>

      {error && <Notice kind="error">{error}</Notice>}
      {message && <Notice kind="success">{message}</Notice>}
      <div className="card card--flush">
        <div className="card-bar">
          <SearchBox value={q} onChange={setQ} placeholder={t('searchPeople')} />
          <button type="button" className={`pill-toggle${showInactive ? ' is-on' : ''}`} aria-pressed={showInactive} onClick={() => setShowInactive(!showInactive)}>
            <span className="pill-toggle__dot" aria-hidden="true" /> {t('showInactive')}
          </button>
        </div>
        {loading && !data ? <div className="pad"><Spinner /></div> : (data?.list.length ?? 0) === 0 ? <Empty>{dq ? t('noMatches') : t('noPeopleYet')}</Empty> : (
          <table className="table">
            <thead>
              <tr><th>{t('name')}</th><th>{t('code')}</th><th>{t('mobile')}</th><th className="hide-sm">{t('age')}</th><th className="hide-sm">{t('added')}</th><th /></tr>
            </thead>
            <tbody>
              {data!.list.map((p) => (
                <tr key={p.person_id} className="table__link" onClick={() => nav(`/service/people/${p.person_id}`)}>
                  <td>
                    <span className="who">
                      <Avatar name={p.full_name} />
                      <span>
                        <Link to={`/service/people/${p.person_id}`} className="strong" onClick={(e) => e.stopPropagation()}>{p.full_name}</Link>
                        {!p.is_active && <> <Chip tone="grey">{t('inactive')}</Chip></>}
                        {p.is_dependent && <span className="muted small who__sub">{t('childOf', { name: p.guardian_name ?? '' })}</span>}
                      </span>
                    </span>
                  </td>
                  <td><span className="code-tag">{p.person_code}</span></td>
                  <td>{p.contact_mobile ? <span className="phone-cell"><Icon d={icons.phone} size={14} /><bdi className="mono">{p.contact_mobile}</bdi></span> : '—'}</td>
                  <td className="hide-sm">{p.age_years ?? '—'}</td>
                  <td className="hide-sm muted small">{f.date(p.created_at)}</td>
                  <td className="row" style={{ justifyContent: 'flex-end' }}>
                    {me?.is_manager && (
                      <button type="button" className="btn btn--danger-ghost btn--small"
                              onClick={(e) => { e.stopPropagation(); setDeleting(p); }}>{t('delete')}</button>
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>
      {data && data.count > PAGE && <p className="muted small">{t('showingFirst', { n: PAGE, total: data.count })}</p>}

      {adding && <PersonForm onClose={() => setAdding(false)} onSaved={(id) => { setAdding(false); nav(`/service/people/${id}`); }} />}
      {deleting && (
        <PersonDelete personId={deleting.person_id} personName={deleting.full_name}
                      onClose={() => setDeleting(null)}
                      onDeleted={(m) => { setDeleting(null); setMessage(m); reload(); }}
                      onChanged={(m) => { setDeleting(null); setMessage(m); reload(); }} />
      )}
    </>
  );
}

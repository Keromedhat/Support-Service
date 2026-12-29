import { Link, Navigate } from 'react-router-dom';
import { isCombinedViewer, partsOf, useAuth, type Part } from '../lib/auth';
import { useI18n } from '../lib/i18n';
import { Icon, partInfo } from '../components/Layout';
import { Notice } from '../components/ui';

export function Home() {
  const { me } = useAuth();
  const { t } = useI18n();
  if (isCombinedViewer(me) || me?.is_manager) return <Navigate to="/managers/dashboard/combined" replace />;
  const parts = partsOf(me);
  // Signing in goes straight to the work: the centre's dashboard for a counselling account (and for an
  // account that holds both parts), the service dashboard for a service-only account. The picker below
  // stays for the accounts that have no single section to open.
  if (parts.includes('Counselling')) return <Navigate to="/counselling/dashboard" replace />;
  if (parts.includes('Service')) return <Navigate to="/service/dashboard" replace />;
  const first = (me?.full_name ?? '').split(' ')[0];

  return (
    <>
      <header className="page__head">
        <h1 className="h1">{t('hello', { name: first })}</h1>
        <p className="muted">{t('homeHint')}</p>
      </header>
      {parts.length === 0 && <Notice kind="info">{t('noParts')}</Notice>}
      <div className="tiles">
        {parts.map((p) => (
          <Link key={p} to={partInfo[p].path} className={`tile tile--${p.toLowerCase()}`}>
            <span className="tile__icon"><Icon d={partInfo[p].icon} size={26} /></span>
            <span className="tile__title">{t(partInfo[p].title)}</span>
            <span className="tile__hint">{t(partInfo[p].hint)}</span>
            <span className="tile__go">{t('open')} <span className="flip">→</span></span>
          </Link>
        ))}
      </div>
    </>
  );
}

/** Temporary page for the parts that come in the next steps. */
export function PartSoon({ part }: { part: Part }) {
  const { t } = useI18n();
  return (
    <>
      <header className="page__head">
        <h1 className="h1">{t(partInfo[part].title)}</h1>
        <p className="muted">{t(partInfo[part].hint)}</p>
      </header>
      <div className="card empty">
        <span className="empty__icon"><Icon d={partInfo[part].icon} size={34} /></span>
        <p>{t('comingSoon')}</p>
        <Link to="/" className="btn btn--ghost">{t('backHome')}</Link>
      </div>
    </>
  );
}

export function NotFound() {
  const { t } = useI18n();
  return (
    <div className="card empty">
      <p>{t('notFound')}</p>
      <Link to="/" className="btn btn--ghost">{t('backHome')}</Link>
    </div>
  );
}

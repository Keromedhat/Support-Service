import { createContext, useContext, useEffect, useState, type ReactNode } from 'react';
import { NavLink, Outlet, useLocation } from 'react-router-dom';
import { useI18n } from '../../../lib/i18n';
import { exportDashboardExcel, exportDashboardHtml } from './export';
import { HubTabs, HUB } from '../../../components/hub';

/** The two downloads belong to the whole report, not to one page, so the frame owns them and every
 *  page puts them at the end of its own toolbar row (DashBar). */
type DashTools = { exporting: boolean; excel: () => void; html: () => Promise<void> };
const Tools = createContext<DashTools | null>(null);

/** The dashboard "report": a grey canvas with the pages as tabs at the top (like Power BI). */
export function DashFrame() {
  const { pathname } = useLocation();
  useEffect(() => { window.scrollTo(0, 0); }, [pathname]);   // a new page opens at the top
  // the report fills the screen between the managers' top bar and the page tabs (no page scrolling)
  const [top, setTop] = useState(0);
  const [exporting, setExporting] = useState(false);
  useEffect(() => {
    const bar = document.querySelector('.mtop');          // the managers' top bar
    const measure = () => setTop(Math.round(bar?.getBoundingClientRect().bottom ?? 0));
    measure();
    const ro = bar ? new ResizeObserver(measure) : null;
    if (bar && ro) ro.observe(bar);
    window.addEventListener('resize', measure);
    return () => { ro?.disconnect(); window.removeEventListener('resize', measure); };
  }, []);

  const tools: DashTools = {
    exporting,
    excel: () => { exportDashboardExcel(); },
    html: async () => { setExporting(true); try { await exportDashboardHtml(); } finally { setExporting(false); } },
  };

  return (
    <Tools.Provider value={tools}>
      <div className="bi"
           style={{ ['--bi-top' as string]: `${top}px`, ['--bi-inline' as string]: 'var(--sidebar)' }}>
        <HubTabs items={HUB.dash} label="dashPages" />
        <Outlet />
      </div>
    </Tools.Provider>
  );
}

/** The toolbar of one dashboard, one single row: the page title on the right, then the page's own
 *  filters, then the two downloads on the left. On a narrow screen the row wraps instead of squeezing. */
export function DashBar({ title, sub, children }:
  { title: ReactNode; sub?: ReactNode; children?: ReactNode }) {
  const { t } = useI18n();
  const tools = useContext(Tools);
  return (
    <header className="bi-head">
      <div className="bi-head__lead">
        <h1 className="bi-head__title" title={typeof sub === 'string' ? sub : undefined}>{title}</h1>
        {sub ? <p className="bi-head__sub">{sub}</p> : null}
      </div>
      <div className="bi-head__bar">
        {children}
        {tools ? (
          <div className="bi-tools">
            <button type="button" className="bi-tool" disabled={tools.exporting} onClick={tools.excel}>
              <span aria-hidden>↓</span>{t('dashExportXls')}
            </button>
            <button type="button" className="bi-tool" disabled={tools.exporting} onClick={() => void tools.html()}>
              <span aria-hidden>↓</span>{t('dashExportHtml')}
            </button>
          </div>
        ) : null}
      </div>
    </header>
  );
}

export const monthShort = (m: number, lang: string) =>
  new Date(2000, m - 1, 1).toLocaleDateString(lang === 'ar' ? 'ar-EG' : 'en-GB', { month: 'short' });

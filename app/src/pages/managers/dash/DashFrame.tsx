import { useEffect, useState } from 'react';
import { NavLink, Outlet, useLocation } from 'react-router-dom';
import { useI18n } from '../../../lib/i18n';
import { exportDashboardExcel, exportDashboardHtml } from './export';
import { HubTabs, HUB } from '../../../components/hub';

/** The dashboard "report": a grey canvas with the pages as tabs at the bottom (like Power BI). */
export function DashFrame() {
  const { t } = useI18n();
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
  return (
    <div className="bi"
         style={{ ['--bi-top' as string]: `${top}px`, ['--bi-inline' as string]: 'var(--sidebar)' }}>
      <HubTabs items={HUB.dash} label="dashPages" />
      <div className="bi-tools">
        <button type="button" className="bi-tool" disabled={exporting} onClick={() => exportDashboardExcel()}>
          <span aria-hidden>↓</span>{t('dashExportXls')}
        </button>
        <button type="button" className="bi-tool" disabled={exporting}
                onClick={async () => { setExporting(true); try { await exportDashboardHtml(); } finally { setExporting(false); } }}>
          <span aria-hidden>↓</span>{t('dashExportHtml')}
        </button>
      </div>
      <Outlet />

    </div>
  );
}


export const monthShort = (m: number, lang: string) =>
  new Date(2000, m - 1, 1).toLocaleDateString(lang === 'ar' ? 'ar-EG' : 'en-GB', { month: 'short' });

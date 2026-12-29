import { useState } from 'react';
import { NavLink, Outlet, useLocation } from 'react-router-dom';
import { isCombinedViewer, partsOf, useAuth, type Part } from '../lib/auth';
import { useI18n, type TextKey } from '../lib/i18n';
import { Brand, LanguageButton } from './ui';

export const partInfo: Record<Part, { path: string; title: TextKey; hint: TextKey; icon: string }> = {
  Service:     { path: '/service',     title: 'partService',     hint: 'partServiceHint',     icon: 'M4 20v-1a6 6 0 0 1 12 0v1M10 11a4 4 0 1 0 0-8 4 4 0 0 0 0 8zM17 11a3 3 0 1 0 0-6M20 20v-1a5 5 0 0 0-3-4.6' },
  Counselling: { path: '/counselling', title: 'partCounselling', hint: 'partCounsellingHint', icon: 'M21 12a8 8 0 0 1-11.6 7.1L4 20l1-4.6A8 8 0 1 1 21 12zM8.5 12h.01M12 12h.01M15.5 12h.01' },
  Manager:     { path: '/managers',    title: 'partManagers',    hint: 'partManagersHint',    icon: 'M12 3l8 3v6c0 4.5-3.4 8.3-8 9-4.6-.7-8-4.5-8-9V6l8-3zM9 12l2 2 4-4' },
  Pages:       { path: '/pages',       title: 'partPages',       hint: 'partPagesHint',       icon: 'M3 5h18v14H3zM3 9h18M7 13h5M7 16h8M15 13h3' },
};

export function Icon({ d, size = 20 }: { d: string; size?: number }) {
  return (
    <svg width={size} height={size} viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8"
         strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d={d} /></svg>
  );
}

const homeIcon = 'M3 11l9-7 9 7M5 10v10h5v-6h4v6h5V10';
const keyIcon = 'M15 7a4 4 0 1 1-3.9 4.9L4 19v-3h3v-3h3l1.1-1.1A4 4 0 0 1 15 7zM16 9h.01';
const outIcon = 'M15 4h3a2 2 0 0 1 2 2v12a2 2 0 0 1-2 2h-3M10 16l4-4-4-4M14 12H4';
export const icons = {
  courses: 'M4 5a2 2 0 0 1 2-2h12v16H6a2 2 0 0 0-2 2V5zM4 19a2 2 0 0 1 2-2h12M8 7h6',
  people: 'M4 20v-1a6 6 0 0 1 12 0v1M10 11a4 4 0 1 0 0-8 4 4 0 0 0 0 8z',
  cash: 'M3 7h18v10H3zM12 9.5a2.5 2.5 0 1 0 0 5 2.5 2.5 0 0 0 0-5zM6 10v4M18 10v4',
  rounds: 'M4 6h16M4 12h16M4 18h10',
  receipts: 'M6 3h12v18l-3-2-3 2-3-2-3 2V3zM9 8h6M9 12h6',
  dashboard: 'M4 20V10M10 20V4M16 20v-7M22 20H2',
  targets: 'M12 21a9 9 0 1 0 0-18 9 9 0 0 0 0 18zM12 16a4 4 0 1 0 0-8 4 4 0 0 0 0 8zM12 12h.01',
  staff: 'M12 11a4 4 0 1 0 0-8 4 4 0 0 0 0 8zM4 21v-1a8 8 0 0 1 16 0v1',
  permissions: 'M12 3l7 3v5c0 4.2-2.9 8-7 10-4.1-2-7-5.8-7-10V6l7-3zM12 8v4M12 15.5v.5',
  categories: 'M4 5h6v4H4zM14 5h6v4h-6zM4 15h6v4H4zM7 9v6M10 7h4M17 9v3h-6',
  calendar: 'M4 6h16v14H4zM4 10h16M8 3v4M16 3v4',
  phone: 'M5 4h4l2 5-2.5 1.5a11 11 0 0 0 5 5L15 13l5 2v4a2 2 0 0 1-2 2A16 16 0 0 1 3 6a2 2 0 0 1 2-2z',
  clipboard: 'M9 4h6v3H9zM7 5H5v16h14V5h-2M9 13l2 2 4-4',
  wallet: 'M4 7h16v12H4zM4 7l2-3h12l2 3M16 13h.01',
  money: 'M3 7h18v10H3zM12 9.5a2.5 2.5 0 1 0 0 5 2.5 2.5 0 0 0 0-5z',
  edit: 'M4 20h4L19 9l-4-4L4 16v4zM13 7l4 4',
  userPlus: 'M3 20v-1a6 6 0 0 1 12 0v1M9 11a4 4 0 1 0 0-8 4 4 0 0 0 0 8zM19 8v6M16 11h6',
  sheet: 'M4 4h16v16H4zM4 9h16M4 14h16M10 4v16',
  user: 'M12 11a4 4 0 1 0 0-8 4 4 0 0 0 0 8zM5 21v-1a7 7 0 0 1 14 0v1',
  group: 'M3 20v-1a5 5 0 0 1 10 0v1M8 11a3.5 3.5 0 1 0 0-7 3.5 3.5 0 0 0 0 7zM14 20v-1a5 5 0 0 1 7-4.6M17 11a3 3 0 1 0 0-6',
  checkCircle: 'M12 21a9 9 0 1 0 0-18 9 9 0 0 0 0 18zM8 12l3 3 5-6',
  info: 'M12 21a9 9 0 1 0 0-18 9 9 0 0 0 0 18zM12 11v5M12 8h.01',
  flag: 'M5 21V4M5 4h11l-2 4 2 4H5',
  send: 'M4 12l16-8-6 16-2-6-8-2z',
};

/** The part of the website we are in (for the colour and the menu). */
export function usePart(): Part | null {
  const p = useLocation().pathname;
  if (p.startsWith('/service')) return 'Service';
  if (p.startsWith('/counselling')) return 'Counselling';
  if (p.startsWith('/managers')) return 'Manager';
  if (p.startsWith('/pages')) return 'Pages';
  return null;
}

/** The pages of each part, shown in the menu. */
const partPages: Record<Part, { to: string; label: TextKey; icon: string }[]> = {
  Service: [
    { to: '/service/dashboard', label: 'navServiceDash', icon: icons.dashboard },
    { to: '/service/applications', label: 'navApplicationsService', icon: icons.clipboard },
    { to: '/service/courses', label: 'coursesTitle', icon: icons.courses },
    { to: '/service/people', label: 'people', icon: icons.people },
    { to: '/service/cash', label: 'cashTab', icon: icons.cash },
  ],
  Counselling: [
    { to: '/counselling/dashboard', label: 'dashPageCentre', icon: icons.dashboard },
    { to: '/counselling/applications', label: 'navApplicationsCounselling', icon: icons.clipboard },
    { to: '/counselling', label: 'cnsHome', icon: homeIcon },
    { to: '/counselling/combined', label: 'dashPageCombined', icon: icons.dashboard },
    { to: '/counselling/sessions', label: 'cnsSessions', icon: icons.calendar },
    { to: '/counselling/beneficiaries', label: 'cnsBeneficiaries', icon: icons.people },
    { to: '/counselling/counsellors', label: 'cnsCounsellors', icon: icons.group },
    { to: '/counselling/violations', label: 'cnsViolations', icon: icons.info },
    { to: '/counselling/money', label: 'cnsCash', icon: icons.cash },
    { to: '/counselling/settlements', label: 'cnsSettlements', icon: icons.wallet },
    { to: '/counselling/reports', label: 'cnsReports', icon: icons.dashboard },
    { to: '/counselling/activity', label: 'cnsActivity', icon: icons.clipboard },
    { to: '/counselling/archive', label: 'cnsArchive', icon: icons.clipboard },
  ],
  // receptionists with the "add / edit courses" permission (managers have these in the Managers part)
  Pages: [
    { to: '/pages/courses', label: 'courses', icon: icons.courses },
    { to: '/pages/rounds', label: 'allRounds', icon: icons.rounds },
  ],
  Manager: [
    { to: '/managers/dashboard/combined', label: 'dashPageCombined', icon: icons.targets },
    { to: '/managers/applications', label: 'navApplicationsManager', icon: icons.clipboard },
    { to: '/managers/dashboard/courses', label: 'dashPageCourses', icon: icons.dashboard },
    { to: '/managers/dashboard/centre', label: 'dashPageCentre', icon: icons.dashboard },
    { to: '/managers/courses', label: 'courses', icon: icons.courses },
    { to: '/managers/rounds', label: 'allRounds', icon: icons.rounds },
    { to: '/managers/payments', label: 'paymentsTab', icon: icons.receipts },
    { to: '/managers/discounts', label: 'discountRequests', icon: icons.targets },
    { to: '/managers/categories', label: 'catTab', icon: icons.categories },
    { to: '/managers/categories-counselling', label: 'catTabCns', icon: icons.categories },
    { to: '/managers/targets', label: 'tgtTab', icon: icons.targets },
    { to: '/managers/staff', label: 'staffTab', icon: icons.staff },
    { to: '/managers/permissions', label: 'permTab', icon: icons.permissions },
  ],
};

/** What a combined account (not a manager) sees, and nothing else: the three dashboards and the accounts. */
const combinedNav: { to: string; label?: TextKey; text?: string; icon: string }[] = [
  { to: '/managers/dashboard/combined', label: 'navCombined', icon: icons.targets },
  { to: '/managers/dashboard/courses', label: 'navService', icon: icons.dashboard },
  { to: '/managers/dashboard/centre', label: 'navCentre', icon: icons.dashboard },
  { to: '/managers/staff', label: 'staffTab', icon: icons.staff },
];

/** Every screen a manager may open, in the four sections he asked for. A path listed here is a path
 *  that already exists: nothing is left out, so nothing becomes unreachable by moving it into a section. */
const MANAGER_GROUPS: { title: TextKey; paths: string[] }[] = [
  { title: 'navGroupOverview', paths: ['/managers/dashboard/combined', '/managers/applications'] },
  { title: 'navGroupSupport', paths: [
    '/counselling/dashboard', '/managers/dashboard/centre', '/counselling', '/counselling/sessions', '/counselling/applications',
    '/counselling/beneficiaries', '/counselling/counsellors', '/counselling/violations', '/counselling/money',
    '/counselling/settlements', '/counselling/reports', '/counselling/activity', '/counselling/archive',
    '/counselling/combined',
  ] },
  { title: 'navGroupService', paths: [
    '/service/dashboard', '/service/applications', '/service/courses', '/service/people', '/service/cash', '/service/book',
    '/managers/dashboard/courses', '/managers/courses', '/managers/rounds', '/managers/payments',
    '/managers/discounts', '/managers/categories', '/managers/categories-counselling', '/managers/targets',
    '/pages/courses', '/pages/rounds',
  ] },
  { title: 'navGroupStaff', paths: ['/managers/staff', '/managers/permissions'] },
];

/** Look a path up in the part menus so its label and icon stay the same everywhere. */
function findPage(to: string): { to: string; label: TextKey; icon: string } | null {
  // "new booking" is added to the Service menu only for an account that may take bookings, so it is not in partPages
  if (to === '/service/book') return { to, label: 'navBook' as TextKey, icon: icons.clipboard };
  // the manager's own centre summary sits next to the centre app's dashboard, so it needs its own name
  if (to === '/managers/dashboard/centre') return { to, label: 'navCentreSummary' as TextKey, icon: icons.dashboard };
  for (const list of [partPages.Service, partPages.Counselling, partPages.Manager, partPages.Pages]) {
    const hit = list.find((x) => x.to === to);
    if (hit) return hit;
  }
  return null;
}

/** The manager's menu: the four sections, each with the screens that belong to it. */
function managerGroups(me: { can_book_course?: boolean } | null) {
  return MANAGER_GROUPS.map((g) => ({
    title: g.title,
    items: g.paths
      .filter((to) => to !== '/service/book' || Boolean(me?.can_book_course))
      .map(findPage)
      .filter((x): x is { to: string; label: TextKey; icon: string } => x != null),
  }));
}

/** The frame of every signed-in page: one side menu with every screen the account may open.
 *  A combined receptionist (not a manager) gets the three dashboards and the accounts list only. */
export function Layout() {
  const part = usePart();
  const { me } = useAuth();
  // the combined account keeps its four links; a manager gets the four sections
  if (isCombinedViewer(me)) return <SideFrame part="Manager" items={combinedNav} />;
  if (me?.is_manager) return <SideFrame part={part} groups={managerGroups(me)} />;
  return <SideFrame part={part} />;
}

/** items: the menu, when it is not a part's own menu (the combined receptionist, the manager).
 *  label = a text key (translated); text = the words to show as they are. */
function SideFrame({ part, groups, items }: { part: Part | null; groups?: { title: TextKey; items: { to: string; label: TextKey; icon: string }[] }[]; items?: { to: string; icon: string; label?: TextKey; text?: string }[] }) {
  const { me, signOut } = useAuth();
  const { t, lang } = useI18n();
  const [open, setOpen] = useState(false);
  const loc = useLocation();
  const parts = partsOf(me);
  const level = me?.is_manager ? t('roleManager') : me?.is_instructor && !me.can_use_service_app && !me.can_use_counselling_app ? t('roleInstructor') : t('roleReceptionist');
  // Course pages part: the course pages for receptionists with the courses or rounds switch (managers have them in Managers)
  // Every part keeps its items open in the menu: the centre's screens are one click away, with no need to open the part first.
  const pagesFor = (p: Part) => {
    if (items) return [];
    // a manager sees both course-page screens; a receptionist only the one the switch opens for them
    if (p === 'Pages') {
      if (!me) return [];
      if (me.is_manager) return partPages.Pages;
      return partPages.Pages.filter((x) => (x.to === '/pages/rounds' ? me.can_manage_rounds ?? me.can_manage_courses : me.can_manage_courses || me.can_manage_rounds));
    }
    if (p === 'Counselling') return partPages.Counselling.filter((x) => x.to !== '/counselling/combined' || Boolean(me?.is_manager));
    if (p === 'Service') {
      return [
        ...partPages.Service,
        ...(me?.can_book_course ? [{ to: '/service/book', label: 'navBook' as TextKey, icon: icons.clipboard }] : []),
      ];
    }
    return partPages[p] ?? [];
  };

  return (
    <div className={`shell${open ? ' shell--menu-open' : ''}`} data-part={(part ?? 'home').toLowerCase()}>
      <header className="topbar">
        <button type="button" className="topbar__menu" onClick={() => setOpen(!open)} aria-expanded={open} aria-label={t('menu')}>
          <Icon d="M4 6h16M4 12h16M4 18h16" />
        </button>
        <Brand size={30} light />
        {part && !items && <span className="topbar__part">{t(partInfo[part].title)}</span>}
      </header>

      <aside className="sidebar" onClick={(e) => { if ((e.target as HTMLElement).closest('a')) setOpen(false); }}>
        <div className="sidebar__brand"><Brand size={38} light /></div>
        <nav className="sidebar__nav">
          {groups ? groups.map((g) => (
            <div className="sidebar__group" key={g.title}>
              <div className="sidebar__title">{t(g.title)}</div>
              {g.items.map((x) => (
                <NavLink key={x.to} to={x.to} end={x.to === '/counselling'} className="navlink">
                  <Icon d={x.icon} />{t(x.label)}
                </NavLink>
              ))}
            </div>
          )) : items ? items.map((x) => (
            <NavLink key={x.to} to={x.to} className="navlink"><Icon d={x.icon} />{x.text ?? (x.label ? t(x.label) : '')}</NavLink>
          )) : (
          <>
          {/* No home link and no part headers: every screen of every part the user can open is one
              flat list, so nothing has to be opened first. */}
          {parts.map((p) => (
            <div key={p} className="sidebar__group">
              {pagesFor(p).map((x) => (
                <NavLink key={x.to} to={x.to} end={x.to === '/counselling'} className="navlink">
                  <Icon d={x.icon} />{t(x.label)}
                </NavLink>
              ))}
            </div>
          ))}
          </>
          )}
        </nav>
        <div className="sidebar__foot">
          <div className="me">
            <div className="me__avatar" aria-hidden="true">{(me?.full_name ?? '?').trim().charAt(0).toUpperCase()}</div>
            <div className="me__text">
              <div className="me__name">{me?.full_name}</div>
              <div className="me__level">{lang === 'ar' && me?.user_level_ar && level !== t('roleInstructor') ? me.user_level_ar : level} · {me?.username}</div>
            </div>
          </div>
          <NavLink to="/change-password" className="navlink navlink--small"><Icon d={keyIcon} size={18} />{t('changePassword')}</NavLink>
          <button type="button" className="navlink navlink--small navlink--button" onClick={signOut}><Icon d={outIcon} size={18} />{t('signOut')}</button>
          <div className="sidebar__lang"><LanguageButton light /></div>
        </div>
      </aside>
      <div className="scrim" onClick={() => setOpen(false)} />

      <main className="page" key={loc.pathname}>
        <Outlet />
      </main>
    </div>
  );
}


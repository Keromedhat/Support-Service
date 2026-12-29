import '@fontsource/ibm-plex-sans-arabic/400.css';
import '@fontsource/ibm-plex-sans-arabic/500.css';
import '@fontsource/ibm-plex-sans-arabic/600.css';
import '@fontsource/ibm-plex-sans-arabic/700.css';
import { StrictMode, type ReactNode } from 'react';
import { createRoot } from 'react-dom/client';
import { BrowserRouter, Navigate, Route, Routes } from 'react-router-dom';
import { AuthProvider, isCombinedViewer, partsOf, useAuth, type Part } from './lib/auth';
import { AskProvider } from './components/prompt';
import { I18nProvider, useI18n } from './lib/i18n';
import { DataProvider } from './lib/data';
import { People } from './pages/service/People';
import { PersonPage } from './pages/service/PersonPage';
import { Rounds } from './pages/service/Rounds';
import { RoundPage } from './pages/service/RoundPage';
import { Courses } from './pages/managers/Courses';
import { CoursesView } from './pages/service/CoursesView';
import { CoursePage } from './pages/managers/CoursePage';
import { CashBook } from './pages/service/CashBook';
import { NewBooking } from './pages/service/NewBooking';
import { Payments } from './pages/managers/Payments';
import { Discounts } from './pages/managers/Discounts';
import { ReceiptPage } from './pages/managers/ReceiptPage';
import { Staff } from './pages/managers/Staff';
import { Permissions } from './pages/managers/Permissions';
import { Categories } from './pages/managers/Categories';
import { Layout } from './components/Layout';
import { Spinner } from './components/ui';
import { SignIn } from './pages/SignIn';
import { ForgotPassword } from './pages/ForgotPassword';
import { useLocation } from 'react-router-dom';
import { ResetPassword } from './pages/ResetPassword';
import { ChangePassword } from './pages/ChangePassword';
import { Home, NotFound, PartSoon } from './pages/Home';
import { ServiceHome } from './pages/service/ServiceHome';
import { DashFrame } from './pages/managers/dash/DashFrame';
import { DashTargets } from './pages/managers/dash/DashTargets';
import { Targets } from './pages/managers/Targets';
import { DashCourses } from './pages/managers/dash/DashCourses';
import { DashMoney } from './pages/managers/dash/DashMoney';
import { CoursePages } from './pages/coursesite/CoursePages';
import { Beneficiaries } from './pages/counselling/Beneficiaries';
import { Counsellors } from './pages/counselling/Counsellors';
import { WaitingList } from './pages/counselling/WaitingList';
import { Money as CounsellingMoney } from './pages/counselling/Money';
import { Archive as CounsellingArchive } from './pages/counselling/Archive';
import { CounsellingReport } from './pages/counselling/CounsellingReport';
import { Activity as CnsActivity } from './pages/counselling/Activity';
import { CombinedReport } from './pages/managers/dash/CombinedReport';
import { DashCentre } from './pages/managers/dash/DashCentre';
import { CnsDashboard } from './pages/counselling/CnsDashboard';
import { ServiceDashboard } from './pages/service/ServiceDashboard';
import { CoursePageEditor } from './pages/coursesite/CoursePageEditor';
import { Applications } from './pages/Applications';
import './styles.css';
import './cns_theme.css';

const STAFF_PORTAL = import.meta.env.VITE_STAFF_PORTAL ?? 'all';
const PORTAL_HOME = STAFF_PORTAL === 'service' ? '/service/dashboard'
  : STAFF_PORTAL === 'counselling' ? '/counselling/dashboard'
    : STAFF_PORTAL === 'manager' ? '/managers/dashboard/combined' : '/';

/** The only screens a combined account (not a manager) may open: the three dashboards and the accounts. */
const COMBINED_PATHS = ['/managers/dashboard/combined', '/managers/dashboard/courses', '/managers/dashboard/centre', '/managers/staff', '/change-password'];

/** The dashboards open on the combined page for a combined receptionist, else on the courses page. */
function DashHome() {
  return <Navigate to="/managers/dashboard/combined" replace />;
}

function PortalHome() {
  return STAFF_PORTAL === 'all' ? <Home /> : <Navigate to={PORTAL_HOME} replace />;
}

function PortalDenied() {
  const { signOut } = useAuth();
  const { lang } = useI18n();
  const msg = STAFF_PORTAL === 'manager'
    ? (lang === 'ar' ? 'بوابة الإدارة متاحة لحسابات المديرين فقط.' : 'The management portal is for manager accounts only.')
    : STAFF_PORTAL === 'service'
      ? (lang === 'ar' ? 'الحساب ده مش معاه صلاحية بوابة الخدمة.' : 'This account cannot use the service portal.')
      : (lang === 'ar' ? 'الحساب ده مش معاه صلاحية بوابة المشورة.' : 'This account cannot use the counselling portal.');
  return <div className="center-screen"><div className="card empty"><p>{msg}</p><button className="btn btn--primary" onClick={() => void signOut()}>{lang === 'ar' ? 'تسجيل الخروج' : 'Sign out'}</button></div></div>;
}

/** Opens a part only for people who may use it (the database checks again on every request). */
function Allow({ part, need, manager, children }: { part: Part; need?: "courses"; manager?: boolean; children: ReactNode }) {
  const { me } = useAuth();
  const { pathname } = useLocation();
  // a combined account that is not a manager sees the three dashboards and the accounts list, nothing else
  const dashOnly = isCombinedViewer(me) && !COMBINED_PATHS.some((p) => pathname === p || pathname.startsWith(p + '/'));
  const ok = partsOf(me).includes(part)
    && !dashOnly
    && (need !== "courses" || Boolean(me?.can_manage_courses || me?.can_manage_rounds))
    && (!manager || Boolean(me?.is_manager));
  return ok ? <>{children}</> : <Navigate to="/" replace />;
}

function AppRoutes() {
  const { status, me } = useAuth();
  const { lang } = useI18n();
  const location = useLocation();

  if (status === 'loading') return <div className="center-screen"><Spinner /></div>;
  if (location.pathname === '/reset-password') return <ResetPassword />;
  if (location.pathname === '/forgot-password') return <ForgotPassword />;
  if (status === 'signedOut' || !me) return <SignIn />;
  if (me.must_change_password) return <ChangePassword forced />;
  if ((STAFF_PORTAL === 'manager' && !me.is_manager)
      || (STAFF_PORTAL === 'service' && !me.is_manager && !partsOf(me).includes('Service'))
      || (STAFF_PORTAL === 'counselling' && !me.is_manager && !partsOf(me).includes('Counselling'))) return <PortalDenied />;
  const portalPrefix = STAFF_PORTAL === 'service' ? '/service' : STAFF_PORTAL === 'counselling' ? '/counselling' : '';
  if (portalPrefix && location.pathname !== '/change-password' && !location.pathname.startsWith(portalPrefix)) return <Navigate to={PORTAL_HOME} replace />;

  return (
    // a new language reloads the data: people's names come in the language of the screen
    <DataProvider key={lang}>
    <Routes>
      <Route element={<Layout />}>
        <Route index element={<PortalHome />} />
        <Route path="change-password" element={<ChangePassword />} />
        <Route path="service" element={<Allow part="Service"><ServiceHome /></Allow>} />
        <Route path="service/courses" element={<Allow part="Service"><CoursesView /></Allow>} />
        <Route path="service/rounds" element={<Navigate to="/service/courses" replace />} />
        <Route path="service/rounds/:id" element={<Allow part="Service"><RoundPage /></Allow>} />
        <Route path="service/people" element={<Allow part="Service"><People /></Allow>} />
        <Route path="service/people/:id" element={<Allow part="Service"><PersonPage /></Allow>} />
        <Route path="service/cash" element={<Allow part="Service"><CashBook /></Allow>} />
        <Route path="service/book" element={<Allow part="Service"><NewBooking /></Allow>} />
        <Route path="service/dashboard" element={<Allow part="Service"><ServiceDashboard /></Allow>} />
        <Route path="service/applications" element={<Allow part="Service"><Applications queue="service" /></Allow>} />
        {/* the centre: the same screens for the counselling account and for a combined account */}
        {/* The centre's sidebar no longer carries these four: they stay as routes so an old link still lands
            somewhere sensible - the dashboard, or the accounts screen for the payouts. */}
        <Route path="counselling" element={<Allow part="Counselling"><Navigate to="/counselling/dashboard" replace /></Allow>} />
        <Route path="counselling/sessions" element={<Allow part="Counselling"><Navigate to="/counselling/dashboard" replace /></Allow>} />
        <Route path="counselling/combined" element={<Allow part="Counselling" manager><CombinedReport /></Allow>} />
        <Route path="counselling/dashboard" element={<Allow part="Counselling"><CnsDashboard /></Allow>} />
        <Route path="counselling/beneficiaries" element={<Allow part="Counselling"><Beneficiaries /></Allow>} />
        <Route path="counselling/counsellors" element={<Allow part="Counselling"><Counsellors /></Allow>} />
        <Route path="counselling/waiting" element={<Allow part="Counselling"><WaitingList /></Allow>} />
        <Route path="counselling/money" element={<Allow part="Counselling"><CounsellingMoney /></Allow>} />
        <Route path="counselling/settlements" element={<Allow part="Counselling"><Navigate to="/counselling/money" replace /></Allow>} />
        <Route path="counselling/violations" element={<Allow part="Counselling"><Navigate to="/counselling/dashboard" replace /></Allow>} />
        <Route path="counselling/activity" element={<Allow part="Counselling"><CnsActivity /></Allow>} />
        <Route path="counselling/archive" element={<Allow part="Counselling"><CounsellingArchive /></Allow>} />
        <Route path="counselling/reports" element={<Allow part="Counselling"><CounsellingReport /></Allow>} />
        <Route path="counselling/applications" element={<Allow part="Counselling"><Applications queue="counselling" /></Allow>} />
        <Route path="counselling/cash" element={<Navigate to="/counselling/money" replace />} />
        <Route path="counselling/*" element={<Allow part="Counselling"><Navigate to="/counselling/dashboard" replace /></Allow>} />
        <Route path="managers" element={<Navigate to="/managers/dashboard" replace />} />
        <Route path="managers/dashboard" element={<Allow part="Manager"><DashFrame /></Allow>}>
          <Route index element={<DashHome />} />
          <Route path="courses" element={<DashCourses />} />
          <Route path="centre" element={<DashCentre />} />
          <Route path="money" element={<DashMoney />} />
          <Route path="targets" element={<DashTargets />} />
          <Route path="combined" element={<CombinedReport />} />
        </Route>
        <Route path="managers/courses" element={<Allow part="Manager"><Courses /></Allow>} />
        <Route path="managers/courses/:id" element={<Allow part="Manager"><CoursePage /></Allow>} />
        <Route path="managers/rounds" element={<Allow part="Manager"><Rounds /></Allow>} />
        <Route path="managers/payments" element={<Allow part="Manager"><Payments /></Allow>} />
        <Route path="managers/discounts" element={<Allow part="Manager"><Discounts /></Allow>} />
        <Route path="managers/payments/:id" element={<Allow part="Manager"><ReceiptPage /></Allow>} />
        <Route path="managers/targets" element={<Allow part="Manager"><Targets /></Allow>} />
        <Route path="managers/staff" element={<Allow part="Manager"><Staff /></Allow>} />
        <Route path="managers/permissions" element={<Allow part="Manager"><Permissions /></Allow>} />
        <Route path="managers/applications" element={<Allow part="Manager" manager><Applications queue="manager" /></Allow>} />
        <Route path="managers/categories" element={<Allow part="Manager"><Categories /></Allow>} />
        <Route path="managers/categories-counselling" element={<Allow part="Manager"><Categories dept={2} /></Allow>} />
        <Route path="pages" element={<Allow part="Pages"><CoursePages /></Allow>} />
        {/* receptionists with the "add / edit courses" permission: the managers' course pages, inside Course pages */}
        <Route path="pages/courses" element={<Allow part="Pages" need="courses"><Courses /></Allow>} />
        <Route path="pages/courses/:id" element={<Allow part="Pages" need="courses"><CoursePage /></Allow>} />
        <Route path="pages/rounds" element={<Allow part="Pages" need="courses"><Rounds /></Allow>} />
        <Route path="pages/:id" element={<Allow part="Pages"><CoursePageEditor /></Allow>} />
        <Route path="managers/*" element={<Allow part="Manager"><PartSoon part="Manager" /></Allow>} />
        <Route path="*" element={<NotFound />} />
      </Route>
    </Routes>
    </DataProvider>
  );
}

createRoot(document.getElementById('root')!).render(
  <StrictMode>
    <I18nProvider>
      <AuthProvider>
        <AskProvider>
        <BrowserRouter basename={import.meta.env.BASE_URL.replace(/\/$/, '')}>
          <AppRoutes />
        </BrowserRouter>
        </AskProvider>
      </AuthProvider>
    </I18nProvider>
  </StrictMode>,
);

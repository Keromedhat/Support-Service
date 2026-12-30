import { createContext, useContext, useEffect, useState, type ReactNode } from 'react';
import { serviceCodes, serviceTexts } from './texts_service';
import { managerCodes, managerTexts } from './texts_managers';
import { moneyCodes, moneyTexts } from './texts_money';
import { dashTexts } from './texts_dash';
import { siteCodes, siteTexts } from './texts_site';

export type Lang = 'en' | 'ar';

/* Every text on the screens, in English and Arabic. Add a key to both. */
const baseTexts = {
  appName:            { en: 'Support Service', ar: 'خدمة المساندة' },
  language:           { en: 'العربية', ar: 'English' },
  signIn:             { en: 'Sign in', ar: 'تسجيل الدخول' },
  signInTitle:        { en: 'Welcome back', ar: 'أهلاً بعودتك' },
  signInWelcome:      { en: 'Welcome back', ar: 'أهلاً بعودتك' },
  signInOverline:     { en: 'Support Service', ar: 'خدمة المساندة' },
  signInBrandLine:    { en: 'Courses and counselling in one place: the register, the money and the centre.', ar: 'الكورسات والاستشارات في مكان واحد: السجل والفلوس والمركز.' },
  appTagline:         { en: 'Courses and counselling centre', ar: 'مركز الكورسات والاستشارات' },
  signInHint:         { en: 'Sign in with the username your manager gave you.', ar: 'سجّل الدخول باسم المستخدم الذي أعطاك إياه المدير.' },
  username:           { en: 'Username', ar: 'اسم المستخدم' },
  password:           { en: 'Password', ar: 'كلمة المرور' },
  showPassword:       { en: 'Show', ar: 'إظهار' },
  hidePassword:       { en: 'Hide', ar: 'إخفاء' },
  signingIn:          { en: 'Signing in…', ar: 'جارٍ تسجيل الدخول…' },
  signOut:            { en: 'Sign out', ar: 'تسجيل الخروج' },
  forgotPassword:     { en: 'Forgot your password?', ar: 'نسيت كلمة السر؟' },
  wrongLogin:         { en: 'Wrong username or password.', ar: 'اسم المستخدم أو كلمة المرور غير صحيحة.' },
  fillBoth:           { en: 'Please enter your username and password.', ar: 'من فضلك أدخل اسم المستخدم وكلمة المرور.' },
  notConfigured:      { en: 'The website is not connected to the database yet (.env.local is missing values).', ar: 'الموقع غير متصل بقاعدة البيانات بعد (قيم ناقصة في ‎.env.local).' },
  networkError:       { en: 'Cannot reach the server. Check the internet connection and try again.', ar: 'تعذّر الوصول إلى الخادم. تحقّق من الاتصال بالإنترنت وحاول مرة أخرى.' },
  loading:            { en: 'Loading…', ar: 'جارٍ التحميل…' },

  changePassword:     { en: 'Change password', ar: 'تغيير كلمة المرور' },
  mustChangeTitle:    { en: 'Choose your own password', ar: 'اختر كلمة مرور خاصة بك' },
  mustChangeHint:     { en: 'This is your first sign-in, or a manager reset your password. Please choose a new one to continue.', ar: 'هذا أول تسجيل دخول لك، أو قام المدير بإعادة تعيين كلمة المرور. من فضلك اختر كلمة مرور جديدة للمتابعة.' },
  currentPassword:    { en: 'Current password', ar: 'كلمة المرور الحالية' },
  newPassword:        { en: 'New password', ar: 'كلمة المرور الجديدة' },
  confirmPassword:    { en: 'Repeat the new password', ar: 'أعد كتابة كلمة المرور الجديدة' },
  passwordRule:       { en: 'At least {n} characters, with letters and numbers.', ar: 'على الأقل {n} أحرف، تحتوي على حروف وأرقام.' },
  pwTooShort:         { en: 'The new password must have at least {n} characters.', ar: 'يجب أن تتكون كلمة المرور الجديدة من {n} أحرف على الأقل.' },
  pwNeedsMix:         { en: 'Use letters and numbers in the new password.', ar: 'استخدم حروفًا وأرقامًا في كلمة المرور الجديدة.' },
  pwNoMatch:          { en: 'The two new passwords are not the same.', ar: 'كلمتا المرور الجديدتان غير متطابقتين.' },
  pwSameAsOld:        { en: 'The new password must be different from the current one.', ar: 'يجب أن تختلف كلمة المرور الجديدة عن الحالية.' },
  pwWrongCurrent:     { en: 'The current password is wrong.', ar: 'كلمة المرور الحالية غير صحيحة.' },
  pwChanged:          { en: 'Your password was changed.', ar: 'تم تغيير كلمة المرور.' },
  save:               { en: 'Save', ar: 'حفظ' },
  saving:             { en: 'Saving…', ar: 'جارٍ الحفظ…' },
  cancel:             { en: 'Cancel', ar: 'إلغاء' },
  close:              { en: 'Close', ar: 'إغلاق' },
  requiredField:      { en: 'This is needed.', ar: 'الخانة دي مطلوبة.' },
  numberOutOfRange:   { en: 'Enter a number in the allowed range.', ar: 'اكتب رقم في المدى المسموح.' },

  home:               { en: 'Home', ar: 'الرئيسية' },
  hello:              { en: 'Hello, {name}', ar: 'أهلًا، {name}' },
  homeHint:           { en: 'Choose where you want to work.', ar: 'اختر القسم الذي تريد العمل فيه.' },
  partService:        { en: 'Service', ar: 'الخدمة' },
  partServiceHint:    { en: 'People, courses and rounds, enrollments, attendance and the Service cash book.', ar: 'الأشخاص، الدورات والمجموعات، التسجيلات، الحضور، وخزينة الخدمة.' },
  partCounselling:    { en: 'Counselling', ar: 'الاستشارات' },
  cnsHome:            { en: 'The centre', ar: 'المركز' },
  cnsSessions:        { en: 'Sessions & bookings', ar: 'الجلسات والحجوزات' },
  cnsBeneficiaries:   { en: 'Beneficiaries', ar: 'المستفيدون' },
  cnsCounsellors:     { en: 'Counsellors', ar: 'المشيرين' },
  cnsWaiting:         { en: 'Waiting list', ar: 'قائمة الانتظار' },
  /* the manager's sidebar: four sections */
  navGroupOverview:   { en: 'Overview', ar: 'لوحة عامة' },
  navGroupSupport:    { en: 'Support — the centre', ar: 'المساندة — المركز' },
  navGroupService:    { en: 'Service — the courses', ar: 'الخدمة — الكورسات' },
  navGroupStaff:      { en: 'Staff', ar: 'الموظفين' },
  navGroupManage:     { en: 'Management', ar: 'الإدارة' },
  grpWork:            { en: 'Overview', ar: 'المتابعة' },
  grpFollow:          { en: 'Overview', ar: 'المتابعة' },
  grpPeople:          { en: 'People and booking', ar: 'الناس والحجز' },
  grpCash:            { en: 'Cash', ar: 'الخزنة' },
  grpCnsPeople:       { en: 'Beneficiaries and counsellors', ar: 'المستفيدون والمشيرون' },
  grpCnsMoney:        { en: 'Accounts and reports', ar: 'الحسابات والتقارير' },
  grpCnsLog:          { en: 'Log and archive', ar: 'السجل والأرشيف' },
  grpMore:            { en: 'More', ar: 'المزيد' },
  navCentreSummary:   { en: 'Centre summary', ar: 'ملخص المركز' },
  workedToday:        { en: 'Working today', ar: 'اشتغلوا النهاردة' },
  workedTodayHint:    { en: 'Accounts that signed in today, the manager first.', ar: 'الحسابات اللي دخلت النهاردة، والمدير في الأول.' },
  workedTodayNone:    { en: 'Nobody has signed in today yet.', ar: 'محدش دخل النهاردة لسه.' },
  youChip:            { en: 'you', ar: 'أنت' },
  cnsCash:            { en: 'Accounts', ar: 'حسابات' },
  cnsSettlements:     { en: 'Settlements', ar: 'تسويات المشيرين' },
  cnsReports:         { en: 'Counselling report', ar: 'تقرير الاستشارات' },
  cnsArchive:         { en: 'Archive', ar: 'الأرشيف' },
  cnsViolations:      { en: 'Violations', ar: 'المخالفات' },
  cnsActivity:        { en: 'Activity log', ar: 'سجل الحركة' },
  partAccess:         { en: 'Role in the merged system', ar: 'الدور في النظام الموحّد' },
  partCounsellingHint:{ en: 'Counsellors, beneficiaries, the accounts and the reports.', ar: 'المشيرين، المستفيدين، الحسابات والتقارير.' },
  partManagers:       { en: 'Managers', ar: 'المديرون' },
  partManagersHint:   { en: 'Courses, staff users, counsellor prices, finance and reports.', ar: 'الدورات، المستخدمون، أسعار المشيرين، المالية والتقارير.' },
  open:               { en: 'Open', ar: 'فتح' },
  comingSoon:         { en: 'This part is being built. It comes in the next step.', ar: 'هذا القسم قيد الإنشاء، وسيأتي في الخطوة التالية.' },
  backHome:           { en: 'Back to Home', ar: 'العودة إلى الرئيسية' },
  roleManager:        { en: 'Manager', ar: 'مدير' },
  roleReceptionist:   { en: 'Receptionist', ar: 'موظف استقبال' },
  notFound:           { en: 'This page does not exist.', ar: 'هذه الصفحة غير موجودة.' },
  noParts:            { en: 'Your account has no parts to open yet. Please ask a manager.', ar: 'لا توجد أقسام متاحة لحسابك بعد. من فضلك تواصل مع المدير.' },
  menu:               { en: 'Menu', ar: 'القائمة' },
} as const;

const texts = { ...baseTexts, ...serviceTexts, ...managerTexts, ...moneyTexts, ...dashTexts, ...siteTexts };
export type TextKey = keyof typeof texts;

/* Answers of the database rules, by code. Unknown codes show the database message. */
const codes: Record<string, { en: string; ar: string }> = {
  ...serviceCodes,
  ...managerCodes,
  ...moneyCodes,
  ...siteCodes,
  account_disabled: { en: 'This account is disabled or unknown. Please contact a manager.', ar: 'هذا الحساب معطّل أو غير معروف. من فضلك تواصل مع المدير.' },
  no_access:        { en: 'Your account does not have access to this part.', ar: 'ليس لحسابك صلاحية الدخول إلى هذا القسم.' },
  sign_in_again:    { en: 'Please sign in again.', ar: 'من فضلك سجّل الدخول مرة أخرى.' },
  manager_only:     { en: 'Only a manager can do this.', ar: 'هذا الإجراء للمدير فقط.' },
  user_not_found:   { en: 'User not found.', ar: 'المستخدم غير موجود.' },
  error:            { en: 'Something went wrong. Please try again.', ar: 'حدث خطأ ما. من فضلك حاول مرة أخرى.' },
};

type Ctx = {
  lang: Lang;
  setLang: (l: Lang) => void;
  t: (key: TextKey, vars?: Record<string, string | number>) => string;
  codeText: (code?: string, fallback?: string) => string;
};

const I18n = createContext<Ctx | null>(null);

export function I18nProvider({ children }: { children: ReactNode }) {
  const [lang, setLangState] = useState<Lang>(() => (localStorage.getItem('lang') === 'ar' ? 'ar' : 'en'));
  // saved AT ONCE: the data reloaded for the new language reads it (people's names)
  const setLang = (l: Lang) => { localStorage.setItem('lang', l); setLangState(l); };

  useEffect(() => {
    localStorage.setItem('lang', lang);
    document.documentElement.lang = lang;
    document.documentElement.dir = lang === 'ar' ? 'rtl' : 'ltr';
  }, [lang]);

  const t: Ctx['t'] = (key, vars) => {
    let s: string = texts[key][lang];
    if (vars) for (const [k, v] of Object.entries(vars)) s = s.replace(`{${k}}`, String(v));
    return s;
  };
  const codeText: Ctx['codeText'] = (code, fallback) =>
    (code && codes[code]?.[lang]) || fallback || codes.error[lang];

  return <I18n.Provider value={{ lang, setLang, t, codeText }}>{children}</I18n.Provider>;
}

export function useI18n(): Ctx {
  const c = useContext(I18n);
  if (!c) throw new Error('useI18n outside I18nProvider');
  return c;
}

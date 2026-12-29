import { createContext, useCallback, useContext, useEffect, useState, type ReactNode } from 'react';
import { callRule, isConfigured, loginEmail, supabase, type RuleResult } from './supabase';

/** The signed-in staff member (from api.me). */
export type Me = {
  staff_id: number;
  user_code: string;
  username: string;
  full_name: string;
  email: string | null;
  user_level_id: number;
  user_level: string;
  user_level_ar: string | null;
  is_manager: boolean;
  can_use_service_app: boolean;
  can_use_counselling_app: boolean;
  must_change_password: boolean;
  last_login_at: string | null;
  /** May open "Course pages" (managers, Service staff, instructors). Missing before migration 18. */
  can_edit_pages?: boolean;
  is_instructor?: boolean;
  can_write_pages?: boolean;      // permissions (migration 22): write course pages
  can_publish_pages?: boolean;    //   show / hide courses on the public site
  can_manage_courses?: boolean;   //   add / edit courses
  can_manage_rounds?: boolean;    //   add / edit rounds (migration 23)
  /** migration 62: adding people and making a booking (the Support Service accounts' own switches). */
  can_add_people?: boolean;
  can_book_course?: boolean;
  /** The merged system's role: support_service | counselling | combined (migration 12 of the merge). */
  access_role?: AccessRole;
  access_role_ar?: string | null;
  can_service?: boolean;
  can_counselling?: boolean;
  is_combined?: boolean;
  person_id?: number | null;
};

export type AccessRole = 'support_service' | 'counselling' | 'combined';

export type Part = 'Service' | 'Counselling' | 'Manager' | 'Pages';

/**
 * The parts this person may open. The three merged roles decide:
 *   support_service - the courses side only
 *   counselling     - the centre only
 *   combined        - both, plus the combined reports (the Manager part)
 * A manager who is neither (an instructor, say) keeps the courses side as before.
 */
/** A combined account that is not a manager: the three dashboards, nothing else. */
export function isCombinedViewer(me: Me | null): boolean {
  return Boolean(me && me.access_role === 'combined' && !me.is_manager);
}

export function partsOf(me: Me | null): Part[] {
  if (!me) return [];
  if (isCombinedViewer(me)) return ['Manager'];      // the dashboards live in the Manager frame
  const p: Part[] = [];
  const role = me.access_role;
  const service = role ? role === 'support_service' || role === 'combined' : me.can_use_service_app || me.is_manager;
  const counselling = role ? role === 'counselling' || role === 'combined' : me.can_use_counselling_app || me.is_manager;

  if (service) p.push('Service');
  if (counselling) p.push('Counselling');
  if (me.is_manager || role === 'combined') p.push('Manager');
  if (me.can_edit_pages && service) p.push('Pages');
  return p;
}

/** May this account open the centre's screens? (the database checks again on every request) */
export function canCounselling(me: Me | null): boolean {
  return partsOf(me).includes('Counselling');
}

/** May this account see the combined reports? */
export function canCombined(me: Me | null): boolean {
  return me?.access_role === 'combined' || (!me?.access_role && Boolean(me?.is_manager));
}

type SignInAnswer = { ok: true } | { ok: false; code: string; msg?: string };

type Ctx = {
  status: 'loading' | 'signedOut' | 'signedIn';
  me: Me | null;
  minPasswordLength: number;
  signIn: (username: string, password: string) => Promise<SignInAnswer>;
  signOut: () => Promise<void>;
  changePassword: (current: string, next: string) => Promise<SignInAnswer>;
  reloadMe: () => Promise<Me | null>;
};

const Auth = createContext<Ctx | null>(null);

async function fetchMe(): Promise<Me | null> {
  const { data, error } = await supabase.from('me').select('*').maybeSingle();
  if (error) throw error;
  return (data as Me | null) ?? null;
}

async function fetchMinPasswordLength(): Promise<number> {
  const { data } = await supabase.from('app_settings').select('setting_value').eq('setting_key', 'MinPasswordLength').maybeSingle();
  const n = Number((data as { setting_value?: string } | null)?.setting_value);
  return Number.isFinite(n) && n >= 6 ? n : 8;
}

function isNetworkError(e: unknown): boolean {
  const m = String((e as { message?: string })?.message ?? e).toLowerCase();
  return m.includes('fetch') || m.includes('network');
}

export function AuthProvider({ children }: { children: ReactNode }) {
  const [status, setStatus] = useState<Ctx['status']>(isConfigured ? 'loading' : 'signedOut');
  const [me, setMe] = useState<Me | null>(null);
  const [minPasswordLength, setMin] = useState(8);

  const reloadMe = useCallback(async () => {
    const m = await fetchMe();
    setMe(m);
    return m;
  }, []);

  // On page load: a saved sign-in is kept, but the account is checked again (disabled users are out at once).
  useEffect(() => {
    if (!isConfigured) return;
    let alive = true;
    (async () => {
      const { data } = await supabase.auth.getSession();
      if (!data.session) { if (alive) setStatus('signedOut'); return; }
      try {
        const m = await fetchMe();
        if (!alive) return;
        if (!m) { await supabase.auth.signOut(); setStatus('signedOut'); return; }
        setMe(m); setMin(await fetchMinPasswordLength()); setStatus('signedIn');
      } catch {
        if (alive) setStatus('signedOut');
      }
    })();
    const { data: sub } = supabase.auth.onAuthStateChange((event) => {
      if (event === 'SIGNED_OUT') { setMe(null); setStatus('signedOut'); }
    });
    return () => { alive = false; sub.subscription.unsubscribe(); };
  }, []);

  const signIn: Ctx['signIn'] = async (username, password) => {
    if (!isConfigured) return { ok: false, code: 'not_configured' };
    try {
      const { error } = await supabase.auth.signInWithPassword({ email: loginEmail(username), password });
      if (error) {
        if (error.status === 400 || /invalid/i.test(error.message)) return { ok: false, code: 'wrong_login' };
        return { ok: false, code: isNetworkError(error) ? 'network' : 'error', msg: error.message };
      }
      const m = await fetchMe();
      if (!m) { await supabase.auth.signOut(); return { ok: false, code: 'account_disabled' }; }
      // Record the sign-in (the database also checks the account may open at least one part).
      const app = m.is_manager ? 'Manager' : m.can_use_service_app ? 'Service' : m.can_use_counselling_app ? 'Counselling' : 'CourseSite';
      const r: RuleResult = await callRule('sign_in_check', { p_app: app });
      if (!r.ok) { await supabase.auth.signOut(); return { ok: false, code: r.code ?? 'error', msg: r.msg }; }
      setMe({ ...m, last_login_at: new Date().toISOString() });
      setMin(await fetchMinPasswordLength());
      setStatus('signedIn');
      return { ok: true };
    } catch (e) {
      return { ok: false, code: isNetworkError(e) ? 'network' : 'error', msg: String(e) };
    }
  };

  const signOut = async () => {
    await supabase.auth.signOut();
    setMe(null);
    setStatus('signedOut');
  };

  const changePassword: Ctx['changePassword'] = async (current, next) => {
    if (!me) return { ok: false, code: 'sign_in_again' };
    try {
      // 1. prove the current password
      const check = await supabase.auth.signInWithPassword({ email: loginEmail(me.username), password: current });
      if (check.error) return { ok: false, code: 'wrong_current' };
      // 2. change it in Supabase sign-in
      const upd = await supabase.auth.updateUser({ password: next });
      if (upd.error) return { ok: false, code: 'error', msg: upd.error.message };
      // 3. tell the database (clears "must change password")
      const r = await callRule('password_changed');
      if (!r.ok) return { ok: false, code: r.code ?? 'error', msg: r.msg };
      await reloadMe();
      return { ok: true };
    } catch (e) {
      return { ok: false, code: isNetworkError(e) ? 'network' : 'error', msg: String(e) };
    }
  };

  return (
    <Auth.Provider value={{ status, me, minPasswordLength, signIn, signOut, changePassword, reloadMe }}>
      {children}
    </Auth.Provider>
  );
}

export function useAuth(): Ctx {
  const c = useContext(Auth);
  if (!c) throw new Error('useAuth outside AuthProvider');
  return c;
}

import { createClient } from '@supabase/supabase-js';

const url = import.meta.env.VITE_SUPABASE_URL as string | undefined;
const key = import.meta.env.VITE_SUPABASE_ANON_KEY as string | undefined;

/** True when .env.local has the two Supabase values. */
export const isConfigured = Boolean(url && key);

/** Money pages always show the ARABIC name of people (finance works in Arabic). */
const FINANCE_PAGES = ['/service/cash', '/managers/payments', '/managers/dashboard/money'];

/** The language of people's names for this request: the screen language, Arabic on money pages. The database reads it. */
export function nameLanguage(): 'ar' | 'en' {
  if (FINANCE_PAGES.some((p) => window.location.pathname.startsWith(p))) return 'ar';
  return localStorage.getItem('lang') === 'ar' ? 'ar' : 'en';
}

/** The website talks ONLY to the "api" schema (the database gate). */
export const supabase = createClient(url || 'http://missing.invalid', key || 'missing', {
  db: { schema: 'api' },
  global: {
    fetch: (input, init) => {
      const headers = new Headers(init?.headers ?? (input instanceof Request ? input.headers : undefined));
      headers.set('Accept-Language', nameLanguage());
      return fetch(input, { ...init, headers });
    },
  },
  auth: { persistSession: true, autoRefreshToken: true },
});

export const staffLoginDomain =
  (import.meta.env.VITE_STAFF_LOGIN_DOMAIN as string | undefined) || 'staff.supportservice.app';

/** Username -> the hidden Supabase login e-mail. */
export function loginEmail(username: string): string {
  return `${username.trim().toLowerCase()}@${staffLoginDomain}`;
}

/** What every database rule returns. */
export type RuleResult = { ok: boolean; code?: string; msg?: string; [k: string]: unknown };

/** Call an api function. Network / permission problems come back as a normal refusal. */
export async function callRule(name: string, args: Record<string, unknown> = {}): Promise<RuleResult> {
  const { data, error } = await supabase.rpc(name, args);
  if (error) return { ok: false, code: 'error', msg: error.message };
  return (data ?? { ok: false, code: 'error', msg: 'No answer from the database.' }) as RuleResult;
}

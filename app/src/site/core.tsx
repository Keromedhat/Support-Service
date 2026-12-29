import { createContext, useContext, useEffect, useState, type ReactNode } from 'react';
import { createClient } from '@supabase/supabase-js';
import { T, type SiteKey, type SiteLang } from './texts';

/* ---------- connection: the publishable (anon) key only; no login, nothing saved in the browser ---------- */
const url = import.meta.env.VITE_SUPABASE_URL as string | undefined;
const key = import.meta.env.VITE_SUPABASE_ANON_KEY as string | undefined;
export const db = createClient(url || 'http://missing.invalid', key || 'missing', {
  db: { schema: 'api' },
  auth: { persistSession: false, autoRefreshToken: false },
  // people's names (the instructor) come in the language of the site
  global: {
    fetch: (input, init) => {
      const headers = new Headers(init?.headers ?? (input instanceof Request ? input.headers : undefined));
      headers.set('Accept-Language', localStorage.getItem('site-lang') === 'en' ? 'en' : 'ar');
      return fetch(input, { ...init, headers });
    },
  },
});

export type Question = { id: number; text: string; help: string | null; type: 'short' | 'long' | 'single' | 'multi' | 'yesno' | 'date' | 'number'; options: string[]; required: boolean };
export type Round = {
  round_id: number; round_number: number; start_date: string | null; end_date: string | null; price: number | null; seats_left: number | null;
  sessions_count: number | null; session_minutes: number | null; leader_name: string | null;
};
export type Course = {
  content_id: number; content_name: string; content_type: string; content_type_ar: string | null; segment_id: number;
  segment_name: string; segment_name_ar: string | null; headline: string | null; summary: string | null; description: string | null;
  audience: string | null; cover_path: string | null; gallery: string[]; questions: Question[]; open_rounds: Round[];
};

/** All published courses (the public view has no personal data). */
export async function loadCourses(): Promise<Course[]> {
  const { data, error } = await db.from('public_courses').select('*').order('content_name');
  if (error) throw error;
  // the view hands back null for a page with no gallery and for a course with no open round:
  // the screens read these as lists, so make them lists here, once
  return (data ?? []).map((r) => ({
    ...(r as Course),
    gallery: Array.isArray((r as Course).gallery) ? (r as Course).gallery : [],
    questions: Array.isArray((r as Course).questions) ? (r as Course).questions : [],
    open_rounds: Array.isArray((r as Course).open_rounds) ? (r as Course).open_rounds : [],
  }));
}

export function imageUrl(path: string | null | undefined): string | null {
  return path ? db.storage.from('course-images').getPublicUrl(path).data.publicUrl : null;
}

/** Segments whose participant is a child: a parent applies with the child's details. */
export const isChildCourse = (c: Pick<Course, 'segment_id'>) => c.segment_id === 4 || c.segment_id === 5;

/* ---------- language (Arabic first) ---------- */
type Ctx = { lang: SiteLang; setLang: (l: SiteLang) => void; t: (k: SiteKey, vars?: Record<string, string | number>) => string };
const LangCtx = createContext<Ctx | null>(null);

export function LangProvider({ children }: { children: ReactNode }) {
  const [lang, setLang] = useState<SiteLang>(() => (localStorage.getItem('site-lang') === 'en' ? 'en' : 'ar'));
  useEffect(() => {
    localStorage.setItem('site-lang', lang);
    document.documentElement.lang = lang;
    document.documentElement.dir = lang === 'ar' ? 'rtl' : 'ltr';
  }, [lang]);
  const t: Ctx['t'] = (k, vars) => {
    let s: string = T[k][lang];
    for (const [n, v] of Object.entries(vars ?? {})) s = s.replaceAll(`{${n}}`, String(v));
    return s;
  };
  return <LangCtx.Provider value={{ lang, setLang, t }}>{children}</LangCtx.Provider>;
}

export function useLang(): Ctx {
  const c = useContext(LangCtx);
  if (!c) throw new Error('LangProvider missing');
  return c;
}

/** Names, money and dates in the visitor's language. */
export function useShow() {
  const { lang } = useLang();
  const loc = lang === 'ar' ? 'ar-EG-u-nu-latn' : 'en-GB';   // Arabic words, 0-9 numbers (as in the design)
  return {
    segment: (c: Course) => (lang === 'ar' && c.segment_name_ar) || c.segment_name,
    type: (c: Course) => (lang === 'ar' && c.content_type_ar) || c.content_type,
    // The digits are kept in one left-to-right run. Intl adds RTL marks around an Arabic currency,
    // and in a right-to-left paragraph those marks can reorder the number so a price reads wrong.
    money: (n: number | null) => {
      if (n == null) return '';
      const raw = new Intl.NumberFormat(loc, { style: 'currency', currency: 'EGP', maximumFractionDigits: 0 }).format(n);
      const clean = raw.replace(/[\u200e\u200f\u061c]/g, '');       // drop the direction marks
      const digits = clean.match(/[0-9][0-9,.]*/);
      if (!digits) return clean;
      return clean.replace(digits[0], '\u2066' + digits[0] + '\u2069');   // LRI ... PDI: an isolated LTR run
    },
    date: (iso: string | null) => {
      if (!iso) return '';
      const [y, m, d] = iso.split('-').map(Number);
      return new Intl.DateTimeFormat(loc, { day: 'numeric', month: 'long', year: 'numeric' }).format(new Date(y, m - 1, d));
    },
  };
}

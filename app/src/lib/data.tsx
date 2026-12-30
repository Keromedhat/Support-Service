import { createContext, useCallback, useContext, useEffect, useRef, useState, type ReactNode } from 'react';
import { supabase } from './supabase';
import { useI18n, type Lang } from './i18n';

/* ---------- dropdown lists + settings, loaded once after sign-in ---------- */
export type LookupItem = { list_name: string; id: number; name: string; name_ar: string | null; sort_order: number; is_active: boolean };

type DataCtx = {
  ready: boolean;
  list: (name: string, activeOnly?: boolean) => LookupItem[];
  setting: (key: string, fallback?: string) => string;
  reload: () => Promise<void>;
};

const Data = createContext<DataCtx | null>(null);

export function DataProvider({ children }: { children: ReactNode }) {
  const [items, setItems] = useState<LookupItem[]>([]);
  const [settings, setSettings] = useState<Record<string, string>>({});
  const [ready, setReady] = useState(false);

  const reload = useCallback(async () => {
    const [l, s] = await Promise.all([
      supabase.from('lookups').select('*').order('sort_order').order('id'),
      supabase.from('app_settings').select('setting_key, setting_value'),
    ]);
    setItems((l.data as LookupItem[]) ?? []);
    const map: Record<string, string> = {};
    for (const r of (s.data as { setting_key: string; setting_value: string | null }[]) ?? []) map[r.setting_key] = r.setting_value ?? '';
    setSettings(map);
    setReady(true);
  }, []);

  useEffect(() => { reload(); }, [reload]);

  const list = (name: string, activeOnly = true) => items.filter((i) => i.list_name === name && (!activeOnly || i.is_active));
  const setting = (key: string, fallback = '') => settings[key] ?? fallback;
  return <Data.Provider value={{ ready, list, setting, reload }}>{children}</Data.Provider>;
}

export function useData(): DataCtx {
  const c = useContext(Data);
  if (!c) throw new Error('useData outside DataProvider');
  return c;
}

/** Name of a list item in the current language. */
export function itemName(i: { name: string; name_ar: string | null } | undefined, lang: Lang): string {
  if (!i) return '';
  return lang === 'ar' && i.name_ar ? i.name_ar : i.name;
}

/** Translate a status / list value that came from a view in English (e.g. "Confirmed"). */
export function useListText() {
  const { list } = useData();
  const { lang } = useI18n();
  return (listName: string, english: string | null | undefined) => {
    if (!english) return '';
    const it = list(listName, false).find((x) => x.name === english);
    return it ? itemName(it, lang) : english;
  };
}

/* ---------- formats ---------- */
export function useFormat() {
  const { lang } = useI18n();
  const { setting } = useData();
  const locale = lang === 'ar' ? 'ar-EG-u-nu-latn' : 'en-GB';   // Arabic words, 0-9 numbers (as in the design)
  const currency = setting('CurrencyCode', 'EGP');
  const num = new Intl.NumberFormat(locale, { maximumFractionDigits: 2 });
  const unit = lang === 'ar' && currency === 'EGP' ? 'ج.م' : currency;
  return {
    // money is written the same way on every screen: the digits, a non-breaking space, then the
    // currency, held together in one isolated left-to-right run so Arabic does not reorder it
    money: (v: number | string | null | undefined) =>
      (v == null || v === '' ? '—' : `\u2066${num.format(Number(v))}\u00A0${unit}\u2069`),
    number: (v: number | string | null | undefined) => (v == null || v === '' ? '—' : num.format(Number(v))),
    date: (v: string | null | undefined) => {
      if (!v) return '—';
      const d = new Date(v.length === 10 ? `${v}T00:00:00` : v);
      return isNaN(d.getTime()) ? v : d.toLocaleDateString(locale, { day: 'numeric', month: 'short', year: 'numeric' });
    },
    dateTime: (v: string | null | undefined) => {
      if (!v) return '—';
      const d = new Date(v);
      return isNaN(d.getTime()) ? v : d.toLocaleString(locale, { day: 'numeric', month: 'short', year: 'numeric', hour: '2-digit', minute: '2-digit' });
    },
  };
}

/** Today in the organization's time zone, as yyyy-mm-dd. */
export function todayISO(timeZone = 'Africa/Cairo'): string {
  try {
    return new Intl.DateTimeFormat('en-CA', { timeZone, year: 'numeric', month: '2-digit', day: '2-digit' }).format(new Date());
  } catch {
    return new Date().toISOString().slice(0, 10);
  }
}

/* ---------- loading data for a screen ---------- */
export function useLoad<T>(load: () => Promise<T>, deps: unknown[]) {
  const [data, setData] = useState<T | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const seq = useRef(0);

  const run = useCallback(async () => {
    const my = ++seq.current;
    setLoading(true); setError('');
    try {
      const d = await load();
      if (my === seq.current) setData(d);
    } catch (e) {
      if (my === seq.current) setError(String((e as { message?: string })?.message ?? e));
    } finally {
      if (my === seq.current) setLoading(false);
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, deps);

  useEffect(() => { run(); }, [run]);
  return { data, loading, error, reload: run };
}

/** Throw a Supabase read error so useLoad shows it. */
export function rows<T>(r: { data: unknown; error: { message: string } | null }): T {
  if (r.error) {
    // a view or rule that is in the code but not yet on Supabase (the migrations were not pushed)
    if (/schema cache|column .* does not exist/i.test(r.error.message)) throw new Error('This part of the database is not installed on Supabase yet. Run "npx.cmd supabase db push --remote" in the SupportService_Web folder, then reload the page. (' + r.error.message + ')');
    throw new Error(r.error.message);
  }
  return r.data as T;
}

/** Text typed in a search box -> safe for a Supabase "ilike" filter. */
export function likeText(s: string): string {
  return `%${s.trim().replace(/[%_,()\\]/g, ' ')}%`;
}

/**
 * Search filter for people: name / code / e-mail by the text, and the mobile by its digits
 * (mobiles are saved as +20100..., so "0100..." or Arabic digits must still match).
 */
export function personSearch(q: string, withEmail = false): string {
  const s = likeText(q);
  const parts = [`full_name.ilike.${s}`, `name_ar.ilike.${s}`, `name_en.ilike.${s}`, `person_code.ilike.${s}`];
  if (withEmail) parts.push(`email.ilike.${s}`);
  const digits = q.replace(/[\u0660-\u0669]/g, (d) => String(d.charCodeAt(0) - 0x0660))
                  .replace(/[\u06F0-\u06F9]/g, (d) => String(d.charCodeAt(0) - 0x06F0))
                  .replace(/\D/g, '').replace(/^0+/, '');
  if (digits.length >= 3) parts.push(`contact_mobile.ilike.%${digits}%`);
  return parts.join(',');
}

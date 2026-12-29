import { useEffect, useState, type InputHTMLAttributes } from 'react';
import { useI18n } from '../lib/i18n';

/** The logo: public/logo.png if it exists, otherwise a simple mark in the brand colours. */
export function Brand({ size = 40, light = false }: { size?: number; light?: boolean }) {
  const { t } = useI18n();
  const [hasLogo, setHasLogo] = useState(true);
  return (
    <div className={`brand${light ? ' brand--light' : ''}`}>
      {hasLogo ? (
        <img src="/logo.png" alt="" width={size} height={size} className="brand__logo" onError={() => setHasLogo(false)} />
      ) : (
        <img src="/favicon.svg" alt="" width={size} height={size} className="brand__logo" />
      )}
      <span className="brand__name">{t('appName')}</span>
    </div>
  );
}

/** The language button (English <-> Arabic). */
export function LanguageButton({ light = false }: { light?: boolean }) {
  const { lang, setLang, t } = useI18n();
  return (
    <button type="button" className={`btn btn--ghost btn--small${light ? ' btn--on-dark' : ''}`}
            onClick={() => setLang(lang === 'en' ? 'ar' : 'en')} lang={lang === 'en' ? 'ar' : 'en'}>
      {t('language')}
    </button>
  );
}

/** A labelled text box. */
export function Field({ label, hint, ...input }: { label: string; hint?: string } & InputHTMLAttributes<HTMLInputElement>) {
  return (
    <label className="field">
      <span className="field__label">{label}</span>
      <input className="field__input" {...input} />
      {hint && <span className="field__hint">{hint}</span>}
    </label>
  );
}

/** A password box with an eye button (tap to reveal, tap again to hide). */
export function PasswordField({ label, hint, ...input }: { label: string; hint?: string } & InputHTMLAttributes<HTMLInputElement>) {
  const { t } = useI18n();
  const [show, setShow] = useState(false);
  return (
    <label className="field">
      <span className="field__label">{label}</span>
      <span className="field__with-button">
        <input className="field__input" type={show ? 'text' : 'password'} {...input} />
        <button type="button" className="field__eye" onClick={() => setShow(!show)} aria-pressed={show}
                aria-label={show ? t('hidePassword') : t('showPassword')} title={show ? t('hidePassword') : t('showPassword')}>
          <svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8"
               strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
            {show ? (
              <>
                <path d="M3 3l18 18" />
                <path d="M10.6 10.6a2 2 0 0 0 2.8 2.8" />
                <path d="M9.4 5.2A9.6 9.6 0 0 1 12 5c5 0 9 4.2 9 7 0 1-.6 2.1-1.6 3.1" />
                <path d="M6.2 6.7C3.9 8.2 3 10.1 3 12c0 2.8 4 7 9 7 1.3 0 2.5-.3 3.6-.8" />
              </>
            ) : (
              <>
                <path d="M3 12s3.6-7 9-7 9 7 9 7-3.6 7-9 7-9-7-9-7z" />
                <circle cx="12" cy="12" r="3" />
              </>
            )}
          </svg>
        </button>
      </span>
      {hint && <span className="field__hint">{hint}</span>}
    </label>
  );
}

/** A coloured message box. */
export function Notice({ kind, children }: { kind: 'error' | 'success' | 'info'; children: React.ReactNode }) {
  return <div className={`notice notice--${kind}`} role={kind === 'error' ? 'alert' : 'status'}>{children}</div>;
}

export function Spinner() {
  const { t } = useI18n();
  return <div className="spinner" role="status"><span className="spinner__dot" />{t('loading')}</div>;
}

/* ======================= more shared pieces (Part 2) ======================= */

/** A dropdown. options = [value, text]. */
export function SelectField({ label, hint, options, placeholder, ...sel }:
  { label: string; hint?: string; options: [string | number, string][]; placeholder?: string } & React.SelectHTMLAttributes<HTMLSelectElement>) {
  return (
    <label className="field">
      <span className="field__label">{label}</span>
      <select className="field__input field__select" {...sel}>
        {placeholder !== undefined && <option value="">{placeholder}</option>}
        {options.map(([v, t]) => <option key={v} value={v}>{t}</option>)}
      </select>
      {hint && <span className="field__hint">{hint}</span>}
    </label>
  );
}

export function TextAreaField({ label, hint, ...ta }: { label: string; hint?: string } & React.TextareaHTMLAttributes<HTMLTextAreaElement>) {
  return (
    <label className="field">
      <span className="field__label">{label}</span>
      <textarea className="field__input field__textarea" rows={3} {...ta} />
      {hint && <span className="field__hint">{hint}</span>}
    </label>
  );
}

/** A panel that slides in from the side (a full screen on phones). */
export function Drawer({ title, subtitle, onClose, children, wide = false }:
  { title: string; subtitle?: string; onClose: () => void; children: React.ReactNode; wide?: boolean }) {
  const { t } = useI18n();
  // while a drawer is open, a print shows the drawer only (the list behind it is not printed)
  useEffect(() => {
    document.body.classList.add('has-drawer');
    return () => document.body.classList.remove('has-drawer');
  }, []);
  return (
    <div className="drawer" role="dialog" aria-modal="true" aria-label={title}
         onKeyDown={(e) => { if (e.key === 'Escape') onClose(); }}>
      <div className="drawer__scrim" onClick={onClose} />
      <section className={`drawer__panel${wide ? ' drawer__panel--wide' : ''}`}>
        <header className="drawer__head">
          <div>
            <h2 className="drawer__title">{title}</h2>
            {subtitle && <div className="muted small">{subtitle}</div>}
          </div>
          <button type="button" className="drawer__close" onClick={onClose} aria-label={t('close')} autoFocus>×</button>
        </header>
        <div className="drawer__body">{children}</div>
      </section>
    </div>
  );
}

/** A small coloured label (statuses). */
export function Chip({ tone = 'neutral', children }: { tone?: 'neutral' | 'blue' | 'green' | 'amber' | 'red' | 'grey'; children: React.ReactNode }) {
  return <span className={`chip chip--${tone}`}>{children}</span>;
}

/** A number card. */
export function Stat({ label, value, tone }: { label: string; value: React.ReactNode; tone?: 'green' | 'red' | 'amber' }) {
  return (
    <div className={`stat${tone ? ` stat--${tone}` : ''}`}>
      <div className="stat__label">{label}</div>
      <div className="stat__value">{value}</div>
    </div>
  );
}

export function Empty({ children }: { children: React.ReactNode }) {
  return <div className="empty-row">{children}</div>;
}

/** A search box with a magnifier. */
export function SearchBox({ value, onChange, placeholder, autoFocus }:
  { value: string; onChange: (v: string) => void; placeholder: string; autoFocus?: boolean }) {
  return (
    <label className="search">
      <svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" aria-hidden="true">
        <circle cx="11" cy="11" r="7" /><path d="M20 20l-3.5-3.5" />
      </svg>
      <input type="search" value={value} placeholder={placeholder} aria-label={placeholder} autoFocus={autoFocus}
             onChange={(e) => onChange(e.target.value)} />
    </label>
  );
}

/** Wait a little after typing before searching. */
export function useDebounced<T>(value: T, ms = 300): T {
  const [v, setV] = useState(value);
  useEffect(() => { const t = setTimeout(() => setV(value), ms); return () => clearTimeout(t); }, [value, ms]);
  return v;
}

/** A round badge with the first letters of a name (as in the design: "OK", "LM", "مم"). */
export function Avatar({ name, size = 'md' }: { name: string; size?: 'sm' | 'md' }) {
  const parts = name.trim().split(/\s+/).filter(Boolean);
  const letters = (parts.length > 1 ? parts[0].charAt(0) + parts[1].charAt(0) : (parts[0] ?? '?').slice(0, 2)).toUpperCase();
  return <span className={`avatar avatar--${size}`} aria-hidden="true">{letters}</span>;
}

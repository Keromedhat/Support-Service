import { createContext, useCallback, useContext, useEffect, useRef, useState, type ReactNode } from 'react';
import { useI18n } from '../lib/i18n';

/* One small question, asked inside the app instead of the browser's own window.prompt: a styled panel
   with a label, a field and two buttons, in the screen's language, closed with Escape or Cancel.
   A page calls `const ask = useAsk()` and awaits it: the answer is the text, or null when it is cancelled. */

export type AskOptions = {
  title: string;            // the question
  label?: string;           // the small label over the field
  hint?: string;            // a line under the field
  defaultValue?: string;
  placeholder?: string;
  multiline?: boolean;      // a textarea (a list of slots, a long reason)
  type?: 'text' | 'number' | 'date';
  min?: number;
  max?: number;
  confirm?: string;         // the button's words; "OK" by default
  required?: boolean;       // an empty answer is not accepted
};

type Ask = (o: AskOptions) => Promise<string | null>;
const Ctx = createContext<Ask>(async () => null);
export const useAsk = () => useContext(Ctx);

export function AskProvider({ children }: { children: ReactNode }) {
  const { t } = useI18n();
  const [req, setReq] = useState<{ o: AskOptions; resolve: (v: string | null) => void } | null>(null);
  const [value, setValue] = useState('');
  const [bad, setBad] = useState('');
  const input = useRef<HTMLInputElement | HTMLTextAreaElement | null>(null);

  const ask = useCallback<Ask>((o) => new Promise((resolve) => {
    setValue(o.defaultValue ?? '');
    setBad('');
    setReq({ o, resolve });
  }), []);

  useEffect(() => {
    if (!req) return;
    const el = input.current;
    el?.focus();
    if (el && 'select' in el && !req.o.multiline) el.select();
  }, [req]);

  const close = (answer: string | null) => { req?.resolve(answer); setReq(null); };
  const send = () => {
    if (!req) return;
    const v = value.trim();
    if (req.o.required && !v) { setBad(t('requiredField')); return; }
    if (req.o.type === 'number' && v !== '') {
      const n = Number(v);
      if (!Number.isFinite(n) || (req.o.min != null && n < req.o.min) || (req.o.max != null && n > req.o.max)) {
        setBad(t('numberOutOfRange')); return;
      }
    }
    close(v);
  };

  return (
    <Ctx.Provider value={ask}>
      {children}
      {req && (
        <div className="drawer" role="dialog" aria-modal="true" aria-label={req.o.title}
             onKeyDown={(e) => { if (e.key === 'Escape') close(null); }}>
          <div className="drawer__scrim" onClick={() => close(null)} />
          <section className="drawer__panel" style={{ maxWidth: 460 }}>
            <header className="drawer__head">
              <div><h2 className="drawer__title">{req.o.title}</h2>
                {req.o.hint && <div className="muted small">{req.o.hint}</div>}</div>
              <button type="button" className="drawer__close" onClick={() => close(null)} aria-label={t('close')} autoFocus>×</button>
            </header>
            <div className="drawer__body">
              <form onSubmit={(e) => { e.preventDefault(); send(); }}>
                <label className="field">
                  {req.o.label && <span className="field__label">{req.o.label}</span>}
                  {req.o.multiline
                    ? <textarea ref={(el) => { input.current = el; }} className="field__input field__textarea" rows={5}
                                value={value} placeholder={req.o.placeholder}
                                onChange={(e) => { setValue(e.target.value); setBad(''); }} />
                    : <input ref={(el) => { input.current = el; }} className="field__input"
                             type={req.o.type ?? 'text'} min={req.o.min} max={req.o.max}
                             value={value} placeholder={req.o.placeholder}
                             onChange={(e) => { setValue(e.target.value); setBad(''); }} />}
                  {bad && <span className="field__error">{bad}</span>}
                </label>
                <div className="row" style={{ justifyContent: 'flex-end', gap: 8, marginTop: 12 }}>
                  <button type="button" className="btn btn--ghost btn--small" onClick={() => close(null)}>{t('cancel')}</button>
                  <button type="submit" className="btn btn--primary btn--small">{req.o.confirm ?? t('save')}</button>
                </div>
              </form>
            </div>
          </section>
        </div>
      )}
    </Ctx.Provider>
  );
}

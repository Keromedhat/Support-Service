import { useEffect, useRef, useState, type ReactNode } from 'react';
import { useLocation } from 'react-router-dom';
import { useLang } from './core';

/* The visitor assistant. It answers from the database through the "course-assistant" edge function:
   prices, dates and seats are fixed templates built from api.public_courses — never written here.
   The site does not take bookings: the assistant says booking is with the centre and gives its number. */

type Row = { label: string; value: string; strong?: boolean; block?: boolean };
type Msg = { who: 'bot' | 'user'; text: string; lead?: string; rows?: Row[] };

/* A phone number in an answer opens WhatsApp. Anything shorter (a price, a year, a seat count) stays text. */
function Phones({ text }: { text: string }) {
  const out: ReactNode[] = [];
  const re = /(\+?\d[\d\s-]{8,}\d)/g;
  let last = 0;
  let m: RegExpExecArray | null;
  while ((m = re.exec(text)) !== null) {
    const digits = m[0].replace(/\D/g, '');
    if (digits.length < 10) continue;
    if (m.index > last) out.push(text.slice(last, m.index));
    out.push(<a key={`${m.index}-${digits}`} className="cb-phone" href={`https://wa.me/${digits}`} target="_blank" rel="noopener noreferrer">{m[0]}</a>);
    last = m.index + m[0].length;
  }
  if (last < text.length) out.push(text.slice(last));
  return <>{out}</>;
}

/* The database may hold Arabic-Indic digits. The panel writes 0-9 everywhere, like the rest of the site. */
const latin = (text: string) => (text ?? '').replace(/[\u0660-\u0669\u06F0-\u06F9]/g, (d) => {
  const code = d.charCodeAt(0);
  return String(code - (code >= 0x06F0 ? 0x06F0 : 0x0660));
});

function BotText({ msg }: { msg: Msg }) {
  const rows = msg.rows ?? [];
  if (!rows.length) return <div className="cb-msg cb-msg--bot"><Phones text={latin(msg.lead || msg.text)} /></div>;
  return (
    <div className="cb-msg cb-msg--bot cb-msg--rows">
      {msg.lead && <div className="cb-lead"><Phones text={latin(msg.lead)} /></div>}
      <dl className="cb-rows">
        {rows.map((r, i) => (
          <div className={`cb-row${r.block ? ' cb-row--block' : r.strong ? ' cb-row--stack' : ''}`} key={`${i}-${r.label}`}>
            <dt>{r.label}</dt>
            {r.value ? <dd><bdi>{<Phones text={latin(r.value)} />}</bdi></dd> : null}
          </div>
        ))}
      </dl>
    </div>
  );
}

/* The function's name is whatever it was called when it was created: deployed from the dashboard
   editor it came out as "course_assistant", from the CLI as "course-assistant". Both are the same
   function, so try the dashboard name first and fall back to the other one; whichever answers is
   remembered for the rest of the visit. VITE_ASSISTANT_URL, when set, wins and is used as given. */
const fnCandidates = (): string[] => {
  const explicit = import.meta.env.VITE_ASSISTANT_URL as string | undefined;
  if (explicit) return [explicit];
  const base = import.meta.env.VITE_SUPABASE_URL as string | undefined;
  if (!base) return [];
  const root = `${base.replace(/\/$/, '')}/functions/v1`;
  return [`${root}/course_assistant`, `${root}/course-assistant`];
};
let fnUrl: string | null = null;

/** A missing function name answers 404 with Supabase's NOT_FOUND body; anything else means it resolved. */
async function callFn(init?: RequestInit): Promise<Response> {
  const urls = fnUrl ? [fnUrl] : fnCandidates();
  if (!urls.length) throw new Error('no endpoint');
  let last: Response | null = null;
  for (const url of urls) {
    const r = await fetch(url, init);
    if (!fnUrl && r.status === 404) {
      const body = await r.clone().text().catch(() => '');
      if (/NOT_FOUND|not found/i.test(body)) { last = r; continue; }
    }
    fnUrl = url;
    return r;
  }
  throw new Error(`assistant function not found (${last ? last.status : 'no response'})`);
}

const sessionId = () => {
  try {
    const k = 'course_bot_sid';
    let v = localStorage.getItem(k);
    if (!v) { v = 's_' + Math.random().toString(36).slice(2) + Date.now().toString(36); localStorage.setItem(k, v); }
    return v;
  } catch { return 's_' + Math.random().toString(36).slice(2); }
};

export function Assistant() {
  const { t, lang } = useLang();
  const { pathname } = useLocation();
  const courseId = (() => { const m = /^\/course\/(\d+)/.exec(pathname); return m ? Number(m[1]) : null; })();
  const part: 'courses' | 'counselling' = pathname.startsWith('/counsellors') ? 'counselling' : 'courses';

  const [open, setOpen] = useState(false);
  const [msgs, setMsgs] = useState<Msg[]>([]);
  const [quick, setQuick] = useState<string[]>([]);
  const [menu, setMenu] = useState<{ courses: string[]; counselling: string[] } | null>(null);
  const [step, setStep] = useState<'branch' | 'questions' | null>(null);
  const [branch, setBranch] = useState<'courses' | 'counselling' | null>(null);
  /* which section the panel is on. The two tabs at the top own it, so the visitor can switch section at
     any moment — before the first question, after ten answers, or after a course detail came back. */
  const [tab, setTab] = useState<'courses' | 'counselling'>(part);
  const [text, setText] = useState('');
  const [busy, setBusy] = useState(false);

  const [down, setDown] = useState(false);
  const [awaitAge, setAwaitAge] = useState(false);
  const body = useRef<HTMLDivElement>(null);
  const input = useRef<HTMLInputElement>(null);
  const greeted = useRef(false);

  const welcome = t('botGreet');

  useEffect(() => {
    if (body.current) body.current.scrollTop = body.current.scrollHeight;
  }, [msgs, busy]);

  /* moving to another page closes the panel: on a phone it covers the whole screen, and a visitor
     who tapped a nav link expects to land on that page, not on the conversation */
  useEffect(() => { setOpen(false); }, [pathname]);

  useEffect(() => {
    if (!open) return;
    const onKey = (e: KeyboardEvent) => { if (e.key === 'Escape') setOpen(false); };
    document.addEventListener('keydown', onKey);
    return () => document.removeEventListener('keydown', onKey);
  }, [open]);

  async function loadContact() {
    try {
      const r = await callFn({ method: 'GET' });
      const d = await r.json();
      if (!d?.ok) setDown(true);
    } catch { setDown(true); }
  }

  /* The questions menu, always reachable: some answers come back with no quick questions at all
     (a counsellor match, for one), so the header button opens it again. Step one is the section,
     step two is that section's questions — both come from the function, with a local fallback. */
  const fallbackQuestions = (b: 'courses' | 'counselling') => (b === 'courses' ? t('botQCourses') : t('botQCounselling')).split('|');

  function showMenu() {
    setBranch(tab);
    setStep('questions');
    setQuick(menu?.[tab] ?? fallbackQuestions(tab));
  }

  /* Switching section changes two things only: which tab is on, and which quick questions are shown.
     Nothing is appended to the conversation — a visitor who taps the tabs back and forth must not fill
     the panel with lines — and nothing already said is cleared. */
  function switchTab(b: 'courses' | 'counselling') {
    setTab(b);
    setBranch(b);
    setStep('questions');
    setAwaitAge(false);
    setQuick(menu?.[b] ?? fallbackQuestions(b));
    setTimeout(() => input.current?.focus(), 60);
  }

  function openPanel() {
    setOpen(true);
    if (!greeted.current) {
      greeted.current = true;
      // the first open follows the page; after that the visitor's own tab is kept, even across closing
      setTab(part);
      setMsgs([{ who: 'bot', text: welcome }]);
      setQuick(t('botQuick').split('|'));
    }
    loadContact();
    setTimeout(() => input.current?.focus(), 120);
  }

  async function ask(question: string, forPart?: 'courses' | 'counselling') {
    const q = question.trim();
    if (!q || busy) return;
    setMsgs((m) => [...m, { who: 'user', text: q }]);
    setText(''); setBusy(true); setQuick([]); setStep(null);
    try {
      const r = await callFn({
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ question: q, course_id: courseId, session_id: sessionId(), part: forPart ?? tab, lang, awaiting_age: awaitAge }),
      });
      const d = await r.json();
      setMsgs((m) => [...m, { who: 'bot', text: (d && d.answer) || t('botDown'), lead: d?.lead, rows: Array.isArray(d?.items) ? d.items : undefined }]);
      setAwaitAge(d?.ask_age === true);
      if (Array.isArray(d?.quick)) setQuick(d.quick);
      if (d?.menu && Array.isArray(d.menu.courses) && Array.isArray(d.menu.counselling)) setMenu(d.menu);
    } catch {
      setMsgs((m) => [...m, { who: 'bot', text: t('botDown') }]);
    } finally {
      setBusy(false);
      setTimeout(() => input.current?.focus(), 60);
    }
  }

  return (
    <div className={`cb-wrap cb-wrap--${lang === 'ar' ? 'left' : 'right'}${open ? ' is-open' : ''}`} dir={lang === 'ar' ? 'rtl' : 'ltr'}>
      <div className="cb-panel" role="dialog" aria-modal="false" aria-label={t('botHelp')} hidden={!open}>
        <div className="cb-head">
          <span className="cb-head__icon" aria-hidden="true">
            <svg viewBox="0 0 24 24" width="22" height="22" fill="none" stroke="currentColor" strokeWidth="1.6" strokeLinecap="round">
              <path d="M12 2.6v2.2" /><circle cx="12" cy="1.9" r="1.1" fill="currentColor" />
              <rect x="3.6" y="5.2" width="16.8" height="13.2" rx="4.2" />
              <circle cx="8.9" cy="11" r="1.5" fill="currentColor" /><circle cx="15.1" cy="11" r="1.5" fill="currentColor" />
              <path d="M9.2 14.7c.9.7 1.8 1 2.8 1s1.9-.3 2.8-1" /><path d="M1.6 10.4v3.4M22.4 10.4v3.4" />
            </svg>
          </span>
          <button type="button" className="cb-menu" onClick={showMenu} aria-label={t('botMenu')}>
            <svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" aria-hidden="true">
              <path d="M4 6h16M4 12h16M4 18h10" />
            </svg>
            <span>{t('botMenu')}</span>
          </button>
          <button type="button" className="cb-close" onClick={() => setOpen(false)} aria-label={t('close')}>✕</button>
        </div>

        <div className="cb-tabs" role="tablist" aria-label={t('botMenu')}>
          {(['courses', 'counselling'] as const).map((b) => (
            <button key={b} type="button" role="tab" aria-selected={tab === b} className={tab === b ? 'is-on' : ''}
                    onClick={() => switchTab(b)}>
              {b === 'courses' ? t('botMenuCourses') : t('botMenuCounselling')}
            </button>
          ))}
        </div>

        <div className="cb-body" ref={body} role="log" aria-live="polite">
          {msgs.map((m, i) => (m.who === 'bot' ? <BotText key={i} msg={m} /> : <div key={i} className="cb-msg cb-msg--user">{m.text}</div>))}
          {busy && <div className="cb-typing" aria-label={t('botTyping')}><i /><i /><i /></div>}
          {step !== 'branch' && quick.length > 0 && !busy && (
            <div className="cb-chips">
              {quick.map((q) => <button key={q} type="button" className="cb-chip" onClick={() => ask(q, branch ?? undefined)}>{q}</button>)}
            </div>
          )}
        </div>

        {down && <div className="cb-contact cb-contact--warn">{t('botDown')}</div>}

        <form className="cb-foot" onSubmit={(e) => { e.preventDefault(); ask(text); }}>
          <input ref={input} value={text} onChange={(e) => setText(e.target.value)} placeholder={t('botPlaceholder')}
                 aria-label={t('botPlaceholder')} maxLength={500} />
          <button type="submit" disabled={busy || !text.trim()} aria-label={t('botSend')}>
            <svg viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round">
              <path d="M22 2 11 13" /><path d="M22 2 15 22l-4-9-9-4Z" />
            </svg>
          </button>
        </form>
      </div>

      <button type="button" className="cb-capsule" onClick={openPanel} aria-label={t('botHelp')} hidden={open}>
        <span className="cb-capsule__icon" aria-hidden="true">
          <svg viewBox="0 0 24 24" width="22" height="22" fill="none" stroke="currentColor" strokeWidth="1.6" strokeLinecap="round">
            <path d="M12 2.6v2.2" /><circle cx="12" cy="1.9" r="1.1" fill="currentColor" />
            <rect x="3.6" y="5.2" width="16.8" height="13.2" rx="4.2" />
            <circle cx="8.9" cy="11" r="1.5" fill="currentColor" /><circle cx="15.1" cy="11" r="1.5" fill="currentColor" />
            <path d="M9.2 14.7c.9.7 1.8 1 2.8 1s1.9-.3 2.8-1" />
          </svg>
        </span>
      </button>
    </div>
  );
}

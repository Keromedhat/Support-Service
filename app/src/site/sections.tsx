/* =====================================================================================
   The sections brought over from the OLD public site: the hero with the candle, the
   vision / about / message cards, the five-stage strip, the opening mosaic, the content
   stages with their next-stage button, the theme switch and the three-column footer.

   The markup and the class names are the old site's own (its stylesheet is loaded as
   legacy.css, before site.css), and every text and picture comes from oldTexts.ts, copied
   out of its bundle. Nothing here is rewritten in our own words.
   ===================================================================================== */
import { useEffect, useState } from 'react';
import { Link } from 'react-router-dom';
import { useLang } from './core';
import { OLD, type Bi } from './oldTexts';

const pick = (b: Bi, lang: string) => (lang === 'ar' ? b.ar : b.en);

export const goTo = (id: string) => {
  const el = document.getElementById(id);
  if (el) el.scrollIntoView({ behavior: 'smooth', block: 'start' });
};

/* ---------- the theme: light (default), dark, candle — the old site's two buttons ---------- */
export type Theme = 'light' | 'dark' | 'candle';
const THEME_KEY = 'ss-theme';

export function useTheme() {
  const [theme, setTheme] = useState<Theme>(() => {
    try {
      const saved = localStorage.getItem(THEME_KEY) as Theme | null;
      if (saved === 'dark' || saved === 'candle' || saved === 'light') return saved;
    } catch { /* private mode */ }
    return 'light';
  });
  useEffect(() => {
    const html = document.documentElement;
    if (theme === 'dark') html.dataset.theme = 'dark'; else delete html.dataset.theme;
    html.classList.toggle('is-candle', theme === 'candle');
    try { localStorage.setItem(THEME_KEY, theme); } catch { /* private mode */ }
  }, [theme]);
  return { theme, setTheme };
}

export function ThemeButtons({ theme, setTheme }: { theme: Theme; setTheme: (t: Theme) => void }) {
  const { lang } = useLang();
  return (
    <>
      <button type="button" className="s-theme" aria-pressed={theme === 'candle'}
              title={pick(OLD.themes.candle, lang)} aria-label={pick(OLD.themes.candle, lang)}
              onClick={() => setTheme(theme === 'candle' ? 'light' : 'candle')}>
        <svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d="M9 11h6v10H9zM12 11V8M12 3c1.6 1.4 1.6 3.2 0 4.5-1.6-1.3-1.6-3.1 0-4.5z" /></svg>
      </button>
      <button type="button" className="s-theme" aria-pressed={theme === 'dark'}
              title={pick(OLD.themes.dark, lang)} aria-label={pick(OLD.themes.dark, lang)}
              onClick={() => setTheme(theme === 'dark' ? 'light' : 'dark')}>
        <svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d="M20 14.5A8 8 0 1 1 9.5 4a6.5 6.5 0 0 0 10.5 10.5z" /></svg>
      </button>
    </>
  );
}

/* ---------- the candle that opens the page (the old site's own drawing) ---------- */
const CANDLE = '<svg class="s-candle" viewBox="0 0 80 120" width="80" height="120" aria-hidden="true"><defs><radialGradient id="cGlow" cx="50%" cy="50%" r="50%"><stop offset="0%" stop-color="#FFD98A" stop-opacity=".8"></stop><stop offset="45%" stop-color="#FFC24D" stop-opacity=".28"></stop><stop offset="100%" stop-color="#FFC24D" stop-opacity="0"></stop></radialGradient><linearGradient id="cFlame" x1="0" y1="1" x2="0" y2="0"><stop offset="0%" stop-color="#FF7A1A"></stop><stop offset="50%" stop-color="#FFC43D"></stop><stop offset="100%" stop-color="#FFF6CC"></stop></linearGradient><linearGradient id="cWax" x1="0" y1="0" x2="1" y2="0"><stop offset="0%" stop-color="#E6DBC6"></stop><stop offset="45%" stop-color="#FFFBF2"></stop><stop offset="100%" stop-color="#D8CAB0"></stop></linearGradient></defs><circle class="s-candle__glow" cx="40" cy="28" r="32" fill="url(#cGlow)"></circle><path class="s-candle__smoke" d="M40 38 C36 32 44 28 40 22 C36 16 43 12 40 6" fill="none" stroke="#9AA6B5" stroke-width="1.4" stroke-linecap="round"></path><g class="s-candle__light"><g class="s-candle__sway"><g class="s-candle__flame"><path d="M40 8 C47 21 50 30 46 38 C44 42 36 42 34 38 C30 30 33 21 40 8 Z" fill="url(#cFlame)"></path><path d="M40 23 C43 29 43 35 41 38 C40 39 38 39 38 37 C37 33 38 28 40 23 Z" fill="#FFFDF0" opacity=".92"></path></g></g></g><circle class="s-candle__spark" cx="40" cy="39" r="3" fill="#FFF3B0"></circle><path d="M40 38 V46" stroke="#3B2F25" stroke-width="2" stroke-linecap="round"></path><circle class="s-candle__ember" cx="40" cy="38.5" r="1.4" fill="#FF8A1F"></circle><path d="M26 48 Q40 44 54 48 V108 Q40 112 26 108 Z" fill="url(#cWax)"></path><path d="M26 48 Q40 44 54 48 Q52 52 50 51 Q48 60 46 51 Q40 53 34 51 Q32 57 30 51 Q27 51 26 48 Z" fill="#FFFDF7"></path><path class="s-candle__warm" d="M26 48 Q40 44 54 48 V70 Q40 74 26 70 Z" fill="#FFC24D"></path><ellipse cx="40" cy="110" rx="22" ry="4" fill="#113B6D" opacity=".12"></ellipse></svg>';

/* ---------- the opening: the hero is "من نحن" on the old site, so it carries id="about" ---------- */
export function OldHero() {
  const { lang } = useLang();
  return (
    <section className="s-hero" id="about">
      <div className="s-wrap s-hero__row">
        <div className="s-hero__text">
          <h1 className="s-title-candle">
            <span style={{ display: 'contents' }} dangerouslySetInnerHTML={{ __html: CANDLE }} />
            <span>{pick(OLD.hero.title, lang)}</span>
          </h1>
          <p className="s-slogan"><span>{pick(OLD.hero.slogan, lang)}</span></p>
          <p>{pick(OLD.hero.sub, lang)}</p>
          <div className="s-hero__btns">
            <a href="#about-more" className="s-btn" onClick={(e) => { e.preventDefault(); goTo('about-more'); }}>
              {pick(OLD.hero.ctaAbout, lang)}
              <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d="M12 5v14M6 13l6 6 6-6" /></svg>
            </a>
            <a href="#courses" className="s-btn s-btn--ghost" onClick={(e) => { e.preventDefault(); goTo('courses'); }}>
              {pick(OLD.hero.ctaCourses, lang)}
            </a>
          </div>
        </div>
        <div className="s-hero__art"><img alt="" src="/logo.png" /></div>
      </div>
    </section>
  );
}

const CARD_ICONS = [
  'M2 12s3.5-7 10-7 10 7 10 7-3.5 7-10 7S2 12 2 12zM12 15a3 3 0 1 0 0-6 3 3 0 0 0 0 6z',           /* الرؤية */
  'M3 20v-1a5 5 0 0 1 10 0v1M8 11a3.5 3.5 0 1 0 0-7 3.5 3.5 0 0 0 0 7zM14 20v-1a5 5 0 0 1 7-4.6M17 11a3 3 0 1 0 0-6', /* من نحن */
  'M12 21a9 9 0 1 0 0-18 9 9 0 0 0 0 18zM15.5 8.5l-2 5-5 2 2-5z',                                   /* الرسالة */
];

/* ---------- the cards + "نرافق الإنسان" + the five-stage strip ---------- */
export function OldAbout({ onPick }: { onPick: (i: number) => void }) {
  const { lang } = useLang();
  return (
    <section className="s-band" id="about-more">
      <div className="s-wrap">
        <div className="s-steps3">
          {OLD.cards.map((c, i) => (
            <article key={i} className={`s-step3${i === 0 ? ' s-step3--quote' : ''}`}>
              <h2>
                <span className="s-step3__icon">
                  <svg width="22" height="22" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d={CARD_ICONS[i]} /></svg>
                </span>
                {pick(c.title, lang)}
              </h2>
              <p>{pick(c.text, lang)}</p>
            </article>
          ))}
        </div>
        <div className="s-center-head">
          <h2 className="s-h2">{pick(OLD.serve.title, lang)}</h2>
          <p className="s-muted">{pick(OLD.serve.intro, lang)}</p>
        </div>
        <ol className="s-stages">
          {OLD.strip.map((s, i) => (
            <li key={i}>
              <button type="button" className="s-stage" onClick={() => onPick(i)}>
                <span className="s-stage__num">{s.n}</span>
                <strong>{pick(s.name, lang)}</strong>
                <span>{pick(s.short, lang)}</span>
              </button>
            </li>
          ))}
        </ol>
      </div>
    </section>
  );
}

/* ---------- the opening mosaic (a picture opens full size, as on the old site) ---------- */
export function OldOpening() {
  const { lang } = useLang();
  const [zoom, setZoom] = useState<string | null>(null);
  return (
    <section className="s-band s-band--white s-open" id="opening">
      <div className="s-wrap">
        <div className="s-open__head">
          <span className="s-badge"><span className="s-dot" /> {pick(OLD.opening.badge, lang)}</span>
          <h2 className="s-h2">{pick(OLD.opening.title, lang)}</h2>
          <p className="s-open__place">{pick(OLD.opening.place, lang)}</p>
          <p className="s-muted">{pick(OLD.opening.text, lang)}</p>
        </div>
        <div className="s-mosaic">
          {OLD.opening.items.map((it) => (
            <button key={it.src} type="button" className={`s-mosaic__item${it.main ? ' is-main' : ''}${it.wide ? ' is-wide' : ''}`}
                    aria-label={pick(it.cap, lang)} onClick={() => setZoom(it.src)}>
              <img alt={pick(it.cap, lang)} loading="lazy" src={it.src} />
              <span className="s-mosaic__cap">{pick(it.cap, lang)}</span>
            </button>
          ))}
        </div>
      </div>
      {zoom && (
        <div className="s-lightbox" role="dialog" aria-modal="true" onClick={() => setZoom(null)}
             onKeyDown={(e) => { if (e.key === 'Escape') setZoom(null); }}>
          <img src={zoom} alt="" />
          <button type="button" className="s-x" aria-label={lang === 'ar' ? 'إغلاق' : 'Close'} autoFocus onClick={() => setZoom(null)}>×</button>
        </div>
      )}
    </section>
  );
}

/* ---------- محتوانا: the five stages with their next-stage button ---------- */
export function OldContent({ stage, setStage }: { stage: number; setStage: (i: number) => void }) {
  const { lang } = useLang();
  const s = OLD.stages[stage];
  const last = stage === OLD.stages.length - 1;
  return (
    <section className="s-band" id="content">
      <div className="s-wrap s-tourhead">
        <span className="s-badge"><span className="s-dot" /> {pick(OLD.content.badge, lang)}</span>
        <div>
          <h2 className="s-page__title">{pick(OLD.content.title, lang)} <span className="s-years">{pick(OLD.content.years, lang)}</span></h2>
          <p className="s-page__lead">{pick(OLD.content.lead, lang)}</p>
        </div>
      </div>
      <div className="s-stagebar">
        <div className="s-wrap">
          <div className="s-stagebar__row" role="tablist" aria-label={pick(OLD.content.badge, lang)}>
            {OLD.stages.map((st, i) => (
              <button key={i} type="button" role="tab" aria-selected={i === stage}
                      className={`s-stagebtn${i === stage ? ' is-on' : ''}${i < stage ? ' is-done' : ''}`}
                      onClick={() => setStage(i)}>
                <span className="s-stagebtn__num">{i + 1}</span>
                <span className="s-stagebtn__name">{pick(st.name, lang)}</span>
              </button>
            ))}
          </div>
        </div>
      </div>
      <div className="s-wrap">
        <header className="s-stagehead">
          <span className="s-pill">{pick(s.pill, lang)}</span>
          <h2 className="s-h2">{pick(s.name, lang)}</h2>
          <p className="s-muted">{pick(s.intro, lang)}</p>
        </header>
        <ol className="s-flow">
          {s.programs.map((p, i) => (
            <li key={i} className="s-flow__item">
              <div className="s-box s-flow__card">
                <div className="s-flow__top"><h3 dir="auto">{pick(p.title, lang)}</h3></div>
                <p className="s-flow__short">{pick(p.short, lang)}</p>
                {(pick(p.details, lang) || p.points.length > 0) && (
                  <details className="s-more">
                    <summary>{lang === 'ar' ? 'التفاصيل' : 'Details'}</summary>
                    {pick(p.details, lang) && <p>{pick(p.details, lang)}</p>}
                    {p.points.length > 0 && (
                      <ul className="s-points">{p.points.map((pt, j) => <li key={j}>{pick(pt, lang)}</li>)}</ul>
                    )}
                  </details>
                )}
              </div>
            </li>
          ))}
        </ol>
        <p className="s-impact"><span className="s-dot" /> {pick(s.impact, lang)}</p>
        <nav className="s-pager">
          {s.prev
            ? <button type="button" className="s-btn s-btn--ghost" onClick={() => setStage(stage - 1)}>{pick(s.prev, lang)}</button>
            : <span />}
          {s.next && !last && (
            <button type="button" className="s-btn" onClick={() => setStage(stage + 1)}>{pick(s.next, lang)}</button>
          )}
          {last && (
            <button type="button" className="s-btn" onClick={() => goTo('courses')}>{pick(s.next!, lang)}</button>
          )}
        </nav>
      </div>
    </section>
  );
}

/* ---------- the three-column footer of the old site ---------- */
export function OldFooter() {
  const { lang, t } = useLang();
  return (
    <footer className="s-foot">
      <div className="s-wrap s-foot__row">
        <span className="s-foot__brand">
          <img src="/logo-sm.png" alt="" width={26} height={26} onError={(e) => { e.currentTarget.style.display = 'none'; }} />
          {' '}{pick(OLD.footer.brand, lang)}
        </span>
        <span className="s-foot__links">
          {OLD.footer.links.map((l, i) => (
            <span key={l.href}>
              {i > 0 && ' · '}
              <a href={l.href} onClick={(e) => { e.preventDefault(); goTo(l.href.replace('/#', '')); }}>{pick(l.label, lang)}</a>
            </span>
          ))}
          {/* the old site has no counsellors page; ours does, so it is reachable from the footer too */}
          <span> · <Link to="/counsellors">{t('navCounsellors')}</Link></span>
        </span>
        <span>{pick(OLD.footer.tag, lang)}</span>
      </div>
    </footer>
  );
}

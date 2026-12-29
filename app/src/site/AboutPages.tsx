import { useEffect, useState, type ReactNode } from 'react';
import { Link } from 'react-router-dom';
import { useLang } from './core';
import { useContent } from './siteContent';


function usePageTitle(key: 'navAbout' | 'navContent') {
  const { t, lang } = useLang();
  useEffect(() => {
    const site = t('siteName');
    document.title = `${t(key)} – ${site}`;
    return () => { document.title = site; };
  }, [key, t, lang]);
}

/** Line icons for the three cards: an eye (vision), people (who we are), a compass (mission). */
const cardIcons = [
  'M2 12s3.5-7 10-7 10 7 10 7-3.5 7-10 7S2 12 2 12zM12 15a3 3 0 1 0 0-6 3 3 0 0 0 0 6z',
  'M3 20v-1a5 5 0 0 1 10 0v1M8 11a3.5 3.5 0 1 0 0-7 3.5 3.5 0 0 0 0 7zM14 20v-1a5 5 0 0 1 7-4.6M17 11a3 3 0 1 0 0-6',
  'M12 21a9 9 0 1 0 0-18 9 9 0 0 0 0 18zM15.5 8.5l-2 5-5 2 2-5z',
];

/* ---------- the pieces (used by the home tour and by the separate pages) ---------- */

/** Vision / who we are / mission cards, then the 5 life stages. A stage click calls onStage (tour) or opens /content (page). */
export function AboutBlocks({ onStage, after }: { onStage?: (i: number) => void; after?: ReactNode }) {
  const { about, segments } = useContent();
  return (
    <div className="s-wrap">
      <div className="s-steps3">
        {[about.vision, about.who, about.mission].map((b, i) => (
          <article key={b.title} className={`s-step3${i === 0 ? ' s-step3--quote' : ''}`}>
            <h2><span className="s-step3__icon"><svg width="22" height="22" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d={cardIcons[i]} /></svg></span>{b.title}</h2>
            <p>{b.text}</p>
          </article>
        ))}
      </div>

      <div className="s-center-head">
        <h2 className="s-h2">{about.serveTitle}</h2>
        <p className="s-muted">{about.serveIntro}</p>
      </div>
      <ol className="s-stages">
        {segments.map((s, i) => (
          <li key={s.id}>
            {onStage ? (
              <button type="button" className="s-stage" onClick={() => onStage(i)}>
                <span className="s-stage__num">{i + 1}</span>
                <strong>{s.name}</strong>
                <span>{s.short}</span>
              </button>
            ) : (
              <Link to={`/content#${s.id}`} className="s-stage">
                <span className="s-stage__num">{i + 1}</span>
                <strong>{s.name}</strong>
                <span>{s.short}</span>
              </Link>
            )}
          </li>
        ))}
      </ol>
      {after && <div className="s-center-head">{after}</div>}
    </div>
  );
}

/** The fixed stage bar + the programs of one stage + the pager. */
export function ContentBlocks({ idx, go, last }: { idx: number; go: (i: number, scroll?: boolean) => void; last: ReactNode }) {
  const { t, lang } = useLang();
  const { segments } = useContent();
  const [back, fwd] = lang === 'ar' ? ['→', '←'] : ['←', '→'];
  const s = segments[idx];
  const prev = idx > 0 ? segments[idx - 1] : null;
  const next = idx < segments.length - 1 ? segments[idx + 1] : null;
  return (
    <>
      <div className="s-stagebar">
        <div className="s-wrap">
          <div className="s-stagebar__row" role="tablist" aria-label={t('navContent')}>
            {segments.map((x, i) => (
              <button key={x.id} type="button" role="tab" aria-selected={i === idx}
                      className={`s-stagebtn${i === idx ? ' is-on' : ''}${i < idx ? ' is-done' : ''}`} onClick={() => go(i)}>
                <span className="s-stagebtn__num">{i + 1}</span>
                <span className="s-stagebtn__name">{x.name}</span>
              </button>
            ))}
          </div>
        </div>
      </div>

      <div className="s-wrap">
        <header className="s-stagehead">
          <span className="s-pill">{t('stageOf', { n: idx + 1, all: segments.length })}</span>
          <h2 className="s-h2">{s.name}</h2>
          <p className="s-muted">{s.intro}</p>
        </header>

        <ol className="s-flow">
          {s.programs.map((p) => (
            <li key={p.name} className="s-flow__item">
              <div className="s-box s-flow__card">
                <div className="s-flow__top">
                  <h3 dir="auto">{p.name}</h3>
                  {p.tag && <span className="s-pill">{p.tag}</span>}
                </div>
                <p className="s-flow__short">{p.short}</p>
                <details className="s-more">
                  <summary>{t('moreDetails')}</summary>
                  <p>{p.brief}</p>
                  {p.points && <ul className="s-points">{p.points.map((x) => <li key={x}>{x}</li>)}</ul>}
                </details>
              </div>
            </li>
          ))}
        </ol>

        {s.impact && <p className="s-impact"><span className="s-dot" /> {s.impact}</p>}

        <nav className="s-pager">
          {prev ? <button type="button" className="s-btn s-btn--ghost" onClick={() => go(idx - 1, true)}>{back} {prev.name}</button> : <span />}
          {next ? <button type="button" className="s-btn" onClick={() => go(idx + 1, true)}>{t('nextStage')}: {next.name} {fwd}</button> : last}
        </nav>
      </div>
    </>
  );
}

/** The heading of the "Our content" part. */
export function ContentHead({ h1 }: { h1?: boolean }) {
  const { t } = useLang();
  const { contentIntro } = useContent();
  const Title = h1 ? 'h1' : 'h2';
  return (
    <>
      <span className="s-badge"><span className="s-dot" /> {t('navContent')}</span>
      <div>
        <Title className="s-page__title">{contentIntro.title} <span className="s-years">{contentIntro.years}</span></Title>
        <p className="s-page__lead">{contentIntro.lead}</p>
      </div>
    </>
  );
}

/** The opening of the centre: a photo mosaic (the first photo big); a click opens the photo large with next / previous. */
export function OpeningBlock() {
  const { t, lang } = useLang();
  const { opening } = useContent();
  const rtl = lang === 'ar';
  const [open, setOpen] = useState<number | null>(null);
  const n = opening.photos.length;
  const step = (d: number) => setOpen((i) => (i == null ? i : (i + d + n) % n));
  useEffect(() => {
    if (open == null) return;
    const key = (e: KeyboardEvent) => {
      if (e.key === 'Escape') setOpen(null);
      if (e.key === 'ArrowLeft') step(rtl ? 1 : -1);   // Arabic: left = next; English: right = next
      if (e.key === 'ArrowRight') step(rtl ? -1 : 1);
    };
    window.addEventListener('keydown', key);
    return () => window.removeEventListener('keydown', key);
  }, [open, rtl]); // eslint-disable-line react-hooks/exhaustive-deps
  const p = open == null ? null : opening.photos[open];
  return (
    <div className="s-wrap">
      <div className="s-open__head">
        <span className="s-badge"><span className="s-dot" /> {opening.badge}</span>
        <h2 className="s-h2">{opening.title}</h2>
        <p className="s-open__place">{opening.place}</p>
        <p className="s-muted">{opening.text}</p>
      </div>
      <div className="s-mosaic">
        {opening.photos.map((x, i) => (
          <button key={x.src} type="button" className={`s-mosaic__item${i === 0 ? ' is-main' : ''}${x.wide ? ' is-wide' : ''}`}
                  onClick={() => setOpen(i)} aria-label={x.caption}>
            <img src={x.src} alt={x.caption} loading="lazy" />
            <span className="s-mosaic__cap">{x.caption}</span>
          </button>
        ))}
      </div>
      {p && (
        <div className="s-lightbox s-lightbox--gallery" role="dialog" aria-modal="true" aria-label={p.caption} onClick={() => setOpen(null)}>
          <figure onClick={(e) => e.stopPropagation()}>
            <img src={p.src} alt={p.caption} />
            <figcaption>{p.caption} <span>{open! + 1} / {n}</span></figcaption>
          </figure>
          <button type="button" className="s-lb-nav s-lb-nav--prev" aria-label={t('photoPrev')} onClick={(e) => { e.stopPropagation(); step(-1); }}>{rtl ? '›' : '‹'}</button>
          <button type="button" className="s-lb-nav s-lb-nav--next" aria-label={t('photoNext')} onClick={(e) => { e.stopPropagation(); step(1); }}>{rtl ? '‹' : '›'}</button>
          <button type="button" className="s-x" aria-label={t('close')} autoFocus onClick={() => setOpen(null)}>×</button>
        </div>
      )}
    </div>
  );
}

/* ---------- the separate pages (/about and /content) ---------- */
export function AboutPage() {
  const { t } = useLang();
  const { about } = useContent();
  usePageTitle('navAbout');
  return (
    <>
      <section className="s-hero s-hero--page">
        <div className="s-wrap">
          <span className="s-badge"><span className="s-dot" /> {t('navAbout')}</span>
          <h1 className="s-page__title">{t('aboutTitle')}</h1>
          <p className="s-page__lead">{about.tagline}</p>
        </div>
      </section>
      <section className="s-band">
        <AboutBlocks after={<Link to="/content" className="s-btn">{t('seeAllContent')}</Link>} />
      </section>
    </>
  );
}

export function ContentPage() {
  const { t } = useLang();
  const { segments } = useContent();
  usePageTitle('navContent');
  const fromHash = () => Math.max(0, segments.findIndex((s) => `#${s.id}` === window.location.hash));
  const [idx, setIdx] = useState<number>(fromHash);
  useEffect(() => {
    const on = () => setIdx(fromHash());
    window.addEventListener('hashchange', on);
    return () => window.removeEventListener('hashchange', on);
  }, []);
  const go = (i: number, scroll = false) => {
    setIdx(i);
    window.history.replaceState(null, '', `#${segments[i].id}`);
    if (scroll) document.getElementById('stage')?.scrollIntoView({ behavior: 'smooth', block: 'start' });
  };
  return (
    <>
      <section className="s-hero s-hero--page">
        <div className="s-wrap"><ContentHead h1 /></div>
      </section>
      <section className="s-band s-band--tight" id="stage">
        <ContentBlocks idx={idx} go={go} last={<Link to="/" className="s-btn">{t('navHome')}</Link>} />
      </section>
    </>
  );
}

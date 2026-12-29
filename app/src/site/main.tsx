import '@fontsource/ibm-plex-sans-arabic/400.css';
import '@fontsource/ibm-plex-sans-arabic/500.css';
import '@fontsource/ibm-plex-sans-arabic/600.css';
import '@fontsource/ibm-plex-sans-arabic/700.css';
import { StrictMode, createContext, useCallback, useContext, useEffect, useState, type MouseEvent as ReactMouseEvent, type ReactNode } from 'react';
import { createRoot } from 'react-dom/client';
import { BrowserRouter, Link, NavLink, Route, Routes, useLocation, useNavigate, useParams, useSearchParams } from 'react-router-dom';
import { LangProvider, db, imageUrl, loadCourses, useLang, useShow, type Course, type Round } from './core';
import { Assistant } from './Assistant';
import { CounsellorList, CounsellorPage, BookContact } from './Counsellors';
import { OldAbout, OldContent, OldFooter, OldHero, OldOpening, ThemeButtons, goTo, useTheme } from './sections';
import { ApplySheet } from './Apply';
import { CounsellorApplicationModal, SessionRequestModal } from './IntakeForms';
import { AboutPage, ContentPage } from './AboutPages';
import { AP } from './applyTexts';
import { OLD } from './oldTexts';
import './legacy.css';
import './site.css';

/* ---------- the courses, loaded once ---------- */
type Data = { courses: Course[] | null; failed: boolean; retry: () => void };
const DataCtx = createContext<Data>({ courses: null, failed: false, retry: () => {} });
function DataProvider({ children }: { children: ReactNode }) {
  const [courses, setCourses] = useState<Course[] | null>(null);
  const [failed, setFailed] = useState(false);
  const load = useCallback(() => {
    setFailed(false);
    loadCourses().then(setCourses).catch(() => setFailed(true));
  }, []);
  useEffect(load, [load]);
  return <DataCtx.Provider value={{ courses, failed, retry: load }}>{children}</DataCtx.Provider>;
}

/** Small line icons (the same style as the design). */
function Ico({ d, size = 18 }: { d: string; size?: number }) {
  return <svg width={size} height={size} viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d={d} /></svg>;
}
const ic = {
  calendar: 'M4 6h16v14H4zM4 10h16M8 3v4M16 3v4',
  down: 'M12 5v14M6 13l6 6 6-6',
  apply: 'M9 4h6v3H9zM7 5H5v16h14V5h-2M12 11v6M9 14h6',
  info: 'M12 21a9 9 0 1 0 0-18 9 9 0 0 0 0 18zM12 11v5M12 8h.01',
  people: 'M3 20v-1a5 5 0 0 1 10 0v1M8 11a3.5 3.5 0 1 0 0-7 3.5 3.5 0 0 0 0 7zM14 20v-1a5 5 0 0 1 7-4.6M17 11a3 3 0 1 0 0-6',
  photo: 'M4 5h16v14H4zM4 16l5-5 4 4 3-3 4 4M15 9h.01',
  dates: 'M4 6h16v14H4zM4 10h16M8 3v4M16 3v4M8 14h3M8 17h6',
};

function Brand() {
  const { t } = useLang();
  const [logo, setLogo] = useState(true);
  return (
    <Link to="/" className="s-brand">
      <img src={logo ? '/logo-sm.png' : '/favicon.svg'} alt="" width={40} height={40} onError={() => setLogo(false)} />
      <span className="s-brand__text">
        <strong>{(import.meta.env.VITE_SITE_NAME as string | undefined) || t('siteName')}</strong>
        <small>{t('siteSub')}</small>
      </span>
    </Link>
  );
}

function Frame({ children }: { children: ReactNode }) {
  const { t, lang, setLang } = useLang();
  const { pathname } = useLocation();
  const nav = useNavigate();
  const { theme, setTheme } = useTheme();
  const [menu, setMenu] = useState(false);
  useEffect(() => { window.scrollTo(0, 0); setMenu(false); }, [pathname]);

  /* a nav link to a section of the home page: from another page, go home first, then scroll */
  const jump = (id: string) => (e: ReactMouseEvent) => {
    e.preventDefault();
    if (pathname !== '/') { nav('/'); window.setTimeout(() => goTo(id), 90); } else goTo(id);
  };

  return (
    <>
      <header className={menu ? 's-top is-menu-open' : 's-top'}>
        <div className="s-wrap s-top__row">
          <Brand />
          {/* a tap on any link closes the phone menu (a same-page jump does not change the path) */}
          <nav id="s-nav" className="s-nav" aria-label={t('siteName')} onClick={() => setMenu(false)}>
            <NavLink to="/about" className={({ isActive }) => (isActive ? 'active' : '')}>{lang === 'ar' ? OLD.footer.links[0].label.ar : OLD.footer.links[0].label.en}</NavLink>
            <a href="/#opening" onClick={jump('opening')}>{lang === 'ar' ? OLD.footer.links[1].label.ar : OLD.footer.links[1].label.en}</a>
            <NavLink to="/content" className={({ isActive }) => (isActive ? 'active' : '')}>{lang === 'ar' ? OLD.footer.links[2].label.ar : OLD.footer.links[2].label.en}</NavLink>
            <a href="/#courses" onClick={jump('courses')}>{lang === 'ar' ? OLD.footer.links[3].label.ar : OLD.footer.links[3].label.en}</a>
            <NavLink to="/counsellors" className={({ isActive }) => (isActive ? 'active' : '')}>{t('navCounsellors')}</NavLink>
            <NavLink to="/request-session" className={({ isActive }) => (isActive ? 'active' : '')}>{t('requestSession')}</NavLink>
            <NavLink to="/apply-as-counsellor" className={({ isActive }) => (isActive ? 'active' : '')}>{t('applyCounsellor')}</NavLink>
          </nav>
          <div className="s-tools">
            <ThemeButtons theme={theme} setTheme={setTheme} />
            <div className="s-langs" role="group" aria-label={t('language')}>
              <button type="button" className={lang === 'ar' ? 'is-on' : ''} aria-pressed={lang === 'ar'} onClick={() => setLang('ar')} lang="ar">العربية</button>
              <button type="button" className={lang === 'en' ? 'is-on' : ''} aria-pressed={lang === 'en'} onClick={() => setLang('en')} lang="en">English</button>
            </div>
            {/* a phone has no room for the links in the bar: one button opens them */}
            <button type="button" className="s-burger" aria-expanded={menu} aria-controls="s-nav"
                    aria-label={lang === 'ar' ? 'القائمة' : 'Menu'} onClick={() => setMenu(!menu)}>
              <svg width="22" height="22" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" aria-hidden="true">
                {menu ? <path d="M6 6l12 12M18 6L6 18" /> : <path d="M4 7h16M4 12h16M4 17h16" />}
              </svg>
            </button>
          </div>
        </div>
      </header>
      <main>{children}</main>
      <OldFooter />
      <Assistant />
    </>
  );
}

function Loading() {
  return <div className="s-wrap s-loading" aria-busy="true"><span className="s-spinner" /></div>;
}
function Failed() {
  const { t } = useLang();
  const { retry } = useContext(DataCtx);
  return <div className="s-wrap s-empty"><p>{t('loadFailed')}</p><button className="s-btn" onClick={retry}>{t('retry')}</button></div>;
}

/** The first open date of a course (for the card). */
const firstRound = (c: Course): Round | undefined => c.open_rounds[0];
const lowestPrice = (c: Course) => {
  const p = c.open_rounds.map((r) => r.price).filter((x): x is number => x != null);
  return p.length ? Math.min(...p) : null;
};

/* ---------- home: hero + all courses, filtered by segment ---------- */
function Home() {
  const { t } = useLang();
  const show = useShow();
  const { courses, failed } = useContext(DataCtx);
  const [seg, setSeg] = useState<number | null>(null);
  const [stage, setStage] = useState(0);
  const segments = [...new Map((courses ?? []).map((c) => [c.segment_id, c])).values()].sort((a, b) => a.segment_id - b.segment_id);
  const list = (courses ?? []).filter((c) => seg === null || c.segment_id === seg)
    .sort((a, b) => Number(b.open_rounds.length > 0) - Number(a.open_rounds.length > 0));
  const pickStage = (i: number) => { setStage(i); goTo('content'); };

  return (
    <>
      <OldHero />
      <OldAbout onPick={pickStage} />
      <OldOpening />
      <OldContent stage={stage} setStage={setStage} />
      <section className="s-band" id="courses">
        <div className="s-wrap">
          <div className="s-head">
            <div>
              <h2 className="s-h2">{t('ourCourses')}</h2>
              <p className="s-muted">{t('ourCoursesSub')}</p>
            </div>
            {courses && segments.length > 1 && (
              <div className="s-tabs" role="group" aria-label={t('ourCourses')}>
                <button className={seg === null ? 'is-on' : ''} aria-pressed={seg === null} onClick={() => setSeg(null)}>{t('all')}</button>
                {segments.map((c) => (
                  <button key={c.segment_id} className={seg === c.segment_id ? 'is-on' : ''} aria-pressed={seg === c.segment_id}
                          onClick={() => setSeg(c.segment_id)}>{show.segment(c)}</button>
                ))}
              </div>
            )}
          </div>
          {failed ? <Failed /> : !courses ? <Loading /> : courses.length === 0 ? <div className="s-empty"><p>{t('noCourses')}</p></div> : (
            <div className="s-grid">
              {list.map((c) => {
                const cover = imageUrl(c.cover_path);
                const r = firstRound(c);
                const price = lowestPrice(c);
                return (
                  <Link key={c.content_id} to={`/course/${c.content_id}`} className="s-card">
                    <div className="s-card__img">
                      {cover ? <img src={cover} alt="" loading="lazy" /> : <span aria-hidden="true">{c.content_name.charAt(0)}</span>}
                      <span className="s-tag">{show.segment(c)}</span>
                    </div>
                    <div className="s-card__body">
                      <span className="s-card__date"><Ico d={ic.calendar} size={15} /> {r?.start_date ? show.date(r.start_date) : t('noOpenRound')}</span>
                      <h3>{c.content_name}</h3>
                      {c.summary && <p>{c.summary}</p>}
                      <div className="s-card__foot">
                        <strong>{price == null ? '' : price === 0 ? t('free') : `${c.open_rounds.length > 1 ? t('from') + ' ' : ''}${show.money(price)}`}</strong>
                        <span className="s-btn s-btn--sm">{t('viewDetails')}</span>
                      </div>
                    </div>
                  </Link>
                );
              })}
            </div>
          )}
          <div className="s-book s-book--home"><BookContact which="courses" /></div>
        </div>
      </section>
    </>
  );
}

/* ---------- one course: the same card, strip and booking line as a counsellor ---------- */
/** The description as short lines: the data often comes as "• …" lines, and a wall of text does not
 *  read on a phone. Markers are stripped; one long paragraph is split at its sentence ends. */
function bulletLines(text: string | null | undefined): string[] {
  const raw = (text ?? '').replace(/\r\n?/g, '\n').trim();
  if (!raw) return [];
  let lines = raw.split('\n')
    .map((l) => l.replace(/^\s*(?:[•·▪◦*\-–—]|\d+\s*[.)\-]|[\u0660-\u0669]+\s*[.)\-])\s*/, '').trim())
    .filter(Boolean);
  if (lines.length === 1 && lines[0].length > 120) {
    const parts = lines[0].split(/(?<=[.؟!؛])\s+/).map((p) => p.trim()).filter((p) => p.length > 20);
    if (parts.length > 1) lines = parts;
  }
  return lines;
}

/** The cover, or the course's first letter when it has no picture — the same treatment as a counsellor. */
function CourseCover({ name, cover }: { name: string; cover: string | null }) {
  const [broken, setBroken] = useState(false);
  if (cover && !broken) {
    return <div className="s-course__cover"><img src={cover} alt="" aria-hidden="true" onError={() => setBroken(true)} /></div>;
  }
  return <div className="s-course__cover"><span aria-hidden="true">{name.trim().charAt(0) || '?'}</span></div>;
}

/** Places left, in the visitor's language: Arabic counts 1/2/3-10/11+ differently. */
function seatsText(n: number, lang: string): string {
  if (lang !== 'ar') return n === 1 ? '1 place' : `${n} places`;
  if (n === 1) return 'مكان واحد';
  if (n === 2) return 'مكانين';
  if (n >= 3 && n <= 10) return `${n} أماكن`;
  return `${n} مكان`;
}

function CoursePage() {
  const id = Number(useParams().id);
  const { t, lang } = useLang();
  const show = useShow();
  const { courses, failed } = useContext(DataCtx);
  const [picked, setPicked] = useState<number | null>(null);
  const [photo, setPhoto] = useState<string | null>(null);
  const [apply, setApply] = useState(false);
  const c = courses?.find((x) => x.content_id === id);
  useTitle(c?.content_name);

  if (failed) return <Failed />;
  if (!courses) return <Loading />;
  if (!c) return <div className="s-wrap s-empty"><p>{t('notFound')}</p><Link className="s-btn" to="/">{t('back')}</Link></div>;

  const cover = imageUrl(c.cover_path);
  const r = c.open_rounds.find((x) => x.round_id === picked) ?? c.open_rounds[0];
  const lead = c.headline || c.summary;
  const points = bulletLines(c.description);
  const seats = r?.seats_left ?? null;

  return (
    <div className="s-wrap s-cns s-cns--one s-course">
      <Link to="/" className="s-back">{lang === 'ar' ? '→' : '←'} {t('backToCourses')}</Link>

      <section className="s-cns__head">
        <CourseCover name={c.content_name} cover={cover} />
        <div className="s-course__text">
          <h1>{c.content_name}</h1>
          <span className="s-pill">{show.segment(c) || show.type(c)}</span>
          {lead && <p className="s-para">{lead}</p>}
          {points.length > 1
            ? <ul className="s-bullets">{points.map((p, i) => <li key={i}>{p}</li>)}</ul>
            : points.length === 1 ? <p className="s-para">{points[0]}</p> : null}
        </div>
      </section>

      <dl className="s-facts s-facts--wide s-facts--course">
        <div><dt>{t('factType')}</dt><dd>{show.type(c)}</dd></div>
        {r?.start_date && <div><dt>{t('factStart')}</dt><dd>{show.date(r.start_date)}</dd></div>}
        {r?.sessions_count != null && <div><dt>{t('factSessions')}</dt><dd>{t('factSessionsN', { n: r.sessions_count })}</dd></div>}
        {r?.session_minutes != null && <div><dt>{t('factMinutes')}</dt><dd>{t('factMinutesN', { n: r.session_minutes })}</dd></div>}
        {r?.price != null && <div><dt>{t('factPrice')}</dt><dd>{r.price === 0 ? t('free') : show.money(r.price)}</dd></div>}
        {seats != null && <div><dt>{t('factSeats')}</dt><dd>{seatsText(seats, lang)}</dd></div>}
        {c.audience && <div className="s-fact--wide"><dt>{t('forWho')}</dt><dd>{c.audience}</dd></div>}
      </dl>

      {r && (
        <div className="s-course__apply">
          <button type="button" className="s-btn s-btn--big" onClick={() => setApply(true)}>{lang === 'ar' ? AP.applyNow.ar : AP.applyNow.en}</button>
          <span className="s-muted s-small">
            {(lang === 'ar' ? AP.applyFor.ar : AP.applyFor.en).replace('{group}', t('round', { n: r.round_number }))}
          </span>
        </div>
      )}

      {c.open_rounds.length > 1 && (
        <section className="s-course__rounds">
          <h2 className="s-h3">{t('roundsBox')}</h2>
          <div className="s-rounds" role="radiogroup" aria-label={t('roundsBox')}>
            {c.open_rounds.map((x) => (
              <button key={x.round_id} type="button" role="radio" aria-checked={x.round_id === r?.round_id}
                      className={`s-round${x.round_id === r?.round_id ? ' is-on' : ''}`} onClick={() => setPicked(x.round_id)}>
                <span className="s-round__main">
                  <strong>{t('round', { n: x.round_number })}</strong>
                  <span>{[x.start_date ? show.date(x.start_date) : '', x.sessions_count != null ? t('factSessionsN', { n: x.sessions_count }) : '',
                           x.leader_name ? t('withLeader', { name: x.leader_name }) : ''].filter(Boolean).join(' · ')}</span>
                  {x.seats_left != null && x.seats_left <= 5 && <span className="s-hurry">{t('seatsLeft', { n: x.seats_left })}</span>}
                </span>
                <span className="s-pill">{x.price != null ? (x.price === 0 ? t('free') : show.money(x.price)) : ''}</span>
              </button>
            ))}
          </div>
        </section>
      )}

      {c.open_rounds.length === 0 && <p className="s-muted s-course__none">{t('datesNone')}</p>}

      {c.gallery.length > 0 && (
        <div className="s-gallery s-course__gallery">
          {c.gallery.map((p) => (
            <button key={p} type="button" onClick={() => setPhoto(imageUrl(p))} aria-label={t('photos')}>
              <img src={imageUrl(p)!} alt="" loading="lazy" />
            </button>
          ))}
        </div>
      )}

      <BookContact which="courses" />
      {apply && r && <ApplySheet course={c} round={r} onClose={() => setApply(false)} />}
      {photo && (
        <div className="s-lightbox" role="dialog" aria-modal="true" onClick={() => setPhoto(null)}
             onKeyDown={(e) => { if (e.key === 'Escape') setPhoto(null); }}>
          <img src={photo} alt="" />
          <button type="button" className="s-x" aria-label={t('close')} autoFocus>×</button>
        </div>
      )}
    </div>
  );
}

/** The two centre forms open as a dialog over the counsellors' list, so a visitor who was reading
 *  the list keeps it behind the form; closing the dialog goes back to the list. */
function IntakeRoute({ kind }: { kind: 'session' | 'apply' }) {
  const nav = useNavigate();
  const [params] = useSearchParams();
  const close = () => nav('/counsellors', { replace: true });
  return (
    <>
      <CounsellorList />
      {kind === 'session'
        ? <SessionRequestModal onClose={close} initialCounsellor={params.get('counsellor')} />
        : <CounsellorApplicationModal onClose={close} />}
    </>
  );
}

function useTitle(name: string | undefined) {
  const { t, lang } = useLang();
  const site = t('siteName');
  useEffect(() => { document.title = name ? `${name} – ${site}` : site; return () => { document.title = site; }; }, [name, site, lang]);
}

createRoot(document.getElementById('root')!).render(
  <StrictMode>
    <LangProvider>
      <DataProvider>
        <BrowserRouter>
          <Frame>
            <Routes>
              <Route path="/" element={<Home />} />
              <Route path="/about" element={<AboutPage />} />
              <Route path="/content" element={<ContentPage />} />
              <Route path="/course/:id" element={<CoursePage />} />
              <Route path="/counsellors" element={<CounsellorList />} />
              <Route path="/counsellors/:id" element={<CounsellorPage />} />
              <Route path="/request-session" element={<IntakeRoute kind="session" />} />
              <Route path="/apply-as-counsellor" element={<IntakeRoute kind="apply" />} />
              <Route path="*" element={<Home />} />
            </Routes>
          </Frame>
        </BrowserRouter>
      </DataProvider>
    </LangProvider>
  </StrictMode>,
);

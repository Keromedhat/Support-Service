import { useEffect, useState } from 'react';
import { Link, useParams } from 'react-router-dom';
import { db, useLang, useShow } from './core';
import { CounsellorApplicationModal, SessionRequestModal } from './IntakeForms';

/* The centre's counsellors, as the public site may show them: api.public_counsellors only.
   No phone, no e-mail, no schedule, no money beyond the session price. Photos come from the private
   bucket through a short-lived signed link (the bucket itself stays private). */

export type Counsellor = {
  counsellor_id: string;
  full_name: string;
  specialty: string;
  specialty_ar: string;
  specialty_en: string;
  description: string | null;
  photo_path: string | null;
  accepts_individual: boolean;
  accepts_couple: boolean;
  min_age: number | null;
  max_age: number | null;
  married_only: boolean;
  price_individual: number | null;
  price_couple: number | null;
};

export async function loadCounsellors(): Promise<Counsellor[]> {
  const { data, error } = await db.from('public_counsellors').select('*').order('full_name');
  if (error) throw error;
  return (data ?? []) as Counsellor[];
}

/** The chip on a card names the counsellor's specialty; the generic "counselling" word the data
    carries for everyone is replaced by the project's own noun for these people (مشيرين). */
const GENERIC_SPECIALTY = ['استشارات', 'consultations', 'consultation', 'counselling', 'counseling'];
function specialtyChip(raw: string | null | undefined, fallback: string): string {
  const v = raw?.trim() ?? '';
  return !v || GENERIC_SPECIALTY.includes(v.toLowerCase()) ? fallback : v;
}

/** Every bucket name a centre project has kept counsellor photos in, the current one first. */
const PHOTO_BUCKETS = ['center-counselor-photos', 'counsellor-photos', 'counselor-photos', 'counsellors',
                       'counselors', 'therapist-photos', 'avatars', 'photos'];

/** "center-counselor-photos/x.jpg" carries its bucket in front of the path; "x.jpg" does not. */
function splitBucket(raw: string) {
  const cut = raw.indexOf('/');
  if (cut > 0 && PHOTO_BUCKETS.includes(raw.slice(0, cut))) {
    return { bucket: raw.slice(0, cut) as string | null, path: raw.slice(cut + 1) };
  }
  return { bucket: null as string | null, path: raw };
}

/** Does this link really open? A public bucket answers with a plain link, and that is the surest way to
 *  reach a stored photo; we test the link before using it, so a wrong guess never leaves a broken picture. */
function opens(url: string): Promise<boolean> {
  return new Promise((resolve) => {
    const img = new Image();
    img.onload = () => resolve(true);
    img.onerror = () => resolve(false);
    img.src = url;
  });
}

/** A link to one photo, whatever shape the row holds: a full URL (photos carried over from another
 *  project point at that project's public storage), a path with its bucket in front, or a plain path.
 *  The bucket is private, so a path is opened through a short-lived signed link. */
/**
 * The counsellor's own words. There is only one bio, written in Arabic: the name stays exactly as it
 * was typed (a name is not translated), and on the English page the bio is shown as Arabic text,
 * right to left, with a small label saying so. Hiding it would leave a gap where the text belongs.
 */
function Bio({ text, block }: { text: string; block?: boolean }) {
  const { lang } = useLang();
  const arabic = lang === 'en' && /[\u0600-\u06FF]/.test(text);
  const cls = (block ? 's-para' : 's-cns__desc') + (arabic ? ' s-bio--ar' : '');
  const body = <span className={cls} lang={arabic ? 'ar' : undefined} dir={arabic ? 'rtl' : undefined}>{text}</span>;
  if (!arabic) return block ? <p className="s-para">{text}</p> : body;
  return block
    ? <div className="s-bio"><span className="s-bio__tag">In Arabic</span><p className="s-para s-bio--ar" lang="ar" dir="rtl">{text}</p></div>
    : <span className="s-bio"><span className="s-bio__tag">In Arabic</span>{body}</span>;
}

export function usePhoto(value: string | null | undefined) {
  const [url, setUrl] = useState<string | null>(null);
  useEffect(() => {
    let alive = true;
    const raw = (value ?? '').trim();
    if (!raw) { setUrl(null); return; }
    if (/^(https?:)?\/\//i.test(raw) || raw.startsWith('data:')) { setUrl(raw); return; }
    void (async () => {
      const { bucket: named, path } = splitBucket(raw);
      // 1. the whole stored path inside the default bucket. A row written by the upload screen looks like
      //    "counsellors/1798….jpg": "counsellors" is a folder inside the bucket, not a bucket of its own,
      //    so splitting it there is what used to lose the photo.
      const direct = db.storage.from(PHOTO_BUCKETS[0]).getPublicUrl(raw).data.publicUrl;
      if (await opens(direct)) { if (alive) setUrl(direct); return; }
      // 2. the path read the other way (bucket name in front), also as a plain link
      if (named) {
        const split = db.storage.from(named).getPublicUrl(path).data.publicUrl;
        if (await opens(split)) { if (alive) setUrl(split); return; }
      }
      // 3. a short-lived signed link, for a bucket that is not public
      for (const bucket of named ? [named] : PHOTO_BUCKETS) {
        const { data } = await db.storage.from(bucket).createSignedUrl(path, 3600);
        if (!alive) return;
        if (data?.signedUrl) { setUrl(data.signedUrl); return; }
      }
    })();
    return () => { alive = false; };
  }, [value]);
  return url;
}

function Avatar({ name, photo, size }: { name: string; photo: string | null; size: number }) {
  const url = usePhoto(photo);
  const [broken, setBroken] = useState(false);
  useEffect(() => { setBroken(false); }, [url]);
  // the name is written next to the circle, so the picture is decorative: never let alt text show,
  // and fall back to the initials when there is no photo or the link fails
  const initials = (name.trim().charAt(0) || '?');
  if (url && !broken) {
    return <img className="s-cns__img" src={url} alt="" aria-hidden="true" width={size} height={size}
                loading="lazy" onError={() => setBroken(true)} />;
  }
  return <span className="s-cns__img s-cns__img--letter" style={{ width: size, height: size }} aria-hidden="true">{initials}</span>;
}

export function CounsellorList() {
  const { t, lang } = useLang();
  const show = useShow();
  const [rows, setRows] = useState<Counsellor[] | null>(null);
  const [failed, setFailed] = useState(false);
  const [intake, setIntake] = useState<'session' | 'apply' | null>(null);

  useEffect(() => {
    let alive = true;
    loadCounsellors().then((r) => { if (alive) setRows(r); }).catch(() => { if (alive) setFailed(true); });
    return () => { alive = false; };
  }, []);

  useEffect(() => {
    document.title = `${t('navCounsellors')} – ${t('siteName')}`;
    return () => { document.title = t('siteName'); };
  }, [t]);

  return (
    <div className="s-wrap s-cns">
      <header className="s-head s-head--tight s-head--row">
        <div>
          <h1 className="s-h2">{t('navCounsellors')}</h1>
        </div>
        <div className="s-head__acts">
          <button type="button" className="s-btn s-btn--ghost" onClick={() => setIntake('apply')}>{t('applyCounsellor')}</button>
          <button type="button" className="s-btn" onClick={() => setIntake('session')}>{t('requestSession')}</button>
        </div>
      </header>
      {failed ? <div className="s-empty"><p>{t('loadFailed')}</p></div>
        : !rows ? <div className="s-loading" aria-busy="true"><span className="s-spinner" /></div>
        : rows.length === 0 ? <div className="s-empty"><p>{t('noCounsellors')}</p></div>
        : (
          <div className="s-cns__grid">
            {rows.map((c) => (
              <Link key={c.counsellor_id} to={`/counsellors/${c.counsellor_id}`} className="s-cns__card">
                <Avatar name={c.full_name} photo={c.photo_path} size={72} />
                <div className="s-cns__text">
                  <strong>{c.full_name}</strong>
                  <span className="s-pill">{specialtyChip(lang === 'ar' ? c.specialty_ar : c.specialty_en, t('counsellorRole'))}</span>
                  {c.description && <Bio text={c.description} />}
                  <AgeLine c={c} />
                  {/* the price of the sessions this counsellor actually takes: individual, couple, or both */}
                  {c.accepts_individual && c.accepts_couple ? (
                    <>
                      {c.price_individual != null && <span className="s-cns__price">{t('priceLabelIndividual')}: {show.money(c.price_individual)}</span>}
                      {c.price_couple != null && <span className="s-cns__price">{t('priceLabelCouple')}: {show.money(c.price_couple)}</span>}
                    </>
                  ) : c.accepts_couple ? (
                    c.price_couple != null && <span className="s-cns__price">{t('priceLabelCouple')}: {show.money(c.price_couple)}</span>
                  ) : (
                    c.price_individual != null && <span className="s-cns__price">{t('priceLabelIndividual')}: {show.money(c.price_individual)}</span>
                  )}
                </div>
                <span className="s-cns__go" aria-hidden="true">{lang === 'ar' ? '←' : '→'}</span>
              </Link>
            ))}
          </div>
        )}
      {intake === 'session' && <SessionRequestModal onClose={() => setIntake(null)} />}
      {intake === 'apply' && <CounsellorApplicationModal onClose={() => setIntake(null)} />}
    </div>
  );
}

function AgeLine({ c }: { c: Counsellor }) {
  const { t } = useLang();
  const bits: string[] = [];
  if (c.min_age != null && c.max_age != null) bits.push(t('ageRange', { a: c.min_age, b: c.max_age }));
  else if (c.min_age != null) bits.push(t('ageFrom', { a: c.min_age }));
  else if (c.max_age != null) bits.push(t('ageTo', { b: c.max_age as number }));
  if (c.married_only) bits.push(t('marriedOnly'));
  return bits.length ? <span className="s-cns__meta">{bits.join(' · ')}</span> : null;
}

export function CounsellorPage() {
  const { t, lang } = useLang();
  const show = useShow();
  const id = useParams().id;
  const [c, setC] = useState<Counsellor | null>(null);
  const [state, setState] = useState<'loading' | 'ok' | 'missing' | 'failed'>('loading');
  const [ask, setAsk] = useState(false);

  useEffect(() => {
    let alive = true;
    db.from('public_counsellors').select('*').eq('counsellor_id', id).maybeSingle()
      .then(({ data, error }) => {
        if (!alive) return;
        if (error) return setState('failed');
        if (!data) return setState('missing');
        setC(data as Counsellor); setState('ok');
      });
    return () => { alive = false; };
  }, [id]);

  useEffect(() => {
    document.title = c ? `${c.full_name} – ${t('siteName')}` : t('siteName');
    return () => { document.title = t('siteName'); };
  }, [c, t]);

  if (state === 'loading') return <div className="s-wrap s-loading" aria-busy="true"><span className="s-spinner" /></div>;
  if (state === 'failed') return <div className="s-wrap s-empty"><p>{t('loadFailed')}</p></div>;
  if (state !== 'ok' || !c) return <div className="s-wrap s-empty"><p>{t('notFoundCounsellor')}</p><Link className="s-btn" to="/counsellors">{t('backToCounsellors')}</Link></div>;

  const types = [c.accepts_individual ? t('individual') : null, c.accepts_couple ? t('couple') : null].filter(Boolean).join(' · ');
  return (
    <div className="s-wrap s-cns s-cns--one">
      <Link to="/counsellors" className="s-back">{lang === 'ar' ? '→' : '←'} {t('backToCounsellors')}</Link>
      <section className="s-cns__head">
        <Avatar name={c.full_name} photo={c.photo_path} size={132} />
        <div>
          <h1>{c.full_name}</h1>
          <span className="s-pill">{specialtyChip(lang === 'ar' ? c.specialty_ar : c.specialty_en, t('counsellorRole'))}</span>
          {c.description && <Bio text={c.description} block />}
        </div>
      </section>
      <dl className="s-facts s-facts--wide">
        {types && <div><dt>{t('sessionTypes')}</dt><dd>{types}</dd></div>}
        {(c.min_age != null || c.max_age != null) && (
          <div><dt>{t('agesLabel')}</dt><dd>
            {c.min_age != null && c.max_age != null ? t('ageRange', { a: c.min_age, b: c.max_age })
              : c.min_age != null ? t('ageFrom', { a: c.min_age }) : t('ageTo', { b: c.max_age as number })}
          </dd></div>
        )}
        {c.married_only && <div><dt>{t('maritalLabel')}</dt><dd>{t('marriedOnly')}</dd></div>}
        {c.price_individual != null && <div><dt>{t('priceLabelIndividual')}</dt><dd>{show.money(c.price_individual)}</dd></div>}
        {c.price_couple != null && <div><dt>{t('priceLabelCouple')}</dt><dd>{show.money(c.price_couple)}</dd></div>}
      </dl>
      <BookContact which="counselling" />
      <p className="s-intake__cta"><button type="button" className="s-btn s-btn--big" onClick={() => setAsk(true)}>{t('requestSession')}</button></p>
      {ask && <SessionRequestModal onClose={() => setAsk(false)} initialCounsellor={c.counsellor_id} />}
    </div>
  );
}

/* The centre's WhatsApp number for this part of the site — from the settings, never written here. */
type Info = { courses_whatsapp: string | null; counselling_whatsapp: string | null; booking_note: string | null };
export function BookContact({ which }: { which: 'courses' | 'counselling' }) {
  const { t } = useLang();
  const [info, setInfo] = useState<Info | null>(null);
  useEffect(() => {
    let alive = true;
    db.from('public_site_info').select('courses_whatsapp, counselling_whatsapp, booking_note').maybeSingle()
      .then(({ data }) => { if (alive) setInfo((data as Info | null) ?? null); });
    return () => { alive = false; };
  }, []);
  if (!info) return null;
  const digits = which === 'courses' ? info.courses_whatsapp : info.counselling_whatsapp;
  const phone = digits ? digits.replace(/[^0-9]/g, '') : null;
  if (!phone) return null;
  return (
    <p className="s-book__line">
      {t('bookLine')}{' '}
      <a href={`https://wa.me/${phone}`} target="_blank" rel="noreferrer" dir="ltr">+{phone}</a>
    </p>
  );
}

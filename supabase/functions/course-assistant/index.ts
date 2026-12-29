// ============================================================
//  course-assistant — Supabase Edge Function (merged system)
//  The public course site's assistant. A visitor has NO account: he browses the courses and asks.
//  * Courses, prices, dates and seats come from api.public_courses — the SAME view the site reads.
//    Prices, dates and seats are answered by FIXED TEMPLATES from the database: no LLM, no invented number.
//  * A counsellor named in the question is answered from api.public_counsellors: what they take
//    (individual, couple or both), the price of the type the visitor asked about (or of every type they
//    take when he did not say), and the booking line last. A type they do not take is said plainly, and a
//    price that is not published says so — never a blank line and never the other type's price.
//  * The LLM is asked only about what the templates do not cover, and any number it writes that is not in
//    our data rejects the answer (the visitor gets the template fallback instead).
//  * Every answer carries structured rows (lead + items) as well as the plain `answer` text, and the
//    two-step questions menu, so the widget can render rows and an older client still reads the text.
//  * Booking is NOT done on the site: the assistant says so and gives the centre's own phone from the
//    settings (api.public_site_info). It never invents a phone number, a price, a date or a seat count.
//
//  Secrets: GEMINI_API_KEY (optional — without it the assistant still answers everything factual),
//           LLM_MODEL (optional), LLM_URL (optional, any OpenAI-compatible endpoint)
//  Deploy:  supabase functions deploy course-assistant --no-verify-jwt
// ============================================================

const CORS: Record<string, string> = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
};

const SUPABASE_URL = Deno.env.get("SUPABASE_URL") ?? "";

// the public read key that every Edge Function already has (not a secret)
const PUBLIC_KEY = (() => {
  try {
    const raw = Deno.env.get("SUPABASE_PUBLISHABLE_KEYS");
    if (raw) {
      const parsed = JSON.parse(raw);
      if (parsed?.default) return String(parsed.default);
    }
  } catch { /* ignore */ }
  return Deno.env.get("SUPABASE_ANON_KEY") ?? "";
})();

const LLM_KEY = Deno.env.get("GEMINI_API_KEY") ?? "";
const LLM_MODEL = Deno.env.get("LLM_MODEL") ?? "gemini-3.5-flash-lite";
const LLM_URL = Deno.env.get("LLM_URL") ??
  "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions";

const RATE_LIMIT_MAX = 20;
const RATE_LIMIT_WINDOW_MS = 10 * 60 * 1000;

type Round = {
  round_id: number | null;
  round_number: number | null;
  price: number | null;
  start_date: string | null;
  end_date: string | null;
  seats_left: number | null;
  sessions_count: number | null;
  session_minutes: number | null;
  leader_name: string | null;
};

type Course = {
  id: number;
  name: string;
  type_ar: string;
  type_en: string;
  segment_ar: string;
  segment_en: string;
  headline: string;
  summary: string;
  description: string;
  audience: string;
  rounds: Round[];
};

type Counsellor = {
  counsellor_id: string;
  full_name: string;
  specialty_ar: string;
  specialty_en: string;
  description: string | null;
  min_age: number | null;
  max_age: number | null;
  married_only: boolean;
  accepts_individual: boolean;
  accepts_couple: boolean;
  price_individual: number | null;
  price_couple: number | null;
};

type SiteInfo = { org_name: string; phone: string | null; whatsapp: string | null; address: string | null; booking_note: string;
                  courses_whatsapp?: string | null; counselling_whatsapp?: string | null };

const NO_INFO = "معنديش معلومة عن النقطة دي. تقدر تسألني عن السعر، المواعيد، الأماكن المتبقية، أو الكورس ده لِمين.";

type Item = { label: string; value: string; strong?: boolean; block?: boolean };
type Rich = { lead: string; items: Item[]; answer: string };

/** One answer, two shapes: rows for the current widget, and the same words as text for anything older
 *  reading `answer`. The lead is the one short line above the rows. */
function rich(lead: string, items: Item[], tail = ""): Rich {
  const lines = [lead, ...items.map((i) => (i.value ? `${i.label}: ${i.value}` : i.label)), tail].filter((x) => x.trim().length > 0);
  return { lead, items, answer: lines.join("\n") };
}

/* The two-step questions menu: the section first, then that section's questions. */
const QUICK: Record<"ar" | "en", Record<"courses" | "counselling", string[]>> = {
  ar: {
    courses: ["الكورسات المتاحة", "السعر كام؟", "المواعيد", "عدد المحاضرات", "عن الكورس", "إزاي أحجز؟"],
    counselling: ["المشيرين", "مين مناسب ليا؟", "جلسات فردية", "جلسات زوجية", "السعر كام؟", "إزاي أحجز؟"],
  },
  en: {
    courses: ["Available courses", "How much?", "Dates", "Number of sessions", "About the course", "How do I book?"],
    counselling: ["Counsellors", "Who suits me?", "Individual sessions", "Couple sessions", "How much?", "How do I book?"],
  },
};
const quickFor = (lang: "ar" | "en", part: "courses" | "counselling") => QUICK[lang][part];
const menuFor = (lang: "ar" | "en") => ({ courses: QUICK[lang].courses, counselling: QUICK[lang].counselling });

/* ---------- Arabic text tools ---------- */

function normalizeAr(text: string): string {
  return (text || "")
    .replace(/[\u064B-\u0652\u0670\u0640]/g, "")
    .replace(/[إأآٱ]/g, "ا")
    .replace(/ى/g, "ي")
    .replace(/ؤ/g, "و")
    .replace(/ئ/g, "ي")
    .replace(/ة/g, "ه")
    .replace(/\s+/g, " ")
    .trim()
    .toLowerCase();
}

function toLatinDigits(text: string): string {
  return (text || "").replace(/[\u0660-\u0669\u06F0-\u06F9]/g, (d) => {
    const code = d.charCodeAt(0);
    const base = code >= 0x06F0 ? 0x06F0 : 0x0660;
    return String(code - base);
  });
}

const AR_MONTHS = ["يناير", "فبراير", "مارس", "أبريل", "مايو", "يونيو", "يوليو", "أغسطس", "سبتمبر", "أكتوبر", "نوفمبر", "ديسمبر"];

function formatDate(value: string | null): string {
  if (!value) return "";
  const m = /^(\d{4})-(\d{2})-(\d{2})/.exec(value);
  if (!m) return value;
  return `${Number(m[3])} ${AR_MONTHS[Number(m[2]) - 1] ?? m[2]} ${m[1]}`;
}

function sessionsWord(n: number): string {
  if (n === 1) return "محاضرة واحدة";
  if (n === 2) return "محاضرتين";
  if (n >= 3 && n <= 10) return `${n} محاضرات`;
  return `${n} محاضرة`;
}

function seatsWord(n: number): string {
  if (n === 1) return "مكان واحد";
  if (n === 2) return "مكانين";
  if (n >= 3 && n <= 10) return `${n} أماكن`;
  return `${n} مكان`;
}

const EN_MONTHS = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"];

/** A date in the visitor's language: Arabic months on the Arabic page, English months on the English one. */
function dateText(value: string | null, lang: string): string {
  if (!value || lang !== "en") return formatDate(value);
  const m = /^(\d{4})-(\d{2})-(\d{2})/.exec(value);
  if (!m) return value;
  return `${Number(m[3])} ${EN_MONTHS[Number(m[2]) - 1] ?? m[2]} ${m[1]}`;
}

const sessionsText = (n: number, lang: string): string => lang === "en" ? (n === 1 ? "1 session" : `${n} sessions`) : sessionsWord(n);
const seatsText = (n: number, lang: string): string => lang === "en" ? (n === 1 ? "1 place" : `${n} places`) : seatsWord(n);

/** A number the way the whole site writes it: Latin digits, a comma every three, at most two decimals. */
function numberText(value: number): string {
  const rounded = Math.round(value * 100) / 100;
  const parts = (Number.isInteger(rounded) ? String(rounded) : rounded.toFixed(2)).split(".");
  const grouped = parts[0].replace(/\B(?=(\d{3})+(?!\d))/g, ",");
  return parts[1] ? `${grouped}.${parts[1]}` : grouped;
}

function money(value: number | null): string {
  if (value === null || Number.isNaN(value)) return "";
  return `${numberText(value)} جنيه`;
}

/** Text that comes out of the database is written with Latin digits and single spaces: the page is
 *  Arabic, but a price, an age and a date read the same way everywhere on it. */
function clean(text: unknown): string {
  return toLatinDigits(String(text ?? ""))
    .replace(/\r\n?/g, "\n")
    .replace(/[ \t]+/g, " ")
    .trim();
}

/** A list the counsellor wrote as bullets ("• ... \r\n • ..."): one line per bullet, never one wall. */
function bullets(text: string, maxLines = 5, maxLen = 280): string {
  const lines = clean(text).split("\n")
    .map((l) => l.replace(/^\s*[•\-*]\s*/, "").trim())
    .filter(Boolean)
    .slice(0, maxLines);
  const out = lines.join("\n");
  if (out.length <= maxLen) return out;
  const cut = out.slice(0, maxLen);
  return `${cut.slice(0, Math.max(cut.lastIndexOf(" "), maxLen - 40)).trim()}…`;
}

/* ---------- reading the database ---------- */

function mapCourse(row: Record<string, unknown>): Course {
  const roundsRaw = Array.isArray(row.open_rounds) ? row.open_rounds as Record<string, unknown>[] : [];
  const rounds: Round[] = roundsRaw
    .filter((r) => r && r.price !== null && r.price !== undefined)
    .map((r) => ({
      round_id: (r.round_id as number) ?? null,
      round_number: (r.round_number as number) ?? null,
      price: r.price === null ? null : Number(r.price),
      start_date: (r.start_date as string) ?? null,
      end_date: (r.end_date as string) ?? null,
      seats_left: r.seats_left === null || r.seats_left === undefined ? null : Number(r.seats_left),
      sessions_count: r.sessions_count === null || r.sessions_count === undefined ? null : Number(r.sessions_count),
      session_minutes: r.session_minutes === null || r.session_minutes === undefined ? null : Number(r.session_minutes),
      leader_name: r.leader_name ? clean(r.leader_name) : null,
    }))
    .sort((a, b) => {
      const da = a.start_date ?? "9999-99-99";
      const db = b.start_date ?? "9999-99-99";
      if (da !== db) return da < db ? -1 : 1;
      return (a.round_number ?? 0) - (b.round_number ?? 0);
    });

  return {
    id: Number(row.content_id),
    name: clean(row.content_name),
    type_ar: clean(row.content_type_ar ?? row.content_type),
    type_en: clean(row.content_type ?? row.content_type_ar),
    segment_ar: clean(row.segment_name_ar ?? row.segment_name),
    segment_en: clean(row.segment_name ?? row.segment_name_ar),
    headline: clean(row.headline),
    summary: clean(row.summary),
    description: clean(row.description),
    audience: clean(row.audience),
    rounds,
  };
}

function restGet(path: string): Promise<Response> {
  return fetch(`${SUPABASE_URL}/rest/v1/${path}`, { headers: { apikey: PUBLIC_KEY, "Accept-Profile": "api" } });
}

async function loadCourses(): Promise<Course[]> {
  const select = ["content_id", "content_name", "content_type", "content_type_ar", "segment_name", "segment_name_ar",
                  "headline", "summary", "description", "audience", "open_rounds"].join(",");
  const res = await restGet(`public_courses?select=${select}&order=content_id.asc`);
  if (!res.ok) throw new Error(`db ${res.status}`);
  const rows = await res.json();
  if (!Array.isArray(rows)) throw new Error("db shape");
  return rows.map(mapCourse).filter((c) => c.name.length > 0);
}

async function loadCounsellors(): Promise<Counsellor[]> {
  try {
    const res = await restGet("public_counsellors?select=*&order=full_name.asc");
    if (!res.ok) return [];
    const rows = await res.json();
    if (!Array.isArray(rows)) return [];
    return rows.map((r: Record<string, unknown>) => ({
      counsellor_id: String(r.counsellor_id ?? ""),
      full_name: clean(r.full_name),
      specialty_ar: clean(r.specialty_ar) || "استشارات",
      specialty_en: clean(r.specialty_en) || "Counselling",
      description: clean(r.description) || null,
      min_age: r.min_age == null ? null : Number(r.min_age),
      max_age: r.max_age == null ? null : Number(r.max_age),
      married_only: r.married_only === true,
      accepts_individual: r.accepts_individual === true,
      accepts_couple: r.accepts_couple === true,
      price_individual: r.price_individual == null ? null : Number(r.price_individual),
      price_couple: r.price_couple == null ? null : Number(r.price_couple),
    })).filter((c: Counsellor) => c.full_name.length > 0);
  } catch { return []; }
}

async function loadSiteInfo(): Promise<SiteInfo> {
  const empty: SiteInfo = { org_name: "", phone: null, whatsapp: null, address: null, booking_note: "الحجز والدفع بيتم مع المركز مباشرة." };
  try {
    const res = await restGet("public_site_info?select=*");
    if (!res.ok) return empty;
    const rows = await res.json();
    const row = Array.isArray(rows) ? rows[0] : rows;
    if (!row) return empty;
    return {
      org_name: String(row.org_name ?? ""),
      phone: row.phone ? String(row.phone) : null,
      whatsapp: row.whatsapp ? String(row.whatsapp) : null,
      address: row.address ? String(row.address) : null,
      booking_note: String(row.booking_note ?? empty.booking_note),
      courses_whatsapp: row.courses_whatsapp ? String(row.courses_whatsapp) : null,
      counselling_whatsapp: row.counselling_whatsapp ? String(row.counselling_whatsapp) : null,
    };
  } catch { return empty; }
}

/* ---------- the counsellors: who suits me, and one counsellor's details ---------- */
/* Everything here comes from api.public_counsellors (name, specialty, age range, session price).
   No phone, no e-mail, no money beyond the session price. Nothing is invented: if the data does not
   cover the age, or there is no such counsellor, the answer says so. */

const CNS_WORDS = ["مشير", "مشيرين", "مشيرين", "معالج", "معالجه", "كوتش", "دكتور", "دكتوره", "جلسه", "جلسات",
                   "استشار", "نفسي", "counsel", "therapist", "psycholog", "session"];
const SUIT_WORDS = ["مين مناسب", "مناسب ليا", "مناسب لى", "ينفع ليا", "ترشح", "ترشحي", "اختار مشير", "who suits", "recommend"];

function wantsCounsellor(question: string): boolean {
  const q = normalizeAr(question);
  if (CNS_WORDS.some((w) => matchesWord(q, w))) return true;
  return SUIT_WORDS.some((w) => q.includes(normalizeAr(w)));
}

/** A name typed with a letter or two wrong still finds its counsellor: every word of the name has to be
 *  close to a word in the question, so «الهام فائز» finds «الهام فايز» and an ordinary sentence finds nobody. */
function editDistance(a: string, b: string): number {
  if (a === b) return 0;
  if (!a.length || !b.length) return Math.max(a.length, b.length);
  let prev: number[] = Array.from({ length: b.length + 1 }, (_, j) => j);
  for (let i = 1; i <= a.length; i++) {
    const cur: number[] = [i];
    for (let j = 1; j <= b.length; j++) {
      cur[j] = Math.min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] === b[j - 1] ? 0 : 1));
    }
    prev = cur;
  }
  return prev[b.length];
}

type Found = { c: Counsellor; exact: boolean };

function findCounsellor(list: Counsellor[], question: string): Found | null {
  const q = normalizeAr(question);
  let best: Counsellor | null = null;
  let bestLen = 0;
  for (const c of list) {
    const full = normalizeAr(c.full_name);
    const parts = full.split(" ").filter((w) => w.length > 2);
    const hit = (full.length >= 4 && q.includes(full)) || (parts.length > 0 && parts.every((w) => q.includes(w)));
    if (hit && full.length > bestLen) { best = c; bestLen = full.length; }
  }
  if (best) return { c: best, exact: true };

  // one word of the name on its own ("ساويرس"), when exactly one counsellor carries it
  const typed = q.split(/[^\p{L}\p{N}]+/u).filter((t) => t.length > 3);
  const carriers = list.filter((c) => normalizeAr(c.full_name).split(" ").some((w) => w.length > 3 && typed.includes(w)));
  if (carriers.length === 1) return { c: carriers[0], exact: true };

  // a misspelt name: every word of it must be close to a word the visitor typed
  const tokens = q.split(/[^\p{L}\p{N}]+/u).filter((t) => t.length > 2);
  let fuzzy: Counsellor | null = null;
  let fuzzyLen = 0;
  for (const c of list) {
    const full = normalizeAr(c.full_name);
    const parts = full.split(" ").filter((w) => w.length > 2);
    if (parts.length === 0) continue;
    const near = parts.every((p) => tokens.some((t) =>
      t === p || (Math.abs(t.length - p.length) <= 2 && editDistance(t, p) <= (p.length >= 6 ? 2 : 1))));
    if (near && full.length > fuzzyLen) { fuzzy = c; fuzzyLen = full.length; }
  }
  return fuzzy ? { c: fuzzy, exact: false } : null;
}

function ageOf(question: string): number | null {
  const m = toLatinDigits(question).match(/(?:^|\s)(\d{1,2})(?:\s|$|\?|،|\.)/);
  if (!m) return null;
  const n = Number(m[1]);
  return n >= 1 && n <= 99 ? n : null;
}

function cnsAge(c: Counsellor, lang: string): string {
  const ar = lang !== "en";
  if (c.min_age != null && c.max_age != null) return ar ? `من ${c.min_age} إلى ${c.max_age} سنة` : `${c.min_age} to ${c.max_age} years`;
  if (c.min_age != null) return ar ? `من ${c.min_age} سنة` : `from ${c.min_age} years`;
  if (c.max_age != null) return ar ? `حتى ${c.max_age} سنة` : `up to ${c.max_age} years`;
  return ar ? "كل الأعمار" : "all ages";
}

/* ---------- the session types and their prices ---------- */
/* A counsellor takes individual sessions, couple sessions, or both, and each type has its own price.
   A visitor who asks about a couple session gets the couple price, never the individual one. */

type Want = "individual" | "couple" | "both" | null;

const IND_WORDS = ["فردي", "فردى", "لوحدي", "لوحدى", "شخصي", "شخصيه", "واحد لواحد", "individual", "solo", "one to one", "one on one"];
const COUPLE_WORDS = ["زوجي", "زوجى", "للزوجين", "ازواج", "جواز", "زواج", "متزوج", "متزوجه", "ثنائي", "couple", "couples", "marriage", "marital"];

/** Which kind of session the question is about, when it says. */
function wantedType(question: string): Want {
  const q = normalizeAr(question);
  if (/الاتنين|الاثنين|both|كلاهم/.test(q)) return "both";
  const ind = IND_WORDS.some((w) => matchesWord(q, w));
  const cou = COUPLE_WORDS.some((w) => matchesWord(q, w));
  if (ind && cou) return "both";
  if (cou) return "couple";
  if (ind) return "individual";
  return null;
}

function typeWord(kind: "individual" | "couple", lang: string): string {
  const ar = lang !== "en";
  if (kind === "individual") return ar ? "فردي" : "individual";
  return ar ? "زوجي" : "couple";
}

/** A price, or the plain truth that it is not published — never an empty line. */
function priceText(value: number | null, lang: string): string {
  if (value === null || Number.isNaN(value)) return lang === "en" ? "not published" : "مش منشور";
  return lang === "en" ? `EGP ${numberText(value)}` : money(value);
}

/** «فردي وزوجي» / «فردي فقط» / «زوجي فقط» — what this counsellor actually takes. */
function cnsTypes(c: Counsellor, lang: string): string {
  const ar = lang !== "en";
  if (c.accepts_individual && c.accepts_couple) return ar ? "فردي وزوجي" : "individual and couple";
  if (c.accepts_individual) return ar ? "فردي فقط" : "individual only";
  if (c.accepts_couple) return ar ? "زوجي فقط" : "couple only";
  return ar ? "لسه محددش" : "not set yet";
}

/** The short form the lists use: «فردي 350 جنيه، زوجي 700 جنيه». */
function cnsPriceBits(c: Counsellor, lang: string): string {
  const ar = lang !== "en";
  const bits: string[] = [];
  if (c.accepts_individual) bits.push(`${typeWord("individual", lang)} ${priceText(c.price_individual, lang)}`);
  if (c.accepts_couple) bits.push(`${typeWord("couple", lang)} ${priceText(c.price_couple, lang)}`);
  if (!bits.length) return ar ? "السعر مش منشور" : "price not published";
  return bits.join(ar ? "، " : " · ");
}

function askAgeAnswer(lang: string): Rich {
  return rich(lang === "en"
    ? "How old are you? I will suggest the counsellors whose age range covers you."
    : "سنك كام؟ هقولك المشيرين اللي بيستقبلوا السن ده.", []);
}

function suggestByAge(list: Counsellor[], age: number, info: SiteInfo, lang: string): Rich {
  const ar = lang !== "en";
  const fits = list.filter((c) => (c.min_age == null || age >= c.min_age) && (c.max_age == null || age <= c.max_age));
  if (fits.length === 0) {
    return rich(ar ? `مفيش مشير في البيانات دلوقتي بيستقبل سن ${age}.` : `No counsellor in the data covers age ${age} right now.`, [{ label: ar ? "الحجز" : "Booking", value: bookingRow(info, "counselling", lang === "en" ? "en" : "ar") }]);
  }
  const items: Item[] = fits.slice(0, 3).map((c) => ({
    label: c.full_name,
    strong: true,
    value: [ar ? c.specialty_ar : c.specialty_en, cnsTypes(c, lang), cnsPriceBits(c, lang), cnsAge(c, lang)].join(ar ? "، " : " · "),
  }));
  items.push({ label: ar ? "الحجز" : "Booking", value: bookingRow(info, "counselling", lang === "en" ? "en" : "ar") });
  return rich(ar ? `المناسب لسن ${age}` : `Counsellors who cover age ${age}`, items);
}

/** The background a counsellor wrote about themselves, only when the visitor asked for it. */
const BIO_WORDS = ["مؤهل", "مؤهلات", "موهل", "خبره", "خبرة", "نبذه", "نبذة", "سيره", "سيرة", "شهادات", "دراسه", "دراسة",
                   "اتعلم", "اتعلمت", "background", "qualification", "qualifications", "experience", "bio", "cv"];

/** "which courses does he teach" — answered from the round leader the public course view already carries. */
const TEACH_WORDS = ["بيدرس", "بتدرس", "يدرس", "تدرس", "بيدرسه", "كورسات", "دورات", "teaches", "teach", "courses"];

function wantsBackground(question: string): boolean {
  const q = normalizeAr(question);
  return BIO_WORDS.some((w) => matchesWord(q, w));
}

function wantsTeaching(question: string): boolean {
  const q = normalizeAr(question);
  return TEACH_WORDS.some((w) => matchesWord(q, w));
}

/** The two questions worth offering after a counsellor's card: his background, and the courses he leads. */
function counsellorQuick(c: Counsellor, lang: string): string[] {
  return lang === "en"
    ? [`Background of ${c.full_name}`, `Courses of ${c.full_name}`]
    : [`مؤهلات ${c.full_name}`, `كورسات ${c.full_name}`];
}

/** One counsellor, as the visitor asked: what they take, the price of the type he asked about (or the
 *  price of every type they take when he did not say), their background or their courses when he asked
 *  for those, and the booking line last. Nothing is invented, and nothing private is here: the public
 *  view has no phone, no e-mail and no internal id. */
function counsellorCard(c: Counsellor, info: SiteInfo, lang: string, want: Want,
                        opts: { lead?: string; about?: boolean; courses?: Course[] | null } = {}): Rich {
  const ar = lang !== "en";
  const book = { label: ar ? "الحجز" : "Booking", value: bookingRow(info, "counselling", lang === "en" ? "en" : "ar") };
  const items: Item[] = [
    { label: ar ? "التخصص" : "Specialty", value: ar ? c.specialty_ar : c.specialty_en },
    { label: ar ? "بيستقبل" : "Accepts", value: cnsTypes(c, lang) },
  ];

  const asked = want === "individual" || want === "couple" ? want : null;
  const takes = asked === "individual" ? c.accepts_individual : asked === "couple" ? c.accepts_couple : false;

  if (asked && takes) {
    // exactly the type he asked about, at its own price
    items.push({ label: ar ? `سعر ${typeWord(asked, lang)}` : `${typeWord(asked, lang)} price`,
                 value: priceText(asked === "individual" ? c.price_individual : c.price_couple, lang) });
  } else {
    // no type in the question, or a type they do not take: every type they do take, with its price
    if (c.accepts_individual) items.push({ label: ar ? "سعر فردي" : "Individual", value: priceText(c.price_individual, lang) });
    if (c.accepts_couple) items.push({ label: ar ? "سعر زوجي" : "Couple", value: priceText(c.price_couple, lang) });
  }

  if (c.min_age != null || c.max_age != null) items.push({ label: ar ? "السن" : "Ages", value: cnsAge(c, lang) });
  if (c.married_only) items.push({ label: ar ? "ملاحظة" : "Note", value: ar ? "للمتزوجين فقط" : "married couples only" });

  // what they wrote about themselves: one line per bullet, so five qualifications are not a wall of text
  if (opts.about) {
    const bio = c.description ? bullets(c.description) : "";
    items.push({ label: ar ? "نبذة" : "About", block: true,
                 value: bio || (ar ? "مفيش نبذة مكتوبة للمشير ده في البيانات." : "No background is written for this counsellor.") });
  }

  // the courses this counsellor leads, from the leader the public course view already carries
  if (opts.courses) {
    const names = opts.courses
      .filter((k) => k.rounds.some((r) => r.leader_name && normalizeAr(r.leader_name) === normalizeAr(c.full_name)))
      .map((k) => k.name);
    items.push({ label: ar ? "الكورسات" : "Courses",
                 value: names.length ? names.join(ar ? "، " : ", ")
                                     : (ar ? "مفيش كورس مسجل باسمه في البيانات." : "No course is assigned to them in the data.") });
  }

  items.push(book);

  const refusal = asked && !takes
    ? (ar ? `«${c.full_name}» مبيقدمش جلسات ${asked === "couple" ? "زوجية" : "فردية"}`
          : `«${c.full_name}» does not offer ${asked} sessions`)
    : null;
  return rich(opts.lead ?? refusal ?? `«${c.full_name}»`, items);
}

/* ---------- level 1: fixed templates from the database ---------- */

type Intent = "price" | "date" | "seats" | "sessions" | "audience" | "about" | "type" | "open" | "book" | "apply" | "choose" | "list";

const KEYWORDS: Record<Intent, string[]> = {
  price: ["سعر", "اسعار", "بكام", "تكلفه", "تكاليف", "فلوس", "اقساط", "قسط", "مقدم", "price", "cost", "how much", "fees", "fee", "expensive"],
  date: ["ميعاد", "موعد", "مواعيد", "امتي", "امته", "تبدا", "هيبدا", "بدايه", "تاريخ", "شهر", "دفعه جديده", "start", "date", "when", "begins", "starts"],
  seats: ["اماكن", "مكان", "متبقي", "فاضل", "مقاعد", "شاغر", "سيت", "seats", "available", "places", "spots", "vacancies"],
  sessions: ["محاضرات", "محاضره", "عدد الحصص", "حصص", "مده", "دقايق", "ساعات", "sessions", "duration", "how long", "minutes", "hours"],
  audience: ["لمين", "السن", "سن", "عمري", "عندي", "سنه", "سنين", "كبار", "صغار", "مراهق", "اطفال", "الفئه", "audience", "age", "who is it for", "who is this for"],
  about: ["عن الكورس", "عن الندوه", "عن الدوره", "عن البرنامج", "عن ايه", "ايه ده", "ايه دا", "الكورس ده", "بيتكلم عن", "وصف", "محتوي", "هدف", "هستفيد", "about", "summary", "tell me about", "what is it about"],
  type: ["نوع", "نوعه", "دوره ولا", "ندوه", "ورشه", "type"],
  open: ["مفتوح", "مقفول", "قافل", "متاح", "open", "closed"],
  book: ["احجز", "حجز", "اسجل", "اسجل", "سجل", "اشترك", "ادفع", "دفع", "فيزا", "فودافون", "تحويل", "book", "register", "pay"],
  apply: ["اقدم", "أقدم", "اقدم على", "التقديم", "تقديم", "استماره", "استمارة", "اورق", "أوراق", "apply", "application", "enroll", "sign up"],
  choose: ["اختار", "ساعدني", "ترشح", "انسب", "مناسب", "ايه الفرق", "افضل", "recommend", "which"],
  list: ["الكورسات", "كل الكورسات", "قايمه الكورسات", "البرامج", "ايه المتاح", "الكورسات المتاحه", "courses", "available courses"],
};

function matchesWord(haystack: string, word: string): boolean {
  const w = normalizeAr(word);
  if (!w) return false;
  if (/^[a-z]+$/.test(w)) return new RegExp(`\\b${w}\\b`).test(haystack);
  return haystack.includes(w);
}

function detectIntents(question: string): Intent[] {
  const q = normalizeAr(question);
  const found: Intent[] = [];
  for (const [intent, words] of Object.entries(KEYWORDS) as [Intent, string[]][]) {
    if (words.some((w) => matchesWord(q, w))) found.push(intent);
  }
  return found;
}

/* Words in a course name that say nothing on their own: "New Test Course" must not be found by the
   word "course", and "كورس" is what the visitor calls the thing, not its name. */
const COURSE_STOP = new Set(["course", "courses", "for", "the", "and", "of", "new", "test",
                             "كورس", "كورسات", "دوره", "دورة", "ندوه", "ندوة", "برنامج"]);

type CourseHit = { course: Course; exact: boolean };

/** The one course the visitor means, found the way people actually type it: the whole name, every
 *  significant word of it in any order, one distinctive word on its own ("Marriage", "Teens"), or the
 *  name with a letter or two wrong. */
function findCourse(courses: Course[], question: string): CourseHit | null {
  const q = normalizeAr(question);

  // 1. the whole name, as the site writes it
  let best: Course | null = null;
  let bestLen = 0;
  for (const course of courses) {
    const name = normalizeAr(course.name);
    if (name.length >= 4 && q.includes(name) && name.length > bestLen) { best = course; bestLen = name.length; }
  }
  if (best) return { course: best, exact: true };

  // 2. every significant word of a name, in any order
  for (const course of courses) {
    const words = normalizeAr(course.name).split(" ").filter((w) => w.length > 2 && !COURSE_STOP.has(w));
    if (words.length >= 2 && words.every((w) => q.includes(w))) return { course, exact: true };
  }

  // 3. one distinctive word of the name on its own ("Marriage", "Anger", "Teens")
  let single: Course | null = null;
  let singleLen = 0;
  for (const course of courses) {
    for (const w of normalizeAr(course.name).split(" ")) {
      if (w.length < 4 || COURSE_STOP.has(w)) continue;
      if (matchesWord(q, w) && w.length > singleLen) { single = course; singleLen = w.length; }
    }
  }
  if (single) return { course: single, exact: true };

  // 4. a name typed with a letter or two wrong
  const tokens = q.split(/[^\p{L}\p{N}]+/u).filter((t) => t.length > 2);
  let fuzzy: Course | null = null;
  let fuzzyLen = 0;
  for (const course of courses) {
    const words = normalizeAr(course.name).split(" ").filter((w) => w.length > 3 && !COURSE_STOP.has(w));
    if (!words.length) continue;
    const near = words.every((w) => tokens.some((t) =>
      t === w || (Math.abs(t.length - w.length) <= 2 && editDistance(t, w) <= (w.length >= 6 ? 2 : 1))));
    const longest = Math.max(...words.map((w) => w.length));
    if (near && longest > fuzzyLen) { fuzzy = course; fuzzyLen = longest; }
  }
  return fuzzy ? { course: fuzzy, exact: false } : null;
}

/* ---------- did the visitor type a name we do not have? ---------- */
/* Every word the assistant understands is in this set. Whatever is left over in a question is something
   the visitor typed as a name, and if it did not resolve, saying so is the answer. Printing the whole
   catalogue instead answers a question nobody asked. */

const VOCAB = new Set<string>();
for (const list of Object.values(KEYWORDS)) for (const w of list) VOCAB.add(normalizeAr(w));
for (const w of [...CNS_WORDS, ...SUIT_WORDS, ...BIO_WORDS, ...TEACH_WORDS]) VOCAB.add(normalizeAr(w));
const PLAIN_WORDS = [
  "انا", "انت", "هو", "هي", "ده", "دي", "دا", "ايه", "فين", "امتي", "امته", "كام", "ازاي", "عايز", "عاوزه", "ممكن", "لو",
  "سمحت", "من", "على", "في", "عن", "مع", "الى", "الي", "و", "او", "بس", "هل", "ليه", "كمان", "شويه", "دلوقتي", "ال", "يا",
  "بعد", "قبل", "عشان", "محتاج", "عندي", "عندكو", "عندكم", "بتاع", "بتاعت", "فيه", "فيها", "عاوز", "بحب", "نفسي", "مين",
  "الكورس", "كورس", "كورسات", "الدوره", "دوره", "دورة", "الندوه", "ندوه", "ندوة", "برنامج", "البرنامج",
  "مشير", "مشيرين", "المشير", "المشيرين", "جلسه", "جلسة", "جلسات", "سعر", "اسعار", "مواعيد", "ميعاد", "موعد",
  "مكان", "اماكن", "محاضرات", "محاضره", "محاضرة", "سن", "سنين", "سنه", "سنة", "شهر", "يوم", "اسبوع", "ساعه", "ساعة",
  "دقيقه", "دقيقة", "مره", "مرة", "الف", "جنيه", "مصري", "فردي", "فرديه", "زوجي", "زوجيه", "متزوج", "متزوجه",
  "اطفال", "مراهقين", "مراهقون", "مراهق", "بالغين", "بالغون", "شباب", "اسر", "خدام", "ورشه", "ورش", "ندوات", "كبار", "صغار",
  "الاول", "التاني", "الجديد", "الجديده", "متاح", "متاحه", "مفروض", "برضو", "كده", "زي", "بكام", "قد",
  "the", "a", "an", "of", "for", "is", "are", "what", "how", "much", "when", "where", "which", "do", "does", "i", "you",
  "my", "me", "can", "tell", "about", "please", "hi", "hello", "course", "courses", "session", "sessions", "price", "cost",
  "dates", "date", "seats", "places", "apply", "book", "booking", "counselor", "counselors", "counsellor", "counsellors",
  "therapist", "and", "in", "on", "to", "with", "that", "this", "it", "there", "any", "available", "would", "like", "want",
];
for (const w of PLAIN_WORDS) VOCAB.add(normalizeAr(w));

/** The words in a question that are not part of anything the assistant knows: a name, most likely. */
function unknownWords(question: string): string[] {
  return normalizeAr(question)
    .split(/[^\p{L}\p{N}]+/u)
    .filter((t) => t.length > 1 && !/^\d+$/.test(t))
    .filter((t) => !VOCAB.has(t) && !VOCAB.has(t.replace(/^(ال|لل)/, "")));
}

const COURSE_MARK = /كورس|دوره|ندوه|برنامج|course|seminar|workshop/;

/* Arabic words that mean a course's English name: a visitor says «الغضب», the course is "Anger…".
   Only words that name a course we actually have are mapped here; anything else goes to the model. */
const AR_NAME_HINTS: Record<string, string> = {
  "غضب": "anger", "الغضب": "anger",
  "زواج": "marriage", "الزواج": "marriage", "جواز": "marriage", "متزوج": "marriage", "متزوجين": "marriage",
  "مراهق": "teens", "مراهقين": "teens", "مراهقون": "teens", "مراهقه": "teens", "المراهقين": "teens",
};

/** The question plus the English words its Arabic terms stand for, so the name matcher can see them. */
function expandSynonyms(question: string): string {
  const extra = normalizeAr(question)
    .split(/[^\p{L}\p{N}]+/u)
    .map((t) => AR_NAME_HINTS[t] ?? AR_NAME_HINTS[t.replace(/^(ال|لل)/, "")])
    .filter(Boolean);
  return extra.length ? `${question} ${extra.join(" ")}` : question;
}

/** The booking row stays short: the number itself, or the note when there is no number yet. */
function bookingRow(info: SiteInfo, part: "courses" | "counselling" = "courses", lang: "ar" | "en" = "ar"): string {
  const wa = part === "counselling" ? info.counselling_whatsapp : info.courses_whatsapp;
  if (wa) return lang === "en" ? `WhatsApp +${wa}` : `واتساب +${wa}`;
  if (info.phone) return lang === "en" ? `Call ${info.phone}` : `اتصل على ${info.phone}`;
  return info.booking_note || "الحجز والدفع بيتم مع المركز مباشرة.";
}

function answerFromData(course: Course, intents: Intent[], info: SiteInfo, part: "courses" | "counselling", lang: "ar" | "en" = "ar"): Rich | null {
  const en = lang === "en";
  const items: Item[] = [];
  const rounds = course.rounds;
  const first = rounds[0] ?? null;
  const price = (v: number | null) => en ? priceText(v, lang) : money(v);
  const roundName = (r: Round, i: number) => en ? `Round ${r.round_number ?? i + 1}` : `الدفعة ${r.round_number ?? i + 1}`;

  if (intents.includes("price")) {
    if (!first) items.push({ label: en ? "Price" : "السعر", value: en ? "no open round right now" : "مفيش دفعة مفتوحة دلوقتي" });
    else if (rounds.length === 1) items.push({ label: en ? "Price" : "السعر", value: price(first.price) });
    else rounds.forEach((r, i) => items.push({ label: roundName(r, i), value: price(r.price) }));
  }

  if (intents.includes("date")) {
    if (!first) items.push({ label: en ? "Dates" : "المواعيد", value: en ? "no open dates right now" : "مفيش مواعيد مفتوحة دلوقتي" });
    else if (rounds.length === 1) {
      const start = dateText(first.start_date, lang);
      const end = dateText(first.end_date, lang);
      if (start) items.push({ label: en ? "Starts" : "يبدأ", value: start });
      if (start && end) items.push({ label: en ? "Ends" : "يخلص", value: end });
      if (!start) items.push({ label: en ? "Dates" : "المواعيد", value: en ? "not set yet" : "لسه متحددتش" });
    } else {
      rounds.forEach((r, i) => items.push({
        label: roundName(r, i),
        value: en ? `starts ${dateText(r.start_date, lang) || "not set yet"}` : `تبدأ ${formatDate(r.start_date) || "لسه متحددش"}`,
      }));
    }
  }

  if (intents.includes("sessions")) {
    if (first && (first.sessions_count || first.session_minutes)) {
      const bits: string[] = [];
      if (first.sessions_count) bits.push(sessionsText(first.sessions_count, lang));
      if (first.session_minutes) bits.push(en ? `${first.session_minutes} minutes each` : `كل محاضرة ${first.session_minutes} دقيقة`);
      items.push({ label: en ? "Sessions" : "المحاضرات", value: bits.join(en ? ", " : "، ") });
    } else items.push({ label: en ? "Sessions" : "المحاضرات", value: en ? "not set in the data" : "مش متحدد في البيانات" });
  }

  if (intents.includes("seats")) {
    if (!first) items.push({ label: en ? "Places" : "الأماكن", value: en ? "no open rounds right now" : "مفيش دفعات مفتوحة دلوقتي" });
    else rounds.forEach((r, i) => {
      const value = r.seats_left === null
        ? (en ? "not limited" : "مش محددة")
        : r.seats_left <= 0 ? (en ? "full" : "كاملة") : (en ? `${seatsText(r.seats_left, lang)} left` : `فاضل ${seatsWord(r.seats_left)}`);
      items.push({ label: rounds.length > 1 ? roundName(r, i) : (en ? "Places" : "الأماكن"), value });
    });
  }

  if (intents.includes("audience")) {
    // "not written" is worth a row only when it is the whole answer; beside a real fact it is noise
    const value = course.audience || (en ? "not written in the data" : "مش مكتوبة في البيانات");
    if (course.audience || items.length === 0) items.push({ label: en ? "Who it is for" : "الفئة المستهدفة", value });
  }

  const hasFact = intents.some((i) => ["price", "date", "seats", "sessions", "audience", "apply"].includes(i));
  const about = clean(course.summary || course.headline || course.description);
  if (intents.includes("about")) {
    if (about) items.push({ label: en ? "About the course" : "عن الكورس", block: true, value: about });
    else if (!hasFact) {
      // nothing is written about it: say that once, then give what the data does hold — never an empty row
      return overviewCard(course, info, part, lang, en
        ? "No description is written for this course yet. This is what the data has:"
        : "الوصف لسه مش مكتوب للكورس ده في البيانات. ده المتاح:");
    }
  }

  if (intents.includes("type")) {
    const typeWord_ = en ? (course.type_en || "course") : (course.type_ar || "كورس");
    const segment_ = en ? (course.segment_en || course.segment_ar) : course.segment_ar;
    items.push({ label: en ? "Type" : "النوع", value: segment_ ? `${typeWord_} · ${segment_}` : typeWord_ });
  }

  if (intents.includes("open")) {
    const value = rounds.length === 0
      ? (en ? "no rounds available right now" : "مفيش دفعات متاحة دلوقتي")
      : first && first.seats_left !== null && first.seats_left <= 0
        ? (en ? "the current round is full, other rounds are still open" : "الدفعة الحالية كاملة، بس فيه دفعات تانية متاحة")
        : (en ? "there is a round open for registration right now" : "فيه دفعة متاحة للتسجيل دلوقتي");
    items.push({ label: en ? "Registration" : "التسجيل", value });
  }

  if (intents.includes("book")) items.push({ label: en ? "Booking" : "الحجز", value: bookingRow(info, part, lang) });
  // "how do I apply": the same door as booking — the centre — and the start date when there is a round
  if (intents.includes("apply")) {
    items.push({ label: en ? "Applying" : "التقديم", value: bookingRow(info, part, lang) });
    if (first && first.start_date && !intents.includes("date")) {
      items.push({ label: en ? "Starts" : "يبدأ", value: dateText(first.start_date, lang) });
    }
  }
  if (items.length === 0) return null;
  return rich(`«${course.name}»`, items);
}

/** Every course at a glance: the menu's "available courses", "prices" and "dates" questions. */
function listCourses(courses: Course[], kind: "all" | "price" | "date", info: SiteInfo, part: "courses" | "counselling", lang: "ar" | "en" = "ar"): Rich {
  const en = lang === "en";
  const items: Item[] = courses.map((c) => {
    const r = c.rounds[0];
    const bits: string[] = [];
    const segment = en ? (c.segment_en || c.segment_ar) : c.segment_ar;
    if (kind !== "date" && segment) bits.push(segment);
    if (kind !== "date") {
      if (r?.price != null) bits.push(en ? priceText(r.price, lang) : money(r.price));
      else if (kind === "price") bits.push(en ? "no published price right now" : "مفيش سعر منشور دلوقتي");
    }
    if (kind !== "price") bits.push(r?.start_date
      ? (en ? `starts ${dateText(r.start_date, lang)}` : `يبدأ ${formatDate(r.start_date)}`)
      : (en ? "no open dates" : "مفيش مواعيد مفتوحة"));
    return { label: c.name, value: bits.join(en ? ", " : "، "), strong: true };
  });
  if (!items.length) return rich(en ? "No courses are available right now." : "مفيش كورسات متاحة دلوقتي.", []);
  items.push({ label: en ? "Booking" : "الحجز", value: bookingRow(info, part, lang) });
  const lead = kind === "price"
    ? (en ? "Course prices" : "أسعار الكورسات")
    : kind === "date" ? (en ? "Course dates" : "مواعيد الكورسات") : (en ? "Available courses" : "الكورسات المتاحة");
  return rich(lead, items);
}

/** The counsellors at a glance: who they are, the types they take, each type's own price. Eight rows at
 *  a time, because a message longer than that is unreadable in the widget. */
function listCounsellors(list: Counsellor[], kind: "all" | "price", info: SiteInfo, lang: string, lead?: string): Rich {
  const ar = lang !== "en";
  const shown = list.slice(0, 8);
  const items: Item[] = shown.map((c) => ({
    label: c.full_name,
    strong: true,
    value: [ar ? c.specialty_ar : c.specialty_en, cnsTypes(c, lang), cnsPriceBits(c, lang), kind === "all" ? cnsAge(c, lang) : ""]
      .filter((x) => x.length > 0).join(ar ? "، " : " · "),
  }));
  if (list.length > shown.length) {
    items.push({ label: ar ? "كمان" : "More", value: ar ? `فيه ${list.length - shown.length} مشير تاني عندنا` : `${list.length - shown.length} more counsellors` });
  }
  items.push({ label: ar ? "الحجز" : "Booking", value: bookingRow(info, "counselling", lang === "en" ? "en" : "ar") });
  return rich(lead ?? (kind === "price" ? (ar ? "أسعار الجلسات" : "Session prices") : (ar ? "المشيرين" : "Counsellors")), items);
}

/** The attribute a question asks for, as a test against a course. A question that names a kind of course
 *  ("كورس المراهقين", "الندوات", "كورسات البالغون") must be answered with that kind only — never with the
 *  whole catalogue. Words are matched on the stem, because the data says «المراهقون» and the visitor
 *  writes «المراهقين». */
const COURSE_HINTS: { ask: RegExp; match: RegExp }[] = [
  { ask: /مراهق|مراهقين|مراهقون|teen/, match: /مراهق|teen/ },
  { ask: /طفل|اطفال|صغار|child|kid/, match: /طفل|اطفال|child|kid/ },
  { ask: /شباب|جامع|youth|young/, match: /شباب|youth|young/ },
  { ask: /اسر|اسره|ازواج|متزوج|جواز|زواج|عروسين|marriage|couple|family/, match: /اسر|ازواج|marriage|couple|family/ },
  { ask: /خدام|servant/, match: /خدام|servant/ },
  { ask: /بالغ|بالغين|كبار|adult/, match: /بالغ|adult/ },
  { ask: /ندو|ندوه|ندوات|seminar|webinar/, match: /ندو|seminar|webinar/ },
  { ask: /ورش|ورشه|workshop/, match: /ورش|workshop/ },
];

const courseBlob = (c: Course) => normalizeAr(`${c.name} ${c.segment_ar} ${c.segment_en} ${c.type_ar} ${c.type_en} ${c.audience} ${c.summary} ${c.headline}`);

/** The courses a question is actually about, and whether it asked for a kind at all. */
function filterCourses(courses: Course[], question: string): { list: Course[]; filtered: boolean } {
  const q = normalizeAr(question);
  const hints = COURSE_HINTS.filter((h) => h.ask.test(q));
  if (!hints.length) return { list: courses, filtered: false };
  const list = courses.filter((c) => {
    const blob = courseBlob(c);
    return hints.every((h) => h.match.test(blob));
  });
  return { list, filtered: true };
}

/** "Which course suits me?" — a data-driven shortlist, never a made-up recommendation. */
function suggestCourses(courses: Course[], question: string, info: SiteInfo, part: "courses" | "counselling", lang: "ar" | "en" = "ar"): Rich {
  const en = lang === "en";
  const q = normalizeAr(question);
  const digits = toLatinDigits(q).match(/\d{1,2}/);
  const age = digits ? Number(digits[0]) : null;
  const wantsChild = /طفل|اطفال|ابني|بنتي|ابن|بنت|صغير|مراهق|مراهقين|سن المدرسه|child|kid|teen|son|daughter/.test(q);
  const wantsCouple = /جواز|زواج|متزوج|متزوجه|عروسين|خطوبه|علاقه|marriage|married|couple/.test(q);

  const scored = courses
    .map((c) => {
      let score = 0;
      const blob = normalizeAr(`${c.name} ${c.segment_ar} ${c.audience} ${c.summary} ${c.type_ar}`);
      if (wantsChild && /طفل|اطفال|مراهق|صغير|ابناء|teen|kid|child/.test(blob)) score += 3;
      if (wantsCouple && /جواز|زواج|متزوج|ازواج|عروسين|marriage|couple/.test(blob)) score += 3;
      if (age !== null) {
        if (age < 18 && /طفل|اطفال|مراهق|صغير|teen|kid|child/.test(blob)) score += 2;
        if (age >= 18 && !/طفل|اطفال|مراهق|teen|kid/.test(blob)) score += 1;
      }
      if (c.rounds.length > 0) score += 2;
      return { c, score };
    })
    .filter((x) => x.score > 0)
    .sort((a, b) => b.score - a.score)
    .slice(0, 3)
    .map((x) => x.c);

  const list = scored.length ? scored : courses.filter((c) => c.rounds.length > 0).slice(0, 3);
  if (!list.length) return rich(en ? "There are no courses I can suggest right now." : "مفيش كورسات متاحة دلوقتي أقدر أرشح منها.", []);

  const items: Item[] = list.map((c) => {
    const r = c.rounds[0];
    const bits: string[] = [];
    const segment = en ? (c.segment_en || c.segment_ar) : c.segment_ar;
    if (segment) bits.push(segment);
    if (r?.price != null) bits.push(en ? priceText(r.price, lang) : money(r.price));
    if (r?.start_date) bits.push(en ? `starts ${dateText(r.start_date, lang)}` : `يبدأ ${formatDate(r.start_date)}`);
    return { label: c.name, value: bits.join(en ? ", " : "، "), strong: true };
  });
  items.push({ label: en ? "Booking" : "الحجز", value: bookingRow(info, part, lang) });
  return rich(en ? "The closest matches to your question" : "أقرب حاجات لسؤالك", items);
}

/** One course, everything the data really holds, in one short card: no empty rows and no wall of text.
 *  This is the answer to "tell me about this course" and the shape a visitor gets when he names a course
 *  and asks nothing else. */
function overviewCard(course: Course, info: SiteInfo, part: "courses" | "counselling", lang: "ar" | "en", lead?: string): Rich {
  const en = lang === "en";
  const first = course.rounds[0] ?? null;
  const items: Item[] = [];

  const typeText = [en ? (course.type_en || course.type_ar) : course.type_ar,
                    en ? (course.segment_en || course.segment_ar) : course.segment_ar]
    .filter((x) => x && x.length > 0).join(" · ");
  if (typeText) items.push({ label: en ? "Type" : "النوع", value: typeText });

  const about = clean(course.summary || course.headline || course.description);
  if (about) items.push({ label: en ? "About the course" : "عن الكورس", block: true, value: about });

  if (course.audience) items.push({ label: en ? "Who it is for" : "الفئة المستهدفة", value: course.audience });

  if (first) {
    items.push({ label: en ? "Price" : "السعر", value: en ? priceText(first.price, lang) : money(first.price) });
    const start = dateText(first.start_date, lang);
    const end = dateText(first.end_date, lang);
    if (start) items.push({ label: en ? "Starts" : "يبدأ", value: start });
    if (end) items.push({ label: en ? "Ends" : "يخلص", value: end });
    const sess: string[] = [];
    if (first.sessions_count) sess.push(sessionsText(first.sessions_count, lang));
    if (first.session_minutes) sess.push(en ? `${first.session_minutes} minutes each` : `كل محاضرة ${first.session_minutes} دقيقة`);
    if (sess.length) items.push({ label: en ? "Sessions" : "المحاضرات", value: sess.join(en ? ", " : "، ") });
    if (first.seats_left !== null) {
      items.push({ label: en ? "Places" : "الأماكن", value: first.seats_left <= 0
        ? (en ? "full" : "كاملة")
        : (en ? `${seatsText(first.seats_left, lang)} left` : `فاضل ${seatsWord(first.seats_left)}`) });
    }
  } else {
    items.push({ label: en ? "Rounds" : "الدفعات", value: en ? "no round is open for registration right now" : "مفيش دفعة مفتوحة للتسجيل دلوقتي" });
  }

  items.push({ label: en ? "Booking" : "الحجز", value: bookingRow(info, part, lang) });
  return rich(lead ?? `«${course.name}»`, items);
}

/** Did the visitor only name the course ("Anger Management for Teens", "تفاصيل الكورس") and ask nothing
 *  else? Then the card is the answer; anything more specific goes to the templates or the model. */
function namesOnly(course: Course, question: string): boolean {
  const stop = new Set(["الكورس", "كورس", "الدوره", "الندوه", "البرنامج", "تفاصيل", "عن", "هو", "ايه", "ده", "دي", "ازاي"]);
  const rest = normalizeAr(question)
    .split(normalizeAr(course.name)).join(" ")
    .replace(/[^\p{L}\p{N}\s]+/gu, " ")
    .split(/\s+/)
    .filter((w) => w.length > 0 && !stop.has(w));
  return rest.length <= 2;
}

/* ---------- level 2: the LLM (only for what the templates do not cover) ---------- */

function courseForPrompt(course: Course) {
  return {
    name: course.name, type: course.type_ar, segment: course.segment_ar, summary: course.summary, audience: course.audience,
    rounds: course.rounds.map((r) => ({ price: r.price, start_date: r.start_date, end_date: r.end_date, seats_left: r.seats_left,
                                        sessions_count: r.sessions_count, session_minutes: r.session_minutes })),
  };
}

function allNumbersIn(text: string): string[] {
  return toLatinDigits(text).match(/\d+(?:[.,]\d+)?/g) ?? [];
}

async function askLLM(question: string, courses: Course[], course: Course | null, info: SiteInfo): Promise<string | null> {
  if (!LLM_KEY) return null;
  const data = (course ? [courseForPrompt(course)] : courses.map(courseForPrompt));
  const system = [
    "أنت مساعد أكاديمي لمؤسسة بتقدم كورسات وندوات وجلسات مشورة.",
    "اتكلم بالمصري، بجمل قصيرة، من غير مقدمات.",
    "ممنوع تمامًا تكتب أي سعر أو تاريخ أو عدد أماكن أو أي رقم من عندك.",
    "الأرقام الوحيدة المسموح بيها هي اللي موجودة في البيانات اللي تحت، ولو السؤال محتاج رقم مش موجود فيها قول: معنديش معلومة عن النقطة دي.",
    "الحجز مش بيتم على الموقع: لو حد طلب يحجز قول إن الحجز مع المركز، واذكر رقم الواتساب لو موجود في البيانات.",
    "لو السؤال مالوش علاقة بالكورسات ولا المشورة، قول إنك بتساعد في أسئلة الكورسات والمشورة بس.",
    "لو المستخدم سلّم عليك، رد التحية بنفس نوعها (مساء الخير ← مساء النور، صباح الخير ← صباح النور، السلام عليكم ← وعليكم السلام)، وبعدها جملة واحدة إنك بتساعد في أسعار الكورسات والندوات وجلسات المشورة.",
    "اكتب أي رقم بالأرقام الإنجليزية 0-9، مش الأرقام العربية ٠١٢.",
    "متكتبش أكتر من ٤ جمل.",
    "",
    "بيانات المؤسسة:",
    JSON.stringify({ name: info.org_name, courses_whatsapp: info.courses_whatsapp, counselling_whatsapp: info.counselling_whatsapp, booking: info.booking_note }, null, 1),
    "",
    "بيانات الكورسات:",
    JSON.stringify(data, null, 1),
  ].join("\n");

  // OpenAI's newer models reject `max_tokens` and want `max_completion_tokens`; Gemini's
  // OpenAI-compatible endpoint only knows `max_tokens`. Pick by endpoint.
  const tokenLimit = /openai\.com/i.test(LLM_URL) ? { max_completion_tokens: 300 } : { max_tokens: 300 };
  const res = await fetch(LLM_URL, {
    method: "POST",
    headers: { "Content-Type": "application/json", Authorization: `Bearer ${LLM_KEY}` },
    body: JSON.stringify({ model: LLM_MODEL, messages: [{ role: "system", content: system }, { role: "user", content: question }], ...tokenLimit }),
  });
  if (!res.ok) return null;

  const json = await res.json();
  const answer = json?.choices?.[0]?.message?.content;
  if (typeof answer !== "string" || !answer.trim()) return null;

  // any number that is not in our data rejects the answer
  const allowed = new Set<string>();
  for (const num of allNumbersIn(JSON.stringify(data) + JSON.stringify(info))) {
    allowed.add(num);
    allowed.add(num.replace(/[.,]00$/, ""));
    // the same number as the site writes it: 1,200
    allowed.add(num.replace(/\B(?=(\d{3})+(?!\d))/g, ","));
  }
  const invented = allNumbersIn(answer).filter((n) => !allowed.has(n) && !allowed.has(n.replace(/[.,]00$/, "")));
  if (invented.length > 0) return null;
  return answer.trim();
}

/* ---------- the model, used to CHOOSE one row and nothing else ---------- */
/* When the word lists cannot tell which course or counsellor the visitor means ("كورس الغضب",
   "مستر باسم"), the model is asked for a number. It never writes an answer: the number is checked
   against the rows we hold, and every price, date and seat in the reply still comes from the database. */

async function askModelForIndex(system: string, user: string): Promise<number | null> {
  if (!LLM_KEY) return null;
  const tokenLimit = /openai\.com/i.test(LLM_URL) ? { max_completion_tokens: 8 } : { max_tokens: 8 };
  try {
    const res = await fetch(LLM_URL, {
      method: "POST",
      headers: { "Content-Type": "application/json", Authorization: `Bearer ${LLM_KEY}` },
      body: JSON.stringify({ model: LLM_MODEL, temperature: 0, messages: [{ role: "system", content: system }, { role: "user", content: user }], ...tokenLimit }),
    });
    if (!res.ok) return null;
    const body = await res.json();
    const text = body?.choices?.[0]?.message?.content;
    if (typeof text !== "string") return null;
    const found = toLatinDigits(text).match(/\d+/);
    return found ? Number(found[0]) : null;
  } catch { return null; }
}

async function pickCourseWithModel(question: string, courses: Course[]): Promise<Course | null> {
  if (!LLM_KEY || courses.length < 2) return null;
  const list = courses.map((c, i) => `${i + 1}) ${c.name} — ${c.type_ar}، ${c.segment_ar}`).join("\n");
  const system = [
    "أنت بتحدد الكورس اللي الزائر قصده من قائمة كورسات المؤسسة.",
    "رد برقم واحد بس من القائمة، من غير أي كلام تاني.",
    "اختار رقم لو الرسالة بتشير لكورس واحد منهم: بالاسم، أو بمعنى عربي للاسم (مثال: «الغضب» = Anger)، أو بالفئة اللي الكورس ليها (مثال: «المراهقين»).",
    "لو الرسالة مش بتشير لكورس معين، أو بتشير لأكتر من واحد، أو الكورس مش في القائمة، رد بـ 0.",
  ].join("\n");
  const n = await askModelForIndex(system, `الرسالة: ${question}\n\nالكورسات:\n${list}\n\nرقم الكورس:`);
  return n !== null && n >= 1 && n <= courses.length ? courses[n - 1] : null;
}

async function pickCounsellorWithModel(question: string, list: Counsellor[]): Promise<Counsellor | null> {
  if (!LLM_KEY || list.length < 2) return null;
  const rows = list.map((c, i) => `${i + 1}) ${c.full_name} — ${c.specialty_ar}`).join("\n");
  const system = [
    "أنت بتحدد المشير اللي الزائر قصده من قائمة مشيري المركز.",
    "رد برقم واحد بس من القائمة، من غير أي كلام تاني.",
    "اختار رقم لو الرسالة فيها اسم شخص من القائمة، ولو مكتوب بلقب أو غلطة بسيطة (مثال: «مستر باسم» = باسم ذكي، «ميس ميرهان» = ميرهان سعد).",
    "لو مفيش اسم شخص في الرسالة، أو الاسم مش في القائمة، أو فيه أكتر من شخص، رد بـ 0.",
  ].join("\n");
  const n = await askModelForIndex(system, `الرسالة: ${question}\n\nالمشيرين:\n${rows}\n\nرقم المشير:`);
  return n !== null && n >= 1 && n <= list.length ? list[n - 1] : null;
}

/* ---------- rate limit (per visitor session + ip) ---------- */

const hits = new Map<string, number[]>();

function rateLimited(key: string): boolean {
  const now = Date.now();
  const list = (hits.get(key) ?? []).filter((t) => now - t < RATE_LIMIT_WINDOW_MS);
  if (list.length >= RATE_LIMIT_MAX) { hits.set(key, list); return true; }
  list.push(now);
  hits.set(key, list);
  if (hits.size > 5000) hits.clear();
  return false;
}

/* ---------- HTTP ---------- */

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: { ...CORS, "Content-Type": "application/json; charset=utf-8" } });
}

function publicCourse(course: Course) {
  return { id: course.id, name: course.name, type: course.type_ar, segment: course.segment_ar, summary: course.summary,
           audience: course.audience, rounds: course.rounds };
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });

  let courses: Course[] = [];
  let counsellors: Counsellor[] = [];
  let info: SiteInfo;
  try {
    [courses, info, counsellors] = await Promise.all([loadCourses(), loadSiteInfo(), loadCounsellors()]);
  } catch (error) {
    console.error("load failed", String(error));
    return json({ ok: false, error: "data_unavailable", ...rich("مش قادر أوصل لبيانات الكورسات دلوقتي. جرّب تاني بعد شوية.", []), menu: menuFor("ar") }, 200);
  }

  if (req.method === "GET") return json({ ok: true, courses: courses.map(publicCourse), contact: info });
  if (req.method !== "POST") return json({ ok: false, error: "method" }, 405);

  let payload: Record<string, unknown> = {};
  try { payload = await req.json(); } catch { return json({ ok: false, error: "bad_json" }, 400); }

  // `question` is what the site's widget sends; `message`/`text`/`q` are accepted so any client
  // (or a quick curl) gets an answer instead of the "type your question" prompt
  const question = String(payload.question ?? payload.message ?? payload.text ?? payload.q ?? "").trim().slice(0, 500);
  const sessionId = String(payload.session_id ?? "").trim().slice(0, 80) || "anon";
  const rawCourseId = payload.course_id;
  const part: "courses" | "counselling" = payload.part === "counselling" ? "counselling" : "courses";
  const lang: "ar" | "en" = payload.lang === "en" ? "en" : "ar";
  const awaitingAge = payload.awaiting_age === true;
  const ip = req.headers.get("x-forwarded-for")?.split(",")[0]?.trim() ?? "no-ip";

  if (rateLimited(`${sessionId}|${ip}`)) {
    return json({ ok: true, source: "rate_limit", ...rich(lang === "en"
      ? "You sent a lot of messages in a short time. Please wait a little and try again."
      : "بعتّ رسايل كتير في وقت قصير. استنى شوية وجرّب تاني.", []), quick: [], menu: menuFor(lang) });
  }
  if (!question) return json({ ok: true, source: "db", ...rich(lang === "en" ? "Type your question or pick one of the questions." : "اكتب سؤالك أو اختار من الأسئلة.", []), quick: quickFor(lang, part), menu: menuFor(lang) });

  let course: Course | null = null;
  const askedCourseId = rawCourseId !== null && rawCourseId !== undefined && String(rawCourseId).trim() !== "";
  if (askedCourseId) {
    course = courses.find((c) => String(c.id) === String(rawCourseId)) ?? null;
    // a course id we do not have: say so plainly. Answering with every course reads as if the id had been
    // understood, and a visitor on one course page asked about that one.
    if (!course) {
      return json({ ok: true, source: "db", course_id: null, ...rich(lang === "en"
        ? `I could not find that course (id ${String(rawCourseId)}).`
        : `مش لاقي الكورس ده (رقم ${String(rawCourseId)}).`,
        [{ label: lang === "en" ? "Booking" : "الحجز", value: bookingRow(info, part, lang) }]),
        quick: quickFor(lang, part), menu: menuFor(lang), contact: info });
    }
  }
  let courseLead: string | undefined;
  if (!course) {
    const hit = findCourse(courses, expandSynonyms(question));
    if (hit) {
      course = hit.course;
      if (!hit.exact) courseLead = lang === "en" ? `Did you mean «${course.name}»?` : `تقصد «${course.name}»؟`;
    }
  }
  /** The one course is the subject of the answer; a name we had to correct is said once, above it. */
  const leadFor = (r: Rich): Rich => courseLead ? { ...r, lead: courseLead, answer: `${courseLead}\n${r.answer}` } : r;

  const intents = detectIntents(question);
  // a question that names a kind of course is answered about that kind only (a named course is already
  // resolved above and is not filtered)
  const picked = filterCourses(courses, question);
  const scoped = picked.list;
  // a kind only one course has ("كورس المراهقين") is that course, not a list of one
  if (!course && picked.filtered && scoped.length === 1) course = scoped[0];

  /* A word we do not know — Arabic for the course's name ("الغضب"), a title, a heavy misspelling: the
     model names the ONE course, and the answer is still built from the database. */
  const counsellingish = part === "counselling" || wantsCounsellor(question);
  if (!course && !counsellingish) {
    const typed = unknownWords(question);
    const courseish = COURSE_MARK.test(normalizeAr(question));
    if (typed.length > 0 && (courseish || intents.length > 0)) {
      const byModel = await pickCourseWithModel(question, courses);
      if (byModel) {
        course = byModel;
        courseLead = lang === "en" ? `Did you mean «${course.name}»?` : `تقصد «${course.name}»؟`;
      }
    }
  }

  const nothingMatches = (): Response => json({ ok: true, source: "db", course_id: null,
    ...rich(lang === "en" ? "There is no course matching that right now." : "مفيش كورس مطابق للسؤال ده دلوقتي.",
            [{ label: lang === "en" ? "Booking" : "الحجز", value: bookingRow(info, part, lang) }]),
    quick: quickFor(lang, part), menu: menuFor(lang), contact: info });

  // the counsellors: a named counsellor, an age to match, or "who suits me?" -> ask the age first
  if (counsellors.length > 0) {
    let found = findCounsellor(counsellors, question);
    // a name written with a title ("مستر باسم") or spelled unusually: the model names him, the database
    // still writes the card
    if (!found && (part === "counselling" || wantsCounsellor(question)) && unknownWords(question).length > 0) {
      const byModel = await pickCounsellorWithModel(question, counsellors);
      if (byModel) found = { c: byModel, exact: false };
    }
    if (found) {
      const lead = found.exact ? undefined
        : (lang === "en" ? `Did you mean «${found.c.full_name}»?` : `تقصد «${found.c.full_name}»؟`);
      const card = counsellorCard(found.c, info, lang, wantedType(question), {
        lead, about: wantsBackground(question), courses: wantsTeaching(question) ? courses : null,
      });
      return json({ ok: true, source: "db", ...card, quick: counsellorQuick(found.c, lang), menu: menuFor(lang), contact: info });
    }
  }

  /* A name we do not have: say so, and do not print everything we do have. A visitor who typed a name
     asked about that one thing; the whole list answers a different question. Two words that match nothing
     are a name; on the courses side one word counts when the question also says "course". */
  if (!course) {
    const unknown = unknownWords(question);
    const courseish = COURSE_MARK.test(normalizeAr(question));
    if (part === "counselling" && unknown.length >= 2) {
      // which one did he mean: the names only, no prices and no details
      const items: Item[] = counsellors.slice(0, 10).map((c) => ({ label: c.full_name, value: "" }));
      return json({ ok: true, source: "db",
        ...rich(lang === "en" ? "I am not sure which counsellor you mean. These are the ones we have:"
                              : "مش عارف تقصد أنهي مشير. دول اللي عندنا:", items),
        quick: [], menu: menuFor(lang), contact: info });
    }
    if (unknown.length >= 2 || (courseish && unknown.length >= 1)) {
      const items: Item[] = courses.slice(0, 8).map((c) => ({ label: c.name, value: "" }));
      return json({ ok: true, source: "db",
        ...rich(lang === "en" ? "I am not sure which course you mean. These are the ones we have:"
                              : "مش عارف تقصد أنهي كورس. دول اللي عندنا:", items),
        quick: quickFor(lang, part), menu: menuFor(lang), contact: info });
    }
  }

  // the counselling side with no rows at all (the view is empty or denied): say it plainly instead of
  // falling through to the course list, which reads as an answer to a different question
  if (part === "counselling" && counsellors.length === 0 && !course && !intents.includes("book")) {
    const items: Item[] = [{ label: lang === "en" ? "Booking" : "الحجز", value: bookingRow(info, "counselling", lang === "en" ? "en" : "ar") }];
    return json({ ok: true, source: "db", ...rich(lang === "en"
      ? "The counsellors' details are not available right now. Booking and payment are with the centre directly."
      : "بيانات المشيرين مش متاحة دلوقتي. الحجز والدفع مع المركز مباشرة.", items),
      quick: [], menu: menuFor(lang), contact: info });
  }

  if (counsellors.length > 0 && wantsCounsellor(question)) {
    const want = wantedType(question);
    const generic = !SUIT_WORDS.some((w) => normalizeAr(question).includes(normalizeAr(w))) && ageOf(question) == null;
    if (generic) {
      const wantsPrice = detectIntents(question).includes("price");
      // a type in the question narrows the list to the counsellors who take it
      const pool = want === "couple" ? counsellors.filter((c) => c.accepts_couple)
        : want === "individual" ? counsellors.filter((c) => c.accepts_individual)
        : counsellors;
      const lead = want === "couple" ? (lang === "en" ? "Counsellors who take couple sessions" : "المشيرين اللي بيقبلوا جلسات زوجية")
        : want === "individual" ? (lang === "en" ? "Counsellors who take individual sessions" : "المشيرين اللي بيقبلوا جلسات فردية")
        : undefined;
      if (pool.length === 0) {
        return json({ ok: true, source: "db", ...rich(
          lang === "en" ? `No counsellor takes ${want === "couple" ? "couple" : "individual"} sessions right now.`
                        : `مفيش مشير بيقبل جلسات ${want === "couple" ? "زوجية" : "فردية"} دلوقتي.`,
          [{ label: lang === "en" ? "Booking" : "الحجز", value: bookingRow(info, "counselling", lang === "en" ? "en" : "ar") }]),
          quick: [], menu: menuFor(lang), contact: info });
      }
      return json({ ok: true, source: "db", ...listCounsellors(pool, wantsPrice ? "price" : "all", info, lang, lead),
                    quick: [], menu: menuFor(lang), contact: info });
    }
    const age = ageOf(question);
    if (age != null) {
      return json({ ok: true, source: "db", ...suggestByAge(counsellors, age, info, lang), quick: [], menu: menuFor(lang), contact: info });
    }
    return json({ ok: true, source: "db", ...askAgeAnswer(lang), quick: [], menu: menuFor(lang), contact: info, ask_age: true });
  }

  // an age on the counselling side is a counselling question, even when no counsellor's name was typed:
  // answering it with a list of courses is answering a different question (and an age nobody covers must
  // still say so and give the counselling number)
  if (part === "counselling" && counsellors.length > 0) {
    const age = ageOf(question);
    if (age != null) {
      return json({ ok: true, source: "db", ...suggestByAge(counsellors, age, info, lang), quick: [], menu: menuFor(lang), contact: info });
    }
  }

  // a bare age as the answer to "how old are you?"
  if (awaitingAge && counsellors.length > 0) {
    const age = ageOf(question);
    if (age != null) {
      return json({ ok: true, source: "db", ...suggestByAge(counsellors, age, info, lang), quick: [], menu: menuFor(lang), contact: info });
    }
  }

  /* Once one course is resolved it is the only thing any answer may be about: the fact that was asked
     for, or its card. There is no path from here back to the catalogue. */
  if (course) {
    const answer = intents.length > 0 ? answerFromData(course, intents, info, part, lang) : null;
    if (answer) {
      return json({ ok: true, source: "db", course_id: course.id, ...leadFor(answer),
                    quick: quickFor(lang, part), menu: menuFor(lang), contact: info });
    }
    if (intents.length > 0 || namesOnly(course, question)) {
      return json({ ok: true, source: "db", course_id: course.id, ...leadFor(overviewCard(course, info, part, lang)),
                    quick: quickFor(lang, part), menu: menuFor(lang), contact: info });
    }
    // a question this course does not settle: the model answers about THIS course, never the list
  }

  // "which course suits me?" -> a shortlist built from the data
  if (!course && (intents.includes("choose") || (intents.includes("audience") && !picked.filtered))) {
    if (picked.filtered && scoped.length === 0) return nothingMatches();
    return json({ ok: true, source: "db", ...suggestCourses(picked.filtered ? scoped : courses, question, info, part, lang), quick: quickFor(lang, part), menu: menuFor(lang), contact: info });
  }

  // no single course in mind -> the whole list, with the fact that was asked for
  if (!course && (intents.includes("list") || intents.includes("price") || intents.includes("date"))) {
    const kind = intents.includes("price") ? "price" : intents.includes("date") ? "date" : "all";
    if (part === "counselling" && counsellors.length > 0) {
      return json({ ok: true, source: "db", ...listCounsellors(counsellors, kind === "price" ? "price" : "all", info, lang),
                    quick: [], menu: menuFor(lang), contact: info });
    }
    // "the courses for teenagers" lists those; a plain "what courses do you have" still lists them all
    if (picked.filtered && scoped.length === 0) return nothingMatches();
    return json({ ok: true, source: "db", ...listCourses(picked.filtered ? scoped : courses, kind, info, part, lang), quick: quickFor(lang, part), menu: menuFor(lang), contact: info });
  }

  // a question that names a kind of course ("الندوات", "كورسات البالغون", "workshops") but carries none of
  // the usual question words: answer with that kind, from the data, instead of handing it to the model
  if (!course && picked.filtered) {
    if (scoped.length === 0) return nothingMatches();
    return json({ ok: true, source: "db", ...listCourses(scoped, "all", info, part, lang), quick: quickFor(lang, part), menu: menuFor(lang), contact: info });
  }

  // a short factual question with no course picked -> ask which course
  const wordCount = question.split(/\s+/).filter(Boolean).length;
  if (!course && intents.some((i) => i !== "book" && i !== "choose" && i !== "apply") && wordCount <= 7) {
    if (picked.filtered && scoped.length === 0) return nothingMatches();
    const items: Item[] = (picked.filtered ? scoped : courses).slice(0, 8).map((c) => ({ label: c.name, value: lang === "en" ? (c.segment_en || c.segment_ar) : c.segment_ar }));
    return json({ ok: true, source: "db", ...rich(lang === "en" ? "Pick the course first so I can answer" : "اختار الكورس الأول عشان أقدر أجاوب", items), quick: quickFor(lang, part), menu: menuFor(lang), contact: info });
  }

  // booking on its own -> one short line and the number as a row, nothing else
  if (intents.length > 0 && intents.every((i) => i === "book" || i === "apply")) {
    const wa = part === "counselling" ? info.counselling_whatsapp : info.courses_whatsapp;
    const num = wa ? `+${wa}` : info.phone ?? null;
    const lead = intents.includes("apply")
      ? (lang === "en" ? "Applying and booking are on the centre's number only" : "التقديم والحجز على رقم المركز فقط")
      : (lang === "en" ? "Booking is on the centre's number only" : "الحجز على رقم المركز فقط");
    const items: Item[] = num
      ? [{ label: wa ? (lang === "en" ? "WhatsApp" : "واتساب") : (lang === "en" ? "Call" : "اتصل"), value: num }]
      : [{ label: lang === "en" ? "Booking" : "الحجز", value: info.booking_note || "الحجز والدفع بيتم مع المركز مباشرة." }];
    return json({ ok: true, source: "db", ...rich(lead, items), quick: quickFor(lang, part), menu: menuFor(lang), contact: info });
  }

  // the counselling side with a name (or a description) we do not have: say so, and nothing else.
  // Printing the whole list here answered a question nobody asked, and read as if that name was one of them.
  if (part === "counselling" && counsellors.length > 0 && !course && intents.length === 0
      && question.split(/\s+/).filter(Boolean).length <= 6) {
    const short = question.split(/\s+/).filter(Boolean).length <= 3;
    const lead = lang === "en"
      ? (short ? "I do not have a counsellor with that name." : "No counsellor matches that.")
      : (short ? "مفيش مشير بالاسم ده عندنا." : "مفيش مشير مطابق للسؤال ده.");
    return json({ ok: true, source: "db",
      ...rich(lead, [{ label: lang === "en" ? "Booking" : "الحجز", value: bookingRow(info, "counselling", lang) }]),
      quick: [], menu: menuFor(lang), contact: info });
  }

  // level 2: the LLM
  const llmAnswer = await askLLM(question, picked.filtered ? scoped : courses, course, info);
  if (llmAnswer) return json({ ok: true, source: "llm", course_id: course?.id ?? null, ...rich(llmAnswer, []), quick: quickFor(lang, part), menu: menuFor(lang), contact: info });

  // level 3: fallback
  const booking = { label: lang === "en" ? "Booking" : "الحجز", value: bookingRow(info, part, lang) };
  const fallback = course
    ? (lang === "en"
      ? `${course.summary ? `${course.summary} ` : ""}I cannot answer that one right now. You can ask me about the price, the dates, the places left, or who this course is for.`
      : `${course.summary ? `${course.summary} ` : ""}مش قادر أجاوب على السؤال ده دلوقتي. تقدر تسألني عن السعر، المواعيد، الأماكن، أو الكورس ده لِمين.`)
    : part === "counselling"
      ? (lang === "en"
        ? "I cannot answer that one right now. You can ask me about the counsellors, their session prices and ages, or how to book a session."
        : "مش قادر أجاوب على السؤال ده دلوقتي. تقدر تسألني عن المشيرين وأسعار الجلسات والسن، أو إزاي تحجز جلسة.")
      : (lang === "en"
        ? "I cannot answer that one right now. Pick a course above and ask me about the price, the dates or the places left."
        : "مش قادر أجاوب على السؤال ده دلوقتي. اختار كورس من اللي فوق واسألني عن السعر أو المواعيد أو الأماكن.");
  return json({ ok: true, source: "fallback", course_id: course?.id ?? null,
    ...rich(fallback, [booking]), quick: quickFor(lang, part), menu: menuFor(lang), contact: info });
});

import { useCallback, useEffect, useRef, useState } from 'react';
import { Link, useLocation } from 'react-router-dom';
import { useFormat } from '../../lib/data';
import { useI18n } from '../../lib/i18n';
import { supabase } from '../../lib/supabase';
import { Notice } from '../../components/ui';
import { useDrawerPrint } from '../../components/print';
import { cnsErrorText } from '../../lib/cnsErrors';

/** Small helper: write both languages next to each other, so every counselling screen is bilingual. */
export function useL() {
  const { lang } = useI18n();
  const f = useFormat();
  return { lang, ar: lang === 'ar', f, L: (ar: string, en: string) => (lang === 'ar' ? ar : en) };
}

/** The shares the centre works with: a counsellor's cut, or 0 when the session belongs to the centre. */
export const SHARE_OPTIONS = [0, 25, 50, 75, 100];

/** A counsellor takes individual sessions, couple sessions, or both. The two flags behind it can never
 *  both be false (the centre's own check constraint), so the three states are the whole truth. */
export type CnsSessionKind = 'individual' | 'couple' | 'both';

export function sessionKindOf(individual: boolean, couple: boolean): CnsSessionKind {
  return individual && couple ? 'both' : couple ? 'couple' : 'individual';
}

export function sessionFlags(kind: CnsSessionKind) {
  return { individual: kind !== 'couple', couple: kind !== 'individual' };
}

/** The same two flags under the names the counsellor file keeps in its edit state.
 *  (Spreading sessionFlags() into that state writes individual/couple, which it does not read.) */
export function sessionFlagNames(kind: CnsSessionKind) {
  const f = sessionFlags(kind);
  return { accepts_individual: f.individual, accepts_couple: f.couple };
}

/** The bucket the counsellor photos live in (private: staff read it, visitors read the active ones). */
export const PHOTO_BUCKET = 'center-counselor-photos';

/** Every bucket name a centre project has kept counsellor photos in, the current one first. A row that came
 *  across from another project may point at a bucket this project does not have, or hold a whole URL. */
const PHOTO_BUCKETS = [PHOTO_BUCKET, 'counsellor-photos', 'counselor-photos', 'counsellors', 'counselors',
                       'therapist-photos', 'avatars', 'photos'];

/** "center-counselor-photos/counsellors/x.jpg" carries its bucket in front of the path; "counsellors/x.jpg" does not. */
function splitBucket(raw: string) {
  const cut = raw.indexOf('/');
  if (cut > 0) {
    const head = raw.slice(0, cut);
    if (PHOTO_BUCKETS.includes(head)) return { bucket: head as string | null, path: raw.slice(cut + 1) };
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

/** A short-lived link to one stored photo, whatever shape the row was written in: a full URL, a path with its
 *  bucket in front, or a plain path. The buckets are private, so a plain public link would not open. */
export function usePhotoUrl(value: string | null | undefined) {
  const [url, setUrl] = useState<string | null>(null);
  useEffect(() => {
    let alive = true;
    setUrl(null);
    const raw = (value ?? '').trim();
    if (!raw) return;
    if (/^(https?:)?\/\//i.test(raw) || raw.startsWith('data:')) { setUrl(raw); return; }
    void (async () => {
      const { bucket: named, path } = splitBucket(raw);
      // 1. the whole stored path inside the default bucket: "counsellors/1798….jpg" is a folder inside the
      //    bucket, not a bucket, and splitting it there is what used to lose the photo on the staff screens too
      const direct = supabase.storage.from(PHOTO_BUCKET).getPublicUrl(raw).data.publicUrl;
      if (await opens(direct)) { if (alive) setUrl(direct); return; }
      // 2. the path read the other way (bucket name in front)
      if (named) {
        const split = supabase.storage.from(named).getPublicUrl(path).data.publicUrl;
        if (await opens(split)) { if (alive) setUrl(split); return; }
      }
      // 3. a short-lived signed link, for a bucket that is not public
      for (const bucket of named ? [named] : PHOTO_BUCKETS) {
        const { data } = await supabase.storage.from(bucket).createSignedUrl(path, 3600);
        if (!alive) return;
        if (data?.signedUrl) { setUrl(data.signedUrl); return; }
      }
    })();
    return () => { alive = false; };
  }, [value]);
  return url;
}

/** The counsellor's photo, or their first letter when there is none - and the same letter when the stored path
 *  no longer resolves, so a missing file never leaves a broken picture behind. */
export function CnsAvatar({ path, name, size = 44 }: { path: string | null | undefined; name: string; size?: number }) {
  const url = usePhotoUrl(path);
  const [broken, setBroken] = useState(false);
  useEffect(() => { setBroken(false); }, [url]);
  const style = { width: size, height: size };
  if (url && !broken) {
    return <img className="cns-avatar" src={url} alt="" style={style} onError={() => setBroken(true)} />;
  }
  return <span className="cns-avatar cns-avatar--letter" style={style} aria-hidden="true">{(name || '?').trim().charAt(0)}</span>;
}

/** The tabs at the top of the centre's screens. */
export function CounsellingTabs() {
  const { L } = useL();
  const p = useLocation().pathname;
  const tabs: [string, string, string][] = [
    ['/counselling/applications', 'طلبات الموقع', 'Public requests'],
    ['/counselling/beneficiaries', 'المستفيدون', 'Beneficiaries'],
    ['/counselling/counsellors', 'المشيرين', 'Counsellors'],
    ['/counselling/waiting', 'قائمة الانتظار', 'Waiting list'],
    ['/counselling/money', 'حسابات', 'Accounts'],
    ['/counselling/reports', 'التقارير', 'Reports'],
    ['/counselling/activity', 'سجل الحركة', 'Activity log'],
    ['/counselling/archive', 'الأرشيف', 'Archive'],
  ];
  return (
    <nav className="tabs" aria-label={L('أقسام المركز', 'Counselling sections')}>
      {tabs.map(([to, ar, en]) => (
        <Link key={to} to={to} className={`tabs__item${(to === '/counselling' ? p === to : p.startsWith(to)) ? ' active' : ''}`}>{L(ar, en)}</Link>
      ))}
    </nav>
  );
}

/** Call one of the centre's api doors and return its jsonb answer. */
export async function callCns(name: string, args: Record<string, unknown> = {}) {
  const { data, error } = await supabase.rpc(name, args);
  if (error) return { ok: false, code: 'error', msg: error.message } as Record<string, unknown>;
  return (data ?? { ok: false, code: 'error', msg: 'No answer.' }) as Record<string, unknown>;
}

/** The answer as a notice: a success message, or the refusal in Arabic. */
export function answerNotice(r: Record<string, unknown>, ar: boolean): { kind: 'error' | 'success'; text: string } {
  if (r.ok) return { kind: 'success', text: String(r.msg ?? (ar ? 'تم' : 'Done')) };
  return { kind: 'error', text: cnsErrorText(String(r.code ?? ''), String(r.msg ?? ''), ar) };
}

/** Arabic counts read badly with a bare number: 1 جلسة, 2 جلستان, 3 جلسات, 14 جلسة. */
function arCount(n: number, one: string, two: string, few: string, many: string): string {
  if (n === 1) return one;
  if (n === 2) return two;
  if (n >= 3 && n <= 10) return `${n} ${few}`;
  return `${n} ${many}`;
}

/**
 * A permanent delete is refused when the record has history. The database sends the counts, so the
 * screen says exactly what is attached and what it is worth instead of a generic "cannot delete".
 */
/** The list of what hangs off a record, as one sentence piece: "14 جلسة (12 حضرت)، ودفعات 3,600 ج.م". */
export function dependentsList(r: Record<string, unknown>, ar: boolean,
                               money: (v: number | string | null | undefined) => string): string {
  const d = (r.dependents ?? {}) as Record<string, unknown>;
  const n = (k: string) => Number(d[k] ?? 0) || 0;
  const parts: string[] = [];
  const sessions = n('sessions');
  const attended = n('attended');
  if (sessions > 0) {
    parts.push(ar
      ? `${arCount(sessions, 'جلسة واحدة', 'جلستان', 'جلسات', 'جلسة')}${attended > 0 ? ` (${attended} حضرت)` : ''}`
      : `${sessions} session${sessions === 1 ? '' : 's'}${attended > 0 ? ` (${attended} attended)` : ''}`);
  }
  // payments is an amount, payments_count is how many. Show both, so a count is never read as money.
  if (n('payments') > 0) {
    const c = n('payments_count');
    parts.push(ar
      ? `${c > 0 ? arCount(c, 'دفعة واحدة', 'دفعتان', 'دفعات', 'دفعة') + ' ' : 'دفعات '}بـ${money(n('payments'))}`
      : `${c > 0 ? `${c} payment${c === 1 ? '' : 's'} ` : ''}${money(n('payments'))} in payments`);
  }
  if (n('ledger_entries') > 0) {
    parts.push(ar
      ? `${arCount(n('ledger_entries'), 'قيد واحد في دفتر الحسابات', 'قيدان في الدفتر', 'قيود في دفتر الحسابات', 'قيد في دفتر الحسابات')} بـ${money(n('ledger_amount'))} (بتتشال مش بتتفرغ)`
      : `${n('ledger_entries')} ledger row${n('ledger_entries') === 1 ? '' : 's'} worth ${money(n('ledger_amount'))} (erased, not voided)`);
  }
  if (n('attachments') > 0) {
    parts.push(ar ? arCount(n('attachments'), 'مرفق واحد', 'مرفقان', 'مرفقات', 'مرفق')
                  : `${n('attachments')} attachment${n('attachments') === 1 ? '' : 's'}`);
  }
  if (n('donation_allocations') > 0) {
    parts.push(ar ? arCount(n('donation_allocations'), 'تخصيص تبرع واحد', 'تخصيصا تبرع', 'تخصيصات تبرع', 'تخصيص تبرع')
                  : `${n('donation_allocations')} donation allocation${n('donation_allocations') === 1 ? '' : 's'}`);
  }
  if (n('discount_requests') > 0) {
    parts.push(ar ? arCount(n('discount_requests'), 'طلب خصم واحد', 'طلبا خصم', 'طلبات خصم', 'طلب خصم')
                  : `${n('discount_requests')} discount request${n('discount_requests') === 1 ? '' : 's'}`);
  }
  if (n('settlements') > 0) {
    parts.push(ar
      ? `${arCount(n('settlements'), 'تسوية واحدة', 'تسويتان', 'تسويات', 'تسوية')}${n('settled') > 0 ? ` بـ${money(n('settled'))}` : ''}`
      : `${n('settlements')} settlement${n('settlements') === 1 ? '' : 's'}${n('settled') > 0 ? ` (${money(n('settled'))})` : ''}`);
  }
  if (n('violations') > 0) {
    parts.push(ar ? arCount(n('violations'), 'مخالفة واحدة', 'مخالفتان', 'مخالفات', 'مخالفة')
                  : `${n('violations')} violation${n('violations') === 1 ? '' : 's'}`);
  }
  if (n('waiting') > 0) {
    parts.push(ar ? arCount(n('waiting'), 'صف واحد في قائمة الانتظار', 'صفّان في قائمة الانتظار', 'صفوف في قائمة الانتظار', 'صف في قائمة الانتظار')
                  : `${n('waiting')} on the waiting list`);
  }
  if (n('messages') > 0) {
    parts.push(ar ? arCount(n('messages'), 'رسالة متسجلة', 'رسالتان متسجلتان', 'رسائل متسجلة', 'رسالة متسجلة')
                  : `${n('messages')} logged message${n('messages') === 1 ? '' : 's'}`);
  }
  if (n('unmerged_records') > 0) {
    parts.push(ar ? `${n('unmerged_records')} سجل مدموج فيه (هيتفك)` : `${n('unmerged_records')} merged record(s) (unmerged)`);
  }
  if (n('merged_into_me') > 0) {
    parts.push(ar ? `${n('merged_into_me')} سجل مدموج فيه` : `${n('merged_into_me')} record(s) merged into it`);
  }
  return parts.join(ar ? '، و' : ', ');
}

export function historyRefusal(r: Record<string, unknown>, ar: boolean,
                               money: (v: number | string | null | undefined) => string): string {
  const list = dependentsList(r, ar, money);
  return ar
    ? `مش ينفع يتحذف نهائي: عليه ${list}. الحذف هيضيّع الحسابات والتقارير، فاستخدم الأرشفة بدل الحذف.`
    : `It cannot be deleted: it has ${list}. Deleting would break the accounts and the reports, so archive it instead.`;
}

export type CnsSession = {
  booking_id: string; session_date: string; starts_at: string; ends_at: string; duration_minutes: number;
  status: string; session_type: string; beneficiary_id: string; beneficiary_name: string; beneficiary_age: number | null;
  therapist_id: string; therapist_name: string; room_name: string;
  amount_due: number | null; paid: number; funded: number; remaining: number | null;
  counselor_share_percent: number | null; counselor_share_amount: number | null; center_share_amount: number | null;
  beneficiary_phone: string | null; cancel_reason: string | null; is_late_cancel: boolean | null;
  cancelled_by: string | null; cancelled_at: string | null; hold_expires_at: string | null;
  source: string | null; created_at: string;
};

export type CnsBeneficiary = {
  beneficiary_id: string; person_id: number | null; person_code: string | null; full_name: string;
  age: number | null; is_married: boolean | null; guardian_name: string | null; is_active: boolean;
  archived_at: string | null; notes: string | null; created_at: string; phone: string | null; phones_count: number;
  sessions_total: number; sessions_attended: number; last_attended_at: string | null; upcoming_count: number;
  outstanding: number; is_banned: boolean; courses_count: number;
};

export type CnsTherapist = {
  therapist_id: string; person_id: number | null; full_name: string; phone: string | null; specialty: string;
  accepts_individual: boolean; accepts_couple: boolean; min_age: number | null; max_age: number | null;
  married_only: boolean; is_active: boolean; archived_at: string | null; share_percent: number | null;
  price_individual: number | null; price_couple: number | null; slots_count: number;
  sessions_attended: number; upcoming_count: number;
  description: string | null; photo_path: string | null;
};

export type CnsMoney = {
  ledger_id: number; entry_date: string; cash_flow_type_id: number; amount: number; payment_method: string;
  receipt_number: string; counterparty_name: string | null; notes: string | null; is_voided: boolean;
  counselling_booking_id: string | null; category_name: string; source_table: string | null;
};

export const STATUS: Record<string, { ar: string; en: string; tone: string }> = {
  held: { ar: 'محجوز مؤقتاً', en: 'Held', tone: 'amber' },
  confirmed: { ar: 'مؤكد', en: 'Confirmed', tone: 'blue' },
  attended: { ar: 'حضر', en: 'Attended', tone: 'green' },
  no_show: { ar: 'لم يحضر', en: 'No-show', tone: 'red' },
  cancelled: { ar: 'ملغي', en: 'Cancelled', tone: 'grey' },
  cancelled_by_therapist: { ar: 'ملغي من المشير', en: 'Cancelled by counsellor', tone: 'grey' },
  expired: { ar: 'انتهى الحجز', en: 'Expired', tone: 'grey' },
};

export const SESSION_TYPE: Record<string, { ar: string; en: string }> = {
  individual: { ar: 'فردي', en: 'Individual' },
  couple: { ar: 'زوجي', en: 'Couple' },
};

/* ------------------------------- periods, paging, files ------------------------------- */

/** A date range for a report or a list, with the shortcuts people actually use. */
export function usePeriod(days = 30) {
  const { L } = useL();
  const iso = (d: Date) => new Intl.DateTimeFormat('en-CA', { timeZone: 'Africa/Cairo', year: 'numeric', month: '2-digit', day: '2-digit' }).format(d);
  const shift = (n: number) => { const d = new Date(); d.setDate(d.getDate() + n); return iso(d); };
  const [from, setFrom] = useState(shift(-days));
  const [to, setTo] = useState(shift(0));
  const presets: [string, () => void][] = [
    [L('الشهر ده', 'This month'), () => { const d = new Date(); setFrom(iso(new Date(d.getFullYear(), d.getMonth(), 1))); setTo(shift(0)); }],
    [L('آخر ٣٠ يوم', 'Last 30 days'), () => { setFrom(shift(-30)); setTo(shift(0)); }],
    [L('آخر ٩٠ يوم', 'Last 90 days'), () => { setFrom(shift(-90)); setTo(shift(0)); }],
    [L('السنة', 'This year'), () => { setFrom(`${new Date().getFullYear()}-01-01`); setTo(shift(0)); }],
  ];
  return { from, to, setFrom, setTo, presets };
}

/** The period bar: two dates and the shortcuts. */
export function PeriodBar({ period }: { period: ReturnType<typeof usePeriod> }) {
  const { L } = useL();
  return (
    <div className="row" style={{ gap: 8, flexWrap: 'wrap', alignItems: 'flex-end' }}>
      <label className="field" style={{ maxWidth: 170 }}>
        <span className="field__label">{L('من', 'From')}</span>
        <input className="field__input" type="date" value={period.from} onChange={(e) => period.setFrom(e.target.value)} />
      </label>
      <label className="field" style={{ maxWidth: 170 }}>
        <span className="field__label">{L('إلى', 'To')}</span>
        <input className="field__input" type="date" value={period.to} onChange={(e) => period.setTo(e.target.value)} />
      </label>
      {period.presets.map(([label, run]) => (
        <button key={label} className="btn btn--ghost btn--small" onClick={run}>{label}</button>
      ))}
    </div>
  );
}

/** Simple paging for long lists (the screens never load thousands of rows at once). */
export function Pager({ page, pages, onPage, total }: { page: number; pages: number; onPage: (p: number) => void; total: number }) {
  const { L, f } = useL();
  if (pages <= 1) return <div className="muted small" style={{ padding: '8px 4px' }}>{L(`${f.number(total)} صف`, `${f.number(total)} rows`)}</div>;
  return (
    <div className="row" style={{ justifyContent: 'space-between', padding: '8px 4px' }}>
      <span className="muted small">{L(`صفحة ${f.number(page)} من ${f.number(pages)} — ${f.number(total)} صف`, `Page ${page} of ${pages} — ${total} rows`)}</span>
      <span className="row">
        <button className="btn btn--ghost btn--small" disabled={page <= 1} onClick={() => onPage(page - 1)}>{L('السابق', 'Previous')}</button>
        <button className="btn btn--ghost btn--small" disabled={page >= pages} onClick={() => onPage(page + 1)}>{L('التالي', 'Next')}</button>
      </span>
    </div>
  );
}

/** Turn rows into a CSV file (UTF-8 with a BOM, so Excel opens the Arabic correctly). */
export function downloadCsv(name: string, headers: string[], rows: (string | number | null | undefined)[][]) {
  const esc = (v: string | number | null | undefined) => {
    const s = v == null ? '' : String(v);
    return /[",\n]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s;
  };
  const text = [headers, ...rows].map((r) => r.map(esc).join(',')).join('\r\n');
  const blob = new Blob(['\ufeff' + text], { type: 'text/csv;charset=utf-8' });
  const a = document.createElement('a');
  a.href = URL.createObjectURL(blob);
  a.download = name;
  a.click();
  URL.revokeObjectURL(a.href);
}

/** Print just one block of the page. */
export function printBlock(title: string) {
  const before = document.title;
  document.title = title;
  window.print();
  document.title = before;
}

/** Upload a transfer screenshot or a receipt into the centre's private "proofs" bucket. */
export async function uploadProof(file: File): Promise<{ path?: string; error?: string }> {
  const ext = (file.name.split('.').pop() ?? 'jpg').toLowerCase().replace(/[^a-z0-9]/g, '') || 'jpg';
  const path = `counselling/${new Date().toISOString().slice(0, 10)}/${crypto.randomUUID()}.${ext}`;
  const { error } = await supabase.storage.from('proofs').upload(path, file, { contentType: file.type || 'image/jpeg', upsert: false });
  return error ? { error: error.message } : { path };
}

/** Re-run the loader every `ms` while the tab is open (the sessions screen stays fresh). */
export function useAutoRefresh(reload: () => void, ms = 60000) {
  const ref = useRef(reload);
  ref.current = reload;
  useEffect(() => {
    const t = setInterval(() => ref.current(), ms);
    return () => clearInterval(t);
  }, [ms]);
}

/* ------------------------------------ the dialogs ------------------------------------ */

export type Msg = { kind: 'error' | 'success'; text: string } | null;

/** Record money against an attended session: the method, and the screenshot when it is a transfer. */
export function PaymentDialog({ bookingId, due, remaining, onClose, onDone }:
  { bookingId: string; due: number; remaining: number; onClose: () => void; onDone: (m: Msg) => void }) {
  useDrawerPrint();
  const { L } = useL();
  const [amount, setAmount] = useState(String(remaining > 0 ? remaining : due));
  const [method, setMethod] = useState<'cash' | 'transfer'>('cash');
  const [note, setNote] = useState('');
  const [proof, setProof] = useState('');
  const [busy, setBusy] = useState(false);
  const [msg, setMsg] = useState<Msg>(null);
  const { ar } = useL();

  const save = async () => {
    if (method === 'transfer' && !proof) { setMsg({ kind: 'error', text: cnsErrorText('proof_required', null, ar) }); return; }
    setBusy(true);
    const r = await callCns('cns_payment_add2', {
      p_booking_id: bookingId, p_amount: Number(amount), p_method: method,
      p_proof_path: proof || null, p_note: note || null,
    });
    setBusy(false);
    const n = answerNotice(r, ar);
    setMsg(n);
    if (r.ok) { onDone(n); onClose(); }
  };

  return (
    <div className="drawer" role="dialog" aria-modal="true">
      <div className="drawer__scrim" onClick={onClose} />
      <section className="drawer__panel">
        <header className="drawer__head">
          <div><h2 className="drawer__title">{L('تسجيل دفعة', 'Record a payment')}</h2>
            <div className="muted small">{L('المطلوب على الجلسة', 'Due on the session')}: {due}</div></div>
          <button className="drawer__close" onClick={onClose} aria-label={L('إغلاق', 'Close')}>×</button>
        </header>
        <div className="drawer__body">
          {msg && <Notice kind={msg.kind}>{msg.text}</Notice>}
          <label className="field"><span className="field__label">{L('المبلغ', 'Amount')}</span>
            <input className="field__input" inputMode="decimal" value={amount} onChange={(e) => setAmount(e.target.value)} /></label>
          <label className="field"><span className="field__label">{L('طريقة الدفع', 'Method')}</span>
            <select className="field__input field__select" value={method} onChange={(e) => setMethod(e.target.value as 'cash' | 'transfer')}>
              <option value="cash">{L('كاش', 'Cash')}</option>
              <option value="transfer">{L('تحويل', 'Transfer')}</option>
            </select></label>
          {method === 'transfer' && (
            <label className="field"><span className="field__label">{L('صورة إثبات التحويل', 'Transfer screenshot')}</span>
              <input className="field__input" type="file" accept="image/*,.pdf"
                     onChange={async (e) => {
                       const f = e.target.files?.[0]; if (!f) return;
                       const up = await uploadProof(f);
                       if (up.error) setMsg({ kind: 'error', text: up.error }); else setProof(up.path!);
                     }} />
              {proof && <span className="field__hint">{L('تم رفع الإثبات', 'Proof uploaded')}: {proof}</span>}
            </label>
          )}
          <label className="field"><span className="field__label">{L('ملاحظة', 'Note')}</span>
            <input className="field__input" value={note} onChange={(e) => setNote(e.target.value)} /></label>
          <div className="row" style={{ justifyContent: 'flex-end' }}>
            <button className="btn btn--primary" disabled={busy || !Number(amount)} onClick={save}>{L('سجّل', 'Save')}</button>
          </div>
        </div>
      </section>
    </div>
  );
}

/** Cancel a booking: the centre's two doors, with what each one does to the beneficiary. */
export function CancelDialog({ session, onClose, onDone }:
  { session: CnsSession; onClose: () => void; onDone: (m: Msg) => void }) {
  useDrawerPrint();
  const { L, ar, f } = useL();
  const [by, setBy] = useState<'admin' | 'beneficiary'>('admin');
  const [reason, setReason] = useState('');
  const [busy, setBusy] = useState(false);
  const [msg, setMsg] = useState<Msg>(null);
  const late = new Date(session.starts_at).getTime() - Date.now() < 24 * 3600 * 1000;
  const banDate = new Date(Date.now() + 7 * 24 * 3600 * 1000).toISOString();

  const save = async () => {
    setBusy(true);
    const r = await callCns('cns_booking_cancel', { p_booking_id: session.booking_id, p_by: by, p_reason: reason || null });
    setBusy(false);
    const n = r.ok
      ? (r.banned_until
        ? { kind: 'success' as const, text: L(`اتلغت. اتسجلت مخالفة وإيقاف لحد ${f.dateTime(String(r.banned_until))}.`, `Cancelled. A violation was recorded; banned until ${f.dateTime(String(r.banned_until))}.`) }
        : answerNotice(r, ar))
      : answerNotice(r, ar);
    setMsg(n);
    if (r.ok) { onDone(n); onClose(); }
  };

  return (
    <div className="drawer" role="dialog" aria-modal="true">
      <div className="drawer__scrim" onClick={onClose} />
      <section className="drawer__panel">
        <header className="drawer__head">
          <div><h2 className="drawer__title">{L('إلغاء الجلسة', 'Cancel the session')}</h2>
            <div className="muted small">{session.beneficiary_name} — {f.dateTime(session.starts_at)}</div></div>
          <button className="drawer__close" onClick={onClose} aria-label={L('إغلاق', 'Close')}>×</button>
        </header>
        <div className="drawer__body">
          {msg && <Notice kind={msg.kind}>{msg.text}</Notice>}
          <label className="field"><span className="field__label">{L('مين اللي بيلغي', 'Who is cancelling')}</span>
            <select className="field__input field__select" value={by} onChange={(e) => setBy(e.target.value as 'admin' | 'beneficiary')}>
              <option value="admin">{L('المركز (بدون مخالفة)', 'The centre (no violation)')}</option>
              <option value="beneficiary">{L('المستفيد', 'The beneficiary')}</option>
            </select></label>
          {by === 'beneficiary' && (
            <Notice kind={late && session.status === 'confirmed' ? 'error' : 'info'}>
              {session.status !== 'confirmed'
                ? L('الجلسة لسه محجوزة مؤقتاً ومش مؤكدة، فالإلغاء مش بيسجل مخالفة.', 'The booking is still held, not confirmed, so cancelling records no violation.')
                : late
                  ? L(`الميعاد فاضل عليه أقل من ٢٤ ساعة، فهيتسجل مخالفة وإيقاف أسبوع (لحد ${f.date(banDate)}).`,
                      `The session is less than 24 hours away, so a violation is recorded and the beneficiary is banned for a week (until ${f.date(banDate)}).`)
                  : L('الميعاد فاضل عليه أكتر من ٢٤ ساعة، فمفيش مخالفة.', 'More than 24 hours away, so no violation.')}
            </Notice>
          )}
          <label className="field"><span className="field__label">{L('السبب', 'Reason')}</span>
            <input className="field__input" value={reason} onChange={(e) => setReason(e.target.value)} /></label>
          <div className="row" style={{ justifyContent: 'flex-end' }}>
            <button className="btn btn--danger" disabled={busy} onClick={save}>{L('ألغِ الجلسة', 'Cancel it')}</button>
          </div>
        </div>
      </section>
    </div>
  );
}

/** A small drawer wrapper used by the detail screens. */
export function useReloader(reload: () => void) {
  return useCallback(() => { void reload(); }, [reload]);
}

/** The offset of the centre's clock (Africa/Cairo) at that instant, in minutes. */
function cairoOffsetMinutes(at: Date): number {
  const s = new Intl.DateTimeFormat('en-US', { timeZone: 'Africa/Cairo', timeZoneName: 'longOffset' }).format(at);
  const m = /GMT([+-])(\d{2}):(\d{2})/.exec(s);
  if (!m) return 120;
  return (m[1] === '-' ? -1 : 1) * (Number(m[2]) * 60 + Number(m[3]));
}

/** A wall-clock time in Cairo ("2027-01-02", "10:00") as the instant the database stores.
 *  Egypt moves its clock twice a year, so the offset is read for that date, never fixed at +02:00. */
export function cairoISO(date: string, time: string): string {
  const asUtc = new Date(`${date}T${(time || '00:00').slice(0, 5)}:00Z`);
  const off = cairoOffsetMinutes(asUtc);
  return new Date(asUtc.getTime() - off * 60000).toISOString();
}

/** The Cairo wall clock of an instant, as "yyyy-mm-dd" and "hh:mm" for the date/time boxes. */
export function cairoParts(iso: string): { date: string; time: string } {
  const d = new Date(iso);
  const parts = new Intl.DateTimeFormat('en-CA', { timeZone: 'Africa/Cairo', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', hour12: false }).formatToParts(d);
  const g = (t: string) => parts.find((p) => p.type === t)?.value ?? '';
  return { date: `${g('year')}-${g('month')}-${g('day')}`, time: `${g('hour')}:${g('minute')}` };
}

/**
 * The counselling dashboard as a file: a real multi-sheet .xlsx, and one self-contained .html.
 * Both take the figures already on the screen, so the file always matches the period the user picked.
 * The HTML has no link to anything: the chart is drawn as inline SVG and the styles are inline, so it
 * opens from a file:// path with no internet and prints cleanly.
 */
import { buildXlsxBlob, type Sheet } from './xlsx';

export type ExportReport = {
  sessions_attended: number; sessions_no_show: number; sessions_cancelled: number; sessions_value: number;
  collected_cash: number; collected_transfer: number; unpaid_total: number; unpaid_sessions: number;
  expenses_total: number; donations_received: number; donations_allocated: number; donations_remaining_now: number;
  accounts: { name: string; balance: number }[];
  therapists?: Record<string, unknown>[];
  expenses_by_category?: Record<string, unknown>[];
};
export type ExportTrend = { month: string; revenue: number; expenses: number; donations: number; attended: number; no_show: number; cancelled: number };
export type ExportShare = {
  accrued_share: number; accrued_center: number; expected_share: number; expected_center: number;
  payout_expenses: number; missing_attended: number; counselors?: Record<string, unknown>[];
};
export type ExportPack = {
  report: ExportReport; trends: ExportTrend[]; share: ExportShare | null;
  from: string; to: string; ar: boolean; org?: string;
};

const money = (v: number | string | null | undefined, ar: boolean) => {
  const n = Number(v ?? 0);
  const s = new Intl.NumberFormat('en-US', { maximumFractionDigits: 2 }).format(Number.isFinite(n) ? n : 0);
  return ar ? `${s} ج.م` : `${s} EGP`;
};

/** Every label the two files use. */
function labels(ar: boolean) {
  const t = (a: string, e: string) => (ar ? a : e);
  return {
    title: t('تقرير مركز الاستشارات', 'Counselling report'),
    period: t('المدة', 'Period'),
    generated: t('اتعمل في', 'Generated'),
    kpi: t('الأرقام', 'The figures'),
    attended: t('جلسات حضرت', 'Sessions attended'),
    noShow: t('لم يحضر', 'No-shows'),
    cancelled: t('ملغية', 'Cancelled'),
    value: t('قيمة الجلسات', 'Sessions value'),
    cash: t('محصل كاش', 'Collected cash'),
    transfer: t('محصل تحويل', 'Collected transfer'),
    unpaid: t('متأخرات على المستفيدين', 'Unpaid by beneficiaries'),
    expenses: t('مصروفات', 'Expenses'),
    donations: t('تبرعات', 'Donations'),
    donationsAllocated: t('تبرعات مخصصة', 'Donations allocated'),
    donationsLeft: t('تبرعات متبقية', 'Donations left'),
    unpaidSessions: t('جلسات عليها متأخرات', 'Sessions with money owed'),
    trend: t('الاتجاه الشهري', 'Monthly trend'),
    month: t('الشهر', 'Month'),
    revenue: t('إيراد', 'Revenue'),
    accounts: t('الحسابات', 'Accounts'),
    account: t('الحساب', 'Account'),
    balance: t('الرصيد', 'Balance'),
    expensesByItem: t('المصروفات حسب البند', 'Expenses by category'),
    item: t('البند', 'Category'),
    total: t('الإجمالي', 'Total'),
    shares: t('نصيب المشيرين', 'Counsellor shares'),
    counsellor: t('المشير', 'Counsellor'),
    percent: t('النسبة', 'Share %'),
    shareOf: t('نصيب المشير', 'Counsellor share'),
    centreShare: t('نصيب المركز', 'Centre share'),
    paid: t('اتسدد', 'Paid'),
    owed: t('المتبقي', 'Owed'),
    accruedShare: t('مستحق للمشيرين', 'Accrued to counsellors'),
    accruedCentre: t('نصيب المركز', 'Centre share'),
    paidOut: t('اتسدد للمشيرين', 'Paid out'),
    missing: t('ناقص تسجيل حضور', 'Attended without share'),
    footer: t('الأرقام من خزينة المركز الموحّدة، بنفس قواعد المركز.', 'Figures from the merged centre cash book, under the centre rules.'),
    empty: t('مفيش بيانات في المدة دي.', 'No data in this period.'),
  };
}

const num = (v: unknown) => (typeof v === 'number' ? v : Number(v ?? 0) || 0);
const key = (row: Record<string, unknown>, names: string[]) => names.find((n) => n in row) ?? Object.keys(row)[0] ?? '';

/** The workbook: summary, trend, accounts, expenses, shares. Numbers stay numbers. */
export function buildReportSheets(pack: ExportPack): Sheet[] {
  const L = labels(pack.ar);
  const r = pack.report;
  const summary: Sheet = {
    name: pack.ar ? 'ملخص' : 'Summary',
    header: [L.item, L.total],
    data: [
      [L.period, `${pack.from} → ${pack.to}`],
      [L.generated, new Date().toISOString().slice(0, 16).replace('T', ' ')],
      [L.attended, r.sessions_attended],
      [L.noShow, r.sessions_no_show],
      [L.cancelled, r.sessions_cancelled],
      [L.value, num(r.sessions_value)],
      [L.cash, num(r.collected_cash)],
      [L.transfer, num(r.collected_transfer)],
      [L.unpaid, num(r.unpaid_total)],
      [L.unpaidSessions, r.unpaid_sessions],
      [L.expenses, num(r.expenses_total)],
      [L.donations, num(r.donations_received)],
      [L.donationsAllocated, num(r.donations_allocated)],
      [L.donationsLeft, num(r.donations_remaining_now)],
      ...(pack.share ? [[L.accruedShare, num(pack.share.accrued_share)] as (string | number)[], [L.accruedCentre, num(pack.share.accrued_center)] as (string | number)[], [L.paidOut, num(pack.share.payout_expenses)] as (string | number)[]] : []),
    ],
  };
  const trend: Sheet = {
    name: L.trend,
    header: [L.month, L.revenue, L.expenses, L.donations, L.attended, L.noShow, L.cancelled],
    data: pack.trends.map((t) => [{ date: `${t.month.slice(0, 7)}-01` }, num(t.revenue), num(t.expenses), num(t.donations), num(t.attended), num(t.no_show), num(t.cancelled)]),
  };
  const accounts: Sheet = {
    name: L.accounts,
    header: [L.account, L.balance],
    data: r.accounts.map((a) => [a.name, num(a.balance)]),
  };
  const expenses: Sheet = {
    name: L.expensesByItem,
    header: [L.item, L.total],
    data: (r.expenses_by_category ?? []).map((x) => [String(x[key(x, ['category', 'name', 'item']) ?? ''] ?? ''), num(x[key(x, ['total', 'amount', 'sum'])])]),
  };
  const shares: Sheet = {
    name: L.shares,
    header: [L.counsellor, L.attended, L.percent, L.shareOf, L.paid, L.owed],
    data: (pack.share?.counselors ?? []).map((c) => [
      String(c[key(c, ['full_name', 'name', 'counsellor_name'])] ?? ''),
      num(c[key(c, ['attended', 'count'])]),
      num(c[key(c, ['share_percent', 'percent'])]),
      num(c[key(c, ['share', 'counselor_share', 'accrued'])]),
      num(c[key(c, ['paid'])]),
      num(c[key(c, ['owed', 'balance'])]),
    ]),
  };
  return [summary, trend, accounts, expenses, shares].filter((s) => s.data.length > 0 || s.name === summary.name);
}

export function buildReportXlsx(pack: ExportPack): Blob {
  return buildXlsxBlob(buildReportSheets(pack), pack.ar);
}

const esc = (s: unknown) => String(s ?? '').replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');

/** One self-contained page: inline styles, inline SVG chart, no requests of any kind. */
export function buildReportHtml(pack: ExportPack): string {
  const L = labels(pack.ar);
  const r = pack.report;
  const m = (v: unknown) => esc(money(v as number, pack.ar));
  const kpis: [string, string][] = [
    [L.attended, String(r.sessions_attended)], [L.noShow, String(r.sessions_no_show)],
    [L.cancelled, String(r.sessions_cancelled)], [L.value, m(r.sessions_value)],
    [L.cash, m(r.collected_cash)], [L.transfer, m(r.collected_transfer)],
    [L.unpaid, m(r.unpaid_total)], [L.expenses, m(r.expenses_total)],
    [L.donations, m(r.donations_received)], [L.donationsLeft, m(r.donations_remaining_now)],
  ];
  const trends = pack.trends ?? [];
  const max = Math.max(1, ...trends.flatMap((t) => [num(t.revenue), num(t.expenses)]));
  const W = 720, H = 220, pad = 34;
  const slot = trends.length ? (W - pad * 2) / trends.length : 0;
  const bars = trends.map((t, i) => {
    const x = pad + i * slot + slot * 0.15;
    const bh = ((num(t.revenue) / max) * (H - pad * 2));
    const eh = ((num(t.expenses) / max) * (H - pad * 2));
    const dh = ((num(t.donations) / max) * (H - pad * 2));
    const bw = Math.max(6, slot * 0.16);
    return `<g><rect x="${x.toFixed(1)}" y="${(H - pad - bh).toFixed(1)}" width="${bw.toFixed(1)}" height="${bh.toFixed(1)}" fill="#113B6D"/>`
      + `<rect x="${(x + bw + 3).toFixed(1)}" y="${(H - pad - eh).toFixed(1)}" width="${bw.toFixed(1)}" height="${eh.toFixed(1)}" fill="#96600F"/>`
      + `<rect x="${(x + (bw + 3) * 2).toFixed(1)}" y="${(H - pad - dh).toFixed(1)}" width="${bw.toFixed(1)}" height="${dh.toFixed(1)}" fill="#1E7F4F"/>`
      + `<text x="${(x + bw).toFixed(1)}" y="${H - pad + 16}" font-size="11" text-anchor="middle" fill="#555">${esc(t.month.slice(0, 7))}</text>`
      + `<text x="${(x + bw).toFixed(1)}" y="${(H - pad - Math.max(bh, eh, dh) - 6).toFixed(1)}" font-size="11" text-anchor="middle" fill="#113B6D">${esc(String(t.attended))}</text></g>`;
  }).join('');
  const table = (title: string, head: string[], rows: string[][]) => rows.length === 0 ? '' : `
  <section><h2>${esc(title)}</h2>
  <table><thead><tr>${head.map((h) => `<th>${esc(h)}</th>`).join('')}</tr></thead>
  <tbody>${rows.map((row) => `<tr>${row.map((c) => `<td>${c}</td>`).join('')}</tr>`).join('')}</tbody></table></section>`;

  const shares = (pack.share?.counselors ?? []).map((c) => [
    esc(c[key(c, ['full_name', 'name', 'counsellor_name'])]), esc(c[key(c, ['attended', 'count'])]),
    esc(c[key(c, ['share_percent', 'percent'])]), m(c[key(c, ['share', 'counselor_share', 'accrued'])]),
    m(c[key(c, ['paid'])]), m(c[key(c, ['owed', 'balance'])]),
  ]);

  return `<!doctype html>
<html dir="${pack.ar ? 'rtl' : 'ltr'}" lang="${pack.ar ? 'ar' : 'en'}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${esc(L.title)} — ${esc(pack.from)} → ${esc(pack.to)}</title>
<style>
  :root { --navy:#113B6D; --attention:#96600F; --green:#1E7F4F; --line:#dfe3ea; --muted:#5b6472; }
  * { box-sizing: border-box; }
  body { margin:0; padding:28px; font-family: "Segoe UI", "Tahoma", "Arial", sans-serif; color:#16202e; background:#fff; }
  h1 { font-size:24px; margin:0 0 4px; color:var(--navy); }
  h2 { font-size:17px; margin:22px 0 8px; color:var(--navy); }
  .meta { color:var(--muted); font-size:13px; margin-bottom:16px; }
  .kpis { display:grid; grid-template-columns:repeat(auto-fit,minmax(170px,1fr)); gap:10px; }
  .kpi { border:1px solid var(--line); border-radius:10px; padding:10px 12px; }
  .kpi b { display:block; font-size:19px; color:var(--navy); margin-top:4px; }
  .kpi span { color:var(--muted); font-size:12px; }
  table { width:100%; border-collapse:collapse; font-size:13px; }
  th, td { border-bottom:1px solid var(--line); padding:7px 9px; text-align:start; }
  thead th { background:#f4f6fa; color:var(--navy); font-weight:600; }
  tbody tr:nth-child(even) { background:#fbfcfe; }
  .legend { color:var(--muted); font-size:12px; margin-top:6px; }
  .sw { display:inline-block; width:10px; height:10px; border-radius:2px; vertical-align:middle; margin-inline-end:4px; }
  footer { margin-top:26px; color:var(--muted); font-size:12px; border-top:1px solid var(--line); padding-top:10px; }
  svg { max-width:100%; height:auto; }
  @media print {
    body { padding:0; }
    h2 { break-after:avoid; }
    section { break-inside:avoid; }
    @page { margin:14mm; }
  }
</style>
</head>
<body>
<h1>${esc(L.title)}${pack.org ? ` — ${esc(pack.org)}` : ''}</h1>
<div class="meta">${esc(L.period)}: ${esc(pack.from)} → ${esc(pack.to)} · ${esc(L.generated)}: ${esc(new Date().toISOString().slice(0, 16).replace('T', ' '))}</div>

<section><h2>${esc(L.kpi)}</h2>
<div class="kpis">${kpis.map(([k, v]) => `<div class="kpi"><span>${esc(k)}</span><b>${v}</b></div>`).join('')}</div></section>

${trends.length === 0 ? `<p class="meta">${esc(L.empty)}</p>` : `<section><h2>${esc(L.trend)}</h2>
<svg viewBox="0 0 ${W} ${H}" role="img" aria-label="${esc(L.trend)}">
  <line x1="${pad}" y1="${H - pad}" x2="${W - pad}" y2="${H - pad}" stroke="#c9cfda"/>
  ${bars}
</svg>
<div class="legend"><span class="sw" style="background:#113B6D"></span>${esc(L.revenue)} &nbsp; <span class="sw" style="background:#96600F"></span>${esc(L.expenses)} &nbsp; <span class="sw" style="background:#1E7F4F"></span>${esc(L.donations)}</div></section>`}

${table(L.accounts, [L.account, L.balance], r.accounts.map((a) => [esc(a.name), m(a.balance)]))}
${table(L.expensesByItem, [L.item, L.total], (r.expenses_by_category ?? []).map((x) => [esc(x[key(x, ['category', 'name', 'item'])] ?? ''), m(x[key(x, ['total', 'amount', 'sum'])])]))}
${pack.share ? table(L.shares, [L.counsellor, L.attended, L.percent, L.shareOf, L.paid, L.owed], shares) : ''}

<footer>${esc(L.footer)}</footer>
</body></html>`;
}

/** Save the page as one .html file (no server, no internet). */
export function downloadReportHtml(pack: ExportPack) {
  const blob = new Blob([buildReportHtml(pack)], { type: 'text/html;charset=utf-8' });
  const a = document.createElement('a');
  a.href = URL.createObjectURL(blob);
  a.download = `counselling-report-${pack.from}-${pack.to}.html`;
  document.body.appendChild(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(a.href), 4000);
}

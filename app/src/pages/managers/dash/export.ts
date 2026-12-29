/* Download a dashboard: a self-contained HTML page of what is on screen, or an Excel workbook of its numbers.
   Both read the report as it is drawn, so the file matches the filters the user picked and nothing else. */
import { buildXlsxBlob, type Cell, type Sheet } from '../../../lib/xlsx';

const clean = (s: string) => s.replace(/\s+/g, ' ').trim();
const textOf = (el: Element | null | undefined) => clean(el?.textContent ?? '');
const safeName = (s: string) => clean(s).replace(/[\\/:*?"<>|]+/g, '-').slice(0, 120) || 'dashboard';

/** The grey canvas that holds the dashboard (the page tab strip and the buttons are not part of it). */
function reportRoot(selector = '.bi'): HTMLElement | null {
  const root = document.querySelector<HTMLElement>(selector);
  if (!root) return null;
  return root;
}

function pageTitle(root: HTMLElement): string {
  return textOf(root.querySelector('.bi-head__title')) || textOf(root.querySelector('h1')) || 'dashboard';
}

/** The filters as they stand ("2026", "مارس"), so the file says which slice of the data it holds. */
function filtersOf(root: HTMLElement): string[] {
  return [...root.querySelectorAll('.bi-slicer')].map((s) => {
    const label = textOf(s.querySelector('.bi-slicer__label'));
    const sel = s.querySelector('select');
    const value = sel ? textOf(sel.selectedOptions[0] ?? null) : '';
    return label && value ? `${label}: ${value}` : '';
  }).filter(Boolean);
}

function save(blob: Blob, fileName: string) {
  const a = document.createElement('a');
  a.href = URL.createObjectURL(blob);
  a.download = fileName;
  document.body.appendChild(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(a.href), 4000);
}

const stamp = () => {
  const d = new Date();
  const p = (n: number) => String(n).padStart(2, '0');
  return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())}`;
};

/* ---------- Excel: one sheet for the numbers on top, then a sheet for every table, list and chart ---------- */

function sectionTitle(visual: Element): string {
  const own = textOf(visual.querySelector('.bi-visual__title'));
  if (own) return own;
  const head = visual.closest('.bi')?.querySelector('.bi-head__title');
  return textOf(head) || 'البيانات';
}

/** The rows of a rendered table (its header row + its body).
 *  A table drawn without a header (the combined report's blocks: item + value) gets one. */
function tableRows(table: HTMLTableElement): { header: string[]; data: Cell[][] } {
  const data = [...table.querySelectorAll('tbody tr, tr')]
    .filter((tr) => !tr.closest('thead'))
    .map((tr) => [...tr.querySelectorAll('td')].map((td) => textOf(td)))
    .filter((r) => r.length > 0);
  const header = [...table.querySelectorAll('thead th')].map((th) => textOf(th));
  if (header.length) return { header, data };
  const width = Math.max(2, ...data.map((r) => r.length));
  return { header: width === 2 ? ['البند', 'القيمة'] : ['البند', ...Array.from({ length: width - 1 }, (_, i) => `القيمة ${i + 1}`)], data };
}

const num = (s: string): Cell => {
  const raw = s.replace(/[^\d.,\-−]/g, '').replace(/−/g, '-').replace(/,/g, '');
  const v = Number(raw);
  return raw !== '' && Number.isFinite(v) ? v : s;
};

export function exportDashboardExcel() {
  const root = reportRoot();
  if (!root) return;
  const title = pageTitle(root);
  const sheets: Sheet[] = [];

  // 1. the headline numbers, with the filters they belong to
  const kpis = [...root.querySelectorAll('.bi-kpi')].map((k) => [
    textOf(k.querySelector('.bi-kpi__label')),
    num(textOf(k.querySelector('.bi-kpi__value'))),
    textOf(k.querySelector('.bi-kpi__sub')),
  ] as Cell[]);
  const filters = filtersOf(root).map((f) => {
    const i = f.indexOf(':');
    return [clean(f.slice(0, i)), clean(f.slice(i + 1))] as Cell[];
  });
  sheets.push({
    name: 'الملخص',
    header: ['البند', 'القيمة', 'ملاحظة'],
    data: [...filters.map((r) => [r[0], r[1], ''] as Cell[]), ...kpis],
  });

  // 2. every box on the page: its tables, its lists and the numbers behind its chart
  const seen = new Set<string>();
  const nameFor = (base: string) => {
    let n = safeName(base).slice(0, 28) || 'بيانات';
    let i = 2;
    while (seen.has(n)) n = `${safeName(base).slice(0, 26)} ${i++}`;
    seen.add(n);
    return n;
  };

  const visuals = [...root.querySelectorAll('.bi-visual')];
  for (const v of visuals) {
    const name = nameFor(sectionTitle(v));
    const table = v.querySelector<HTMLTableElement>('table');
    if (table) {
      const { header, data } = tableRows(table);
      if (header.length) sheets.push({ name, header, data });
      continue;
    }
    const bars = v.querySelector<HTMLElement>('.bi-bars');
    if (bars) {
      let rows: Cell[][] = [];
      try {
        const items = JSON.parse(bars.dataset.items ?? '[]') as { label: string; value: number; sub?: string }[];
        rows = items.filter((i) => i.value !== 0).map((i) => [i.label, i.value, i.sub ?? ''] as Cell[]);
      } catch { /* fall back to what is drawn */ }
      if (!rows.length) {
        rows = [...bars.querySelectorAll('.bi-bar')].map((b) => [
          textOf(b.querySelector('.bi-bar__label')),
          num(textOf(b.querySelector('.bi-bar__value'))),
        ] as Cell[]);
      }
      if (rows.length) sheets.push({ name, header: ['البند', 'القيمة', 'ملاحظة'], data: rows });
      continue;
    }
    const chart = v.querySelector<HTMLElement>('.bi-fill[data-labels]');
    if (chart) {
      try {
        const labels = JSON.parse(chart.dataset.labels ?? '[]') as string[];
        const series = JSON.parse(chart.dataset.series ?? '[]') as { name: string; values: number[] }[];
        if (labels.length && series.length) {
          sheets.push({
            name,
            header: ['الفترة', ...series.map((s) => s.name)],
            data: labels.map((lab, i) => [lab, ...series.map((s) => s.values[i] ?? 0)] as Cell[]),
          });
        }
      } catch { /* a chart with no readable numbers is left out */ }
    }
  }

  // 3. a table that sits on the page outside any box (for example the combined report's own tables)
  const loose = [...root.querySelectorAll('table')].filter((t) => !t.closest('.bi-visual'));
  for (const t of loose) {
    const { header, data } = tableRows(t as HTMLTableElement);
    const boxTitle = textOf(t.closest('.card, section')?.querySelector('.card-bar b, .card-bar, h2, h3'));
    if (data.length) sheets.push({ name: nameFor(boxTitle || 'جدول'), header, data });
  }

  const rtl = (document.documentElement.dir || 'rtl') === 'rtl';
  save(buildXlsxBlob(sheets, rtl), `${safeName(title)} ${stamp()}.xlsx`);
}

/* ---------- HTML: the page as it looks, in one file that opens anywhere ---------- */

async function inlineStyles(): Promise<string> {
  const parts: string[] = [];
  for (const sheet of [...document.querySelectorAll<HTMLLinkElement>('link[rel="stylesheet"]')]) {
    const href = sheet.href;
    if (!href) continue;
    try {
      const css = await fetch(href).then((r) => (r.ok ? r.text() : ''));
      // the fonts and pictures in the CSS are relative to the CSS file: make them absolute so the file keeps them
      parts.push(css.replace(/url\((['"]?)(?!data:|https?:|\/\/)([^'")]+)\1\)/g, (_m, q, path) => `url(${q}${new URL(path, href).href}${q})`));
    } catch { /* a stylesheet we cannot read: the file still opens, with the browser's defaults */ }
  }
  for (const style of [...document.querySelectorAll('style')]) parts.push(style.textContent ?? '');
  return parts.join('\n');
}

export async function exportDashboardHtml(selector = '.bi') {
  const root = reportRoot(selector);
  if (!root) return;
  const title = pageTitle(root);
  const css = await inlineStyles();

  const clone = root.cloneNode(true) as HTMLElement;
  clone.querySelectorAll('.bi-tools, .bi-pages, button').forEach((el) => {
    if (!el.closest('.bi-bar--pick')) el.remove();          // no buttons in a static file
  });
  // the filters, the tab strip and the "show the numbers" links have no meaning in a file
  clone.querySelectorAll('.bi-slicers, .cns-slicers, .bi-reset, .tabs, .bi-link, .bi-chart__bar').forEach((el) => el.remove());
  // a box that only held filters or a button is empty now: take it out of the file
  clone.querySelectorAll('.card, .bi-visual').forEach((el) => {
    if (el.querySelector('table, .bi-kpi, .bi-bars, .bi-chart, svg, img')) return;
    const rest = el.cloneNode(true) as HTMLElement;
    rest.querySelectorAll('select, option, input').forEach((n) => n.remove());
    if (!clean(rest.textContent ?? '')) el.remove();
  });
  // the on-screen page fills a fixed canvas: in a file it flows like a printed report
  const print = `
    html,body{margin:0;background:#F3F2F1;}
    body{padding:1.6rem 1.4rem 2rem;font-family:inherit;}
    .bi{position:static!important;inset:auto!important;margin:0!important;padding:0!important;min-height:0!important;
        display:block!important;overflow:visible!important;height:auto!important;}
    .bi-grid{grid-template-rows:auto!important;flex:none!important;height:auto!important;}
    .bi-visual{min-height:200px!important;}
    .bi-chart{min-height:240px!important;}
    .bi-scroll{max-height:none!important;overflow:visible!important;}
    .bi-pages,.bi-tools,.bi-slicers,.bi-reset,.tabs,.bi-link,.bi-head .bi-slicers{display:none!important;}
    .bi-head{display:none!important;}
    @page{size:A4 landscape;margin:10mm;}
    .bi-file-head{display:flex;justify-content:space-between;align-items:baseline;gap:1rem;margin:0 0 1rem;
        border-bottom:2px solid var(--navy-800,#1E5F9E);padding-bottom:.5rem;}
    .bi-file-head h1{font-size:1.4rem;margin:0;color:#252423;}
    .bi-file-head span{font-size:.8rem;color:#605E5C;}
  `;
  const dir = document.documentElement.dir || 'rtl';
  const lang = document.documentElement.lang || 'ar';
  const html = `<!doctype html>
<html dir="${dir}" lang="${lang}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${title} · ${stamp()}</title>
<style>${css}</style>
<style>${print}</style>
</head>
<body>
<div class="bi-file-head"><h1>${title}</h1><span>${filtersOf(root).join(' · ')} · ${stamp()}</span></div>
${clone.outerHTML}
</body>
</html>`;
  save(new Blob([html], { type: 'text/html;charset=utf-8' }), `${safeName(title)} ${stamp()}.html`);
}

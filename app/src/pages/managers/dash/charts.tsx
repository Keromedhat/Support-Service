/* The dashboard building blocks (Power BI style): visual card, KPI card, slicer, column chart, bar list.
   Plain SVG/HTML, no chart library. Colours checked with the dataviz validator (lightness, CVD, contrast on white).
   Every visual measures its own box and draws to fit it, so a page fits the screen without scrolling. */
import { useEffect, useState, type ReactNode } from 'react';
import { supabase } from '../../../lib/supabase';
import { useI18n } from '../../../lib/i18n';

export const C = {
  one: '#1E5F9E',   // single series: the logo's lighter blue (the burgundy was the only red in the app)
  in: '#2F6FB0',    // cash in
  out: '#C2691C',   // cash out
  target: '#2F6FB0', // target pace line (checked against the burgundy actual line)
};

/** Read ALL rows of a view (Supabase gives 1000 rows per request). */
export async function fetchAll<T>(view: string, build?: (q: any) => any): Promise<T[]> {
  const out: T[] = [];
  for (let from = 0; ; from += 1000) {
    let q = supabase.from(view).select('*');
    if (build) q = build(q);
    const r = await q.range(from, from + 999);
    if (r.error) {
      if (/schema cache/i.test(r.error.message)) throw new Error('This part of the database is not installed on Supabase yet. Run "npx.cmd supabase db push --remote", then reload. (' + r.error.message + ')');
      throw new Error(r.error.message);
    }
    out.push(...(r.data as T[]));
    if ((r.data as T[]).length < 1000) return out;
  }
}

/** The size of an element, updated when it changes. */
function useSize<T extends HTMLElement>() {
  const [el, setEl] = useState<T | null>(null);   // a callback ref: works when the element appears later or changes
  const [size, setSize] = useState({ w: 0, h: 0 });
  useEffect(() => {
    if (!el) return;
    const ro = new ResizeObserver(([e]) => setSize({ w: Math.round(e.contentRect.width), h: Math.round(e.contentRect.height) }));
    ro.observe(el);
    return () => ro.disconnect();
  }, [el]);
  return [setEl, size] as const;
}

export function compact(v: number) {
  const a = Math.abs(v);
  if (a >= 1_000_000) return `${+(v / 1_000_000).toFixed(1)}M`;
  if (a >= 10_000) return `${+(v / 1000).toFixed(1)}K`;
  return new Intl.NumberFormat('en-GB').format(Math.round(v));
}

/** Clean axis: about 4 steps of 1, 2 or 5 x 10^n (0 / 10 / 20 / 30). */
function niceScale(max: number, steps = 4) {
  if (max <= 0) return { top: 1, ticks: [0, 1] };
  const raw = max / steps;
  const p = Math.pow(10, Math.floor(Math.log10(raw)));
  const step = [1, 2, 5, 10].map((k) => k * p).find((s) => s >= raw) ?? 10 * p;
  const top = Math.ceil(max / step) * step;
  const ticks: number[] = [];
  for (let v = 0; v <= top + step / 2; v += step) ticks.push(+v.toFixed(6));
  return { top, ticks };
}

/** A column with a 4px rounded top, square on the baseline. */
function roundTop(x: number, yTop: number, w: number, h: number) {
  const r = Math.min(4, w / 2, h);
  return `M${x},${yTop + h} V${yTop + r} Q${x},${yTop} ${x + r},${yTop} H${x + w - r} Q${x + w},${yTop} ${x + w},${yTop + r} V${yTop + h} Z`;
}

/** One "visual" on the canvas. `span` = how many of the 12 columns it takes. */
/** A named block: the charts of one subject, separated from the next subject by a rule. */
export function Group({ title, sub, children }: { title: string; sub?: string; children: ReactNode }) {
  return (
    <section className="bi-group">
      <header className="bi-group__head">
        <h2 className="bi-group__title">{title}</h2>
        {sub && <p className="bi-group__sub">{sub}</p>}
      </header>
      {children}
    </section>
  );
}

export function Visual({ title, sub, children, span = 6 }: { title: string; sub?: string; children: ReactNode; span?: number }) {
  return (
    <section className="bi-visual" style={{ gridColumn: `span ${span}` }}>
      <header className="bi-visual__head">
        <h2 className="bi-visual__title">{title}</h2>
        {sub && <p className="bi-visual__sub">{sub}</p>}
      </header>
      <div className="bi-visual__body">{children}</div>
    </section>
  );
}

/** lead: one of the few figures the page is about (bigger, on white); the rest stay quiet. */
export function Kpi({ label, value, sub, accent, lead, wide }:
  { label: string; value: string; sub?: string; accent?: string; lead?: boolean; wide?: boolean }) {
  return (
    <div className={`bi-kpi${lead ? ' bi-kpi--lead' : ''}${wide ? ' bi-kpi--wide' : ''}`}
         style={accent && lead ? { borderTopColor: accent } : undefined}>
      <div className="bi-kpi__value">{value}</div>
      <div className="bi-kpi__label">{label}{sub && <span className="bi-kpi__sub"> · {sub}</span>}</div>
    </div>
  );
}

/** A slicer = a drop-down filter. '' = all. */
export function Slicer({ label, value, onChange, options, allText }:
  { label: string; value: string; onChange: (v: string) => void; options: [string, string][]; allText?: string }) {
  return (
    <label className={`bi-slicer${value ? ' bi-slicer--on' : ''}`}>
      <span className="bi-slicer__label">{label}</span>
      <select value={value} onChange={(e) => onChange(e.target.value)}>
        {allText != null && <option value="">{allText}</option>}
        {options.map(([v, l]) => <option key={v} value={v}>{l}</option>)}
      </select>
    </label>
  );
}

export type Series = { name: string; color: string; values: number[] };

/** Columns per period (one or two series side by side), drawn at the exact size of its box.
 *  Hover/focus shows every series; "table" switches the box to the numbers. */
export function ColumnChart({ labels, series, format, emptyText }:
  { labels: string[]; series: Series[]; format: (v: number) => string; emptyText: string }) {
  const { t } = useI18n();
  const [hover, setHover] = useState<number | null>(null);
  const [asTable, setAsTable] = useState(false);
  const [ref, size] = useSize<HTMLDivElement>();
  const all = series.flatMap((s) => s.values);
  const single = series.length === 1;

  if (all.every((v) => v === 0)) return <p className="bi-empty">{emptyText}</p>;

  const W = Math.max(200, size.w), H = Math.max(80, size.h);
  const L = 48, R = 6, T = 18, B = 22;
  const { top, ticks } = niceScale(Math.max(0, ...all), H < 160 ? 2 : 4);
  const slot = (W - L - R) / Math.max(1, labels.length);
  const gap = 2;
  const bw = Math.max(3, Math.min(24, (slot * 0.7 - gap * (series.length - 1)) / series.length));
  const groupW = bw * series.length + gap * (series.length - 1);
  const y = (v: number) => T + (H - T - B) * (1 - Math.max(0, v) / top);
  const best = single ? series[0].values.indexOf(Math.max(...series[0].values)) : -1;

  return (
    <div className="bi-fill" data-labels={JSON.stringify(labels)}
         data-series={JSON.stringify(series.map((s) => ({ name: s.name, values: s.values })))}>
      <div className="bi-chart__bar">
        {!single ? (
          <div className="bi-legend">{series.map((s) => <span key={s.name}><i style={{ background: s.color }} />{s.name}</span>)}</div>
        ) : <span />}
        <button type="button" className="bi-link" onClick={() => setAsTable(!asTable)}>{asTable ? t('dashShowChart') : t('dashShowTable')}</button>
      </div>
      {asTable ? (
        <div className="bi-scroll">
          <table className="bi-table">
            <thead><tr><th />{series.map((s) => <th key={s.name} className="num">{s.name}</th>)}</tr></thead>
            <tbody>{labels.map((lab, i) => (
              <tr key={lab}><td>{lab}</td>{series.map((s) => <td key={s.name} className="num">{format(s.values[i] ?? 0)}</td>)}</tr>
            ))}</tbody>
          </table>
        </div>
      ) : (
        <div className="bi-chart" ref={ref}>
          {size.w > 0 && (
            <svg width={W} height={H} viewBox={`0 0 ${W} ${H}`} preserveAspectRatio="xMidYMid meet" role="img" aria-label={series.map((s) => s.name).join(', ')} onMouseLeave={() => setHover(null)}>
              {ticks.map((v) => (
                <g key={v}>
                  <line x1={L} x2={W - R} y1={y(v)} y2={y(v)} stroke="#E6E6E6" strokeWidth={1} />
                  <text x={L - 8} y={y(v) + 4} textAnchor="end" className="bi-axis">{compact(v)}</text>
                </g>
              ))}
              {labels.map((lab, i) => {
                const x0 = L + slot * i + (slot - groupW) / 2;
                return (
                  <g key={lab}>
                    {series.map((s, k) => {
                      const v = Math.max(0, s.values[i] ?? 0);
                      if (v === 0) return null;
                      return <path key={s.name} d={roundTop(x0 + k * (bw + gap), y(v), bw, (H - T - B) * (v / top))} fill={s.color} opacity={hover == null || hover === i ? 1 : 0.4} />;
                    })}
                    <text x={L + slot * i + slot / 2} y={H - 6} textAnchor="middle" className="bi-axis">{lab}</text>
                    {single && i === best && hover == null && series[0].values[i] > 0 && (
                      <text x={x0 + bw / 2} y={y(series[0].values[i]) - 6} textAnchor="middle" className="bi-label">{compact(series[0].values[i])}</text>
                    )}
                    <rect x={L + slot * i} y={T} width={slot} height={H - T - B} fill="transparent" tabIndex={0}
                          onMouseEnter={() => setHover(i)} onFocus={() => setHover(i)} onBlur={() => setHover(null)}
                          aria-label={`${lab}: ${series.map((s) => `${s.name} ${format(s.values[i] ?? 0)}`).join(', ')}`} />
                  </g>
                );
              })}
            </svg>
          )}
          {hover != null && (
            <div className="bi-tip" style={{ insetInlineStart: `${((L + slot * hover + slot / 2) / W) * 100}%` }}>
              <div className="bi-tip__title">{labels[hover]}</div>
              {series.map((s) => (
                <div key={s.name} className="bi-tip__row"><i style={{ background: s.color }} /><strong>{format(s.values[hover] ?? 0)}</strong><span>{s.name}</span></div>
              ))}
            </div>
          )}
        </div>
      )}
    </div>
  );
}

export type BarItem = { key: string; label: string; value: number; sub?: string };

const ROW = 26;   // height of one bar row (px), used to fit as many rows as the box holds

/** Horizontal bars, biggest first, as many as fit in the box (the rest are summed in one line).
 *  Clicking a bar filters the page (like Power BI); clicking it again clears. */
export function BarList({ items, color, format, selected, onPick, emptyText }:
  { items: BarItem[]; color: string; format: (v: number) => string; selected?: string; onPick?: (key: string) => void; emptyText: string }) {
  const { t } = useI18n();
  const [ref, size] = useSize<HTMLDivElement>();
  const list = [...items].filter((i) => i.value !== 0).sort((a, b) => b.value - a.value);
  const fits = Math.max(1, Math.floor(size.h / ROW));
  const max = list.length > fits ? Math.max(1, fits - 1) : fits;   // keep one line for "+ N more"
  const shown = list.slice(0, max);
  const rest = list.slice(max);
  const top = Math.max(1, ...shown.map((i) => Math.abs(i.value)));
  return (
    <div className="bi-bars" ref={ref}
         data-items={JSON.stringify(items.map((i) => ({ label: i.label, value: i.value, sub: i.sub ?? '' })))}>
      {list.length === 0 ? <p className="bi-empty">{emptyText}</p> : size.h > 0 && (
        <>
          {shown.map((i) => {
            const on = selected === i.key;
            const dim = Boolean(selected) && !on;
            const Tag = onPick ? 'button' : 'div';
            return (
              <Tag key={i.key} type={onPick ? 'button' : undefined} className={`bi-bar${on ? ' bi-bar--on' : ''}${dim ? ' bi-bar--dim' : ''}${onPick ? ' bi-bar--pick' : ''}`}
                   onClick={onPick ? () => onPick(i.key) : undefined} title={`${i.label}: ${format(i.value)}${i.sub ? ` · ${i.sub}` : ''}`}>
                <span className="bi-bar__label">{i.label}</span>
                <span className="bi-bar__track"><span style={{ width: `${(Math.abs(i.value) / top) * 100}%`, background: color }} /></span>
                <span className="bi-bar__value">{format(i.value)}</span>
              </Tag>
            );
          })}
          {rest.length > 0 && <p className="bi-more">{t('dashOthersN', { n: rest.length, v: format(rest.reduce((a, i) => a + i.value, 0)) })}</p>}
        </>
      )}
    </div>
  );
}

/** Cumulative actual (solid line) against the target pace (dashed line) through the year, with quarter marks
 *  and a "today" marker. Drawn at the exact size of its box. */
export function PaceChart({ year, actualByDay, target, today, actualName, targetName, format }:
  { year: number; actualByDay: number[]; target: number | null; today: string; actualName: string; targetName: string; format: (v: number) => string }) {
  const [ref, size] = useSize<HTMLDivElement>();
  const [hover, setHover] = useState<number | null>(null);
  const days = actualByDay.length;                               // 365 or 366
  const yNow = Number(today.slice(0, 4));
  const todayIdx = year < yNow ? days - 1 : year > yNow ? -1
    : Math.round((Date.UTC(yNow, Number(today.slice(5, 7)) - 1, Number(today.slice(8, 10))) - Date.UTC(year, 0, 1)) / 86_400_000);
  const cum: number[] = []; actualByDay.reduce((a, v, i) => (cum[i] = a + v), 0);
  const qStart = [0, 1, 2, 3, 4].map((q) => Math.round((Date.UTC(year, q * 3, 1) - Date.UTC(year, 0, 1)) / 86_400_000));
  const paceAt = (i: number) => {                                  // the same quarter rule as targets_common.paceShare
    if (target == null) return 0;
    const q = Math.min(3, qStart.findIndex((s, k) => k < 4 && i + 1 >= s && i + 1 < qStart[k + 1]));
    const share = (q + (i + 1 - qStart[q]) / (qStart[q + 1] - qStart[q])) / 4;
    return target * Math.min(1, share);
  };
  const W = Math.max(200, size.w), H = Math.max(80, size.h);
  const L = 44, R = 10, T = 14, B = 22;
  const maxV = Math.max(target ?? 0, todayIdx >= 0 ? cum[todayIdx] : 0, 1);
  const { top, ticks } = niceScale(maxV, H < 160 ? 2 : 4);
  const x = (i: number) => L + (W - L - R) * (i / (days - 1));
  const y = (v: number) => T + (H - T - B) * (1 - v / top);
  const actualPath = todayIdx < 0 ? '' : cum.slice(0, todayIdx + 1).map((v, i) => `${i ? 'L' : 'M'}${x(i).toFixed(1)},${y(v).toFixed(1)}`).join(' ');
  const pacePath = target == null ? '' : qStart.map((s, k) => `${k ? 'L' : 'M'}${x(Math.min(days - 1, s)).toFixed(1)},${y(target * k / 4).toFixed(1)}`).join(' ');
  const pick = (clientX: number, el: SVGSVGElement) => {
    const r = el.getBoundingClientRect();
    const i = Math.round(((clientX - r.left - L) / (W - L - R)) * (days - 1));
    setHover(Math.max(0, Math.min(days - 1, i)));
  };
  const dateOf = (i: number) => new Date(Date.UTC(year, 0, 1) + i * 86_400_000).toISOString().slice(0, 10);

  return (
    <div className="bi-fill">
      <div className="bi-chart__bar">
        <div className="bi-legend">
          <span><i style={{ background: C.one, height: 3 }} />{actualName}</span>
          {target != null && <span><i className="bi-legend__dash" style={{ borderColor: C.target }} />{targetName}</span>}
        </div>
      </div>
      <div className="bi-chart" ref={ref}>
        {size.w > 0 && (
          <svg width={W} height={H} viewBox={`0 0 ${W} ${H}`} preserveAspectRatio="xMidYMid meet" role="img" aria-label={`${actualName} / ${targetName}`}
               onMouseMove={(e) => pick(e.clientX, e.currentTarget)} onMouseLeave={() => setHover(null)}>
            {ticks.map((v) => (
              <g key={v}>
                <line x1={L} x2={W - R} y1={y(v)} y2={y(v)} stroke="#E6E6E6" strokeWidth={1} />
                <text x={L - 6} y={y(v) + 4} textAnchor="end" className="bi-axis">{compact(v)}</text>
              </g>
            ))}
            {[0, 1, 2, 3].map((q) => (
              <g key={q}>
                {q > 0 && <line x1={x(qStart[q])} x2={x(qStart[q])} y1={T} y2={H - B} stroke="#EDEBE9" strokeWidth={1} />}
                <text x={(x(qStart[q]) + x(Math.min(days - 1, qStart[q + 1]))) / 2} y={H - 6} textAnchor="middle" className="bi-axis">Q{q + 1}{target != null ? ` · ${(q + 1) * 25}%` : ''}</text>
              </g>
            ))}
            {pacePath && <path d={pacePath} fill="none" stroke={C.target} strokeWidth={2} strokeDasharray="6 4" strokeLinejoin="round" />}
            {actualPath && <path d={actualPath} fill="none" stroke={C.one} strokeWidth={2} strokeLinejoin="round" strokeLinecap="round" />}
            {todayIdx >= 0 && todayIdx < days - 1 && (
              <g>
                <line x1={x(todayIdx)} x2={x(todayIdx)} y1={T} y2={H - B} stroke="#252423" strokeWidth={1} />
                <circle cx={x(todayIdx)} cy={y(cum[todayIdx])} r={4.5} fill={C.one} stroke="#fff" strokeWidth={2} />
              </g>
            )}
            {hover != null && <line x1={x(hover)} x2={x(hover)} y1={T} y2={H - B} stroke="#8A8886" strokeWidth={1} />}
          </svg>
        )}
        {hover != null && (
          <div className="bi-tip" style={{ insetInlineStart: `${(x(hover) / W) * 100}%` }}>
            <div className="bi-tip__title">{dateOf(hover)}</div>
            {(todayIdx < 0 || hover <= todayIdx) && <div className="bi-tip__row"><i style={{ background: C.one }} /><strong>{format(cum[hover])}</strong><span>{actualName}</span></div>}
            {target != null && <div className="bi-tip__row"><i style={{ background: C.target }} /><strong>{format(Math.floor(paceAt(hover)))}</strong><span>{targetName}</span></div>}
          </div>
        )}
      </div>
    </div>
  );
}

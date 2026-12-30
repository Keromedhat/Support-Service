import { useMemo, useState } from 'react';
import { Link } from 'react-router-dom';
import { itemName, todayISO, useData, useFormat, useLoad } from '../../../lib/data';
import { useI18n } from '../../../lib/i18n';
import { Notice, Spinner } from '../../../components/ui';
import { C, fetchAll, Kpi, PaceChart, Slicer, Visual } from './charts';
import { MEASURES, paceShare, SERVICE, statusOf, statusText, type TargetEvent, type TargetRow } from '../targets_common';

/** Page 3: targets vs what really happened, and where we should be by today (quarter pace). Service only for now. */
export function DashTargets() {
  const { t, lang } = useI18n();
  const f = useFormat();
  const { list, setting } = useData();
  const today = todayISO(setting('TimeZone', 'Africa/Cairo'));
  const [year, setYear] = useState(today.slice(0, 4));
  const [segment, setSegment] = useState('');
  const [measure, setMeasure] = useState(2);       // the measure shown in the line chart (Reach)
  const segments = list('segment_types', false);

  const { data, loading, error } = useLoad(async () => {
    const [targets, events] = await Promise.all([
      fetchAll<TargetRow>('targets', (q) => q.eq('department_id', SERVICE)),
      fetchAll<TargetEvent>('target_events', (q) => q.eq('department_id', SERVICE)),
    ]);
    return { targets, events };
  }, []);

  const y = Number(year);
  const share = paceShare(y, today);

  const v = useMemo(() => {
    if (!data) return null;
    const segOk = (s: number | null) => !segment || String(s) === segment;
    const events = data.events.filter((e) => e.event_year === y);
    const targets = data.targets.filter((x) => x.target_year === y && x.segment_id != null);
    const actual = (m: number, seg?: number) => events.filter((e) => e.measure_id === m && (seg == null ? segOk(e.segment_id) : e.segment_id === seg)).length;
    const target = (m: number, seg?: number) => {
      const list = targets.filter((x) => x.measure_id === m && (seg == null ? segOk(x.segment_id) : x.segment_id === seg));
      return list.length ? list.reduce((a, x) => a + x.target_value, 0) : null;
    };
    const days = (Date.UTC(y + 1, 0, 1) - Date.UTC(y, 0, 1)) / 86_400_000;
    const byDay = Array(days).fill(0);
    for (const e of events) if (e.measure_id === measure && segOk(e.segment_id)) {
      const i = Math.round((Date.parse(`${e.event_date}T00:00:00Z`) - Date.UTC(y, 0, 1)) / 86_400_000);
      if (i >= 0 && i < days) byDay[i] += 1;
    }
    return { actual, target, byDay, hasTargets: targets.length > 0 };
  }, [data, y, segment, measure]);

  const years = [...new Set([Number(today.slice(0, 4)), Number(today.slice(0, 4)) + 1, ...(data?.targets ?? []).map((x) => x.target_year)])]
    .sort((a, b) => b - a).map((n): [string, string] => [String(n), String(n)]);
  const pct = (a: number, b: number | null) => (b ? `${Math.round((a / b) * 100)}%` : '—');

  const Status = ({ actual, target }: { actual: number; target: number | null }) => {
    const expected = (target ?? 0) * share;
    const s = statusOf(actual, target, expected);
    const st = statusText[s];
    return <span className={`tgt-status tgt-status--${s}`}><span aria-hidden="true">{st.icon}</span> {t(st.key)}{s === 'behind' ? ` (−${f.number(Math.ceil(expected) - actual)})` : ''}</span>;
  };

  return (
    <>
      <header className="bi-head">
        <div>
          <h1 className="bi-head__title">{t('dashPageTargets')}</h1>
          <p className="bi-head__sub">{t('tgtDashHint', { p: Math.round(share * 100) })}</p>
        </div>
        <div className="bi-slicers">
          <Slicer label={t('dashYear')} value={year} onChange={setYear} options={years} />
          <Slicer label={t('department')} value={String(SERVICE)} onChange={() => undefined} options={[[String(SERVICE), t('partService')]]} />
          <Slicer label={t('segment')} value={segment} onChange={setSegment}
                  options={segments.map((s): [string, string] => [String(s.id), itemName(s, lang)])} allText={t('allSegments')} />
          {segment && <button type="button" className="bi-reset" onClick={() => setSegment('')}>{t('dashClearFilters')}</button>}
        </div>
      </header>

      {error && <Notice kind="error">{error}</Notice>}
      {error ? null : !v || loading ? <Spinner /> : !v.hasTargets ? (
        <section className="bi-visual"><div className="bi-visual__body">
          <p className="bi-empty">{t('tgtNoneForYear', { y: year })} <Link to="/managers/targets">{t('tgtSetThem')}</Link></p>
        </div></section>
      ) : (
        <>
          <div className="bi-kpis bi-kpis--4">
            {MEASURES.map((m) => {
              const a = v.actual(m.id), tg = v.target(m.id);
              return (
                <button key={m.id} type="button" className={`bi-kpi-btn${measure === m.id ? ' bi-kpi-btn--on' : ''}`} onClick={() => setMeasure(m.id)}
                        aria-pressed={measure === m.id} title={t('tgtShowInChart')}>
                  <Kpi label={t(m.label)} value={`${f.number(a)} / ${tg == null ? '—' : f.number(tg)}`}
                       sub={tg == null ? t('tgtNoTarget') : t('tgtShouldBe', { n: f.number(Math.ceil(tg * share)), p: pct(a, tg) })} accent={C.one} />
                  <span className="bi-kpi-btn__status"><Status actual={a} target={tg} /></span>
                </button>
              );
            })}
          </div>

          <div className="bi-grid">
            <Visual title={t('tgtPaceTitle', { m: t(MEASURES.find((m) => m.id === measure)!.label), y: year })} sub={t('tgtPaceHint')} span={8}>
              <PaceChart year={y} actualByDay={v.byDay} target={v.target(measure)} today={today} format={(x) => f.number(x)}
                         actualName={t('tgtActual')} targetName={t('tgtTargetPace')} />
            </Visual>

            <Visual title={t('tgtFunnelTitle')} sub={t('tgtFunnelHint')} span={4}>
              <Funnel steps={[2, 3, 4].map((id) => ({ id, label: t(MEASURES.find((m) => m.id === id)!.label), actual: v.actual(id), target: v.target(id) }))} />
            </Visual>

            <Visual title={t('tgtBySegment')} sub={t('dashClickToFilter')} span={12}>
              <div className="bi-scroll">
                <table className="bi-table tgt-dash-table">
                  <thead><tr><th>{t('segment')}</th>{MEASURES.map((m) => <th key={m.id}>{t(m.label)}</th>)}</tr></thead>
                  <tbody>
                    {segments.map((s) => {
                      const on = segment === String(s.id);
                      return (
                        <tr key={s.id} className={`tgt-row${on ? ' tgt-row--on' : ''}${segment && !on ? ' tgt-row--dim' : ''}`}
                            onClick={() => setSegment(on ? '' : String(s.id))} tabIndex={0}
                            onKeyDown={(e) => { if (e.key === 'Enter') setSegment(on ? '' : String(s.id)); }}>
                          <td><strong>{itemName(s, lang)}</strong></td>
                          {MEASURES.map((m) => {
                            const a = v.actual(m.id, s.id), tg = v.target(m.id, s.id);
                            return (
                              <td key={m.id}>
                                <span className="tgt-cellnum" dir="ltr">{f.number(a)} / {tg == null ? '—' : f.number(tg)}</span>
                                {tg != null && <> <span className="muted small">{pct(a, tg)}</span> <Status actual={a} target={tg} /></>}
                              </td>
                            );
                          })}
                        </tr>
                      );
                    })}
                  </tbody>
                </table>
              </div>
            </Visual>
          </div>
        </>
      )}
    </>
  );
}

/** Reach -> Attending -> Graduated: a bar for the actual, a mark for the target, and the rate from the step before. */
function Funnel({ steps }: { steps: { id: number; label: string; actual: number; target: number | null }[] }) {
  const { t } = useI18n();
  const f = useFormat();
  const max = Math.max(1, ...steps.flatMap((s) => [s.actual, s.target ?? 0]));
  return (
    <div className="tgt-funnel">
      {steps.map((s, i) => {
        const prev = steps[i - 1];
        return (
          <div key={s.id} className="tgt-funnel__step">
            {prev && (
              <div className="tgt-funnel__rate">
                <span aria-hidden="true">↓</span> {t('tgtRateOf', { p: prev.actual ? `${Math.round((s.actual / prev.actual) * 100)}%` : '—', of: prev.label })}
                {prev.target && s.target ? <span className="muted"> · {t('tgtPlanned', { p: `${Math.round((s.target / prev.target) * 100)}%` })}</span> : null}
              </div>
            )}
            <div className="tgt-funnel__head"><strong>{s.label}</strong><span dir="ltr">{f.number(s.actual)} / {s.target == null ? '—' : f.number(s.target)}</span></div>
            <div className="tgt-funnel__track">
              <span className="tgt-funnel__bar" style={{ width: `${(s.actual / max) * 100}%`, background: C.one }} />
              {s.target != null && <span className="tgt-funnel__mark" style={{ insetInlineStart: `${(s.target / max) * 100}%`, borderColor: C.target }} title={`${t('tgtTarget')}: ${f.number(s.target)}`} />}
            </div>
          </div>
        );
      })}
    </div>
  );
}

import { useEffect, useState, type FormEvent } from 'react';
import { Link } from 'react-router-dom';
import { supabase, callRule } from '../../lib/supabase';
import { itemName, rows, todayISO, useData, useFormat, useLoad } from '../../lib/data';
import { useI18n } from '../../lib/i18n';
import { Notice, SelectField, Spinner, TextAreaField } from '../../components/ui';
import { MEASURES, SERVICE, type TargetChange, type TargetRow } from './targets_common';

const cellKey = (measure: number, segment: number | null) => `${measure}:${segment ?? 0}`;

/** Managers: write the year targets of the Service, per segment. A changed target needs a reason; every change is kept. */
export function Targets() {
  const { t, lang, codeText } = useI18n();
  const f = useFormat();
  const { list, setting } = useData();
  const thisYear = Number(todayISO(setting('TimeZone', 'Africa/Cairo')).slice(0, 4));
  const [year, setYear] = useState(thisYear);
  const [values, setValues] = useState<Record<string, string>>({});
  const [reason, setReason] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [message, setMessage] = useState('');
  const [history, setHistory] = useState<TargetRow | null>(null);
  const segments = list('segment_types', false);

  const { data, loading, error: loadError, reload } = useLoad(async () => {
    const [tg, lk] = await Promise.all([
      supabase.from('targets').select('*').eq('target_year', year).eq('department_id', SERVICE),
      supabase.from('target_year_locks').select('*').eq('target_year', year).eq('department_id', SERVICE),
    ]);
    return { targets: rows<TargetRow[]>(tg), locked: rows<{ locked_at: string; locked_by: string | null }[]>(lk)[0] ?? null };
  }, [year]);

  const saved = new Map((data?.targets ?? []).map((x) => [cellKey(x.measure_id, x.segment_id), x]));
  // the boxes show the saved numbers until the manager types
  useEffect(() => {
    const v: Record<string, string> = {};
    for (const x of data?.targets ?? []) v[cellKey(x.measure_id, x.segment_id)] = String(x.target_value);
    setValues(v); setReason(''); setError('');
  }, [data]);

  const changed = Object.entries(values).filter(([k, v]) => v.trim() !== '' && String(saved.get(k)?.target_value ?? '') !== v.trim());
  const needsReason = changed.some(([k]) => saved.has(k));
  const locked = Boolean(data?.locked);
  const total = (m: number) => segments.reduce((a, s) => a + (Number(values[cellKey(m, s.id)]) || 0), 0);

  async function save(e: FormEvent) {
    e.preventDefault();
    setMessage(''); setError('');
    if (changed.length === 0) return setError(t('nothingChanged'));
    if (changed.some(([, v]) => !/^\d+$/.test(v.trim()))) return setError(t('tgtWholeNumbers'));
    if (needsReason && !reason.trim()) return setError(t('tgtReasonRequired'));
    setBusy(true);
    for (const [k, v] of changed) {
      const [m, s] = k.split(':').map(Number);
      const r = await callRule('target_set', { p_year: year, p_measure_id: m, p_segment_id: s || null, p_value: Number(v), p_reason: reason.trim() || null });
      if (!r.ok) { setBusy(false); await reload(); return setError(codeText(r.code, r.msg)); }
    }
    setBusy(false); setMessage(t('tgtSaved')); await reload();
  }

  async function lock(on: boolean) {
    setBusy(true); setError(''); setMessage('');
    const r = await callRule('target_year_lock', { p_year: year, p_department_id: SERVICE, p_lock: on });
    setBusy(false);
    if (!r.ok) return setError(codeText(r.code, r.msg));
    setMessage(on ? t('tgtLockedDone') : t('tgtUnlockedDone')); await reload();
  }

  const years = [thisYear + 1, thisYear, thisYear - 1, thisYear - 2];

  return (
    <>
      <header className="page__head page__head--row">
        <div>
          <h1 className="h1">{t('tgtTitle')}</h1>
          <p className="muted">{t('tgtHint')}</p>
        </div>
        <Link className="btn btn--ghost" to="/managers/dashboard/targets">{t('tgtSeeProgress')}</Link>
      </header>

      <div className="filters">
        <SelectField label={t('dashYear')} value={String(year)} onChange={(e) => setYear(Number(e.target.value))}
                     options={years.map((y): [number, string] => [y, String(y)])} />
        <SelectField label={t('department')} value={String(SERVICE)} onChange={() => undefined}
                     options={[[SERVICE, t('partService')]]} hint={t('tgtCounsellingLater')} />
      </div>

      {loadError && <Notice kind="error">{loadError}</Notice>}
      {message && <Notice kind="success">{message}</Notice>}
      {error && <Notice kind="error">{error}</Notice>}
      {locked && <Notice kind="info">{t('tgtLockedInfo', { by: data!.locked!.locked_by ?? '', at: f.dateTime(data!.locked!.locked_at) })}</Notice>}

      {loading && !data ? <Spinner /> : (
        <form className="card card--flush" onSubmit={save} noValidate>
          <div className="table-wrap">
            <table className="table tgt-table">
              <thead>
                <tr>
                  <th>{t('segment')}</th>
                  {MEASURES.map((m) => <th key={m.id} className="num" title={t(m.hint)}>{t(m.label)}<div className="muted small tgt-hint">{t(m.hint)}</div></th>)}
                </tr>
              </thead>
              <tbody>
                {segments.map((s) => (
                  <tr key={s.id}>
                    <td><strong>{itemName(s, lang)}</strong></td>
                    {MEASURES.map((m) => {
                      const k = cellKey(m.id, s.id);
                      const row = saved.get(k);
                      const isChanged = changed.some(([ck]) => ck === k);
                      return (
                        <td key={m.id} className="num">
                          <span className="tgt-cell">
                            <input className={`tgt-input${isChanged ? ' tgt-input--changed' : ''}`} type="number" min="0" step="1" inputMode="numeric" dir="ltr"
                                   value={values[k] ?? ''} disabled={locked || busy} placeholder="—"
                                   aria-label={`${itemName(s, lang)} – ${t(m.label)}`}
                                   onChange={(e) => setValues({ ...values, [k]: e.target.value })} />
                            {row && row.changes_count > 0 && (
                              <button type="button" className="info-dot" title={t('editedSeeLog')} aria-label={t('editedSeeLog')} onClick={() => setHistory(row)}>i</button>
                            )}
                          </span>
                        </td>
                      );
                    })}
                  </tr>
                ))}
              </tbody>
              <tfoot>
                <tr>
                  <th>{t('dashTotal')}</th>
                  {MEASURES.map((m) => <th key={m.id} className="num">{f.number(total(m.id))}</th>)}
                </tr>
              </tfoot>
            </table>
          </div>

          <div className="pad">
            {needsReason && !locked && (
              <TextAreaField label={t('tgtWhyChange') + ' *'} value={reason} onChange={(e) => setReason(e.target.value)} rows={2} />
            )}
            <div className="row spread">
              <div className="row">
                {!locked && <button className="btn btn--primary" disabled={busy || changed.length === 0}>{busy ? t('saving') : t('tgtSave', { n: changed.length })}</button>}
                {!locked && changed.length > 0 && <button type="button" className="btn btn--ghost" onClick={() => reload()}>{t('cancel')}</button>}
              </div>
              {locked
                ? <button type="button" className="btn btn--ghost" disabled={busy} onClick={() => lock(false)}>{t('tgtUnlock')}</button>
                : <button type="button" className="btn btn--ghost" disabled={busy || changed.length > 0 || (data?.targets.length ?? 0) === 0} onClick={() => lock(true)} title={t('tgtLockHint')}>{t('tgtLock')}</button>}
            </div>
          </div>
        </form>
      )}

      {history && <TargetHistory target={history} onClose={() => setHistory(null)} />}
    </>
  );
}

/** The popup with every change of one target. */
function TargetHistory({ target, onClose }: { target: TargetRow; onClose: () => void }) {
  const { t, lang } = useI18n();
  const f = useFormat();
  const { list } = useData();
  const seg = list('segment_types', false).find((s) => s.id === target.segment_id);
  const m = MEASURES.find((x) => x.id === target.measure_id);
  const { data, loading } = useLoad(async () =>
    rows<TargetChange[]>(await supabase.from('target_changes').select('*').eq('target_id', target.target_id).order('changed_at', { ascending: false })), [target.target_id]);
  return (
    <div className="popover" role="dialog" aria-modal="true" aria-label={t('editLog')} onClick={onClose} onKeyDown={(e) => { if (e.key === 'Escape') onClose(); }}>
      <div className="popover__box" onClick={(e) => e.stopPropagation()}>
        <div className="row spread">
          <h2 className="h3">{t('editLog')}: {seg ? itemName(seg, lang) : t('dashTotal')} – {m ? t(m.label) : ''} {target.target_year}</h2>
          <button type="button" className="drawer__close" onClick={onClose} aria-label={t('close')} autoFocus>×</button>
        </div>
        {loading && !data ? <Spinner /> : (
          <ol className="edit-log">
            {(data ?? []).map((c) => (
              <li key={c.id} className="edit-log__item">
                <div>{c.old_value == null ? <>{t('tgtCreated')} </> : <><span className="edit-log__old">{f.number(c.old_value)}</span> <span className="flip">→</span> </>}<strong>{f.number(c.new_value)}</strong></div>
                <div className="muted small">{f.dateTime(c.changed_at)} · {c.changed_by ?? ''}{c.reason ? ` · ${c.reason}` : ''}</div>
              </li>
            ))}
          </ol>
        )}
      </div>
    </div>
  );
}

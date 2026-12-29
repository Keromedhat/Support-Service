import { useMemo, useState } from 'react';
import { supabase } from '../../lib/supabase';
import { useLoad } from '../../lib/data';
import { Chip, Empty, Notice, SearchBox, Spinner } from '../../components/ui';
import { useAsk } from '../../components/prompt';
import { answerNotice, callCns, CounsellingTabs, downloadCsv, useL, type Msg } from './common';

type Violation = { violation_id: string; beneficiary_id: string; beneficiary_name: string; booking_id: string | null;
  kind: string; occurred_at: string; ban_until: string | null; waived_at: string | null; waive_reason: string | null; is_active: boolean };

/** Every violation in the centre: who, when, until when they are blocked, and the waive. */
export function Violations() {
  const { L, ar, f } = useL();
  const ask = useAsk();
  const [q, setQ] = useState('');
  const [only, setOnly] = useState<'active' | 'all'>('active');
  const [busy, setBusy] = useState(false);
  const [msg, setMsg] = useState<Msg>(null);

  const { data, loading, error, reload } = useLoad(async () => {
    const r = await supabase.from('cns_violations').select('*').order('occurred_at', { ascending: false }).limit(1000);
    return { rows: (r.data as Violation[]) ?? [], loadError: r.error?.message ?? '' };
  }, []);

  const rows = useMemo(() => (data?.rows ?? [])
    .filter((v) => (only === 'all' ? true : v.is_active))
    .filter((v) => !q.trim() || v.beneficiary_name.toLowerCase().includes(q.trim().toLowerCase())), [data, q, only]);

  const waive = async (v: Violation) => {
    const reason = await ask({ title: L('سبب إلغاء المخالفة', 'Reason to waive'), label: L('السبب', 'Reason'), multiline: true });
    if (reason == null) return;
    setBusy(true);
    const r = await callCns('cns_violation_waive_by_id', { p_violation_id: v.violation_id, p_reason: reason || 'عذر' });
    setBusy(false);
    setMsg(answerNotice(r, ar));
    if (r.ok) await reload();
  };

  return (
    <>
      <CounsellingTabs />
      <header className="page__head page__head--row page__head--line">
        <div>
          <h1 className="h1">{L('المخالفات والإيقاف', 'Violations and bans')}</h1>
          <p className="muted">{L('إلغاء متأخر أو عدم حضور بيسجل مخالفة وإيقاف أسبوع. من هنا تلغي المخالفة لو ليها عذر.',
                                   'A late cancellation or a no-show records a violation and a one-week ban. Waive it here when there is an excuse.')}</p>
        </div>
        <button className="btn btn--ghost btn--small" onClick={() => downloadCsv('violations.csv',
          [L('المستفيد', 'Beneficiary'), L('النوع', 'Kind'), L('التاريخ', 'When'), L('الإيقاف لحد', 'Banned until'), L('ملغاة', 'Waived')],
          rows.map((v) => [v.beneficiary_name, v.kind, f.dateTime(v.occurred_at), v.ban_until ?? '', v.waived_at ? 'نعم' : 'لا']))}>
          {L('CSV', 'CSV')}</button>
      </header>
      {(error || data?.loadError) && <Notice kind="error">{error || data?.loadError}</Notice>}
      {msg && <Notice kind={msg.kind}>{msg.text}</Notice>}
      <div className="card card--flush">
        <div className="card-bar" style={{ gap: 8, flexWrap: 'wrap' }}>
          <SearchBox value={q} onChange={setQ} placeholder={L('ابحث باسم المستفيد', 'Search by beneficiary')} />
          <select className="field__input field__select" style={{ maxWidth: 180 }} value={only} onChange={(e) => setOnly(e.target.value as 'active' | 'all')}>
            <option value="active">{L('السارية', 'Active')}</option>
            <option value="all">{L('الكل', 'All')}</option>
          </select>
        </div>
        {loading && !data ? <div className="pad"><Spinner /></div> : rows.length === 0 ? <Empty>{L('مفيش مخالفات', 'No violations')}</Empty> : (
          <table className="table">
            <thead><tr><th>{L('المستفيد', 'Beneficiary')}</th><th>{L('النوع', 'Kind')}</th><th>{L('التاريخ', 'When')}</th>
              <th>{L('الإيقاف لحد', 'Banned until')}</th><th>{L('الحالة', 'State')}</th><th /></tr></thead>
            <tbody>
              {rows.map((v) => (
                <tr key={v.violation_id}>
                  <td>{v.beneficiary_name}</td>
                  <td>{v.kind === 'late_cancel' ? L('إلغاء متأخر', 'Late cancel') : v.kind === 'no_show' ? L('عدم حضور', 'No-show') : v.kind}</td>
                  <td className="muted small">{f.dateTime(v.occurred_at)}</td>
                  <td>{v.ban_until ? f.dateTime(v.ban_until) : '—'}</td>
                  <td>{v.waived_at ? <Chip tone="green">{L('ملغاة', 'Waived')}</Chip> : v.is_active ? <Chip tone="red">{L('سارية', 'Active')}</Chip> : <Chip tone="grey">{L('انتهت', 'Ended')}</Chip>}</td>
                  <td className="row" style={{ justifyContent: 'flex-end' }}>
                    {!v.waived_at && <button className="btn btn--ghost btn--small" disabled={busy} onClick={() => waive(v)}>{L('الغِ المخالفة', 'Waive')}</button>}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>
    </>
  );
}

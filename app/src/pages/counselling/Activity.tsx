import { useMemo, useState } from 'react';
import { supabase } from '../../lib/supabase';
import { useLoad } from '../../lib/data';
import { Empty, Notice, SearchBox, Spinner } from '../../components/ui';
import { CounsellingTabs, downloadCsv, Pager, PeriodBar, printBlock, useL, usePeriod } from './common';

type Row = { id: number; created_at: string; action: string; table_name: string | null; record_id: string | null; actor: string | null; reason: string | null; admin_name: string | null };
const PAGE = 50;

/** The centre's audit trail: every change, who made it and why. */
export function Activity() {
  const { L, f } = useL();
  const [q, setQ] = useState('');
  const [page, setPage] = useState(1);
  const period = usePeriod(7);

  const { data, loading, error } = useLoad(async () => {
    const r = await supabase.from('cns_activity').select('*')
      .gte('created_at', `${period.from}T00:00:00`).lte('created_at', `${period.to}T23:59:59`)
      .order('created_at', { ascending: false }).limit(2000);
    return { rows: (r.data as Row[]) ?? [], loadError: r.error?.message ?? '' };
  }, [period.from, period.to]);

  const rows = useMemo(() => (data?.rows ?? []).filter((r) => {
    const t = q.trim().toLowerCase();
    return !t || `${r.action} ${r.table_name ?? ''} ${r.admin_name ?? ''} ${r.reason ?? ''}`.toLowerCase().includes(t);
  }), [data, q]);
  const pages = Math.max(1, Math.ceil(rows.length / PAGE));

  return (
    <>
      <CounsellingTabs />
      <header className="page__head page__head--row page__head--line">
        <div>
          <h1 className="h1">{L('سجل الحركة', 'Activity log')}</h1>
          <p className="muted">{L('كل تعديل على بيانات المركز: مين عمله وإمتى وليه.', 'Every change to the centre data: who, when and why.')}</p>
        </div>
        <span className="row" style={{ gap: 6 }}>
          <button className="btn btn--ghost btn--small" onClick={() => downloadCsv(`activity-${period.from}.csv`,
            [L('الوقت', 'When'), L('العملية', 'Action'), L('الجدول', 'Table'), L('المستخدم', 'User'), L('السبب', 'Reason')],
            rows.map((r) => [f.dateTime(r.created_at), r.action, r.table_name ?? '', r.admin_name ?? '', r.reason ?? '']))}>
            {L('CSV', 'CSV')}</button>
          <button className="btn btn--ghost btn--small" onClick={() => printBlock(L('سجل الحركة', 'Activity log'))}>{L('طباعة', 'Print')}</button>
        </span>
      </header>
      {(error || data?.loadError) && <Notice kind="error">{error || data?.loadError}</Notice>}
      <div className="card card--flush">
        <div className="card-bar" style={{ gap: 8, flexWrap: 'wrap' }}>
          <SearchBox value={q} onChange={setQ} placeholder={L('ابحث في السجل', 'Search the log')} />
          <PeriodBar period={period} />
        </div>
        {loading && !data ? <div className="pad"><Spinner /></div> : rows.length === 0 ? <Empty>{L('مفيش حركة في المدة دي', 'No activity in this period')}</Empty> : (
          <>
            <table className="table">
              <thead><tr><th>{L('الوقت', 'When')}</th><th>{L('العملية', 'Action')}</th><th className="hide-sm">{L('الجدول', 'Table')}</th>
                <th className="hide-sm">{L('المستخدم', 'User')}</th><th className="hide-sm">{L('السبب', 'Reason')}</th></tr></thead>
              <tbody>
                {rows.slice((page - 1) * PAGE, page * PAGE).map((r) => (
                  <tr key={r.id}>
                    <td className="mono small">{f.dateTime(r.created_at)}</td>
                    <td>{r.action}</td>
                    <td className="hide-sm muted small">{r.table_name ?? '—'}</td>
                    <td className="hide-sm">{r.admin_name ?? r.actor ?? '—'}</td>
                    <td className="hide-sm muted small">{r.reason ?? '—'}</td>
                  </tr>
                ))}
              </tbody>
            </table>
            <Pager page={page} pages={pages} onPage={setPage} total={rows.length} />
          </>
        )}
      </div>
    </>
  );
}

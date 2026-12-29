import { useState } from 'react';
import { useLoad } from '../../lib/data';
import { Empty, Notice, Spinner, Stat } from '../../components/ui';
import { answerNotice, callCns, CounsellingTabs, downloadCsv, PeriodBar, useL, usePeriod } from './common';
import { PrintHead, printPage } from '../../components/print';
import { buildReportXlsx, downloadReportHtml, type ExportPack } from '../../lib/reportExport';

type Report = {
  sessions_attended: number; sessions_no_show: number; sessions_cancelled: number; sessions_value: number;
  collected_cash: number; collected_transfer: number; unpaid_total: number; unpaid_sessions: number;
  expenses_total: number; donations_received: number; donations_allocated: number; donations_remaining_now: number;
  accounts: { name: string; balance: number }[]; therapists: Record<string, unknown>[];
  expenses_by_category: Record<string, unknown>[];
};
type Trend = { month: string; revenue: number; expenses: number; donations: number; attended: number; no_show: number; cancelled: number };
type Share = { accrued_share: number; accrued_center: number; expected_share: number; expected_center: number; payout_expenses: number; missing_attended: number; counselors: Record<string, unknown>[] };

const HEAD: Record<string, { ar: string; en: string }> = {
  name: { ar: 'الاسم', en: 'Name' }, full_name: { ar: 'المشير', en: 'Counsellor' }, therapist_name: { ar: 'المشير', en: 'Counsellor' },
  category: { ar: 'البند', en: 'Category' }, amount: { ar: 'المبلغ', en: 'Amount' }, total: { ar: 'الإجمالي', en: 'Total' },
  attended: { ar: 'حضر', en: 'Attended' }, balance: { ar: 'الرصيد', en: 'Balance' }, share: { ar: 'النسبة', en: 'Share' },
  counselor_share: { ar: 'نصيب المشير', en: 'Counsellor share' }, center_share: { ar: 'نصيب المركز', en: 'Centre share' },
  paid: { ar: 'اتسدد', en: 'Paid' }, owed: { ar: 'المتبقي', en: 'Owed' }, count: { ar: 'العدد', en: 'Count' },
};

/** The centre's reports: the period's money and sessions, the monthly trend, and each counsellor's share. */
export function CounsellingReport() {
  const { L, f } = useL();
  const period = usePeriod(30);
  const [sort, setSort] = useState<{ key: string; desc: boolean }>({ key: '', desc: true });

  const { data, loading, error } = useLoad(async () => {
    const [report, trends, share] = await Promise.all([
      callCns('cns_report_summary', { p_from: period.from, p_to: period.to }),
      callCns('cns_trends', { p_from: period.from, p_to: period.to }),
      callCns('cns_share_summary', { p_from: period.from, p_to: period.to }),
    ]);
    // these three centre functions return the figures themselves (no "ok" flag); only an explicit
    // ok:false is a refusal - anything else is data
    const failed = (r: Record<string, unknown>) => r.ok === false;
    return {
      report: (failed(report) ? null : report) as unknown as Report | null,
      trends: (Array.isArray(trends) ? (trends as unknown as Trend[]) : failed(trends) ? [] : []) as Trend[],
      share: (failed(share) ? null : share) as unknown as Share | null,
      msg: failed(report) ? answerNotice(report, true) : null,
    };
  }, [period.from, period.to]);

  const head = (key: string) => (HEAD[key] ? L(HEAD[key].ar, HEAD[key].en) : key);
  const sortRows = (rows: Record<string, unknown>[]) => {
    if (!sort.key) return rows;
    return [...rows].sort((a, b) => {
      const x = a[sort.key], y = b[sort.key];
      const n = Number(x) - Number(y);
      return sort.desc ? (isNaN(n) ? String(y ?? '').localeCompare(String(x ?? '')) : n) : (isNaN(n) ? String(x ?? '').localeCompare(String(y ?? '')) : -n);
    });
  };
  const table = (rows: Record<string, unknown>[], keys: string[]) => (
    <table className="table">
      <thead><tr>{keys.map((k) => (
        <th key={k} style={{ cursor: 'pointer' }} onClick={() => setSort({ key: k, desc: sort.key === k ? !sort.desc : true })}>
          {head(k)}{sort.key === k ? (sort.desc ? ' ▾' : ' ▴') : ''}
        </th>))}</tr></thead>
      <tbody>{sortRows(rows).map((r, i) => (
        <tr key={i}>{keys.map((k) => <td key={k}>{typeof r[k] === 'number' && /amount|total|share|balance|paid|owed|value/.test(k) ? f.money(r[k] as number) : String(r[k] ?? '—')}</td>)}</tr>
      ))}</tbody>
    </table>
  );

  const pack = (): ExportPack => ({
    report: data!.report!, trends: data!.trends ?? [], share: data!.share ?? null,
    from: period.from, to: period.to, ar: true,
  });

  const maxTrend = Math.max(1, ...(data?.trends ?? []).flatMap((t) => [Number(t.revenue), Number(t.expenses)]));

  return (
    <>
      <CounsellingTabs />
      <header className="page__head page__head--row page__head--line">
        <div>
          <h1 className="h1">{L('تقارير المركز', 'Counselling reports')}</h1>
          <p className="muted">{L('فلترة بالمدة، أرقام الجلسات والفلوس، اتجاه شهري، ونصيب كل مشير - مع تصدير وطباعة.',
                                   'A period filter, the session and money figures, a monthly trend and each counsellor share - with export and print.')}</p>
        </div>
        <span className="row" style={{ gap: 6 }}>
          <button className="btn btn--ghost btn--small" onClick={() => {
            const r = data?.report;
            if (!r) return;
            downloadCsv(`counselling-report-${period.from}-${period.to}.csv`,
              [L('البند', 'Item'), L('القيمة', 'Value')],
              [[L('جلسات حضرت', 'Attended'), r.sessions_attended], [L('لم يحضر', 'No-show'), r.sessions_no_show],
               [L('ملغية', 'Cancelled'), r.sessions_cancelled], [L('قيمة الجلسات', 'Sessions value'), r.sessions_value],
               [L('محصل كاش', 'Collected cash'), r.collected_cash], [L('محصل تحويل', 'Collected transfer'), r.collected_transfer],
               [L('متأخرات', 'Unpaid'), r.unpaid_total], [L('مصروفات', 'Expenses'), r.expenses_total],
               [L('تبرعات', 'Donations'), r.donations_received], [L('تبرعات مخصصة', 'Allocated'), r.donations_allocated],
               [L('تبرعات متبقية', 'Donations left'), r.donations_remaining_now]]);
          }}>{L('CSV', 'CSV')}</button>
          <button className="btn btn--primary btn--small" disabled={!data?.report} onClick={() => {
            if (!data?.report) return;
            const blob = buildReportXlsx(pack());
            const a = document.createElement('a');
            a.href = URL.createObjectURL(blob);
            a.download = `counselling-report-${period.from}-${period.to}.xlsx`;
            document.body.appendChild(a); a.click(); a.remove();
            setTimeout(() => URL.revokeObjectURL(a.href), 4000);
          }}>{L('Excel', 'Excel')}</button>
          <button className="btn btn--ghost btn--small" disabled={!data?.report}
                  onClick={() => { if (data?.report) downloadReportHtml(pack()); }}>{L('HTML', 'HTML')}</button>
          <button className="btn btn--ghost btn--small" onClick={printPage}>{L('طباعة', 'Print')}</button>
        </span>
      </header>

      {error && <Notice kind="error">{error}</Notice>}
      {data?.msg && <Notice kind="error">{data.msg.text}</Notice>}
      <PrintHead title={L('تقارير مركز الاستشارات', 'Counselling report')} subtitle={`${L('من', 'From')} ${period.from} ${L('إلى', 'To')} ${period.to}`} />
      <div className="card no-print"><PeriodBar period={period} /></div>
      {loading && !data ? <Spinner /> : !data?.report ? <Empty>{L('مفيش بيانات', 'No data')}</Empty> : (
        <>
          <div className="grid2">
            <Stat label={L('جلسات حضرت', 'Sessions attended')} value={f.number(data.report.sessions_attended)} />
            <Stat label={L('لم يحضر', 'No-shows')} value={f.number(data.report.sessions_no_show)} />
            <Stat label={L('ملغية', 'Cancelled')} value={f.number(data.report.sessions_cancelled)} />
            <Stat label={L('قيمة الجلسات', 'Sessions value')} value={f.money(data.report.sessions_value)} />
            <Stat label={L('محصل كاش', 'Collected cash')} value={f.money(data.report.collected_cash)} tone="green" />
            <Stat label={L('محصل تحويل', 'Collected transfer')} value={f.money(data.report.collected_transfer)} tone="green" />
            <Stat label={L('متأخرات على المستفيدين', 'Unpaid by beneficiaries')} value={f.money(data.report.unpaid_total)} tone="red" />
            <Stat label={L('مصروفات', 'Expenses')} value={f.money(data.report.expenses_total)} tone="red" />
            <Stat label={L('تبرعات', 'Donations')} value={f.money(data.report.donations_received)} />
            <Stat label={L('تبرعات متبقية', 'Donations left')} value={f.money(data.report.donations_remaining_now)} />
          </div>

          <div className="card">
            <h3 className="h3">{L('الاتجاه الشهري', 'The monthly trend')}</h3>
            {(data.trends ?? []).length === 0 ? <p className="muted small">{L('مفيش شهور في المدة دي.', 'No months in this period.')}</p> : (
              <div className="row" style={{ alignItems: 'flex-end', gap: 18, overflowX: 'auto', paddingTop: 8 }}>
                {(data.trends ?? []).map((t) => (
                  <div key={t.month} style={{ textAlign: 'center', minWidth: 70 }}>
                    <div className="row" style={{ alignItems: 'flex-end', height: 120, gap: 4, justifyContent: 'center' }}>
                      <div title={L('إيراد', 'Revenue')} style={{ width: 18, height: `${(Number(t.revenue) / maxTrend) * 100}%`, background: '#113B6D', borderRadius: 3 }} />
                      <div title={L('مصروفات', 'Expenses')} style={{ width: 18, height: `${(Number(t.expenses) / maxTrend) * 100}%`, background: '#96600F', borderRadius: 3 }} />
                      <div title={L('تبرعات', 'Donations')} style={{ width: 18, height: `${(Number(t.donations) / maxTrend) * 100}%`, background: '#1E7F4F', borderRadius: 3 }} />
                    </div>
                    <div className="muted small">{t.month.slice(0, 7)}</div>
                    <div className="small">{f.number(t.attended)} {L('حضر', 'att.')}</div>
                  </div>
                ))}
              </div>
            )}
            <p className="muted small">{L('كحلي: إيراد — نحاسي: مصروفات — أخضر: تبرعات', 'Navy: revenue — copper: expenses — green: donations')}</p>
          </div>

          <div className="card">
            <h3 className="h3">{L('الحسابات', 'The accounts')}</h3>
            <table className="table"><thead><tr><th>{L('الحساب', 'Account')}</th><th>{L('الرصيد', 'Balance')}</th></tr></thead>
              <tbody>{(data.report.accounts ?? []).map((a) => <tr key={a.name}><td>{a.name}</td><td>{f.money(a.balance)}</td></tr>)}</tbody></table>
          </div>

          {(data.report.expenses_by_category ?? []).length > 0 && (
            <div className="card">
              <h3 className="h3">{L('المصروفات حسب البند', 'Expenses by category')}</h3>
              {table(data.report.expenses_by_category, Object.keys(data.report.expenses_by_category[0]))}
            </div>
          )}

          {data.share && (
            <div className="card">
              <h3 className="h3">{L('نصيب المشيرين', 'The counsellors shares')}</h3>
              <div className="grid2">
                <Stat label={L('مستحق للمشيرين', 'Accrued to counsellors')} value={f.money(data.share.accrued_share)} />
                <Stat label={L('نصيب المركز', 'Centre share')} value={f.money(data.share.accrued_center)} />
                <Stat label={L('اتسدد للمشيرين', 'Paid out')} value={f.money(data.share.payout_expenses)} />
                <Stat label={L('ناقص تسجيل حضور', 'Attended without share')} value={f.number(data.share.missing_attended)} tone="amber" />
              </div>
              {(data.share.counselors ?? []).length > 0 && table(data.share.counselors, Object.keys(data.share.counselors[0]))}
            </div>
          )}

          {(data.report.therapists ?? []).length > 0 && (
            <div className="card">
              <h3 className="h3">{L('أداء المشيرين', 'Counsellor performance')}</h3>
              {table(data.report.therapists, Object.keys(data.report.therapists[0]))}
            </div>
          )}
        </>
      )}
    </>
  );
}

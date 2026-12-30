import { useState } from 'react';
import { Link } from 'react-router-dom';
import { supabase } from '../../lib/supabase';
import { useLoad } from '../../lib/data';
import { useI18n } from '../../lib/i18n';
import { isCombinedViewer, useAuth } from '../../lib/auth';
import { Notice, Spinner } from '../../components/ui';
import { Icon, icons } from '../../components/Layout';
import { useYmd, YmdSlicers } from '../managers/dash/Ymd';
import { answerNotice, callCns, CounsellingTabs, useL } from './common';
import { buildXlsxBlob, type Sheet } from '../../lib/xlsx';
import { exportDashboardHtml } from '../managers/dash/export';

type Report = {
  sessions_attended: number; sessions_no_show: number; sessions_cancelled: number; sessions_value: number;
  collected_cash: number; collected_transfer: number; unpaid_total: number; unpaid_sessions: number;
  expenses_total: number; donations_received: number;
  therapists: Record<string, unknown>[];
};
type Trend = { month: string; revenue: number; expenses: number; attended: number; no_show: number; cancelled: number };
type Share = { accrued_share: number; accrued_center: number; expected_share: number; counselors: Record<string, unknown>[] };

/**
 * The centre's dashboard, drawn the way the centre's own site draws its home: a row of metric tiles,
 * two bar panels and the counsellors' share table. The figures come from the centre's report
 * functions, never recomputed here.
 */
export function CnsDashboard() {
  const { t } = useI18n();
  const { L, lang } = useL();
  const { me } = useAuth();
  const [period, set] = useYmd(true);
  const [exportingHtml, setExportingHtml] = useState(false);

  const { data, loading, error } = useLoad(async () => {
    const [report, trends, share, intake] = await Promise.all([
      callCns('cns_report_summary', { p_from: period.from, p_to: period.to }),
      callCns('cns_trends', { p_from: period.from, p_to: period.to }),
      callCns('cns_share_summary', { p_from: period.from, p_to: period.to }),
      supabase.from('counselling_submissions').select('submission_id', { count: 'exact', head: true }).eq('processing_status', 'Pending'),
    ]);
    const failed = (r: Record<string, unknown>) => r.ok === false;
    return {
      report: (failed(report) ? null : report) as unknown as Report | null,
      trends: (Array.isArray(trends) ? trends : []) as unknown as Trend[],
      share: (failed(share) ? null : share) as unknown as Share | null,
      pendingRequests: intake.count ?? 0,
      intakeError: intake.error?.message ?? '',
      msg: failed(report) ? answerNotice(report, lang === 'ar') : null,
    };
  }, [period.from, period.to]);

  const r = data?.report;
  const s = data?.share;
  const num = (v: unknown) => Number(v ?? 0);
  const money = (v: unknown) => new Intl.NumberFormat(lang === 'ar' ? 'ar-EG-u-nu-latn' : 'en-GB', { maximumFractionDigits: 0 }).format(num(v));
  const monthName = (m: string) => {
    const [y, mm] = String(m).slice(0, 7).split('-');
    const label = new Date(Number(y), Number(mm) - 1, 1).toLocaleDateString(lang === 'ar' ? 'ar-EG-u-nu-latn' : 'en-GB', { month: 'short' });
    return `${label} ${y}`;
  };

  // only the months that actually carry something, so a quiet year does not print twelve empty rows
  const trends = (data?.trends ?? []).filter((x) => num(x.attended) + num(x.no_show) > 0);
  const trendMax = Math.max(1, ...trends.flatMap((x) => [num(x.attended), num(x.no_show)]));
  const counsellors = (s?.counselors ?? [])
    .map((c) => ({
      name: String(c.full_name ?? c.therapist_name ?? '—'),
      attended: num(c.attended ?? c.sessions ?? c.count),
      share: num(c.share ?? c.counselor_share ?? c.accrued_share),
      center: num(c.center_share ?? c.centre_share ?? c.center),
    }))
    .filter((c) => c.attended > 0)
    .sort((a, b) => b.attended - a.attended);
  const top = counsellors.slice(0, 8);
  const counselMax = Math.max(1, ...top.map((x) => x.attended));

  function downloadExcel() {
    const summary: Sheet = {
      name: 'الملخص',
      header: [L('البند', 'Item'), L('القيمة', 'Value')],
      data: [
        [L('من', 'From'), period.from], [L('إلى', 'To'), period.to],
        [L('الجلسات المنفذة', 'Sessions held'), num(r?.sessions_attended)],
        [L('لم يحضر', 'No-shows'), num(r?.sessions_no_show)],
        [L('الجلسات الملغاة', 'Cancelled sessions'), num(r?.sessions_cancelled)],
        [L('الإيراد المتوقع', 'Expected revenue'), num(r?.sessions_value)],
        [L('المحصّل كاش', 'Cash collected'), num(r?.collected_cash)],
        [L('المحصّل تحويل', 'Transfer collected'), num(r?.collected_transfer)],
        [L('المبالغ غير المسددة', 'Outstanding'), num(r?.unpaid_total)],
        [L('المصروفات', 'Expenses'), num(r?.expenses_total)],
        [L('التبرعات الواردة', 'Donations received'), num(r?.donations_received)],
        [L('نصيب المشيرين', "Counsellors' share"), num(s?.accrued_share)],
        [L('نصيب المركز', "Centre's share"), num(s?.accrued_center)],
        [L('نصيب متوقع', 'Expected share'), num(s?.expected_share)],
      ],
    };
    const trendSheet: Sheet = {
      name: L('الجلسات شهرياً', 'Monthly sessions'),
      header: [L('الشهر', 'Month'), L('حضر', 'Attended'), L('لم يحضر', 'No-shows'), L('ملغي', 'Cancelled'), L('إيراد', 'Revenue'), L('مصروفات', 'Expenses')],
      data: trends.map((x) => [monthName(x.month), num(x.attended), num(x.no_show), num(x.cancelled), num(x.revenue), num(x.expenses)]),
    };
    const counsellorSheet: Sheet = {
      name: L('المشيرون', 'Counsellors'),
      header: [L('المشير', 'Counsellor'), L('الجلسات', 'Sessions'), L('نصيب المشير', "Counsellor's share"), L('نصيب المركز', "Centre's share")],
      data: counsellors.map((c) => [c.name, c.attended, c.share, c.center]),
    };
    const blob = buildXlsxBlob([summary, trendSheet, counsellorSheet], lang === 'ar');
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url;
    a.download = `${L('لوحة المشورة', 'Counselling dashboard')} ${period.from} - ${period.to}.xlsx`;
    document.body.appendChild(a); a.click(); a.remove();
    window.setTimeout(() => URL.revokeObjectURL(url), 4000);
  }

  const metric = (label: string, value: string, icon: string) => (
    <div className="cns-metric">
      <span className="cns-metric__icon"><Icon d={icon} size={18} /></span>
      <span>{label}</span>
      <b>{value}</b>
    </div>
  );

  return (
    <div className="cns-dashboard-export">
      <CounsellingTabs />
      <header className="page__head page__head--row page__head--line">
        <div>
          <h1 className="h1">{t(isCombinedViewer(me) ? 'navCentre' : 'dashPageCentre')}</h1>
          <p className="muted">{t('dashCentreHint')}</p>
        </div>
        <div className="cns-slicers"><YmdSlicers period={period} set={set} /></div>
        <Link className="btn btn--ghost btn--small" to="/counselling/applications">{L('طلبات جديدة', 'New requests')} · {money(data?.pendingRequests)}</Link>
        {/* the only place a session is recorded now that the sessions screen has left the menu */}
        <Link className="btn btn--primary btn--small" to="/counselling/money">{L('تسجيل جلسة', 'Record a session')}</Link>
        <div className="row" style={{ gap: 6, flexWrap: 'wrap' }}>
          <button type="button" className="btn btn--ghost btn--small" disabled={!data || loading} onClick={downloadExcel}>{L('تحميل Excel', 'Download Excel')}</button>
          <button type="button" className="btn btn--ghost btn--small" disabled={!data || loading || exportingHtml}
                  onClick={async () => { setExportingHtml(true); try { await exportDashboardHtml('.cns-dashboard-export'); } finally { setExportingHtml(false); } }}>
            {exportingHtml ? L('جاري التجهيز…', 'Preparing…') : L('تحميل HTML', 'Download HTML')}
          </button>
        </div>
      </header>

      {error && <Notice kind="error">{error}</Notice>}
      {data?.intakeError && <Notice kind="error">{data.intakeError}</Notice>}
      {data?.msg && <Notice kind={data.msg.kind}>{data.msg.text}</Notice>}
      {!data || loading ? <Spinner /> : (
        <>
          <div className="cns-metrics">
            {metric(L('الجلسات المنفذة', 'Sessions held'), money(r?.sessions_attended), icons.calendar)}
            {metric(L('لم يحضر', 'No-shows'), money(r?.sessions_no_show), icons.info)}
            {metric(L('ملغاة', 'Cancelled'), money(r?.sessions_cancelled), icons.clipboard)}
            {metric(L('الإيراد المتوقع', 'Expected revenue'), money(r?.sessions_value), icons.dashboard)}
            {metric(L('المحصّل', 'Collected'), money(num(r?.collected_cash) + num(r?.collected_transfer)), icons.cash)}
            {metric(L('غير مسدد', 'Outstanding'), money(r?.unpaid_total), icons.wallet)}
          </div>

          <div className="cns-panels">
            <section className="cns-panel">
              <h2>{L('الجلسات شهرياً', 'Sessions by month')}</h2>
              <div className="cns-panel__legend">
                <span><i style={{ background: '#245b97' }} />{L('حضروا', 'Attended')}</span>
                <span><i style={{ background: '#c8483c' }} />{L('لم يحضر', 'No-show')}</span>
              </div>
              {trends.length === 0 ? <p className="cns-panel__empty">{L('مفيش جلسات في الفترة دي.', 'No sessions in this period.')}</p> : (
                <div className="cns-bars">
                  {trends.map((x) => (
                    <div className="cns-bar" key={x.month}>
                      <span className="cns-bar__label">{monthName(x.month)}</span>
                      <span className="cns-bar__lines">
                        <span className="cns-bar__line">
                          <span className="cns-bar__track"><i style={{ width: `${(num(x.attended) / trendMax) * 100}%`, background: '#245b97' }} /></span>
                          <b>{money(x.attended)}</b>
                        </span>
                        {num(x.no_show) > 0 && (
                          <span className="cns-bar__line">
                            <span className="cns-bar__track"><i style={{ width: `${(num(x.no_show) / trendMax) * 100}%`, background: '#c8483c' }} /></span>
                            <b>{money(x.no_show)}</b>
                          </span>
                        )}
                      </span>
                    </div>
                  ))}
                </div>
              )}
            </section>

            <section className="cns-panel">
              <h2>{L('الجلسات لكل مشير', 'Sessions per counsellor')}</h2>
              <div className="cns-panel__legend">
                <span><i style={{ background: '#245b97' }} />{L('حضروا', 'Attended')}</span>
              </div>
              {top.length === 0 ? <p className="cns-panel__empty">{L('مفيش جلسات في الفترة دي.', 'No sessions in this period.')}</p> : (
                <div className="cns-bars">
                  {top.map((c) => (
                    <div className="cns-bar" key={c.name}>
                      <span className="cns-bar__label">{c.name}</span>
                      <span className="cns-bar__lines">
                        <span className="cns-bar__line">
                          <span className="cns-bar__track"><i style={{ width: `${(c.attended / counselMax) * 100}%`, background: '#245b97' }} /></span>
                          <b>{money(c.attended)}</b>
                        </span>
                      </span>
                    </div>
                  ))}
                </div>
              )}
            </section>
          </div>

          <section className="cns-panel cns-panel--wide">
            <h2>{L('أنصبة المشيرين والمركز', "Counsellors' and the centre's share")}</h2>
            <div className="cns-summary__tiles cns-tiles2">
              <div className="cns-tile"><span>{L('نصيب المشيرين', "Counsellors' share")}</span><b>{money(s?.accrued_share)}</b></div>
              <div className="cns-tile"><span>{L('نصيب المركز', "The centre's share")}</span><b>{money(s?.accrued_center)}</b></div>
            </div>
            {counsellors.length === 0 ? <p className="cns-panel__empty">{L('مفيش أنصبة في الفترة دي.', 'No shares in this period.')}</p> : (
              <div className="cns-tscroll">
                <table className="table">
                  <thead><tr>
                    <th>{L('المشير', 'Counsellor')}</th>
                    <th className="num">{L('جلسات حضرت', 'Attended')}</th>
                    <th className="num">{L('نصيب المشير', "Counsellor's share")}</th>
                    <th className="num">{L('نصيب المركز', "Centre's share")}</th>
                  </tr></thead>
                  <tbody>
                    {counsellors.map((c) => (
                      <tr key={c.name}>
                        <td>{c.name}</td>
                        <td className="num">{money(c.attended)}</td>
                        <td className="num">{money(c.share)}</td>
                        <td className="num">{money(c.center)}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </section>
        </>
      )}
    </div>
  );
}

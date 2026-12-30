import { useLoad } from '../../../lib/data';
import { countNewBeneficiaries } from '../../../lib/newcomers';
import { useI18n } from '../../../lib/i18n';
import { isCombinedViewer, useAuth } from '../../../lib/auth';
import { Notice, Spinner } from '../../../components/ui';
import { answerNotice, callCns } from '../../counselling/common';
import { BarList, C, ColumnChart, Group, Kpi, Visual, type BarItem } from './charts';
import { useYmd, YmdSlicers } from './Ymd';

type Report = {
  sessions_attended: number; sessions_no_show: number; sessions_cancelled: number; sessions_value: number;
  collected_cash: number; collected_transfer: number; unpaid_total: number; unpaid_sessions: number;
  expenses_total: number; donations_received: number;
  therapists: Record<string, unknown>[];
};
type Trend = { month: string; revenue: number; expenses: number; attended: number; no_show: number; cancelled: number };
type Share = { accrued_share: number; accrued_center: number; expected_share: number; counselors: Record<string, unknown>[] };

/**
 * Page 2: the centre. Sessions, attendance, money and each counsellor's share for the chosen
 * year / month / day. The figures come from the centre's own report functions, never recomputed here.
 */
export function DashCentre() {
  const { t, lang } = useI18n();
  const { me } = useAuth();
  const [period, set] = useYmd(true);

  const { data, loading, error } = useLoad(async () => {
    const [report, trends, share, newcomers] = await Promise.all([
      callCns('cns_report_summary', { p_from: period.from, p_to: period.to }),
      callCns('cns_trends', { p_from: period.from, p_to: period.to }),
      callCns('cns_share_summary', { p_from: period.from, p_to: period.to }),
      countNewBeneficiaries(),
    ]);
    const failed = (r: Record<string, unknown>) => r.ok === false;
    return {
      report: (failed(report) ? null : report) as unknown as Report | null,
      trends: (Array.isArray(trends) ? trends : []) as unknown as Trend[],
      share: (failed(share) ? null : share) as unknown as Share | null,
      // the newcomers card has its own fixed floor (1/1/2027), so the period slicer does not change it
      newPeople: newcomers.count,
      msg: failed(report) ? answerNotice(report, true) : null,
    };
  }, [period.from, period.to]);

  const r = data?.report;
  const s = data?.share;
  const num = (v: unknown) => Number(v ?? 0);
  const money = (v: unknown) => new Intl.NumberFormat(lang === 'ar' ? 'ar-EG' : 'en-GB', { maximumFractionDigits: 0 }).format(num(v));

  const counsellors: BarItem[] = (s?.counselors ?? []).map((c, i) => ({
    key: String(i), label: String(c.full_name ?? c.therapist_name ?? '—'), value: num(c.attended ?? c.sessions ?? c.count),
  })).filter((x) => x.value > 0);

  const trendLabels = (data?.trends ?? []).map((x) => String(x.month).slice(5));
  const trendAttended = (data?.trends ?? []).map((x) => num(x.attended));

  return (
    <>
      <header className="bi-head">
        <div>
          <h1 className="bi-head__title">{t(isCombinedViewer(me) ? 'navCentre' : 'dashPageCentre')}</h1>
          <p className="bi-head__sub">{t('dashCentreHint')}</p>
        </div>
        <YmdSlicers period={period} set={set} />
      </header>

      {error && <Notice kind="error">{error}</Notice>}
      {data?.msg && <Notice kind={data.msg.kind}>{data.msg.text}</Notice>}
      {!data || loading ? <Spinner /> : (
        <>
          {/* 1. the headline: sessions, what came in, what is still owed */}
          <div className="bi-kpis bi-kpis--lead">
            <Kpi label={t('dashSessionsAttended')} value={money(r?.sessions_attended)} accent={C.one} />
            <Kpi label={t('dashCollected')} value={money(num(r?.collected_cash) + num(r?.collected_transfer))} accent={C.one} />
            <Kpi label={t('dashUnpaid')} value={money(r?.unpaid_total)} sub={t('dashUnpaidSessions', { n: money(r?.unpaid_sessions) })} accent={C.one} />
            <Kpi label={t('dashNewPeople')} value={data.newPeople == null ? '—' : money(data.newPeople)}
                 sub={t('dashNewPeopleSub')} accent={C.one} />
          </div>
          <div className="bi-kpis bi-kpis--secondary">
            <Kpi label={t('dashSessionValue')} value={money(r?.sessions_value)} accent={C.one} />
            <Kpi label={t('dashNoShow')} value={money(r?.sessions_no_show)} accent={C.one} />
            <Kpi label={t('dashCancelled')} value={money(r?.sessions_cancelled)} accent={C.one} />
            <Kpi label={t('dashCounsellorShare')} value={money(s?.accrued_share)} accent={C.one} />
            <Kpi label={t('dashCentreShare')} value={money(s?.accrued_center)} accent={C.one} />
          </div>

          <Group title={t('dashGroupAttendance')}>
          <div className="bi-grid">
            <Visual title={t('dashSessionsPerMonth')} span={8}>
              <ColumnChart labels={trendLabels} series={[{ name: t('dashSessionsAttended'), color: C.one, values: trendAttended }]}
                           format={(x) => String(x)} emptyText={t('dashNoData')} />
            </Visual>
            <Visual title={t('dashByCounsellor')} span={4}>
              <BarList items={counsellors} color={C.one} format={(x) => String(x)} emptyText={t('dashNoData')} />
            </Visual>
          </div>
          </Group>

          <Group title={t('dashGroupShares')}>
          <div className="bi-grid">
            <Visual title={t('dashCounsellorTable')} span={12}>
              {(s?.counselors ?? []).length === 0 ? <p className="bi-empty">{t('dashNoData')}</p> : (
                <div className="bi-scroll">
                  <table className="bi-table">
                    <thead><tr>
                      <th>{t('dashCounsellor')}</th><th className="num">{t('dashSessionsAttended')}</th>
                      <th className="num">{t('dashCounsellorShare')}</th><th className="num">{t('dashCentreShare')}</th>
                    </tr></thead>
                    <tbody>
                      {(s?.counselors ?? []).map((c, i) => (
                        <tr key={i}>
                          <td>{String(c.full_name ?? c.therapist_name ?? '—')}</td>
                          <td className="num">{money(c.attended ?? c.sessions ?? c.count)}</td>
                          <td className="num">{money(c.share ?? c.counselor_share ?? c.accrued_share)}</td>
                          <td className="num">{money(c.center_share ?? c.centre_share)}</td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              )}
            </Visual>
          </div>
          </Group>
        </>
      )}
    </>
  );
}

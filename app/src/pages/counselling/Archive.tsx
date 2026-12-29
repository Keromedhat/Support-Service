import { useEffect, useMemo, useState } from 'react';
import { supabase } from '../../lib/supabase';
import { todayISO, useLoad } from '../../lib/data';
import { Chip, Empty, Notice, SearchBox, Spinner } from '../../components/ui';
import { PrintHead, printPage } from '../../components/print';
import { answerNotice, callCns, CounsellingTabs, downloadCsv, Pager, PeriodBar, STATUS, useL, usePeriod, type CnsMoney, type CnsSession, type Msg } from './common';

type Row = { kind: string; id: string; full_name: string; archived_at: string };
type Tab = 'archived' | 'sessions' | 'money';
const PAGE = 50;

/**
 * The archive: what the centre keeps instead of deleting. Three shelves -
 * the archived beneficiaries and counsellors, the cancelled/expired sessions and no-shows,
 * and the voided money - each with its own CSV and print, following the filters on screen.
 */
export function Archive() {
  const { L, ar, f } = useL();
  const [tab, setTab] = useState<Tab>('archived');
  const [rows, setRows] = useState<Row[] | null>(null);
  const [q, setQ] = useState('');
  const [page, setPage] = useState(1);
  const [msg, setMsg] = useState<Msg>(null);
  const [perms, setPerms] = useState<{ can_archive_beneficiaries: boolean; can_archive_counsellors: boolean } | null>(null);
  const [busy, setBusy] = useState(false);
  const period = usePeriod(90);

  const loadArchived = async () => {
    const r = await callCns('cns_archived_list');
    if (!r.ok) { setMsg({ kind: 'error', text: String(r.msg ?? '') }); return; }
    setRows((r.rows as Row[]) ?? []);
  };

  const { data, loading, error, reload } = useLoad(async () => {
    const [sessions, money] = await Promise.all([
      supabase.from('cns_sessions').select('*')
        .in('status', ['cancelled', 'cancelled_by_therapist', 'expired', 'no_show'])
        .gte('session_date', period.from).lte('session_date', period.to)
        .order('starts_at', { ascending: false }).limit(2000),
      supabase.from('cns_money').select('*').eq('is_voided', true)
        .gte('entry_date', period.from).lte('entry_date', period.to)
        .order('entry_date', { ascending: false }).limit(2000),
    ]);
    return {
      sessions: (sessions.data as CnsSession[]) ?? [],
      money: (money.data as CnsMoney[]) ?? [],
      loadError: sessions.error?.message ?? money.error?.message ?? '',
    };
  }, [period.from, period.to, tab]);

  useEffect(() => {
    (async () => {
      const { data: p } = await supabase.from('cns_my_permissions').select('*').single();
      setPerms(p as { can_archive_beneficiaries: boolean; can_archive_counsellors: boolean } | null);
      if ((p as { can_archive_beneficiaries?: boolean } | null)?.can_archive_beneficiaries) await loadArchived();
    })();
  }, []);

  useEffect(() => { setPage(1); }, [q, tab, period.from, period.to]);

  const allowed = !!(perms?.can_archive_beneficiaries || perms?.can_archive_counsellors);
  const statusOf = (s: string) => STATUS[s] ?? { ar: s, en: s, tone: 'grey' };
  const match = (text: string) => !q.trim() || text.toLowerCase().includes(q.trim().toLowerCase());

  const archived = useMemo(() => (rows ?? []).filter((r) => match(`${r.full_name} ${r.kind}`)), [rows, q]);
  const sessions = useMemo(() => (data?.sessions ?? []).filter((s) => match(`${s.beneficiary_name} ${s.therapist_name} ${s.beneficiary_phone ?? ''}`)), [data, q]);
  const money = useMemo(() => (data?.money ?? []).filter((m) => match(`${m.category_name} ${m.counterparty_name ?? ''} ${m.receipt_number}`)), [data, q]);

  const title = tab === 'archived' ? L('الأرشيف', 'The archive') : tab === 'sessions' ? L('الجلسات الملغية', 'Cancelled sessions') : L('الحركة الملغية', 'Voided money');
  const subtitle = tab === 'archived' ? L('مستفيدون ومشيرون مؤرشفون', 'Archived beneficiaries and counsellors') : `${L('من', 'From')} ${period.from} ${L('إلى', 'To')} ${period.to}`;

  function exportCsv() {
    const stamp = todayISO();
    if (tab === 'archived') {
      downloadCsv(`archive-records-${stamp}.csv`,
        [L('النوع', 'Kind'), L('الاسم', 'Name'), L('تاريخ الأرشفة', 'Archived on'), L('المعرّف', 'ID')],
        archived.map((r) => [r.kind === 'beneficiaries' ? 'مستفيد' : 'مشير', r.full_name, r.archived_at.slice(0, 19).replace('T', ' '), r.id]));
      return;
    }
    if (tab === 'sessions') {
      downloadCsv(`archive-sessions-${period.from}_${period.to}.csv`,
        [L('التاريخ', 'Date'), L('الوقت', 'Time'), L('المستفيد', 'Beneficiary'), L('الموبايل', 'Mobile'), L('المشير', 'Counsellor'),
         L('الحالة', 'Status'), L('المدة (دقيقة)', 'Minutes'), L('المطلوب', 'Due'), L('المدفوع', 'Paid'), L('السبب', 'Reason'), L('المصدر', 'Source')],
        sessions.map((s) => [
          s.session_date, f.dateTime(s.starts_at).split('،').pop()?.trim() ?? '', s.beneficiary_name, s.beneficiary_phone ?? '',
          s.therapist_name, ar ? statusOf(s.status).ar : statusOf(s.status).en, s.duration_minutes,
          Number(s.amount_due ?? 0), Number(s.paid ?? 0), s.cancel_reason ?? '', s.source ?? '',
        ]));
      return;
    }
    downloadCsv(`archive-money-${period.from}_${period.to}.csv`,
      [L('التاريخ', 'Date'), L('النوع', 'In/out'), L('البند', 'Category'), L('المبلغ', 'Amount'), L('الطريقة', 'Method'),
       L('الاسم', 'Name'), L('رقم الإيصال', 'Receipt'), L('ملاحظات', 'Notes')],
      money.map((m) => [
        m.entry_date, m.cash_flow_type_id === 1 ? 'داخل' : 'خارج', m.category_name, Number(m.amount),
        m.payment_method, m.counterparty_name ?? '', m.receipt_number, m.notes ?? '',
      ]));
  }

  const total = tab === 'archived' ? archived.length : tab === 'sessions' ? sessions.length : money.length;
  const pages = Math.max(1, Math.ceil(total / PAGE));

  return (
    <>
      <CounsellingTabs />
      <header className="page__head page__head--row page__head--line no-print">
        <div>
          <h1 className="h1">{L('الأرشيف', 'Archive')}</h1>
          <p className="muted">{L('لا شيء يُحذف: السجلات بتتأرشف والجلسات بتتلغي والدفعات بتتلغي، وكلها محفوظة هنا مع تصدير وطباعة.',
                                   'Nothing is deleted: records are archived, sessions are cancelled and payments are voided - all kept here, with export and print.')}</p>
        </div>
        <span className="row" style={{ gap: 6 }}>
          <button className="btn btn--ghost btn--small" onClick={exportCsv}>{L('CSV', 'CSV')}</button>
          <button className="btn btn--ghost btn--small" onClick={printPage}>{L('طباعة', 'Print')}</button>
        </span>
      </header>

      <div className="tabs no-print" role="tablist">
        {([['archived', 'المؤرشف', 'Archived'], ['sessions', 'جلسات ملغية', 'Cancelled sessions'], ['money', 'حركة ملغية', 'Voided money']] as [Tab, string, string][])
          .map(([k, a, e]) => (
            <button key={k} role="tab" aria-selected={tab === k} className={`tabs__item${tab === k ? ' active' : ''}`} onClick={() => setTab(k)}>{L(a, e)}</button>
          ))}
      </div>

      <PrintHead title={title} subtitle={subtitle} />

      {msg && <Notice kind={msg.kind}>{msg.text}</Notice>}
      {(error || data?.loadError) && <Notice kind="error">{error || data?.loadError}</Notice>}

      {tab === 'archived' && (!allowed ? (
        <Notice kind="info">{L('الأرشيف مقفول على الحسابات اللي معاها صلاحية الأرشفة في المركز. صلاحية حسابك مش شاملة الأرشفة.',
                                'The archive is only open to accounts that carry the centre archive permission. Yours does not include it.')}</Notice>
      ) : !rows ? <Empty>{L('بنجهّز الأرشيف…', 'Loading the archive…')}</Empty> : archived.length === 0 ? <Empty>{L('الأرشيف فاضي', 'The archive is empty')}</Empty> : (
        <div className="card card--flush">
          <div className="card-bar no-print">
            <SearchBox value={q} onChange={setQ} placeholder={L('ابحث بالاسم', 'Search by name')} />
            <button className="btn btn--ghost btn--small" disabled={busy} onClick={async () => { setBusy(true); await loadArchived(); setBusy(false); }}>
              {L('تحديث', 'Refresh')}</button>
          </div>
          <table className="table">
            <thead><tr><th>{L('النوع', 'Kind')}</th><th>{L('الاسم', 'Name')}</th><th>{L('تاريخ الأرشفة', 'Archived')}</th><th className="no-print" /></tr></thead>
            <tbody>
              {archived.slice((page - 1) * PAGE, page * PAGE).map((r) => (
                <tr key={r.id}>
                  <td>{r.kind === 'beneficiaries' ? L('مستفيد', 'Beneficiary') : L('مشير', 'Counsellor')}</td>
                  <td>{r.full_name}</td>
                  <td><bdi className="mono">{f.dateTime(r.archived_at)}</bdi></td>
                  <td className="row no-print" style={{ justifyContent: 'flex-end' }}>
                    <button className="btn btn--ghost btn--small" disabled={busy} onClick={async () => {
                      const x = await callCns('cns_archive', { p_kind: r.kind, p_id: r.id, p_archived: false });
                      setMsg(answerNotice(x, ar));
                      if (x.ok) await loadArchived();
                    }}>{L('استعادة', 'Restore')}</button>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
          <div className="no-print"><Pager page={page} pages={pages} onPage={setPage} total={archived.length} /></div>
        </div>
      ))}

      {tab === 'sessions' && (
        <div className="card card--flush">
          <div className="card-bar no-print"><PeriodBar period={period} /><SearchBox value={q} onChange={setQ} placeholder={L('ابحث بالاسم', 'Search by name')} /></div>
          {loading && !data ? <div className="pad"><Spinner /></div> : sessions.length === 0 ? <Empty>{L('مفيش جلسات ملغية في المدة دي', 'No cancelled sessions in this period')}</Empty> : (
            <>
              <table className="table">
                <thead><tr><th>{L('التاريخ', 'Date')}</th><th>{L('المستفيد', 'Beneficiary')}</th><th className="hide-sm">{L('المشير', 'Counsellor')}</th>
                  <th>{L('الحالة', 'Status')}</th><th className="hide-sm">{L('المبلغ', 'Money')}</th><th className="hide-sm">{L('السبب', 'Reason')}</th></tr></thead>
                <tbody>
                  {sessions.slice((page - 1) * PAGE, page * PAGE).map((s) => {
                    const st = statusOf(s.status);
                    return (
                      <tr key={s.booking_id}>
                        <td><bdi className="mono">{f.dateTime(s.starts_at)}</bdi></td>
                        <td>{s.beneficiary_name}<span className="muted small"><bdi className="mono">{s.beneficiary_phone ?? ''}</bdi></span></td>
                        <td className="hide-sm">{s.therapist_name}</td>
                        <td><Chip tone={st.tone as never}>{ar ? st.ar : st.en}</Chip></td>
                        <td className="hide-sm">{s.amount_due == null ? '—' : f.money(s.amount_due)}{Number(s.paid) > 0 && <span className="muted small">{L('مدفوع', 'paid')} {f.money(s.paid)}</span>}</td>
                        <td className="hide-sm muted small">{s.cancel_reason ?? '—'}</td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
              <div className="no-print"><Pager page={page} pages={pages} onPage={setPage} total={sessions.length} /></div>
            </>
          )}
        </div>
      )}

      {tab === 'money' && (
        <div className="card card--flush">
          <div className="card-bar no-print"><PeriodBar period={period} /><SearchBox value={q} onChange={setQ} placeholder={L('ابحث بالبند أو الاسم', 'Search by category or name')} /></div>
          {loading && !data ? <div className="pad"><Spinner /></div> : money.length === 0 ? <Empty>{L('مفيش حركة ملغية في المدة دي', 'No voided entries in this period')}</Empty> : (
            <>
              <table className="table">
                <thead><tr><th>{L('التاريخ', 'Date')}</th><th>{L('النوع', 'In/out')}</th><th>{L('البند', 'Category')}</th><th>{L('المبلغ', 'Amount')}</th>
                  <th className="hide-sm">{L('الطريقة', 'Method')}</th><th className="hide-sm">{L('رقم الإيصال', 'Receipt')}</th></tr></thead>
                <tbody>
                  {money.slice((page - 1) * PAGE, page * PAGE).map((m) => (
                    <tr key={m.ledger_id} className="row--voided">
                      <td className="muted small">{f.date(m.entry_date)}</td>
                      <td><Chip tone={m.cash_flow_type_id === 1 ? 'green' : 'red'}>{m.cash_flow_type_id === 1 ? L('داخل', 'In') : L('خارج', 'Out')}</Chip></td>
                      <td>{m.category_name}</td>
                      <td>{f.money(m.amount)}</td>
                      <td className="hide-sm">{m.payment_method}</td>
                      <td className="hide-sm mono">{m.receipt_number}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
              <div className="no-print"><Pager page={page} pages={pages} onPage={setPage} total={money.length} /></div>
            </>
          )}
        </div>
      )}
    </>
  );
}

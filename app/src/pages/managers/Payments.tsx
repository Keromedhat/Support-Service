import { useState } from 'react';
import { useNavigate, useSearchParams } from 'react-router-dom';
import { supabase } from '../../lib/supabase';
import { itemName, likeText, rows, todayISO, useData, useFormat, useLoad } from '../../lib/data';
import { useI18n } from '../../lib/i18n';
import { Chip, Empty, Field, Notice, SearchBox, SelectField, Spinner, Stat } from '../../components/ui';
import { Money, type CashRow } from '../../components/money';
import { exportCashSheet } from './cashExport';
import { HubTabs, HUB } from '../../components/hub';

export type ReceiptRow = CashRow & {
  is_voided: boolean; void_reason: string | null; voided_at: string | null; voided_by: string | null; modified_at: string | null;
  person_name: string | null; person_code: string | null; edits_count: number; last_edited_at: string | null;
  responsible_staff_id: number; segment: string | null;
};

function monthStart(iso: string) { return `${iso.slice(0, 8)}01`; }

/** Managers: every receipt of every department. Filters are kept in the address. */
export function Payments() {
  const { t, lang } = useI18n();
  const f = useFormat();
  const nav = useNavigate();
  const { list, setting } = useData();
  const today = todayISO(setting('TimeZone', 'Africa/Cairo'));
  const [sp, setSp] = useSearchParams();
  const from = sp.get('from') ?? monthStart(today);
  const to = sp.get('to') ?? today;
  const dept = sp.get('dept') ?? '';
  const flow = sp.get('flow') ?? '';
  const method = sp.get('method') ?? '';
  const q = sp.get('q') ?? '';
  const voided = sp.get('voided') === '1';
  const [exporting, setExporting] = useState(false);
  const [exportMsg, setExportMsg] = useState<{ kind: 'success' | 'error'; text: string } | null>(null);

  /** Every receipt from "From" to "To" (and the department, if one is chosen) in the columns of the old cash sheet. */
  async function exportSheet() {
    setExporting(true); setExportMsg(null);
    try {
      const n = await exportCashSheet({ from, to, departmentId: dept ? Number(dept) : null,
        methods: list('payment_methods', false), departments: list('departments', false), segments: list('segment_types', false) });
      setExportMsg({ kind: 'success', text: n === 0 ? t('cashXlsEmpty') : t('cashXlsDone', { n }) });
    } catch (e) {
      setExportMsg({ kind: 'error', text: String((e as { message?: string })?.message ?? e) });
    } finally {
      setExporting(false);
    }
  }

  function set(k: string, v: string) {
    const n = new URLSearchParams(sp);
    if (v) n.set(k, v); else n.delete(k);
    setSp(n, { replace: true });
  }

  const { data, loading, error } = useLoad(async () => {
    let query = supabase.from('receipts').select('*').gte('entry_date', from).lte('entry_date', to);
    if (dept) query = query.eq('department_id', Number(dept));
    if (flow) query = query.eq('cash_flow_type_id', Number(flow));
    if (method) query = query.eq('payment_method_id', Number(method));
    if (!voided) query = query.eq('is_voided', false);
    if (q.trim()) {
      const s = likeText(q);
      query = query.or(`receipt_number.ilike.${s},counterparty_name.ilike.${s},content_name.ilike.${s},level3_name.ilike.${s}`);
    }
    return rows<ReceiptRow[]>(await query.order('entry_date', { ascending: false }).order('ledger_entry_id', { ascending: false }).limit(500));
  }, [from, to, dept, flow, method, q, voided]);

  const live = (data ?? []).filter((r) => !r.is_voided);
  const totalIn = live.filter((r) => r.cash_flow_type_id === 1).reduce((a, r) => a + Number(r.amount), 0);
  const totalOut = live.filter((r) => r.cash_flow_type_id === 2).reduce((a, r) => a + Number(r.amount), 0);

  return (
    <>
      <HubTabs items={HUB.money} label="paymentsTab" />
      <header className="page__head page__head--row">
        <div>
          <h1 className="h1">{t('paymentsTitle')}</h1>
          <p className="muted">{t('paymentsHint')}</p>
        </div>
        <div className="action-with-hint">
          <button className="btn btn--primary" disabled={exporting} onClick={exportSheet}>{exporting ? t('cashXlsBusy') : t('cashXlsButton')}</button>
          <span className="small muted">{t('cashXlsHint', { from: f.date(from), to: f.date(to) })}</span>
        </div>
      </header>
      {exportMsg && <Notice kind={exportMsg.kind}>{exportMsg.text}</Notice>}

      <div className="toolbar">
        <SearchBox value={q} onChange={(v) => set('q', v)} placeholder={t('searchReceipts')} />
        <label className="check"><input type="checkbox" checked={voided} onChange={(e) => set('voided', e.target.checked ? '1' : '')} /> {t('showVoided')}</label>
      </div>
      <div className="filters">
        <Field label={t('fromDate')} type="date" value={from} max={to} onChange={(e) => e.target.value && set('from', e.target.value)} />
        <Field label={t('toDate')} type="date" value={to} min={from} onChange={(e) => e.target.value && set('to', e.target.value)} />
        <SelectField label={t('department')} value={dept} onChange={(e) => set('dept', e.target.value)} placeholder={t('allDepartments')}
                     options={list('departments', false).map((x): [number, string] => [x.id, itemName(x, lang)])} />
        <SelectField label={t('direction')} value={flow} onChange={(e) => set('flow', e.target.value)} placeholder={t('inAndOut')}
                     options={[[1, t('moneyIn')], [2, t('moneyOut')]]} />
        <SelectField label={t('paymentMethod')} value={method} onChange={(e) => set('method', e.target.value)} placeholder={t('allMethods')}
                     options={list('payment_methods', false).map((x): [number, string] => [x.id, itemName(x, lang)])} />
      </div>

      <div className="stats">
        <Stat label={t('moneyInTotal')} value={f.money(totalIn)} tone="green" />
        <Stat label={t('moneyOutTotal')} value={f.money(totalOut)} tone={totalOut > 0 ? 'red' : undefined} />
        <Stat label={t('netOfPeriod')} value={f.money(totalIn - totalOut)} />
        <Stat label={t('receiptsCount')} value={live.length} />
      </div>

      {error && <Notice kind="error">{error}</Notice>}
      <div className="card card--flush">
        {loading && !data ? <div className="pad"><Spinner /></div> : (data ?? []).length === 0 ? <Empty>{t('noReceipts')}</Empty> : (
          <table className="table">
            <thead>
              <tr><th>{t('date')}</th><th>{t('receiptNumber')}</th><th>{t('forWhat')}</th><th className="hide-sm">{t('counterparty')}</th>
                  <th className="hide-sm">{t('department')}</th><th className="hide-sm">{t('paymentMethod')}</th><th className="num">{t('amount')}</th></tr>
            </thead>
            <tbody>
              {data!.map((r) => (
                <tr key={r.ledger_entry_id} className={`table__link${r.is_voided ? ' row--voided' : ''}`} onClick={() => nav(`/managers/payments/${r.ledger_entry_id}`)}>
                  <td>{f.date(r.entry_date)}</td>
                  <td className="mono">
                    {r.receipt_number}
                    {r.edits_count > 0 && <> <Chip tone="amber">{t('editedN', { n: r.edits_count })}</Chip></>}
                    {r.is_voided && <> <Chip tone="grey">{t('voided')}</Chip></>}
                  </td>
                  <td>{r.round_id ? `${r.content_name} · ${t('roundN', { n: r.round_number ?? '' })}` : r.level3_name}<div className="muted small">{r.level1_name}</div></td>
                  <td className="hide-sm">{r.counterparty_name ?? '—'}</td>
                  <td className="hide-sm">{r.department}</td>
                  <td className="hide-sm">{r.payment_method}</td>
                  <td className="num"><Money amount={r.amount} flow={r.cash_flow_type_id} /></td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>
      {(data?.length ?? 0) >= 500 && <p className="muted small">{t('first500')}</p>}
    </>
  );
}

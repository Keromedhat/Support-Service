import { useState } from 'react';
import { Notice, Spinner } from '../../components/ui';
import { useAsk } from '../../components/prompt';
import { todayISO } from '../../lib/data';
import { callCns, CounsellingTabs, useL } from './common';

type Row = { id: string; full_name: string; earned: number; earned_period: number; paid: number; paid_period: number; balance: number; missing: number; attended_period: number; no_show_period: number };

/** Counsellor settlements: what each counsellor earned, what was paid, and the balance - the centre's own rule refuses to overpay. */
export function Settlements() {
  const { L, f } = useL();
  const ask = useAsk();
  const today = todayISO();
  const [from, setFrom] = useState(today.slice(0, 8) + '01');
  const [to, setTo] = useState(today);
  const [rows, setRows] = useState<Row[] | null>(null);
  const [unlinked, setUnlinked] = useState({ count: 0, amount: 0 });
  const [msg, setMsg] = useState<{ kind: 'error' | 'success'; text: string } | null>(null);
  const [busy, setBusy] = useState(false);

  const load = async () => {
    setBusy(true); setMsg(null);
    const r = await callCns('cns_settlement_overview', { p_from: from, p_to: to });
    setBusy(false);
    // the centre's settlement overview returns the rows themselves; only ok:false is a refusal
    if (r.ok === false) { setMsg({ kind: 'error', text: String(r.msg ?? '') }); return; }
    setRows((r.counselors as Row[]) ?? []);
    setUnlinked({ count: Number(r.unlinked_count ?? 0), amount: Number(r.unlinked_amount ?? 0) });
  };

  const pay = async (row: Row) => {
    const v = await ask({
      title: L(`المبلغ المطلوب صرفه لـ ${row.full_name} (المتاح ${row.balance})`, `Amount to pay ${row.full_name} (available ${row.balance})`),
      label: L('المبلغ', 'Amount'), type: 'number', min: 1, max: Number(row.balance), defaultValue: String(row.balance),
      confirm: L('صرف', 'Pay'),
    });
    if (!v) return;
    const r = await callCns('cns_settlement_add', { p_therapist_id: row.id, p_amount: Number(v), p_method: 'cash', p_spent_on: today, p_note: null });
    setMsg({ kind: r.ok ? 'success' : 'error', text: String(r.msg ?? '') });
    if (r.ok) await load();
  };

  return (
    <>
      <CounsellingTabs />
      <header className="page__head">
        <h1 className="h1">{L('تسويات المشيرين', 'Counsellor settlements')}</h1>
        <p className="muted">{L('المستحق والمدفوع والفرق لكل مشير. قاعدة المركز بترفض أي صرف أكبر من المستحق.',
                                 'Earned, paid and the balance for each counsellor. The centre rule refuses any payment above what was earned.')}</p>
      </header>

      <div className="card pad">
        <div className="row">
          <label className="field"><span className="field__label">{L('من', 'From')}</span>
            <input className="field__input" type="date" value={from} onChange={(e) => setFrom(e.target.value)} /></label>
          <label className="field"><span className="field__label">{L('إلى', 'To')}</span>
            <input className="field__input" type="date" value={to} onChange={(e) => setTo(e.target.value)} /></label>
          <button className="btn btn--primary btn--small" onClick={load} disabled={busy}>{L('اعرض', 'Show')}</button>
        </div>
        {unlinked.count > 0 && <Notice kind="info">{L(`${unlinked.count} مصروف مدفوعات مشيرين غير مربوط بمشير (${unlinked.amount}).`,
                                                      `${unlinked.count} counsellor-payment expense(s) are not linked to a counsellor (${unlinked.amount}).`)}</Notice>}
      </div>

      {msg && <Notice kind={msg.kind}>{msg.text}</Notice>}
      {busy && <Spinner />}

      {rows && (
        <div className="card card--flush">
          <table className="table">
            <thead><tr><th>{L('المشير', 'Counsellor')}</th><th>{L('المستحق', 'Earned')}</th><th>{L('المدفوع', 'Paid')}</th>
                       <th>{L('الفرق', 'Balance')}</th><th className="hide-sm">{L('حضر', 'Attended')}</th><th className="hide-sm">{L('لم يحضر', 'No-show')}</th><th /></tr></thead>
            <tbody>
              {rows.map((r) => (
                <tr key={r.id}>
                  <td><b>{r.full_name}</b>{r.missing > 0 && <span className="muted small">{L(`${r.missing} جلسة بدون نسبة`, `${r.missing} session(s) without a share`)}</span>}</td>
                  <td>{f.money(r.earned)}</td>
                  <td>{f.money(r.paid)}</td>
                  <td className="strong">{f.money(r.balance)}</td>
                  <td className="hide-sm">{r.attended_period}</td>
                  <td className="hide-sm">{r.no_show_period}</td>
                  <td className="row" style={{ justifyContent: 'flex-end' }}>
                    <button className="btn btn--ghost btn--small" disabled={r.balance <= 0} onClick={() => pay(r)}>{L('صرف', 'Pay')}</button>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </>
  );
}

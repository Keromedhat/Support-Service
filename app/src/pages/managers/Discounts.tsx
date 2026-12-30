import { useMemo, useState } from 'react';
import { supabase } from '../../lib/supabase';
import { rows, useFormat, useLoad } from '../../lib/data';
import { useI18n } from '../../lib/i18n';
import { Chip, Empty, Notice, SearchBox, Spinner } from '../../components/ui';
import { useAsk } from '../../components/prompt';
import { HubTabs, HUB } from '../../components/hub';

type Req = {
  request_id: number; department: string; status: string; client_name: string; item_description: string | null;
  enrollment_id: number | null; counselling_booking_id: string | null; original_price: number; requested_price: number;
  discount_amount: number; reason: string | null; requested_at: string; requested_by: string | null;
  decided_by_email: string | null; decided_by: string | null; decided_at: string | null; decision_note: string | null;
};

/**
 * Managers: the discount requests waiting for a decision. A receptionist asks for a lower price on an
 * enrollment; the manager approves or rejects it here, and the approved discount is what the client owes.
 */
export function Discounts() {
  const { t } = useI18n();
  const ask = useAsk();
  const f = useFormat();
  const [q, setQ] = useState('');
  const [status, setStatus] = useState<'Pending' | 'Approved' | 'Rejected' | 'all'>('Pending');
  const [busy, setBusy] = useState(0);
  const [msg, setMsg] = useState<{ kind: 'success' | 'error'; text: string } | null>(null);

  const { data, loading, error, reload } = useLoad(async () => ({
    rows: rows<Req[]>(await supabase.from('discount_requests').select('*').order('requested_at', { ascending: false }).limit(500)),
  }), []);

  const list = useMemo(() => (data?.rows ?? [])
    .filter((r) => (status === 'all' ? true : r.status === status))
    .filter((r) => !q.trim() || `${r.client_name} ${r.item_description ?? ''} ${r.reason ?? ''}`.toLowerCase().includes(q.trim().toLowerCase())),
    [data, q, status]);

  async function decide(r: Req, decision: 'Approved' | 'Rejected') {
    const note = await ask({ title: t('decisionNotePrompt'), multiline: true });
    if (note == null) return;
    setBusy(r.request_id); setMsg(null);
    const { data: res, error: err } = await supabase.rpc('discount_decide', {
      p_request_id: r.request_id, p_decision: decision, p_decision_note: note || null,
    });
    setBusy(0);
    if (err) return setMsg({ kind: 'error', text: err.message });
    const out = res as { ok?: boolean; msg?: string; code?: string };
    if (out?.ok === false) return setMsg({ kind: 'error', text: t((out.code ?? 'error') as never) || out.msg || '' });
    setMsg({ kind: 'success', text: decision === 'Approved' ? t('discountApproved') : t('discountRejected') });
    await reload();
  }

  return (
    <>
      <HubTabs items={HUB.money} label="paymentsTab" />
      <header className="page__head page__head--row page__head--line">
        <div>
          <h1 className="h1">{t('discountRequests')}</h1>
          <p className="muted">{t('discountRequestsHint')}</p>
        </div>
        <select className="field__input field__select" style={{ maxWidth: 200 }} value={status}
                onChange={(e) => setStatus(e.target.value as typeof status)}>
          <option value="Pending">{t('statusPending')}</option>
          <option value="Approved">{t('statusApproved')}</option>
          <option value="Rejected">{t('statusRejected')}</option>
          <option value="all">{t('allStatuses')}</option>
        </select>
      </header>

      {error && <Notice kind="error">{error}</Notice>}
      {msg && <Notice kind={msg.kind}>{msg.text}</Notice>}

      <div className="card card--flush">
        <div className="card-bar">
          <SearchBox value={q} onChange={setQ} placeholder={t('search')} />
        </div>
        {loading && !data ? <div className="pad"><Spinner /></div> : list.length === 0 ? <Empty>{t('noDiscountRequests')}</Empty> : (
          <table className="table">
            <thead>
              <tr>
                <th>{t('client')}</th>
                <th className="hide-sm">{t('department')}</th>
                <th>{t('priceNow')}</th>
                <th>{t('requestedPrice')}</th>
                <th className="hide-sm">{t('reason')}</th>
                <th className="hide-sm">{t('requestedBy')}</th>
                <th>{t('status')}</th>
                <th />
              </tr>
            </thead>
            <tbody>
              {list.map((r) => (
                <tr key={r.request_id}>
                  <td>{r.client_name}<span className="muted small">{r.item_description ?? ''}</span></td>
                  <td className="hide-sm">{r.department}</td>
                  <td>{f.money(r.original_price)}</td>
                  <td><b>{f.money(r.requested_price)}</b><span className="muted small">{t('discount')} {f.money(r.discount_amount)}</span></td>
                  <td className="hide-sm muted small">{r.reason ?? '—'}</td>
                  <td className="hide-sm muted small">{r.requested_by ?? '—'}<span>{f.dateTime(r.requested_at)}</span></td>
                  <td>
                    <Chip tone={r.status === 'Approved' ? 'green' : r.status === 'Rejected' ? 'red' : 'amber'}>
                      {r.status === 'Approved' ? t('statusApproved') : r.status === 'Rejected' ? t('statusRejected') : t('statusPending')}
                    </Chip>
                    {r.decided_by && <span className="muted small">{r.decided_by} · {f.dateTime(r.decided_at)}</span>}
                  </td>
                  <td className="row" style={{ justifyContent: 'flex-end' }}>
                    {r.status === 'Pending' && <>
                      <button className="btn btn--primary btn--small" disabled={busy === r.request_id} onClick={() => decide(r, 'Approved')}>{t('approve')}</button>
                      <button className="btn btn--ghost btn--small" disabled={busy === r.request_id} onClick={() => decide(r, 'Rejected')}>{t('reject')}</button>
                    </>}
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

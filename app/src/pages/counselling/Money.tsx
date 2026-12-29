import { useState } from 'react';
import { callRule, supabase } from '../../lib/supabase';
import { itemName, todayISO, useData, useLoad } from '../../lib/data';
import { Chip, Drawer, Empty, Field, Notice, SelectField, Spinner, TextAreaField } from '../../components/ui';
import { useAsk } from '../../components/prompt';
import { answerNotice, callCns, CounsellingTabs, downloadCsv, PeriodBar, printBlock, uploadProof, useL, usePeriod, type CnsMoney, type Msg } from './common';
import { cnsErrorText } from '../../lib/cnsErrors';
import { buildMoneyXlsx } from './moneyExport';
import { SessionRecord } from './SessionRecord';
import { shortLabels, withoutRoot } from '../../lib/categoryPath';

type Tab = 'session' | 'ledger' | 'expenses' | 'donations' | 'accounts';
type Account = { account_id: string; name: string; type: string; balance: number | null };
type Expense = { expense_id: string; category: string; amount: number; spent_on: string; method: string; description: string | null; receipt_file_path: string | null; voided_at: string | null; account_name: string; is_settlement: boolean; counsellor_name: string | null };
type ExpenseCategory = { category_id: number; full_path: string; level1_name: string; level2_name: string; level3_name: string };
type CatRow = { category_id: number; full_path: string };
type Donation = { donation_id: string; amount: number; donor_name: string | null; method: string; received_at: string; note: string | null; proof_file_path: string | null; voided_at: string | null; remaining: number };

const SOURCE_KIND: Record<string, string> = {
  payments: 'payment', donations: 'donation', expenses: 'expense', account_transfers: 'transfer', donation_allocations: 'allocation',
};

/** The counselling cash: what came in, what went out, donations, transfers between the two boxes,
 *  the balances, and the voids - every one through the centre's own finance functions. */
export function Money() {
  const { L, ar, f, lang } = useL();
  const { list, setting } = useData();
  const ask = useAsk();
  // a session is the first thing recorded here now that the Sessions screen has left the menu
  const [tab, setTab] = useState<Tab>('session');
  const [busy, setBusy] = useState(false);
  const [msg, setMsg] = useState<Msg>(null);
  const [proof, setProof] = useState('');
  // which way a new entry on the book goes: 1 money in, 2 money out, null the drawer is closed
  const [entry, setEntry] = useState<1 | 2 | null>(null);
  const period = usePeriod(30);
  const [expense, setExpense] = useState({ category: '', amount: '', method: 'cash', description: '', spent_on: todayISO() });
  const [donation, setDonation] = useState({ amount: '', method: 'cash', donor: '', note: '' });
  const [transfer, setTransfer] = useState({ from: '', to: '', amount: '', note: '' });
  const [alloc, setAlloc] = useState({ donation: '', booking: '', amount: '' });

  const { data, loading, error, reload } = useLoad(async () => {
    const [ledger, expenses, donations, accounts, sessions, categories, income] = await Promise.all([
      supabase.from('cns_money').select('*').gte('entry_date', period.from).lte('entry_date', period.to).order('entry_date', { ascending: false }).limit(1000),
      supabase.from('cns_expenses').select('*').gte('spent_on', period.from).lte('spent_on', period.to).order('spent_on', { ascending: false }).limit(500),
      supabase.from('cns_donations').select('*').gte('received_at', `${period.from}T00:00:00`).lte('received_at', `${period.to}T23:59:59`).order('received_at', { ascending: false }).limit(500),
      supabase.from('cns_accounts').select('*').order('name'),
      supabase.from('cns_sessions').select('booking_id,beneficiary_name,starts_at,amount_due,remaining').eq('status', 'attended').order('starts_at', { ascending: false }).limit(200),
      supabase.from('cns_expense_categories').select('*').order('full_path'),
      supabase.from('cns_income_categories').select('*').order('full_path'),
    ]);
    return {
      ledger: (ledger.data as CnsMoney[]) ?? [], expenses: (expenses.data as Expense[]) ?? [],
      donations: (donations.data as Donation[]) ?? [], accounts: (accounts.data as Account[]) ?? [],
      sessions: (sessions.data as { booking_id: string; beneficiary_name: string; starts_at: string; amount_due: number | null; remaining: number | null }[]) ?? [],
      categories: (categories.data as ExpenseCategory[]) ?? [],
      // the income items arrive with merge_90; until that SQL is run the money-in form says so instead of failing
      income: (income.data as CatRow[]) ?? [],
      loadError: ledger.error?.message ?? expenses.error?.message ?? donations.error?.message ?? categories.error?.message ?? '',
    };
  }, [period.from, period.to]);

  const run = async (name: string, args: Record<string, unknown>) => {
    setBusy(true);
    const r = await callCns(name, args);
    setBusy(false);
    const n = answerNotice(r, ar);
    setMsg(n);
    if (r.ok) await reload();
    return r;
  };
  const voidIt = async (kind: string, id: string) => {
    const reason = await ask({ title: L('سبب الإلغاء', 'Reason to void'), label: L('السبب', 'Reason'), multiline: true });
    if (reason == null) return;
    await run('cns_void', { p_kind: kind, p_id: id, p_reason: reason || 'إلغاء' });
  };
  /** A row typed on this screen has no payment, donation or expense behind it: it is voided as a ledger row. */
  const voidDirect = async (id: number) => {
    const reason = await ask({ title: L('سبب الإلغاء', 'Reason to void'), label: L('السبب', 'Reason'), multiline: true });
    if (reason == null) return;
    setBusy(true);
    const r = await callRule('ledger_void', { p_ledger_entry_id: id, p_void_reason: reason || 'إلغاء' });
    setBusy(false);
    setMsg(answerNotice(r, ar));
    if (r.ok) await reload();
  };

  // the expense items read as their own names: the branch they all share is left out of the label
  const expenseLabels = shortLabels((data?.categories ?? []).map((c) => c.full_path));

  const totalIn = (data?.ledger ?? []).filter((l) => l.cash_flow_type_id === 1 && !l.is_voided).reduce((s, l) => s + Number(l.amount), 0);
  const totalOut = (data?.ledger ?? []).filter((l) => l.cash_flow_type_id === 2 && !l.is_voided).reduce((s, l) => s + Number(l.amount), 0);

  return (
    <>
      <CounsellingTabs />
      <header className="page__head page__head--row page__head--line">
        <div>
          <h1 className="h1">{L('حسابات', 'Accounts')}</h1>
          <p className="muted">{L('الحركة اليومية، المصروفات، التبرعات، والتحويل بين الخزنة والبنك - كله من قواعد المركز نفسها.',
                                   'The daily book, expenses, donations and transfers between cash and bank - all through the centre rules.')}</p>
        </div>
      </header>

      <section className="cns-summary">
        <h3>{L('ملخص الفترة', 'Period summary')}</h3>
        <div className="cns-summary__tiles">
          <div className="cns-tile cns-tile--in"><span>{L('داخل', 'In')}</span><b>{f.money(totalIn)}</b></div>
          <div className="cns-tile cns-tile--out"><span>{L('خارج', 'Out')}</span><b>{f.money(totalOut)}</b></div>
          <div className="cns-tile cns-tile--net"><span>{L('الصافي', 'Net')}</span><b>{f.money(totalIn - totalOut)}</b></div>
        </div>
      </section>

      {(error || data?.loadError) && <Notice kind="error">{error || data?.loadError}</Notice>}
      {msg && <Notice kind={msg.kind}>{msg.text}</Notice>}

      {/* the counselling theme hides the section strip (the sidebar carries those), so the screen's own
          tabs use the pill style - otherwise the book, the expenses and the accounts are unreachable */}
      <div className="tabs-pill" role="tablist" style={{ marginBottom: 12 }}>
        {([['session', 'جلسة', 'Session'], ['ledger', 'الحركة', 'The book'], ['expenses', 'المصروفات', 'Expenses'], ['donations', 'التبرعات', 'Donations'], ['accounts', 'الخزنة والبنك', 'Cash and bank']] as [Tab, string, string][])
          .map(([k, a, e]) => (
            <button key={k} role="tab" aria-selected={tab === k} className={tab === k ? 'is-on' : ''} onClick={() => setTab(k)}>{L(a, e)}</button>
          ))}
      </div>

      {tab === 'session' && (
        <SessionRecord onSaved={(m) => { setMsg(m); void reload(); }} />
      )}

      {tab === 'ledger' && (
        <div className="card card--flush">
          <div className="card-bar" style={{ flexWrap: 'wrap', gap: 8 }}>
            <PeriodBar period={period} />
            <span className="row" style={{ marginInlineStart: 'auto', gap: 6 }}>
              <button className="btn btn--primary btn--small" onClick={() => setEntry(1)}>+ {L('دخل', 'Money in')}</button>
              <button className="btn btn--danger-ghost btn--small" onClick={() => setEntry(2)}>− {L('خارج', 'Money out')}</button>
              <button className="btn btn--ghost btn--small" onClick={() => downloadCsv(`counselling-cash-${period.from}.csv`,
                [L('التاريخ', 'Date'), L('النوع', 'In/out'), L('البند', 'Category'), L('المبلغ', 'Amount'), L('الطريقة', 'Method'), L('الاسم', 'Name'), L('ملاحظات', 'Notes'), L('ملغي', 'Voided')],
                (data?.ledger ?? []).map((l) => [l.entry_date, l.cash_flow_type_id === 1 ? 'داخل' : 'خارج', l.category_name, l.amount, l.payment_method, l.counterparty_name ?? '', l.notes ?? '', l.is_voided ? 'نعم' : '']))}>
                {L('CSV', 'CSV')}</button>
              <button className="btn btn--primary btn--small" disabled={(data?.ledger ?? []).length === 0}
                      onClick={() => {
                        const blob = buildMoneyXlsx({ lines: data?.ledger ?? [], from: period.from, to: period.to, ar, org: setting('OrgName', '') });
                        const a = document.createElement('a');
                        a.href = URL.createObjectURL(blob);
                        a.download = `counselling-money-${period.from}-${period.to}.xlsx`;
                        document.body.appendChild(a); a.click(); a.remove();
                        setTimeout(() => URL.revokeObjectURL(a.href), 4000);
                      }}>{L('Excel', 'Excel')}</button>
              <button className="btn btn--ghost btn--small" onClick={() => printBlock(L('حسابات', 'Accounts'))}>{L('طباعة', 'Print')}</button>
            </span>
          </div>
          {loading && !data ? <div className="pad"><Spinner /></div> : (data?.ledger ?? []).length === 0 ? <Empty>{L('مفيش حركة في المدة دي', 'No entries in this period')}</Empty> : (
            <table className="table">
              <thead><tr><th>{L('التاريخ', 'Date')}</th><th>{L('النوع', 'In/out')}</th><th>{L('البند', 'Category')}</th><th>{L('المبلغ', 'Amount')}</th>
                <th className="hide-sm">{L('الطريقة', 'Method')}</th><th className="hide-sm">{L('الاسم', 'Name')}</th><th /></tr></thead>
              <tbody>
                {data!.ledger.map((l) => (
                  <tr key={l.ledger_id} className={l.is_voided ? 'row--voided' : undefined}>
                    <td className="muted small">{f.date(l.entry_date)}</td>
                    <td><Chip tone={l.cash_flow_type_id === 1 ? 'green' : 'red'}>{l.cash_flow_type_id === 1 ? L('داخل', 'In') : L('خارج', 'Out')}</Chip></td>
                    <td>{l.category_name}</td>
                    <td>{f.money(l.amount)}</td>
                    <td className="hide-sm">{l.payment_method}</td>
                    <td className="hide-sm muted small">{l.counterparty_name ?? '—'}</td>
                    <td className="row" style={{ justifyContent: 'flex-end' }}>
                      {!l.is_voided && l.source_table && SOURCE_KIND[l.source_table] && (
                        <button className="btn btn--ghost btn--small" disabled={busy}
                                onClick={() => voidIt(SOURCE_KIND[l.source_table!], String((l as unknown as { source_id: string }).source_id))}>
                          {L('إلغاء', 'Void')}</button>
                      )}
                      {/* an entry typed on this screen has no source row behind it: it is voided as a ledger row */}
                      {!l.is_voided && !l.source_table && (
                        <button className="btn btn--ghost btn--small" disabled={busy} onClick={() => voidDirect(l.ledger_id)}>
                          {L('إلغاء', 'Void')}</button>
                      )}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
        </div>
      )}

      {tab === 'expenses' && (
        <div className="card card--flush">
          <div className="card-bar"><PeriodBar period={period} /></div>
          <div className="pad">
            <h3 className="h3">{L('مصروف جديد', 'A new expense')}</h3>
            <div className="grid2">
              <label className="field"><span className="field__label">{L('البند', 'Category')}</span>
                <select className="field__input field__select" required value={expense.category} onChange={(e) => setExpense({ ...expense, category: e.target.value })}>
                  <option value="">{L('اختار بند المصروف', 'Choose an expense item')}</option>
                  {(data?.categories ?? []).map((c, i) => <option key={c.category_id} value={c.full_path}>{expenseLabels[i]}</option>)}
                </select></label>
              <label className="field"><span className="field__label">{L('المبلغ', 'Amount')}</span>
                <input className="field__input" inputMode="decimal" value={expense.amount} onChange={(e) => setExpense({ ...expense, amount: e.target.value })} /></label>
              <label className="field"><span className="field__label">{L('الطريقة', 'Method')}</span>
                <select className="field__input field__select" value={expense.method} onChange={(e) => setExpense({ ...expense, method: e.target.value })}>
                  <option value="cash">{L('كاش', 'Cash')}</option><option value="transfer">{L('تحويل', 'Transfer')}</option>
                </select></label>
              <label className="field"><span className="field__label">{L('التاريخ', 'Date')}</span>
                <input className="field__input" type="date" value={expense.spent_on} onChange={(e) => setExpense({ ...expense, spent_on: e.target.value })} /></label>
              <label className="field"><span className="field__label">{L('الوصف', 'Description')}</span>
                <input className="field__input" value={expense.description} onChange={(e) => setExpense({ ...expense, description: e.target.value })} /></label>
              <label className="field"><span className="field__label">{L('صورة الإيصال', 'Receipt')}</span>
                <input className="field__input" type="file" accept="image/*,.pdf"
                       onChange={async (e) => { const fl = e.target.files?.[0]; if (!fl) return; const up = await uploadProof(fl); if (up.error) setMsg({ kind: 'error', text: up.error }); else { setProof(up.path!); setMsg({ kind: 'success', text: L('اترفع الإيصال.', 'Receipt uploaded.') }); } }} /></label>
            </div>
            <div className="row" style={{ justifyContent: 'flex-end' }}>
              <button className="btn btn--primary btn--small" disabled={busy || !expense.category || !Number(expense.amount)}
                      onClick={async () => { await run('cns_expense_add', { p_category: expense.category, p_amount: Number(expense.amount), p_method: expense.method, p_description: expense.description || null, p_receipt_path: proof || null, p_spent_on: expense.spent_on }); setExpense({ ...expense, amount: '', description: '' }); setProof(''); }}>
                {L('سجّل المصروف', 'Record the expense')}</button>
            </div>
          </div>
          {loading && !data ? <div className="pad"><Spinner /></div> : (data?.expenses ?? []).length === 0 ? <Empty>{L('مفيش مصروفات', 'No expenses')}</Empty> : (
            <table className="table">
              <thead><tr><th>{L('التاريخ', 'Date')}</th><th>{L('البند', 'Category')}</th><th>{L('المبلغ', 'Amount')}</th><th className="hide-sm">{L('الوصف', 'Description')}</th><th className="hide-sm">{L('المصدر', 'From')}</th><th /></tr></thead>
              <tbody>
                {data!.expenses.map((x) => (
                  <tr key={x.expense_id} className={x.voided_at ? 'row--voided' : undefined}>
                    <td className="muted small">{f.date(x.spent_on)}</td><td>{x.category}{x.is_settlement && <Chip tone="blue">{L('تسوية', 'Settlement')}</Chip>}</td>
                    <td>{f.money(x.amount)}</td><td className="hide-sm muted small">{x.description ?? '—'}</td>
                    <td className="hide-sm muted small">{x.counsellor_name ?? x.account_name}</td>
                    <td className="row" style={{ justifyContent: 'flex-end' }}>
                      {!x.voided_at && <button className="btn btn--ghost btn--small" disabled={busy} onClick={() => voidIt('expense', x.expense_id)}>{L('إلغاء', 'Void')}</button>}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
        </div>
      )}

      {tab === 'donations' && (
        <div className="card card--flush">
          <div className="card-bar"><PeriodBar period={period} /></div>
          <div className="pad">
            <h3 className="h3">{L('تبرع جديد', 'A new donation')}</h3>
            <div className="grid2">
              <label className="field"><span className="field__label">{L('المبلغ', 'Amount')}</span>
                <input className="field__input" inputMode="decimal" value={donation.amount} onChange={(e) => setDonation({ ...donation, amount: e.target.value })} /></label>
              <label className="field"><span className="field__label">{L('الطريقة', 'Method')}</span>
                <select className="field__input field__select" value={donation.method} onChange={(e) => setDonation({ ...donation, method: e.target.value })}>
                  <option value="cash">{L('كاش', 'Cash')}</option><option value="transfer">{L('تحويل', 'Transfer')}</option>
                </select></label>
              <label className="field"><span className="field__label">{L('اسم المتبرع', 'Donor')}</span>
                <input className="field__input" value={donation.donor} onChange={(e) => setDonation({ ...donation, donor: e.target.value })} /></label>
              <label className="field"><span className="field__label">{L('إثبات التحويل', 'Proof')}</span>
                <input className="field__input" type="file" accept="image/*,.pdf"
                       onChange={async (e) => { const fl = e.target.files?.[0]; if (!fl) return; const up = await uploadProof(fl); if (up.error) setMsg({ kind: 'error', text: up.error }); else setProof(up.path!); }} /></label>
            </div>
            <div className="row" style={{ justifyContent: 'flex-end' }}>
              <button className="btn btn--primary btn--small" disabled={busy || !Number(donation.amount)}
                      onClick={async () => { await run('cns_donation_add', { p_amount: Number(donation.amount), p_method: donation.method, p_donor: donation.donor || null, p_proof_path: proof || null, p_note: donation.note || null }); setDonation({ amount: '', method: 'cash', donor: '', note: '' }); setProof(''); }}>
                {L('سجّل التبرع', 'Record the donation')}</button>
            </div>
          </div>
          {loading && !data ? <div className="pad"><Spinner /></div> : (data?.donations ?? []).length === 0 ? <Empty>{L('مفيش تبرعات', 'No donations')}</Empty> : (
            <table className="table">
              <thead><tr><th>{L('التاريخ', 'Date')}</th><th>{L('المتبرع', 'Donor')}</th><th>{L('المبلغ', 'Amount')}</th><th>{L('المتبقي', 'Remaining')}</th><th className="hide-sm">{L('الطريقة', 'Method')}</th><th /></tr></thead>
              <tbody>
                {data!.donations.map((d) => (
                  <tr key={d.donation_id} className={d.voided_at ? 'row--voided' : undefined}>
                    <td className="muted small">{f.date(d.received_at)}</td><td>{d.donor_name ?? '—'}</td>
                    <td>{f.money(d.amount)}</td><td>{f.money(d.remaining)}</td><td className="hide-sm">{d.method}</td>
                    <td className="row" style={{ justifyContent: 'flex-end' }}>
                      {!d.voided_at && <>
                        <button className="btn btn--ghost btn--small" disabled={busy}
                                onClick={() => setAlloc({ donation: d.donation_id, booking: alloc.booking, amount: String(d.remaining) })}>{L('خصّص لجلسة', 'Allocate')}</button>
                        <button className="btn btn--ghost btn--small" disabled={busy} onClick={() => voidIt('donation', d.donation_id)}>{L('إلغاء', 'Void')}</button>
                      </>}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
          {alloc.donation && (
            <div className="pad">
              <h3 className="h3">{L('تخصيص تبرع لجلسة', 'Allocate the donation to a session')}</h3>
              <div className="grid2">
                <label className="field"><span className="field__label">{L('الجلسة', 'Session')}</span>
                  <select className="field__input field__select" value={alloc.booking} onChange={(e) => setAlloc({ ...alloc, booking: e.target.value })}>
                    <option value="">{L('اختر', 'Choose')}</option>
                    {(data?.sessions ?? []).map((s) => (
                      <option key={s.booking_id} value={s.booking_id}>{s.beneficiary_name} — {f.dateTime(s.starts_at)} ({f.money(s.remaining)})</option>
                    ))}
                  </select></label>
                <label className="field"><span className="field__label">{L('المبلغ', 'Amount')}</span>
                  <input className="field__input" inputMode="decimal" value={alloc.amount} onChange={(e) => setAlloc({ ...alloc, amount: e.target.value })} /></label>
              </div>
              <div className="row" style={{ justifyContent: 'flex-end', gap: 6 }}>
                <button className="btn btn--ghost btn--small" onClick={() => setAlloc({ donation: '', booking: '', amount: '' })}>{L('إلغاء', 'Cancel')}</button>
                <button className="btn btn--primary btn--small" disabled={busy || !alloc.booking || !Number(alloc.amount)}
                        onClick={async () => { await run('cns_allocate_donation', { p_donation_id: alloc.donation, p_booking_id: alloc.booking, p_amount: Number(alloc.amount) }); setAlloc({ donation: '', booking: '', amount: '' }); }}>
                  {L('خصّص', 'Allocate')}</button>
              </div>
            </div>
          )}
        </div>
      )}

      {tab === 'accounts' && (
        <div className="card card--flush">
          <div className="card-bar"><span className="muted small">{L('الرصيد الحالي لكل حساب', 'The current balance of each account')}</span></div>
          {loading && !data ? <div className="pad"><Spinner /></div> : (
            <table className="table">
              <thead><tr><th>{L('الحساب', 'Account')}</th><th>{L('النوع', 'Type')}</th><th>{L('الرصيد', 'Balance')}</th></tr></thead>
              <tbody>
                {(data?.accounts ?? []).map((a) => (
                  <tr key={a.account_id}><td>{a.name}</td>
                    <td>{a.type === 'cash' ? L('خزنة', 'Cash box') : L('بنك', 'Bank')}</td>
                    <td><b>{f.money(a.balance)}</b></td></tr>
                ))}
              </tbody>
            </table>
          )}
          <div className="pad">
            <h3 className="h3">{L('تحويل بين الخزنة والبنك', 'Transfer between cash and bank')}</h3>
            <div className="grid2">
              <label className="field"><span className="field__label">{L('من', 'From')}</span>
                <select className="field__input field__select" value={transfer.from} onChange={(e) => setTransfer({ ...transfer, from: e.target.value })}>
                  <option value="">{L('اختر', 'Choose')}</option>
                  {(data?.accounts ?? []).map((a) => <option key={a.account_id} value={a.account_id}>{a.name} ({f.money(a.balance)})</option>)}
                </select></label>
              <label className="field"><span className="field__label">{L('إلى', 'To')}</span>
                <select className="field__input field__select" value={transfer.to} onChange={(e) => setTransfer({ ...transfer, to: e.target.value })}>
                  <option value="">{L('اختر', 'Choose')}</option>
                  {(data?.accounts ?? []).map((a) => <option key={a.account_id} value={a.account_id}>{a.name} ({f.money(a.balance)})</option>)}
                </select></label>
              <label className="field"><span className="field__label">{L('المبلغ', 'Amount')}</span>
                <input className="field__input" inputMode="decimal" value={transfer.amount} onChange={(e) => setTransfer({ ...transfer, amount: e.target.value })} /></label>
              <label className="field"><span className="field__label">{L('ملاحظة', 'Note')}</span>
                <input className="field__input" value={transfer.note} onChange={(e) => setTransfer({ ...transfer, note: e.target.value })} /></label>
            </div>
            <div className="row" style={{ justifyContent: 'flex-end' }}>
              <button className="btn btn--primary btn--small" disabled={busy || !transfer.from || !transfer.to || !Number(transfer.amount)}
                      onClick={async () => { await run('cns_transfer_add', { p_from_account: transfer.from, p_to_account: transfer.to, p_amount: Number(transfer.amount), p_note: transfer.note || null }); setTransfer({ from: '', to: '', amount: '', note: '' }); }}>
                {L('حوّل', 'Transfer')}</button>
            </div>
            <p className="muted small">{cnsErrorText('INSUFFICIENT_FUNDS', null, ar)}</p>
          </div>
        </div>
      )}

      {entry && (
        <MoneyEntryForm flow={entry}
                        categories={entry === 1 ? (data?.income ?? []) : (data?.categories ?? [])}
                        methods={list('payment_methods').map((x): [number, string] => [x.id, itemName(x, lang)])}
                        onClose={() => setEntry(null)}
                        onSaved={(m) => { setMsg(m); void reload(); }} />
      )}
    </>
  );
}

type Flow = 1 | 2;

/** Money in or money out typed straight on the counselling book - the same door the courses cash book
 *  uses (ledger_create on department 2), so both sides land in one ledger under the centre's rules.
 *  The receipt number is required by the centre rule, and it is unique per direction. */
function MoneyEntryForm({ flow, categories, methods, onClose, onSaved }: {
  flow: Flow; categories: CatRow[]; methods: [number, string][];
  onClose: () => void; onSaved: (msg: Msg) => void;
}) {
  const { L, ar } = useL();
  const [category, setCategory] = useState('');
  const [amount, setAmount] = useState('');
  const [method, setMethod] = useState(String(methods[0]?.[0] ?? 1));
  const [receipt, setReceipt] = useState('');
  const [date, setDate] = useState(todayISO());
  const [who, setWho] = useState('');
  const [notes, setNotes] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const labels = shortLabels(categories.map((c) => c.full_path));

  const submit = async () => {
    if (!category) return setError(L('اختار البند', 'Choose the item'));
    if (!Number(amount) || Number(amount) <= 0) return setError(L('اكتب مبلغ أكبر من صفر', 'Write an amount above zero'));
    if (!receipt.trim()) return setError(L('رقم الإيصال مطلوب', 'The receipt number is required'));
    if (!date) return setError(L('التاريخ مطلوب', 'The date is required'));
    setError(''); setBusy(true);
    const r = await callRule('ledger_create', {
      p_category_id: Number(category), p_amount: Number(amount), p_payment_method_id: Number(method),
      p_receipt_number: receipt.trim(), p_entry_date: date, p_department_id: 2,
      p_round_id: null, p_counterparty_name: who.trim() || null, p_notes: notes.trim() || null,
    });
    setBusy(false);
    if (!r.ok) return setError(cnsErrorText(String(r.code ?? ''), String(r.msg ?? ''), ar));
    onSaved({ kind: 'success', text: String(r.msg ?? L('اتسجلت الحركة.', 'Entry recorded.')) });
    onClose();
  };

  return (
    <Drawer title={flow === 1 ? L('دخل جديد', 'Money in') : L('خارج جديد', 'Money out')}
            subtitle={flow === 1
              ? L('فلوس داخلة مش مرتبطة بجلسة أو تبرع. دفع جلسة بيتسجل من صفحة الجلسات.',
                  'Money in that is not a session payment or a donation. A session payment is taken on the Sessions screen.')
              : L('مصروف بدون صورة إيصال. لو عندك صورة، سجّله من تبويب المصروفات.',
                  'An expense without a receipt photo. If you have a photo, record it from the Expenses tab.')}
            onClose={onClose}>
      {error && <Notice kind="error">{error}</Notice>}
      {categories.length === 0 && (
        <Notice kind="info">{L('مفيش بنود متاحة للقسم ده. شغّل ملف merge_90 على الداتابيز الأول.',
                                  'No items are available for this department yet. Run the merge_90 SQL file on the database first.')}</Notice>
      )}
      <SelectField label={L('البند', 'Item') + ' *'} value={category} placeholder={L('اختار', 'Choose')}
                   options={categories.map((c, i): [number, string] => [c.category_id, labels[i]])}
                   onChange={(e) => setCategory(e.target.value)} />
      <div className="grid2">
        <Field label={L('المبلغ', 'Amount') + ' *'} value={amount} onChange={(e) => setAmount(e.target.value)} inputMode="decimal" dir="ltr" required autoFocus />
        <SelectField label={L('الطريقة', 'Method') + ' *'} value={method} onChange={(e) => setMethod(e.target.value)} options={methods} />
      </div>
      <div className="grid2">
        <Field label={L('رقم الإيصال', 'Receipt number') + ' *'} value={receipt} onChange={(e) => setReceipt(e.target.value)} dir="ltr" required />
        <Field label={L('التاريخ', 'Date') + ' *'} type="date" value={date} max={todayISO()} onChange={(e) => setDate(e.target.value)} required />
      </div>
      <Field label={flow === 1 ? L('جاي من مين', 'Received from') : L('مدفوع لمين', 'Paid to')} value={who} onChange={(e) => setWho(e.target.value)} />
      <TextAreaField label={L('ملاحظات', 'Notes')} value={notes} onChange={(e) => setNotes(e.target.value)} rows={2} />
      <div className="row" style={{ justifyContent: 'flex-end', gap: 6, marginTop: 12 }}>
        <button className="btn btn--primary" disabled={busy || categories.length === 0} onClick={submit}>
          {busy ? L('بيتسجل…', 'Saving…') : L('سجّل الحركة', 'Record it')}</button>
        <button className="btn btn--ghost" onClick={onClose}>{L('إلغاء', 'Cancel')}</button>
      </div>
    </Drawer>
  );
}

import { useState } from 'react';
import { supabase } from '../lib/supabase';
import { rows, useFormat, useLoad } from '../lib/data';
import { useI18n, type TextKey } from '../lib/i18n';
import { Spinner } from './ui';

export type EditRow = {
  edit_id: number; ledger_entry_id: number; edited_at: string; edited_by: string | null; reason: string;
  changes: { field: string; old: string | null; new: string | null }[];
};

const fieldKey: Record<string, TextKey> = {
  amount: 'amount', entry_date: 'date', payment_method: 'paymentMethod', receipt_number: 'receiptNumber',
  counterparty_name: 'counterparty', notes: 'notes',
};

/** The edits of some receipts, by receipt id (for the "i" buttons). */
export function useEdits(ids: number[]) {
  const key = ids.join(',');
  return useLoad(async () => {
    if (ids.length === 0) return {} as Record<number, EditRow[]>;
    const list = rows<EditRow[]>(await supabase.from('ledger_edits').select('*').in('ledger_entry_id', ids).order('edited_at', { ascending: false }));
    const map: Record<number, EditRow[]> = {};
    for (const e of list) (map[e.ledger_entry_id] ??= []).push(e);
    return map;
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [key]);
}

/** A small "i" beside an edited receipt (or one field of it). Click = the log in a popup. */
export function EditInfo({ edits, field }: { edits: EditRow[] | undefined; field?: string }) {
  const { t } = useI18n();
  const [open, setOpen] = useState(false);
  const shown = (edits ?? []).filter((e) => !field || e.changes.some((c) => c.field === field));
  if (shown.length === 0) return null;
  return (
    <>
      <button type="button" className="info-dot" title={t('editedSeeLog')} aria-label={t('editedSeeLog')}
              onClick={(e) => { e.stopPropagation(); setOpen(true); }}>i</button>
      {open && <EditLogPopup edits={shown} field={field} onClose={() => setOpen(false)} />}
    </>
  );
}

export function EditLogPopup({ edits, field, onClose }: { edits: EditRow[]; field?: string; onClose: () => void }) {
  const { t } = useI18n();
  const f = useFormat();
  const show = (fieldName: string, v: string | null) =>
    v == null || v === '' ? '—' : fieldName === 'amount' ? f.money(v) : fieldName === 'entry_date' ? f.date(v) : v;
  return (
    <div className="popover" role="dialog" aria-modal="true" aria-label={t('editLog')} onClick={(e) => { e.stopPropagation(); onClose(); }}
         onKeyDown={(e) => { if (e.key === 'Escape') onClose(); }}>
      <div className="popover__box" onClick={(e) => e.stopPropagation()}>
        <div className="row spread">
          <h2 className="h3">{t('editLog')}</h2>
          <button type="button" className="drawer__close" onClick={onClose} aria-label={t('close')} autoFocus>×</button>
        </div>
        <ul className="edit-log">
          {edits.map((e) => (
            <li key={e.edit_id}>
              <div className="muted small">{f.dateTime(e.edited_at)} · {e.edited_by ?? '—'}</div>
              {e.changes.filter((c) => !field || c.field === field).map((c) => (
                <div key={c.field} className="edit-log__change">
                  <strong>{fieldKey[c.field] ? t(fieldKey[c.field]) : c.field}:</strong>
                  <span className="edit-log__old">{show(c.field, c.old)}</span>
                  <span className="flip">→</span>
                  <span>{show(c.field, c.new)}</span>
                </div>
              ))}
              <div className="small"><span className="muted">{t('reason')}:</span> {e.reason}</div>
            </li>
          ))}
        </ul>
      </div>
    </div>
  );
}

/** A receipt as read from the cash book views. */
export type CashRow = {
  ledger_entry_id: number; entry_date: string; department_id: number; department: string; cash_flow: string; cash_flow_type_id: number;
  amount: number; signed_amount: number; level0_name: string; level1_name: string; level2_name: string; level3_name: string; full_path: string;
  category_id: number; payment_method_id: number; payment_method: string; receipt_number: string; counterparty_name: string | null;
  counterparty_person_id: number | null; responsible_staff: string; round_id: number | null; content_name: string | null; round_number: number | null;
  enrollment_id: number | null; counselling_session_id: number | null; notes: string | null; created_at: string; created_by: string | null;
};

/** Signed money: green for money in, red for money out. */
export function Money({ amount, flow }: { amount: number; flow: number }) {
  const f = useFormat();
  return <span className={flow === 1 ? 'money-in' : 'money-out'}>{flow === 1 ? '+' : '−'}{f.money(amount)}</span>;
}


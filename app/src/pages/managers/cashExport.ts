import { fetchAll } from './dash/charts';
import { downloadXlsx, type Cell } from '../../lib/xlsx';

/** A row of api.department_cash_book (managers only; voided receipts are not in it). */
type LedgerRow = {
  ledger_entry_id: number; entry_date: string; department_id: number; department: string; cash_flow_type_id: number; amount: number;
  level0_name: string | null; level1_name: string | null; level2_name: string | null; level3_name: string | null;
  payment_method_id: number | null; payment_method: string | null; receipt_number: string | null; counterparty_name: string | null;
  responsible_staff: string | null; segment: string | null; notes: string | null;
};
type Item = { id: number; name: string; name_ar: string | null };

/** The columns of the owner's Excel cash sheet ("El mosanda cash management"), same order, same Arabic titles.
 *  One extra column at the end: the department (the old sheets were one file per department). */
const HEADER = [
  'اسم الخادم', 'البند العام', 'البند الإجمالى', 'البند', 'تصنيف البند',
  'رقم إيصال الإيداع', 'وصل من السيد', 'قيمة الإيداع',
  'رقم إيصال السحب', 'قيمة السحب', 'وصل الي السيد',
  'طريقة الدفع', 'التاريخ', 'ملاحظات', 'segment', 'القسم',
];

/** A receipt number made of digits only is written as a number (as in the old sheets); anything else as text. */
const receipt = (v: string | null): Cell => (v && /^\d{1,15}$/.test(v) ? Number(v) : v);

/** Downloads every receipt between two dates (both included), oldest first, as the owner's cash sheet. */
export async function exportCashSheet(opts: {
  from: string; to: string; departmentId: number | null;
  methods: Item[]; departments: Item[]; segments: Item[];
}): Promise<number> {
  const { from, to, departmentId } = opts;
  const data = await fetchAll<LedgerRow>('department_cash_book', (q) => {
    let x = q.gte('entry_date', from).lte('entry_date', to);
    if (departmentId) x = x.eq('department_id', departmentId);
    return x.order('entry_date').order('ledger_entry_id');
  });

  // the Arabic names of the lists (the screen may be in English; the sheet is always Arabic)
  const ar = (list: Item[], id: number | null, fallback: string | null) => list.find((i) => i.id === id)?.name_ar ?? fallback ?? '';
  const segAr = (name: string | null) => (name ? opts.segments.find((s) => s.name === name)?.name_ar ?? name : '');

  const rows: Cell[][] = data.map((r) => {
    const isIn = r.cash_flow_type_id === 1;
    return [
      r.responsible_staff, r.level0_name, r.level1_name, r.level2_name, r.level3_name,
      isIn ? receipt(r.receipt_number) : null, isIn ? r.counterparty_name : null, isIn ? Number(r.amount) : null,
      isIn ? null : receipt(r.receipt_number), isIn ? null : Number(r.amount), isIn ? null : r.counterparty_name,
      ar(opts.methods, r.payment_method_id, r.payment_method), { date: r.entry_date }, r.notes, segAr(r.segment),
      ar(opts.departments, r.department_id, r.department),
    ];
  });

  const dept = departmentId ? ` ${ar(opts.departments, departmentId, '')}` : '';
  downloadXlsx(`Cash sheet${dept} ${from} to ${to}`, 'Cash', HEADER, rows, true);
  return rows.length;
}

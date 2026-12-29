/**
 * The counselling cash as an Excel file: what came in and what went out together, over the period
 * chosen on the screen. Three sheets - the figures, every single movement, and the total per item -
 * so the file can be read at a glance and still be summed line by line.
 */
import { buildXlsxBlob, type Sheet } from '../../lib/xlsx';

export type MoneyLine = {
  entry_date: string; cash_flow_type_id: number; category_name: string; amount: number;
  payment_method: string; counterparty_name: string | null; notes: string | null; is_voided: boolean;
};

export type MoneyPack = { lines: MoneyLine[]; from: string; to: string; ar: boolean; org?: string };

const num = (v: unknown) => {
  const n = Number(v ?? 0);
  return Number.isFinite(n) ? n : 0;
};

function labels(ar: boolean) {
  const t = (a: string, e: string) => (ar ? a : e);
  return {
    summary: t('ملخص', 'Summary'),
    movements: t('الحركة', 'Movements'),
    byItem: t('حسب البند', 'By item'),
    title: t('خزينة الاستشارات', 'Counselling cash'),
    org: t('المركز', 'Centre'),
    period: t('المدة', 'Period'),
    generated: t('اتعمل في', 'Generated'),
    moneyIn: t('الداخل', 'Money in'),
    moneyOut: t('الخارج', 'Money out'),
    net: t('الصافي', 'Net'),
    count: t('عدد الحركات', 'Movements'),
    inCount: t('عدد حركات الداخل', 'Money-in entries'),
    outCount: t('عدد حركات الخارج', 'Money-out entries'),
    voided: t('ملغية', 'Voided'),
    voidedCount: t('عدد الملغي', 'Voided entries'),
    date: t('التاريخ', 'Date'),
    direction: t('النوع', 'In / out'),
    inWord: t('داخل', 'In'),
    outWord: t('خارج', 'Out'),
    item: t('البند', 'Item'),
    amount: t('المبلغ', 'Amount'),
    signed: t('بالإشارة', 'Signed'),
    method: t('الطريقة', 'Method'),
    name: t('الاسم', 'Name'),
    notes: t('ملاحظات', 'Notes'),
    isVoided: t('ملغي', 'Voided'),
    yes: t('نعم', 'Yes'),
    no: t('لا', 'No'),
    total: t('الإجمالي', 'Total'),
    footer: t('الأرقام من خزينة المركز، بنفس قواعد المركز. الحركة الملغية لا تدخل في الإجمالي.',
              'Figures from the centre cash book, under the centre rules. Voided entries are not counted.'),
  };
}

/** The workbook: the figures, every movement of the period, and the total per item. */
export function buildMoneySheets(pack: MoneyPack): Sheet[] {
  const L = labels(pack.ar);
  const live = pack.lines.filter((l) => !l.is_voided);
  const inTotal = live.filter((l) => l.cash_flow_type_id === 1).reduce((s, l) => s + num(l.amount), 0);
  const outTotal = live.filter((l) => l.cash_flow_type_id === 2).reduce((s, l) => s + num(l.amount), 0);

  const summary: Sheet = {
    name: L.summary,
    header: [L.item, L.total],
    data: [
      ...(pack.org ? [[L.org, pack.org] as (string | number)[]] : []),
      [L.period, `${pack.from} → ${pack.to}`],
      [L.generated, new Date().toISOString().slice(0, 16).replace('T', ' ')],
      [L.moneyIn, inTotal],
      [L.moneyOut, outTotal],
      [L.net, inTotal - outTotal],
      [L.count, live.length],
      [L.inCount, live.filter((l) => l.cash_flow_type_id === 1).length],
      [L.outCount, live.filter((l) => l.cash_flow_type_id === 2).length],
      [L.voidedCount, pack.lines.length - live.length],
      [L.footer, ''],
    ],
  };

  const movements: Sheet = {
    name: L.movements,
    header: [L.date, L.direction, L.item, L.amount, L.signed, L.method, L.name, L.notes, L.isVoided],
    data: pack.lines.map((l) => [
      { date: l.entry_date },
      l.cash_flow_type_id === 1 ? L.inWord : L.outWord,
      l.category_name,
      num(l.amount),
      l.cash_flow_type_id === 1 ? num(l.amount) : -num(l.amount),
      l.payment_method,
      l.counterparty_name ?? '',
      l.notes ?? '',
      l.is_voided ? L.yes : L.no,
    ]),
  };

  // one row per item: how much came in on it, how much went out on it, and the difference
  const byItem = new Map<string, { in: number; out: number }>();
  for (const l of live) {
    const row = byItem.get(l.category_name) ?? { in: 0, out: 0 };
    if (l.cash_flow_type_id === 1) row.in += num(l.amount); else row.out += num(l.amount);
    byItem.set(l.category_name, row);
  }
  const items: Sheet = {
    name: L.byItem,
    header: [L.item, L.moneyIn, L.moneyOut, L.net],
    data: [...byItem.entries()]
      .sort((a, b) => (b[1].in + b[1].out) - (a[1].in + a[1].out))
      .map(([name, v]) => [name, v.in, v.out, v.in - v.out]),
  };

  return [summary, movements, items];
}

export function buildMoneyXlsx(pack: MoneyPack): Blob {
  return buildXlsxBlob(buildMoneySheets(pack), pack.ar);
}

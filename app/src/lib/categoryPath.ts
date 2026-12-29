/**
 * Category paths as a person reads them.
 *
 * The finance tree is stored with two English root names, "Revenue" and "Expense", and the database
 * builds the full path from them ("Expense > مصروفات المشورة > خدمات المكان > كهرباء"). On an Arabic
 * screen the root then reads as English. The names themselves stay as they are in the database - only
 * what the screen shows changes.
 */

const ROOT = /^(revenue|expense)$/i;

/** "Expense > a > b > c" -> "a > b > c". Anything that is not one of the two roots is left alone. */
export function withoutRoot(fullPath: string | null | undefined): string {
  const raw = (fullPath ?? '').trim();
  if (!raw) return '';
  const parts = raw.split('>').map((p) => p.trim()).filter(Boolean);
  if (parts.length > 1 && ROOT.test(parts[0])) return parts.slice(1).join(' > ');
  return parts.join(' > ');
}

/** The root on its own, in the screen's language: Revenue / الإيراد, Expense / المصروف. */
export function rootName(name: string | null | undefined, ar: boolean): string {
  const raw = (name ?? '').trim();
  if (/^revenue$/i.test(raw)) return ar ? 'الإيراد' : 'Revenue';
  if (/^expense$/i.test(raw)) return ar ? 'المصروف' : 'Expense';
  return raw;
}

/**
 * Labels for a list of paths, with the part every one of them shares left out: ten items that all sit
 * under the same branch read as just their own names, which is how a flat list of expense items should
 * look. The last segment is always kept.
 */
export function shortLabels(paths: (string | null | undefined)[]): string[] {
  const segs = paths.map((p) => withoutRoot(p).split(' > ').map((s) => s.trim()).filter(Boolean));
  if (segs.length === 0) return [];
  let n = Math.max(0, Math.min(...segs.map((s) => s.length)) - 1);
  for (let i = 0; i < n; i++) {
    const first = segs[0][i];
    if (!segs.every((s) => s[i] === first)) { n = i; break; }
  }
  return segs.map((s) => s.slice(n).join(' > '));
}

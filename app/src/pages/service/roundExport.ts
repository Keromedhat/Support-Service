import { supabase } from '../../lib/supabase';
import { rows } from '../../lib/data';
import { downloadXlsx, type Cell } from '../../lib/xlsx';
import { answerText, type FormAnswer } from './answers';
import type { EnrollmentRow, RoundRow } from './common';

type Person = { person_id: number; name_ar: string | null; name_en: string | null; guardian_name: string | null; contact_mobile: string | null; email: string | null;
                birth_date: string | null; age_years: number | null; gender: string | null };

/** Reads in groups (short web addresses even for big rounds). */
async function byIds<T>(view: string, columns: string, key: string, ids: number[]): Promise<T[]> {
  const out: T[] = [];
  for (let i = 0; i < ids.length; i += 150) {
    const r = await supabase.from(view).select(columns).in(key, ids.slice(i, i + 150));
    if (r.error && view === 'enrollment_answers') return out;   // before migration 18: no answers yet
    out.push(...rows<T[]>(r));
  }
  return out;
}

/** The people of a round (the list as shown) + their contact data + the answers of the online form -> Excel. No national ID. */
export async function exportRound(round: RoundRow, list: EnrollmentRow[], h: Record<string, string>, rtl: boolean) {
  const people = new Map((await byIds<Person>('person_directory', 'person_id, name_ar, name_en, guardian_name, contact_mobile, email, birth_date, age_years, gender',
                                               'person_id', [...new Set(list.map((e) => e.person_id))])).map((p) => [p.person_id, p]));
  const answers = new Map((await byIds<{ enrollment_id: number; answers: FormAnswer[] }>('enrollment_answers', 'enrollment_id, answers',
                                                                                       'enrollment_id', list.map((e) => e.enrollment_id)))
    .map((a) => [a.enrollment_id, a.answers]));
  // one column per question (first seen order)
  const questions: string[] = [];
  for (const a of answers.values()) for (const x of a) if (!questions.includes(x.question)) questions.push(x.question);

  const header = [h.n, h.code, h.nameAr, h.nameEn, h.guardian, h.mobile, h.email, h.birth, h.age, h.gender, h.status, h.applied, h.confirmed,
                  h.price, h.paid, h.balance, h.payment, ...questions];
  const day = (s: string | null) => (s ? s.slice(0, 10) : '');
  const dayTime = (s: string | null) => (s ? s.slice(0, 16).replace('T', ' ') : '');   // date + hour:minute
  const data: Cell[][] = list.map((e, i) => {
    const p = people.get(e.person_id);
    const a = answers.get(e.enrollment_id) ?? [];
    return [i + 1, e.person_code, p?.name_ar ?? '', p?.name_en ?? e.full_name, p?.guardian_name ?? '', p?.contact_mobile ?? '', p?.email ?? '', day(p?.birth_date ?? null),
            p?.age_years ?? null, p?.gender === 'F' ? h.female : p?.gender === 'M' ? h.male : '', e.cancelled_by === 'Client' ? h.byClient : e.cancelled_by === 'Service' ? h.byService : e.enrollment_status, dayTime(e.applied_at), day(e.confirmed_at),
            e.net_price, e.net_paid, e.balance_due, e.payment_status,
            ...questions.map((q) => answerText(a.find((x) => x.question === q)?.answer, h.yes, h.no))];
  });
  downloadXlsx(`${round.content_name} - ${h.round} ${round.round_number}`, `${h.round} ${round.round_number}`, header, data, rtl);
}

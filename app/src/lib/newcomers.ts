import { supabase } from './supabase';

/** "New" means a record created from the start of 2027 (the user's rule, Dec 30, 2026), in Cairo time. */
export const NEW_PEOPLE_FROM = '2027-01-01T00:00:00+02:00';

/**
 * How many beneficiaries joined from NEW_PEOPLE_FROM until now. Read-only: it counts rows of the
 * centre's beneficiaries view, so nothing is written and no report function changes.
 * A refusal from the database comes back as a null count, which the card shows as "—".
 */
export async function countNewBeneficiaries(): Promise<{ count: number | null; error: string }> {
  const r = await supabase
    .from('cns_beneficiaries')
    .select('beneficiary_id', { count: 'exact', head: true })
    .gte('created_at', NEW_PEOPLE_FROM);
  return { count: r.error ? null : (r.count ?? 0), error: r.error?.message ?? '' };
}

/**
 * The same rule on the courses line: people whose record was created from the start of 2027 and who
 * are on at least one course. Read-only, from the service part's person view.
 */
export async function countNewCoursePeople(): Promise<{ count: number | null; error: string }> {
  const r = await supabase
    .from('person_profile')
    .select('person_id', { count: 'exact', head: true })
    .gte('person_joined_at', NEW_PEOPLE_FROM)
    .gt('total_enrollments', 0);
  return { count: r.error ? null : (r.count ?? 0), error: r.error?.message ?? '' };
}

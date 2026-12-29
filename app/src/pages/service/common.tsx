import { useState } from 'react';
import { NavLink } from 'react-router-dom';
import { callRule, supabase } from '../../lib/supabase';
import { personSearch, rows, todayISO, useListText, useLoad } from '../../lib/data';
import { useI18n, type TextKey } from '../../lib/i18n';
import { useAuth } from '../../lib/auth';
import { Chip, SearchBox, Spinner, useDebounced } from '../../components/ui';

/* ---------- rows read from the api views ---------- */
export type PersonRow = {
  person_id: number; person_code: string; full_name: string; person_type: string; is_dependent: boolean;
  guardian_person_id: number | null; guardian_code: string | null; guardian_name: string | null;
  contact_mobile: string | null; email: string | null; birth_date: string | null; age_years: number | null;
  gender: string | null; is_active: boolean; created_at: string;
};

export type RoundRow = {
  round_id: number; content_id: number; content_code: string; content_name: string; content_type_id: number; content_type: string;
  segment_id: number; segment_name: string; round_number: number; round_status_id: number; round_status: string;
  leader_person_id: number | null; leader_name: string | null; start_date: string | null; end_date: string | null; price: number;
  max_capacity: number | null; sessions_count: number | null; session_duration_minutes: number | null; total_hours: number | null;
  form_choice_label: string | null; notes: string | null; total_applications: number; applied_count: number; confirmed_count: number;
  attending_count: number; graduated_count: number; cancelled_count: number; seats_left: number | null;
  expected_revenue: number; total_collected: number; total_refunded: number; outstanding_balance: number; is_active: boolean;
};

export type EnrollmentRow = {
  enrollment_id: number; person_id: number; person_code: string; full_name: string; is_dependent: boolean; round_id: number;
  content_code: string; content_name: string; content_type: string; round_number: number; start_date: string | null; end_date: string | null;
  status_id: number; enrollment_status: string; applied_at: string; confirmed_at: string | null; completed_at: string | null;
  cancelled_at: string | null; agreed_price: number; discount_amount: number; discount_reason: string | null; net_price: number;
  total_paid: number; total_refunded: number; net_paid: number; balance_due: number; payment_status: string;
  cancelled_by?: 'Client' | 'Service' | null;   // who cancelled (status 5); empty for old cancellations
};

/* ---------- who can join a round (the database checks the same) ---------- */
let lastClose = 0;
/** Rounds whose end date passed become Completed. Run before showing rounds (at most once a minute). */
export async function closeEndedRounds() {
  if (Date.now() - lastClose < 60_000) return;
  lastClose = Date.now();
  await callRule('rounds_close_ended');
}

/** Why nobody can be added to this round, or null when people can join (Open / Running, end date not passed). */
export function joinBlock(r: { round_status_id: number; end_date: string | null }, t: ReturnType<typeof useI18n>['t'], fmtDate: (d: string) => string): string | null {
  if (r.end_date && r.end_date < todayISO()) return t('roundEndedHint', { d: fmtDate(r.end_date) });
  if (r.round_status_id === 1) return t('roundPlannedHint');
  if (r.round_status_id === 4 || r.round_status_id === 5) return t('roundClosedHint');
  return null;
}

/* ---------- status labels ---------- */
type Tone = 'neutral' | 'blue' | 'green' | 'amber' | 'red' | 'grey';

const enrollmentTone: Record<number, Tone> = { 1: 'amber', 2: 'blue', 3: 'blue', 4: 'green', 5: 'red' };
const roundTone: Record<number, Tone> = { 1: 'grey', 2: 'green', 3: 'blue', 4: 'grey', 5: 'red' };
const paymentTone: Record<string, Tone> = {
  'Fully Paid': 'green', 'Partially Paid': 'amber', 'Not Paid': 'red', 'Free': 'grey',
  'Overpaid': 'amber', 'Refund Due': 'red', 'Refunded': 'grey',
};
const paymentKey: Record<string, TextKey> = {
  'Fully Paid': 'payFully', 'Partially Paid': 'payPartly', 'Not Paid': 'payNot', 'Free': 'payFree',
  'Overpaid': 'payOver', 'Refund Due': 'payRefundDue', 'Refunded': 'payRefunded',
};

export function EnrollmentStatus({ id, name, by }: { id: number; name: string; by?: string | null }) {
  const lt = useListText();
  const { t } = useI18n();
  const label = id === 5 && by === 'Client' ? t('cancelledByClient') : id === 5 && by === 'Service' ? t('cancelledByService') : lt('enrollment_statuses', name);
  return <Chip tone={enrollmentTone[id] ?? 'neutral'}>{label}</Chip>;
}

export function RoundStatus({ id, name }: { id: number; name: string }) {
  const lt = useListText();
  return <Chip tone={roundTone[id] ?? 'neutral'}>{lt('round_statuses', name)}</Chip>;
}

export function PaymentStatus({ name }: { name: string }) {
  const { t } = useI18n();
  return <Chip tone={paymentTone[name] ?? 'neutral'}>{paymentKey[name] ? t(paymentKey[name]) : name}</Chip>;
}

/** "Course - Round 2" */
export function roundTitle(r: { content_name: string; round_number: number }, t: ReturnType<typeof useI18n>['t']) {
  return `${r.content_name} · ${t('roundN', { n: r.round_number })}`;
}

/** The tabs on top of the Service part. */
export function ServiceTabs() {
  const { t } = useI18n();
  const { me } = useAuth();
  return (
    <nav className="tabs tabs--phone" aria-label={t('partService')}>
      <NavLink to="/service" end className="tabs__item">{t('homeTab')}</NavLink>
      <NavLink to="/service/dashboard" className="tabs__item">{t('navServiceDash')}</NavLink>
      <NavLink to="/service/courses" className="tabs__item">{t('coursesTitle')}</NavLink>
      <NavLink to="/service/people" className="tabs__item">{t('people')}</NavLink>
      <NavLink to="/service/applications" className="tabs__item">{t('navApplicationsService')}</NavLink>
      {me?.can_book_course && <NavLink to="/service/book" className="tabs__item">{t('navBook')}</NavLink>}
      <NavLink to="/service/cash" className="tabs__item">{t('cashTab')}</NavLink>
    </nav>
  );
}

/** Search a person by name, code or mobile, and pick one. */
export function PersonPicker({ onPick, adultsOnly = false, exclude = [], disabledIds = [], disabledHint = '' }:
  { onPick: (p: PersonRow) => void; adultsOnly?: boolean; exclude?: number[]; disabledIds?: number[]; disabledHint?: string }) {
  const { t } = useI18n();
  const [q, setQ] = useState('');
  const dq = useDebounced(q);
  const { data, loading } = useLoad(async () => {
    if (dq.trim().length < 2) return [] as PersonRow[];
    let query = supabase.from('person_directory').select('*').eq('is_active', true)
      .or(personSearch(dq)).order('full_name').limit(12);
    if (adultsOnly) query = query.eq('is_dependent', false);
    return rows<PersonRow[]>(await query);
  }, [dq, adultsOnly]);

  const list = (data ?? []).filter((p) => !exclude.includes(p.person_id));
  return (
    <div className="picker">
      <SearchBox value={q} onChange={setQ} placeholder={t('searchPerson')} autoFocus />
      {dq.trim().length >= 2 && (
        <div className="picker__list">
          {loading ? <Spinner /> : list.length === 0 ? <div className="muted small">{t('noMatches')}</div> : list.map((p) => {
            const off = disabledIds.includes(p.person_id);
            return (
              <button type="button" key={p.person_id} className="picker__item" disabled={off} onClick={() => onPick(p)}>
                <span className="picker__name">{p.full_name}{off && disabledHint && <> <Chip tone="blue">{disabledHint}</Chip></>}</span>
                <span className="muted small">{p.person_code} · <bdi>{p.contact_mobile ?? '—'}</bdi>{p.is_dependent && p.guardian_name ? ` · ${t('childOf', { name: p.guardian_name })}` : ''}</span>
              </button>
            );
          })}
        </div>
      )}
    </div>
  );
}

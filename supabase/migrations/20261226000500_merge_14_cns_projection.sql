-- =====================================================================================================
-- MERGED SYSTEM  |  migration 5: the cns schema — a READ-ONLY window on the centre's counselling data
--
-- The courses module used to keep its own counselling tables (cns.*). In the merged system the centre's
-- model is the only one: booking.bookings is the session, core.therapists is the counsellor,
-- core.beneficiaries is the client, finance.counselor_settlements is the payout.
--
-- So cns.* is now a set of VIEWS over those tables. Nothing is copied and nothing is stored twice: the
-- courses' own reporting views (cns.vw_* in the next migration) read these and show the centre's real
-- numbers. They are read-only on purpose - counselling is written through the centre's own rules only.
-- =====================================================================================================

create schema if not exists cns;

-- Counsellors ------------------------------------------------------------------------------------------
create or replace view cns.counsellors as
select  t.id                    as id,             -- the centre's therapist id (uuid)
        t.person_id             as person_id,      -- the same person id the courses use
        t.full_name             as full_name,
        t.is_active             as is_active,
        t.notes                 as notes,
        coalesce(t.created_at::date, current_date) as start_date,
        null::date              as end_date,
        t.created_at            as created_at,
        t.updated_at            as updated_at
from core.therapists t
where t.person_id is not null;

-- Price history: the centre keeps a price per session type with an effective date, plus the counsellor's
-- share. organization_pct is the rest, exactly as the courses' counselling terms meant it.
create or replace view cns.counsellor_terms as
select  p.id                                as id,
        t.person_id                         as counsellor_person_id,
        p.effective_from                    as effective_from,
        p.hourly_price                      as price,
        coalesce(t.share_percent, 100)      as counsellor_pct,
        100 - coalesce(t.share_percent, 100) as organization_pct,
        p.reason                            as notes,
        p.created_at                        as created_at,
        a.account_id                        as created_by_id
from core.therapist_prices p
join core.therapists t on t.id = p.therapist_id
left join core.admins a on a.id = p.created_by
where t.person_id is not null;

-- Sessions ---------------------------------------------------------------------------------------------
-- booking status -> the courses' session status ids (1 booked, 2 attended, 3 cancelled by client,
-- 4 cancelled by counsellor, 5 no-show, 6 rescheduled)
create or replace view cns.sessions as
select  b.id                                                        as id,
        t.person_id                                                 as counsellor_person_id,
        (b.starts_at at time zone 'Africa/Cairo')                   as start_at,
        (b.starts_at at time zone 'Africa/Cairo') + make_interval(mins => b.duration_minutes) as end_at,
        b.duration_minutes                                          as duration_minutes,
        case b.session_type when 'couple' then 2 else 1 end         as format_id,
        case when b.session_type = 'couple'              then 4      -- family
             when be.age is null                          then 3      -- adult
             when be.age < 13                             then 1      -- children
             when be.age < 20                             then 2      -- teenager
             else 3 end                                             as age_group_id,
        2                                                           as mode_id,   -- the centre works in person
        case b.status when 'held'                  then 1
                      when 'confirmed'             then 1
                      when 'attended'              then 2
                      when 'no_show'               then 5
                      when 'cancelled'             then 3
                      when 'cancelled_by_therapist' then 4
                      when 'expired'               then 3 end       as session_status_id,
        b.cancel_reason                                             as status_reason,
        null::uuid                                                  as rescheduled_to_session_id,
        coalesce(b.amount_due,
                 round(coalesce(b.hourly_price_snapshot, 0) * b.duration_minutes / 60.0, 2), 0) as price,
        coalesce(b.counselor_share_percent, t.share_percent, 100)   as counsellor_pct,
        100 - coalesce(b.counselor_share_percent, t.share_percent, 100) as organization_pct,
        0::numeric(12,2)                                            as discount_amount,
        null::text                                                  as discount_reason,
        coalesce(b.amount_due,
                 round(coalesce(b.hourly_price_snapshot, 0) * b.duration_minutes / 60.0, 2), 0) as net_price,
        null::text                                                  as booking_notes,
        b.created_at                                                as created_at,
        a.account_id                                                as created_by_id,
        -- kept for the merged screens (the centre's own columns, unchanged)
        b.beneficiary_id, b.therapist_id, b.room_id, b.status as booking_status, b.starts_at, b.ends_at
from booking.bookings b
join core.therapists t       on t.id = b.therapist_id
left join core.beneficiaries be on be.id = b.beneficiary_id
left join core.admins a      on a.id = b.created_by
where t.person_id is not null;

create or replace view cns.session_participants as
select  b.id            as id,
        b.id            as session_id,
        be.person_id    as person_id,
        true            as is_primary_client,
        b.created_at    as created_at,
        a.account_id    as created_by_id
from booking.bookings b
join core.beneficiaries be on be.id = b.beneficiary_id
left join core.admins a    on a.id = b.created_by
where be.person_id is not null;

-- Client profile = the centre's beneficiary file ---------------------------------------------------------
create or replace view cns.profiles as
select  b.id                                                    as id,
        b.person_id                                             as person_id,
        case when b.archived_at is null then 'Active' else 'Closed' end as profile_status,
        b.archived_at                                           as closed_at,
        case when b.archived_at is null then null else 'مؤرشف من شاشة المستفيدين' end as closed_reason,
        null::integer                                           as emergency_flag_id,
        null::timestamp(3)                                      as flag_changed_at,
        null::integer                                           as referral_source_id,
        b.notes                                                 as common_details,
        b.created_at                                            as created_at,
        b.updated_at                                            as modified_at,
        null::integer                                           as modified_by_id
from core.beneficiaries b
where b.person_id is not null and b.merged_into is null;

-- Profile history = the centre's audit trail, for the beneficiary table only ------------------------------
create or replace view cns.profile_events as
select  l.id                    as id,
        l.record_id::uuid       as profile_id,
        case l.action when 'INSERT' then 'Created'
                      when 'DELETE' then 'Closed'
                      else 'DetailsChanged' end                 as event_type,
        null::text              as from_value,
        null::text              as to_value,
        l.reason                as reason,
        l.created_at            as changed_at,
        a.account_id            as changed_by_id
from audit.log l
left join core.admins a on a.id = l.admin_id
where l.table_name = 'beneficiaries' and l.record_id is not null;

-- Payouts = the centre's settlements (one expense per payout, linked to the counsellor) -------------------
create or replace view cns.counsellor_payouts as
select  s.id                                as id,
        t.person_id                         as counsellor_person_id,
        e.spent_on                          as payout_date,
        e.amount                            as amount,
        case e.method when 'cash' then 1 else 2 end as payment_method_id,
        null::integer                       as ledger_entry_id,
        e.description                       as notes,
        (e.voided_at is not null)           as is_voided,
        e.void_reason                       as void_reason,
        e.created_at                        as created_at,
        a.account_id                        as created_by_id
from finance.counselor_settlements s
join finance.expenses e   on e.id = s.expense_id
join core.therapists t    on t.id = s.therapist_id
left join core.admins a   on a.id = e.paid_by
where t.person_id is not null;

-- Per-session payout: the centre pays a counsellor one amount for a period, not session by session, so
-- each payout is allocated to that counsellor's oldest unpaid attended sessions, in order, up to its amount.
-- Nothing is stored: the allocation is worked out here, so the two sides can never disagree.
create or replace view cns.payout_allocations as
with paid as (
    select p.id as payout_id, p.counsellor_person_id, p.payout_date, p.amount
    from cns.counsellor_payouts p
    where not p.is_voided
), owed as (
    select s.id as session_id, s.counsellor_person_id, s.start_at,
           round(s.net_price * s.counsellor_pct / 100.0, 2) as share
    from cns.sessions s
    where s.session_status_id = 2 and s.counsellor_pct > 0
), running as (
    select p.payout_id, o.session_id, o.share, p.amount,
           sum(o.share) over (partition by p.payout_id order by o.start_at, o.session_id) as cum
    from paid p
    join owed o on o.counsellor_person_id = p.counsellor_person_id
                and o.start_at::date <= p.payout_date
)
select  payout_id,
        session_id,
        least(share, greatest(amount - (cum - share), 0)) as amount
from running
where least(share, greatest(amount - (cum - share), 0)) > 0;

comment on schema cns is
    'Read-only projection of the centre''s counselling data for the courses reporting layer. The tables are booking.*, core.*, finance.*.';

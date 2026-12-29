-- =====================================================================================================
-- MERGED SYSTEM  |  migration 7: the counselling module's window on the api schema
--
-- The counselling screens are React screens in the same app. They talk to the api schema like every other
-- screen, and every call below is a thin door onto the CENTRE'S OWN RULE - booking.create_booking,
-- booking.cancel_booking, booking.record_attendance, finance.record_payment,
-- finance.record_counselor_settlement, core.set_record_archived - so the centre's rules (no double
-- booking, married-only, the ban after a late cancel, never overpaying a counsellor, archiving instead of
-- deleting) are the ones that decide. Nothing is re-implemented here.
-- =====================================================================================================

-- -----------------------------------------------------------------------------------------------------
-- 1. What the app is told about the signed-in account (adds the role to the courses' own api.me)
-- -----------------------------------------------------------------------------------------------------
drop view if exists api.me;
create view api.me as
select  s.id as staff_id, s.user_code, s.username, s.full_name, s.email, s.user_level_id,
        ul.level_name as user_level, ul.name_ar as user_level_ar,
        s.user_level_id = 1 as is_manager,
        s.access_role,
        ar.name_ar as access_role_ar, ar.name_en as access_role_en,
        ar.can_service, ar.can_counselling, ar.is_combined,
        s.can_use_service_app, s.can_use_counselling_app, s.must_change_password, s.last_login_at,
        (sst.fn_i_can('PagesEdit') or sst.fn_i_can('PagesPublish') or sst.fn_i_can('CoursesManage')
         or sst.fn_i_can('RoundsManage') or sst.fn_i_can('Instructor')) as can_edit_pages,
        sst.fn_i_can('Instructor') as is_instructor,
        sst.fn_i_can('PagesEdit') as can_write_pages,
        sst.fn_i_can('PagesPublish') as can_publish_pages,
        sst.fn_i_can('CoursesManage') as can_manage_courses,
        sst.fn_i_can('RoundsManage') as can_manage_rounds,
        s.person_id
from sst.support_team s
join lkp.user_levels ul on ul.id = s.user_level_id
join sst.access_roles ar on ar.code = s.access_role
where s.id = sst.fn_current_staff_id();

-- -----------------------------------------------------------------------------------------------------
-- 2. READ: the counselling screens
-- -----------------------------------------------------------------------------------------------------
create or replace view api.cns_beneficiaries as
select  b.id as beneficiary_id, b.person_id, p.person_code, b.full_name, b.age, b.age_recorded_on,
        b.is_married, b.guardian_name, b.is_active, b.archived_at, b.notes, b.created_at,
        (select ph.phone from core.beneficiary_phones ph where ph.beneficiary_id = b.id
          order by ph.is_primary desc, ph.created_at limit 1) as phone,
        (select count(*) from core.beneficiary_phones ph where ph.beneficiary_id = b.id) as phones_count,
        (select count(*) from booking.bookings bk where bk.beneficiary_id = b.id) as sessions_total,
        (select count(*) from booking.bookings bk where bk.beneficiary_id = b.id and bk.status = 'attended') as sessions_attended,
        (select max(bk.starts_at) from booking.bookings bk where bk.beneficiary_id = b.id and bk.status = 'attended') as last_attended_at,
        (select count(*) from booking.bookings bk where bk.beneficiary_id = b.id and bk.status in ('held','confirmed')
           and bk.starts_at > now()) as upcoming_count,
        (select coalesce(sum(f.remaining), 0) from finance.v_booking_funding f
          join booking.bookings bk2 on bk2.id = f.booking_id
          where bk2.beneficiary_id = b.id and bk2.status in ('confirmed','attended')) as outstanding,
        (select count(*) from booking.violations v where v.beneficiary_id = b.id and v.waived_at is null and v.ban_until > now()) > 0 as is_banned,
        (select count(*) from prg.enrollments e where e.person_id = b.person_id and e.is_active) as courses_count
from core.beneficiaries b
left join prg.persons p on p.id = b.person_id
where b.merged_into is null
  and (select sst.fn_i_can_any(array['Counselling', 'Manager']));

create or replace view api.cns_therapists as
select  t.id as therapist_id, t.person_id, p.person_code, t.full_name, t.phone, t.specialty,
        t.accepts_individual, t.accepts_couple, t.min_age, t.max_age, t.married_only,
        t.is_active, t.archived_at, t.share_percent, t.description, t.photo_path, t.notes,
        core.hourly_price_on(t.id, 'individual', current_date) as price_individual,
        core.hourly_price_on(t.id, 'couple',     current_date) as price_couple,
        (select count(*) from core.availability a where a.therapist_id = t.id and a.is_active) as slots_count,
        (select count(*) from booking.bookings bk where bk.therapist_id = t.id and bk.status = 'attended') as sessions_attended,
        (select count(*) from booking.bookings bk where bk.therapist_id = t.id and bk.status in ('held','confirmed')
           and bk.starts_at > now()) as upcoming_count
from core.therapists t
left join prg.persons p on p.id = t.person_id
where (select sst.fn_i_can_any(array['Counselling', 'Manager']));

create or replace view api.cns_sessions as
select  s.booking_id as booking_id, s.session_date, s.starts_at, s.ends_at, s.duration_minutes, s.status,
        s.session_type, s.beneficiary_id, s.beneficiary_name, s.beneficiary_age,
        s.therapist_id, s.therapist_name, s.room_name,
        s.amount_due, s.paid, s.funded, s.remaining,
        s.counselor_share_percent, s.counselor_share_amount, s.center_share_amount,
        be.person_id as beneficiary_person_id, t.person_id as therapist_person_id,
        (select ph.phone from core.beneficiary_phones ph where ph.beneficiary_id = s.beneficiary_id
          order by ph.is_primary desc, ph.created_at limit 1) as beneficiary_phone,
        b.cancel_reason, b.is_late_cancel, b.source, b.created_at
from booking.v_sessions s
join booking.bookings b on b.id = s.booking_id
join core.beneficiaries be on be.id = s.beneficiary_id
join core.therapists t on t.id = s.therapist_id
where (select sst.fn_i_can_any(array['Counselling', 'Manager']));

create or replace view api.cns_waiting as
select  w.id as waiting_id, w.beneficiary_id, be.full_name as beneficiary_name, be.age as beneficiary_age,
        w.therapist_id, t.full_name as therapist_name, w.session_type, w.kind, w.status,
        w.created_at, w.note, w.offered_at
from booking.waiting_list w
join core.beneficiaries be on be.id = w.beneficiary_id
join core.therapists t    on t.id = w.therapist_id
where (select sst.fn_i_can_any(array['Counselling', 'Manager']));

create or replace view api.cns_money as
select  l.id as ledger_id, l.entry_date, l.cash_flow_type_id, l.amount, l.payment_method_id,
        pm.method_name as payment_method, l.receipt_number, l.counterparty_name, l.notes,
        l.is_voided, l.counselling_booking_id, l.category_id, c.category_name,
        l.source_table, l.source_id, l.created_at
from fin.ledger_entries l
join lkp.payment_methods pm on pm.id = l.payment_method_id
join fin.categories c on c.id = l.category_id
where l.department_id = 2
  and (select sst.fn_i_can_any(array['Counselling', 'Manager']));

create or replace view api.cns_today as
select  s.* from api.cns_sessions s
where s.session_date = lkp.fn_today()
   or (s.status in ('held', 'confirmed') and s.starts_at >= lkp.fn_now() - interval '1 hour'
       and s.starts_at <= lkp.fn_now() + interval '7 days');

-- -----------------------------------------------------------------------------------------------------
-- 3. WRITE: every door calls the centre's own rule
-- -----------------------------------------------------------------------------------------------------
create or replace function api.cns_booking_create(
    p_beneficiary_id uuid,
    p_therapist_id   uuid,
    p_session_type   text,                 -- individual | couple
    p_starts_at      timestamptz,
    p_duration       integer default 60,
    p_override_reason text  default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_id uuid;
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    v_id := booking.create_booking(p_beneficiary_id, p_therapist_id, p_session_type::core.session_type_t,
                                   p_starts_at, p_duration, 'dashboard', p_override_reason);
    return lkp.fn_ok('Booking held for 30 minutes.', jsonb_build_object('booking_id', v_id));
exception when others then
    return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_booking_confirm(p_booking_id uuid)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    perform booking.confirm_booking(p_booking_id);       -- the centre's rule (void)
    return lkp.fn_ok('Booking confirmed.');
end $$;

create or replace function api.cns_booking_cancel(p_booking_id uuid, p_by text, p_reason text default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    return booking.cancel_booking(p_booking_id, p_by, p_reason);
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_booking_attend(p_booking_id uuid, p_attended boolean default true)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    return booking.record_attendance(p_booking_id, p_attended);
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_payment_add(
    p_booking_id uuid, p_amount numeric, p_method text, p_note text default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_id uuid;
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    v_id := finance.record_payment(p_booking_id, p_amount, p_method::finance.pay_method_t, null, p_note);
    return lkp.fn_ok('Payment recorded.', jsonb_build_object('payment_id', v_id));
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_beneficiary_create(
    p_full_name  text,
    p_phone      text default null,
    p_age        integer default null,
    p_is_married boolean default null,
    p_guardian   text default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_id uuid;
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    insert into core.beneficiaries (full_name, age, is_married, guardian_name)
    values (btrim(p_full_name), p_age, p_is_married, nullif(btrim(p_guardian), ''))
    returning id into v_id;
    if nullif(btrim(p_phone), '') is not null then
        insert into core.beneficiary_phones (beneficiary_id, phone, owner, is_primary)
        values (v_id, regexp_replace(p_phone, '[^0-9]', '', 'g'), 'self', true)
        on conflict do nothing;
    end if;
    return lkp.fn_ok('Beneficiary added.', jsonb_build_object('beneficiary_id', v_id));
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_beneficiary_update(
    p_beneficiary_id uuid,
    p_full_name      text default null,
    p_age            integer default null,
    p_is_married     boolean default null,
    p_guardian       text default null,
    p_notes          text default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    update core.beneficiaries
       set full_name   = coalesce(nullif(btrim(p_full_name), ''), full_name),
           age         = coalesce(p_age, age),
           age_recorded_on = case when p_age is not null then current_date else age_recorded_on end,
           is_married  = coalesce(p_is_married, is_married),
           guardian_name = coalesce(nullif(btrim(p_guardian), ''), guardian_name),
           notes       = coalesce(p_notes, notes)
     where id = p_beneficiary_id and merged_into is null;
    if not found then return lkp.fn_fail('not_found', 'Beneficiary not found.'); end if;
    return lkp.fn_ok('Saved.');
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_phone_add(p_beneficiary_id uuid, p_phone text, p_owner text default 'self', p_is_primary boolean default false)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    insert into core.beneficiary_phones (beneficiary_id, phone, owner, is_primary)
    values (p_beneficiary_id, regexp_replace(p_phone, '[^0-9]', '', 'g'), p_owner::core.phone_owner_t, p_is_primary);
    return lkp.fn_ok('Phone added.');
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_therapist_update(
    p_therapist_id uuid,
    p_share_percent numeric default null,
    p_is_active     boolean default null,
    p_married_only  boolean default null,
    p_min_age       integer default null,
    p_max_age       integer default null,
    p_notes         text    default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    update core.therapists
       set share_percent = coalesce(p_share_percent, share_percent),
           is_active     = coalesce(p_is_active, is_active),
           married_only  = coalesce(p_married_only, married_only),
           min_age       = coalesce(p_min_age, min_age),
           max_age       = coalesce(p_max_age, max_age),
           notes         = coalesce(p_notes, notes)
     where id = p_therapist_id;
    if not found then return lkp.fn_fail('not_found', 'Counsellor not found.'); end if;
    return lkp.fn_ok('Saved.');
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_settlement_add(
    p_therapist_id uuid, p_amount numeric, p_method text, p_spent_on date, p_note text default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_id uuid;
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    v_id := finance.record_counselor_settlement(p_therapist_id, p_amount, p_method, p_spent_on, p_note);
    return lkp.fn_ok('Settlement recorded.', jsonb_build_object('settlement_id', v_id));
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_settlement_overview(p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
    if not sst.fn_i_can_any(array['Counselling', 'Manager']) then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    return finance.counselor_settlement_overview(p_from, p_to);
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_archive(p_kind text, p_id uuid, p_archived boolean)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    perform core.set_record_archived(p_kind, p_id, p_archived);
    return lkp.fn_ok(case when p_archived then 'Archived.' else 'Restored.' end);
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_archived_list()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v jsonb;
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    select coalesce(jsonb_agg(to_jsonb(x) order by x.archived_at desc), '[]'::jsonb) into v from core.list_archived_records() x;
    return lkp.fn_ok('ok', jsonb_build_object('rows', v));
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- The old counselling booking door in the courses' api gate now books through the centre as well.
create or replace function api.session_book(
    p_client_person_id      integer,
    p_counsellor_person_id  integer,
    p_start_at              timestamp,
    p_format_id             integer,
    p_age_group_id          integer,
    p_mode_id               integer,
    p_other_participant_ids integer[] default null,
    p_duration_minutes      integer   default null,
    p_referral_source_id    integer   default null,
    p_booking_notes         text      default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_ben uuid; v_th uuid; v_id uuid;
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    select b.id into v_ben from core.beneficiaries b where b.person_id = p_client_person_id and b.merged_into is null limit 1;
    if v_ben is null then return lkp.fn_fail('client_not_registered', 'This person has no counselling file yet.'); end if;
    select t.id into v_th from core.therapists t where t.person_id = p_counsellor_person_id limit 1;
    if v_th is null then return lkp.fn_fail('counsellor_not_found', 'Counsellor not found.'); end if;
    v_id := booking.create_booking(v_ben, v_th, case when p_format_id = 2 then 'couple' else 'individual' end::core.session_type_t,
                                   (p_start_at at time zone 'Africa/Cairo'), coalesce(p_duration_minutes, 50), 'dashboard');
    return lkp.fn_ok('Booking held.', jsonb_build_object('booking_id', v_id));
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- The api schema is the only door, and only for signed-in accounts (the views and rules check the role).
grant select on all tables in schema api to authenticated;
grant execute on all functions in schema api to authenticated;

-- The courses' own rules (the category auto-fill, the receipt checks) read the cns views while a signed-in
-- account is running them. cns is not an exposed schema - the website can only reach api - so this is the
-- projection the courses' reporting needs, not a second way into counselling data.
grant usage on schema cns to authenticated, service_role;
grant select on all tables in schema cns to authenticated, service_role;

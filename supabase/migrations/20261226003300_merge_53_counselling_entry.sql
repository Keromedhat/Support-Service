-- =====================================================================================================
-- MERGED SYSTEM  |  migration 11: entering the centre's data from the app
--
-- Everything the centre needs to be filled by hand, through the same api schema:
--   a counsellor with a phone, a price list, availability, and the switch that makes them bookable;
--   a beneficiary with a phone; the waiting list (add, offer, book).
-- Each door writes the centre's own tables and respects its rules: a therapist cannot be activated without
-- a phone, a price must be a real price, availability must have the right shape for its kind, and a person
-- can only be on the waiting list once per counsellor and session type.
-- =====================================================================================================

create or replace view api.cns_locations as
select l.id as location_id, l.name, l.address, l.is_active,
       (select count(*) from core.rooms r where r.location_id = l.id and r.is_active) as rooms_count
from core.locations l
where (select sst.fn_i_can_any(array['Counselling', 'Manager']));

create or replace view api.cns_availability as
select a.id as availability_id, a.therapist_id, t.full_name as therapist_name, a.location_id, l.name as location_name,
       a.kind, a.weekday, a.on_date, a.start_time, a.end_time, a.is_active
from core.availability a
join core.therapists t on t.id = a.therapist_id
join core.locations l  on l.id = a.location_id
where (select sst.fn_i_can_any(array['Counselling', 'Manager']));

create or replace view api.cns_prices as
select p.id as price_id, p.therapist_id, t.full_name as therapist_name, p.session_type, p.hourly_price,
       p.effective_from, p.reason, p.created_at
from core.therapist_prices p
join core.therapists t on t.id = p.therapist_id
where (select sst.fn_i_can_any(array['Counselling', 'Manager']));

-- A new counsellor: the person, the therapist row, the first price for each session type, and the switch.
create or replace function api.cns_counsellor_create(
    p_full_name        text,
    p_phone            text,
    p_price_individual numeric default null,
    p_price_couple     numeric default null,
    p_share_percent    numeric default 100,
    p_accepts_couple   boolean default false,
    p_married_only     boolean default false,
    p_min_age          integer default null,
    p_max_age          integer default null,
    p_notes            text    default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_person int; v_id uuid; v_phone text := regexp_replace(coalesce(p_phone, ''), '[^0-9]', '', 'g');
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    if nullif(btrim(p_full_name), '') is null then return lkp.fn_fail('name_required', 'The name is required.'); end if;
    if v_phone = '' or length(v_phone) < 8 then return lkp.fn_fail('phone_required', 'A phone number is required (the centre messages the counsellor).'); end if;
    if exists (select 1 from core.therapists where phone = v_phone) then
        return lkp.fn_fail('phone_used', 'Another counsellor already has this phone number.');
    end if;
    if coalesce(p_share_percent, 100) < 0 or coalesce(p_share_percent, 100) > 100 then
        return lkp.fn_fail('share_invalid', 'The share must be between 0 and 100.');
    end if;

    v_person := core.fn_find_or_create_person(p_full_name, v_phone, null, null, 'Counsellor');

    insert into core.therapists (full_name, phone, specialty, accepts_individual, accepts_couple, married_only,
                                 min_age, max_age, notes, share_percent, person_id)
    values (btrim(p_full_name), v_phone, 'counseling', true, coalesce(p_accepts_couple, false),
            coalesce(p_married_only, false), p_min_age, p_max_age, nullif(btrim(p_notes), ''),
            coalesce(p_share_percent, 100), v_person)
    returning id into v_id;

    if p_price_individual is not null then
        insert into core.therapist_prices (therapist_id, session_type, hourly_price, effective_from, created_by, reason)
        values (v_id, 'individual', p_price_individual, current_date, util.current_admin_id(), 'السعر الافتتاحي');
    end if;
    if p_price_couple is not null then
        insert into core.therapist_prices (therapist_id, session_type, hourly_price, effective_from, created_by, reason)
        values (v_id, 'couple', p_price_couple, current_date, util.current_admin_id(), 'السعر الافتتاحي');
    end if;

    return lkp.fn_ok('Counsellor added.', jsonb_build_object('therapist_id', v_id, 'person_id', v_person));
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- Edit the counsellor's own row (name, phone, ages, married-only, share, notes).
create or replace function api.cns_counsellor_update(
    p_therapist_id uuid,
    p_full_name    text    default null,
    p_phone        text    default null,
    p_share_percent numeric default null,
    p_married_only boolean default null,
    p_accepts_couple boolean default null,
    p_min_age      integer default null,
    p_max_age      integer default null,
    p_notes        text    default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_phone text := nullif(regexp_replace(coalesce(p_phone, ''), '[^0-9]', '', 'g'), '');
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    if v_phone is not null and exists (select 1 from core.therapists where phone = v_phone and id <> p_therapist_id) then
        return lkp.fn_fail('phone_used', 'Another counsellor already has this phone number.');
    end if;
    update core.therapists
       set full_name      = coalesce(nullif(btrim(p_full_name), ''), full_name),
           phone          = coalesce(v_phone, phone),
           share_percent  = coalesce(p_share_percent, share_percent),
           married_only   = coalesce(p_married_only, married_only),
           accepts_couple = coalesce(p_accepts_couple, accepts_couple),
           min_age        = coalesce(p_min_age, min_age),
           max_age        = coalesce(p_max_age, max_age),
           notes          = coalesce(nullif(btrim(p_notes), ''), notes)
     where id = p_therapist_id;
    if not found then return lkp.fn_fail('not_found', 'Counsellor not found.'); end if;
    return lkp.fn_ok('Saved.');
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- Activate / deactivate: the centre refuses to activate without a phone (the constraint does it, this says so).
create or replace function api.cns_counsellor_set_active(p_therapist_id uuid, p_active boolean)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare t core.therapists%rowtype;
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    select * into t from core.therapists where id = p_therapist_id;
    if not found then return lkp.fn_fail('not_found', 'Counsellor not found.'); end if;
    if p_active then
        if t.phone is null then return lkp.fn_fail('phone_required', 'Add a phone number before activating.'); end if;
        if core.hourly_price_on(t.id, 'individual', current_date) is null
           and core.hourly_price_on(t.id, 'couple', current_date) is null then
            return lkp.fn_fail('price_required', 'Add a price before activating.');
        end if;
        if not exists (select 1 from core.availability a where a.therapist_id = t.id and a.is_active) then
            return lkp.fn_fail('availability_required', 'Add at least one working slot before activating.');
        end if;
    end if;
    update core.therapists set is_active = p_active where id = p_therapist_id;
    return lkp.fn_ok(case when p_active then 'Counsellor activated.' else 'Counsellor deactivated.' end);
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- A price with its effective date (the centre keeps the history; the newest date that has passed wins).
create or replace function api.cns_price_set(
    p_therapist_id uuid, p_session_type text, p_price numeric, p_effective_from date default null, p_reason text default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    if p_price is null or p_price < 0 then return lkp.fn_fail('price_invalid', 'The price must be zero or more.'); end if;
    insert into core.therapist_prices (therapist_id, session_type, hourly_price, effective_from, created_by, reason)
    values (p_therapist_id, p_session_type::core.session_type_t, p_price, coalesce(p_effective_from, current_date),
            util.current_admin_id(), nullif(btrim(p_reason), ''))
    on conflict (therapist_id, session_type, effective_from)
    do update set hourly_price = excluded.hourly_price, reason = excluded.reason;
    return lkp.fn_ok('Price saved.');
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- Availability: a weekly slot, or a one-off open/closed day.
create or replace function api.cns_availability_add(
    p_therapist_id uuid,
    p_location_id  uuid,
    p_kind         text,                 -- weekly | exception_open | exception_off
    p_weekday      integer default null, -- 0 = Sunday ... 6 = Saturday (weekly only)
    p_on_date      date    default null,
    p_start_time   time    default null,
    p_end_time     time    default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_id uuid;
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    if p_kind not in ('weekly', 'exception_open', 'exception_off') then return lkp.fn_fail('kind_invalid', 'Unknown kind of slot.'); end if;
    if p_kind = 'weekly' and (p_weekday is null or p_start_time is null or p_end_time is null) then
        return lkp.fn_fail('slot_incomplete', 'A weekly slot needs a weekday, a start and an end.');
    end if;
    if p_kind <> 'weekly' and p_on_date is null then return lkp.fn_fail('slot_incomplete', 'A one-off slot needs a date.'); end if;
    insert into core.availability (therapist_id, location_id, kind, weekday, on_date, start_time, end_time)
    values (p_therapist_id, p_location_id, p_kind::core.availability_kind_t,
            case when p_kind = 'weekly' then p_weekday end,
            case when p_kind <> 'weekly' then p_on_date end,
            p_start_time, p_end_time)
    returning id into v_id;
    return lkp.fn_ok('Slot added.', jsonb_build_object('availability_id', v_id));
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_availability_remove(p_availability_id uuid)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    update core.availability set is_active = false where id = p_availability_id;
    if not found then return lkp.fn_fail('not_found', 'Slot not found.'); end if;
    return lkp.fn_ok('Slot removed.');
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- The waiting list ---------------------------------------------------------------------------------
create or replace function api.cns_waiting_add(p_beneficiary_id uuid, p_therapist_id uuid, p_session_type text default 'individual')
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_id uuid;
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    v_id := booking.join_waiting_list(p_beneficiary_id, p_therapist_id, p_session_type::core.session_type_t);
    return lkp.fn_ok('Added to the waiting list.', jsonb_build_object('waiting_id', v_id));
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_waiting_set_status(p_waiting_id uuid, p_status text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    if p_status not in ('waiting', 'offered', 'booked', 'cancelled') then return lkp.fn_fail('status_invalid', 'Unknown status.'); end if;
    update booking.waiting_list
       set status = p_status::booking.waiting_status_t,
           offered_at = case when p_status = 'offered' then now() else offered_at end
     where id = p_waiting_id;
    if not found then return lkp.fn_fail('not_found', 'Waiting row not found.'); end if;
    return lkp.fn_ok('Saved.');
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- Turn a waiting row into a real booking at a chosen slot: the booking goes through the centre's own rule,
-- and the waiting row is marked booked only if that worked.
create or replace function api.cns_waiting_book(p_waiting_id uuid, p_starts_at timestamptz, p_duration integer default 60)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare w booking.waiting_list%rowtype; v_id uuid;
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    select * into w from booking.waiting_list where id = p_waiting_id and status in ('waiting', 'offered');
    if not found then return lkp.fn_fail('not_found', 'No open waiting row with this id.'); end if;

    v_id := booking.create_booking(w.beneficiary_id, w.therapist_id, w.session_type, p_starts_at,
                                   coalesce(p_duration, 60), 'dashboard', null);
    update booking.waiting_list set status = 'booked' where id = p_waiting_id;
    return lkp.fn_ok('Booked from the waiting list.', jsonb_build_object('booking_id', v_id));
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

grant select on all tables in schema api to authenticated;
grant execute on all functions in schema api to authenticated;

-- -----------------------------------------------------------------------------------------------------
-- The rest of the centre's daily actions, through the same door
-- -----------------------------------------------------------------------------------------------------

-- Move a booking to another slot (the centre re-checks the counsellor's hours and the room).
create or replace function api.cns_booking_reschedule(p_booking_id uuid, p_starts_at timestamptz, p_duration integer default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    return booking.reschedule_booking(p_booking_id, p_starts_at, p_duration, null);
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- Waive the week-long ban a late cancellation or a no-show recorded.
create or replace function api.cns_violation_waive(p_booking_id uuid, p_reason text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_violation uuid;
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    select id into v_violation from booking.violations where booking_id = p_booking_id and waived_at is null limit 1;
    if v_violation is null then return lkp.fn_fail('not_found', 'No open violation on this booking.'); end if;
    perform booking.waive_violation(v_violation, p_reason);
    return lkp.fn_ok('Violation waived.');
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- Merge a duplicate beneficiary into the right one (the centre merges, never deletes).
create or replace function api.cns_beneficiary_merge(p_from uuid, p_into uuid, p_reason text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    return core.merge_beneficiaries(p_from, p_into, p_reason);
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- The beneficiary's own money and attendance summary (the centre's own function).
create or replace function api.cns_beneficiary_summary(p_beneficiary_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
    if not sst.fn_i_can_any(array['Counselling', 'Manager']) then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    return finance.beneficiary_account_summary(p_beneficiary_id);
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

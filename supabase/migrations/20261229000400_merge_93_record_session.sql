-- =============================================================================================
-- merge_93: record a session that already happened (or did not) from the accounts screen
--
-- The centre's booking rule refuses a start time in the past, needs the counsellor's weekly
-- availability, a price for that day and a free room - all of which are right for taking a booking in
-- advance and all of which are wrong when the receptionist writes up a session that has just ended.
--
-- This adds one door that writes a real booking row (so the dashboard, the beneficiaries screens and
-- the report all see it exactly like any other session) with the outcome already on it:
--   attended  - status attended, the price frozen on it, and the money taken in the same call
--   no_show   - status no_show, nothing charged
--   cancelled - status cancelled, with the reason
--
-- It does NOT create a no-show violation: a violation bans the beneficiary for 7 days, and a quick
-- entry on the money screen should not silently block their next booking.
-- A beneficiary can be typed in here when none exists yet.
-- =============================================================================================

create or replace function api.cns_session_record(
    p_therapist_id      uuid,
    p_beneficiary_id    uuid,                 -- null: make one from the name below
    p_session_type      text,                 -- individual | couple
    p_starts_at         timestamptz,
    p_duration          integer default 60,
    p_outcome           text    default 'attended',   -- attended | no_show | cancelled
    p_price             numeric default null,         -- null: the counsellor's price for that day
    p_paid              numeric default 0,
    p_method            text    default 'cash',
    p_beneficiary_name  text    default null,
    p_beneficiary_phone text    default null,
    p_reason            text    default null,
    p_note              text    default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
    v_ben   uuid := p_beneficiary_id;
    v_price numeric;
    v_due   numeric;
    v_room  uuid;
    v_loc   uuid;
    v_end   timestamptz;
    v_id    uuid;
    v_admin uuid;
    v_paid  numeric := coalesce(p_paid, 0);
    v_phone text;
begin
    if not sst.fn_i_can('Counselling') then
        return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.');
    end if;
    if p_outcome not in ('attended', 'no_show', 'cancelled') then
        return lkp.fn_fail('outcome_invalid', 'Choose attended, no show or cancelled.');
    end if;
    if p_session_type not in ('individual', 'couple') then
        return lkp.fn_fail('session_type_invalid', 'Choose individual or couple.');
    end if;
    if p_starts_at is null then
        return lkp.fn_fail('date_required', 'The session date is required.');
    end if;
    if coalesce(p_duration, 0) < 30 or coalesce(p_duration, 0) > 480 then
        return lkp.fn_fail('duration_invalid', 'The length must be between 30 and 480 minutes.');
    end if;
    if not exists (select 1 from core.therapists t where t.id = p_therapist_id and t.is_active) then
        return lkp.fn_fail('therapist_not_found', 'Choose an active counsellor.');
    end if;

    -- the beneficiary: one that exists, or a new one from the name written here
    if v_ben is null then
        if nullif(btrim(coalesce(p_beneficiary_name, '')), '') is null then
            return lkp.fn_fail('beneficiary_required', 'Choose a beneficiary or write a name.');
        end if;
        insert into core.beneficiaries (full_name) values (btrim(p_beneficiary_name)) returning id into v_ben;
        if nullif(btrim(coalesce(p_beneficiary_phone, '')), '') is not null then
            v_phone := regexp_replace(p_beneficiary_phone, '[^0-9]', '', 'g');
            if v_phone !~ '^[0-9]{8,15}$' then
                return lkp.fn_fail('phone_invalid', 'The phone must be 8 to 15 digits.');
            end if;
            insert into core.beneficiary_phones (beneficiary_id, phone, owner, is_primary)
            values (v_ben, v_phone, 'self', true)
            on conflict do nothing;
        end if;
    elsif not exists (select 1 from core.beneficiaries b where b.id = v_ben and b.is_active) then
        return lkp.fn_fail('beneficiary_not_found', 'That beneficiary is not available.');
    end if;

    v_end := p_starts_at + make_interval(mins => p_duration);

    -- what the session is priced at: what was typed, or the counsellor's price for that day
    v_price := coalesce(
        p_price,
        core.hourly_price_on(p_therapist_id, p_session_type::core.session_type_t,
                             (p_starts_at at time zone util.center_tz())::date));
    v_due := case when p_outcome = 'attended' then round(coalesce(v_price, 0) * p_duration / 60.0, 2) else 0 end;

    if p_outcome = 'attended' and v_due <= 0 then
        return lkp.fn_fail('price_required', 'Write the session price - this counsellor has no price set for that day.');
    end if;
    if v_paid < 0 then
        return lkp.fn_fail('amount_invalid', 'The paid amount cannot be negative.');
    end if;
    if v_paid > v_due then
        return lkp.fn_fail('exceeds_due', 'The paid amount cannot be more than the session price.')
               || jsonb_build_object('due', v_due);
    end if;

    -- a real booking row needs a room, and the centre forbids two sessions in one room at the same time.
    -- Take a room that is free then; if they are all busy, add one for this entry rather than refuse.
    select r.id into v_room
      from core.rooms r
     where r.is_active
       and not exists (select 1 from booking.bookings b
                        where b.room_id = r.id and b.status in ('held', 'confirmed', 'attended')
                          and tstzrange(b.starts_at, b.ends_at) && tstzrange(p_starts_at, v_end))
     order by r.name
     limit 1;
    if v_room is null then
        select l.id into v_loc from core.locations l where l.is_active order by l.name limit 1;
        if v_loc is null then
            return lkp.fn_fail('no_room', 'There is no location to put the session in. Add a room first.');
        end if;
        insert into core.rooms (location_id, name)
        values (v_loc, 'غرفة ' || to_char(now(), 'HH24MISS'))
        returning id into v_room;
    end if;

    v_admin := util.current_admin_id();

    insert into booking.bookings (
        beneficiary_id, therapist_id, room_id, session_type, starts_at, duration_minutes, status,
        hourly_price_snapshot, amount_due, attended_marked_by, attended_marked_at,
        cancelled_at, cancelled_by, cancel_reason, source, created_by)
    values (
        v_ben, p_therapist_id, v_room, p_session_type::core.session_type_t, p_starts_at, p_duration,
        p_outcome::booking.booking_status_t,
        case when p_outcome = 'attended' then v_price end,
        case when p_outcome = 'attended' then v_due end,
        case when p_outcome in ('attended', 'no_show') then v_admin end,
        case when p_outcome in ('attended', 'no_show') then now() end,
        case when p_outcome = 'cancelled' then now() end,
        case when p_outcome = 'cancelled' then 'admin' end,
        case when p_outcome = 'cancelled'
             then coalesce(nullif(btrim(coalesce(p_reason, '')), ''), 'ملغاة') end,
        'dashboard', v_admin)
    returning id into v_id;

    if v_paid > 0 then
        perform finance.record_payment(v_id, v_paid, p_method::finance.pay_method_t, null, p_note);
    end if;

    return lkp.fn_ok(
        case p_outcome when 'attended' then 'The session and its money are recorded.'
                       when 'no_show'  then 'The session is recorded as a no-show.'
                       else 'The session is recorded as cancelled.' end,
        jsonb_build_object('booking_id', v_id, 'beneficiary_id', v_ben,
                           'amount_due', v_due, 'paid', v_paid));
exception when others then
    return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

revoke all on function api.cns_session_record(uuid, uuid, text, timestamptz, integer, text, numeric, numeric, text, text, text, text, text) from public, anon;
grant execute on function api.cns_session_record(uuid, uuid, text, timestamptz, integer, text, numeric, numeric, text, text, text, text, text) to authenticated;

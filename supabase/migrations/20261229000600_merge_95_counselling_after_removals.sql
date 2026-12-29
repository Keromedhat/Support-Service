-- =============================================================================================
-- merge_95: what the counselling side still needs after the four screens left the menu
--
-- Removing الجلسات والحجوزات, المركز, المخالفات and تسويات المشيرين left three holes that only show
-- up when the centre is actually used. This file closes them, and it repeats merge_94 so that one run
-- covers everything:
--
--   1. A location and rooms. Nothing in the website ever created them - they came from the install
--      seed - and with the centre's own screen gone there is nothing to point a slot at. Rooms are
--      added per location, because a session has to sit in one.
--   2. api.cns_availability_add no longer needs a location: the counsellor's page sends none, and the
--      column cannot be empty, so adding a working slot - and with it activating a counsellor - failed.
--   3. The report's "اتسدد للمشيرين" figure. It counted only expenses labelled exactly
--      'مدفوعات المشيرين', which the removed settlements screen wrote. Payouts are now the نسبة المشيرين
--      item, so the figure stayed at zero while the money sat in the expenses. It now counts both.
--   4. The counselling income and payout items, if merge_90 / merge_92 were not run.
--
-- Safe to run more than once. It adds no data beyond one location, its rooms, and one category row if
-- it is missing - all of which the centre needs anyway.
-- =============================================================================================

begin;

-- ---------------------------------------------------------------------------------------------
-- 1. a location, and rooms for every location that has none
-- ---------------------------------------------------------------------------------------------
do $$
declare
    v_loc uuid;
    r     record;
begin
    select id into v_loc from core.locations where is_active order by name limit 1;
    if v_loc is null then
        insert into core.locations (name) values ('المركز') returning id into v_loc;
        raise notice 'A location was added: المركز';
    end if;

    for r in select l.id, l.name from core.locations l
              where not exists (select 1 from core.rooms ro where ro.location_id = l.id)
    loop
        insert into core.rooms (location_id, name) values (r.id, 'غرفة 1'), (r.id, 'غرفة 2');
        raise notice 'Two rooms were added to %', r.name;
    end loop;
end $$;

-- ---------------------------------------------------------------------------------------------
-- 2. api.cns_availability_add - the location is optional
-- ---------------------------------------------------------------------------------------------
create or replace function api.cns_availability_add(
    p_therapist_id uuid,
    p_location_id  uuid default null,     -- null: the counsellor's own place, else the centre's
    p_kind         text default 'weekly', -- weekly | exception_open | exception_off
    p_weekday      integer default null,  -- 0 = Sunday ... 6 = Saturday (weekly only)
    p_on_date      date    default null,
    p_start_time   time    default null,
    p_end_time     time    default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
    v_id  uuid;
    v_loc uuid;
begin
    if not sst.fn_i_can('Counselling') then
        return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.');
    end if;
    if not exists (select 1 from core.therapists t where t.id = p_therapist_id) then
        return lkp.fn_fail('not_found', 'Counsellor not found.');
    end if;
    if p_kind not in ('weekly', 'exception_open', 'exception_off') then
        return lkp.fn_fail('kind_invalid', 'Unknown kind of slot.');
    end if;
    if p_kind = 'weekly' and (p_weekday is null or p_start_time is null or p_end_time is null) then
        return lkp.fn_fail('slot_incomplete', 'A weekly slot needs a weekday, a start and an end.');
    end if;
    if p_kind <> 'weekly' and p_on_date is null then
        return lkp.fn_fail('slot_incomplete', 'A one-off slot needs a date.');
    end if;

    if p_location_id is not null
       and exists (select 1 from core.locations l where l.id = p_location_id) then
        v_loc := p_location_id;
    else
        select a.location_id into v_loc
          from core.availability a
         where a.therapist_id = p_therapist_id and a.is_active
         order by a.created_at desc
         limit 1;
        if v_loc is null then
            select l.id into v_loc from core.locations l where l.is_active order by l.name limit 1;
        end if;
        if v_loc is null then
            insert into core.locations (name) values ('المركز') returning id into v_loc;
        end if;
    end if;

    insert into core.availability (therapist_id, location_id, kind, weekday, on_date, start_time, end_time)
    values (p_therapist_id, v_loc, p_kind::core.availability_kind_t,
            case when p_kind = 'weekly' then p_weekday end,
            case when p_kind <> 'weekly' then p_on_date end,
            p_start_time, p_end_time)
    returning id into v_id;

    return lkp.fn_ok('Slot added.', jsonb_build_object('availability_id', v_id, 'location_id', v_loc));
exception when others then
    return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

revoke all on function api.cns_availability_add(uuid, uuid, text, integer, date, time, time) from public, anon;
grant execute on function api.cns_availability_add(uuid, uuid, text, integer, date, time, time) to authenticated;

-- ---------------------------------------------------------------------------------------------
-- 3. the report counts a payout on the new item as well as on the old settlements label
-- ---------------------------------------------------------------------------------------------
create or replace function finance.counselor_share_summary(p_from date, p_to date)
returns jsonb language plpgsql stable security invoker as $$
declare
  result jsonb;
begin
  perform util.require_admin();
  if p_from is null or p_to is null or p_to < p_from then
    raise exception 'INVALID_DATE_RANGE';
  end if;
  with sessions as (
      select v.therapist_id, v.therapist_name, v.status,
        coalesce(v.amount_due, round(core.hourly_price_on(v.therapist_id, v.session_type, v.session_date)*v.duration_minutes/60.0, 2)) as gross,
        case when v.status = 'attended' then v.counselor_share_amount
             else round(core.hourly_price_on(v.therapist_id, v.session_type, v.session_date)*v.duration_minutes/60.0*t.share_percent/100, 2) end as share
      from booking.v_sessions v join core.therapists t on t.id = v.therapist_id
      where v.session_date between p_from and p_to and v.status in ('confirmed', 'attended')
  ), per_counselor as (
      select therapist_id, therapist_name, count(*) filter (where status = 'attended') as attended,
        coalesce(sum(gross) filter (where status = 'attended'), 0) as gross,
        coalesce(sum(share) filter (where status = 'attended'), 0) as share,
        coalesce(sum(gross-share) filter (where status = 'attended'), 0) as center,
        count(*) filter (where status = 'attended' and share is null) as missing
      from sessions group by therapist_id, therapist_name
  )
    select jsonb_build_object(
      'accrued_share', coalesce(sum(share) filter (where status = 'attended'), 0),
      'accrued_center', coalesce(sum(gross-share) filter (where status = 'attended'), 0),
      'expected_share', coalesce(sum(share), 0),
      'expected_center', coalesce(sum(gross-share), 0),
      'missing_attended', count(*) filter (where status = 'attended' and share is null),
      'missing_expected', count(*) filter (where share is null),
      -- a payout is either the old settlements label or the نسبة المشيرين item the accounts screen uses now
      'payout_expenses', coalesce((select sum(amount) from finance.expenses
        where voided_at is null
          and (category = 'مدفوعات المشيرين' or category like '%نسبة المشيرين%')
          and spent_on between p_from and p_to), 0),
      'counselors', coalesce((select jsonb_agg(to_jsonb(c) order by c.therapist_name) from per_counselor c), '[]'::jsonb)
  ) into result from sessions;
  return result;
end
$$;
revoke all on function finance.counselor_share_summary(date, date) from public;
grant execute on function finance.counselor_share_summary(date, date) to authenticated;

-- ---------------------------------------------------------------------------------------------
-- 4. the counselling money items, if merge_90 / merge_92 were not run
-- ---------------------------------------------------------------------------------------------
do $$
declare
    v_rev integer;
    v_exp integer;
    v_branch integer;
    v_group integer;
    v_id integer;
begin
    select id into v_rev from fin.categories where level_no = 0 and cash_flow_type_id = 1;
    select id into v_exp from fin.categories where level_no = 0 and cash_flow_type_id = 2;

    -- income: إيرادات أخرى > عام > إيراد آخر
    if v_rev is not null then
        select id into v_branch from fin.categories
         where parent_id = v_rev and level_no = 1 and cash_flow_type_id = 1
           and category_name = 'إيرادات أخرى' and department_id = 2;
        if v_branch is null then
            insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
            values (v_rev, 1, 1, 'إيرادات أخرى', 30, 2) returning id into v_branch;
        end if;
        select id into v_group from fin.categories
         where parent_id = v_branch and level_no = 2 and category_name = 'عام';
        if v_group is null then
            insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
            values (v_branch, 2, 1, 'عام', 1, 2) returning id into v_group;
        end if;
        if not exists (select 1 from fin.categories where parent_id = v_group and level_no = 3 and category_name = 'إيراد آخر') then
            insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
            values (v_group, 3, 1, 'إيراد آخر', 1, 2);
        end if;
    end if;

    -- expense: مصروفات المشورة > بنود المصروف > نسبة المشيرين
    if v_exp is not null then
        select id into v_branch from fin.categories
         where parent_id = v_exp and level_no = 1 and cash_flow_type_id = 2 and department_id = 2
           and category_name = 'مصروفات المشورة';
        if v_branch is null then
            insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
            values (v_exp, 1, 2, 'مصروفات المشورة', 80, 2) returning id into v_branch;
        end if;
        select id into v_group from fin.categories
         where parent_id = v_branch and level_no = 2 and category_name = 'بنود المصروف';
        if v_group is null then
            insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
            values (v_branch, 2, 2, 'بنود المصروف', 1, 2) returning id into v_group;
        end if;
        select id into v_id from fin.categories
         where parent_id = v_group and level_no = 3 and category_name = 'نسبة المشيرين' order by id limit 1;
        if v_id is null then
            insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
            values (v_group, 3, 2, 'نسبة المشيرين', 11, 2);
        end if;
    end if;
end $$;

-- ---------------------------------------------------------------------------------------------
-- 5. the counselling category views, in case an earlier file did not make them
-- ---------------------------------------------------------------------------------------------
create or replace view api.cns_expense_categories as
select p.category_id, p.full_path, p.level1_name, p.level2_name, p.level3_name
from fin.vw_category_paths p
join fin.categories c on c.id = p.category_id
where c.department_id = 2 and c.cash_flow_type_id = 2 and p.is_selectable and not p.is_counsellor_row
  and (select sst.fn_i_can_any(array['Counselling', 'Manager']));
revoke all on api.cns_expense_categories from public, anon;
grant select on api.cns_expense_categories to authenticated;

create or replace view api.cns_income_categories as
select p.category_id, p.full_path, p.level1_name, p.level2_name, p.level3_name
from fin.vw_category_paths p
join fin.categories c on c.id = p.category_id
where c.department_id = 2 and c.cash_flow_type_id = 1 and p.is_selectable and not p.is_counsellor_row
  and (select sst.fn_i_can_any(array['Counselling', 'Manager']));
revoke all on api.cns_income_categories from public, anon;
grant select on api.cns_income_categories to authenticated;

notify pgrst, 'reload schema';

do $$
begin
    raise notice 'merge_95 COMPLETE - slots save without a location, payouts count in the report, items are in place.';
end $$;

commit;

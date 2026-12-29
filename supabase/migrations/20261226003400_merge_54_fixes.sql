-- =====================================================================================================
-- MERGED SYSTEM  |  migration 12: the parity fixes
--
-- Everything here came from the parity audit. Two kinds of change:
--   * a real defect from the merge (a column type, a missing department on the category tree, an archive
--     permission nobody had, a course payment that could not be written);
--   * a door that existed in the centre but was never opened on the api schema, so the app could not
--     reach it (money out, donations, transfers, reschedule, violations, apology, reports, audit log).
-- Nothing here re-implements a centre rule: every function calls the centre's own one.
-- =====================================================================================================

-- 1) the course payment could not be written: the parameter is now uuid (fixed in migration 23 itself,
--    so the rule and the api wrapper generated from it both carry the right type). The wrapper is made again
--    here for a project where migration 23 already ran.
-- the old integer-typed versions (a project where an earlier build already ran them)
drop function if exists api.ledger_create(date, integer, integer, integer, numeric, integer, text, text, integer, integer, integer, integer, integer, text, integer);
drop function if exists fin.create_ledger_entry(integer, numeric, integer, text, date, integer, integer, text, integer, integer, integer, integer, integer, text, boolean, integer);
do $$
begin
    if exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'api' and p.proname = 'ledger_create') then
        drop function api.ledger_create;
    end if;
end $$;
select lkp.make_api_wrapper('ledger_create');

-- 2) the category tree belongs to a department (the courses screens filter on it) ---------------------
alter table fin.categories add column if not exists department_id integer not null default 1 references lkp.departments(id);

update fin.categories c
   set department_id = 2
 where c.id in (
     with recursive tree as (
         select id, parent_id, category_name from fin.categories where level_no = 1 and category_name in ('الاستشارات', 'مدفوعات المشيرين')
         union all
         select k.id, k.parent_id, k.category_name from fin.categories k join tree t on k.parent_id = t.id
     ) select id from tree
 );
update fin.categories c
   set department_id = 3
 where c.id in (
     with recursive tree as (
         select id, parent_id from fin.categories where level_no = 1 and category_name = 'مصروفات المركز'
         union all
         select k.id, k.parent_id from fin.categories k join tree t on k.parent_id = t.id
     ) select id from tree
 );

-- the service side needs a starting tree too, otherwise a course payment has no line to sit on
do $$
declare v_rev int; v_exp int; v1 int; v2 int;
begin
    select id into v_rev from fin.categories where level_no = 0 and cash_flow_type_id = 1;
    select id into v_exp from fin.categories where level_no = 0 and cash_flow_type_id = 2;

    select id into v1 from fin.categories where level_no = 1 and parent_id = v_rev and category_name = 'الكورسات';
    if v1 is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
        values (v_rev, 1, 1, 'الكورسات', 1, 1) returning id into v1;
    end if;
    select id into v2 from fin.categories where level_no = 2 and parent_id = v1 and category_name = 'حسب نوع الكورس';
    if v2 is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id, auto_fill_content_type_id)
        values (v1, 2, 1, 'حسب نوع الكورس', 1, 1, 1) returning id into v2;
    end if;

    select id into v1 from fin.categories where level_no = 1 and parent_id = v_rev and category_name = 'نشاط آخر';
    if v1 is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
        values (v_rev, 1, 1, 'نشاط آخر', 5, 1) returning id into v1;
    end if;
    select id into v2 from fin.categories where level_no = 2 and parent_id = v1 and category_name = 'عام';
    if v2 is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
        values (v1, 2, 1, 'عام', 1, 1) returning id into v2;
    end if;
    if not exists (select 1 from fin.categories where parent_id = v2 and level_no = 3) then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
        values (v2, 3, 1, 'إيراد آخر', 1, 1);
    end if;

    select id into v1 from fin.categories where level_no = 1 and parent_id = v_exp and category_name = 'مصروفات الكورسات';
    if v1 is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
        values (v_exp, 1, 2, 'مصروفات الكورسات', 1, 1) returning id into v1;
    end if;
    select id into v2 from fin.categories where level_no = 2 and parent_id = v1 and category_name = 'عام';
    if v2 is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
        values (v1, 2, 2, 'عام', 1, 1) returning id into v2;
    end if;
    if not exists (select 1 from fin.categories where parent_id = v2 and level_no = 3) then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
        values (v2, 3, 2, 'مصروف', 1, 1);
    end if;

    perform fin.sync_auto_categories();
end $$;

-- 3) the counselling department is reachable from the courses' screens -------------------------------
create or replace view api.category_paths as
select v.*, c.department_id
from fin.vw_category_paths v
join fin.categories c on c.id = v.category_id
where (select sst.fn_i_can('Manager'));

drop view if exists api.categories;
create view api.categories as
select c.*, p.category_name as parent_name
from fin.categories c
left join fin.categories p on p.id = c.parent_id
where (select sst.fn_i_can('Manager'));

-- 4) booking: who can take this session, and when ---------------------------------------------------
create or replace function api.cns_matching_therapists(
    p_beneficiary_id uuid, p_session_type text default 'individual', p_starts_at timestamptz default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v jsonb; v_age integer; v_married boolean; v_day date;
begin
    if not sst.fn_i_can_any(array['Counselling', 'Manager']) then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    select b.age, b.is_married into v_age, v_married from core.beneficiaries b where b.id = p_beneficiary_id;
    if not found then return lkp.fn_fail('not_found', 'Beneficiary not found.'); end if;
    v_day := (coalesce(p_starts_at, now()) at time zone 'Africa/Cairo')::date;
    -- the centre's own filter (age, marital status, session type), then "is this therapist free that day"
    select coalesce(jsonb_agg(to_jsonb(x) order by x.full_name), '[]'::jsonb) into v
    from core.find_matching_therapists(v_age, v_married, p_session_type::core.session_type_t) x
    where p_starts_at is null
       or exists (select 1 from booking.available_slots(x.therapist_id, v_day, v_day, 60, 30) s
                   where s.slot_start = p_starts_at);
    return lkp.fn_ok('ok', jsonb_build_object('rows', v));
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_free_slots(
    p_therapist_id uuid, p_from date, p_to date, p_duration integer default 60, p_step integer default 30)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v jsonb;
begin
    if not sst.fn_i_can_any(array['Counselling', 'Manager']) then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    select coalesce(jsonb_agg(to_jsonb(s) order by s.slot_start), '[]'::jsonb) into v
    from booking.available_slots(p_therapist_id, p_from, p_to, p_duration, p_step) s;
    return lkp.fn_ok('ok', jsonb_build_object('rows', v));
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- 5) money out, donations, transfers, voids, allocations ---------------------------------------------
create or replace function api.cns_expense_add(
    p_category text, p_amount numeric, p_method text, p_description text default null,
    p_receipt_path text default null, p_spent_on date default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v uuid;
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    v := finance.record_expense(p_category, p_amount, p_method::finance.pay_method_t, p_description,
                                p_receipt_path, coalesce(p_spent_on, current_date));
    return lkp.fn_ok('Expense recorded.', jsonb_build_object('expense_id', v));
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_donation_add(
    p_amount numeric, p_method text, p_donor text default null, p_proof_path text default null, p_note text default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v uuid;
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    v := finance.record_donation(p_amount, p_method::finance.pay_method_t, p_donor, p_proof_path, p_note);
    return lkp.fn_ok('Donation recorded.', jsonb_build_object('donation_id', v));
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_transfer_add(p_from_account uuid, p_to_account uuid, p_amount numeric, p_note text default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v uuid;
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    v := finance.record_transfer(p_from_account, p_to_account, p_amount, p_note);
    return lkp.fn_ok('Transfer recorded.', jsonb_build_object('transfer_id', v));
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_void(p_kind text, p_id uuid, p_reason text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    perform finance.void_record(p_kind, p_id, p_reason);
    return lkp.fn_ok('Voided.');
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_allocate_donation(p_donation_id uuid, p_booking_id uuid, p_amount numeric)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v uuid;
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    v := finance.allocate_donation(p_donation_id, p_booking_id, p_amount);
    return lkp.fn_ok('Allocated.', jsonb_build_object('allocation_id', v));
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace view api.cns_accounts as
select a.id as account_id, a.name, a.type, a.is_active, b.balance
from finance.accounts a
left join finance.v_account_balances b on b.account_id = a.id
where (select sst.fn_i_can_any(array['Counselling', 'Manager']));

create or replace view api.cns_expenses as
select e.id as expense_id, e.category, e.amount, e.spent_on, e.method, e.description, e.receipt_file_path,
       e.voided_at, e.void_reason, acc.name as account_name,
       (s.id is not null) as is_settlement, t.full_name as counsellor_name
from finance.expenses e
join finance.accounts acc on acc.id = e.account_id
left join finance.counselor_settlements s on s.expense_id = e.id
left join core.therapists t on t.id = s.therapist_id
where (select sst.fn_i_can_any(array['Counselling', 'Manager']));

create or replace view api.cns_donations as
select d.id as donation_id, d.amount, d.donor_name, d.method, d.received_at, d.note, d.proof_file_path,
       d.voided_at, (d.amount - coalesce(a.used, 0)) as remaining
from finance.donations d
left join (select donation_id, sum(amount) as used from finance.donation_allocations
            where voided_at is null group by donation_id) a on a.donation_id = d.id
where (select sst.fn_i_can_any(array['Counselling', 'Manager']));

-- 6) the counsellor's file: exceptions, an apology, and everything a detail page needs ---------------
create or replace view api.cns_therapist_detail as
select t.id as therapist_id, t.person_id, p.person_code, t.full_name, t.phone, t.specialty, t.description, t.photo_path,
       t.accepts_individual, t.accepts_couple, t.min_age, t.max_age, t.married_only, t.is_active, t.archived_at,
       t.share_percent, t.notes,
       core.hourly_price_on(t.id, 'individual', current_date) as price_individual,
       core.hourly_price_on(t.id, 'couple', current_date) as price_couple,
       (select count(*) from core.availability a where a.therapist_id = t.id and a.is_active) as slots_count,
       (select count(*) from booking.bookings b where b.therapist_id = t.id and b.status = 'attended') as attended_total,
       (select count(*) from booking.bookings b where b.therapist_id = t.id and b.status in ('held','confirmed')
          and b.starts_at > now()) as upcoming_total,
       (select coalesce(sum(b.counselor_share_amount), 0) from booking.bookings b
          where b.therapist_id = t.id and b.status = 'attended') as earned_total,
       (select coalesce(sum(e.amount), 0) from finance.counselor_settlements s join finance.expenses e on e.id = s.expense_id
          where s.therapist_id = t.id and e.voided_at is null) as paid_total
from core.therapists t
left join prg.persons p on p.id = t.person_id
where (select sst.fn_i_can_any(array['Counselling', 'Manager']));

-- an apology: the counsellor cancels a whole window, and the centre handles the affected bookings
create or replace function api.cns_therapist_apology(
    p_therapist_id uuid, p_from timestamptz, p_to timestamptz, p_reason text default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v jsonb;
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    select coalesce(jsonb_agg(to_jsonb(x)), '[]'::jsonb) into v
    from booking.therapist_cancel(p_therapist_id, p_from, p_to, p_reason) x;
    return lkp.fn_ok('The affected bookings were cancelled.', jsonb_build_object('affected', v));
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- 7) beneficiaries: violations, and the archive permission ------------------------------------------
create or replace view api.cns_violations as
select v.id as violation_id, v.beneficiary_id, b.full_name as beneficiary_name, v.booking_id, v.kind,
       v.occurred_at, v.ban_until, v.waived_at, v.waive_reason,
       (v.waived_at is null and v.ban_until > now()) as is_active
from booking.violations v
join core.beneficiaries b on b.id = v.beneficiary_id
where (select sst.fn_i_can_any(array['Counselling', 'Manager']));

create or replace function api.cns_violation_waive_by_id(p_violation_id uuid, p_reason text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    perform booking.waive_violation(p_violation_id, p_reason);
    return lkp.fn_ok('Violation waived.');
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- the archive permission the centre keeps in its own table: give it to the counselling and combined accounts
insert into core.record_archive_permissions (auth_user_id, counselors, beneficiaries)
select s.auth_user_id, true, true
from sst.support_team s
where s.access_role in ('counselling', 'combined') and s.auth_user_id is not null
on conflict (auth_user_id) do update set counselors = true, beneficiaries = true;

create or replace view api.cns_my_permissions as
select (select sst.fn_i_can('Counselling')) as can_counselling,
       (select sst.fn_i_can('Manager'))     as can_combined,
       coalesce((core.my_archive_permissions() ->> 'beneficiaries')::boolean, false) as can_archive_beneficiaries,
       coalesce((core.my_archive_permissions() ->> 'counselors')::boolean, false)    as can_archive_counsellors;

-- 8) a session payment with its method and proof ----------------------------------------------------
create or replace function api.cns_payment_add2(
    p_booking_id uuid, p_amount numeric, p_method text, p_proof_path text default null, p_note text default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v uuid;
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    if p_method = 'transfer' and nullif(btrim(coalesce(p_proof_path, '')), '') is null then
        return lkp.fn_fail('proof_required', 'A transfer needs the screenshot of the transfer.');
    end if;
    v := finance.record_payment(p_booking_id, p_amount, p_method::finance.pay_method_t, nullif(btrim(p_proof_path), ''), p_note);
    return lkp.fn_ok('Payment recorded.', jsonb_build_object('payment_id', v));
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- 9) correcting attendance, and removing a waiting row ----------------------------------------------
create or replace function api.cns_attendance_correct(p_booking_id uuid, p_to text, p_reason text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    return booking.correct_attendance(p_booking_id, p_to, p_reason);
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_waiting_remove(p_waiting_id uuid)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    update booking.waiting_list set status = 'cancelled' where id = p_waiting_id;
    if not found then return lkp.fn_fail('not_found', 'Waiting row not found.'); end if;
    return lkp.fn_ok('Removed from the waiting list.');
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;


-- the archive door takes the app's wording for the two record kinds, and a primary phone replaces the old one
create or replace function api.cns_archive(p_kind text, p_id uuid, p_archived boolean)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_kind text;
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    v_kind := case lower(coalesce(p_kind, ''))
                when 'beneficiary' then 'beneficiaries'
                when 'beneficiaries' then 'beneficiaries'
                when 'مستفيد' then 'beneficiaries'
                when 'counsellor' then 'counselors'
                when 'counselor' then 'counselors'
                when 'counselors' then 'counselors'
                when 'مستشار' then 'counselors'
                else null end;
    if v_kind is null then return lkp.fn_fail('kind_invalid', 'Unknown kind of record.'); end if;
    perform core.set_record_archived(v_kind, p_id, p_archived);
    return lkp.fn_ok(case when p_archived then 'Archived.' else 'Restored.' end);
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_phone_add(p_beneficiary_id uuid, p_phone text, p_owner text default 'self', p_is_primary boolean default false)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_phone text := regexp_replace(coalesce(p_phone, ''), '[^0-9]', '', 'g');
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    if v_phone = '' then return lkp.fn_fail('phone_required', 'The phone is required.'); end if;
    if p_is_primary then
        update core.beneficiary_phones set is_primary = false
        where beneficiary_id = p_beneficiary_id and is_primary and phone <> v_phone;
    end if;
    insert into core.beneficiary_phones (beneficiary_id, phone, owner, is_primary)
    values (p_beneficiary_id, v_phone, p_owner::core.phone_owner_t, coalesce(p_is_primary, false))
    on conflict (beneficiary_id, phone) do update set is_primary = excluded.is_primary, owner = excluded.owner;
    return lkp.fn_ok('Phone added.');
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- 11) what the counselling screens read: the cancel source, the price history, the counsellor's slots ----
drop view if exists api.cns_today;
drop view if exists api.cns_sessions;
create view api.cns_sessions as
select s.booking_id, s.session_date, s.starts_at, s.ends_at, s.duration_minutes, s.status, s.session_type,
       s.beneficiary_id, s.beneficiary_name, s.beneficiary_age, s.therapist_id, s.therapist_name, s.room_name,
       s.amount_due, s.paid, s.funded, s.remaining, s.counselor_share_percent, s.counselor_share_amount,
       s.center_share_amount, be.person_id as beneficiary_person_id, t.person_id as therapist_person_id,  (select ph.phone from core.beneficiary_phones ph where ph.beneficiary_id = s.beneficiary_id
   order by ph.is_primary desc, ph.created_at limit 1) as beneficiary_phone,
       b.cancel_reason, b.is_late_cancel, b.cancelled_by, b.cancelled_at, b.hold_expires_at, b.source, b.created_at
from booking.v_sessions s
join booking.bookings b on b.id = s.booking_id
join core.beneficiaries be on be.id = s.beneficiary_id
join core.therapists t on t.id = s.therapist_id
where (select sst.fn_i_can_any(array['Counselling', 'Manager']));

create or replace view api.cns_today as
select * from api.cns_sessions where session_date = current_date;

drop view if exists api.cns_therapist_prices;
create view api.cns_therapist_prices as
select pr.id, pr.therapist_id, pr.session_type, pr.hourly_price, pr.effective_from, pr.reason, pr.created_at
from core.therapist_prices pr
where (select sst.fn_i_can_any(array['Counselling', 'Manager']));

drop view if exists api.cns_availability;
create view api.cns_availability as
select a.id as availability_id, a.therapist_id, a.kind, a.weekday, a.on_date, a.start_time, a.end_time,
       a.is_active, l.name as location_name
from core.availability a
left join core.locations l on l.id = a.location_id
where (select sst.fn_i_can_any(array['Counselling', 'Manager']));

drop view if exists api.cns_locations;
create view api.cns_locations as
select l.id, l.name from core.locations l
where (select sst.fn_i_can_any(array['Counselling', 'Manager']));

drop view if exists api.cns_beneficiary_phones;
create view api.cns_beneficiary_phones as
select ph.id, ph.beneficiary_id, ph.phone, ph.owner, ph.is_primary, ph.created_at
from core.beneficiary_phones ph
where (select sst.fn_i_can_any(array['Counselling', 'Manager']));

drop view if exists api.cns_beneficiary_violations;
create view api.cns_beneficiary_violations as
select v.id as violation_id, v.beneficiary_id, v.booking_id, v.kind, v.occurred_at, v.ban_until,
       v.waived_at, v.waive_reason, (v.waived_at is null and v.ban_until > now()) as is_active
from booking.violations v
where (select sst.fn_i_can_any(array['Counselling', 'Manager']));

-- 10) the audit log, the reports, and the staff role ------------------------------------------------
create or replace view api.cns_activity as
select l.id, l.created_at, l.action, l.table_name, l.record_id, l.actor, l.reason,
       a.full_name as admin_name
from audit.log l
left join core.admins a on a.id = l.admin_id
where (select sst.fn_i_can_any(array['Counselling', 'Manager']));

create or replace function api.cns_report_summary(p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
    if not sst.fn_i_can_any(array['Counselling', 'Manager']) then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    return finance.report_summary(p_from, p_to);
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_trends(p_from date default null, p_to date default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_from date := coalesce(p_from, current_date - 30); v_to date := coalesce(p_to, current_date);
begin
    if not sst.fn_i_can_any(array['Counselling', 'Manager']) then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    return finance.dashboard_trends(v_from, v_to);
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_share_summary(p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
    if not sst.fn_i_can_any(array['Counselling', 'Manager']) then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    return finance.counselor_share_summary(p_from, p_to);
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- a manager can create an account with any of the three roles from the Staff screen
create or replace view api.staff_roles as
select code, name_ar, name_en, can_service, can_counselling, is_combined from sst.access_roles;

-- the Staff screen shows and picks the role, so the list carries it
drop view if exists api.staff_list;
create view api.staff_list as
select s.*, t.access_role
from sst.vw_staff_list s
join sst.support_team t on t.id = s.staff_id
where (select sst.fn_i_can('Manager'));

create or replace function api.staff_set_role(p_staff_id integer, p_role text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
begin
    if not sst.fn_i_can('Manager') then return lkp.fn_fail('manager_only', 'Only a manager can change an account''s role.'); end if;
    if not exists (select 1 from sst.access_roles where code = p_role) then return lkp.fn_fail('role_invalid', 'Unknown role.'); end if;
    if exists (select 1 from sst.support_team where id = p_staff_id and is_system_account) then
        return lkp.fn_fail('system_account', 'The automation account keeps its role.');
    end if;
    update sst.support_team set access_role = p_role where id = p_staff_id;
    if not found then return lkp.fn_fail('not_found', 'Account not found.'); end if;
    return lkp.fn_ok('Role saved.');
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

grant select on all tables in schema api to authenticated;
grant execute on all functions in schema api to authenticated;

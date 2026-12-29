-- =====================================================================================================
-- MERGED SYSTEM  |  migration 6: ONE cash book
--
-- The centre records counselling money in finance.payments / finance.donations / finance.expenses, with
-- its own rules (a session can never be paid more than it costs, a donation can never fund more than it
-- holds, a counsellor settlement can never overpay what was earned). Those rules are NOT touched.
--
-- What this migration adds is the bridge: every one of those rows is copied into fin.ledger_entries - the
-- single cash book that the courses side already uses - tagged with the counselling session it belongs to.
-- So one report can add up both areas, and the courses' own cash screens show the counselling money too.
--
-- The copy is one-way and idempotent: the centre is the only place counselling money is entered, and the
-- ledger row follows it (insert, edit, void). Nothing is ever written back into the centre's tables.
-- =====================================================================================================

-- 1) Where the ledger row came from ---------------------------------------------------------------
alter table fin.ledger_entries add column if not exists source_table text;
alter table fin.ledger_entries add column if not exists source_id    uuid;
create unique index if not exists ux_ledger_source on fin.ledger_entries (source_table, source_id)
    where source_id is not null;

-- 2) The category tree for the counselling side ---------------------------------------------------
--    Revenue  > الاستشارات > جلسات        > (one row per counsellor, filled automatically)
--    Revenue  > تبرعات     > تبرعات عامة  > تبرعات
--    Expense  > مدفوعات المشيرين > تسويات  > (one row per counsellor, filled automatically)
--    Expense  > مصروفات المركز > عام       > مصروفات
do $$
declare
    v_rev int; v_exp int; v_l1 int; v_l2 int;
begin
    select id into v_rev from fin.categories where level_no = 0 and cash_flow_type_id = 1;
    select id into v_exp from fin.categories where level_no = 0 and cash_flow_type_id = 2;

    -- counselling sessions
    select id into v_l1 from fin.categories where parent_id = v_rev and category_name = 'الاستشارات';
    if v_l1 is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order)
        values (v_rev, 1, 1, 'الاستشارات', 10) returning id into v_l1;
    end if;
    select id into v_l2 from fin.categories where parent_id = v_l1 and category_name = 'جلسات';
    if v_l2 is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, auto_fill_counsellors)
        values (v_l1, 2, 1, 'جلسات', 1, true) returning id into v_l2;
    end if;

    -- donations
    select id into v_l1 from fin.categories where parent_id = v_rev and category_name = 'تبرعات';
    if v_l1 is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order)
        values (v_rev, 1, 1, 'تبرعات', 20) returning id into v_l1;
    end if;
    select id into v_l2 from fin.categories where parent_id = v_l1 and category_name = 'تبرعات عامة';
    if v_l2 is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order)
        values (v_l1, 2, 1, 'تبرعات عامة', 1) returning id into v_l2;
    end if;
    if not exists (select 1 from fin.categories where parent_id = v_l2 and category_name = 'تبرعات') then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order)
        values (v_l2, 3, 1, 'تبرعات', 1);
    end if;

    -- counsellor payouts
    select id into v_l1 from fin.categories where parent_id = v_exp and category_name = 'مدفوعات المشيرين';
    if v_l1 is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order)
        values (v_exp, 1, 2, 'مدفوعات المشيرين', 10) returning id into v_l1;
    end if;
    select id into v_l2 from fin.categories where parent_id = v_l1 and category_name = 'تسويات';
    if v_l2 is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, auto_fill_counsellors)
        values (v_l1, 2, 2, 'تسويات', 1, true) returning id into v_l2;
    end if;

    -- the centre's other expenses
    select id into v_l1 from fin.categories where parent_id = v_exp and category_name = 'مصروفات المركز';
    if v_l1 is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order)
        values (v_exp, 1, 2, 'مصروفات المركز', 20) returning id into v_l1;
    end if;
    select id into v_l2 from fin.categories where parent_id = v_l1 and category_name = 'عام';
    if v_l2 is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order)
        values (v_l1, 2, 2, 'عام', 1) returning id into v_l2;
    end if;
    if not exists (select 1 from fin.categories where parent_id = v_l2 and category_name = 'مصروفات') then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order)
        values (v_l2, 3, 2, 'مصروفات', 1);
    end if;

    perform fin.sync_auto_categories();
end $$;

-- 3) Helpers used by the mirror -------------------------------------------------------------------
-- The level-3 row of a counsellor under a given parent ("جلسات" / "تسويات"); falls back to a general row.
create or replace function fin.fn_counselling_category(p_therapist uuid, p_flow integer) returns integer
language plpgsql stable set search_path = '' as $$
declare v_parent int; v_id int; v_person int; v_general int;
begin
    select t.person_id into v_person from core.therapists t where t.id = p_therapist;

    select c.id into v_parent
    from fin.categories c
    join fin.categories p on p.id = c.parent_id
    where c.level_no = 2 and c.auto_fill_counsellors and c.cash_flow_type_id = p_flow
      and p.category_name = case when p_flow = 1 then 'الاستشارات' else 'مدفوعات المشيرين' end
    limit 1;

    if v_parent is not null and v_person is not null then
        select id into v_id from fin.categories
         where parent_id = v_parent and level_no = 3 and linked_person_id = v_person limit 1;
    end if;
    if v_id is not null then return v_id; end if;

    select id into v_general from fin.categories
     where level_no = 3 and cash_flow_type_id = p_flow
       and category_name in (case when p_flow = 1 then 'تبرعات' else 'مصروفات' end)
     limit 1;
    return v_general;
end $$;

-- The staff member a centre action belongs to (its account), else the automation account.
create or replace function fin.fn_staff_of_admin(p_admin uuid) returns integer
language sql stable set search_path = '' as $$
    select coalesce(
        (select a.account_id from core.admins a where a.id = p_admin),
        (select s.id from sst.support_team s where s.is_system_account order by s.id limit 1))
$$;

-- 4) The mirror ------------------------------------------------------------------------------------
create or replace function fin.fn_mirror_counselling(p_table text, p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
    v_row record; v_amount numeric; v_flow int; v_method int; v_cat int; v_staff int;
    v_void boolean; v_date date; v_therapist uuid; v_booking uuid; v_counterparty text; v_note text;
begin
    if p_table = 'payments' then
        select p.*, b.therapist_id as th, be.full_name as who into v_row
        from finance.payments p
        join booking.bookings b on b.id = p.booking_id
        join core.beneficiaries be on be.id = b.beneficiary_id
        where p.id = p_id;
        if not found then return; end if;
        v_amount := v_row.amount; v_flow := 1; v_void := v_row.voided_at is not null;
        v_date := (v_row.received_at at time zone 'Africa/Cairo')::date;
        v_therapist := v_row.th; v_booking := v_row.booking_id; v_counterparty := v_row.who;
        v_note := v_row.note;
        v_method := case v_row.method when 'cash' then 1 else 2 end;
        v_staff := fin.fn_staff_of_admin(v_row.received_by);

    elsif p_table = 'donations' then
        select d.* into v_row from finance.donations d where d.id = p_id;
        if not found then return; end if;
        v_amount := v_row.amount; v_flow := 1; v_void := v_row.voided_at is not null;
        v_date := (v_row.received_at at time zone 'Africa/Cairo')::date;
        v_counterparty := v_row.donor_name; v_note := v_row.note;
        v_method := case v_row.method when 'cash' then 1 else 2 end;
        v_staff := fin.fn_staff_of_admin(v_row.received_by);
        select id into v_cat from fin.categories
         where level_no = 3 and cash_flow_type_id = 1 and category_name = 'تبرعات' limit 1;

    elsif p_table = 'expenses' then
        select e.*, s.therapist_id as th into v_row
        from finance.expenses e
        left join finance.counselor_settlements s on s.expense_id = e.id
        where e.id = p_id;
        if not found then return; end if;
        v_amount := v_row.amount; v_flow := 2; v_void := v_row.voided_at is not null;
        v_date := v_row.spent_on;
        v_therapist := v_row.th; v_counterparty := v_row.category; v_note := v_row.description;
        v_method := case v_row.method when 'cash' then 1 else 2 end;
        v_staff := fin.fn_staff_of_admin(v_row.paid_by);
    else
        return;
    end if;

    if v_cat is null and v_therapist is not null then
        v_cat := fin.fn_counselling_category(v_therapist, v_flow);
    end if;
    if v_cat is null then
        select id into v_cat from fin.categories
         where level_no = 3 and cash_flow_type_id = v_flow
           and category_name in (case when v_flow = 1 then 'تبرعات' else 'مصروفات' end)
         limit 1;
    end if;
    if v_cat is null or v_staff is null then return; end if;   -- nothing to hang it on yet

    insert into fin.ledger_entries (
        entry_date, department_id, cash_flow_type_id, category_id, amount, payment_method_id,
        receipt_number, counterparty_name, responsible_staff_id, counselling_booking_id, notes,
        is_voided, voided_at, void_reason, source_table, source_id)
    values (
        v_date, 2, v_flow, v_cat, v_amount, v_method,
        'CNS-' || upper(left(p_table, 1)) || '-' || upper(substr(replace(p_id::text, '-', ''), 1, 10)),
        v_counterparty, v_staff, v_booking, v_note,
        v_void, case when v_void then now() end, case when v_void then 'ملغي في المركز' end,
        p_table, p_id)
    on conflict (source_table, source_id) where source_id is not null do update
       set amount = excluded.amount, entry_date = excluded.entry_date, cash_flow_type_id = excluded.cash_flow_type_id,
           category_id = excluded.category_id, payment_method_id = excluded.payment_method_id,
           counterparty_name = excluded.counterparty_name, counselling_booking_id = excluded.counselling_booking_id,
           notes = excluded.notes, is_voided = excluded.is_voided, voided_at = excluded.voided_at,
           void_reason = excluded.void_reason;
end $$;

create or replace function fin.trg_mirror_counselling() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
    perform fin.fn_mirror_counselling(tg_table_name, coalesce(new.id, old.id));
    return null;
end $$;

create trigger trg_90_mirror after insert or update on finance.payments
    for each row execute function fin.trg_mirror_counselling();
create trigger trg_90_mirror after insert or update on finance.donations
    for each row execute function fin.trg_mirror_counselling();
create trigger trg_90_mirror after insert or update on finance.expenses
    for each row execute function fin.trg_mirror_counselling();

-- 5) The rows that already exist (the centre's real history) ----------------------------------------
do $$
declare r record;
begin
    for r in select id from finance.payments  loop perform fin.fn_mirror_counselling('payments', r.id);  end loop;
    for r in select id from finance.donations loop perform fin.fn_mirror_counselling('donations', r.id); end loop;
    for r in select id from finance.expenses  loop perform fin.fn_mirror_counselling('expenses', r.id);  end loop;
end $$;

-- merge_79: complete merge_74 on a database where it never ran.
-- His database answered 0,0,0,0,0 to the check: none of merge_74 is there.
-- This is merge_74 exactly (the file committed in the repo as
-- 20261228000400_merge_74_category_features.sql, byte for byte), with the
-- five-number check appended at the end so one paste tells you it worked.
-- Safe to run more than once: it only adds columns if missing, appends one
-- column to fin.vw_category_paths with create or replace (fin.vw_ledger depends
-- on that view, so it is never dropped), rebuilds only the two api views, and
-- recreates the two rules and their wrappers.
-- =============================================================================================
--  merge_74 — the three finance-tree features the merge left behind
--
--  1) حذف بند مالي اتعمل بالغلط (مع اللي جواه) — بشرط إن مفيش إيصال بيستخدمه.
--  2) إظهار / إخفاء بند يدوي للاستقبال (show_to_reception + set_category_reception).
--  3) بند تلقائي بيملا سطر لكل أكتر من نوع كورس (auto_fill_content_type_ids).
--
--  كل الجمل محروسة: تشغيل الملف مرتين مش بيعمل خطأ ومش بيغيّر حاجة في المرة التانية.
--  الملف كله في معاملة واحدة: لو وقع في النص، مفيش حاجة بتتسجّل.
--  SQL عادي — مفيش أوامر psql.
-- =============================================================================================
begin;

-- ---------- 1) العمودين ----------
alter table fin.categories add column if not exists show_to_reception boolean not null default true;
alter table fin.categories add column if not exists auto_fill_content_type_ids integer[];

do $$
begin
    if not exists (select 1 from pg_constraint
                   where conname = 'ck_categories_auto_types'
                     and conrelid = 'fin.categories'::regclass) then
        alter table fin.categories add constraint ck_categories_auto_types check (
            auto_fill_content_type_ids is null
            or (auto_fill_content_type_id is not null
                and auto_fill_content_type_id = any (auto_fill_content_type_ids)
                and cardinality(auto_fill_content_type_ids) >= 2));
        raise notice 'merge_74: added ck_categories_auto_types.';
    else
        raise notice 'merge_74: ck_categories_auto_types already there — skipped.';
    end if;
end $$;

-- ---------- 2) api.categories: بنفس ترتيب المدمج، والعمودين الجديدين في الآخر ----------
drop view if exists api.categories;
create view api.categories as
select c.id, c.parent_id, c.level_no, c.parent_level_no, c.cash_flow_type_id, c.category_name, c.sort_order, c.is_active,
       c.auto_fill_content_type_id, c.auto_fill_counsellors, c.content_id, c.linked_person_id,
       c.created_at, c.created_by_id, c.modified_at, c.modified_by_id,
       c.department_id,
       p.category_name as parent_name,
       c.show_to_reception,
       c.auto_fill_content_type_ids
from fin.categories c
left join fin.categories p on p.id = c.parent_id
where (select sst.fn_i_can('Manager'));

revoke all on api.categories from public;
revoke all on api.categories from anon;
grant select on api.categories to authenticated;

-- ---------- 3) الشجرة المسطّحة بتشيل العلم ----------
--  fin.vw_category_paths: create or replace (بيضيف العمود في الآخر، فمفيش مشكلة).
--  api.category_paths: من جديد، لأن ترتيب الأعمدة ممكن يكون مختلف من نسخة للتانية.
drop view if exists api.category_paths;

create or replace view fin.vw_category_paths as
select c3.id as category_id,
       c3.cash_flow_type_id,
       c0.id as level0_id, c0.category_name as level0_name,
       c1.id as level1_id, c1.category_name as level1_name,
       c2.id as level2_id, c2.category_name as level2_name,
       c3.id as level3_id, c3.category_name as level3_name,
       c0.category_name || ' > ' || c1.category_name || ' > ' || c2.category_name || ' > ' || c3.category_name as full_path,
       c3.content_id,
       c3.linked_person_id,
       c2.auto_fill_counsellors as is_counsellor_row,
       (c0.is_active and c1.is_active and c2.is_active and c3.is_active) as is_selectable,
       c3.show_to_reception
from fin.categories c3
join fin.categories c2 on c2.id = c3.parent_id
join fin.categories c1 on c1.id = c2.parent_id
join fin.categories c0 on c0.id = c1.parent_id
where c3.level_no = 3;

create view api.category_paths as
select v.category_id,
       v.cash_flow_type_id,
       v.level0_id, v.level0_name,
       v.level1_id, v.level1_name,
       v.level2_id, v.level2_name,
       v.level3_id, v.level3_name,
       v.full_path,
       v.content_id,
       v.linked_person_id,
       v.is_counsellor_row,
       v.is_selectable,
       c.department_id,
       v.show_to_reception
from fin.vw_category_paths v
join fin.categories c on c.id = v.category_id
where (select sst.fn_i_can_any(array['Service', 'Counselling', 'Manager']));

revoke all on api.category_paths from public;
revoke all on api.category_paths from anon;
grant select on api.category_paths to authenticated;

-- ---------- 4) إظهار / إخفاء بند للاستقبال ----------
create or replace function fin.set_category_reception(
    p_category_id integer,
    p_show        boolean,
    p_by          integer default null
) returns jsonb language plpgsql volatile set search_path = '' as $$
declare c record;
begin
    if not sst.fn_has_access(p_by, 'Manager') then
        return lkp.fn_fail('manager_only', 'Only a manager can change the finance tree.');
    end if;
    select * into c from fin.categories where id = p_category_id;
    if c.id is null then return lkp.fn_fail('category_not_found', 'Category not found.'); end if;
    if c.level_no <> 3 or c.content_id is not null or c.linked_person_id is not null then
        return lkp.fn_fail('reception_level', 'Only a manual item classification (level 3) can be shown or hidden for the receptionists.');
    end if;
    if p_show is null then return lkp.fn_fail('reception_choice', 'Choose show or hide.'); end if;
    update fin.categories set show_to_reception = p_show, modified_by_id = p_by where id = p_category_id;
    return lkp.fn_ok(case when p_show then 'Shown to the receptionists.' else 'Hidden from the receptionists.' end);
end $$;

revoke all on function fin.set_category_reception(integer, boolean, integer) from public;

insert into lkp.api_map (api_name, rule_name)
values ('category_reception_set', 'fin.set_category_reception')
on conflict (api_name) do update set rule_name = excluded.rule_name;

drop function if exists api.category_reception_set(integer, boolean);
select lkp.make_api_wrapper('category_reception_set');

-- ---------- 5) حذف بند اتعمل بالغلط ----------
create or replace function fin.delete_category(
    p_category_id integer,
    p_by          integer default null
) returns jsonb language plpgsql volatile set search_path = '' as $$
declare c record; v_ids integer[]; v_n integer;
begin
    if not sst.fn_has_access(p_by, 'Manager') then
        return lkp.fn_fail('manager_only', 'Only a manager can change the finance tree.');
    end if;
    select * into c from fin.categories where id = p_category_id;
    if c.id is null then return lkp.fn_fail('category_not_found', 'Category not found.'); end if;
    if c.level_no = 0 then
        return lkp.fn_fail('root_fixed', 'The two level-0 rows (Revenue / Expense) are fixed.');
    end if;
    if c.content_id is not null or c.linked_person_id is not null then
        return lkp.fn_fail('delete_automatic', 'An automatic line cannot be deleted by itself. Turn it off, or delete the item above it.');
    end if;

    with recursive t as (select id from fin.categories where id = p_category_id
                         union all
                         select k.id from fin.categories k join t on k.parent_id = t.id)
    select array_agg(id) into v_ids from t;

    if exists (select 1 from fin.ledger_entries where category_id = any (v_ids)) then
        return lkp.fn_fail('category_used', 'Receipts use this item (or something inside it), so it cannot be deleted. Turn it off instead.');
    end if;

    v_n := array_length(v_ids, 1);
    delete from fin.categories where id = any (v_ids);
    return lkp.fn_ok('Deleted.', jsonb_build_object('deleted', v_n));
exception when foreign_key_violation then
    return lkp.fn_fail('category_used', 'Something still uses this item, so it cannot be deleted. Turn it off instead.');
end $$;

revoke all on function fin.delete_category(integer, integer) from public;

insert into lkp.api_map (api_name, rule_name)
values ('category_delete', 'fin.delete_category')
on conflict (api_name) do update set rule_name = excluded.rule_name;

drop function if exists api.category_delete(integer);
select lkp.make_api_wrapper('category_delete');

-- ---------- 6) ملاحظة على العمود auto_fill_content_type_ids ----------
--  العمود اتعمل فوق وبقى جزء من الشكل، لكن **السلوك** (بند بيملا سطر لكل أكتر من نوع كورس)
--  لسه مش مفعّل: ده محتاج تعديل fin.create_category وfin.sync_auto_categories.
--  نسخة القديم بتعيد كتابة الدالتين من الصفر، وده هيمسح منطق المدمج اللي فيهم،
--  فمش هعملها بالنسخ. لو عايزها: merge_74b بيعدّل الدالتين في مكانهم (تعديل جراحي) وأبعتهولك لوحده.
--  لحد ساعتها: العمود موجود وفاضي، والشجرة شغالة زي ما هي.

commit;

-- Read-only check: did merge_74 fully apply? Nothing is changed by this file.
-- Run it in the SQL editor and send me the single row it prints.
select
  (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'api' and p.proname = 'category_reception_set')            as api_reception_set,
  (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'api' and p.proname = 'category_delete')                    as api_category_delete,
  (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'fin' and p.proname in ('set_category_reception','delete_category')) as fin_functions,
  (select count(*) from information_schema.columns
     where table_schema = 'fin' and table_name = 'categories'
       and column_name in ('show_to_reception','auto_fill_content_type_ids'))      as fin_columns,
  (select count(*) from information_schema.columns
     where table_schema = 'api' and table_name = 'categories'
       and column_name = 'show_to_reception')                                      as api_view_column;

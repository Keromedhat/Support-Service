-- =============================================================================================
-- merge_90: a plain income item for the counselling department
--
-- Until now the counselling side had only two ways to take money in: a session payment (which needs
-- a booking that was marked Attended) and a donation. A centre also takes money that is neither -
-- a session paid without a booking, a transfer from an old sheet, a refund coming back. The courses
-- side already has "نشاط آخر > عام > إيراد آخر" for exactly this; this file gives the counselling
-- department the same line, and a view that lists the counselling income items for its own screens.
-- =============================================================================================

begin;

do $$
declare
    v_rev integer;
    v_branch integer;
    v_group integer;
begin
    select id into v_rev from fin.categories where level_no = 0 and cash_flow_type_id = 1;
    if v_rev is null then raise exception 'The Revenue root category is missing.'; end if;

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
end $$;

-- The counselling income items its own screens may pick, next to api.cns_expense_categories.
create or replace view api.cns_income_categories as
select p.category_id, p.full_path, p.level1_name, p.level2_name, p.level3_name
from fin.vw_category_paths p
join fin.categories c on c.id = p.category_id
where c.department_id = 2 and c.cash_flow_type_id = 1 and p.is_selectable and not p.is_counsellor_row
  and (select sst.fn_i_can_any(array['Counselling', 'Manager']));
revoke all on api.cns_income_categories from public, anon;
grant select on api.cns_income_categories to authenticated;

commit;

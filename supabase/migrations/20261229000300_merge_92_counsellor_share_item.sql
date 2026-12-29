-- =============================================================================================
-- merge_92: "نسبة المشيرين" as a counselling expense item
--
-- The settlements screen has left the sidebar, so a counsellor's payout is now recorded as an ordinary
-- expense on the accounts screen. This adds that one item at the end of the list merge_91 creates, so
-- he can pay a counsellor from the same place he pays for electricity or cleaning.
--
-- Safe to run twice, and safe to run before merge_91 (it creates the branch and the group if they are
-- not there yet).
-- =============================================================================================

begin;

do $$
declare
    v_exp integer;
    v_branch integer;
    v_group integer;
    v_id integer;
begin
    select id into v_exp from fin.categories where level_no = 0 and cash_flow_type_id = 2;
    if v_exp is null then raise exception 'The Expense root category is missing.'; end if;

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
    update fin.categories set is_active = true where id in (v_branch, v_group);

    select id into v_id from fin.categories
     where parent_id = v_group and level_no = 3 and category_name = 'نسبة المشيرين'
     order by id limit 1;
    if v_id is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
        values (v_group, 3, 2, 'نسبة المشيرين', 11, 2);
    else
        update fin.categories set sort_order = 11, is_active = true where id = v_id;
    end if;
end $$;

commit;

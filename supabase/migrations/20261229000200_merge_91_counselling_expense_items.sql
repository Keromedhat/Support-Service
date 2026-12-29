-- =============================================================================================
-- merge_91: the counselling expense items, exactly as he listed them
--
-- Ten items, one group, in this order:
--   ضيافة · مصروفات أخرى · إنترنت واتصالات · إيجار · غاز · كهرباء · مياه · أدوات مكتبية · مستلزمات · نظافة
--
-- Nothing is deleted. An item that already exists in this branch is moved into the one group (so the
-- ledger rows that point at it keep their category and their name on old receipts); an item he removed
-- is switched off, which takes it out of every picker but leaves it readable behind the rows that use it.
-- The counsellor payouts (مدفوعات المشيرين) and the manager's shared costs are not touched.
-- Safe to run twice.
-- =============================================================================================

begin;

do $$
declare
    v_exp integer;
    v_branch integer;
    v_group integer;
    v_id integer;
    item record;
begin
    select id into v_exp from fin.categories where level_no = 0 and cash_flow_type_id = 2;
    if v_exp is null then raise exception 'The Expense root category is missing.'; end if;

    -- the counselling branch of the expense tree
    select id into v_branch from fin.categories
     where parent_id = v_exp and level_no = 1 and cash_flow_type_id = 2 and department_id = 2
       and category_name = 'مصروفات المشورة';
    if v_branch is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
        values (v_exp, 1, 2, 'مصروفات المشورة', 80, 2) returning id into v_branch;
    end if;
    update fin.categories set is_active = true where id = v_branch;

    -- one group holds the ten items; the screens show the items themselves, without this name
    select id into v_group from fin.categories
     where parent_id = v_branch and level_no = 2 and category_name = 'بنود المصروف';
    if v_group is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
        values (v_branch, 2, 2, 'بنود المصروف', 1, 2) returning id into v_group;
    end if;
    update fin.categories set is_active = true where id = v_group;

    for item in
        select * from (values
            ('ضيافة', 1), ('مصروفات أخرى', 2), ('إنترنت واتصالات', 3), ('إيجار', 4), ('غاز', 5),
            ('كهرباء', 6), ('مياه', 7), ('أدوات مكتبية', 8), ('مستلزمات', 9), ('نظافة', 10)
        ) as x(item_name, item_order)
    loop
        v_id := null;

        -- an item of this name anywhere inside the counselling branch (in any of its old groups)
        select c.id into v_id
          from fin.categories c
          join fin.categories p on p.id = c.parent_id
         where c.level_no = 3 and c.cash_flow_type_id = 2 and c.department_id = 2
           and c.category_name = item.item_name and p.parent_id = v_branch
         order by c.id
         limit 1;

        -- "مستلزمات" used to be called "مستلزمات جلسات": the same item, renamed, not a new one
        if v_id is null and item.item_name = 'مستلزمات' then
            select c.id into v_id
              from fin.categories c
              join fin.categories p on p.id = c.parent_id
             where c.level_no = 3 and c.cash_flow_type_id = 2 and c.department_id = 2
               and c.category_name = 'مستلزمات جلسات' and p.parent_id = v_branch
             order by c.id
             limit 1;
        end if;

        if v_id is null then
            insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
            values (v_group, 3, 2, item.item_name, item.item_order, 2) returning id into v_id;
        else
            update fin.categories
               set parent_id = v_group, category_name = item.item_name, sort_order = item.item_order, is_active = true
             where id = v_id;
        end if;
    end loop;

    -- what he took out of the list: switched off, not deleted (old receipts keep their label)
    update fin.categories
       set is_active = false
     where department_id = 2 and cash_flow_type_id = 2 and level_no = 3
       and parent_id <> v_group
       and category_name in ('طباعة وتصوير', 'صيانة', 'مواصلات', 'رسوم بنكية', 'مستلزمات دورات');

    -- and the old grouping itself (خدمات المكان / مستلزمات / تشغيل ونقل) no longer shows
    update fin.categories
       set is_active = false
     where department_id = 2 and cash_flow_type_id = 2 and level_no = 2
       and parent_id = v_branch and id <> v_group;
end $$;

commit;

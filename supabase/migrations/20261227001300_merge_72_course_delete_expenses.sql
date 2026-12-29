-- =====================================================================================================
--  merge_72 — حذف كورس اتعمل بالغلط + بنود المصروف الجاهزة
-- -----------------------------------------------------------------------------------------------------
--  1. prg.delete_content: حذف كامل لكورس **نضيف** — مفيش عليه أي حركة فلوس، ولا حضور، ولا أسئلة تقديم،
--     ولا طلبات من الموقع، ولا طلبات خصم. لو أي واحد من دول موجود، الدالة بترفض وبتقول له «اخفيه».
--     مفيش أي لمس لصفوف الدفتر ولا لـtrigger منع الحذف: الفلوس عمرها ما بتتمسح.
--     بتمسح: enrollments وأبناؤها (answers/status history/price changes/attachments) → sessions → rounds →
--     course_pages → صف الشجرة المالي بتاع الكورس → الكورس نفسه. وبترجّع مسارات صور الكورس
--     عشان الشاشة تمسحها من الـStorage (الملفات نفسها بتتمسح من الـAPI مش من SQL).
--
--  2. البنود الجاهزة للمصروف: كهرباء، ميه، مستلزمات مكتبية، نظافة — تحت «مصروفات المركز > عام».
--     الشجرة مفتوحة (fin.create_category) فأي بند جديد بيتضاف من شاشة التصنيفات.
--
--  آمن لو اشتغل أكتر من مرة.
-- =====================================================================================================

-- ---------- 1. حذف كورس نضيف ----------
create or replace function prg.delete_content(p_content_id integer, p_by integer default null)
returns jsonb language plpgsql volatile set search_path = '' as $$
declare
    v_rounds    integer[] := '{}';
    v_enrs      integer[] := '{}';
    v_money     integer;
    v_attend    integer;
    v_questions integer;
    v_subs      integer;
    v_discounts integer;
    v_images    text[]  := '{}';
    v_cat       integer[] := '{}';
    n_rounds    integer := 0;
    n_enrs      integer := 0;
begin
    if not sst.fn_has_access(p_by, 'Manager') then
        return lkp.fn_fail('manager_only', 'Only a manager can delete a course.');
    end if;
    if not exists (select 1 from prg.content where id = p_content_id) then
        return lkp.fn_fail('content_not_found', 'Course not found.');
    end if;

    select coalesce(array_agg(id), '{}') into v_rounds from prg.rounds where content_id = p_content_id;
    select coalesce(array_agg(id), '{}') into v_enrs   from prg.enrollments where round_id = any(v_rounds);
    select coalesce(array_agg(id), '{}') into v_cat    from fin.categories where content_id = p_content_id;

    -- ---------- refusals: anything real means hide, never delete ----------
    select count(*) into v_money from fin.ledger_entries
     where round_id = any(v_rounds) or enrollment_id = any(v_enrs) or category_id = any(v_cat);
    if v_money > 0 then
        return lkp.fn_fail('has_money', 'This course has money recorded on it. Hide it instead of deleting it.');
    end if;

    select count(*) into v_attend from prg.attendance where round_id = any(v_rounds);
    if v_attend > 0 then
        return lkp.fn_fail('has_attendance', 'This course has attendance recorded. Hide it instead of deleting it.');
    end if;

    select count(*) into v_questions from prg.course_questions where content_id = p_content_id;
    if v_questions > 0 then
        return lkp.fn_fail('has_questions', 'This course has application questions. Hide it instead of deleting it.');
    end if;

    select count(*) into v_subs from stg.form_submissions
     where round_id = any(v_rounds) or enrollment_id = any(v_enrs);
    if v_subs > 0 then
        return lkp.fn_fail('has_applications', 'People applied to this course from the site. Hide it instead of deleting it.');
    end if;

    select count(*) into v_discounts from fin.discount_requests where enrollment_id = any(v_enrs);
    if v_discounts > 0 then
        return lkp.fn_fail('has_discounts', 'This course has discount requests on it. Hide it instead of deleting it.');
    end if;

    -- ---------- the images, for the screen to remove from Storage ----------
    select coalesce(array_agg(x), '{}') into v_images from (
        select nullif(btrim(cover_path), '') as x from prg.course_pages where content_id = p_content_id
        union all
        select value from prg.course_pages p, jsonb_array_elements_text(p.gallery) as value where p.content_id = p_content_id
    ) s where s.x is not null;

    -- ---------- the delete itself, children first ----------
    delete from prg.enrollment_answers        where content_id = p_content_id or enrollment_id = any(v_enrs);
    delete from prg.enrollment_status_history where enrollment_id = any(v_enrs);
    delete from prg.enrollment_price_changes  where enrollment_id = any(v_enrs);
    delete from prg.attachments               where enrollment_id = any(v_enrs) or round_id = any(v_rounds);
    select count(*) into n_enrs from prg.enrollments where round_id = any(v_rounds);
    delete from prg.enrollments               where round_id = any(v_rounds);
    delete from prg.sessions                  where round_id = any(v_rounds);
    select count(*) into n_rounds from prg.rounds where content_id = p_content_id;
    delete from prg.rounds                    where content_id = p_content_id;
    delete from prg.course_pages              where content_id = p_content_id;
    delete from fin.categories                where content_id = p_content_id;   -- the auto row (no money, checked above)
    delete from prg.content                   where id = p_content_id;

    return lkp.fn_ok('Course deleted.', jsonb_build_object(
        'content_id', p_content_id, 'rounds', n_rounds, 'enrollments', n_enrs, 'images', to_jsonb(v_images)));
exception when others then
    return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

comment on function prg.delete_content(integer, integer) is
    'Deletes a course that carries no money, attendance, questions, applications or discounts. Refuses (has_money / has_attendance / has_questions / has_applications / has_discounts) so the course is hidden instead.';

-- the website door: the same shape as every other rule
create or replace function api.content_delete(p_content_id integer)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_me integer := sst.fn_current_staff_id(); v_msg text;
begin
    if v_me is null then return lkp.fn_fail('sign_in_again', 'Please sign in again (unknown or disabled user).'); end if;
    return prg.delete_content(p_content_id => p_content_id, p_by => v_me);
exception when others then
    v_msg := sqlerrm;
    insert into logs.activity_log (staff_id, app_name, action_name, is_success, error_message)
    values (v_me, 'api', 'content_delete', false, left(v_msg, 1000));
    return lkp.fn_fail(case sqlstate when '23505' then 'duplicate' when '23514' then 'rule_broken' else 'error' end, v_msg);
end $$;

revoke all on function api.content_delete(integer) from public;
grant execute on function api.content_delete(integer) to authenticated;

-- ---------- 2. البنود الجاهزة للمصروف ----------
do $$
declare
    v_expense integer;
    v_group   integer;
    v_item    integer;
    v_name    text;
begin
    select id into v_expense from fin.categories where level_no = 0 and cash_flow_type_id = 2;
    if v_expense is null then
        raise notice 'no expense root: skipped the expense items';
        return;
    end if;

    select id into v_group from fin.categories
     where parent_id = v_expense and level_no = 1 and category_name = 'مصروفات المركز';
    if v_group is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order)
        values (v_expense, 1, 2, 'مصروفات المركز', 1) returning id into v_group;
        raise notice 'created the expense group مصروفات المركز';
    end if;

    select id into v_item from fin.categories
     where parent_id = v_group and level_no = 2 and category_name = 'عام';
    if v_item is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order)
        values (v_group, 2, 2, 'عام', 1) returning id into v_item;
        raise notice 'created the expense group عام';
    end if;

    foreach v_name in array array['كهرباء', 'ميه', 'مستلزمات مكتبية', 'نظافة'] loop
        if not exists (select 1 from fin.categories where parent_id = v_item and category_name = v_name) then
            insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order)
            values (v_item, 3, 2, v_name, 10);
            raise notice 'added the expense item %', v_name;
        end if;
    end loop;
end $$;

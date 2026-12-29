-- =====================================================================================================
-- 64. The combined account adds and removes the two lines' accounts (the Staff screen).
--
--     He asked: "the combined accounts get the right to remove an admin or add an admin, for the
--     counselling or for the support" - from the site itself, not from the Supabase dashboard.
--
--     What this file does, in the database (the browser is not what protects it):
--       1. one new access name, 'StaffManage': a manager, or a combined account that is not a manager;
--       2. sst.update_staff   - the combined account may edit / disable / enable an account of the two
--                               lines only. It may not touch a manager, another combined account, or
--                               itself, and it may not make anyone a manager.
--       3. api.staff_set_role - the same limits on the role: the two lines only, never "combined".
--       4. api.staff_list     - the list opens for the combined account (it is the screen it needs).
--       5. api.me             - + can_manage_staff, so the screen and the server part agree.
--     The manager's own rights are untouched: every branch below is either the same as before or
--     wider only for the combined account.
--
--     The manager-only checks still use fn_i_can('Manager'); the combined branch uses the same rule
--     as the combined report (fn_combined_viewer: access role 'combined', active, not a manager).
--     Safe to run twice.
-- =====================================================================================================

-- ---------- 64.1 who counts as the combined account (same body as migration 63, so this file also
--                 works if 63 has not been run yet) ----------
create or replace function sst.fn_combined_viewer(p_staff_id integer default null) returns boolean
language sql stable security definer set search_path = '' as $$
    select coalesce((select s.is_active
                            and s.user_level_id <> 1
                            and s.access_role = 'combined'
                       from sst.support_team s
                      where s.id = coalesce(p_staff_id, sst.fn_current_staff_id())), false)
$$;
revoke all on function sst.fn_combined_viewer(integer) from public;

-- ---------- 64.2 the access check: + 'StaffManage' ----------
create or replace function sst.fn_has_access(p_staff_id integer, p_app text) returns boolean
language sql stable security definer set search_path = '' as $$
    select coalesce((
        select case p_app
                   when 'Any'         then true
                   when 'Service'     then s.can_use_service_app
                   when 'Counselling' then s.can_use_counselling_app
                   when 'Manager'     then s.user_level_id = 1 and not s.is_system_account
                   when 'Instructor'  then s.person_id is not null and exists (
                                               select 1 from prg.person_roles pr join lkp.person_roles lr on lr.id = pr.role_id
                                               where pr.person_id = s.person_id and lr.role_name = 'Instructor')
                   -- sign-in to the course pages part (unchanged: the page lists then show only what is allowed)
                   when 'CourseSite'  then s.can_use_service_app or (s.user_level_id = 1 and not s.is_system_account)
                                           or (s.person_id is not null and exists (
                                               select 1 from prg.person_roles pr join lkp.person_roles lr on lr.id = pr.role_id
                                               where pr.person_id = s.person_id and lr.role_name = 'Instructor'))
                   -- the permissions given on the Permissions page (managers: always)
                   when 'PagesEdit'     then (s.user_level_id = 1 and not s.is_system_account) or (s.can_use_service_app and s.can_edit_course_pages)
                   when 'PagesPublish'  then (s.user_level_id = 1 and not s.is_system_account) or (s.can_use_service_app and s.can_publish_course_pages)
                   when 'CoursesManage' then (s.user_level_id = 1 and not s.is_system_account) or (s.can_use_service_app and s.can_manage_courses)
                   when 'RoundsManage'  then (s.user_level_id = 1 and not s.is_system_account) or (s.can_use_service_app and s.can_manage_rounds)
                   when 'PagesImages'   then (s.user_level_id = 1 and not s.is_system_account) or (s.can_use_service_app and s.can_edit_course_pages)
                                             or (s.person_id is not null and exists (
                                                 select 1 from prg.person_roles pr join lkp.person_roles lr on lr.id = pr.role_id
                                                 where pr.person_id = s.person_id and lr.role_name = 'Instructor'))
                   -- migration 62: people and booking (the Support Service accounts' own switches)
                   when 'PeopleAdd'         then (s.user_level_id = 1 and not s.is_system_account) or s.can_add_people
                   when 'BookCourse'        then (s.user_level_id = 1 and not s.is_system_account) or (s.can_use_service_app and s.can_book_course)
                   -- migration 64: the Staff screen (add / edit / disable an account of the two lines)
                   when 'StaffManage'       then (s.user_level_id = 1 and not s.is_system_account)
                                                or (s.is_active and not s.is_system_account
                                                    and s.access_role = 'combined' and s.user_level_id <> 1)
                   else false end
        from sst.support_team s where s.id = p_staff_id and s.is_active), false)
$$;

-- ---------- 64.3 changing an account: the manager as before, the combined account on the two lines only ----------
create or replace function sst.update_staff(
    p_staff_id                integer,
    p_full_name               text    default null,
    p_email                   text    default null,
    p_user_level_id           integer default null,
    p_can_use_service_app     boolean default null,
    p_can_use_counselling_app boolean default null,
    p_is_active               boolean default null,
    p_last_working_date       date    default null,
    p_by                      integer default null)
returns jsonb language plpgsql volatile set search_path = '' as $$
declare v_level integer; v_active boolean; v_is_manager boolean;
begin
    if not sst.fn_has_access(p_by, 'StaffManage') then
        return lkp.fn_fail('manager_only', 'Only a manager or a combined account can change users.');
    end if;
    if not exists (select 1 from sst.support_team where id = p_staff_id and not is_system_account) then
        return lkp.fn_fail('user_not_found', 'User not found.');
    end if;

    v_is_manager := sst.fn_has_access(p_by, 'Manager');

    -- a combined account: the two lines only, never a manager, never another combined account, never itself
    if not v_is_manager then
        if p_staff_id = p_by then
            return lkp.fn_fail('own_account', 'You cannot change your own account.');
        end if;
        if p_user_level_id = 1 then
            return lkp.fn_fail('manager_only', 'Only a manager can make an account a manager.');
        end if;
        if exists (select 1 from sst.support_team
                    where id = p_staff_id and (user_level_id = 1 or access_role = 'combined')) then
            return lkp.fn_fail('manager_only', 'Only a manager can change a manager or a combined account.');
        end if;
    end if;

    p_full_name := nullif(btrim(p_full_name), '');
    p_email     := nullif(lower(btrim(p_email)), '');
    if p_user_level_id is not null and not exists (select 1 from lkp.user_levels where id = p_user_level_id) then
        return lkp.fn_fail('level_invalid', 'Invalid user level.');
    end if;
    if p_email is not null and p_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
        return lkp.fn_fail('email_invalid', 'The e-mail address is not valid.');
    end if;
    if p_email is not null and exists (select 1 from sst.support_team where lower(email) = p_email and id <> p_staff_id) then
        return lkp.fn_fail('email_taken', 'Another user already has this e-mail.');
    end if;

    select coalesce(p_user_level_id, user_level_id), coalesce(p_is_active, is_active) into v_level, v_active
    from sst.support_team where id = p_staff_id;
    if (v_level <> 1 or not v_active)
       and not exists (select 1 from sst.support_team where user_level_id = 1 and is_active and not is_system_account and id <> p_staff_id) then
        return lkp.fn_fail('last_manager', 'This is the last active manager - the change would lock everyone out of the Managers part.');
    end if;

    update sst.support_team
       set full_name               = coalesce(p_full_name, full_name),
           email                   = coalesce(p_email, email),
           user_level_id           = v_level,
           can_use_service_app     = coalesce(p_can_use_service_app, can_use_service_app),
           can_use_counselling_app = coalesce(p_can_use_counselling_app, can_use_counselling_app),
           is_active               = v_active,
           last_working_date       = coalesce(p_last_working_date, last_working_date),
           modified_by_id          = p_by
     where id = p_staff_id;
    return lkp.fn_ok(case when not v_active then 'User disabled.' else 'User updated.' end);
exception when unique_violation or check_violation then
    return lkp.fn_fail_from_error(sqlstate, sqlerrm);
end $$;

-- ---------- 64.4 the role of an account: the two lines only for the combined account ----------
create or replace function api.staff_set_role(p_staff_id integer, p_role text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_is_manager boolean;
begin
    if not sst.fn_i_can('StaffManage') then
        return lkp.fn_fail('manager_only', 'Only a manager or a combined account can change an account''s role.');
    end if;
    if not exists (select 1 from sst.access_roles where code = p_role) then
        return lkp.fn_fail('role_invalid', 'Unknown role.');
    end if;
    if exists (select 1 from sst.support_team where id = p_staff_id and is_system_account) then
        return lkp.fn_fail('system_account', 'The automation account keeps its role.');
    end if;

    v_is_manager := sst.fn_i_can('Manager');
    if not v_is_manager then
        -- a combined account: the two lines only, and never a manager's or another combined account's row
        if p_role not in ('support_service', 'counselling') then
            return lkp.fn_fail('manager_only', 'A combined account can only set the two lines'' roles.');
        end if;
        if p_staff_id = sst.fn_current_staff_id() then
            return lkp.fn_fail('own_account', 'You cannot change your own role.');
        end if;
        if exists (select 1 from sst.support_team
                    where id = p_staff_id and (user_level_id = 1 or access_role = 'combined')) then
            return lkp.fn_fail('manager_only', 'Only a manager can change a manager or a combined account.');
        end if;
    end if;

    update sst.support_team set access_role = p_role where id = p_staff_id;
    if not found then return lkp.fn_fail('not_found', 'Account not found.'); end if;
    return lkp.fn_ok('Role saved.');
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- ---------- 64.5 the list of accounts opens for the combined account ----------
drop view if exists api.staff_list;
create view api.staff_list as
select staff_id, user_code, username, full_name, email, user_level_id, user_level, can_use_service_app, can_use_counselling_app,
       must_change_password, last_login_at, password_changed_at, join_date, last_working_date, is_system_account, is_active, person_id,
       can_edit_course_pages, can_publish_course_pages, can_manage_courses, can_manage_rounds,
       access_role, can_add_people, can_book_course
from sst.vw_staff_list
where not is_system_account and (select sst.fn_i_can('StaffManage'));
grant select on api.staff_list to authenticated;

-- ---------- 64.6 api.me says whether this account may manage the accounts ----------
create or replace view api.me as
select s.id as staff_id, s.user_code, s.username, s.full_name, s.email, s.user_level_id,
       ul.level_name as user_level, ul.name_ar as user_level_ar,
       s.user_level_id = 1 as is_manager,
       s.access_role, ar.name_ar as access_role_ar, ar.name_en as access_role_en,
       ar.can_service, ar.can_counselling, ar.is_combined,
       s.can_use_service_app, s.can_use_counselling_app, s.must_change_password, s.last_login_at,
       (sst.fn_i_can('PagesEdit') or sst.fn_i_can('PagesPublish') or sst.fn_i_can('CoursesManage')
        or sst.fn_i_can('RoundsManage') or sst.fn_i_can('Instructor')) as can_edit_pages,
       sst.fn_i_can('Instructor') as is_instructor,
       sst.fn_i_can('PagesEdit') as can_write_pages,
       sst.fn_i_can('PagesPublish') as can_publish_pages,
       sst.fn_i_can('CoursesManage') as can_manage_courses,
       sst.fn_i_can('RoundsManage') as can_manage_rounds,
       s.person_id,
       sst.fn_i_can('PeopleAdd') as can_add_people,
       sst.fn_i_can('BookCourse') as can_book_course,
       sst.fn_i_can('StaffManage') as can_manage_staff
from sst.support_team s
join lkp.user_levels ul on ul.id = s.user_level_id
join sst.access_roles ar on ar.code = s.access_role
where s.id = sst.fn_current_staff_id();
grant select on api.me to authenticated;

-- what the change looks like ---------------------------------------------------------------------------
select s.username, s.access_role, s.user_level_id,
       sst.fn_has_access(s.id, 'StaffManage') as can_manage_staff,
       sst.fn_has_access(s.id, 'Manager')      as is_manager
from sst.support_team s
where not s.is_system_account and s.is_active
order by s.user_level_id, s.username;

-- ---------- 64.7 creating an account and resetting its password: the same two-line limits ----------
--   The rules behind the server part are patched, not rewritten, so everything else in them stays as it is.
--   Also: p_by must be the signed-in account. The server part (service key) has no signed-in user, so the
--   check does not fire for it; a browser that calls these two directly cannot pass someone else's id.
do $patch$
declare v_def text; v_new text;
begin
    -- 1. sst.create_staff: a combined account may create the two lines only, never a manager
    v_def := pg_get_functiondef('sst.create_staff'::regproc);
    if position('StaffManage' in v_def) = 0 then
        v_new := replace(v_def,
            'IF NOT v_bootstrap AND NOT sst.fn_has_access(p_by, ''Manager'') THEN',
            'IF NOT v_bootstrap AND NOT sst.fn_has_access(p_by, ''StaffManage'') THEN');
        if v_new = v_def then raise exception 'migration 64: create_staff access check not found'; end if;
        v_def := v_new;
        v_new := replace(v_def,
            '    IF v_bootstrap AND p_user_level_id IS DISTINCT FROM 1 THEN',
            '    IF NOT v_bootstrap AND NOT sst.fn_has_access(p_by, ''Manager'') AND coalesce(p_user_level_id, 2) = 1 THEN' || chr(10) ||
            '        RETURN lkp.fn_fail(''manager_only'', ''Only a manager can create a manager.'');' || chr(10) ||
            '    END IF;' || chr(10) ||
            '    IF p_by IS NOT NULL AND sst.fn_current_staff_id() IS NOT NULL AND p_by <> sst.fn_current_staff_id() THEN' || chr(10) ||
            '        RETURN lkp.fn_fail(''not_allowed'', ''The account does not match the signed-in user.'');' || chr(10) ||
            '    END IF;' || chr(10) ||
            '    IF v_bootstrap AND p_user_level_id IS DISTINCT FROM 1 THEN');
        if v_new = v_def then raise exception 'migration 64: create_staff bootstrap block not found'; end if;
        execute v_new;
    end if;

    -- 2. sst.reset_password: the same limits, and never a manager's or another combined account's password
    v_def := pg_get_functiondef('sst.reset_password'::regproc);
    if position('StaffManage' in v_def) = 0 then
        v_new := replace(v_def,
            'IF NOT sst.fn_has_access(p_by, ''Manager'') THEN RETURN lkp.fn_fail(''manager_only'', ''Only a manager can reset passwords.''); END IF;',
            'IF NOT sst.fn_has_access(p_by, ''StaffManage'') THEN RETURN lkp.fn_fail(''manager_only'', ''Only a manager or a combined account can reset passwords.''); END IF;' || chr(10) ||
            '    IF p_by IS NOT NULL AND sst.fn_current_staff_id() IS NOT NULL AND p_by <> sst.fn_current_staff_id() THEN' || chr(10) ||
            '        RETURN lkp.fn_fail(''not_allowed'', ''The account does not match the signed-in user.'');' || chr(10) ||
            '    END IF;' || chr(10) ||
            '    IF NOT sst.fn_has_access(p_by, ''Manager'') AND EXISTS (' || chr(10) ||
            '           SELECT 1 FROM sst.support_team WHERE id = p_staff_id AND (user_level_id = 1 OR access_role = ''combined'')) THEN' || chr(10) ||
            '        RETURN lkp.fn_fail(''manager_only'', ''Only a manager can reset a manager or a combined account.'');' || chr(10) ||
            '    END IF;');
        if v_new = v_def then raise exception 'migration 64: reset_password access check not found'; end if;
        execute v_new;
    end if;
end $patch$;

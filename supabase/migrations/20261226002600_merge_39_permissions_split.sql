-- =====================================================================================================
-- SUPPORT SERVICE + COUNSELLING  |  migration 23: the permissions as three separate switches
--   1. Add / edit courses            (can_manage_courses)   - a new course also gets its first round
--   2. Add / edit rounds             (can_manage_rounds)    - NEW: before, part of "courses"
--   3. Edit & publish course pages   (can_edit_course_pages + can_publish_course_pages, always set together)
--   Every switch starts OFF. Whoever already had "courses" keeps rounds too (nothing taken away silently).
-- =====================================================================================================

ALTER TABLE sst.support_team ADD COLUMN can_manage_rounds boolean NOT NULL DEFAULT false;
UPDATE sst.support_team SET can_manage_rounds = true WHERE can_manage_courses;
UPDATE sst.support_team
   SET can_edit_course_pages = true, can_publish_course_pages = true
 WHERE can_edit_course_pages <> can_publish_course_pages;   -- the two are one switch now

-- ---------- access check: + RoundsManage ----------
CREATE OR REPLACE FUNCTION sst.fn_has_access(p_staff_id integer, p_app text) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
    SELECT coalesce((
        SELECT CASE p_app
                   WHEN 'Any'         THEN true
                   WHEN 'Service'     THEN s.can_use_service_app
                   WHEN 'Counselling' THEN s.can_use_counselling_app
                   WHEN 'Manager'     THEN s.user_level_id = 1 AND NOT s.is_system_account
                   WHEN 'Instructor'  THEN s.person_id IS NOT NULL AND EXISTS (
                                               SELECT 1 FROM prg.person_roles pr JOIN lkp.person_roles lr ON lr.id = pr.role_id
                                               WHERE pr.person_id = s.person_id AND lr.role_name = 'Instructor')
                   WHEN 'CourseSite'  THEN s.can_use_service_app OR (s.user_level_id = 1 AND NOT s.is_system_account)
                                           OR (s.person_id IS NOT NULL AND EXISTS (
                                               SELECT 1 FROM prg.person_roles pr JOIN lkp.person_roles lr ON lr.id = pr.role_id
                                               WHERE pr.person_id = s.person_id AND lr.role_name = 'Instructor'))
                   WHEN 'PagesEdit'     THEN (s.user_level_id = 1 AND NOT s.is_system_account) OR (s.can_use_service_app AND s.can_edit_course_pages)
                   WHEN 'PagesPublish'  THEN (s.user_level_id = 1 AND NOT s.is_system_account) OR (s.can_use_service_app AND s.can_publish_course_pages)
                   WHEN 'CoursesManage' THEN (s.user_level_id = 1 AND NOT s.is_system_account) OR (s.can_use_service_app AND s.can_manage_courses)
                   WHEN 'RoundsManage'  THEN (s.user_level_id = 1 AND NOT s.is_system_account) OR (s.can_use_service_app AND s.can_manage_rounds)
                   WHEN 'PagesImages'   THEN (s.user_level_id = 1 AND NOT s.is_system_account) OR (s.can_use_service_app AND s.can_edit_course_pages)
                                             OR (s.person_id IS NOT NULL AND EXISTS (
                                                 SELECT 1 FROM prg.person_roles pr JOIN lkp.person_roles lr ON lr.id = pr.role_id
                                                 WHERE pr.person_id = s.person_id AND lr.role_name = 'Instructor'))
                   ELSE false END
        FROM sst.support_team s WHERE s.id = p_staff_id AND s.is_active), false)
$$;

-- ---------- the round rules follow "rounds" ----------
DO $patch$
DECLARE v_def text; v_new text; f text;
BEGIN
    -- adding / changing a round: the rounds permission
    --   (exception: the FIRST round made together with a new course belongs to "add course")
    FOREACH f IN ARRAY ARRAY['prg.create_round', 'prg.update_round'] LOOP
        v_def := pg_get_functiondef(f::regproc);
        v_new := replace(v_def, 'sst.fn_has_access(p_by, ''CoursesManage'')',
                         CASE f WHEN 'prg.create_round'
                              THEN '(sst.fn_has_access(p_by, ''RoundsManage'') OR (current_setting(''prg.first_round'', true) = ''on'' AND sst.fn_has_access(p_by, ''CoursesManage'')))'
                              ELSE 'sst.fn_has_access(p_by, ''RoundsManage'')' END);
        IF v_new = v_def THEN RAISE EXCEPTION 'migration 23: courses check not found in %', f; END IF;
        EXECUTE v_new;
    END LOOP;

    -- the new course + its first round: mark the first round for create_round, then clear the mark
    v_def := pg_get_functiondef('prg.create_course_with_first_round'::regproc);
    v_new := replace(v_def,
        'r := prg.create_round((c ->> ''content_id'')::integer,',
        'PERFORM set_config(''prg.first_round'', ''on'', true);
        r := prg.create_round((c ->> ''content_id'')::integer,');
    v_new := replace(v_new,
        '        IF NOT (r ->> ''ok'')::boolean THEN
            RAISE EXCEPTION',
        '        PERFORM set_config(''prg.first_round'', '''', true);
        IF NOT (r ->> ''ok'')::boolean THEN
            RAISE EXCEPTION');
    IF v_new = v_def OR position('prg.first_round'', '''', true)' IN v_new) = 0 THEN
        RAISE EXCEPTION 'migration 23: create_course_with_first_round not patched';
    END IF;
    EXECUTE v_new;

    -- choosing a round leader from all people (gives the Instructor role): the rounds permission
    v_def := pg_get_functiondef('prg.assign_role'::regproc);
    v_new := replace(v_def, 'sst.fn_has_access(p_by, ''CoursesManage'')', 'sst.fn_has_access(p_by, ''RoundsManage'')');
    IF v_new = v_def THEN RAISE EXCEPTION 'migration 23: assign_role check not found'; END IF;
    EXECUTE v_new;
END $patch$;

-- ---------- the rule of the Permissions page: three switches ----------
DROP FUNCTION api.staff_permissions_set(integer, boolean, boolean, boolean);
DROP FUNCTION sst.set_staff_permissions(integer, boolean, boolean, boolean, integer);

CREATE OR REPLACE FUNCTION sst.set_staff_permissions(
    p_staff_id       integer,
    p_manage_courses boolean,
    p_manage_rounds  boolean,
    p_course_pages   boolean,          -- edit AND publish course pages
    p_by             integer DEFAULT NULL
) RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE s record;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Manager') THEN RETURN lkp.fn_fail('manager_only', 'Only a manager can change permissions.'); END IF;
    SELECT * INTO s FROM sst.support_team WHERE id = p_staff_id AND NOT is_system_account FOR UPDATE;
    IF s.id IS NULL THEN RETURN lkp.fn_fail('user_not_found', 'User not found.'); END IF;
    IF s.user_level_id = 1 THEN RETURN lkp.fn_fail('manager_has_all', 'A manager already has every permission.'); END IF;
    IF NOT s.can_use_service_app AND (coalesce(p_manage_courses, false) OR coalesce(p_manage_rounds, false) OR coalesce(p_course_pages, false)) THEN
        RETURN lkp.fn_fail('needs_service_part', 'Give this user the Support Service part first.');
    END IF;
    UPDATE sst.support_team
       SET can_manage_courses       = coalesce(p_manage_courses, false),
           can_manage_rounds        = coalesce(p_manage_rounds, false),
           can_edit_course_pages    = coalesce(p_course_pages, false),
           can_publish_course_pages = coalesce(p_course_pages, false),
           modified_by_id           = p_by
     WHERE id = p_staff_id;
    RETURN lkp.fn_ok('Permissions saved.');
END $$;
REVOKE ALL ON FUNCTION sst.set_staff_permissions(integer, boolean, boolean, boolean, integer) FROM PUBLIC;
SELECT lkp.make_api_wrapper('staff_permissions_set');

-- ---------- views: + can_manage_rounds ----------
CREATE OR REPLACE VIEW sst.vw_staff_list AS
SELECT s.id AS staff_id, s.user_code, s.username, s.full_name, s.email, s.user_level_id, ul.level_name AS user_level,
       s.can_use_service_app, s.can_use_counselling_app, s.must_change_password, s.last_login_at, s.password_changed_at,
       s.join_date, s.last_working_date, s.is_system_account, s.is_active, s.person_id,
       s.can_edit_course_pages, s.can_publish_course_pages, s.can_manage_courses, s.can_manage_rounds
FROM sst.support_team s JOIN lkp.user_levels ul ON ul.id = s.user_level_id;

CREATE OR REPLACE VIEW api.staff_list AS
SELECT staff_id, user_code, username, full_name, email, user_level_id, user_level, can_use_service_app, can_use_counselling_app,
       must_change_password, last_login_at, password_changed_at, join_date, last_working_date, is_system_account, is_active, person_id,
       can_edit_course_pages, can_publish_course_pages, can_manage_courses, can_manage_rounds
FROM sst.vw_staff_list
WHERE NOT is_system_account AND (SELECT sst.fn_i_can('Manager'));

CREATE OR REPLACE VIEW api.me AS
SELECT s.id AS staff_id, s.user_code, s.username, s.full_name, s.email, s.user_level_id, ul.level_name AS user_level, ul.name_ar AS user_level_ar,
       s.user_level_id = 1 AS is_manager, s.can_use_service_app, s.can_use_counselling_app, s.must_change_password, s.last_login_at,
       (sst.fn_i_can('PagesEdit') OR sst.fn_i_can('PagesPublish') OR sst.fn_i_can('CoursesManage') OR sst.fn_i_can('RoundsManage')
        OR sst.fn_i_can('Instructor')) AS can_edit_pages,
       sst.fn_i_can('Instructor') AS is_instructor,
       sst.fn_i_can('PagesEdit') AS can_write_pages,
       sst.fn_i_can('PagesPublish') AS can_publish_pages,
       sst.fn_i_can('CoursesManage') AS can_manage_courses,
       sst.fn_i_can('RoundsManage') AS can_manage_rounds
FROM sst.support_team s JOIN lkp.user_levels ul ON ul.id = s.user_level_id
WHERE s.id = sst.fn_current_staff_id();

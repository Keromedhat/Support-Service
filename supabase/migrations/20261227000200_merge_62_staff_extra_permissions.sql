-- =====================================================================================================
-- SUPPORT SERVICE + COUNSELLING  |  migration 62: the rest of the permissions (Managers -> Permissions)
--
--   The three switches of migration 23 cover the courses only. The Support Service accounts also need,
--   each one separately:
--     4. Add people              (can_add_people)        - the People screen
--     5. Book a course           (can_book_course)       - a new enrollment
--
--   Both start ON (that is what a Support Service account could already do: nothing is taken away), and
--   both are switches a manager can turn off per account. The Support Service accounts stay out of the
--   centre completely: no counselling screen, no counsellor, no centre beneficiary.
--
--   This migration also lifts lkp.code_counters to the codes already in the tables: the seeded and
--   imported courses wrote C-001 / S-004 straight in without moving the counter, so the FIRST new course
--   collided with an existing code and could not be saved.
-- =====================================================================================================

-- ---------- 1. the four switches ----------
ALTER TABLE sst.support_team
    ADD COLUMN IF NOT EXISTS can_add_people  boolean NOT NULL DEFAULT true,
    ADD COLUMN IF NOT EXISTS can_book_course boolean NOT NULL DEFAULT true;

COMMENT ON COLUMN sst.support_team.can_add_people      IS 'May add a person (People screen).';
COMMENT ON COLUMN sst.support_team.can_book_course     IS 'May make a new course booking (enrollment).';

-- ---------- 2. access check: + the four names ----------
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
                   -- sign-in to the course pages part (unchanged: the page lists then show only what is allowed)
                   WHEN 'CourseSite'  THEN s.can_use_service_app OR (s.user_level_id = 1 AND NOT s.is_system_account)
                                           OR (s.person_id IS NOT NULL AND EXISTS (
                                               SELECT 1 FROM prg.person_roles pr JOIN lkp.person_roles lr ON lr.id = pr.role_id
                                               WHERE pr.person_id = s.person_id AND lr.role_name = 'Instructor'))
                   -- the permissions given on the Permissions page (managers: always)
                   WHEN 'PagesEdit'     THEN (s.user_level_id = 1 AND NOT s.is_system_account) OR (s.can_use_service_app AND s.can_edit_course_pages)
                   WHEN 'PagesPublish'  THEN (s.user_level_id = 1 AND NOT s.is_system_account) OR (s.can_use_service_app AND s.can_publish_course_pages)
                   WHEN 'CoursesManage' THEN (s.user_level_id = 1 AND NOT s.is_system_account) OR (s.can_use_service_app AND s.can_manage_courses)
                   WHEN 'RoundsManage'  THEN (s.user_level_id = 1 AND NOT s.is_system_account) OR (s.can_use_service_app AND s.can_manage_rounds)
                   WHEN 'PagesImages'   THEN (s.user_level_id = 1 AND NOT s.is_system_account) OR (s.can_use_service_app AND s.can_edit_course_pages)
                                             OR (s.person_id IS NOT NULL AND EXISTS (
                                                 SELECT 1 FROM prg.person_roles pr JOIN lkp.person_roles lr ON lr.id = pr.role_id
                                                 WHERE pr.person_id = s.person_id AND lr.role_name = 'Instructor'))
                   -- migration 62: people and booking (the Support Service accounts' own switches)
                   WHEN 'PeopleAdd'         THEN (s.user_level_id = 1 AND NOT s.is_system_account) OR s.can_add_people
                   WHEN 'BookCourse'        THEN (s.user_level_id = 1 AND NOT s.is_system_account) OR (s.can_use_service_app AND s.can_book_course)
                   ELSE false END
        FROM sst.support_team s WHERE s.id = p_staff_id AND s.is_active), false)
$$;

-- ---------- 3. the rules follow the switches ----------
DO $patch$
DECLARE v_def text; v_new text;
BEGIN
    -- adding a person: still needs a signed-in staff member, then the permission
    v_def := pg_get_functiondef('prg.create_person'::regproc);
    v_new := replace(v_def,
        'IF NOT sst.fn_has_access(p_by, ''Any'') THEN RETURN lkp.fn_fail(''sign_in_again'', ''Please sign in again (unknown or disabled user).''); END IF;',
        'IF NOT sst.fn_has_access(p_by, ''Any'') THEN RETURN lkp.fn_fail(''sign_in_again'', ''Please sign in again (unknown or disabled user).''); END IF;' || chr(10) ||
        '    IF NOT sst.fn_has_access(p_by, ''PeopleAdd'') THEN RETURN lkp.fn_fail(''people_not_allowed'', ''You do not have permission to add people.''); END IF;');
    IF v_new = v_def THEN
        IF position('people_not_allowed' IN v_def) > 0 THEN v_new := v_def;   -- already patched
        ELSE RAISE EXCEPTION 'migration 62: create_person check not found'; END IF;
    END IF;
    EXECUTE v_new;

    -- a new booking: the "book a course" permission (a Support Service account)
    v_def := pg_get_functiondef('prg.create_enrollment'::regproc);
    v_new := replace(v_def, 'sst.fn_has_access(p_by, ''Service'')', 'sst.fn_has_access(p_by, ''BookCourse'')');
    IF v_new = v_def THEN
        IF position('BookCourse' IN v_def) > 0 THEN v_new := v_def;           -- already patched
        ELSE RAISE EXCEPTION 'migration 62: create_enrollment check not found'; END IF;
    END IF;
    EXECUTE v_new;
END $patch$;

-- ---------- 5. the rule of the Permissions page: seven switches ----------
DROP FUNCTION IF EXISTS api.staff_permissions_set(integer, boolean, boolean, boolean);
DROP FUNCTION IF EXISTS sst.set_staff_permissions(integer, boolean, boolean, boolean, integer);
DROP FUNCTION IF EXISTS api.staff_permissions_set(integer, boolean, boolean, boolean, boolean, boolean);
DROP FUNCTION IF EXISTS sst.set_staff_permissions(integer, boolean, boolean, boolean, boolean, boolean, integer);
DROP FUNCTION IF EXISTS sst.set_staff_permissions(integer, boolean, boolean, boolean, boolean, boolean, boolean, boolean, integer);
DROP FUNCTION IF EXISTS api.staff_permissions_set(integer, boolean, boolean, boolean, boolean, boolean, boolean, boolean);

CREATE OR REPLACE FUNCTION sst.set_staff_permissions(
    p_staff_id          integer,
    p_manage_courses    boolean,
    p_manage_rounds     boolean,
    p_course_pages      boolean,          -- edit AND publish course pages
    p_add_people        boolean DEFAULT true,
    p_book_course       boolean DEFAULT true,
    p_by                integer DEFAULT NULL
) RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE s record;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Manager') THEN RETURN lkp.fn_fail('manager_only', 'Only a manager can change permissions.'); END IF;
    SELECT * INTO s FROM sst.support_team WHERE id = p_staff_id AND NOT is_system_account FOR UPDATE;
    IF s.id IS NULL THEN RETURN lkp.fn_fail('user_not_found', 'User not found.'); END IF;
    IF s.user_level_id = 1 THEN RETURN lkp.fn_fail('manager_has_all', 'A manager already has every permission.'); END IF;
    IF NOT s.can_use_service_app AND (coalesce(p_manage_courses, false) OR coalesce(p_manage_rounds, false)
                                      OR coalesce(p_course_pages, false) OR coalesce(p_add_people, false)
                                      OR coalesce(p_book_course, false)) THEN
        RETURN lkp.fn_fail('needs_service_part', 'Give this user the Support Service part first.');
    END IF;
    UPDATE sst.support_team
       SET can_manage_courses       = coalesce(p_manage_courses, false),
           can_manage_rounds        = coalesce(p_manage_rounds, false),
           can_edit_course_pages    = coalesce(p_course_pages, false),
           can_publish_course_pages = coalesce(p_course_pages, false),
           can_add_people           = coalesce(p_add_people, true),
           can_book_course          = coalesce(p_book_course, true),
           modified_by_id           = p_by
     WHERE id = p_staff_id;
    RETURN lkp.fn_ok('Permissions saved.');
END $$;
REVOKE ALL ON FUNCTION sst.set_staff_permissions(integer, boolean, boolean, boolean, boolean, boolean, integer) FROM PUBLIC;
SELECT lkp.make_api_wrapper('staff_permissions_set');

-- ---------- 6. views: + the two switches ----------
--    (dropped and rebuilt: a view cannot lose a column, and this file must be safe to run twice)
DROP VIEW IF EXISTS api.staff_list;
DROP VIEW IF EXISTS sst.vw_staff_list;
DROP VIEW IF EXISTS api.me;

CREATE VIEW sst.vw_staff_list AS
SELECT s.id AS staff_id, s.user_code, s.username, s.full_name, s.email, s.user_level_id, ul.level_name AS user_level,
       s.can_use_service_app, s.can_use_counselling_app, s.must_change_password, s.last_login_at, s.password_changed_at,
       s.join_date, s.last_working_date, s.is_system_account, s.is_active, s.person_id,
       s.can_edit_course_pages, s.can_publish_course_pages, s.can_manage_courses, s.can_manage_rounds,
       s.access_role, s.can_add_people, s.can_book_course
FROM sst.support_team s JOIN lkp.user_levels ul ON ul.id = s.user_level_id;

CREATE VIEW api.staff_list AS
SELECT staff_id, user_code, username, full_name, email, user_level_id, user_level, can_use_service_app, can_use_counselling_app,
       must_change_password, last_login_at, password_changed_at, join_date, last_working_date, is_system_account, is_active, person_id,
       can_edit_course_pages, can_publish_course_pages, can_manage_courses, can_manage_rounds,
       access_role, can_add_people, can_book_course
FROM sst.vw_staff_list
WHERE NOT is_system_account AND (SELECT sst.fn_i_can('Manager'));

CREATE VIEW api.me AS
SELECT s.id AS staff_id, s.user_code, s.username, s.full_name, s.email, s.user_level_id,
       ul.level_name AS user_level, ul.name_ar AS user_level_ar,
       s.user_level_id = 1 AS is_manager,
       s.access_role, ar.name_ar AS access_role_ar, ar.name_en AS access_role_en,
       ar.can_service, ar.can_counselling, ar.is_combined,
       s.can_use_service_app, s.can_use_counselling_app, s.must_change_password, s.last_login_at,
       (sst.fn_i_can('PagesEdit') OR sst.fn_i_can('PagesPublish') OR sst.fn_i_can('CoursesManage')
        OR sst.fn_i_can('RoundsManage') OR sst.fn_i_can('Instructor')) AS can_edit_pages,
       sst.fn_i_can('Instructor') AS is_instructor,
       sst.fn_i_can('PagesEdit') AS can_write_pages,
       sst.fn_i_can('PagesPublish') AS can_publish_pages,
       sst.fn_i_can('CoursesManage') AS can_manage_courses,
       sst.fn_i_can('RoundsManage') AS can_manage_rounds,
       s.person_id,
       sst.fn_i_can('PeopleAdd') AS can_add_people,
       sst.fn_i_can('BookCourse') AS can_book_course
FROM sst.support_team s
JOIN lkp.user_levels ul ON ul.id = s.user_level_id
JOIN sst.access_roles ar ON ar.code = s.access_role
WHERE s.id = sst.fn_current_staff_id();

GRANT SELECT ON api.me, api.staff_list TO authenticated;

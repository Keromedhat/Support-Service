-- =====================================================================================================
-- SUPPORT SERVICE + COUNSELLING  |  migration 22: permissions per receptionist (Managers -> Permissions)
--   A manager gives each receptionist (Service user) any of three permissions:
--     1. Edit course pages      - the text, images and form questions of the public course pages
--     2. Publish course pages   - show / hide a course on the public site
--     3. Add / edit courses     - courses and their rounds (before: managers only)
--   Managers can always do all three. Instructors keep their own right on the courses they lead.
--   Start: NOBODY has them (before this, every receptionist could edit and publish every course page).
--   Every change is kept by the existing history of sst.support_team (who, when, old -> new).
-- =====================================================================================================

-- ---------- 1. the three permissions ----------
ALTER TABLE sst.support_team
    ADD COLUMN can_edit_course_pages    boolean NOT NULL DEFAULT false,
    ADD COLUMN can_publish_course_pages boolean NOT NULL DEFAULT false,
    ADD COLUMN can_manage_courses       boolean NOT NULL DEFAULT false;

-- ---------- 2. access check: 4 new names ----------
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
                   -- course images: whoever may write some course page (instructors for their own courses)
                   WHEN 'PagesImages'   THEN (s.user_level_id = 1 AND NOT s.is_system_account) OR (s.can_use_service_app AND s.can_edit_course_pages)
                                             OR (s.person_id IS NOT NULL AND EXISTS (
                                                 SELECT 1 FROM prg.person_roles pr JOIN lkp.person_roles lr ON lr.id = pr.role_id
                                                 WHERE pr.person_id = s.person_id AND lr.role_name = 'Instructor'))
                   ELSE false END
        FROM sst.support_team s WHERE s.id = p_staff_id AND s.is_active), false)
$$;

-- the instructor who leads a round of this course
CREATE OR REPLACE FUNCTION prg.fn_leads_course(p_by integer, p_content_id integer) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
    SELECT sst.fn_has_access(p_by, 'Instructor') AND EXISTS (
               SELECT 1 FROM prg.rounds r JOIN sst.support_team s ON s.id = p_by
               WHERE r.content_id = p_content_id AND r.leader_person_id = s.person_id)
$$;
REVOKE ALL ON FUNCTION prg.fn_leads_course(integer, integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION prg.fn_leads_course(integer, integer) TO authenticated;

-- write the page / questions of this course
CREATE OR REPLACE FUNCTION prg.fn_can_edit_course(p_by integer, p_content_id integer) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
    SELECT sst.fn_has_access(p_by, 'PagesEdit') OR prg.fn_leads_course(p_by, p_content_id)
$$;

-- show / hide this course on the public site
CREATE OR REPLACE FUNCTION prg.fn_can_publish_course(p_by integer, p_content_id integer) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
    SELECT sst.fn_has_access(p_by, 'PagesPublish') OR prg.fn_leads_course(p_by, p_content_id)
$$;
REVOKE ALL ON FUNCTION prg.fn_can_publish_course(integer, integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION prg.fn_can_publish_course(integer, integer) TO authenticated;

-- ---------- 3. the rules follow the permissions ----------
DO $patch$
DECLARE
    v_def text; v_new text; f text;
BEGIN
    -- publishing needs the publish permission (not the edit one)
    v_def := pg_get_functiondef('prg.publish_course_page'::regproc);
    v_new := replace(v_def, 'IF NOT prg.fn_can_edit_course(p_by, p_content_id) THEN',
                            'IF NOT prg.fn_can_publish_course(p_by, p_content_id) THEN');
    IF v_new = v_def THEN RAISE EXCEPTION 'migration 22: publish_course_page check not found'; END IF;
    EXECUTE v_new;

    -- courses and rounds: "manager" becomes "manager or a receptionist with the permission"
    FOREACH f IN ARRAY ARRAY['prg.create_content', 'prg.update_content', 'prg.create_round', 'prg.update_round',
                             'prg.create_course_with_first_round'] LOOP
        v_def := pg_get_functiondef(f::regproc);
        v_new := replace(v_def, 'sst.fn_has_access(p_by, ''Manager'')', 'sst.fn_has_access(p_by, ''CoursesManage'')');
        IF v_new = v_def THEN RAISE EXCEPTION 'migration 22: manager check not found in %', f; END IF;
        EXECUTE v_new;
    END LOOP;

    -- choosing a round leader from all people makes them an instructor: allowed with the courses permission too
    v_def := pg_get_functiondef('prg.assign_role'::regproc);
    v_new := replace(v_def, 'IF NOT sst.fn_has_access(p_by, ''Manager'') THEN',
                            'IF NOT (sst.fn_has_access(p_by, ''Manager'') OR (p_role_name = ''Instructor'' AND sst.fn_has_access(p_by, ''CoursesManage''))) THEN');
    IF v_new = v_def THEN RAISE EXCEPTION 'migration 22: assign_role check not found'; END IF;
    EXECUTE v_new;
    -- (the price of a round that already has people stays a manager decision: prg.change_round_price is unchanged)
END $patch$;

-- the course images follow "edit course pages"
DO $storage$
BEGIN
    IF to_regclass('storage.objects') IS NULL THEN RETURN; END IF;
    DROP POLICY IF EXISTS course_images_insert ON storage.objects;
    DROP POLICY IF EXISTS course_images_update ON storage.objects;
    DROP POLICY IF EXISTS course_images_delete ON storage.objects;
    EXECUTE $p$CREATE POLICY course_images_insert ON storage.objects FOR INSERT TO authenticated
             WITH CHECK (bucket_id = 'course-images' AND sst.fn_i_can('PagesImages'))$p$;
    EXECUTE $p$CREATE POLICY course_images_update ON storage.objects FOR UPDATE TO authenticated
             USING (bucket_id = 'course-images' AND sst.fn_i_can('PagesImages'))$p$;
    EXECUTE $p$CREATE POLICY course_images_delete ON storage.objects FOR DELETE TO authenticated
             USING (bucket_id = 'course-images' AND sst.fn_i_can('PagesImages'))$p$;
END $storage$;

-- ---------- 4. the rule of the Permissions page ----------
CREATE OR REPLACE FUNCTION sst.set_staff_permissions(
    p_staff_id         integer,
    p_edit_pages       boolean,
    p_publish_pages    boolean,
    p_manage_courses   boolean,
    p_by               integer DEFAULT NULL
) RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE s record;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Manager') THEN RETURN lkp.fn_fail('manager_only', 'Only a manager can change permissions.'); END IF;
    SELECT * INTO s FROM sst.support_team WHERE id = p_staff_id AND NOT is_system_account FOR UPDATE;
    IF s.id IS NULL THEN RETURN lkp.fn_fail('user_not_found', 'User not found.'); END IF;
    IF s.user_level_id = 1 THEN RETURN lkp.fn_fail('manager_has_all', 'A manager already has every permission.'); END IF;
    IF NOT s.can_use_service_app AND (coalesce(p_edit_pages, false) OR coalesce(p_publish_pages, false) OR coalesce(p_manage_courses, false)) THEN
        RETURN lkp.fn_fail('needs_service_part', 'Give this user the Support Service part first.');
    END IF;
    UPDATE sst.support_team
       SET can_edit_course_pages    = coalesce(p_edit_pages, false),
           can_publish_course_pages = coalesce(p_publish_pages, false),
           can_manage_courses       = coalesce(p_manage_courses, false),
           modified_by_id           = p_by
     WHERE id = p_staff_id;
    RETURN lkp.fn_ok('Permissions saved.');
END $$;
REVOKE ALL ON FUNCTION sst.set_staff_permissions(integer, boolean, boolean, boolean, integer) FROM PUBLIC;

INSERT INTO lkp.api_map (api_name, rule_name) VALUES ('staff_permissions_set', 'sst.set_staff_permissions');
SELECT lkp.make_api_wrapper('staff_permissions_set');

-- ---------- 5. views ----------
-- the staff list (managers) shows the permissions
CREATE OR REPLACE VIEW sst.vw_staff_list AS
SELECT s.id AS staff_id, s.user_code, s.username, s.full_name, s.email, s.user_level_id, ul.level_name AS user_level,
       s.can_use_service_app, s.can_use_counselling_app, s.must_change_password, s.last_login_at, s.password_changed_at,
       s.join_date, s.last_working_date, s.is_system_account, s.is_active, s.person_id,
       s.can_edit_course_pages, s.can_publish_course_pages, s.can_manage_courses
FROM sst.support_team s JOIN lkp.user_levels ul ON ul.id = s.user_level_id;

CREATE OR REPLACE VIEW api.staff_list AS
SELECT staff_id, user_code, username, full_name, email, user_level_id, user_level, can_use_service_app, can_use_counselling_app,
       must_change_password, last_login_at, password_changed_at, join_date, last_working_date, is_system_account, is_active, person_id,
       can_edit_course_pages, can_publish_course_pages, can_manage_courses
FROM sst.vw_staff_list
WHERE NOT is_system_account AND (SELECT sst.fn_i_can('Manager'));

-- the signed-in user: what the menu may show
--   can_edit_pages  = may open the "Course pages" part at all (any of the permissions, or instructor)
CREATE OR REPLACE VIEW api.me AS
SELECT s.id AS staff_id, s.user_code, s.username, s.full_name, s.email, s.user_level_id, ul.level_name AS user_level, ul.name_ar AS user_level_ar,
       s.user_level_id = 1 AS is_manager, s.can_use_service_app, s.can_use_counselling_app, s.must_change_password, s.last_login_at,
       (sst.fn_i_can('PagesEdit') OR sst.fn_i_can('PagesPublish') OR sst.fn_i_can('CoursesManage') OR sst.fn_i_can('Instructor')) AS can_edit_pages,
       sst.fn_i_can('Instructor') AS is_instructor,
       sst.fn_i_can('PagesEdit') AS can_write_pages,
       sst.fn_i_can('PagesPublish') AS can_publish_pages,
       sst.fn_i_can('CoursesManage') AS can_manage_courses
FROM sst.support_team s JOIN lkp.user_levels ul ON ul.id = s.user_level_id
WHERE s.id = sst.fn_current_staff_id();

-- course pages: listed for whoever may write OR publish them; each row says which of the two
CREATE OR REPLACE VIEW api.course_pages AS
SELECT c.id AS content_id, c.content_name, c.content_code, c.segment_id, sg.segment_name, ct.type_name AS content_type, c.is_active,
       p.headline, p.summary, p.description, p.audience, p.cover_path, coalesce(p.gallery, '[]'::jsonb) AS gallery,
       coalesce(p.is_published, false) AS is_published, p.published_at, pb.full_name AS published_by,
       coalesce(p.has_draft_changes, false) AS has_draft_changes, p.modified_at, mb.full_name AS modified_by,
       (SELECT count(*) FROM prg.course_questions q WHERE q.content_id = c.id AND q.is_active) AS questions_count,
       prg.fn_can_edit_course(sst.fn_current_staff_id(), c.id) AS can_edit,
       prg.fn_can_publish_course(sst.fn_current_staff_id(), c.id) AS can_publish
FROM prg.content c
JOIN lkp.content_types ct ON ct.id = c.content_type_id
JOIN lkp.segment_types sg ON sg.id = c.segment_id
LEFT JOIN prg.course_pages p ON p.content_id = c.id
LEFT JOIN sst.support_team pb ON pb.id = p.published_by_id
LEFT JOIN sst.support_team mb ON mb.id = p.modified_by_id
WHERE prg.fn_can_edit_course(sst.fn_current_staff_id(), c.id) OR prg.fn_can_publish_course(sst.fn_current_staff_id(), c.id);

CREATE OR REPLACE VIEW api.course_questions AS
SELECT q.id AS question_id, q.content_id, q.sort_order, q.question_text, q.help_text, q.question_type, q.options, q.is_required, q.is_active, q.modified_at
FROM prg.course_questions q
WHERE prg.fn_can_edit_course(sst.fn_current_staff_id(), q.content_id) OR prg.fn_can_publish_course(sst.fn_current_staff_id(), q.content_id);

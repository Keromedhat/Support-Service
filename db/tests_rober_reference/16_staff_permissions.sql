-- TEST 16: permissions per receptionist - three switches, all OFF at the start:
--          add / edit courses, add / edit rounds, edit & publish course pages. Only a manager gives them; changes are in the history.
BEGIN;
DO $$
DECLARE u_mgr uuid := gen_random_uuid(); u_a uuid := gen_random_uuid(); u_b uuid := gen_random_uuid(); u_c uuid := gen_random_uuid();
        mgr integer; a integer; b integer; pg integer; c integer; rd integer; r jsonb;
BEGIN
    mgr := (sst.create_staff('Mona', 'mona', 1, 'mona@t.local', p_auth_user_id => u_mgr) ->> 'staff_id')::integer;
    a  := (sst.create_staff('User One', 'userone', 2, p_can_use_service_app => true, p_auth_user_id => u_a, p_by => mgr) ->> 'staff_id')::integer;
    b  := (sst.create_staff('User Two', 'usertwo', 2, p_can_use_service_app => true, p_auth_user_id => u_b, p_by => mgr) ->> 'staff_id')::integer;
    pg := (sst.create_staff('User Three', 'userthree', 2, p_can_use_service_app => true, p_auth_user_id => u_c, p_by => mgr) ->> 'staff_id')::integer;
    c := (prg.create_content('Trust', 1, 2, p_by => mgr) ->> 'content_id')::integer;

    -- start: everything off
    IF prg.fn_can_edit_course(a, c) OR prg.fn_can_publish_course(a, c) OR sst.fn_has_access(a, 'CoursesManage') OR sst.fn_has_access(a, 'RoundsManage') THEN
        RAISE EXCEPTION 'TEST FAILED [start with nothing]';
    END IF;
    r := prg.create_content('New course', 1, 2, p_by => a);
    IF (r ->> 'ok')::boolean THEN RAISE EXCEPTION 'TEST FAILED [course refused] %', r; END IF;

    -- only a manager gives permissions; a manager has all already
    r := sst.set_staff_permissions(b, true, true, true, a);
    IF r ->> 'code' <> 'manager_only' THEN RAISE EXCEPTION 'TEST FAILED [manager only] %', r; END IF;
    r := sst.set_staff_permissions(mgr, true, false, false, mgr);
    IF r ->> 'code' <> 'manager_has_all' THEN RAISE EXCEPTION 'TEST FAILED [manager has all] %', r; END IF;

    -- User 1: courses only;  User 2: rounds only;  User 3: edit & publish pages only
    PERFORM sst.set_staff_permissions(a, true, false, false, mgr);
    PERFORM sst.set_staff_permissions(b, false, true, false, mgr);
    PERFORM sst.set_staff_permissions(pg, false, false, true, mgr);

    -- courses: User 1 yes (a new course comes with its first round), User 2 no
    r := prg.create_course_with_first_round('Family Talks', 1, 1, 700, p_by => a);
    IF NOT (r ->> 'ok')::boolean OR (r ->> 'round_id') IS NULL THEN RAISE EXCEPTION 'TEST FAILED [a adds course + first round] %', r; END IF;
    r := prg.update_content(c, p_description => 'About trust', p_by => a);
    IF NOT (r ->> 'ok')::boolean THEN RAISE EXCEPTION 'TEST FAILED [a edits course] %', r; END IF;
    r := prg.create_content('Other', 1, 2, p_by => b);
    IF (r ->> 'ok')::boolean THEN RAISE EXCEPTION 'TEST FAILED [b may not add courses] %', r; END IF;

    -- rounds: User 2 yes, User 1 no (outside a new course), the mark does not stay on
    r := prg.create_round(c, 900, p_by => b);
    IF NOT (r ->> 'ok')::boolean THEN RAISE EXCEPTION 'TEST FAILED [b adds round] %', r; END IF;
    rd := (r ->> 'round_id')::integer;
    r := prg.update_round(rd, p_max_capacity => 12, p_by => b);
    IF NOT (r ->> 'ok')::boolean THEN RAISE EXCEPTION 'TEST FAILED [b edits round] %', r; END IF;
    r := prg.create_round(c, 900, p_by => a);
    IF (r ->> 'ok')::boolean THEN RAISE EXCEPTION 'TEST FAILED [a may not add rounds] %', r; END IF;
    r := prg.update_round(rd, p_max_capacity => 15, p_by => a);
    IF (r ->> 'ok')::boolean THEN RAISE EXCEPTION 'TEST FAILED [a may not edit rounds] %', r; END IF;

    -- course pages: User 3 edits and publishes; the others cannot
    r := prg.save_course_page(c, 'H', 'Summary', NULL, NULL, NULL, '[]', pg);
    IF NOT (r ->> 'ok')::boolean THEN RAISE EXCEPTION 'TEST FAILED [pg edits page] %', r; END IF;
    r := prg.publish_course_page(c, true, pg);
    IF NOT (r ->> 'ok')::boolean THEN RAISE EXCEPTION 'TEST FAILED [pg publishes] %', r; END IF;
    r := prg.save_course_page(c, 'H2', 'Summary', NULL, NULL, NULL, '[]', a);
    IF r ->> 'code' <> 'no_course_access' THEN RAISE EXCEPTION 'TEST FAILED [a may not edit pages] %', r; END IF;
    r := prg.publish_course_page(c, false, b);
    IF r ->> 'code' <> 'no_course_access' THEN RAISE EXCEPTION 'TEST FAILED [b may not publish] %', r; END IF;

    -- turning a switch off works at once
    PERFORM sst.set_staff_permissions(b, false, false, false, mgr);
    IF sst.fn_has_access(b, 'RoundsManage') THEN RAISE EXCEPTION 'TEST FAILED [taken back]'; END IF;

    -- the change is in the history
    IF NOT EXISTS (SELECT 1 FROM logs.change_history WHERE table_name LIKE '%support_team' AND record_id = b AND changed_by_id = mgr
                   AND (old_values ->> 'can_manage_rounds') = 'true' AND (new_values ->> 'can_manage_rounds') = 'false') THEN
        RAISE EXCEPTION 'TEST FAILED [history]';
    END IF;
END $$;
ROLLBACK;
\echo 'TEST 16 PASSED: three permission switches (courses / rounds / course pages), off at the start, managers only, in the history.'

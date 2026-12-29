-- TEST 13: the public course site - pages, questions, publish, instructors' access, applying (new / returning / child),
--          the Client ID shown only to new clients, answers checked and kept, the public sees nothing personal.
BEGIN;
DO $$
DECLARE u_mgr uuid := gen_random_uuid(); u_rec uuid := gen_random_uuid(); u_ins uuid := gen_random_uuid(); u_ins2 uuid := gen_random_uuid();
        mgr integer; rec integer; ins integer; ins2 integer; lead integer; other integer; c integer; c2 integer; rd integer; rd2 integer;
        q1 integer; q2 integer; q3 integer; r jsonb; code text; v_enr integer;
BEGIN
    mgr := (sst.create_staff('Mona', 'mona', 1, 'mona@t.local', p_auth_user_id => u_mgr) ->> 'staff_id')::integer;
    rec := (sst.create_staff('Rana', 'rana', 2, p_can_use_service_app => true, p_auth_user_id => u_rec, p_by => mgr) ->> 'staff_id')::integer;
    PERFORM sst.set_staff_permissions(rec, false, false, true, mgr);   -- migration 23: courses, rounds, course pages
    lead  := (prg.create_person('Dr Leader Test', '01011112222', p_birth_date => '1980-01-01', p_gender => 'F', p_by => mgr) ->> 'person_id')::integer;
    other := (prg.create_person('Dr Other Test', '01011113333', p_birth_date => '1980-01-01', p_gender => 'M', p_by => mgr) ->> 'person_id')::integer;
    PERFORM prg.assign_role(lead, 'Instructor', mgr);
    PERFORM prg.assign_role(other, 'Instructor', mgr);
    ins  := (sst.create_staff('Leader Login', 'leader', 2, p_can_use_service_app => false, p_person_id => lead,  p_auth_user_id => u_ins,  p_by => mgr) ->> 'staff_id')::integer;
    ins2 := (sst.create_staff('Other Login',  'other',  2, p_can_use_service_app => false, p_person_id => other, p_auth_user_id => u_ins2, p_by => mgr) ->> 'staff_id')::integer;

    c  := (prg.create_content('Trust', 1, 2, p_by => mgr) ->> 'content_id')::integer;             -- Adults
    c2 := (prg.create_content('Little Steps', 1, 5, p_by => mgr) ->> 'content_id')::integer;      -- Babies
    rd  := (prg.create_round(c, 1000, p_leader_person_id => lead, p_max_capacity => 10, p_round_status_id => 2, p_by => mgr) ->> 'round_id')::integer;
    rd2 := (prg.create_round(c2, 500, p_round_status_id => 2, p_by => mgr) ->> 'round_id')::integer;

    -- who may edit: the leader of the course yes, another instructor no, Service staff yes
    IF NOT prg.fn_can_edit_course(ins, c) OR prg.fn_can_edit_course(ins2, c) OR NOT prg.fn_can_edit_course(rec, c2) THEN
        RAISE EXCEPTION 'TEST FAILED [edit rights]';
    END IF;
    r := prg.save_course_page(c, 'Build trust', 'A course about trust.', 'Long text', 'Adults', NULL, '[]', ins2);
    IF r ->> 'code' <> 'no_course_access' THEN RAISE EXCEPTION 'TEST FAILED [other instructor] %', r; END IF;
    r := prg.save_course_page(c, 'Build trust', 'A course about trust.', 'Long text', 'Adults', 'trust/cover.jpg', '[]', ins);
    IF NOT (r ->> 'ok')::boolean THEN RAISE EXCEPTION 'TEST FAILED [save page] %', r; END IF;

    -- questions
    q1 := (prg.save_course_question(NULL, c, 'Why do you join?', NULL, 'long', '[]', true, p_by => ins) ->> 'question_id')::integer;
    q2 := (prg.save_course_question(NULL, c, 'How did you hear about us?', NULL, 'single', '["Facebook", "Friend", "Friend", " "]', false, p_by => ins) ->> 'question_id')::integer;
    q3 := (prg.save_course_question(NULL, c, 'Married?', NULL, 'yesno', '[]', true, p_by => ins) ->> 'question_id')::integer;
    IF (SELECT options FROM prg.course_questions WHERE id = q2) <> '["Facebook", "Friend"]'::jsonb THEN RAISE EXCEPTION 'TEST FAILED [options cleaned]'; END IF;
    r := prg.save_course_question(NULL, c, 'Pick', NULL, 'single', '["Only one"]', false, p_by => ins);
    IF r ->> 'code' <> 'options_required' THEN RAISE EXCEPTION 'TEST FAILED [2 options] %', r; END IF;

    -- not published yet: the public sees nothing, nobody can apply
    IF EXISTS (SELECT 1 FROM api.public_courses) THEN RAISE EXCEPTION 'TEST FAILED [draft is public]'; END IF;
    r := stg.receive_course_application('x1', rd, NULL, 'Client One Test', '01000000001');
    IF r ->> 'code' <> 'round_closed' THEN RAISE EXCEPTION 'TEST FAILED [apply before publish] %', r; END IF;

    r := prg.publish_course_page(c, true, ins);
    IF NOT (r ->> 'ok')::boolean OR (SELECT jsonb_array_length(questions) FROM api.public_courses WHERE content_id = c) <> 3 THEN
        RAISE EXCEPTION 'TEST FAILED [publish] %', r;
    END IF;
    IF (SELECT jsonb_array_length(open_rounds) FROM api.public_courses WHERE content_id = c) <> 1 THEN RAISE EXCEPTION 'TEST FAILED [open rounds]'; END IF;

    -- a new client: answers checked, a person created, the Client ID returned once
    r := stg.receive_course_application('a1', rd, NULL, 'Client One Test', '01000000001', p_applicant_name_ar => U&'\0645\0646\0649 \0623\062D\0645\062F \0639\0644\064A', p_applicant_birth_date => '1990-01-01', p_applicant_gender => 'F', p_answers => jsonb_build_object(q2::text, 'Friend'));
    IF r ->> 'code' <> 'answer_required' THEN RAISE EXCEPTION 'TEST FAILED [required answer] %', r; END IF;
    r := stg.receive_course_application('a1', rd, NULL, 'Client One Test', '01000000001', p_applicant_name_ar => U&'\0645\0646\0649 \0623\062D\0645\062F \0639\0644\064A', p_applicant_birth_date => '1990-01-01', p_applicant_gender => 'F',
                                        p_answers => jsonb_build_object(q1::text, 'To learn', q2::text, 'TikTok', q3::text, true));
    IF r ->> 'code' <> 'answer_invalid' THEN RAISE EXCEPTION 'TEST FAILED [choice not in list] %', r; END IF;
    -- the name rule is checked BEFORE "thank you" (never a silent failure)
    r := stg.receive_course_application('a0', rd, NULL, 'Client One', '01000000001', p_applicant_name_ar => U&'\0645\0646\0649 \0623\062D\0645\062F \0639\0644\064A', p_applicant_birth_date => '1990-01-01', p_applicant_gender => 'F',
                                        p_answers => jsonb_build_object(q1::text, 'To learn', q3::text, true));
    IF r ->> 'code' <> 'name_en_three_parts' THEN RAISE EXCEPTION 'TEST FAILED [3 names first] %', r; END IF;
    r := stg.receive_course_application('a1', rd, NULL, 'Client One Test', '01000000001', p_applicant_name_ar => U&'\0645\0646\0649 \0623\062D\0645\062F \0639\0644\064A', p_applicant_birth_date => '1990-01-01', p_applicant_gender => 'F',
                                        p_answers => jsonb_build_object(q1::text, 'To learn', q2::text, 'TikTok', q3::text, true));
    IF r ->> 'code' <> 'answer_invalid' THEN RAISE EXCEPTION 'TEST FAILED [choice not in list] %', r; END IF;
    r := stg.receive_course_application('a1', rd, NULL, 'Client One Test', '01000000001', p_applicant_name_ar => U&'\0645\0646\0649 \0623\062D\0645\062F \0639\0644\064A', p_applicant_birth_date => '1990-01-01', p_applicant_gender => 'F',
                                        p_answers => jsonb_build_object(q1::text, 'To learn', q2::text, 'Friend', q3::text, true));
    code := r ->> 'client_code';
    IF NOT (r ->> 'ok')::boolean OR code IS NULL THEN RAISE EXCEPTION 'TEST FAILED [new client] %', r; END IF;
    IF (SELECT full_name FROM prg.persons WHERE person_code = code) <> 'Client One Test' THEN RAISE EXCEPTION 'TEST FAILED [name kept as written]'; END IF;
    v_enr := (SELECT enrollment_id FROM stg.form_submissions WHERE response_id = 'a1');
    IF (SELECT status_id FROM prg.enrollments WHERE id = v_enr) <> 1 THEN RAISE EXCEPTION 'TEST FAILED [applied]'; END IF;
    IF (SELECT jsonb_array_length(answers) FROM prg.enrollment_answers WHERE enrollment_id = v_enr) <> 3 THEN RAISE EXCEPTION 'TEST FAILED [answers kept]'; END IF;
    -- the same answer sent twice: same reply, nothing doubled
    r := stg.receive_course_application('a1', rd, NULL, 'Client One Test', '01000000001');
    IF r ->> 'client_code' IS DISTINCT FROM code OR (SELECT count(*) FROM prg.enrollments WHERE round_id = rd) <> 1 THEN RAISE EXCEPTION 'TEST FAILED [twice] %', r; END IF;

    -- "new" again with a mobile we know: linked, but the Client ID is NOT shown
    r := stg.receive_course_application('a2', rd, NULL, 'Someone Else Here', '01000000001', p_applicant_name_ar => U&'\0645\0646\0649 \0623\062D\0645\062F \0639\0644\064A', p_applicant_birth_date => '1991-01-01', p_applicant_gender => 'M', p_answers => jsonb_build_object(q1::text, 'x', q3::text, false));
    IF r ->> 'client_code' IS NOT NULL OR NOT (r ->> 'known_client')::boolean THEN RAISE EXCEPTION 'TEST FAILED [no ID for known mobile] % %', r, (SELECT row_to_json(x) FROM (SELECT processing_status, error_message, applicant_is_new FROM stg.form_submissions WHERE response_id = 'a2') x); END IF;

    -- returning client: Client ID + mobile must match
    PERFORM prg.publish_course_page(c2, true, rec);   -- refused: empty page
    PERFORM prg.save_course_page(c2, NULL, 'For babies and parents.', NULL, NULL, NULL, '[]', rec);
    PERFORM prg.publish_course_page(c2, true, rec);
    r := stg.receive_course_application('b1', rd2, code, NULL, '01099999999', p_participant_is_dependent => true, p_participant_name => 'Baby Test Child', p_participant_name_ar => U&'\064A\0648\0633\0641 \0623\062D\0645\062F \0639\0644\064A', p_participant_birth_date => '2025-05-01', p_participant_gender => 'M');
    IF r ->> 'code' <> 'client_not_found' THEN RAISE EXCEPTION 'TEST FAILED [wrong mobile] %', r; END IF;
    r := stg.receive_course_application('b1', rd2, NULL, NULL, '01000000001', p_participant_is_dependent => true, p_participant_name => 'Baby Test Child', p_participant_name_ar => U&'\064A\0648\0633\0641 \0623\062D\0645\062F \0639\0644\064A', p_participant_birth_date => '2025-05-01', p_participant_gender => 'M');
    IF r ->> 'code' <> 'name_ar_required' THEN RAISE EXCEPTION 'TEST FAILED [new needs name] %', r; END IF;
    r := stg.receive_course_application('b1', rd2, lower(code), NULL, '+201000000001', p_participant_is_dependent => true,
                                        p_participant_name => 'Baby Test Child', p_participant_name_ar => U&'\064A\0648\0633\0641 \0623\062D\0645\062F \0639\0644\064A', p_participant_birth_date => '2025-05-01', p_participant_gender => 'M');
    IF NOT (r ->> 'ok')::boolean OR r ->> 'client_code' IS NOT NULL THEN RAISE EXCEPTION 'TEST FAILED [returning + child] %', r; END IF;
    IF NOT EXISTS (SELECT 1 FROM prg.enrollments e JOIN prg.persons p ON p.id = e.person_id
                   WHERE e.round_id = rd2 AND p.full_name = 'Baby Test Child' AND p.is_dependent
                     AND p.guardian_person_id = (SELECT id FROM prg.persons WHERE person_code = code)) THEN
        RAISE EXCEPTION 'TEST FAILED [child under parent] %', (SELECT json_agg(x) FROM (SELECT p.full_name, p.is_dependent, p.guardian_person_id, (SELECT id FROM prg.persons WHERE person_code = code) AS parent FROM prg.enrollments e JOIN prg.persons p ON p.id = e.person_id WHERE e.round_id = rd2) x);
    END IF;

    -- taken off the site: applying stops
    PERFORM prg.publish_course_page(c, false, mgr);
    r := stg.receive_course_application('a3', rd, code, NULL, '01000000001');
    IF r ->> 'code' <> 'round_closed' THEN RAISE EXCEPTION 'TEST FAILED [unpublished] %', r; END IF;
    PERFORM prg.publish_course_page(c, true, mgr);
    PERFORM set_config('test.ins', u_ins::text, true), set_config('test.c', c::text, true);
END $$;

-- the public (not signed in): the published courses only; never people, never the server gate
SET LOCAL ROLE anon;
DO $$ BEGIN PERFORM set_config('request.jwt.claims', '', true); END $$;
DO $$
BEGIN
    IF (SELECT count(*) FROM api.public_courses) <> 2 THEN RAISE EXCEPTION 'TEST FAILED [public list]'; END IF;
    BEGIN PERFORM 1 FROM api.enrollment_answers; RAISE EXCEPTION 'TEST FAILED [anon reads answers]';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN PERFORM api.server_course_apply('z', 1); RAISE EXCEPTION 'TEST FAILED [anon calls server gate]';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;

-- an instructor signed in: sees only his course page, cannot read people or money
SET LOCAL ROLE authenticated;
DO $$ BEGIN PERFORM auth.test_sign_in(current_setting('test.ins')::uuid); END $$;
DO $$
BEGIN
    IF (SELECT count(*) FROM api.course_pages) <> 1 OR (SELECT content_id FROM api.course_pages) <> current_setting('test.c')::integer THEN
        RAISE EXCEPTION 'TEST FAILED [instructor pages]';
    END IF;
    IF (SELECT count(*) FROM api.person_directory) + (SELECT count(*) FROM api.enrollment_answers) + (SELECT count(*) FROM api.cash_book_service) <> 0 THEN
        RAISE EXCEPTION 'TEST FAILED [instructor sees people or money]';
    END IF;
    IF NOT (api.sign_in_check('CourseSite') ->> 'ok')::boolean OR (api.sign_in_check('Service') ->> 'ok')::boolean THEN RAISE EXCEPTION 'TEST FAILED [instructor sign-in]'; END IF;
    IF NOT (SELECT can_edit_pages AND is_instructor FROM api.me) THEN RAISE EXCEPTION 'TEST FAILED [me flags]'; END IF;
    IF NOT (api.course_question_save(NULL, current_setting('test.c')::integer, 'Your age group?', NULL, 'single', '["20-30", "30-40"]') ->> 'ok')::boolean THEN
        RAISE EXCEPTION 'TEST FAILED [instructor api]';
    END IF;
END $$;
RESET ROLE;
ROLLBACK;
\echo 'TEST 13 PASSED: course site - pages, questions, publish, instructors, new / returning / child applications, answers, privacy.'

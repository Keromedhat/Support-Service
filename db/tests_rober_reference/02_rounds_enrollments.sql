-- TEST 02: rounds, course + first round, enrollments, capacity, lectures, attendance, attachments, tracker views.
BEGIN;

CREATE FUNCTION pg_temp.expect(p_result jsonb, p_ok boolean, p_code text DEFAULT NULL, p_label text DEFAULT '') RETURNS jsonb
LANGUAGE plpgsql AS $$
BEGIN
    IF (p_result ->> 'ok')::boolean IS DISTINCT FROM p_ok
       OR (p_code IS NOT NULL AND p_result ->> 'code' IS DISTINCT FROM p_code) THEN
        RAISE EXCEPTION 'TEST FAILED [%]: expected ok=% code=%, got %', p_label, p_ok, p_code, p_result;
    END IF;
    RETURN p_result;
END $$;

CREATE FUNCTION pg_temp.check(p_cond boolean, p_label text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    IF p_cond IS NOT TRUE THEN RAISE EXCEPTION 'TEST FAILED [%]', p_label; END IF;
END $$;

DO $$
DECLARE
    r jsonb; mgr integer; rec integer; cns_only integer;
    teacher integer; p1 integer; p2 integer; p3 integer;
    c integer; r1 integer; r2 integer; e1 integer; e2 integer; e3 integer; s1 integer;
BEGIN
    -- setup: a manager, a receptionist with the Service part, a counselling-only receptionist
    mgr := (pg_temp.expect(sst.create_staff('Mona', 'mona', 1, 'mona@t.local', p_auth_user_id => gen_random_uuid()), true) ->> 'staff_id')::integer;
    rec := (pg_temp.expect(sst.create_staff('Rana', 'rana', 2, p_can_use_service_app => true, p_auth_user_id => gen_random_uuid(), p_by => mgr), true) ->> 'staff_id')::integer;
    cns_only := (pg_temp.expect(sst.create_staff('Nour', 'nour', 2, p_can_use_counselling_app => true, p_auth_user_id => gen_random_uuid(), p_by => mgr), true) ->> 'staff_id')::integer;
    teacher := (prg.create_person('Teacher Ali Hassan', '01000000001', p_birth_date => '1990-01-01', p_gender => 'F', p_by => mgr) ->> 'person_id')::integer;
    p1 := (prg.create_person('Client One Test', '01000000002', p_birth_date => '1990-01-01', p_gender => 'F', p_by => rec) ->> 'person_id')::integer;
    p2 := (prg.create_person('Client Two Test', '01000000003', p_birth_date => '1990-01-01', p_gender => 'F', p_by => rec) ->> 'person_id')::integer;
    p3 := (prg.create_person('Client Three Test', '01000000004', p_birth_date => '1990-01-01', p_gender => 'F', p_by => rec) ->> 'person_id')::integer;
    c := (prg.create_content('Trust', 1, 2, p_by => mgr) ->> 'content_id')::integer;

    -- rounds
    PERFORM pg_temp.expect(prg.create_round(c, 1000, p_by => rec), false, 'manager_only', 'rec round');
    PERFORM pg_temp.expect(prg.create_round(c, -1, p_by => mgr), false, 'price_invalid', 'negative price');
    PERFORM pg_temp.expect(prg.create_round(c, 1000, p_leader_person_id => teacher, p_by => mgr), false, 'leader_not_instructor', 'leader role');
    PERFORM prg.assign_role(teacher, 'Instructor', mgr);
    r := pg_temp.expect(prg.create_round(c, 1000, p_leader_person_id => teacher, p_max_capacity => 1, p_sessions_count => 3,
                                         p_session_duration_minutes => 90, p_form_choice_label => 'Trust', p_round_status_id => 2, p_by => mgr), true, NULL, 'round 1');
    r1 := (r ->> 'round_id')::integer;
    PERFORM pg_temp.check((r ->> 'round_number')::integer = 1, 'round 1 number');
    -- a second open round of the same course is allowed; the form text gets " - Round 2"
    r := pg_temp.expect(prg.create_round(c, 1200, p_form_choice_label => 'Trust', p_by => mgr), true, NULL, 'round 2 while 1 is open');
    r2 := (r ->> 'round_id')::integer;
    PERFORM pg_temp.check(r ->> 'form_choice_label' = 'Trust - Round 2', 'form text suffix');
    PERFORM pg_temp.expect(prg.create_round(c, 1000, p_round_number => 2, p_by => mgr), false, 'round_number_taken', 'dup round number');
    PERFORM pg_temp.expect(prg.update_round(r2, p_form_choice_label => 'Trust', p_by => mgr), false, 'form_text_taken', 'form text clash');

    -- course + first round together: when the round fails, the course is not saved either
    r := pg_temp.expect(prg.create_course_with_first_round('Anger', 1, 2, -5, p_by => mgr), false, 'price_invalid', 'course+round fail');
    PERFORM pg_temp.check(r ->> 'msg' LIKE 'Nothing was saved:%', 'nothing saved msg');
    PERFORM pg_temp.check(NOT EXISTS (SELECT 1 FROM prg.content WHERE content_name = 'Anger'), 'course rolled back');
    r := pg_temp.expect(prg.create_course_with_first_round('Anger', 1, 2, 500, p_by => mgr), true, NULL, 'course+round ok');
    PERFORM pg_temp.check(EXISTS (SELECT 1 FROM prg.rounds WHERE id = (r ->> 'round_id')::integer AND round_number = 1), 'course round 1');

    -- enrollments
    PERFORM pg_temp.expect(prg.create_enrollment(p1, r1, p_by => cns_only), false, 'no_service_access', 'counselling-only user');
    e1 := (pg_temp.expect(prg.create_enrollment(p1, r1, p_by => rec), true, NULL, 'enroll 1') ->> 'enrollment_id')::integer;
    r := pg_temp.expect(prg.create_enrollment(p1, r1, p_by => rec), false, 'already_enrolled', 'enroll twice');
    PERFORM pg_temp.check((r ->> 'enrollment_id')::integer = e1, 'existing enrollment id returned');
    e2 := (pg_temp.expect(prg.create_enrollment(p2, r1, p_by => rec), true, NULL, 'enroll 2') ->> 'enrollment_id')::integer;
    PERFORM pg_temp.check((SELECT agreed_price FROM prg.enrollments WHERE id = e1) = 1000, 'price copied');
    -- a price change affects only new enrollments
    PERFORM pg_temp.expect(prg.update_round(r1, p_price => 1500, p_by => mgr), true, NULL, 'new price');
    e3 := (prg.create_enrollment(p3, r1, p_by => rec) ->> 'enrollment_id')::integer;
    PERFORM pg_temp.check((SELECT agreed_price FROM prg.enrollments WHERE id = e1) = 1000
                      AND (SELECT agreed_price FROM prg.enrollments WHERE id = e3) = 1500, 'old price kept');

    -- status moves + capacity (1 seat)
    PERFORM pg_temp.expect(prg.change_enrollment_status(e1, 4, p_by => rec), false, 'status_move_invalid', 'skip to graduated');
    PERFORM pg_temp.expect(prg.change_enrollment_status(e1, 2, p_by => rec), true, NULL, 'confirm 1');
    PERFORM pg_temp.expect(prg.change_enrollment_status(e2, 2, p_by => rec), false, 'round_full', 'round full');
    PERFORM pg_temp.expect(prg.update_round(r1, p_max_capacity => 0, p_by => mgr), false, NULL, 'capacity 0');
    PERFORM pg_temp.expect(prg.change_enrollment_status(e2, 5, p_by => rec), false, 'reason_required', 'cancel no reason');
    PERFORM pg_temp.expect(prg.change_enrollment_status(e2, 5, 'Changed mind', p_by => rec), false, 'cancel_side_required', 'cancel without who');
    PERFORM pg_temp.expect(prg.change_enrollment_status(e2, 5, 'Changed mind', 'Client', rec), true, NULL, 'cancel');
    IF (SELECT cancelled_by FROM prg.enrollments WHERE id = e2) <> 'Client' OR (SELECT cancelled_by FROM prg.enrollment_status_history WHERE enrollment_id = e2 AND to_status_id = 5) <> 'Client' THEN RAISE EXCEPTION 'TEST FAILED [cancelled by client saved]'; END IF;
    -- after cancelling, the same person may apply again
    PERFORM pg_temp.expect(prg.create_enrollment(p2, r1, p_by => rec), false, 'round_full', 'full round: no new enrollment');
    PERFORM pg_temp.expect(prg.update_round(r1, p_max_capacity => 3, p_by => mgr), true, NULL, 'more seats');
    PERFORM pg_temp.expect(prg.create_enrollment(p2, r1, p_by => rec), true, NULL, 're-apply after cancel');
    -- attending only from the start date, graduated only from the end date
    PERFORM pg_temp.expect(prg.change_enrollment_status(e1, 3, p_by => rec), false, 'round_not_started', 'attending without start date');
    UPDATE prg.rounds SET start_date = lkp.fn_today() + 3, end_date = lkp.fn_today() + 30 WHERE id = r1;
    PERFORM pg_temp.expect(prg.change_enrollment_status(e1, 3, p_by => rec), false, 'round_not_started', 'attending before start');
    UPDATE prg.rounds SET start_date = lkp.fn_today() WHERE id = r1;
    PERFORM pg_temp.expect(prg.change_enrollment_status(e1, 3, p_by => rec), true, NULL, 'attending');
    PERFORM pg_temp.expect(prg.change_enrollment_status(e1, 4, p_by => rec), false, 'round_not_ended', 'graduate before end');

    -- lectures
    PERFORM pg_temp.expect(prg.generate_sessions(r2, '2026-12-10', p_by => rec), false, 'sessions_count_missing', 'no count');
    r := pg_temp.expect(prg.generate_sessions(r1, '2026-12-10', 7, '18:00', rec), true, NULL, 'generate');
    PERFORM pg_temp.check((SELECT count(*) FROM prg.sessions WHERE round_id = r1) = 3, '3 lectures');
    PERFORM pg_temp.check((SELECT session_date FROM prg.sessions WHERE round_id = r1 AND session_number = 3) = '2026-12-24', 'weekly dates');
    PERFORM pg_temp.check((SELECT end_time FROM prg.sessions WHERE round_id = r1 AND session_number = 1) = '19:30', 'end time');
    PERFORM pg_temp.check((SELECT instructor_person_id FROM prg.sessions WHERE round_id = r1 AND session_number = 1) = teacher, 'instructor copied');
    PERFORM pg_temp.expect(prg.generate_sessions(r1, '2026-12-10', p_by => rec), false, 'sessions_exist', 'generate twice');

    -- attendance (saving twice updates the same row)
    SELECT id INTO s1 FROM prg.sessions WHERE round_id = r1 AND session_number = 1;
    PERFORM pg_temp.expect(prg.record_attendance(s1, e1, 2, p_by => rec), true, NULL, 'absent');
    PERFORM pg_temp.expect(prg.record_attendance(s1, e1, 1, p_by => rec), true, NULL, 'present');
    PERFORM pg_temp.check((SELECT count(*) FROM prg.attendance WHERE session_id = s1) = 1, 'one attendance row');
    PERFORM pg_temp.expect(prg.record_attendance(s1, e2, 1, p_by => rec), false, 'enrollment_cancelled', 'cancelled attendance');
    PERFORM pg_temp.check((SELECT attendance_rate_pct FROM prg.vw_attendance_summary WHERE enrollment_id = e1) = 33.3, 'attendance rate');

    -- attachments
    PERFORM pg_temp.expect(prg.add_attachment('Round', r1, 1, 'plan.pdf', 'rounds/1/plan.pdf', p_by => cns_only), false, 'not_allowed', 'attach no access');
    PERFORM pg_temp.expect(prg.add_attachment('Round', r1, 1, 'plan.pdf', 'rounds/1/plan.pdf', p_by => rec), true, NULL, 'attach');
    PERFORM pg_temp.expect(prg.add_attachment('Person', 999999, 1, 'x.pdf', 'x', p_by => rec), false, 'record_not_found', 'attach missing');

    -- the tracker views
    PERFORM pg_temp.check((SELECT attending_count FROM prg.vw_round_summary WHERE round_id = r1) = 1, 'summary attending');
    PERFORM pg_temp.check((SELECT cancelled_count FROM prg.vw_round_summary WHERE round_id = r1) = 1, 'summary cancelled');
    PERFORM pg_temp.check((SELECT total_hours FROM prg.vw_round_summary WHERE round_id = r1) = 4.5, 'total hours');
    PERFORM pg_temp.check((SELECT reached_confirmed FROM prg.vw_enrollment_funnel WHERE round_id = r1) = 1, 'funnel');
    PERFORM pg_temp.check((SELECT payment_status FROM fin.vw_enrollment_balances WHERE enrollment_id = e1) = 'Not Paid', 'not paid');
    PERFORM pg_temp.check((SELECT count(*) FROM prg.vw_open_form_choices WHERE content_name = 'Trust') = 2, 'two open form choices');

    RAISE NOTICE 'TEST 02 passed';
END $$;

ROLLBACK;

-- TEST 11: course card numbers for managers (enrolled, graduated, money in, still to collect, rounds); receptionists see none.
BEGIN;
DO $$
DECLARE u_mgr uuid := gen_random_uuid(); u_rec uuid := gen_random_uuid();
        mgr integer; c integer; rd integer; p1 integer; p2 integer; e1 integer; e2 integer; r jsonb; l1 integer; cat integer;
        rev integer := (SELECT id FROM fin.categories WHERE level_no = 0 AND cash_flow_type_id = 1 AND department_id = 1);
BEGIN
    mgr := (sst.create_staff('Mona', 'mona', 1, 'mona@t.local', p_auth_user_id => u_mgr) ->> 'staff_id')::integer;
    PERFORM sst.create_staff('Rana', 'rana', 2, p_can_use_service_app => true, p_auth_user_id => u_rec, p_by => mgr);
    r := fin.create_category(rev, 'Service income', 1, NULL, false, NULL, p_by => mgr);  l1 := (r ->> 'category_id')::integer;
    PERFORM fin.create_category(l1, 'Courses', 1, 1, false, NULL, p_by => mgr);
    c  := (prg.create_content('Trust', 1, 2, p_by => mgr) ->> 'content_id')::integer;
    rd := (prg.create_round(c, 1000, p_round_status_id => 2, p_by => mgr) ->> 'round_id')::integer;
    PERFORM prg.create_round(c, 1200, p_round_status_id => 1, p_by => mgr);
    cat := (SELECT category_id FROM fin.vw_category_paths WHERE content_id = c AND cash_flow_type_id = 1);
    p1 := (prg.create_person('Client One Test', '01000000001', p_birth_date => '1990-01-01', p_gender => 'F', p_by => mgr) ->> 'person_id')::integer;
    p2 := (prg.create_person('Client Two Test', '01000000002', p_birth_date => '1990-01-01', p_gender => 'M', p_by => mgr) ->> 'person_id')::integer;
    e1 := (prg.create_enrollment(p1, rd, p_by => mgr) ->> 'enrollment_id')::integer;
    e2 := (prg.create_enrollment(p2, rd, p_by => mgr) ->> 'enrollment_id')::integer;
    PERFORM fin.create_ledger_entry(cat, 1000, 1, 'S-1', lkp.fn_today(), p_enrollment_id => e1, p_by => mgr);
    PERFORM fin.create_ledger_entry(cat, 300, 1, 'S-2', lkp.fn_today(), p_enrollment_id => e2, p_by => mgr);
    PERFORM set_config('test.mgr', u_mgr::text, true), set_config('test.rec', u_rec::text, true), set_config('test.c', c::text, true);
END $$;

SET LOCAL ROLE authenticated;
DO $$ BEGIN PERFORM auth.test_sign_in(current_setting('test.mgr')::uuid); END $$;
DO $$
DECLARE s record;
BEGIN
    SELECT * INTO s FROM api.course_stats WHERE content_id = current_setting('test.c')::integer;
    IF s.rounds_count <> 2 OR s.open_rounds <> 1 OR s.enrolled_count <> 2 OR s.graduated_count <> 0
       OR s.money_in <> 1300 OR s.money_remaining <> 700 THEN
        RAISE EXCEPTION 'TEST FAILED [stats] %', row_to_json(s);
    END IF;
    IF (SELECT sum(money_in) FROM api.dash_course_year WHERE year = extract(year FROM lkp.fn_today())) <> 1300
       OR (SELECT sum(rounds_count) FROM api.dash_course_year) <> 2 THEN RAISE EXCEPTION 'TEST FAILED [dashboard year]'; END IF;
    IF (SELECT net FROM api.dash_cash_month WHERE year = extract(year FROM lkp.fn_today()) AND month = extract(month FROM lkp.fn_today())) <> 1300 THEN
        RAISE EXCEPTION 'TEST FAILED [dashboard month]';
    END IF;
END $$;
DO $$ BEGIN PERFORM auth.test_sign_in(current_setting('test.rec')::uuid); END $$;
DO $$
BEGIN
    IF (SELECT count(*) FROM api.course_stats) <> 0 THEN RAISE EXCEPTION 'TEST FAILED [receptionist sees money totals]'; END IF;
    IF (SELECT count(*) FROM api.dash_course_year) + (SELECT count(*) FROM api.dash_cash_month) <> 0 THEN RAISE EXCEPTION 'TEST FAILED [receptionist sees dashboard]'; END IF;
END $$;
RESET ROLE;
ROLLBACK;
\echo 'TEST 11 PASSED: course card numbers and dashboard for managers only.'

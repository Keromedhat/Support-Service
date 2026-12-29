-- TEST 12: yearly targets per segment (managers only), change log, locked year, and the counted events.
BEGIN;
DO $$
DECLARE u_mgr uuid := gen_random_uuid(); u_rec uuid := gen_random_uuid();
        mgr integer; rec integer; c integer; rd integer; p1 integer; p2 integer; p3 integer; e1 integer; e2 integer; e3 integer;
        y integer := extract(year FROM lkp.fn_today())::integer; r jsonb;
BEGIN
    mgr := (sst.create_staff('Mona', 'mona', 1, 'mona@t.local', p_auth_user_id => u_mgr) ->> 'staff_id')::integer;
    rec := (sst.create_staff('Rana', 'rana', 2, p_can_use_service_app => true, p_auth_user_id => u_rec, p_by => mgr) ->> 'staff_id')::integer;

    -- targets: managers only; a change needs a reason; every change is logged
    r := prg.set_target(y, 2, 2, 400, NULL, rec);
    IF r ->> 'code' <> 'manager_only' THEN RAISE EXCEPTION 'TEST FAILED [receptionist sets target] %', r; END IF;
    r := prg.set_target(y, 2, 2, 400, NULL, mgr);
    IF NOT (r ->> 'ok')::boolean THEN RAISE EXCEPTION 'TEST FAILED [create target] %', r; END IF;
    r := prg.set_target(y, 2, 2, 450, ' ', mgr);
    IF r ->> 'code' <> 'reason_required' THEN RAISE EXCEPTION 'TEST FAILED [reason] %', r; END IF;
    r := prg.set_target(y, 2, 2, 450, 'New branch', mgr);
    IF NOT (r ->> 'ok')::boolean OR (SELECT target_value FROM prg.targets WHERE measure_id = 2 AND segment_id = 2) <> 450 THEN RAISE EXCEPTION 'TEST FAILED [change] %', r; END IF;
    IF (SELECT count(*) FROM prg.target_changes) <> 2 THEN RAISE EXCEPTION 'TEST FAILED [log]'; END IF;
    r := prg.set_target(y, 9, 2, 1, NULL, mgr);
    IF r ->> 'code' <> 'measure_invalid' THEN RAISE EXCEPTION 'TEST FAILED [measure] %', r; END IF;
    PERFORM prg.set_target(y, 2, NULL, 600, NULL, mgr);   -- the whole department
    IF (SELECT count(*) FROM prg.targets) <> 2 THEN RAISE EXCEPTION 'TEST FAILED [department total]'; END IF;

    -- a locked year cannot change
    PERFORM prg.lock_target_year(y, 1, true, mgr);
    r := prg.set_target(y, 2, 2, 500, 'x', mgr);
    IF r ->> 'code' <> 'target_locked' THEN RAISE EXCEPTION 'TEST FAILED [locked] %', r; END IF;
    PERFORM prg.lock_target_year(y, 1, false, mgr);

    -- the events: 1 round (Adults), 3 applications, 2 attending, 1 graduated, 1 cancelled after attending
    c  := (prg.create_content('Trust', 1, 2, p_by => mgr) ->> 'content_id')::integer;     -- segment 2 = Adults
    rd := (prg.create_round(c, 0, p_start_date => lkp.fn_today() - 10, p_end_date => lkp.fn_today(), p_round_status_id => 3, p_by => mgr) ->> 'round_id')::integer;
    p1 := (prg.create_person('Client One Test', '01000000001', p_birth_date => '1990-01-01', p_gender => 'F', p_by => mgr) ->> 'person_id')::integer;
    p2 := (prg.create_person('Client Two Test', '01000000002', p_birth_date => '1990-01-01', p_gender => 'M', p_by => mgr) ->> 'person_id')::integer;
    p3 := (prg.create_person('Client Three Test', '01000000003', p_birth_date => '1990-01-01', p_gender => 'M', p_by => mgr) ->> 'person_id')::integer;
    e1 := (prg.create_enrollment(p1, rd, p_by => rec) ->> 'enrollment_id')::integer;
    e2 := (prg.create_enrollment(p2, rd, p_by => rec) ->> 'enrollment_id')::integer;
    e3 := (prg.create_enrollment(p3, rd, p_by => rec) ->> 'enrollment_id')::integer;
    r := prg.change_enrollment_status(e1, 2, p_by => rec); r := prg.change_enrollment_status(e1, 3, p_by => rec);
    r := prg.change_enrollment_status(e1, 4, p_by => rec);
    IF NOT (r ->> 'ok')::boolean THEN RAISE EXCEPTION 'TEST FAILED [graduate setup] %', r; END IF;
    r := prg.change_enrollment_status(e2, 2, p_by => rec); r := prg.change_enrollment_status(e2, 3, p_by => rec);
    r := prg.change_enrollment_status(e2, 5, 'moved away', 'Service', p_by => rec);
    IF NOT (r ->> 'ok')::boolean THEN RAISE EXCEPTION 'TEST FAILED [cancel setup] %', r; END IF;

    IF (SELECT count(*) FROM prg.vw_target_events WHERE measure_id = 1 AND segment_id = 2) <> 1 THEN RAISE EXCEPTION 'TEST FAILED [rounds]'; END IF;
    IF (SELECT count(*) FROM prg.vw_target_events WHERE measure_id = 2 AND segment_id = 2) <> 3 THEN RAISE EXCEPTION 'TEST FAILED [reach]'; END IF;
    IF (SELECT count(*) FROM prg.vw_target_events WHERE measure_id = 3 AND segment_id = 2) <> 2 THEN RAISE EXCEPTION 'TEST FAILED [attending]'; END IF;
    IF (SELECT count(*) FROM prg.vw_target_events WHERE measure_id = 4 AND segment_id = 2) <> 1 THEN RAISE EXCEPTION 'TEST FAILED [graduated]'; END IF;
    PERFORM set_config('test.mgr', u_mgr::text, true), set_config('test.rec', u_rec::text, true);
END $$;

-- as the website: managers read the targets, receptionists see nothing
SET LOCAL ROLE authenticated;
DO $$ BEGIN PERFORM auth.test_sign_in(current_setting('test.mgr')::uuid); END $$;
DO $$
BEGIN
    IF (SELECT count(*) FROM api.targets) <> 2 OR (SELECT count(*) FROM api.target_events) <> 7 THEN RAISE EXCEPTION 'TEST FAILED [manager reads]'; END IF;
    IF (SELECT changes_count FROM api.targets WHERE segment_id = 2) <> 1 THEN RAISE EXCEPTION 'TEST FAILED [changes count]'; END IF;
    IF NOT (api.target_set(extract(year FROM lkp.fn_today())::integer, 4, 2, 50, NULL) ->> 'ok')::boolean THEN RAISE EXCEPTION 'TEST FAILED [api set]'; END IF;
END $$;
DO $$ BEGIN PERFORM auth.test_sign_in(current_setting('test.rec')::uuid); END $$;
DO $$
BEGIN
    IF (SELECT count(*) FROM api.targets) + (SELECT count(*) FROM api.target_events) + (SELECT count(*) FROM api.target_changes) <> 0 THEN
        RAISE EXCEPTION 'TEST FAILED [receptionist sees targets]';
    END IF;
    IF (api.target_set(2030, 2, 2, 1, NULL) ->> 'code') <> 'manager_only' THEN RAISE EXCEPTION 'TEST FAILED [receptionist api]'; END IF;
END $$;
RESET ROLE;
ROLLBACK;
\echo 'TEST 12 PASSED: yearly targets per segment, logged changes, locked years, counted events, managers only.'

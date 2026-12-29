-- TEST 08: people join only Open / Running rounds that have not ended; ended rounds become Completed by themselves.
BEGIN;

DO $$
DECLARE u_rec uuid := gen_random_uuid(); mgr integer; c integer; p integer; r jsonb;
        r_planned integer; r_open integer; r_running integer; r_ended integer; today date := lkp.fn_today();
BEGIN
    mgr := (sst.create_staff('Mona', 'mona', 1, 'mona@t.local', p_auth_user_id => gen_random_uuid()) ->> 'staff_id')::integer;
    PERFORM sst.create_staff('Rana', 'rana', 2, p_can_use_service_app => true, p_auth_user_id => u_rec, p_by => mgr);
    c := (prg.create_content('Trust', 1, 2, p_by => mgr) ->> 'content_id')::integer;
    p := (prg.create_person('Client One Test', '01000000002', p_birth_date => '1990-01-01', p_gender => 'F', p_by => mgr) ->> 'person_id')::integer;

    r_planned := (prg.create_round(c, 1000, p_round_status_id => 1, p_form_choice_label => 'Trust P', p_by => mgr) ->> 'round_id')::integer;
    r_open    := (prg.create_round(c, 1000, p_round_status_id => 2, p_end_date => today, p_form_choice_label => 'Trust O', p_by => mgr) ->> 'round_id')::integer;
    r_running := (prg.create_round(c, 1000, p_round_status_id => 3, p_start_date => today - 5, p_form_choice_label => 'Trust R', p_by => mgr) ->> 'round_id')::integer;
    r_ended   := (prg.create_round(c, 1000, p_round_status_id => 3, p_start_date => today - 30, p_end_date => today - 1,
                                   p_form_choice_label => 'Trust E', p_by => mgr) ->> 'round_id')::integer;

    -- the public form lists only Open / Running rounds that have not ended
    IF (SELECT array_agg(choice_label ORDER BY choice_label) FROM stg.fn_open_choices()) <> ARRAY['Trust O', 'Trust R'] THEN
        RAISE EXCEPTION 'TEST FAILED [open choices] %', (SELECT array_agg(choice_label) FROM stg.fn_open_choices());
    END IF;

    r := prg.create_enrollment(p, r_planned, p_by => mgr);
    IF r ->> 'code' <> 'round_planned' THEN RAISE EXCEPTION 'TEST FAILED [planned refuses] %', r; END IF;
    r := prg.create_enrollment(p, r_ended, p_by => mgr);
    IF r ->> 'code' <> 'round_ended' THEN RAISE EXCEPTION 'TEST FAILED [ended refuses] %', r; END IF;
    IF (SELECT round_status_id FROM prg.rounds WHERE id = r_ended) <> 4 THEN RAISE EXCEPTION 'TEST FAILED [ended round completed on enroll]'; END IF;
    r := prg.create_enrollment(p, r_open, p_by => mgr);
    IF NOT (r ->> 'ok')::boolean THEN RAISE EXCEPTION 'TEST FAILED [open accepts, last day included] %', r; END IF;
    r := prg.create_enrollment(p, r_running, p_by => mgr);
    IF NOT (r ->> 'ok')::boolean THEN RAISE EXCEPTION 'TEST FAILED [running accepts] %', r; END IF;

    -- the nightly / website close: a round whose end date passed
    UPDATE prg.rounds SET round_status_id = 3, end_date = today - 2 WHERE id = r_running;
    IF prg.fn_close_ended_rounds() <> 1 THEN RAISE EXCEPTION 'TEST FAILED [close ended count]'; END IF;
    IF (SELECT round_status_id FROM prg.rounds WHERE id = r_running) <> 4 THEN RAISE EXCEPTION 'TEST FAILED [running closed]'; END IF;
    IF (SELECT round_status_id FROM prg.rounds WHERE id = r_open) <> 2 THEN RAISE EXCEPTION 'TEST FAILED [ends today stays open]'; END IF;

    -- graduating is still possible after the round is completed
    UPDATE prg.rounds SET start_date = today - 10 WHERE id = r_running;
    r := prg.change_enrollment_status((SELECT id FROM prg.enrollments WHERE round_id = r_running), 2, p_by => mgr);
    r := prg.change_enrollment_status((SELECT id FROM prg.enrollments WHERE round_id = r_running), 3, p_by => mgr);
    r := prg.change_enrollment_status((SELECT id FROM prg.enrollments WHERE round_id = r_running), 4, p_by => mgr);
    IF NOT (r ->> 'ok')::boolean THEN RAISE EXCEPTION 'TEST FAILED [graduate after completed] %', r; END IF;

    PERFORM set_config('test.rec', u_rec::text, true);
END $$;

-- the website button: a signed-in receptionist may run the date rule
SET LOCAL ROLE authenticated;
DO $$ BEGIN PERFORM auth.test_sign_in(current_setting('test.rec')::uuid); END $$;
DO $$
DECLARE r jsonb;
BEGIN
    r := api.rounds_close_ended();
    IF NOT (r ->> 'ok')::boolean THEN RAISE EXCEPTION 'TEST FAILED [api close ended] %', r; END IF;
END $$;
RESET ROLE;

SET LOCAL ROLE anon;
DO $$
BEGIN
    IF (SELECT count(*) FROM api.public_open_choices) <> 1 THEN RAISE EXCEPTION 'TEST FAILED [anon open choices]'; END IF;
    BEGIN PERFORM api.rounds_close_ended(); RAISE EXCEPTION 'TEST FAILED [anon closes rounds]';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;

ROLLBACK;
\echo 'TEST 08 PASSED: only Open / Running rounds take people; ended rounds complete by themselves.'

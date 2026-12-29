-- TEST 07: courses and rounds are created ONLY by managers; the new lists of migration 11.
BEGIN;

DO $$
DECLARE u_mgr uuid := gen_random_uuid(); u_rec uuid := gen_random_uuid(); mgr integer; p integer;
BEGIN
    mgr := (sst.create_staff('Mona', 'mona', 1, 'mona@t.local', p_auth_user_id => u_mgr) ->> 'staff_id')::integer;
    PERFORM sst.create_staff('Rana', 'rana', 2, p_can_use_service_app => true, p_auth_user_id => u_rec, p_by => mgr);
    p := (prg.create_person('Mina Fady Samir', '01000000077', p_birth_date => '1985-01-01', p_gender => 'M', p_by => mgr) ->> 'person_id')::integer;
    PERFORM prg.assign_role(p, 'Instructor', mgr);
    PERFORM set_config('test.mgr', u_mgr::text, true), set_config('test.rec', u_rec::text, true), set_config('test.leader', p::text, true);
END $$;

-- ---------- the receptionist cannot create or change courses / rounds ----------
SET LOCAL ROLE authenticated;
DO $$ BEGIN PERFORM auth.test_sign_in(current_setting('test.rec')::uuid); END $$;
DO $$
DECLARE r jsonb;
BEGIN
    r := api.course_create_with_first_round('Anger', 1, 2, 900);
    IF r ->> 'code' <> 'manager_only' THEN RAISE EXCEPTION 'TEST FAILED [receptionist creates course] %', r; END IF;
    r := api.round_create(1, 900);
    IF r ->> 'code' <> 'manager_only' THEN RAISE EXCEPTION 'TEST FAILED [receptionist creates round] %', r; END IF;
    r := api.round_update(1, p_price => 1);
    IF r ->> 'code' <> 'manager_only' THEN RAISE EXCEPTION 'TEST FAILED [receptionist changes round] %', r; END IF;
    IF (SELECT count(*) FROM api.content_list) <> 0 THEN RAISE EXCEPTION 'TEST FAILED [nothing created]'; END IF;
    IF (SELECT count(*) FROM api.instructors) <> 1 THEN RAISE EXCEPTION 'TEST FAILED [receptionist sees leaders]'; END IF;
END $$;
RESET ROLE;

-- ---------- the manager creates a course, a 2nd round, and a course without rounds ----------
SET LOCAL ROLE authenticated;
DO $$ BEGIN PERFORM auth.test_sign_in(current_setting('test.mgr')::uuid); END $$;
DO $$
DECLARE r jsonb; c integer; leader integer := current_setting('test.leader')::integer;
BEGIN
    r := api.course_create_with_first_round('Anger Management', 1, 2, 900, p_leader_person_id => leader,
                                            p_start_date => '2027-01-10', p_end_date => '2027-02-10', p_max_capacity => 20,
                                            p_form_choice_label => 'Anger Management', p_round_status_id => 2);
    IF NOT (r ->> 'ok')::boolean THEN RAISE EXCEPTION 'TEST FAILED [manager creates course] %', r; END IF;
    c := (r ->> 'content_id')::integer;

    r := api.round_create(c, 1000, p_leader_person_id => leader, p_start_date => '2027-03-01', p_form_choice_label => 'Anger Management');
    IF NOT (r ->> 'ok')::boolean OR (r ->> 'round_number')::integer <> 2 THEN RAISE EXCEPTION 'TEST FAILED [second round] %', r; END IF;
    IF r ->> 'form_choice_label' <> 'Anger Management - Round 2' THEN RAISE EXCEPTION 'TEST FAILED [form text of round 2] %', r; END IF;

    r := api.content_create('Parenting Basics', 2, 1);
    IF NOT (r ->> 'ok')::boolean THEN RAISE EXCEPTION 'TEST FAILED [content only] %', r; END IF;

    IF (SELECT count(*) FROM api.content_list) <> 2 THEN RAISE EXCEPTION 'TEST FAILED [content list count]'; END IF;
    IF (SELECT rounds_count FROM api.content_list WHERE content_id = c) <> 2 THEN RAISE EXCEPTION 'TEST FAILED [rounds count]'; END IF;
    IF (SELECT rounds_count FROM api.content_list WHERE content_name = 'Parenting Basics') <> 0 THEN RAISE EXCEPTION 'TEST FAILED [course without rounds]'; END IF;
    IF (SELECT count(*) FROM api.round_summary WHERE content_id = c) <> 2 THEN RAISE EXCEPTION 'TEST FAILED [round summary]'; END IF;

    r := api.round_create(c, 1000, p_leader_person_id => (SELECT max(person_id) + 1 FROM api.person_directory));
    IF r ->> 'code' <> 'leader_not_instructor' THEN RAISE EXCEPTION 'TEST FAILED [leader must be instructor] %', r; END IF;

    r := api.content_update(c, p_is_active => false);
    IF NOT (r ->> 'ok')::boolean OR (SELECT is_active FROM api.content_list WHERE content_id = c) THEN RAISE EXCEPTION 'TEST FAILED [hide course] %', r; END IF;
END $$;
RESET ROLE;

-- ---------- the public sees nothing of the new lists ----------
SET LOCAL ROLE anon;
DO $$
BEGIN
    BEGIN PERFORM 1 FROM api.content_list; RAISE EXCEPTION 'TEST FAILED [anon reads content list]';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN PERFORM 1 FROM api.instructors; RAISE EXCEPTION 'TEST FAILED [anon reads instructors]';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;

ROLLBACK;
\echo 'TEST 07 PASSED: only managers create courses and rounds; the new lists work.'

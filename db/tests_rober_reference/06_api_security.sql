-- TEST 06: the api gate and permissions, tested AS the real website roles:
--   anon (not signed in), authenticated (signed-in staff of each kind), service_role (the server part).
BEGIN;

-- ---------- setup (as the database owner) ----------
DO $$
DECLARE u_mgr uuid := gen_random_uuid(); u_rec uuid := gen_random_uuid(); u_cns uuid := gen_random_uuid();
        mgr integer; c integer;
BEGIN
    mgr := (sst.create_staff('Mona', 'mona', 1, 'mona@t.local', p_auth_user_id => u_mgr) ->> 'staff_id')::integer;
    PERFORM sst.create_staff('Rana', 'rana', 2, p_can_use_service_app => true, p_auth_user_id => u_rec, p_by => mgr);
    PERFORM sst.create_staff('Nour', 'nour', 2, p_can_use_counselling_app => true, p_auth_user_id => u_cns, p_by => mgr);
    c := (prg.create_content('Trust', 1, 2, p_by => mgr) ->> 'content_id')::integer;
    PERFORM prg.create_round(c, 1000, p_form_choice_label => 'Trust', p_round_status_id => 2, p_by => mgr);
    PERFORM prg.create_person('Client One Test', '01000000002', p_national_id => '29001011234567', p_birth_date => '1990-01-01', p_gender => 'F', p_by => mgr);
    PERFORM cns.create_counsellor('Dr Sara Adel Fahmy', '01011110000', p_birth_date => '1990-01-01', p_gender => 'F', p_price => 500, p_counsellor_pct => 60, p_by => mgr);
    -- remember the login ids for the next blocks
    PERFORM set_config('test.mgr', u_mgr::text, true), set_config('test.rec', u_rec::text, true), set_config('test.cns', u_cns::text, true);
END $$;

-- ---------- 1) the public: not signed in ----------
SET LOCAL ROLE anon;
DO $$ BEGIN PERFORM set_config('request.jwt.claims', '', true); END $$;
DO $$
BEGIN
    IF (SELECT count(*) FROM api.public_open_choices) <> 1 THEN RAISE EXCEPTION 'TEST FAILED [anon sees open courses]'; END IF;
    BEGIN PERFORM 1 FROM api.person_directory; RAISE EXCEPTION 'TEST FAILED [anon reads people]';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN PERFORM 1 FROM prg.persons; RAISE EXCEPTION 'TEST FAILED [anon reads table]';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN PERFORM api.person_create('X', '01099999999'); RAISE EXCEPTION 'TEST FAILED [anon creates person]';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN PERFORM api.server_form_submit('x', 1, 'X', '01099999999'); RAISE EXCEPTION 'TEST FAILED [anon calls server form]';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN PERFORM prg.create_person('X', '01099999999', p_by => 1); RAISE EXCEPTION 'TEST FAILED [anon calls private rule]';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;

-- ---------- 2) signed-in receptionist with the SERVICE part only ----------
SET LOCAL ROLE authenticated;
DO $$ BEGIN PERFORM auth.test_sign_in(current_setting('test.rec')::uuid); END $$;
DO $$
DECLARE r jsonb;
BEGIN
    IF (SELECT username FROM api.me) <> 'rana' THEN RAISE EXCEPTION 'TEST FAILED [me]'; END IF;
    IF (SELECT count(*) FROM api.lookups) < 40 THEN RAISE EXCEPTION 'TEST FAILED [lookups]'; END IF;
    IF (SELECT count(*) FROM api.lookups WHERE name_ar IS NULL) > 0 THEN RAISE EXCEPTION 'TEST FAILED [arabic names]'; END IF;
    IF (SELECT count(*) FROM api.round_summary) <> 1 THEN RAISE EXCEPTION 'TEST FAILED [service sees rounds]'; END IF;
    IF (SELECT count(*) FROM api.counsellors) <> 0 THEN RAISE EXCEPTION 'TEST FAILED [service sees counsellors]'; END IF;
    IF (SELECT count(*) FROM api.session_balances) <> 0 THEN RAISE EXCEPTION 'TEST FAILED [service sees sessions]'; END IF;
    IF (SELECT count(*) FROM api.staff_list) <> 0 THEN RAISE EXCEPTION 'TEST FAILED [service sees staff list]'; END IF;
    IF (SELECT count(*) FROM api.person_sensitive) <> 0 THEN RAISE EXCEPTION 'TEST FAILED [service sees national id]'; END IF;
    IF (SELECT count(*) FROM api.change_history) <> 0 THEN RAISE EXCEPTION 'TEST FAILED [service sees history]'; END IF;
    IF (SELECT count(*) FROM api.person_directory) < 1 THEN RAISE EXCEPTION 'TEST FAILED [directory]'; END IF;

    r := api.sign_in_check('Service');
    IF NOT (r ->> 'ok')::boolean THEN RAISE EXCEPTION 'TEST FAILED [sign in service] %', r; END IF;
    r := api.sign_in_check('Manager');
    IF r ->> 'code' <> 'no_access' THEN RAISE EXCEPTION 'TEST FAILED [sign in manager] %', r; END IF;
    r := api.person_create('Client Two Test', '01000000003', p_birth_date => '1990-01-01', p_gender => 'F');
    IF NOT (r ->> 'ok')::boolean THEN RAISE EXCEPTION 'TEST FAILED [create person] %', r; END IF;
    r := api.content_create('Anger', 1, 2);
    IF r ->> 'code' <> 'manager_only' THEN RAISE EXCEPTION 'TEST FAILED [rec creates course] %', r; END IF;
    r := api.staff_check_new('X', 'xuser', 2);
    IF r ->> 'code' <> 'manager_only' THEN RAISE EXCEPTION 'TEST FAILED [rec checks new staff] %', r; END IF;

    BEGIN PERFORM 1 FROM prg.persons; RAISE EXCEPTION 'TEST FAILED [staff reads table]';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN PERFORM api.server_staff_create(NULL, gen_random_uuid(), 'Boss', 'boss', 1, 'b@x.com'); RAISE EXCEPTION 'TEST FAILED [staff calls server]';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN PERFORM prg.create_person('X', '01099999998', p_by => 1); RAISE EXCEPTION 'TEST FAILED [staff calls private rule]';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;

-- ---------- 3) signed-in receptionist with the COUNSELLING part only ----------
DO $$ BEGIN PERFORM auth.test_sign_in(current_setting('test.cns')::uuid); END $$;
DO $$
BEGIN
    IF (SELECT count(*) FROM api.counsellors) <> 1 THEN RAISE EXCEPTION 'TEST FAILED [counselling sees counsellors]'; END IF;
    IF (SELECT count(*) FROM api.round_summary) <> 0 THEN RAISE EXCEPTION 'TEST FAILED [counselling sees rounds]'; END IF;
    IF (SELECT count(*) FROM api.cash_book_service) <> 0 THEN RAISE EXCEPTION 'TEST FAILED [counselling sees service money]'; END IF;
    IF (SELECT count(*) FROM api.person_profile) <> 0 THEN RAISE EXCEPTION 'TEST FAILED [counselling sees course profile]'; END IF;
END $$;

-- ---------- 4) signed-in manager ----------
DO $$ BEGIN PERFORM auth.test_sign_in(current_setting('test.mgr')::uuid); END $$;
DO $$
DECLARE r jsonb;
BEGIN
    IF (SELECT count(*) FROM api.staff_list) <> 3 THEN RAISE EXCEPTION 'TEST FAILED [manager staff list]'; END IF;
    IF (SELECT count(*) FROM api.person_sensitive WHERE national_id IS NOT NULL) <> 1 THEN RAISE EXCEPTION 'TEST FAILED [manager national id]'; END IF;
    IF (SELECT count(*) FROM api.change_history) < 5 THEN RAISE EXCEPTION 'TEST FAILED [manager history]'; END IF;
    IF (SELECT count(*) FROM api.counsellors) <> 1 OR (SELECT count(*) FROM api.round_summary) <> 1 THEN RAISE EXCEPTION 'TEST FAILED [manager sees both]'; END IF;
    r := api.content_create('Anger', 1, 2);
    IF NOT (r ->> 'ok')::boolean THEN RAISE EXCEPTION 'TEST FAILED [manager creates course] %', r; END IF;
    r := api.staff_check_new('New User', 'new.user', 2, p_can_use_service_app => true);
    IF NOT (r ->> 'ok')::boolean OR r ->> 'login_email' NOT LIKE 'new.user@%' THEN RAISE EXCEPTION 'TEST FAILED [check new staff] %', r; END IF;
    -- an unexpected database error comes back as a normal refusal, and is logged
    r := api.ledger_create(999999, 10, 1, 'R-1', p_department_id => 3);
    IF (r ->> 'ok')::boolean THEN RAISE EXCEPTION 'TEST FAILED [bad ledger accepted]'; END IF;
END $$;

-- ---------- 5) a disabled user is locked out at once ----------
RESET ROLE;
UPDATE sst.support_team SET is_active = false WHERE username = 'rana';
SET LOCAL ROLE authenticated;
DO $$ BEGIN PERFORM auth.test_sign_in(current_setting('test.rec')::uuid); END $$;
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM api.me) THEN RAISE EXCEPTION 'TEST FAILED [disabled user still known]'; END IF;
    IF (SELECT count(*) FROM api.person_directory) <> 0 THEN RAISE EXCEPTION 'TEST FAILED [disabled user reads]'; END IF;
    IF api.person_create('X', '01099999997') ->> 'code' <> 'sign_in_again' THEN RAISE EXCEPTION 'TEST FAILED [disabled user writes]'; END IF;
END $$;

-- ---------- 6) signed in to Supabase but NOT a staff member ----------
DO $$ BEGIN PERFORM auth.test_sign_in(gen_random_uuid()); END $$;
DO $$
BEGIN
    IF (SELECT count(*) FROM api.lookups) <> 0 THEN RAISE EXCEPTION 'TEST FAILED [stranger reads lists]'; END IF;
    IF api.person_create('X', '01099999996') ->> 'code' <> 'sign_in_again' THEN RAISE EXCEPTION 'TEST FAILED [stranger writes]'; END IF;
END $$;
RESET ROLE;

-- ---------- 7) the server part (service_role) ----------
SET LOCAL ROLE service_role;
DO $$ BEGIN PERFORM set_config('request.jwt.claims', '', true); END $$;
DO $$
DECLARE r jsonb; mgr integer;
BEGIN
    r := api.server_form_submit('resp-1', (SELECT round_id FROM api.public_open_choices LIMIT 1), 'Hala Adel Mahmoud', '01055550000', p_applicant_birth_date => '1992-02-02', p_applicant_gender => 'F');
    IF NOT (r ->> 'ok')::boolean THEN RAISE EXCEPTION 'TEST FAILED [server form] %', r; END IF;
    mgr := api.server_staff_id_of(current_setting('test.mgr')::uuid);
    IF mgr IS NULL THEN RAISE EXCEPTION 'TEST FAILED [server finds manager]'; END IF;
    r := api.server_staff_create(mgr, gen_random_uuid(), 'New User', 'new.user', 2, p_can_use_service_app => true);
    IF NOT (r ->> 'ok')::boolean THEN RAISE EXCEPTION 'TEST FAILED [server creates staff] %', r; END IF;
    BEGIN PERFORM api.person_create('X', '01099999995'); RAISE EXCEPTION 'TEST FAILED [server calls staff function]';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN PERFORM 1 FROM prg.persons; RAISE EXCEPTION 'TEST FAILED [server reads table]';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;

DO $$ BEGIN RAISE NOTICE 'TEST 06 passed'; END $$;
ROLLBACK;

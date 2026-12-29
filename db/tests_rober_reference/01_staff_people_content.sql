-- TEST 01: staff, sign-in check, persons, roles, content. Runs inside one transaction and rolls back.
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

DO $$
DECLARE
    u_mgr uuid := gen_random_uuid(); u_rec uuid := gen_random_uuid();
    r jsonb; mgr integer; rec integer; adult integer; child integer; c integer;
BEGIN
    INSERT INTO auth.users (id, email) VALUES (u_mgr, 'mgr@test.local'), (u_rec, 'rec@test.local');

    -- first user must be a manager
    PERFORM pg_temp.expect(sst.create_staff('Rec First', 'recfirst', 2), false, 'first_user_manager', 'bootstrap level');
    -- dry run (no login id) saves nothing
    r := pg_temp.expect(sst.create_staff('Mona Manager', 'Mona.M', 1, 'mona@test.local'), true, NULL, 'dry run');
    IF r ->> 'login_email' NOT LIKE 'mona.m@%' THEN RAISE EXCEPTION 'TEST FAILED: login email %', r; END IF;
    IF EXISTS (SELECT 1 FROM sst.support_team WHERE username = 'mona.m') THEN RAISE EXCEPTION 'TEST FAILED: dry run saved a row'; END IF;
    -- real create
    r := pg_temp.expect(sst.create_staff('Mona Manager', 'Mona.M', 1, 'mona@test.local', p_auth_user_id => u_mgr), true, NULL, 'create mgr');
    mgr := (r ->> 'staff_id')::integer;
    IF r ->> 'user_code' <> 'MGR-0001' THEN RAISE EXCEPTION 'TEST FAILED: user code %', r; END IF;

    -- usernames are unique whatever the letter case, and must be valid
    PERFORM pg_temp.expect(sst.create_staff('X', 'MONA.m', 2, p_by => mgr), false, 'username_taken', 'dup username');
    PERFORM pg_temp.expect(sst.create_staff('X', 'a b', 2, p_by => mgr), false, 'username_invalid', 'space username');
    PERFORM pg_temp.expect(sst.create_staff('X', 'ab', 2, p_by => mgr), false, 'username_invalid', 'short username');
    PERFORM pg_temp.expect(sst.create_staff('X', 'xmgr', 1, 'MONA@test.local', p_by => mgr), false, 'email_taken', 'dup email');

    r := pg_temp.expect(sst.create_staff('Rana Reception', 'rana', 2, p_can_use_service_app => true, p_auth_user_id => u_rec, p_by => mgr), true, NULL, 'create rec');
    rec := (r ->> 'staff_id')::integer;
    PERFORM pg_temp.expect(sst.create_staff('X', 'xx1', 2, p_by => rec), false, 'manager_only', 'rec creates user');

    -- last manager cannot be disabled or demoted
    PERFORM pg_temp.expect(sst.update_staff(mgr, p_is_active => false, p_by => mgr), false, 'last_manager', 'last mgr');
    PERFORM pg_temp.expect(sst.update_staff(rec, p_full_name => 'Rana R.', p_by => mgr), true, NULL, 'update rec');

    -- sign-in check uses the Supabase user
    PERFORM auth.test_sign_in(u_rec);
    IF sst.fn_current_staff_id() <> rec THEN RAISE EXCEPTION 'TEST FAILED: current staff id'; END IF;
    r := pg_temp.expect(sst.sign_in_check('Service', rec), true, NULL, 'rec service');
    IF NOT (r ->> 'must_change_password')::boolean THEN RAISE EXCEPTION 'TEST FAILED: must change password'; END IF;
    PERFORM pg_temp.expect(sst.sign_in_check('Counselling', rec), false, 'no_access', 'rec counselling');
    PERFORM pg_temp.expect(sst.sign_in_check('Manager', rec), false, 'no_access', 'rec manager');
    PERFORM pg_temp.expect(sst.password_changed(rec), true, NULL, 'pw changed');
    IF (SELECT must_change_password FROM sst.support_team WHERE id = rec) THEN RAISE EXCEPTION 'TEST FAILED: flag not cleared'; END IF;
    PERFORM pg_temp.expect(sst.reset_password(rec, false, rec), false, 'manager_only', 'rec reset');
    PERFORM pg_temp.expect(sst.reset_password(rec, true, mgr), true, NULL, 'mgr reset');
    IF (SELECT count(*) FROM logs.activity_log WHERE action_name = 'Login') <> 3 THEN RAISE EXCEPTION 'TEST FAILED: login log'; END IF;

    -- persons: required details (3 names, birth date, gender), find-or-create by mobile, Arabic digits accepted
    PERFORM pg_temp.expect(prg.create_person('Ahmed Ali', '0101 234 5678', p_birth_date => '1990-05-01', p_gender => 'male', p_by => rec), false, 'name_three_parts', '2 names');
    PERFORM pg_temp.expect(prg.create_person('Ahmed Ali Hassan', '0101 234 5678', p_gender => 'male', p_by => rec), false, 'birth_date_required', 'no birth');
    PERFORM pg_temp.expect(prg.create_person('Ahmed Ali Hassan', '0101 234 5678', p_birth_date => lkp.fn_today() + 1, p_gender => 'male', p_by => rec), false, 'birth_date_invalid', 'future birth');
    PERFORM pg_temp.expect(prg.create_person('Ahmed Ali Hassan', '0101 234 5678', p_birth_date => '1990-05-01', p_by => rec), false, 'gender_required', 'no gender');
    r := pg_temp.expect(prg.create_person('  Ahmed   Ali  Hassan ', '0101 234 5678', p_birth_date => '1990-05-01', p_gender => 'male', p_by => rec), true, NULL, 'adult');
    adult := (r ->> 'person_id')::integer;
    IF NOT (r ->> 'is_new')::boolean OR r ->> 'person_code' <> 'P-000001' THEN RAISE EXCEPTION 'TEST FAILED: adult %', r; END IF;
    IF (SELECT full_name FROM prg.persons WHERE id = adult) <> 'Ahmed Ali Hassan' THEN RAISE EXCEPTION 'TEST FAILED: name spaces'; END IF;
    r := pg_temp.expect(prg.create_person('Ahmed A. Hassan', U&'+20 \0661\0660\0661 234 5678', p_birth_date => '1990-05-01', p_gender => 'M', p_by => rec), true, NULL, 'same mobile');
    IF (r ->> 'is_new')::boolean OR (r ->> 'person_id')::integer <> adult THEN RAISE EXCEPTION 'TEST FAILED: match by mobile %', r; END IF;
    PERFORM pg_temp.expect(prg.create_person('No Phone Person', NULL, p_birth_date => '1990-01-01', p_gender => 'F', p_by => rec), false, 'mobile_required', 'no mobile');
    PERFORM pg_temp.expect(prg.create_person('Kid Ahmed Ali', NULL, true, adult, p_gender => 'M', p_by => rec), false, 'birth_date_required', 'kid no birth');
    r := pg_temp.expect(prg.create_person('Kid Ahmed Ali', NULL, true, adult, p_birth_date => '2020-01-01', p_gender => 'M', p_by => rec), true, NULL, 'kid');
    child := (r ->> 'person_id')::integer;
    PERFORM pg_temp.expect(prg.create_person('Kid Two Ahmed', NULL, true, child, p_birth_date => '2021-01-01', p_gender => 'F', p_by => rec), false, 'guardian_required', 'kid guardian');
    PERFORM pg_temp.expect(prg.update_person(child, p_mobile => '01011111111', p_by => rec), false, 'child_no_mobile', 'kid mobile');
    PERFORM pg_temp.expect(prg.update_person(adult, p_full_name => 'Ahmed Ali', p_by => rec), false, 'name_three_parts', 'update 2 names');
    PERFORM pg_temp.expect(prg.update_person(adult, p_national_id => '123', p_gender => U&'\0623', p_by => rec), true, NULL, 'update adult');
    IF (SELECT gender FROM prg.persons WHERE id = adult) <> 'F' THEN RAISE EXCEPTION 'TEST FAILED: arabic gender'; END IF;
    -- an old, incomplete record must be completed at its next edit (deactivating alone is still possible)
    UPDATE prg.persons SET birth_date = NULL WHERE id = adult;
    PERFORM pg_temp.expect(prg.update_person(adult, p_address => 'Cairo', p_by => rec), false, 'birth_date_required', 'complete old record');
    PERFORM pg_temp.expect(prg.update_person(adult, p_is_active => true, p_by => rec), true, NULL, 'only active flag');
    PERFORM pg_temp.expect(prg.update_person(adult, p_address => 'Cairo', p_birth_date => '1990-05-01', p_by => rec), true, NULL, 'completed');
    PERFORM pg_temp.expect(prg.create_person('Other Person Name', '01099999999', p_national_id => '123', p_birth_date => '1990-01-01', p_gender => 'M', p_by => rec), false, 'national_id_taken', 'dup national id');
    IF (SELECT role_list FROM prg.vw_person_profile WHERE person_id = adult) <> 'Member' THEN RAISE EXCEPTION 'TEST FAILED: member role'; END IF;
    PERFORM pg_temp.expect(prg.assign_role(adult, 'Instructor', rec), false, 'manager_only', 'rec role');
    PERFORM pg_temp.expect(prg.assign_role(adult, 'Instructor', mgr), true, NULL, 'mgr role');
    PERFORM pg_temp.expect(prg.assign_role(adult, 'Instructor', mgr), true, NULL, 'mgr role twice');
    PERFORM pg_temp.expect(prg.assign_role(child, 'Instructor', mgr), false, 'adult_only', 'kid role');

    -- content
    PERFORM pg_temp.expect(prg.create_content('Trust', 1, 2, p_by => rec), false, 'manager_only', 'rec content');
    r := pg_temp.expect(prg.create_content('Trust', 1, 2, p_by => mgr), true, NULL, 'content');
    c := (r ->> 'content_id')::integer;
    IF r ->> 'content_code' <> 'C-001' THEN RAISE EXCEPTION 'TEST FAILED: content code %', r; END IF;
    PERFORM pg_temp.expect(prg.create_content(' Trust ', 1, 2, p_by => mgr), false, 'content_exists', 'dup content');
    PERFORM pg_temp.expect(prg.create_content('Trust', 2, 2, p_by => mgr), true, NULL, 'same name other type');
    PERFORM pg_temp.expect(prg.update_content(c, p_segment_id => 99, p_by => mgr), false, 'segment_invalid', 'bad segment');
    PERFORM pg_temp.expect(prg.update_content(c, p_description => 'Basics', p_by => mgr), true, NULL, 'update content');
    IF (SELECT modified_by_id FROM prg.content WHERE id = c) <> mgr THEN RAISE EXCEPTION 'TEST FAILED: modified_by'; END IF;

    RAISE NOTICE 'TEST 01 passed';
END $$;

ROLLBACK;

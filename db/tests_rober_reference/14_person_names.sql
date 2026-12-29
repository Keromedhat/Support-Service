-- TEST 14: Arabic + English names - both required (3 names, right letters), shown in the screen language, old one-name paths still work.
BEGIN;
DO $$
DECLARE u_mgr uuid := gen_random_uuid(); mgr integer; r jsonb; p integer; kid integer; old integer;
        ar text := U&'\0645\0646\0649 \0639\0627\062F\0644 \062D\0633\0646';          -- Arabic: 3 names
        ar_kid text := U&'\064A\0648\0633\0641 \0623\062D\0645\062F \0633\0645\064A\0631';
BEGIN
    mgr := (sst.create_staff('Mona', 'mona', 1, 'mona@t.local', p_auth_user_id => u_mgr) ->> 'staff_id')::integer;

    -- the rules
    r := prg.create_person(p_name_ar => ar, p_mobile => '01055550001', p_birth_date => '1990-01-01', p_gender => 'F', p_by => mgr);
    IF r ->> 'code' <> 'name_en_required' THEN RAISE EXCEPTION 'TEST FAILED [en required] %', r; END IF;
    r := prg.create_person(p_name_ar => 'Mona Adel Hassan', p_name_en => 'Mona Adel Hassan', p_mobile => '01055550001', p_birth_date => '1990-01-01', p_gender => 'F', p_by => mgr);
    IF r ->> 'code' <> 'name_ar_not_arabic' THEN RAISE EXCEPTION 'TEST FAILED [arabic letters] %', r; END IF;
    r := prg.create_person(p_name_ar => ar, p_name_en => ar, p_mobile => '01055550001', p_birth_date => '1990-01-01', p_gender => 'F', p_by => mgr);
    IF r ->> 'code' <> 'name_en_not_english' THEN RAISE EXCEPTION 'TEST FAILED [english letters] %', r; END IF;
    r := prg.create_person(p_name_ar => ar, p_name_en => 'Mona Adel', p_mobile => '01055550001', p_birth_date => '1990-01-01', p_gender => 'F', p_by => mgr);
    IF r ->> 'code' <> 'name_en_three_parts' THEN RAISE EXCEPTION 'TEST FAILED [3 names] %', r; END IF;
    r := prg.create_person(p_name_ar => ar, p_name_en => '  Mona   Adel Hassan ', p_mobile => '01055550001', p_birth_date => '1990-01-01', p_gender => 'F', p_by => mgr);
    p := (r ->> 'person_id')::integer;
    IF NOT (r ->> 'ok')::boolean OR (SELECT full_name || '|' || name_en || '|' || name_ar FROM prg.persons WHERE id = p) <> 'Mona Adel Hassan|Mona Adel Hassan|' || ar THEN
        RAISE EXCEPTION 'TEST FAILED [saved both] %', r;
    END IF;
    kid := (prg.create_person(p_name_ar => ar_kid, p_name_en => 'Youssef Ahmed Samir', p_is_dependent => true, p_guardian_person_id => p,
                              p_birth_date => '2020-01-01', p_gender => 'M', p_by => mgr) ->> 'person_id')::integer;
    IF kid IS NULL THEN RAISE EXCEPTION 'TEST FAILED [child]'; END IF;

    -- an old one-name person (old paths): the name goes to the column of its letters; completing it at the next edit
    old := (prg.create_person('Old Client Name', '01055550002', p_birth_date => '1980-01-01', p_gender => 'M', p_by => mgr) ->> 'person_id')::integer;
    IF (SELECT name_en FROM prg.persons WHERE id = old) <> 'Old Client Name' OR (SELECT name_ar FROM prg.persons WHERE id = old) IS NOT NULL THEN
        RAISE EXCEPTION 'TEST FAILED [old path]';
    END IF;
    r := prg.update_person(old, p_name_ar => 'Old Client Name', p_by => mgr);
    IF r ->> 'code' <> 'name_ar_not_arabic' THEN RAISE EXCEPTION 'TEST FAILED [checked at edit] %', r; END IF;
    r := prg.update_person(old, p_name_ar => ar, p_by => mgr);
    IF NOT (r ->> 'ok')::boolean OR (SELECT name_ar FROM prg.persons WHERE id = old) <> ar THEN RAISE EXCEPTION 'TEST FAILED [edit names] %', r; END IF;

    -- shown in the screen language (header Accept-Language)
    PERFORM set_config('request.headers', '{"accept-language":"ar"}', true);
    IF (SELECT full_name FROM prg.vw_person_directory WHERE person_id = p) <> ar
       OR (SELECT guardian_name FROM prg.vw_person_directory WHERE person_id = kid) <> ar THEN
        RAISE EXCEPTION 'TEST FAILED [arabic screen]';
    END IF;
    PERFORM set_config('request.headers', '{"accept-language":"en"}', true);
    IF (SELECT full_name FROM prg.vw_person_directory WHERE person_id = p) <> 'Mona Adel Hassan' THEN RAISE EXCEPTION 'TEST FAILED [english screen]'; END IF;
    PERFORM set_config('request.headers', 'not json', true);
    IF (SELECT full_name FROM prg.vw_person_directory WHERE person_id = p) <> 'Mona Adel Hassan' THEN RAISE EXCEPTION 'TEST FAILED [bad header]'; END IF;
    PERFORM set_config('request.headers', '', true);
    u_mgr := gen_random_uuid();   -- reused for the receptionist's login
    PERFORM sst.create_staff('Rana', 'rana', 2, p_can_use_service_app => true, p_auth_user_id => u_mgr, p_by => mgr);
    PERFORM set_config('test.rec', u_mgr::text, true);
    PERFORM set_config('test.p', p::text, true);
END $$;

-- a signed-in receptionist reads the names (the website's real path), in Arabic and in English
SET LOCAL ROLE authenticated;
DO $$ BEGIN PERFORM auth.test_sign_in(current_setting('test.rec')::uuid); END $$;
DO $$
BEGIN
    PERFORM set_config('request.headers', '{"accept-language":"ar"}', true);
    IF (SELECT full_name FROM api.person_directory WHERE person_id = current_setting('test.p')::integer) !~ U&'[\0600-\06FF]' THEN
        RAISE EXCEPTION 'TEST FAILED [receptionist arabic]';
    END IF;
    PERFORM set_config('request.headers', '{"accept-language":"en"}', true);
    IF (SELECT full_name FROM api.person_directory WHERE person_id = current_setting('test.p')::integer) <> 'Mona Adel Hassan' THEN
        RAISE EXCEPTION 'TEST FAILED [receptionist english]';
    END IF;
    -- the other views that show names (person page, round page)
    PERFORM count(*) FROM api.person_profile;
    PERFORM count(*) FROM api.enrollment_balances;
    PERFORM count(*) FROM api.round_summary;
END $$;
RESET ROLE;
ROLLBACK;
\echo 'TEST 14 PASSED: Arabic + English names required, right letters, 3 names, screen language, old names completed at the next edit.'

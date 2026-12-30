-- =====================================================================================================
-- MERGE 110 | THE PUBLIC COURSE FORM TAKES A TWO-PART NAME AND A MOBILE; THE CLIENT ID IS OPTIONAL
--
-- The owner's words (30 Dec 2026): "لما حد عايز يحجز كورس معين وهو قديم ميحجزش ب id بتاعو، يحجز باسمه
-- ثنائي ونزود رقم تليفون و id اختياري".
--
-- So the application sheet no longer opens with "first time / already registered", and a returning
-- client no longer has to find a Client ID: everybody writes a two-part name (first name + family name)
-- and a mobile number, and the Client ID is an optional extra that only has to agree with the mobile.
--
-- What this migration changes, and nothing else:
--   1. prg.fn_name_ok: two names are enough (first name + family name), everywhere. His rule for a
--      beneficiary's name is "two names, not one" - the three-name rule was the build's own. The staff
--      rules already carried the words "at least 2 names" while enforcing three; now the words are true.
--      The refusal codes keep their old names (name_ar_three_parts, ...) so every screen's message map
--      keeps working; only the words in them change.
--   2. prg.ensure_person: the site's own way to a person - found by mobile, or created with the name
--      alone (no birth date, no gender needed). Staff entry still goes through prg.create_person and keeps its
--      access, birth-date, gender, mobile, and other checks; it shares this two-part name floor.
--   3. stg.receive_course_application: the birth date and the gender become optional; the names are
--      stored in both languages whether or not a Client ID was given.
--   4. stg.process_form_submission: the applicant is found/created by prg.ensure_person, so a person
--      with no birth date is accepted. Nothing else in the flow changes: the answer is saved in
--      stg.form_submissions first, the person and the enrollment ("Applied") are made after it.
--
-- Not touched: the mobile dedupe (one adult per mobile), the merged_into path of a beneficiary, the
-- seats and the round rules, the money, and the staff forms.
--
-- Safe to run more than once.
-- =====================================================================================================

-- ---------- 1. two names are enough ----------
CREATE OR REPLACE FUNCTION prg.fn_name_ok(p_name text) RETURNS boolean
LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
    SELECT coalesce(btrim(p_name), '') <> ''
       AND array_length(regexp_split_to_array(btrim(p_name), '\s+'), 1) >= 2
$$;

-- the same rule, with its own words for the public site
CREATE OR REPLACE FUNCTION prg.fn_names_check(p_ar text, p_en text, p_prefix text DEFAULT '') RETURNS jsonb
LANGUAGE plpgsql STABLE SET search_path = '' AS $$
DECLARE who text := CASE WHEN p_prefix = 'child_' THEN 'the child''s ' ELSE 'the ' END;
BEGIN
    IF nullif(btrim(p_ar), '') IS NULL THEN RETURN lkp.fn_fail(p_prefix || 'name_ar_required', 'Please write ' || who || 'name in Arabic.'); END IF;
    IF nullif(btrim(p_en), '') IS NULL THEN RETURN lkp.fn_fail(p_prefix || 'name_en_required', 'Please write ' || who || 'name in English.'); END IF;
    IF btrim(p_ar) !~ (U&'^[\0600-\06FF' || ' .''-]+$') THEN
        RETURN lkp.fn_fail(p_prefix || 'name_ar_not_arabic', 'Write ' || who || 'Arabic name in Arabic letters.');
    END IF;
    IF btrim(p_en) !~ '^[A-Za-z .''-]+$' THEN
        RETURN lkp.fn_fail(p_prefix || 'name_en_not_english', 'Write ' || who || 'English name in English letters.');
    END IF;
    IF NOT prg.fn_name_ok(p_ar) THEN RETURN lkp.fn_fail(p_prefix || 'name_ar_three_parts', 'Write ' || who || 'first name and the family name.'); END IF;
    IF NOT prg.fn_name_ok(p_en) THEN RETURN lkp.fn_fail(p_prefix || 'name_en_three_parts', 'Write ' || who || 'first name and the family name.'); END IF;
    IF length(p_ar) > 150 OR length(p_en) > 150 THEN RETURN lkp.fn_fail('too_long', 'The name is too long.'); END IF;
    RETURN NULL;
END $$;

-- (prg.create_person and prg.update_person already carry the words "at least 2 names (first name and
--  family name)" while they were enforcing three: this change makes the words true.)

-- ---------- 2. the site's own door to a person: found by mobile, or made with the name alone ----------
CREATE OR REPLACE FUNCTION prg.ensure_person(
    p_name_ar    text,
    p_name_en    text,
    p_mobile     text,
    p_birth_date date    DEFAULT NULL,
    p_gender     text    DEFAULT NULL,
    p_email      text    DEFAULT NULL,
    p_address    text    DEFAULT NULL,
    p_by         integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_mob text; v_id integer; v_code text; v_ar text; v_en text;
BEGIN
    v_ar  := prg.fn_clean_name(p_name_ar);
    v_en  := prg.fn_clean_name(p_name_en);
    v_mob := prg.fn_normalize_mobile(p_mobile);
    IF v_mob IS NULL THEN RETURN lkp.fn_fail('mobile_invalid', 'Please write a correct mobile number.'); END IF;
    IF v_ar IS NULL AND v_en IS NULL THEN RETURN lkp.fn_fail('name_required', 'Please write your name.'); END IF;
    IF p_birth_date IS NOT NULL AND p_birth_date > lkp.fn_today() THEN
        RETURN lkp.fn_fail('birth_date_invalid', 'The birth date cannot be in the future.');
    END IF;

    -- one adult per mobile number: a returning client is found, never created a second time
    SELECT id, person_code INTO v_id, v_code FROM prg.persons WHERE mobile_e164 = v_mob AND NOT is_dependent LIMIT 1;
    IF v_id IS NOT NULL THEN
        RETURN lkp.fn_ok('Person already exists (matched by mobile number).',
                         jsonb_build_object('person_id', v_id, 'person_code', v_code, 'is_new', false));
    END IF;

    BEGIN
        v_code := 'P-' || lpad(lkp.fn_next_number('PERSON')::text, 6, '0');
        INSERT INTO prg.persons (person_code, full_name, name_ar, name_en, is_dependent, mobile_e164, email,
                                 birth_date, gender, address, created_by_id)
        VALUES (v_code, coalesce(v_en, v_ar), v_ar, v_en, false, v_mob, nullif(btrim(p_email), ''),
                p_birth_date, prg.fn_gender(p_gender), nullif(btrim(p_address), ''), p_by)
        RETURNING id INTO v_id;
        INSERT INTO prg.person_roles (person_id, role_id, created_by_id)
        SELECT v_id, id, p_by FROM lkp.person_roles WHERE role_name = 'Member';
    EXCEPTION WHEN unique_violation THEN
        -- two applicants saved the same mobile at the same moment: return the first one
        SELECT id, person_code INTO v_id, v_code FROM prg.persons WHERE mobile_e164 = v_mob AND NOT is_dependent LIMIT 1;
        IF v_id IS NULL THEN RETURN lkp.fn_fail_from_error(SQLSTATE, SQLERRM); END IF;
        RETURN lkp.fn_ok('Person already exists (matched by mobile number).',
                         jsonb_build_object('person_id', v_id, 'person_code', v_code, 'is_new', false));
    END;
    RETURN lkp.fn_ok('Person created.', jsonb_build_object('person_id', v_id, 'person_code', v_code, 'is_new', true));
END $$;

REVOKE ALL ON FUNCTION prg.ensure_person(text, text, text, date, text, text, text, integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION prg.ensure_person(text, text, text, date, text, text, text, integer) TO authenticated;

-- ---------- 3. receiving one application: name + mobile, and the Client ID only when it is given ----------
CREATE OR REPLACE FUNCTION stg.receive_course_application(
    p_response_id              text,
    p_round_id                 integer,
    p_client_code              text    DEFAULT NULL,   -- OPTIONAL: the client's own ID, when he knows it
    p_applicant_name           text    DEFAULT NULL,   -- the ENGLISH name
    p_applicant_mobile         text    DEFAULT NULL,
    p_applicant_email          text    DEFAULT NULL,
    p_applicant_birth_date     date    DEFAULT NULL,   -- optional
    p_applicant_gender         text    DEFAULT NULL,   -- optional
    p_applicant_address        text    DEFAULT NULL,
    p_participant_is_dependent boolean DEFAULT false,
    p_participant_name         text    DEFAULT NULL,   -- the child's ENGLISH name
    p_participant_birth_date   date    DEFAULT NULL,
    p_participant_gender       text    DEFAULT NULL,
    p_answers                  jsonb   DEFAULT NULL,
    p_applicant_name_ar        text    DEFAULT NULL,   -- the ARABIC name
    p_participant_name_ar      text    DEFAULT NULL)   -- the child's ARABIC name
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_id integer; v_mob text; v_content integer; v_chk jsonb; p record; s record; v_label text;
BEGIN
    p_response_id := nullif(btrim(p_response_id), '');
    p_client_code := upper(nullif(btrim(p_client_code), ''));
    p_participant_is_dependent := coalesce(p_participant_is_dependent, false);
    IF p_response_id IS NULL OR length(p_response_id) > 100 THEN RETURN lkp.fn_fail('response_id_required', 'Please reload the page and try again.'); END IF;

    -- the same answer sent twice: give the same reply again
    SELECT * INTO s FROM stg.form_submissions WHERE form_id = 'site' AND response_id = p_response_id;
    IF s.id IS NOT NULL THEN
        RETURN lkp.fn_ok('Thank you, we received your request.', jsonb_build_object('submission_id', s.id,
               'client_code', CASE WHEN s.applicant_is_new THEN (SELECT person_code FROM prg.persons WHERE id = s.applicant_person_id) END));
    END IF;

    v_content := stg.fn_site_round_open(p_round_id);
    IF v_content IS NULL THEN RETURN lkp.fn_fail('round_closed', 'This course is not open for requests any more.'); END IF;
    v_mob := prg.fn_normalize_mobile(p_applicant_mobile);
    IF v_mob IS NULL THEN RETURN lkp.fn_fail('mobile_invalid', 'Please write a correct mobile number.'); END IF;

    IF p_client_code IS NOT NULL THEN
        -- the Client ID was given: it and the mobile must belong to the same person (no hint which one is wrong)
        SELECT id, full_name, name_ar, name_en, mobile_e164 INTO p FROM prg.persons
        WHERE person_code = p_client_code AND NOT is_dependent AND is_active;
        IF p.id IS NULL OR p.mobile_e164 IS DISTINCT FROM v_mob THEN
            RETURN lkp.fn_fail('client_not_found', 'The Client ID and the mobile number do not match our records.');
        END IF;
        p_applicant_name    := p.full_name;
        p_applicant_name_ar := coalesce(p.name_ar, p.full_name);
        IF p.name_en IS NOT NULL THEN p_applicant_name := p.name_en; END IF;
    ELSE
        p_applicant_name    := prg.fn_clean_name(p_applicant_name);
        p_applicant_name_ar := prg.fn_clean_name(p_applicant_name_ar);
        v_chk := prg.fn_names_check(p_applicant_name_ar, p_applicant_name);
        IF v_chk IS NOT NULL THEN RETURN v_chk; END IF;
        IF p_applicant_email IS NOT NULL AND btrim(p_applicant_email) <> '' AND btrim(p_applicant_email) !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN
            RETURN lkp.fn_fail('email_invalid', 'The e-mail address is not valid.');
        END IF;
        IF p_applicant_birth_date IS NOT NULL AND p_applicant_birth_date > lkp.fn_today() THEN
            RETURN lkp.fn_fail('birth_date_invalid', 'The birth date cannot be in the future.');
        END IF;
        IF length(coalesce(p_applicant_address, '')) > 300 OR length(coalesce(p_applicant_email, '')) > 150 THEN
            RETURN lkp.fn_fail('too_long', 'Some answers are too long.');
        END IF;
    END IF;
    IF p_participant_is_dependent THEN
        p_participant_name    := prg.fn_clean_name(p_participant_name);
        p_participant_name_ar := prg.fn_clean_name(p_participant_name_ar);
        v_chk := prg.fn_names_check(p_participant_name_ar, p_participant_name, 'child_');
        IF v_chk IS NOT NULL THEN RETURN v_chk; END IF;
        IF p_participant_birth_date IS NULL OR prg.fn_gender(p_participant_gender) IS NULL THEN
            RETURN lkp.fn_fail('child_details_required', 'Please write the child''s birth date and gender.');
        END IF;
        IF p_participant_birth_date > lkp.fn_today() THEN RETURN lkp.fn_fail('birth_date_invalid', 'The birth date cannot be in the future.'); END IF;
    END IF;

    v_chk := stg.fn_check_answers(v_content, p_answers);
    IF NOT (v_chk ->> 'ok')::boolean THEN RETURN v_chk; END IF;

    -- flood protection (same settings as the old form)
    IF (SELECT count(*) FROM stg.form_submissions WHERE received_at > lkp.fn_now() - interval '1 hour')
       >= lkp.fn_setting_int('FormMaxPerHour', 300) THEN
        RETURN lkp.fn_fail('busy', 'We receive many requests right now. Please try again later.');
    END IF;
    IF (SELECT count(*) FROM stg.form_submissions
        WHERE received_at > lkp.fn_now() - interval '1 hour' AND prg.fn_normalize_mobile(applicant_mobile) = v_mob)
       >= lkp.fn_setting_int('FormMaxPerMobilePerHour', 3) THEN
        RETURN lkp.fn_fail('too_many', 'You already sent several requests. We will contact you soon.');
    END IF;

    SELECT coalesce(r.form_choice_label, c.content_name || ' - ' || r.round_number) INTO v_label
    FROM prg.rounds r JOIN prg.content c ON c.id = r.content_id WHERE r.id = p_round_id;

    -- save FIRST, then process (a processing failure never loses the answer)
    INSERT INTO stg.form_submissions (form_id, response_id, service_choice, round_id, submitted_at, client_code, answers,
                                      applicant_name, applicant_name_ar, applicant_name_en, applicant_mobile, applicant_email,
                                      applicant_birth_date, applicant_gender, applicant_address,
                                      participant_is_dependent, participant_name, participant_name_ar, participant_name_en,
                                      participant_birth_date, participant_gender)
    VALUES ('site', p_response_id, v_label, p_round_id, lkp.fn_now(), p_client_code, v_chk -> 'answers',
            p_applicant_name, p_applicant_name_ar, p_applicant_name,
            btrim(p_applicant_mobile),
            nullif(btrim(p_applicant_email), ''),
            p_applicant_birth_date,
            nullif(btrim(p_applicant_gender), ''),
            nullif(btrim(p_applicant_address), ''),
            p_participant_is_dependent,
            CASE WHEN p_participant_is_dependent THEN p_participant_name END,
            CASE WHEN p_participant_is_dependent THEN p_participant_name_ar END,
            CASE WHEN p_participant_is_dependent THEN p_participant_name END,
            CASE WHEN p_participant_is_dependent THEN p_participant_birth_date END,
            CASE WHEN p_participant_is_dependent THEN nullif(btrim(p_participant_gender), '') END)
    ON CONFLICT (form_id, response_id) DO NOTHING
    RETURNING id INTO v_id;
    IF v_id IS NULL THEN
        SELECT id INTO v_id FROM stg.form_submissions WHERE form_id = 'site' AND response_id = p_response_id;
        RETURN lkp.fn_ok('Thank you, we received your request.', jsonb_build_object('submission_id', v_id));
    END IF;

    PERFORM stg.process_form_submission(v_id);
    SELECT * INTO s FROM stg.form_submissions WHERE id = v_id;
    -- the Client ID is given ONLY to a person created now (an existing mobile never reveals anyone's ID)
    RETURN lkp.fn_ok('Thank you, we received your request.', jsonb_build_object(
        'submission_id', v_id,
        'client_code', CASE WHEN s.applicant_is_new THEN (SELECT person_code FROM prg.persons WHERE id = s.applicant_person_id) END,
        'known_client', p_client_code IS NULL AND s.applicant_is_new IS FALSE AND s.processing_status = 'Processed'));
END $$;

-- ---------- 4. processing: the applicant is found by mobile, or made with the name alone ----------
CREATE OR REPLACE FUNCTION stg.process_form_submission(p_submission_id integer) RETURNS jsonb
LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE
    f record; v_sys integer := (SELECT id FROM sst.support_team WHERE user_code = 'SYSTEM');
    v_round integer; v_applicant integer; v_participant integer; r jsonb; v_enr integer; v_msg text; v_already boolean := false;
    v_is_new boolean := false; v_content integer;
BEGIN
    SELECT * INTO f FROM stg.form_submissions WHERE id = p_submission_id FOR UPDATE;
    IF f.id IS NULL THEN RETURN lkp.fn_fail('submission_not_found', 'Submission not found.'); END IF;
    IF f.processing_status = 'Processed' THEN
        RETURN lkp.fn_ok('Already processed.', jsonb_build_object('enrollment_id', f.enrollment_id));
    END IF;
    IF f.processing_status = 'Dismissed' THEN RETURN lkp.fn_fail('dismissed', 'This request was dismissed by staff.'); END IF;

    BEGIN
        v_round := f.round_id;
        IF v_round IS NULL THEN
            SELECT id INTO v_round FROM prg.rounds
            WHERE form_choice_label = btrim(f.service_choice) AND is_active AND round_status_id IN (1, 2, 3);
        END IF;
        IF v_round IS NULL OR NOT EXISTS (SELECT 1 FROM prg.rounds WHERE id = v_round AND is_active AND round_status_id IN (1, 2, 3)) THEN
            RAISE EXCEPTION USING ERRCODE = 'P0001',
                  MESSAGE = 'The chosen round "' || coalesce(f.service_choice, '(empty)') || '" is not open any more. Choose the right round, then retry.';
        END IF;
        IF EXISTS (SELECT 1 FROM prg.vw_round_summary WHERE round_id = v_round AND seats_left IS NOT NULL AND seats_left <= 0) THEN
            RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = 'The round is full. Call the client, then choose another round or dismiss.';
        END IF;

        -- 1) the person who filled the form: by Client ID when one was given, else by mobile, else made now
        IF f.client_code IS NOT NULL THEN
            SELECT id INTO v_applicant FROM prg.persons WHERE person_code = f.client_code AND NOT is_dependent;
            IF v_applicant IS NULL THEN RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = 'Client ID ' || f.client_code || ' not found.'; END IF;
        ELSE
            r := prg.ensure_person(f.applicant_name_ar, f.applicant_name_en, f.applicant_mobile,
                                   f.applicant_birth_date, f.applicant_gender, f.applicant_email, f.applicant_address, v_sys);
            IF NOT (r ->> 'ok')::boolean THEN RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = r ->> 'msg'; END IF;
            v_applicant := (r ->> 'person_id')::integer;
            v_is_new := coalesce((r ->> 'is_new')::boolean, false);
        END IF;
        v_participant := v_applicant;

        -- 2) the participant, when it is a child / baby
        IF f.participant_is_dependent THEN
            r := prg.create_person(f.participant_name, NULL, true, v_applicant, NULL, NULL, f.participant_birth_date, f.participant_gender, NULL,
                                   p_name_ar => f.participant_name_ar, p_name_en => f.participant_name_en, p_by => v_sys);
            IF NOT (r ->> 'ok')::boolean THEN RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = r ->> 'msg'; END IF;
            v_participant := (r ->> 'person_id')::integer;
        END IF;

        -- 3) the enrollment (Applied). "Already enrolled" is not an error: the existing enrollment is linked.
        r := prg.create_enrollment(v_participant, v_round, coalesce(f.submitted_at, f.received_at), 'Online request form', v_sys);
        IF NOT (r ->> 'ok')::boolean THEN
            IF r ->> 'code' = 'already_enrolled' THEN v_already := true;
            ELSE RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = r ->> 'msg'; END IF;
        END IF;
        v_enr := (r ->> 'enrollment_id')::integer;

        -- 4) the answers of the course questions (the first answers stay when the person applies twice)
        IF f.answers IS NOT NULL AND v_enr IS NOT NULL THEN
            SELECT content_id INTO v_content FROM prg.rounds WHERE id = v_round;
            INSERT INTO prg.enrollment_answers (enrollment_id, content_id, answers) VALUES (v_enr, v_content, f.answers)
            ON CONFLICT (enrollment_id) DO NOTHING;
        END IF;

        UPDATE stg.form_submissions
           SET round_id = v_round, applicant_person_id = v_applicant, participant_person_id = v_participant, enrollment_id = v_enr,
               applicant_is_new = v_is_new,
               processing_status = 'Processed', processed_at = lkp.fn_now(), error_message = NULL, attempt_count = attempt_count + 1
         WHERE id = p_submission_id;
    EXCEPTION WHEN OTHERS THEN
        v_msg := left(SQLERRM, 500);
        UPDATE stg.form_submissions SET processing_status = 'Failed', error_message = v_msg, attempt_count = attempt_count + 1
         WHERE id = p_submission_id;
        RETURN lkp.fn_fail('processing_failed', v_msg);
    END;

    RETURN lkp.fn_ok(CASE WHEN v_already THEN 'Already enrolled - the existing enrollment was linked.' ELSE 'Application recorded.' END,
                     jsonb_build_object('enrollment_id', v_enr, 'already', v_already));
END $$;

-- -----------------------------------------------------------------------------------------------------
-- Check after running (as the owner): the door still answers, and an unknown Client ID is refused
--   SELECT api.public_course_apply('check-1', <an open round id>, NULL, 'Test User', '01000000000',
--          NULL, NULL, NULL, NULL, false, NULL, NULL, NULL, '{}'::jsonb, 'تجربة مستخدم', NULL);
--   -- expect {"ok": true, "code": ...} and a new row in stg.form_submissions with processing_status Processed
-- -----------------------------------------------------------------------------------------------------

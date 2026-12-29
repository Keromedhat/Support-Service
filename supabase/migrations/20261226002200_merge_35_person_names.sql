-- =====================================================================================================
-- SUPPORT SERVICE + COUNSELLING  |  migration 19: every person has an ARABIC name and an ENGLISH name
--   * prg.persons.name_ar + prg.persons.name_en (both required for new people and at the next edit of old people,
--     at least 3 names each, the Arabic one in Arabic letters, the English one in English letters)
--   * full_name stays (= the English name, else the Arabic one) so old reports and rules keep working
--   * the views show the name in the language of the screen: the website sends "Accept-Language: ar" or "en"
--     (the money pages always send "ar": finance uses the Arabic name). No header = English.
--   * the public course site asks both names (also the child's)
-- =====================================================================================================

-- ---------- 1. the two columns (old people: the name goes to the column of its letters) ----------
ALTER TABLE prg.persons
    ADD COLUMN name_ar text CHECK (length(name_ar) <= 150),
    ADD COLUMN name_en text CHECK (length(name_en) <= 150);

-- true when the text has Arabic letters
CREATE OR REPLACE FUNCTION prg.fn_has_arabic(p text) RETURNS boolean
LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
    SELECT coalesce(p ~ U&'[\0600-\06FF]', false)
$$;

UPDATE prg.persons
   SET name_ar = CASE WHEN prg.fn_has_arabic(full_name) THEN full_name END,
       name_en = CASE WHEN NOT prg.fn_has_arabic(full_name) THEN full_name END;

-- keeps full_name in step; a rule that still writes only full_name (old paths) puts it in the column of its letters
CREATE OR REPLACE FUNCTION prg.trg_person_names() RETURNS trigger
LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
    IF TG_OP = 'UPDATE' AND NEW.full_name IS DISTINCT FROM OLD.full_name
       AND NEW.name_ar IS NOT DISTINCT FROM OLD.name_ar AND NEW.name_en IS NOT DISTINCT FROM OLD.name_en THEN
        IF prg.fn_has_arabic(NEW.full_name) THEN NEW.name_ar := NEW.full_name; ELSE NEW.name_en := NEW.full_name; END IF;
    ELSIF NEW.name_ar IS NULL AND NEW.name_en IS NULL THEN
        IF prg.fn_has_arabic(NEW.full_name) THEN NEW.name_ar := NEW.full_name; ELSE NEW.name_en := NEW.full_name; END IF;
    END IF;
    NEW.full_name := coalesce(NEW.name_en, NEW.name_ar, NEW.full_name);
    RETURN NEW;
END $$;
CREATE TRIGGER trg_05_person_names BEFORE INSERT OR UPDATE ON prg.persons FOR EACH ROW EXECUTE FUNCTION prg.trg_person_names();

-- ---------- 2. the name rule (used by the staff forms and the public site) ----------
-- returns NULL when fine, else the refusal. p_prefix 'child_' gives the child's codes.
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
    IF NOT prg.fn_name_ok(p_ar) THEN RETURN lkp.fn_fail(p_prefix || 'name_ar_three_parts', 'The Arabic name needs at least 3 names.'); END IF;
    IF NOT prg.fn_name_ok(p_en) THEN RETURN lkp.fn_fail(p_prefix || 'name_en_three_parts', 'The English name needs at least 3 names.'); END IF;
    IF length(p_ar) > 150 OR length(p_en) > 150 THEN RETURN lkp.fn_fail('too_long', 'The name is too long.'); END IF;
    RETURN NULL;
END $$;

CREATE OR REPLACE FUNCTION prg.fn_clean_name(p text) RETURNS text
LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
    SELECT nullif(regexp_replace(btrim(coalesce(p, '')), '\s+', ' ', 'g'), '')
$$;

-- ---------- 3. which name to show: the language the website asked for ----------
CREATE OR REPLACE FUNCTION prg.fn_name_lang() RETURNS text
LANGUAGE plpgsql STABLE SET search_path = '' AS $$
DECLARE h text := nullif(current_setting('request.headers', true), '');
BEGIN
    IF h IS NULL THEN RETURN 'en'; END IF;
    RETURN CASE WHEN lower(left(coalesce(h::json ->> 'accept-language', ''), 2)) = 'ar' THEN 'ar' ELSE 'en' END;
EXCEPTION WHEN OTHERS THEN
    RETURN 'en';
END $$;

CREATE OR REPLACE FUNCTION prg.fn_person_name(p_full text, p_ar text, p_en text) RETURNS text
LANGUAGE sql STABLE SET search_path = '' AS $$
    SELECT CASE WHEN prg.fn_name_lang() = 'ar' THEN coalesce(p_ar, p_en, p_full) ELSE coalesce(p_en, p_ar, p_full) END
$$;
GRANT EXECUTE ON FUNCTION prg.fn_has_arabic(text), prg.fn_name_lang(), prg.fn_person_name(text, text, text) TO anon, authenticated;

-- ---------- 4. every view that shows a person's name now shows it in the screen's language ----------
-- (the same columns: only "alias.full_name" of prg.persons becomes prg.fn_person_name(...); checked by CREATE OR REPLACE)
DO $views$
DECLARE v record; def text; a text; n integer := 0;
BEGIN
    FOR v IN
        SELECT DISTINCT c.oid, c.oid::regclass::text AS name
        FROM pg_depend d JOIN pg_rewrite r ON r.oid = d.objid JOIN pg_class c ON c.oid = r.ev_class
        JOIN pg_attribute att ON att.attrelid = d.refobjid AND att.attnum = d.refobjsubid
        WHERE d.refobjid = 'prg.persons'::regclass AND att.attname = 'full_name' AND c.oid <> 'prg.persons'::regclass AND c.relkind = 'v'
    LOOP
        def := pg_get_viewdef(v.oid);
        FOR a IN SELECT DISTINCT m[1] FROM regexp_matches(def, 'prg\.persons\s+(\w+)', 'g') m LOOP
            -- a column on its own line keeps its name
            def := regexp_replace(def, '(\n\s+)' || a || '\.full_name(,?\n)',
                                  '\1prg.fn_person_name(' || a || '.full_name, ' || a || '.name_ar, ' || a || '.name_en) AS full_name\2', 'g');
            def := regexp_replace(def, '\m' || a || '\.full_name\M(?!, ' || a || '\.name_ar)',
                                  'prg.fn_person_name(' || a || '.full_name, ' || a || '.name_ar, ' || a || '.name_en)', 'g');
        END LOOP;
        EXECUTE format('CREATE OR REPLACE VIEW %s AS %s', v.name, def);
        n := n + 1;
    END LOOP;
    RAISE NOTICE 'person names: % views now follow the screen language', n;
END $views$;

-- the people list also gives both names (person page, search, Excel)
CREATE OR REPLACE VIEW prg.vw_person_directory AS
SELECT p.id AS person_id,
       p.person_code,
       prg.fn_person_name(p.full_name, p.name_ar, p.name_en) AS full_name,
       CASE WHEN p.is_dependent THEN 'Dependent'::text ELSE 'Adult'::text END AS person_type,
       p.is_dependent,
       p.guardian_person_id,
       g.person_code AS guardian_code,
       prg.fn_person_name(g.full_name, g.name_ar, g.name_en) AS guardian_name,
       coalesce(p.mobile_e164, g.mobile_e164) AS contact_mobile,
       p.email,
       p.birth_date,
       lkp.fn_age_years(p.birth_date, lkp.fn_today()) AS age_years,
       p.gender,
       p.is_active,
       p.created_at,
       p.name_ar,
       p.name_en
FROM prg.persons p
LEFT JOIN prg.persons g ON g.id = p.guardian_person_id;

CREATE OR REPLACE VIEW api.person_directory AS
SELECT * FROM prg.vw_person_directory WHERE (SELECT sst.fn_i_can_any(ARRAY['Service', 'Counselling', 'Manager']));

-- ---------- 5. the person rules get the two names ----------
DROP FUNCTION api.person_create(text, text, boolean, integer, text, text, date, text, text);
DROP FUNCTION api.person_update(integer, text, text, text, text, date, text, text, text, boolean);
DROP FUNCTION prg.create_person(text, text, boolean, integer, text, text, date, text, text, integer);
DROP FUNCTION prg.update_person(integer, text, text, text, text, date, text, text, text, boolean, integer);

CREATE OR REPLACE FUNCTION prg.create_person(
    p_full_name          text    DEFAULT NULL,     -- old paths only (one name); the website sends p_name_ar + p_name_en
    p_mobile             text    DEFAULT NULL,
    p_is_dependent       boolean DEFAULT false,
    p_guardian_person_id integer DEFAULT NULL,
    p_email              text    DEFAULT NULL,
    p_national_id        text    DEFAULT NULL,
    p_birth_date         date    DEFAULT NULL,
    p_gender             text    DEFAULT NULL,
    p_address            text    DEFAULT NULL,
    p_name_ar            text    DEFAULT NULL,
    p_name_en            text    DEFAULT NULL,
    p_by                 integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_mob text; v_id integer; v_code text; v_chk jsonb;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Any') THEN RETURN lkp.fn_fail('sign_in_again', 'Please sign in again (unknown or disabled user).'); END IF;
    p_name_ar := prg.fn_clean_name(p_name_ar);
    p_name_en := prg.fn_clean_name(p_name_en);
    IF p_name_ar IS NOT NULL OR p_name_en IS NOT NULL THEN
        v_chk := prg.fn_names_check(p_name_ar, p_name_en);
        IF v_chk IS NOT NULL THEN RETURN v_chk; END IF;
        p_full_name := p_name_en;
    END IF;
    p_full_name    := coalesce(prg.fn_clean_name(p_full_name), '');
    p_is_dependent := coalesce(p_is_dependent, false);
    p_national_id  := nullif(btrim(p_national_id), '');
    IF p_full_name = '' THEN RETURN lkp.fn_fail('name_required', 'Full name is required.'); END IF;
    IF NOT prg.fn_name_ok(p_full_name) THEN
        RETURN lkp.fn_fail('name_three_parts', 'Please write the full name: at least 3 names (first, father, grandfather).');
    END IF;
    IF p_birth_date IS NULL THEN RETURN lkp.fn_fail('birth_date_required', 'Birth date is required.'); END IF;
    IF p_birth_date > lkp.fn_today() THEN RETURN lkp.fn_fail('birth_date_invalid', 'The birth date cannot be in the future.'); END IF;
    IF prg.fn_gender(p_gender) IS NULL THEN RETURN lkp.fn_fail('gender_required', 'Please choose the gender.'); END IF;

    IF NOT p_is_dependent THEN
        v_mob := prg.fn_normalize_mobile(p_mobile);
        IF v_mob IS NULL THEN RETURN lkp.fn_fail('mobile_required', 'A valid mobile number is required for an adult.'); END IF;
        SELECT id, person_code INTO v_id, v_code FROM prg.persons WHERE mobile_e164 = v_mob AND NOT is_dependent;
        IF v_id IS NOT NULL THEN
            RETURN lkp.fn_ok('Person already exists (matched by mobile number).',
                             jsonb_build_object('person_id', v_id, 'person_code', v_code, 'is_new', false));
        END IF;
    ELSE
        IF p_guardian_person_id IS NULL OR NOT EXISTS (SELECT 1 FROM prg.persons WHERE id = p_guardian_person_id AND NOT is_dependent AND is_active) THEN
            RETURN lkp.fn_fail('guardian_required', 'A child / baby needs an active adult guardian.');
        END IF;
        SELECT id, person_code INTO v_id, v_code FROM prg.persons
        WHERE is_dependent AND guardian_person_id = p_guardian_person_id AND birth_date = p_birth_date
          AND (full_name = p_full_name OR (p_name_ar IS NOT NULL AND name_ar = p_name_ar));
        IF v_id IS NOT NULL THEN
            RETURN lkp.fn_ok('Child already exists under this guardian.',
                             jsonb_build_object('person_id', v_id, 'person_code', v_code, 'is_new', false));
        END IF;
    END IF;

    IF p_national_id IS NOT NULL AND EXISTS (SELECT 1 FROM prg.persons WHERE national_id = p_national_id) THEN
        RETURN lkp.fn_fail('national_id_taken', 'Another person already has this national ID.');
    END IF;

    BEGIN
        v_code := 'P-' || lpad(lkp.fn_next_number('PERSON')::text, 6, '0');
        INSERT INTO prg.persons (person_code, full_name, name_ar, name_en, is_dependent, guardian_person_id, mobile_e164, email, national_id,
                                 birth_date, gender, address, created_by_id)
        VALUES (v_code, p_full_name, p_name_ar, p_name_en, p_is_dependent, CASE WHEN p_is_dependent THEN p_guardian_person_id END,
                CASE WHEN NOT p_is_dependent THEN v_mob END, nullif(btrim(p_email), ''), p_national_id,
                p_birth_date, prg.fn_gender(p_gender), nullif(btrim(p_address), ''), p_by)
        RETURNING id INTO v_id;
        INSERT INTO prg.person_roles (person_id, role_id, created_by_id)
        SELECT v_id, id, p_by FROM lkp.person_roles WHERE role_name = 'Member';
    EXCEPTION WHEN unique_violation THEN
        SELECT id, person_code INTO v_id, v_code FROM prg.persons WHERE mobile_e164 = v_mob AND NOT is_dependent;
        IF v_id IS NOT NULL THEN
            RETURN lkp.fn_ok('Person already exists (matched by mobile number).',
                             jsonb_build_object('person_id', v_id, 'person_code', v_code, 'is_new', false));
        END IF;
        RETURN lkp.fn_fail_from_error(SQLSTATE, SQLERRM);
    END;

    RETURN lkp.fn_ok('Person created. Code: ' || v_code, jsonb_build_object('person_id', v_id, 'person_code', v_code, 'is_new', true));
END $$;

CREATE OR REPLACE FUNCTION prg.update_person(
    p_person_id   integer,
    p_full_name   text    DEFAULT NULL,       -- old paths only
    p_mobile      text    DEFAULT NULL,
    p_email       text    DEFAULT NULL,
    p_national_id text    DEFAULT NULL,
    p_birth_date  date    DEFAULT NULL,
    p_gender      text    DEFAULT NULL,
    p_address     text    DEFAULT NULL,
    p_notes       text    DEFAULT NULL,
    p_is_active   boolean DEFAULT NULL,
    p_name_ar     text    DEFAULT NULL,
    p_name_en     text    DEFAULT NULL,
    p_by          integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_dep boolean; v_mob text; v_old record; v_chk jsonb;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Any') THEN RETURN lkp.fn_fail('sign_in_again', 'Please sign in again (unknown or disabled user).'); END IF;
    SELECT is_dependent INTO v_dep FROM prg.persons WHERE id = p_person_id;
    IF v_dep IS NULL THEN RETURN lkp.fn_fail('person_not_found', 'Person not found.'); END IF;
    p_full_name := prg.fn_clean_name(p_full_name);
    p_name_ar   := prg.fn_clean_name(p_name_ar);
    p_name_en   := prg.fn_clean_name(p_name_en);
    IF p_full_name IS NOT NULL AND NOT prg.fn_name_ok(p_full_name) THEN
        RETURN lkp.fn_fail('name_three_parts', 'Please write the full name: at least 3 names (first, father, grandfather).');
    END IF;
    IF p_birth_date > lkp.fn_today() THEN RETURN lkp.fn_fail('birth_date_invalid', 'The birth date cannot be in the future.'); END IF;
    IF nullif(btrim(p_mobile), '') IS NOT NULL AND v_dep THEN
        RETURN lkp.fn_fail('child_no_mobile', 'A child / baby has no own mobile number (the guardian''s is used).');
    END IF;
    -- when the personal details are edited, the record must end up complete (old records are completed at their next edit)
    IF coalesce(p_full_name, p_name_ar, p_name_en, p_mobile, p_email, p_national_id, p_gender, p_address) IS NOT NULL OR p_birth_date IS NOT NULL THEN
        SELECT full_name, name_ar, name_en, birth_date, gender INTO v_old FROM prg.persons WHERE id = p_person_id;
        IF p_name_ar IS NOT NULL OR p_name_en IS NOT NULL THEN   -- the website sends both names: both must be right
            v_chk := prg.fn_names_check(coalesce(p_name_ar, v_old.name_ar), coalesce(p_name_en, v_old.name_en));
            IF v_chk IS NOT NULL THEN RETURN v_chk; END IF;
        END IF;
        IF coalesce(p_birth_date, v_old.birth_date) IS NULL THEN RETURN lkp.fn_fail('birth_date_required', 'Birth date is required.'); END IF;
        IF coalesce(prg.fn_gender(p_gender), v_old.gender) IS NULL THEN RETURN lkp.fn_fail('gender_required', 'Please choose the gender.'); END IF;
    END IF;
    p_national_id := nullif(btrim(p_national_id), '');
    IF nullif(btrim(p_mobile), '') IS NOT NULL THEN
        IF v_dep THEN RETURN lkp.fn_fail('child_no_mobile', 'A child / baby has no own mobile number (the guardian''s is used).'); END IF;
        v_mob := prg.fn_normalize_mobile(p_mobile);
        IF v_mob IS NULL THEN RETURN lkp.fn_fail('mobile_invalid', 'The mobile number is not valid.'); END IF;
        IF EXISTS (SELECT 1 FROM prg.persons WHERE mobile_e164 = v_mob AND id <> p_person_id) THEN
            RETURN lkp.fn_fail('mobile_taken', 'Another person already has this mobile number.');
        END IF;
    END IF;
    IF p_national_id IS NOT NULL AND EXISTS (SELECT 1 FROM prg.persons WHERE national_id = p_national_id AND id <> p_person_id) THEN
        RETURN lkp.fn_fail('national_id_taken', 'Another person already has this national ID.');
    END IF;

    -- one UPDATE (one history entry). The names trigger keeps full_name in step (an old path writing only full_name still works).
    UPDATE prg.persons
       SET name_ar        = coalesce(p_name_ar, name_ar),
           name_en        = coalesce(p_name_en, name_en),
           full_name      = coalesce(p_full_name, full_name),
           mobile_e164    = coalesce(v_mob, mobile_e164),
           email          = coalesce(nullif(btrim(p_email), ''), email),
           national_id    = coalesce(p_national_id, national_id),
           birth_date     = coalesce(p_birth_date, birth_date),
           gender         = coalesce(prg.fn_gender(p_gender), gender),
           address        = coalesce(p_address, address),
           notes          = coalesce(p_notes, notes),
           is_active      = coalesce(p_is_active, is_active),
           modified_by_id = p_by
     WHERE id = p_person_id;
    RETURN lkp.fn_ok('Person updated.');
EXCEPTION WHEN unique_violation OR check_violation THEN
    RETURN lkp.fn_fail_from_error(SQLSTATE, SQLERRM);
END $$;

SELECT lkp.make_api_wrapper('person_create');
SELECT lkp.make_api_wrapper('person_update');

-- rules that call create_person with p_by in 10th place: name it (the new name parameters come before p_by)
DO $fix$
DECLARE f text; src text; new_src text;
BEGIN
    -- (the courses' own cns.create_counsellor is not ported: counsellors are the centre's therapists)
    FOREACH f IN ARRAY ARRAY['stg.process_form_submission(integer)'] LOOP
        src := pg_get_functiondef(f::regprocedure);
        new_src := replace(src, 'p_gender, NULL, p_by)', 'p_gender, NULL, p_by => p_by)');
        new_src := replace(new_src, 'f.applicant_address, v_sys)',
                           'f.applicant_address, p_name_ar => f.applicant_name_ar, p_name_en => f.applicant_name_en, p_by => v_sys)');
        new_src := replace(new_src, 'f.participant_gender, NULL, v_sys)',
                           'f.participant_gender, NULL, p_name_ar => f.participant_name_ar, p_name_en => f.participant_name_en, p_by => v_sys)');
        IF new_src = src THEN RAISE EXCEPTION 'person names: could not update %', f; END IF;
        IF f LIKE 'stg.%' THEN
            -- the new form columns must exist before the function is checked
            ALTER TABLE stg.form_submissions
                ADD COLUMN IF NOT EXISTS applicant_name_ar   text,
                ADD COLUMN IF NOT EXISTS applicant_name_en   text,
                ADD COLUMN IF NOT EXISTS participant_name_ar text,
                ADD COLUMN IF NOT EXISTS participant_name_en text;
        END IF;
        EXECUTE new_src;
    END LOOP;
END $fix$;

-- ---------- 6. the public course site asks both names ----------
DROP FUNCTION api.server_course_apply(text, integer, text, text, text, text, date, text, text, boolean, text, date, text, jsonb);
DROP FUNCTION stg.receive_course_application(text, integer, text, text, text, text, date, text, text, boolean, text, date, text, jsonb);

CREATE OR REPLACE FUNCTION stg.receive_course_application(
    p_response_id              text,
    p_round_id                 integer,
    p_client_code              text    DEFAULT NULL,   -- returning client: Client ID + mobile
    p_applicant_name           text    DEFAULT NULL,   -- new client: the ENGLISH name
    p_applicant_mobile         text    DEFAULT NULL,
    p_applicant_email          text    DEFAULT NULL,
    p_applicant_birth_date     date    DEFAULT NULL,
    p_applicant_gender         text    DEFAULT NULL,
    p_applicant_address        text    DEFAULT NULL,
    p_participant_is_dependent boolean DEFAULT false,
    p_participant_name         text    DEFAULT NULL,   -- the child's ENGLISH name
    p_participant_birth_date   date    DEFAULT NULL,
    p_participant_gender       text    DEFAULT NULL,
    p_answers                  jsonb   DEFAULT NULL,
    p_applicant_name_ar        text    DEFAULT NULL,   -- new client: the ARABIC name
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
        -- returning client: the Client ID and the mobile must belong to the same person (no hint which one is wrong)
        SELECT id, full_name, name_ar, mobile_e164 INTO p FROM prg.persons WHERE person_code = p_client_code AND NOT is_dependent AND is_active;
        IF p.id IS NULL OR p.mobile_e164 IS DISTINCT FROM v_mob THEN
            RETURN lkp.fn_fail('client_not_found', 'The Client ID and the mobile number do not match our records.');
        END IF;
        p_applicant_name := p.full_name;
        p_applicant_name_ar := p.name_ar;
    ELSE
        p_applicant_name    := prg.fn_clean_name(p_applicant_name);
        p_applicant_name_ar := prg.fn_clean_name(p_applicant_name_ar);
        v_chk := prg.fn_names_check(p_applicant_name_ar, p_applicant_name);
        IF v_chk IS NOT NULL THEN RETURN v_chk; END IF;
        IF p_applicant_birth_date IS NULL THEN RETURN lkp.fn_fail('birth_date_required', 'Please write your birth date.'); END IF;
        IF prg.fn_gender(p_applicant_gender) IS NULL THEN RETURN lkp.fn_fail('gender_required', 'Please choose your gender.'); END IF;
        IF p_applicant_email IS NOT NULL AND btrim(p_applicant_email) <> '' AND btrim(p_applicant_email) !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN
            RETURN lkp.fn_fail('email_invalid', 'The e-mail address is not valid.');
        END IF;
        IF p_applicant_birth_date > lkp.fn_today() THEN RETURN lkp.fn_fail('birth_date_invalid', 'The birth date cannot be in the future.'); END IF;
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
            p_applicant_name,
            CASE WHEN p_client_code IS NULL THEN p_applicant_name_ar END, CASE WHEN p_client_code IS NULL THEN p_applicant_name END,
            btrim(p_applicant_mobile),
            CASE WHEN p_client_code IS NULL THEN nullif(btrim(p_applicant_email), '') END,
            CASE WHEN p_client_code IS NULL THEN p_applicant_birth_date END,
            CASE WHEN p_client_code IS NULL THEN nullif(btrim(p_applicant_gender), '') END,
            CASE WHEN p_client_code IS NULL THEN nullif(btrim(p_applicant_address), '') END,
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

CREATE OR REPLACE FUNCTION api.server_course_apply(
    p_response_id              text,
    p_round_id                 integer,
    p_client_code              text    DEFAULT NULL,
    p_applicant_name           text    DEFAULT NULL,
    p_applicant_mobile         text    DEFAULT NULL,
    p_applicant_email          text    DEFAULT NULL,
    p_applicant_birth_date     date    DEFAULT NULL,
    p_applicant_gender         text    DEFAULT NULL,
    p_applicant_address        text    DEFAULT NULL,
    p_participant_is_dependent boolean DEFAULT false,
    p_participant_name         text    DEFAULT NULL,
    p_participant_birth_date   date    DEFAULT NULL,
    p_participant_gender       text    DEFAULT NULL,
    p_answers                  jsonb   DEFAULT NULL,
    p_applicant_name_ar        text    DEFAULT NULL,
    p_participant_name_ar      text    DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
    RETURN stg.receive_course_application(p_response_id, p_round_id, p_client_code, p_applicant_name, p_applicant_mobile, p_applicant_email,
                                          p_applicant_birth_date, p_applicant_gender, p_applicant_address, p_participant_is_dependent,
                                          p_participant_name, p_participant_birth_date, p_participant_gender, p_answers,
                                          p_applicant_name_ar, p_participant_name_ar);
EXCEPTION WHEN OTHERS THEN
    RETURN lkp.fn_fail('error', 'Sorry, something went wrong. Please try again.');
END $$;
REVOKE ALL ON FUNCTION api.server_course_apply(text, integer, text, text, text, text, date, text, text, boolean, text, date, text, jsonb, text, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION api.server_course_apply(text, integer, text, text, text, text, date, text, text, boolean, text, date, text, jsonb, text, text) TO service_role;

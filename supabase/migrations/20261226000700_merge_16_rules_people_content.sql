-- =====================================================================================================
-- SUPPORT SERVICE + COUNSELLING  |  migration 3: result format + rules for STAFF, PERSONS, CONTENT
--
-- HOW EVERY RULE WORKS (replaces the SQL Server procedures)
--   * Each rule is a function in its private schema, e.g. prg.create_person(..., p_by integer).
--     p_by = the staff member doing it. The website never passes p_by itself: the api.* wrappers
--     (migration 9) fill it from the signed-in Supabase user, so nobody can act as somebody else.
--   * Each rule returns ONE json object:
--       success : {"ok": true,  "msg": "Person created. Code: P-000001", ...new ids...}
--       refused : {"ok": false, "code": "mobile_required", "msg": "A valid mobile number is required ..."}
--     "code" lets the website show the message in Arabic; "msg" is the English text.
--   * A PostgreSQL function is all-or-nothing: if anything fails, nothing is saved.
-- =====================================================================================================

INSERT INTO lkp.app_settings (setting_key, setting_value, description) VALUES
    ('StaffLoginDomain', 'staff.supportservice.app',
     'Staff sign in with a username; Supabase needs an e-mail, so the login e-mail is username@this-domain (never used for mail)')
ON CONFLICT (setting_key) DO NOTHING;

-- =====================================================================================================
-- 0. RESULT HELPERS
-- =====================================================================================================
CREATE OR REPLACE FUNCTION lkp.fn_fail(p_code text, p_msg text) RETURNS jsonb
LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
    SELECT jsonb_build_object('ok', false, 'code', p_code, 'msg', p_msg)
$$;

CREATE OR REPLACE FUNCTION lkp.fn_ok(p_msg text, p_data jsonb DEFAULT '{}'::jsonb) RETURNS jsonb
LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
    SELECT jsonb_build_object('ok', true, 'msg', p_msg) || coalesce(p_data, '{}'::jsonb)
$$;

-- Turn a database error into a friendly refusal (unique rules, check rules ...)
CREATE OR REPLACE FUNCTION lkp.fn_fail_from_error(p_state text, p_msg text) RETURNS jsonb
LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
    SELECT lkp.fn_fail(CASE p_state WHEN '23505' THEN 'duplicate' WHEN '23514' THEN 'rule_broken'
                                    WHEN '23503' THEN 'not_found' ELSE 'error' END, p_msg)
$$;

-- Settings as numbers
CREATE OR REPLACE FUNCTION lkp.fn_setting_int(p_key text, p_default integer) RETURNS integer
LANGUAGE sql STABLE SET search_path = '' AS $$
    SELECT coalesce((SELECT CASE WHEN setting_value ~ '^[0-9]+$' THEN setting_value::integer END
                     FROM lkp.app_settings WHERE setting_key = p_key), p_default)
$$;

-- Gender typed in any style: M / F / Male / Female / first Arabic letter of the Arabic words
CREATE OR REPLACE FUNCTION prg.fn_gender(p_raw text) RETURNS char(1)
LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
    SELECT CASE
             WHEN f = '' THEN NULL
             WHEN upper(f) = 'M' OR f = U&'\0630' THEN 'M'                 -- male / Arabic dhal
             WHEN upper(f) = 'F' OR f IN (U&'\0623', U&'\0627') THEN 'F'   -- female / Arabic alef
             ELSE NULL END
    FROM (SELECT left(btrim(coalesce(p_raw, '')), 1) AS f) x
$$;

-- =====================================================================================================
-- 1. STAFF
--    Creating a user is done by the website's server part (Supabase Edge Function), because only it may
--    create a Supabase login:
--      1) sst.create_staff(..., p_auth_user_id => NULL)   -> checks everything, saves nothing ("dry run")
--      2) the Edge Function creates the Supabase login    -> gets its id
--      3) sst.create_staff(..., p_auth_user_id => id)     -> saves the user
-- =====================================================================================================
CREATE OR REPLACE FUNCTION sst.create_staff(
    p_full_name               text,
    p_username                text,
    p_user_level_id           integer,                -- 1 Manager, 2 Receptionist
    p_email                   text    DEFAULT NULL,
    p_can_use_service_app     boolean DEFAULT NULL,   -- NULL = yes for managers, no for receptionists
    p_can_use_counselling_app boolean DEFAULT NULL,
    p_person_id               integer DEFAULT NULL,
    p_auth_user_id            uuid    DEFAULT NULL,   -- NULL = only check, save nothing
    p_by                      integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE
    v_bootstrap boolean := NOT EXISTS (SELECT 1 FROM sst.support_team WHERE user_level_id = 1 AND NOT is_system_account AND is_active);
    v_prefix    text;
    v_code      text;
    v_id        integer;
    v_svc       boolean;
    v_cns       boolean;
BEGIN
    IF NOT v_bootstrap AND NOT sst.fn_has_access(p_by, 'Manager') THEN
        RETURN lkp.fn_fail('manager_only', 'Only a manager can create users.');
    END IF;
    IF v_bootstrap AND p_user_level_id IS DISTINCT FROM 1 THEN
        RETURN lkp.fn_fail('first_user_manager', 'The first account of the system must be a Manager.');
    END IF;

    p_full_name := btrim(coalesce(p_full_name, ''));
    p_username  := lower(btrim(coalesce(p_username, '')));
    p_email     := nullif(lower(btrim(p_email)), '');
    IF p_full_name = '' THEN RETURN lkp.fn_fail('name_required', 'Full name is required.'); END IF;
    IF p_username !~ '^[a-z0-9._-]{3,30}$' THEN
        RETURN lkp.fn_fail('username_invalid', 'Username: 3 to 30 characters, only English letters, digits, dot, dash or underscore, no spaces.');
    END IF;
    IF EXISTS (SELECT 1 FROM sst.support_team WHERE lower(username) = p_username) THEN
        RETURN lkp.fn_fail('username_taken', 'This username is already taken.');
    END IF;
    SELECT code_prefix INTO v_prefix FROM lkp.user_levels WHERE id = p_user_level_id;
    IF v_prefix IS NULL THEN RETURN lkp.fn_fail('level_invalid', 'Invalid user level.'); END IF;
    IF p_email IS NOT NULL AND p_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN
        RETURN lkp.fn_fail('email_invalid', 'The e-mail address is not valid.');
    END IF;
    IF p_email IS NOT NULL AND EXISTS (SELECT 1 FROM sst.support_team WHERE lower(email) = p_email) THEN
        RETURN lkp.fn_fail('email_taken', 'Another user already has this e-mail.');
    END IF;
    IF p_person_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM prg.persons WHERE id = p_person_id) THEN
        RETURN lkp.fn_fail('person_not_found', 'Linked person not found.');
    END IF;

    IF p_auth_user_id IS NULL THEN
        RETURN lkp.fn_ok('Ready to create the user.',
                         jsonb_build_object('login_email', p_username || '@' ||
                             (SELECT setting_value FROM lkp.app_settings WHERE setting_key = 'StaffLoginDomain')));
    END IF;
    IF EXISTS (SELECT 1 FROM sst.support_team WHERE auth_user_id = p_auth_user_id) THEN
        RETURN lkp.fn_fail('login_in_use', 'This login account already belongs to another user.');
    END IF;

    v_svc := coalesce(p_can_use_service_app,     p_user_level_id = 1);
    v_cns := coalesce(p_can_use_counselling_app, p_user_level_id = 1);
    v_code := v_prefix || '-' || lpad(lkp.fn_next_number(v_prefix)::text, 4, '0');

    INSERT INTO sst.support_team (user_code, username, full_name, email, user_level_id, can_use_service_app, can_use_counselling_app,
                                  auth_user_id, must_change_password, person_id, created_by_id)
    VALUES (v_code, p_username, p_full_name, p_email, p_user_level_id, v_svc, v_cns,
            p_auth_user_id, true, p_person_id, (SELECT id FROM sst.support_team WHERE id = p_by))
    RETURNING id INTO v_id;

    RETURN lkp.fn_ok('User created: ' || v_code || ' (' || p_username || '). The user must change the password at first sign-in.'
                     || CASE WHEN NOT v_svc AND NOT v_cns THEN ' Note: no app access was given yet.' ELSE '' END,
                     jsonb_build_object('staff_id', v_id, 'user_code', v_code));
EXCEPTION WHEN unique_violation OR check_violation OR foreign_key_violation THEN
    RETURN lkp.fn_fail_from_error(SQLSTATE, SQLERRM);
END $$;

-- Change a user's details / access / disable. NULL = keep the current value.
CREATE OR REPLACE FUNCTION sst.update_staff(
    p_staff_id                integer,
    p_full_name               text    DEFAULT NULL,
    p_email                   text    DEFAULT NULL,
    p_user_level_id           integer DEFAULT NULL,
    p_can_use_service_app     boolean DEFAULT NULL,
    p_can_use_counselling_app boolean DEFAULT NULL,
    p_is_active               boolean DEFAULT NULL,
    p_last_working_date       date    DEFAULT NULL,
    p_by                      integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_level integer; v_active boolean;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Manager') THEN RETURN lkp.fn_fail('manager_only', 'Only a manager can change users.'); END IF;
    IF NOT EXISTS (SELECT 1 FROM sst.support_team WHERE id = p_staff_id AND NOT is_system_account) THEN
        RETURN lkp.fn_fail('user_not_found', 'User not found.');
    END IF;
    p_full_name := nullif(btrim(p_full_name), '');
    p_email     := nullif(lower(btrim(p_email)), '');
    IF p_user_level_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM lkp.user_levels WHERE id = p_user_level_id) THEN
        RETURN lkp.fn_fail('level_invalid', 'Invalid user level.');
    END IF;
    IF p_email IS NOT NULL AND p_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN
        RETURN lkp.fn_fail('email_invalid', 'The e-mail address is not valid.');
    END IF;
    IF p_email IS NOT NULL AND EXISTS (SELECT 1 FROM sst.support_team WHERE lower(email) = p_email AND id <> p_staff_id) THEN
        RETURN lkp.fn_fail('email_taken', 'Another user already has this e-mail.');
    END IF;

    SELECT coalesce(p_user_level_id, user_level_id), coalesce(p_is_active, is_active) INTO v_level, v_active
    FROM sst.support_team WHERE id = p_staff_id;
    IF (v_level <> 1 OR NOT v_active)
       AND NOT EXISTS (SELECT 1 FROM sst.support_team WHERE user_level_id = 1 AND is_active AND NOT is_system_account AND id <> p_staff_id) THEN
        RETURN lkp.fn_fail('last_manager', 'This is the last active manager - the change would lock everyone out of the Managers part.');
    END IF;

    UPDATE sst.support_team
       SET full_name               = coalesce(p_full_name, full_name),
           email                   = coalesce(p_email, email),
           user_level_id           = v_level,
           can_use_service_app     = coalesce(p_can_use_service_app, can_use_service_app),
           can_use_counselling_app = coalesce(p_can_use_counselling_app, can_use_counselling_app),
           is_active               = v_active,
           last_working_date       = coalesce(p_last_working_date, last_working_date),
           modified_by_id          = p_by
     WHERE id = p_staff_id;
    RETURN lkp.fn_ok(CASE WHEN NOT v_active THEN 'User disabled.' ELSE 'User updated.' END);
EXCEPTION WHEN unique_violation OR check_violation THEN
    RETURN lkp.fn_fail_from_error(SQLSTATE, SQLERRM);
END $$;

-- After the Supabase sign-in: may this user open this part of the website? Records the sign-in.
-- p_app: 'Service' | 'Counselling' | 'Manager'
CREATE OR REPLACE FUNCTION sst.sign_in_check(p_app text, p_by integer) RETURNS jsonb
LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE r record; v_ok boolean; v_why text;
BEGIN
    IF p_app NOT IN ('Service', 'Counselling', 'Manager') THEN
        RETURN lkp.fn_fail('app_unknown', 'Unknown app name (use Service, Counselling or Manager).');
    END IF;
    SELECT s.id, s.full_name, s.username, s.user_level_id, ul.level_name, s.must_change_password,
           s.can_use_service_app, s.can_use_counselling_app
    INTO r FROM sst.support_team s JOIN lkp.user_levels ul ON ul.id = s.user_level_id
    WHERE s.id = p_by AND s.is_active AND NOT s.is_system_account;

    IF r.id IS NULL THEN
        v_ok := false; v_why := 'This account is disabled or unknown. Please contact a manager.';
    ELSIF NOT sst.fn_has_access(r.id, p_app) THEN
        v_ok := false; v_why := 'Your account does not have access to this part.';
    ELSE
        v_ok := true;
        UPDATE sst.support_team SET last_login_at = lkp.fn_now() WHERE id = r.id;
    END IF;

    INSERT INTO logs.activity_log (staff_id, app_name, action_name, is_success, error_message)
    VALUES ((SELECT id FROM sst.support_team WHERE id = p_by), p_app, 'Login', v_ok, v_why);

    IF NOT v_ok THEN
        RETURN lkp.fn_fail(CASE WHEN r.id IS NULL THEN 'account_disabled' ELSE 'no_access' END, v_why);
    END IF;
    RETURN lkp.fn_ok('Welcome, ' || r.full_name || '.' || CASE WHEN r.must_change_password THEN ' Please change your password now.' ELSE '' END,
                     jsonb_build_object('staff_id', r.id, 'full_name', r.full_name, 'username', r.username,
                                        'user_level_id', r.user_level_id, 'user_level', r.level_name,
                                        'must_change_password', r.must_change_password,
                                        'can_use_service_app', r.can_use_service_app,
                                        'can_use_counselling_app', r.can_use_counselling_app,
                                        'is_manager', r.user_level_id = 1));
END $$;

-- The user changed the own password in Supabase: clear the "must change" flag.
CREATE OR REPLACE FUNCTION sst.password_changed(p_by integer) RETURNS jsonb
LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Any') THEN RETURN lkp.fn_fail('user_not_found', 'User not found.'); END IF;
    UPDATE sst.support_team SET must_change_password = false, password_changed_at = lkp.fn_now(), modified_by_id = p_by WHERE id = p_by;
    INSERT INTO logs.activity_log (staff_id, action_name, is_success) VALUES (p_by, 'ChangePassword', true);
    RETURN lkp.fn_ok('Password changed.');
END $$;

-- A manager resets a user's password. Step 1 (check, returns the login id for the Edge Function),
-- step 2 after Supabase changed it: the user must change it at the next sign-in.
CREATE OR REPLACE FUNCTION sst.reset_password(p_staff_id integer, p_done boolean, p_by integer) RETURNS jsonb
LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_auth uuid;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Manager') THEN RETURN lkp.fn_fail('manager_only', 'Only a manager can reset passwords.'); END IF;
    SELECT auth_user_id INTO v_auth FROM sst.support_team WHERE id = p_staff_id AND NOT is_system_account;
    IF v_auth IS NULL THEN RETURN lkp.fn_fail('user_not_found', 'User not found.'); END IF;
    IF NOT coalesce(p_done, false) THEN
        RETURN lkp.fn_ok('Ready to reset the password.', jsonb_build_object('auth_user_id', v_auth,
                         'min_password_length', lkp.fn_setting_int('MinPasswordLength', 8)));
    END IF;
    UPDATE sst.support_team SET must_change_password = true, modified_by_id = p_by WHERE id = p_staff_id;
    INSERT INTO logs.activity_log (staff_id, action_name, entity_name, entity_id, is_success)
    VALUES (p_by, 'ResetPassword', 'Staff', p_staff_id, true);
    RETURN lkp.fn_ok('Password reset. The user must change it at the next sign-in.');
END $$;

-- =====================================================================================================
-- 2. PERSONS
-- =====================================================================================================

-- Find-or-create. Adult: matched by the normalized mobile. Child / baby: needs an adult guardian + birth date.
CREATE OR REPLACE FUNCTION prg.create_person(
    p_full_name          text,
    p_mobile             text    DEFAULT NULL,     -- raw, any format (adults)
    p_is_dependent       boolean DEFAULT false,
    p_guardian_person_id integer DEFAULT NULL,     -- children only
    p_email              text    DEFAULT NULL,
    p_national_id        text    DEFAULT NULL,
    p_birth_date         date    DEFAULT NULL,
    p_gender             text    DEFAULT NULL,
    p_address            text    DEFAULT NULL,
    p_by                 integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_mob text; v_id integer; v_code text;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Any') THEN RETURN lkp.fn_fail('sign_in_again', 'Please sign in again (unknown or disabled user).'); END IF;
    p_full_name    := btrim(coalesce(p_full_name, ''));
    p_is_dependent := coalesce(p_is_dependent, false);
    p_national_id  := nullif(btrim(p_national_id), '');
    IF p_full_name = '' THEN RETURN lkp.fn_fail('name_required', 'Full name is required.'); END IF;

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
        IF p_birth_date IS NULL THEN RETURN lkp.fn_fail('birth_date_required', 'Birth date is required for a child / baby.'); END IF;
        SELECT id, person_code INTO v_id, v_code FROM prg.persons
        WHERE is_dependent AND guardian_person_id = p_guardian_person_id AND full_name = p_full_name AND birth_date = p_birth_date;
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
        INSERT INTO prg.persons (person_code, full_name, is_dependent, guardian_person_id, mobile_e164, email, national_id,
                                 birth_date, gender, address, created_by_id)
        VALUES (v_code, p_full_name, p_is_dependent, CASE WHEN p_is_dependent THEN p_guardian_person_id END,
                CASE WHEN NOT p_is_dependent THEN v_mob END, nullif(btrim(p_email), ''), p_national_id,
                p_birth_date, prg.fn_gender(p_gender), nullif(btrim(p_address), ''), p_by)
        RETURNING id INTO v_id;
        INSERT INTO prg.person_roles (person_id, role_id, created_by_id)
        SELECT v_id, id, p_by FROM lkp.person_roles WHERE role_name = 'Member';
    EXCEPTION WHEN unique_violation THEN
        -- two people saved the same mobile at the same moment: return the first one
        SELECT id, person_code INTO v_id, v_code FROM prg.persons WHERE mobile_e164 = v_mob AND NOT is_dependent;
        IF v_id IS NOT NULL THEN
            RETURN lkp.fn_ok('Person already exists (matched by mobile number).',
                             jsonb_build_object('person_id', v_id, 'person_code', v_code, 'is_new', false));
        END IF;
        RETURN lkp.fn_fail_from_error(SQLSTATE, SQLERRM);
    END;

    RETURN lkp.fn_ok('Person created. Code: ' || v_code, jsonb_build_object('person_id', v_id, 'person_code', v_code, 'is_new', true));
END $$;

-- Edit a person. NULL = keep. A new mobile is normalized and must not belong to someone else.
CREATE OR REPLACE FUNCTION prg.update_person(
    p_person_id   integer,
    p_full_name   text    DEFAULT NULL,
    p_mobile      text    DEFAULT NULL,
    p_email       text    DEFAULT NULL,
    p_national_id text    DEFAULT NULL,
    p_birth_date  date    DEFAULT NULL,
    p_gender      text    DEFAULT NULL,
    p_address     text    DEFAULT NULL,
    p_notes       text    DEFAULT NULL,
    p_is_active   boolean DEFAULT NULL,
    p_by          integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_dep boolean; v_mob text;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Any') THEN RETURN lkp.fn_fail('sign_in_again', 'Please sign in again (unknown or disabled user).'); END IF;
    SELECT is_dependent INTO v_dep FROM prg.persons WHERE id = p_person_id;
    IF v_dep IS NULL THEN RETURN lkp.fn_fail('person_not_found', 'Person not found.'); END IF;
    p_full_name   := nullif(btrim(p_full_name), '');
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

    UPDATE prg.persons
       SET full_name      = coalesce(p_full_name, full_name),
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

-- Give a person an extra role (Instructor, Counsellor ...) - managers
CREATE OR REPLACE FUNCTION prg.assign_role(p_person_id integer, p_role_name text, p_by integer) RETURNS jsonb
LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_role integer;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Manager') THEN RETURN lkp.fn_fail('manager_only', 'Only a manager can assign roles.'); END IF;
    SELECT id INTO v_role FROM lkp.person_roles WHERE role_name = p_role_name AND is_active;
    IF v_role IS NULL THEN RETURN lkp.fn_fail('role_unknown', 'Unknown role.'); END IF;
    IF NOT EXISTS (SELECT 1 FROM prg.persons WHERE id = p_person_id AND NOT is_dependent) THEN
        RETURN lkp.fn_fail('adult_only', 'Roles can only be given to existing adult persons.');
    END IF;
    INSERT INTO prg.person_roles (person_id, role_id, created_by_id) VALUES (p_person_id, v_role, p_by)
    ON CONFLICT (person_id, role_id) DO NOTHING;
    RETURN lkp.fn_ok('Role assigned.');
END $$;

-- =====================================================================================================
-- 3. CONTENT (courses / seminars) - managers
-- =====================================================================================================
CREATE OR REPLACE FUNCTION prg.create_content(
    p_content_name    text,
    p_content_type_id integer,
    p_segment_id      integer,
    p_description     text    DEFAULT NULL,
    p_by              integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_prefix text; v_code text; v_id integer;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Manager') THEN RETURN lkp.fn_fail('manager_only', 'Only a manager can add courses / seminars.'); END IF;
    p_content_name := btrim(coalesce(p_content_name, ''));
    IF p_content_name = '' THEN RETURN lkp.fn_fail('name_required', 'Content name is required.'); END IF;
    SELECT code_prefix INTO v_prefix FROM lkp.content_types WHERE id = p_content_type_id AND is_active;
    IF v_prefix IS NULL THEN RETURN lkp.fn_fail('type_invalid', 'Invalid or inactive content type.'); END IF;
    IF NOT EXISTS (SELECT 1 FROM lkp.segment_types WHERE id = p_segment_id AND is_active) THEN
        RETURN lkp.fn_fail('segment_invalid', 'Invalid or inactive segment.');
    END IF;
    IF EXISTS (SELECT 1 FROM prg.content WHERE content_type_id = p_content_type_id AND content_name = p_content_name) THEN
        RETURN lkp.fn_fail('content_exists', 'Content with this name already exists for this type.');
    END IF;

    v_code := v_prefix || '-' || lpad(lkp.fn_next_number(v_prefix)::text, 3, '0');
    INSERT INTO prg.content (content_code, content_name, content_type_id, segment_id, description, created_by_id)
    VALUES (v_code, p_content_name, p_content_type_id, p_segment_id, nullif(btrim(p_description), ''), p_by)
    RETURNING id INTO v_id;            -- a trigger adds it to the finance tree (migration 7)
    RETURN lkp.fn_ok('Content created. Code: ' || v_code, jsonb_build_object('content_id', v_id, 'content_code', v_code));
EXCEPTION WHEN unique_violation OR check_violation THEN
    RETURN lkp.fn_fail_from_error(SQLSTATE, SQLERRM);
END $$;

CREATE OR REPLACE FUNCTION prg.update_content(
    p_content_id   integer,
    p_content_name text    DEFAULT NULL,
    p_segment_id   integer DEFAULT NULL,
    p_description  text    DEFAULT NULL,
    p_is_active    boolean DEFAULT NULL,
    p_by           integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Manager') THEN RETURN lkp.fn_fail('manager_only', 'Only a manager can change courses / seminars.'); END IF;
    IF NOT EXISTS (SELECT 1 FROM prg.content WHERE id = p_content_id) THEN RETURN lkp.fn_fail('content_not_found', 'Content not found.'); END IF;
    p_content_name := nullif(btrim(p_content_name), '');
    IF p_content_name IS NOT NULL AND EXISTS (
           SELECT 1 FROM prg.content c
           WHERE c.id <> p_content_id AND c.content_name = p_content_name
             AND c.content_type_id = (SELECT content_type_id FROM prg.content WHERE id = p_content_id)) THEN
        RETURN lkp.fn_fail('content_exists', 'Another content of the same type already has this name.');
    END IF;
    IF p_segment_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM lkp.segment_types WHERE id = p_segment_id AND is_active) THEN
        RETURN lkp.fn_fail('segment_invalid', 'Invalid or inactive segment.');
    END IF;

    UPDATE prg.content
       SET content_name   = coalesce(p_content_name, content_name),
           segment_id     = coalesce(p_segment_id, segment_id),
           description    = coalesce(p_description, description),
           is_active      = coalesce(p_is_active, is_active),
           modified_by_id = p_by
     WHERE id = p_content_id;          -- a trigger keeps the finance row in step (migration 7)
    RETURN lkp.fn_ok('Content updated.');
EXCEPTION WHEN unique_violation OR check_violation THEN
    RETURN lkp.fn_fail_from_error(SQLSTATE, SQLERRM);
END $$;

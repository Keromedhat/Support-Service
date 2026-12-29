-- merge_78: the combined account adds people, including a manager.
-- Its job is people: from the staff screen it adds an employee to Support (المساندة),
-- to Counselling (المشورة), or makes them a manager. The old rule let only a
-- user_level_id = 1 manager create a manager; a combined account (level 2,
-- access_role = 'combined') was refused. This loosens exactly that one check,
-- for combined accounts only. Nothing else about creating users changes.
-- Run after merge_77. Safe to run twice.
CREATE OR REPLACE FUNCTION sst.create_staff(p_full_name text, p_username text, p_user_level_id integer, p_email text DEFAULT NULL::text, p_can_use_service_app boolean DEFAULT NULL::boolean, p_can_use_counselling_app boolean DEFAULT NULL::boolean, p_person_id integer DEFAULT NULL::integer, p_auth_user_id uuid DEFAULT NULL::uuid, p_by integer DEFAULT NULL::integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE
    v_bootstrap boolean := NOT EXISTS (SELECT 1 FROM sst.support_team WHERE user_level_id = 1 AND NOT is_system_account AND is_active);
    v_prefix    text;
    v_code      text;
    v_id        integer;
    v_svc       boolean;
    v_cns       boolean;
BEGIN
    IF NOT v_bootstrap AND NOT sst.fn_has_access(p_by, 'StaffManage') THEN
        RETURN lkp.fn_fail('manager_only', 'Only a manager can create users.');
    END IF;
    IF NOT v_bootstrap AND coalesce(p_user_level_id, 2) = 1
       AND NOT sst.fn_has_access(p_by, 'Manager')
       AND NOT EXISTS (SELECT 1 FROM sst.support_team s
                        WHERE s.id = p_by AND s.access_role = 'combined' AND s.is_active) THEN
        RETURN lkp.fn_fail('manager_only', 'Only a manager or the combined account can create a manager.');
    END IF;
    IF p_by IS NOT NULL AND sst.fn_current_staff_id() IS NOT NULL AND p_by <> sst.fn_current_staff_id() THEN
        RETURN lkp.fn_fail('not_allowed', 'The account does not match the signed-in user.');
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
END $function$;

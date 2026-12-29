-- =====================================================================================================
-- SUPPORT SERVICE + COUNSELLING  |  migration 10: STRICTER RULES (owner review, 10 Dec 2026)
--   1. A new person needs: full name of at least 3 names, birth date, gender (and a mobile for adults).
--      Same for children, counsellors and the public request form. Old records are completed at their next edit.
--   2. Enrollment status: "Attending" only from the round's start date, "Graduated" only from its end date.
--   3. Every money entry (payment, refund, session payment, payout) needs its date.
--   4. The total paid can never go above the price (no exception, also for managers).
--   5. A full round accepts no new enrollments.
-- (Generated from the earlier function texts with checked replacements; ASCII only.)
-- =====================================================================================================

-- A full name has at least 3 parts (first, father, grandfather)
CREATE OR REPLACE FUNCTION prg.fn_name_ok(p_name text) RETURNS boolean
LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
    SELECT coalesce(btrim(p_name), '') <> '' AND array_length(regexp_split_to_array(btrim(p_name), '\s+'), 1) >= 3
$$;

-- Makes (or remakes) the api wrapper of a rule listed in lkp.api_map (same as migration 8).
CREATE OR REPLACE FUNCTION lkp.make_api_wrapper(p_api_name text) RETURNS void
LANGUAGE plpgsql SET search_path = '' AS $gen$
DECLARE m record; v_oid oid; v_args text; v_call text := ''; v_names text[]; i integer;
BEGIN
    SELECT * INTO m FROM lkp.api_map WHERE api_name = p_api_name;
    IF m.api_name IS NULL THEN RAISE EXCEPTION 'api_map: % not listed', p_api_name; END IF;
    v_oid := to_regproc(m.rule_name)::oid;
    IF v_oid IS NULL THEN RAISE EXCEPTION 'api_map: rule % not found', m.rule_name; END IF;
    SELECT proargnames INTO v_names FROM pg_catalog.pg_proc WHERE oid = v_oid;
    IF v_names[array_upper(v_names, 1)] <> 'p_by' THEN RAISE EXCEPTION 'api_map: % must end with p_by', m.rule_name; END IF;
    v_args := regexp_replace(pg_catalog.pg_get_function_arguments(v_oid), ',?\s*p_by integer( DEFAULT [^,]+)?$', '');
    FOR i IN 1 .. array_upper(v_names, 1) - 1 LOOP
        v_call := v_call || format('%1$I => %1$I, ', v_names[i]);
    END LOOP;
    EXECUTE format($f$
        CREATE FUNCTION api.%1$I(%2$s) RETURNS jsonb
        LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = '' AS $body$
        DECLARE v_me integer := sst.fn_current_staff_id(); v_msg text;
        BEGIN
            IF v_me IS NULL THEN
                RETURN lkp.fn_fail('sign_in_again', 'Please sign in again (unknown or disabled user).');
            END IF;
            RETURN %3$s(%4$sp_by => v_me);
        EXCEPTION WHEN OTHERS THEN
            v_msg := SQLERRM;
            INSERT INTO logs.activity_log (staff_id, app_name, action_name, is_success, error_message)
            VALUES (v_me, 'api', %5$L, false, left(v_msg, 1000));
            RETURN lkp.fn_fail(CASE SQLSTATE WHEN '23505' THEN 'duplicate' WHEN '23514' THEN 'rule_broken' ELSE 'error' END, v_msg);
        END $body$;$f$,
        m.api_name, v_args, m.rule_name, v_call, m.api_name);
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC', to_regproc('api.' || m.api_name)::oid::regprocedure);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', to_regproc('api.' || m.api_name)::oid::regprocedure);
END $gen$;
REVOKE ALL ON FUNCTION lkp.make_api_wrapper(text) FROM PUBLIC;

-- ---------- 1. people ----------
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
    p_full_name    := regexp_replace(btrim(coalesce(p_full_name, '')), '\s+', ' ', 'g');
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
DECLARE v_dep boolean; v_mob text; v_old record;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Any') THEN RETURN lkp.fn_fail('sign_in_again', 'Please sign in again (unknown or disabled user).'); END IF;
    SELECT is_dependent INTO v_dep FROM prg.persons WHERE id = p_person_id;
    IF v_dep IS NULL THEN RETURN lkp.fn_fail('person_not_found', 'Person not found.'); END IF;
    p_full_name   := nullif(regexp_replace(btrim(p_full_name), '\s+', ' ', 'g'), '');
    IF p_full_name IS NOT NULL AND NOT prg.fn_name_ok(p_full_name) THEN
        RETURN lkp.fn_fail('name_three_parts', 'Please write the full name: at least 3 names (first, father, grandfather).');
    END IF;
    IF p_birth_date > lkp.fn_today() THEN RETURN lkp.fn_fail('birth_date_invalid', 'The birth date cannot be in the future.'); END IF;
    -- when the personal details are edited, the record must end up complete (old records are completed at their next edit)
    IF coalesce(p_full_name, p_mobile, p_email, p_national_id, p_gender, p_address) IS NOT NULL OR p_birth_date IS NOT NULL THEN
        SELECT full_name, birth_date, gender INTO v_old FROM prg.persons WHERE id = p_person_id;
        IF p_full_name IS NULL AND NOT prg.fn_name_ok(v_old.full_name) THEN
            RETURN lkp.fn_fail('name_three_parts', 'Please write the full name: at least 3 names (first, father, grandfather).');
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

-- ---------- 2 + 5. enrollments ----------
CREATE OR REPLACE FUNCTION prg.create_enrollment(
    p_person_id  integer,
    p_round_id   integer,
    p_applied_at timestamp DEFAULT NULL,      -- NULL = now (pass the form submission time)
    p_notes      text      DEFAULT NULL,
    p_by         integer   DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_price numeric; v_status integer; v_id integer; v_cap integer; v_taken integer;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Service') THEN RETURN lkp.fn_fail('no_service_access', 'You do not have access to the Support Service part.'); END IF;
    IF NOT EXISTS (SELECT 1 FROM prg.persons WHERE id = p_person_id AND is_active) THEN
        RETURN lkp.fn_fail('person_not_found', 'Person not found or inactive.');
    END IF;
    -- the round row is locked: two people cannot take the last seat at the same moment
    SELECT price, round_status_id, max_capacity INTO v_price, v_status, v_cap FROM prg.rounds WHERE id = p_round_id AND is_active FOR UPDATE;
    IF v_price IS NULL THEN RETURN lkp.fn_fail('round_not_found', 'Round not found or inactive.'); END IF;
    IF v_status IN (4, 5) THEN RETURN lkp.fn_fail('round_closed', 'This round is completed or cancelled.'); END IF;

    SELECT id INTO v_id FROM prg.enrollments WHERE person_id = p_person_id AND round_id = p_round_id AND status_id <> 5 AND is_active;
    IF v_id IS NOT NULL THEN
        RETURN lkp.fn_fail('already_enrolled', 'This person is already enrolled in this round.') || jsonb_build_object('enrollment_id', v_id);
    END IF;
    SELECT count(*) INTO v_taken FROM prg.enrollments WHERE round_id = p_round_id AND is_active AND status_id IN (2, 3, 4);
    IF v_cap IS NOT NULL AND v_taken >= v_cap THEN
        RETURN lkp.fn_fail('round_full', 'The round is full (' || v_cap || ' seats).');
    END IF;

    INSERT INTO prg.enrollments (person_id, round_id, status_id, applied_at, agreed_price, notes, created_by_id)
    VALUES (p_person_id, p_round_id, 1, coalesce(p_applied_at, lkp.fn_now()), v_price, nullif(btrim(p_notes), ''), p_by)
    RETURNING id INTO v_id;
    INSERT INTO prg.enrollment_status_history (enrollment_id, from_status_id, to_status_id, changed_by_id, reason)
    VALUES (v_id, NULL, 1, p_by, 'Application received');
    RETURN lkp.fn_ok('Enrollment created (Applied).', jsonb_build_object('enrollment_id', v_id));
EXCEPTION WHEN unique_violation THEN
    -- the same person was enrolled at the same moment by somebody else
    SELECT id INTO v_id FROM prg.enrollments WHERE person_id = p_person_id AND round_id = p_round_id AND status_id <> 5 AND is_active;
    RETURN lkp.fn_fail('already_enrolled', 'This person is already enrolled in this round.') || jsonb_build_object('enrollment_id', v_id);
END $$;

CREATE OR REPLACE FUNCTION prg.change_enrollment_status(
    p_enrollment_id integer,
    p_new_status_id integer,
    p_reason        text    DEFAULT NULL,      -- required when cancelling
    p_by            integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_old integer; v_round integer; v_cap integer; v_taken integer; v_now timestamp := lkp.fn_now(); v_start date; v_end date;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Service') THEN RETURN lkp.fn_fail('no_service_access', 'You do not have access to the Support Service part.'); END IF;
    SELECT status_id, round_id INTO v_old, v_round FROM prg.enrollments WHERE id = p_enrollment_id AND is_active;
    IF v_old IS NULL THEN RETURN lkp.fn_fail('enrollment_not_found', 'Enrollment not found.'); END IF;
    IF (v_old, p_new_status_id) NOT IN ((1, 2), (1, 5), (2, 3), (2, 5), (3, 4), (3, 5)) THEN
        RETURN lkp.fn_fail('status_move_invalid', 'This status change is not allowed from the current status.');
    END IF;
    p_reason := nullif(btrim(p_reason), '');
    IF p_new_status_id = 5 AND p_reason IS NULL THEN RETURN lkp.fn_fail('reason_required', 'A cancellation reason is required.'); END IF;

    -- attending only after the round starts, graduated only after it ends
    IF p_new_status_id IN (3, 4) THEN
        SELECT start_date, end_date INTO v_start, v_end FROM prg.rounds WHERE id = v_round;
        IF p_new_status_id = 3 AND (v_start IS NULL OR lkp.fn_today() < v_start) THEN
            RETURN lkp.fn_fail('round_not_started', 'The round has not started yet' || coalesce(' (it starts on ' || v_start || ')', ' (no start date is set)') || '.')
                   || jsonb_build_object('start_date', v_start);
        END IF;
        IF p_new_status_id = 4 AND (v_end IS NULL OR lkp.fn_today() < v_end) THEN
            RETURN lkp.fn_fail('round_not_ended', 'The round has not ended yet' || coalesce(' (it ends on ' || v_end || ')', ' (no end date is set)') || '.')
                   || jsonb_build_object('end_date', v_end);
        END IF;
    END IF;

    IF p_new_status_id = 2 THEN
        -- lock the round: two receptionists cannot take the last seat at the same moment
        SELECT max_capacity INTO v_cap FROM prg.rounds WHERE id = v_round FOR UPDATE;
        SELECT count(*) INTO v_taken FROM prg.enrollments WHERE round_id = v_round AND is_active AND status_id IN (2, 3, 4);
        IF v_cap IS NOT NULL AND v_taken >= v_cap THEN
            RETURN lkp.fn_fail('round_full', 'The round is full (' || v_cap || ' seats).');
        END IF;
    END IF;

    UPDATE prg.enrollments
       SET status_id           = p_new_status_id,
           confirmed_at        = CASE WHEN p_new_status_id = 2 THEN v_now ELSE confirmed_at END,
           completed_at        = CASE WHEN p_new_status_id = 4 THEN v_now ELSE completed_at END,
           cancelled_at        = CASE WHEN p_new_status_id = 5 THEN v_now ELSE cancelled_at END,
           cancellation_reason = CASE WHEN p_new_status_id = 5 THEN p_reason ELSE cancellation_reason END,
           modified_by_id      = p_by
     WHERE id = p_enrollment_id;
    INSERT INTO prg.enrollment_status_history (enrollment_id, from_status_id, to_status_id, changed_by_id, reason)
    VALUES (p_enrollment_id, v_old, p_new_status_id, p_by, p_reason);

    -- a cancelled enrollment cannot keep a pending discount request
    IF p_new_status_id = 5 THEN
        UPDATE fin.discount_requests
           SET status = 'Rejected', decided_at = v_now, decided_by_email = '(system)', decided_by_staff_id = p_by,
               decision_note = 'Enrollment cancelled', modified_by_id = p_by
         WHERE enrollment_id = p_enrollment_id AND status = 'Pending';
    END IF;
    RETURN lkp.fn_ok('Status changed.');
END $$;

-- ---------- 3 + 4. money ----------
CREATE OR REPLACE FUNCTION fin.create_ledger_entry(
    p_category_id            integer,
    p_amount                 numeric,
    p_payment_method_id      integer,
    p_receipt_number         text,                       -- REQUIRED for every entry
    p_entry_date             date    DEFAULT NULL,       -- NULL = today
    p_department_id          integer DEFAULT NULL,
    p_responsible_staff_id   integer DEFAULT NULL,       -- NULL = the signed-in user
    p_counterparty_name      text    DEFAULT NULL,       -- received from / paid to
    p_counterparty_person_id integer DEFAULT NULL,
    p_round_id               integer DEFAULT NULL,
    p_enrollment_id          integer DEFAULT NULL,
    p_counselling_booking_id uuid DEFAULT NULL,
    p_segment_id             integer DEFAULT NULL,
    p_notes                  text    DEFAULT NULL,
    p_allow_overpayment      boolean DEFAULT false,
    p_by                     integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE
    cp record; v_is_mgr boolean; v_id integer;
    e_round integer; e_net numeric; e_person integer;
    s_counsellor integer; s_status integer; s_net numeric;
    v_paid numeric; v_refunded numeric;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Any') THEN RETURN lkp.fn_fail('sign_in_again', 'Please sign in again (unknown or disabled user).'); END IF;
    v_is_mgr := sst.fn_has_access(p_by, 'Manager');
    IF p_entry_date IS NULL THEN RETURN lkp.fn_fail('date_required', 'The date is required.'); END IF;
    p_responsible_staff_id := coalesce(p_responsible_staff_id, p_by);
    p_allow_overpayment    := false;   -- never: the total paid can never go above the price (kept only for old callers)
    p_counterparty_name    := nullif(btrim(p_counterparty_name), '');
    IF p_amount IS NULL OR p_amount <= 0 THEN RETURN lkp.fn_fail('amount_invalid', 'Amount must be greater than zero.'); END IF;

    SELECT * INTO cp FROM fin.vw_category_paths WHERE category_id = p_category_id;
    IF cp.category_id IS NULL THEN RETURN lkp.fn_fail('category_required', 'Please choose all four levels (the last one is the name).'); END IF;
    IF NOT cp.is_selectable THEN RETURN lkp.fn_fail('category_inactive', 'The selected category is inactive.'); END IF;
    IF NOT EXISTS (SELECT 1 FROM lkp.payment_methods WHERE id = p_payment_method_id AND is_active) THEN
        RETURN lkp.fn_fail('payment_method_invalid', 'Invalid payment method.');
    END IF;
    IF NOT EXISTS (SELECT 1 FROM sst.support_team WHERE id = p_responsible_staff_id AND is_active) THEN
        RETURN lkp.fn_fail('responsible_invalid', 'Invalid responsible staff member.');
    END IF;

    -- department
    IF p_enrollment_id IS NOT NULL OR p_round_id IS NOT NULL OR cp.content_id IS NOT NULL THEN
        IF p_counselling_booking_id IS NOT NULL THEN
            RETURN lkp.fn_fail('course_and_session', 'An entry cannot belong to a course and a counselling session at the same time.');
        END IF;
        IF coalesce(p_department_id, 1) <> 1 THEN
            RETURN lkp.fn_fail('department_service', 'Course money always belongs to the Service department.');
        END IF;
        p_department_id := 1;
    ELSIF p_counselling_booking_id IS NOT NULL OR cp.is_counsellor_row THEN
        IF coalesce(p_department_id, 2) <> 2 THEN
            RETURN lkp.fn_fail('department_counselling', 'Counselling money always belongs to the Counselling department.');
        END IF;
        p_department_id := 2;
    END IF;
    IF p_department_id IS NULL OR NOT EXISTS (SELECT 1 FROM lkp.departments WHERE id = p_department_id) THEN
        RETURN lkp.fn_fail('department_required', 'Please choose the department.');
    END IF;
    IF p_department_id = 1 AND NOT sst.fn_has_access(p_by, 'Service') THEN
        RETURN lkp.fn_fail('no_service_access', 'You do not have access to the Service cash book.');
    END IF;
    IF p_department_id = 2 AND NOT sst.fn_has_access(p_by, 'Counselling') THEN
        RETURN lkp.fn_fail('no_counselling_access', 'You do not have access to the Counselling cash book.');
    END IF;
    IF p_department_id = 3 AND NOT v_is_mgr THEN
        RETURN lkp.fn_fail('shared_manager_only', 'Shared costs (rent, salaries ...) are entered by managers only.');
    END IF;
    IF cp.is_counsellor_row AND cp.cash_flow_type_id = 2 AND NOT v_is_mgr THEN
        RETURN lkp.fn_fail('payout_manager_only', 'Counsellor payouts are recorded by a manager on the payout page.');
    END IF;

    -- every money entry needs a receipt number, unique per direction
    p_receipt_number := nullif(btrim(p_receipt_number), '');
    IF p_receipt_number IS NULL THEN RETURN lkp.fn_fail('receipt_required', 'The receipt number is required.'); END IF;
    IF EXISTS (SELECT 1 FROM fin.ledger_entries WHERE cash_flow_type_id = cp.cash_flow_type_id AND receipt_number = p_receipt_number AND NOT is_voided) THEN
        RETURN lkp.fn_fail('receipt_taken', 'This receipt number is already used for this direction.');
    END IF;

    -- course enrollment payment / refund (the enrollment row is locked: two payments at once cannot both pass)
    IF p_enrollment_id IS NOT NULL THEN
        SELECT round_id, net_price, person_id INTO e_round, e_net, e_person
        FROM prg.enrollments WHERE id = p_enrollment_id AND is_active FOR UPDATE;
        IF e_round IS NULL THEN RETURN lkp.fn_fail('enrollment_not_found', 'Enrollment not found.'); END IF;
        IF p_round_id IS NOT NULL AND p_round_id <> e_round THEN
            RETURN lkp.fn_fail('round_mismatch', 'The round does not match the enrollment.');
        END IF;
        p_round_id := e_round;
        IF cp.content_id IS NULL THEN
            RETURN lkp.fn_fail('course_row_required', 'For an enrollment payment choose the course name at level 3.');
        END IF;
        IF NOT EXISTS (SELECT 1 FROM prg.rounds WHERE id = e_round AND content_id = cp.content_id) THEN
            RETURN lkp.fn_fail('course_row_mismatch', 'The course chosen at level 3 is not the course of this enrollment.');
        END IF;
        SELECT coalesce(sum(amount) FILTER (WHERE cash_flow_type_id = 1), 0), coalesce(sum(amount) FILTER (WHERE cash_flow_type_id = 2), 0)
        INTO v_paid, v_refunded FROM fin.ledger_entries WHERE enrollment_id = p_enrollment_id AND NOT is_voided;
        IF cp.cash_flow_type_id = 1 AND NOT p_allow_overpayment AND (v_paid - v_refunded + p_amount) > e_net THEN
            RETURN lkp.fn_fail('exceeds_due', 'This would exceed the amount due. Remaining: ' || (e_net - (v_paid - v_refunded)) || '.')
                   || jsonb_build_object('remaining', e_net - (v_paid - v_refunded));
        END IF;
        IF cp.cash_flow_type_id = 2 AND p_amount > (v_paid - v_refunded) THEN
            RETURN lkp.fn_fail('refund_too_high', 'A refund cannot exceed what was paid. Available to refund: ' || (v_paid - v_refunded) || '.')
                   || jsonb_build_object('available', v_paid - v_refunded);
        END IF;
        IF p_counterparty_name IS NULL THEN
            SELECT full_name, coalesce(p_counterparty_person_id, id) INTO p_counterparty_name, p_counterparty_person_id
            FROM prg.persons WHERE id = e_person;
        END IF;
    END IF;

    -- counselling session payment / refund
    IF p_counselling_booking_id IS NOT NULL THEN
        SELECT counsellor_person_id, session_status_id, net_price INTO s_counsellor, s_status, s_net
        FROM cns.sessions WHERE id = p_counselling_booking_id FOR UPDATE;
        IF s_counsellor IS NULL THEN RETURN lkp.fn_fail('session_not_found', 'Counselling session not found.'); END IF;
        IF cp.linked_person_id IS DISTINCT FROM s_counsellor THEN
            RETURN lkp.fn_fail('counsellor_row_required', 'For a session payment choose this session''s counsellor at level 3.');
        END IF;
        IF cp.cash_flow_type_id = 1 AND s_status <> 2 THEN
            RETURN lkp.fn_fail('session_not_attended', 'A session can be paid only after it is marked Attended.');
        END IF;
        IF cp.cash_flow_type_id = 2 AND NOT v_is_mgr THEN
            RETURN lkp.fn_fail('refund_manager_only', 'Session refunds are entered by managers only.');
        END IF;
        SELECT coalesce(sum(amount) FILTER (WHERE cash_flow_type_id = 1), 0), coalesce(sum(amount) FILTER (WHERE cash_flow_type_id = 2), 0)
        INTO v_paid, v_refunded FROM fin.ledger_entries WHERE counselling_booking_id = p_counselling_booking_id AND NOT is_voided;
        IF cp.cash_flow_type_id = 1 AND NOT p_allow_overpayment AND (v_paid - v_refunded + p_amount) > s_net THEN
            RETURN lkp.fn_fail('exceeds_due', 'This would exceed the session price. Remaining: ' || (s_net - (v_paid - v_refunded)) || '.')
                   || jsonb_build_object('remaining', s_net - (v_paid - v_refunded));
        END IF;
        IF cp.cash_flow_type_id = 2 AND p_amount > (v_paid - v_refunded) THEN
            RETURN lkp.fn_fail('refund_too_high', 'A refund cannot exceed what was paid. Available to refund: ' || (v_paid - v_refunded) || '.')
                   || jsonb_build_object('available', v_paid - v_refunded);
        END IF;
        IF p_counterparty_name IS NULL THEN
            SELECT p.full_name, coalesce(p_counterparty_person_id, p.id) INTO p_counterparty_name, p_counterparty_person_id
            FROM cns.session_participants sp JOIN prg.persons p ON p.id = sp.person_id
            WHERE sp.session_id = p_counselling_booking_id ORDER BY sp.is_primary_client DESC, sp.id LIMIT 1;
        END IF;
    END IF;

    IF cp.content_id IS NOT NULL
       AND (p_round_id IS NULL OR NOT EXISTS (SELECT 1 FROM prg.rounds WHERE id = p_round_id AND content_id = cp.content_id)) THEN
        RETURN lkp.fn_fail('round_required', 'This category is a specific course - choose a round of that course.');
    END IF;
    IF p_round_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM prg.rounds WHERE id = p_round_id) THEN
        RETURN lkp.fn_fail('round_not_found', 'Round not found.');
    END IF;
    IF p_segment_id IS NULL AND p_round_id IS NOT NULL THEN
        SELECT c.segment_id INTO p_segment_id FROM prg.rounds r JOIN prg.content c ON c.id = r.content_id WHERE r.id = p_round_id;
    END IF;

    INSERT INTO fin.ledger_entries (entry_date, department_id, cash_flow_type_id, category_id, amount, payment_method_id, receipt_number,
                                    counterparty_name, counterparty_person_id, responsible_staff_id, round_id, enrollment_id,
                                    counselling_booking_id, segment_id, notes, created_by_id)
    VALUES (p_entry_date, p_department_id, cp.cash_flow_type_id, p_category_id, p_amount, p_payment_method_id, p_receipt_number,
            p_counterparty_name, p_counterparty_person_id, p_responsible_staff_id, p_round_id, p_enrollment_id,
            p_counselling_booking_id, p_segment_id, nullif(btrim(p_notes), ''), p_by)
    RETURNING id INTO v_id;
    RETURN lkp.fn_ok('Entry saved.', jsonb_build_object('ledger_entry_id', v_id));
EXCEPTION
    WHEN unique_violation THEN
        RETURN lkp.fn_fail('receipt_taken', 'This receipt number is already used for this direction.');
    WHEN check_violation OR foreign_key_violation THEN
        RETURN lkp.fn_fail_from_error(SQLSTATE, SQLERRM);
END $$;

-- ---------- 1. the public request form ----------
CREATE OR REPLACE FUNCTION stg.receive_form_submission(
    p_response_id              text,               -- a unique id made by the page for this answer
    p_round_id                 integer,
    p_applicant_name           text,
    p_applicant_mobile         text,
    p_applicant_email          text    DEFAULT NULL,
    p_applicant_birth_date     date    DEFAULT NULL,
    p_applicant_gender         text    DEFAULT NULL,
    p_applicant_address        text    DEFAULT NULL,
    p_participant_is_dependent boolean DEFAULT false,
    p_participant_name         text    DEFAULT NULL,
    p_participant_birth_date   date    DEFAULT NULL,
    p_participant_gender       text    DEFAULT NULL,
    p_is_member                boolean DEFAULT NULL,
    p_form_id                  text    DEFAULT 'web')
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_id integer; v_mob text; v_label text; v_status text;
BEGIN
    p_response_id    := nullif(btrim(p_response_id), '');
    p_applicant_name := nullif(regexp_replace(btrim(p_applicant_name), '\s+', ' ', 'g'), '');
    p_participant_is_dependent := coalesce(p_participant_is_dependent, false);
    IF p_response_id IS NULL OR length(p_response_id) > 100 THEN RETURN lkp.fn_fail('response_id_required', 'Please reload the page and try again.'); END IF;

    -- the same answer sent twice: give the same reply
    SELECT id, processing_status INTO v_id, v_status FROM stg.form_submissions WHERE form_id = p_form_id AND response_id = p_response_id;
    IF v_id IS NOT NULL THEN RETURN lkp.fn_ok('Thank you, we received your request.', jsonb_build_object('submission_id', v_id)); END IF;

    -- what the client can correct
    IF p_applicant_name IS NULL OR length(p_applicant_name) > 150 THEN RETURN lkp.fn_fail('name_required', 'Please write your full name.'); END IF;
    IF NOT prg.fn_name_ok(p_applicant_name) THEN RETURN lkp.fn_fail('name_three_parts', 'Please write your full name: at least 3 names.'); END IF;
    IF p_applicant_birth_date IS NULL THEN RETURN lkp.fn_fail('birth_date_required', 'Please write your birth date.'); END IF;
    IF prg.fn_gender(p_applicant_gender) IS NULL THEN RETURN lkp.fn_fail('gender_required', 'Please choose your gender.'); END IF;
    v_mob := prg.fn_normalize_mobile(p_applicant_mobile);
    IF v_mob IS NULL THEN RETURN lkp.fn_fail('mobile_invalid', 'Please write a correct mobile number.'); END IF;
    IF p_applicant_email IS NOT NULL AND btrim(p_applicant_email) <> '' AND btrim(p_applicant_email) !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN
        RETURN lkp.fn_fail('email_invalid', 'The e-mail address is not valid.');
    END IF;
    IF p_participant_is_dependent AND (nullif(btrim(p_participant_name), '') IS NULL OR p_participant_birth_date IS NULL) THEN
        RETURN lkp.fn_fail('child_details_required', 'Please write the child''s name and birth date.');
    END IF;
    IF p_participant_is_dependent AND (NOT prg.fn_name_ok(p_participant_name) OR prg.fn_gender(p_participant_gender) IS NULL) THEN
        RETURN lkp.fn_fail('child_details_required', 'Please write the child''s full name (3 names), birth date and gender.');
    END IF;
    IF p_participant_birth_date > lkp.fn_today() OR p_applicant_birth_date > lkp.fn_today() THEN
        RETURN lkp.fn_fail('birth_date_invalid', 'The birth date cannot be in the future.');
    END IF;
    IF length(coalesce(p_applicant_address, '')) > 300 OR length(coalesce(p_participant_name, '')) > 150 OR length(coalesce(p_applicant_email, '')) > 150 THEN
        RETURN lkp.fn_fail('too_long', 'Some answers are too long.');
    END IF;
    SELECT choice_label INTO v_label FROM stg.fn_open_choices() WHERE round_id = p_round_id;
    IF v_label IS NULL THEN RETURN lkp.fn_fail('round_closed', 'This course is not open for requests any more. Please choose another one.'); END IF;

    -- flood protection
    IF (SELECT count(*) FROM stg.form_submissions WHERE received_at > lkp.fn_now() - interval '1 hour')
       >= lkp.fn_setting_int('FormMaxPerHour', 300) THEN
        RETURN lkp.fn_fail('busy', 'We receive many requests right now. Please try again later.');
    END IF;
    IF (SELECT count(*) FROM stg.form_submissions
        WHERE received_at > lkp.fn_now() - interval '1 hour' AND prg.fn_normalize_mobile(applicant_mobile) = v_mob)
       >= lkp.fn_setting_int('FormMaxPerMobilePerHour', 3) THEN
        RETURN lkp.fn_fail('too_many', 'You already sent several requests. We will contact you soon.');
    END IF;

    -- save FIRST, then process (a processing failure never loses the answer)
    INSERT INTO stg.form_submissions (form_id, response_id, service_choice, round_id, submitted_at, is_member,
                                      applicant_name, applicant_mobile, applicant_email, applicant_birth_date, applicant_gender, applicant_address,
                                      participant_is_dependent, participant_name, participant_birth_date, participant_gender)
    VALUES (p_form_id, p_response_id, v_label, p_round_id, lkp.fn_now(), p_is_member,
            p_applicant_name, btrim(p_applicant_mobile), nullif(btrim(p_applicant_email), ''), p_applicant_birth_date,
            nullif(btrim(p_applicant_gender), ''), nullif(btrim(p_applicant_address), ''),
            p_participant_is_dependent, CASE WHEN p_participant_is_dependent THEN btrim(p_participant_name) END,
            CASE WHEN p_participant_is_dependent THEN p_participant_birth_date END,
            CASE WHEN p_participant_is_dependent THEN nullif(btrim(p_participant_gender), '') END)
    ON CONFLICT (form_id, response_id) DO NOTHING
    RETURNING id INTO v_id;
    IF v_id IS NULL THEN       -- sent twice at the same moment
        SELECT id INTO v_id FROM stg.form_submissions WHERE form_id = p_form_id AND response_id = p_response_id;
        RETURN lkp.fn_ok('Thank you, we received your request.', jsonb_build_object('submission_id', v_id));
    END IF;

    PERFORM stg.process_form_submission(v_id);
    RETURN lkp.fn_ok('Thank you, we received your request.', jsonb_build_object('submission_id', v_id));
END $$;

-- ---------- 1. counsellors: not redefined here ----------
-- The courses module used to create its own counsellor rows (cns.create_counsellor). In the merged system a
-- counsellor is a core.therapists row with a person_id, created and edited in the counselling module, so this
-- section is not ported. The centre's own rules for therapists (prices, availability, share) stay in force.

-- =====================================================================================================
-- SUPPORT SERVICE + COUNSELLING  |  migration 4: rules for ROUNDS, ENROLLMENTS, LECTURES, ATTENDANCE, ATTACHMENTS
-- Same pattern as migration 3: every rule returns {"ok", "code", "msg", ...}.
-- =====================================================================================================

-- Is this person an instructor?
CREATE OR REPLACE FUNCTION prg.fn_is_instructor(p_person_id integer) RETURNS boolean
LANGUAGE sql STABLE SET search_path = '' AS $$
    SELECT EXISTS (SELECT 1 FROM prg.person_roles pr JOIN lkp.person_roles r ON r.id = pr.role_id
                   WHERE pr.person_id = p_person_id AND r.role_name = 'Instructor')
$$;

-- =====================================================================================================
-- 1. ROUNDS (managers)
-- =====================================================================================================
-- Several rounds of the same course may be open at the same time. The form text must still point to ONE round,
-- so when the text is already used by another open round, the round number is added: "Trust" -> "Trust - Round 2".
CREATE OR REPLACE FUNCTION prg.create_round(
    p_content_id               integer,
    p_price                    numeric,
    p_round_number             integer DEFAULT NULL,     -- NULL = next free number for this content
    p_leader_person_id         integer DEFAULT NULL,
    p_start_date               date    DEFAULT NULL,
    p_end_date                 date    DEFAULT NULL,
    p_max_capacity             integer DEFAULT NULL,
    p_sessions_count           integer DEFAULT NULL,
    p_session_duration_minutes integer DEFAULT NULL,
    p_form_choice_label        text    DEFAULT NULL,
    p_round_status_id          integer DEFAULT 1,
    p_notes                    text    DEFAULT NULL,
    p_by                       integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_id integer;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Manager') THEN RETURN lkp.fn_fail('manager_only', 'Only a manager can add rounds.'); END IF;
    -- lock the course row: two managers adding a round at the same moment get different numbers
    PERFORM 1 FROM prg.content WHERE id = p_content_id AND is_active FOR UPDATE;
    IF NOT FOUND THEN RETURN lkp.fn_fail('content_not_found', 'Content not found or inactive.'); END IF;
    IF p_price IS NULL OR p_price < 0 THEN RETURN lkp.fn_fail('price_invalid', 'Price is required and cannot be negative.'); END IF;
    IF p_end_date < p_start_date THEN RETURN lkp.fn_fail('dates_invalid', 'End date must be on or after the start date.'); END IF;
    p_round_status_id := coalesce(p_round_status_id, 1);
    IF p_round_status_id NOT IN (1, 2, 3) THEN
        RETURN lkp.fn_fail('status_invalid', 'A new round must be Planned, Open for Registration or Running.');
    END IF;
    IF p_leader_person_id IS NOT NULL AND NOT prg.fn_is_instructor(p_leader_person_id) THEN
        RETURN lkp.fn_fail('leader_not_instructor', 'The leader must be a person with the Instructor role.');
    END IF;

    IF p_round_number IS NULL THEN
        SELECT coalesce(max(round_number), 0) + 1 INTO p_round_number FROM prg.rounds WHERE content_id = p_content_id;
    ELSIF EXISTS (SELECT 1 FROM prg.rounds WHERE content_id = p_content_id AND round_number = p_round_number) THEN
        RETURN lkp.fn_fail('round_number_taken', 'This round number already exists for the content.');
    END IF;

    p_form_choice_label := nullif(btrim(p_form_choice_label), '');
    IF p_form_choice_label IS NOT NULL
       AND EXISTS (SELECT 1 FROM prg.rounds WHERE form_choice_label = p_form_choice_label AND is_active AND round_status_id IN (1, 2, 3)) THEN
        p_form_choice_label := left(p_form_choice_label, 180) || ' - Round ' || p_round_number;
        IF EXISTS (SELECT 1 FROM prg.rounds WHERE form_choice_label = p_form_choice_label AND is_active AND round_status_id IN (1, 2, 3)) THEN
            RETURN lkp.fn_fail('form_text_taken', 'Another open round already uses the form text "' || p_form_choice_label || '". Please type a different text.');
        END IF;
    END IF;

    INSERT INTO prg.rounds (content_id, round_number, round_status_id, leader_person_id, price, start_date, end_date, max_capacity,
                            sessions_count, session_duration_minutes, form_choice_label, notes, created_by_id)
    VALUES (p_content_id, p_round_number, p_round_status_id, p_leader_person_id, p_price, p_start_date, p_end_date, p_max_capacity,
            p_sessions_count, p_session_duration_minutes, p_form_choice_label, nullif(btrim(p_notes), ''), p_by)
    RETURNING id INTO v_id;
    RETURN lkp.fn_ok('Round ' || p_round_number || ' created.' || coalesce(' Form text: "' || p_form_choice_label || '".', ''),
                     jsonb_build_object('round_id', v_id, 'round_number', p_round_number, 'form_choice_label', p_form_choice_label));
EXCEPTION WHEN unique_violation OR check_violation THEN
    RETURN lkp.fn_fail_from_error(SQLSTATE, SQLERRM);
END $$;

-- Changing the price only affects NEW enrollments; existing ones keep the price they signed with.
-- p_clear_form_choice = true removes the form text (the round is taken off the form).
CREATE OR REPLACE FUNCTION prg.update_round(
    p_round_id                 integer,
    p_price                    numeric DEFAULT NULL,
    p_round_status_id          integer DEFAULT NULL,
    p_leader_person_id         integer DEFAULT NULL,
    p_start_date               date    DEFAULT NULL,
    p_end_date                 date    DEFAULT NULL,
    p_max_capacity             integer DEFAULT NULL,
    p_sessions_count           integer DEFAULT NULL,
    p_session_duration_minutes integer DEFAULT NULL,
    p_form_choice_label        text    DEFAULT NULL,
    p_clear_form_choice        boolean DEFAULT false,
    p_is_active                boolean DEFAULT NULL,
    p_notes                    text    DEFAULT NULL,
    p_by                       integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_status integer; v_label text; v_active boolean;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Manager') THEN RETURN lkp.fn_fail('manager_only', 'Only a manager can change rounds or prices.'); END IF;
    PERFORM 1 FROM prg.rounds WHERE id = p_round_id FOR UPDATE;
    IF NOT FOUND THEN RETURN lkp.fn_fail('round_not_found', 'Round not found.'); END IF;
    IF p_price < 0 THEN RETURN lkp.fn_fail('price_invalid', 'Price cannot be negative.'); END IF;
    IF p_round_status_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM lkp.round_statuses WHERE id = p_round_status_id) THEN
        RETURN lkp.fn_fail('status_invalid', 'Invalid round status.');
    END IF;
    IF p_max_capacity IS NOT NULL
       AND p_max_capacity < (SELECT count(*) FROM prg.enrollments WHERE round_id = p_round_id AND is_active AND status_id IN (2, 3, 4)) THEN
        RETURN lkp.fn_fail('capacity_too_low', 'Capacity cannot be lower than the number of confirmed / attending / graduated people.');
    END IF;
    IF p_leader_person_id IS NOT NULL AND NOT prg.fn_is_instructor(p_leader_person_id) THEN
        RETURN lkp.fn_fail('leader_not_instructor', 'The leader must be a person with the Instructor role.');
    END IF;

    SELECT coalesce(p_round_status_id, round_status_id),
           CASE WHEN coalesce(p_clear_form_choice, false) THEN NULL ELSE coalesce(nullif(btrim(p_form_choice_label), ''), form_choice_label) END,
           coalesce(p_is_active, is_active)
    INTO v_status, v_label, v_active
    FROM prg.rounds WHERE id = p_round_id;
    IF v_label IS NOT NULL AND v_active AND v_status IN (1, 2, 3)
       AND EXISTS (SELECT 1 FROM prg.rounds WHERE form_choice_label = v_label AND id <> p_round_id AND is_active AND round_status_id IN (1, 2, 3)) THEN
        RETURN lkp.fn_fail('form_text_taken', 'Another open round already uses this form choice text.');
    END IF;

    UPDATE prg.rounds
       SET price                    = coalesce(p_price, price),
           round_status_id          = v_status,
           leader_person_id         = coalesce(p_leader_person_id, leader_person_id),
           start_date               = coalesce(p_start_date, start_date),
           end_date                 = coalesce(p_end_date, end_date),
           max_capacity             = coalesce(p_max_capacity, max_capacity),
           sessions_count           = coalesce(p_sessions_count, sessions_count),
           session_duration_minutes = coalesce(p_session_duration_minutes, session_duration_minutes),
           form_choice_label        = v_label,
           is_active                = v_active,
           notes                    = coalesce(p_notes, notes),
           modified_by_id           = p_by
     WHERE id = p_round_id;
    RETURN lkp.fn_ok('Round updated.' || CASE WHEN p_price IS NOT NULL THEN ' The new price applies to new enrollments only.' ELSE '' END);
EXCEPTION WHEN unique_violation OR check_violation THEN
    RETURN lkp.fn_fail_from_error(SQLSTATE, SQLERRM);
END $$;

-- "Add new course": the course / seminar and its first round in ONE step (all or nothing)
CREATE OR REPLACE FUNCTION prg.create_course_with_first_round(
    p_content_name             text,
    p_content_type_id          integer,
    p_segment_id               integer,
    p_price                    numeric,
    p_description              text    DEFAULT NULL,
    p_leader_person_id         integer DEFAULT NULL,
    p_start_date               date    DEFAULT NULL,
    p_end_date                 date    DEFAULT NULL,
    p_max_capacity             integer DEFAULT NULL,
    p_sessions_count           integer DEFAULT NULL,
    p_session_duration_minutes integer DEFAULT NULL,
    p_form_choice_label        text    DEFAULT NULL,
    p_round_status_id          integer DEFAULT 1,
    p_by                       integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE c jsonb; r jsonb;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Manager') THEN RETURN lkp.fn_fail('manager_only', 'Only a manager can add courses / seminars.'); END IF;
    BEGIN
        c := prg.create_content(p_content_name, p_content_type_id, p_segment_id, p_description, p_by);
        IF NOT (c ->> 'ok')::boolean THEN RETURN c; END IF;
        r := prg.create_round((c ->> 'content_id')::integer, p_price, NULL, p_leader_person_id, p_start_date, p_end_date, p_max_capacity,
                              p_sessions_count, p_session_duration_minutes, p_form_choice_label, p_round_status_id, NULL, p_by);
        IF NOT (r ->> 'ok')::boolean THEN
            RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = 'round_failed';   -- undo the course too
        END IF;
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM <> 'round_failed' THEN RAISE; END IF;
        RETURN jsonb_set(r, '{msg}', to_jsonb('Nothing was saved: ' || (r ->> 'msg')));
    END;
    RETURN lkp.fn_ok('Created ' || (c ->> 'content_code') || ' with round 1.',
                     jsonb_build_object('content_id', (c ->> 'content_id')::integer, 'content_code', c ->> 'content_code',
                                        'round_id', (r ->> 'round_id')::integer));
END $$;

-- =====================================================================================================
-- 2. ENROLLMENTS (Service part). The round's CURRENT price is copied into agreed_price.
--    No discount here: discounts only through fin.request_discount + manager approval.
-- =====================================================================================================
CREATE OR REPLACE FUNCTION prg.create_enrollment(
    p_person_id  integer,
    p_round_id   integer,
    p_applied_at timestamp DEFAULT NULL,      -- NULL = now (pass the form submission time)
    p_notes      text      DEFAULT NULL,
    p_by         integer   DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_price numeric; v_status integer; v_id integer;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Service') THEN RETURN lkp.fn_fail('no_service_access', 'You do not have access to the Support Service part.'); END IF;
    IF NOT EXISTS (SELECT 1 FROM prg.persons WHERE id = p_person_id AND is_active) THEN
        RETURN lkp.fn_fail('person_not_found', 'Person not found or inactive.');
    END IF;
    SELECT price, round_status_id INTO v_price, v_status FROM prg.rounds WHERE id = p_round_id AND is_active;
    IF v_price IS NULL THEN RETURN lkp.fn_fail('round_not_found', 'Round not found or inactive.'); END IF;
    IF v_status IN (4, 5) THEN RETURN lkp.fn_fail('round_closed', 'This round is completed or cancelled.'); END IF;

    SELECT id INTO v_id FROM prg.enrollments WHERE person_id = p_person_id AND round_id = p_round_id AND status_id <> 5 AND is_active;
    IF v_id IS NOT NULL THEN
        RETURN lkp.fn_fail('already_enrolled', 'This person is already enrolled in this round.') || jsonb_build_object('enrollment_id', v_id);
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

-- Allowed moves:  Applied -> Confirmed | Cancelled ;  Confirmed -> Attending | Cancelled ;  Attending -> Graduated | Cancelled
CREATE OR REPLACE FUNCTION prg.change_enrollment_status(
    p_enrollment_id integer,
    p_new_status_id integer,
    p_reason        text    DEFAULT NULL,      -- required when cancelling
    p_by            integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_old integer; v_round integer; v_cap integer; v_taken integer; v_now timestamp := lkp.fn_now();
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Service') THEN RETURN lkp.fn_fail('no_service_access', 'You do not have access to the Support Service part.'); END IF;
    SELECT status_id, round_id INTO v_old, v_round FROM prg.enrollments WHERE id = p_enrollment_id AND is_active;
    IF v_old IS NULL THEN RETURN lkp.fn_fail('enrollment_not_found', 'Enrollment not found.'); END IF;
    IF (v_old, p_new_status_id) NOT IN ((1, 2), (1, 5), (2, 3), (2, 5), (3, 4), (3, 5)) THEN
        RETURN lkp.fn_fail('status_move_invalid', 'This status change is not allowed from the current status.');
    END IF;
    p_reason := nullif(btrim(p_reason), '');
    IF p_new_status_id = 5 AND p_reason IS NULL THEN RETURN lkp.fn_fail('reason_required', 'A cancellation reason is required.'); END IF;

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

-- =====================================================================================================
-- 3. LECTURES AND ATTENDANCE (Service part)
-- =====================================================================================================
CREATE OR REPLACE FUNCTION prg.generate_sessions(
    p_round_id           integer,
    p_first_session_date date,
    p_interval_days      integer DEFAULT 7,
    p_start_time         time    DEFAULT NULL,
    p_by                 integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_cnt integer; v_dur integer; v_leader integer;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Service') THEN RETURN lkp.fn_fail('no_service_access', 'You do not have access to the Support Service part.'); END IF;
    SELECT sessions_count, session_duration_minutes, leader_person_id INTO v_cnt, v_dur, v_leader
    FROM prg.rounds WHERE id = p_round_id FOR UPDATE;
    IF NOT FOUND THEN RETURN lkp.fn_fail('round_not_found', 'Round not found.'); END IF;
    IF coalesce(v_cnt, 0) <= 0 THEN RETURN lkp.fn_fail('sessions_count_missing', 'Set the number of sessions on the round first.'); END IF;
    IF p_first_session_date IS NULL THEN RETURN lkp.fn_fail('first_date_required', 'The first lecture date is required.'); END IF;
    IF coalesce(p_interval_days, 0) < 1 THEN RETURN lkp.fn_fail('interval_invalid', 'Interval must be at least 1 day.'); END IF;
    IF EXISTS (SELECT 1 FROM prg.sessions WHERE round_id = p_round_id) THEN
        RETURN lkp.fn_fail('sessions_exist', 'This round already has lectures.');
    END IF;

    INSERT INTO prg.sessions (round_id, session_number, session_date, start_time, end_time, instructor_person_id, created_by_id)
    SELECT p_round_id, n, p_first_session_date + (n - 1) * p_interval_days, p_start_time,
           CASE WHEN p_start_time IS NOT NULL AND v_dur IS NOT NULL THEN (p_start_time + make_interval(mins => v_dur))::time(0) END,
           v_leader, p_by
    FROM generate_series(1, v_cnt) AS n;
    RETURN lkp.fn_ok(v_cnt || ' lectures created.', jsonb_build_object('sessions_created', v_cnt));
EXCEPTION WHEN check_violation THEN
    RETURN lkp.fn_fail('time_invalid', 'The lecture would end after midnight. Please choose an earlier start time.');
END $$;

CREATE OR REPLACE FUNCTION prg.record_attendance(
    p_session_id           integer,
    p_enrollment_id        integer,
    p_attendance_status_id integer,
    p_notes                text    DEFAULT NULL,
    p_by                   integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_round integer; v_eround integer; v_estatus integer;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Service') THEN RETURN lkp.fn_fail('no_service_access', 'You do not have access to the Support Service part.'); END IF;
    SELECT round_id INTO v_round FROM prg.sessions WHERE id = p_session_id;
    SELECT round_id, status_id INTO v_eround, v_estatus FROM prg.enrollments WHERE id = p_enrollment_id AND is_active;
    IF v_round IS NULL OR v_eround IS NULL THEN RETURN lkp.fn_fail('not_found', 'Lecture or enrollment not found.'); END IF;
    IF v_round <> v_eround THEN RETURN lkp.fn_fail('round_mismatch', 'The enrollment belongs to a different round than the lecture.'); END IF;
    IF v_estatus = 5 THEN RETURN lkp.fn_fail('enrollment_cancelled', 'Cancelled enrollments cannot be marked.'); END IF;
    IF NOT EXISTS (SELECT 1 FROM lkp.attendance_statuses WHERE id = p_attendance_status_id) THEN
        RETURN lkp.fn_fail('status_invalid', 'Invalid attendance status.');
    END IF;

    INSERT INTO prg.attendance (session_id, enrollment_id, round_id, attendance_status_id, notes, created_by_id)
    VALUES (p_session_id, p_enrollment_id, v_round, p_attendance_status_id, nullif(btrim(p_notes), ''), p_by)
    ON CONFLICT (session_id, enrollment_id) DO UPDATE
       SET attendance_status_id = excluded.attendance_status_id,
           notes                = excluded.notes,
           modified_by_id       = p_by;
    RETURN lkp.fn_ok('Attendance saved.');
END $$;

-- =====================================================================================================
-- 4. ATTACHMENTS. The file itself is uploaded to Supabase Storage by the website; here we keep its path.
--    Access follows the record's area.
-- =====================================================================================================
CREATE OR REPLACE FUNCTION prg.add_attachment(
    p_entity_type        text,          -- Person | Enrollment | Round | LedgerEntry | CounsellingSession
    p_entity_id          integer,
    p_attachment_type_id integer,
    p_file_name          text,
    p_storage_path       text,
    p_description        text    DEFAULT NULL,
    p_by                 integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_need text; v_id integer;
BEGIN
    IF p_entity_type NOT IN ('Person', 'Enrollment', 'Round', 'LedgerEntry', 'CounsellingSession') THEN
        RETURN lkp.fn_fail('entity_unknown', 'Unknown entity type.');
    END IF;
    v_need := CASE p_entity_type
                  WHEN 'Enrollment'         THEN 'Service'
                  WHEN 'Round'              THEN 'Service'
                  WHEN 'CounsellingSession' THEN 'Counselling'
                  WHEN 'LedgerEntry'        THEN CASE (SELECT department_id FROM fin.ledger_entries WHERE id = p_entity_id)
                                                     WHEN 1 THEN 'Service' WHEN 2 THEN 'Counselling' ELSE 'Manager' END
                  ELSE 'Any' END;
    IF NOT sst.fn_has_access(p_by, v_need) THEN RETURN lkp.fn_fail('not_allowed', 'You are not allowed to attach files to this record.'); END IF;
    IF nullif(btrim(p_storage_path), '') IS NULL OR nullif(btrim(p_file_name), '') IS NULL THEN
        RETURN lkp.fn_fail('file_required', 'File name and file are required.');
    END IF;
    IF NOT EXISTS (SELECT 1 FROM lkp.attachment_types WHERE id = p_attachment_type_id) THEN
        RETURN lkp.fn_fail('type_invalid', 'Invalid attachment type.');
    END IF;

    INSERT INTO prg.attachments (attachment_type_id, file_name, storage_path, description,
                                 person_id, enrollment_id, round_id, ledger_entry_id, counselling_booking_id, created_by_id)
    VALUES (p_attachment_type_id, btrim(p_file_name), btrim(p_storage_path), nullif(btrim(p_description), ''),
            CASE WHEN p_entity_type = 'Person'             THEN p_entity_id END,
            CASE WHEN p_entity_type = 'Enrollment'         THEN p_entity_id END,
            CASE WHEN p_entity_type = 'Round'              THEN p_entity_id END,
            CASE WHEN p_entity_type = 'LedgerEntry'        THEN p_entity_id END,
            CASE WHEN p_entity_type = 'CounsellingSession' THEN p_entity_id END,
            p_by)
    RETURNING id INTO v_id;
    RETURN lkp.fn_ok('Attachment linked.', jsonb_build_object('attachment_id', v_id));
EXCEPTION WHEN foreign_key_violation THEN
    RETURN lkp.fn_fail('record_not_found', 'The record you are attaching to does not exist.');
END $$;

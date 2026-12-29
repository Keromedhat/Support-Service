-- =====================================================================================================
-- SUPPORT SERVICE + COUNSELLING  |  migration 7: PUBLIC REQUEST FORM + CHANGE HISTORY + ACTIVITY LOG
--
-- THE PUBLIC REQUEST FORM (replaces Microsoft Forms + Power Automate)
--   Client opens the shared link -> fills the page -> presses Send
--   -> the website's server part (Edge Function) checks the Cloudflare Turnstile "not a robot" token
--   -> calls stg.receive_form_submission (only the server may call it; the public cannot read anything)
--   -> the answer is SAVED FIRST, then: find / create the person -> enrollment "Applied".
--   If processing fails, the row stays 'Failed' with the reason; staff fix and retry it, or dismiss spam.
-- =====================================================================================================

INSERT INTO lkp.app_settings (setting_key, setting_value, description) VALUES
    ('FormMaxPerMobilePerHour', '3',   'Public request form: most requests one mobile number may send in one hour'),
    ('FormMaxPerHour',          '300', 'Public request form: most requests the whole form accepts in one hour (protection against floods)')
ON CONFLICT (setting_key) DO NOTHING;

-- Staff can mark junk requests as Dismissed (kept, never deleted)
ALTER TABLE stg.form_submissions DROP CONSTRAINT form_submissions_processing_status_check;
ALTER TABLE stg.form_submissions ADD CONSTRAINT ck_form_submissions_status
    CHECK (processing_status IN ('Pending', 'Processed', 'Failed', 'Dismissed'));
ALTER TABLE stg.form_submissions ADD COLUMN handled_by_id integer REFERENCES sst.support_team(id);
ALTER TABLE stg.form_submissions ADD COLUMN handled_note  text;

-- =====================================================================================================
-- 1. WHAT THE PUBLIC PAGE MAY SHOW: the open rounds (nothing else)
--    A round is listed when it is active, Planned / Open / Running, has a form text, and is not full.
-- =====================================================================================================
CREATE OR REPLACE FUNCTION stg.fn_open_choices()
RETURNS TABLE (round_id integer, choice_label text, content_name text, content_type text, start_date date, price numeric)
LANGUAGE sql STABLE SET search_path = '' AS $$
    SELECT s.round_id, s.form_choice_label, s.content_name, s.content_type, s.start_date, s.price
    FROM prg.vw_round_summary s
    WHERE s.is_active AND s.content_is_active AND s.round_status_id IN (1, 2, 3)
      AND s.form_choice_label IS NOT NULL
      AND (s.seats_left IS NULL OR s.seats_left > 0)
    ORDER BY s.start_date NULLS LAST, s.form_choice_label
$$;

-- =====================================================================================================
-- 2. PROCESSING ONE SAVED ANSWER (all or nothing; on failure the row is marked Failed with the reason)
-- =====================================================================================================
CREATE OR REPLACE FUNCTION stg.process_form_submission(p_submission_id integer) RETURNS jsonb
LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE
    f record; v_sys integer := (SELECT id FROM sst.support_team WHERE user_code = 'SYSTEM');
    v_round integer; v_applicant integer; v_participant integer; r jsonb; v_enr integer; v_msg text; v_already boolean := false;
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

        -- 1) the person who filled the form (adult, found by mobile)
        r := prg.create_person(f.applicant_name, f.applicant_mobile, false, NULL, f.applicant_email, NULL,
                               f.applicant_birth_date, f.applicant_gender, f.applicant_address, v_sys);
        IF NOT (r ->> 'ok')::boolean THEN RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = r ->> 'msg'; END IF;
        v_applicant := (r ->> 'person_id')::integer;
        v_participant := v_applicant;

        -- 2) the participant, when it is a child / baby
        IF f.participant_is_dependent THEN
            r := prg.create_person(f.participant_name, NULL, true, v_applicant, NULL, NULL, f.participant_birth_date, f.participant_gender, NULL, v_sys);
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

        UPDATE stg.form_submissions
           SET round_id = v_round, applicant_person_id = v_applicant, participant_person_id = v_participant, enrollment_id = v_enr,
               processing_status = 'Processed', processed_at = lkp.fn_now(), error_message = NULL, attempt_count = attempt_count + 1
         WHERE id = p_submission_id;
    EXCEPTION WHEN OTHERS THEN
        v_msg := left(SQLERRM, 500);
        UPDATE stg.form_submissions SET processing_status = 'Failed', error_message = v_msg, attempt_count = attempt_count + 1
         WHERE id = p_submission_id;
        RETURN lkp.fn_fail('processing_failed', v_msg);
    END;

    RETURN lkp.fn_ok(CASE WHEN v_already THEN 'Already enrolled - the existing enrollment was linked.' ELSE 'Application recorded.' END,
                     jsonb_build_object('enrollment_id', v_enr));
END $$;

-- =====================================================================================================
-- 3. RECEIVING AN ANSWER from the public page (called ONLY by the server part, after the robot check)
--    Safe to call twice for the same answer (double click / bad network): same p_response_id = same row.
--    The reply never shows anyone's data - only "received" or what the client must correct.
-- =====================================================================================================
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
    p_applicant_name := nullif(btrim(p_applicant_name), '');
    p_participant_is_dependent := coalesce(p_participant_is_dependent, false);
    IF p_response_id IS NULL OR length(p_response_id) > 100 THEN RETURN lkp.fn_fail('response_id_required', 'Please reload the page and try again.'); END IF;

    -- the same answer sent twice: give the same reply
    SELECT id, processing_status INTO v_id, v_status FROM stg.form_submissions WHERE form_id = p_form_id AND response_id = p_response_id;
    IF v_id IS NOT NULL THEN RETURN lkp.fn_ok('Thank you, we received your request.', jsonb_build_object('submission_id', v_id)); END IF;

    -- what the client can correct
    IF p_applicant_name IS NULL OR length(p_applicant_name) > 150 THEN RETURN lkp.fn_fail('name_required', 'Please write your full name.'); END IF;
    v_mob := prg.fn_normalize_mobile(p_applicant_mobile);
    IF v_mob IS NULL THEN RETURN lkp.fn_fail('mobile_invalid', 'Please write a correct mobile number.'); END IF;
    IF p_applicant_email IS NOT NULL AND btrim(p_applicant_email) <> '' AND btrim(p_applicant_email) !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN
        RETURN lkp.fn_fail('email_invalid', 'The e-mail address is not valid.');
    END IF;
    IF p_participant_is_dependent AND (nullif(btrim(p_participant_name), '') IS NULL OR p_participant_birth_date IS NULL) THEN
        RETURN lkp.fn_fail('child_details_required', 'Please write the child''s name and birth date.');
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

-- =====================================================================================================
-- 4. STAFF: fix and retry a failed request, or dismiss junk (Service part)
-- =====================================================================================================
CREATE OR REPLACE FUNCTION stg.retry_submission(p_submission_id integer, p_round_id integer DEFAULT NULL, p_by integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_status text; r jsonb;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Service') THEN RETURN lkp.fn_fail('no_service_access', 'You do not have access to the Support Service part.'); END IF;
    SELECT processing_status INTO v_status FROM stg.form_submissions WHERE id = p_submission_id FOR UPDATE;
    IF v_status IS NULL THEN RETURN lkp.fn_fail('submission_not_found', 'Submission not found.'); END IF;
    IF v_status = 'Processed' THEN RETURN lkp.fn_fail('already_processed', 'This request is already processed.'); END IF;
    IF p_round_id IS NOT NULL THEN
        IF NOT EXISTS (SELECT 1 FROM prg.rounds WHERE id = p_round_id AND is_active AND round_status_id IN (1, 2, 3)) THEN
            RETURN lkp.fn_fail('round_closed', 'The chosen round is not open.');
        END IF;
        UPDATE stg.form_submissions
           SET round_id = p_round_id, service_choice = coalesce((SELECT form_choice_label FROM prg.rounds WHERE id = p_round_id), service_choice)
         WHERE id = p_submission_id;
    END IF;
    UPDATE stg.form_submissions SET processing_status = 'Pending', handled_by_id = p_by WHERE id = p_submission_id;
    r := stg.process_form_submission(p_submission_id);
    RETURN r;
END $$;

CREATE OR REPLACE FUNCTION stg.dismiss_submission(p_submission_id integer, p_note text, p_by integer) RETURNS jsonb
LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_status text;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Service') THEN RETURN lkp.fn_fail('no_service_access', 'You do not have access to the Support Service part.'); END IF;
    p_note := nullif(btrim(p_note), '');
    IF p_note IS NULL THEN RETURN lkp.fn_fail('reason_required', 'Please write why the request is dismissed.'); END IF;
    SELECT processing_status INTO v_status FROM stg.form_submissions WHERE id = p_submission_id FOR UPDATE;
    IF v_status IS NULL THEN RETURN lkp.fn_fail('submission_not_found', 'Submission not found.'); END IF;
    IF v_status = 'Processed' THEN RETURN lkp.fn_fail('already_processed', 'A processed request cannot be dismissed. Cancel the enrollment instead.'); END IF;
    UPDATE stg.form_submissions SET processing_status = 'Dismissed', handled_by_id = p_by, handled_note = p_note WHERE id = p_submission_id;
    RETURN lkp.fn_ok('Request dismissed.');
END $$;

-- Retry everything Pending / Failed (a manager button, or a scheduled job)
CREATE OR REPLACE FUNCTION stg.process_pending_submissions(p_max_attempts integer DEFAULT 5, p_by integer DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_id integer; r jsonb; v_ok integer := 0; v_fail integer := 0;
BEGIN
    IF p_by IS NOT NULL AND NOT sst.fn_has_access(p_by, 'Manager') THEN RETURN lkp.fn_fail('manager_only', 'Only a manager can run this.'); END IF;
    FOR v_id IN SELECT id FROM stg.form_submissions
                WHERE processing_status IN ('Pending', 'Failed') AND attempt_count < coalesce(p_max_attempts, 5) ORDER BY id LOOP
        r := stg.process_form_submission(v_id);
        IF (r ->> 'ok')::boolean THEN v_ok := v_ok + 1; ELSE v_fail := v_fail + 1; END IF;
    END LOOP;
    RETURN lkp.fn_ok(v_ok || ' processed, ' || v_fail || ' still failing.', jsonb_build_object('processed', v_ok, 'failed', v_fail));
END $$;

-- The form monitor view gets the new columns
CREATE OR REPLACE VIEW stg.vw_form_submission_monitor AS
SELECT  f.id AS submission_id, f.form_id, f.response_id, f.service_choice, f.received_at, f.processing_status, f.attempt_count, f.error_message,
        f.applicant_name, f.participant_name, f.participant_is_dependent, f.is_member,
        f.round_id, c.content_name, r.round_number, f.enrollment_id,
        f.applicant_mobile, f.handled_note, h.full_name AS handled_by
FROM stg.form_submissions f
LEFT JOIN prg.rounds  r ON r.id = f.round_id
LEFT JOIN prg.content c ON c.id = r.content_id
LEFT JOIN sst.support_team h ON h.id = f.handled_by_id;

-- =====================================================================================================
-- 5. AUTOMATIC CHANGE HISTORY
--    Every insert / update / delete on the key tables copies the old and new row (as JSON) into logs.change_history.
--    Never copied: the counselling common_details text, last_login_at.
--    Updates that change nothing else (only modified_at, or a sign-in) are not logged.
-- =====================================================================================================

-- The record key is "id" (fin.opening_balances has none: there it is payment_method_id)
CREATE OR REPLACE FUNCTION logs.trg_change_history() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
    v_skip text[] := ARRAY['common_details', 'last_login_at'];
    v_old jsonb; v_new jsonb; v_by integer; v_key integer;
BEGIN
    IF TG_OP <> 'INSERT' THEN v_old := to_jsonb(OLD) - v_skip; END IF;
    IF TG_OP <> 'DELETE' THEN v_new := to_jsonb(NEW) - v_skip; END IF;
    IF TG_OP = 'UPDATE' AND (v_old - ARRAY['modified_at', 'modified_by_id']) = (v_new - ARRAY['modified_at', 'modified_by_id']) THEN RETURN NULL; END IF;

    v_by := CASE TG_OP WHEN 'INSERT' THEN (v_new ->> 'created_by_id')::integer
                       WHEN 'UPDATE' THEN (v_new ->> 'modified_by_id')::integer END;
    v_by := coalesce(v_by, sst.fn_current_staff_id());
    v_key := coalesce((v_new ->> 'id')::integer, (v_old ->> 'id')::integer,
                      (v_new ->> 'payment_method_id')::integer, (v_old ->> 'payment_method_id')::integer);

    INSERT INTO logs.change_history (table_name, record_id, operation, changed_by_id, old_values, new_values)
    VALUES (TG_TABLE_SCHEMA || '.' || TG_TABLE_NAME, v_key, left(TG_OP, 1), v_by, v_old, v_new);
    RETURN NULL;
END $$;

DO $$
DECLARE t text;
BEGIN
    FOREACH t IN ARRAY ARRAY['prg.persons', 'prg.content', 'prg.rounds', 'prg.enrollments',
                             'fin.categories', 'fin.ledger_entries', 'fin.discount_requests', 'fin.opening_balances', 'sst.support_team']
    -- the counselling tables are not listed here: they are views on the centre's tables, and the centre
    -- already keeps its own append-only audit.log for every change to them.
    LOOP
        EXECUTE format('CREATE TRIGGER trg_90_history AFTER INSERT OR UPDATE OR DELETE ON %s FOR EACH ROW EXECUTE FUNCTION logs.trg_change_history()', t);
    END LOOP;
END $$;

-- The history itself can never be changed or deleted
CREATE OR REPLACE FUNCTION logs.trg_read_only() RETURNS trigger
LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
    RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'The change history cannot be changed or deleted.';
END $$;
CREATE TRIGGER trg_10_read_only BEFORE UPDATE OR DELETE ON logs.change_history FOR EACH ROW EXECUTE FUNCTION logs.trg_read_only();

-- =====================================================================================================
-- 6. ACTIVITY LOG (the website writes what users do: screens opened, buttons, errors)
-- =====================================================================================================
CREATE OR REPLACE FUNCTION logs.log_activity(
    p_action_name  text,
    p_app_name     text    DEFAULT NULL,
    p_screen_name  text    DEFAULT NULL,
    p_control_name text    DEFAULT NULL,
    p_entity_name  text    DEFAULT NULL,
    p_entity_id    bigint  DEFAULT NULL,
    p_details      text    DEFAULT NULL,
    p_is_success   boolean DEFAULT true,
    p_error        text    DEFAULT NULL,
    p_by           integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
BEGIN
    IF nullif(btrim(p_action_name), '') IS NULL THEN RETURN lkp.fn_fail('action_required', 'Action name is required.'); END IF;
    INSERT INTO logs.activity_log (staff_id, app_name, screen_name, control_name, action_name, entity_name, entity_id, details, is_success, error_message)
    VALUES ((SELECT id FROM sst.support_team WHERE id = p_by), left(p_app_name, 50), left(p_screen_name, 100), left(p_control_name, 100),
            left(p_action_name, 100), left(p_entity_name, 100), p_entity_id, left(p_details, 4000), coalesce(p_is_success, true), left(p_error, 1000));
    RETURN lkp.fn_ok('Logged.');
END $$;

-- Housekeeping: remove old activity rows (the change history is never purged)
CREATE OR REPLACE FUNCTION logs.purge_activity_log(p_keep_days integer DEFAULT 365, p_by integer DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_n integer;
BEGIN
    IF p_by IS NOT NULL AND NOT sst.fn_has_access(p_by, 'Manager') THEN RETURN lkp.fn_fail('manager_only', 'Only a manager can do this.'); END IF;
    IF coalesce(p_keep_days, 0) < 30 THEN RETURN lkp.fn_fail('keep_days_invalid', 'Keep at least 30 days.'); END IF;
    DELETE FROM logs.activity_log WHERE logged_at < lkp.fn_now() - make_interval(days => p_keep_days);
    GET DIAGNOSTICS v_n = ROW_COUNT;
    RETURN lkp.fn_ok(v_n || ' old activity rows removed.', jsonb_build_object('removed', v_n));
END $$;

-- A readable history view for managers
CREATE OR REPLACE VIEW logs.vw_change_history AS
SELECT h.id, h.changed_at, h.table_name, h.record_id,
       CASE h.operation WHEN 'I' THEN 'Added' WHEN 'U' THEN 'Changed' ELSE 'Deleted' END AS action,
       s.full_name AS changed_by,
       (SELECT jsonb_object_agg(k, jsonb_build_object('from', h.old_values -> k, 'to', h.new_values -> k))
        FROM jsonb_object_keys(coalesce(h.new_values, h.old_values)) AS k
        WHERE h.operation = 'U' AND k NOT IN ('modified_at', 'modified_by_id')
          AND (h.old_values -> k) IS DISTINCT FROM (h.new_values -> k)) AS changed_fields,
       h.old_values, h.new_values
FROM logs.change_history h
LEFT JOIN sst.support_team s ON s.id = h.changed_by_id;

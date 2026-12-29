-- TEST 05: public request form (validation, save-first, child, duplicates, limits, retry, dismiss), change history, activity log.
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

CREATE FUNCTION pg_temp.check(p_cond boolean, p_label text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    IF p_cond IS NOT TRUE THEN RAISE EXCEPTION 'TEST FAILED [%]', p_label; END IF;
END $$;

DO $$
DECLARE
    r jsonb; mgr integer; rec integer; c integer; r1 integer; r2 integer; r3 integer;
    sub integer; sub2 integer; sub3 integer; adult integer; e integer;
BEGIN
    mgr := (sst.create_staff('Mona', 'mona', 1, 'mona@t.local', p_auth_user_id => gen_random_uuid()) ->> 'staff_id')::integer;
    rec := (sst.create_staff('Rana', 'rana', 2, p_can_use_service_app => true, p_auth_user_id => gen_random_uuid(), p_by => mgr) ->> 'staff_id')::integer;
    c  := (prg.create_content('Trust', 1, 2, p_by => mgr) ->> 'content_id')::integer;
    r1 := (prg.create_round(c, 1000, p_form_choice_label => 'Trust', p_max_capacity => 1, p_round_status_id => 2, p_by => mgr) ->> 'round_id')::integer;
    r2 := (prg.create_round(c, 1000, p_form_choice_label => 'Trust', p_round_status_id => 2, p_by => mgr) ->> 'round_id')::integer;     -- "Trust - Round 2"
    r3 := (prg.create_round(c, 1000, p_round_status_id => 2, p_by => mgr) ->> 'round_id')::integer;                                      -- no form text: not public

    -- what the public page may list
    PERFORM pg_temp.check((SELECT count(*) FROM stg.fn_open_choices()) = 2, 'two open choices');
    PERFORM pg_temp.check(NOT EXISTS (SELECT 1 FROM stg.fn_open_choices() WHERE round_id = r3), 'round without form text hidden');

    -- what the client must correct (nothing is saved)
    PERFORM pg_temp.expect(stg.receive_form_submission('a1', r1, '  ', '01055550000'), false, 'name_required', 'no name');
    PERFORM pg_temp.expect(stg.receive_form_submission('a1', r1, 'Hala Adel Mahmoud', '123', p_applicant_birth_date => '1992-02-02', p_applicant_gender => 'F'), false, 'mobile_invalid', 'bad mobile');
    PERFORM pg_temp.expect(stg.receive_form_submission('a1', r1, 'Hala Adel Mahmoud', '01055550000', 'not-an-email', p_applicant_birth_date => '1992-02-02', p_applicant_gender => 'F'), false, 'email_invalid', 'bad email');
    PERFORM pg_temp.expect(stg.receive_form_submission('a1', r3, 'Hala Adel Mahmoud', '01055550000', p_applicant_birth_date => '1992-02-02', p_applicant_gender => 'F'), false, 'round_closed', 'not public round');
    PERFORM pg_temp.expect(stg.receive_form_submission('a1', r1, 'Hala Adel Mahmoud', '01055550000', p_applicant_birth_date => '1992-02-02', p_applicant_gender => 'F', p_participant_is_dependent => true),
                           false, 'child_details_required', 'child no details');
    PERFORM pg_temp.expect(stg.receive_form_submission('a1', r1, 'Hala Adel', '01055550000', p_applicant_birth_date => '1992-02-02', p_applicant_gender => 'F'), false, 'name_three_parts', '2 names');
    PERFORM pg_temp.expect(stg.receive_form_submission('a1', r1, 'Hala Adel Mahmoud', '01055550000', p_applicant_gender => 'F'), false, 'birth_date_required', 'no birth date');
    PERFORM pg_temp.expect(stg.receive_form_submission('a1', r1, 'Hala Adel Mahmoud', '01055550000', p_applicant_birth_date => '1992-02-02'), false, 'gender_required', 'no gender');
    PERFORM pg_temp.expect(stg.receive_form_submission('a1', r1, 'Hala Adel Mahmoud', '01055550000', p_applicant_birth_date => '1992-02-02', p_applicant_gender => 'F', p_participant_is_dependent => true, p_participant_name => 'Omar', p_participant_birth_date => '2019-05-01', p_participant_gender => 'M'), false, 'child_details_required', 'child 1 name');
    PERFORM pg_temp.check(NOT EXISTS (SELECT 1 FROM stg.form_submissions), 'nothing saved on refusal');

    -- a good request: saved, person created, enrollment Applied
    r := pg_temp.expect(stg.receive_form_submission('a1', r1, 'Hala Adel Mahmoud', U&'\0660\0661\0660 5555 0000', 'hala@x.com', p_applicant_birth_date => '1992-02-02', p_applicant_gender => 'F'), true, NULL, 'request');
    sub := (r ->> 'submission_id')::integer;
    PERFORM pg_temp.check((SELECT processing_status FROM stg.form_submissions WHERE id = sub) = 'Processed', 'processed');
    adult := (SELECT applicant_person_id FROM stg.form_submissions WHERE id = sub);
    PERFORM pg_temp.check((SELECT mobile_e164 FROM prg.persons WHERE id = adult) = '201055550000', 'arabic digits mobile');
    e := (SELECT enrollment_id FROM stg.form_submissions WHERE id = sub);
    PERFORM pg_temp.check((SELECT status_id FROM prg.enrollments WHERE id = e) = 1, 'applied');
    PERFORM pg_temp.check((SELECT created_by_id FROM prg.persons WHERE id = adult) = (SELECT id FROM sst.support_team WHERE user_code = 'SYSTEM'), 'made by system');

    -- the same answer sent twice (double click) = one row
    r := pg_temp.expect(stg.receive_form_submission('a1', r1, 'Hala Adel Mahmoud', '01055550000', p_applicant_birth_date => '1992-02-02', p_applicant_gender => 'F'), true, NULL, 'double click');
    PERFORM pg_temp.check((r ->> 'submission_id')::integer = sub AND (SELECT count(*) FROM stg.form_submissions) = 1, 'one row');

    -- same person, same round, new answer: linked to the existing enrollment, no duplicate
    r := pg_temp.expect(stg.receive_form_submission('a2', r1, 'Hala Adel Mahmoud', '+201055550000', p_applicant_birth_date => '1992-02-02', p_applicant_gender => 'F'), true, NULL, 'same person again');
    PERFORM pg_temp.check((SELECT enrollment_id FROM stg.form_submissions WHERE id = (r ->> 'submission_id')::integer) = e, 'linked to existing');
    PERFORM pg_temp.check((SELECT count(*) FROM prg.enrollments WHERE person_id = adult) = 1, 'no duplicate enrollment');

    -- a child under the same parent (the parent is found by mobile, not created twice)
    r := pg_temp.expect(stg.receive_form_submission('a3', r2, 'Hala Adel Mahmoud', '01055550000', p_applicant_birth_date => '1992-02-02', p_applicant_gender => 'F', p_participant_is_dependent => true, p_participant_gender => 'M',
                                                     p_participant_name => 'Omar Hala Adel', p_participant_birth_date => '2019-05-01'), true, NULL, 'child');
    sub2 := (r ->> 'submission_id')::integer;
    PERFORM pg_temp.check((SELECT guardian_person_id FROM prg.persons WHERE id = (SELECT participant_person_id FROM stg.form_submissions WHERE id = sub2)) = adult, 'child under parent');
    PERFORM pg_temp.check((SELECT count(*) FROM prg.persons WHERE mobile_e164 = '201055550000') = 1, 'parent once');

    -- the same mobile may send only 3 requests in one hour
    PERFORM pg_temp.expect(stg.receive_form_submission('a4', r2, 'Hala Adel Mahmoud', '01055550000', p_applicant_birth_date => '1992-02-02', p_applicant_gender => 'F'), false, 'too_many', 'mobile limit');

    -- the round fills up: it leaves the public list; a request that was already open fails and waits for staff
    PERFORM prg.change_enrollment_status(e, 2, p_by => rec);
    PERFORM pg_temp.check(NOT EXISTS (SELECT 1 FROM stg.fn_open_choices() WHERE round_id = r1), 'full round hidden');
    PERFORM pg_temp.expect(stg.receive_form_submission('b1', r1, 'Sami Ali Omar', '01066660000', p_applicant_birth_date => '1992-02-02', p_applicant_gender => 'F'), false, 'round_closed', 'full round refused');
    INSERT INTO stg.form_submissions (form_id, response_id, service_choice, round_id, applicant_name, applicant_mobile, applicant_birth_date, applicant_gender)
    VALUES ('web', 'b2', 'Trust', r1, 'Sami Ali Omar', '01066660000', '1991-03-03', 'M') RETURNING id INTO sub3;
    PERFORM pg_temp.expect(stg.process_form_submission(sub3), false, 'processing_failed', 'process into full round');
    PERFORM pg_temp.check((SELECT processing_status FROM stg.form_submissions WHERE id = sub3) = 'Failed', 'failed kept');
    PERFORM pg_temp.check((SELECT error_message FROM stg.form_submissions WHERE id = sub3) LIKE 'The round is full%', 'reason kept');
    PERFORM pg_temp.check(NOT EXISTS (SELECT 1 FROM prg.persons WHERE mobile_e164 = '201066660000'), 'failed leaves no person');

    -- staff move it to the other round and retry
    PERFORM pg_temp.expect(stg.retry_submission(sub3, r2, p_by => (SELECT id FROM sst.support_team WHERE user_code = 'SYSTEM') ), true, NULL, 'system retries (has Service)');
    PERFORM pg_temp.check((SELECT processing_status FROM stg.form_submissions WHERE id = sub3) = 'Processed', 'retried');
    PERFORM pg_temp.expect(stg.retry_submission(sub3, p_by => rec), false, 'already_processed', 'retry processed');

    -- junk is dismissed, kept, never processed
    INSERT INTO stg.form_submissions (form_id, response_id, service_choice, applicant_name, applicant_mobile, processing_status)
    VALUES ('web', 'junk', 'xxx', 'asdf', '000', 'Failed') RETURNING id INTO sub3;
    PERFORM pg_temp.expect(stg.dismiss_submission(sub3, '', rec), false, 'reason_required', 'dismiss no reason');
    PERFORM pg_temp.expect(stg.dismiss_submission(sub3, 'Spam', rec), true, NULL, 'dismiss');
    r := pg_temp.expect(stg.process_pending_submissions(5, mgr), true, NULL, 'process pending');
    PERFORM pg_temp.check((SELECT processing_status FROM stg.form_submissions WHERE id = sub3) = 'Dismissed', 'dismissed stays');
    PERFORM pg_temp.check((SELECT handled_by FROM stg.vw_form_submission_monitor WHERE submission_id = sub3) = 'Rana', 'monitor shows who');

    -- CHANGE HISTORY
    PERFORM prg.update_person(adult, p_full_name => 'Hala Adel Hassan', p_by => rec);
    PERFORM pg_temp.check(EXISTS (SELECT 1 FROM logs.vw_change_history
                                  WHERE table_name = 'prg.persons' AND record_id = adult AND action = 'Changed' AND changed_by = 'Rana'
                                    AND changed_fields ? 'full_name' AND NOT changed_fields ? 'modified_at'), 'person change logged');
    PERFORM pg_temp.check(EXISTS (SELECT 1 FROM logs.change_history WHERE table_name = 'prg.enrollments' AND record_id = e AND operation = 'I'), 'insert logged');
    -- a sign-in (only last_login_at changes) is not logged
    PERFORM pg_temp.check((SELECT count(*) FROM logs.change_history WHERE table_name = 'sst.support_team' AND record_id = rec) = 1, 'staff once');
    PERFORM auth.test_sign_in((SELECT auth_user_id FROM sst.support_team WHERE id = rec));
    PERFORM sst.sign_in_check('Service', rec);
    PERFORM pg_temp.check((SELECT count(*) FROM logs.change_history WHERE table_name = 'sst.support_team' AND record_id = rec) = 1, 'sign-in not logged');
    -- the history cannot be changed
    BEGIN
        DELETE FROM logs.change_history;
        RAISE EXCEPTION 'TEST FAILED [history deleted]';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        UPDATE logs.change_history SET table_name = 'x';
        RAISE EXCEPTION 'TEST FAILED [history changed]';
    EXCEPTION WHEN check_violation THEN NULL;
    END;

    -- ACTIVITY LOG
    PERFORM pg_temp.expect(logs.log_activity('OpenScreen', 'Service', 'Persons', p_by => rec), true, NULL, 'log');
    PERFORM pg_temp.expect(logs.log_activity(' '), false, 'action_required', 'log no action');
    PERFORM pg_temp.expect(logs.purge_activity_log(365, rec), false, 'manager_only', 'rec purge');
    PERFORM pg_temp.expect(logs.purge_activity_log(10, mgr), false, 'keep_days_invalid', 'purge too short');
    PERFORM pg_temp.expect(logs.purge_activity_log(365, mgr), true, NULL, 'purge');

    RAISE NOTICE 'TEST 05 passed';
END $$;

ROLLBACK;

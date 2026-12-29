-- TEST 04: counsellors, terms, booking, double booking, status, reschedule, payments, shares, payouts, profiles, discounts.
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
    r jsonb; mgr integer; recc integer; recs integer; dr integer; client integer; partner integer;
    rev integer; exp integer; g integer; s1 integer; s2 integer; s3 integer; pay1 integer; pay2 integer; po integer; req integer;
    yday timestamp := (lkp.fn_today() - 1) + time '10:00';
    tmrw timestamp := (lkp.fn_today() + 1) + time '10:00';
BEGIN
    mgr  := (sst.create_staff('Mona', 'mona', 1, 'mona@t.local', p_auth_user_id => gen_random_uuid()) ->> 'staff_id')::integer;
    recc := (sst.create_staff('Nour', 'nour', 2, p_can_use_counselling_app => true, p_auth_user_id => gen_random_uuid(), p_by => mgr) ->> 'staff_id')::integer;
    recs := (sst.create_staff('Rana', 'rana', 2, p_can_use_service_app => true, p_auth_user_id => gen_random_uuid(), p_by => mgr) ->> 'staff_id')::integer;

    -- finance rows that fill themselves with counsellors
    SELECT id INTO rev FROM fin.categories WHERE level_no = 0 AND cash_flow_type_id = 1 AND department_id = 2;
    SELECT id INTO exp FROM fin.categories WHERE level_no = 0 AND cash_flow_type_id = 2 AND department_id = 2;
    g := (fin.create_category(rev, 'Counselling income', p_by => mgr) ->> 'category_id')::integer;
    PERFORM pg_temp.expect(fin.create_category(g, 'Sessions', p_auto_fill_counsellors => true, p_by => mgr), true, NULL, 'rev auto');
    g := (fin.create_category(exp, 'Counselling costs', p_by => mgr) ->> 'category_id')::integer;
    PERFORM pg_temp.expect(fin.create_category(g, 'Counsellor fees', p_auto_fill_counsellors => true, p_by => mgr), true, NULL, 'exp auto');

    -- counsellor
    PERFORM pg_temp.expect(cns.create_counsellor('Dr Sara Adel Fahmy', '01011110000', p_birth_date => '1990-01-01', p_gender => 'F', p_by => recc), false, 'manager_only', 'rec adds counsellor');
    PERFORM pg_temp.expect(cns.create_counsellor('Dr Sara Adel Fahmy', '01011110000', p_birth_date => '1990-01-01', p_gender => 'F', p_price => 500, p_by => mgr), false, 'terms_invalid', 'price without pct');
    r := pg_temp.expect(cns.create_counsellor('Dr Sara Adel Fahmy', '01011110000', p_birth_date => '1990-01-01', p_gender => 'F', p_start_date => lkp.fn_today() - 30, p_price => 500, p_counsellor_pct => 60, p_by => mgr), true, NULL, 'counsellor');
    dr := (r ->> 'counsellor_person_id')::integer;
    PERFORM pg_temp.expect(cns.create_counsellor('Sara again', '+20 10 1111 0000', p_by => mgr), false, 'already_counsellor', 'counsellor twice');
    PERFORM pg_temp.check((SELECT count(*) FROM fin.categories WHERE linked_person_id = dr) = 2, 'counsellor finance rows');
    PERFORM pg_temp.check((SELECT current_price FROM cns.vw_counsellors WHERE counsellor_person_id = dr) = 500, 'current price');
    PERFORM pg_temp.expect(cns.set_counsellor_terms(dr, lkp.fn_today() + 10, 700, 70, 20, p_by => mgr), false, 'pct_invalid', 'pct total');

    client  := (prg.create_person('Client A Test', '01022220000', p_birth_date => '1990-01-01', p_gender => 'F', p_by => recc) ->> 'person_id')::integer;
    partner := (prg.create_person('Partner B Test', '01033330000', p_birth_date => '1990-01-01', p_gender => 'F', p_by => recc) ->> 'person_id')::integer;

    -- booking
    PERFORM pg_temp.expect(cns.book_session(client, dr, yday, 2, 3, 2, p_by => recs), false, 'no_counselling_access', 'service user books');
    PERFORM pg_temp.expect(cns.book_session(client, dr, yday, 2, 3, 2, ARRAY[dr], p_by => recc), false, 'counsellor_is_client', 'counsellor as client');
    r := pg_temp.expect(cns.book_session(client, dr, yday, 2, 3, 2, ARRAY[partner], p_referral_source_id => 2, p_by => recc), true, NULL, 'couples session');
    s1 := (r ->> 'session_id')::integer;
    PERFORM pg_temp.check((SELECT duration_minutes FROM cns.sessions WHERE id = s1) = 50, 'default duration');
    PERFORM pg_temp.check((SELECT count(*) FROM cns.profiles WHERE person_id IN (client, partner)) = 2, 'two profiles created');
    PERFORM pg_temp.check((SELECT referral_source_id FROM cns.profiles WHERE person_id = client) = 2, 'referral on client');
    PERFORM pg_temp.expect(cns.book_session(partner, dr, yday + interval '30 minutes', 1, 3, 1, p_by => recc), false, 'slot_taken', 'double booking');
    PERFORM pg_temp.expect(cns.book_session(partner, dr, yday + interval '50 minutes', 1, 3, 1, p_by => recc), true, NULL, 'right after is fine');
    s2 := (pg_temp.expect(cns.book_session(client, dr, tmrw, 1, 3, 1, p_by => recc), true, NULL, 'tomorrow') ->> 'session_id')::integer;

    -- status
    PERFORM pg_temp.expect(cns.set_session_status(s2, 2, p_by => recc), false, 'session_in_future', 'future attended');
    PERFORM pg_temp.expect(cns.set_session_status(s2, 3, p_by => recc), false, 'reason_required', 'cancel no reason');
    PERFORM pg_temp.expect(cns.set_session_status(s1, 4, 'x', p_by => recc), true, NULL, 'cancel by counsellor');
    PERFORM pg_temp.expect(cns.set_session_status(s1, 1, p_by => recc), true, NULL, 'back to booked');
    PERFORM pg_temp.check((SELECT status_reason FROM cns.sessions WHERE id = s1) IS NULL, 'reason cleared');
    PERFORM pg_temp.check((SELECT emergency_flag FROM cns.vw_counselling_profile WHERE person_id = client) = 'No sessions yet', 'no flag yet');
    PERFORM pg_temp.expect(cns.set_emergency_flag(client, 2, p_by => recc), false, 'flag_too_early', 'flag too early');
    PERFORM pg_temp.expect(cns.set_session_status(s1, 2, p_by => recc), true, NULL, 'attended');
    PERFORM pg_temp.check((SELECT emergency_flag_id FROM cns.profiles WHERE person_id = partner) = 1, 'first attended sets flag');

    -- payments (price 500)
    PERFORM pg_temp.expect(cns.record_session_payment(s2, 100, 1, 'S-1', p_entry_date => lkp.fn_today(), p_by => recc), false, 'session_not_attended', 'pay before attended');
    PERFORM pg_temp.expect(cns.record_session_payment(s1, 100, 1, '', p_entry_date => lkp.fn_today(), p_by => recc), false, 'receipt_required', 'pay no receipt');
    PERFORM pg_temp.expect(cns.record_session_payment(s1, 100, 1, 'S-1', p_entry_date => lkp.fn_today(), p_by => recs), false, 'no_counselling_access', 'service user pays');
    PERFORM pg_temp.expect(cns.record_session_payment(s1, 600, 1, 'S-1', p_entry_date => lkp.fn_today(), p_by => recc), false, 'exceeds_due', 'overpay');
    pay1 := (pg_temp.expect(cns.record_session_payment(s1, 300, 1, 'S-1', p_entry_date => lkp.fn_today(), p_by => recc), true, NULL, 'pay 300') ->> 'ledger_entry_id')::integer;
    PERFORM pg_temp.check((SELECT payment_status FROM cns.vw_session_balances WHERE session_id = s1) = 'Partially paid', 'partially');
    pay2 := (pg_temp.expect(cns.record_session_payment(s1, 200, 2, 'S-2', p_entry_date => lkp.fn_today(), p_by => recc), true, NULL, 'pay 200') ->> 'ledger_entry_id')::integer;
    PERFORM pg_temp.check((SELECT payment_status FROM cns.vw_session_balances WHERE session_id = s1) = 'Paid', 'paid');
    PERFORM pg_temp.check((SELECT counsellor_share_earned FROM cns.vw_session_balances WHERE session_id = s1) = 300, 'share 60%');
    PERFORM pg_temp.check((SELECT organization_share_earned FROM cns.vw_session_balances WHERE session_id = s1) = 200, 'org share');
    PERFORM pg_temp.check((SELECT counterparty_name FROM fin.ledger_entries WHERE id = pay1) = 'Client A Test', 'payer = primary client');
    PERFORM pg_temp.expect(cns.set_session_status(s1, 1, p_by => recc), false, 'has_payments', 'paid session back to booked');
    BEGIN
        UPDATE cns.sessions SET session_status_id = 5 WHERE id = s1;
        RAISE EXCEPTION 'TEST FAILED [paid session status changed directly]';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        UPDATE cns.sessions SET price = 1 WHERE id = s1;
        RAISE EXCEPTION 'TEST FAILED [price changed directly]';
    EXCEPTION WHEN check_violation THEN NULL;
    END;

    -- payouts (owed 300)
    PERFORM pg_temp.expect(cns.record_counsellor_payout(dr, 100, 1, 'P-1', p_payout_date => lkp.fn_today(), p_by => recc), false, 'manager_only', 'rec payout');
    PERFORM pg_temp.expect(cns.record_counsellor_payout(dr, 400, 1, 'P-1', p_payout_date => lkp.fn_today(), p_by => mgr), false, 'more_than_due', 'payout too high');
    PERFORM pg_temp.expect(cns.record_counsellor_payout(dr, 100, 1, '', p_payout_date => lkp.fn_today(), p_by => mgr), false, 'receipt_required', 'payout no receipt');
    r := pg_temp.expect(cns.record_counsellor_payout(dr, 250, 1, 'P-1', p_payout_date => lkp.fn_today(), p_by => mgr), true, NULL, 'payout 250');
    po := (r ->> 'payout_id')::integer;
    PERFORM pg_temp.check((SELECT counsellor_share_due FROM cns.vw_session_balances WHERE session_id = s1) = 50, 'share due 50');
    PERFORM pg_temp.check((SELECT counsellor_payout_status FROM cns.vw_session_balances WHERE session_id = s1) = 'Partially paid', 'payout partially');
    PERFORM pg_temp.check((SELECT sessions_settled FROM cns.vw_counsellor_payouts WHERE payout_id = po) = 1, 'sessions settled');
    -- the client's money cannot be voided while the counsellor was paid from it
    PERFORM pg_temp.expect(fin.void_ledger_entry(pay1, 'wrong', recc), false, 'counsellor_paid', 'void paid-out money');
    PERFORM pg_temp.expect(fin.void_ledger_entry((r ->> 'ledger_entry_id')::integer, 'x', mgr), false, 'is_payout', 'void payout row directly');
    PERFORM pg_temp.expect(cns.void_counsellor_payout(po, 'Wrong amount', mgr), true, NULL, 'void payout');
    PERFORM pg_temp.check((SELECT is_voided FROM fin.ledger_entries WHERE id = (r ->> 'ledger_entry_id')::integer), 'payout row voided');
    PERFORM pg_temp.expect(fin.void_ledger_entry(pay1, 'wrong', recc), true, NULL, 'void after payout voided');
    PERFORM pg_temp.check((SELECT counsellor_share_due FROM cns.vw_session_balances WHERE session_id = s1) = 120, 'share after void');

    -- reschedule keeps the participants and links both sessions
    PERFORM pg_temp.expect(cns.set_session_status(s2, 6, p_by => recc), false, 'new_start_required', 'reschedule no date');
    PERFORM pg_temp.expect(cns.set_session_status(s2, 6, p_new_start_at => yday + interval '20 minutes', p_by => recc), false, NULL, 'reschedule into taken slot');
    r := pg_temp.expect(cns.set_session_status(s2, 6, p_new_start_at => tmrw + interval '1 day', p_by => recc), true, NULL, 'reschedule');
    s3 := (r ->> 'new_session_id')::integer;
    PERFORM pg_temp.check((SELECT rescheduled_from_session_id FROM cns.vw_session_balances WHERE session_id = s3) = s2, 'linked');
    PERFORM pg_temp.check((SELECT session_status_id FROM cns.sessions WHERE id = s2) = 6, 'old is rescheduled');

    -- discount on the new session
    req := (pg_temp.expect(fin.request_discount(NULL, s3, 400, 'Student', recc), true, NULL, 'session discount') ->> 'request_id')::integer;
    PERFORM pg_temp.expect(fin.request_discount(NULL, s3, 400, 'Student', recs), false, 'no_counselling_access', 'service user discount');
    PERFORM pg_temp.expect(fin.decide_discount_request(req, 'Approved', p_by => mgr), true, NULL, 'approve session discount');
    PERFORM pg_temp.check((SELECT net_price FROM cns.sessions WHERE id = s3) = 400, 'session discount applied');

    -- terms change: existing bookings keep their price
    PERFORM pg_temp.expect(cns.set_counsellor_terms(dr, lkp.fn_today(), 800, 50, p_by => mgr), true, NULL, 'new terms');
    PERFORM pg_temp.check((SELECT price FROM cns.sessions WHERE id = s3) = 500, 'booking keeps price');
    r := pg_temp.expect(cns.book_session(partner, dr, tmrw + interval '5 days', 1, 3, 1, p_by => recc), true, NULL, 'book after new terms');
    PERFORM pg_temp.check((SELECT price FROM cns.sessions WHERE id = (r ->> 'session_id')::integer) = 800, 'new booking new price');
    PERFORM pg_temp.expect(cns.update_counsellor(dr, p_end_date => lkp.fn_today(), p_by => mgr), false, 'bookings_after_end', 'end date with bookings');

    -- profile
    PERFORM pg_temp.expect(cns.set_emergency_flag(client, 2, 'Talked about risk', recc), true, NULL, 'urgent');
    PERFORM pg_temp.expect(cns.update_profile_details(client, 'Private text', p_by => recc), true, NULL, 'details');
    PERFORM pg_temp.check((SELECT common_details FROM cns.vw_profile_details WHERE person_id = client) = 'Private text', 'details saved');
    PERFORM pg_temp.check(NOT EXISTS (SELECT 1 FROM logs.change_history WHERE new_values::text LIKE '%Private text%'), 'details never copied to history');
    PERFORM pg_temp.expect(cns.set_profile_status(client, 'Closed', 'Done', recc), false, 'has_bookings', 'close with bookings');
    PERFORM cns.set_session_status(s3, 3, 'Travel', p_by => recc);
    PERFORM pg_temp.check((SELECT status FROM fin.discount_requests WHERE id = req) = 'Approved', 'approved discount stays');
    PERFORM pg_temp.expect(cns.set_profile_status(client, 'Closed', '', recc), false, 'reason_required', 'close no reason');
    PERFORM pg_temp.expect(cns.set_profile_status(client, 'Closed', 'Goals reached', recc), true, NULL, 'close');
    PERFORM pg_temp.expect(cns.book_session(client, dr, tmrw + interval '10 days', 1, 3, 1, p_by => recc), false, 'profile_closed', 'book closed profile');
    PERFORM pg_temp.expect(cns.set_profile_status(client, 'Active', p_by => recc), true, NULL, 'reopen');
    PERFORM pg_temp.check((SELECT count(*) FROM cns.vw_profile_events WHERE person_id = client) >= 5, 'profile history');

    -- reports run
    PERFORM pg_temp.check((SELECT attended FROM cns.vw_counselling_kpis WHERE session_year = extract(year FROM yday)::integer
                                                                         AND session_month = extract(month FROM yday)::integer) >= 1, 'kpis');
    PERFORM pg_temp.check((SELECT sessions_total FROM cns.vw_counselling_profile WHERE person_id = partner) >= 2, 'profile totals');
    PERFORM pg_temp.check((SELECT count(*) FROM prg.vw_person_history_combined WHERE person_id = client AND area = 'Counselling') = 3, 'combined history');

    RAISE NOTICE 'TEST 04 passed';
END $$;

ROLLBACK;

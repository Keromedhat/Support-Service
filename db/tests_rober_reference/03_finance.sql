-- TEST 03: finance tree + auto-fill, cash book payments / refunds / receipts / voiding, safety net, discounts, balances.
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
    r jsonb; mgr integer; rec integer; p1 integer; c1 integer; c2 integer; r1 integer; e1 integer;
    rev integer; exp integer; inc integer; courses integer; shared integer; rent integer; office integer;
    cat_c1 integer; pay1 integer; pay2 integer; req integer; v_err text;
BEGIN
    mgr := (sst.create_staff('Mona', 'mona', 1, 'mona@t.local', p_auth_user_id => gen_random_uuid()) ->> 'staff_id')::integer;
    rec := (sst.create_staff('Rana', 'rana', 2, p_can_use_service_app => true, p_auth_user_id => gen_random_uuid(), p_by => mgr) ->> 'staff_id')::integer;
    p1  := (prg.create_person('Client One Test', '01000000002', p_birth_date => '1990-01-01', p_gender => 'F', p_by => rec) ->> 'person_id')::integer;
    c1  := (prg.create_content('Trust', 1, 2, p_by => mgr) ->> 'content_id')::integer;     -- created BEFORE the tree exists
    r1  := (prg.create_round(c1, 1000, p_round_status_id => 2, p_by => mgr) ->> 'round_id')::integer;
    e1  := (prg.create_enrollment(p1, r1, p_by => rec) ->> 'enrollment_id')::integer;
    SELECT id INTO rev FROM fin.categories WHERE level_no = 0 AND cash_flow_type_id = 1 AND department_id = 1;
    SELECT id INTO exp FROM fin.categories WHERE level_no = 0 AND cash_flow_type_id = 2 AND department_id = 1;

    -- tree
    PERFORM pg_temp.expect(fin.create_category(rev, 'Service income', p_by => rec), false, 'manager_only', 'rec tree');
    inc := (pg_temp.expect(fin.create_category(rev, 'Service income', p_by => mgr), true, NULL, 'level 1') ->> 'category_id')::integer;
    PERFORM pg_temp.expect(fin.create_category(rev, 'Service income', p_by => mgr), false, 'name_exists', 'dup name');
    PERFORM pg_temp.expect(fin.create_category(rev, 'X', p_auto_fill_content_type_id => 1, p_by => mgr), false, 'auto_fill_level', 'auto-fill on level 1');
    courses := (pg_temp.expect(fin.create_category(inc, 'Courses', p_auto_fill_content_type_id => 1, p_by => mgr), true, NULL, 'auto-fill row') ->> 'category_id')::integer;
    -- the existing course was back-filled, a new course appears by itself
    SELECT id INTO cat_c1 FROM fin.categories WHERE parent_id = courses AND content_id = c1;
    PERFORM pg_temp.check(cat_c1 IS NOT NULL, 'existing course back-filled');
    c2 := (prg.create_content('Anger', 1, 2, p_by => mgr) ->> 'content_id')::integer;
    PERFORM pg_temp.check(EXISTS (SELECT 1 FROM fin.categories WHERE parent_id = courses AND content_id = c2 AND category_name = 'Anger'), 'new course appears');
    PERFORM pg_temp.check(NOT EXISTS (SELECT 1 FROM fin.categories WHERE content_id = (prg.create_content('Talk', 2, 2, p_by => mgr) ->> 'content_id')::integer),
                          'seminar not under courses');
    -- renaming the course renames the row; the row itself cannot be renamed
    PERFORM prg.update_content(c2, p_content_name => 'Anger Control', p_by => mgr);
    PERFORM pg_temp.check((SELECT category_name FROM fin.categories WHERE parent_id = courses AND content_id = c2) = 'Anger Control', 'rename follows');
    PERFORM pg_temp.expect(fin.update_category(cat_c1, p_category_name => 'Other', p_by => mgr), false, 'name_from_source', 'rename auto row');
    PERFORM pg_temp.expect(fin.update_category(rev, p_is_active => false, p_by => mgr), false, 'root_fixed', 'root fixed');
    shared := (fin.create_category(exp, 'Shared costs', p_by => mgr) ->> 'category_id')::integer;
    rent   := (fin.create_category(shared, 'Rent', p_by => mgr) ->> 'category_id')::integer;
    office := (pg_temp.expect(fin.create_category(rent, 'Office rent', p_by => mgr), true, NULL, 'level 3') ->> 'category_id')::integer;
    PERFORM pg_temp.expect(fin.create_category(office, 'Too deep', p_by => mgr), false, 'last_level', 'level 4');
    PERFORM pg_temp.check((SELECT full_path FROM fin.vw_category_paths WHERE category_id = office) = 'Expense > Shared costs > Rent > Office rent', 'full path');

    -- payments for an enrollment (price 1000)
    PERFORM pg_temp.expect(fin.create_ledger_entry(cat_c1, 400, 1, '  ', p_enrollment_id => e1, p_entry_date => lkp.fn_today(), p_by => rec), false, 'receipt_required', 'receipt blank');
    PERFORM pg_temp.expect(fin.create_ledger_entry(cat_c1, 400, 1, NULL, p_enrollment_id => e1, p_entry_date => lkp.fn_today(), p_by => rec), false, 'receipt_required', 'receipt null');
    PERFORM pg_temp.expect(fin.create_ledger_entry(cat_c1, 0, 1, 'R-1', p_enrollment_id => e1, p_entry_date => lkp.fn_today(), p_by => rec), false, 'amount_invalid', 'zero amount');
    PERFORM pg_temp.expect(fin.create_ledger_entry(cat_c1, 100, 1, 'R-1', p_enrollment_id => e1, p_by => rec), false, 'date_required', 'no date');
    PERFORM pg_temp.expect(fin.create_ledger_entry(cat_c1, 1200, 1, 'R-1', p_enrollment_id => e1, p_entry_date => lkp.fn_today(), p_allow_overpayment => true, p_by => mgr), false, 'exceeds_due', 'overpay never allowed');
    r := pg_temp.expect(fin.create_ledger_entry(cat_c1, 1200, 1, 'R-1', p_enrollment_id => e1, p_entry_date => lkp.fn_today(), p_by => rec), false, 'exceeds_due', 'overpay');
    PERFORM pg_temp.check((r ->> 'remaining')::numeric = 1000, 'remaining given');
    pay1 := (pg_temp.expect(fin.create_ledger_entry(cat_c1, 400, 1, 'R-1', p_enrollment_id => e1, p_entry_date => lkp.fn_today(), p_by => rec), true, NULL, 'pay 400') ->> 'ledger_entry_id')::integer;
    PERFORM pg_temp.check((SELECT counterparty_name FROM fin.ledger_entries WHERE id = pay1) = 'Client One Test', 'client name filled');
    PERFORM pg_temp.check((SELECT department_id FROM fin.ledger_entries WHERE id = pay1) = 1, 'service department');
    PERFORM pg_temp.check((SELECT payment_status FROM fin.vw_enrollment_balances WHERE enrollment_id = e1) = 'Partially Paid', 'partially paid');
    PERFORM pg_temp.expect(fin.create_ledger_entry(cat_c1, 100, 1, 'R-1', p_enrollment_id => e1, p_entry_date => lkp.fn_today(), p_by => rec), false, 'receipt_taken', 'receipt reused');
    PERFORM pg_temp.expect(fin.create_ledger_entry((SELECT id FROM fin.categories WHERE content_id = c2), 100, 1, 'R-2', p_enrollment_id => e1, p_entry_date => lkp.fn_today(), p_by => rec),
                           false, 'course_row_mismatch', 'wrong course row');
    PERFORM pg_temp.expect(fin.create_ledger_entry(cat_c1, 100, 1, 'R-2', p_entry_date => lkp.fn_today(), p_by => rec), false, 'round_required', 'course row without round');

    -- refunds (Expense side needs a course row too)
    PERFORM pg_temp.expect(fin.create_ledger_entry(office, 50, 1, 'O-1', p_entry_date => lkp.fn_today(), p_by => rec), false, 'department_required', 'no department');
    PERFORM pg_temp.expect(fin.create_ledger_entry(office, 50, 1, 'O-1', p_department_id => 3, p_entry_date => lkp.fn_today(), p_by => rec), false, 'shared_manager_only', 'rec shared');
    PERFORM pg_temp.expect(fin.create_ledger_entry(office, 5000, 1, 'O-1', p_department_id => 3, p_entry_date => lkp.fn_today(), p_by => mgr), true, NULL, 'mgr rent');

    -- the receipt number is unique per direction: the same number may be used once for Cash In and once for Cash Out
    PERFORM pg_temp.expect(fin.create_ledger_entry(office, 10, 1, 'R-1', p_department_id => 3, p_entry_date => lkp.fn_today(), p_by => mgr), true, NULL, 'same number other direction');

    -- voiding
    PERFORM pg_temp.expect(fin.void_ledger_entry(pay1, '', rec), false, 'reason_required', 'void no reason');
    PERFORM pg_temp.expect(fin.void_ledger_entry(pay1, 'Typed wrong amount', rec), true, NULL, 'void');
    PERFORM pg_temp.expect(fin.void_ledger_entry(pay1, 'again', rec), false, 'already_voided', 'void twice');
    PERFORM pg_temp.check((SELECT payment_status FROM fin.vw_enrollment_balances WHERE enrollment_id = e1) = 'Not Paid', 'void removes payment');
    pay2 := (pg_temp.expect(fin.create_ledger_entry(cat_c1, 1000, 2, 'R-1', p_enrollment_id => e1, p_entry_date => lkp.fn_today(), p_by => rec), true, NULL, 'receipt reusable after void') ->> 'ledger_entry_id')::integer;
    PERFORM pg_temp.check((SELECT payment_status FROM fin.vw_enrollment_balances WHERE enrollment_id = e1) = 'Fully Paid', 'fully paid');
    PERFORM pg_temp.expect(fin.void_ledger_entry((SELECT id FROM fin.ledger_entries WHERE receipt_number = 'O-1'), 'x', rec), false, 'not_allowed', 'rec voids shared');

    -- safety net: direct table changes are refused too
    BEGIN
        UPDATE fin.ledger_entries SET is_voided = false WHERE id = pay1;
        RAISE EXCEPTION 'TEST FAILED [un-void allowed]';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        UPDATE fin.ledger_entries SET amount = 1 WHERE id = pay2;
        RAISE EXCEPTION 'TEST FAILED [edit allowed]';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        DELETE FROM fin.ledger_entries WHERE id = pay2;
        RAISE EXCEPTION 'TEST FAILED [delete allowed]';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        INSERT INTO fin.ledger_entries (entry_date, department_id, cash_flow_type_id, category_id, amount, payment_method_id, receipt_number, responsible_staff_id)
        VALUES (lkp.fn_today(), 1, 1, cat_c1, 10, 1, 'R-99', rec);
        RAISE EXCEPTION 'TEST FAILED [course row without round]';
    EXCEPTION WHEN check_violation THEN NULL;
    END;

    -- an inactive course row can no longer be chosen
    PERFORM prg.update_content(c2, p_is_active => false, p_by => mgr);
    PERFORM pg_temp.check(NOT (SELECT is_active FROM fin.categories WHERE content_id = c2), 'inactive follows');

    -- refunds: never above what was paid
    PERFORM pg_temp.expect(fin.create_ledger_entry((SELECT id FROM fin.categories WHERE id = cat_c1), 10, 1, 'R-50', p_enrollment_id => e1, p_entry_date => lkp.fn_today(), p_by => rec),
                           false, 'exceeds_due', 'pay above price');
    r := fin.create_category(exp, 'Refunds', p_by => mgr);
    r := fin.create_category((r ->> 'category_id')::integer, 'Course refunds', p_auto_fill_content_type_id => 1, p_by => mgr);
    PERFORM pg_temp.expect(fin.create_ledger_entry((SELECT id FROM fin.categories WHERE parent_id = (r ->> 'category_id')::integer AND content_id = c1),
                           1500, 1, 'F-1', p_enrollment_id => e1, p_entry_date => lkp.fn_today(), p_by => rec), false, 'refund_too_high', 'refund too high');
    PERFORM pg_temp.expect(fin.create_ledger_entry((SELECT id FROM fin.categories WHERE parent_id = (r ->> 'category_id')::integer AND content_id = c1),
                           300, 1, 'F-1', p_enrollment_id => e1, p_entry_date => lkp.fn_today(), p_by => rec), true, NULL, 'refund 300');
    PERFORM pg_temp.check((SELECT net_paid FROM fin.vw_enrollment_balances WHERE enrollment_id = e1) = 700, 'net paid after refund');

    -- discounts (price 1000, client paid 700 net)
    PERFORM pg_temp.expect(fin.request_discount(e1, NULL, 900, '', rec), false, 'reason_required', 'discount no reason');
    PERFORM pg_temp.expect(fin.request_discount(e1, NULL, 600, 'Family', rec), false, 'below_paid', 'below paid');
    req := (pg_temp.expect(fin.request_discount(e1, NULL, 800, 'Family', rec), true, NULL, 'request') ->> 'request_id')::integer;
    PERFORM pg_temp.expect(fin.request_discount(e1, NULL, 850, 'Again', rec), false, 'request_pending', 'second request');
    PERFORM pg_temp.expect(fin.decide_discount_request(req, 'Approve', p_by => rec), false, 'manager_only', 'rec decides');
    PERFORM pg_temp.expect(fin.decide_discount_request(req, 'Approve', 'OK', mgr), true, NULL, 'approve');
    PERFORM pg_temp.check((SELECT net_price FROM prg.enrollments WHERE id = e1) = 800, 'discount applied');
    PERFORM pg_temp.check((SELECT decided_by_email FROM fin.discount_requests WHERE id = req) = 'mona@t.local', 'decided by');
    PERFORM pg_temp.expect(fin.decide_discount_request(req, 'Reject', p_by => mgr), false, 'already_decided', 'decide twice');
    PERFORM pg_temp.check((SELECT balance_due FROM fin.vw_enrollment_balances WHERE enrollment_id = e1) = 100, 'balance after discount');

    -- balances: bank (method 2) got 1000 in; cash (method 1) 5000+10 out of shared, 300 refund out
    PERFORM pg_temp.expect(fin.set_opening_balance(1, 10000, '2026-12-01', mgr), true, NULL, 'opening');
    PERFORM pg_temp.check((SELECT closing_balance FROM fin.vw_balances WHERE payment_method_id = 1) = 10000 - 5000 - 10 - 300, 'cash balance');
    PERFORM pg_temp.check((SELECT closing_balance FROM fin.vw_balances WHERE payment_method_id = 2) = 1000, 'bank balance');
    PERFORM pg_temp.check((SELECT count(*) FROM fin.vw_cash_book_service) = 2, 'service cash book rows');

    RAISE NOTICE 'TEST 03 passed';
END $$;

ROLLBACK;

-- TEST 09: managers edit a receipt; every edit is logged; the money rules still hold; nobody else can edit.
BEGIN;

DO $$
DECLARE
    mgr integer; rec integer; c integer; rd integer; p integer; e integer; r jsonb; l1 integer; cat integer; led integer; led2 integer;
    rev integer := (SELECT id FROM fin.categories WHERE level_no = 0 AND cash_flow_type_id = 1 AND department_id = 1);
BEGIN
    mgr := (sst.create_staff('Mona', 'mona', 1, 'mona@t.local', p_auth_user_id => gen_random_uuid()) ->> 'staff_id')::integer;
    rec := (sst.create_staff('Rana', 'rana', 2, p_can_use_service_app => true, p_auth_user_id => gen_random_uuid(), p_by => mgr) ->> 'staff_id')::integer;
    r := fin.create_category(rev, 'Service income', 1, NULL, false, NULL, p_by => mgr);  l1 := (r ->> 'category_id')::integer;
    r := fin.create_category(l1, 'Courses', 1, 1, false, NULL, p_by => mgr);
    c  := (prg.create_content('Trust', 1, 2, p_by => mgr) ->> 'content_id')::integer;
    rd := (prg.create_round(c, 1000, p_round_status_id => 2, p_by => mgr) ->> 'round_id')::integer;
    p  := (prg.create_person('Client One Test', '01000000002', p_birth_date => '1990-01-01', p_gender => 'F', p_by => mgr) ->> 'person_id')::integer;
    e  := (prg.create_enrollment(p, rd, p_by => rec) ->> 'enrollment_id')::integer;
    cat := (SELECT category_id FROM fin.vw_category_paths WHERE content_id = c AND cash_flow_type_id = 1);

    r := fin.create_ledger_entry(cat, 600, 1, 'R-1', lkp.fn_today(), p_enrollment_id => e, p_by => rec);
    IF NOT (r ->> 'ok')::boolean THEN RAISE EXCEPTION 'TEST FAILED [payment 1] %', r; END IF;
    led := (r ->> 'ledger_entry_id')::integer;
    r := fin.create_ledger_entry(cat, 300, 1, 'R-2', lkp.fn_today(), p_enrollment_id => e, p_by => rec);
    led2 := (r ->> 'ledger_entry_id')::integer;
    IF led IS NULL OR led2 IS NULL THEN RAISE EXCEPTION 'TEST FAILED [entry ids] %', r; END IF;

    -- only managers
    r := fin.update_ledger_entry(led, 'typo', p_amount => 500, p_by => rec);
    IF r ->> 'code' <> 'manager_only' THEN RAISE EXCEPTION 'TEST FAILED [receptionist edits] %', r; END IF;
    r := fin.update_ledger_entry(led, '  ', p_amount => 500, p_by => mgr);
    IF r ->> 'code' <> 'reason_required' THEN RAISE EXCEPTION 'TEST FAILED [reason] %', r; END IF;
    r := fin.update_ledger_entry(led, 'same', p_amount => 600, p_by => mgr);
    IF r ->> 'code' <> 'nothing_changed' THEN RAISE EXCEPTION 'TEST FAILED [nothing changed] %', r; END IF;

    -- above the price (600 -> 800, +300 = 1100 > 1000): refused and NOT saved
    r := fin.update_ledger_entry(led, 'wrong amount', p_amount => 800, p_by => mgr);
    IF r ->> 'code' <> 'exceeds_due' THEN RAISE EXCEPTION 'TEST FAILED [exceeds due] %', r; END IF;
    IF (SELECT amount FROM fin.ledger_entries WHERE id = led) <> 600 THEN RAISE EXCEPTION 'TEST FAILED [refused edit undone]'; END IF;
    IF EXISTS (SELECT 1 FROM fin.ledger_edits) THEN RAISE EXCEPTION 'TEST FAILED [refused edit logged]'; END IF;

    -- receipt number already used
    r := fin.update_ledger_entry(led, 'number', p_receipt_number => 'R-2', p_by => mgr);
    IF r ->> 'code' <> 'receipt_taken' THEN RAISE EXCEPTION 'TEST FAILED [receipt taken] %', r; END IF;

    -- a good edit: amount + method + receipt number + date
    r := fin.update_ledger_entry(led, 'Wrong amount typed', p_amount => 550, p_payment_method_id => 2, p_receipt_number => 'R-1B',
                                 p_entry_date => lkp.fn_today() - 1, p_by => mgr);
    IF NOT (r ->> 'ok')::boolean THEN RAISE EXCEPTION 'TEST FAILED [good edit] %', r; END IF;
    IF (SELECT (amount, payment_method_id, receipt_number) FROM fin.ledger_entries WHERE id = led) IS DISTINCT FROM (550::numeric(12,2), 2, 'R-1B'::text) THEN
        RAISE EXCEPTION 'TEST FAILED [edit saved]';
    END IF;
    IF (SELECT jsonb_array_length(changes) FROM fin.ledger_edits WHERE ledger_entry_id = led) <> 4 THEN RAISE EXCEPTION 'TEST FAILED [4 changes logged]'; END IF;
    IF (SELECT balance_due FROM fin.vw_enrollment_balances WHERE enrollment_id = e) <> 150 THEN RAISE EXCEPTION 'TEST FAILED [balance follows the edit]'; END IF;

    -- a direct change (not through the rule) is still refused
    BEGIN
        UPDATE fin.ledger_entries SET amount = 1 WHERE id = led;
        RAISE EXCEPTION 'TEST FAILED [direct change]';
    EXCEPTION WHEN check_violation THEN NULL; END;
    BEGIN
        PERFORM set_config('fin.allow_edit', 'on', true);
        UPDATE fin.ledger_entries SET round_id = NULL, enrollment_id = NULL WHERE id = led;
        RAISE EXCEPTION 'TEST FAILED [move to other round]';
    EXCEPTION WHEN check_violation THEN NULL; END;
    PERFORM set_config('fin.allow_edit', 'off', true);

    -- a voided receipt cannot be edited
    PERFORM fin.void_ledger_entry(led2, 'duplicate', mgr);
    r := fin.update_ledger_entry(led2, 'x', p_amount => 10, p_by => mgr);
    IF r ->> 'code' <> 'already_voided' THEN RAISE EXCEPTION 'TEST FAILED [edit voided] %', r; END IF;
END $$;

ROLLBACK;
\echo 'TEST 09 PASSED: managers edit receipts with a log; money rules hold; nobody else can edit.'

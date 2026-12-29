-- TEST 10: managers change the price of enrolled people (one person, or the whole round); "still to pay" follows.
BEGIN;

DO $$
DECLARE
    mgr integer; rec integer; c integer; rd integer; p1 integer; p2 integer; p3 integer; e1 integer; e2 integer; e3 integer;
    r jsonb; l1 integer; cat integer; rev integer := (SELECT id FROM fin.categories WHERE level_no = 0 AND cash_flow_type_id = 1 AND department_id = 1);
BEGIN
    mgr := (sst.create_staff('Mona', 'mona', 1, 'mona@t.local', p_auth_user_id => gen_random_uuid()) ->> 'staff_id')::integer;
    rec := (sst.create_staff('Rana', 'rana', 2, p_can_use_service_app => true, p_auth_user_id => gen_random_uuid(), p_by => mgr) ->> 'staff_id')::integer;
    r := fin.create_category(rev, 'Service income', 1, NULL, false, NULL, p_by => mgr);  l1 := (r ->> 'category_id')::integer;
    PERFORM fin.create_category(l1, 'Courses', 1, 1, false, NULL, p_by => mgr);
    c  := (prg.create_content('Trust', 1, 2, p_by => mgr) ->> 'content_id')::integer;
    rd := (prg.create_round(c, 1000, p_round_status_id => 2, p_by => mgr) ->> 'round_id')::integer;
    cat := (SELECT category_id FROM fin.vw_category_paths WHERE content_id = c AND cash_flow_type_id = 1);
    p1 := (prg.create_person('Client One Test', '01000000001', p_birth_date => '1990-01-01', p_gender => 'F', p_by => mgr) ->> 'person_id')::integer;
    p2 := (prg.create_person('Client Two Test', '01000000002', p_birth_date => '1990-01-01', p_gender => 'M', p_by => mgr) ->> 'person_id')::integer;
    p3 := (prg.create_person('Client Three Test', '01000000003', p_birth_date => '1990-01-01', p_gender => 'M', p_by => mgr) ->> 'person_id')::integer;
    e1 := (prg.create_enrollment(p1, rd, p_by => rec) ->> 'enrollment_id')::integer;
    e2 := (prg.create_enrollment(p2, rd, p_by => rec) ->> 'enrollment_id')::integer;
    e3 := (prg.create_enrollment(p3, rd, p_by => rec) ->> 'enrollment_id')::integer;
    PERFORM fin.create_ledger_entry(cat, 1000, 1, 'P-1', lkp.fn_today(), p_enrollment_id => e1, p_by => rec);   -- p1 paid in full
    PERFORM fin.create_ledger_entry(cat, 400, 1, 'P-2', lkp.fn_today(), p_enrollment_id => e2, p_by => rec);    -- p2 paid 400

    -- only managers; reason required
    r := prg.change_round_price(rd, 1500, true, 'New year', rec);
    IF r ->> 'code' <> 'manager_only' THEN RAISE EXCEPTION 'TEST FAILED [receptionist] %', r; END IF;
    r := prg.change_round_price(rd, 1500, true, ' ', mgr);
    IF r ->> 'code' <> 'reason_required' THEN RAISE EXCEPTION 'TEST FAILED [reason] %', r; END IF;

    -- the whole round goes UP: the person who paid in full now owes the difference
    r := prg.change_round_price(rd, 1500, true, 'Price increased', mgr);
    IF NOT (r ->> 'ok')::boolean OR (r ->> 'people_changed')::integer <> 3 THEN RAISE EXCEPTION 'TEST FAILED [round up] %', r; END IF;
    IF (SELECT balance_due FROM fin.vw_enrollment_balances WHERE enrollment_id = e1) <> 500 THEN RAISE EXCEPTION 'TEST FAILED [p1 owes 500]'; END IF;
    IF (SELECT balance_due FROM fin.vw_enrollment_balances WHERE enrollment_id = e2) <> 1100 THEN RAISE EXCEPTION 'TEST FAILED [p2 owes 1100]'; END IF;
    IF (SELECT count(*) FROM prg.enrollment_price_changes WHERE whole_round) <> 3 THEN RAISE EXCEPTION 'TEST FAILED [logged]'; END IF;

    -- the round goes DOWN below what p1 paid: refused for everybody, nothing changed (round price too)
    r := prg.change_round_price(rd, 800, true, 'Mistake', mgr);
    IF r ->> 'code' <> 'below_paid' OR r ->> 'person' <> 'Client One Test' THEN RAISE EXCEPTION 'TEST FAILED [below paid] %', r; END IF;
    IF (SELECT price FROM prg.rounds WHERE id = rd) <> 1500 THEN RAISE EXCEPTION 'TEST FAILED [round price undone]'; END IF;
    IF (SELECT agreed_price FROM prg.enrollments WHERE id = e2) <> 1500 THEN RAISE EXCEPTION 'TEST FAILED [p2 undone]'; END IF;

    -- new enrollments only: enrolled people keep their price
    r := prg.change_round_price(rd, 2000, false, NULL, mgr);
    IF NOT (r ->> 'ok')::boolean OR (SELECT agreed_price FROM prg.enrollments WHERE id = e3) <> 1500 THEN RAISE EXCEPTION 'TEST FAILED [new only] %', r; END IF;

    -- one person, lower (not below what he paid)
    r := prg.change_enrollment_price(e2, 300, 'Special case', mgr);
    IF r ->> 'code' <> 'below_paid' THEN RAISE EXCEPTION 'TEST FAILED [one below paid] %', r; END IF;
    r := prg.change_enrollment_price(e2, 600, 'Special case', mgr);
    IF NOT (r ->> 'ok')::boolean OR (SELECT balance_due FROM fin.vw_enrollment_balances WHERE enrollment_id = e2) <> 200 THEN
        RAISE EXCEPTION 'TEST FAILED [one lower] %', r;
    END IF;
    r := prg.change_enrollment_price(e2, 600, 'again', mgr);
    IF r ->> 'code' <> 'nothing_changed' THEN RAISE EXCEPTION 'TEST FAILED [same price] %', r; END IF;

    -- a waiting discount request blocks the change
    PERFORM fin.request_discount(p_enrollment_id => e3, p_requested_price => 1200, p_reason => 'student', p_by => rec);
    r := prg.change_enrollment_price(e3, 1700, 'x', mgr);
    IF r ->> 'code' <> 'discount_pending' THEN RAISE EXCEPTION 'TEST FAILED [discount pending] %', r; END IF;

    -- graduated / cancelled never change
    PERFORM prg.change_enrollment_status(e1, 5, 'left', 'Client', mgr);
    r := prg.change_enrollment_price(e1, 900, 'x', mgr);
    IF r ->> 'code' <> 'price_status_invalid' THEN RAISE EXCEPTION 'TEST FAILED [cancelled] %', r; END IF;
END $$;

ROLLBACK;
\echo 'TEST 10 PASSED: managers change enrolled people''s price; still to pay follows; never below what was paid.'

-- TEST 18: managers choose which level-3 items the receptionists can use.
BEGIN;
DO $$
DECLARE mgr integer; rec integer; srev integer; l1 integer; l2 integer; cat integer; r jsonb;
BEGIN
    mgr := (sst.create_staff('Hala', 'hala', 1, 'hala@t.local', p_auth_user_id => gen_random_uuid()) ->> 'staff_id')::integer;
    rec := (sst.create_staff('Samy', 'samy', 2, p_can_use_service_app => true, p_auth_user_id => gen_random_uuid(), p_by => mgr) ->> 'staff_id')::integer;
    SELECT id INTO srev FROM fin.categories WHERE level_no = 0 AND cash_flow_type_id = 1 AND department_id = 1;
    l1  := (fin.create_category(srev, 'Reception test', p_by => mgr) ->> 'category_id')::integer;
    l2  := (fin.create_category(l1, 'Shop', p_by => mgr) ->> 'category_id')::integer;
    cat := (fin.create_category(l2, 'Pens', p_by => mgr) ->> 'category_id')::integer;

    -- new items are open for the receptionists
    IF NOT (SELECT show_to_reception FROM fin.vw_category_paths WHERE category_id = cat) THEN RAISE EXCEPTION 'TEST FAILED [default shown]'; END IF;

    -- only managers, only level 3
    r := fin.set_category_reception(cat, false, p_by => rec);
    IF r ->> 'code' <> 'manager_only' THEN RAISE EXCEPTION 'TEST FAILED [manager only] %', r; END IF;
    r := fin.set_category_reception(l2, false, p_by => mgr);
    IF r ->> 'code' <> 'reception_level' THEN RAISE EXCEPTION 'TEST FAILED [level 3 only] %', r; END IF;
    r := fin.set_category_reception(cat, false, p_by => mgr);
    IF NOT (r ->> 'ok')::boolean THEN RAISE EXCEPTION 'TEST FAILED [hide] %', r; END IF;

    -- hidden: the receptionist cannot use it, the manager can
    r := fin.create_ledger_entry(cat, 20, 1, 'RI-1', lkp.fn_today(), 1, p_by => rec);
    IF r ->> 'code' <> 'category_hidden_reception' THEN RAISE EXCEPTION 'TEST FAILED [receptionist blocked] %', r; END IF;
    r := fin.create_ledger_entry(cat, 20, 1, 'RI-2', lkp.fn_today(), 1, p_by => mgr);
    IF NOT (r ->> 'ok')::boolean THEN RAISE EXCEPTION 'TEST FAILED [manager allowed] %', r; END IF;

    -- shown again: the receptionist can use it
    r := fin.set_category_reception(cat, true, p_by => mgr);
    r := fin.create_ledger_entry(cat, 20, 1, 'RI-3', lkp.fn_today(), 1, p_by => rec);
    IF NOT (r ->> 'ok')::boolean THEN RAISE EXCEPTION 'TEST FAILED [receptionist allowed again] %', r; END IF;

    RAISE NOTICE 'TEST 18 PASSED';
END $$;
ROLLBACK;

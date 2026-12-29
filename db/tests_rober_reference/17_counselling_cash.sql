-- TEST 17: Counselling has its own cash tree; both departments write to the same cash book with their department.
BEGIN;
DO $$
DECLARE mgr integer; recc integer; recs integer; crev integer; srev integer; l1 integer; l2 integer; cat integer; scat integer; r jsonb;
BEGIN
    mgr  := (sst.create_staff('Mona', 'mona', 1, 'mona@t.local', p_auth_user_id => gen_random_uuid()) ->> 'staff_id')::integer;
    recc := (sst.create_staff('Nour', 'nour', 2, p_can_use_counselling_app => true, p_auth_user_id => gen_random_uuid(), p_by => mgr) ->> 'staff_id')::integer;
    recs := (sst.create_staff('Rana', 'rana', 2, p_can_use_service_app => true, p_auth_user_id => gen_random_uuid(), p_by => mgr) ->> 'staff_id')::integer;
    SELECT id INTO crev FROM fin.categories WHERE level_no = 0 AND cash_flow_type_id = 1 AND department_id = 2;
    SELECT id INTO srev FROM fin.categories WHERE level_no = 0 AND cash_flow_type_id = 1 AND department_id = 1;
    IF crev IS NULL OR srev IS NULL OR crev = srev THEN RAISE EXCEPTION 'TEST FAILED [two trees]'; END IF;

    -- the Counselling tree: a manager adds the levels; children take the department of the parent
    r := fin.create_category(crev, 'Other counselling income', p_by => recc);
    IF r ->> 'code' <> 'manager_only' THEN RAISE EXCEPTION 'TEST FAILED [manager only] %', r; END IF;
    l1  := (fin.create_category(crev, 'Other counselling income', p_by => mgr) ->> 'category_id')::integer;
    l2  := (fin.create_category(l1, 'Workshops', p_by => mgr) ->> 'category_id')::integer;
    cat := (fin.create_category(l2, 'Workshop fee', p_by => mgr) ->> 'category_id')::integer;
    IF (SELECT department_id FROM fin.categories WHERE id = cat) <> 2 THEN RAISE EXCEPTION 'TEST FAILED [child takes the department]'; END IF;
    IF (SELECT department_id FROM fin.vw_category_paths WHERE category_id = cat) <> 2 THEN RAISE EXCEPTION 'TEST FAILED [path view]'; END IF;

    -- courses only in the Service tree, counsellors only in the Counselling tree
    r := fin.create_category(l1, 'Courses here', p_auto_fill_content_type_id => 1, p_by => mgr);
    IF (r ->> 'ok')::boolean THEN RAISE EXCEPTION 'TEST FAILED [no courses in counselling] %', r; END IF;
    l1 := (fin.create_category(srev, 'Service extra', p_by => mgr) ->> 'category_id')::integer;
    r := fin.create_category(l1, 'Counsellors here', p_auto_fill_counsellors => true, p_by => mgr);
    IF (r ->> 'ok')::boolean THEN RAISE EXCEPTION 'TEST FAILED [no counsellors in service] %', r; END IF;
    l2   := (fin.create_category(l1, 'Sales', p_by => mgr) ->> 'category_id')::integer;
    scat := (fin.create_category(l2, 'Books', p_by => mgr) ->> 'category_id')::integer;

    -- receipts: each department with its own tree, in the same cash book
    r := fin.create_ledger_entry(cat, 300, 1, 'C-1', lkp.fn_today(), 2, p_by => recc);
    IF NOT (r ->> 'ok')::boolean THEN RAISE EXCEPTION 'TEST FAILED [counselling receipt] %', r; END IF;
    r := fin.create_ledger_entry(scat, 50, 1, 'C-2', lkp.fn_today(), 2, p_by => recc);
    IF r ->> 'code' <> 'category_other_department' THEN RAISE EXCEPTION 'TEST FAILED [service row in counselling] %', r; END IF;
    r := fin.create_ledger_entry(cat, 50, 1, 'S-1', lkp.fn_today(), 1, p_by => recs);
    IF r ->> 'code' <> 'category_other_department' THEN RAISE EXCEPTION 'TEST FAILED [counselling row in service] %', r; END IF;
    r := fin.create_ledger_entry(cat, 50, 1, 'S-2', lkp.fn_today(), 2, p_by => recs);
    IF r ->> 'code' <> 'no_counselling_access' THEN RAISE EXCEPTION 'TEST FAILED [service user in counselling] %', r; END IF;
    r := fin.create_ledger_entry(scat, 50, 1, 'S-3', lkp.fn_today(), 1, p_by => recs);
    IF NOT (r ->> 'ok')::boolean THEN RAISE EXCEPTION 'TEST FAILED [service receipt] %', r; END IF;

    IF NOT EXISTS (SELECT 1 FROM fin.vw_cash_book_counselling WHERE receipt_number = 'C-1')
       OR EXISTS (SELECT 1 FROM fin.vw_cash_book_counselling WHERE receipt_number = 'S-3')
       OR EXISTS (SELECT 1 FROM fin.vw_cash_book_service WHERE receipt_number = 'C-1') THEN
        RAISE EXCEPTION 'TEST FAILED [each cash page sees its department]';
    END IF;
    IF (SELECT department_id FROM fin.ledger_entries WHERE receipt_number = 'C-1') <> 2 THEN RAISE EXCEPTION 'TEST FAILED [department column]'; END IF;
    RAISE NOTICE 'TEST 17 passed: counselling cash tree and cash book';
END $$;
ROLLBACK;

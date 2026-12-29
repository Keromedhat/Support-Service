-- TEST 19: managers delete cash items added by mistake, never items that receipts use.
BEGIN;
DO $$
DECLARE mgr integer; rec integer; srev integer; l1 integer; l2 integer; cat integer; cat2 integer; r jsonb;
BEGIN
    mgr := (sst.create_staff('Dina', 'dina', 1, 'dina@t.local', p_auth_user_id => gen_random_uuid()) ->> 'staff_id')::integer;
    rec := (sst.create_staff('Omar', 'omar', 2, p_can_use_service_app => true, p_auth_user_id => gen_random_uuid(), p_by => mgr) ->> 'staff_id')::integer;
    SELECT id INTO srev FROM fin.categories WHERE level_no = 0 AND cash_flow_type_id = 1 AND department_id = 1;
    l1   := (fin.create_category(srev, 'Delete test', p_by => mgr) ->> 'category_id')::integer;
    l2   := (fin.create_category(l1, 'Wrong item', p_by => mgr) ->> 'category_id')::integer;
    cat  := (fin.create_category(l2, 'Wrong leaf', p_by => mgr) ->> 'category_id')::integer;
    cat2 := (fin.create_category(l2, 'Used leaf', p_by => mgr) ->> 'category_id')::integer;

    -- managers only; level 0 is fixed
    r := fin.delete_category(cat, p_by => rec);
    IF r ->> 'code' <> 'manager_only' THEN RAISE EXCEPTION 'TEST FAILED [manager only] %', r; END IF;
    r := fin.delete_category(srev, p_by => mgr);
    IF r ->> 'code' <> 'root_fixed' THEN RAISE EXCEPTION 'TEST FAILED [root fixed] %', r; END IF;

    -- an unused leaf is deleted
    r := fin.delete_category(cat, p_by => mgr);
    IF NOT (r ->> 'ok')::boolean OR EXISTS (SELECT 1 FROM fin.categories WHERE id = cat) THEN RAISE EXCEPTION 'TEST FAILED [delete leaf] %', r; END IF;

    -- a used item (or its parent) cannot be deleted
    r := fin.create_ledger_entry(cat2, 10, 1, 'DEL-1', lkp.fn_today(), 1, p_by => mgr);
    IF NOT (r ->> 'ok')::boolean THEN RAISE EXCEPTION 'TEST FAILED [receipt] %', r; END IF;
    r := fin.delete_category(cat2, p_by => mgr);
    IF r ->> 'code' <> 'category_used' THEN RAISE EXCEPTION 'TEST FAILED [used leaf] %', r; END IF;
    r := fin.delete_category(l1, p_by => mgr);
    IF r ->> 'code' <> 'category_used' THEN RAISE EXCEPTION 'TEST FAILED [used inside] %', r; END IF;

    -- an unused branch is deleted with everything inside
    l1  := (fin.create_category(srev, 'Delete test 2', p_by => mgr) ->> 'category_id')::integer;
    l2  := (fin.create_category(l1, 'Inside', p_by => mgr) ->> 'category_id')::integer;
    cat := (fin.create_category(l2, 'Leaf', p_by => mgr) ->> 'category_id')::integer;
    r := fin.delete_category(l1, p_by => mgr);
    IF NOT (r ->> 'ok')::boolean OR (r -> 'data' ->> 'deleted')::integer <> 3 AND (r ->> 'deleted')::integer IS DISTINCT FROM 3 THEN
        RAISE EXCEPTION 'TEST FAILED [delete branch] %', r;
    END IF;
    IF EXISTS (SELECT 1 FROM fin.categories WHERE id IN (l1, l2, cat)) THEN RAISE EXCEPTION 'TEST FAILED [branch gone]'; END IF;

    RAISE NOTICE 'TEST 19 PASSED';
END $$;
ROLLBACK;

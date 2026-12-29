-- TEST 20: an automatic item can fill a line for every course AND every seminar.
BEGIN;
DO $$
DECLARE mgr integer; srev integer; l1 integer; both_id integer; course_id integer; seminar_id integer; conf_id integer; r jsonb;
BEGIN
    mgr := (sst.create_staff('Laila', 'laila', 1, 'laila@t.local', p_auth_user_id => gen_random_uuid()) ->> 'staff_id')::integer;
    course_id  := (prg.create_content('Auto course', 1, 2, p_by => mgr) ->> 'content_id')::integer;
    seminar_id := (prg.create_content('Auto seminar', 2, 2, p_by => mgr) ->> 'content_id')::integer;
    conf_id    := (prg.create_content('Auto conference', 3, 2, p_by => mgr) ->> 'content_id')::integer;
    SELECT id INTO srev FROM fin.categories WHERE level_no = 0 AND cash_flow_type_id = 1 AND department_id = 1;
    l1 := (fin.create_category(srev, 'Auto types test', p_by => mgr) ->> 'category_id')::integer;

    r := fin.create_category(l1, 'Courses and seminars', p_auto_fill_content_type_ids => ARRAY[2, 1], p_by => mgr);
    IF NOT (r ->> 'ok')::boolean THEN RAISE EXCEPTION 'TEST FAILED [create both] %', r; END IF;
    both_id := (r ->> 'category_id')::integer;
    IF (SELECT auto_fill_content_type_ids FROM fin.categories WHERE id = both_id) <> ARRAY[1, 2] THEN RAISE EXCEPTION 'TEST FAILED [list kept sorted]'; END IF;

    -- existing course and seminar got a line, the conference did not
    IF NOT EXISTS (SELECT 1 FROM fin.categories WHERE parent_id = both_id AND content_id = course_id) THEN RAISE EXCEPTION 'TEST FAILED [course line]'; END IF;
    IF NOT EXISTS (SELECT 1 FROM fin.categories WHERE parent_id = both_id AND content_id = seminar_id) THEN RAISE EXCEPTION 'TEST FAILED [seminar line]'; END IF;
    IF EXISTS (SELECT 1 FROM fin.categories WHERE parent_id = both_id AND content_id = conf_id) THEN RAISE EXCEPTION 'TEST FAILED [no conference line]'; END IF;

    -- a seminar added later gets its line by itself
    seminar_id := (prg.create_content('Later seminar', 2, 2, p_by => mgr) ->> 'content_id')::integer;
    IF NOT EXISTS (SELECT 1 FROM fin.categories WHERE parent_id = both_id AND content_id = seminar_id) THEN RAISE EXCEPTION 'TEST FAILED [later seminar line]'; END IF;

    -- one type in the list = the normal single type
    r := fin.create_category(l1, 'Only seminars', p_auto_fill_content_type_ids => ARRAY[2], p_by => mgr);
    IF (SELECT auto_fill_content_type_ids IS NULL AND auto_fill_content_type_id = 2 FROM fin.categories WHERE id = (r ->> 'category_id')::integer) IS NOT TRUE THEN
        RAISE EXCEPTION 'TEST FAILED [single type] %', r;
    END IF;
    r := fin.create_category(l1, 'Bad type', p_auto_fill_content_type_ids => ARRAY[1, 99], p_by => mgr);
    IF r ->> 'code' <> 'auto_fill_type_unknown' THEN RAISE EXCEPTION 'TEST FAILED [unknown type] %', r; END IF;

    RAISE NOTICE 'TEST 20 PASSED';
END $$;
ROLLBACK;

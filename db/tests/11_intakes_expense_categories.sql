-- 11 — public intake doors and the shared finance category mapping.
-- Runs inside a transaction and rolls back: this test does not create or change user data.

BEGIN;

DO $$
DECLARE
    d integer;
    expected integer;
    actual integer;
BEGIN
    FOREACH d IN ARRAY ARRAY[1, 2] LOOP
        WITH wanted(name) AS (VALUES
            ('كهرباء'), ('مياه'), ('غاز'), ('إنترنت واتصالات'), ('إيجار'),
            ('أدوات مكتبية'), ('مستلزمات جلسات'), ('مستلزمات دورات'), ('نظافة'), ('طباعة وتصوير'),
            ('صيانة'), ('مواصلات'), ('ضيافة'), ('رسوم بنكية'), ('مصروفات أخرى')
        )
        SELECT count(*) INTO expected FROM wanted;

        WITH wanted(name) AS (VALUES
            ('كهرباء'), ('مياه'), ('غاز'), ('إنترنت واتصالات'), ('إيجار'),
            ('أدوات مكتبية'), ('مستلزمات جلسات'), ('مستلزمات دورات'), ('نظافة'), ('طباعة وتصوير'),
            ('صيانة'), ('مواصلات'), ('ضيافة'), ('رسوم بنكية'), ('مصروفات أخرى')
        )
        SELECT count(*) INTO actual
          FROM wanted w
         WHERE EXISTS (
             SELECT 1
               FROM fin.vw_category_paths p
               JOIN fin.categories c ON c.id = p.category_id
              WHERE c.department_id = d
                AND c.cash_flow_type_id = 2
                AND p.level1_name = CASE d WHEN 1 THEN 'مصروفات تشغيلية' ELSE 'مصروفات المشورة' END
                AND p.level3_name = w.name
         );
        IF actual <> expected THEN
            RAISE EXCEPTION 'Department % has % of % required expense items.', d, actual, expected;
        END IF;
    END LOOP;

    IF NOT has_table_privilege('authenticated', 'api.cns_expense_categories', 'SELECT') THEN
        RAISE EXCEPTION 'Authenticated staff cannot read counselling expense categories.';
    END IF;
    IF has_table_privilege('anon', 'api.cns_expense_categories', 'SELECT') THEN
        RAISE EXCEPTION 'Anonymous visitors can read staff expense categories.';
    END IF;
    IF NOT has_table_privilege('authenticated', 'api.counselling_submissions', 'SELECT') THEN
        RAISE EXCEPTION 'Counselling staff cannot read their intake queue.';
    END IF;
    IF has_table_privilege('anon', 'api.counselling_submissions', 'SELECT') THEN
        RAISE EXCEPTION 'Anonymous visitors can read counselling submissions.';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM pg_trigger
         WHERE tgrelid = 'finance.expenses'::regclass
           AND tgname = 'trg_91_map_counselling_expense_category'
           AND NOT tgisinternal
    ) THEN
        RAISE EXCEPTION 'Counselling expense categories are not mapped into the shared ledger.';
    END IF;

    RAISE NOTICE 'Both departments have the practical items; staff queues and shared-ledger mapping are installed.';
END $$;

ROLLBACK;

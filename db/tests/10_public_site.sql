-- 10 — the PUBLIC site surface (no account): what a visitor can read, and what he can never read.
-- Run:  psql "$DB" -v ON_ERROR_STOP=1 -f db/tests/10_public_site.sql
-- Everything happens inside one transaction and is rolled back: nothing changes.

BEGIN;

-- 1) the visitor reads the published courses (the same view the site and the assistant use)
SET LOCAL ROLE anon;
SELECT 'courses visible to a visitor' AS check, count(*) AS n FROM api.public_courses;
SELECT 'courses with an open round' AS check, count(*) AS n
FROM api.public_courses WHERE jsonb_array_length(open_rounds) > 0;
SELECT 'the assistant gets price/date/seats from the same rows' AS check,
       count(*) AS n, min((r ->> 'price')::numeric) AS cheapest, max((r ->> 'start_date')::text) AS latest_start
FROM api.public_courses c, jsonb_array_elements(c.open_rounds) r;

-- 2) the centre's own contact row (and nothing else from the settings)
SELECT 'site info for the visitor' AS check, org_name, phone, address, booking_note FROM api.public_site_info;

-- 3) personal data is not reachable with the public key
DO $$
DECLARE n integer; blocked text := 'yes';
BEGIN
    BEGIN
        EXECUTE 'SELECT count(*) FROM api.person_directory' INTO n;
        IF n > 0 THEN blocked := 'NO — rows came back'; END IF;
    EXCEPTION WHEN insufficient_privilege THEN blocked := 'yes (permission denied)';
              WHEN OTHERS THEN blocked := 'yes (' || SQLSTATE || ')';
    END;
    RAISE NOTICE 'people list blocked for a visitor: %', blocked;

    blocked := 'yes';
    BEGIN
        EXECUTE 'SELECT count(*) FROM api.enrollment_balances' INTO n;
        IF n > 0 THEN blocked := 'NO — rows came back'; END IF;
    EXCEPTION WHEN insufficient_privilege THEN blocked := 'yes (permission denied)';
              WHEN OTHERS THEN blocked := 'yes (' || SQLSTATE || ')';
    END;
    RAISE NOTICE 'course money blocked for a visitor: %', blocked;

    blocked := 'yes';
    BEGIN
        EXECUTE 'SELECT count(*) FROM prg.persons' INTO n;
        IF n > 0 THEN blocked := 'NO — rows came back'; END IF;
    EXCEPTION WHEN insufficient_privilege THEN blocked := 'yes (permission denied)';
              WHEN OTHERS THEN blocked := 'yes (' || SQLSTATE || ')';
    END;
    RAISE NOTICE 'people table blocked for a visitor: %', blocked;
END $$;

-- 4) the public site can submit the published forms through narrow API doors; staff-only queues stay private.
DO $$
DECLARE hits integer; blocked text;
BEGIN
    IF NOT has_function_privilege('anon', 'api.public_course_apply(text,integer,text,text,text,text,date,text,text,boolean,text,date,text,jsonb,text,text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'The public course application door is not callable by anon.';
    END IF;
    IF NOT has_function_privilege('anon', 'api.public_counselling_request(text,text,text,text,text,integer,boolean,uuid,text,text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'The public counselling request door is not callable by anon.';
    END IF;
    IF NOT has_function_privilege('anon', 'api.public_counsellor_application(text,text,text,text,text,text,integer,text,text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'The public counsellor application door is not callable by anon.';
    END IF;
    IF has_function_privilege('anon', 'api.cns_intake_decide(integer,text,text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'A visitor can decide staff counselling submissions.';
    END IF;
    IF has_function_privilege('anon', 'api.course_submission_retry(integer,integer)', 'EXECUTE') THEN
        RAISE EXCEPTION 'A visitor can retry a staff course submission.';
    END IF;
    IF has_function_privilege('anon', 'api.course_submission_dismiss(integer,text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'A visitor can dismiss a staff course submission.';
    END IF;
    IF EXISTS (SELECT 1 FROM information_schema.role_routine_grants g
                WHERE g.routine_schema = 'api' AND g.grantee IN ('anon', 'PUBLIC')
                  AND g.routine_name = 'server_course_apply') THEN
        RAISE EXCEPTION 'The service-role course application function is exposed to visitors.';
    END IF;

    blocked := 'yes';
    BEGIN
        EXECUTE 'SELECT count(*) FROM api.public_course_submissions' INTO hits;
        blocked := CASE WHEN hits = 0 THEN 'yes (empty)' ELSE 'NO — rows came back' END;
    EXCEPTION WHEN insufficient_privilege THEN blocked := 'yes (permission denied)';
              WHEN OTHERS THEN blocked := 'yes (' || SQLSTATE || ')';
    END;
    IF blocked LIKE 'NO%' THEN RAISE EXCEPTION 'Public course submissions are visible to anon.'; END IF;
    RAISE NOTICE 'Public application RPCs are callable and staff review actions/queues remain private.';
END $$;

RESET ROLE;
ROLLBACK;

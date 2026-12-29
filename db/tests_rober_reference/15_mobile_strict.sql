-- TEST 15: a mobile number may hold only digits and writing signs (+ at the start, space - ( ) .)
BEGIN;
DO $$
BEGIN
    IF prg.fn_normalize_mobile('0101234$5678') IS NOT NULL THEN RAISE EXCEPTION 'TEST FAILED [dollar sign]'; END IF;
    IF prg.fn_normalize_mobile('01012abc345678') IS NOT NULL THEN RAISE EXCEPTION 'TEST FAILED [letters]'; END IF;
    IF prg.fn_normalize_mobile('010+12345678') IS NOT NULL THEN RAISE EXCEPTION 'TEST FAILED [plus in the middle]'; END IF;
    IF prg.fn_normalize_mobile('0101 234-5678') IS DISTINCT FROM '201012345678' THEN RAISE EXCEPTION 'TEST FAILED [spaces and dash]'; END IF;
    IF prg.fn_normalize_mobile('+20 (101) 234.5678') IS DISTINCT FROM '201012345678' THEN RAISE EXCEPTION 'TEST FAILED [international]'; END IF;
    IF prg.fn_normalize_mobile(U&'\0660\0661\0660\0661\0662\0663\0664\0665\0666\0667\0668') IS DISTINCT FROM '201012345678' THEN
        RAISE EXCEPTION 'TEST FAILED [arabic digits]';
    END IF;
END $$;
ROLLBACK;
\echo 'TEST 15 PASSED: mobile numbers with letters or signs like $ are refused; spaces, dashes, + and Arabic digits are fine.'

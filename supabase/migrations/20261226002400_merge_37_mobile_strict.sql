-- =====================================================================================================
-- SUPPORT SERVICE + COUNSELLING  |  migration 21: a mobile number may hold only digits
--   Before: every other sign was silently removed ("0101$2345678" was taken as 01012345678).
--   Now: digits (also Arabic digits), and only the usual writing signs: + at the start, spaces, - ( ) .
--   Anything else (letters, $, #, ...) = not a valid mobile: the forms answer "mobile_invalid".
--   Same function for every form (staff and public site), so all of them follow the rule.
-- =====================================================================================================
CREATE OR REPLACE FUNCTION prg.fn_normalize_mobile(p_raw text) RETURNS text
LANGUAGE plpgsql STABLE SET search_path = '' AS $$
DECLARE
    s    text := btrim(coalesce(p_raw, ''));
    cc   text := coalesce((SELECT setting_value FROM lkp.app_settings WHERE setting_key = 'DefaultCountryCode'), '20');
    intl boolean;
BEGIN
    IF s = '' THEN RETURN NULL; END IF;
    -- Arabic-Indic (U+0660..U+0669) and Persian (U+06F0..U+06F9) digits -> 0-9
    s := translate(s, U&'\0660\0661\0662\0663\0664\0665\0666\0667\0668\0669\06F0\06F1\06F2\06F3\06F4\06F5\06F6\06F7\06F8\06F9',
                      '01234567890123456789');
    -- only digits and writing signs; + only at the start
    IF s !~ '^\+?[0-9 ().-]+$' THEN RETURN NULL; END IF;
    intl := left(s, 1) = '+';
    s := regexp_replace(s, '[^0-9]', '', 'g');
    IF s = '' THEN RETURN NULL; END IF;
    IF NOT intl AND left(s, 2) = '00' THEN
        s := substr(s, 3);
        intl := true;
    END IF;
    IF NOT intl THEN
        IF left(s, 1) = '0' THEN
            s := cc || substr(s, 2);
        ELSIF left(s, length(cc)) = cc AND length(s) >= 11 THEN
            NULL;                                   -- already carries the country code
        ELSE
            s := cc || s;
        END IF;
    END IF;
    IF length(s) < 8 OR length(s) > 15 THEN RETURN NULL; END IF;
    RETURN s;
END $$;

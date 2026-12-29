-- =====================================================================================================
-- SUPPORT SERVICE + COUNSELLING  |  migration 20: fix for migration 19 (people's names in two languages)
--   The views call prg.fn_person_name for the signed-in user. Its body looked up prg.fn_name_lang by name,
--   and website users have no right to the prg schema: "permission denied for schema prg".
--   Now the function runs with its owner's rights (SECURITY DEFINER) and has no other name lookups:
--   the views (which point to it by id, not by name) work for every signed-in user and for the public site.
-- =====================================================================================================
CREATE OR REPLACE FUNCTION prg.fn_person_name(p_full text, p_ar text, p_en text) RETURNS text
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE h text := nullif(current_setting('request.headers', true), ''); v_ar boolean := false;
BEGIN
    IF h IS NOT NULL THEN
        BEGIN
            v_ar := lower(left(coalesce(h::json ->> 'accept-language', ''), 2)) = 'ar';
        EXCEPTION WHEN OTHERS THEN
            v_ar := false;   -- a broken header: English
        END;
    END IF;
    RETURN CASE WHEN v_ar THEN coalesce(p_ar, p_en, p_full) ELSE coalesce(p_en, p_ar, p_full) END;
END $$;
REVOKE ALL ON FUNCTION prg.fn_person_name(text, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION prg.fn_person_name(text, text, text) TO anon, authenticated, service_role;

-- =====================================================================================================
-- MERGE 73 | THE PUBLIC COURSE SITE MAY SEND AN APPLICATION
--
-- The public site has an application sheet again (the one the old site had, in two steps).
-- The centre already has the whole rule for receiving one: stg.receive_course_application checks the
-- two names (Arabic + English, three parts each), the mobile, the birth date, the gender, the child
-- details when it is for a child, and every published question of the course. It then saves the answer
-- in stg.form_submissions FIRST and only then creates the person and the enrollment, in the "Applied"
-- state (never Confirmed: a member of staff confirms the seat). No money is touched by an application.
--
-- What was missing is a door the browser may knock on: the site holds the publishable (anon) key and
-- nothing else. This migration adds exactly that door, as a thin wrapper, and grants it to anon.
-- It changes no rule and no table: everything still goes through stg.receive_course_application.
--
-- Rate limits are the centre's own settings (FormMaxPerHour, FormMaxPerMobilePerHour), enforced inside
-- the rule. There is no robot check on this door; if spam ever appears, that is the place to add one.
--
-- Safe to run more than once.
-- =====================================================================================================

CREATE OR REPLACE FUNCTION api.public_course_apply(
    p_response_id              text,
    p_round_id                 integer,
    p_client_code              text    DEFAULT NULL,   -- returning client: Client ID + the same mobile
    p_applicant_name           text    DEFAULT NULL,   -- new client: the ENGLISH name
    p_applicant_mobile         text    DEFAULT NULL,
    p_applicant_email          text    DEFAULT NULL,
    p_applicant_birth_date     date    DEFAULT NULL,
    p_applicant_gender         text    DEFAULT NULL,
    p_applicant_address        text    DEFAULT NULL,
    p_participant_is_dependent boolean DEFAULT false,
    p_participant_name         text    DEFAULT NULL,   -- the child's ENGLISH name
    p_participant_birth_date   date    DEFAULT NULL,
    p_participant_gender       text    DEFAULT NULL,
    p_answers                  jsonb   DEFAULT NULL,   -- {question_id: answer}, checked against the published questions
    p_applicant_name_ar        text    DEFAULT NULL,   -- new client: the ARABIC name
    p_participant_name_ar      text    DEFAULT NULL)   -- the child's ARABIC name
RETURNS jsonb LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
    RETURN stg.receive_course_application(p_response_id, p_round_id, p_client_code, p_applicant_name, p_applicant_mobile,
                                          p_applicant_email, p_applicant_birth_date, p_applicant_gender, p_applicant_address,
                                          p_participant_is_dependent, p_participant_name, p_participant_birth_date,
                                          p_participant_gender, p_answers, p_applicant_name_ar, p_participant_name_ar);
EXCEPTION WHEN OTHERS THEN
    -- never show the client a database message
    RETURN lkp.fn_fail('error', 'Sorry, something went wrong. Please try again.');
END $$;

REVOKE ALL ON FUNCTION api.public_course_apply(text, integer, text, text, text, text, date, text, text, boolean, text, date, text, jsonb, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION api.public_course_apply(text, integer, text, text, text, text, date, text, text, boolean, text, date, text, jsonb, text, text) TO anon, authenticated;

-- -----------------------------------------------------------------------------------------------------
-- Check after running (as the owner): the door exists and anon may call it
--   SELECT has_function_privilege('anon',
--          'api.public_course_apply(text,integer,text,text,text,text,date,text,text,boolean,text,date,text,jsonb,text,text)',
--          'EXECUTE');   -- expect true
-- -----------------------------------------------------------------------------------------------------

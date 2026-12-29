-- =====================================================================================================
-- SUPPORT SERVICE + COUNSELLING  |  migration 8: THE API GATE + PERMISSIONS
--
-- The website can reach ONLY the "api" schema (Supabase setting: Exposed schemas = api).
--   * api VIEWS   = what a signed-in user may READ. Each view checks the user's part (Service / Counselling / Manager)
--                   and returns no rows to someone without that part.
--   * api FUNCTIONS = what a user may DO. Each one finds the signed-in staff member itself (from the Supabase login)
--                   and passes it to the rule as p_by. Nobody can act as somebody else.
--   * Three functions are for the website's SERVER part only (service_role): creating a login, finishing a
--     password reset, and the public request form (after the robot check).
--   * The public (anon, not signed in) can ONLY read the list of open courses. Nothing else.
-- Roles: anon = not signed in, authenticated = signed-in staff, service_role = the website's server part.
-- =====================================================================================================

-- Small helpers used by the views (evaluated once per query)
CREATE OR REPLACE FUNCTION sst.fn_i_can_any(p_apps text[]) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
    SELECT coalesce(bool_or(sst.fn_has_access(sst.fn_current_staff_id(), a)), false) FROM unnest(p_apps) AS a
$$;

-- =====================================================================================================
-- 1. READ: api views
-- =====================================================================================================

-- Everyone signed in -----------------------------------------------------------------------------------
CREATE OR REPLACE VIEW api.me AS
SELECT s.id AS staff_id, s.user_code, s.username, s.full_name, s.email, s.user_level_id, ul.level_name AS user_level, ul.name_ar AS user_level_ar,
       s.user_level_id = 1 AS is_manager, s.can_use_service_app, s.can_use_counselling_app, s.must_change_password, s.last_login_at
FROM sst.support_team s JOIN lkp.user_levels ul ON ul.id = s.user_level_id
WHERE s.id = sst.fn_current_staff_id();

-- All dropdown lists in one place: list_name + id + English + Arabic
CREATE OR REPLACE VIEW api.lookups AS
SELECT x.* FROM (
          SELECT 'content_types' AS list_name, id, type_name AS name, name_ar, sort_order, is_active FROM lkp.content_types
UNION ALL SELECT 'segment_types', id, segment_name, name_ar, sort_order, is_active FROM lkp.segment_types
UNION ALL SELECT 'enrollment_statuses', id, status_name, name_ar, sort_order, true FROM lkp.enrollment_statuses
UNION ALL SELECT 'round_statuses', id, status_name, name_ar, id, true FROM lkp.round_statuses
UNION ALL SELECT 'cash_flow_types', id, flow_name, name_ar, id, true FROM lkp.cash_flow_types
UNION ALL SELECT 'payment_methods', id, method_name, name_ar, sort_order, is_active FROM lkp.payment_methods
UNION ALL SELECT 'person_roles', id, role_name, name_ar, id, is_active FROM lkp.person_roles
UNION ALL SELECT 'user_levels', id, level_name, name_ar, id, true FROM lkp.user_levels
UNION ALL SELECT 'attendance_statuses', id, status_name, name_ar, id, true FROM lkp.attendance_statuses
UNION ALL SELECT 'attachment_types', id, type_name, name_ar, id, is_active FROM lkp.attachment_types
UNION ALL SELECT 'departments', id, department_name, name_ar, id, true FROM lkp.departments
UNION ALL SELECT 'session_statuses', id, status_name, name_ar, id, true FROM lkp.session_statuses
UNION ALL SELECT 'emergency_flags', id, flag_name, name_ar, id, true FROM lkp.emergency_flags
UNION ALL SELECT 'counselling_formats', id, format_name, name_ar, sort_order, is_active FROM lkp.counselling_formats
UNION ALL SELECT 'age_groups', id, age_group_name, name_ar, sort_order, is_active FROM lkp.age_groups
UNION ALL SELECT 'delivery_modes', id, mode_name, name_ar, sort_order, is_active FROM lkp.delivery_modes
UNION ALL SELECT 'referral_sources', id, source_name, name_ar, sort_order, is_active FROM lkp.referral_sources
) x
WHERE (SELECT sst.fn_current_staff_id()) IS NOT NULL;

CREATE OR REPLACE VIEW api.app_settings AS
SELECT setting_key, setting_value, description FROM lkp.app_settings
WHERE (SELECT sst.fn_current_staff_id()) IS NOT NULL;

-- Names of active staff (for the "responsible" dropdown) - no other staff data
CREATE OR REPLACE VIEW api.staff_names AS
SELECT id AS staff_id, full_name FROM sst.support_team
WHERE is_active AND NOT is_system_account AND (SELECT sst.fn_current_staff_id()) IS NOT NULL;

CREATE OR REPLACE VIEW api.person_directory AS
SELECT * FROM prg.vw_person_directory WHERE (SELECT sst.fn_current_staff_id()) IS NOT NULL;

CREATE OR REPLACE VIEW api.category_paths AS
SELECT * FROM fin.vw_category_paths WHERE (SELECT sst.fn_current_staff_id()) IS NOT NULL;

-- Attachments: each user sees the files of the areas they may open
CREATE OR REPLACE VIEW api.attachments AS
SELECT a.id AS attachment_id, a.attachment_type_id, t.type_name, t.name_ar AS type_name_ar, a.file_name, a.storage_path, a.description,
       a.person_id, a.enrollment_id, a.round_id, a.ledger_entry_id, a.counselling_booking_id, a.created_at, s.full_name AS added_by
FROM prg.attachments a
JOIN lkp.attachment_types t ON t.id = a.attachment_type_id
LEFT JOIN sst.support_team s ON s.id = a.created_by_id
LEFT JOIN fin.ledger_entries l ON l.id = a.ledger_entry_id
WHERE a.is_active
  AND CASE WHEN a.counselling_booking_id IS NOT NULL OR l.department_id = 2 THEN (SELECT sst.fn_i_can_any(ARRAY['Counselling', 'Manager']))
           WHEN a.enrollment_id IS NOT NULL OR a.round_id IS NOT NULL OR l.department_id = 1 THEN (SELECT sst.fn_i_can_any(ARRAY['Service', 'Manager']))
           WHEN l.department_id = 3 THEN (SELECT sst.fn_i_can('Manager'))
           ELSE (SELECT sst.fn_current_staff_id()) IS NOT NULL END;

-- Service part (and managers) --------------------------------------------------------------------------
CREATE OR REPLACE VIEW api.person_profile AS
SELECT * FROM prg.vw_person_profile WHERE (SELECT sst.fn_i_can_any(ARRAY['Service', 'Manager']));

CREATE OR REPLACE VIEW api.round_summary AS
SELECT * FROM prg.vw_round_summary WHERE (SELECT sst.fn_i_can_any(ARRAY['Service', 'Manager']));

CREATE OR REPLACE VIEW api.content_summary AS
SELECT * FROM prg.vw_content_summary WHERE (SELECT sst.fn_i_can_any(ARRAY['Service', 'Manager']));

CREATE OR REPLACE VIEW api.enrollment_balances AS
SELECT * FROM fin.vw_enrollment_balances WHERE (SELECT sst.fn_i_can_any(ARRAY['Service', 'Manager']));

CREATE OR REPLACE VIEW api.enrollment_status_history AS
SELECT h.id, h.enrollment_id, h.from_status_id, f.status_name AS from_status, h.to_status_id, t.status_name AS to_status,
       h.changed_at, s.full_name AS changed_by, h.reason
FROM prg.enrollment_status_history h
LEFT JOIN lkp.enrollment_statuses f ON f.id = h.from_status_id
JOIN lkp.enrollment_statuses t ON t.id = h.to_status_id
LEFT JOIN sst.support_team s ON s.id = h.changed_by_id
WHERE (SELECT sst.fn_i_can_any(ARRAY['Service', 'Manager']));

CREATE OR REPLACE VIEW api.lectures AS
SELECT x.id AS lecture_id, x.round_id, x.session_number, x.session_date, x.start_time, x.end_time, x.topic,
       x.instructor_person_id, p.full_name AS instructor_name, x.is_cancelled
FROM prg.sessions x LEFT JOIN prg.persons p ON p.id = x.instructor_person_id
WHERE (SELECT sst.fn_i_can_any(ARRAY['Service', 'Manager']));

CREATE OR REPLACE VIEW api.attendance AS
SELECT a.id, a.session_id AS lecture_id, a.enrollment_id, a.round_id, a.attendance_status_id, st.status_name, st.name_ar AS status_name_ar, a.notes
FROM prg.attendance a JOIN lkp.attendance_statuses st ON st.id = a.attendance_status_id
WHERE (SELECT sst.fn_i_can_any(ARRAY['Service', 'Manager']));

CREATE OR REPLACE VIEW api.attendance_summary AS
SELECT * FROM prg.vw_attendance_summary WHERE (SELECT sst.fn_i_can_any(ARRAY['Service', 'Manager']));

CREATE OR REPLACE VIEW api.open_form_choices AS
SELECT * FROM prg.vw_open_form_choices WHERE (SELECT sst.fn_i_can_any(ARRAY['Service', 'Manager']));

CREATE OR REPLACE VIEW api.form_submissions AS
SELECT * FROM stg.vw_form_submission_monitor WHERE (SELECT sst.fn_i_can_any(ARRAY['Service', 'Manager']));

CREATE OR REPLACE VIEW api.cash_book_service AS
SELECT * FROM fin.vw_cash_book_service WHERE (SELECT sst.fn_i_can_any(ARRAY['Service', 'Manager']));

-- Counselling part (and managers) ----------------------------------------------------------------------
CREATE OR REPLACE VIEW api.counsellors AS
SELECT * FROM cns.vw_counsellors WHERE (SELECT sst.fn_i_can_any(ARRAY['Counselling', 'Manager']));

CREATE OR REPLACE VIEW api.session_balances AS
SELECT * FROM cns.vw_session_balances WHERE (SELECT sst.fn_i_can_any(ARRAY['Counselling', 'Manager']));

CREATE OR REPLACE VIEW api.session_participants AS
SELECT * FROM cns.vw_session_participants WHERE (SELECT sst.fn_i_can_any(ARRAY['Counselling', 'Manager']));

CREATE OR REPLACE VIEW api.counselling_profiles AS
SELECT * FROM cns.vw_counselling_profile WHERE (SELECT sst.fn_i_can_any(ARRAY['Counselling', 'Manager']));

CREATE OR REPLACE VIEW api.profile_details AS          -- RESTRICTED text: Counselling part + managers only
SELECT * FROM cns.vw_profile_details WHERE (SELECT sst.fn_i_can_any(ARRAY['Counselling', 'Manager']));

CREATE OR REPLACE VIEW api.profile_events AS
SELECT * FROM cns.vw_profile_events WHERE (SELECT sst.fn_i_can_any(ARRAY['Counselling', 'Manager']));

CREATE OR REPLACE VIEW api.cash_book_counselling AS
SELECT * FROM fin.vw_cash_book_counselling WHERE (SELECT sst.fn_i_can_any(ARRAY['Counselling', 'Manager']));

-- Discount requests: each part sees its own department; managers see all
CREATE OR REPLACE VIEW api.discount_requests AS
SELECT * FROM fin.vw_discount_requests
WHERE (SELECT sst.fn_i_can('Manager'))
   OR (department_id = 1 AND (SELECT sst.fn_i_can('Service')))
   OR (department_id = 2 AND (SELECT sst.fn_i_can('Counselling')));

-- Managers only ----------------------------------------------------------------------------------------
CREATE OR REPLACE VIEW api.staff_list AS
SELECT * FROM sst.vw_staff_list WHERE NOT is_system_account AND (SELECT sst.fn_i_can('Manager'));

CREATE OR REPLACE VIEW api.person_sensitive AS
SELECT * FROM prg.vw_person_sensitive WHERE (SELECT sst.fn_i_can('Manager'));

CREATE OR REPLACE VIEW api.person_history_combined AS
SELECT * FROM prg.vw_person_history_combined WHERE (SELECT sst.fn_i_can('Manager'));

CREATE OR REPLACE VIEW api.enrollment_funnel AS
SELECT * FROM prg.vw_enrollment_funnel WHERE (SELECT sst.fn_i_can('Manager'));

CREATE OR REPLACE VIEW api.categories AS
SELECT c.*, p.category_name AS parent_name FROM fin.categories c LEFT JOIN fin.categories p ON p.id = c.parent_id
WHERE (SELECT sst.fn_i_can('Manager'));

CREATE OR REPLACE VIEW api.ledger AS
SELECT * FROM fin.vw_ledger WHERE (SELECT sst.fn_i_can('Manager'));

CREATE OR REPLACE VIEW api.cash_book AS
SELECT * FROM fin.vw_cash_book WHERE (SELECT sst.fn_i_can('Manager'));

CREATE OR REPLACE VIEW api.department_cash_book AS
SELECT * FROM fin.vw_department_cash_book WHERE (SELECT sst.fn_i_can('Manager'));

CREATE OR REPLACE VIEW api.balances AS
SELECT * FROM fin.vw_balances WHERE (SELECT sst.fn_i_can('Manager'));

CREATE OR REPLACE VIEW api.opening_balances AS
SELECT o.payment_method_id, pm.method_name, o.opening_balance, o.as_of_date, o.modified_at
FROM fin.opening_balances o JOIN lkp.payment_methods pm ON pm.id = o.payment_method_id
WHERE (SELECT sst.fn_i_can('Manager'));

CREATE OR REPLACE VIEW api.income_by_department AS
SELECT * FROM fin.vw_income_by_department WHERE (SELECT sst.fn_i_can('Manager'));

CREATE OR REPLACE VIEW api.round_profitability AS
SELECT * FROM fin.vw_round_profitability WHERE (SELECT sst.fn_i_can('Manager'));

CREATE OR REPLACE VIEW api.counsellor_terms AS
SELECT * FROM cns.vw_counsellor_terms WHERE (SELECT sst.fn_i_can('Manager'));

CREATE OR REPLACE VIEW api.counsellor_monthly_summary AS
SELECT * FROM cns.vw_counsellor_monthly_summary WHERE (SELECT sst.fn_i_can('Manager'));

CREATE OR REPLACE VIEW api.counselling_kpis AS
SELECT * FROM cns.vw_counselling_kpis WHERE (SELECT sst.fn_i_can('Manager'));

CREATE OR REPLACE VIEW api.counsellor_payouts AS
SELECT * FROM cns.vw_counsellor_payouts WHERE (SELECT sst.fn_i_can('Manager'));

CREATE OR REPLACE VIEW api.change_history AS
SELECT * FROM logs.vw_change_history WHERE (SELECT sst.fn_i_can('Manager'));

CREATE OR REPLACE VIEW api.activity_log AS
SELECT a.*, s.full_name AS staff_name FROM logs.activity_log a LEFT JOIN sst.support_team s ON s.id = a.staff_id
WHERE (SELECT sst.fn_i_can('Manager'));

-- The public (not signed in): ONLY the open courses of the request form ---------------------------------
CREATE OR REPLACE VIEW api.public_open_choices AS
SELECT round_id, choice_label, content_name, content_type, start_date, price FROM stg.fn_open_choices();

-- =====================================================================================================
-- 2. DO: api functions for signed-in staff, made automatically from the rules.
--    Each one: finds the signed-in staff member -> calls the rule with p_by -> returns its {ok, code, msg}.
--    An unexpected database error is returned as {ok:false, code:"error"} (nothing is half-saved) and logged.
-- =====================================================================================================
CREATE TABLE lkp.api_map (api_name text PRIMARY KEY, rule_name text NOT NULL);
INSERT INTO lkp.api_map (api_name, rule_name) VALUES
    ('sign_in_check',                  'sst.sign_in_check'),
    ('password_changed',               'sst.password_changed'),
    ('staff_update',                   'sst.update_staff'),
    ('person_create',                  'prg.create_person'),
    ('person_update',                  'prg.update_person'),
    ('person_assign_role',             'prg.assign_role'),
    ('content_create',                 'prg.create_content'),
    ('content_update',                 'prg.update_content'),
    ('round_create',                   'prg.create_round'),
    ('round_update',                   'prg.update_round'),
    ('course_create_with_first_round', 'prg.create_course_with_first_round'),
    ('enrollment_create',              'prg.create_enrollment'),
    ('enrollment_change_status',       'prg.change_enrollment_status'),
    ('lectures_generate',              'prg.generate_sessions'),
    ('attendance_record',              'prg.record_attendance'),
    ('attachment_add',                 'prg.add_attachment'),
    ('category_create',                'fin.create_category'),
    ('category_update',                'fin.update_category'),
    ('ledger_create',                  'fin.create_ledger_entry'),
    ('ledger_void',                    'fin.void_ledger_entry'),
    ('discount_request',               'fin.request_discount'),
    ('discount_decide',                'fin.decide_discount_request'),
    ('opening_balance_set',            'fin.set_opening_balance'),
    -- The counselling writes are not mapped here: the counselling module calls the centre's own rules
    -- (booking.create_booking, finance.record_payment, finance.record_counselor_settlement ...) through
    -- the api functions in migration 30, so a session is written in exactly one place.
    ('submission_retry',               'stg.retry_submission'),
    ('submission_dismiss',             'stg.dismiss_submission'),
    ('submissions_process_pending',    'stg.process_pending_submissions'),
    ('activity_log',                   'logs.log_activity'),
    ('activity_purge',                 'logs.purge_activity_log');

DO $gen$
DECLARE m record; v_oid oid; v_args text; v_call text; v_names text[]; v_modes text[]; i integer;
BEGIN
    FOR m IN SELECT * FROM lkp.api_map ORDER BY api_name LOOP
        v_oid := to_regproc(m.rule_name)::oid;
        IF v_oid IS NULL THEN RAISE EXCEPTION 'api_map: rule % not found', m.rule_name; END IF;
        SELECT proargnames INTO v_names FROM pg_proc WHERE oid = v_oid;
        IF v_names[array_upper(v_names, 1)] <> 'p_by' THEN RAISE EXCEPTION 'api_map: % must end with p_by', m.rule_name; END IF;

        -- the wrapper's parameters = the rule's parameters without the last one (p_by)
        v_args := regexp_replace(pg_get_function_arguments(v_oid), ',?\s*p_by integer( DEFAULT [^,]+)?$', '');
        v_call := '';
        FOR i IN 1 .. array_upper(v_names, 1) - 1 LOOP
            v_call := v_call || format('%1$I => %1$I, ', v_names[i]);
        END LOOP;

        EXECUTE format($f$
            CREATE FUNCTION api.%1$I(%2$s) RETURNS jsonb
            LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = '' AS $body$
            DECLARE v_me integer := sst.fn_current_staff_id(); v_msg text;
            BEGIN
                IF v_me IS NULL THEN
                    RETURN lkp.fn_fail('sign_in_again', 'Please sign in again (unknown or disabled user).');
                END IF;
                RETURN %3$s(%4$sp_by => v_me);
            EXCEPTION WHEN OTHERS THEN
                v_msg := SQLERRM;
                INSERT INTO logs.activity_log (staff_id, app_name, action_name, is_success, error_message)
                VALUES (v_me, 'api', %5$L, false, left(v_msg, 1000));
                RETURN lkp.fn_fail(CASE SQLSTATE WHEN '23505' THEN 'duplicate' WHEN '23514' THEN 'rule_broken' ELSE 'error' END, v_msg);
            END $body$;$f$,
            m.api_name, v_args, m.rule_name, v_call, m.api_name);
    END LOOP;
END $gen$;

-- Booking (written by hand: the internal "reschedule" parameter is not offered to the website)
CREATE OR REPLACE FUNCTION api.session_book(
    p_client_person_id      integer,
    p_counsellor_person_id  integer,
    p_start_at              timestamp,
    p_format_id             integer,
    p_age_group_id          integer,
    p_mode_id               integer,
    p_other_participant_ids integer[] DEFAULT NULL,
    p_duration_minutes      integer   DEFAULT NULL,
    p_referral_source_id    integer   DEFAULT NULL,
    p_booking_notes         text      DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_me integer := sst.fn_current_staff_id();
BEGIN
    IF v_me IS NULL THEN RETURN lkp.fn_fail('sign_in_again', 'Please sign in again (unknown or disabled user).'); END IF;
    RETURN cns.book_session(p_client_person_id, p_counsellor_person_id, p_start_at, p_format_id, p_age_group_id, p_mode_id,
                            p_other_participant_ids, p_duration_minutes, p_referral_source_id, p_booking_notes, NULL, v_me);
EXCEPTION WHEN OTHERS THEN
    RETURN lkp.fn_fail(CASE SQLSTATE WHEN '23505' THEN 'duplicate' WHEN '23514' THEN 'rule_broken' ELSE 'error' END, SQLERRM);
END $$;

-- New user, step 1 (manager, signed in): check everything, save nothing. Returns the login e-mail to create.
CREATE OR REPLACE FUNCTION api.staff_check_new(
    p_full_name               text,
    p_username                text,
    p_user_level_id           integer,
    p_email                   text    DEFAULT NULL,
    p_can_use_service_app     boolean DEFAULT NULL,
    p_can_use_counselling_app boolean DEFAULT NULL,
    p_person_id               integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_me integer := sst.fn_current_staff_id();
BEGIN
    IF v_me IS NULL THEN RETURN lkp.fn_fail('sign_in_again', 'Please sign in again (unknown or disabled user).'); END IF;
    RETURN sst.create_staff(p_full_name, p_username, p_user_level_id, p_email, p_can_use_service_app, p_can_use_counselling_app,
                            p_person_id, NULL, v_me);
END $$;

-- Password reset, step 1 (manager, signed in): returns the login id the server part must change
CREATE OR REPLACE FUNCTION api.staff_reset_password_check(p_staff_id integer)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_me integer := sst.fn_current_staff_id();
BEGIN
    IF v_me IS NULL THEN RETURN lkp.fn_fail('sign_in_again', 'Please sign in again (unknown or disabled user).'); END IF;
    RETURN sst.reset_password(p_staff_id, false, v_me);
END $$;

-- =====================================================================================================
-- 3. SERVER PART ONLY (service_role). The server part has already checked who asked.
-- =====================================================================================================

-- New user, step 2: after the server created the Supabase login. p_by NULL = the very first manager of a new customer.
CREATE OR REPLACE FUNCTION api.server_staff_create(
    p_by                      integer,
    p_auth_user_id            uuid,
    p_full_name               text,
    p_username                text,
    p_user_level_id           integer,
    p_email                   text    DEFAULT NULL,
    p_can_use_service_app     boolean DEFAULT NULL,
    p_can_use_counselling_app boolean DEFAULT NULL,
    p_person_id               integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
    IF p_auth_user_id IS NULL THEN RETURN lkp.fn_fail('login_required', 'The login account id is required.'); END IF;
    RETURN sst.create_staff(p_full_name, p_username, p_user_level_id, p_email, p_can_use_service_app, p_can_use_counselling_app,
                            p_person_id, p_auth_user_id, p_by);
END $$;

-- The server part needs the staff id of the manager who called it
CREATE OR REPLACE FUNCTION api.server_staff_id_of(p_auth_user_id uuid) RETURNS integer
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
    SELECT id FROM sst.support_team WHERE auth_user_id = p_auth_user_id AND is_active AND NOT is_system_account
$$;

-- Password reset, step 2: after the server changed the password in Supabase
CREATE OR REPLACE FUNCTION api.server_staff_reset_password_done(p_staff_id integer, p_by integer)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
    RETURN sst.reset_password(p_staff_id, true, p_by);
END $$;

-- The public request form, after the robot check
CREATE OR REPLACE FUNCTION api.server_form_submit(
    p_response_id              text,
    p_round_id                 integer,
    p_applicant_name           text,
    p_applicant_mobile         text,
    p_applicant_email          text    DEFAULT NULL,
    p_applicant_birth_date     date    DEFAULT NULL,
    p_applicant_gender         text    DEFAULT NULL,
    p_applicant_address        text    DEFAULT NULL,
    p_participant_is_dependent boolean DEFAULT false,
    p_participant_name         text    DEFAULT NULL,
    p_participant_birth_date   date    DEFAULT NULL,
    p_participant_gender       text    DEFAULT NULL,
    p_is_member                boolean DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
    RETURN stg.receive_form_submission(p_response_id, p_round_id, p_applicant_name, p_applicant_mobile, p_applicant_email,
                                       p_applicant_birth_date, p_applicant_gender, p_applicant_address, p_participant_is_dependent,
                                       p_participant_name, p_participant_birth_date, p_participant_gender, p_is_member, 'web');
EXCEPTION WHEN OTHERS THEN
    RETURN lkp.fn_fail('error', 'Sorry, something went wrong. Please try again.');
END $$;

-- =====================================================================================================
-- 4. PERMISSIONS
-- =====================================================================================================

-- Functions: PostgreSQL lets everybody run new functions by default -> close that everywhere, then open one by one.
ALTER DEFAULT PRIVILEGES REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA lkp, sst, prg, cns, fin, stg, logs, api FROM PUBLIC;
REVOKE ALL ON SCHEMA lkp, sst, prg, cns, fin, stg, logs FROM anon, authenticated, service_role;
REVOKE ALL ON ALL TABLES IN SCHEMA lkp, sst, prg, cns, fin, stg, logs FROM anon, authenticated, service_role;
REVOKE ALL ON SCHEMA api FROM PUBLIC;
REVOKE ALL ON ALL TABLES IN SCHEMA api FROM PUBLIC, anon, authenticated, service_role;

GRANT USAGE ON SCHEMA api TO anon, authenticated, service_role;

-- Functions used INSIDE the api views run with the reader's rights, so the reader must be allowed to run them.
-- Only these read-only helpers are opened (the schemas themselves are not reachable from the website:
-- the website reaches only "api", the tables have no grants and Row Level Security without any policy).
ALTER FUNCTION lkp.fn_now()                 SECURITY DEFINER;
ALTER FUNCTION lkp.fn_today()               SECURITY DEFINER;
ALTER FUNCTION lkp.fn_age_years(date, date) SECURITY DEFINER;
ALTER FUNCTION stg.fn_open_choices()        SECURITY DEFINER;
GRANT USAGE ON SCHEMA lkp, sst, stg TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION lkp.fn_now(), lkp.fn_today(), lkp.fn_age_years(date, date), stg.fn_open_choices(),
                          sst.fn_current_staff_id(), sst.fn_i_can(text), sst.fn_i_can_any(text[])
      TO anon, authenticated, service_role;

-- Signed-in staff: every api view and every api function, except the server ones and the public list
DO $$
DECLARE r record;
BEGIN
    FOR r IN SELECT c.relname FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
             WHERE n.nspname = 'api' AND c.relkind = 'v' AND c.relname <> 'public_open_choices' LOOP
        EXECUTE format('GRANT SELECT ON api.%I TO authenticated', r.relname);
    END LOOP;
    FOR r IN SELECT p.oid::regprocedure AS sig, p.proname FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
             WHERE n.nspname = 'api' LOOP
        IF r.proname LIKE 'server\_%' THEN
            EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO service_role', r.sig);
        ELSE
            EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', r.sig);
        END IF;
    END LOOP;
END $$;

-- The public: only the open courses list
GRANT SELECT ON api.public_open_choices TO anon, authenticated, service_role;

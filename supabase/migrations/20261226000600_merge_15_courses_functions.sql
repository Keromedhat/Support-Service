-- =====================================================================================================
-- SUPPORT SERVICE + COUNSELLING  |  migration 2: helper functions + the 32 reporting views
-- These views live in the PRIVATE schemas. The website reads them only through the api schema,
-- which checks who is signed in (migration 3+).
-- =====================================================================================================

-- =====================================================================================================
-- 1. HELPER FUNCTIONS
-- =====================================================================================================

-- 1.1 Mobile number normalizer: any typing style (Arabic or Latin digits, spaces, dashes, +, 00 ...)
--     -> digits only including the country code, e.g. '0101 234 5678' -> '201012345678'. NULL if it cannot be valid.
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

-- 1.2 Who is signed in? The staff id of the current Supabase user (NULL when not signed in / unknown / disabled).
CREATE OR REPLACE FUNCTION sst.fn_current_staff_id() RETURNS integer
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
    SELECT s.id FROM sst.support_team s
    WHERE s.auth_user_id = auth.uid() AND s.is_active AND NOT s.is_system_account
$$;

-- 1.3 Access check used by every rule. p_app: 'Any' | 'Service' | 'Counselling' | 'Manager'
CREATE OR REPLACE FUNCTION sst.fn_has_access(p_staff_id integer, p_app text) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
    SELECT coalesce((
        SELECT CASE p_app
                   WHEN 'Any'         THEN true
                   WHEN 'Service'     THEN s.can_use_service_app
                   WHEN 'Counselling' THEN s.can_use_counselling_app
                   WHEN 'Manager'     THEN s.user_level_id = 1 AND NOT s.is_system_account
                   ELSE false END
        FROM sst.support_team s WHERE s.id = p_staff_id AND s.is_active), false)
$$;

-- Short form for the signed-in user.
CREATE OR REPLACE FUNCTION sst.fn_i_can(p_app text) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
    SELECT sst.fn_has_access(sst.fn_current_staff_id(), p_app)
$$;

-- 1.4 Gap-safe code counter: call it inside the caller's transaction (the row lock serializes creators).
CREATE OR REPLACE FUNCTION lkp.fn_next_number(p_counter text) RETURNS integer
LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v integer;
BEGIN
    INSERT INTO lkp.code_counters (counter_name, last_value) VALUES (p_counter, 1)
    ON CONFLICT (counter_name) DO UPDATE SET last_value = lkp.code_counters.last_value + 1
    RETURNING last_value INTO v;
    RETURN v;
END $$;

-- 1.5 Age in whole years on a date
CREATE OR REPLACE FUNCTION lkp.fn_age_years(p_birth date, p_on date) RETURNS integer
LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
    SELECT CASE WHEN p_birth IS NULL THEN NULL ELSE extract(year FROM age(p_on, p_birth))::integer END
$$;

-- 1.6 "Who did it" columns are filled automatically with the signed-in staff member.
CREATE OR REPLACE FUNCTION lkp.trg_stamp() RETURNS trigger
LANGUAGE plpgsql SET search_path = '' AS $$
DECLARE me integer := sst.fn_current_staff_id();
BEGIN
    IF TG_OP = 'INSERT' THEN
        IF to_jsonb(NEW) ? 'created_by_id' AND (to_jsonb(NEW) ->> 'created_by_id') IS NULL AND me IS NOT NULL THEN
            NEW := jsonb_populate_record(NEW, jsonb_build_object('created_by_id', me));
        END IF;
    ELSE
        IF to_jsonb(NEW) ? 'modified_at' THEN
            NEW := jsonb_populate_record(NEW, jsonb_build_object('modified_at', lkp.fn_now()));
        END IF;
        IF to_jsonb(NEW) ? 'modified_by_id' AND me IS NOT NULL
           AND (to_jsonb(NEW) ->> 'modified_by_id') IS NOT DISTINCT FROM (to_jsonb(OLD) ->> 'modified_by_id') THEN
            NEW := jsonb_populate_record(NEW, jsonb_build_object('modified_by_id', me));
        END IF;
    END IF;
    RETURN NEW;
END $$;

DO $$
DECLARE r record;
BEGIN
    FOR r IN
        SELECT c.table_schema, c.table_name
        FROM information_schema.columns c
        JOIN information_schema.tables t ON t.table_schema = c.table_schema AND t.table_name = c.table_name AND t.table_type = 'BASE TABLE'
        WHERE c.table_schema IN ('sst', 'prg', 'cns', 'fin') AND c.column_name IN ('created_by_id', 'modified_by_id')
        GROUP BY c.table_schema, c.table_name
    LOOP
        EXECUTE format('CREATE TRIGGER trg_00_stamp BEFORE INSERT OR UPDATE ON %I.%I FOR EACH ROW EXECUTE FUNCTION lkp.trg_stamp()',
                       r.table_schema, r.table_name);
    END LOOP;
END $$;

-- =====================================================================================================
-- 2. VIEWS
-- =====================================================================================================

-- 2.1 One row per enrollment with its money position. PAYMENT STATUS IS CALCULATED HERE, never stored.
CREATE OR REPLACE VIEW fin.vw_enrollment_balances AS
SELECT  e.id               AS enrollment_id,
        e.person_id,
        p.person_code,
        p.full_name,
        p.is_dependent,
        e.round_id,
        c.content_code,
        c.content_name,
        ct.type_name       AS content_type,
        r.round_number,
        r.start_date,
        r.end_date,
        e.status_id,
        es.status_name     AS enrollment_status,
        e.applied_at,
        e.confirmed_at,
        e.completed_at,
        e.cancelled_at,
        e.agreed_price,
        e.discount_amount,
        e.discount_reason,
        e.net_price,
        coalesce(l.total_paid, 0)     AS total_paid,
        coalesce(l.total_refunded, 0) AS total_refunded,
        n.net_paid,
        e.net_price - n.net_paid      AS balance_due,
        CASE
            WHEN e.status_id = 5 AND n.net_paid > 0                     THEN 'Refund Due'
            WHEN n.net_paid <= 0 AND coalesce(l.total_refunded, 0) > 0  THEN 'Refunded'
            WHEN n.net_paid > e.net_price                               THEN 'Overpaid'
            WHEN e.net_price = 0                                        THEN 'Free'
            WHEN n.net_paid <= 0                                        THEN 'Not Paid'
            WHEN n.net_paid < e.net_price                               THEN 'Partially Paid'
            ELSE 'Fully Paid'
        END AS payment_status
FROM prg.enrollments e
JOIN prg.persons             p  ON p.id  = e.person_id
JOIN prg.rounds              r  ON r.id  = e.round_id
JOIN prg.content             c  ON c.id  = r.content_id
JOIN lkp.content_types       ct ON ct.id = c.content_type_id
JOIN lkp.enrollment_statuses es ON es.id = e.status_id
LEFT JOIN LATERAL (SELECT sum(x.amount) FILTER (WHERE x.cash_flow_type_id = 1) AS total_paid,
                          sum(x.amount) FILTER (WHERE x.cash_flow_type_id = 2) AS total_refunded
                   FROM fin.ledger_entries x
                   WHERE x.enrollment_id = e.id AND NOT x.is_voided) l ON true
CROSS JOIN LATERAL (SELECT coalesce(l.total_paid, 0) - coalesce(l.total_refunded, 0) AS net_paid) n
WHERE e.is_active;

-- 2.2 Category tree flattened: one row per level-3 row with its complete path
CREATE OR REPLACE VIEW fin.vw_category_paths AS
SELECT  c3.id  AS category_id,
        c3.cash_flow_type_id,
        c0.id  AS level0_id, c0.category_name AS level0_name,
        c1.id  AS level1_id, c1.category_name AS level1_name,
        c2.id  AS level2_id, c2.category_name AS level2_name,
        c3.id  AS level3_id, c3.category_name AS level3_name,
        c0.category_name || ' > ' || c1.category_name || ' > ' || c2.category_name || ' > ' || c3.category_name AS full_path,
        c3.content_id,
        c3.linked_person_id,
        c2.auto_fill_counsellors AS is_counsellor_row,
        (c0.is_active AND c1.is_active AND c2.is_active AND c3.is_active) AS is_selectable
FROM fin.categories c3
JOIN fin.categories c2 ON c2.id = c3.parent_id
JOIN fin.categories c1 ON c1.id = c2.parent_id
JOIN fin.categories c0 ON c0.id = c1.parent_id
WHERE c3.level_no = 3;

-- 2.3 The full cash book with readable labels, ALL departments (managers / reports). Voided rows included.
CREATE OR REPLACE VIEW fin.vw_ledger AS
SELECT  l.id AS ledger_entry_id,
        l.entry_date,
        extract(year  FROM l.entry_date)::integer AS entry_year,
        extract(month FROM l.entry_date)::integer AS entry_month,
        l.department_id,
        d.department_name  AS department,
        f.flow_name        AS cash_flow,
        l.cash_flow_type_id,
        l.amount,
        l.amount * f.sign_factor AS signed_amount,
        cp.level0_name, cp.level1_name, cp.level2_name, cp.level3_name, cp.full_path,
        l.category_id,
        l.payment_method_id,
        pm.method_name     AS payment_method,
        l.receipt_number,
        l.counterparty_name,
        l.counterparty_person_id,
        l.responsible_staff_id,
        st.full_name       AS responsible_staff,
        l.round_id,
        c.content_name,
        r.round_number,
        l.enrollment_id,
        l.counselling_booking_id,
        sg.segment_name    AS segment,
        l.notes,
        l.is_voided,
        l.void_reason,
        l.created_at,
        cb.full_name       AS created_by
FROM fin.ledger_entries l
JOIN lkp.departments       d  ON d.id  = l.department_id
JOIN lkp.cash_flow_types   f  ON f.id  = l.cash_flow_type_id
JOIN lkp.payment_methods   pm ON pm.id = l.payment_method_id
JOIN sst.support_team      st ON st.id = l.responsible_staff_id
JOIN fin.vw_category_paths cp ON cp.category_id = l.category_id
LEFT JOIN sst.support_team cb ON cb.id = l.created_by_id
LEFT JOIN prg.rounds       r  ON r.id  = l.round_id
LEFT JOIN prg.content      c  ON c.id  = r.content_id
LEFT JOIN lkp.segment_types sg ON sg.id = l.segment_id;

-- 2.4 Cash book with running balance, per payment method and overall (voided rows excluded) - managers
CREATE OR REPLACE VIEW fin.vw_cash_book AS
SELECT  l.id AS ledger_entry_id,
        l.entry_date,
        l.department_id,
        d.department_name AS department,
        l.payment_method_id,
        pm.method_name    AS payment_method,
        f.flow_name       AS cash_flow,
        l.amount,
        l.amount * f.sign_factor AS signed_amount,
        l.receipt_number,
        l.counterparty_name,
        l.notes,
        coalesce(ob.opening_balance, 0)
          + sum(l.amount * f.sign_factor) OVER (PARTITION BY l.payment_method_id ORDER BY l.entry_date, l.id ROWS UNBOUNDED PRECEDING) AS running_balance_by_method,
        (SELECT coalesce(sum(o.opening_balance), 0) FROM fin.opening_balances o)
          + sum(l.amount * f.sign_factor) OVER (ORDER BY l.entry_date, l.id ROWS UNBOUNDED PRECEDING) AS running_balance_total
FROM fin.ledger_entries l
JOIN lkp.departments      d  ON d.id  = l.department_id
JOIN lkp.cash_flow_types  f  ON f.id  = l.cash_flow_type_id
JOIN lkp.payment_methods  pm ON pm.id = l.payment_method_id
LEFT JOIN fin.opening_balances ob ON ob.payment_method_id = l.payment_method_id
WHERE NOT l.is_voided;

-- 2.5 Closing balance per payment method - managers
CREATE OR REPLACE VIEW fin.vw_balances AS
SELECT  pm.id AS payment_method_id,
        pm.method_name AS payment_method,
        coalesce(ob.opening_balance, 0) AS opening_balance,
        coalesce(t.total_in, 0)         AS total_in,
        coalesce(t.total_out, 0)        AS total_out,
        coalesce(ob.opening_balance, 0) + coalesce(t.total_in, 0) - coalesce(t.total_out, 0) AS closing_balance,
        t.last_entry_date
FROM lkp.payment_methods pm
LEFT JOIN fin.opening_balances ob ON ob.payment_method_id = pm.id
LEFT JOIN LATERAL (SELECT sum(l.amount) FILTER (WHERE l.cash_flow_type_id = 1) AS total_in,
                          sum(l.amount) FILTER (WHERE l.cash_flow_type_id = 2) AS total_out,
                          max(l.entry_date) AS last_entry_date
                   FROM fin.ledger_entries l
                   WHERE l.payment_method_id = pm.id AND NOT l.is_voided) t ON true;

-- 2.6 Department cash book: every row with a running total per department (voided rows excluded)
CREATE OR REPLACE VIEW fin.vw_department_cash_book AS
SELECT  v.ledger_entry_id, v.entry_date, v.entry_year, v.entry_month, v.department_id, v.department,
        v.cash_flow, v.cash_flow_type_id, v.amount, v.signed_amount,
        v.level0_name, v.level1_name, v.level2_name, v.level3_name, v.full_path, v.category_id,
        v.payment_method_id, v.payment_method, v.receipt_number, v.counterparty_name, v.counterparty_person_id,
        v.responsible_staff, v.round_id, v.content_name, v.round_number, v.enrollment_id, v.counselling_booking_id,
        v.segment, v.notes, v.created_at, v.created_by,
        sum(v.signed_amount) OVER (PARTITION BY v.department_id ORDER BY v.entry_date, v.ledger_entry_id ROWS UNBOUNDED PRECEDING) AS running_net_by_department
FROM fin.vw_ledger v
WHERE NOT v.is_voided;

-- 2.7 / 2.8 The two department cash books (each part of the website sees ONLY its own department)
CREATE OR REPLACE VIEW fin.vw_cash_book_service     AS SELECT * FROM fin.vw_department_cash_book WHERE department_id = 1;
CREATE OR REPLACE VIEW fin.vw_cash_book_counselling AS SELECT * FROM fin.vw_department_cash_book WHERE department_id = 2;

-- 2.9 Income per department and month
CREATE OR REPLACE VIEW fin.vw_income_by_department AS
SELECT  extract(year  FROM l.entry_date)::integer AS entry_year,
        extract(month FROM l.entry_date)::integer AS entry_month,
        l.department_id,
        d.department_name AS department,
        sum(CASE WHEN l.cash_flow_type_id = 1 THEN l.amount ELSE 0 END)         AS cash_in,
        sum(CASE WHEN l.cash_flow_type_id = 2 THEN l.amount ELSE 0 END)         AS cash_out,
        sum(CASE WHEN l.cash_flow_type_id = 1 THEN l.amount ELSE -l.amount END) AS net_result
FROM fin.ledger_entries l
JOIN lkp.departments d ON d.id = l.department_id
WHERE NOT l.is_voided
GROUP BY 1, 2, l.department_id, d.department_name;

-- 2.10 Money per round (income, lecturer fees, rent ... tagged with the round) = profit per round
CREATE OR REPLACE VIEW fin.vw_round_profitability AS
SELECT  r.id AS round_id,
        c.content_code, c.content_name, r.round_number, r.start_date,
        coalesce(t.revenue, 0)  AS revenue,
        coalesce(t.expenses, 0) AS expenses,
        coalesce(t.revenue, 0) - coalesce(t.expenses, 0) AS net_result
FROM prg.rounds r
JOIN prg.content c ON c.id = r.content_id
LEFT JOIN LATERAL (SELECT sum(l.amount) FILTER (WHERE l.cash_flow_type_id = 1) AS revenue,
                          sum(l.amount) FILTER (WHERE l.cash_flow_type_id = 2) AS expenses
                   FROM fin.ledger_entries l
                   WHERE l.round_id = r.id AND NOT l.is_voided) t ON true;

-- 2.11 The tracker: per round, applied / confirmed / attending / graduated / cancelled + money + TOTAL HOURS
CREATE OR REPLACE VIEW prg.vw_round_summary AS
SELECT  r.id AS round_id,
        c.id AS content_id, c.content_code, c.content_name,
        c.content_type_id,
        ct.type_name   AS content_type,
        c.segment_id,
        sg.segment_name,
        r.round_number,
        r.round_status_id,
        rs.status_name AS round_status,
        r.leader_person_id,
        lp.full_name   AS leader_name,
        r.start_date, r.end_date, r.price, r.max_capacity,
        r.sessions_count,
        r.session_duration_minutes,
        round(r.sessions_count * r.session_duration_minutes / 60.0, 2) AS total_hours,
        r.form_choice_label,
        r.notes,
        coalesce(x.total_applications, 0) AS total_applications,
        coalesce(x.applied_count, 0)      AS applied_count,
        coalesce(x.confirmed_count, 0)    AS confirmed_count,
        coalesce(x.attending_count, 0)    AS attending_count,
        coalesce(x.graduated_count, 0)    AS graduated_count,
        coalesce(x.cancelled_count, 0)    AS cancelled_count,
        CASE WHEN r.max_capacity IS NULL THEN NULL
             ELSE r.max_capacity - (coalesce(x.confirmed_count, 0) + coalesce(x.attending_count, 0) + coalesce(x.graduated_count, 0)) END AS seats_left,
        coalesce(x.expected_revenue, 0)    AS expected_revenue,
        coalesce(x.total_collected, 0)     AS total_collected,
        coalesce(x.total_refunded, 0)      AS total_refunded,
        coalesce(x.outstanding_balance, 0) AS outstanding_balance,
        r.is_active,
        c.is_active AS content_is_active
FROM prg.rounds r
JOIN prg.content c         ON c.id  = r.content_id
JOIN lkp.content_types ct  ON ct.id = c.content_type_id
JOIN lkp.segment_types sg  ON sg.id = c.segment_id
JOIN lkp.round_statuses rs ON rs.id = r.round_status_id
LEFT JOIN prg.persons lp   ON lp.id = r.leader_person_id
LEFT JOIN LATERAL (SELECT count(*)                                              AS total_applications,
                          count(*) FILTER (WHERE b.status_id = 1)               AS applied_count,
                          count(*) FILTER (WHERE b.status_id = 2)               AS confirmed_count,
                          count(*) FILTER (WHERE b.status_id = 3)               AS attending_count,
                          count(*) FILTER (WHERE b.status_id = 4)               AS graduated_count,
                          count(*) FILTER (WHERE b.status_id = 5)               AS cancelled_count,
                          sum(b.net_price) FILTER (WHERE b.status_id <> 5)      AS expected_revenue,
                          sum(b.total_paid)                                     AS total_collected,
                          sum(b.total_refunded)                                 AS total_refunded,
                          sum(b.balance_due) FILTER (WHERE b.status_id <> 5)    AS outstanding_balance
                   FROM fin.vw_enrollment_balances b
                   WHERE b.round_id = r.id) x ON true;

-- 2.12 The tracker one level up: per course / seminar (all its rounds together)
CREATE OR REPLACE VIEW prg.vw_content_summary AS
SELECT  content_id, content_code, content_name, content_type, segment_name,
        count(*)                 AS rounds_count,
        sum(total_hours)         AS total_hours,
        sum(total_applications)  AS total_applications,
        sum(confirmed_count)     AS confirmed_count,
        sum(attending_count)     AS attending_count,
        sum(graduated_count)     AS graduated_count,
        sum(cancelled_count)     AS cancelled_count,
        sum(expected_revenue)    AS expected_revenue,
        sum(total_collected)     AS total_collected,
        sum(outstanding_balance) AS outstanding_balance
FROM prg.vw_round_summary
GROUP BY content_id, content_code, content_name, content_type, segment_name;

-- 2.13 Funnel per round, from the status history (someone who graduated also counts as applied / confirmed / attending)
CREATE OR REPLACE VIEW prg.vw_enrollment_funnel AS
SELECT  r.id AS round_id, c.content_code, c.content_name, r.round_number, r.start_date,
        count(e.id)                                   AS reached_applied,
        count(*) FILTER (WHERE h.max_reached >= 2)    AS reached_confirmed,
        count(*) FILTER (WHERE h.max_reached >= 3)    AS reached_attending,
        count(*) FILTER (WHERE h.max_reached >= 4)    AS reached_graduated,
        count(*) FILTER (WHERE e.status_id = 5)       AS cancelled
FROM prg.rounds r
JOIN prg.content c ON c.id = r.content_id
LEFT JOIN prg.enrollments e ON e.round_id = r.id AND e.is_active
LEFT JOIN LATERAL (SELECT max(x.to_status_id) FILTER (WHERE x.to_status_id BETWEEN 1 AND 4) AS max_reached
                   FROM prg.enrollment_status_history x WHERE x.enrollment_id = e.id) h ON true
GROUP BY r.id, c.content_code, c.content_name, r.round_number, r.start_date;

-- 2.14 Person directory: the person search of both parts (no national id, no history)
CREATE OR REPLACE VIEW prg.vw_person_directory AS
SELECT  p.id AS person_id,
        p.person_code,
        p.full_name,
        CASE WHEN p.is_dependent THEN 'Dependent' ELSE 'Adult' END AS person_type,
        p.is_dependent,
        p.guardian_person_id,
        g.person_code AS guardian_code,
        g.full_name   AS guardian_name,
        coalesce(p.mobile_e164, g.mobile_e164) AS contact_mobile,
        p.email,
        p.birth_date,
        lkp.fn_age_years(p.birth_date, lkp.fn_today()) AS age_years,
        p.gender,
        p.is_active,
        p.created_at
FROM prg.persons p
LEFT JOIN prg.persons g ON g.id = p.guardian_person_id;

-- 2.15 Person profile for the SERVICE part: courses only (counselling is NOT shown here)
CREATE OR REPLACE VIEW prg.vw_person_profile AS
SELECT  d.person_id, d.person_code, d.full_name, d.person_type, d.is_dependent, d.guardian_person_id, d.guardian_code, d.guardian_name,
        d.contact_mobile, d.email, d.birth_date, d.age_years, d.gender,
        p.address,
        roles.role_list,
        coalesce(a.total_enrollments, 0) AS total_enrollments,
        coalesce(a.graduated_count, 0)   AS graduated_count,
        coalesce(a.active_count, 0)      AS active_count,
        coalesce(a.cancelled_count, 0)   AS cancelled_count,
        coalesce(a.total_net_price, 0)   AS total_net_price,
        coalesce(a.total_net_paid, 0)    AS total_net_paid,
        coalesce(a.total_balance_due, 0) AS total_balance_due,
        a.first_applied,
        a.last_applied,
        d.is_active,
        p.created_at AS person_joined_at
FROM prg.vw_person_directory d
JOIN prg.persons p ON p.id = d.person_id
LEFT JOIN LATERAL (SELECT string_agg(r.role_name, ', ' ORDER BY r.role_name) AS role_list
                   FROM prg.person_roles pr JOIN lkp.person_roles r ON r.id = pr.role_id
                   WHERE pr.person_id = p.id) roles ON true
LEFT JOIN LATERAL (SELECT count(*)                                            AS total_enrollments,
                          count(*) FILTER (WHERE b.status_id = 4)             AS graduated_count,
                          count(*) FILTER (WHERE b.status_id IN (1, 2, 3))    AS active_count,
                          count(*) FILTER (WHERE b.status_id = 5)             AS cancelled_count,
                          sum(b.net_price) FILTER (WHERE b.status_id <> 5)    AS total_net_price,
                          sum(b.net_paid)                                     AS total_net_paid,
                          sum(b.balance_due) FILTER (WHERE b.status_id <> 5)  AS total_balance_due,
                          min(b.applied_at) AS first_applied,
                          max(b.applied_at) AS last_applied
                   FROM fin.vw_enrollment_balances b
                   WHERE b.person_id = p.id) a ON true;

-- 2.16 Attendance rate per enrollment
CREATE OR REPLACE VIEW prg.vw_attendance_summary AS
SELECT  e.id AS enrollment_id, e.person_id, p.person_code, p.full_name,
        e.round_id, c.content_name, r.round_number,
        t.total_sessions,
        coalesce(a.present_count, 0) AS present_count,
        coalesce(a.late_count, 0)    AS late_count,
        coalesce(a.absent_count, 0)  AS absent_count,
        coalesce(a.excused_count, 0) AS excused_count,
        CASE WHEN t.total_sessions = 0 THEN NULL
             ELSE round(100.0 * (coalesce(a.present_count, 0) + coalesce(a.late_count, 0)) / t.total_sessions, 1) END AS attendance_rate_pct
FROM prg.enrollments e
JOIN prg.persons p ON p.id = e.person_id
JOIN prg.rounds  r ON r.id = e.round_id
JOIN prg.content c ON c.id = r.content_id
CROSS JOIN LATERAL (SELECT count(*) AS total_sessions FROM prg.sessions s WHERE s.round_id = e.round_id AND NOT s.is_cancelled) t
LEFT JOIN LATERAL (SELECT count(*) FILTER (WHERE at.attendance_status_id = 1) AS present_count,
                          count(*) FILTER (WHERE at.attendance_status_id = 4) AS late_count,
                          count(*) FILTER (WHERE at.attendance_status_id = 2) AS absent_count,
                          count(*) FILTER (WHERE at.attendance_status_id = 3) AS excused_count
                   FROM prg.attendance at WHERE at.enrollment_id = e.id) a ON true
WHERE e.is_active AND e.status_id <> 5;

-- 2.17 Sensitive person fields (RESTRICTED - managers only)
CREATE OR REPLACE VIEW prg.vw_person_sensitive AS
SELECT id AS person_id, person_code, full_name, national_id, mobile_e164, address
FROM prg.persons;

-- 2.18 Open rounds and their text in the request form's service list
CREATE OR REPLACE VIEW prg.vw_open_form_choices AS
SELECT  r.id AS round_id, r.form_choice_label, c.content_code, c.content_name, r.round_number, rs.status_name AS round_status,
        r.start_date, r.price, s.seats_left
FROM prg.rounds r
JOIN prg.content c ON c.id = r.content_id
JOIN lkp.round_statuses rs ON rs.id = r.round_status_id
JOIN prg.vw_round_summary s ON s.round_id = r.id
WHERE r.is_active AND r.round_status_id IN (1, 2, 3);

-- 2.19 Form monitor: pending / failed form responses so nothing is silently lost
CREATE OR REPLACE VIEW stg.vw_form_submission_monitor AS
SELECT  f.id AS submission_id, f.form_id, f.response_id, f.service_choice, f.received_at, f.processing_status, f.attempt_count, f.error_message,
        f.applicant_name, f.participant_name, f.participant_is_dependent, f.is_member,
        f.round_id, c.content_name, r.round_number, f.enrollment_id
FROM stg.form_submissions f
LEFT JOIN prg.rounds  r ON r.id = f.round_id
LEFT JOIN prg.content c ON c.id = r.content_id;

-- 2.20 Staff list (no login data)
CREATE OR REPLACE VIEW sst.vw_staff_list AS
SELECT  s.id AS staff_id, s.user_code, s.username, s.full_name, s.email,
        s.user_level_id, ul.level_name AS user_level,
        s.can_use_service_app, s.can_use_counselling_app,
        s.must_change_password,
        s.last_login_at, s.password_changed_at,
        s.join_date, s.last_working_date, s.is_system_account, s.is_active, s.person_id
FROM sst.support_team s
JOIN lkp.user_levels ul ON ul.id = s.user_level_id;

-- 2.21 Counsellors with the price / percentages in force TODAY
CREATE OR REPLACE VIEW cns.vw_counsellors AS
SELECT  c.person_id AS counsellor_person_id, p.person_code, p.full_name AS counsellor_name, p.mobile_e164 AS mobile,
        c.start_date, c.end_date, c.is_active, c.notes,
        (c.is_active AND c.start_date <= lkp.fn_today() AND (c.end_date IS NULL OR c.end_date >= lkp.fn_today())) AS is_bookable_today,
        t.id AS current_term_id, t.effective_from, t.price AS current_price, t.counsellor_pct, t.organization_pct
FROM cns.counsellors c
JOIN prg.persons p ON p.id = c.person_id
LEFT JOIN LATERAL (SELECT x.id, x.effective_from, x.price, x.counsellor_pct, x.organization_pct
                   FROM cns.counsellor_terms x
                   WHERE x.counsellor_person_id = c.person_id AND x.effective_from <= lkp.fn_today()
                   ORDER BY x.effective_from DESC LIMIT 1) t ON true;

-- 2.22 Price history of every counsellor (managers)
CREATE OR REPLACE VIEW cns.vw_counsellor_terms AS
SELECT  t.id AS term_id, t.counsellor_person_id, p.full_name AS counsellor_name, t.effective_from,
        lead(t.effective_from - 1) OVER (PARTITION BY t.counsellor_person_id ORDER BY t.effective_from) AS effective_to,
        t.price, t.counsellor_pct, t.organization_pct, t.notes, t.created_at, s.full_name AS created_by
FROM cns.counsellor_terms t
JOIN prg.persons p ON p.id = t.counsellor_person_id
LEFT JOIN sst.support_team s ON s.id = t.created_by_id;

-- 2.23 THE counselling session view: one row per session with money, shares and payout status (calculated, never stored).
--      Counsellor share = collected amount x counsellor_pct (snapshot); organization share = the rest.
CREATE OR REPLACE VIEW cns.vw_session_balances AS
SELECT  s.id AS session_id,
        s.start_at, s.end_at,
        s.start_at::date AS session_date,
        extract(year  FROM s.start_at)::integer AS session_year,
        extract(month FROM s.start_at)::integer AS session_month,
        s.duration_minutes,
        s.counsellor_person_id,
        cp.person_code AS counsellor_code,
        cp.full_name   AS counsellor_name,
        pc.person_id   AS client_person_id,
        pc.person_code AS client_code,
        pc.full_name   AS client_name,
        coalesce(pn.participant_count, 0) AS participant_count,
        s.format_id,    fm.format_name,
        s.age_group_id, ag.age_group_name,
        s.mode_id,      dm.mode_name,
        s.session_status_id,
        st.status_name AS session_status,
        s.status_reason,
        s.rescheduled_to_session_id,
        rt.start_at    AS rescheduled_to_start_at,
        rf.id          AS rescheduled_from_session_id,
        s.price, s.discount_amount, s.discount_reason, s.net_price,
        s.counsellor_pct, s.organization_pct,
        coalesce(l.collected, 0) AS total_collected,
        coalesce(l.refunded, 0)  AS total_refunded,
        n.net_paid,
        CASE WHEN s.session_status_id = 2 THEN s.net_price - n.net_paid ELSE 0 END AS balance_due,
        CASE WHEN s.session_status_id <> 2 AND n.net_paid = 0 THEN 'Not due'
             WHEN s.net_price = 0 AND n.net_paid = 0         THEN 'Free'
             WHEN n.net_paid <= 0                            THEN 'Not paid'
             WHEN n.net_paid < s.net_price                   THEN 'Partially paid'
             WHEN n.net_paid = s.net_price                   THEN 'Paid'
             ELSE 'Overpaid' END AS payment_status,
        sh.counsellor_share_earned,
        n.net_paid - sh.counsellor_share_earned AS organization_share_earned,
        coalesce(po.paid_out, 0) AS counsellor_share_paid,
        sh.counsellor_share_earned - coalesce(po.paid_out, 0) AS counsellor_share_due,
        CASE WHEN sh.counsellor_share_earned <= 0 AND coalesce(po.paid_out, 0) = 0 THEN 'Nothing earned yet'
             WHEN coalesce(po.paid_out, 0) = 0                                    THEN 'Not paid'
             WHEN coalesce(po.paid_out, 0) < sh.counsellor_share_earned           THEN 'Partially paid'
             WHEN coalesce(po.paid_out, 0) = sh.counsellor_share_earned           THEN 'Paid'
             ELSE 'Overpaid' END AS counsellor_payout_status,
        s.booking_notes,
        s.created_at,
        cb.full_name AS booked_by
FROM cns.sessions s
JOIN prg.persons cp             ON cp.id = s.counsellor_person_id
JOIN lkp.session_statuses st    ON st.id = s.session_status_id
JOIN lkp.counselling_formats fm ON fm.id = s.format_id
JOIN lkp.age_groups ag          ON ag.id = s.age_group_id
JOIN lkp.delivery_modes dm      ON dm.id = s.mode_id
LEFT JOIN cns.sessions rt       ON rt.id = s.rescheduled_to_session_id
LEFT JOIN cns.sessions rf       ON rf.rescheduled_to_session_id = s.id
LEFT JOIN sst.support_team cb   ON cb.id = s.created_by_id
LEFT JOIN LATERAL (SELECT p.id AS person_id, p.person_code, p.full_name
                   FROM cns.session_participants sp JOIN prg.persons p ON p.id = sp.person_id
                   WHERE sp.session_id = s.id ORDER BY sp.is_primary_client DESC, sp.id LIMIT 1) pc ON true
LEFT JOIN LATERAL (SELECT count(*) AS participant_count FROM cns.session_participants sp WHERE sp.session_id = s.id) pn ON true
LEFT JOIN LATERAL (SELECT sum(x.amount) FILTER (WHERE x.cash_flow_type_id = 1) AS collected,
                          sum(x.amount) FILTER (WHERE x.cash_flow_type_id = 2) AS refunded
                   FROM fin.ledger_entries x
                   WHERE x.counselling_booking_id = s.id AND NOT x.is_voided) l ON true
CROSS JOIN LATERAL (SELECT coalesce(l.collected, 0) - coalesce(l.refunded, 0) AS net_paid) n
CROSS JOIN LATERAL (SELECT round(n.net_paid * s.counsellor_pct / 100.0, 2)::numeric(12,2) AS counsellor_share_earned) sh
LEFT JOIN LATERAL (SELECT sum(a.amount) AS paid_out
                   FROM cns.payout_allocations a JOIN cns.counsellor_payouts po2 ON po2.id = a.payout_id
                   WHERE a.session_id = s.id AND NOT po2.is_voided) po ON true;

-- 2.24 One row per session x participant (a couples session shows on both profiles)
CREATE OR REPLACE VIEW cns.vw_session_participants AS
SELECT  sp.person_id, p.person_code, p.full_name, sp.is_primary_client,
        b.session_id, b.start_at, b.end_at, b.session_date, b.session_year, b.session_month, b.duration_minutes,
        b.counsellor_person_id, b.counsellor_name, b.participant_count, b.format_name, b.age_group_name, b.mode_name,
        b.session_status_id, b.session_status, b.status_reason, b.rescheduled_to_session_id, b.rescheduled_to_start_at,
        b.net_price, b.net_paid, b.balance_due, b.payment_status
FROM cns.session_participants sp
JOIN prg.persons p ON p.id = sp.person_id
JOIN cns.vw_session_balances b ON b.session_id = sp.session_id;

-- 2.25 Counselling profile (one per client). NO common details here (they are in cns.vw_profile_details).
CREATE OR REPLACE VIEW cns.vw_counselling_profile AS
SELECT  pr.id AS profile_id,
        d.person_id, d.person_code, d.full_name, d.person_type, d.guardian_name, d.contact_mobile, d.birth_date, d.age_years, d.gender,
        pr.profile_status, pr.closed_at, pr.closed_reason,
        pr.emergency_flag_id,
        coalesce(ef.flag_name, 'No sessions yet') AS emergency_flag,
        pr.flag_changed_at,
        pr.referral_source_id,
        rs.source_name AS referral_source,
        x.first_session_at, x.last_attended_at, x.next_booked_at,
        coalesce(x.sessions_total, 0)          AS sessions_total,
        coalesce(x.attended_count, 0)          AS attended_count,
        coalesce(x.cancelled_by_client, 0)     AS cancelled_by_client,
        coalesce(x.cancelled_by_counsellor, 0) AS cancelled_by_counsellor,
        coalesce(x.no_show_count, 0)           AS no_show_count,
        coalesce(x.rescheduled_count, 0)       AS rescheduled_count,
        coalesce(x.total_due, 0)               AS total_due,
        coalesce(x.total_paid, 0)              AS total_paid,
        coalesce(x.total_balance, 0)           AS total_balance,
        pr.created_at AS profile_created_at
FROM cns.profiles pr
JOIN prg.vw_person_directory d ON d.person_id = pr.person_id
LEFT JOIN lkp.emergency_flags ef  ON ef.id = pr.emergency_flag_id
LEFT JOIN lkp.referral_sources rs ON rs.id = pr.referral_source_id
LEFT JOIN LATERAL (SELECT min(v.start_at)                                                       AS first_session_at,
                          max(v.start_at) FILTER (WHERE v.session_status_id = 2)                AS last_attended_at,
                          min(v.start_at) FILTER (WHERE v.session_status_id = 1 AND v.start_at >= lkp.fn_now()) AS next_booked_at,
                          count(*)                                                              AS sessions_total,
                          count(*) FILTER (WHERE v.session_status_id = 2)                       AS attended_count,
                          count(*) FILTER (WHERE v.session_status_id = 3)                       AS cancelled_by_client,
                          count(*) FILTER (WHERE v.session_status_id = 4)                       AS cancelled_by_counsellor,
                          count(*) FILTER (WHERE v.session_status_id = 5)                       AS no_show_count,
                          count(*) FILTER (WHERE v.session_status_id = 6)                       AS rescheduled_count,
                          sum(v.net_price) FILTER (WHERE v.session_status_id = 2)               AS total_due,
                          sum(v.net_paid)                                                       AS total_paid,
                          sum(v.balance_due)                                                    AS total_balance
                   FROM cns.vw_session_participants v WHERE v.person_id = pr.person_id) x ON true;

-- 2.26 RESTRICTED: the common-details text (Counselling part + managers only, never reports)
CREATE OR REPLACE VIEW cns.vw_profile_details AS
SELECT pr.id AS profile_id, pr.person_id, p.full_name, pr.common_details, pr.modified_at, s.full_name AS modified_by
FROM cns.profiles pr
JOIN prg.persons p ON p.id = pr.person_id
LEFT JOIN sst.support_team s ON s.id = pr.modified_by_id;

-- 2.27 Profile history (who changed the flag / closed / reopened, and when)
CREATE OR REPLACE VIEW cns.vw_profile_events AS
SELECT e.id AS event_id, pr.person_id, p.full_name, e.event_type, e.from_value, e.to_value, e.reason, e.changed_at, s.full_name AS changed_by
FROM cns.profile_events e
JOIN cns.profiles pr ON pr.id = e.profile_id
JOIN prg.persons p ON p.id = pr.person_id
LEFT JOIN sst.support_team s ON s.id = e.changed_by_id;

-- 2.28 Per counsellor per month: sessions by status, attended HOURS, money, shares, payouts
CREATE OR REPLACE VIEW cns.vw_counsellor_monthly_summary AS
SELECT  b.counsellor_person_id, b.counsellor_name, b.session_year, b.session_month,
        count(*)                                          AS sessions_booked,
        count(*) FILTER (WHERE b.session_status_id = 2)   AS attended,
        count(*) FILTER (WHERE b.session_status_id = 3)   AS cancelled_by_client,
        count(*) FILTER (WHERE b.session_status_id = 4)   AS cancelled_by_counsellor,
        count(*) FILTER (WHERE b.session_status_id = 5)   AS no_show,
        count(*) FILTER (WHERE b.session_status_id = 6)   AS rescheduled,
        round(coalesce(sum(b.duration_minutes) FILTER (WHERE b.session_status_id = 2), 0) / 60.0, 2) AS attended_hours,
        coalesce(sum(b.net_price) FILTER (WHERE b.session_status_id = 2), 0) AS net_price_attended,
        sum(b.net_paid)                  AS collected,
        sum(b.balance_due)               AS outstanding,
        sum(b.counsellor_share_earned)   AS counsellor_share_earned,
        sum(b.organization_share_earned) AS organization_share_earned,
        sum(b.counsellor_share_paid)     AS counsellor_share_paid,
        sum(b.counsellor_share_due)      AS counsellor_share_due
FROM cns.vw_session_balances b
GROUP BY b.counsellor_person_id, b.counsellor_name, b.session_year, b.session_month;

-- 2.29 Counselling KPIs per month. New client = first attended session ever is in that month.
CREATE OR REPLACE VIEW cns.vw_counselling_kpis AS
WITH att AS
(
    SELECT sp.person_id, s.start_at
    FROM cns.sessions s JOIN cns.session_participants sp ON sp.session_id = s.id
    WHERE s.session_status_id = 2
),
first_att AS (SELECT person_id, min(start_at) AS first_at FROM att GROUP BY person_id),
clients AS
(
    SELECT extract(year FROM a.start_at)::integer AS y, extract(month FROM a.start_at)::integer AS m,
           count(DISTINCT a.person_id) AS unique_clients,
           count(DISTINCT a.person_id) FILTER (WHERE date_trunc('month', f.first_at) = date_trunc('month', a.start_at)) AS new_clients
    FROM att a JOIN first_att f ON f.person_id = a.person_id
    GROUP BY 1, 2
),
sess AS
(
    SELECT session_year AS y, session_month AS m,
           count(*)                                        AS sessions_booked,
           count(*) FILTER (WHERE session_status_id = 2)   AS attended,
           count(*) FILTER (WHERE session_status_id = 3)   AS cancelled_by_client,
           count(*) FILTER (WHERE session_status_id = 4)   AS cancelled_by_counsellor,
           count(*) FILTER (WHERE session_status_id = 5)   AS no_show,
           count(*) FILTER (WHERE session_status_id = 6)   AS rescheduled,
           coalesce(sum(duration_minutes) FILTER (WHERE session_status_id = 2), 0) AS attended_minutes,
           sum(net_paid)                  AS collected,
           sum(counsellor_share_earned)   AS counsellor_share,
           sum(organization_share_earned) AS organization_share
    FROM cns.vw_session_balances
    GROUP BY session_year, session_month
)
SELECT  s.y AS session_year, s.m AS session_month,
        s.sessions_booked, s.attended, s.cancelled_by_client, s.cancelled_by_counsellor, s.no_show, s.rescheduled,
        round(s.attended_minutes / 60.0, 2) AS attended_hours,
        CASE WHEN s.attended + s.no_show = 0 THEN NULL
             ELSE round(100.0 * s.no_show / (s.attended + s.no_show), 1) END AS no_show_rate_pct,
        coalesce(c.unique_clients, 0) AS unique_clients,
        coalesce(c.new_clients, 0)    AS new_clients,
        coalesce(c.unique_clients, 0) - coalesce(c.new_clients, 0) AS returning_clients,
        s.collected, s.counsellor_share, s.organization_share
FROM sess s
LEFT JOIN clients c ON c.y = s.y AND c.m = s.m;

-- 2.30 Counsellor payouts with the number of sessions each one settles
CREATE OR REPLACE VIEW cns.vw_counsellor_payouts AS
SELECT  po.id AS payout_id, po.counsellor_person_id, p.full_name AS counsellor_name, po.payout_date, po.amount,
        pm.method_name AS payment_method, po.ledger_entry_id, coalesce(a.sessions_settled, 0) AS sessions_settled,
        po.notes, po.is_voided, po.void_reason, po.created_at, s.full_name AS recorded_by
FROM cns.counsellor_payouts po
JOIN prg.persons p ON p.id = po.counsellor_person_id
JOIN lkp.payment_methods pm ON pm.id = po.payment_method_id
LEFT JOIN sst.support_team s ON s.id = po.created_by_id
LEFT JOIN LATERAL (SELECT count(*) AS sessions_settled FROM cns.payout_allocations x WHERE x.payout_id = po.id) a ON true;

-- 2.31 Discount requests with everything a manager needs to decide
CREATE OR REPLACE VIEW fin.vw_discount_requests AS
SELECT  dr.id AS request_id,
        dr.department_id, d.department_name AS department,
        dr.status,
        coalesce(ep.full_name, sb.client_name) AS client_name,
        CASE WHEN dr.enrollment_id IS NOT NULL
             THEN c.content_name || ' - round ' || r.round_number
             ELSE 'Session with ' || sb.counsellor_name || ' on ' || to_char(sb.start_at, 'YYYY-MM-DD HH24:MI') END AS item_description,
        sb.counsellor_name,
        dr.enrollment_id, dr.counselling_booking_id,
        dr.original_price, dr.requested_price, dr.discount_amount, dr.reason,
        dr.created_at AS requested_at, rq.full_name AS requested_by,
        dr.decided_by_email, dm.full_name AS decided_by, dr.decided_at, dr.decision_note
FROM fin.discount_requests dr
JOIN lkp.departments d ON d.id = dr.department_id
JOIN sst.support_team rq ON rq.id = dr.created_by_id
LEFT JOIN sst.support_team dm ON dm.id = dr.decided_by_staff_id
LEFT JOIN prg.enrollments e ON e.id = dr.enrollment_id
LEFT JOIN prg.persons ep ON ep.id = e.person_id
LEFT JOIN prg.rounds r ON r.id = e.round_id
LEFT JOIN prg.content c ON c.id = r.content_id
LEFT JOIN cns.vw_session_balances sb ON sb.session_id = dr.counselling_booking_id;

-- 2.32 COMBINED person history, both areas (managers / reports only - staff screens never show this)
CREATE OR REPLACE VIEW prg.vw_person_history_combined AS
SELECT  b.person_id, b.person_code, b.full_name,
        'Service' AS area,
        b.applied_at::date AS event_date,
        b.content_name || ' - round ' || b.round_number AS item,
        b.enrollment_status AS status,
        b.net_price, b.net_paid,
        b.enrollment_id::text AS record_id
FROM fin.vw_enrollment_balances b
UNION ALL
SELECT  v.person_id, v.person_code, v.full_name,
        'Counselling',
        v.session_date,
        'Session with ' || v.counsellor_name,
        v.session_status,
        v.net_price, v.net_paid,
        v.session_id::text
FROM cns.vw_session_participants v;

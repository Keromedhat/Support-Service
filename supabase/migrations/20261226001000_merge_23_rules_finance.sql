-- =====================================================================================================
-- SUPPORT SERVICE + COUNSELLING  |  migration 5: FINANCE
--   1. category tree (4 levels) + automatic rows for courses and counsellors
--   2. cash book entries (receipt number required) + voiding
--   3. safety net on the cash book table (even a wrong call can never save a wrong row)
--   4. discount requests and the manager's decision
--   5. opening balances
-- =====================================================================================================

-- =====================================================================================================
-- 1. CATEGORY TREE
-- =====================================================================================================

-- Auto-fill: every active level-2 row marked "courses of type X" or "counsellors" gets one level-3 row per
-- course / counsellor, with the same name and active flag. Safe to run at any time (it only fixes what is missing).
-- SECURITY DEFINER: this runs from a trigger on core.therapists, so a counselling account changing a
-- counsellor must not need direct rights on the finance schema for the category rows to stay in step.
CREATE OR REPLACE FUNCTION fin.sync_auto_categories() RETURNS void
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
    -- 1) missing course rows (a name already used under the same parent gets the course code added)
    INSERT INTO fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, is_active, content_id)
    SELECT x.parent_id, 3, x.cash_flow_type_id,
           CASE WHEN x.name_count > 1 OR EXISTS (SELECT 1 FROM fin.categories s WHERE s.parent_id = x.parent_id AND s.category_name = x.content_name)
                THEN left(x.content_name, 220) || ' (' || x.content_code || ')' ELSE x.content_name END,
           0, x.is_active, x.content_id
    FROM (SELECT p.id AS parent_id, p.cash_flow_type_id, c.id AS content_id, c.content_name, c.content_code, c.is_active,
                 count(*) OVER (PARTITION BY p.id, c.content_name) AS name_count
          FROM fin.categories p
          JOIN prg.content c ON c.content_type_id = p.auto_fill_content_type_id
          WHERE p.level_no = 2 AND p.is_active
            AND NOT EXISTS (SELECT 1 FROM fin.categories k WHERE k.parent_id = p.id AND k.content_id = c.id)) x;

    -- 2) missing counsellor rows
    INSERT INTO fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, is_active, linked_person_id)
    SELECT x.parent_id, 3, x.cash_flow_type_id,
           CASE WHEN x.name_count > 1 OR EXISTS (SELECT 1 FROM fin.categories s WHERE s.parent_id = x.parent_id AND s.category_name = x.full_name)
                THEN left(x.full_name, 220) || ' (' || x.person_code || ')' ELSE x.full_name END,
           0, x.is_active, x.person_id
    FROM (SELECT p.id AS parent_id, p.cash_flow_type_id, pe.id AS person_id, pe.full_name, pe.person_code, co.is_active,
                 count(*) OVER (PARTITION BY p.id, pe.full_name) AS name_count
          FROM fin.categories p
          CROSS JOIN cns.counsellors co
          JOIN prg.persons pe ON pe.id = co.person_id
          WHERE p.level_no = 2 AND p.auto_fill_counsellors AND p.is_active
            AND NOT EXISTS (SELECT 1 FROM fin.categories k WHERE k.parent_id = p.id AND k.linked_person_id = co.person_id)) x;

    -- 3) keep course rows in step (name + active)
    UPDATE fin.categories k
       SET category_name = x.new_name, is_active = x.new_active
    FROM (SELECT r.id,
                 CASE WHEN EXISTS (SELECT 1 FROM fin.categories s
                                   WHERE s.parent_id = r.parent_id AND s.id <> r.id AND s.category_name = c.content_name)
                      THEN left(c.content_name, 220) || ' (' || c.content_code || ')' ELSE c.content_name END AS new_name,
                 c.is_active AS new_active
          FROM fin.categories r JOIN prg.content c ON c.id = r.content_id) x
    WHERE x.id = k.id
      AND (k.category_name <> x.new_name OR k.is_active <> x.new_active);

    -- 4) keep counsellor rows in step (only under auto-fill parents; manual rows keep their own name)
    UPDATE fin.categories k
       SET category_name = x.new_name, is_active = x.new_active
    FROM (SELECT r.id,
                 CASE WHEN EXISTS (SELECT 1 FROM fin.categories s
                                   WHERE s.parent_id = r.parent_id AND s.id <> r.id AND s.category_name = pe.full_name)
                      THEN left(pe.full_name, 220) || ' (' || pe.person_code || ')' ELSE pe.full_name END AS new_name,
                 co.is_active AS new_active
          FROM fin.categories r
          JOIN fin.categories p   ON p.id = r.parent_id AND p.auto_fill_counsellors
          JOIN cns.counsellors co ON co.person_id = r.linked_person_id
          JOIN prg.persons pe     ON pe.id = co.person_id) x
    WHERE x.id = k.id
      AND (k.category_name <> x.new_name OR k.is_active <> x.new_active);
END $$;

-- The auto-fill runs by itself when a course, a counsellor, a counsellor's name or an auto-fill row changes
CREATE OR REPLACE FUNCTION fin.trg_sync_auto_categories() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
    IF pg_trigger_depth() > 1 THEN RETURN NULL; END IF;     -- the sync itself changes categories: do not loop
    -- the trigger now also fires for the centre's therapists (a uuid key), so compare as text
    IF TG_TABLE_NAME = 'persons'
       AND NOT EXISTS (SELECT 1 FROM cns.counsellors c WHERE c.person_id::text = (to_jsonb(NEW) ->> 'id')) THEN
        RETURN NULL;
    END IF;
    PERFORM fin.sync_auto_categories();
    RETURN NULL;
END $$;

CREATE TRIGGER trg_10_sync_categories AFTER INSERT OR UPDATE OF content_name, content_type_id, is_active ON prg.content
    FOR EACH STATEMENT EXECUTE FUNCTION fin.trg_sync_auto_categories();
CREATE TRIGGER trg_11_sync_categories AFTER INSERT OR UPDATE OF is_active ON core.therapists
    FOR EACH STATEMENT EXECUTE FUNCTION fin.trg_sync_auto_categories();
CREATE TRIGGER trg_10_sync_categories AFTER UPDATE OF full_name ON prg.persons
    FOR EACH ROW WHEN (OLD.full_name IS DISTINCT FROM NEW.full_name) EXECUTE FUNCTION fin.trg_sync_auto_categories();
CREATE TRIGGER trg_10_sync_categories AFTER INSERT OR UPDATE OF auto_fill_content_type_id, auto_fill_counsellors, is_active ON fin.categories
    FOR EACH STATEMENT EXECUTE FUNCTION fin.trg_sync_auto_categories();

CREATE OR REPLACE FUNCTION fin.create_category(
    p_parent_id                 integer,
    p_category_name             text,
    p_sort_order                integer DEFAULT 0,
    p_auto_fill_content_type_id integer DEFAULT NULL,   -- level 2 only: courses of this type appear under it automatically
    p_auto_fill_counsellors     boolean DEFAULT false,  -- level 2 only: every counsellor appears under it automatically
    p_linked_person_id          integer DEFAULT NULL,   -- level 3 only (optional)
    p_by                        integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_plevel integer; v_flow integer; v_pactive boolean; v_id integer;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Manager') THEN RETURN lkp.fn_fail('manager_only', 'Only a manager can change the finance tree.'); END IF;
    p_category_name := btrim(coalesce(p_category_name, ''));
    p_auto_fill_counsellors := coalesce(p_auto_fill_counsellors, false);
    IF p_category_name = '' THEN RETURN lkp.fn_fail('name_required', 'Name is required.'); END IF;
    SELECT level_no, cash_flow_type_id, is_active INTO v_plevel, v_flow, v_pactive FROM fin.categories WHERE id = p_parent_id;
    IF v_plevel IS NULL THEN RETURN lkp.fn_fail('parent_not_found', 'Parent not found.'); END IF;
    IF v_plevel >= 3 THEN RETURN lkp.fn_fail('last_level', 'Level 3 is the last level - nothing can be added below it.'); END IF;
    IF NOT v_pactive THEN RETURN lkp.fn_fail('parent_inactive', 'The parent is inactive.'); END IF;
    IF (p_auto_fill_content_type_id IS NOT NULL OR p_auto_fill_counsellors) AND v_plevel + 1 <> 2 THEN
        RETURN lkp.fn_fail('auto_fill_level', 'Auto-fill can only be set on a level-2 row.');
    END IF;
    IF p_auto_fill_content_type_id IS NOT NULL AND p_auto_fill_counsellors THEN
        RETURN lkp.fn_fail('auto_fill_both', 'Choose auto-fill from courses OR from counsellors, not both.');
    END IF;
    IF p_linked_person_id IS NOT NULL AND v_plevel + 1 <> 3 THEN
        RETURN lkp.fn_fail('person_level', 'A person can only be linked to a level-3 row.');
    END IF;
    IF EXISTS (SELECT 1 FROM fin.categories WHERE parent_id = p_parent_id AND category_name = p_category_name) THEN
        RETURN lkp.fn_fail('name_exists', 'This name already exists under the selected parent.');
    END IF;

    INSERT INTO fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order,
                                auto_fill_content_type_id, auto_fill_counsellors, linked_person_id, created_by_id)
    VALUES (p_parent_id, v_plevel + 1, v_flow, p_category_name, coalesce(p_sort_order, 0),
            p_auto_fill_content_type_id, p_auto_fill_counsellors, p_linked_person_id, p_by)
    RETURNING id INTO v_id;            -- the trigger back-fills existing courses / counsellors when auto-fill is set
    RETURN lkp.fn_ok('Added at level ' || (v_plevel + 1) || '.', jsonb_build_object('category_id', v_id));
EXCEPTION WHEN unique_violation OR check_violation OR foreign_key_violation THEN
    RETURN lkp.fn_fail_from_error(SQLSTATE, SQLERRM);
END $$;

CREATE OR REPLACE FUNCTION fin.update_category(
    p_category_id               integer,
    p_category_name             text    DEFAULT NULL,
    p_sort_order                integer DEFAULT NULL,
    p_is_active                 boolean DEFAULT NULL,
    p_auto_fill_content_type_id integer DEFAULT NULL,
    p_auto_fill_counsellors     boolean DEFAULT NULL,
    p_by                        integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_level integer; v_parent integer; v_content integer; v_auto boolean;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Manager') THEN RETURN lkp.fn_fail('manager_only', 'Only a manager can change the finance tree.'); END IF;
    SELECT c.level_no, c.parent_id, c.content_id, coalesce(p.auto_fill_counsellors, false)
    INTO v_level, v_parent, v_content, v_auto
    FROM fin.categories c LEFT JOIN fin.categories p ON p.id = c.parent_id WHERE c.id = p_category_id;
    IF v_level IS NULL THEN RETURN lkp.fn_fail('category_not_found', 'Category not found.'); END IF;
    p_category_name := nullif(btrim(p_category_name), '');
    IF v_level = 0 AND (p_category_name IS NOT NULL OR p_is_active = false) THEN
        RETURN lkp.fn_fail('root_fixed', 'The two level-0 rows (Revenue / Expense) are fixed.');
    END IF;
    IF (v_content IS NOT NULL OR v_auto) AND p_category_name IS NOT NULL THEN
        RETURN lkp.fn_fail('name_from_source', 'This name comes from the course / counsellor - rename it there instead.');
    END IF;
    IF (p_auto_fill_content_type_id IS NOT NULL OR p_auto_fill_counsellors IS NOT NULL) AND v_level <> 2 THEN
        RETURN lkp.fn_fail('auto_fill_level', 'Auto-fill can only be set on a level-2 row.');
    END IF;
    IF p_category_name IS NOT NULL
       AND EXISTS (SELECT 1 FROM fin.categories WHERE parent_id = v_parent AND id <> p_category_id AND category_name = p_category_name) THEN
        RETURN lkp.fn_fail('name_exists', 'This name already exists under the same parent.');
    END IF;

    UPDATE fin.categories
       SET category_name             = coalesce(p_category_name, category_name),
           sort_order                = coalesce(p_sort_order, sort_order),
           is_active                 = coalesce(p_is_active, is_active),
           auto_fill_content_type_id = coalesce(p_auto_fill_content_type_id, auto_fill_content_type_id),
           auto_fill_counsellors     = coalesce(p_auto_fill_counsellors, auto_fill_counsellors),
           modified_by_id            = p_by
     WHERE id = p_category_id;
    RETURN lkp.fn_ok('Category updated.');
EXCEPTION WHEN unique_violation OR check_violation THEN
    RETURN lkp.fn_fail_from_error(SQLSTATE, SQLERRM);
END $$;

-- =====================================================================================================
-- 2. CASH BOOK
-- =====================================================================================================

-- One entry. p_category_id is the LEVEL-3 row picked in the 4 dropdowns; Cash In / Out comes from it.
-- Department rules:  enrollment / round / course row -> Service ;  counselling session / counsellor row -> Counselling ;
--                    otherwise p_department_id is required, and Shared (3) is for managers only.
-- Session payments: only after the session is Attended, partial payments allowed, never above the net price.
CREATE OR REPLACE FUNCTION fin.create_ledger_entry(
    p_category_id            integer,
    p_amount                 numeric,
    p_payment_method_id      integer,
    p_receipt_number         text,                       -- REQUIRED for every entry
    p_entry_date             date    DEFAULT NULL,       -- NULL = today
    p_department_id          integer DEFAULT NULL,
    p_responsible_staff_id   integer DEFAULT NULL,       -- NULL = the signed-in user
    p_counterparty_name      text    DEFAULT NULL,       -- received from / paid to
    p_counterparty_person_id integer DEFAULT NULL,
    p_round_id               integer DEFAULT NULL,
    p_enrollment_id          integer DEFAULT NULL,
    p_counselling_booking_id uuid DEFAULT NULL,
    p_segment_id             integer DEFAULT NULL,
    p_notes                  text    DEFAULT NULL,
    p_allow_overpayment      boolean DEFAULT false,
    p_by                     integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE
    cp record; v_is_mgr boolean; v_id integer;
    e_round integer; e_net numeric; e_person integer;
    s_counsellor integer; s_status integer; s_net numeric;
    v_paid numeric; v_refunded numeric;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Any') THEN RETURN lkp.fn_fail('sign_in_again', 'Please sign in again (unknown or disabled user).'); END IF;
    v_is_mgr := sst.fn_has_access(p_by, 'Manager');
    p_entry_date           := coalesce(p_entry_date, lkp.fn_today());
    p_responsible_staff_id := coalesce(p_responsible_staff_id, p_by);
    p_allow_overpayment    := coalesce(p_allow_overpayment, false);
    p_counterparty_name    := nullif(btrim(p_counterparty_name), '');
    IF p_amount IS NULL OR p_amount <= 0 THEN RETURN lkp.fn_fail('amount_invalid', 'Amount must be greater than zero.'); END IF;

    SELECT * INTO cp FROM fin.vw_category_paths WHERE category_id = p_category_id;
    IF cp.category_id IS NULL THEN RETURN lkp.fn_fail('category_required', 'Please choose all four levels (the last one is the name).'); END IF;
    IF NOT cp.is_selectable THEN RETURN lkp.fn_fail('category_inactive', 'The selected category is inactive.'); END IF;
    IF NOT EXISTS (SELECT 1 FROM lkp.payment_methods WHERE id = p_payment_method_id AND is_active) THEN
        RETURN lkp.fn_fail('payment_method_invalid', 'Invalid payment method.');
    END IF;
    IF NOT EXISTS (SELECT 1 FROM sst.support_team WHERE id = p_responsible_staff_id AND is_active) THEN
        RETURN lkp.fn_fail('responsible_invalid', 'Invalid responsible staff member.');
    END IF;

    -- department
    IF p_enrollment_id IS NOT NULL OR p_round_id IS NOT NULL OR cp.content_id IS NOT NULL THEN
        IF p_counselling_booking_id IS NOT NULL THEN
            RETURN lkp.fn_fail('course_and_session', 'An entry cannot belong to a course and a counselling session at the same time.');
        END IF;
        IF coalesce(p_department_id, 1) <> 1 THEN
            RETURN lkp.fn_fail('department_service', 'Course money always belongs to the Service department.');
        END IF;
        p_department_id := 1;
    ELSIF p_counselling_booking_id IS NOT NULL OR cp.is_counsellor_row THEN
        IF coalesce(p_department_id, 2) <> 2 THEN
            RETURN lkp.fn_fail('department_counselling', 'Counselling money always belongs to the Counselling department.');
        END IF;
        p_department_id := 2;
    END IF;
    IF p_department_id IS NULL OR NOT EXISTS (SELECT 1 FROM lkp.departments WHERE id = p_department_id) THEN
        RETURN lkp.fn_fail('department_required', 'Please choose the department.');
    END IF;
    IF p_department_id = 1 AND NOT sst.fn_has_access(p_by, 'Service') THEN
        RETURN lkp.fn_fail('no_service_access', 'You do not have access to the Service cash book.');
    END IF;
    IF p_department_id = 2 AND NOT sst.fn_has_access(p_by, 'Counselling') THEN
        RETURN lkp.fn_fail('no_counselling_access', 'You do not have access to the Counselling cash book.');
    END IF;
    IF p_department_id = 3 AND NOT v_is_mgr THEN
        RETURN lkp.fn_fail('shared_manager_only', 'Shared costs (rent, salaries ...) are entered by managers only.');
    END IF;
    IF cp.is_counsellor_row AND cp.cash_flow_type_id = 2 AND NOT v_is_mgr THEN
        RETURN lkp.fn_fail('payout_manager_only', 'Counsellor payouts are recorded by a manager on the payout page.');
    END IF;

    -- every money entry needs a receipt number, unique per direction
    p_receipt_number := nullif(btrim(p_receipt_number), '');
    IF p_receipt_number IS NULL THEN RETURN lkp.fn_fail('receipt_required', 'The receipt number is required.'); END IF;
    IF EXISTS (SELECT 1 FROM fin.ledger_entries WHERE cash_flow_type_id = cp.cash_flow_type_id AND receipt_number = p_receipt_number AND NOT is_voided) THEN
        RETURN lkp.fn_fail('receipt_taken', 'This receipt number is already used for this direction.');
    END IF;

    -- course enrollment payment / refund (the enrollment row is locked: two payments at once cannot both pass)
    IF p_enrollment_id IS NOT NULL THEN
        SELECT round_id, net_price, person_id INTO e_round, e_net, e_person
        FROM prg.enrollments WHERE id = p_enrollment_id AND is_active FOR UPDATE;
        IF e_round IS NULL THEN RETURN lkp.fn_fail('enrollment_not_found', 'Enrollment not found.'); END IF;
        IF p_round_id IS NOT NULL AND p_round_id <> e_round THEN
            RETURN lkp.fn_fail('round_mismatch', 'The round does not match the enrollment.');
        END IF;
        p_round_id := e_round;
        IF cp.content_id IS NULL THEN
            RETURN lkp.fn_fail('course_row_required', 'For an enrollment payment choose the course name at level 3.');
        END IF;
        IF NOT EXISTS (SELECT 1 FROM prg.rounds WHERE id = e_round AND content_id = cp.content_id) THEN
            RETURN lkp.fn_fail('course_row_mismatch', 'The course chosen at level 3 is not the course of this enrollment.');
        END IF;
        SELECT coalesce(sum(amount) FILTER (WHERE cash_flow_type_id = 1), 0), coalesce(sum(amount) FILTER (WHERE cash_flow_type_id = 2), 0)
        INTO v_paid, v_refunded FROM fin.ledger_entries WHERE enrollment_id = p_enrollment_id AND NOT is_voided;
        IF cp.cash_flow_type_id = 1 AND NOT p_allow_overpayment AND (v_paid - v_refunded + p_amount) > e_net THEN
            RETURN lkp.fn_fail('exceeds_due', 'This would exceed the amount due. Remaining: ' || (e_net - (v_paid - v_refunded)) || '.')
                   || jsonb_build_object('remaining', e_net - (v_paid - v_refunded));
        END IF;
        IF cp.cash_flow_type_id = 2 AND p_amount > (v_paid - v_refunded) THEN
            RETURN lkp.fn_fail('refund_too_high', 'A refund cannot exceed what was paid. Available to refund: ' || (v_paid - v_refunded) || '.')
                   || jsonb_build_object('available', v_paid - v_refunded);
        END IF;
        IF p_counterparty_name IS NULL THEN
            SELECT full_name, coalesce(p_counterparty_person_id, id) INTO p_counterparty_name, p_counterparty_person_id
            FROM prg.persons WHERE id = e_person;
        END IF;
    END IF;

    -- counselling session payment / refund: recorded in the counselling module, which writes the centre's
    -- finance tables; the mirror (migration 31) puts it in this cash book automatically. One write path.
    IF p_counselling_booking_id IS NOT NULL THEN
        RETURN lkp.fn_fail('counselling_money_elsewhere',
               'Counselling money is recorded in the counselling module and appears in this cash book by itself.');
        SELECT counsellor_person_id, session_status_id, net_price INTO s_counsellor, s_status, s_net
        FROM cns.sessions WHERE id = p_counselling_booking_id FOR UPDATE;
        IF s_counsellor IS NULL THEN RETURN lkp.fn_fail('session_not_found', 'Counselling session not found.'); END IF;
        IF cp.linked_person_id IS DISTINCT FROM s_counsellor THEN
            RETURN lkp.fn_fail('counsellor_row_required', 'For a session payment choose this session''s counsellor at level 3.');
        END IF;
        IF cp.cash_flow_type_id = 1 AND s_status <> 2 THEN
            RETURN lkp.fn_fail('session_not_attended', 'A session can be paid only after it is marked Attended.');
        END IF;
        IF cp.cash_flow_type_id = 2 AND NOT v_is_mgr THEN
            RETURN lkp.fn_fail('refund_manager_only', 'Session refunds are entered by managers only.');
        END IF;
        SELECT coalesce(sum(amount) FILTER (WHERE cash_flow_type_id = 1), 0), coalesce(sum(amount) FILTER (WHERE cash_flow_type_id = 2), 0)
        INTO v_paid, v_refunded FROM fin.ledger_entries WHERE counselling_booking_id = p_counselling_booking_id AND NOT is_voided;
        IF cp.cash_flow_type_id = 1 AND NOT p_allow_overpayment AND (v_paid - v_refunded + p_amount) > s_net THEN
            RETURN lkp.fn_fail('exceeds_due', 'This would exceed the session price. Remaining: ' || (s_net - (v_paid - v_refunded)) || '.')
                   || jsonb_build_object('remaining', s_net - (v_paid - v_refunded));
        END IF;
        IF cp.cash_flow_type_id = 2 AND p_amount > (v_paid - v_refunded) THEN
            RETURN lkp.fn_fail('refund_too_high', 'A refund cannot exceed what was paid. Available to refund: ' || (v_paid - v_refunded) || '.')
                   || jsonb_build_object('available', v_paid - v_refunded);
        END IF;
        IF p_counterparty_name IS NULL THEN
            SELECT p.full_name, coalesce(p_counterparty_person_id, p.id) INTO p_counterparty_name, p_counterparty_person_id
            FROM cns.session_participants sp JOIN prg.persons p ON p.id = sp.person_id
            WHERE sp.session_id = p_counselling_booking_id ORDER BY sp.is_primary_client DESC, sp.id LIMIT 1;
        END IF;
    END IF;

    IF cp.content_id IS NOT NULL
       AND (p_round_id IS NULL OR NOT EXISTS (SELECT 1 FROM prg.rounds WHERE id = p_round_id AND content_id = cp.content_id)) THEN
        RETURN lkp.fn_fail('round_required', 'This category is a specific course - choose a round of that course.');
    END IF;
    IF p_round_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM prg.rounds WHERE id = p_round_id) THEN
        RETURN lkp.fn_fail('round_not_found', 'Round not found.');
    END IF;
    IF p_segment_id IS NULL AND p_round_id IS NOT NULL THEN
        SELECT c.segment_id INTO p_segment_id FROM prg.rounds r JOIN prg.content c ON c.id = r.content_id WHERE r.id = p_round_id;
    END IF;

    INSERT INTO fin.ledger_entries (entry_date, department_id, cash_flow_type_id, category_id, amount, payment_method_id, receipt_number,
                                    counterparty_name, counterparty_person_id, responsible_staff_id, round_id, enrollment_id,
                                    counselling_booking_id, segment_id, notes, created_by_id)
    VALUES (p_entry_date, p_department_id, cp.cash_flow_type_id, p_category_id, p_amount, p_payment_method_id, p_receipt_number,
            p_counterparty_name, p_counterparty_person_id, p_responsible_staff_id, p_round_id, p_enrollment_id,
            p_counselling_booking_id, p_segment_id, nullif(btrim(p_notes), ''), p_by)
    RETURNING id INTO v_id;
    RETURN lkp.fn_ok('Entry saved.', jsonb_build_object('ledger_entry_id', v_id));
EXCEPTION
    WHEN unique_violation THEN
        RETURN lkp.fn_fail('receipt_taken', 'This receipt number is already used for this direction.');
    WHEN check_violation OR foreign_key_violation THEN
        RETURN lkp.fn_fail_from_error(SQLSTATE, SQLERRM);
END $$;

-- Rows are never deleted. A wrong entry is voided with a reason and stays visible in the history.
-- A payout's row is voided through cns.void_counsellor_payout. A session payment cannot be voided if the
-- counsellor was already paid from it (void that payout first).
CREATE OR REPLACE FUNCTION fin.void_ledger_entry(p_ledger_entry_id integer, p_void_reason text, p_by integer) RETURNS jsonb
LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE l record; b record; v_need text;
BEGIN
    p_void_reason := nullif(btrim(p_void_reason), '');
    IF p_void_reason IS NULL THEN RETURN lkp.fn_fail('reason_required', 'A reason is required to void an entry.'); END IF;
    SELECT * INTO l FROM fin.ledger_entries WHERE id = p_ledger_entry_id FOR UPDATE;
    IF l.id IS NULL THEN RETURN lkp.fn_fail('entry_not_found', 'Entry not found.'); END IF;
    v_need := CASE l.department_id WHEN 1 THEN 'Service' WHEN 2 THEN 'Counselling' ELSE 'Manager' END;
    IF NOT sst.fn_has_access(p_by, v_need) THEN
        RETURN lkp.fn_fail('not_allowed', 'You are not allowed to void entries of this department.');
    END IF;
    IF l.is_voided THEN RETURN lkp.fn_fail('already_voided', 'This entry is already voided.'); END IF;
    IF EXISTS (SELECT 1 FROM cns.counsellor_payouts WHERE ledger_entry_id = p_ledger_entry_id) THEN
        RETURN lkp.fn_fail('is_payout', 'This entry is a counsellor payout - void the payout instead.');
    END IF;
    IF l.counselling_booking_id IS NOT NULL THEN
        RETURN lkp.fn_fail('counselling_money_elsewhere',
               'Counselling money is voided in the counselling module; the entry here follows it.');
    END IF;
    IF l.counselling_booking_id IS NOT NULL AND l.cash_flow_type_id = 1 THEN
        SELECT net_paid, counsellor_pct, counsellor_share_paid INTO b FROM cns.vw_session_balances WHERE session_id = l.counselling_booking_id;
        IF b.counsellor_share_paid > round((b.net_paid - l.amount) * b.counsellor_pct / 100.0, 2) THEN
            RETURN lkp.fn_fail('counsellor_paid', 'The counsellor was already paid from this money. Void that payout first.');
        END IF;
    END IF;

    UPDATE fin.ledger_entries
       SET is_voided = true, voided_at = lkp.fn_now(), voided_by_id = p_by, void_reason = p_void_reason, modified_by_id = p_by
     WHERE id = p_ledger_entry_id;
    RETURN lkp.fn_ok('Entry voided.');
END $$;

-- =====================================================================================================
-- 3. CASH BOOK SAFETY NET - checked on every saved row, whatever saved it
-- =====================================================================================================
CREATE OR REPLACE FUNCTION fin.trg_ledger_validate() RETURNS trigger
LANGUAGE plpgsql SET search_path = '' AS $$
DECLARE c record; cp record; s record;
BEGIN
    IF TG_OP = 'UPDATE' THEN
        IF OLD.is_voided AND NOT NEW.is_voided THEN
            RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'A voided entry cannot be restored. Enter it again instead.';
        END IF;
        -- a saved entry is never edited: only voiding (and notes) may change
        IF (NEW.entry_date, NEW.department_id, NEW.cash_flow_type_id, NEW.category_id, NEW.amount, NEW.payment_method_id, NEW.receipt_number,
            NEW.responsible_staff_id, NEW.round_id, NEW.enrollment_id, NEW.counselling_booking_id)
           IS DISTINCT FROM
           (OLD.entry_date, OLD.department_id, OLD.cash_flow_type_id, OLD.category_id, OLD.amount, OLD.payment_method_id, OLD.receipt_number,
            OLD.responsible_staff_id, OLD.round_id, OLD.enrollment_id, OLD.counselling_booking_id) THEN
            RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'A saved entry cannot be changed. Void it and enter it again.';
        END IF;
        RETURN NEW;
    END IF;

    SELECT content_id, linked_person_id INTO c FROM fin.categories WHERE id = NEW.category_id;
    SELECT is_selectable, is_counsellor_row INTO cp FROM fin.vw_category_paths WHERE category_id = NEW.category_id;

    IF c.content_id IS NOT NULL
       AND (NEW.round_id IS NULL OR NOT EXISTS (SELECT 1 FROM prg.rounds r WHERE r.id = NEW.round_id AND r.content_id = c.content_id)) THEN
        RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'This category is a specific course, so the entry must carry a round of that same course.';
    END IF;
    IF NEW.enrollment_id IS NOT NULL AND c.content_id IS NULL THEN
        RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'An entry linked to an enrollment must use the level-3 row of that enrollment''s course.';
    END IF;
    IF NOT coalesce(cp.is_selectable, false) THEN
        RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'The selected category (or one of its parents) is inactive.';
    END IF;
    IF cp.is_counsellor_row AND NEW.department_id <> 2 THEN
        RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Counsellor rows belong to the Counselling department.';
    END IF;
    IF NEW.counselling_booking_id IS NOT NULL THEN
        SELECT counsellor_person_id, session_status_id INTO s FROM cns.sessions WHERE id = NEW.counselling_booking_id;
        IF c.linked_person_id IS DISTINCT FROM s.counsellor_person_id THEN
            RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'A session payment must use the level-3 row of that session''s counsellor.';
        END IF;
        IF NEW.cash_flow_type_id = 1 AND NOT NEW.is_voided AND s.session_status_id <> 2 THEN
            RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'A session can be paid only after it is marked Attended.';
        END IF;
    END IF;
    RETURN NEW;
END $$;

CREATE TRIGGER trg_10_validate BEFORE INSERT OR UPDATE ON fin.ledger_entries
    FOR EACH ROW EXECUTE FUNCTION fin.trg_ledger_validate();

-- Ledger rows are never deleted
CREATE OR REPLACE FUNCTION lkp.trg_no_delete() RETURNS trigger
LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
    RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Rows of ' || TG_TABLE_SCHEMA || '.' || TG_TABLE_NAME || ' are never deleted. Void them instead.';
END $$;
CREATE TRIGGER trg_20_no_delete BEFORE DELETE ON fin.ledger_entries     FOR EACH ROW EXECUTE FUNCTION lkp.trg_no_delete();
-- (no delete triggers on the counselling side: cns.* are views, and the centre's own tables already
--  refuse deletes and keep their audit trail.)

-- =====================================================================================================
-- 4. DISCOUNTS (courses AND sessions): a receptionist asks, a manager decides in the Managers part
-- =====================================================================================================
CREATE OR REPLACE FUNCTION fin.request_discount(
    p_enrollment_id          integer DEFAULT NULL,    -- give ONE of these two
    p_counselling_booking_id uuid DEFAULT NULL,
    p_requested_price        numeric DEFAULT NULL,    -- the NEW price the client should pay
    p_reason                 text    DEFAULT NULL,
    p_by                     integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_dept integer; v_original numeric; v_status integer; v_net_paid numeric; v_id integer;
BEGIN
    IF (p_enrollment_id IS NULL) = (p_counselling_booking_id IS NULL) THEN
        RETURN lkp.fn_fail('target_required', 'Choose either an enrollment or a counselling session.');
    END IF;
    p_reason := nullif(btrim(p_reason), '');
    IF p_reason IS NULL THEN RETURN lkp.fn_fail('reason_required', 'A reason is required for a discount.'); END IF;

    IF p_enrollment_id IS NOT NULL THEN
        v_dept := 1;
        IF NOT sst.fn_has_access(p_by, 'Service') THEN RETURN lkp.fn_fail('no_service_access', 'You do not have access to the Support Service part.'); END IF;
        SELECT agreed_price, status_id INTO v_original, v_status FROM prg.enrollments WHERE id = p_enrollment_id AND is_active;
        IF v_original IS NULL THEN RETURN lkp.fn_fail('enrollment_not_found', 'Enrollment not found.'); END IF;
        IF v_status NOT IN (1, 2, 3) THEN
            RETURN lkp.fn_fail('status_invalid', 'Discounts are possible only for Applied, Confirmed or Attending enrollments.');
        END IF;
        SELECT net_paid INTO v_net_paid FROM fin.vw_enrollment_balances WHERE enrollment_id = p_enrollment_id;
        IF EXISTS (SELECT 1 FROM fin.discount_requests WHERE enrollment_id = p_enrollment_id AND status = 'Pending') THEN
            RETURN lkp.fn_fail('request_pending', 'A discount request for this enrollment is already waiting for approval.');
        END IF;
    ELSE
        v_dept := 2;
        IF NOT sst.fn_has_access(p_by, 'Counselling') THEN RETURN lkp.fn_fail('no_counselling_access', 'You do not have access to the Counselling part.'); END IF;
        -- A session's price is set by the centre (the therapist's price for that session type), so a
        -- discount request on a session is answered in the counselling module instead.
        RETURN lkp.fn_fail('counselling_discount_elsewhere', 'A session price is set in the counselling module.');
        SELECT price, session_status_id INTO v_original, v_status FROM cns.sessions WHERE id = p_counselling_booking_id;
        IF v_original IS NULL THEN RETURN lkp.fn_fail('session_not_found', 'Counselling session not found.'); END IF;
        IF v_status NOT IN (1, 2) THEN
            RETURN lkp.fn_fail('status_invalid', 'Discounts are possible only for Booked or Attended sessions.');
        END IF;
        SELECT net_paid INTO v_net_paid FROM cns.vw_session_balances WHERE session_id = p_counselling_booking_id;
        IF EXISTS (SELECT 1 FROM fin.discount_requests WHERE counselling_booking_id = p_counselling_booking_id AND status = 'Pending') THEN
            RETURN lkp.fn_fail('request_pending', 'A discount request for this session is already waiting for approval.');
        END IF;
    END IF;

    IF p_requested_price IS NULL OR p_requested_price < 0 OR p_requested_price >= v_original THEN
        RETURN lkp.fn_fail('price_invalid', 'The new price must be lower than ' || v_original || ' and not negative.');
    END IF;
    IF p_requested_price < coalesce(v_net_paid, 0) THEN
        RETURN lkp.fn_fail('below_paid', 'The client already paid ' || v_net_paid || ' - the new price cannot be lower than that.');
    END IF;

    INSERT INTO fin.discount_requests (department_id, enrollment_id, counselling_booking_id, original_price, requested_price, reason, created_by_id)
    VALUES (v_dept, p_enrollment_id, p_counselling_booking_id, v_original, p_requested_price, p_reason, p_by)
    RETURNING id INTO v_id;
    RETURN lkp.fn_ok('Discount request sent to the manager for approval.', jsonb_build_object('request_id', v_id));
EXCEPTION WHEN unique_violation THEN
    RETURN lkp.fn_fail('request_pending', 'A discount request for this item is already waiting for approval.');
END $$;

-- A manager approves or rejects. On approval the discount is applied; the price must not have changed meanwhile.
CREATE OR REPLACE FUNCTION fin.decide_discount_request(
    p_request_id    integer,
    p_decision      text,                 -- Approved / Rejected (Approve / Reject also accepted)
    p_decision_note text    DEFAULT NULL,
    p_by            integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE d record; v_current numeric; v_status integer; v_net_paid numeric; v_now timestamp := lkp.fn_now();
BEGIN
    p_decision := CASE WHEN p_decision IN ('Approved', 'Approve') THEN 'Approved' WHEN p_decision IN ('Rejected', 'Reject') THEN 'Rejected' END;
    IF p_decision IS NULL THEN RETURN lkp.fn_fail('decision_invalid', 'Decision must be Approved or Rejected.'); END IF;
    IF NOT sst.fn_has_access(p_by, 'Manager') THEN RETURN lkp.fn_fail('manager_only', 'Only a manager can approve or reject discounts.'); END IF;

    SELECT * INTO d FROM fin.discount_requests WHERE id = p_request_id FOR UPDATE;
    IF d.id IS NULL THEN RETURN lkp.fn_fail('request_not_found', 'Request not found.'); END IF;
    IF d.status <> 'Pending' THEN RETURN lkp.fn_fail('already_decided', 'This request was already ' || lower(d.status) || '.'); END IF;

    IF p_decision = 'Approved' THEN
        IF d.enrollment_id IS NOT NULL THEN
            SELECT agreed_price, status_id INTO v_current, v_status FROM prg.enrollments WHERE id = d.enrollment_id AND is_active FOR UPDATE;
            SELECT net_paid INTO v_net_paid FROM fin.vw_enrollment_balances WHERE enrollment_id = d.enrollment_id;
            IF v_status IS NULL OR v_status NOT IN (1, 2, 3) THEN
                RETURN lkp.fn_fail('target_inactive', 'The enrollment is no longer active - the request cannot be approved.');
            END IF;
        ELSE
            RETURN lkp.fn_fail('counselling_discount_elsewhere', 'A session price is set in the counselling module.');
            SELECT price, session_status_id INTO v_current, v_status FROM cns.sessions WHERE id = d.counselling_booking_id FOR UPDATE;
            SELECT net_paid INTO v_net_paid FROM cns.vw_session_balances WHERE session_id = d.counselling_booking_id;
            IF v_status IS NULL OR v_status NOT IN (1, 2) THEN
                RETURN lkp.fn_fail('target_inactive', 'The session is cancelled or rescheduled - the request cannot be approved.');
            END IF;
        END IF;
        IF v_current <> d.original_price THEN
            RETURN lkp.fn_fail('price_changed', 'The price changed after the request was made. Please request again.');
        END IF;
        IF coalesce(v_net_paid, 0) > d.requested_price THEN
            RETURN lkp.fn_fail('below_paid', 'The client already paid more than the requested price.');
        END IF;

        IF d.enrollment_id IS NOT NULL THEN
            UPDATE prg.enrollments
               SET discount_amount = d.original_price - d.requested_price, discount_reason = d.reason, discount_request_id = d.id, modified_by_id = p_by
             WHERE id = d.enrollment_id;
        ELSE
            UPDATE cns.sessions
               SET discount_amount = d.original_price - d.requested_price, discount_reason = d.reason, discount_request_id = d.id, modified_by_id = p_by
             WHERE id = d.counselling_booking_id;
        END IF;
    END IF;

    UPDATE fin.discount_requests
       SET status = p_decision, decided_by_staff_id = p_by, decided_by_email = (SELECT email FROM sst.support_team WHERE id = p_by),
           decided_at = v_now, decision_note = nullif(btrim(p_decision_note), ''), modified_by_id = p_by
     WHERE id = p_request_id;
    RETURN lkp.fn_ok(CASE WHEN p_decision = 'Approved' THEN 'Discount approved and applied.' ELSE 'Discount rejected.' END);
END $$;

-- =====================================================================================================
-- 5. OPENING BALANCES (managers): the money in each cash box / bank / wallet on the day the system starts
-- =====================================================================================================
CREATE OR REPLACE FUNCTION fin.set_opening_balance(p_payment_method_id integer, p_opening_balance numeric, p_as_of_date date, p_by integer)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Manager') THEN RETURN lkp.fn_fail('manager_only', 'Only a manager can set opening balances.'); END IF;
    IF NOT EXISTS (SELECT 1 FROM lkp.payment_methods WHERE id = p_payment_method_id) THEN
        RETURN lkp.fn_fail('payment_method_invalid', 'Invalid payment method.');
    END IF;
    IF p_opening_balance IS NULL THEN RETURN lkp.fn_fail('amount_required', 'The opening balance is required.'); END IF;
    INSERT INTO fin.opening_balances (payment_method_id, opening_balance, as_of_date, modified_at, modified_by_id)
    VALUES (p_payment_method_id, p_opening_balance, p_as_of_date, lkp.fn_now(), p_by)
    ON CONFLICT (payment_method_id) DO UPDATE
       SET opening_balance = excluded.opening_balance, as_of_date = excluded.as_of_date,
           modified_at = excluded.modified_at, modified_by_id = excluded.modified_by_id;
    RETURN lkp.fn_ok('Opening balance saved.');
END $$;

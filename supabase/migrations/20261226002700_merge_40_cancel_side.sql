-- =====================================================================================
-- 25. Two kinds of cancellation: "Cancelled by the client" and "Cancelled by the Service".
--     The status stays ONE (5 = Cancelled, so all counts / seats / money rules stay the same);
--     a new column says WHO cancelled. Old cancellations keep it empty (shown as plain "Cancelled").
-- =====================================================================================
ALTER TABLE prg.enrollments ADD COLUMN cancelled_by text
    CONSTRAINT ck_enrollments_cancelled_by CHECK (cancelled_by IN ('Client', 'Service'));
ALTER TABLE prg.enrollments ADD CONSTRAINT ck_enrollments_cancelled_by_status CHECK (cancelled_by IS NULL OR status_id = 5);
ALTER TABLE prg.enrollment_status_history ADD COLUMN cancelled_by text
    CONSTRAINT ck_esh_cancelled_by CHECK (cancelled_by IN ('Client', 'Service'));

-- ---------- the status rule: a cancellation must say who cancelled ----------
DROP FUNCTION api.enrollment_change_status(integer, integer, text);
DROP FUNCTION prg.change_enrollment_status(integer, integer, text, integer);

CREATE OR REPLACE FUNCTION prg.change_enrollment_status(
    p_enrollment_id integer,
    p_new_status_id integer,
    p_reason        text    DEFAULT NULL,      -- required when cancelling
    p_cancelled_by  text    DEFAULT NULL,      -- required when cancelling: 'Client' or 'Service'
    p_by            integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_old integer; v_round integer; v_cap integer; v_taken integer; v_now timestamp := lkp.fn_now(); v_start date; v_end date;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Service') THEN RETURN lkp.fn_fail('no_service_access', 'You do not have access to the Support Service part.'); END IF;
    SELECT status_id, round_id INTO v_old, v_round FROM prg.enrollments WHERE id = p_enrollment_id AND is_active;
    IF v_old IS NULL THEN RETURN lkp.fn_fail('enrollment_not_found', 'Enrollment not found.'); END IF;
    IF (v_old, p_new_status_id) NOT IN ((1, 2), (1, 5), (2, 3), (2, 5), (3, 4), (3, 5)) THEN
        RETURN lkp.fn_fail('status_move_invalid', 'This status change is not allowed from the current status.');
    END IF;
    p_reason := nullif(btrim(p_reason), '');
    IF p_new_status_id = 5 AND p_reason IS NULL THEN RETURN lkp.fn_fail('reason_required', 'A cancellation reason is required.'); END IF;
    IF p_new_status_id = 5 AND p_cancelled_by IS DISTINCT FROM 'Client' AND p_cancelled_by IS DISTINCT FROM 'Service' THEN
        RETURN lkp.fn_fail('cancel_side_required', 'Choose who cancelled: the client or the Service.');
    END IF;
    IF p_new_status_id <> 5 THEN p_cancelled_by := NULL; END IF;

    -- attending only after the round starts, graduated only after it ends
    IF p_new_status_id IN (3, 4) THEN
        SELECT start_date, end_date INTO v_start, v_end FROM prg.rounds WHERE id = v_round;
        IF p_new_status_id = 3 AND (v_start IS NULL OR lkp.fn_today() < v_start) THEN
            RETURN lkp.fn_fail('round_not_started', 'The round has not started yet' || coalesce(' (it starts on ' || v_start || ')', ' (no start date is set)') || '.')
                   || jsonb_build_object('start_date', v_start);
        END IF;
        IF p_new_status_id = 4 AND (v_end IS NULL OR lkp.fn_today() < v_end) THEN
            RETURN lkp.fn_fail('round_not_ended', 'The round has not ended yet' || coalesce(' (it ends on ' || v_end || ')', ' (no end date is set)') || '.')
                   || jsonb_build_object('end_date', v_end);
        END IF;
    END IF;

    IF p_new_status_id = 2 THEN
        -- lock the round: two receptionists cannot take the last seat at the same moment
        SELECT max_capacity INTO v_cap FROM prg.rounds WHERE id = v_round FOR UPDATE;
        SELECT count(*) INTO v_taken FROM prg.enrollments WHERE round_id = v_round AND is_active AND status_id IN (2, 3, 4);
        IF v_cap IS NOT NULL AND v_taken >= v_cap THEN
            RETURN lkp.fn_fail('round_full', 'The round is full (' || v_cap || ' seats).');
        END IF;
    END IF;

    UPDATE prg.enrollments
       SET status_id           = p_new_status_id,
           confirmed_at        = CASE WHEN p_new_status_id = 2 THEN v_now ELSE confirmed_at END,
           completed_at        = CASE WHEN p_new_status_id = 4 THEN v_now ELSE completed_at END,
           cancelled_at        = CASE WHEN p_new_status_id = 5 THEN v_now ELSE cancelled_at END,
           cancellation_reason = CASE WHEN p_new_status_id = 5 THEN p_reason ELSE cancellation_reason END,
           cancelled_by        = p_cancelled_by,
           modified_by_id      = p_by
     WHERE id = p_enrollment_id;
    INSERT INTO prg.enrollment_status_history (enrollment_id, from_status_id, to_status_id, changed_by_id, reason, cancelled_by)
    VALUES (p_enrollment_id, v_old, p_new_status_id, p_by, p_reason, p_cancelled_by);

    -- a cancelled enrollment cannot keep a pending discount request
    IF p_new_status_id = 5 THEN
        UPDATE fin.discount_requests
           SET status = 'Rejected', decided_at = v_now, decided_by_email = '(system)', decided_by_staff_id = p_by,
               decision_note = 'Enrollment cancelled', modified_by_id = p_by
         WHERE enrollment_id = p_enrollment_id AND status = 'Pending';
    END IF;
    RETURN lkp.fn_ok('Status changed.');
END $$;
REVOKE ALL ON FUNCTION prg.change_enrollment_status(integer, integer, text, text, integer) FROM PUBLIC;
SELECT lkp.make_api_wrapper('enrollment_change_status');

-- ---------- the views show who cancelled ----------
DO $$
DECLARE v text := pg_get_viewdef('fin.vw_enrollment_balances'::regclass);
BEGIN
    IF position('AS payment_status' IN v) = 0 THEN RAISE EXCEPTION 'vw_enrollment_balances: payment_status not found'; END IF;
    v := regexp_replace(v, 'AS payment_status', 'AS payment_status, e.cancelled_by');
    EXECUTE 'CREATE OR REPLACE VIEW fin.vw_enrollment_balances AS ' || v;
END $$;
CREATE OR REPLACE VIEW api.enrollment_balances AS
SELECT * FROM fin.vw_enrollment_balances WHERE (SELECT sst.fn_i_can_any(ARRAY['Service', 'Manager']));

CREATE OR REPLACE VIEW api.enrollment_status_history AS
SELECT h.id, h.enrollment_id, h.from_status_id, f.status_name AS from_status, h.to_status_id, t.status_name AS to_status,
       h.changed_at, s.full_name AS changed_by, h.reason, h.cancelled_by
FROM prg.enrollment_status_history h
LEFT JOIN lkp.enrollment_statuses f ON f.id = h.from_status_id
JOIN lkp.enrollment_statuses t ON t.id = h.to_status_id
LEFT JOIN sst.support_team s ON s.id = h.changed_by_id
WHERE (SELECT sst.fn_i_can_any(ARRAY['Service', 'Manager']));

-- =====================================================================================================
-- SUPPORT SERVICE + COUNSELLING  |  migration 12: who can join a round, and rounds that end by themselves
--   * A person can be added ONLY to a round that is "Open for Registration" or "Running",
--     and whose end date has not passed. Planned, Completed, Cancelled or ended rounds refuse.
--   * After its end date, a round becomes "Completed" by itself:
--       - every night (Supabase job, pg_cron), and
--       - each time the website opens the rounds (api.rounds_close_ended), so the status is never late.
--   * The public request form only lists Open / Running rounds that have not ended.
-- =====================================================================================================

-- ---------- 1. close the rounds whose end date has passed ----------
CREATE OR REPLACE FUNCTION prg.fn_close_ended_rounds() RETURNS integer
LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE n integer;
BEGIN
    UPDATE prg.rounds
       SET round_status_id = 4, modified_at = lkp.fn_now()
     WHERE is_active AND round_status_id IN (1, 2, 3)
       AND end_date IS NOT NULL AND end_date < lkp.fn_today();
    GET DIAGNOSTICS n = ROW_COUNT;
    RETURN n;
END $$;

-- the same, for the website (any signed-in Service or Manager user may run it: it only applies the date rule)
CREATE OR REPLACE FUNCTION prg.close_ended_rounds(p_by integer DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE n integer;
BEGIN
    IF NOT (sst.fn_has_access(p_by, 'Service') OR sst.fn_has_access(p_by, 'Manager')) THEN
        RETURN lkp.fn_fail('no_service_access', 'You do not have access to the Support Service part.');
    END IF;
    n := prg.fn_close_ended_rounds();
    RETURN lkp.fn_ok(n || ' round(s) completed by their end date.', jsonb_build_object('closed', n));
END $$;

INSERT INTO lkp.api_map (api_name, rule_name) VALUES ('rounds_close_ended', 'prg.close_ended_rounds');
SELECT lkp.make_api_wrapper('rounds_close_ended');
REVOKE ALL ON FUNCTION prg.fn_close_ended_rounds(), prg.close_ended_rounds(integer) FROM PUBLIC;

-- ---------- 2. enrollments: only Open / Running rounds that have not ended ----------
CREATE OR REPLACE FUNCTION prg.create_enrollment(
    p_person_id  integer,
    p_round_id   integer,
    p_applied_at timestamp DEFAULT NULL,      -- NULL = now (pass the form submission time)
    p_notes      text      DEFAULT NULL,
    p_by         integer   DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_price numeric; v_status integer; v_id integer; v_cap integer; v_taken integer; v_end date;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Service') THEN RETURN lkp.fn_fail('no_service_access', 'You do not have access to the Support Service part.'); END IF;
    IF NOT EXISTS (SELECT 1 FROM prg.persons WHERE id = p_person_id AND is_active) THEN
        RETURN lkp.fn_fail('person_not_found', 'Person not found or inactive.');
    END IF;
    -- the round row is locked: two people cannot take the last seat at the same moment
    SELECT price, round_status_id, max_capacity, end_date INTO v_price, v_status, v_cap, v_end
    FROM prg.rounds WHERE id = p_round_id AND is_active FOR UPDATE;
    IF v_price IS NULL THEN RETURN lkp.fn_fail('round_not_found', 'Round not found or inactive.'); END IF;

    -- the end date has passed: the round is completed now, and nobody can join
    IF v_end IS NOT NULL AND v_end < lkp.fn_today() THEN
        IF v_status IN (1, 2, 3) THEN
            UPDATE prg.rounds SET round_status_id = 4, modified_at = lkp.fn_now() WHERE id = p_round_id;
        END IF;
        RETURN lkp.fn_fail('round_ended', 'This round ended on ' || v_end || '. Nobody can be added.') || jsonb_build_object('end_date', v_end);
    END IF;
    IF v_status IN (4, 5) THEN RETURN lkp.fn_fail('round_closed', 'This round is completed or cancelled.'); END IF;
    IF v_status = 1 THEN
        RETURN lkp.fn_fail('round_planned', 'This round is only planned. A manager must open it for registration first.');
    END IF;

    SELECT id INTO v_id FROM prg.enrollments WHERE person_id = p_person_id AND round_id = p_round_id AND status_id <> 5 AND is_active;
    IF v_id IS NOT NULL THEN
        RETURN lkp.fn_fail('already_enrolled', 'This person is already enrolled in this round.') || jsonb_build_object('enrollment_id', v_id);
    END IF;
    SELECT count(*) INTO v_taken FROM prg.enrollments WHERE round_id = p_round_id AND is_active AND status_id IN (2, 3, 4);
    IF v_cap IS NOT NULL AND v_taken >= v_cap THEN
        RETURN lkp.fn_fail('round_full', 'The round is full (' || v_cap || ' seats).');
    END IF;

    INSERT INTO prg.enrollments (person_id, round_id, status_id, applied_at, agreed_price, notes, created_by_id)
    VALUES (p_person_id, p_round_id, 1, coalesce(p_applied_at, lkp.fn_now()), v_price, nullif(btrim(p_notes), ''), p_by)
    RETURNING id INTO v_id;
    INSERT INTO prg.enrollment_status_history (enrollment_id, from_status_id, to_status_id, changed_by_id, reason)
    VALUES (v_id, NULL, 1, p_by, 'Application received');
    RETURN lkp.fn_ok('Enrollment created (Applied).', jsonb_build_object('enrollment_id', v_id));
EXCEPTION WHEN unique_violation THEN
    -- the same person was enrolled at the same moment by somebody else
    SELECT id INTO v_id FROM prg.enrollments WHERE person_id = p_person_id AND round_id = p_round_id AND status_id <> 5 AND is_active;
    RETURN lkp.fn_fail('already_enrolled', 'This person is already enrolled in this round.') || jsonb_build_object('enrollment_id', v_id);
END $$;

-- ---------- 3. the public request form lists only rounds that people can join ----------
CREATE OR REPLACE FUNCTION stg.fn_open_choices()
RETURNS TABLE (round_id integer, choice_label text, content_name text, content_type text, start_date date, price numeric)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
    SELECT s.round_id, s.form_choice_label, s.content_name, s.content_type, s.start_date, s.price
    FROM prg.vw_round_summary s
    WHERE s.is_active AND s.content_is_active AND s.round_status_id IN (2, 3)
      AND (s.end_date IS NULL OR s.end_date >= lkp.fn_today())
      AND s.form_choice_label IS NOT NULL
      AND (s.seats_left IS NULL OR s.seats_left > 0)
    ORDER BY s.start_date NULLS LAST, s.form_choice_label
$$;

-- ---------- 4. the nightly job (only where pg_cron exists, e.g. Supabase; skipped on the local test database) ----------
-- 22:05 UTC = 00:05 in Cairo (winter) / 01:05 (summer). The website also closes ended rounds when it opens them.
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_catalog.pg_available_extensions WHERE name = 'pg_cron') THEN
        BEGIN
            CREATE EXTENSION IF NOT EXISTS pg_cron;
            PERFORM cron.schedule('close-ended-rounds', '5 22 * * *', 'SELECT prg.fn_close_ended_rounds()');
        EXCEPTION WHEN OTHERS THEN
            RAISE NOTICE 'Nightly job not created (%): the website still closes ended rounds when it opens them.', SQLERRM;
        END;
    ELSE
        RAISE NOTICE 'pg_cron is not available here: nightly job skipped.';
    END IF;
END $$;

-- close the rounds that already ended
SELECT prg.fn_close_ended_rounds();

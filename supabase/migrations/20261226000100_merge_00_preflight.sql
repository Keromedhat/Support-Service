-- =====================================================================================================
-- MERGED SYSTEM  |  migration 1: preflight
--
-- This migration set is the SECOND half of the merge. It assumes the centre's own database is already
-- in the project (schemas core, booking, finance, comms, audit, util) - that is the database with the
-- real beneficiaries, sessions and money, and it is NOT recreated here.
--
-- If you are building a brand-new project instead, run the centre's own files first, in this order:
--   db/centre-baseline/01-new-project/001..007.sql
--   db/centre-baseline/02-updates/updates.sql, counselor_shares.sql, dashboard_layout.sql,
--                                workspace_features.sql, counselor_settlements_audit.sql, record_archive.sql
--   db/centre-baseline/03-admin/create_admin_template.sql   (after creating the admin login)
--   db/centre-baseline/04-beneficiary-links/...             (the beneficiaries + the counsellor links)
-- then run the migrations in supabase/migrations/ in name order.
--
-- Running this on the live centre project: nothing is dropped, nothing is rewritten. The 381
-- beneficiaries, the sessions, the bookings and the money stay exactly where they are.
-- =====================================================================================================

DO $$
DECLARE missing text[] := ARRAY[]::text[];
        t text;
BEGIN
    FOREACH t IN ARRAY ARRAY['core.beneficiaries', 'core.therapists', 'core.admins', 'booking.bookings',
                             'finance.payments', 'finance.accounts', 'audit.log']
    LOOP
        IF to_regclass(t) IS NULL THEN missing := missing || t; END IF;
    END LOOP;

    IF array_length(missing, 1) > 0 THEN
        RAISE EXCEPTION
            'The centre database is not in this project yet (missing: %). Run db/centre-baseline/ first - see the top of this file.',
            array_to_string(missing, ', ');
    END IF;
END $$;

CREATE SCHEMA IF NOT EXISTS lkp;
CREATE SCHEMA IF NOT EXISTS sst;
CREATE SCHEMA IF NOT EXISTS prg;
CREATE SCHEMA IF NOT EXISTS fin;
CREATE SCHEMA IF NOT EXISTS stg;
CREATE SCHEMA IF NOT EXISTS logs;
CREATE SCHEMA IF NOT EXISTS api;

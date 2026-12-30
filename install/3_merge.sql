-- =============================================================================================
--  INSTALL 3 of 3 — THE MERGE (courses + centre in one database)
--  64 migrations in filename order: one schema, one people table, one cash book, one set of accounts.
--
--  Run it in the Supabase SQL Editor as ONE paste, in this order:
--      1_centre_baseline.sql  ->  2_centre_admin.sql  ->  3_merge.sql
--  Read install/README.md first: it says how to check each step and what to do when one fails.
--  Nothing here touches a project that is already installed: each bundle stops with a clear
--  message instead of half-applying itself.
-- =============================================================================================

-- ---------- guard: the centre must be there and the merge must NOT be there ----------
do $$
begin
  if to_regclass('core.admins') is null or to_regclass('core.beneficiaries') is null then
    raise exception 'The centre database is not there yet. Run install/1_centre_baseline.sql first.';
  end if;
  if to_regclass('prg.persons') is not null then
    raise exception 'The merge already ran on this project (prg.persons exists). Nothing was changed.';
  end if;
  raise notice 'Bundle 3: merging the courses system into the centre database.';
end $$;

-- =====================================================================================
-- FILE: supabase/migrations/20261226000100_merge_00_preflight.sql
-- =====================================================================================
begin;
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
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261226000200_merge_10_courses_tables.sql
-- =====================================================================================
begin;
-- =====================================================================================================
-- MERGED SYSTEM  |  migration 2: the courses module tables
--
-- Ported from the Support Service database (schemas lkp / sst / prg / fin / stg / logs). Same tables,
-- same rules. Changes made for the merge, and nothing else:
--   * the courses' own counselling tables (cns.*) are NOT created: the centre's counselling model
--     (booking.bookings, core.beneficiaries, core.therapists) is the only one. Migration 4 builds a
--     read-only cns schema on top of it so the courses' reporting keeps working unchanged.
--   * every link that pointed at cns.sessions now points at booking.bookings (counselling_booking_id).
--   * prg.persons may hold a person with no mobile number, because the centre's list arrives name-only.
--   * people, accounts and money are joined to the centre in migrations 30-33 (unify_*).
-- =====================================================================================================

-- =====================================================================================================
-- SUPPORT SERVICE + COUNSELLING  |  PostgreSQL / Supabase  |  migration 1: schemas, settings, lookups, tables
-- Converted from SupportService_Full_Database_v2.sql (SQL Server). Same tables, same rules.
--
-- CONVENTIONS
--   * Names are snake_case (PostgreSQL style). Primary key of every table is "id".
--   * Nothing is deleted from business tables: is_active = false, ledger rows / payouts are voided.
--   * Times are LOCAL wall-clock times of the organization (setting 'TimeZone', default Africa/Cairo),
--     stored as "timestamp" (without time zone) - the same meaning as DATETIME2 in the old database.
--   * created_by_id / modified_by_id are filled automatically with the signed-in staff member.
--   * Lookup tables have name_ar (Arabic name) for the English + Arabic website.
--   * The website NEVER touches these tables directly: it uses the "api" schema (migration 3+).
-- =====================================================================================================

CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions;

CREATE SCHEMA IF NOT EXISTS lkp;    -- lookups and settings
CREATE SCHEMA IF NOT EXISTS sst;    -- staff accounts
CREATE SCHEMA IF NOT EXISTS prg;    -- people, courses, rounds, enrollments
CREATE SCHEMA IF NOT EXISTS fin;    -- finance
CREATE SCHEMA IF NOT EXISTS stg;    -- incoming request forms
CREATE SCHEMA IF NOT EXISTS logs;   -- activity log and change history
CREATE SCHEMA IF NOT EXISTS api;    -- the ONLY schema the website can reach

-- Nobody but the owner may use the private schemas (the api schema is opened in a later migration).
REVOKE ALL ON SCHEMA lkp, sst, prg, fin, stg, logs FROM PUBLIC;

-- =====================================================================================================
-- 1. SETTINGS, CLOCK, CODE COUNTERS
-- =====================================================================================================
CREATE TABLE lkp.app_settings
(
    setting_key   text PRIMARY KEY,
    setting_value text,
    description   text,
    modified_at   timestamp(3)
);

INSERT INTO lkp.app_settings (setting_key, setting_value, description) VALUES
    ('OrganizationName',      'My Organization', 'Shown on the website and reports'),
    ('CurrencyCode',          'EGP',             'Single currency used by this installation'),
    ('DefaultCountryCode',    '20',              'Digits only, no +. Completes mobile numbers typed without a country code'),
    ('TimeZone',              'Africa/Cairo',    'IANA time zone name. All "now" values use it'),
    ('DefaultSessionMinutes', '50',              'Default counselling session length in minutes'),
    ('MinPasswordLength',     '8',               'Minimum password length for staff accounts');

-- Local "now" / "today" in the organization's time zone (the server itself runs in UTC).
CREATE OR REPLACE FUNCTION lkp.fn_now() RETURNS timestamp(3)
LANGUAGE sql STABLE SET search_path = '' AS $$
    SELECT (now() AT TIME ZONE coalesce(
              (SELECT s.setting_value FROM lkp.app_settings s
                WHERE s.setting_key = 'TimeZone'
                  AND EXISTS (SELECT 1 FROM pg_catalog.pg_timezone_names z WHERE z.name = s.setting_value)),
              'UTC'))::timestamp(3)
$$;

CREATE OR REPLACE FUNCTION lkp.fn_today() RETURNS date
LANGUAGE sql STABLE SET search_path = '' AS $$
    SELECT lkp.fn_now()::date
$$;

CREATE TABLE lkp.code_counters
(
    counter_name text PRIMARY KEY,
    last_value   integer NOT NULL DEFAULT 0
);

-- =====================================================================================================
-- 2. LOOKUP TABLES (dropdowns). FIXED-ID tables: the rules rely on the ids - rename, never renumber.
-- =====================================================================================================
CREATE TABLE lkp.content_types
(
    id          integer GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    type_name   text    NOT NULL UNIQUE,
    name_ar     text,
    code_prefix text    NOT NULL UNIQUE,
    sort_order  integer NOT NULL DEFAULT 0,
    is_active   boolean NOT NULL DEFAULT true,
    created_at  timestamp(3) NOT NULL DEFAULT lkp.fn_now()
);
INSERT INTO lkp.content_types (id, type_name, code_prefix, sort_order) OVERRIDING SYSTEM VALUE VALUES
    (1, 'Course', 'C', 1), (2, 'Seminar', 'S', 2), (3, 'Conference', 'CONF', 3), (4, 'Session', 'SESS', 4);

CREATE TABLE lkp.segment_types
(
    id           integer GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    segment_name text    NOT NULL UNIQUE,
    name_ar      text,
    sort_order   integer NOT NULL DEFAULT 0,
    is_active    boolean NOT NULL DEFAULT true,
    created_at   timestamp(3) NOT NULL DEFAULT lkp.fn_now()
);
INSERT INTO lkp.segment_types (id, segment_name, sort_order) OVERRIDING SYSTEM VALUE VALUES
    (1, 'Family', 1), (2, 'Adults', 2), (3, 'Teenagers', 3), (4, 'Children', 4), (5, 'Babies', 5);

CREATE TABLE lkp.enrollment_statuses
(
    id          integer PRIMARY KEY,
    status_name text    NOT NULL UNIQUE,
    name_ar     text,
    sort_order  integer NOT NULL,
    is_final    boolean NOT NULL DEFAULT false
);
INSERT INTO lkp.enrollment_statuses (id, status_name, sort_order, is_final) VALUES
    (1, 'Applied', 1, false), (2, 'Confirmed', 2, false), (3, 'Attending', 3, false),
    (4, 'Graduated', 4, true), (5, 'Cancelled', 5, true);

CREATE TABLE lkp.round_statuses
(
    id          integer PRIMARY KEY,
    status_name text NOT NULL UNIQUE,
    name_ar     text
);
INSERT INTO lkp.round_statuses (id, status_name) VALUES
    (1, 'Planned'), (2, 'Open for Registration'), (3, 'Running'), (4, 'Completed'), (5, 'Cancelled');

CREATE TABLE lkp.cash_flow_types
(
    id          integer PRIMARY KEY,
    flow_name   text    NOT NULL UNIQUE,
    name_ar     text,
    sign_factor integer NOT NULL CHECK (sign_factor IN (1, -1))
);
INSERT INTO lkp.cash_flow_types (id, flow_name, sign_factor) VALUES (1, 'Cash In', 1), (2, 'Cash Out', -1);

CREATE TABLE lkp.payment_methods
(
    id          integer GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    method_name text    NOT NULL UNIQUE,
    name_ar     text,
    sort_order  integer NOT NULL DEFAULT 0,
    is_active   boolean NOT NULL DEFAULT true,
    created_at  timestamp(3) NOT NULL DEFAULT lkp.fn_now()
);
INSERT INTO lkp.payment_methods (id, method_name, sort_order) OVERRIDING SYSTEM VALUE VALUES
    (1, 'Cash', 1), (2, 'Bank Transfer', 2), (3, 'Mobile Wallet', 3);

CREATE TABLE lkp.person_roles
(
    id         integer GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    role_name  text    NOT NULL UNIQUE,
    name_ar    text,
    is_active  boolean NOT NULL DEFAULT true,
    created_at timestamp(3) NOT NULL DEFAULT lkp.fn_now()
);
INSERT INTO lkp.person_roles (id, role_name) OVERRIDING SYSTEM VALUE VALUES (1, 'Member'), (2, 'Instructor'), (3, 'Counsellor');

CREATE TABLE lkp.user_levels
(
    id          integer PRIMARY KEY,
    level_name  text NOT NULL UNIQUE,
    name_ar     text,
    code_prefix text NOT NULL UNIQUE
);
INSERT INTO lkp.user_levels (id, level_name, code_prefix) VALUES (1, 'Manager', 'MGR'), (2, 'Receptionist', 'REC');

CREATE TABLE lkp.attendance_statuses
(
    id          integer PRIMARY KEY,
    status_name text NOT NULL UNIQUE,
    name_ar     text
);
INSERT INTO lkp.attendance_statuses (id, status_name) VALUES (1, 'Present'), (2, 'Absent'), (3, 'Excused'), (4, 'Late');

CREATE TABLE lkp.attachment_types
(
    id        integer GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    type_name text    NOT NULL UNIQUE,
    name_ar   text,
    is_active boolean NOT NULL DEFAULT true
);
INSERT INTO lkp.attachment_types (id, type_name) OVERRIDING SYSTEM VALUE VALUES
    (1, 'National ID copy'), (2, 'Payment receipt'), (3, 'Photo'), (4, 'Contract / form'), (5, 'Other');

CREATE TABLE lkp.departments
(
    id              integer PRIMARY KEY,
    department_name text NOT NULL UNIQUE,
    name_ar         text
);
INSERT INTO lkp.departments (id, department_name) VALUES (1, 'Service'), (2, 'Counselling'), (3, 'Shared');

CREATE TABLE lkp.session_statuses
(
    id               integer PRIMARY KEY,
    status_name      text    NOT NULL UNIQUE,
    name_ar          text,
    needs_reason     boolean NOT NULL DEFAULT false,
    blocks_time_slot boolean NOT NULL DEFAULT false   -- the counsellor is busy at that time
);
INSERT INTO lkp.session_statuses (id, status_name, needs_reason, blocks_time_slot) VALUES
    (1, 'Booked', false, true), (2, 'Attended', false, true), (3, 'Cancelled by client', true, false),
    (4, 'Cancelled by counsellor', true, false), (5, 'No-show', false, true), (6, 'Rescheduled', false, false);

CREATE TABLE lkp.emergency_flags
(
    id        integer PRIMARY KEY,
    flag_name text NOT NULL UNIQUE,
    name_ar   text
);
INSERT INTO lkp.emergency_flags (id, flag_name) VALUES (1, 'Not urgent'), (2, 'Urgent');

CREATE TABLE lkp.counselling_formats
(
    id          integer GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    format_name text    NOT NULL UNIQUE,
    name_ar     text,
    sort_order  integer NOT NULL DEFAULT 0,
    is_active   boolean NOT NULL DEFAULT true
);
INSERT INTO lkp.counselling_formats (id, format_name, sort_order) OVERRIDING SYSTEM VALUE VALUES (1, 'Individual', 1), (2, 'Couples', 2);

CREATE TABLE lkp.age_groups
(
    id             integer GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    age_group_name text    NOT NULL UNIQUE,
    name_ar        text,
    sort_order     integer NOT NULL DEFAULT 0,
    is_active      boolean NOT NULL DEFAULT true
);
INSERT INTO lkp.age_groups (id, age_group_name, sort_order) OVERRIDING SYSTEM VALUE VALUES
    (1, 'Children', 1), (2, 'Teenager', 2), (3, 'Adult', 3), (4, 'Family', 4);

CREATE TABLE lkp.delivery_modes
(
    id         integer GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    mode_name  text    NOT NULL UNIQUE,
    name_ar    text,
    sort_order integer NOT NULL DEFAULT 0,
    is_active  boolean NOT NULL DEFAULT true
);
INSERT INTO lkp.delivery_modes (id, mode_name, sort_order) OVERRIDING SYSTEM VALUE VALUES (1, 'Online', 1), (2, 'Offline', 2);

CREATE TABLE lkp.referral_sources
(
    id          integer GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    source_name text    NOT NULL UNIQUE,
    name_ar     text,
    sort_order  integer NOT NULL DEFAULT 0,
    is_active   boolean NOT NULL DEFAULT true
);
INSERT INTO lkp.referral_sources (id, source_name, sort_order) OVERRIDING SYSTEM VALUE VALUES
    (1, 'Friend / family', 1), (2, 'Social media', 2), (3, 'Course participant', 3), (4, 'Other', 9);

-- Identity counters must continue after the seeded ids.
DO $$ BEGIN
PERFORM setval(pg_get_serial_sequence('lkp.content_types', 'id'), (SELECT max(id) FROM lkp.content_types));
PERFORM setval(pg_get_serial_sequence('lkp.segment_types', 'id'), (SELECT max(id) FROM lkp.segment_types));
PERFORM setval(pg_get_serial_sequence('lkp.payment_methods', 'id'), (SELECT max(id) FROM lkp.payment_methods));
PERFORM setval(pg_get_serial_sequence('lkp.person_roles', 'id'), (SELECT max(id) FROM lkp.person_roles));
PERFORM setval(pg_get_serial_sequence('lkp.attachment_types', 'id'), (SELECT max(id) FROM lkp.attachment_types));
PERFORM setval(pg_get_serial_sequence('lkp.counselling_formats', 'id'), (SELECT max(id) FROM lkp.counselling_formats));
PERFORM setval(pg_get_serial_sequence('lkp.age_groups', 'id'), (SELECT max(id) FROM lkp.age_groups));
PERFORM setval(pg_get_serial_sequence('lkp.delivery_modes', 'id'), (SELECT max(id) FROM lkp.delivery_modes));
PERFORM setval(pg_get_serial_sequence('lkp.referral_sources', 'id'), (SELECT max(id) FROM lkp.referral_sources));
END $$;

-- =====================================================================================================
-- 3. STAFF + LOGIN
--    Passwords are handled by Supabase Auth (bcrypt) - this table never holds a password.
--    Staff sign in with a USERNAME: lowercase letters, digits, dot, dash, underscore; 3-30 characters;
--    unique (it is stored in lowercase, so "Rober" and "rober" can never both exist).
--    auth_user_id links the row to the Supabase login account.
-- =====================================================================================================
CREATE TABLE sst.support_team
(
    id                      integer GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    user_code               text    NOT NULL UNIQUE,                        -- generated, e.g. MGR-0001
    username                text    NOT NULL,
    full_name               text    NOT NULL,
    email                   text,                                           -- contact e-mail (optional)
    user_level_id           integer NOT NULL REFERENCES lkp.user_levels(id),
    can_use_service_app     boolean NOT NULL DEFAULT false,
    can_use_counselling_app boolean NOT NULL DEFAULT false,
    auth_user_id            uuid    UNIQUE,                                 -- the Supabase Auth account (NULL = system account)
    must_change_password    boolean NOT NULL DEFAULT true,
    password_changed_at     timestamp(3),
    last_login_at           timestamp(3),
    person_id               integer,                                        -- optional link to prg.persons (FK added below)
    join_date               date    NOT NULL DEFAULT lkp.fn_today(),
    last_working_date       date,
    is_system_account       boolean NOT NULL DEFAULT false,                 -- the automation account (cannot sign in)
    is_active               boolean NOT NULL DEFAULT true,
    created_at              timestamp(3) NOT NULL DEFAULT lkp.fn_now(),
    created_by_id           integer,
    modified_at             timestamp(3),
    modified_by_id          integer,
    CONSTRAINT ck_support_team_username CHECK (username ~ '^[a-z0-9._-]{3,30}$'),
    CONSTRAINT ck_support_team_login    CHECK (is_system_account OR auth_user_id IS NOT NULL)
);
CREATE UNIQUE INDEX ux_support_team_username ON sst.support_team (lower(username));
CREATE UNIQUE INDEX ux_support_team_email    ON sst.support_team (lower(email)) WHERE email IS NOT NULL;

-- The built-in automation account (form processing writes as this user). It cannot sign in.
INSERT INTO sst.support_team (user_code, username, full_name, user_level_id, can_use_service_app, must_change_password, is_system_account)
VALUES ('SYSTEM', 'system', 'System (automation)', 2, true, false, true);

-- =====================================================================================================
-- 4. PERSONS (one person = one id for courses AND counselling)
--    Adult : identified by the normalized mobile number (unique).
--    Child / baby (is_dependent): no mobile of their own, linked to an adult guardian.
-- =====================================================================================================
CREATE TABLE prg.persons
(
    id                    integer GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    person_code           text    NOT NULL UNIQUE,                          -- generated, e.g. P-000123
    full_name             text    NOT NULL,                                 -- Arabic or English
    is_dependent          boolean NOT NULL DEFAULT false,
    guardian_person_id    integer,
    guardian_is_dependent boolean NOT NULL DEFAULT false CHECK (NOT guardian_is_dependent), -- forces the guardian to be an adult
    mobile_e164           text,                                             -- digits only incl. country code, e.g. 201012345678
    email                 text,
    national_id           text,                                             -- SENSITIVE
    birth_date            date,
    gender                char(1) CHECK (gender IN ('M', 'F')),
    address               text,
    notes                 text,
    is_active             boolean NOT NULL DEFAULT true,
    created_at            timestamp(3) NOT NULL DEFAULT lkp.fn_now(),
    created_by_id         integer,
    modified_at           timestamp(3),
    modified_by_id        integer,
    CONSTRAINT uq_persons_id_dependent UNIQUE (id, is_dependent),
    CONSTRAINT fk_persons_guardian FOREIGN KEY (guardian_person_id, guardian_is_dependent) REFERENCES prg.persons (id, is_dependent),
    -- A person from the centre's list may arrive with a name and no phone yet (its import created name-only
    -- records). Adults may therefore have no mobile; the unique index still stops two people sharing a number.
    CONSTRAINT ck_persons_identity CHECK (
           (NOT is_dependent AND guardian_person_id IS NULL)
        OR (is_dependent     AND guardian_person_id IS NOT NULL AND mobile_e164 IS NULL AND birth_date IS NOT NULL)),
    CONSTRAINT ck_persons_mobile CHECK (mobile_e164 IS NULL OR mobile_e164 ~ '^[0-9]{8,15}$')
);

CREATE TABLE prg.person_roles
(
    id            integer GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    person_id     integer NOT NULL REFERENCES prg.persons(id),
    role_id       integer NOT NULL REFERENCES lkp.person_roles(id),
    created_at    timestamp(3) NOT NULL DEFAULT lkp.fn_now(),
    created_by_id integer,
    CONSTRAINT uq_person_roles UNIQUE (person_id, role_id)
);

-- =====================================================================================================
-- 5. CONTENT (the course / seminar) and ROUNDS (each run, with its own price and dates)
-- =====================================================================================================
CREATE TABLE prg.content
(
    id              integer GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    content_code    text    NOT NULL UNIQUE,                                -- generated, e.g. C-001
    content_name    text    NOT NULL,
    content_type_id integer NOT NULL REFERENCES lkp.content_types(id),
    segment_id      integer NOT NULL REFERENCES lkp.segment_types(id),
    description     text,
    is_active       boolean NOT NULL DEFAULT true,
    created_at      timestamp(3) NOT NULL DEFAULT lkp.fn_now(),
    created_by_id   integer,
    modified_at     timestamp(3),
    modified_by_id  integer,
    CONSTRAINT uq_content_type_name UNIQUE (content_type_id, content_name)
);

-- form_choice_label = the text of this round in the public request form's service list.
-- Unique among active rounds that are Planned / Open / Running (index ux_rounds_form_choice).
CREATE TABLE prg.rounds
(
    id                       integer GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    content_id               integer NOT NULL REFERENCES prg.content(id),
    round_number             integer NOT NULL CHECK (round_number > 0),
    round_status_id          integer NOT NULL DEFAULT 1 REFERENCES lkp.round_statuses(id),
    leader_person_id         integer REFERENCES prg.persons(id),              -- the instructor
    price                    numeric(12,2) NOT NULL CHECK (price >= 0),
    start_date               date,
    end_date                 date,
    max_capacity             integer CHECK (max_capacity > 0),                -- NULL = unlimited
    sessions_count           integer CHECK (sessions_count >= 0),
    session_duration_minutes integer CHECK (session_duration_minutes > 0),    -- length of ONE lecture
    form_choice_label        text,
    notes                    text,
    is_active                boolean NOT NULL DEFAULT true,
    created_at               timestamp(3) NOT NULL DEFAULT lkp.fn_now(),
    created_by_id            integer,
    modified_at              timestamp(3),
    modified_by_id           integer,
    CONSTRAINT uq_rounds_content_number UNIQUE (content_id, round_number),
    CONSTRAINT ck_rounds_dates CHECK (end_date IS NULL OR start_date IS NULL OR end_date >= start_date)
);

-- =====================================================================================================
-- 6. LECTURE SCHEDULE - ENROLLMENTS - ATTENDANCE
-- =====================================================================================================
CREATE TABLE prg.sessions
(
    id                   integer GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    round_id             integer NOT NULL REFERENCES prg.rounds(id),
    session_number       integer NOT NULL CHECK (session_number > 0),
    session_date         date    NOT NULL,
    start_time           time(0),
    end_time             time(0),
    topic                text,
    instructor_person_id integer REFERENCES prg.persons(id),
    is_cancelled         boolean NOT NULL DEFAULT false,
    created_at           timestamp(3) NOT NULL DEFAULT lkp.fn_now(),
    created_by_id        integer,
    modified_at          timestamp(3),
    modified_by_id       integer,
    CONSTRAINT uq_sessions_round_number UNIQUE (round_id, session_number),
    CONSTRAINT uq_sessions_id_round     UNIQUE (id, round_id),
    CONSTRAINT ck_sessions_time CHECK (end_time IS NULL OR start_time IS NULL OR end_time > start_time)
);

-- Discounts reach an enrollment ONLY through an approved fin.discount_requests row.
CREATE TABLE prg.enrollments
(
    id                  integer GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    person_id           integer NOT NULL REFERENCES prg.persons(id),
    round_id            integer NOT NULL REFERENCES prg.rounds(id),
    status_id           integer NOT NULL DEFAULT 1 REFERENCES lkp.enrollment_statuses(id),
    applied_at          timestamp(3) NOT NULL DEFAULT lkp.fn_now(),
    confirmed_at        timestamp(3),
    completed_at        timestamp(3),                                        -- graduation
    cancelled_at        timestamp(3),
    cancellation_reason text,
    agreed_price        numeric(12,2) NOT NULL CHECK (agreed_price >= 0),     -- copied from the round's price
    discount_amount     numeric(12,2) NOT NULL DEFAULT 0,
    discount_reason     text,
    discount_request_id integer,                                             -- FK added below
    net_price           numeric(12,2) GENERATED ALWAYS AS (agreed_price - discount_amount) STORED,
    notes               text,
    is_active           boolean NOT NULL DEFAULT true,
    created_at          timestamp(3) NOT NULL DEFAULT lkp.fn_now(),
    created_by_id       integer,
    modified_at         timestamp(3),
    modified_by_id      integer,
    CONSTRAINT uq_enrollments_id_round UNIQUE (id, round_id),
    CONSTRAINT ck_enrollments_discount CHECK (discount_amount >= 0 AND discount_amount <= agreed_price),
    CONSTRAINT ck_enrollments_discount_approved CHECK (discount_amount = 0 OR discount_request_id IS NOT NULL)
);

-- Every status change is kept (the data behind the applied -> confirmed -> graduated funnel)
CREATE TABLE prg.enrollment_status_history
(
    id             integer GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    enrollment_id  integer NOT NULL REFERENCES prg.enrollments(id),
    from_status_id integer REFERENCES lkp.enrollment_statuses(id),
    to_status_id   integer NOT NULL REFERENCES lkp.enrollment_statuses(id),
    changed_at     timestamp(3) NOT NULL DEFAULT lkp.fn_now(),
    changed_by_id  integer,
    reason         text
);

-- One row per (lecture, enrollment). The composite keys guarantee both belong to the SAME round.
CREATE TABLE prg.attendance
(
    id                   integer GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    session_id           integer NOT NULL,
    enrollment_id        integer NOT NULL,
    round_id             integer NOT NULL,
    attendance_status_id integer NOT NULL REFERENCES lkp.attendance_statuses(id),
    notes                text,
    created_at           timestamp(3) NOT NULL DEFAULT lkp.fn_now(),
    created_by_id        integer,
    modified_at          timestamp(3),
    modified_by_id       integer,
    CONSTRAINT uq_attendance_session_enrollment UNIQUE (session_id, enrollment_id),
    CONSTRAINT fk_attendance_session    FOREIGN KEY (session_id, round_id)    REFERENCES prg.sessions (id, round_id),
    CONSTRAINT fk_attendance_enrollment FOREIGN KEY (enrollment_id, round_id) REFERENCES prg.enrollments (id, round_id)
);

-- =====================================================================================================
-- 7. COUNSELLING (restricted)
-- =====================================================================================================

-- Price history: one price and two percentages (total 100). A session copies the terms in force on its date.

-- emergency_flag_id NULL = no attended session yet. common_details = one free text per client (SENSITIVE).



-- The people in a session. A couples / family session shows on every participant's profile.

-- =====================================================================================================
-- 8. FINANCE
--    Category tree: ONE table, four levels. Level 0 = Revenue / Expense (2 fixed rows),
--    level 1 = group, level 2 = item, level 3 = name (the row staff choose). A ledger row stores ONLY level 3.
--    Level-2 rows can fill themselves: auto_fill_content_type_id (every course of a type),
--    auto_fill_counsellors (every counsellor).
-- =====================================================================================================
CREATE TABLE fin.categories
(
    id                        integer GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    parent_id                 integer,
    level_no                  integer NOT NULL CHECK (level_no BETWEEN 0 AND 3),
    parent_level_no           integer GENERATED ALWAYS AS (level_no - 1) STORED,   -- technical, used by the parent rule
    cash_flow_type_id         integer NOT NULL REFERENCES lkp.cash_flow_types(id),
    category_name             text    NOT NULL,                                    -- Arabic or English
    sort_order                integer NOT NULL DEFAULT 0,
    is_active                 boolean NOT NULL DEFAULT true,
    auto_fill_content_type_id integer REFERENCES lkp.content_types(id),            -- level 2 only
    auto_fill_counsellors     boolean NOT NULL DEFAULT false,                      -- level 2 only
    content_id                integer REFERENCES prg.content(id),                  -- level 3 only (auto-fill)
    linked_person_id          integer REFERENCES prg.persons(id),                  -- level 3 only (e.g. a counsellor)
    created_at                timestamp(3) NOT NULL DEFAULT lkp.fn_now(),
    created_by_id             integer,
    modified_at               timestamp(3),
    modified_by_id            integer,
    CONSTRAINT uq_categories_id_level  UNIQUE (id, level_no),
    CONSTRAINT uq_categories_id_flow   UNIQUE (id, cash_flow_type_id),
    CONSTRAINT uq_categories_parent_name UNIQUE (parent_id, category_name),
    CONSTRAINT fk_categories_parent_level FOREIGN KEY (parent_id, parent_level_no)   REFERENCES fin.categories (id, level_no),
    CONSTRAINT fk_categories_parent_flow  FOREIGN KEY (parent_id, cash_flow_type_id) REFERENCES fin.categories (id, cash_flow_type_id),
    CONSTRAINT ck_categories_shape     CHECK ((level_no = 0 AND parent_id IS NULL) OR (level_no > 0 AND parent_id IS NOT NULL)),
    CONSTRAINT ck_categories_auto_fill CHECK (auto_fill_content_type_id IS NULL OR level_no = 2),
    CONSTRAINT ck_categories_auto_cns  CHECK (NOT auto_fill_counsellors OR (level_no = 2 AND auto_fill_content_type_id IS NULL)),
    CONSTRAINT ck_categories_content   CHECK (content_id IS NULL OR level_no = 3),
    CONSTRAINT ck_categories_person    CHECK (linked_person_id IS NULL OR level_no = 3)
);
-- The only seeded finance rows: the two roots.
INSERT INTO fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order)
VALUES (NULL, 0, 1, 'Revenue', 1), (NULL, 0, 2, 'Expense', 2);

-- Opening balance per payment method (cash box, bank, wallet)
CREATE TABLE fin.opening_balances
(
    payment_method_id integer PRIMARY KEY REFERENCES lkp.payment_methods(id),
    opening_balance   numeric(14,2) NOT NULL DEFAULT 0,
    as_of_date        date,
    modified_at       timestamp(3),
    modified_by_id    integer
);
INSERT INTO fin.opening_balances (payment_method_id) SELECT id FROM lkp.payment_methods;

-- THE CASH BOOK - one row per money movement, for all departments. Rows are never deleted: they are voided.
-- Every row needs a receipt number (unique per direction among rows that are not voided).
CREATE TABLE fin.ledger_entries
(
    id                     integer GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    entry_date             date    NOT NULL,
    department_id          integer NOT NULL REFERENCES lkp.departments(id),
    cash_flow_type_id      integer NOT NULL REFERENCES lkp.cash_flow_types(id),
    category_id            integer NOT NULL,                                     -- ALWAYS a level-3 row
    category_level_no      integer NOT NULL DEFAULT 3 CHECK (category_level_no = 3), -- technical column
    amount                 numeric(12,2) NOT NULL CHECK (amount > 0),
    payment_method_id      integer NOT NULL REFERENCES lkp.payment_methods(id),
    receipt_number         text    NOT NULL CHECK (btrim(receipt_number) <> ''),
    counterparty_name      text,                                                 -- received from / paid to
    counterparty_person_id integer REFERENCES prg.persons(id),
    responsible_staff_id   integer NOT NULL REFERENCES sst.support_team(id),
    round_id               integer REFERENCES prg.rounds(id),
    enrollment_id          integer,
    counselling_booking_id uuid REFERENCES booking.bookings(id),   -- the centre's session (unified)
    segment_id             integer REFERENCES lkp.segment_types(id),
    notes                  text,
    is_voided              boolean NOT NULL DEFAULT false,
    voided_at              timestamp(3),
    voided_by_id           integer,
    void_reason            text,
    created_at             timestamp(3) NOT NULL DEFAULT lkp.fn_now(),
    created_by_id          integer,
    modified_at            timestamp(3),
    modified_by_id         integer,
    CONSTRAINT fk_ledger_category_level  FOREIGN KEY (category_id, category_level_no) REFERENCES fin.categories (id, level_no),
    CONSTRAINT fk_ledger_category_flow   FOREIGN KEY (category_id, cash_flow_type_id) REFERENCES fin.categories (id, cash_flow_type_id),
    CONSTRAINT fk_ledger_enrollment_round FOREIGN KEY (enrollment_id, round_id)      REFERENCES prg.enrollments (id, round_id),
    CONSTRAINT ck_ledger_enrollment_needs_round CHECK (enrollment_id IS NULL OR round_id IS NOT NULL),
    CONSTRAINT ck_ledger_service_dept     CHECK (round_id IS NULL OR department_id = 1),
    CONSTRAINT ck_ledger_counselling_dept CHECK (counselling_booking_id IS NULL OR department_id = 2),
    CONSTRAINT ck_ledger_void CHECK (NOT is_voided OR (voided_at IS NOT NULL AND void_reason IS NOT NULL))
);

-- Counsellor payouts: one payout = one Cash Out ledger row + the sessions it settles.


-- Discount requests (courses AND sessions): a receptionist asks, a manager approves or rejects.
CREATE TABLE fin.discount_requests
(
    id                     integer GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    department_id          integer NOT NULL REFERENCES lkp.departments(id),
    enrollment_id          integer REFERENCES prg.enrollments(id),
    counselling_booking_id uuid REFERENCES booking.bookings(id),   -- the centre's session (unified)
    original_price         numeric(12,2) NOT NULL,
    requested_price        numeric(12,2) NOT NULL,
    discount_amount        numeric(12,2) GENERATED ALWAYS AS (original_price - requested_price) STORED,
    reason                 text    NOT NULL,
    status                 text    NOT NULL DEFAULT 'Pending' CHECK (status IN ('Pending', 'Approved', 'Rejected')),
    decided_by_email       text,
    decided_by_staff_id    integer,
    decided_at             timestamp(3),
    decision_note          text,
    created_at             timestamp(3) NOT NULL DEFAULT lkp.fn_now(),
    created_by_id          integer NOT NULL,
    modified_at            timestamp(3),
    modified_by_id         integer,
    CONSTRAINT ck_discount_requests_target CHECK (
           (department_id = 1 AND enrollment_id IS NOT NULL AND counselling_booking_id IS NULL)
        OR (department_id = 2 AND counselling_booking_id IS NOT NULL AND enrollment_id IS NULL)),
    CONSTRAINT ck_discount_requests_prices  CHECK (requested_price >= 0 AND requested_price < original_price),
    CONSTRAINT ck_discount_requests_decided CHECK (status = 'Pending' OR (decided_at IS NOT NULL AND decided_by_staff_id IS NOT NULL))
);

-- =====================================================================================================
-- 9. INCOMING REQUEST FORMS - every form response lands here first, so nothing is ever lost.
--    service_choice is the option the client picked; it is matched to prg.rounds.form_choice_label.
-- =====================================================================================================
CREATE TABLE stg.form_submissions
(
    id                       integer GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    form_id                  text    NOT NULL,
    response_id              text    NOT NULL,
    service_choice           text,
    round_id                 integer REFERENCES prg.rounds(id),
    submitted_at             timestamp(0),
    is_member                boolean,
    applicant_name           text,
    applicant_mobile         text,                 -- raw text, any format
    applicant_email          text,
    applicant_birth_date     date,
    applicant_gender         text,
    applicant_address        text,
    participant_is_dependent boolean NOT NULL DEFAULT false,
    participant_name         text,
    participant_birth_date   date,
    participant_gender       text,
    processing_status        text    NOT NULL DEFAULT 'Pending' CHECK (processing_status IN ('Pending', 'Processed', 'Failed')),
    attempt_count            integer NOT NULL DEFAULT 0,
    error_message            text,
    applicant_person_id      integer REFERENCES prg.persons(id),
    participant_person_id    integer REFERENCES prg.persons(id),
    enrollment_id            integer REFERENCES prg.enrollments(id),
    received_at              timestamp(3) NOT NULL DEFAULT lkp.fn_now(),
    processed_at             timestamp(3),
    CONSTRAINT uq_form_submissions_form_response UNIQUE (form_id, response_id)
);

-- =====================================================================================================
-- 10. LOGS
-- =====================================================================================================
CREATE TABLE logs.activity_log
(
    id            bigint GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    logged_at     timestamp(3) NOT NULL DEFAULT lkp.fn_now(),
    staff_id      integer REFERENCES sst.support_team(id),
    app_name      text,
    screen_name   text,
    control_name  text,
    action_name   text    NOT NULL,
    entity_name   text,
    entity_id     bigint,
    details       text,
    is_success    boolean NOT NULL DEFAULT true,
    error_message text
);

CREATE TABLE logs.change_history
(
    id            bigint GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    changed_at    timestamp(3) NOT NULL DEFAULT lkp.fn_now(),
    table_name    text    NOT NULL,
    record_id     integer NOT NULL,
    operation     char(1) NOT NULL CHECK (operation IN ('I', 'U', 'D')),
    changed_by_id integer,
    db_user       text    NOT NULL DEFAULT current_user,
    old_values    jsonb,
    new_values    jsonb
);

-- =====================================================================================================
-- 11. ATTACHMENTS (the file lives in Supabase Storage; the row stores where). Exactly ONE owner per row.
-- =====================================================================================================
CREATE TABLE prg.attachments
(
    id                     integer GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    attachment_type_id     integer NOT NULL REFERENCES lkp.attachment_types(id),
    file_name              text    NOT NULL,
    storage_path           text    NOT NULL,
    description            text,
    person_id              integer REFERENCES prg.persons(id),
    enrollment_id          integer REFERENCES prg.enrollments(id),
    round_id               integer REFERENCES prg.rounds(id),
    ledger_entry_id        integer REFERENCES fin.ledger_entries(id),
    counselling_booking_id uuid REFERENCES booking.bookings(id),   -- the centre's session (unified)
    is_active              boolean NOT NULL DEFAULT true,
    created_at             timestamp(3) NOT NULL DEFAULT lkp.fn_now(),
    created_by_id          integer,
    modified_at            timestamp(3),
    modified_by_id         integer,
    CONSTRAINT ck_attachments_one_owner CHECK (num_nonnulls(person_id, enrollment_id, round_id, ledger_entry_id, counselling_booking_id) = 1)
);

-- =====================================================================================================
-- 12. DEFERRED FOREIGN KEYS
-- =====================================================================================================
ALTER TABLE sst.support_team ADD CONSTRAINT fk_support_team_person    FOREIGN KEY (person_id)           REFERENCES prg.persons(id);
ALTER TABLE prg.enrollments  ADD CONSTRAINT fk_enrollments_discount   FOREIGN KEY (discount_request_id) REFERENCES fin.discount_requests(id);

-- Every "who did it" column -> sst.support_team
DO $$
DECLARE r record;
BEGIN
    FOR r IN
        SELECT t.tbl, c.col
        FROM (VALUES ('sst.support_team'), ('prg.persons'), ('prg.content'), ('prg.rounds'), ('prg.sessions'), ('prg.enrollments'),
                     ('prg.attendance'), ('prg.attachments'), ('fin.categories'), ('fin.ledger_entries'), ('fin.discount_requests')) t(tbl)
        CROSS JOIN (VALUES ('created_by_id'), ('modified_by_id')) c(col)
        UNION ALL
        SELECT * FROM (VALUES
            ('prg.person_roles', 'created_by_id'),
            ('prg.enrollment_status_history', 'changed_by_id'), ('fin.opening_balances', 'modified_by_id'),
            ('fin.ledger_entries', 'voided_by_id'), ('fin.discount_requests', 'decided_by_staff_id')) v(tbl, col)
    LOOP
        EXECUTE format('ALTER TABLE %s ADD CONSTRAINT %I FOREIGN KEY (%I) REFERENCES sst.support_team(id)',
                       r.tbl, 'fk_' || replace(r.tbl, '.', '_') || '_' || r.col, r.col);
    END LOOP;
END $$;

-- =====================================================================================================
-- 13. INDEXES (unique rules that protect the data + indexes for joins and filters)
-- =====================================================================================================
CREATE UNIQUE INDEX ux_persons_mobile       ON prg.persons (mobile_e164) WHERE mobile_e164 IS NOT NULL AND NOT is_dependent;
CREATE UNIQUE INDEX ux_persons_dependent    ON prg.persons (guardian_person_id, full_name, birth_date) WHERE is_dependent;
CREATE UNIQUE INDEX ux_persons_national_id  ON prg.persons (national_id) WHERE national_id IS NOT NULL;
CREATE INDEX ix_persons_full_name           ON prg.persons (full_name);
CREATE INDEX ix_persons_guardian            ON prg.persons (guardian_person_id) WHERE guardian_person_id IS NOT NULL;
CREATE INDEX ix_person_roles_role           ON prg.person_roles (role_id, person_id);

CREATE UNIQUE INDEX ux_rounds_form_choice   ON prg.rounds (form_choice_label) WHERE form_choice_label IS NOT NULL AND is_active AND round_status_id IN (1, 2, 3);
CREATE INDEX ix_rounds_leader               ON prg.rounds (leader_person_id) WHERE leader_person_id IS NOT NULL;
CREATE INDEX ix_rounds_status               ON prg.rounds (round_status_id, start_date);
CREATE INDEX ix_content_segment             ON prg.content (segment_id);
CREATE UNIQUE INDEX ux_enrollments_person_round ON prg.enrollments (person_id, round_id) WHERE status_id <> 5 AND is_active;
CREATE INDEX ix_enrollments_round_status    ON prg.enrollments (round_id, status_id);
CREATE INDEX ix_enrollments_person          ON prg.enrollments (person_id);
CREATE INDEX ix_esh_enrollment              ON prg.enrollment_status_history (enrollment_id, changed_at);
CREATE INDEX ix_sessions_date               ON prg.sessions (session_date);
CREATE INDEX ix_attendance_enrollment       ON prg.attendance (enrollment_id);


CREATE UNIQUE INDEX ux_categories_root      ON fin.categories (cash_flow_type_id) WHERE level_no = 0;
CREATE UNIQUE INDEX ux_categories_parent_content ON fin.categories (parent_id, content_id) WHERE content_id IS NOT NULL;
CREATE UNIQUE INDEX ux_categories_parent_person  ON fin.categories (parent_id, linked_person_id) WHERE linked_person_id IS NOT NULL;
CREATE INDEX ix_categories_parent           ON fin.categories (parent_id, is_active, sort_order);
CREATE INDEX ix_categories_content          ON fin.categories (content_id) WHERE content_id IS NOT NULL;
CREATE INDEX ix_categories_person           ON fin.categories (linked_person_id) WHERE linked_person_id IS NOT NULL;
CREATE UNIQUE INDEX ux_ledger_receipt       ON fin.ledger_entries (cash_flow_type_id, receipt_number) WHERE NOT is_voided;
CREATE INDEX ix_ledger_date                 ON fin.ledger_entries (entry_date, id);
CREATE INDEX ix_ledger_department           ON fin.ledger_entries (department_id, entry_date, id);
CREATE INDEX ix_ledger_round                ON fin.ledger_entries (round_id) WHERE round_id IS NOT NULL;
CREATE INDEX ix_ledger_enrollment           ON fin.ledger_entries (enrollment_id) WHERE enrollment_id IS NOT NULL;
CREATE INDEX ix_ledger_cns_session          ON fin.ledger_entries (counselling_booking_id) WHERE counselling_booking_id IS NOT NULL;
CREATE INDEX ix_ledger_category             ON fin.ledger_entries (category_id);
CREATE INDEX ix_ledger_method_date          ON fin.ledger_entries (payment_method_id, entry_date, id);
CREATE INDEX ix_ledger_staff                ON fin.ledger_entries (responsible_staff_id);
CREATE UNIQUE INDEX ux_discount_requests_pending_enr ON fin.discount_requests (enrollment_id) WHERE status = 'Pending' AND enrollment_id IS NOT NULL;
CREATE UNIQUE INDEX ux_discount_requests_pending_ses ON fin.discount_requests (counselling_booking_id) WHERE status = 'Pending' AND counselling_booking_id IS NOT NULL;
CREATE INDEX ix_discount_requests_status    ON fin.discount_requests (status, created_at);

CREATE INDEX ix_form_submissions_status     ON stg.form_submissions (processing_status, received_at);
CREATE INDEX ix_form_submissions_round      ON stg.form_submissions (round_id);
CREATE INDEX ix_activity_log_at             ON logs.activity_log (logged_at);
CREATE INDEX ix_activity_log_staff          ON logs.activity_log (staff_id, logged_at);
CREATE INDEX ix_activity_log_entity         ON logs.activity_log (entity_name, entity_id);
CREATE INDEX ix_change_history_record       ON logs.change_history (table_name, record_id, changed_at);
CREATE INDEX ix_change_history_at           ON logs.change_history (changed_at);
CREATE INDEX ix_attachments_person          ON prg.attachments (person_id) WHERE person_id IS NOT NULL;
CREATE INDEX ix_attachments_enrollment      ON prg.attachments (enrollment_id) WHERE enrollment_id IS NOT NULL;
CREATE INDEX ix_attachments_round           ON prg.attachments (round_id) WHERE round_id IS NOT NULL;
CREATE INDEX ix_attachments_ledger          ON prg.attachments (ledger_entry_id) WHERE ledger_entry_id IS NOT NULL;
CREATE INDEX ix_attachments_cns_session     ON prg.attachments (counselling_booking_id) WHERE counselling_booking_id IS NOT NULL;

-- Row Level Security ON for every table: with no policies, nobody except the owner can read or write directly.
DO $$
DECLARE r record;
BEGIN
    FOR r IN SELECT schemaname, tablename FROM pg_tables WHERE schemaname IN ('lkp', 'sst', 'prg', 'fin', 'stg', 'logs')
    LOOP
        EXECUTE format('ALTER TABLE %I.%I ENABLE ROW LEVEL SECURITY', r.schemaname, r.tablename);
    END LOOP;
END $$;
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261226000300_merge_12_unify_people.sql
-- =====================================================================================
begin;
-- =====================================================================================================
-- MERGED SYSTEM  |  migration 3: ONE table of people
--
-- The same person attends courses and counselling sessions, so there is one row per person.
--
--   prg.persons            = THE person (name, mobile, birth date, guardian, roles). Everything points here.
--   core.beneficiaries     = the counselling client file of a person  (person_id -> prg.persons)
--   core.therapists        = the counsellor file of a person          (person_id -> prg.persons)
--   sst.support_team       = the login of a person (migration 5)
--
-- Nothing in the centre's model is rewritten: its tables, its rules and its 381 rows stay as they are.
-- This migration only ADDS the link column and fills it, so a session and a course round can both name
-- the same person_id.
-- =====================================================================================================

-- A phone typed in any style ("+20 109 470 3842", "01094703842", Arabic digits) becomes digits only.
create or replace function core.fn_digits(p_raw text) returns text
language plpgsql immutable as $$
declare s text;
begin
    if p_raw is null then return null; end if;
    s := translate(p_raw, '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹', '01234567890123456789');
    s := regexp_replace(s, '[^0-9]', '', 'g');
    if s = '' then return null; end if;
    if left(s, 2) = '00' then s := substr(s, 3); end if;
    if left(s, 1) = '0' then s := '20' || substr(s, 2); end if;   -- Egypt, the centre's only country
    if length(s) < 8 or length(s) > 15 then return null; end if;
    return s;
end $$;

-- The code counter (P-000123, MGR-0001 ...). The courses module defines the same function; this copy lets the
-- backfill below use it before that migration runs.
create or replace function lkp.fn_next_number(p_counter text) returns integer
language plpgsql volatile set search_path = '' as $$
declare v integer;
begin
    insert into lkp.code_counters (counter_name, last_value) values (p_counter, 1)
    on conflict (counter_name) do update set last_value = lkp.code_counters.last_value + 1
    returning last_value into v;
    return v;
end $$;

alter table core.beneficiaries add column if not exists person_id integer references prg.persons(id);
alter table core.therapists    add column if not exists person_id integer references prg.persons(id);

create unique index if not exists ux_beneficiaries_person on core.beneficiaries (person_id) where person_id is not null;
create unique index if not exists ux_therapists_person    on core.therapists    (person_id) where person_id is not null;

-- -----------------------------------------------------------------------------------------------------
-- One way in: find the person by mobile, else by the same name with no mobile, else create the person.
-- Used by the backfill below, by the triggers, and by the counselling screens when they register someone.
-- -----------------------------------------------------------------------------------------------------
create or replace function core.fn_find_or_create_person(
    p_full_name text,
    p_mobile    text default null,
    p_birth     date default null,
    p_gender    char(1) default null,
    p_role      text default 'Member')          -- Member | Instructor | Counsellor
returns integer
language plpgsql security definer set search_path = '' as $$
declare
    v_id      integer;
    v_code    text;
    v_mobile  text := core.fn_digits(p_mobile);
    v_name    text := btrim(coalesce(p_full_name, ''));
    v_role_id integer;
begin
    if v_name = '' then raise exception 'PERSON_NAME_REQUIRED'; end if;

    if v_mobile is not null then
        select id into v_id from prg.persons
         where mobile_e164 = v_mobile and not is_dependent limit 1;
    end if;

    if v_id is null then
        -- same name, no phone on either side: the centre's import created name-only records
        select id into v_id from prg.persons
         where mobile_e164 is null and not is_dependent
           and util.normalize_ar(full_name) = util.normalize_ar(v_name)
         limit 1;
    end if;

    if v_id is null then
        -- the same counter and format the courses module uses ('PERSON', P-000123), and skip any code
        -- that is already taken (the centre's 381 people were imported with codes of their own)
        loop
            v_code := 'P-' || lpad(lkp.fn_next_number('PERSON')::text, 6, '0');
            exit when not exists (select 1 from prg.persons where person_code = v_code);
        end loop;
        insert into prg.persons (person_code, full_name, mobile_e164, birth_date, gender)
        values (v_code, v_name, v_mobile, p_birth, p_gender)
        returning id into v_id;
    else
        -- fill what is missing, never overwrite what the person already has
        update prg.persons
           set mobile_e164 = coalesce(mobile_e164, v_mobile),
               birth_date  = coalesce(birth_date, p_birth),
               gender      = coalesce(gender, p_gender)
         where id = v_id;
    end if;

    if p_role is not null then
        select id into v_role_id from lkp.person_roles where role_name = p_role;
        if v_role_id is not null then
            insert into prg.person_roles (person_id, role_id) values (v_id, v_role_id)
            on conflict (person_id, role_id) do nothing;
        end if;
    end if;

    return v_id;
end $$;

-- -----------------------------------------------------------------------------------------------------
-- Backfill: every beneficiary and every counsellor gets a person row, once.
-- -----------------------------------------------------------------------------------------------------
do $$
declare
    r        record;
    v_pid    integer;
    v_mobile text;
    v_birth  date;
begin
    for r in select b.* from core.beneficiaries b where b.person_id is null order by b.created_at, b.id
    loop
        select phone into v_mobile from core.beneficiary_phones
         where beneficiary_id = r.id order by is_primary desc, created_at limit 1;
        v_birth := case when r.age is null then null
                        else (coalesce(r.age_recorded_on, current_date) - make_interval(years => r.age))::date end;

        v_pid := core.fn_find_or_create_person(r.full_name, v_mobile, v_birth, null, 'Member');
        update core.beneficiaries set person_id = v_pid where id = r.id;
    end loop;

    for r in select t.* from core.therapists t where t.person_id is null order by t.created_at, t.id
    loop
        v_pid := core.fn_find_or_create_person(r.full_name, r.phone, null, null, 'Counsellor');
        update core.therapists set person_id = v_pid where id = r.id;
    end loop;
end $$;

-- The courses module numbers people with the 'PERSON' counter. Move it past the people just imported,
-- so the next code the courses give out does not collide with one of the centre's.
do $$
declare v_max integer;
begin
    select coalesce(max(nullif(regexp_replace(person_code, '\D', '', 'g'), '')::integer), 0)
      into v_max from prg.persons where person_code ~ '^P-[0-9]+$';
    insert into lkp.code_counters (counter_name, last_value) values ('PERSON', v_max)
    on conflict (counter_name) do update set last_value = greatest(lkp.code_counters.last_value, excluded.last_value);
end $$;

-- -----------------------------------------------------------------------------------------------------
-- Keep it true afterwards: a beneficiary or a counsellor created by the old screens still gets a person.
-- -----------------------------------------------------------------------------------------------------
create or replace function core.trg_beneficiary_person() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_mobile text; v_birth date;
begin
    if new.person_id is not null then return new; end if;
    select phone into v_mobile from core.beneficiary_phones
     where beneficiary_id = new.id order by is_primary desc, created_at limit 1;
    v_birth := case when new.age is null then null
                    else (coalesce(new.age_recorded_on, current_date) - make_interval(years => new.age))::date end;
    new.person_id := core.fn_find_or_create_person(new.full_name, v_mobile, v_birth, null, 'Member');
    return new;
end $$;
create trigger trg_00_beneficiary_person before insert on core.beneficiaries
    for each row execute function core.trg_beneficiary_person();

create or replace function core.trg_therapist_person() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
    if new.person_id is not null then return new; end if;
    new.person_id := core.fn_find_or_create_person(new.full_name, new.phone, null, null, 'Counsellor');
    return new;
end $$;
create trigger trg_00_therapist_person before insert on core.therapists
    for each row execute function core.trg_therapist_person();

-- A phone added to the centre's phone table also becomes the person's mobile when the person has none.
create or replace function core.trg_beneficiary_phone_person() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
    update prg.persons p
       set mobile_e164 = new.phone
      from core.beneficiaries b
     where b.id = new.beneficiary_id and b.person_id = p.id
       and p.mobile_e164 is null
       and not exists (select 1 from prg.persons q where q.mobile_e164 = new.phone);
    return new;
end $$;
create trigger trg_00_beneficiary_phone_person after insert or update of phone on core.beneficiary_phones
    for each row execute function core.trg_beneficiary_phone_person();
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261226000400_merge_13_unify_accounts.sql
-- =====================================================================================
begin;
-- =====================================================================================================
-- MERGED SYSTEM  |  migration 4: ONE table of accounts, three access roles
--
--   sst.support_team  = THE account. Every login lives here (username, Supabase auth user, role, flags).
--   sst.access_roles  = the three roles the merged system knows:
--                         support_service  sees the courses side and its reports only
--                         counselling      sees sessions, bookings and its reports only
--                         combined         sees both, in one set of reports
--   core.admins       = the centre's own "who may touch counselling data" list. It stays the door for the
--                       centre's tables: util.is_admin() reads it, and the centre's RLS uses it. So a
--                       counselling or combined account gets a row there; a support_service account does not,
--                       and the database then refuses it the centre's tables on its own.
--
-- Adding an account = adding a row. Nothing is hard-coded.
-- =====================================================================================================

create table if not exists sst.access_roles (
    code            text primary key,
    name_ar         text not null,
    name_en         text not null,
    can_service     boolean not null,
    can_counselling boolean not null,
    is_combined     boolean not null default false,
    note_ar         text
);

insert into sst.access_roles (code, name_ar, name_en, can_service, can_counselling, is_combined, note_ar) values
    ('support_service', 'خدمة الدعم',            'Support Service', true,  false, false, 'شاشات الكورسات والموقع والتقارير بتاعتها بس'),
    ('counselling',     'المركز — استشارات',      'Counselling',     false, true,  false, 'الجلسات والحجوزات والتقارير بتاعتها بس'),
    ('combined',        'مجمّع (الاتنين)',        'Combined',        true,  true,  true,  'بيشوف الاتنين مع بعض في تقارير موحدة')
on conflict (code) do nothing;

alter table sst.support_team add column if not exists access_role text references sst.access_roles(code);
update sst.support_team
   set access_role = case when can_use_service_app and can_use_counselling_app then 'combined'
                          when can_use_counselling_app then 'counselling'
                          else 'support_service' end
 where access_role is null;
alter table sst.support_team alter column access_role set default 'support_service';
alter table sst.support_team alter column access_role set not null;

-- The two old switches follow the role, so every screen and rule that reads them stays correct.
create or replace function sst.trg_access_role() returns trigger
language plpgsql set search_path = '' as $$
declare r sst.access_roles%rowtype;
begin
    select * into r from sst.access_roles where code = new.access_role;
    if found then
        new.can_use_service_app     := r.can_service;
        new.can_use_counselling_app := r.can_counselling;
        if r.is_combined then new.user_level_id := 1; end if;   -- combined = the manager level (sees everything)
    end if;
    return new;
end $$;
create trigger trg_00_access_role before insert or update of access_role on sst.support_team
    for each row execute function sst.trg_access_role();

-- -----------------------------------------------------------------------------------------------------
-- The centre's door: an account that may read counselling gets a core.admins row, linked to the account.
-- -----------------------------------------------------------------------------------------------------
alter table core.admins add column if not exists account_id integer references sst.support_team(id);
alter table core.admins add column if not exists person_id  integer references prg.persons(id);
create unique index if not exists ux_admins_account on core.admins (account_id) where account_id is not null;

-- Existing centre admins become accounts (they already have a Supabase login).
do $$
declare a record; v_id integer; v_username text; v_n integer;
begin
    for a in select * from core.admins where account_id is null
    loop
        if a.auth_user_id is null then continue; end if;

        select id into v_id from sst.support_team where auth_user_id = a.auth_user_id;

        if v_id is null then
            v_username := lower(regexp_replace(coalesce(
                              (select split_part(u.email, '@', 1) from auth.users u where u.id = a.auth_user_id),
                              'admin'), '[^a-z0-9._-]', '', 'g'));
            if length(v_username) < 3 then v_username := 'admin'; end if;
            if exists (select 1 from sst.support_team where username = v_username) then
                v_n := 2;
                while exists (select 1 from sst.support_team where username = v_username || v_n::text) loop
                    v_n := v_n + 1;
                end loop;
                v_username := v_username || v_n::text;
            end if;

            insert into sst.support_team (user_code, username, full_name, user_level_id, access_role,
                                          auth_user_id, must_change_password, person_id)
            values ('MGR-' || lpad(lkp.fn_next_number('staff_mgr')::text, 4, '0'),
                    v_username, a.full_name, 1, 'combined', a.auth_user_id, false, a.person_id)
            returning id into v_id;
        end if;

        update core.admins set account_id = v_id where id = a.id;
        update sst.support_team set access_role = 'combined' where id = v_id and access_role = 'support_service';
    end loop;
end $$;

-- A new counselling / combined account is opened in the centre's list by the same statement that creates it.
create or replace function sst.trg_admin_for_counselling() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
    if new.access_role in ('counselling', 'combined') and new.auth_user_id is not null then
        insert into core.admins (auth_user_id, full_name, account_id, person_id, is_active)
        values (new.auth_user_id, new.full_name, new.id, new.person_id, new.is_active)
        on conflict (auth_user_id) do update
            set account_id = excluded.account_id, full_name = excluded.full_name;
    end if;
    return new;
end $$;
create trigger trg_00_admin_for_counselling after insert or update of access_role, auth_user_id, is_active
    on sst.support_team for each row execute function sst.trg_admin_for_counselling();

-- -----------------------------------------------------------------------------------------------------
-- What the website is told about the signed-in account.
-- -----------------------------------------------------------------------------------------------------
create or replace view sst.vw_me as
select  s.id as staff_id, s.user_code, s.username, s.full_name, s.email,
        s.user_level_id, ul.level_name as user_level, ul.name_ar as user_level_ar,
        s.access_role, ar.name_ar as access_role_ar, ar.name_en as access_role_en,
        ar.can_service, ar.can_counselling, ar.is_combined,
        s.can_use_service_app, s.can_use_counselling_app,
        s.must_change_password, s.last_login_at, s.person_id
from sst.support_team s
join lkp.user_levels ul on ul.id = s.user_level_id
join sst.access_roles ar on ar.code = s.access_role;

-- -----------------------------------------------------------------------------------------------------
-- The one list the merged screens read: every person, with what they do in each area.
-- -----------------------------------------------------------------------------------------------------
create or replace view prg.vw_people as
select  p.id as person_id, p.person_code, p.full_name, p.mobile_e164, p.email, p.birth_date, p.gender,
        p.is_dependent, p.guardian_person_id, p.is_active, p.created_at,
        b.id  as beneficiary_id, b.age as beneficiary_age, b.archived_at as beneficiary_archived_at,
        t.id  as therapist_id,  t.share_percent, t.is_active as therapist_is_active,
        s.id  as staff_id, s.username, s.access_role,
        exists (select 1 from prg.enrollments e where e.person_id = p.id and e.is_active) as has_courses,
        exists (select 1 from booking.bookings bk
                 where bk.beneficiary_id = b.id) as has_sessions,
        (select count(*) from prg.enrollments e where e.person_id = p.id and e.is_active) as enrollments_count,
        (select count(*) from booking.bookings bk where bk.beneficiary_id = b.id) as sessions_count,
        (select max(bk.starts_at) from booking.bookings bk
          where bk.beneficiary_id = b.id and bk.status = 'attended') as last_session_at,
        coalesce(p.full_name, '') as search_name
from prg.persons p
left join core.beneficiaries b on b.person_id = p.id
left join core.therapists    t on t.person_id = p.id
left join sst.support_team   s on s.person_id = p.id;

comment on view prg.vw_people is
    'One row per person with their course and counselling footprint. The merged "People" screen reads this.';
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261226000500_merge_14_cns_projection.sql
-- =====================================================================================
begin;
-- =====================================================================================================
-- MERGED SYSTEM  |  migration 5: the cns schema — a READ-ONLY window on the centre's counselling data
--
-- The courses module used to keep its own counselling tables (cns.*). In the merged system the centre's
-- model is the only one: booking.bookings is the session, core.therapists is the counsellor,
-- core.beneficiaries is the client, finance.counselor_settlements is the payout.
--
-- So cns.* is now a set of VIEWS over those tables. Nothing is copied and nothing is stored twice: the
-- courses' own reporting views (cns.vw_* in the next migration) read these and show the centre's real
-- numbers. They are read-only on purpose - counselling is written through the centre's own rules only.
-- =====================================================================================================

create schema if not exists cns;

-- Counsellors ------------------------------------------------------------------------------------------
create or replace view cns.counsellors as
select  t.id                    as id,             -- the centre's therapist id (uuid)
        t.person_id             as person_id,      -- the same person id the courses use
        t.full_name             as full_name,
        t.is_active             as is_active,
        t.notes                 as notes,
        coalesce(t.created_at::date, current_date) as start_date,
        null::date              as end_date,
        t.created_at            as created_at,
        t.updated_at            as updated_at
from core.therapists t
where t.person_id is not null;

-- Price history: the centre keeps a price per session type with an effective date, plus the counsellor's
-- share. organization_pct is the rest, exactly as the courses' counselling terms meant it.
create or replace view cns.counsellor_terms as
select  p.id                                as id,
        t.person_id                         as counsellor_person_id,
        p.effective_from                    as effective_from,
        p.hourly_price                      as price,
        coalesce(t.share_percent, 100)      as counsellor_pct,
        100 - coalesce(t.share_percent, 100) as organization_pct,
        p.reason                            as notes,
        p.created_at                        as created_at,
        a.account_id                        as created_by_id
from core.therapist_prices p
join core.therapists t on t.id = p.therapist_id
left join core.admins a on a.id = p.created_by
where t.person_id is not null;

-- Sessions ---------------------------------------------------------------------------------------------
-- booking status -> the courses' session status ids (1 booked, 2 attended, 3 cancelled by client,
-- 4 cancelled by counsellor, 5 no-show, 6 rescheduled)
create or replace view cns.sessions as
select  b.id                                                        as id,
        t.person_id                                                 as counsellor_person_id,
        (b.starts_at at time zone 'Africa/Cairo')                   as start_at,
        (b.starts_at at time zone 'Africa/Cairo') + make_interval(mins => b.duration_minutes) as end_at,
        b.duration_minutes                                          as duration_minutes,
        case b.session_type when 'couple' then 2 else 1 end         as format_id,
        case when b.session_type = 'couple'              then 4      -- family
             when be.age is null                          then 3      -- adult
             when be.age < 13                             then 1      -- children
             when be.age < 20                             then 2      -- teenager
             else 3 end                                             as age_group_id,
        2                                                           as mode_id,   -- the centre works in person
        case b.status when 'held'                  then 1
                      when 'confirmed'             then 1
                      when 'attended'              then 2
                      when 'no_show'               then 5
                      when 'cancelled'             then 3
                      when 'cancelled_by_therapist' then 4
                      when 'expired'               then 3 end       as session_status_id,
        b.cancel_reason                                             as status_reason,
        null::uuid                                                  as rescheduled_to_session_id,
        coalesce(b.amount_due,
                 round(coalesce(b.hourly_price_snapshot, 0) * b.duration_minutes / 60.0, 2), 0) as price,
        coalesce(b.counselor_share_percent, t.share_percent, 100)   as counsellor_pct,
        100 - coalesce(b.counselor_share_percent, t.share_percent, 100) as organization_pct,
        0::numeric(12,2)                                            as discount_amount,
        null::text                                                  as discount_reason,
        coalesce(b.amount_due,
                 round(coalesce(b.hourly_price_snapshot, 0) * b.duration_minutes / 60.0, 2), 0) as net_price,
        null::text                                                  as booking_notes,
        b.created_at                                                as created_at,
        a.account_id                                                as created_by_id,
        -- kept for the merged screens (the centre's own columns, unchanged)
        b.beneficiary_id, b.therapist_id, b.room_id, b.status as booking_status, b.starts_at, b.ends_at
from booking.bookings b
join core.therapists t       on t.id = b.therapist_id
left join core.beneficiaries be on be.id = b.beneficiary_id
left join core.admins a      on a.id = b.created_by
where t.person_id is not null;

create or replace view cns.session_participants as
select  b.id            as id,
        b.id            as session_id,
        be.person_id    as person_id,
        true            as is_primary_client,
        b.created_at    as created_at,
        a.account_id    as created_by_id
from booking.bookings b
join core.beneficiaries be on be.id = b.beneficiary_id
left join core.admins a    on a.id = b.created_by
where be.person_id is not null;

-- Client profile = the centre's beneficiary file ---------------------------------------------------------
create or replace view cns.profiles as
select  b.id                                                    as id,
        b.person_id                                             as person_id,
        case when b.archived_at is null then 'Active' else 'Closed' end as profile_status,
        b.archived_at                                           as closed_at,
        case when b.archived_at is null then null else 'مؤرشف من شاشة المستفيدين' end as closed_reason,
        null::integer                                           as emergency_flag_id,
        null::timestamp(3)                                      as flag_changed_at,
        null::integer                                           as referral_source_id,
        b.notes                                                 as common_details,
        b.created_at                                            as created_at,
        b.updated_at                                            as modified_at,
        null::integer                                           as modified_by_id
from core.beneficiaries b
where b.person_id is not null and b.merged_into is null;

-- Profile history = the centre's audit trail, for the beneficiary table only ------------------------------
create or replace view cns.profile_events as
select  l.id                    as id,
        l.record_id::uuid       as profile_id,
        case l.action when 'INSERT' then 'Created'
                      when 'DELETE' then 'Closed'
                      else 'DetailsChanged' end                 as event_type,
        null::text              as from_value,
        null::text              as to_value,
        l.reason                as reason,
        l.created_at            as changed_at,
        a.account_id            as changed_by_id
from audit.log l
left join core.admins a on a.id = l.admin_id
where l.table_name = 'beneficiaries' and l.record_id is not null;

-- Payouts = the centre's settlements (one expense per payout, linked to the counsellor) -------------------
create or replace view cns.counsellor_payouts as
select  s.id                                as id,
        t.person_id                         as counsellor_person_id,
        e.spent_on                          as payout_date,
        e.amount                            as amount,
        case e.method when 'cash' then 1 else 2 end as payment_method_id,
        null::integer                       as ledger_entry_id,
        e.description                       as notes,
        (e.voided_at is not null)           as is_voided,
        e.void_reason                       as void_reason,
        e.created_at                        as created_at,
        a.account_id                        as created_by_id
from finance.counselor_settlements s
join finance.expenses e   on e.id = s.expense_id
join core.therapists t    on t.id = s.therapist_id
left join core.admins a   on a.id = e.paid_by
where t.person_id is not null;

-- Per-session payout: the centre pays a counsellor one amount for a period, not session by session, so
-- each payout is allocated to that counsellor's oldest unpaid attended sessions, in order, up to its amount.
-- Nothing is stored: the allocation is worked out here, so the two sides can never disagree.
create or replace view cns.payout_allocations as
with paid as (
    select p.id as payout_id, p.counsellor_person_id, p.payout_date, p.amount
    from cns.counsellor_payouts p
    where not p.is_voided
), owed as (
    select s.id as session_id, s.counsellor_person_id, s.start_at,
           round(s.net_price * s.counsellor_pct / 100.0, 2) as share
    from cns.sessions s
    where s.session_status_id = 2 and s.counsellor_pct > 0
), running as (
    select p.payout_id, o.session_id, o.share, p.amount,
           sum(o.share) over (partition by p.payout_id order by o.start_at, o.session_id) as cum
    from paid p
    join owed o on o.counsellor_person_id = p.counsellor_person_id
                and o.start_at::date <= p.payout_date
)
select  payout_id,
        session_id,
        least(share, greatest(amount - (cum - share), 0)) as amount
from running
where least(share, greatest(amount - (cum - share), 0)) > 0;

comment on schema cns is
    'Read-only projection of the centre''s counselling data for the courses reporting layer. The tables are booking.*, core.*, finance.*.';
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261226000600_merge_15_courses_functions.sql
-- =====================================================================================
begin;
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
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261226000700_merge_16_rules_people_content.sql
-- =====================================================================================
begin;
-- =====================================================================================================
-- SUPPORT SERVICE + COUNSELLING  |  migration 3: result format + rules for STAFF, PERSONS, CONTENT
--
-- HOW EVERY RULE WORKS (replaces the SQL Server procedures)
--   * Each rule is a function in its private schema, e.g. prg.create_person(..., p_by integer).
--     p_by = the staff member doing it. The website never passes p_by itself: the api.* wrappers
--     (migration 9) fill it from the signed-in Supabase user, so nobody can act as somebody else.
--   * Each rule returns ONE json object:
--       success : {"ok": true,  "msg": "Person created. Code: P-000001", ...new ids...}
--       refused : {"ok": false, "code": "mobile_required", "msg": "A valid mobile number is required ..."}
--     "code" lets the website show the message in Arabic; "msg" is the English text.
--   * A PostgreSQL function is all-or-nothing: if anything fails, nothing is saved.
-- =====================================================================================================

INSERT INTO lkp.app_settings (setting_key, setting_value, description) VALUES
    ('StaffLoginDomain', 'staff.supportservice.app',
     'Staff sign in with a username; Supabase needs an e-mail, so the login e-mail is username@this-domain (never used for mail)')
ON CONFLICT (setting_key) DO NOTHING;

-- =====================================================================================================
-- 0. RESULT HELPERS
-- =====================================================================================================
CREATE OR REPLACE FUNCTION lkp.fn_fail(p_code text, p_msg text) RETURNS jsonb
LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
    SELECT jsonb_build_object('ok', false, 'code', p_code, 'msg', p_msg)
$$;

CREATE OR REPLACE FUNCTION lkp.fn_ok(p_msg text, p_data jsonb DEFAULT '{}'::jsonb) RETURNS jsonb
LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
    SELECT jsonb_build_object('ok', true, 'msg', p_msg) || coalesce(p_data, '{}'::jsonb)
$$;

-- Turn a database error into a friendly refusal (unique rules, check rules ...)
CREATE OR REPLACE FUNCTION lkp.fn_fail_from_error(p_state text, p_msg text) RETURNS jsonb
LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
    SELECT lkp.fn_fail(CASE p_state WHEN '23505' THEN 'duplicate' WHEN '23514' THEN 'rule_broken'
                                    WHEN '23503' THEN 'not_found' ELSE 'error' END, p_msg)
$$;

-- Settings as numbers
CREATE OR REPLACE FUNCTION lkp.fn_setting_int(p_key text, p_default integer) RETURNS integer
LANGUAGE sql STABLE SET search_path = '' AS $$
    SELECT coalesce((SELECT CASE WHEN setting_value ~ '^[0-9]+$' THEN setting_value::integer END
                     FROM lkp.app_settings WHERE setting_key = p_key), p_default)
$$;

-- Gender typed in any style: M / F / Male / Female / first Arabic letter of the Arabic words
CREATE OR REPLACE FUNCTION prg.fn_gender(p_raw text) RETURNS char(1)
LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
    SELECT CASE
             WHEN f = '' THEN NULL
             WHEN upper(f) = 'M' OR f = U&'\0630' THEN 'M'                 -- male / Arabic dhal
             WHEN upper(f) = 'F' OR f IN (U&'\0623', U&'\0627') THEN 'F'   -- female / Arabic alef
             ELSE NULL END
    FROM (SELECT left(btrim(coalesce(p_raw, '')), 1) AS f) x
$$;

-- =====================================================================================================
-- 1. STAFF
--    Creating a user is done by the website's server part (Supabase Edge Function), because only it may
--    create a Supabase login:
--      1) sst.create_staff(..., p_auth_user_id => NULL)   -> checks everything, saves nothing ("dry run")
--      2) the Edge Function creates the Supabase login    -> gets its id
--      3) sst.create_staff(..., p_auth_user_id => id)     -> saves the user
-- =====================================================================================================
CREATE OR REPLACE FUNCTION sst.create_staff(
    p_full_name               text,
    p_username                text,
    p_user_level_id           integer,                -- 1 Manager, 2 Receptionist
    p_email                   text    DEFAULT NULL,
    p_can_use_service_app     boolean DEFAULT NULL,   -- NULL = yes for managers, no for receptionists
    p_can_use_counselling_app boolean DEFAULT NULL,
    p_person_id               integer DEFAULT NULL,
    p_auth_user_id            uuid    DEFAULT NULL,   -- NULL = only check, save nothing
    p_by                      integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE
    v_bootstrap boolean := NOT EXISTS (SELECT 1 FROM sst.support_team WHERE user_level_id = 1 AND NOT is_system_account AND is_active);
    v_prefix    text;
    v_code      text;
    v_id        integer;
    v_svc       boolean;
    v_cns       boolean;
BEGIN
    IF NOT v_bootstrap AND NOT sst.fn_has_access(p_by, 'Manager') THEN
        RETURN lkp.fn_fail('manager_only', 'Only a manager can create users.');
    END IF;
    IF v_bootstrap AND p_user_level_id IS DISTINCT FROM 1 THEN
        RETURN lkp.fn_fail('first_user_manager', 'The first account of the system must be a Manager.');
    END IF;

    p_full_name := btrim(coalesce(p_full_name, ''));
    p_username  := lower(btrim(coalesce(p_username, '')));
    p_email     := nullif(lower(btrim(p_email)), '');
    IF p_full_name = '' THEN RETURN lkp.fn_fail('name_required', 'Full name is required.'); END IF;
    IF p_username !~ '^[a-z0-9._-]{3,30}$' THEN
        RETURN lkp.fn_fail('username_invalid', 'Username: 3 to 30 characters, only English letters, digits, dot, dash or underscore, no spaces.');
    END IF;
    IF EXISTS (SELECT 1 FROM sst.support_team WHERE lower(username) = p_username) THEN
        RETURN lkp.fn_fail('username_taken', 'This username is already taken.');
    END IF;
    SELECT code_prefix INTO v_prefix FROM lkp.user_levels WHERE id = p_user_level_id;
    IF v_prefix IS NULL THEN RETURN lkp.fn_fail('level_invalid', 'Invalid user level.'); END IF;
    IF p_email IS NOT NULL AND p_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN
        RETURN lkp.fn_fail('email_invalid', 'The e-mail address is not valid.');
    END IF;
    IF p_email IS NOT NULL AND EXISTS (SELECT 1 FROM sst.support_team WHERE lower(email) = p_email) THEN
        RETURN lkp.fn_fail('email_taken', 'Another user already has this e-mail.');
    END IF;
    IF p_person_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM prg.persons WHERE id = p_person_id) THEN
        RETURN lkp.fn_fail('person_not_found', 'Linked person not found.');
    END IF;

    IF p_auth_user_id IS NULL THEN
        RETURN lkp.fn_ok('Ready to create the user.',
                         jsonb_build_object('login_email', p_username || '@' ||
                             (SELECT setting_value FROM lkp.app_settings WHERE setting_key = 'StaffLoginDomain')));
    END IF;
    IF EXISTS (SELECT 1 FROM sst.support_team WHERE auth_user_id = p_auth_user_id) THEN
        RETURN lkp.fn_fail('login_in_use', 'This login account already belongs to another user.');
    END IF;

    v_svc := coalesce(p_can_use_service_app,     p_user_level_id = 1);
    v_cns := coalesce(p_can_use_counselling_app, p_user_level_id = 1);
    v_code := v_prefix || '-' || lpad(lkp.fn_next_number(v_prefix)::text, 4, '0');

    INSERT INTO sst.support_team (user_code, username, full_name, email, user_level_id, can_use_service_app, can_use_counselling_app,
                                  auth_user_id, must_change_password, person_id, created_by_id)
    VALUES (v_code, p_username, p_full_name, p_email, p_user_level_id, v_svc, v_cns,
            p_auth_user_id, true, p_person_id, (SELECT id FROM sst.support_team WHERE id = p_by))
    RETURNING id INTO v_id;

    RETURN lkp.fn_ok('User created: ' || v_code || ' (' || p_username || '). The user must change the password at first sign-in.'
                     || CASE WHEN NOT v_svc AND NOT v_cns THEN ' Note: no app access was given yet.' ELSE '' END,
                     jsonb_build_object('staff_id', v_id, 'user_code', v_code));
EXCEPTION WHEN unique_violation OR check_violation OR foreign_key_violation THEN
    RETURN lkp.fn_fail_from_error(SQLSTATE, SQLERRM);
END $$;

-- Change a user's details / access / disable. NULL = keep the current value.
CREATE OR REPLACE FUNCTION sst.update_staff(
    p_staff_id                integer,
    p_full_name               text    DEFAULT NULL,
    p_email                   text    DEFAULT NULL,
    p_user_level_id           integer DEFAULT NULL,
    p_can_use_service_app     boolean DEFAULT NULL,
    p_can_use_counselling_app boolean DEFAULT NULL,
    p_is_active               boolean DEFAULT NULL,
    p_last_working_date       date    DEFAULT NULL,
    p_by                      integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_level integer; v_active boolean;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Manager') THEN RETURN lkp.fn_fail('manager_only', 'Only a manager can change users.'); END IF;
    IF NOT EXISTS (SELECT 1 FROM sst.support_team WHERE id = p_staff_id AND NOT is_system_account) THEN
        RETURN lkp.fn_fail('user_not_found', 'User not found.');
    END IF;
    p_full_name := nullif(btrim(p_full_name), '');
    p_email     := nullif(lower(btrim(p_email)), '');
    IF p_user_level_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM lkp.user_levels WHERE id = p_user_level_id) THEN
        RETURN lkp.fn_fail('level_invalid', 'Invalid user level.');
    END IF;
    IF p_email IS NOT NULL AND p_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN
        RETURN lkp.fn_fail('email_invalid', 'The e-mail address is not valid.');
    END IF;
    IF p_email IS NOT NULL AND EXISTS (SELECT 1 FROM sst.support_team WHERE lower(email) = p_email AND id <> p_staff_id) THEN
        RETURN lkp.fn_fail('email_taken', 'Another user already has this e-mail.');
    END IF;

    SELECT coalesce(p_user_level_id, user_level_id), coalesce(p_is_active, is_active) INTO v_level, v_active
    FROM sst.support_team WHERE id = p_staff_id;
    IF (v_level <> 1 OR NOT v_active)
       AND NOT EXISTS (SELECT 1 FROM sst.support_team WHERE user_level_id = 1 AND is_active AND NOT is_system_account AND id <> p_staff_id) THEN
        RETURN lkp.fn_fail('last_manager', 'This is the last active manager - the change would lock everyone out of the Managers part.');
    END IF;

    UPDATE sst.support_team
       SET full_name               = coalesce(p_full_name, full_name),
           email                   = coalesce(p_email, email),
           user_level_id           = v_level,
           can_use_service_app     = coalesce(p_can_use_service_app, can_use_service_app),
           can_use_counselling_app = coalesce(p_can_use_counselling_app, can_use_counselling_app),
           is_active               = v_active,
           last_working_date       = coalesce(p_last_working_date, last_working_date),
           modified_by_id          = p_by
     WHERE id = p_staff_id;
    RETURN lkp.fn_ok(CASE WHEN NOT v_active THEN 'User disabled.' ELSE 'User updated.' END);
EXCEPTION WHEN unique_violation OR check_violation THEN
    RETURN lkp.fn_fail_from_error(SQLSTATE, SQLERRM);
END $$;

-- After the Supabase sign-in: may this user open this part of the website? Records the sign-in.
-- p_app: 'Service' | 'Counselling' | 'Manager'
CREATE OR REPLACE FUNCTION sst.sign_in_check(p_app text, p_by integer) RETURNS jsonb
LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE r record; v_ok boolean; v_why text;
BEGIN
    IF p_app NOT IN ('Service', 'Counselling', 'Manager') THEN
        RETURN lkp.fn_fail('app_unknown', 'Unknown app name (use Service, Counselling or Manager).');
    END IF;
    SELECT s.id, s.full_name, s.username, s.user_level_id, ul.level_name, s.must_change_password,
           s.can_use_service_app, s.can_use_counselling_app
    INTO r FROM sst.support_team s JOIN lkp.user_levels ul ON ul.id = s.user_level_id
    WHERE s.id = p_by AND s.is_active AND NOT s.is_system_account;

    IF r.id IS NULL THEN
        v_ok := false; v_why := 'This account is disabled or unknown. Please contact a manager.';
    ELSIF NOT sst.fn_has_access(r.id, p_app) THEN
        v_ok := false; v_why := 'Your account does not have access to this part.';
    ELSE
        v_ok := true;
        UPDATE sst.support_team SET last_login_at = lkp.fn_now() WHERE id = r.id;
    END IF;

    INSERT INTO logs.activity_log (staff_id, app_name, action_name, is_success, error_message)
    VALUES ((SELECT id FROM sst.support_team WHERE id = p_by), p_app, 'Login', v_ok, v_why);

    IF NOT v_ok THEN
        RETURN lkp.fn_fail(CASE WHEN r.id IS NULL THEN 'account_disabled' ELSE 'no_access' END, v_why);
    END IF;
    RETURN lkp.fn_ok('Welcome, ' || r.full_name || '.' || CASE WHEN r.must_change_password THEN ' Please change your password now.' ELSE '' END,
                     jsonb_build_object('staff_id', r.id, 'full_name', r.full_name, 'username', r.username,
                                        'user_level_id', r.user_level_id, 'user_level', r.level_name,
                                        'must_change_password', r.must_change_password,
                                        'can_use_service_app', r.can_use_service_app,
                                        'can_use_counselling_app', r.can_use_counselling_app,
                                        'is_manager', r.user_level_id = 1));
END $$;

-- The user changed the own password in Supabase: clear the "must change" flag.
CREATE OR REPLACE FUNCTION sst.password_changed(p_by integer) RETURNS jsonb
LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Any') THEN RETURN lkp.fn_fail('user_not_found', 'User not found.'); END IF;
    UPDATE sst.support_team SET must_change_password = false, password_changed_at = lkp.fn_now(), modified_by_id = p_by WHERE id = p_by;
    INSERT INTO logs.activity_log (staff_id, action_name, is_success) VALUES (p_by, 'ChangePassword', true);
    RETURN lkp.fn_ok('Password changed.');
END $$;

-- A manager resets a user's password. Step 1 (check, returns the login id for the Edge Function),
-- step 2 after Supabase changed it: the user must change it at the next sign-in.
CREATE OR REPLACE FUNCTION sst.reset_password(p_staff_id integer, p_done boolean, p_by integer) RETURNS jsonb
LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_auth uuid;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Manager') THEN RETURN lkp.fn_fail('manager_only', 'Only a manager can reset passwords.'); END IF;
    SELECT auth_user_id INTO v_auth FROM sst.support_team WHERE id = p_staff_id AND NOT is_system_account;
    IF v_auth IS NULL THEN RETURN lkp.fn_fail('user_not_found', 'User not found.'); END IF;
    IF NOT coalesce(p_done, false) THEN
        RETURN lkp.fn_ok('Ready to reset the password.', jsonb_build_object('auth_user_id', v_auth,
                         'min_password_length', lkp.fn_setting_int('MinPasswordLength', 8)));
    END IF;
    UPDATE sst.support_team SET must_change_password = true, modified_by_id = p_by WHERE id = p_staff_id;
    INSERT INTO logs.activity_log (staff_id, action_name, entity_name, entity_id, is_success)
    VALUES (p_by, 'ResetPassword', 'Staff', p_staff_id, true);
    RETURN lkp.fn_ok('Password reset. The user must change it at the next sign-in.');
END $$;

-- =====================================================================================================
-- 2. PERSONS
-- =====================================================================================================

-- Find-or-create. Adult: matched by the normalized mobile. Child / baby: needs an adult guardian + birth date.
CREATE OR REPLACE FUNCTION prg.create_person(
    p_full_name          text,
    p_mobile             text    DEFAULT NULL,     -- raw, any format (adults)
    p_is_dependent       boolean DEFAULT false,
    p_guardian_person_id integer DEFAULT NULL,     -- children only
    p_email              text    DEFAULT NULL,
    p_national_id        text    DEFAULT NULL,
    p_birth_date         date    DEFAULT NULL,
    p_gender             text    DEFAULT NULL,
    p_address            text    DEFAULT NULL,
    p_by                 integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_mob text; v_id integer; v_code text;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Any') THEN RETURN lkp.fn_fail('sign_in_again', 'Please sign in again (unknown or disabled user).'); END IF;
    p_full_name    := btrim(coalesce(p_full_name, ''));
    p_is_dependent := coalesce(p_is_dependent, false);
    p_national_id  := nullif(btrim(p_national_id), '');
    IF p_full_name = '' THEN RETURN lkp.fn_fail('name_required', 'Full name is required.'); END IF;

    IF NOT p_is_dependent THEN
        v_mob := prg.fn_normalize_mobile(p_mobile);
        IF v_mob IS NULL THEN RETURN lkp.fn_fail('mobile_required', 'A valid mobile number is required for an adult.'); END IF;
        SELECT id, person_code INTO v_id, v_code FROM prg.persons WHERE mobile_e164 = v_mob AND NOT is_dependent;
        IF v_id IS NOT NULL THEN
            RETURN lkp.fn_ok('Person already exists (matched by mobile number).',
                             jsonb_build_object('person_id', v_id, 'person_code', v_code, 'is_new', false));
        END IF;
    ELSE
        IF p_guardian_person_id IS NULL OR NOT EXISTS (SELECT 1 FROM prg.persons WHERE id = p_guardian_person_id AND NOT is_dependent AND is_active) THEN
            RETURN lkp.fn_fail('guardian_required', 'A child / baby needs an active adult guardian.');
        END IF;
        IF p_birth_date IS NULL THEN RETURN lkp.fn_fail('birth_date_required', 'Birth date is required for a child / baby.'); END IF;
        SELECT id, person_code INTO v_id, v_code FROM prg.persons
        WHERE is_dependent AND guardian_person_id = p_guardian_person_id AND full_name = p_full_name AND birth_date = p_birth_date;
        IF v_id IS NOT NULL THEN
            RETURN lkp.fn_ok('Child already exists under this guardian.',
                             jsonb_build_object('person_id', v_id, 'person_code', v_code, 'is_new', false));
        END IF;
    END IF;

    IF p_national_id IS NOT NULL AND EXISTS (SELECT 1 FROM prg.persons WHERE national_id = p_national_id) THEN
        RETURN lkp.fn_fail('national_id_taken', 'Another person already has this national ID.');
    END IF;

    BEGIN
        v_code := 'P-' || lpad(lkp.fn_next_number('PERSON')::text, 6, '0');
        INSERT INTO prg.persons (person_code, full_name, is_dependent, guardian_person_id, mobile_e164, email, national_id,
                                 birth_date, gender, address, created_by_id)
        VALUES (v_code, p_full_name, p_is_dependent, CASE WHEN p_is_dependent THEN p_guardian_person_id END,
                CASE WHEN NOT p_is_dependent THEN v_mob END, nullif(btrim(p_email), ''), p_national_id,
                p_birth_date, prg.fn_gender(p_gender), nullif(btrim(p_address), ''), p_by)
        RETURNING id INTO v_id;
        INSERT INTO prg.person_roles (person_id, role_id, created_by_id)
        SELECT v_id, id, p_by FROM lkp.person_roles WHERE role_name = 'Member';
    EXCEPTION WHEN unique_violation THEN
        -- two people saved the same mobile at the same moment: return the first one
        SELECT id, person_code INTO v_id, v_code FROM prg.persons WHERE mobile_e164 = v_mob AND NOT is_dependent;
        IF v_id IS NOT NULL THEN
            RETURN lkp.fn_ok('Person already exists (matched by mobile number).',
                             jsonb_build_object('person_id', v_id, 'person_code', v_code, 'is_new', false));
        END IF;
        RETURN lkp.fn_fail_from_error(SQLSTATE, SQLERRM);
    END;

    RETURN lkp.fn_ok('Person created. Code: ' || v_code, jsonb_build_object('person_id', v_id, 'person_code', v_code, 'is_new', true));
END $$;

-- Edit a person. NULL = keep. A new mobile is normalized and must not belong to someone else.
CREATE OR REPLACE FUNCTION prg.update_person(
    p_person_id   integer,
    p_full_name   text    DEFAULT NULL,
    p_mobile      text    DEFAULT NULL,
    p_email       text    DEFAULT NULL,
    p_national_id text    DEFAULT NULL,
    p_birth_date  date    DEFAULT NULL,
    p_gender      text    DEFAULT NULL,
    p_address     text    DEFAULT NULL,
    p_notes       text    DEFAULT NULL,
    p_is_active   boolean DEFAULT NULL,
    p_by          integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_dep boolean; v_mob text;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Any') THEN RETURN lkp.fn_fail('sign_in_again', 'Please sign in again (unknown or disabled user).'); END IF;
    SELECT is_dependent INTO v_dep FROM prg.persons WHERE id = p_person_id;
    IF v_dep IS NULL THEN RETURN lkp.fn_fail('person_not_found', 'Person not found.'); END IF;
    p_full_name   := nullif(btrim(p_full_name), '');
    p_national_id := nullif(btrim(p_national_id), '');
    IF nullif(btrim(p_mobile), '') IS NOT NULL THEN
        IF v_dep THEN RETURN lkp.fn_fail('child_no_mobile', 'A child / baby has no own mobile number (the guardian''s is used).'); END IF;
        v_mob := prg.fn_normalize_mobile(p_mobile);
        IF v_mob IS NULL THEN RETURN lkp.fn_fail('mobile_invalid', 'The mobile number is not valid.'); END IF;
        IF EXISTS (SELECT 1 FROM prg.persons WHERE mobile_e164 = v_mob AND id <> p_person_id) THEN
            RETURN lkp.fn_fail('mobile_taken', 'Another person already has this mobile number.');
        END IF;
    END IF;
    IF p_national_id IS NOT NULL AND EXISTS (SELECT 1 FROM prg.persons WHERE national_id = p_national_id AND id <> p_person_id) THEN
        RETURN lkp.fn_fail('national_id_taken', 'Another person already has this national ID.');
    END IF;

    UPDATE prg.persons
       SET full_name      = coalesce(p_full_name, full_name),
           mobile_e164    = coalesce(v_mob, mobile_e164),
           email          = coalesce(nullif(btrim(p_email), ''), email),
           national_id    = coalesce(p_national_id, national_id),
           birth_date     = coalesce(p_birth_date, birth_date),
           gender         = coalesce(prg.fn_gender(p_gender), gender),
           address        = coalesce(p_address, address),
           notes          = coalesce(p_notes, notes),
           is_active      = coalesce(p_is_active, is_active),
           modified_by_id = p_by
     WHERE id = p_person_id;
    RETURN lkp.fn_ok('Person updated.');
EXCEPTION WHEN unique_violation OR check_violation THEN
    RETURN lkp.fn_fail_from_error(SQLSTATE, SQLERRM);
END $$;

-- Give a person an extra role (Instructor, Counsellor ...) - managers
CREATE OR REPLACE FUNCTION prg.assign_role(p_person_id integer, p_role_name text, p_by integer) RETURNS jsonb
LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_role integer;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Manager') THEN RETURN lkp.fn_fail('manager_only', 'Only a manager can assign roles.'); END IF;
    SELECT id INTO v_role FROM lkp.person_roles WHERE role_name = p_role_name AND is_active;
    IF v_role IS NULL THEN RETURN lkp.fn_fail('role_unknown', 'Unknown role.'); END IF;
    IF NOT EXISTS (SELECT 1 FROM prg.persons WHERE id = p_person_id AND NOT is_dependent) THEN
        RETURN lkp.fn_fail('adult_only', 'Roles can only be given to existing adult persons.');
    END IF;
    INSERT INTO prg.person_roles (person_id, role_id, created_by_id) VALUES (p_person_id, v_role, p_by)
    ON CONFLICT (person_id, role_id) DO NOTHING;
    RETURN lkp.fn_ok('Role assigned.');
END $$;

-- =====================================================================================================
-- 3. CONTENT (courses / seminars) - managers
-- =====================================================================================================
CREATE OR REPLACE FUNCTION prg.create_content(
    p_content_name    text,
    p_content_type_id integer,
    p_segment_id      integer,
    p_description     text    DEFAULT NULL,
    p_by              integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_prefix text; v_code text; v_id integer;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Manager') THEN RETURN lkp.fn_fail('manager_only', 'Only a manager can add courses / seminars.'); END IF;
    p_content_name := btrim(coalesce(p_content_name, ''));
    IF p_content_name = '' THEN RETURN lkp.fn_fail('name_required', 'Content name is required.'); END IF;
    SELECT code_prefix INTO v_prefix FROM lkp.content_types WHERE id = p_content_type_id AND is_active;
    IF v_prefix IS NULL THEN RETURN lkp.fn_fail('type_invalid', 'Invalid or inactive content type.'); END IF;
    IF NOT EXISTS (SELECT 1 FROM lkp.segment_types WHERE id = p_segment_id AND is_active) THEN
        RETURN lkp.fn_fail('segment_invalid', 'Invalid or inactive segment.');
    END IF;
    IF EXISTS (SELECT 1 FROM prg.content WHERE content_type_id = p_content_type_id AND content_name = p_content_name) THEN
        RETURN lkp.fn_fail('content_exists', 'Content with this name already exists for this type.');
    END IF;

    v_code := v_prefix || '-' || lpad(lkp.fn_next_number(v_prefix)::text, 3, '0');
    INSERT INTO prg.content (content_code, content_name, content_type_id, segment_id, description, created_by_id)
    VALUES (v_code, p_content_name, p_content_type_id, p_segment_id, nullif(btrim(p_description), ''), p_by)
    RETURNING id INTO v_id;            -- a trigger adds it to the finance tree (migration 7)
    RETURN lkp.fn_ok('Content created. Code: ' || v_code, jsonb_build_object('content_id', v_id, 'content_code', v_code));
EXCEPTION WHEN unique_violation OR check_violation THEN
    RETURN lkp.fn_fail_from_error(SQLSTATE, SQLERRM);
END $$;

CREATE OR REPLACE FUNCTION prg.update_content(
    p_content_id   integer,
    p_content_name text    DEFAULT NULL,
    p_segment_id   integer DEFAULT NULL,
    p_description  text    DEFAULT NULL,
    p_is_active    boolean DEFAULT NULL,
    p_by           integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Manager') THEN RETURN lkp.fn_fail('manager_only', 'Only a manager can change courses / seminars.'); END IF;
    IF NOT EXISTS (SELECT 1 FROM prg.content WHERE id = p_content_id) THEN RETURN lkp.fn_fail('content_not_found', 'Content not found.'); END IF;
    p_content_name := nullif(btrim(p_content_name), '');
    IF p_content_name IS NOT NULL AND EXISTS (
           SELECT 1 FROM prg.content c
           WHERE c.id <> p_content_id AND c.content_name = p_content_name
             AND c.content_type_id = (SELECT content_type_id FROM prg.content WHERE id = p_content_id)) THEN
        RETURN lkp.fn_fail('content_exists', 'Another content of the same type already has this name.');
    END IF;
    IF p_segment_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM lkp.segment_types WHERE id = p_segment_id AND is_active) THEN
        RETURN lkp.fn_fail('segment_invalid', 'Invalid or inactive segment.');
    END IF;

    UPDATE prg.content
       SET content_name   = coalesce(p_content_name, content_name),
           segment_id     = coalesce(p_segment_id, segment_id),
           description    = coalesce(p_description, description),
           is_active      = coalesce(p_is_active, is_active),
           modified_by_id = p_by
     WHERE id = p_content_id;          -- a trigger keeps the finance row in step (migration 7)
    RETURN lkp.fn_ok('Content updated.');
EXCEPTION WHEN unique_violation OR check_violation THEN
    RETURN lkp.fn_fail_from_error(SQLSTATE, SQLERRM);
END $$;
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261226000800_merge_17_rules_rounds.sql
-- =====================================================================================
begin;
-- =====================================================================================================
-- SUPPORT SERVICE + COUNSELLING  |  migration 4: rules for ROUNDS, ENROLLMENTS, LECTURES, ATTENDANCE, ATTACHMENTS
-- Same pattern as migration 3: every rule returns {"ok", "code", "msg", ...}.
-- =====================================================================================================

-- Is this person an instructor?
CREATE OR REPLACE FUNCTION prg.fn_is_instructor(p_person_id integer) RETURNS boolean
LANGUAGE sql STABLE SET search_path = '' AS $$
    SELECT EXISTS (SELECT 1 FROM prg.person_roles pr JOIN lkp.person_roles r ON r.id = pr.role_id
                   WHERE pr.person_id = p_person_id AND r.role_name = 'Instructor')
$$;

-- =====================================================================================================
-- 1. ROUNDS (managers)
-- =====================================================================================================
-- Several rounds of the same course may be open at the same time. The form text must still point to ONE round,
-- so when the text is already used by another open round, the round number is added: "Trust" -> "Trust - Round 2".
CREATE OR REPLACE FUNCTION prg.create_round(
    p_content_id               integer,
    p_price                    numeric,
    p_round_number             integer DEFAULT NULL,     -- NULL = next free number for this content
    p_leader_person_id         integer DEFAULT NULL,
    p_start_date               date    DEFAULT NULL,
    p_end_date                 date    DEFAULT NULL,
    p_max_capacity             integer DEFAULT NULL,
    p_sessions_count           integer DEFAULT NULL,
    p_session_duration_minutes integer DEFAULT NULL,
    p_form_choice_label        text    DEFAULT NULL,
    p_round_status_id          integer DEFAULT 1,
    p_notes                    text    DEFAULT NULL,
    p_by                       integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_id integer;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Manager') THEN RETURN lkp.fn_fail('manager_only', 'Only a manager can add rounds.'); END IF;
    -- lock the course row: two managers adding a round at the same moment get different numbers
    PERFORM 1 FROM prg.content WHERE id = p_content_id AND is_active FOR UPDATE;
    IF NOT FOUND THEN RETURN lkp.fn_fail('content_not_found', 'Content not found or inactive.'); END IF;
    IF p_price IS NULL OR p_price < 0 THEN RETURN lkp.fn_fail('price_invalid', 'Price is required and cannot be negative.'); END IF;
    IF p_end_date < p_start_date THEN RETURN lkp.fn_fail('dates_invalid', 'End date must be on or after the start date.'); END IF;
    p_round_status_id := coalesce(p_round_status_id, 1);
    IF p_round_status_id NOT IN (1, 2, 3) THEN
        RETURN lkp.fn_fail('status_invalid', 'A new round must be Planned, Open for Registration or Running.');
    END IF;
    IF p_leader_person_id IS NOT NULL AND NOT prg.fn_is_instructor(p_leader_person_id) THEN
        RETURN lkp.fn_fail('leader_not_instructor', 'The leader must be a person with the Instructor role.');
    END IF;

    IF p_round_number IS NULL THEN
        SELECT coalesce(max(round_number), 0) + 1 INTO p_round_number FROM prg.rounds WHERE content_id = p_content_id;
    ELSIF EXISTS (SELECT 1 FROM prg.rounds WHERE content_id = p_content_id AND round_number = p_round_number) THEN
        RETURN lkp.fn_fail('round_number_taken', 'This round number already exists for the content.');
    END IF;

    p_form_choice_label := nullif(btrim(p_form_choice_label), '');
    IF p_form_choice_label IS NOT NULL
       AND EXISTS (SELECT 1 FROM prg.rounds WHERE form_choice_label = p_form_choice_label AND is_active AND round_status_id IN (1, 2, 3)) THEN
        p_form_choice_label := left(p_form_choice_label, 180) || ' - Round ' || p_round_number;
        IF EXISTS (SELECT 1 FROM prg.rounds WHERE form_choice_label = p_form_choice_label AND is_active AND round_status_id IN (1, 2, 3)) THEN
            RETURN lkp.fn_fail('form_text_taken', 'Another open round already uses the form text "' || p_form_choice_label || '". Please type a different text.');
        END IF;
    END IF;

    INSERT INTO prg.rounds (content_id, round_number, round_status_id, leader_person_id, price, start_date, end_date, max_capacity,
                            sessions_count, session_duration_minutes, form_choice_label, notes, created_by_id)
    VALUES (p_content_id, p_round_number, p_round_status_id, p_leader_person_id, p_price, p_start_date, p_end_date, p_max_capacity,
            p_sessions_count, p_session_duration_minutes, p_form_choice_label, nullif(btrim(p_notes), ''), p_by)
    RETURNING id INTO v_id;
    RETURN lkp.fn_ok('Round ' || p_round_number || ' created.' || coalesce(' Form text: "' || p_form_choice_label || '".', ''),
                     jsonb_build_object('round_id', v_id, 'round_number', p_round_number, 'form_choice_label', p_form_choice_label));
EXCEPTION WHEN unique_violation OR check_violation THEN
    RETURN lkp.fn_fail_from_error(SQLSTATE, SQLERRM);
END $$;

-- Changing the price only affects NEW enrollments; existing ones keep the price they signed with.
-- p_clear_form_choice = true removes the form text (the round is taken off the form).
CREATE OR REPLACE FUNCTION prg.update_round(
    p_round_id                 integer,
    p_price                    numeric DEFAULT NULL,
    p_round_status_id          integer DEFAULT NULL,
    p_leader_person_id         integer DEFAULT NULL,
    p_start_date               date    DEFAULT NULL,
    p_end_date                 date    DEFAULT NULL,
    p_max_capacity             integer DEFAULT NULL,
    p_sessions_count           integer DEFAULT NULL,
    p_session_duration_minutes integer DEFAULT NULL,
    p_form_choice_label        text    DEFAULT NULL,
    p_clear_form_choice        boolean DEFAULT false,
    p_is_active                boolean DEFAULT NULL,
    p_notes                    text    DEFAULT NULL,
    p_by                       integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_status integer; v_label text; v_active boolean;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Manager') THEN RETURN lkp.fn_fail('manager_only', 'Only a manager can change rounds or prices.'); END IF;
    PERFORM 1 FROM prg.rounds WHERE id = p_round_id FOR UPDATE;
    IF NOT FOUND THEN RETURN lkp.fn_fail('round_not_found', 'Round not found.'); END IF;
    IF p_price < 0 THEN RETURN lkp.fn_fail('price_invalid', 'Price cannot be negative.'); END IF;
    IF p_round_status_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM lkp.round_statuses WHERE id = p_round_status_id) THEN
        RETURN lkp.fn_fail('status_invalid', 'Invalid round status.');
    END IF;
    IF p_max_capacity IS NOT NULL
       AND p_max_capacity < (SELECT count(*) FROM prg.enrollments WHERE round_id = p_round_id AND is_active AND status_id IN (2, 3, 4)) THEN
        RETURN lkp.fn_fail('capacity_too_low', 'Capacity cannot be lower than the number of confirmed / attending / graduated people.');
    END IF;
    IF p_leader_person_id IS NOT NULL AND NOT prg.fn_is_instructor(p_leader_person_id) THEN
        RETURN lkp.fn_fail('leader_not_instructor', 'The leader must be a person with the Instructor role.');
    END IF;

    SELECT coalesce(p_round_status_id, round_status_id),
           CASE WHEN coalesce(p_clear_form_choice, false) THEN NULL ELSE coalesce(nullif(btrim(p_form_choice_label), ''), form_choice_label) END,
           coalesce(p_is_active, is_active)
    INTO v_status, v_label, v_active
    FROM prg.rounds WHERE id = p_round_id;
    IF v_label IS NOT NULL AND v_active AND v_status IN (1, 2, 3)
       AND EXISTS (SELECT 1 FROM prg.rounds WHERE form_choice_label = v_label AND id <> p_round_id AND is_active AND round_status_id IN (1, 2, 3)) THEN
        RETURN lkp.fn_fail('form_text_taken', 'Another open round already uses this form choice text.');
    END IF;

    UPDATE prg.rounds
       SET price                    = coalesce(p_price, price),
           round_status_id          = v_status,
           leader_person_id         = coalesce(p_leader_person_id, leader_person_id),
           start_date               = coalesce(p_start_date, start_date),
           end_date                 = coalesce(p_end_date, end_date),
           max_capacity             = coalesce(p_max_capacity, max_capacity),
           sessions_count           = coalesce(p_sessions_count, sessions_count),
           session_duration_minutes = coalesce(p_session_duration_minutes, session_duration_minutes),
           form_choice_label        = v_label,
           is_active                = v_active,
           notes                    = coalesce(p_notes, notes),
           modified_by_id           = p_by
     WHERE id = p_round_id;
    RETURN lkp.fn_ok('Round updated.' || CASE WHEN p_price IS NOT NULL THEN ' The new price applies to new enrollments only.' ELSE '' END);
EXCEPTION WHEN unique_violation OR check_violation THEN
    RETURN lkp.fn_fail_from_error(SQLSTATE, SQLERRM);
END $$;

-- "Add new course": the course / seminar and its first round in ONE step (all or nothing)
CREATE OR REPLACE FUNCTION prg.create_course_with_first_round(
    p_content_name             text,
    p_content_type_id          integer,
    p_segment_id               integer,
    p_price                    numeric,
    p_description              text    DEFAULT NULL,
    p_leader_person_id         integer DEFAULT NULL,
    p_start_date               date    DEFAULT NULL,
    p_end_date                 date    DEFAULT NULL,
    p_max_capacity             integer DEFAULT NULL,
    p_sessions_count           integer DEFAULT NULL,
    p_session_duration_minutes integer DEFAULT NULL,
    p_form_choice_label        text    DEFAULT NULL,
    p_round_status_id          integer DEFAULT 1,
    p_by                       integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE c jsonb; r jsonb;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Manager') THEN RETURN lkp.fn_fail('manager_only', 'Only a manager can add courses / seminars.'); END IF;
    BEGIN
        c := prg.create_content(p_content_name, p_content_type_id, p_segment_id, p_description, p_by);
        IF NOT (c ->> 'ok')::boolean THEN RETURN c; END IF;
        r := prg.create_round((c ->> 'content_id')::integer, p_price, NULL, p_leader_person_id, p_start_date, p_end_date, p_max_capacity,
                              p_sessions_count, p_session_duration_minutes, p_form_choice_label, p_round_status_id, NULL, p_by);
        IF NOT (r ->> 'ok')::boolean THEN
            RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = 'round_failed';   -- undo the course too
        END IF;
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM <> 'round_failed' THEN RAISE; END IF;
        RETURN jsonb_set(r, '{msg}', to_jsonb('Nothing was saved: ' || (r ->> 'msg')));
    END;
    RETURN lkp.fn_ok('Created ' || (c ->> 'content_code') || ' with round 1.',
                     jsonb_build_object('content_id', (c ->> 'content_id')::integer, 'content_code', c ->> 'content_code',
                                        'round_id', (r ->> 'round_id')::integer));
END $$;

-- =====================================================================================================
-- 2. ENROLLMENTS (Service part). The round's CURRENT price is copied into agreed_price.
--    No discount here: discounts only through fin.request_discount + manager approval.
-- =====================================================================================================
CREATE OR REPLACE FUNCTION prg.create_enrollment(
    p_person_id  integer,
    p_round_id   integer,
    p_applied_at timestamp DEFAULT NULL,      -- NULL = now (pass the form submission time)
    p_notes      text      DEFAULT NULL,
    p_by         integer   DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_price numeric; v_status integer; v_id integer;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Service') THEN RETURN lkp.fn_fail('no_service_access', 'You do not have access to the Support Service part.'); END IF;
    IF NOT EXISTS (SELECT 1 FROM prg.persons WHERE id = p_person_id AND is_active) THEN
        RETURN lkp.fn_fail('person_not_found', 'Person not found or inactive.');
    END IF;
    SELECT price, round_status_id INTO v_price, v_status FROM prg.rounds WHERE id = p_round_id AND is_active;
    IF v_price IS NULL THEN RETURN lkp.fn_fail('round_not_found', 'Round not found or inactive.'); END IF;
    IF v_status IN (4, 5) THEN RETURN lkp.fn_fail('round_closed', 'This round is completed or cancelled.'); END IF;

    SELECT id INTO v_id FROM prg.enrollments WHERE person_id = p_person_id AND round_id = p_round_id AND status_id <> 5 AND is_active;
    IF v_id IS NOT NULL THEN
        RETURN lkp.fn_fail('already_enrolled', 'This person is already enrolled in this round.') || jsonb_build_object('enrollment_id', v_id);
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

-- Allowed moves:  Applied -> Confirmed | Cancelled ;  Confirmed -> Attending | Cancelled ;  Attending -> Graduated | Cancelled
CREATE OR REPLACE FUNCTION prg.change_enrollment_status(
    p_enrollment_id integer,
    p_new_status_id integer,
    p_reason        text    DEFAULT NULL,      -- required when cancelling
    p_by            integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_old integer; v_round integer; v_cap integer; v_taken integer; v_now timestamp := lkp.fn_now();
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Service') THEN RETURN lkp.fn_fail('no_service_access', 'You do not have access to the Support Service part.'); END IF;
    SELECT status_id, round_id INTO v_old, v_round FROM prg.enrollments WHERE id = p_enrollment_id AND is_active;
    IF v_old IS NULL THEN RETURN lkp.fn_fail('enrollment_not_found', 'Enrollment not found.'); END IF;
    IF (v_old, p_new_status_id) NOT IN ((1, 2), (1, 5), (2, 3), (2, 5), (3, 4), (3, 5)) THEN
        RETURN lkp.fn_fail('status_move_invalid', 'This status change is not allowed from the current status.');
    END IF;
    p_reason := nullif(btrim(p_reason), '');
    IF p_new_status_id = 5 AND p_reason IS NULL THEN RETURN lkp.fn_fail('reason_required', 'A cancellation reason is required.'); END IF;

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
           modified_by_id      = p_by
     WHERE id = p_enrollment_id;
    INSERT INTO prg.enrollment_status_history (enrollment_id, from_status_id, to_status_id, changed_by_id, reason)
    VALUES (p_enrollment_id, v_old, p_new_status_id, p_by, p_reason);

    -- a cancelled enrollment cannot keep a pending discount request
    IF p_new_status_id = 5 THEN
        UPDATE fin.discount_requests
           SET status = 'Rejected', decided_at = v_now, decided_by_email = '(system)', decided_by_staff_id = p_by,
               decision_note = 'Enrollment cancelled', modified_by_id = p_by
         WHERE enrollment_id = p_enrollment_id AND status = 'Pending';
    END IF;
    RETURN lkp.fn_ok('Status changed.');
END $$;

-- =====================================================================================================
-- 3. LECTURES AND ATTENDANCE (Service part)
-- =====================================================================================================
CREATE OR REPLACE FUNCTION prg.generate_sessions(
    p_round_id           integer,
    p_first_session_date date,
    p_interval_days      integer DEFAULT 7,
    p_start_time         time    DEFAULT NULL,
    p_by                 integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_cnt integer; v_dur integer; v_leader integer;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Service') THEN RETURN lkp.fn_fail('no_service_access', 'You do not have access to the Support Service part.'); END IF;
    SELECT sessions_count, session_duration_minutes, leader_person_id INTO v_cnt, v_dur, v_leader
    FROM prg.rounds WHERE id = p_round_id FOR UPDATE;
    IF NOT FOUND THEN RETURN lkp.fn_fail('round_not_found', 'Round not found.'); END IF;
    IF coalesce(v_cnt, 0) <= 0 THEN RETURN lkp.fn_fail('sessions_count_missing', 'Set the number of sessions on the round first.'); END IF;
    IF p_first_session_date IS NULL THEN RETURN lkp.fn_fail('first_date_required', 'The first lecture date is required.'); END IF;
    IF coalesce(p_interval_days, 0) < 1 THEN RETURN lkp.fn_fail('interval_invalid', 'Interval must be at least 1 day.'); END IF;
    IF EXISTS (SELECT 1 FROM prg.sessions WHERE round_id = p_round_id) THEN
        RETURN lkp.fn_fail('sessions_exist', 'This round already has lectures.');
    END IF;

    INSERT INTO prg.sessions (round_id, session_number, session_date, start_time, end_time, instructor_person_id, created_by_id)
    SELECT p_round_id, n, p_first_session_date + (n - 1) * p_interval_days, p_start_time,
           CASE WHEN p_start_time IS NOT NULL AND v_dur IS NOT NULL THEN (p_start_time + make_interval(mins => v_dur))::time(0) END,
           v_leader, p_by
    FROM generate_series(1, v_cnt) AS n;
    RETURN lkp.fn_ok(v_cnt || ' lectures created.', jsonb_build_object('sessions_created', v_cnt));
EXCEPTION WHEN check_violation THEN
    RETURN lkp.fn_fail('time_invalid', 'The lecture would end after midnight. Please choose an earlier start time.');
END $$;

CREATE OR REPLACE FUNCTION prg.record_attendance(
    p_session_id           integer,
    p_enrollment_id        integer,
    p_attendance_status_id integer,
    p_notes                text    DEFAULT NULL,
    p_by                   integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_round integer; v_eround integer; v_estatus integer;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Service') THEN RETURN lkp.fn_fail('no_service_access', 'You do not have access to the Support Service part.'); END IF;
    SELECT round_id INTO v_round FROM prg.sessions WHERE id = p_session_id;
    SELECT round_id, status_id INTO v_eround, v_estatus FROM prg.enrollments WHERE id = p_enrollment_id AND is_active;
    IF v_round IS NULL OR v_eround IS NULL THEN RETURN lkp.fn_fail('not_found', 'Lecture or enrollment not found.'); END IF;
    IF v_round <> v_eround THEN RETURN lkp.fn_fail('round_mismatch', 'The enrollment belongs to a different round than the lecture.'); END IF;
    IF v_estatus = 5 THEN RETURN lkp.fn_fail('enrollment_cancelled', 'Cancelled enrollments cannot be marked.'); END IF;
    IF NOT EXISTS (SELECT 1 FROM lkp.attendance_statuses WHERE id = p_attendance_status_id) THEN
        RETURN lkp.fn_fail('status_invalid', 'Invalid attendance status.');
    END IF;

    INSERT INTO prg.attendance (session_id, enrollment_id, round_id, attendance_status_id, notes, created_by_id)
    VALUES (p_session_id, p_enrollment_id, v_round, p_attendance_status_id, nullif(btrim(p_notes), ''), p_by)
    ON CONFLICT (session_id, enrollment_id) DO UPDATE
       SET attendance_status_id = excluded.attendance_status_id,
           notes                = excluded.notes,
           modified_by_id       = p_by;
    RETURN lkp.fn_ok('Attendance saved.');
END $$;

-- =====================================================================================================
-- 4. ATTACHMENTS. The file itself is uploaded to Supabase Storage by the website; here we keep its path.
--    Access follows the record's area.
-- =====================================================================================================
CREATE OR REPLACE FUNCTION prg.add_attachment(
    p_entity_type        text,          -- Person | Enrollment | Round | LedgerEntry | CounsellingSession
    p_entity_id          integer,
    p_attachment_type_id integer,
    p_file_name          text,
    p_storage_path       text,
    p_description        text    DEFAULT NULL,
    p_by                 integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_need text; v_id integer;
BEGIN
    IF p_entity_type NOT IN ('Person', 'Enrollment', 'Round', 'LedgerEntry', 'CounsellingSession') THEN
        RETURN lkp.fn_fail('entity_unknown', 'Unknown entity type.');
    END IF;
    v_need := CASE p_entity_type
                  WHEN 'Enrollment'         THEN 'Service'
                  WHEN 'Round'              THEN 'Service'
                  WHEN 'CounsellingSession' THEN 'Counselling'
                  WHEN 'LedgerEntry'        THEN CASE (SELECT department_id FROM fin.ledger_entries WHERE id = p_entity_id)
                                                     WHEN 1 THEN 'Service' WHEN 2 THEN 'Counselling' ELSE 'Manager' END
                  ELSE 'Any' END;
    IF NOT sst.fn_has_access(p_by, v_need) THEN RETURN lkp.fn_fail('not_allowed', 'You are not allowed to attach files to this record.'); END IF;
    IF nullif(btrim(p_storage_path), '') IS NULL OR nullif(btrim(p_file_name), '') IS NULL THEN
        RETURN lkp.fn_fail('file_required', 'File name and file are required.');
    END IF;
    IF NOT EXISTS (SELECT 1 FROM lkp.attachment_types WHERE id = p_attachment_type_id) THEN
        RETURN lkp.fn_fail('type_invalid', 'Invalid attachment type.');
    END IF;

    INSERT INTO prg.attachments (attachment_type_id, file_name, storage_path, description,
                                 person_id, enrollment_id, round_id, ledger_entry_id, counselling_booking_id, created_by_id)
    VALUES (p_attachment_type_id, btrim(p_file_name), btrim(p_storage_path), nullif(btrim(p_description), ''),
            CASE WHEN p_entity_type = 'Person'             THEN p_entity_id END,
            CASE WHEN p_entity_type = 'Enrollment'         THEN p_entity_id END,
            CASE WHEN p_entity_type = 'Round'              THEN p_entity_id END,
            CASE WHEN p_entity_type = 'LedgerEntry'        THEN p_entity_id END,
            CASE WHEN p_entity_type = 'CounsellingSession' THEN p_entity_id END,
            p_by)
    RETURNING id INTO v_id;
    RETURN lkp.fn_ok('Attachment linked.', jsonb_build_object('attachment_id', v_id));
EXCEPTION WHEN foreign_key_violation THEN
    RETURN lkp.fn_fail('record_not_found', 'The record you are attaching to does not exist.');
END $$;
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261226000900_merge_18_form_history_logs.sql
-- =====================================================================================
begin;
-- =====================================================================================================
-- SUPPORT SERVICE + COUNSELLING  |  migration 7: PUBLIC REQUEST FORM + CHANGE HISTORY + ACTIVITY LOG
--
-- THE PUBLIC REQUEST FORM (replaces Microsoft Forms + Power Automate)
--   Client opens the shared link -> fills the page -> presses Send
--   -> the website's server part (Edge Function) checks the Cloudflare Turnstile "not a robot" token
--   -> calls stg.receive_form_submission (only the server may call it; the public cannot read anything)
--   -> the answer is SAVED FIRST, then: find / create the person -> enrollment "Applied".
--   If processing fails, the row stays 'Failed' with the reason; staff fix and retry it, or dismiss spam.
-- =====================================================================================================

INSERT INTO lkp.app_settings (setting_key, setting_value, description) VALUES
    ('FormMaxPerMobilePerHour', '3',   'Public request form: most requests one mobile number may send in one hour'),
    ('FormMaxPerHour',          '300', 'Public request form: most requests the whole form accepts in one hour (protection against floods)')
ON CONFLICT (setting_key) DO NOTHING;

-- Staff can mark junk requests as Dismissed (kept, never deleted)
ALTER TABLE stg.form_submissions DROP CONSTRAINT form_submissions_processing_status_check;
ALTER TABLE stg.form_submissions ADD CONSTRAINT ck_form_submissions_status
    CHECK (processing_status IN ('Pending', 'Processed', 'Failed', 'Dismissed'));
ALTER TABLE stg.form_submissions ADD COLUMN handled_by_id integer REFERENCES sst.support_team(id);
ALTER TABLE stg.form_submissions ADD COLUMN handled_note  text;

-- =====================================================================================================
-- 1. WHAT THE PUBLIC PAGE MAY SHOW: the open rounds (nothing else)
--    A round is listed when it is active, Planned / Open / Running, has a form text, and is not full.
-- =====================================================================================================
CREATE OR REPLACE FUNCTION stg.fn_open_choices()
RETURNS TABLE (round_id integer, choice_label text, content_name text, content_type text, start_date date, price numeric)
LANGUAGE sql STABLE SET search_path = '' AS $$
    SELECT s.round_id, s.form_choice_label, s.content_name, s.content_type, s.start_date, s.price
    FROM prg.vw_round_summary s
    WHERE s.is_active AND s.content_is_active AND s.round_status_id IN (1, 2, 3)
      AND s.form_choice_label IS NOT NULL
      AND (s.seats_left IS NULL OR s.seats_left > 0)
    ORDER BY s.start_date NULLS LAST, s.form_choice_label
$$;

-- =====================================================================================================
-- 2. PROCESSING ONE SAVED ANSWER (all or nothing; on failure the row is marked Failed with the reason)
-- =====================================================================================================
CREATE OR REPLACE FUNCTION stg.process_form_submission(p_submission_id integer) RETURNS jsonb
LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE
    f record; v_sys integer := (SELECT id FROM sst.support_team WHERE user_code = 'SYSTEM');
    v_round integer; v_applicant integer; v_participant integer; r jsonb; v_enr integer; v_msg text; v_already boolean := false;
BEGIN
    SELECT * INTO f FROM stg.form_submissions WHERE id = p_submission_id FOR UPDATE;
    IF f.id IS NULL THEN RETURN lkp.fn_fail('submission_not_found', 'Submission not found.'); END IF;
    IF f.processing_status = 'Processed' THEN
        RETURN lkp.fn_ok('Already processed.', jsonb_build_object('enrollment_id', f.enrollment_id));
    END IF;
    IF f.processing_status = 'Dismissed' THEN RETURN lkp.fn_fail('dismissed', 'This request was dismissed by staff.'); END IF;

    BEGIN
        v_round := f.round_id;
        IF v_round IS NULL THEN
            SELECT id INTO v_round FROM prg.rounds
            WHERE form_choice_label = btrim(f.service_choice) AND is_active AND round_status_id IN (1, 2, 3);
        END IF;
        IF v_round IS NULL OR NOT EXISTS (SELECT 1 FROM prg.rounds WHERE id = v_round AND is_active AND round_status_id IN (1, 2, 3)) THEN
            RAISE EXCEPTION USING ERRCODE = 'P0001',
                  MESSAGE = 'The chosen round "' || coalesce(f.service_choice, '(empty)') || '" is not open any more. Choose the right round, then retry.';
        END IF;
        IF EXISTS (SELECT 1 FROM prg.vw_round_summary WHERE round_id = v_round AND seats_left IS NOT NULL AND seats_left <= 0) THEN
            RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = 'The round is full. Call the client, then choose another round or dismiss.';
        END IF;

        -- 1) the person who filled the form (adult, found by mobile)
        r := prg.create_person(f.applicant_name, f.applicant_mobile, false, NULL, f.applicant_email, NULL,
                               f.applicant_birth_date, f.applicant_gender, f.applicant_address, v_sys);
        IF NOT (r ->> 'ok')::boolean THEN RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = r ->> 'msg'; END IF;
        v_applicant := (r ->> 'person_id')::integer;
        v_participant := v_applicant;

        -- 2) the participant, when it is a child / baby
        IF f.participant_is_dependent THEN
            r := prg.create_person(f.participant_name, NULL, true, v_applicant, NULL, NULL, f.participant_birth_date, f.participant_gender, NULL, v_sys);
            IF NOT (r ->> 'ok')::boolean THEN RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = r ->> 'msg'; END IF;
            v_participant := (r ->> 'person_id')::integer;
        END IF;

        -- 3) the enrollment (Applied). "Already enrolled" is not an error: the existing enrollment is linked.
        r := prg.create_enrollment(v_participant, v_round, coalesce(f.submitted_at, f.received_at), 'Online request form', v_sys);
        IF NOT (r ->> 'ok')::boolean THEN
            IF r ->> 'code' = 'already_enrolled' THEN v_already := true;
            ELSE RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = r ->> 'msg'; END IF;
        END IF;
        v_enr := (r ->> 'enrollment_id')::integer;

        UPDATE stg.form_submissions
           SET round_id = v_round, applicant_person_id = v_applicant, participant_person_id = v_participant, enrollment_id = v_enr,
               processing_status = 'Processed', processed_at = lkp.fn_now(), error_message = NULL, attempt_count = attempt_count + 1
         WHERE id = p_submission_id;
    EXCEPTION WHEN OTHERS THEN
        v_msg := left(SQLERRM, 500);
        UPDATE stg.form_submissions SET processing_status = 'Failed', error_message = v_msg, attempt_count = attempt_count + 1
         WHERE id = p_submission_id;
        RETURN lkp.fn_fail('processing_failed', v_msg);
    END;

    RETURN lkp.fn_ok(CASE WHEN v_already THEN 'Already enrolled - the existing enrollment was linked.' ELSE 'Application recorded.' END,
                     jsonb_build_object('enrollment_id', v_enr));
END $$;

-- =====================================================================================================
-- 3. RECEIVING AN ANSWER from the public page (called ONLY by the server part, after the robot check)
--    Safe to call twice for the same answer (double click / bad network): same p_response_id = same row.
--    The reply never shows anyone's data - only "received" or what the client must correct.
-- =====================================================================================================
CREATE OR REPLACE FUNCTION stg.receive_form_submission(
    p_response_id              text,               -- a unique id made by the page for this answer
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
    p_is_member                boolean DEFAULT NULL,
    p_form_id                  text    DEFAULT 'web')
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_id integer; v_mob text; v_label text; v_status text;
BEGIN
    p_response_id    := nullif(btrim(p_response_id), '');
    p_applicant_name := nullif(btrim(p_applicant_name), '');
    p_participant_is_dependent := coalesce(p_participant_is_dependent, false);
    IF p_response_id IS NULL OR length(p_response_id) > 100 THEN RETURN lkp.fn_fail('response_id_required', 'Please reload the page and try again.'); END IF;

    -- the same answer sent twice: give the same reply
    SELECT id, processing_status INTO v_id, v_status FROM stg.form_submissions WHERE form_id = p_form_id AND response_id = p_response_id;
    IF v_id IS NOT NULL THEN RETURN lkp.fn_ok('Thank you, we received your request.', jsonb_build_object('submission_id', v_id)); END IF;

    -- what the client can correct
    IF p_applicant_name IS NULL OR length(p_applicant_name) > 150 THEN RETURN lkp.fn_fail('name_required', 'Please write your full name.'); END IF;
    v_mob := prg.fn_normalize_mobile(p_applicant_mobile);
    IF v_mob IS NULL THEN RETURN lkp.fn_fail('mobile_invalid', 'Please write a correct mobile number.'); END IF;
    IF p_applicant_email IS NOT NULL AND btrim(p_applicant_email) <> '' AND btrim(p_applicant_email) !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN
        RETURN lkp.fn_fail('email_invalid', 'The e-mail address is not valid.');
    END IF;
    IF p_participant_is_dependent AND (nullif(btrim(p_participant_name), '') IS NULL OR p_participant_birth_date IS NULL) THEN
        RETURN lkp.fn_fail('child_details_required', 'Please write the child''s name and birth date.');
    END IF;
    IF p_participant_birth_date > lkp.fn_today() OR p_applicant_birth_date > lkp.fn_today() THEN
        RETURN lkp.fn_fail('birth_date_invalid', 'The birth date cannot be in the future.');
    END IF;
    IF length(coalesce(p_applicant_address, '')) > 300 OR length(coalesce(p_participant_name, '')) > 150 OR length(coalesce(p_applicant_email, '')) > 150 THEN
        RETURN lkp.fn_fail('too_long', 'Some answers are too long.');
    END IF;
    SELECT choice_label INTO v_label FROM stg.fn_open_choices() WHERE round_id = p_round_id;
    IF v_label IS NULL THEN RETURN lkp.fn_fail('round_closed', 'This course is not open for requests any more. Please choose another one.'); END IF;

    -- flood protection
    IF (SELECT count(*) FROM stg.form_submissions WHERE received_at > lkp.fn_now() - interval '1 hour')
       >= lkp.fn_setting_int('FormMaxPerHour', 300) THEN
        RETURN lkp.fn_fail('busy', 'We receive many requests right now. Please try again later.');
    END IF;
    IF (SELECT count(*) FROM stg.form_submissions
        WHERE received_at > lkp.fn_now() - interval '1 hour' AND prg.fn_normalize_mobile(applicant_mobile) = v_mob)
       >= lkp.fn_setting_int('FormMaxPerMobilePerHour', 3) THEN
        RETURN lkp.fn_fail('too_many', 'You already sent several requests. We will contact you soon.');
    END IF;

    -- save FIRST, then process (a processing failure never loses the answer)
    INSERT INTO stg.form_submissions (form_id, response_id, service_choice, round_id, submitted_at, is_member,
                                      applicant_name, applicant_mobile, applicant_email, applicant_birth_date, applicant_gender, applicant_address,
                                      participant_is_dependent, participant_name, participant_birth_date, participant_gender)
    VALUES (p_form_id, p_response_id, v_label, p_round_id, lkp.fn_now(), p_is_member,
            p_applicant_name, btrim(p_applicant_mobile), nullif(btrim(p_applicant_email), ''), p_applicant_birth_date,
            nullif(btrim(p_applicant_gender), ''), nullif(btrim(p_applicant_address), ''),
            p_participant_is_dependent, CASE WHEN p_participant_is_dependent THEN btrim(p_participant_name) END,
            CASE WHEN p_participant_is_dependent THEN p_participant_birth_date END,
            CASE WHEN p_participant_is_dependent THEN nullif(btrim(p_participant_gender), '') END)
    ON CONFLICT (form_id, response_id) DO NOTHING
    RETURNING id INTO v_id;
    IF v_id IS NULL THEN       -- sent twice at the same moment
        SELECT id INTO v_id FROM stg.form_submissions WHERE form_id = p_form_id AND response_id = p_response_id;
        RETURN lkp.fn_ok('Thank you, we received your request.', jsonb_build_object('submission_id', v_id));
    END IF;

    PERFORM stg.process_form_submission(v_id);
    RETURN lkp.fn_ok('Thank you, we received your request.', jsonb_build_object('submission_id', v_id));
END $$;

-- =====================================================================================================
-- 4. STAFF: fix and retry a failed request, or dismiss junk (Service part)
-- =====================================================================================================
CREATE OR REPLACE FUNCTION stg.retry_submission(p_submission_id integer, p_round_id integer DEFAULT NULL, p_by integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_status text; r jsonb;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Service') THEN RETURN lkp.fn_fail('no_service_access', 'You do not have access to the Support Service part.'); END IF;
    SELECT processing_status INTO v_status FROM stg.form_submissions WHERE id = p_submission_id FOR UPDATE;
    IF v_status IS NULL THEN RETURN lkp.fn_fail('submission_not_found', 'Submission not found.'); END IF;
    IF v_status = 'Processed' THEN RETURN lkp.fn_fail('already_processed', 'This request is already processed.'); END IF;
    IF p_round_id IS NOT NULL THEN
        IF NOT EXISTS (SELECT 1 FROM prg.rounds WHERE id = p_round_id AND is_active AND round_status_id IN (1, 2, 3)) THEN
            RETURN lkp.fn_fail('round_closed', 'The chosen round is not open.');
        END IF;
        UPDATE stg.form_submissions
           SET round_id = p_round_id, service_choice = coalesce((SELECT form_choice_label FROM prg.rounds WHERE id = p_round_id), service_choice)
         WHERE id = p_submission_id;
    END IF;
    UPDATE stg.form_submissions SET processing_status = 'Pending', handled_by_id = p_by WHERE id = p_submission_id;
    r := stg.process_form_submission(p_submission_id);
    RETURN r;
END $$;

CREATE OR REPLACE FUNCTION stg.dismiss_submission(p_submission_id integer, p_note text, p_by integer) RETURNS jsonb
LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_status text;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Service') THEN RETURN lkp.fn_fail('no_service_access', 'You do not have access to the Support Service part.'); END IF;
    p_note := nullif(btrim(p_note), '');
    IF p_note IS NULL THEN RETURN lkp.fn_fail('reason_required', 'Please write why the request is dismissed.'); END IF;
    SELECT processing_status INTO v_status FROM stg.form_submissions WHERE id = p_submission_id FOR UPDATE;
    IF v_status IS NULL THEN RETURN lkp.fn_fail('submission_not_found', 'Submission not found.'); END IF;
    IF v_status = 'Processed' THEN RETURN lkp.fn_fail('already_processed', 'A processed request cannot be dismissed. Cancel the enrollment instead.'); END IF;
    UPDATE stg.form_submissions SET processing_status = 'Dismissed', handled_by_id = p_by, handled_note = p_note WHERE id = p_submission_id;
    RETURN lkp.fn_ok('Request dismissed.');
END $$;

-- Retry everything Pending / Failed (a manager button, or a scheduled job)
CREATE OR REPLACE FUNCTION stg.process_pending_submissions(p_max_attempts integer DEFAULT 5, p_by integer DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_id integer; r jsonb; v_ok integer := 0; v_fail integer := 0;
BEGIN
    IF p_by IS NOT NULL AND NOT sst.fn_has_access(p_by, 'Manager') THEN RETURN lkp.fn_fail('manager_only', 'Only a manager can run this.'); END IF;
    FOR v_id IN SELECT id FROM stg.form_submissions
                WHERE processing_status IN ('Pending', 'Failed') AND attempt_count < coalesce(p_max_attempts, 5) ORDER BY id LOOP
        r := stg.process_form_submission(v_id);
        IF (r ->> 'ok')::boolean THEN v_ok := v_ok + 1; ELSE v_fail := v_fail + 1; END IF;
    END LOOP;
    RETURN lkp.fn_ok(v_ok || ' processed, ' || v_fail || ' still failing.', jsonb_build_object('processed', v_ok, 'failed', v_fail));
END $$;

-- The form monitor view gets the new columns
CREATE OR REPLACE VIEW stg.vw_form_submission_monitor AS
SELECT  f.id AS submission_id, f.form_id, f.response_id, f.service_choice, f.received_at, f.processing_status, f.attempt_count, f.error_message,
        f.applicant_name, f.participant_name, f.participant_is_dependent, f.is_member,
        f.round_id, c.content_name, r.round_number, f.enrollment_id,
        f.applicant_mobile, f.handled_note, h.full_name AS handled_by
FROM stg.form_submissions f
LEFT JOIN prg.rounds  r ON r.id = f.round_id
LEFT JOIN prg.content c ON c.id = r.content_id
LEFT JOIN sst.support_team h ON h.id = f.handled_by_id;

-- =====================================================================================================
-- 5. AUTOMATIC CHANGE HISTORY
--    Every insert / update / delete on the key tables copies the old and new row (as JSON) into logs.change_history.
--    Never copied: the counselling common_details text, last_login_at.
--    Updates that change nothing else (only modified_at, or a sign-in) are not logged.
-- =====================================================================================================

-- The record key is "id" (fin.opening_balances has none: there it is payment_method_id)
CREATE OR REPLACE FUNCTION logs.trg_change_history() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
    v_skip text[] := ARRAY['common_details', 'last_login_at'];
    v_old jsonb; v_new jsonb; v_by integer; v_key integer;
BEGIN
    IF TG_OP <> 'INSERT' THEN v_old := to_jsonb(OLD) - v_skip; END IF;
    IF TG_OP <> 'DELETE' THEN v_new := to_jsonb(NEW) - v_skip; END IF;
    IF TG_OP = 'UPDATE' AND (v_old - ARRAY['modified_at', 'modified_by_id']) = (v_new - ARRAY['modified_at', 'modified_by_id']) THEN RETURN NULL; END IF;

    v_by := CASE TG_OP WHEN 'INSERT' THEN (v_new ->> 'created_by_id')::integer
                       WHEN 'UPDATE' THEN (v_new ->> 'modified_by_id')::integer END;
    v_by := coalesce(v_by, sst.fn_current_staff_id());
    v_key := coalesce((v_new ->> 'id')::integer, (v_old ->> 'id')::integer,
                      (v_new ->> 'payment_method_id')::integer, (v_old ->> 'payment_method_id')::integer);

    INSERT INTO logs.change_history (table_name, record_id, operation, changed_by_id, old_values, new_values)
    VALUES (TG_TABLE_SCHEMA || '.' || TG_TABLE_NAME, v_key, left(TG_OP, 1), v_by, v_old, v_new);
    RETURN NULL;
END $$;

DO $$
DECLARE t text;
BEGIN
    FOREACH t IN ARRAY ARRAY['prg.persons', 'prg.content', 'prg.rounds', 'prg.enrollments',
                             'fin.categories', 'fin.ledger_entries', 'fin.discount_requests', 'fin.opening_balances', 'sst.support_team']
    -- the counselling tables are not listed here: they are views on the centre's tables, and the centre
    -- already keeps its own append-only audit.log for every change to them.
    LOOP
        EXECUTE format('CREATE TRIGGER trg_90_history AFTER INSERT OR UPDATE OR DELETE ON %s FOR EACH ROW EXECUTE FUNCTION logs.trg_change_history()', t);
    END LOOP;
END $$;

-- The history itself can never be changed or deleted
CREATE OR REPLACE FUNCTION logs.trg_read_only() RETURNS trigger
LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
    RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'The change history cannot be changed or deleted.';
END $$;
CREATE TRIGGER trg_10_read_only BEFORE UPDATE OR DELETE ON logs.change_history FOR EACH ROW EXECUTE FUNCTION logs.trg_read_only();

-- =====================================================================================================
-- 6. ACTIVITY LOG (the website writes what users do: screens opened, buttons, errors)
-- =====================================================================================================
CREATE OR REPLACE FUNCTION logs.log_activity(
    p_action_name  text,
    p_app_name     text    DEFAULT NULL,
    p_screen_name  text    DEFAULT NULL,
    p_control_name text    DEFAULT NULL,
    p_entity_name  text    DEFAULT NULL,
    p_entity_id    bigint  DEFAULT NULL,
    p_details      text    DEFAULT NULL,
    p_is_success   boolean DEFAULT true,
    p_error        text    DEFAULT NULL,
    p_by           integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
BEGIN
    IF nullif(btrim(p_action_name), '') IS NULL THEN RETURN lkp.fn_fail('action_required', 'Action name is required.'); END IF;
    INSERT INTO logs.activity_log (staff_id, app_name, screen_name, control_name, action_name, entity_name, entity_id, details, is_success, error_message)
    VALUES ((SELECT id FROM sst.support_team WHERE id = p_by), left(p_app_name, 50), left(p_screen_name, 100), left(p_control_name, 100),
            left(p_action_name, 100), left(p_entity_name, 100), p_entity_id, left(p_details, 4000), coalesce(p_is_success, true), left(p_error, 1000));
    RETURN lkp.fn_ok('Logged.');
END $$;

-- Housekeeping: remove old activity rows (the change history is never purged)
CREATE OR REPLACE FUNCTION logs.purge_activity_log(p_keep_days integer DEFAULT 365, p_by integer DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_n integer;
BEGIN
    IF p_by IS NOT NULL AND NOT sst.fn_has_access(p_by, 'Manager') THEN RETURN lkp.fn_fail('manager_only', 'Only a manager can do this.'); END IF;
    IF coalesce(p_keep_days, 0) < 30 THEN RETURN lkp.fn_fail('keep_days_invalid', 'Keep at least 30 days.'); END IF;
    DELETE FROM logs.activity_log WHERE logged_at < lkp.fn_now() - make_interval(days => p_keep_days);
    GET DIAGNOSTICS v_n = ROW_COUNT;
    RETURN lkp.fn_ok(v_n || ' old activity rows removed.', jsonb_build_object('removed', v_n));
END $$;

-- A readable history view for managers
CREATE OR REPLACE VIEW logs.vw_change_history AS
SELECT h.id, h.changed_at, h.table_name, h.record_id,
       CASE h.operation WHEN 'I' THEN 'Added' WHEN 'U' THEN 'Changed' ELSE 'Deleted' END AS action,
       s.full_name AS changed_by,
       (SELECT jsonb_object_agg(k, jsonb_build_object('from', h.old_values -> k, 'to', h.new_values -> k))
        FROM jsonb_object_keys(coalesce(h.new_values, h.old_values)) AS k
        WHERE h.operation = 'U' AND k NOT IN ('modified_at', 'modified_by_id')
          AND (h.old_values -> k) IS DISTINCT FROM (h.new_values -> k)) AS changed_fields,
       h.old_values, h.new_values
FROM logs.change_history h
LEFT JOIN sst.support_team s ON s.id = h.changed_by_id;
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261226001000_merge_23_rules_finance.sql
-- =====================================================================================
begin;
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
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261226001100_merge_24_api_gate.sql
-- =====================================================================================
begin;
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
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261226001200_merge_25_arabic_names.sql
-- =====================================================================================
begin;
-- =====================================================================================================
-- SUPPORT SERVICE + COUNSELLING  |  migration 9: ARABIC NAMES of all dropdown lists
-- The Arabic text is written as U&'\XXXX' codes so the file stays plain ASCII (safe on every computer).
-- To read or change a name, use the website (Managers part) or: SELECT list_name, name, name_ar FROM api.lookups;
-- =====================================================================================================

UPDATE lkp.content_types SET name_ar = x.ar FROM (VALUES (1, U&'\062F\0648\0631\0629'), (2, U&'\0646\062F\0648\0629'), (3, U&'\0645\0624\062A\0645\0631'), (4, U&'\062C\0644\0633\0629')) x(id, ar) WHERE content_types.id = x.id;
UPDATE lkp.segment_types SET name_ar = x.ar FROM (VALUES (1, U&'\0627\0644\0623\0633\0631\0629'), (2, U&'\0627\0644\0628\0627\0644\063A\0648\0646'), (3, U&'\0627\0644\0645\0631\0627\0647\0642\0648\0646'), (4, U&'\0627\0644\0623\0637\0641\0627\0644'), (5, U&'\0627\0644\0631\0636\0651\0639')) x(id, ar) WHERE segment_types.id = x.id;
UPDATE lkp.enrollment_statuses SET name_ar = x.ar FROM (VALUES (1, U&'\062A\0645 \0627\0644\062A\0642\062F\064A\0645'), (2, U&'\0645\0624\0643\064E\0651\062F'), (3, U&'\064A\062D\0636\0631'), (4, U&'\062A\062E\0631\0651\062C'), (5, U&'\0645\0644\063A\0649')) x(id, ar) WHERE enrollment_statuses.id = x.id;
UPDATE lkp.round_statuses SET name_ar = x.ar FROM (VALUES (1, U&'\0645\062E\0637\0637'), (2, U&'\0627\0644\062A\0633\062C\064A\0644 \0645\0641\062A\0648\062D'), (3, U&'\062C\0627\0631\064A\0629'), (4, U&'\0645\0643\062A\0645\0644\0629'), (5, U&'\0645\0644\063A\0627\0629')) x(id, ar) WHERE round_statuses.id = x.id;
UPDATE lkp.cash_flow_types SET name_ar = x.ar FROM (VALUES (1, U&'\0648\0627\0631\062F'), (2, U&'\0635\0627\062F\0631')) x(id, ar) WHERE cash_flow_types.id = x.id;
UPDATE lkp.payment_methods SET name_ar = x.ar FROM (VALUES (1, U&'\0646\0642\062F\064A'), (2, U&'\062A\062D\0648\064A\0644 \0628\0646\0643\064A'), (3, U&'\0645\062D\0641\0638\0629 \0625\0644\0643\062A\0631\0648\0646\064A\0629')) x(id, ar) WHERE payment_methods.id = x.id;
UPDATE lkp.person_roles SET name_ar = x.ar FROM (VALUES (1, U&'\0639\0636\0648'), (2, U&'\0645\062F\0631\0628'), (3, U&'\0645\0633\062A\0634\0627\0631')) x(id, ar) WHERE person_roles.id = x.id;
UPDATE lkp.user_levels SET name_ar = x.ar FROM (VALUES (1, U&'\0645\062F\064A\0631'), (2, U&'\0645\0648\0638\0641 \0627\0633\062A\0642\0628\0627\0644')) x(id, ar) WHERE user_levels.id = x.id;
UPDATE lkp.attendance_statuses SET name_ar = x.ar FROM (VALUES (1, U&'\062D\0627\0636\0631'), (2, U&'\063A\0627\0626\0628'), (3, U&'\063A\064A\0627\0628 \0628\0639\0630\0631'), (4, U&'\0645\062A\0623\062E\0631')) x(id, ar) WHERE attendance_statuses.id = x.id;
UPDATE lkp.attachment_types SET name_ar = x.ar FROM (VALUES (1, U&'\0635\0648\0631\0629 \0627\0644\0628\0637\0627\0642\0629'), (2, U&'\0625\064A\0635\0627\0644 \062F\0641\0639'), (3, U&'\0635\0648\0631\0629 \0634\062E\0635\064A\0629'), (4, U&'\0639\0642\062F / \0627\0633\062A\0645\0627\0631\0629'), (5, U&'\0623\062E\0631\0649')) x(id, ar) WHERE attachment_types.id = x.id;
UPDATE lkp.departments SET name_ar = x.ar FROM (VALUES (1, U&'\0627\0644\062E\062F\0645\0629'), (2, U&'\0627\0644\0627\0633\062A\0634\0627\0631\0627\062A'), (3, U&'\0645\0634\062A\0631\0643')) x(id, ar) WHERE departments.id = x.id;
UPDATE lkp.session_statuses SET name_ar = x.ar FROM (VALUES (1, U&'\0645\062D\062C\0648\0632\0629'), (2, U&'\062D\0636\0631'), (3, U&'\0623\0644\063A\0627\0647\0627 \0627\0644\0639\0645\064A\0644'), (4, U&'\0623\0644\063A\0627\0647\0627 \0627\0644\0645\0633\062A\0634\0627\0631'), (5, U&'\0644\0645 \064A\062D\0636\0631'), (6, U&'\062A\0645 \062A\063A\064A\064A\0631 \0627\0644\0645\0648\0639\062F')) x(id, ar) WHERE session_statuses.id = x.id;
UPDATE lkp.emergency_flags SET name_ar = x.ar FROM (VALUES (1, U&'\063A\064A\0631 \0639\0627\062C\0644'), (2, U&'\0639\0627\062C\0644')) x(id, ar) WHERE emergency_flags.id = x.id;
UPDATE lkp.counselling_formats SET name_ar = x.ar FROM (VALUES (1, U&'\0641\0631\062F\064A'), (2, U&'\0632\0648\062C\064A')) x(id, ar) WHERE counselling_formats.id = x.id;
UPDATE lkp.age_groups SET name_ar = x.ar FROM (VALUES (1, U&'\0623\0637\0641\0627\0644'), (2, U&'\0645\0631\0627\0647\0642'), (3, U&'\0628\0627\0644\063A'), (4, U&'\0623\0633\0631\0629')) x(id, ar) WHERE age_groups.id = x.id;
UPDATE lkp.delivery_modes SET name_ar = x.ar FROM (VALUES (1, U&'\0623\0648\0646\0644\0627\064A\0646'), (2, U&'\062D\0636\0648\0631\064A')) x(id, ar) WHERE delivery_modes.id = x.id;
UPDATE lkp.referral_sources SET name_ar = x.ar FROM (VALUES (1, U&'\0635\062F\064A\0642 / \0639\0627\0626\0644\0629'), (2, U&'\0648\0633\0627\0626\0644 \0627\0644\062A\0648\0627\0635\0644 \0627\0644\0627\062C\062A\0645\0627\0639\064A'), (3, U&'\0645\0634\0627\0631\0643 \0641\064A \062F\0648\0631\0629'), (4, U&'\0623\062E\0631\0649')) x(id, ar) WHERE referral_sources.id = x.id;

-- Every seeded list item must now have its Arabic name
DO $$
DECLARE r record; n integer;
BEGIN
    FOR r IN SELECT table_name FROM information_schema.columns WHERE table_schema = 'lkp' AND column_name = 'name_ar' LOOP
        EXECUTE format('SELECT count(*) FROM lkp.%I WHERE name_ar IS NULL', r.table_name) INTO n;
        IF n > 0 THEN RAISE EXCEPTION 'lkp.%: % items have no Arabic name', r.table_name, n; END IF;
    END LOOP;
END $$;
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261226001300_merge_26_stricter_rules.sql
-- =====================================================================================
begin;
-- =====================================================================================================
-- SUPPORT SERVICE + COUNSELLING  |  migration 10: STRICTER RULES (owner review, 10 Dec 2026)
--   1. A new person needs: full name of at least 3 names, birth date, gender (and a mobile for adults).
--      Same for children, counsellors and the public request form. Old records are completed at their next edit.
--   2. Enrollment status: "Attending" only from the round's start date, "Graduated" only from its end date.
--   3. Every money entry (payment, refund, session payment, payout) needs its date.
--   4. The total paid can never go above the price (no exception, also for managers).
--   5. A full round accepts no new enrollments.
-- (Generated from the earlier function texts with checked replacements; ASCII only.)
-- =====================================================================================================

-- A full name has at least 3 parts (first, father, grandfather)
CREATE OR REPLACE FUNCTION prg.fn_name_ok(p_name text) RETURNS boolean
LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
    SELECT coalesce(btrim(p_name), '') <> '' AND array_length(regexp_split_to_array(btrim(p_name), '\s+'), 1) >= 3
$$;

-- Makes (or remakes) the api wrapper of a rule listed in lkp.api_map (same as migration 8).
CREATE OR REPLACE FUNCTION lkp.make_api_wrapper(p_api_name text) RETURNS void
LANGUAGE plpgsql SET search_path = '' AS $gen$
DECLARE m record; v_oid oid; v_args text; v_call text := ''; v_names text[]; i integer;
BEGIN
    SELECT * INTO m FROM lkp.api_map WHERE api_name = p_api_name;
    IF m.api_name IS NULL THEN RAISE EXCEPTION 'api_map: % not listed', p_api_name; END IF;
    v_oid := to_regproc(m.rule_name)::oid;
    IF v_oid IS NULL THEN RAISE EXCEPTION 'api_map: rule % not found', m.rule_name; END IF;
    SELECT proargnames INTO v_names FROM pg_catalog.pg_proc WHERE oid = v_oid;
    IF v_names[array_upper(v_names, 1)] <> 'p_by' THEN RAISE EXCEPTION 'api_map: % must end with p_by', m.rule_name; END IF;
    v_args := regexp_replace(pg_catalog.pg_get_function_arguments(v_oid), ',?\s*p_by integer( DEFAULT [^,]+)?$', '');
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
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC', to_regproc('api.' || m.api_name)::oid::regprocedure);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', to_regproc('api.' || m.api_name)::oid::regprocedure);
END $gen$;
REVOKE ALL ON FUNCTION lkp.make_api_wrapper(text) FROM PUBLIC;

-- ---------- 1. people ----------
CREATE OR REPLACE FUNCTION prg.create_person(
    p_full_name          text,
    p_mobile             text    DEFAULT NULL,     -- raw, any format (adults)
    p_is_dependent       boolean DEFAULT false,
    p_guardian_person_id integer DEFAULT NULL,     -- children only
    p_email              text    DEFAULT NULL,
    p_national_id        text    DEFAULT NULL,
    p_birth_date         date    DEFAULT NULL,
    p_gender             text    DEFAULT NULL,
    p_address            text    DEFAULT NULL,
    p_by                 integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_mob text; v_id integer; v_code text;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Any') THEN RETURN lkp.fn_fail('sign_in_again', 'Please sign in again (unknown or disabled user).'); END IF;
    p_full_name    := regexp_replace(btrim(coalesce(p_full_name, '')), '\s+', ' ', 'g');
    p_is_dependent := coalesce(p_is_dependent, false);
    p_national_id  := nullif(btrim(p_national_id), '');
    IF p_full_name = '' THEN RETURN lkp.fn_fail('name_required', 'Full name is required.'); END IF;
    IF NOT prg.fn_name_ok(p_full_name) THEN
        RETURN lkp.fn_fail('name_three_parts', 'Please write the full name: at least 3 names (first, father, grandfather).');
    END IF;
    IF p_birth_date IS NULL THEN RETURN lkp.fn_fail('birth_date_required', 'Birth date is required.'); END IF;
    IF p_birth_date > lkp.fn_today() THEN RETURN lkp.fn_fail('birth_date_invalid', 'The birth date cannot be in the future.'); END IF;
    IF prg.fn_gender(p_gender) IS NULL THEN RETURN lkp.fn_fail('gender_required', 'Please choose the gender.'); END IF;

    IF NOT p_is_dependent THEN
        v_mob := prg.fn_normalize_mobile(p_mobile);
        IF v_mob IS NULL THEN RETURN lkp.fn_fail('mobile_required', 'A valid mobile number is required for an adult.'); END IF;
        SELECT id, person_code INTO v_id, v_code FROM prg.persons WHERE mobile_e164 = v_mob AND NOT is_dependent;
        IF v_id IS NOT NULL THEN
            RETURN lkp.fn_ok('Person already exists (matched by mobile number).',
                             jsonb_build_object('person_id', v_id, 'person_code', v_code, 'is_new', false));
        END IF;
    ELSE
        IF p_guardian_person_id IS NULL OR NOT EXISTS (SELECT 1 FROM prg.persons WHERE id = p_guardian_person_id AND NOT is_dependent AND is_active) THEN
            RETURN lkp.fn_fail('guardian_required', 'A child / baby needs an active adult guardian.');
        END IF;
        IF p_birth_date IS NULL THEN RETURN lkp.fn_fail('birth_date_required', 'Birth date is required for a child / baby.'); END IF;
        SELECT id, person_code INTO v_id, v_code FROM prg.persons
        WHERE is_dependent AND guardian_person_id = p_guardian_person_id AND full_name = p_full_name AND birth_date = p_birth_date;
        IF v_id IS NOT NULL THEN
            RETURN lkp.fn_ok('Child already exists under this guardian.',
                             jsonb_build_object('person_id', v_id, 'person_code', v_code, 'is_new', false));
        END IF;
    END IF;

    IF p_national_id IS NOT NULL AND EXISTS (SELECT 1 FROM prg.persons WHERE national_id = p_national_id) THEN
        RETURN lkp.fn_fail('national_id_taken', 'Another person already has this national ID.');
    END IF;

    BEGIN
        v_code := 'P-' || lpad(lkp.fn_next_number('PERSON')::text, 6, '0');
        INSERT INTO prg.persons (person_code, full_name, is_dependent, guardian_person_id, mobile_e164, email, national_id,
                                 birth_date, gender, address, created_by_id)
        VALUES (v_code, p_full_name, p_is_dependent, CASE WHEN p_is_dependent THEN p_guardian_person_id END,
                CASE WHEN NOT p_is_dependent THEN v_mob END, nullif(btrim(p_email), ''), p_national_id,
                p_birth_date, prg.fn_gender(p_gender), nullif(btrim(p_address), ''), p_by)
        RETURNING id INTO v_id;
        INSERT INTO prg.person_roles (person_id, role_id, created_by_id)
        SELECT v_id, id, p_by FROM lkp.person_roles WHERE role_name = 'Member';
    EXCEPTION WHEN unique_violation THEN
        -- two people saved the same mobile at the same moment: return the first one
        SELECT id, person_code INTO v_id, v_code FROM prg.persons WHERE mobile_e164 = v_mob AND NOT is_dependent;
        IF v_id IS NOT NULL THEN
            RETURN lkp.fn_ok('Person already exists (matched by mobile number).',
                             jsonb_build_object('person_id', v_id, 'person_code', v_code, 'is_new', false));
        END IF;
        RETURN lkp.fn_fail_from_error(SQLSTATE, SQLERRM);
    END;

    RETURN lkp.fn_ok('Person created. Code: ' || v_code, jsonb_build_object('person_id', v_id, 'person_code', v_code, 'is_new', true));
END $$;

CREATE OR REPLACE FUNCTION prg.update_person(
    p_person_id   integer,
    p_full_name   text    DEFAULT NULL,
    p_mobile      text    DEFAULT NULL,
    p_email       text    DEFAULT NULL,
    p_national_id text    DEFAULT NULL,
    p_birth_date  date    DEFAULT NULL,
    p_gender      text    DEFAULT NULL,
    p_address     text    DEFAULT NULL,
    p_notes       text    DEFAULT NULL,
    p_is_active   boolean DEFAULT NULL,
    p_by          integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_dep boolean; v_mob text; v_old record;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Any') THEN RETURN lkp.fn_fail('sign_in_again', 'Please sign in again (unknown or disabled user).'); END IF;
    SELECT is_dependent INTO v_dep FROM prg.persons WHERE id = p_person_id;
    IF v_dep IS NULL THEN RETURN lkp.fn_fail('person_not_found', 'Person not found.'); END IF;
    p_full_name   := nullif(regexp_replace(btrim(p_full_name), '\s+', ' ', 'g'), '');
    IF p_full_name IS NOT NULL AND NOT prg.fn_name_ok(p_full_name) THEN
        RETURN lkp.fn_fail('name_three_parts', 'Please write the full name: at least 3 names (first, father, grandfather).');
    END IF;
    IF p_birth_date > lkp.fn_today() THEN RETURN lkp.fn_fail('birth_date_invalid', 'The birth date cannot be in the future.'); END IF;
    -- when the personal details are edited, the record must end up complete (old records are completed at their next edit)
    IF coalesce(p_full_name, p_mobile, p_email, p_national_id, p_gender, p_address) IS NOT NULL OR p_birth_date IS NOT NULL THEN
        SELECT full_name, birth_date, gender INTO v_old FROM prg.persons WHERE id = p_person_id;
        IF p_full_name IS NULL AND NOT prg.fn_name_ok(v_old.full_name) THEN
            RETURN lkp.fn_fail('name_three_parts', 'Please write the full name: at least 3 names (first, father, grandfather).');
        END IF;
        IF coalesce(p_birth_date, v_old.birth_date) IS NULL THEN RETURN lkp.fn_fail('birth_date_required', 'Birth date is required.'); END IF;
        IF coalesce(prg.fn_gender(p_gender), v_old.gender) IS NULL THEN RETURN lkp.fn_fail('gender_required', 'Please choose the gender.'); END IF;
    END IF;
    p_national_id := nullif(btrim(p_national_id), '');
    IF nullif(btrim(p_mobile), '') IS NOT NULL THEN
        IF v_dep THEN RETURN lkp.fn_fail('child_no_mobile', 'A child / baby has no own mobile number (the guardian''s is used).'); END IF;
        v_mob := prg.fn_normalize_mobile(p_mobile);
        IF v_mob IS NULL THEN RETURN lkp.fn_fail('mobile_invalid', 'The mobile number is not valid.'); END IF;
        IF EXISTS (SELECT 1 FROM prg.persons WHERE mobile_e164 = v_mob AND id <> p_person_id) THEN
            RETURN lkp.fn_fail('mobile_taken', 'Another person already has this mobile number.');
        END IF;
    END IF;
    IF p_national_id IS NOT NULL AND EXISTS (SELECT 1 FROM prg.persons WHERE national_id = p_national_id AND id <> p_person_id) THEN
        RETURN lkp.fn_fail('national_id_taken', 'Another person already has this national ID.');
    END IF;

    UPDATE prg.persons
       SET full_name      = coalesce(p_full_name, full_name),
           mobile_e164    = coalesce(v_mob, mobile_e164),
           email          = coalesce(nullif(btrim(p_email), ''), email),
           national_id    = coalesce(p_national_id, national_id),
           birth_date     = coalesce(p_birth_date, birth_date),
           gender         = coalesce(prg.fn_gender(p_gender), gender),
           address        = coalesce(p_address, address),
           notes          = coalesce(p_notes, notes),
           is_active      = coalesce(p_is_active, is_active),
           modified_by_id = p_by
     WHERE id = p_person_id;
    RETURN lkp.fn_ok('Person updated.');
EXCEPTION WHEN unique_violation OR check_violation THEN
    RETURN lkp.fn_fail_from_error(SQLSTATE, SQLERRM);
END $$;

-- ---------- 2 + 5. enrollments ----------
CREATE OR REPLACE FUNCTION prg.create_enrollment(
    p_person_id  integer,
    p_round_id   integer,
    p_applied_at timestamp DEFAULT NULL,      -- NULL = now (pass the form submission time)
    p_notes      text      DEFAULT NULL,
    p_by         integer   DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_price numeric; v_status integer; v_id integer; v_cap integer; v_taken integer;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Service') THEN RETURN lkp.fn_fail('no_service_access', 'You do not have access to the Support Service part.'); END IF;
    IF NOT EXISTS (SELECT 1 FROM prg.persons WHERE id = p_person_id AND is_active) THEN
        RETURN lkp.fn_fail('person_not_found', 'Person not found or inactive.');
    END IF;
    -- the round row is locked: two people cannot take the last seat at the same moment
    SELECT price, round_status_id, max_capacity INTO v_price, v_status, v_cap FROM prg.rounds WHERE id = p_round_id AND is_active FOR UPDATE;
    IF v_price IS NULL THEN RETURN lkp.fn_fail('round_not_found', 'Round not found or inactive.'); END IF;
    IF v_status IN (4, 5) THEN RETURN lkp.fn_fail('round_closed', 'This round is completed or cancelled.'); END IF;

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

CREATE OR REPLACE FUNCTION prg.change_enrollment_status(
    p_enrollment_id integer,
    p_new_status_id integer,
    p_reason        text    DEFAULT NULL,      -- required when cancelling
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
           modified_by_id      = p_by
     WHERE id = p_enrollment_id;
    INSERT INTO prg.enrollment_status_history (enrollment_id, from_status_id, to_status_id, changed_by_id, reason)
    VALUES (p_enrollment_id, v_old, p_new_status_id, p_by, p_reason);

    -- a cancelled enrollment cannot keep a pending discount request
    IF p_new_status_id = 5 THEN
        UPDATE fin.discount_requests
           SET status = 'Rejected', decided_at = v_now, decided_by_email = '(system)', decided_by_staff_id = p_by,
               decision_note = 'Enrollment cancelled', modified_by_id = p_by
         WHERE enrollment_id = p_enrollment_id AND status = 'Pending';
    END IF;
    RETURN lkp.fn_ok('Status changed.');
END $$;

-- ---------- 3 + 4. money ----------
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
    IF p_entry_date IS NULL THEN RETURN lkp.fn_fail('date_required', 'The date is required.'); END IF;
    p_responsible_staff_id := coalesce(p_responsible_staff_id, p_by);
    p_allow_overpayment    := false;   -- never: the total paid can never go above the price (kept only for old callers)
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

    -- counselling session payment / refund
    IF p_counselling_booking_id IS NOT NULL THEN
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

-- ---------- 1. the public request form ----------
CREATE OR REPLACE FUNCTION stg.receive_form_submission(
    p_response_id              text,               -- a unique id made by the page for this answer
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
    p_is_member                boolean DEFAULT NULL,
    p_form_id                  text    DEFAULT 'web')
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_id integer; v_mob text; v_label text; v_status text;
BEGIN
    p_response_id    := nullif(btrim(p_response_id), '');
    p_applicant_name := nullif(regexp_replace(btrim(p_applicant_name), '\s+', ' ', 'g'), '');
    p_participant_is_dependent := coalesce(p_participant_is_dependent, false);
    IF p_response_id IS NULL OR length(p_response_id) > 100 THEN RETURN lkp.fn_fail('response_id_required', 'Please reload the page and try again.'); END IF;

    -- the same answer sent twice: give the same reply
    SELECT id, processing_status INTO v_id, v_status FROM stg.form_submissions WHERE form_id = p_form_id AND response_id = p_response_id;
    IF v_id IS NOT NULL THEN RETURN lkp.fn_ok('Thank you, we received your request.', jsonb_build_object('submission_id', v_id)); END IF;

    -- what the client can correct
    IF p_applicant_name IS NULL OR length(p_applicant_name) > 150 THEN RETURN lkp.fn_fail('name_required', 'Please write your full name.'); END IF;
    IF NOT prg.fn_name_ok(p_applicant_name) THEN RETURN lkp.fn_fail('name_three_parts', 'Please write your full name: at least 3 names.'); END IF;
    IF p_applicant_birth_date IS NULL THEN RETURN lkp.fn_fail('birth_date_required', 'Please write your birth date.'); END IF;
    IF prg.fn_gender(p_applicant_gender) IS NULL THEN RETURN lkp.fn_fail('gender_required', 'Please choose your gender.'); END IF;
    v_mob := prg.fn_normalize_mobile(p_applicant_mobile);
    IF v_mob IS NULL THEN RETURN lkp.fn_fail('mobile_invalid', 'Please write a correct mobile number.'); END IF;
    IF p_applicant_email IS NOT NULL AND btrim(p_applicant_email) <> '' AND btrim(p_applicant_email) !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN
        RETURN lkp.fn_fail('email_invalid', 'The e-mail address is not valid.');
    END IF;
    IF p_participant_is_dependent AND (nullif(btrim(p_participant_name), '') IS NULL OR p_participant_birth_date IS NULL) THEN
        RETURN lkp.fn_fail('child_details_required', 'Please write the child''s name and birth date.');
    END IF;
    IF p_participant_is_dependent AND (NOT prg.fn_name_ok(p_participant_name) OR prg.fn_gender(p_participant_gender) IS NULL) THEN
        RETURN lkp.fn_fail('child_details_required', 'Please write the child''s full name (3 names), birth date and gender.');
    END IF;
    IF p_participant_birth_date > lkp.fn_today() OR p_applicant_birth_date > lkp.fn_today() THEN
        RETURN lkp.fn_fail('birth_date_invalid', 'The birth date cannot be in the future.');
    END IF;
    IF length(coalesce(p_applicant_address, '')) > 300 OR length(coalesce(p_participant_name, '')) > 150 OR length(coalesce(p_applicant_email, '')) > 150 THEN
        RETURN lkp.fn_fail('too_long', 'Some answers are too long.');
    END IF;
    SELECT choice_label INTO v_label FROM stg.fn_open_choices() WHERE round_id = p_round_id;
    IF v_label IS NULL THEN RETURN lkp.fn_fail('round_closed', 'This course is not open for requests any more. Please choose another one.'); END IF;

    -- flood protection
    IF (SELECT count(*) FROM stg.form_submissions WHERE received_at > lkp.fn_now() - interval '1 hour')
       >= lkp.fn_setting_int('FormMaxPerHour', 300) THEN
        RETURN lkp.fn_fail('busy', 'We receive many requests right now. Please try again later.');
    END IF;
    IF (SELECT count(*) FROM stg.form_submissions
        WHERE received_at > lkp.fn_now() - interval '1 hour' AND prg.fn_normalize_mobile(applicant_mobile) = v_mob)
       >= lkp.fn_setting_int('FormMaxPerMobilePerHour', 3) THEN
        RETURN lkp.fn_fail('too_many', 'You already sent several requests. We will contact you soon.');
    END IF;

    -- save FIRST, then process (a processing failure never loses the answer)
    INSERT INTO stg.form_submissions (form_id, response_id, service_choice, round_id, submitted_at, is_member,
                                      applicant_name, applicant_mobile, applicant_email, applicant_birth_date, applicant_gender, applicant_address,
                                      participant_is_dependent, participant_name, participant_birth_date, participant_gender)
    VALUES (p_form_id, p_response_id, v_label, p_round_id, lkp.fn_now(), p_is_member,
            p_applicant_name, btrim(p_applicant_mobile), nullif(btrim(p_applicant_email), ''), p_applicant_birth_date,
            nullif(btrim(p_applicant_gender), ''), nullif(btrim(p_applicant_address), ''),
            p_participant_is_dependent, CASE WHEN p_participant_is_dependent THEN btrim(p_participant_name) END,
            CASE WHEN p_participant_is_dependent THEN p_participant_birth_date END,
            CASE WHEN p_participant_is_dependent THEN nullif(btrim(p_participant_gender), '') END)
    ON CONFLICT (form_id, response_id) DO NOTHING
    RETURNING id INTO v_id;
    IF v_id IS NULL THEN       -- sent twice at the same moment
        SELECT id INTO v_id FROM stg.form_submissions WHERE form_id = p_form_id AND response_id = p_response_id;
        RETURN lkp.fn_ok('Thank you, we received your request.', jsonb_build_object('submission_id', v_id));
    END IF;

    PERFORM stg.process_form_submission(v_id);
    RETURN lkp.fn_ok('Thank you, we received your request.', jsonb_build_object('submission_id', v_id));
END $$;

-- ---------- 1. counsellors: not redefined here ----------
-- The courses module used to create its own counsellor rows (cns.create_counsellor). In the merged system a
-- counsellor is a core.therapists row with a person_id, created and edited in the counselling module, so this
-- section is not ported. The centre's own rules for therapists (prices, availability, share) stay in force.
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261226001400_merge_27_manager_lists.sql
-- =====================================================================================
begin;
-- =====================================================================================================
-- SUPPORT SERVICE + COUNSELLING  |  migration 11: lists for the Managers "Courses and rounds" screens
--   * api.content_list : every course / seminar, also one that has no round yet (content_summary needs a round)
--   * api.instructors  : the people with the Instructor role = who can lead a round
-- Creating and changing courses and rounds stays MANAGER ONLY (the rules check it, migration 3 and 4).
-- =====================================================================================================

CREATE OR REPLACE VIEW api.content_list AS
SELECT c.id AS content_id, c.content_code, c.content_name,
       c.content_type_id, ct.type_name AS content_type,
       c.segment_id, sg.segment_name,
       c.description, c.is_active, c.created_at,
       count(r.id) FILTER (WHERE r.is_active)                                 AS rounds_count,
       count(r.id) FILTER (WHERE r.is_active AND r.round_status_id IN (1, 2, 3)) AS current_rounds,
       coalesce(max(r.round_number), 0)                                       AS last_round_number,
       max(r.start_date) FILTER (WHERE r.is_active)                           AS last_start_date
FROM prg.content c
JOIN lkp.content_types ct ON ct.id = c.content_type_id
JOIN lkp.segment_types sg ON sg.id = c.segment_id
LEFT JOIN prg.rounds r    ON r.content_id = c.id
WHERE (SELECT sst.fn_i_can_any(ARRAY['Service', 'Manager']))
GROUP BY c.id, ct.type_name, sg.segment_name;

CREATE OR REPLACE VIEW api.instructors AS
SELECT p.id AS person_id, p.person_code, p.full_name, p.is_active
FROM prg.persons p
JOIN prg.person_roles pr ON pr.person_id = p.id
JOIN lkp.person_roles lr ON lr.id = pr.role_id AND lr.role_name = 'Instructor'
WHERE (SELECT sst.fn_i_can_any(ARRAY['Service', 'Manager']));

REVOKE ALL ON api.content_list, api.instructors FROM PUBLIC, anon;
GRANT SELECT ON api.content_list, api.instructors TO authenticated;
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261226001500_merge_28_round_open_rules.sql
-- =====================================================================================
begin;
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
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261226001600_merge_29_receipt_edits.sql
-- =====================================================================================
begin;
-- =====================================================================================================
-- SUPPORT SERVICE + COUNSELLING  |  migration 13: MANAGERS can edit a receipt; every edit is logged
--   * fin.update_ledger_entry (managers only): amount, date, payment method, receipt number, received from / paid to,
--     notes. A reason is required. The same money checks as a new entry apply (never above the price, a refund never
--     above what was paid, a counsellor already paid keeps his share).
--   * What a receipt belongs to (department, direction, category, round, enrollment, session) is never edited:
--     for that, void it and enter it again.
--   * fin.ledger_edits keeps every edit: who, when, why, and each field old -> new. Never deleted.
--   * The safety net on the cash book still refuses any other change.
-- =====================================================================================================

CREATE TABLE fin.ledger_edits
(
    id              integer GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    ledger_entry_id integer NOT NULL REFERENCES fin.ledger_entries(id),
    edited_at       timestamp(3) NOT NULL DEFAULT lkp.fn_now(),
    edited_by_id    integer REFERENCES sst.support_team(id),
    reason          text    NOT NULL CHECK (btrim(reason) <> ''),
    changes         jsonb   NOT NULL                    -- [{"field": "amount", "old": "500.00", "new": "450.00"}, ...]
);
CREATE INDEX ix_ledger_edits_entry ON fin.ledger_edits (ledger_entry_id);
ALTER TABLE fin.ledger_edits ENABLE ROW LEVEL SECURITY;
CREATE TRIGGER trg_20_no_delete BEFORE DELETE ON fin.ledger_edits FOR EACH ROW EXECUTE FUNCTION lkp.trg_no_delete();

-- ---------- the safety net: an edit is allowed only from the edit rule, and only on the editable fields ----------
CREATE OR REPLACE FUNCTION fin.trg_ledger_validate() RETURNS trigger
LANGUAGE plpgsql SET search_path = '' AS $$
DECLARE c record; cp record; s record; v_edit boolean := coalesce(current_setting('fin.allow_edit', true), '') = 'on';
BEGIN
    IF TG_OP = 'UPDATE' THEN
        IF OLD.is_voided AND NOT NEW.is_voided THEN
            RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'A voided entry cannot be restored. Enter it again instead.';
        END IF;
        -- what the entry belongs to never changes
        IF (NEW.department_id, NEW.cash_flow_type_id, NEW.category_id, NEW.responsible_staff_id, NEW.round_id, NEW.enrollment_id, NEW.counselling_booking_id)
           IS DISTINCT FROM
           (OLD.department_id, OLD.cash_flow_type_id, OLD.category_id, OLD.responsible_staff_id, OLD.round_id, OLD.enrollment_id, OLD.counselling_booking_id) THEN
            RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'A saved entry cannot be moved to another category, round or session. Void it and enter it again.';
        END IF;
        -- amount / date / method / receipt number: only through the managers' edit rule (which logs the edit)
        IF NOT v_edit AND (NEW.entry_date, NEW.amount, NEW.payment_method_id, NEW.receipt_number)
                          IS DISTINCT FROM (OLD.entry_date, OLD.amount, OLD.payment_method_id, OLD.receipt_number) THEN
            RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'A saved entry cannot be changed. Void it and enter it again.';
        END IF;
        IF v_edit AND OLD.is_voided THEN
            RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'A voided entry cannot be edited.';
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

-- ---------- the edit rule ----------
CREATE OR REPLACE FUNCTION fin.update_ledger_entry(
    p_ledger_entry_id   integer,
    p_reason            text,
    p_amount            numeric DEFAULT NULL,
    p_entry_date        date    DEFAULT NULL,
    p_payment_method_id integer DEFAULT NULL,
    p_receipt_number    text    DEFAULT NULL,
    p_counterparty_name text    DEFAULT NULL,
    p_notes             text    DEFAULT NULL,
    p_by                integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE
    l record; n record; v_changes jsonb := '[]'::jsonb; v_net numeric; v_paid numeric; v_refunded numeric; b record;
    v_fail jsonb;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Manager') THEN RETURN lkp.fn_fail('manager_only', 'Only a manager can edit a receipt.'); END IF;
    p_reason := nullif(btrim(p_reason), '');
    IF p_reason IS NULL THEN RETURN lkp.fn_fail('reason_required', 'Please write why the receipt is edited.'); END IF;

    SELECT * INTO l FROM fin.ledger_entries WHERE id = p_ledger_entry_id FOR UPDATE;
    IF l.id IS NULL THEN RETURN lkp.fn_fail('entry_not_found', 'Entry not found.'); END IF;
    IF l.is_voided THEN RETURN lkp.fn_fail('already_voided', 'This entry is voided and cannot be edited.'); END IF;
    IF EXISTS (SELECT 1 FROM cns.counsellor_payouts WHERE ledger_entry_id = p_ledger_entry_id) THEN
        RETURN lkp.fn_fail('is_payout', 'This entry is a counsellor payout - change it on the payout page.');
    END IF;

    -- the new values (empty = keep)
    SELECT coalesce(p_amount, l.amount) AS amount,
           coalesce(p_entry_date, l.entry_date) AS entry_date,
           coalesce(p_payment_method_id, l.payment_method_id) AS payment_method_id,
           coalesce(nullif(btrim(p_receipt_number), ''), l.receipt_number) AS receipt_number,
           CASE WHEN p_counterparty_name IS NULL THEN l.counterparty_name ELSE nullif(btrim(p_counterparty_name), '') END AS counterparty_name,
           CASE WHEN p_notes IS NULL THEN l.notes ELSE nullif(btrim(p_notes), '') END AS notes
    INTO n;

    IF n.amount <= 0 THEN RETURN lkp.fn_fail('amount_invalid', 'Amount must be greater than zero.'); END IF;
    IF NOT EXISTS (SELECT 1 FROM lkp.payment_methods WHERE id = n.payment_method_id AND is_active) THEN
        RETURN lkp.fn_fail('payment_method_invalid', 'Invalid payment method.');
    END IF;
    IF EXISTS (SELECT 1 FROM fin.ledger_entries WHERE cash_flow_type_id = l.cash_flow_type_id AND receipt_number = n.receipt_number
                                                   AND NOT is_voided AND id <> l.id) THEN
        RETURN lkp.fn_fail('receipt_taken', 'This receipt number is already used for this direction.');
    END IF;

    -- what changed (old -> new), for the log
    SELECT coalesce(jsonb_agg(jsonb_build_object('field', x.f, 'old', x.o, 'new', x.nw)), '[]'::jsonb) INTO v_changes
    FROM (VALUES ('amount',            l.amount::text,            n.amount::numeric(12,2)::text),
                 ('entry_date',        l.entry_date::text,        n.entry_date::text),
                 ('payment_method',    (SELECT method_name FROM lkp.payment_methods WHERE id = l.payment_method_id),
                                       (SELECT method_name FROM lkp.payment_methods WHERE id = n.payment_method_id)),
                 ('receipt_number',    l.receipt_number,          n.receipt_number),
                 ('counterparty_name', l.counterparty_name,       n.counterparty_name),
                 ('notes',             l.notes,                   n.notes)) AS x(f, o, nw)
    WHERE x.o IS DISTINCT FROM x.nw;
    IF jsonb_array_length(v_changes) = 0 THEN RETURN lkp.fn_fail('nothing_changed', 'Nothing was changed.'); END IF;

    BEGIN
        PERFORM set_config('fin.allow_edit', 'on', true);
        UPDATE fin.ledger_entries
           SET amount = n.amount, entry_date = n.entry_date, payment_method_id = n.payment_method_id, receipt_number = n.receipt_number,
               counterparty_name = n.counterparty_name, notes = n.notes, modified_at = lkp.fn_now(), modified_by_id = p_by
         WHERE id = l.id;
        PERFORM set_config('fin.allow_edit', 'off', true);

        -- the money checks, on the totals AFTER the edit (on failure the edit is undone)
        IF l.enrollment_id IS NOT NULL THEN
            SELECT net_price INTO v_net FROM prg.enrollments WHERE id = l.enrollment_id FOR UPDATE;
            SELECT coalesce(sum(amount) FILTER (WHERE cash_flow_type_id = 1), 0), coalesce(sum(amount) FILTER (WHERE cash_flow_type_id = 2), 0)
            INTO v_paid, v_refunded FROM fin.ledger_entries WHERE enrollment_id = l.enrollment_id AND NOT is_voided;
            IF v_paid - v_refunded > v_net THEN
                v_fail := lkp.fn_fail('exceeds_due', 'With this amount the total paid would be above the price (' || v_net || ').');
            ELSIF v_paid - v_refunded < 0 THEN
                v_fail := lkp.fn_fail('refund_too_high', 'With this amount the refunds would be more than what was paid.');
            END IF;
        END IF;
        IF l.counselling_booking_id IS NOT NULL THEN
            SELECT net_price INTO v_net FROM cns.sessions WHERE id = l.counselling_booking_id FOR UPDATE;
            SELECT coalesce(sum(amount) FILTER (WHERE cash_flow_type_id = 1), 0), coalesce(sum(amount) FILTER (WHERE cash_flow_type_id = 2), 0)
            INTO v_paid, v_refunded FROM fin.ledger_entries WHERE counselling_booking_id = l.counselling_booking_id AND NOT is_voided;
            SELECT net_paid, counsellor_pct, counsellor_share_paid INTO b FROM cns.vw_session_balances WHERE session_id = l.counselling_booking_id;
            IF v_paid - v_refunded > v_net THEN
                v_fail := lkp.fn_fail('exceeds_due', 'With this amount the total paid would be above the session price (' || v_net || ').');
            ELSIF v_paid - v_refunded < 0 THEN
                v_fail := lkp.fn_fail('refund_too_high', 'With this amount the refunds would be more than what was paid.');
            ELSIF b.counsellor_share_paid > round(b.net_paid * b.counsellor_pct / 100.0, 2) THEN
                v_fail := lkp.fn_fail('counsellor_paid', 'The counsellor was already paid from this money. Change the payout first.');
            END IF;
        END IF;
        IF v_fail IS NOT NULL THEN
            RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = 'edit_refused';
        END IF;
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM <> 'edit_refused' THEN RAISE; END IF;
        RETURN v_fail;                                   -- the UPDATE above is undone
    END;

    INSERT INTO fin.ledger_edits (ledger_entry_id, edited_by_id, reason, changes) VALUES (l.id, p_by, p_reason, v_changes);
    RETURN lkp.fn_ok('Receipt updated. The change is saved in its history.', jsonb_build_object('changes', v_changes));
EXCEPTION WHEN unique_violation THEN
    RETURN lkp.fn_fail('receipt_taken', 'This receipt number is already used for this direction.');
END $$;

INSERT INTO lkp.api_map (api_name, rule_name) VALUES ('ledger_update', 'fin.update_ledger_entry');
SELECT lkp.make_api_wrapper('ledger_update');
REVOKE ALL ON FUNCTION fin.update_ledger_entry(integer, text, numeric, date, integer, text, text, text, integer) FROM PUBLIC;

-- ---------- reading ----------
-- the edits of a receipt: managers see all; each part sees the edits of its own department
CREATE OR REPLACE VIEW api.ledger_edits AS
SELECT e.id AS edit_id, e.ledger_entry_id, e.edited_at, s.full_name AS edited_by, e.reason, e.changes
FROM fin.ledger_edits e
JOIN fin.ledger_entries l ON l.id = e.ledger_entry_id
LEFT JOIN sst.support_team s ON s.id = e.edited_by_id
WHERE (SELECT sst.fn_i_can('Manager'))
   OR (l.department_id = 1 AND (SELECT sst.fn_i_can('Service')))
   OR (l.department_id = 2 AND (SELECT sst.fn_i_can('Counselling')));

-- every receipt with its whole story, for the managers' Payments tab (voided ones included)
CREATE OR REPLACE VIEW api.receipts AS
SELECT v.*, l.voided_at, vb.full_name AS voided_by, l.modified_at,
       e.full_name AS person_name, e.person_code,
       coalesce(x.edits_count, 0) AS edits_count, x.last_edited_at
FROM fin.vw_ledger v
JOIN fin.ledger_entries l ON l.id = v.ledger_entry_id
LEFT JOIN sst.support_team vb ON vb.id = l.voided_by_id
LEFT JOIN prg.persons e ON e.id = v.counterparty_person_id
LEFT JOIN LATERAL (SELECT count(*) AS edits_count, max(edited_at) AS last_edited_at
                   FROM fin.ledger_edits g WHERE g.ledger_entry_id = v.ledger_entry_id) x ON true
WHERE (SELECT sst.fn_i_can('Manager'));

REVOKE ALL ON api.ledger_edits, api.receipts FROM PUBLIC, anon;
GRANT SELECT ON api.ledger_edits, api.receipts TO authenticated;
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261226001700_merge_30_price_changes.sql
-- =====================================================================================
begin;
-- =====================================================================================================
-- SUPPORT SERVICE + COUNSELLING  |  migration 14: MANAGERS change the price of people already enrolled
--   * prg.change_enrollment_price : one person's price, higher or lower.
--   * prg.change_round_price      : the round's price, and (if asked) every enrolled person's price too.
--   The "still to pay" follows by itself (it is price - discount - paid). The receptionist then takes the
--   difference with a normal payment + receipt (or a refund, if the new price is below what was paid ... see below).
-- Rules:
--   * managers only, reason required, every change logged in prg.enrollment_price_changes (never deleted)
--   * only Applied / Confirmed / Attending enrollments (Graduated and Cancelled never change)
--   * the new price can never be below what the person already paid (refund first)
--   * an approved discount stays (amount off); it can never be more than the new price
--   * not while a discount request is waiting (decide it first)
--   * a round: all or nothing - if one person would be below what he paid, nothing is changed and his name is given
-- =====================================================================================================

CREATE TABLE prg.enrollment_price_changes
(
    id              integer GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    enrollment_id   integer NOT NULL REFERENCES prg.enrollments(id),
    old_price       numeric(12,2) NOT NULL,      -- agreed price (before discount)
    new_price       numeric(12,2) NOT NULL,
    old_net_price   numeric(12,2) NOT NULL,      -- what the person had to pay
    new_net_price   numeric(12,2) NOT NULL,
    whole_round     boolean NOT NULL DEFAULT false,
    reason          text    NOT NULL CHECK (btrim(reason) <> ''),
    changed_at      timestamp(3) NOT NULL DEFAULT lkp.fn_now(),
    changed_by_id   integer REFERENCES sst.support_team(id)
);
CREATE INDEX ix_enrollment_price_changes ON prg.enrollment_price_changes (enrollment_id);
ALTER TABLE prg.enrollment_price_changes ENABLE ROW LEVEL SECURITY;
CREATE TRIGGER trg_20_no_delete BEFORE DELETE ON prg.enrollment_price_changes FOR EACH ROW EXECUTE FUNCTION lkp.trg_no_delete();

-- the work, without the manager check (used by both rules). Returns {ok...} and changes nothing on failure.
CREATE OR REPLACE FUNCTION prg.fn_set_enrollment_price(p_enrollment_id integer, p_new_price numeric, p_reason text, p_whole_round boolean, p_by integer)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE e record; v_paid numeric; v_disc numeric; v_name text;
BEGIN
    SELECT * INTO e FROM prg.enrollments WHERE id = p_enrollment_id AND is_active FOR UPDATE;
    IF e.id IS NULL THEN RETURN lkp.fn_fail('enrollment_not_found', 'Enrollment not found.'); END IF;
    SELECT full_name INTO v_name FROM prg.persons WHERE id = e.person_id;
    IF e.status_id NOT IN (1, 2, 3) THEN
        RETURN lkp.fn_fail('price_status_invalid', 'The price can be changed only for Applied, Confirmed or Attending enrollments.');
    END IF;
    IF EXISTS (SELECT 1 FROM fin.discount_requests WHERE enrollment_id = e.id AND status = 'Pending') THEN
        RETURN lkp.fn_fail('discount_pending', 'A discount request is waiting for ' || v_name || '. Decide it first.')
               || jsonb_build_object('person', v_name);
    END IF;
    IF e.agreed_price = p_new_price THEN RETURN lkp.fn_ok('Same price.', jsonb_build_object('changed', false)); END IF;

    v_disc := least(e.discount_amount, p_new_price);
    SELECT coalesce(sum(amount) FILTER (WHERE cash_flow_type_id = 1), 0) - coalesce(sum(amount) FILTER (WHERE cash_flow_type_id = 2), 0)
    INTO v_paid FROM fin.ledger_entries WHERE enrollment_id = e.id AND NOT is_voided;
    IF p_new_price - v_disc < v_paid THEN
        RETURN lkp.fn_fail('below_paid', v_name || ' already paid ' || v_paid || '. The new price cannot be lower (refund first).')
               || jsonb_build_object('person', v_name, 'paid', v_paid);
    END IF;

    UPDATE prg.enrollments SET agreed_price = p_new_price, discount_amount = v_disc, modified_by_id = p_by WHERE id = e.id;
    INSERT INTO prg.enrollment_price_changes (enrollment_id, old_price, new_price, old_net_price, new_net_price, whole_round, reason, changed_by_id)
    VALUES (e.id, e.agreed_price, p_new_price, e.net_price, p_new_price - v_disc, p_whole_round, p_reason, p_by);
    RETURN lkp.fn_ok('Price changed.', jsonb_build_object('changed', true, 'new_net_price', p_new_price - v_disc));
END $$;

-- ---------- one person ----------
CREATE OR REPLACE FUNCTION prg.change_enrollment_price(p_enrollment_id integer, p_new_price numeric, p_reason text, p_by integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE r jsonb;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Manager') THEN RETURN lkp.fn_fail('manager_only', 'Only a manager can change a price.'); END IF;
    p_reason := nullif(btrim(p_reason), '');
    IF p_reason IS NULL THEN RETURN lkp.fn_fail('reason_required', 'Please write why the price changes.'); END IF;
    IF p_new_price IS NULL OR p_new_price < 0 THEN RETURN lkp.fn_fail('new_price_invalid', 'The new price is required and cannot be negative.'); END IF;
    r := prg.fn_set_enrollment_price(p_enrollment_id, p_new_price, p_reason, false, p_by);
    IF (r ->> 'ok')::boolean AND NOT (r ->> 'changed')::boolean THEN
        RETURN lkp.fn_fail('nothing_changed', 'This is already the price.');
    END IF;
    RETURN r;
END $$;

-- ---------- the round (and, if asked, everybody in it) ----------
CREATE OR REPLACE FUNCTION prg.change_round_price(
    p_round_id          integer,
    p_new_price         numeric,
    p_apply_to_enrolled boolean,
    p_reason            text    DEFAULT NULL,
    p_by                integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_old numeric; x record; r jsonb; n integer := 0;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Manager') THEN RETURN lkp.fn_fail('manager_only', 'Only a manager can change a price.'); END IF;
    IF p_new_price IS NULL OR p_new_price < 0 THEN RETURN lkp.fn_fail('new_price_invalid', 'The new price is required and cannot be negative.'); END IF;
    p_reason := nullif(btrim(p_reason), '');
    IF coalesce(p_apply_to_enrolled, false) AND p_reason IS NULL THEN
        RETURN lkp.fn_fail('reason_required', 'Please write why the price changes for the people already enrolled.');
    END IF;
    SELECT price INTO v_old FROM prg.rounds WHERE id = p_round_id FOR UPDATE;
    IF v_old IS NULL THEN RETURN lkp.fn_fail('round_not_found', 'Round not found.'); END IF;

    BEGIN
        UPDATE prg.rounds SET price = p_new_price, modified_by_id = p_by WHERE id = p_round_id;
        IF coalesce(p_apply_to_enrolled, false) THEN
            FOR x IN SELECT id FROM prg.enrollments WHERE round_id = p_round_id AND is_active AND status_id IN (1, 2, 3) ORDER BY id LOOP
                r := prg.fn_set_enrollment_price(x.id, p_new_price, p_reason, true, p_by);
                IF NOT (r ->> 'ok')::boolean THEN
                    RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = 'price_refused';
                END IF;
                IF (r ->> 'changed')::boolean THEN n := n + 1; END IF;
            END LOOP;
        END IF;
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM <> 'price_refused' THEN RAISE; END IF;
        RETURN jsonb_set(r, '{msg}', to_jsonb('Nothing was changed: ' || (r ->> 'msg')));   -- the round price is undone too
    END;
    RETURN lkp.fn_ok('Round price changed.' || CASE WHEN p_apply_to_enrolled THEN ' ' || n || ' enrolled people now have the new price.' ELSE '' END,
                     jsonb_build_object('people_changed', n));
END $$;

INSERT INTO lkp.api_map (api_name, rule_name) VALUES
    ('enrollment_change_price', 'prg.change_enrollment_price'),
    ('round_change_price',      'prg.change_round_price');
SELECT lkp.make_api_wrapper('enrollment_change_price');
SELECT lkp.make_api_wrapper('round_change_price');
REVOKE ALL ON FUNCTION prg.fn_set_enrollment_price(integer, numeric, text, boolean, integer),
                       prg.change_enrollment_price(integer, numeric, text, integer),
                       prg.change_round_price(integer, numeric, boolean, text, integer) FROM PUBLIC;

-- the price history of an enrollment (Service + managers)
CREATE OR REPLACE VIEW api.enrollment_price_changes AS
SELECT c.id, c.enrollment_id, c.old_price, c.new_price, c.old_net_price, c.new_net_price, c.whole_round, c.reason, c.changed_at,
       s.full_name AS changed_by
FROM prg.enrollment_price_changes c
LEFT JOIN sst.support_team s ON s.id = c.changed_by_id
WHERE (SELECT sst.fn_i_can_any(ARRAY['Service', 'Manager']));
REVOKE ALL ON api.enrollment_price_changes FROM PUBLIC, anon;
GRANT SELECT ON api.enrollment_price_changes TO authenticated;
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261226001800_merge_31_course_stats.sql
-- =====================================================================================
begin;
-- =====================================================================================================
-- SUPPORT SERVICE + COUNSELLING  |  migration 15: little numbers on each course card (MANAGERS only)
--   people enrolled | graduated | money in (net, after refunds) | money still to collect | rounds
-- =====================================================================================================
CREATE OR REPLACE VIEW api.course_stats AS
SELECT c.id AS content_id,
       (SELECT count(*) FROM prg.rounds r WHERE r.content_id = c.id AND r.is_active)                              AS rounds_count,
       (SELECT count(*) FROM prg.rounds r WHERE r.content_id = c.id AND r.is_active AND r.round_status_id IN (2, 3)) AS open_rounds,
       count(b.enrollment_id) FILTER (WHERE b.status_id <> 5)                                AS enrolled_count,
       count(DISTINCT b.person_id) FILTER (WHERE b.status_id <> 5)                           AS people_count,
       count(b.enrollment_id) FILTER (WHERE b.status_id = 4)                                 AS graduated_count,
       count(b.enrollment_id) FILTER (WHERE b.status_id = 5)                                 AS cancelled_count,
       coalesce(sum(b.net_paid), 0)                                                          AS money_in,
       coalesce(sum(greatest(b.balance_due, 0)) FILTER (WHERE b.status_id <> 5), 0)          AS money_remaining
FROM prg.content c
LEFT JOIN prg.rounds r ON r.content_id = c.id AND r.is_active
LEFT JOIN fin.vw_enrollment_balances b ON b.round_id = r.id
WHERE (SELECT sst.fn_i_can('Manager'))
GROUP BY c.id;

REVOKE ALL ON api.course_stats FROM PUBLIC, anon;
GRANT SELECT ON api.course_stats TO authenticated;
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261226001900_merge_32_dashboard.sql
-- =====================================================================================
begin;
-- =====================================================================================================
-- SUPPORT SERVICE + COUNSELLING  |  migration 16: the Managers DASHBOARD (courses per year) - MANAGERS only
--   * api.dash_course_year : one row per (year, course). The year of a round = the year of its start date
--                            (or the year it was created, when it has no start date yet).
--   * api.dash_cash_month  : course money per month (by the receipt's date): cash in, refunds, net.
-- =====================================================================================================
CREATE OR REPLACE VIEW api.dash_course_year AS
SELECT extract(year FROM coalesce(r.start_date, r.created_at::date))::integer         AS year,
       c.id AS content_id, c.content_name, ct.type_name AS content_type, sg.segment_name,
       count(DISTINCT r.id)                                                            AS rounds_count,
       count(b.enrollment_id) FILTER (WHERE b.status_id <> 5)                          AS enrolled_count,
       count(b.enrollment_id) FILTER (WHERE b.status_id = 4)                           AS graduated_count,
       count(b.enrollment_id) FILTER (WHERE b.status_id = 5)                           AS cancelled_count,
       coalesce(sum(b.net_price) FILTER (WHERE b.status_id <> 5), 0)                   AS expected_money,
       coalesce(sum(b.net_paid), 0)                                                    AS money_in,
       coalesce(sum(greatest(b.balance_due, 0)) FILTER (WHERE b.status_id <> 5), 0)    AS money_remaining
FROM prg.rounds r
JOIN prg.content c          ON c.id = r.content_id
JOIN lkp.content_types ct   ON ct.id = c.content_type_id
JOIN lkp.segment_types sg   ON sg.id = c.segment_id
LEFT JOIN fin.vw_enrollment_balances b ON b.round_id = r.id
WHERE r.is_active AND (SELECT sst.fn_i_can('Manager'))
GROUP BY 1, c.id, ct.type_name, sg.segment_name;

CREATE OR REPLACE VIEW api.dash_cash_month AS
SELECT extract(year FROM l.entry_date)::integer  AS year,
       extract(month FROM l.entry_date)::integer AS month,
       coalesce(sum(l.amount) FILTER (WHERE l.cash_flow_type_id = 1), 0) AS cash_in,
       coalesce(sum(l.amount) FILTER (WHERE l.cash_flow_type_id = 2), 0) AS refunds,
       coalesce(sum(l.amount) FILTER (WHERE l.cash_flow_type_id = 1), 0)
     - coalesce(sum(l.amount) FILTER (WHERE l.cash_flow_type_id = 2), 0) AS net
FROM fin.ledger_entries l
WHERE NOT l.is_voided AND l.enrollment_id IS NOT NULL AND (SELECT sst.fn_i_can('Manager'))
GROUP BY 1, 2;

REVOKE ALL ON api.dash_course_year, api.dash_cash_month FROM PUBLIC, anon;
GRANT SELECT ON api.dash_course_year, api.dash_cash_month TO authenticated;
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261226002000_merge_33_targets.sql
-- =====================================================================================
begin;
-- =====================================================================================================
-- SUPPORT SERVICE + COUNSELLING  |  migration 17: TARGETS (yearly, per department, per segment) - MANAGERS only
--   Service measures: 1 courses (rounds that start) | 2 reach (applications) | 3 attending | 4 graduated.
--   The year is January - December. The website compares the targets with prg.vw_target_events (api.target_events).
--   Every change of a target is logged (who, when, old -> new, why). A year can be locked.
-- =====================================================================================================

CREATE TABLE lkp.target_measures
(
    id            integer PRIMARY KEY,
    code          text    NOT NULL UNIQUE,
    measure_name  text    NOT NULL,
    name_ar       text,
    department_id integer NOT NULL REFERENCES lkp.departments(id),
    sort_order    integer NOT NULL DEFAULT 0
);
INSERT INTO lkp.target_measures (id, code, measure_name, name_ar, department_id, sort_order) VALUES
    (1, 'rounds',    'Courses (rounds)', U&'\062F\0648\0631\0627\062A', 1, 1),
    (2, 'reach',     'Reach',            U&'\0627\0644\0648\0635\0648\0644', 1, 2),
    (3, 'attending', 'Attending',        U&'\0627\0644\062D\0636\0648\0631', 1, 3),
    (4, 'graduated', 'Graduated',        U&'\0627\0644\062E\0631\064A\062C\0648\0646', 1, 4);
ALTER TABLE lkp.target_measures ENABLE ROW LEVEL SECURITY;

CREATE TABLE prg.targets
(
    id             integer GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    target_year    integer NOT NULL CHECK (target_year BETWEEN 2000 AND 2100),
    department_id  integer NOT NULL REFERENCES lkp.departments(id),
    measure_id     integer NOT NULL REFERENCES lkp.target_measures(id),
    segment_id     integer REFERENCES lkp.segment_types(id),          -- NULL = the whole department
    target_value   integer NOT NULL CHECK (target_value >= 0),
    notes          text,
    created_at     timestamp(3) NOT NULL DEFAULT lkp.fn_now(),
    created_by_id  integer REFERENCES sst.support_team(id),
    modified_at    timestamp(3),
    modified_by_id integer REFERENCES sst.support_team(id)
);
CREATE UNIQUE INDEX uq_targets ON prg.targets (target_year, measure_id, coalesce(segment_id, 0));
ALTER TABLE prg.targets ENABLE ROW LEVEL SECURITY;
CREATE TRIGGER trg_20_no_delete BEFORE DELETE ON prg.targets FOR EACH ROW EXECUTE FUNCTION lkp.trg_no_delete();

CREATE TABLE prg.target_changes
(
    id            integer GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    target_id     integer NOT NULL REFERENCES prg.targets(id),
    old_value     integer,                                          -- NULL = the target was created
    new_value     integer NOT NULL,
    reason        text,
    changed_at    timestamp(3) NOT NULL DEFAULT lkp.fn_now(),
    changed_by_id integer REFERENCES sst.support_team(id)
);
CREATE INDEX ix_target_changes ON prg.target_changes (target_id);
ALTER TABLE prg.target_changes ENABLE ROW LEVEL SECURITY;
CREATE TRIGGER trg_20_no_delete BEFORE DELETE ON prg.target_changes FOR EACH ROW EXECUTE FUNCTION lkp.trg_no_delete();

CREATE TABLE prg.target_year_locks
(
    target_year   integer NOT NULL,
    department_id integer NOT NULL REFERENCES lkp.departments(id),
    locked_at     timestamp(3) NOT NULL DEFAULT lkp.fn_now(),
    locked_by_id  integer REFERENCES sst.support_team(id),
    PRIMARY KEY (target_year, department_id)
);
ALTER TABLE prg.target_year_locks ENABLE ROW LEVEL SECURITY;

-- ---------- set (create or change) one target ----------
CREATE OR REPLACE FUNCTION prg.set_target(
    p_year       integer,
    p_measure_id integer,
    p_segment_id integer DEFAULT NULL,
    p_value      integer DEFAULT NULL,
    p_reason     text    DEFAULT NULL,
    p_by         integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_dept integer; t record; v_id integer;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Manager') THEN RETURN lkp.fn_fail('manager_only', 'Only a manager can set targets.'); END IF;
    IF p_year IS NULL OR p_year NOT BETWEEN 2000 AND 2100 THEN RETURN lkp.fn_fail('year_invalid', 'The year is not valid.'); END IF;
    SELECT department_id INTO v_dept FROM lkp.target_measures WHERE id = p_measure_id;
    IF v_dept IS NULL THEN RETURN lkp.fn_fail('measure_invalid', 'Unknown target measure.'); END IF;
    IF p_segment_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM lkp.segment_types WHERE id = p_segment_id) THEN
        RETURN lkp.fn_fail('segment_invalid', 'Unknown segment.');
    END IF;
    IF p_value IS NULL OR p_value < 0 THEN RETURN lkp.fn_fail('target_invalid', 'The target must be 0 or more.'); END IF;
    IF EXISTS (SELECT 1 FROM prg.target_year_locks WHERE target_year = p_year AND department_id = v_dept) THEN
        RETURN lkp.fn_fail('target_locked', 'The targets of this year are locked.');
    END IF;
    p_reason := nullif(btrim(p_reason), '');

    SELECT * INTO t FROM prg.targets
    WHERE target_year = p_year AND measure_id = p_measure_id AND coalesce(segment_id, 0) = coalesce(p_segment_id, 0) FOR UPDATE;
    IF t.id IS NULL THEN
        INSERT INTO prg.targets (target_year, department_id, measure_id, segment_id, target_value, created_by_id)
        VALUES (p_year, v_dept, p_measure_id, p_segment_id, p_value, p_by) RETURNING id INTO v_id;
        INSERT INTO prg.target_changes (target_id, old_value, new_value, reason, changed_by_id) VALUES (v_id, NULL, p_value, p_reason, p_by);
        RETURN lkp.fn_ok('Target saved.', jsonb_build_object('target_id', v_id));
    END IF;
    IF t.target_value = p_value THEN RETURN lkp.fn_ok('Same target.', jsonb_build_object('target_id', t.id, 'changed', false)); END IF;
    IF p_reason IS NULL THEN RETURN lkp.fn_fail('reason_required', 'Please write why the target changes.'); END IF;
    UPDATE prg.targets SET target_value = p_value, modified_at = lkp.fn_now(), modified_by_id = p_by WHERE id = t.id;
    INSERT INTO prg.target_changes (target_id, old_value, new_value, reason, changed_by_id) VALUES (t.id, t.target_value, p_value, p_reason, p_by);
    RETURN lkp.fn_ok('Target changed.', jsonb_build_object('target_id', t.id, 'changed', true));
END $$;

-- ---------- lock / unlock a year ----------
CREATE OR REPLACE FUNCTION prg.lock_target_year(p_year integer, p_department_id integer, p_lock boolean DEFAULT true, p_by integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Manager') THEN RETURN lkp.fn_fail('manager_only', 'Only a manager can lock targets.'); END IF;
    IF NOT EXISTS (SELECT 1 FROM lkp.departments WHERE id = p_department_id) THEN RETURN lkp.fn_fail('department_required', 'Choose the department.'); END IF;
    IF coalesce(p_lock, true) THEN
        INSERT INTO prg.target_year_locks (target_year, department_id, locked_by_id) VALUES (p_year, p_department_id, p_by)
        ON CONFLICT DO NOTHING;
        RETURN lkp.fn_ok('Year locked.');
    END IF;
    DELETE FROM prg.target_year_locks WHERE target_year = p_year AND department_id = p_department_id;
    RETURN lkp.fn_ok('Year unlocked.');
END $$;

INSERT INTO lkp.api_map (api_name, rule_name) VALUES
    ('target_set',       'prg.set_target'),
    ('target_year_lock', 'prg.lock_target_year');
SELECT lkp.make_api_wrapper('target_set');
SELECT lkp.make_api_wrapper('target_year_lock');
REVOKE ALL ON FUNCTION prg.set_target(integer, integer, integer, integer, text, integer),
                       prg.lock_target_year(integer, integer, boolean, integer) FROM PUBLIC;

-- ---------- what really happened: one row per counted event ----------
CREATE OR REPLACE VIEW prg.vw_target_events AS
-- 1 courses: rounds that start (not cancelled)
SELECT 1 AS measure_id, 1 AS department_id, c.segment_id, r.start_date AS event_date, r.id AS round_id, NULL::integer AS enrollment_id
FROM prg.rounds r JOIN prg.content c ON c.id = r.content_id
WHERE r.is_active AND r.round_status_id <> 5 AND r.start_date IS NOT NULL
UNION ALL
-- 2 reach: every application (also cancelled later)
SELECT 2, 1, c.segment_id, e.applied_at::date, r.id, e.id
FROM prg.enrollments e JOIN prg.rounds r ON r.id = e.round_id JOIN prg.content c ON c.id = r.content_id
WHERE e.is_active
UNION ALL
-- 3 attending: reached Attending (or Graduated), dated by the first change to Attending
SELECT 3, 1, c.segment_id,
       coalesce((SELECT min(h.changed_at) FROM prg.enrollment_status_history h WHERE h.enrollment_id = e.id AND h.to_status_id = 3)::date,
                e.completed_at::date, e.confirmed_at::date, e.applied_at::date),
       r.id, e.id
FROM prg.enrollments e JOIN prg.rounds r ON r.id = e.round_id JOIN prg.content c ON c.id = r.content_id
WHERE e.is_active AND (e.status_id IN (3, 4)
      OR EXISTS (SELECT 1 FROM prg.enrollment_status_history h WHERE h.enrollment_id = e.id AND h.to_status_id = 3))
UNION ALL
-- 4 graduated
SELECT 4, 1, c.segment_id, coalesce(e.completed_at, e.applied_at)::date, r.id, e.id
FROM prg.enrollments e JOIN prg.rounds r ON r.id = e.round_id JOIN prg.content c ON c.id = r.content_id
WHERE e.is_active AND e.status_id = 4;

-- ---------- managers' views ----------
CREATE OR REPLACE VIEW api.target_events AS
SELECT measure_id, department_id, segment_id, event_date,
       extract(year FROM event_date)::integer AS event_year, round_id, enrollment_id
FROM prg.vw_target_events
WHERE (SELECT sst.fn_i_can('Manager'));

CREATE OR REPLACE VIEW api.targets AS
SELECT t.id AS target_id, t.target_year, t.department_id, t.measure_id, m.code AS measure_code, m.measure_name,
       t.segment_id, sg.segment_name, t.target_value, t.notes,
       t.created_at, cb.full_name AS created_by, t.modified_at, mb.full_name AS modified_by,
       (SELECT count(*) - 1 FROM prg.target_changes x WHERE x.target_id = t.id) AS changes_count,
       EXISTS (SELECT 1 FROM prg.target_year_locks k WHERE k.target_year = t.target_year AND k.department_id = t.department_id) AS is_locked
FROM prg.targets t
JOIN lkp.target_measures m ON m.id = t.measure_id
LEFT JOIN lkp.segment_types sg ON sg.id = t.segment_id
LEFT JOIN sst.support_team cb ON cb.id = t.created_by_id
LEFT JOIN sst.support_team mb ON mb.id = t.modified_by_id
WHERE (SELECT sst.fn_i_can('Manager'));

CREATE OR REPLACE VIEW api.target_changes AS
SELECT x.id, x.target_id, x.old_value, x.new_value, x.reason, x.changed_at, s.full_name AS changed_by
FROM prg.target_changes x
LEFT JOIN sst.support_team s ON s.id = x.changed_by_id
WHERE (SELECT sst.fn_i_can('Manager'));

CREATE OR REPLACE VIEW api.target_year_locks AS
SELECT k.target_year, k.department_id, k.locked_at, s.full_name AS locked_by
FROM prg.target_year_locks k
LEFT JOIN sst.support_team s ON s.id = k.locked_by_id
WHERE (SELECT sst.fn_i_can('Manager'));

REVOKE ALL ON api.target_events, api.targets, api.target_changes, api.target_year_locks FROM PUBLIC, anon;
GRANT SELECT ON api.target_events, api.targets, api.target_changes, api.target_year_locks TO authenticated;
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261226002100_merge_34_course_site.sql
-- =====================================================================================
begin;
-- =====================================================================================================
-- SUPPORT SERVICE + COUNSELLING  |  migration 18: the PUBLIC COURSE SITE
--   * every course gets a page (text + images) and ONE form (its questions), edited as a draft and then PUBLISHED
--   * who edits: managers, Service staff, and INSTRUCTORS (a staff login linked to an instructor person:
--     only the courses whose rounds they lead)
--   * the public site reads only api.public_courses (published pages + open rounds, nothing personal)
--   * applying: new client (their data -> a person is created, the Client ID is shown once) or returning client
--     (Client ID + mobile must match). The request lands in the round as "Applied"; Service staff confirm it.
--   * the answers of the course questions are kept with the enrollment (prg.enrollment_answers)
-- =====================================================================================================

-- ---------- 1. who may edit course pages ----------
CREATE OR REPLACE FUNCTION sst.fn_has_access(p_staff_id integer, p_app text) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
    SELECT coalesce((
        SELECT CASE p_app
                   WHEN 'Any'         THEN true
                   WHEN 'Service'     THEN s.can_use_service_app
                   WHEN 'Counselling' THEN s.can_use_counselling_app
                   WHEN 'Manager'     THEN s.user_level_id = 1 AND NOT s.is_system_account
                   WHEN 'Instructor'  THEN s.person_id IS NOT NULL AND EXISTS (
                                               SELECT 1 FROM prg.person_roles pr JOIN lkp.person_roles lr ON lr.id = pr.role_id
                                               WHERE pr.person_id = s.person_id AND lr.role_name = 'Instructor')
                   WHEN 'CourseSite'  THEN s.can_use_service_app OR (s.user_level_id = 1 AND NOT s.is_system_account)
                                           OR (s.person_id IS NOT NULL AND EXISTS (
                                               SELECT 1 FROM prg.person_roles pr JOIN lkp.person_roles lr ON lr.id = pr.role_id
                                               WHERE pr.person_id = s.person_id AND lr.role_name = 'Instructor'))
                   ELSE false END
        FROM sst.support_team s WHERE s.id = p_staff_id AND s.is_active), false)
$$;

-- managers and Service staff: every course; an instructor: the courses whose rounds he leads (or led)
CREATE OR REPLACE FUNCTION prg.fn_can_edit_course(p_by integer, p_content_id integer) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
    SELECT sst.fn_has_access(p_by, 'Manager') OR sst.fn_has_access(p_by, 'Service')
        OR (sst.fn_has_access(p_by, 'Instructor') AND EXISTS (
               SELECT 1 FROM prg.rounds r JOIN sst.support_team s ON s.id = p_by
               WHERE r.content_id = p_content_id AND r.leader_person_id = s.person_id))
$$;
GRANT EXECUTE ON FUNCTION prg.fn_can_edit_course(integer, integer) TO authenticated;

-- ---------- 2. tables ----------
CREATE TABLE prg.course_pages
(
    content_id      integer PRIMARY KEY REFERENCES prg.content(id),
    headline        text,                         -- a short catchy line under the course name
    summary         text,                         -- 1-2 lines for the card
    description     text,                         -- the full text (new lines kept)
    audience        text,                         -- who is it for
    cover_path      text,                         -- Storage path of the main image (bucket course-images)
    gallery         jsonb   NOT NULL DEFAULT '[]'::jsonb,   -- more image paths
    is_published    boolean NOT NULL DEFAULT false,
    published       jsonb,                        -- the snapshot the public sees (page + questions)
    published_at    timestamp(3),
    published_by_id integer REFERENCES sst.support_team(id),
    has_draft_changes boolean NOT NULL DEFAULT true,
    created_at      timestamp(3) NOT NULL DEFAULT lkp.fn_now(),
    created_by_id   integer REFERENCES sst.support_team(id),
    modified_at     timestamp(3),
    modified_by_id  integer REFERENCES sst.support_team(id),
    CONSTRAINT ck_course_pages_gallery CHECK (jsonb_typeof(gallery) = 'array')
);
ALTER TABLE prg.course_pages ENABLE ROW LEVEL SECURITY;

CREATE TABLE prg.course_questions
(
    id             integer GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    content_id     integer NOT NULL REFERENCES prg.content(id),
    sort_order     integer NOT NULL DEFAULT 0,
    question_text  text    NOT NULL CHECK (btrim(question_text) <> '' AND length(question_text) <= 300),
    help_text      text,
    question_type  text    NOT NULL CHECK (question_type IN ('short', 'long', 'single', 'multi', 'yesno', 'date', 'number')),
    options        jsonb   NOT NULL DEFAULT '[]'::jsonb,   -- the choices for single / multi
    is_required    boolean NOT NULL DEFAULT false,
    is_active      boolean NOT NULL DEFAULT true,          -- removed questions stay (old answers keep their text anyway)
    created_at     timestamp(3) NOT NULL DEFAULT lkp.fn_now(),
    created_by_id  integer REFERENCES sst.support_team(id),
    modified_at    timestamp(3),
    modified_by_id integer REFERENCES sst.support_team(id),
    CONSTRAINT ck_course_questions_options CHECK (jsonb_typeof(options) = 'array')
);
CREATE INDEX ix_course_questions ON prg.course_questions (content_id, sort_order);
ALTER TABLE prg.course_questions ENABLE ROW LEVEL SECURITY;
CREATE TRIGGER trg_20_no_delete BEFORE DELETE ON prg.course_questions FOR EACH ROW EXECUTE FUNCTION lkp.trg_no_delete();

-- the answers given with an application: [{question_id, question, type, answer}] (the question text is copied)
CREATE TABLE prg.enrollment_answers
(
    enrollment_id integer PRIMARY KEY REFERENCES prg.enrollments(id),
    content_id    integer NOT NULL REFERENCES prg.content(id),
    answers       jsonb   NOT NULL CHECK (jsonb_typeof(answers) = 'array'),
    submitted_at  timestamp(3) NOT NULL DEFAULT lkp.fn_now()
);
ALTER TABLE prg.enrollment_answers ENABLE ROW LEVEL SECURITY;

ALTER TABLE stg.form_submissions
    ADD COLUMN client_code      text,       -- a returning client's Client ID (person_code)
    ADD COLUMN answers          jsonb,      -- the checked answers (same shape as prg.enrollment_answers.answers)
    ADD COLUMN applicant_is_new boolean;    -- true = a new person was created by this request

-- ---------- 3. staff rules: page, questions, publish ----------
CREATE OR REPLACE FUNCTION prg.save_course_page(
    p_content_id  integer,
    p_headline    text    DEFAULT NULL,
    p_summary     text    DEFAULT NULL,
    p_description text    DEFAULT NULL,
    p_audience    text    DEFAULT NULL,
    p_cover_path  text    DEFAULT NULL,
    p_gallery     jsonb   DEFAULT '[]'::jsonb,
    p_by          integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM prg.content WHERE id = p_content_id) THEN RETURN lkp.fn_fail('content_not_found', 'Course not found.'); END IF;
    IF NOT prg.fn_can_edit_course(p_by, p_content_id) THEN RETURN lkp.fn_fail('no_course_access', 'You cannot edit the page of this course.'); END IF;
    IF length(coalesce(p_headline, '')) > 150 OR length(coalesce(p_summary, '')) > 400 OR length(coalesce(p_audience, '')) > 400
       OR length(coalesce(p_description, '')) > 8000 THEN
        RETURN lkp.fn_fail('too_long', 'Some texts are too long.');
    END IF;
    IF p_gallery IS NULL OR jsonb_typeof(p_gallery) <> 'array' OR jsonb_array_length(p_gallery) > 12 THEN
        RETURN lkp.fn_fail('gallery_invalid', 'At most 12 extra images.');
    END IF;
    INSERT INTO prg.course_pages (content_id, headline, summary, description, audience, cover_path, gallery, created_by_id, has_draft_changes)
    VALUES (p_content_id, nullif(btrim(p_headline), ''), nullif(btrim(p_summary), ''), nullif(btrim(p_description), ''),
            nullif(btrim(p_audience), ''), nullif(btrim(p_cover_path), ''), p_gallery, p_by, true)
    ON CONFLICT (content_id) DO UPDATE
       SET headline = excluded.headline, summary = excluded.summary, description = excluded.description, audience = excluded.audience,
           cover_path = excluded.cover_path, gallery = excluded.gallery, has_draft_changes = true,
           modified_at = lkp.fn_now(), modified_by_id = p_by;
    RETURN lkp.fn_ok('Page saved (draft). Press Publish to show it on the site.');
END $$;

CREATE OR REPLACE FUNCTION prg.save_course_question(
    p_question_id integer DEFAULT NULL,       -- NULL = a new question
    p_content_id  integer DEFAULT NULL,
    p_text        text    DEFAULT NULL,
    p_help        text    DEFAULT NULL,
    p_type        text    DEFAULT 'short',
    p_options     jsonb   DEFAULT '[]'::jsonb,
    p_required    boolean DEFAULT false,
    p_sort_order  integer DEFAULT NULL,
    p_is_active   boolean DEFAULT true,
    p_by          integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_content integer; v_id integer; v_opts jsonb;
BEGIN
    IF p_question_id IS NOT NULL THEN
        SELECT content_id INTO v_content FROM prg.course_questions WHERE id = p_question_id;
        IF v_content IS NULL THEN RETURN lkp.fn_fail('question_not_found', 'Question not found.'); END IF;
    ELSE
        v_content := p_content_id;
        IF NOT EXISTS (SELECT 1 FROM prg.content WHERE id = v_content) THEN RETURN lkp.fn_fail('content_not_found', 'Course not found.'); END IF;
    END IF;
    IF NOT prg.fn_can_edit_course(p_by, v_content) THEN RETURN lkp.fn_fail('no_course_access', 'You cannot edit the form of this course.'); END IF;
    p_text := nullif(btrim(p_text), '');
    IF p_text IS NULL THEN RETURN lkp.fn_fail('question_required', 'Please write the question.'); END IF;
    IF length(p_text) > 300 OR length(coalesce(p_help, '')) > 300 THEN RETURN lkp.fn_fail('too_long', 'The question is too long.'); END IF;
    IF p_type NOT IN ('short', 'long', 'single', 'multi', 'yesno', 'date', 'number') THEN RETURN lkp.fn_fail('type_invalid', 'Unknown question type.'); END IF;
    -- choices: trimmed, no empty, no doubles; required for single / multi
    SELECT coalesce(jsonb_agg(DISTINCT btrim(x)), '[]'::jsonb) INTO v_opts
    FROM jsonb_array_elements_text(CASE WHEN jsonb_typeof(p_options) = 'array' THEN p_options ELSE '[]'::jsonb END) AS x
    WHERE btrim(x) <> '';
    IF p_type IN ('single', 'multi') AND jsonb_array_length(v_opts) < 2 THEN RETURN lkp.fn_fail('options_required', 'Write at least 2 choices.'); END IF;
    IF p_type NOT IN ('single', 'multi') THEN v_opts := '[]'::jsonb; END IF;
    IF jsonb_array_length(v_opts) > 30 THEN RETURN lkp.fn_fail('too_many_options', 'At most 30 choices.'); END IF;
    -- keep the order the editor typed (jsonb_agg DISTINCT sorts): rebuild from the input order
    SELECT coalesce(jsonb_agg(x ORDER BY first_pos), '[]'::jsonb) INTO v_opts FROM (
        SELECT btrim(x) AS x, min(o) AS first_pos
        FROM jsonb_array_elements_text(CASE WHEN jsonb_typeof(p_options) = 'array' THEN p_options ELSE '[]'::jsonb END) WITH ORDINALITY AS e(x, o)
        WHERE btrim(x) <> '' AND p_type IN ('single', 'multi') GROUP BY btrim(x)) s;

    IF p_question_id IS NULL THEN
        INSERT INTO prg.course_questions (content_id, sort_order, question_text, help_text, question_type, options, is_required, is_active, created_by_id)
        VALUES (v_content, coalesce(p_sort_order, (SELECT coalesce(max(sort_order), 0) + 1 FROM prg.course_questions WHERE content_id = v_content)),
                p_text, nullif(btrim(p_help), ''), p_type, v_opts, coalesce(p_required, false), coalesce(p_is_active, true), p_by)
        RETURNING id INTO v_id;
    ELSE
        UPDATE prg.course_questions
           SET question_text = p_text, help_text = nullif(btrim(p_help), ''), question_type = p_type, options = v_opts,
               is_required = coalesce(p_required, false), sort_order = coalesce(p_sort_order, sort_order),
               is_active = coalesce(p_is_active, true), modified_at = lkp.fn_now(), modified_by_id = p_by
         WHERE id = p_question_id;
        v_id := p_question_id;
    END IF;
    INSERT INTO prg.course_pages (content_id, created_by_id) VALUES (v_content, p_by)
    ON CONFLICT (content_id) DO UPDATE SET has_draft_changes = true, modified_at = lkp.fn_now(), modified_by_id = p_by;
    RETURN lkp.fn_ok('Question saved (draft).', jsonb_build_object('question_id', v_id));
END $$;

-- publish = copy the draft (page + active questions) to the public snapshot; p_publish false = take it off the site
CREATE OR REPLACE FUNCTION prg.publish_course_page(p_content_id integer, p_publish boolean DEFAULT true, p_by integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE pg record;
BEGIN
    IF NOT prg.fn_can_edit_course(p_by, p_content_id) THEN RETURN lkp.fn_fail('no_course_access', 'You cannot publish this course.'); END IF;
    SELECT * INTO pg FROM prg.course_pages WHERE content_id = p_content_id FOR UPDATE;
    IF pg.content_id IS NULL THEN RETURN lkp.fn_fail('page_empty', 'Write the page first.'); END IF;
    IF NOT coalesce(p_publish, true) THEN
        UPDATE prg.course_pages SET is_published = false, modified_at = lkp.fn_now(), modified_by_id = p_by WHERE content_id = p_content_id;
        RETURN lkp.fn_ok('The course is not shown on the site any more.');
    END IF;
    IF pg.summary IS NULL AND pg.description IS NULL THEN RETURN lkp.fn_fail('page_empty', 'Write at least a short summary before publishing.'); END IF;
    UPDATE prg.course_pages
       SET is_published = true, has_draft_changes = false, published_at = lkp.fn_now(), published_by_id = p_by,
           published = jsonb_build_object(
               'headline', pg.headline, 'summary', pg.summary, 'description', pg.description, 'audience', pg.audience,
               'cover_path', pg.cover_path, 'gallery', pg.gallery,
               'questions', coalesce((SELECT jsonb_agg(jsonb_build_object('id', q.id, 'text', q.question_text, 'help', q.help_text,
                                                                         'type', q.question_type, 'options', q.options, 'required', q.is_required)
                                                      ORDER BY q.sort_order, q.id)
                                      FROM prg.course_questions q WHERE q.content_id = p_content_id AND q.is_active), '[]'::jsonb))
     WHERE content_id = p_content_id;
    RETURN lkp.fn_ok('Published. The course is on the site now.');
END $$;

INSERT INTO lkp.api_map (api_name, rule_name) VALUES
    ('course_page_save',     'prg.save_course_page'),
    ('course_question_save', 'prg.save_course_question'),
    ('course_page_publish',  'prg.publish_course_page');
SELECT lkp.make_api_wrapper('course_page_save');
SELECT lkp.make_api_wrapper('course_question_save');
SELECT lkp.make_api_wrapper('course_page_publish');

-- ---------- 4. applying from the public site ----------
-- check the answers against the PUBLISHED questions; returns {ok, answers:[...]} or a fail with the question
CREATE OR REPLACE FUNCTION stg.fn_check_answers(p_content_id integer, p_answers jsonb) RETURNS jsonb
LANGUAGE plpgsql STABLE SET search_path = '' AS $$
DECLARE q jsonb; a jsonb; v_out jsonb := '[]'::jsonb; v_txt text; v_bad boolean;
BEGIN
    IF p_answers IS NULL THEN p_answers := '{}'::jsonb; END IF;
    IF jsonb_typeof(p_answers) <> 'object' THEN RETURN lkp.fn_fail('answers_invalid', 'Please reload the page and try again.'); END IF;
    FOR q IN SELECT x FROM prg.course_pages p, jsonb_array_elements(coalesce(p.published -> 'questions', '[]'::jsonb)) AS x
             WHERE p.content_id = p_content_id LOOP
        a := p_answers -> (q ->> 'id');
        IF a IS NULL OR a = 'null'::jsonb OR (jsonb_typeof(a) = 'string' AND btrim(a #>> '{}') = '')
           OR (jsonb_typeof(a) = 'array' AND jsonb_array_length(a) = 0) THEN
            IF (q ->> 'required')::boolean THEN
                RETURN lkp.fn_fail('answer_required', 'Please answer: ' || (q ->> 'text')) || jsonb_build_object('question_id', (q ->> 'id')::integer);
            END IF;
            CONTINUE;
        END IF;
        v_bad := false;
        CASE q ->> 'type'
            WHEN 'short', 'long' THEN
                v_txt := btrim(a #>> '{}');
                v_bad := jsonb_typeof(a) <> 'string' OR length(v_txt) > CASE q ->> 'type' WHEN 'short' THEN 300 ELSE 3000 END;
                a := to_jsonb(v_txt);
            WHEN 'single' THEN
                v_bad := jsonb_typeof(a) <> 'string' OR NOT (q -> 'options') ? (a #>> '{}');
            WHEN 'multi' THEN
                v_bad := jsonb_typeof(a) <> 'array'
                         OR EXISTS (SELECT 1 FROM jsonb_array_elements(a) e WHERE jsonb_typeof(e) <> 'string' OR NOT (q -> 'options') ? (e #>> '{}'));
            WHEN 'yesno' THEN
                v_bad := jsonb_typeof(a) <> 'boolean';
            WHEN 'date' THEN
                v_bad := jsonb_typeof(a) <> 'string' OR (a #>> '{}') !~ '^\d{4}-\d{2}-\d{2}$';
            WHEN 'number' THEN
                v_bad := jsonb_typeof(a) <> 'number' OR abs((a #>> '{}')::numeric) > 1e9;
            ELSE v_bad := true;
        END CASE;
        IF v_bad THEN
            RETURN lkp.fn_fail('answer_invalid', 'Please check your answer to: ' || (q ->> 'text')) || jsonb_build_object('question_id', (q ->> 'id')::integer);
        END IF;
        v_out := v_out || jsonb_build_array(jsonb_build_object('question_id', (q ->> 'id')::integer, 'question', q ->> 'text', 'type', q ->> 'type', 'answer', a));
    END LOOP;
    RETURN lkp.fn_ok('ok', jsonb_build_object('answers', v_out));
END $$;

-- processing: as before, plus the returning client (by Client ID) and the answers
CREATE OR REPLACE FUNCTION stg.process_form_submission(p_submission_id integer) RETURNS jsonb
LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE
    f record; v_sys integer := (SELECT id FROM sst.support_team WHERE user_code = 'SYSTEM');
    v_round integer; v_applicant integer; v_participant integer; r jsonb; v_enr integer; v_msg text; v_already boolean := false;
    v_is_new boolean := false; v_content integer;
BEGIN
    SELECT * INTO f FROM stg.form_submissions WHERE id = p_submission_id FOR UPDATE;
    IF f.id IS NULL THEN RETURN lkp.fn_fail('submission_not_found', 'Submission not found.'); END IF;
    IF f.processing_status = 'Processed' THEN
        RETURN lkp.fn_ok('Already processed.', jsonb_build_object('enrollment_id', f.enrollment_id));
    END IF;
    IF f.processing_status = 'Dismissed' THEN RETURN lkp.fn_fail('dismissed', 'This request was dismissed by staff.'); END IF;

    BEGIN
        v_round := f.round_id;
        IF v_round IS NULL THEN
            SELECT id INTO v_round FROM prg.rounds
            WHERE form_choice_label = btrim(f.service_choice) AND is_active AND round_status_id IN (1, 2, 3);
        END IF;
        IF v_round IS NULL OR NOT EXISTS (SELECT 1 FROM prg.rounds WHERE id = v_round AND is_active AND round_status_id IN (1, 2, 3)) THEN
            RAISE EXCEPTION USING ERRCODE = 'P0001',
                  MESSAGE = 'The chosen round "' || coalesce(f.service_choice, '(empty)') || '" is not open any more. Choose the right round, then retry.';
        END IF;
        IF EXISTS (SELECT 1 FROM prg.vw_round_summary WHERE round_id = v_round AND seats_left IS NOT NULL AND seats_left <= 0) THEN
            RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = 'The round is full. Call the client, then choose another round or dismiss.';
        END IF;

        -- 1) the person who filled the form: a returning client by Client ID, else found by mobile or created
        IF f.client_code IS NOT NULL THEN
            SELECT id INTO v_applicant FROM prg.persons WHERE person_code = f.client_code AND NOT is_dependent;
            IF v_applicant IS NULL THEN RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = 'Client ID ' || f.client_code || ' not found.'; END IF;
        ELSE
            r := prg.create_person(f.applicant_name, f.applicant_mobile, false, NULL, f.applicant_email, NULL,
                                   f.applicant_birth_date, f.applicant_gender, f.applicant_address, v_sys);
            IF NOT (r ->> 'ok')::boolean THEN RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = r ->> 'msg'; END IF;
            v_applicant := (r ->> 'person_id')::integer;
            v_is_new := coalesce((r ->> 'is_new')::boolean, false);
        END IF;
        v_participant := v_applicant;

        -- 2) the participant, when it is a child / baby
        IF f.participant_is_dependent THEN
            r := prg.create_person(f.participant_name, NULL, true, v_applicant, NULL, NULL, f.participant_birth_date, f.participant_gender, NULL, v_sys);
            IF NOT (r ->> 'ok')::boolean THEN RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = r ->> 'msg'; END IF;
            v_participant := (r ->> 'person_id')::integer;
        END IF;

        -- 3) the enrollment (Applied). "Already enrolled" is not an error: the existing enrollment is linked.
        r := prg.create_enrollment(v_participant, v_round, coalesce(f.submitted_at, f.received_at), 'Online request form', v_sys);
        IF NOT (r ->> 'ok')::boolean THEN
            IF r ->> 'code' = 'already_enrolled' THEN v_already := true;
            ELSE RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = r ->> 'msg'; END IF;
        END IF;
        v_enr := (r ->> 'enrollment_id')::integer;

        -- 4) the answers of the course questions (the first answers stay when the person applies twice)
        IF f.answers IS NOT NULL AND v_enr IS NOT NULL THEN
            SELECT content_id INTO v_content FROM prg.rounds WHERE id = v_round;
            INSERT INTO prg.enrollment_answers (enrollment_id, content_id, answers) VALUES (v_enr, v_content, f.answers)
            ON CONFLICT (enrollment_id) DO NOTHING;
        END IF;

        UPDATE stg.form_submissions
           SET round_id = v_round, applicant_person_id = v_applicant, participant_person_id = v_participant, enrollment_id = v_enr,
               applicant_is_new = v_is_new,
               processing_status = 'Processed', processed_at = lkp.fn_now(), error_message = NULL, attempt_count = attempt_count + 1
         WHERE id = p_submission_id;
    EXCEPTION WHEN OTHERS THEN
        v_msg := left(SQLERRM, 500);
        UPDATE stg.form_submissions SET processing_status = 'Failed', error_message = v_msg, attempt_count = attempt_count + 1
         WHERE id = p_submission_id;
        RETURN lkp.fn_fail('processing_failed', v_msg);
    END;

    RETURN lkp.fn_ok(CASE WHEN v_already THEN 'Already enrolled - the existing enrollment was linked.' ELSE 'Application recorded.' END,
                     jsonb_build_object('enrollment_id', v_enr, 'already', v_already));
END $$;

-- the open rounds the public site may show (Open for registration or Running, not ended, seats left, course published)
CREATE OR REPLACE FUNCTION stg.fn_site_round_open(p_round_id integer) RETURNS integer
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
    SELECT s.content_id FROM prg.vw_round_summary s JOIN prg.course_pages p ON p.content_id = s.content_id AND p.is_published
    WHERE s.round_id = p_round_id AND s.is_active AND s.content_is_active AND s.round_status_id IN (2, 3)
      AND (s.end_date IS NULL OR s.end_date >= lkp.fn_today()) AND (s.seats_left IS NULL OR s.seats_left > 0)
$$;

-- receiving one application from the site (called ONLY by the server part "public-apply", after the robot check)
CREATE OR REPLACE FUNCTION stg.receive_course_application(
    p_response_id              text,
    p_round_id                 integer,
    p_client_code              text    DEFAULT NULL,   -- returning client: Client ID + mobile
    p_applicant_name           text    DEFAULT NULL,   -- new client: the data
    p_applicant_mobile         text    DEFAULT NULL,
    p_applicant_email          text    DEFAULT NULL,
    p_applicant_birth_date     date    DEFAULT NULL,
    p_applicant_gender         text    DEFAULT NULL,
    p_applicant_address        text    DEFAULT NULL,
    p_participant_is_dependent boolean DEFAULT false,
    p_participant_name         text    DEFAULT NULL,
    p_participant_birth_date   date    DEFAULT NULL,
    p_participant_gender       text    DEFAULT NULL,
    p_answers                  jsonb   DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_id integer; v_mob text; v_content integer; v_chk jsonb; p record; v_status text; s record; v_label text;
BEGIN
    p_response_id := nullif(btrim(p_response_id), '');
    p_client_code := upper(nullif(btrim(p_client_code), ''));
    p_participant_is_dependent := coalesce(p_participant_is_dependent, false);
    IF p_response_id IS NULL OR length(p_response_id) > 100 THEN RETURN lkp.fn_fail('response_id_required', 'Please reload the page and try again.'); END IF;

    -- the same answer sent twice: give the same reply again
    SELECT * INTO s FROM stg.form_submissions WHERE form_id = 'site' AND response_id = p_response_id;
    IF s.id IS NOT NULL THEN
        RETURN lkp.fn_ok('Thank you, we received your request.', jsonb_build_object('submission_id', s.id,
               'client_code', CASE WHEN s.applicant_is_new THEN (SELECT person_code FROM prg.persons WHERE id = s.applicant_person_id) END));
    END IF;

    v_content := stg.fn_site_round_open(p_round_id);
    IF v_content IS NULL THEN RETURN lkp.fn_fail('round_closed', 'This course is not open for requests any more.'); END IF;
    v_mob := prg.fn_normalize_mobile(p_applicant_mobile);
    IF v_mob IS NULL THEN RETURN lkp.fn_fail('mobile_invalid', 'Please write a correct mobile number.'); END IF;

    IF p_client_code IS NOT NULL THEN
        -- returning client: the Client ID and the mobile must belong to the same person (no hint which one is wrong)
        SELECT id, full_name, mobile_e164 INTO p FROM prg.persons WHERE person_code = p_client_code AND NOT is_dependent AND is_active;
        IF p.id IS NULL OR p.mobile_e164 IS DISTINCT FROM v_mob THEN
            RETURN lkp.fn_fail('client_not_found', 'The Client ID and the mobile number do not match our records.');
        END IF;
        p_applicant_name := p.full_name;
    ELSE
        p_applicant_name := nullif(regexp_replace(btrim(p_applicant_name), '\s+', ' ', 'g'), '');
        IF p_applicant_name IS NULL OR length(p_applicant_name) > 150 THEN RETURN lkp.fn_fail('name_required', 'Please write your full name.'); END IF;
        IF NOT prg.fn_name_ok(p_applicant_name) THEN RETURN lkp.fn_fail('name_three_parts', 'Please write your full name: at least 3 names.'); END IF;
        IF p_applicant_birth_date IS NULL THEN RETURN lkp.fn_fail('birth_date_required', 'Please write your birth date.'); END IF;
        IF prg.fn_gender(p_applicant_gender) IS NULL THEN RETURN lkp.fn_fail('gender_required', 'Please choose your gender.'); END IF;
        IF p_applicant_email IS NOT NULL AND btrim(p_applicant_email) <> '' AND btrim(p_applicant_email) !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN
            RETURN lkp.fn_fail('email_invalid', 'The e-mail address is not valid.');
        END IF;
        IF p_applicant_birth_date > lkp.fn_today() THEN RETURN lkp.fn_fail('birth_date_invalid', 'The birth date cannot be in the future.'); END IF;
        IF length(coalesce(p_applicant_address, '')) > 300 OR length(coalesce(p_applicant_email, '')) > 150 THEN
            RETURN lkp.fn_fail('too_long', 'Some answers are too long.');
        END IF;
    END IF;
    IF p_participant_is_dependent THEN
        IF nullif(btrim(p_participant_name), '') IS NULL OR p_participant_birth_date IS NULL THEN
            RETURN lkp.fn_fail('child_details_required', 'Please write the child''s name and birth date.');
        END IF;
        p_participant_name := regexp_replace(btrim(p_participant_name), '\s+', ' ', 'g');
        IF NOT prg.fn_name_ok(p_participant_name) OR prg.fn_gender(p_participant_gender) IS NULL THEN
            RETURN lkp.fn_fail('child_details_required', 'Please write the child''s full name (3 names), birth date and gender.');
        END IF;
        IF p_participant_birth_date > lkp.fn_today() THEN RETURN lkp.fn_fail('birth_date_invalid', 'The birth date cannot be in the future.'); END IF;
        IF length(p_participant_name) > 150 THEN RETURN lkp.fn_fail('too_long', 'Some answers are too long.'); END IF;
    END IF;

    v_chk := stg.fn_check_answers(v_content, p_answers);
    IF NOT (v_chk ->> 'ok')::boolean THEN RETURN v_chk; END IF;

    -- flood protection (same settings as the old form)
    IF (SELECT count(*) FROM stg.form_submissions WHERE received_at > lkp.fn_now() - interval '1 hour')
       >= lkp.fn_setting_int('FormMaxPerHour', 300) THEN
        RETURN lkp.fn_fail('busy', 'We receive many requests right now. Please try again later.');
    END IF;
    IF (SELECT count(*) FROM stg.form_submissions
        WHERE received_at > lkp.fn_now() - interval '1 hour' AND prg.fn_normalize_mobile(applicant_mobile) = v_mob)
       >= lkp.fn_setting_int('FormMaxPerMobilePerHour', 3) THEN
        RETURN lkp.fn_fail('too_many', 'You already sent several requests. We will contact you soon.');
    END IF;

    SELECT coalesce(r.form_choice_label, c.content_name || ' - ' || r.round_number) INTO v_label
    FROM prg.rounds r JOIN prg.content c ON c.id = r.content_id WHERE r.id = p_round_id;

    -- save FIRST, then process (a processing failure never loses the answer)
    INSERT INTO stg.form_submissions (form_id, response_id, service_choice, round_id, submitted_at, client_code, answers,
                                      applicant_name, applicant_mobile, applicant_email, applicant_birth_date, applicant_gender, applicant_address,
                                      participant_is_dependent, participant_name, participant_birth_date, participant_gender)
    VALUES ('site', p_response_id, v_label, p_round_id, lkp.fn_now(), p_client_code, v_chk -> 'answers',
            p_applicant_name, btrim(p_applicant_mobile),
            CASE WHEN p_client_code IS NULL THEN nullif(btrim(p_applicant_email), '') END,
            CASE WHEN p_client_code IS NULL THEN p_applicant_birth_date END,
            CASE WHEN p_client_code IS NULL THEN nullif(btrim(p_applicant_gender), '') END,
            CASE WHEN p_client_code IS NULL THEN nullif(btrim(p_applicant_address), '') END,
            p_participant_is_dependent, CASE WHEN p_participant_is_dependent THEN btrim(p_participant_name) END,
            CASE WHEN p_participant_is_dependent THEN p_participant_birth_date END,
            CASE WHEN p_participant_is_dependent THEN nullif(btrim(p_participant_gender), '') END)
    ON CONFLICT (form_id, response_id) DO NOTHING
    RETURNING id INTO v_id;
    IF v_id IS NULL THEN
        SELECT id INTO v_id FROM stg.form_submissions WHERE form_id = 'site' AND response_id = p_response_id;
        RETURN lkp.fn_ok('Thank you, we received your request.', jsonb_build_object('submission_id', v_id));
    END IF;

    PERFORM stg.process_form_submission(v_id);
    SELECT * INTO s FROM stg.form_submissions WHERE id = v_id;
    -- the Client ID is given ONLY to a person created now (an existing mobile never reveals anyone's ID)
    RETURN lkp.fn_ok('Thank you, we received your request.', jsonb_build_object(
        'submission_id', v_id,
        'client_code', CASE WHEN s.applicant_is_new THEN (SELECT person_code FROM prg.persons WHERE id = s.applicant_person_id) END,
        'known_client', p_client_code IS NULL AND s.applicant_is_new IS FALSE AND s.processing_status = 'Processed'));
END $$;

-- the gate for the server part (service_role only, like api.server_form_submit)
CREATE OR REPLACE FUNCTION api.server_course_apply(
    p_response_id              text,
    p_round_id                 integer,
    p_client_code              text    DEFAULT NULL,
    p_applicant_name           text    DEFAULT NULL,
    p_applicant_mobile         text    DEFAULT NULL,
    p_applicant_email          text    DEFAULT NULL,
    p_applicant_birth_date     date    DEFAULT NULL,
    p_applicant_gender         text    DEFAULT NULL,
    p_applicant_address        text    DEFAULT NULL,
    p_participant_is_dependent boolean DEFAULT false,
    p_participant_name         text    DEFAULT NULL,
    p_participant_birth_date   date    DEFAULT NULL,
    p_participant_gender       text    DEFAULT NULL,
    p_answers                  jsonb   DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
    RETURN stg.receive_course_application(p_response_id, p_round_id, p_client_code, p_applicant_name, p_applicant_mobile, p_applicant_email,
                                          p_applicant_birth_date, p_applicant_gender, p_applicant_address, p_participant_is_dependent,
                                          p_participant_name, p_participant_birth_date, p_participant_gender, p_answers);
EXCEPTION WHEN OTHERS THEN
    RETURN lkp.fn_fail('error', 'Sorry, something went wrong. Please try again.');
END $$;
REVOKE ALL ON FUNCTION api.server_course_apply(text, integer, text, text, text, text, date, text, text, boolean, text, date, text, jsonb) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION api.server_course_apply(text, integer, text, text, text, text, date, text, text, boolean, text, date, text, jsonb) TO service_role;

-- ---------- 5. views ----------
-- the PUBLIC site: published courses and their open rounds (no personal data at all)
CREATE OR REPLACE VIEW api.public_courses AS
SELECT c.id AS content_id, c.content_name, ct.type_name AS content_type, ct.name_ar AS content_type_ar,
       sg.segment_name, sg.name_ar AS segment_name_ar, c.segment_id,
       p.published ->> 'headline' AS headline, p.published ->> 'summary' AS summary, p.published ->> 'description' AS description,
       p.published ->> 'audience' AS audience, p.published ->> 'cover_path' AS cover_path, p.published -> 'gallery' AS gallery,
       p.published -> 'questions' AS questions, p.published_at,
       coalesce((SELECT jsonb_agg(jsonb_build_object('round_id', s.round_id, 'round_number', s.round_number, 'start_date', s.start_date,
                                                     'end_date', s.end_date, 'price', s.price, 'seats_left', s.seats_left,
                                                     'sessions_count', s.sessions_count, 'session_minutes', s.session_duration_minutes,
                                                     'leader_name', s.leader_name)
                                  ORDER BY s.start_date NULLS LAST, s.round_number)
                 FROM prg.vw_round_summary s
                 WHERE s.content_id = c.id AND s.is_active AND s.round_status_id IN (2, 3)
                   AND (s.end_date IS NULL OR s.end_date >= lkp.fn_today()) AND (s.seats_left IS NULL OR s.seats_left > 0)), '[]'::jsonb) AS open_rounds
FROM prg.course_pages p
JOIN prg.content c          ON c.id = p.content_id AND c.is_active
JOIN lkp.content_types ct   ON ct.id = c.content_type_id
JOIN lkp.segment_types sg   ON sg.id = c.segment_id
WHERE p.is_published;
GRANT SELECT ON api.public_courses TO anon, authenticated;

-- staff: the pages they may edit (draft + publish state)
CREATE OR REPLACE VIEW api.course_pages AS
SELECT c.id AS content_id, c.content_name, c.content_code, c.segment_id, sg.segment_name, ct.type_name AS content_type, c.is_active,
       p.headline, p.summary, p.description, p.audience, p.cover_path, coalesce(p.gallery, '[]'::jsonb) AS gallery,
       coalesce(p.is_published, false) AS is_published, p.published_at, pb.full_name AS published_by,
       coalesce(p.has_draft_changes, false) AS has_draft_changes, p.modified_at, mb.full_name AS modified_by,
       (SELECT count(*) FROM prg.course_questions q WHERE q.content_id = c.id AND q.is_active) AS questions_count
FROM prg.content c
JOIN lkp.content_types ct ON ct.id = c.content_type_id
JOIN lkp.segment_types sg ON sg.id = c.segment_id
LEFT JOIN prg.course_pages p ON p.content_id = c.id
LEFT JOIN sst.support_team pb ON pb.id = p.published_by_id
LEFT JOIN sst.support_team mb ON mb.id = p.modified_by_id
WHERE prg.fn_can_edit_course(sst.fn_current_staff_id(), c.id);

CREATE OR REPLACE VIEW api.course_questions AS
SELECT q.id AS question_id, q.content_id, q.sort_order, q.question_text, q.help_text, q.question_type, q.options, q.is_required, q.is_active,
       q.modified_at
FROM prg.course_questions q
WHERE prg.fn_can_edit_course(sst.fn_current_staff_id(), q.content_id);

-- the answers with each application (Service + managers)
CREATE OR REPLACE VIEW api.enrollment_answers AS
SELECT a.enrollment_id, a.content_id, a.answers, a.submitted_at
FROM prg.enrollment_answers a
WHERE (SELECT sst.fn_i_can_any(ARRAY['Service', 'Manager']));

REVOKE ALL ON api.course_pages, api.course_questions, api.enrollment_answers FROM PUBLIC, anon;
GRANT SELECT ON api.course_pages, api.course_questions, api.enrollment_answers TO authenticated;

-- ---------- 6. images: a public Storage bucket (only on Supabase; the local practice database has no Storage) ----------
DO $storage$
BEGIN
    IF to_regclass('storage.buckets') IS NULL THEN RETURN; END IF;
    INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
    VALUES ('course-images', 'course-images', true, 5242880, ARRAY['image/jpeg', 'image/png', 'image/webp'])
    ON CONFLICT (id) DO NOTHING;
    -- anyone can see the images (public bucket); only staff who may edit course pages can add or remove them
    EXECUTE $p$CREATE POLICY course_images_insert ON storage.objects FOR INSERT TO authenticated
             WITH CHECK (bucket_id = 'course-images' AND sst.fn_i_can('CourseSite'))$p$;
    EXECUTE $p$CREATE POLICY course_images_update ON storage.objects FOR UPDATE TO authenticated
             USING (bucket_id = 'course-images' AND sst.fn_i_can('CourseSite'))$p$;
    EXECUTE $p$CREATE POLICY course_images_delete ON storage.objects FOR DELETE TO authenticated
             USING (bucket_id = 'course-images' AND sst.fn_i_can('CourseSite'))$p$;
END $storage$;

-- ---------- 7. instructors' logins see only course pages: the people list and the finance items need a real part ----------
CREATE OR REPLACE VIEW api.person_directory AS
SELECT * FROM prg.vw_person_directory WHERE (SELECT sst.fn_i_can_any(ARRAY['Service', 'Counselling', 'Manager']));
CREATE OR REPLACE VIEW api.category_paths AS
SELECT * FROM fin.vw_category_paths WHERE (SELECT sst.fn_i_can_any(ARRAY['Service', 'Counselling', 'Manager']));

-- ---------- 8. instructors sign in to the "Course pages" part ----------
CREATE OR REPLACE FUNCTION sst.sign_in_check(p_app text, p_by integer) RETURNS jsonb
LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE r record; v_ok boolean; v_why text;
BEGIN
    IF p_app NOT IN ('Service', 'Counselling', 'Manager', 'CourseSite') THEN
        RETURN lkp.fn_fail('app_unknown', 'Unknown app name (use Service, Counselling, Manager or CourseSite).');
    END IF;
    SELECT s.id, s.full_name, s.username, s.user_level_id, ul.level_name, s.must_change_password,
           s.can_use_service_app, s.can_use_counselling_app
    INTO r FROM sst.support_team s JOIN lkp.user_levels ul ON ul.id = s.user_level_id
    WHERE s.id = p_by AND s.is_active AND NOT s.is_system_account;

    IF r.id IS NULL THEN
        v_ok := false; v_why := 'This account is disabled or unknown. Please contact a manager.';
    ELSIF NOT sst.fn_has_access(r.id, p_app) THEN
        v_ok := false; v_why := 'Your account does not have access to this part.';
    ELSE
        v_ok := true;
        UPDATE sst.support_team SET last_login_at = lkp.fn_now() WHERE id = r.id;
    END IF;

    INSERT INTO logs.activity_log (staff_id, app_name, action_name, is_success, error_message)
    VALUES ((SELECT id FROM sst.support_team WHERE id = p_by), p_app, 'Login', v_ok, v_why);

    IF NOT v_ok THEN
        RETURN lkp.fn_fail(CASE WHEN r.id IS NULL THEN 'account_disabled' ELSE 'no_access' END, v_why);
    END IF;
    RETURN lkp.fn_ok('Welcome, ' || r.full_name || '.' || CASE WHEN r.must_change_password THEN ' Please change your password now.' ELSE '' END,
                     jsonb_build_object('staff_id', r.id, 'full_name', r.full_name, 'username', r.username,
                                        'user_level_id', r.user_level_id, 'user_level', r.level_name,
                                        'must_change_password', r.must_change_password,
                                        'can_use_service_app', r.can_use_service_app,
                                        'can_use_counselling_app', r.can_use_counselling_app,
                                        'is_manager', r.user_level_id = 1));
END $$;

-- the website learns whether this login may open "Course pages"
CREATE OR REPLACE VIEW api.me AS
SELECT s.id AS staff_id, s.user_code, s.username, s.full_name, s.email, s.user_level_id, ul.level_name AS user_level, ul.name_ar AS user_level_ar,
       s.user_level_id = 1 AS is_manager, s.can_use_service_app, s.can_use_counselling_app, s.must_change_password, s.last_login_at,
       sst.fn_i_can('CourseSite') AS can_edit_pages, sst.fn_i_can('Instructor') AS is_instructor
FROM sst.support_team s JOIN lkp.user_levels ul ON ul.id = s.user_level_id
WHERE s.id = sst.fn_current_staff_id();

-- managers see which instructors already have a login (for "new user -> instructor")
CREATE OR REPLACE VIEW api.instructors AS
SELECT p.id AS person_id, p.person_code, p.full_name, p.is_active,
       EXISTS (SELECT 1 FROM sst.support_team s WHERE s.person_id = p.id AND s.is_active) AS has_login
FROM prg.persons p
JOIN prg.person_roles pr ON pr.person_id = p.id
JOIN lkp.person_roles lr ON lr.id = pr.role_id AND lr.role_name = 'Instructor'
WHERE (SELECT sst.fn_i_can_any(ARRAY['Service', 'Manager']));
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261226002200_merge_35_person_names.sql
-- =====================================================================================
begin;
-- =====================================================================================================
-- SUPPORT SERVICE + COUNSELLING  |  migration 19: every person has an ARABIC name and an ENGLISH name
--   * prg.persons.name_ar + prg.persons.name_en (both required for new people and at the next edit of old people,
--     at least 3 names each, the Arabic one in Arabic letters, the English one in English letters)
--   * full_name stays (= the English name, else the Arabic one) so old reports and rules keep working
--   * the views show the name in the language of the screen: the website sends "Accept-Language: ar" or "en"
--     (the money pages always send "ar": finance uses the Arabic name). No header = English.
--   * the public course site asks both names (also the child's)
-- =====================================================================================================

-- ---------- 1. the two columns (old people: the name goes to the column of its letters) ----------
ALTER TABLE prg.persons
    ADD COLUMN name_ar text CHECK (length(name_ar) <= 150),
    ADD COLUMN name_en text CHECK (length(name_en) <= 150);

-- true when the text has Arabic letters
CREATE OR REPLACE FUNCTION prg.fn_has_arabic(p text) RETURNS boolean
LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
    SELECT coalesce(p ~ U&'[\0600-\06FF]', false)
$$;

UPDATE prg.persons
   SET name_ar = CASE WHEN prg.fn_has_arabic(full_name) THEN full_name END,
       name_en = CASE WHEN NOT prg.fn_has_arabic(full_name) THEN full_name END;

-- keeps full_name in step; a rule that still writes only full_name (old paths) puts it in the column of its letters
CREATE OR REPLACE FUNCTION prg.trg_person_names() RETURNS trigger
LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
    IF TG_OP = 'UPDATE' AND NEW.full_name IS DISTINCT FROM OLD.full_name
       AND NEW.name_ar IS NOT DISTINCT FROM OLD.name_ar AND NEW.name_en IS NOT DISTINCT FROM OLD.name_en THEN
        IF prg.fn_has_arabic(NEW.full_name) THEN NEW.name_ar := NEW.full_name; ELSE NEW.name_en := NEW.full_name; END IF;
    ELSIF NEW.name_ar IS NULL AND NEW.name_en IS NULL THEN
        IF prg.fn_has_arabic(NEW.full_name) THEN NEW.name_ar := NEW.full_name; ELSE NEW.name_en := NEW.full_name; END IF;
    END IF;
    NEW.full_name := coalesce(NEW.name_en, NEW.name_ar, NEW.full_name);
    RETURN NEW;
END $$;
CREATE TRIGGER trg_05_person_names BEFORE INSERT OR UPDATE ON prg.persons FOR EACH ROW EXECUTE FUNCTION prg.trg_person_names();

-- ---------- 2. the name rule (used by the staff forms and the public site) ----------
-- returns NULL when fine, else the refusal. p_prefix 'child_' gives the child's codes.
CREATE OR REPLACE FUNCTION prg.fn_names_check(p_ar text, p_en text, p_prefix text DEFAULT '') RETURNS jsonb
LANGUAGE plpgsql STABLE SET search_path = '' AS $$
DECLARE who text := CASE WHEN p_prefix = 'child_' THEN 'the child''s ' ELSE 'the ' END;
BEGIN
    IF nullif(btrim(p_ar), '') IS NULL THEN RETURN lkp.fn_fail(p_prefix || 'name_ar_required', 'Please write ' || who || 'name in Arabic.'); END IF;
    IF nullif(btrim(p_en), '') IS NULL THEN RETURN lkp.fn_fail(p_prefix || 'name_en_required', 'Please write ' || who || 'name in English.'); END IF;
    IF btrim(p_ar) !~ (U&'^[\0600-\06FF' || ' .''-]+$') THEN
        RETURN lkp.fn_fail(p_prefix || 'name_ar_not_arabic', 'Write ' || who || 'Arabic name in Arabic letters.');
    END IF;
    IF btrim(p_en) !~ '^[A-Za-z .''-]+$' THEN
        RETURN lkp.fn_fail(p_prefix || 'name_en_not_english', 'Write ' || who || 'English name in English letters.');
    END IF;
    IF NOT prg.fn_name_ok(p_ar) THEN RETURN lkp.fn_fail(p_prefix || 'name_ar_three_parts', 'The Arabic name needs at least 3 names.'); END IF;
    IF NOT prg.fn_name_ok(p_en) THEN RETURN lkp.fn_fail(p_prefix || 'name_en_three_parts', 'The English name needs at least 3 names.'); END IF;
    IF length(p_ar) > 150 OR length(p_en) > 150 THEN RETURN lkp.fn_fail('too_long', 'The name is too long.'); END IF;
    RETURN NULL;
END $$;

CREATE OR REPLACE FUNCTION prg.fn_clean_name(p text) RETURNS text
LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
    SELECT nullif(regexp_replace(btrim(coalesce(p, '')), '\s+', ' ', 'g'), '')
$$;

-- ---------- 3. which name to show: the language the website asked for ----------
CREATE OR REPLACE FUNCTION prg.fn_name_lang() RETURNS text
LANGUAGE plpgsql STABLE SET search_path = '' AS $$
DECLARE h text := nullif(current_setting('request.headers', true), '');
BEGIN
    IF h IS NULL THEN RETURN 'en'; END IF;
    RETURN CASE WHEN lower(left(coalesce(h::json ->> 'accept-language', ''), 2)) = 'ar' THEN 'ar' ELSE 'en' END;
EXCEPTION WHEN OTHERS THEN
    RETURN 'en';
END $$;

CREATE OR REPLACE FUNCTION prg.fn_person_name(p_full text, p_ar text, p_en text) RETURNS text
LANGUAGE sql STABLE SET search_path = '' AS $$
    SELECT CASE WHEN prg.fn_name_lang() = 'ar' THEN coalesce(p_ar, p_en, p_full) ELSE coalesce(p_en, p_ar, p_full) END
$$;
GRANT EXECUTE ON FUNCTION prg.fn_has_arabic(text), prg.fn_name_lang(), prg.fn_person_name(text, text, text) TO anon, authenticated;

-- ---------- 4. every view that shows a person's name now shows it in the screen's language ----------
-- (the same columns: only "alias.full_name" of prg.persons becomes prg.fn_person_name(...); checked by CREATE OR REPLACE)
DO $views$
DECLARE v record; def text; a text; n integer := 0;
BEGIN
    FOR v IN
        SELECT DISTINCT c.oid, c.oid::regclass::text AS name
        FROM pg_depend d JOIN pg_rewrite r ON r.oid = d.objid JOIN pg_class c ON c.oid = r.ev_class
        JOIN pg_attribute att ON att.attrelid = d.refobjid AND att.attnum = d.refobjsubid
        WHERE d.refobjid = 'prg.persons'::regclass AND att.attname = 'full_name' AND c.oid <> 'prg.persons'::regclass AND c.relkind = 'v'
    LOOP
        def := pg_get_viewdef(v.oid);
        FOR a IN SELECT DISTINCT m[1] FROM regexp_matches(def, 'prg\.persons\s+(\w+)', 'g') m LOOP
            -- a column on its own line keeps its name
            def := regexp_replace(def, '(\n\s+)' || a || '\.full_name(,?\n)',
                                  '\1prg.fn_person_name(' || a || '.full_name, ' || a || '.name_ar, ' || a || '.name_en) AS full_name\2', 'g');
            def := regexp_replace(def, '\m' || a || '\.full_name\M(?!, ' || a || '\.name_ar)',
                                  'prg.fn_person_name(' || a || '.full_name, ' || a || '.name_ar, ' || a || '.name_en)', 'g');
        END LOOP;
        EXECUTE format('CREATE OR REPLACE VIEW %s AS %s', v.name, def);
        n := n + 1;
    END LOOP;
    RAISE NOTICE 'person names: % views now follow the screen language', n;
END $views$;

-- the people list also gives both names (person page, search, Excel)
CREATE OR REPLACE VIEW prg.vw_person_directory AS
SELECT p.id AS person_id,
       p.person_code,
       prg.fn_person_name(p.full_name, p.name_ar, p.name_en) AS full_name,
       CASE WHEN p.is_dependent THEN 'Dependent'::text ELSE 'Adult'::text END AS person_type,
       p.is_dependent,
       p.guardian_person_id,
       g.person_code AS guardian_code,
       prg.fn_person_name(g.full_name, g.name_ar, g.name_en) AS guardian_name,
       coalesce(p.mobile_e164, g.mobile_e164) AS contact_mobile,
       p.email,
       p.birth_date,
       lkp.fn_age_years(p.birth_date, lkp.fn_today()) AS age_years,
       p.gender,
       p.is_active,
       p.created_at,
       p.name_ar,
       p.name_en
FROM prg.persons p
LEFT JOIN prg.persons g ON g.id = p.guardian_person_id;

CREATE OR REPLACE VIEW api.person_directory AS
SELECT * FROM prg.vw_person_directory WHERE (SELECT sst.fn_i_can_any(ARRAY['Service', 'Counselling', 'Manager']));

-- ---------- 5. the person rules get the two names ----------
DROP FUNCTION api.person_create(text, text, boolean, integer, text, text, date, text, text);
DROP FUNCTION api.person_update(integer, text, text, text, text, date, text, text, text, boolean);
DROP FUNCTION prg.create_person(text, text, boolean, integer, text, text, date, text, text, integer);
DROP FUNCTION prg.update_person(integer, text, text, text, text, date, text, text, text, boolean, integer);

CREATE OR REPLACE FUNCTION prg.create_person(
    p_full_name          text    DEFAULT NULL,     -- old paths only (one name); the website sends p_name_ar + p_name_en
    p_mobile             text    DEFAULT NULL,
    p_is_dependent       boolean DEFAULT false,
    p_guardian_person_id integer DEFAULT NULL,
    p_email              text    DEFAULT NULL,
    p_national_id        text    DEFAULT NULL,
    p_birth_date         date    DEFAULT NULL,
    p_gender             text    DEFAULT NULL,
    p_address            text    DEFAULT NULL,
    p_name_ar            text    DEFAULT NULL,
    p_name_en            text    DEFAULT NULL,
    p_by                 integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_mob text; v_id integer; v_code text; v_chk jsonb;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Any') THEN RETURN lkp.fn_fail('sign_in_again', 'Please sign in again (unknown or disabled user).'); END IF;
    p_name_ar := prg.fn_clean_name(p_name_ar);
    p_name_en := prg.fn_clean_name(p_name_en);
    IF p_name_ar IS NOT NULL OR p_name_en IS NOT NULL THEN
        v_chk := prg.fn_names_check(p_name_ar, p_name_en);
        IF v_chk IS NOT NULL THEN RETURN v_chk; END IF;
        p_full_name := p_name_en;
    END IF;
    p_full_name    := coalesce(prg.fn_clean_name(p_full_name), '');
    p_is_dependent := coalesce(p_is_dependent, false);
    p_national_id  := nullif(btrim(p_national_id), '');
    IF p_full_name = '' THEN RETURN lkp.fn_fail('name_required', 'Full name is required.'); END IF;
    IF NOT prg.fn_name_ok(p_full_name) THEN
        RETURN lkp.fn_fail('name_three_parts', 'Please write the full name: at least 3 names (first, father, grandfather).');
    END IF;
    IF p_birth_date IS NULL THEN RETURN lkp.fn_fail('birth_date_required', 'Birth date is required.'); END IF;
    IF p_birth_date > lkp.fn_today() THEN RETURN lkp.fn_fail('birth_date_invalid', 'The birth date cannot be in the future.'); END IF;
    IF prg.fn_gender(p_gender) IS NULL THEN RETURN lkp.fn_fail('gender_required', 'Please choose the gender.'); END IF;

    IF NOT p_is_dependent THEN
        v_mob := prg.fn_normalize_mobile(p_mobile);
        IF v_mob IS NULL THEN RETURN lkp.fn_fail('mobile_required', 'A valid mobile number is required for an adult.'); END IF;
        SELECT id, person_code INTO v_id, v_code FROM prg.persons WHERE mobile_e164 = v_mob AND NOT is_dependent;
        IF v_id IS NOT NULL THEN
            RETURN lkp.fn_ok('Person already exists (matched by mobile number).',
                             jsonb_build_object('person_id', v_id, 'person_code', v_code, 'is_new', false));
        END IF;
    ELSE
        IF p_guardian_person_id IS NULL OR NOT EXISTS (SELECT 1 FROM prg.persons WHERE id = p_guardian_person_id AND NOT is_dependent AND is_active) THEN
            RETURN lkp.fn_fail('guardian_required', 'A child / baby needs an active adult guardian.');
        END IF;
        SELECT id, person_code INTO v_id, v_code FROM prg.persons
        WHERE is_dependent AND guardian_person_id = p_guardian_person_id AND birth_date = p_birth_date
          AND (full_name = p_full_name OR (p_name_ar IS NOT NULL AND name_ar = p_name_ar));
        IF v_id IS NOT NULL THEN
            RETURN lkp.fn_ok('Child already exists under this guardian.',
                             jsonb_build_object('person_id', v_id, 'person_code', v_code, 'is_new', false));
        END IF;
    END IF;

    IF p_national_id IS NOT NULL AND EXISTS (SELECT 1 FROM prg.persons WHERE national_id = p_national_id) THEN
        RETURN lkp.fn_fail('national_id_taken', 'Another person already has this national ID.');
    END IF;

    BEGIN
        v_code := 'P-' || lpad(lkp.fn_next_number('PERSON')::text, 6, '0');
        INSERT INTO prg.persons (person_code, full_name, name_ar, name_en, is_dependent, guardian_person_id, mobile_e164, email, national_id,
                                 birth_date, gender, address, created_by_id)
        VALUES (v_code, p_full_name, p_name_ar, p_name_en, p_is_dependent, CASE WHEN p_is_dependent THEN p_guardian_person_id END,
                CASE WHEN NOT p_is_dependent THEN v_mob END, nullif(btrim(p_email), ''), p_national_id,
                p_birth_date, prg.fn_gender(p_gender), nullif(btrim(p_address), ''), p_by)
        RETURNING id INTO v_id;
        INSERT INTO prg.person_roles (person_id, role_id, created_by_id)
        SELECT v_id, id, p_by FROM lkp.person_roles WHERE role_name = 'Member';
    EXCEPTION WHEN unique_violation THEN
        SELECT id, person_code INTO v_id, v_code FROM prg.persons WHERE mobile_e164 = v_mob AND NOT is_dependent;
        IF v_id IS NOT NULL THEN
            RETURN lkp.fn_ok('Person already exists (matched by mobile number).',
                             jsonb_build_object('person_id', v_id, 'person_code', v_code, 'is_new', false));
        END IF;
        RETURN lkp.fn_fail_from_error(SQLSTATE, SQLERRM);
    END;

    RETURN lkp.fn_ok('Person created. Code: ' || v_code, jsonb_build_object('person_id', v_id, 'person_code', v_code, 'is_new', true));
END $$;

CREATE OR REPLACE FUNCTION prg.update_person(
    p_person_id   integer,
    p_full_name   text    DEFAULT NULL,       -- old paths only
    p_mobile      text    DEFAULT NULL,
    p_email       text    DEFAULT NULL,
    p_national_id text    DEFAULT NULL,
    p_birth_date  date    DEFAULT NULL,
    p_gender      text    DEFAULT NULL,
    p_address     text    DEFAULT NULL,
    p_notes       text    DEFAULT NULL,
    p_is_active   boolean DEFAULT NULL,
    p_name_ar     text    DEFAULT NULL,
    p_name_en     text    DEFAULT NULL,
    p_by          integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_dep boolean; v_mob text; v_old record; v_chk jsonb;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Any') THEN RETURN lkp.fn_fail('sign_in_again', 'Please sign in again (unknown or disabled user).'); END IF;
    SELECT is_dependent INTO v_dep FROM prg.persons WHERE id = p_person_id;
    IF v_dep IS NULL THEN RETURN lkp.fn_fail('person_not_found', 'Person not found.'); END IF;
    p_full_name := prg.fn_clean_name(p_full_name);
    p_name_ar   := prg.fn_clean_name(p_name_ar);
    p_name_en   := prg.fn_clean_name(p_name_en);
    IF p_full_name IS NOT NULL AND NOT prg.fn_name_ok(p_full_name) THEN
        RETURN lkp.fn_fail('name_three_parts', 'Please write the full name: at least 3 names (first, father, grandfather).');
    END IF;
    IF p_birth_date > lkp.fn_today() THEN RETURN lkp.fn_fail('birth_date_invalid', 'The birth date cannot be in the future.'); END IF;
    IF nullif(btrim(p_mobile), '') IS NOT NULL AND v_dep THEN
        RETURN lkp.fn_fail('child_no_mobile', 'A child / baby has no own mobile number (the guardian''s is used).');
    END IF;
    -- when the personal details are edited, the record must end up complete (old records are completed at their next edit)
    IF coalesce(p_full_name, p_name_ar, p_name_en, p_mobile, p_email, p_national_id, p_gender, p_address) IS NOT NULL OR p_birth_date IS NOT NULL THEN
        SELECT full_name, name_ar, name_en, birth_date, gender INTO v_old FROM prg.persons WHERE id = p_person_id;
        IF p_name_ar IS NOT NULL OR p_name_en IS NOT NULL THEN   -- the website sends both names: both must be right
            v_chk := prg.fn_names_check(coalesce(p_name_ar, v_old.name_ar), coalesce(p_name_en, v_old.name_en));
            IF v_chk IS NOT NULL THEN RETURN v_chk; END IF;
        END IF;
        IF coalesce(p_birth_date, v_old.birth_date) IS NULL THEN RETURN lkp.fn_fail('birth_date_required', 'Birth date is required.'); END IF;
        IF coalesce(prg.fn_gender(p_gender), v_old.gender) IS NULL THEN RETURN lkp.fn_fail('gender_required', 'Please choose the gender.'); END IF;
    END IF;
    p_national_id := nullif(btrim(p_national_id), '');
    IF nullif(btrim(p_mobile), '') IS NOT NULL THEN
        IF v_dep THEN RETURN lkp.fn_fail('child_no_mobile', 'A child / baby has no own mobile number (the guardian''s is used).'); END IF;
        v_mob := prg.fn_normalize_mobile(p_mobile);
        IF v_mob IS NULL THEN RETURN lkp.fn_fail('mobile_invalid', 'The mobile number is not valid.'); END IF;
        IF EXISTS (SELECT 1 FROM prg.persons WHERE mobile_e164 = v_mob AND id <> p_person_id) THEN
            RETURN lkp.fn_fail('mobile_taken', 'Another person already has this mobile number.');
        END IF;
    END IF;
    IF p_national_id IS NOT NULL AND EXISTS (SELECT 1 FROM prg.persons WHERE national_id = p_national_id AND id <> p_person_id) THEN
        RETURN lkp.fn_fail('national_id_taken', 'Another person already has this national ID.');
    END IF;

    -- one UPDATE (one history entry). The names trigger keeps full_name in step (an old path writing only full_name still works).
    UPDATE prg.persons
       SET name_ar        = coalesce(p_name_ar, name_ar),
           name_en        = coalesce(p_name_en, name_en),
           full_name      = coalesce(p_full_name, full_name),
           mobile_e164    = coalesce(v_mob, mobile_e164),
           email          = coalesce(nullif(btrim(p_email), ''), email),
           national_id    = coalesce(p_national_id, national_id),
           birth_date     = coalesce(p_birth_date, birth_date),
           gender         = coalesce(prg.fn_gender(p_gender), gender),
           address        = coalesce(p_address, address),
           notes          = coalesce(p_notes, notes),
           is_active      = coalesce(p_is_active, is_active),
           modified_by_id = p_by
     WHERE id = p_person_id;
    RETURN lkp.fn_ok('Person updated.');
EXCEPTION WHEN unique_violation OR check_violation THEN
    RETURN lkp.fn_fail_from_error(SQLSTATE, SQLERRM);
END $$;

SELECT lkp.make_api_wrapper('person_create');
SELECT lkp.make_api_wrapper('person_update');

-- rules that call create_person with p_by in 10th place: name it (the new name parameters come before p_by)
DO $fix$
DECLARE f text; src text; new_src text;
BEGIN
    -- (the courses' own cns.create_counsellor is not ported: counsellors are the centre's therapists)
    FOREACH f IN ARRAY ARRAY['stg.process_form_submission(integer)'] LOOP
        src := pg_get_functiondef(f::regprocedure);
        new_src := replace(src, 'p_gender, NULL, p_by)', 'p_gender, NULL, p_by => p_by)');
        new_src := replace(new_src, 'f.applicant_address, v_sys)',
                           'f.applicant_address, p_name_ar => f.applicant_name_ar, p_name_en => f.applicant_name_en, p_by => v_sys)');
        new_src := replace(new_src, 'f.participant_gender, NULL, v_sys)',
                           'f.participant_gender, NULL, p_name_ar => f.participant_name_ar, p_name_en => f.participant_name_en, p_by => v_sys)');
        IF new_src = src THEN RAISE EXCEPTION 'person names: could not update %', f; END IF;
        IF f LIKE 'stg.%' THEN
            -- the new form columns must exist before the function is checked
            ALTER TABLE stg.form_submissions
                ADD COLUMN IF NOT EXISTS applicant_name_ar   text,
                ADD COLUMN IF NOT EXISTS applicant_name_en   text,
                ADD COLUMN IF NOT EXISTS participant_name_ar text,
                ADD COLUMN IF NOT EXISTS participant_name_en text;
        END IF;
        EXECUTE new_src;
    END LOOP;
END $fix$;

-- ---------- 6. the public course site asks both names ----------
DROP FUNCTION api.server_course_apply(text, integer, text, text, text, text, date, text, text, boolean, text, date, text, jsonb);
DROP FUNCTION stg.receive_course_application(text, integer, text, text, text, text, date, text, text, boolean, text, date, text, jsonb);

CREATE OR REPLACE FUNCTION stg.receive_course_application(
    p_response_id              text,
    p_round_id                 integer,
    p_client_code              text    DEFAULT NULL,   -- returning client: Client ID + mobile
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
    p_answers                  jsonb   DEFAULT NULL,
    p_applicant_name_ar        text    DEFAULT NULL,   -- new client: the ARABIC name
    p_participant_name_ar      text    DEFAULT NULL)   -- the child's ARABIC name
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_id integer; v_mob text; v_content integer; v_chk jsonb; p record; s record; v_label text;
BEGIN
    p_response_id := nullif(btrim(p_response_id), '');
    p_client_code := upper(nullif(btrim(p_client_code), ''));
    p_participant_is_dependent := coalesce(p_participant_is_dependent, false);
    IF p_response_id IS NULL OR length(p_response_id) > 100 THEN RETURN lkp.fn_fail('response_id_required', 'Please reload the page and try again.'); END IF;

    -- the same answer sent twice: give the same reply again
    SELECT * INTO s FROM stg.form_submissions WHERE form_id = 'site' AND response_id = p_response_id;
    IF s.id IS NOT NULL THEN
        RETURN lkp.fn_ok('Thank you, we received your request.', jsonb_build_object('submission_id', s.id,
               'client_code', CASE WHEN s.applicant_is_new THEN (SELECT person_code FROM prg.persons WHERE id = s.applicant_person_id) END));
    END IF;

    v_content := stg.fn_site_round_open(p_round_id);
    IF v_content IS NULL THEN RETURN lkp.fn_fail('round_closed', 'This course is not open for requests any more.'); END IF;
    v_mob := prg.fn_normalize_mobile(p_applicant_mobile);
    IF v_mob IS NULL THEN RETURN lkp.fn_fail('mobile_invalid', 'Please write a correct mobile number.'); END IF;

    IF p_client_code IS NOT NULL THEN
        -- returning client: the Client ID and the mobile must belong to the same person (no hint which one is wrong)
        SELECT id, full_name, name_ar, mobile_e164 INTO p FROM prg.persons WHERE person_code = p_client_code AND NOT is_dependent AND is_active;
        IF p.id IS NULL OR p.mobile_e164 IS DISTINCT FROM v_mob THEN
            RETURN lkp.fn_fail('client_not_found', 'The Client ID and the mobile number do not match our records.');
        END IF;
        p_applicant_name := p.full_name;
        p_applicant_name_ar := p.name_ar;
    ELSE
        p_applicant_name    := prg.fn_clean_name(p_applicant_name);
        p_applicant_name_ar := prg.fn_clean_name(p_applicant_name_ar);
        v_chk := prg.fn_names_check(p_applicant_name_ar, p_applicant_name);
        IF v_chk IS NOT NULL THEN RETURN v_chk; END IF;
        IF p_applicant_birth_date IS NULL THEN RETURN lkp.fn_fail('birth_date_required', 'Please write your birth date.'); END IF;
        IF prg.fn_gender(p_applicant_gender) IS NULL THEN RETURN lkp.fn_fail('gender_required', 'Please choose your gender.'); END IF;
        IF p_applicant_email IS NOT NULL AND btrim(p_applicant_email) <> '' AND btrim(p_applicant_email) !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN
            RETURN lkp.fn_fail('email_invalid', 'The e-mail address is not valid.');
        END IF;
        IF p_applicant_birth_date > lkp.fn_today() THEN RETURN lkp.fn_fail('birth_date_invalid', 'The birth date cannot be in the future.'); END IF;
        IF length(coalesce(p_applicant_address, '')) > 300 OR length(coalesce(p_applicant_email, '')) > 150 THEN
            RETURN lkp.fn_fail('too_long', 'Some answers are too long.');
        END IF;
    END IF;
    IF p_participant_is_dependent THEN
        p_participant_name    := prg.fn_clean_name(p_participant_name);
        p_participant_name_ar := prg.fn_clean_name(p_participant_name_ar);
        v_chk := prg.fn_names_check(p_participant_name_ar, p_participant_name, 'child_');
        IF v_chk IS NOT NULL THEN RETURN v_chk; END IF;
        IF p_participant_birth_date IS NULL OR prg.fn_gender(p_participant_gender) IS NULL THEN
            RETURN lkp.fn_fail('child_details_required', 'Please write the child''s birth date and gender.');
        END IF;
        IF p_participant_birth_date > lkp.fn_today() THEN RETURN lkp.fn_fail('birth_date_invalid', 'The birth date cannot be in the future.'); END IF;
    END IF;

    v_chk := stg.fn_check_answers(v_content, p_answers);
    IF NOT (v_chk ->> 'ok')::boolean THEN RETURN v_chk; END IF;

    -- flood protection (same settings as the old form)
    IF (SELECT count(*) FROM stg.form_submissions WHERE received_at > lkp.fn_now() - interval '1 hour')
       >= lkp.fn_setting_int('FormMaxPerHour', 300) THEN
        RETURN lkp.fn_fail('busy', 'We receive many requests right now. Please try again later.');
    END IF;
    IF (SELECT count(*) FROM stg.form_submissions
        WHERE received_at > lkp.fn_now() - interval '1 hour' AND prg.fn_normalize_mobile(applicant_mobile) = v_mob)
       >= lkp.fn_setting_int('FormMaxPerMobilePerHour', 3) THEN
        RETURN lkp.fn_fail('too_many', 'You already sent several requests. We will contact you soon.');
    END IF;

    SELECT coalesce(r.form_choice_label, c.content_name || ' - ' || r.round_number) INTO v_label
    FROM prg.rounds r JOIN prg.content c ON c.id = r.content_id WHERE r.id = p_round_id;

    -- save FIRST, then process (a processing failure never loses the answer)
    INSERT INTO stg.form_submissions (form_id, response_id, service_choice, round_id, submitted_at, client_code, answers,
                                      applicant_name, applicant_name_ar, applicant_name_en, applicant_mobile, applicant_email,
                                      applicant_birth_date, applicant_gender, applicant_address,
                                      participant_is_dependent, participant_name, participant_name_ar, participant_name_en,
                                      participant_birth_date, participant_gender)
    VALUES ('site', p_response_id, v_label, p_round_id, lkp.fn_now(), p_client_code, v_chk -> 'answers',
            p_applicant_name,
            CASE WHEN p_client_code IS NULL THEN p_applicant_name_ar END, CASE WHEN p_client_code IS NULL THEN p_applicant_name END,
            btrim(p_applicant_mobile),
            CASE WHEN p_client_code IS NULL THEN nullif(btrim(p_applicant_email), '') END,
            CASE WHEN p_client_code IS NULL THEN p_applicant_birth_date END,
            CASE WHEN p_client_code IS NULL THEN nullif(btrim(p_applicant_gender), '') END,
            CASE WHEN p_client_code IS NULL THEN nullif(btrim(p_applicant_address), '') END,
            p_participant_is_dependent,
            CASE WHEN p_participant_is_dependent THEN p_participant_name END,
            CASE WHEN p_participant_is_dependent THEN p_participant_name_ar END,
            CASE WHEN p_participant_is_dependent THEN p_participant_name END,
            CASE WHEN p_participant_is_dependent THEN p_participant_birth_date END,
            CASE WHEN p_participant_is_dependent THEN nullif(btrim(p_participant_gender), '') END)
    ON CONFLICT (form_id, response_id) DO NOTHING
    RETURNING id INTO v_id;
    IF v_id IS NULL THEN
        SELECT id INTO v_id FROM stg.form_submissions WHERE form_id = 'site' AND response_id = p_response_id;
        RETURN lkp.fn_ok('Thank you, we received your request.', jsonb_build_object('submission_id', v_id));
    END IF;

    PERFORM stg.process_form_submission(v_id);
    SELECT * INTO s FROM stg.form_submissions WHERE id = v_id;
    -- the Client ID is given ONLY to a person created now (an existing mobile never reveals anyone's ID)
    RETURN lkp.fn_ok('Thank you, we received your request.', jsonb_build_object(
        'submission_id', v_id,
        'client_code', CASE WHEN s.applicant_is_new THEN (SELECT person_code FROM prg.persons WHERE id = s.applicant_person_id) END,
        'known_client', p_client_code IS NULL AND s.applicant_is_new IS FALSE AND s.processing_status = 'Processed'));
END $$;

CREATE OR REPLACE FUNCTION api.server_course_apply(
    p_response_id              text,
    p_round_id                 integer,
    p_client_code              text    DEFAULT NULL,
    p_applicant_name           text    DEFAULT NULL,
    p_applicant_mobile         text    DEFAULT NULL,
    p_applicant_email          text    DEFAULT NULL,
    p_applicant_birth_date     date    DEFAULT NULL,
    p_applicant_gender         text    DEFAULT NULL,
    p_applicant_address        text    DEFAULT NULL,
    p_participant_is_dependent boolean DEFAULT false,
    p_participant_name         text    DEFAULT NULL,
    p_participant_birth_date   date    DEFAULT NULL,
    p_participant_gender       text    DEFAULT NULL,
    p_answers                  jsonb   DEFAULT NULL,
    p_applicant_name_ar        text    DEFAULT NULL,
    p_participant_name_ar      text    DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
    RETURN stg.receive_course_application(p_response_id, p_round_id, p_client_code, p_applicant_name, p_applicant_mobile, p_applicant_email,
                                          p_applicant_birth_date, p_applicant_gender, p_applicant_address, p_participant_is_dependent,
                                          p_participant_name, p_participant_birth_date, p_participant_gender, p_answers,
                                          p_applicant_name_ar, p_participant_name_ar);
EXCEPTION WHEN OTHERS THEN
    RETURN lkp.fn_fail('error', 'Sorry, something went wrong. Please try again.');
END $$;
REVOKE ALL ON FUNCTION api.server_course_apply(text, integer, text, text, text, text, date, text, text, boolean, text, date, text, jsonb, text, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION api.server_course_apply(text, integer, text, text, text, text, date, text, text, boolean, text, date, text, jsonb, text, text) TO service_role;
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261226002300_merge_36_person_names_fix.sql
-- =====================================================================================
begin;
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
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261226002400_merge_37_mobile_strict.sql
-- =====================================================================================
begin;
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
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261226002500_merge_38_staff_permissions.sql
-- =====================================================================================
begin;
-- =====================================================================================================
-- SUPPORT SERVICE + COUNSELLING  |  migration 22: permissions per receptionist (Managers -> Permissions)
--   A manager gives each receptionist (Service user) any of three permissions:
--     1. Edit course pages      - the text, images and form questions of the public course pages
--     2. Publish course pages   - show / hide a course on the public site
--     3. Add / edit courses     - courses and their rounds (before: managers only)
--   Managers can always do all three. Instructors keep their own right on the courses they lead.
--   Start: NOBODY has them (before this, every receptionist could edit and publish every course page).
--   Every change is kept by the existing history of sst.support_team (who, when, old -> new).
-- =====================================================================================================

-- ---------- 1. the three permissions ----------
ALTER TABLE sst.support_team
    ADD COLUMN can_edit_course_pages    boolean NOT NULL DEFAULT false,
    ADD COLUMN can_publish_course_pages boolean NOT NULL DEFAULT false,
    ADD COLUMN can_manage_courses       boolean NOT NULL DEFAULT false;

-- ---------- 2. access check: 4 new names ----------
CREATE OR REPLACE FUNCTION sst.fn_has_access(p_staff_id integer, p_app text) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
    SELECT coalesce((
        SELECT CASE p_app
                   WHEN 'Any'         THEN true
                   WHEN 'Service'     THEN s.can_use_service_app
                   WHEN 'Counselling' THEN s.can_use_counselling_app
                   WHEN 'Manager'     THEN s.user_level_id = 1 AND NOT s.is_system_account
                   WHEN 'Instructor'  THEN s.person_id IS NOT NULL AND EXISTS (
                                               SELECT 1 FROM prg.person_roles pr JOIN lkp.person_roles lr ON lr.id = pr.role_id
                                               WHERE pr.person_id = s.person_id AND lr.role_name = 'Instructor')
                   -- sign-in to the course pages part (unchanged: the page lists then show only what is allowed)
                   WHEN 'CourseSite'  THEN s.can_use_service_app OR (s.user_level_id = 1 AND NOT s.is_system_account)
                                           OR (s.person_id IS NOT NULL AND EXISTS (
                                               SELECT 1 FROM prg.person_roles pr JOIN lkp.person_roles lr ON lr.id = pr.role_id
                                               WHERE pr.person_id = s.person_id AND lr.role_name = 'Instructor'))
                   -- the permissions given on the Permissions page (managers: always)
                   WHEN 'PagesEdit'     THEN (s.user_level_id = 1 AND NOT s.is_system_account) OR (s.can_use_service_app AND s.can_edit_course_pages)
                   WHEN 'PagesPublish'  THEN (s.user_level_id = 1 AND NOT s.is_system_account) OR (s.can_use_service_app AND s.can_publish_course_pages)
                   WHEN 'CoursesManage' THEN (s.user_level_id = 1 AND NOT s.is_system_account) OR (s.can_use_service_app AND s.can_manage_courses)
                   -- course images: whoever may write some course page (instructors for their own courses)
                   WHEN 'PagesImages'   THEN (s.user_level_id = 1 AND NOT s.is_system_account) OR (s.can_use_service_app AND s.can_edit_course_pages)
                                             OR (s.person_id IS NOT NULL AND EXISTS (
                                                 SELECT 1 FROM prg.person_roles pr JOIN lkp.person_roles lr ON lr.id = pr.role_id
                                                 WHERE pr.person_id = s.person_id AND lr.role_name = 'Instructor'))
                   ELSE false END
        FROM sst.support_team s WHERE s.id = p_staff_id AND s.is_active), false)
$$;

-- the instructor who leads a round of this course
CREATE OR REPLACE FUNCTION prg.fn_leads_course(p_by integer, p_content_id integer) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
    SELECT sst.fn_has_access(p_by, 'Instructor') AND EXISTS (
               SELECT 1 FROM prg.rounds r JOIN sst.support_team s ON s.id = p_by
               WHERE r.content_id = p_content_id AND r.leader_person_id = s.person_id)
$$;
REVOKE ALL ON FUNCTION prg.fn_leads_course(integer, integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION prg.fn_leads_course(integer, integer) TO authenticated;

-- write the page / questions of this course
CREATE OR REPLACE FUNCTION prg.fn_can_edit_course(p_by integer, p_content_id integer) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
    SELECT sst.fn_has_access(p_by, 'PagesEdit') OR prg.fn_leads_course(p_by, p_content_id)
$$;

-- show / hide this course on the public site
CREATE OR REPLACE FUNCTION prg.fn_can_publish_course(p_by integer, p_content_id integer) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
    SELECT sst.fn_has_access(p_by, 'PagesPublish') OR prg.fn_leads_course(p_by, p_content_id)
$$;
REVOKE ALL ON FUNCTION prg.fn_can_publish_course(integer, integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION prg.fn_can_publish_course(integer, integer) TO authenticated;

-- ---------- 3. the rules follow the permissions ----------
DO $patch$
DECLARE
    v_def text; v_new text; f text;
BEGIN
    -- publishing needs the publish permission (not the edit one)
    v_def := pg_get_functiondef('prg.publish_course_page'::regproc);
    v_new := replace(v_def, 'IF NOT prg.fn_can_edit_course(p_by, p_content_id) THEN',
                            'IF NOT prg.fn_can_publish_course(p_by, p_content_id) THEN');
    IF v_new = v_def THEN RAISE EXCEPTION 'migration 22: publish_course_page check not found'; END IF;
    EXECUTE v_new;

    -- courses and rounds: "manager" becomes "manager or a receptionist with the permission"
    FOREACH f IN ARRAY ARRAY['prg.create_content', 'prg.update_content', 'prg.create_round', 'prg.update_round',
                             'prg.create_course_with_first_round'] LOOP
        v_def := pg_get_functiondef(f::regproc);
        v_new := replace(v_def, 'sst.fn_has_access(p_by, ''Manager'')', 'sst.fn_has_access(p_by, ''CoursesManage'')');
        IF v_new = v_def THEN RAISE EXCEPTION 'migration 22: manager check not found in %', f; END IF;
        EXECUTE v_new;
    END LOOP;

    -- choosing a round leader from all people makes them an instructor: allowed with the courses permission too
    v_def := pg_get_functiondef('prg.assign_role'::regproc);
    v_new := replace(v_def, 'IF NOT sst.fn_has_access(p_by, ''Manager'') THEN',
                            'IF NOT (sst.fn_has_access(p_by, ''Manager'') OR (p_role_name = ''Instructor'' AND sst.fn_has_access(p_by, ''CoursesManage''))) THEN');
    IF v_new = v_def THEN RAISE EXCEPTION 'migration 22: assign_role check not found'; END IF;
    EXECUTE v_new;
    -- (the price of a round that already has people stays a manager decision: prg.change_round_price is unchanged)
END $patch$;

-- the course images follow "edit course pages"
DO $storage$
BEGIN
    IF to_regclass('storage.objects') IS NULL THEN RETURN; END IF;
    DROP POLICY IF EXISTS course_images_insert ON storage.objects;
    DROP POLICY IF EXISTS course_images_update ON storage.objects;
    DROP POLICY IF EXISTS course_images_delete ON storage.objects;
    EXECUTE $p$CREATE POLICY course_images_insert ON storage.objects FOR INSERT TO authenticated
             WITH CHECK (bucket_id = 'course-images' AND sst.fn_i_can('PagesImages'))$p$;
    EXECUTE $p$CREATE POLICY course_images_update ON storage.objects FOR UPDATE TO authenticated
             USING (bucket_id = 'course-images' AND sst.fn_i_can('PagesImages'))$p$;
    EXECUTE $p$CREATE POLICY course_images_delete ON storage.objects FOR DELETE TO authenticated
             USING (bucket_id = 'course-images' AND sst.fn_i_can('PagesImages'))$p$;
END $storage$;

-- ---------- 4. the rule of the Permissions page ----------
CREATE OR REPLACE FUNCTION sst.set_staff_permissions(
    p_staff_id         integer,
    p_edit_pages       boolean,
    p_publish_pages    boolean,
    p_manage_courses   boolean,
    p_by               integer DEFAULT NULL
) RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE s record;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Manager') THEN RETURN lkp.fn_fail('manager_only', 'Only a manager can change permissions.'); END IF;
    SELECT * INTO s FROM sst.support_team WHERE id = p_staff_id AND NOT is_system_account FOR UPDATE;
    IF s.id IS NULL THEN RETURN lkp.fn_fail('user_not_found', 'User not found.'); END IF;
    IF s.user_level_id = 1 THEN RETURN lkp.fn_fail('manager_has_all', 'A manager already has every permission.'); END IF;
    IF NOT s.can_use_service_app AND (coalesce(p_edit_pages, false) OR coalesce(p_publish_pages, false) OR coalesce(p_manage_courses, false)) THEN
        RETURN lkp.fn_fail('needs_service_part', 'Give this user the Support Service part first.');
    END IF;
    UPDATE sst.support_team
       SET can_edit_course_pages    = coalesce(p_edit_pages, false),
           can_publish_course_pages = coalesce(p_publish_pages, false),
           can_manage_courses       = coalesce(p_manage_courses, false),
           modified_by_id           = p_by
     WHERE id = p_staff_id;
    RETURN lkp.fn_ok('Permissions saved.');
END $$;
REVOKE ALL ON FUNCTION sst.set_staff_permissions(integer, boolean, boolean, boolean, integer) FROM PUBLIC;

INSERT INTO lkp.api_map (api_name, rule_name) VALUES ('staff_permissions_set', 'sst.set_staff_permissions');
SELECT lkp.make_api_wrapper('staff_permissions_set');

-- ---------- 5. views ----------
-- the staff list (managers) shows the permissions
CREATE OR REPLACE VIEW sst.vw_staff_list AS
SELECT s.id AS staff_id, s.user_code, s.username, s.full_name, s.email, s.user_level_id, ul.level_name AS user_level,
       s.can_use_service_app, s.can_use_counselling_app, s.must_change_password, s.last_login_at, s.password_changed_at,
       s.join_date, s.last_working_date, s.is_system_account, s.is_active, s.person_id,
       s.can_edit_course_pages, s.can_publish_course_pages, s.can_manage_courses
FROM sst.support_team s JOIN lkp.user_levels ul ON ul.id = s.user_level_id;

CREATE OR REPLACE VIEW api.staff_list AS
SELECT staff_id, user_code, username, full_name, email, user_level_id, user_level, can_use_service_app, can_use_counselling_app,
       must_change_password, last_login_at, password_changed_at, join_date, last_working_date, is_system_account, is_active, person_id,
       can_edit_course_pages, can_publish_course_pages, can_manage_courses
FROM sst.vw_staff_list
WHERE NOT is_system_account AND (SELECT sst.fn_i_can('Manager'));

-- the signed-in user: what the menu may show
--   can_edit_pages  = may open the "Course pages" part at all (any of the permissions, or instructor)
CREATE OR REPLACE VIEW api.me AS
SELECT s.id AS staff_id, s.user_code, s.username, s.full_name, s.email, s.user_level_id, ul.level_name AS user_level, ul.name_ar AS user_level_ar,
       s.user_level_id = 1 AS is_manager, s.can_use_service_app, s.can_use_counselling_app, s.must_change_password, s.last_login_at,
       (sst.fn_i_can('PagesEdit') OR sst.fn_i_can('PagesPublish') OR sst.fn_i_can('CoursesManage') OR sst.fn_i_can('Instructor')) AS can_edit_pages,
       sst.fn_i_can('Instructor') AS is_instructor,
       sst.fn_i_can('PagesEdit') AS can_write_pages,
       sst.fn_i_can('PagesPublish') AS can_publish_pages,
       sst.fn_i_can('CoursesManage') AS can_manage_courses
FROM sst.support_team s JOIN lkp.user_levels ul ON ul.id = s.user_level_id
WHERE s.id = sst.fn_current_staff_id();

-- course pages: listed for whoever may write OR publish them; each row says which of the two
CREATE OR REPLACE VIEW api.course_pages AS
SELECT c.id AS content_id, c.content_name, c.content_code, c.segment_id, sg.segment_name, ct.type_name AS content_type, c.is_active,
       p.headline, p.summary, p.description, p.audience, p.cover_path, coalesce(p.gallery, '[]'::jsonb) AS gallery,
       coalesce(p.is_published, false) AS is_published, p.published_at, pb.full_name AS published_by,
       coalesce(p.has_draft_changes, false) AS has_draft_changes, p.modified_at, mb.full_name AS modified_by,
       (SELECT count(*) FROM prg.course_questions q WHERE q.content_id = c.id AND q.is_active) AS questions_count,
       prg.fn_can_edit_course(sst.fn_current_staff_id(), c.id) AS can_edit,
       prg.fn_can_publish_course(sst.fn_current_staff_id(), c.id) AS can_publish
FROM prg.content c
JOIN lkp.content_types ct ON ct.id = c.content_type_id
JOIN lkp.segment_types sg ON sg.id = c.segment_id
LEFT JOIN prg.course_pages p ON p.content_id = c.id
LEFT JOIN sst.support_team pb ON pb.id = p.published_by_id
LEFT JOIN sst.support_team mb ON mb.id = p.modified_by_id
WHERE prg.fn_can_edit_course(sst.fn_current_staff_id(), c.id) OR prg.fn_can_publish_course(sst.fn_current_staff_id(), c.id);

CREATE OR REPLACE VIEW api.course_questions AS
SELECT q.id AS question_id, q.content_id, q.sort_order, q.question_text, q.help_text, q.question_type, q.options, q.is_required, q.is_active, q.modified_at
FROM prg.course_questions q
WHERE prg.fn_can_edit_course(sst.fn_current_staff_id(), q.content_id) OR prg.fn_can_publish_course(sst.fn_current_staff_id(), q.content_id);
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261226002600_merge_39_permissions_split.sql
-- =====================================================================================
begin;
-- =====================================================================================================
-- SUPPORT SERVICE + COUNSELLING  |  migration 23: the permissions as three separate switches
--   1. Add / edit courses            (can_manage_courses)   - a new course also gets its first round
--   2. Add / edit rounds             (can_manage_rounds)    - NEW: before, part of "courses"
--   3. Edit & publish course pages   (can_edit_course_pages + can_publish_course_pages, always set together)
--   Every switch starts OFF. Whoever already had "courses" keeps rounds too (nothing taken away silently).
-- =====================================================================================================

ALTER TABLE sst.support_team ADD COLUMN can_manage_rounds boolean NOT NULL DEFAULT false;
UPDATE sst.support_team SET can_manage_rounds = true WHERE can_manage_courses;
UPDATE sst.support_team
   SET can_edit_course_pages = true, can_publish_course_pages = true
 WHERE can_edit_course_pages <> can_publish_course_pages;   -- the two are one switch now

-- ---------- access check: + RoundsManage ----------
CREATE OR REPLACE FUNCTION sst.fn_has_access(p_staff_id integer, p_app text) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
    SELECT coalesce((
        SELECT CASE p_app
                   WHEN 'Any'         THEN true
                   WHEN 'Service'     THEN s.can_use_service_app
                   WHEN 'Counselling' THEN s.can_use_counselling_app
                   WHEN 'Manager'     THEN s.user_level_id = 1 AND NOT s.is_system_account
                   WHEN 'Instructor'  THEN s.person_id IS NOT NULL AND EXISTS (
                                               SELECT 1 FROM prg.person_roles pr JOIN lkp.person_roles lr ON lr.id = pr.role_id
                                               WHERE pr.person_id = s.person_id AND lr.role_name = 'Instructor')
                   WHEN 'CourseSite'  THEN s.can_use_service_app OR (s.user_level_id = 1 AND NOT s.is_system_account)
                                           OR (s.person_id IS NOT NULL AND EXISTS (
                                               SELECT 1 FROM prg.person_roles pr JOIN lkp.person_roles lr ON lr.id = pr.role_id
                                               WHERE pr.person_id = s.person_id AND lr.role_name = 'Instructor'))
                   WHEN 'PagesEdit'     THEN (s.user_level_id = 1 AND NOT s.is_system_account) OR (s.can_use_service_app AND s.can_edit_course_pages)
                   WHEN 'PagesPublish'  THEN (s.user_level_id = 1 AND NOT s.is_system_account) OR (s.can_use_service_app AND s.can_publish_course_pages)
                   WHEN 'CoursesManage' THEN (s.user_level_id = 1 AND NOT s.is_system_account) OR (s.can_use_service_app AND s.can_manage_courses)
                   WHEN 'RoundsManage'  THEN (s.user_level_id = 1 AND NOT s.is_system_account) OR (s.can_use_service_app AND s.can_manage_rounds)
                   WHEN 'PagesImages'   THEN (s.user_level_id = 1 AND NOT s.is_system_account) OR (s.can_use_service_app AND s.can_edit_course_pages)
                                             OR (s.person_id IS NOT NULL AND EXISTS (
                                                 SELECT 1 FROM prg.person_roles pr JOIN lkp.person_roles lr ON lr.id = pr.role_id
                                                 WHERE pr.person_id = s.person_id AND lr.role_name = 'Instructor'))
                   ELSE false END
        FROM sst.support_team s WHERE s.id = p_staff_id AND s.is_active), false)
$$;

-- ---------- the round rules follow "rounds" ----------
DO $patch$
DECLARE v_def text; v_new text; f text;
BEGIN
    -- adding / changing a round: the rounds permission
    --   (exception: the FIRST round made together with a new course belongs to "add course")
    FOREACH f IN ARRAY ARRAY['prg.create_round', 'prg.update_round'] LOOP
        v_def := pg_get_functiondef(f::regproc);
        v_new := replace(v_def, 'sst.fn_has_access(p_by, ''CoursesManage'')',
                         CASE f WHEN 'prg.create_round'
                              THEN '(sst.fn_has_access(p_by, ''RoundsManage'') OR (current_setting(''prg.first_round'', true) = ''on'' AND sst.fn_has_access(p_by, ''CoursesManage'')))'
                              ELSE 'sst.fn_has_access(p_by, ''RoundsManage'')' END);
        IF v_new = v_def THEN RAISE EXCEPTION 'migration 23: courses check not found in %', f; END IF;
        EXECUTE v_new;
    END LOOP;

    -- the new course + its first round: mark the first round for create_round, then clear the mark
    v_def := pg_get_functiondef('prg.create_course_with_first_round'::regproc);
    v_new := replace(v_def,
        'r := prg.create_round((c ->> ''content_id'')::integer,',
        'PERFORM set_config(''prg.first_round'', ''on'', true);
        r := prg.create_round((c ->> ''content_id'')::integer,');
    v_new := replace(v_new,
        '        IF NOT (r ->> ''ok'')::boolean THEN
            RAISE EXCEPTION',
        '        PERFORM set_config(''prg.first_round'', '''', true);
        IF NOT (r ->> ''ok'')::boolean THEN
            RAISE EXCEPTION');
    IF v_new = v_def OR position('prg.first_round'', '''', true)' IN v_new) = 0 THEN
        RAISE EXCEPTION 'migration 23: create_course_with_first_round not patched';
    END IF;
    EXECUTE v_new;

    -- choosing a round leader from all people (gives the Instructor role): the rounds permission
    v_def := pg_get_functiondef('prg.assign_role'::regproc);
    v_new := replace(v_def, 'sst.fn_has_access(p_by, ''CoursesManage'')', 'sst.fn_has_access(p_by, ''RoundsManage'')');
    IF v_new = v_def THEN RAISE EXCEPTION 'migration 23: assign_role check not found'; END IF;
    EXECUTE v_new;
END $patch$;

-- ---------- the rule of the Permissions page: three switches ----------
DROP FUNCTION api.staff_permissions_set(integer, boolean, boolean, boolean);
DROP FUNCTION sst.set_staff_permissions(integer, boolean, boolean, boolean, integer);

CREATE OR REPLACE FUNCTION sst.set_staff_permissions(
    p_staff_id       integer,
    p_manage_courses boolean,
    p_manage_rounds  boolean,
    p_course_pages   boolean,          -- edit AND publish course pages
    p_by             integer DEFAULT NULL
) RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE s record;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Manager') THEN RETURN lkp.fn_fail('manager_only', 'Only a manager can change permissions.'); END IF;
    SELECT * INTO s FROM sst.support_team WHERE id = p_staff_id AND NOT is_system_account FOR UPDATE;
    IF s.id IS NULL THEN RETURN lkp.fn_fail('user_not_found', 'User not found.'); END IF;
    IF s.user_level_id = 1 THEN RETURN lkp.fn_fail('manager_has_all', 'A manager already has every permission.'); END IF;
    IF NOT s.can_use_service_app AND (coalesce(p_manage_courses, false) OR coalesce(p_manage_rounds, false) OR coalesce(p_course_pages, false)) THEN
        RETURN lkp.fn_fail('needs_service_part', 'Give this user the Support Service part first.');
    END IF;
    UPDATE sst.support_team
       SET can_manage_courses       = coalesce(p_manage_courses, false),
           can_manage_rounds        = coalesce(p_manage_rounds, false),
           can_edit_course_pages    = coalesce(p_course_pages, false),
           can_publish_course_pages = coalesce(p_course_pages, false),
           modified_by_id           = p_by
     WHERE id = p_staff_id;
    RETURN lkp.fn_ok('Permissions saved.');
END $$;
REVOKE ALL ON FUNCTION sst.set_staff_permissions(integer, boolean, boolean, boolean, integer) FROM PUBLIC;
SELECT lkp.make_api_wrapper('staff_permissions_set');

-- ---------- views: + can_manage_rounds ----------
CREATE OR REPLACE VIEW sst.vw_staff_list AS
SELECT s.id AS staff_id, s.user_code, s.username, s.full_name, s.email, s.user_level_id, ul.level_name AS user_level,
       s.can_use_service_app, s.can_use_counselling_app, s.must_change_password, s.last_login_at, s.password_changed_at,
       s.join_date, s.last_working_date, s.is_system_account, s.is_active, s.person_id,
       s.can_edit_course_pages, s.can_publish_course_pages, s.can_manage_courses, s.can_manage_rounds
FROM sst.support_team s JOIN lkp.user_levels ul ON ul.id = s.user_level_id;

CREATE OR REPLACE VIEW api.staff_list AS
SELECT staff_id, user_code, username, full_name, email, user_level_id, user_level, can_use_service_app, can_use_counselling_app,
       must_change_password, last_login_at, password_changed_at, join_date, last_working_date, is_system_account, is_active, person_id,
       can_edit_course_pages, can_publish_course_pages, can_manage_courses, can_manage_rounds
FROM sst.vw_staff_list
WHERE NOT is_system_account AND (SELECT sst.fn_i_can('Manager'));

CREATE OR REPLACE VIEW api.me AS
SELECT s.id AS staff_id, s.user_code, s.username, s.full_name, s.email, s.user_level_id, ul.level_name AS user_level, ul.name_ar AS user_level_ar,
       s.user_level_id = 1 AS is_manager, s.can_use_service_app, s.can_use_counselling_app, s.must_change_password, s.last_login_at,
       (sst.fn_i_can('PagesEdit') OR sst.fn_i_can('PagesPublish') OR sst.fn_i_can('CoursesManage') OR sst.fn_i_can('RoundsManage')
        OR sst.fn_i_can('Instructor')) AS can_edit_pages,
       sst.fn_i_can('Instructor') AS is_instructor,
       sst.fn_i_can('PagesEdit') AS can_write_pages,
       sst.fn_i_can('PagesPublish') AS can_publish_pages,
       sst.fn_i_can('CoursesManage') AS can_manage_courses,
       sst.fn_i_can('RoundsManage') AS can_manage_rounds
FROM sst.support_team s JOIN lkp.user_levels ul ON ul.id = s.user_level_id
WHERE s.id = sst.fn_current_staff_id();
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261226002700_merge_40_cancel_side.sql
-- =====================================================================================
begin;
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
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261226002800_merge_50_unify_finance.sql
-- =====================================================================================
begin;
-- =====================================================================================================
-- MERGED SYSTEM  |  migration 6: ONE cash book
--
-- The centre records counselling money in finance.payments / finance.donations / finance.expenses, with
-- its own rules (a session can never be paid more than it costs, a donation can never fund more than it
-- holds, a counsellor settlement can never overpay what was earned). Those rules are NOT touched.
--
-- What this migration adds is the bridge: every one of those rows is copied into fin.ledger_entries - the
-- single cash book that the courses side already uses - tagged with the counselling session it belongs to.
-- So one report can add up both areas, and the courses' own cash screens show the counselling money too.
--
-- The copy is one-way and idempotent: the centre is the only place counselling money is entered, and the
-- ledger row follows it (insert, edit, void). Nothing is ever written back into the centre's tables.
-- =====================================================================================================

-- 1) Where the ledger row came from ---------------------------------------------------------------
alter table fin.ledger_entries add column if not exists source_table text;
alter table fin.ledger_entries add column if not exists source_id    uuid;
create unique index if not exists ux_ledger_source on fin.ledger_entries (source_table, source_id)
    where source_id is not null;

-- 2) The category tree for the counselling side ---------------------------------------------------
--    Revenue  > الاستشارات > جلسات        > (one row per counsellor, filled automatically)
--    Revenue  > تبرعات     > تبرعات عامة  > تبرعات
--    Expense  > مدفوعات المشيرين > تسويات  > (one row per counsellor, filled automatically)
--    Expense  > مصروفات المركز > عام       > مصروفات
do $$
declare
    v_rev int; v_exp int; v_l1 int; v_l2 int;
begin
    select id into v_rev from fin.categories where level_no = 0 and cash_flow_type_id = 1;
    select id into v_exp from fin.categories where level_no = 0 and cash_flow_type_id = 2;

    -- counselling sessions
    select id into v_l1 from fin.categories where parent_id = v_rev and category_name = 'الاستشارات';
    if v_l1 is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order)
        values (v_rev, 1, 1, 'الاستشارات', 10) returning id into v_l1;
    end if;
    select id into v_l2 from fin.categories where parent_id = v_l1 and category_name = 'جلسات';
    if v_l2 is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, auto_fill_counsellors)
        values (v_l1, 2, 1, 'جلسات', 1, true) returning id into v_l2;
    end if;

    -- donations
    select id into v_l1 from fin.categories where parent_id = v_rev and category_name = 'تبرعات';
    if v_l1 is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order)
        values (v_rev, 1, 1, 'تبرعات', 20) returning id into v_l1;
    end if;
    select id into v_l2 from fin.categories where parent_id = v_l1 and category_name = 'تبرعات عامة';
    if v_l2 is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order)
        values (v_l1, 2, 1, 'تبرعات عامة', 1) returning id into v_l2;
    end if;
    if not exists (select 1 from fin.categories where parent_id = v_l2 and category_name = 'تبرعات') then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order)
        values (v_l2, 3, 1, 'تبرعات', 1);
    end if;

    -- counsellor payouts
    select id into v_l1 from fin.categories where parent_id = v_exp and category_name = 'مدفوعات المشيرين';
    if v_l1 is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order)
        values (v_exp, 1, 2, 'مدفوعات المشيرين', 10) returning id into v_l1;
    end if;
    select id into v_l2 from fin.categories where parent_id = v_l1 and category_name = 'تسويات';
    if v_l2 is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, auto_fill_counsellors)
        values (v_l1, 2, 2, 'تسويات', 1, true) returning id into v_l2;
    end if;

    -- the centre's other expenses
    select id into v_l1 from fin.categories where parent_id = v_exp and category_name = 'مصروفات المركز';
    if v_l1 is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order)
        values (v_exp, 1, 2, 'مصروفات المركز', 20) returning id into v_l1;
    end if;
    select id into v_l2 from fin.categories where parent_id = v_l1 and category_name = 'عام';
    if v_l2 is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order)
        values (v_l1, 2, 2, 'عام', 1) returning id into v_l2;
    end if;
    if not exists (select 1 from fin.categories where parent_id = v_l2 and category_name = 'مصروفات') then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order)
        values (v_l2, 3, 2, 'مصروفات', 1);
    end if;

    perform fin.sync_auto_categories();
end $$;

-- 3) Helpers used by the mirror -------------------------------------------------------------------
-- The level-3 row of a counsellor under a given parent ("جلسات" / "تسويات"); falls back to a general row.
create or replace function fin.fn_counselling_category(p_therapist uuid, p_flow integer) returns integer
language plpgsql stable set search_path = '' as $$
declare v_parent int; v_id int; v_person int; v_general int;
begin
    select t.person_id into v_person from core.therapists t where t.id = p_therapist;

    select c.id into v_parent
    from fin.categories c
    join fin.categories p on p.id = c.parent_id
    where c.level_no = 2 and c.auto_fill_counsellors and c.cash_flow_type_id = p_flow
      and p.category_name = case when p_flow = 1 then 'الاستشارات' else 'مدفوعات المشيرين' end
    limit 1;

    if v_parent is not null and v_person is not null then
        select id into v_id from fin.categories
         where parent_id = v_parent and level_no = 3 and linked_person_id = v_person limit 1;
    end if;
    if v_id is not null then return v_id; end if;

    select id into v_general from fin.categories
     where level_no = 3 and cash_flow_type_id = p_flow
       and category_name in (case when p_flow = 1 then 'تبرعات' else 'مصروفات' end)
     limit 1;
    return v_general;
end $$;

-- The staff member a centre action belongs to (its account), else the automation account.
create or replace function fin.fn_staff_of_admin(p_admin uuid) returns integer
language sql stable set search_path = '' as $$
    select coalesce(
        (select a.account_id from core.admins a where a.id = p_admin),
        (select s.id from sst.support_team s where s.is_system_account order by s.id limit 1))
$$;

-- 4) The mirror ------------------------------------------------------------------------------------
create or replace function fin.fn_mirror_counselling(p_table text, p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
    v_row record; v_amount numeric; v_flow int; v_method int; v_cat int; v_staff int;
    v_void boolean; v_date date; v_therapist uuid; v_booking uuid; v_counterparty text; v_note text;
begin
    if p_table = 'payments' then
        select p.*, b.therapist_id as th, be.full_name as who into v_row
        from finance.payments p
        join booking.bookings b on b.id = p.booking_id
        join core.beneficiaries be on be.id = b.beneficiary_id
        where p.id = p_id;
        if not found then return; end if;
        v_amount := v_row.amount; v_flow := 1; v_void := v_row.voided_at is not null;
        v_date := (v_row.received_at at time zone 'Africa/Cairo')::date;
        v_therapist := v_row.th; v_booking := v_row.booking_id; v_counterparty := v_row.who;
        v_note := v_row.note;
        v_method := case v_row.method when 'cash' then 1 else 2 end;
        v_staff := fin.fn_staff_of_admin(v_row.received_by);

    elsif p_table = 'donations' then
        select d.* into v_row from finance.donations d where d.id = p_id;
        if not found then return; end if;
        v_amount := v_row.amount; v_flow := 1; v_void := v_row.voided_at is not null;
        v_date := (v_row.received_at at time zone 'Africa/Cairo')::date;
        v_counterparty := v_row.donor_name; v_note := v_row.note;
        v_method := case v_row.method when 'cash' then 1 else 2 end;
        v_staff := fin.fn_staff_of_admin(v_row.received_by);
        select id into v_cat from fin.categories
         where level_no = 3 and cash_flow_type_id = 1 and category_name = 'تبرعات' limit 1;

    elsif p_table = 'expenses' then
        select e.*, s.therapist_id as th into v_row
        from finance.expenses e
        left join finance.counselor_settlements s on s.expense_id = e.id
        where e.id = p_id;
        if not found then return; end if;
        v_amount := v_row.amount; v_flow := 2; v_void := v_row.voided_at is not null;
        v_date := v_row.spent_on;
        v_therapist := v_row.th; v_counterparty := v_row.category; v_note := v_row.description;
        v_method := case v_row.method when 'cash' then 1 else 2 end;
        v_staff := fin.fn_staff_of_admin(v_row.paid_by);
    else
        return;
    end if;

    if v_cat is null and v_therapist is not null then
        v_cat := fin.fn_counselling_category(v_therapist, v_flow);
    end if;
    if v_cat is null then
        select id into v_cat from fin.categories
         where level_no = 3 and cash_flow_type_id = v_flow
           and category_name in (case when v_flow = 1 then 'تبرعات' else 'مصروفات' end)
         limit 1;
    end if;
    if v_cat is null or v_staff is null then return; end if;   -- nothing to hang it on yet

    insert into fin.ledger_entries (
        entry_date, department_id, cash_flow_type_id, category_id, amount, payment_method_id,
        receipt_number, counterparty_name, responsible_staff_id, counselling_booking_id, notes,
        is_voided, voided_at, void_reason, source_table, source_id)
    values (
        v_date, 2, v_flow, v_cat, v_amount, v_method,
        'CNS-' || upper(left(p_table, 1)) || '-' || upper(substr(replace(p_id::text, '-', ''), 1, 10)),
        v_counterparty, v_staff, v_booking, v_note,
        v_void, case when v_void then now() end, case when v_void then 'ملغي في المركز' end,
        p_table, p_id)
    on conflict (source_table, source_id) where source_id is not null do update
       set amount = excluded.amount, entry_date = excluded.entry_date, cash_flow_type_id = excluded.cash_flow_type_id,
           category_id = excluded.category_id, payment_method_id = excluded.payment_method_id,
           counterparty_name = excluded.counterparty_name, counselling_booking_id = excluded.counselling_booking_id,
           notes = excluded.notes, is_voided = excluded.is_voided, voided_at = excluded.voided_at,
           void_reason = excluded.void_reason;
end $$;

create or replace function fin.trg_mirror_counselling() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
    perform fin.fn_mirror_counselling(tg_table_name, coalesce(new.id, old.id));
    return null;
end $$;

create trigger trg_90_mirror after insert or update on finance.payments
    for each row execute function fin.trg_mirror_counselling();
create trigger trg_90_mirror after insert or update on finance.donations
    for each row execute function fin.trg_mirror_counselling();
create trigger trg_90_mirror after insert or update on finance.expenses
    for each row execute function fin.trg_mirror_counselling();

-- 5) The rows that already exist (the centre's real history) ----------------------------------------
do $$
declare r record;
begin
    for r in select id from finance.payments  loop perform fin.fn_mirror_counselling('payments', r.id);  end loop;
    for r in select id from finance.donations loop perform fin.fn_mirror_counselling('donations', r.id); end loop;
    for r in select id from finance.expenses  loop perform fin.fn_mirror_counselling('expenses', r.id);  end loop;
end $$;
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261226002900_merge_51_counselling_api.sql
-- =====================================================================================
begin;
-- =====================================================================================================
-- MERGED SYSTEM  |  migration 7: the counselling module's window on the api schema
--
-- The counselling screens are React screens in the same app. They talk to the api schema like every other
-- screen, and every call below is a thin door onto the CENTRE'S OWN RULE - booking.create_booking,
-- booking.cancel_booking, booking.record_attendance, finance.record_payment,
-- finance.record_counselor_settlement, core.set_record_archived - so the centre's rules (no double
-- booking, married-only, the ban after a late cancel, never overpaying a counsellor, archiving instead of
-- deleting) are the ones that decide. Nothing is re-implemented here.
-- =====================================================================================================

-- -----------------------------------------------------------------------------------------------------
-- 1. What the app is told about the signed-in account (adds the role to the courses' own api.me)
-- -----------------------------------------------------------------------------------------------------
drop view if exists api.me;
create view api.me as
select  s.id as staff_id, s.user_code, s.username, s.full_name, s.email, s.user_level_id,
        ul.level_name as user_level, ul.name_ar as user_level_ar,
        s.user_level_id = 1 as is_manager,
        s.access_role,
        ar.name_ar as access_role_ar, ar.name_en as access_role_en,
        ar.can_service, ar.can_counselling, ar.is_combined,
        s.can_use_service_app, s.can_use_counselling_app, s.must_change_password, s.last_login_at,
        (sst.fn_i_can('PagesEdit') or sst.fn_i_can('PagesPublish') or sst.fn_i_can('CoursesManage')
         or sst.fn_i_can('RoundsManage') or sst.fn_i_can('Instructor')) as can_edit_pages,
        sst.fn_i_can('Instructor') as is_instructor,
        sst.fn_i_can('PagesEdit') as can_write_pages,
        sst.fn_i_can('PagesPublish') as can_publish_pages,
        sst.fn_i_can('CoursesManage') as can_manage_courses,
        sst.fn_i_can('RoundsManage') as can_manage_rounds,
        s.person_id
from sst.support_team s
join lkp.user_levels ul on ul.id = s.user_level_id
join sst.access_roles ar on ar.code = s.access_role
where s.id = sst.fn_current_staff_id();

-- -----------------------------------------------------------------------------------------------------
-- 2. READ: the counselling screens
-- -----------------------------------------------------------------------------------------------------
create or replace view api.cns_beneficiaries as
select  b.id as beneficiary_id, b.person_id, p.person_code, b.full_name, b.age, b.age_recorded_on,
        b.is_married, b.guardian_name, b.is_active, b.archived_at, b.notes, b.created_at,
        (select ph.phone from core.beneficiary_phones ph where ph.beneficiary_id = b.id
          order by ph.is_primary desc, ph.created_at limit 1) as phone,
        (select count(*) from core.beneficiary_phones ph where ph.beneficiary_id = b.id) as phones_count,
        (select count(*) from booking.bookings bk where bk.beneficiary_id = b.id) as sessions_total,
        (select count(*) from booking.bookings bk where bk.beneficiary_id = b.id and bk.status = 'attended') as sessions_attended,
        (select max(bk.starts_at) from booking.bookings bk where bk.beneficiary_id = b.id and bk.status = 'attended') as last_attended_at,
        (select count(*) from booking.bookings bk where bk.beneficiary_id = b.id and bk.status in ('held','confirmed')
           and bk.starts_at > now()) as upcoming_count,
        (select coalesce(sum(f.remaining), 0) from finance.v_booking_funding f
          join booking.bookings bk2 on bk2.id = f.booking_id
          where bk2.beneficiary_id = b.id and bk2.status in ('confirmed','attended')) as outstanding,
        (select count(*) from booking.violations v where v.beneficiary_id = b.id and v.waived_at is null and v.ban_until > now()) > 0 as is_banned,
        (select count(*) from prg.enrollments e where e.person_id = b.person_id and e.is_active) as courses_count
from core.beneficiaries b
left join prg.persons p on p.id = b.person_id
where b.merged_into is null
  and (select sst.fn_i_can_any(array['Counselling', 'Manager']));

create or replace view api.cns_therapists as
select  t.id as therapist_id, t.person_id, p.person_code, t.full_name, t.phone, t.specialty,
        t.accepts_individual, t.accepts_couple, t.min_age, t.max_age, t.married_only,
        t.is_active, t.archived_at, t.share_percent, t.description, t.photo_path, t.notes,
        core.hourly_price_on(t.id, 'individual', current_date) as price_individual,
        core.hourly_price_on(t.id, 'couple',     current_date) as price_couple,
        (select count(*) from core.availability a where a.therapist_id = t.id and a.is_active) as slots_count,
        (select count(*) from booking.bookings bk where bk.therapist_id = t.id and bk.status = 'attended') as sessions_attended,
        (select count(*) from booking.bookings bk where bk.therapist_id = t.id and bk.status in ('held','confirmed')
           and bk.starts_at > now()) as upcoming_count
from core.therapists t
left join prg.persons p on p.id = t.person_id
where (select sst.fn_i_can_any(array['Counselling', 'Manager']));

create or replace view api.cns_sessions as
select  s.booking_id as booking_id, s.session_date, s.starts_at, s.ends_at, s.duration_minutes, s.status,
        s.session_type, s.beneficiary_id, s.beneficiary_name, s.beneficiary_age,
        s.therapist_id, s.therapist_name, s.room_name,
        s.amount_due, s.paid, s.funded, s.remaining,
        s.counselor_share_percent, s.counselor_share_amount, s.center_share_amount,
        be.person_id as beneficiary_person_id, t.person_id as therapist_person_id,
        (select ph.phone from core.beneficiary_phones ph where ph.beneficiary_id = s.beneficiary_id
          order by ph.is_primary desc, ph.created_at limit 1) as beneficiary_phone,
        b.cancel_reason, b.is_late_cancel, b.source, b.created_at
from booking.v_sessions s
join booking.bookings b on b.id = s.booking_id
join core.beneficiaries be on be.id = s.beneficiary_id
join core.therapists t on t.id = s.therapist_id
where (select sst.fn_i_can_any(array['Counselling', 'Manager']));

create or replace view api.cns_waiting as
select  w.id as waiting_id, w.beneficiary_id, be.full_name as beneficiary_name, be.age as beneficiary_age,
        w.therapist_id, t.full_name as therapist_name, w.session_type, w.kind, w.status,
        w.created_at, w.note, w.offered_at
from booking.waiting_list w
join core.beneficiaries be on be.id = w.beneficiary_id
join core.therapists t    on t.id = w.therapist_id
where (select sst.fn_i_can_any(array['Counselling', 'Manager']));

create or replace view api.cns_money as
select  l.id as ledger_id, l.entry_date, l.cash_flow_type_id, l.amount, l.payment_method_id,
        pm.method_name as payment_method, l.receipt_number, l.counterparty_name, l.notes,
        l.is_voided, l.counselling_booking_id, l.category_id, c.category_name,
        l.source_table, l.source_id, l.created_at
from fin.ledger_entries l
join lkp.payment_methods pm on pm.id = l.payment_method_id
join fin.categories c on c.id = l.category_id
where l.department_id = 2
  and (select sst.fn_i_can_any(array['Counselling', 'Manager']));

create or replace view api.cns_today as
select  s.* from api.cns_sessions s
where s.session_date = lkp.fn_today()
   or (s.status in ('held', 'confirmed') and s.starts_at >= lkp.fn_now() - interval '1 hour'
       and s.starts_at <= lkp.fn_now() + interval '7 days');

-- -----------------------------------------------------------------------------------------------------
-- 3. WRITE: every door calls the centre's own rule
-- -----------------------------------------------------------------------------------------------------
create or replace function api.cns_booking_create(
    p_beneficiary_id uuid,
    p_therapist_id   uuid,
    p_session_type   text,                 -- individual | couple
    p_starts_at      timestamptz,
    p_duration       integer default 60,
    p_override_reason text  default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_id uuid;
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    v_id := booking.create_booking(p_beneficiary_id, p_therapist_id, p_session_type::core.session_type_t,
                                   p_starts_at, p_duration, 'dashboard', p_override_reason);
    return lkp.fn_ok('Booking held for 30 minutes.', jsonb_build_object('booking_id', v_id));
exception when others then
    return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_booking_confirm(p_booking_id uuid)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    perform booking.confirm_booking(p_booking_id);       -- the centre's rule (void)
    return lkp.fn_ok('Booking confirmed.');
end $$;

create or replace function api.cns_booking_cancel(p_booking_id uuid, p_by text, p_reason text default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    return booking.cancel_booking(p_booking_id, p_by, p_reason);
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_booking_attend(p_booking_id uuid, p_attended boolean default true)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    return booking.record_attendance(p_booking_id, p_attended);
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_payment_add(
    p_booking_id uuid, p_amount numeric, p_method text, p_note text default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_id uuid;
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    v_id := finance.record_payment(p_booking_id, p_amount, p_method::finance.pay_method_t, null, p_note);
    return lkp.fn_ok('Payment recorded.', jsonb_build_object('payment_id', v_id));
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_beneficiary_create(
    p_full_name  text,
    p_phone      text default null,
    p_age        integer default null,
    p_is_married boolean default null,
    p_guardian   text default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_id uuid;
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    insert into core.beneficiaries (full_name, age, is_married, guardian_name)
    values (btrim(p_full_name), p_age, p_is_married, nullif(btrim(p_guardian), ''))
    returning id into v_id;
    if nullif(btrim(p_phone), '') is not null then
        insert into core.beneficiary_phones (beneficiary_id, phone, owner, is_primary)
        values (v_id, regexp_replace(p_phone, '[^0-9]', '', 'g'), 'self', true)
        on conflict do nothing;
    end if;
    return lkp.fn_ok('Beneficiary added.', jsonb_build_object('beneficiary_id', v_id));
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_beneficiary_update(
    p_beneficiary_id uuid,
    p_full_name      text default null,
    p_age            integer default null,
    p_is_married     boolean default null,
    p_guardian       text default null,
    p_notes          text default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    update core.beneficiaries
       set full_name   = coalesce(nullif(btrim(p_full_name), ''), full_name),
           age         = coalesce(p_age, age),
           age_recorded_on = case when p_age is not null then current_date else age_recorded_on end,
           is_married  = coalesce(p_is_married, is_married),
           guardian_name = coalesce(nullif(btrim(p_guardian), ''), guardian_name),
           notes       = coalesce(p_notes, notes)
     where id = p_beneficiary_id and merged_into is null;
    if not found then return lkp.fn_fail('not_found', 'Beneficiary not found.'); end if;
    return lkp.fn_ok('Saved.');
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_phone_add(p_beneficiary_id uuid, p_phone text, p_owner text default 'self', p_is_primary boolean default false)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    insert into core.beneficiary_phones (beneficiary_id, phone, owner, is_primary)
    values (p_beneficiary_id, regexp_replace(p_phone, '[^0-9]', '', 'g'), p_owner::core.phone_owner_t, p_is_primary);
    return lkp.fn_ok('Phone added.');
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_therapist_update(
    p_therapist_id uuid,
    p_share_percent numeric default null,
    p_is_active     boolean default null,
    p_married_only  boolean default null,
    p_min_age       integer default null,
    p_max_age       integer default null,
    p_notes         text    default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    update core.therapists
       set share_percent = coalesce(p_share_percent, share_percent),
           is_active     = coalesce(p_is_active, is_active),
           married_only  = coalesce(p_married_only, married_only),
           min_age       = coalesce(p_min_age, min_age),
           max_age       = coalesce(p_max_age, max_age),
           notes         = coalesce(p_notes, notes)
     where id = p_therapist_id;
    if not found then return lkp.fn_fail('not_found', 'Counsellor not found.'); end if;
    return lkp.fn_ok('Saved.');
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_settlement_add(
    p_therapist_id uuid, p_amount numeric, p_method text, p_spent_on date, p_note text default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_id uuid;
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    v_id := finance.record_counselor_settlement(p_therapist_id, p_amount, p_method, p_spent_on, p_note);
    return lkp.fn_ok('Settlement recorded.', jsonb_build_object('settlement_id', v_id));
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_settlement_overview(p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
    if not sst.fn_i_can_any(array['Counselling', 'Manager']) then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    return finance.counselor_settlement_overview(p_from, p_to);
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_archive(p_kind text, p_id uuid, p_archived boolean)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    perform core.set_record_archived(p_kind, p_id, p_archived);
    return lkp.fn_ok(case when p_archived then 'Archived.' else 'Restored.' end);
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_archived_list()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v jsonb;
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    select coalesce(jsonb_agg(to_jsonb(x) order by x.archived_at desc), '[]'::jsonb) into v from core.list_archived_records() x;
    return lkp.fn_ok('ok', jsonb_build_object('rows', v));
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- The old counselling booking door in the courses' api gate now books through the centre as well.
create or replace function api.session_book(
    p_client_person_id      integer,
    p_counsellor_person_id  integer,
    p_start_at              timestamp,
    p_format_id             integer,
    p_age_group_id          integer,
    p_mode_id               integer,
    p_other_participant_ids integer[] default null,
    p_duration_minutes      integer   default null,
    p_referral_source_id    integer   default null,
    p_booking_notes         text      default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_ben uuid; v_th uuid; v_id uuid;
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    select b.id into v_ben from core.beneficiaries b where b.person_id = p_client_person_id and b.merged_into is null limit 1;
    if v_ben is null then return lkp.fn_fail('client_not_registered', 'This person has no counselling file yet.'); end if;
    select t.id into v_th from core.therapists t where t.person_id = p_counsellor_person_id limit 1;
    if v_th is null then return lkp.fn_fail('counsellor_not_found', 'Counsellor not found.'); end if;
    v_id := booking.create_booking(v_ben, v_th, case when p_format_id = 2 then 'couple' else 'individual' end::core.session_type_t,
                                   (p_start_at at time zone 'Africa/Cairo'), coalesce(p_duration_minutes, 50), 'dashboard');
    return lkp.fn_ok('Booking held.', jsonb_build_object('booking_id', v_id));
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- The api schema is the only door, and only for signed-in accounts (the views and rules check the role).
grant select on all tables in schema api to authenticated;
grant execute on all functions in schema api to authenticated;

-- The courses' own rules (the category auto-fill, the receipt checks) read the cns views while a signed-in
-- account is running them. cns is not an exposed schema - the website can only reach api - so this is the
-- projection the courses' reporting needs, not a second way into counselling data.
grant usage on schema cns to authenticated, service_role;
grant select on all tables in schema cns to authenticated, service_role;
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261226003000_merge_52_combined_reports.sql
-- =====================================================================================
begin;
-- =====================================================================================================
-- MERGED SYSTEM  |  migration 8: the combined reports
--
-- One set of numbers over both areas, for the combined accounts. Everything comes from the same tables
-- the two modules write: fin.ledger_entries (one cash book, both departments), prg.enrollments (courses),
-- booking.bookings (sessions), prg.persons (one person list).
-- =====================================================================================================

create or replace view api.combined_money_by_month as
select  date_trunc('month', l.entry_date)::date as month,
        d.department_name as department,
        sum(l.amount) filter (where l.cash_flow_type_id = 1 and not l.is_voided) as income,
        sum(l.amount) filter (where l.cash_flow_type_id = 2 and not l.is_voided) as expense,
        sum(case when l.cash_flow_type_id = 1 then l.amount else -l.amount end) filter (where not l.is_voided) as net
from fin.ledger_entries l
join lkp.departments d on d.id = l.department_id
where (select sst.fn_i_can('Manager'))
group by 1, 2;

create or replace view api.combined_people as
select  v.person_id, v.person_code, v.full_name, v.mobile_e164, v.beneficiary_id, v.therapist_id, v.staff_id,
        v.enrollments_count, v.sessions_count, v.has_courses, v.has_sessions, v.last_session_at
from prg.vw_people v
where (select sst.fn_i_can('Manager'));

create or replace view api.combined_activity as
select  h.person_id, h.person_code, h.full_name, h.area, h.event_date, h.item, h.status, h.net_price, h.net_paid, h.record_id
from prg.vw_person_history_combined h
where (select sst.fn_i_can('Manager'));

-- The numbers behind the combined dashboard, in one call.
create or replace function api.combined_report(p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
    v jsonb;
begin
    if not sst.fn_i_can('Manager') then
        return lkp.fn_fail('not_allowed', 'The combined report is for the combined accounts only.');
    end if;

    select jsonb_build_object(
        'from', p_from, 'to', p_to,
        'money', jsonb_build_object(
            'service_income',      coalesce((select sum(amount) from fin.ledger_entries
                                              where department_id = 1 and cash_flow_type_id = 1 and not is_voided
                                                and entry_date between p_from and p_to), 0),
            'service_expense',     coalesce((select sum(amount) from fin.ledger_entries
                                              where department_id = 1 and cash_flow_type_id = 2 and not is_voided
                                                and entry_date between p_from and p_to), 0),
            'counselling_income',  coalesce((select sum(amount) from fin.ledger_entries
                                              where department_id = 2 and cash_flow_type_id = 1 and not is_voided
                                                and entry_date between p_from and p_to), 0),
            'counselling_expense', coalesce((select sum(amount) from fin.ledger_entries
                                              where department_id = 2 and cash_flow_type_id = 2 and not is_voided
                                                and entry_date between p_from and p_to), 0),
            'shared_expense',      coalesce((select sum(amount) from fin.ledger_entries
                                              where department_id = 3 and cash_flow_type_id = 2 and not is_voided
                                                and entry_date between p_from and p_to), 0),
            'counselling_outstanding', coalesce((select sum(greatest(remaining, 0)) from finance.v_booking_funding f
                                              join booking.bookings b on b.id = f.booking_id
                                              where b.status in ('confirmed', 'attended')
                                                and b.starts_at::date between p_from and p_to), 0),
            'courses_outstanding', coalesce((select sum(greatest(balance_due, 0)) from fin.vw_enrollment_balances
                                              where applied_at::date between p_from and p_to), 0)
        ),
        'courses', jsonb_build_object(
            'new_enrollments', coalesce((select count(*) from prg.enrollments where applied_at::date between p_from and p_to), 0),
            'confirmed',       coalesce((select count(*) from prg.enrollments where confirmed_at::date between p_from and p_to), 0),
            'graduated',       coalesce((select count(*) from prg.enrollments where completed_at::date between p_from and p_to), 0),
            'rounds_running',  coalesce((select count(*) from prg.rounds where round_status_id = 3), 0),
            'active_learners', coalesce((select count(distinct person_id) from prg.enrollments where is_active and status_id in (2, 3)), 0)
        ),
        'counselling', jsonb_build_object(
            'sessions',        coalesce((select count(*) from booking.bookings
                                           where starts_at::date between p_from and p_to), 0),
            'attended',        coalesce((select count(*) from booking.bookings
                                           where status = 'attended' and starts_at::date between p_from and p_to), 0),
            'no_show',         coalesce((select count(*) from booking.bookings
                                           where status = 'no_show' and starts_at::date between p_from and p_to), 0),
            'cancelled',       coalesce((select count(*) from booking.bookings
                                           where status in ('cancelled', 'cancelled_by_therapist', 'expired')
                                             and starts_at::date between p_from and p_to), 0),
            'new_clients',     coalesce((select count(distinct beneficiary_id) from booking.bookings
                                           where starts_at::date between p_from and p_to
                                             and beneficiary_id not in (select beneficiary_id from booking.bookings
                                                                         where starts_at < date_trunc('day', p_from::timestamp))), 0),
            'active_counsellors', coalesce((select count(*) from core.therapists where is_active and archived_at is null), 0),
            'waiting',         coalesce((select count(*) from booking.waiting_list where status = 'waiting'), 0)
        ),
        'people', jsonb_build_object(
            'total',       (select count(*) from prg.persons where is_active),
            'with_courses', (select count(distinct person_id) from prg.enrollments where is_active),
            'with_sessions', (select count(distinct be.person_id) from booking.bookings b join core.beneficiaries be on be.id = b.beneficiary_id where be.person_id is not null),
            'both',        (select count(*) from prg.persons p
                             where exists (select 1 from prg.enrollments e where e.person_id = p.id and e.is_active)
                               and exists (select 1 from core.beneficiaries b join booking.bookings bk on bk.beneficiary_id = b.id
                                            where b.person_id = p.id))
        )
    ) into v;

    return lkp.fn_ok('ok', v);
exception when others then
    return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

grant select on all tables in schema api to authenticated;
grant execute on all functions in schema api to authenticated;
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261226003100_merge_60_seed_courses.sql
-- =====================================================================================
begin;
-- =====================================================================================================
-- MERGED SYSTEM  |  migration 9: the courses and rounds that were on the public site
--
-- These are the three courses that were live on support-service-home.pages.dev on 26 December 2026,
-- read from its own public page (api.public_courses) and written here with the SAME content ids, so the
-- public page looks the same after the move. Prices, dates and capacities are the live round values.
--
-- If he adds or edits courses later, he does it from the app - this file only brings the current ones over.
-- =====================================================================================================


insert into prg.content (id, content_code, content_name, content_type_id, segment_id, description, is_active)
values (4, 'S-004', 'Healthy Marriage', 2, 2, 'asd', true)
on conflict (id) do nothing;

insert into prg.course_pages (content_id, headline, summary, description, audience, cover_path, gallery, is_published, published_at)
values (4, 'asd', 'asd', 'asd', 'asd',
        '4/9ba1f1b9-630a-4a04-aa46-d7184b6afa4c.webp', '[]'::jsonb, true, '2026-12-12T13:50:00.756')
on conflict (content_id) do nothing;

insert into prg.content (id, content_code, content_name, content_type_id, segment_id, description, is_active)
values (2, 'C-002', 'Anger Management for Teens', 1, 3, 'description, description, description, description, description description description description v, description, description, description, description description description ,description,description,description description ,description, description,description', true)
on conflict (id) do nothing;

insert into prg.course_pages (content_id, headline, summary, description, audience, cover_path, gallery, is_published, published_at)
values (2, 'Find your donald duck', 'you will know how to manage your anger, what to do and what not to do.', 'description, description, description, description, description description description description v, description, description, description, description description description ,description,description,description description ,description, description,description', 'this course for your teen boy or girl, from 9 to 13 years.',
        '2/e39da39e-7374-4ba0-a099-21cdbe4876a2.webp', '[]'::jsonb, true, '2026-12-18T13:30:44.087')
on conflict (content_id) do nothing;

insert into prg.rounds (id, content_id, round_number, round_status_id, price, start_date, end_date,
                          max_capacity, sessions_count, session_duration_minutes, form_choice_label, is_active)
values (2, 2, 1, 2, 1200.0, '2026-12-24', '2027-02-04',
        null, 6, 90,
        'Anger Management for Teens - دفعة 1', true)
on conflict (id) do nothing;

insert into prg.content (id, content_code, content_name, content_type_id, segment_id, description, is_active)
values (5, 'C-005', 'New Test Course', 1, 2, 'شسي', true)
on conflict (id) do nothing;

insert into prg.course_pages (content_id, headline, summary, description, audience, cover_path, gallery, is_published, published_at)
values (5, 'شسي', 'شسي', 'شسي', 'شسي',
        null, '[]'::jsonb, true, '2026-12-24T20:19:05.524')
on conflict (content_id) do nothing;

insert into prg.rounds (id, content_id, round_number, round_status_id, price, start_date, end_date,
                          max_capacity, sessions_count, session_duration_minutes, form_choice_label, is_active)
values (5, 5, 1, 2, 700.0, '2027-01-20', '2027-04-14',
        null, 12, 90,
        'New Test Course - دفعة 1', true)
on conflict (id) do nothing;

-- the counters continue after the ids above
do $$
begin
    perform setval(pg_get_serial_sequence('prg.content', 'id'), greatest((select max(id) from prg.content), 1));
    perform setval(pg_get_serial_sequence('prg.rounds',  'id'), greatest((select max(id) from prg.rounds), 1));
end $$;
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261226003200_merge_61_create_accounts.sql
-- =====================================================================================
begin;
-- =====================================================================================================
-- MERGED SYSTEM  |  migration 10: the accounts
--
-- Eight accounts, exactly as he described:
--   4 x support_service  - the courses side and its reports only
--   1 x counselling      - the centre: sessions, bookings and its reports only
--   3 x combined         - both, in one set of reports
--
-- The accounts are ROWS. Adding a ninth is one more line in the list below (or one more row from the
-- "Staff" screen later) - nothing in the app or the database is written around these eight.
--
-- HOW TO RUN: change the names, the usernames and the password below, then run this file once.
--   * username: lowercase letters, digits, dot, dash or underscore, 3-30 characters.
--   * the login e-mail is built as <username>@staff.supportservice.app (no real mailbox is needed).
--   * the password below is temporary: every account must change it at first sign-in.
-- =====================================================================================================

do $$
declare
    --  username          full name                role                temporary password
    v_accounts constant text[][] := array[
        ['service1',       'خدمة الدعم ١',            'support_service',  'ChangeMe#2026'],
        ['service2',       'خدمة الدعم ٢',            'support_service',  'ChangeMe#2026'],
        ['service3',       'خدمة الدعم ٣',            'support_service',  'ChangeMe#2026'],
        ['service4',       'خدمة الدعم ٤',            'support_service',  'ChangeMe#2026'],
        ['counselling1',   'مسؤول المركز',            'counselling',      'ChangeMe#2026'],
        ['combined1',      'مجمّع ١',                 'combined',         'ChangeMe#2026'],
        ['combined2',      'مجمّع ٢',                 'combined',         'ChangeMe#2026'],
        ['combined3',      'مجمّع ٣',                 'combined',         'ChangeMe#2026']
    ];
    v_domain  constant text := 'staff.supportservice.app';
    i         integer;
    v_username text; v_full_name text; v_role text; v_password text;
    v_email    text; v_auth_id uuid; v_staff_id integer; v_code text;
begin
    for i in 1 .. array_length(v_accounts, 1) loop
        v_username  := lower(v_accounts[i][1]);
        v_full_name := v_accounts[i][2];
        v_role      := v_accounts[i][3];
        v_password  := v_accounts[i][4];
        v_email     := v_username || '@' || v_domain;

        if v_username !~ '^[a-z0-9._-]{3,30}$' then
            raise exception 'username % is not allowed (lowercase letters, digits, dot, dash, underscore, 3-30)', v_username;
        end if;
        if not exists (select 1 from sst.access_roles where code = v_role) then
            raise exception 'unknown role %', v_role;
        end if;

        -- 1) the Supabase login
        select id into v_auth_id from auth.users where lower(email) = v_email;

        if v_auth_id is null then
            v_auth_id := gen_random_uuid();
            insert into auth.users (id, instance_id, aud, role, email, encrypted_password,
                                    email_confirmed_at, created_at, updated_at,
                                    raw_app_meta_data, raw_user_meta_data, is_sso_user, is_anonymous)
            values (v_auth_id, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
                    v_email, extensions.crypt(v_password, extensions.gen_salt('bf')),
                    now(), now(), now(),
                    '{"provider":"email","providers":["email"]}'::jsonb,
                    jsonb_build_object('full_name', v_full_name), false, false);

            -- the identity row a password sign-in needs
            insert into auth.identities (id, user_id, provider_id, identity_data, provider, last_sign_in_at, created_at, updated_at)
            values (gen_random_uuid(), v_auth_id, v_auth_id::text,
                    jsonb_build_object('sub', v_auth_id::text, 'email', v_email, 'email_verified', true),
                    'email', now(), now(), now())
            on conflict do nothing;
        else
            update auth.users set encrypted_password = extensions.crypt(v_password, extensions.gen_salt('bf')),
                                  email_confirmed_at = coalesce(email_confirmed_at, now()),
                                  updated_at = now()
             where id = v_auth_id;
        end if;

        -- 2) the account row
        select id into v_staff_id from sst.support_team where auth_user_id = v_auth_id or lower(username) = v_username;

        if v_staff_id is null then
            v_code := 'MGR-' || lpad(lkp.fn_next_number('staff_mgr')::text, 4, '0');
            insert into sst.support_team (user_code, username, full_name, email, user_level_id, access_role,
                                          auth_user_id, must_change_password, password_changed_at)
            values (v_code, v_username, v_full_name, null, case when v_role = 'combined' then 1 else 2 end,
                    v_role, v_auth_id, true, null)
            returning id into v_staff_id;
        else
            update sst.support_team
               set full_name = v_full_name, access_role = v_role, auth_user_id = v_auth_id,
                   user_level_id = case when v_role = 'combined' then 1 else 2 end,
                   must_change_password = true, is_active = true
             where id = v_staff_id;
        end if;

        -- 3) the centre's door (the trigger on sst.support_team does this too; this covers an account
        --    that already existed before this file ran)
        if v_role in ('counselling', 'combined') then
            insert into core.admins (auth_user_id, full_name, account_id, is_active)
            values (v_auth_id, v_full_name, v_staff_id, true)
            on conflict (auth_user_id) do update
                set account_id = excluded.account_id, full_name = excluded.full_name, is_active = true;
        end if;
    end loop;
end $$;

-- What was created -----------------------------------------------------------------------------------
select  s.username, s.full_name, s.access_role,
        ar.can_service as sees_courses, ar.can_counselling as sees_centre, ar.is_combined as sees_both,
        (a.id is not null) as has_centre_door, s.must_change_password
from sst.support_team s
join sst.access_roles ar on ar.code = s.access_role
left join core.admins a on a.account_id = s.id
where not s.is_system_account
order by s.access_role, s.username;
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261226003300_merge_53_counselling_entry.sql
-- =====================================================================================
begin;
-- =====================================================================================================
-- MERGED SYSTEM  |  migration 11: entering the centre's data from the app
--
-- Everything the centre needs to be filled by hand, through the same api schema:
--   a counsellor with a phone, a price list, availability, and the switch that makes them bookable;
--   a beneficiary with a phone; the waiting list (add, offer, book).
-- Each door writes the centre's own tables and respects its rules: a therapist cannot be activated without
-- a phone, a price must be a real price, availability must have the right shape for its kind, and a person
-- can only be on the waiting list once per counsellor and session type.
-- =====================================================================================================

create or replace view api.cns_locations as
select l.id as location_id, l.name, l.address, l.is_active,
       (select count(*) from core.rooms r where r.location_id = l.id and r.is_active) as rooms_count
from core.locations l
where (select sst.fn_i_can_any(array['Counselling', 'Manager']));

create or replace view api.cns_availability as
select a.id as availability_id, a.therapist_id, t.full_name as therapist_name, a.location_id, l.name as location_name,
       a.kind, a.weekday, a.on_date, a.start_time, a.end_time, a.is_active
from core.availability a
join core.therapists t on t.id = a.therapist_id
join core.locations l  on l.id = a.location_id
where (select sst.fn_i_can_any(array['Counselling', 'Manager']));

create or replace view api.cns_prices as
select p.id as price_id, p.therapist_id, t.full_name as therapist_name, p.session_type, p.hourly_price,
       p.effective_from, p.reason, p.created_at
from core.therapist_prices p
join core.therapists t on t.id = p.therapist_id
where (select sst.fn_i_can_any(array['Counselling', 'Manager']));

-- A new counsellor: the person, the therapist row, the first price for each session type, and the switch.
create or replace function api.cns_counsellor_create(
    p_full_name        text,
    p_phone            text,
    p_price_individual numeric default null,
    p_price_couple     numeric default null,
    p_share_percent    numeric default 100,
    p_accepts_couple   boolean default false,
    p_married_only     boolean default false,
    p_min_age          integer default null,
    p_max_age          integer default null,
    p_notes            text    default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_person int; v_id uuid; v_phone text := regexp_replace(coalesce(p_phone, ''), '[^0-9]', '', 'g');
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    if nullif(btrim(p_full_name), '') is null then return lkp.fn_fail('name_required', 'The name is required.'); end if;
    if v_phone = '' or length(v_phone) < 8 then return lkp.fn_fail('phone_required', 'A phone number is required (the centre messages the counsellor).'); end if;
    if exists (select 1 from core.therapists where phone = v_phone) then
        return lkp.fn_fail('phone_used', 'Another counsellor already has this phone number.');
    end if;
    if coalesce(p_share_percent, 100) < 0 or coalesce(p_share_percent, 100) > 100 then
        return lkp.fn_fail('share_invalid', 'The share must be between 0 and 100.');
    end if;

    v_person := core.fn_find_or_create_person(p_full_name, v_phone, null, null, 'Counsellor');

    insert into core.therapists (full_name, phone, specialty, accepts_individual, accepts_couple, married_only,
                                 min_age, max_age, notes, share_percent, person_id)
    values (btrim(p_full_name), v_phone, 'counseling', true, coalesce(p_accepts_couple, false),
            coalesce(p_married_only, false), p_min_age, p_max_age, nullif(btrim(p_notes), ''),
            coalesce(p_share_percent, 100), v_person)
    returning id into v_id;

    if p_price_individual is not null then
        insert into core.therapist_prices (therapist_id, session_type, hourly_price, effective_from, created_by, reason)
        values (v_id, 'individual', p_price_individual, current_date, util.current_admin_id(), 'السعر الافتتاحي');
    end if;
    if p_price_couple is not null then
        insert into core.therapist_prices (therapist_id, session_type, hourly_price, effective_from, created_by, reason)
        values (v_id, 'couple', p_price_couple, current_date, util.current_admin_id(), 'السعر الافتتاحي');
    end if;

    return lkp.fn_ok('Counsellor added.', jsonb_build_object('therapist_id', v_id, 'person_id', v_person));
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- Edit the counsellor's own row (name, phone, ages, married-only, share, notes).
create or replace function api.cns_counsellor_update(
    p_therapist_id uuid,
    p_full_name    text    default null,
    p_phone        text    default null,
    p_share_percent numeric default null,
    p_married_only boolean default null,
    p_accepts_couple boolean default null,
    p_min_age      integer default null,
    p_max_age      integer default null,
    p_notes        text    default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_phone text := nullif(regexp_replace(coalesce(p_phone, ''), '[^0-9]', '', 'g'), '');
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    if v_phone is not null and exists (select 1 from core.therapists where phone = v_phone and id <> p_therapist_id) then
        return lkp.fn_fail('phone_used', 'Another counsellor already has this phone number.');
    end if;
    update core.therapists
       set full_name      = coalesce(nullif(btrim(p_full_name), ''), full_name),
           phone          = coalesce(v_phone, phone),
           share_percent  = coalesce(p_share_percent, share_percent),
           married_only   = coalesce(p_married_only, married_only),
           accepts_couple = coalesce(p_accepts_couple, accepts_couple),
           min_age        = coalesce(p_min_age, min_age),
           max_age        = coalesce(p_max_age, max_age),
           notes          = coalesce(nullif(btrim(p_notes), ''), notes)
     where id = p_therapist_id;
    if not found then return lkp.fn_fail('not_found', 'Counsellor not found.'); end if;
    return lkp.fn_ok('Saved.');
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- Activate / deactivate: the centre refuses to activate without a phone (the constraint does it, this says so).
create or replace function api.cns_counsellor_set_active(p_therapist_id uuid, p_active boolean)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare t core.therapists%rowtype;
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    select * into t from core.therapists where id = p_therapist_id;
    if not found then return lkp.fn_fail('not_found', 'Counsellor not found.'); end if;
    if p_active then
        if t.phone is null then return lkp.fn_fail('phone_required', 'Add a phone number before activating.'); end if;
        if core.hourly_price_on(t.id, 'individual', current_date) is null
           and core.hourly_price_on(t.id, 'couple', current_date) is null then
            return lkp.fn_fail('price_required', 'Add a price before activating.');
        end if;
        if not exists (select 1 from core.availability a where a.therapist_id = t.id and a.is_active) then
            return lkp.fn_fail('availability_required', 'Add at least one working slot before activating.');
        end if;
    end if;
    update core.therapists set is_active = p_active where id = p_therapist_id;
    return lkp.fn_ok(case when p_active then 'Counsellor activated.' else 'Counsellor deactivated.' end);
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- A price with its effective date (the centre keeps the history; the newest date that has passed wins).
create or replace function api.cns_price_set(
    p_therapist_id uuid, p_session_type text, p_price numeric, p_effective_from date default null, p_reason text default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    if p_price is null or p_price < 0 then return lkp.fn_fail('price_invalid', 'The price must be zero or more.'); end if;
    insert into core.therapist_prices (therapist_id, session_type, hourly_price, effective_from, created_by, reason)
    values (p_therapist_id, p_session_type::core.session_type_t, p_price, coalesce(p_effective_from, current_date),
            util.current_admin_id(), nullif(btrim(p_reason), ''))
    on conflict (therapist_id, session_type, effective_from)
    do update set hourly_price = excluded.hourly_price, reason = excluded.reason;
    return lkp.fn_ok('Price saved.');
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- Availability: a weekly slot, or a one-off open/closed day.
create or replace function api.cns_availability_add(
    p_therapist_id uuid,
    p_location_id  uuid,
    p_kind         text,                 -- weekly | exception_open | exception_off
    p_weekday      integer default null, -- 0 = Sunday ... 6 = Saturday (weekly only)
    p_on_date      date    default null,
    p_start_time   time    default null,
    p_end_time     time    default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_id uuid;
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    if p_kind not in ('weekly', 'exception_open', 'exception_off') then return lkp.fn_fail('kind_invalid', 'Unknown kind of slot.'); end if;
    if p_kind = 'weekly' and (p_weekday is null or p_start_time is null or p_end_time is null) then
        return lkp.fn_fail('slot_incomplete', 'A weekly slot needs a weekday, a start and an end.');
    end if;
    if p_kind <> 'weekly' and p_on_date is null then return lkp.fn_fail('slot_incomplete', 'A one-off slot needs a date.'); end if;
    insert into core.availability (therapist_id, location_id, kind, weekday, on_date, start_time, end_time)
    values (p_therapist_id, p_location_id, p_kind::core.availability_kind_t,
            case when p_kind = 'weekly' then p_weekday end,
            case when p_kind <> 'weekly' then p_on_date end,
            p_start_time, p_end_time)
    returning id into v_id;
    return lkp.fn_ok('Slot added.', jsonb_build_object('availability_id', v_id));
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_availability_remove(p_availability_id uuid)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    update core.availability set is_active = false where id = p_availability_id;
    if not found then return lkp.fn_fail('not_found', 'Slot not found.'); end if;
    return lkp.fn_ok('Slot removed.');
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- The waiting list ---------------------------------------------------------------------------------
create or replace function api.cns_waiting_add(p_beneficiary_id uuid, p_therapist_id uuid, p_session_type text default 'individual')
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_id uuid;
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    v_id := booking.join_waiting_list(p_beneficiary_id, p_therapist_id, p_session_type::core.session_type_t);
    return lkp.fn_ok('Added to the waiting list.', jsonb_build_object('waiting_id', v_id));
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_waiting_set_status(p_waiting_id uuid, p_status text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    if p_status not in ('waiting', 'offered', 'booked', 'cancelled') then return lkp.fn_fail('status_invalid', 'Unknown status.'); end if;
    update booking.waiting_list
       set status = p_status::booking.waiting_status_t,
           offered_at = case when p_status = 'offered' then now() else offered_at end
     where id = p_waiting_id;
    if not found then return lkp.fn_fail('not_found', 'Waiting row not found.'); end if;
    return lkp.fn_ok('Saved.');
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- Turn a waiting row into a real booking at a chosen slot: the booking goes through the centre's own rule,
-- and the waiting row is marked booked only if that worked.
create or replace function api.cns_waiting_book(p_waiting_id uuid, p_starts_at timestamptz, p_duration integer default 60)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare w booking.waiting_list%rowtype; v_id uuid;
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    select * into w from booking.waiting_list where id = p_waiting_id and status in ('waiting', 'offered');
    if not found then return lkp.fn_fail('not_found', 'No open waiting row with this id.'); end if;

    v_id := booking.create_booking(w.beneficiary_id, w.therapist_id, w.session_type, p_starts_at,
                                   coalesce(p_duration, 60), 'dashboard', null);
    update booking.waiting_list set status = 'booked' where id = p_waiting_id;
    return lkp.fn_ok('Booked from the waiting list.', jsonb_build_object('booking_id', v_id));
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

grant select on all tables in schema api to authenticated;
grant execute on all functions in schema api to authenticated;

-- -----------------------------------------------------------------------------------------------------
-- The rest of the centre's daily actions, through the same door
-- -----------------------------------------------------------------------------------------------------

-- Move a booking to another slot (the centre re-checks the counsellor's hours and the room).
create or replace function api.cns_booking_reschedule(p_booking_id uuid, p_starts_at timestamptz, p_duration integer default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    return booking.reschedule_booking(p_booking_id, p_starts_at, p_duration, null);
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- Waive the week-long ban a late cancellation or a no-show recorded.
create or replace function api.cns_violation_waive(p_booking_id uuid, p_reason text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_violation uuid;
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    select id into v_violation from booking.violations where booking_id = p_booking_id and waived_at is null limit 1;
    if v_violation is null then return lkp.fn_fail('not_found', 'No open violation on this booking.'); end if;
    perform booking.waive_violation(v_violation, p_reason);
    return lkp.fn_ok('Violation waived.');
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- Merge a duplicate beneficiary into the right one (the centre merges, never deletes).
create or replace function api.cns_beneficiary_merge(p_from uuid, p_into uuid, p_reason text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    return core.merge_beneficiaries(p_from, p_into, p_reason);
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- The beneficiary's own money and attendance summary (the centre's own function).
create or replace function api.cns_beneficiary_summary(p_beneficiary_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
    if not sst.fn_i_can_any(array['Counselling', 'Manager']) then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    return finance.beneficiary_account_summary(p_beneficiary_id);
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261226003400_merge_54_fixes.sql
-- =====================================================================================
begin;
-- =====================================================================================================
-- MERGED SYSTEM  |  migration 12: the parity fixes
--
-- Everything here came from the parity audit. Two kinds of change:
--   * a real defect from the merge (a column type, a missing department on the category tree, an archive
--     permission nobody had, a course payment that could not be written);
--   * a door that existed in the centre but was never opened on the api schema, so the app could not
--     reach it (money out, donations, transfers, reschedule, violations, apology, reports, audit log).
-- Nothing here re-implements a centre rule: every function calls the centre's own one.
-- =====================================================================================================

-- 1) the course payment could not be written: the parameter is now uuid (fixed in migration 23 itself,
--    so the rule and the api wrapper generated from it both carry the right type). The wrapper is made again
--    here for a project where migration 23 already ran.
-- the old integer-typed versions (a project where an earlier build already ran them)
drop function if exists api.ledger_create(date, integer, integer, integer, numeric, integer, text, text, integer, integer, integer, integer, integer, text, integer);
drop function if exists fin.create_ledger_entry(integer, numeric, integer, text, date, integer, integer, text, integer, integer, integer, integer, integer, text, boolean, integer);
do $$
begin
    if exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'api' and p.proname = 'ledger_create') then
        drop function api.ledger_create;
    end if;
end $$;
select lkp.make_api_wrapper('ledger_create');

-- 2) the category tree belongs to a department (the courses screens filter on it) ---------------------
alter table fin.categories add column if not exists department_id integer not null default 1 references lkp.departments(id);

update fin.categories c
   set department_id = 2
 where c.id in (
     with recursive tree as (
         select id, parent_id, category_name from fin.categories where level_no = 1 and category_name in ('الاستشارات', 'مدفوعات المشيرين')
         union all
         select k.id, k.parent_id, k.category_name from fin.categories k join tree t on k.parent_id = t.id
     ) select id from tree
 );
update fin.categories c
   set department_id = 3
 where c.id in (
     with recursive tree as (
         select id, parent_id from fin.categories where level_no = 1 and category_name = 'مصروفات المركز'
         union all
         select k.id, k.parent_id from fin.categories k join tree t on k.parent_id = t.id
     ) select id from tree
 );

-- the service side needs a starting tree too, otherwise a course payment has no line to sit on
do $$
declare v_rev int; v_exp int; v1 int; v2 int;
begin
    select id into v_rev from fin.categories where level_no = 0 and cash_flow_type_id = 1;
    select id into v_exp from fin.categories where level_no = 0 and cash_flow_type_id = 2;

    select id into v1 from fin.categories where level_no = 1 and parent_id = v_rev and category_name = 'الكورسات';
    if v1 is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
        values (v_rev, 1, 1, 'الكورسات', 1, 1) returning id into v1;
    end if;
    select id into v2 from fin.categories where level_no = 2 and parent_id = v1 and category_name = 'حسب نوع الكورس';
    if v2 is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id, auto_fill_content_type_id)
        values (v1, 2, 1, 'حسب نوع الكورس', 1, 1, 1) returning id into v2;
    end if;

    select id into v1 from fin.categories where level_no = 1 and parent_id = v_rev and category_name = 'نشاط آخر';
    if v1 is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
        values (v_rev, 1, 1, 'نشاط آخر', 5, 1) returning id into v1;
    end if;
    select id into v2 from fin.categories where level_no = 2 and parent_id = v1 and category_name = 'عام';
    if v2 is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
        values (v1, 2, 1, 'عام', 1, 1) returning id into v2;
    end if;
    if not exists (select 1 from fin.categories where parent_id = v2 and level_no = 3) then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
        values (v2, 3, 1, 'إيراد آخر', 1, 1);
    end if;

    select id into v1 from fin.categories where level_no = 1 and parent_id = v_exp and category_name = 'مصروفات الكورسات';
    if v1 is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
        values (v_exp, 1, 2, 'مصروفات الكورسات', 1, 1) returning id into v1;
    end if;
    select id into v2 from fin.categories where level_no = 2 and parent_id = v1 and category_name = 'عام';
    if v2 is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
        values (v1, 2, 2, 'عام', 1, 1) returning id into v2;
    end if;
    if not exists (select 1 from fin.categories where parent_id = v2 and level_no = 3) then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
        values (v2, 3, 2, 'مصروف', 1, 1);
    end if;

    perform fin.sync_auto_categories();
end $$;

-- 3) the counselling department is reachable from the courses' screens -------------------------------
create or replace view api.category_paths as
select v.*, c.department_id
from fin.vw_category_paths v
join fin.categories c on c.id = v.category_id
where (select sst.fn_i_can('Manager'));

drop view if exists api.categories;
create view api.categories as
select c.*, p.category_name as parent_name
from fin.categories c
left join fin.categories p on p.id = c.parent_id
where (select sst.fn_i_can('Manager'));

-- 4) booking: who can take this session, and when ---------------------------------------------------
create or replace function api.cns_matching_therapists(
    p_beneficiary_id uuid, p_session_type text default 'individual', p_starts_at timestamptz default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v jsonb; v_age integer; v_married boolean; v_day date;
begin
    if not sst.fn_i_can_any(array['Counselling', 'Manager']) then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    select b.age, b.is_married into v_age, v_married from core.beneficiaries b where b.id = p_beneficiary_id;
    if not found then return lkp.fn_fail('not_found', 'Beneficiary not found.'); end if;
    v_day := (coalesce(p_starts_at, now()) at time zone 'Africa/Cairo')::date;
    -- the centre's own filter (age, marital status, session type), then "is this therapist free that day"
    select coalesce(jsonb_agg(to_jsonb(x) order by x.full_name), '[]'::jsonb) into v
    from core.find_matching_therapists(v_age, v_married, p_session_type::core.session_type_t) x
    where p_starts_at is null
       or exists (select 1 from booking.available_slots(x.therapist_id, v_day, v_day, 60, 30) s
                   where s.slot_start = p_starts_at);
    return lkp.fn_ok('ok', jsonb_build_object('rows', v));
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_free_slots(
    p_therapist_id uuid, p_from date, p_to date, p_duration integer default 60, p_step integer default 30)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v jsonb;
begin
    if not sst.fn_i_can_any(array['Counselling', 'Manager']) then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    select coalesce(jsonb_agg(to_jsonb(s) order by s.slot_start), '[]'::jsonb) into v
    from booking.available_slots(p_therapist_id, p_from, p_to, p_duration, p_step) s;
    return lkp.fn_ok('ok', jsonb_build_object('rows', v));
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- 5) money out, donations, transfers, voids, allocations ---------------------------------------------
create or replace function api.cns_expense_add(
    p_category text, p_amount numeric, p_method text, p_description text default null,
    p_receipt_path text default null, p_spent_on date default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v uuid;
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    v := finance.record_expense(p_category, p_amount, p_method::finance.pay_method_t, p_description,
                                p_receipt_path, coalesce(p_spent_on, current_date));
    return lkp.fn_ok('Expense recorded.', jsonb_build_object('expense_id', v));
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_donation_add(
    p_amount numeric, p_method text, p_donor text default null, p_proof_path text default null, p_note text default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v uuid;
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    v := finance.record_donation(p_amount, p_method::finance.pay_method_t, p_donor, p_proof_path, p_note);
    return lkp.fn_ok('Donation recorded.', jsonb_build_object('donation_id', v));
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_transfer_add(p_from_account uuid, p_to_account uuid, p_amount numeric, p_note text default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v uuid;
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    v := finance.record_transfer(p_from_account, p_to_account, p_amount, p_note);
    return lkp.fn_ok('Transfer recorded.', jsonb_build_object('transfer_id', v));
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_void(p_kind text, p_id uuid, p_reason text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    perform finance.void_record(p_kind, p_id, p_reason);
    return lkp.fn_ok('Voided.');
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_allocate_donation(p_donation_id uuid, p_booking_id uuid, p_amount numeric)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v uuid;
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    v := finance.allocate_donation(p_donation_id, p_booking_id, p_amount);
    return lkp.fn_ok('Allocated.', jsonb_build_object('allocation_id', v));
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace view api.cns_accounts as
select a.id as account_id, a.name, a.type, a.is_active, b.balance
from finance.accounts a
left join finance.v_account_balances b on b.account_id = a.id
where (select sst.fn_i_can_any(array['Counselling', 'Manager']));

create or replace view api.cns_expenses as
select e.id as expense_id, e.category, e.amount, e.spent_on, e.method, e.description, e.receipt_file_path,
       e.voided_at, e.void_reason, acc.name as account_name,
       (s.id is not null) as is_settlement, t.full_name as counsellor_name
from finance.expenses e
join finance.accounts acc on acc.id = e.account_id
left join finance.counselor_settlements s on s.expense_id = e.id
left join core.therapists t on t.id = s.therapist_id
where (select sst.fn_i_can_any(array['Counselling', 'Manager']));

create or replace view api.cns_donations as
select d.id as donation_id, d.amount, d.donor_name, d.method, d.received_at, d.note, d.proof_file_path,
       d.voided_at, (d.amount - coalesce(a.used, 0)) as remaining
from finance.donations d
left join (select donation_id, sum(amount) as used from finance.donation_allocations
            where voided_at is null group by donation_id) a on a.donation_id = d.id
where (select sst.fn_i_can_any(array['Counselling', 'Manager']));

-- 6) the counsellor's file: exceptions, an apology, and everything a detail page needs ---------------
create or replace view api.cns_therapist_detail as
select t.id as therapist_id, t.person_id, p.person_code, t.full_name, t.phone, t.specialty, t.description, t.photo_path,
       t.accepts_individual, t.accepts_couple, t.min_age, t.max_age, t.married_only, t.is_active, t.archived_at,
       t.share_percent, t.notes,
       core.hourly_price_on(t.id, 'individual', current_date) as price_individual,
       core.hourly_price_on(t.id, 'couple', current_date) as price_couple,
       (select count(*) from core.availability a where a.therapist_id = t.id and a.is_active) as slots_count,
       (select count(*) from booking.bookings b where b.therapist_id = t.id and b.status = 'attended') as attended_total,
       (select count(*) from booking.bookings b where b.therapist_id = t.id and b.status in ('held','confirmed')
          and b.starts_at > now()) as upcoming_total,
       (select coalesce(sum(b.counselor_share_amount), 0) from booking.bookings b
          where b.therapist_id = t.id and b.status = 'attended') as earned_total,
       (select coalesce(sum(e.amount), 0) from finance.counselor_settlements s join finance.expenses e on e.id = s.expense_id
          where s.therapist_id = t.id and e.voided_at is null) as paid_total
from core.therapists t
left join prg.persons p on p.id = t.person_id
where (select sst.fn_i_can_any(array['Counselling', 'Manager']));

-- an apology: the counsellor cancels a whole window, and the centre handles the affected bookings
create or replace function api.cns_therapist_apology(
    p_therapist_id uuid, p_from timestamptz, p_to timestamptz, p_reason text default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v jsonb;
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    select coalesce(jsonb_agg(to_jsonb(x)), '[]'::jsonb) into v
    from booking.therapist_cancel(p_therapist_id, p_from, p_to, p_reason) x;
    return lkp.fn_ok('The affected bookings were cancelled.', jsonb_build_object('affected', v));
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- 7) beneficiaries: violations, and the archive permission ------------------------------------------
create or replace view api.cns_violations as
select v.id as violation_id, v.beneficiary_id, b.full_name as beneficiary_name, v.booking_id, v.kind,
       v.occurred_at, v.ban_until, v.waived_at, v.waive_reason,
       (v.waived_at is null and v.ban_until > now()) as is_active
from booking.violations v
join core.beneficiaries b on b.id = v.beneficiary_id
where (select sst.fn_i_can_any(array['Counselling', 'Manager']));

create or replace function api.cns_violation_waive_by_id(p_violation_id uuid, p_reason text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    perform booking.waive_violation(p_violation_id, p_reason);
    return lkp.fn_ok('Violation waived.');
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- the archive permission the centre keeps in its own table: give it to the counselling and combined accounts
insert into core.record_archive_permissions (auth_user_id, counselors, beneficiaries)
select s.auth_user_id, true, true
from sst.support_team s
where s.access_role in ('counselling', 'combined') and s.auth_user_id is not null
on conflict (auth_user_id) do update set counselors = true, beneficiaries = true;

create or replace view api.cns_my_permissions as
select (select sst.fn_i_can('Counselling')) as can_counselling,
       (select sst.fn_i_can('Manager'))     as can_combined,
       coalesce((core.my_archive_permissions() ->> 'beneficiaries')::boolean, false) as can_archive_beneficiaries,
       coalesce((core.my_archive_permissions() ->> 'counselors')::boolean, false)    as can_archive_counsellors;

-- 8) a session payment with its method and proof ----------------------------------------------------
create or replace function api.cns_payment_add2(
    p_booking_id uuid, p_amount numeric, p_method text, p_proof_path text default null, p_note text default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v uuid;
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    if p_method = 'transfer' and nullif(btrim(coalesce(p_proof_path, '')), '') is null then
        return lkp.fn_fail('proof_required', 'A transfer needs the screenshot of the transfer.');
    end if;
    v := finance.record_payment(p_booking_id, p_amount, p_method::finance.pay_method_t, nullif(btrim(p_proof_path), ''), p_note);
    return lkp.fn_ok('Payment recorded.', jsonb_build_object('payment_id', v));
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- 9) correcting attendance, and removing a waiting row ----------------------------------------------
create or replace function api.cns_attendance_correct(p_booking_id uuid, p_to text, p_reason text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    return booking.correct_attendance(p_booking_id, p_to, p_reason);
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_waiting_remove(p_waiting_id uuid)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    update booking.waiting_list set status = 'cancelled' where id = p_waiting_id;
    if not found then return lkp.fn_fail('not_found', 'Waiting row not found.'); end if;
    return lkp.fn_ok('Removed from the waiting list.');
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;


-- the archive door takes the app's wording for the two record kinds, and a primary phone replaces the old one
create or replace function api.cns_archive(p_kind text, p_id uuid, p_archived boolean)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_kind text;
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    v_kind := case lower(coalesce(p_kind, ''))
                when 'beneficiary' then 'beneficiaries'
                when 'beneficiaries' then 'beneficiaries'
                when 'مستفيد' then 'beneficiaries'
                when 'counsellor' then 'counselors'
                when 'counselor' then 'counselors'
                when 'counselors' then 'counselors'
                when 'مستشار' then 'counselors'
                else null end;
    if v_kind is null then return lkp.fn_fail('kind_invalid', 'Unknown kind of record.'); end if;
    perform core.set_record_archived(v_kind, p_id, p_archived);
    return lkp.fn_ok(case when p_archived then 'Archived.' else 'Restored.' end);
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_phone_add(p_beneficiary_id uuid, p_phone text, p_owner text default 'self', p_is_primary boolean default false)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_phone text := regexp_replace(coalesce(p_phone, ''), '[^0-9]', '', 'g');
begin
    if not sst.fn_i_can('Counselling') then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    if v_phone = '' then return lkp.fn_fail('phone_required', 'The phone is required.'); end if;
    if p_is_primary then
        update core.beneficiary_phones set is_primary = false
        where beneficiary_id = p_beneficiary_id and is_primary and phone <> v_phone;
    end if;
    insert into core.beneficiary_phones (beneficiary_id, phone, owner, is_primary)
    values (p_beneficiary_id, v_phone, p_owner::core.phone_owner_t, coalesce(p_is_primary, false))
    on conflict (beneficiary_id, phone) do update set is_primary = excluded.is_primary, owner = excluded.owner;
    return lkp.fn_ok('Phone added.');
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- 11) what the counselling screens read: the cancel source, the price history, the counsellor's slots ----
drop view if exists api.cns_today;
drop view if exists api.cns_sessions;
create view api.cns_sessions as
select s.booking_id, s.session_date, s.starts_at, s.ends_at, s.duration_minutes, s.status, s.session_type,
       s.beneficiary_id, s.beneficiary_name, s.beneficiary_age, s.therapist_id, s.therapist_name, s.room_name,
       s.amount_due, s.paid, s.funded, s.remaining, s.counselor_share_percent, s.counselor_share_amount,
       s.center_share_amount, be.person_id as beneficiary_person_id, t.person_id as therapist_person_id,  (select ph.phone from core.beneficiary_phones ph where ph.beneficiary_id = s.beneficiary_id
   order by ph.is_primary desc, ph.created_at limit 1) as beneficiary_phone,
       b.cancel_reason, b.is_late_cancel, b.cancelled_by, b.cancelled_at, b.hold_expires_at, b.source, b.created_at
from booking.v_sessions s
join booking.bookings b on b.id = s.booking_id
join core.beneficiaries be on be.id = s.beneficiary_id
join core.therapists t on t.id = s.therapist_id
where (select sst.fn_i_can_any(array['Counselling', 'Manager']));

create or replace view api.cns_today as
select * from api.cns_sessions where session_date = current_date;

drop view if exists api.cns_therapist_prices;
create view api.cns_therapist_prices as
select pr.id, pr.therapist_id, pr.session_type, pr.hourly_price, pr.effective_from, pr.reason, pr.created_at
from core.therapist_prices pr
where (select sst.fn_i_can_any(array['Counselling', 'Manager']));

drop view if exists api.cns_availability;
create view api.cns_availability as
select a.id as availability_id, a.therapist_id, a.kind, a.weekday, a.on_date, a.start_time, a.end_time,
       a.is_active, l.name as location_name
from core.availability a
left join core.locations l on l.id = a.location_id
where (select sst.fn_i_can_any(array['Counselling', 'Manager']));

drop view if exists api.cns_locations;
create view api.cns_locations as
select l.id, l.name from core.locations l
where (select sst.fn_i_can_any(array['Counselling', 'Manager']));

drop view if exists api.cns_beneficiary_phones;
create view api.cns_beneficiary_phones as
select ph.id, ph.beneficiary_id, ph.phone, ph.owner, ph.is_primary, ph.created_at
from core.beneficiary_phones ph
where (select sst.fn_i_can_any(array['Counselling', 'Manager']));

drop view if exists api.cns_beneficiary_violations;
create view api.cns_beneficiary_violations as
select v.id as violation_id, v.beneficiary_id, v.booking_id, v.kind, v.occurred_at, v.ban_until,
       v.waived_at, v.waive_reason, (v.waived_at is null and v.ban_until > now()) as is_active
from booking.violations v
where (select sst.fn_i_can_any(array['Counselling', 'Manager']));

-- 10) the audit log, the reports, and the staff role ------------------------------------------------
create or replace view api.cns_activity as
select l.id, l.created_at, l.action, l.table_name, l.record_id, l.actor, l.reason,
       a.full_name as admin_name
from audit.log l
left join core.admins a on a.id = l.admin_id
where (select sst.fn_i_can_any(array['Counselling', 'Manager']));

create or replace function api.cns_report_summary(p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
    if not sst.fn_i_can_any(array['Counselling', 'Manager']) then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    return finance.report_summary(p_from, p_to);
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_trends(p_from date default null, p_to date default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_from date := coalesce(p_from, current_date - 30); v_to date := coalesce(p_to, current_date);
begin
    if not sst.fn_i_can_any(array['Counselling', 'Manager']) then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    return finance.dashboard_trends(v_from, v_to);
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.cns_share_summary(p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
    if not sst.fn_i_can_any(array['Counselling', 'Manager']) then return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.'); end if;
    return finance.counselor_share_summary(p_from, p_to);
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- a manager can create an account with any of the three roles from the Staff screen
create or replace view api.staff_roles as
select code, name_ar, name_en, can_service, can_counselling, is_combined from sst.access_roles;

-- the Staff screen shows and picks the role, so the list carries it
drop view if exists api.staff_list;
create view api.staff_list as
select s.*, t.access_role
from sst.vw_staff_list s
join sst.support_team t on t.id = s.staff_id
where (select sst.fn_i_can('Manager'));

create or replace function api.staff_set_role(p_staff_id integer, p_role text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
begin
    if not sst.fn_i_can('Manager') then return lkp.fn_fail('manager_only', 'Only a manager can change an account''s role.'); end if;
    if not exists (select 1 from sst.access_roles where code = p_role) then return lkp.fn_fail('role_invalid', 'Unknown role.'); end if;
    if exists (select 1 from sst.support_team where id = p_staff_id and is_system_account) then
        return lkp.fn_fail('system_account', 'The automation account keeps its role.');
    end if;
    update sst.support_team set access_role = p_role where id = p_staff_id;
    if not found then return lkp.fn_fail('not_found', 'Account not found.'); end if;
    return lkp.fn_ok('Role saved.');
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

grant select on all tables in schema api to authenticated;
grant execute on all functions in schema api to authenticated;
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261226003500_merge_55_public_site_info.sql
-- =====================================================================================
begin;
-- =====================================================================================================
-- SUPPORT SERVICE + COUNSELLING  |  migration 55: THE PUBLIC SITE SHOWS AND ANSWERS ONLY
--   The public site is for display and questions: a visitor browses the courses and asks the assistant.
--   Booking, payment and the transfer proof are done by staff inside the system (unchanged).
--   So the site needs ONE more thing: the centre's own contact details + the sentence that says booking is
--   with the centre. They live in the settings (managers change them, no code change), and the site reads
--   them through a tiny public view that exposes nothing else.
-- =====================================================================================================

INSERT INTO lkp.app_settings (setting_key, setting_value, description) VALUES
    ('ContactPhone',    NULL, 'The centre phone shown on the public course site (blank = hidden)'),
    ('ContactWhatsapp', NULL, 'WhatsApp number for the public site, digits with country code, e.g. 201012345678 (blank = hidden)'),
    ('ContactAddress',  NULL, 'The centre address shown on the public course site (blank = hidden)'),
    ('BookingNote',     'الحجز والدفع بيتم مع المركز مباشرة. الموقع للعرض والأسئلة بس.',
                        'The sentence the public site shows instead of a booking button')
ON CONFLICT (setting_key) DO NOTHING;

-- the only public row of settings: name + contact + the booking sentence. Nothing else leaves the database.
CREATE OR REPLACE VIEW api.public_site_info AS
SELECT coalesce(nullif(btrim((SELECT setting_value FROM lkp.app_settings WHERE setting_key = 'OrganizationName')), ''), '') AS org_name,
       nullif(btrim((SELECT setting_value FROM lkp.app_settings WHERE setting_key = 'ContactPhone')), '')    AS phone,
       nullif(btrim((SELECT setting_value FROM lkp.app_settings WHERE setting_key = 'ContactWhatsapp')), '') AS whatsapp,
       nullif(btrim((SELECT setting_value FROM lkp.app_settings WHERE setting_key = 'ContactAddress')), '')  AS address,
       coalesce(nullif(btrim((SELECT setting_value FROM lkp.app_settings WHERE setting_key = 'BookingNote')), ''),
                'الحجز والدفع بيتم مع المركز مباشرة.') AS booking_note;
GRANT SELECT ON api.public_site_info TO anon, authenticated;

COMMENT ON VIEW api.public_site_info IS
    'The public course site: the centre name, its contact details and the booking sentence. No personal data.';
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261227000100_public_counsellors.sql
-- =====================================================================================
begin;
-- =====================================================================================================
--  install/4_public_site_counsellors.sql
--  Adds to a database that ALREADY has the merge (his live project):
--    * api.public_counsellors — the counsellors the public site may show (display fields only)
--    * the two WhatsApp numbers in the settings, and in api.public_site_info
--    * the smallest Storage change that lets the public site show the counsellor photos:
--      a read policy for visitors on the "center-counselor-photos" bucket, limited to the photos of an
--      ACTIVE counsellor. Nothing else in that bucket, and no other bucket, becomes readable.
--
--  Safe to run twice: every statement is idempotent (if not exists / create or replace / on conflict).
--  Run it in the Supabase SQL Editor as one paste. It prints NOTICEs and ends with a check query.
-- =====================================================================================================

-- ---------- 1. the two numbers live in the settings, never in the code ----------
insert into lkp.app_settings (setting_key, setting_value, description) values
    ('CoursesWhatsapp',     '201205172552', 'The courses WhatsApp number shown on the public site (digits with country code)'),
    ('CounsellingWhatsapp', '201069978575', 'The counselling WhatsApp number shown on the public site (digits with country code)')
on conflict (setting_key) do update
    set description = excluded.description,
        -- the courses number is set once here; a value the owner already typed is never overwritten
        setting_value = coalesce(lkp.app_settings.setting_value, excluded.setting_value);

-- ---------- 2. what the public site may show about a counsellor ----------
create or replace view api.public_counsellors as
select t.id                as counsellor_id,
       btrim(t.full_name)  as full_name,
       t.specialty::text   as specialty,
       case t.specialty::text
           when 'counseling'    then 'استشارات'
           when 'mental_health' then 'صحة نفسية'
           when 'nutrition'     then 'تغذية'
           else 'استشارات' end                     as specialty_ar,
       case t.specialty::text
           when 'counseling'    then 'Counselling'
           when 'mental_health' then 'Mental health'
           when 'nutrition'     then 'Nutrition'
           else 'Counselling' end                  as specialty_en,
       nullif(btrim(coalesce(t.description, '')), '') as description,
       t.photo_path,
       t.accepts_individual,
       t.accepts_couple,
       t.min_age,
       t.max_age,
       t.married_only,
       core.hourly_price_on(t.id, 'individual', current_date) as price_individual,
       core.hourly_price_on(t.id, 'couple',     current_date) as price_couple
from core.therapists t
where t.is_active
  and t.archived_at is null
  and btrim(t.full_name) <> '';
-- NOTE: no phone, no e-mail, no national id, no schedule, no share, no beneficiary data. Display fields only.
revoke all on api.public_counsellors from public;
grant select on api.public_counsellors to anon, authenticated;

comment on view api.public_counsellors is
    'The public site: an active counsellor''s name, photo and what a visitor needs to choose. No contact or financial data.';

-- ---------- 3. the two numbers reach the site through the same public row ----------
create or replace view api.public_site_info as
select coalesce(nullif(btrim((select setting_value from lkp.app_settings where setting_key = 'OrganizationName')), ''), '') as org_name,
       nullif(btrim((select setting_value from lkp.app_settings where setting_key = 'ContactPhone')), '')        as phone,
       nullif(btrim((select setting_value from lkp.app_settings where setting_key = 'ContactWhatsapp')), '')     as whatsapp,
       nullif(btrim((select setting_value from lkp.app_settings where setting_key = 'ContactAddress')), '')      as address,
       coalesce(nullif(btrim((select setting_value from lkp.app_settings where setting_key = 'BookingNote')), ''),
                'الحجز والدفع بيتم مع المركز مباشرة.') as booking_note,
       nullif(regexp_replace(coalesce((select setting_value from lkp.app_settings where setting_key = 'CoursesWhatsapp'), ''), '[^0-9]', '', 'g'), '')     as courses_whatsapp,
       nullif(regexp_replace(coalesce((select setting_value from lkp.app_settings where setting_key = 'CounsellingWhatsapp'), ''), '[^0-9]', '', 'g'), '') as counselling_whatsapp;
grant select on api.public_site_info to anon, authenticated;

-- ---------- 4. the counsellor photos ----------
-- The bucket stays PRIVATE. A visitor may read one object only if that object is the photo of an ACTIVE
-- counsellor — decided by a SECURITY DEFINER function, so the visitor never needs any right on the tables.
create or replace function api.fn_public_counsellor_photo(p_name text) returns boolean
language sql stable security definer set search_path = '' as $$
    select exists (
        select 1 from core.therapists t
        where t.photo_path = p_name
          and t.is_active
          and t.archived_at is null)
$$;
revoke all on function api.fn_public_counsellor_photo(text) from public;
grant execute on function api.fn_public_counsellor_photo(text) to anon, authenticated;

do $storage$
begin
    if to_regclass('storage.objects') is null then
        raise notice 'No Storage in this database: skipped the photo policy (nothing else to do).';
        return;
    end if;
    if not exists (select 1 from storage.buckets where id = 'center-counselor-photos') then
        raise notice 'The bucket center-counselor-photos does not exist here: skipped the photo policy.';
        return;
    end if;
    -- only the photos of active counsellors, only this bucket, and only reading
    if not exists (select 1 from pg_policies
                   where schemaname = 'storage' and tablename = 'objects' and policyname = 'counsellor_photos_public_read') then
        execute $p$create policy counsellor_photos_public_read on storage.objects for select to anon, authenticated
                 using (bucket_id = 'center-counselor-photos' and api.fn_public_counsellor_photo(name))$p$;
    end if;
    raise notice 'Photo policy ready: visitors can read the photos of active counsellors only.';
end $storage$;

-- ---------- 5. check ----------
do $$
declare v_c integer; v_courses text; v_cns text;
begin
    select count(*) into v_c from api.public_counsellors;
    select courses_whatsapp, counselling_whatsapp into v_courses, v_cns from api.public_site_info;
    raise notice 'public counsellors: % | courses whatsapp: % | counselling whatsapp: %',
        v_c, coalesce(v_courses, '(not set)'), coalesce(v_cns, '(not set — set CounsellingWhatsapp)');
    if v_c = 0 then
        raise notice 'NOTE: no counsellor is active yet, so the counsellors section will be empty until you activate them.';
    end if;
    raise notice 'MIGRATION 4 COMPLETE.';
end $$;
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261227000200_merge_62_staff_extra_permissions.sql
-- =====================================================================================
begin;
-- =====================================================================================================
-- SUPPORT SERVICE + COUNSELLING  |  migration 62: the rest of the permissions (Managers -> Permissions)
--
--   The three switches of migration 23 cover the courses only. The Support Service accounts also need,
--   each one separately:
--     4. Add people              (can_add_people)        - the People screen
--     5. Book a course           (can_book_course)       - a new enrollment
--
--   Both start ON (that is what a Support Service account could already do: nothing is taken away), and
--   both are switches a manager can turn off per account. The Support Service accounts stay out of the
--   centre completely: no counselling screen, no counsellor, no centre beneficiary.
--
--   This migration also lifts lkp.code_counters to the codes already in the tables: the seeded and
--   imported courses wrote C-001 / S-004 straight in without moving the counter, so the FIRST new course
--   collided with an existing code and could not be saved.
-- =====================================================================================================

-- ---------- 1. the four switches ----------
ALTER TABLE sst.support_team
    ADD COLUMN IF NOT EXISTS can_add_people  boolean NOT NULL DEFAULT true,
    ADD COLUMN IF NOT EXISTS can_book_course boolean NOT NULL DEFAULT true;

COMMENT ON COLUMN sst.support_team.can_add_people      IS 'May add a person (People screen).';
COMMENT ON COLUMN sst.support_team.can_book_course     IS 'May make a new course booking (enrollment).';

-- ---------- 2. access check: + the four names ----------
CREATE OR REPLACE FUNCTION sst.fn_has_access(p_staff_id integer, p_app text) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
    SELECT coalesce((
        SELECT CASE p_app
                   WHEN 'Any'         THEN true
                   WHEN 'Service'     THEN s.can_use_service_app
                   WHEN 'Counselling' THEN s.can_use_counselling_app
                   WHEN 'Manager'     THEN s.user_level_id = 1 AND NOT s.is_system_account
                   WHEN 'Instructor'  THEN s.person_id IS NOT NULL AND EXISTS (
                                               SELECT 1 FROM prg.person_roles pr JOIN lkp.person_roles lr ON lr.id = pr.role_id
                                               WHERE pr.person_id = s.person_id AND lr.role_name = 'Instructor')
                   -- sign-in to the course pages part (unchanged: the page lists then show only what is allowed)
                   WHEN 'CourseSite'  THEN s.can_use_service_app OR (s.user_level_id = 1 AND NOT s.is_system_account)
                                           OR (s.person_id IS NOT NULL AND EXISTS (
                                               SELECT 1 FROM prg.person_roles pr JOIN lkp.person_roles lr ON lr.id = pr.role_id
                                               WHERE pr.person_id = s.person_id AND lr.role_name = 'Instructor'))
                   -- the permissions given on the Permissions page (managers: always)
                   WHEN 'PagesEdit'     THEN (s.user_level_id = 1 AND NOT s.is_system_account) OR (s.can_use_service_app AND s.can_edit_course_pages)
                   WHEN 'PagesPublish'  THEN (s.user_level_id = 1 AND NOT s.is_system_account) OR (s.can_use_service_app AND s.can_publish_course_pages)
                   WHEN 'CoursesManage' THEN (s.user_level_id = 1 AND NOT s.is_system_account) OR (s.can_use_service_app AND s.can_manage_courses)
                   WHEN 'RoundsManage'  THEN (s.user_level_id = 1 AND NOT s.is_system_account) OR (s.can_use_service_app AND s.can_manage_rounds)
                   WHEN 'PagesImages'   THEN (s.user_level_id = 1 AND NOT s.is_system_account) OR (s.can_use_service_app AND s.can_edit_course_pages)
                                             OR (s.person_id IS NOT NULL AND EXISTS (
                                                 SELECT 1 FROM prg.person_roles pr JOIN lkp.person_roles lr ON lr.id = pr.role_id
                                                 WHERE pr.person_id = s.person_id AND lr.role_name = 'Instructor'))
                   -- migration 62: people and booking (the Support Service accounts' own switches)
                   WHEN 'PeopleAdd'         THEN (s.user_level_id = 1 AND NOT s.is_system_account) OR s.can_add_people
                   WHEN 'BookCourse'        THEN (s.user_level_id = 1 AND NOT s.is_system_account) OR (s.can_use_service_app AND s.can_book_course)
                   ELSE false END
        FROM sst.support_team s WHERE s.id = p_staff_id AND s.is_active), false)
$$;

-- ---------- 3. the rules follow the switches ----------
DO $patch$
DECLARE v_def text; v_new text;
BEGIN
    -- adding a person: still needs a signed-in staff member, then the permission
    v_def := pg_get_functiondef('prg.create_person'::regproc);
    v_new := replace(v_def,
        'IF NOT sst.fn_has_access(p_by, ''Any'') THEN RETURN lkp.fn_fail(''sign_in_again'', ''Please sign in again (unknown or disabled user).''); END IF;',
        'IF NOT sst.fn_has_access(p_by, ''Any'') THEN RETURN lkp.fn_fail(''sign_in_again'', ''Please sign in again (unknown or disabled user).''); END IF;' || chr(10) ||
        '    IF NOT sst.fn_has_access(p_by, ''PeopleAdd'') THEN RETURN lkp.fn_fail(''people_not_allowed'', ''You do not have permission to add people.''); END IF;');
    IF v_new = v_def THEN
        IF position('people_not_allowed' IN v_def) > 0 THEN v_new := v_def;   -- already patched
        ELSE RAISE EXCEPTION 'migration 62: create_person check not found'; END IF;
    END IF;
    EXECUTE v_new;

    -- a new booking: the "book a course" permission (a Support Service account)
    v_def := pg_get_functiondef('prg.create_enrollment'::regproc);
    v_new := replace(v_def, 'sst.fn_has_access(p_by, ''Service'')', 'sst.fn_has_access(p_by, ''BookCourse'')');
    IF v_new = v_def THEN
        IF position('BookCourse' IN v_def) > 0 THEN v_new := v_def;           -- already patched
        ELSE RAISE EXCEPTION 'migration 62: create_enrollment check not found'; END IF;
    END IF;
    EXECUTE v_new;
END $patch$;

-- ---------- 5. the rule of the Permissions page: seven switches ----------
DROP FUNCTION IF EXISTS api.staff_permissions_set(integer, boolean, boolean, boolean);
DROP FUNCTION IF EXISTS sst.set_staff_permissions(integer, boolean, boolean, boolean, integer);
DROP FUNCTION IF EXISTS api.staff_permissions_set(integer, boolean, boolean, boolean, boolean, boolean);
DROP FUNCTION IF EXISTS sst.set_staff_permissions(integer, boolean, boolean, boolean, boolean, boolean, integer);
DROP FUNCTION IF EXISTS sst.set_staff_permissions(integer, boolean, boolean, boolean, boolean, boolean, boolean, boolean, integer);
DROP FUNCTION IF EXISTS api.staff_permissions_set(integer, boolean, boolean, boolean, boolean, boolean, boolean, boolean);

CREATE OR REPLACE FUNCTION sst.set_staff_permissions(
    p_staff_id          integer,
    p_manage_courses    boolean,
    p_manage_rounds     boolean,
    p_course_pages      boolean,          -- edit AND publish course pages
    p_add_people        boolean DEFAULT true,
    p_book_course       boolean DEFAULT true,
    p_by                integer DEFAULT NULL
) RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE s record;
BEGIN
    IF NOT sst.fn_has_access(p_by, 'Manager') THEN RETURN lkp.fn_fail('manager_only', 'Only a manager can change permissions.'); END IF;
    SELECT * INTO s FROM sst.support_team WHERE id = p_staff_id AND NOT is_system_account FOR UPDATE;
    IF s.id IS NULL THEN RETURN lkp.fn_fail('user_not_found', 'User not found.'); END IF;
    IF s.user_level_id = 1 THEN RETURN lkp.fn_fail('manager_has_all', 'A manager already has every permission.'); END IF;
    IF NOT s.can_use_service_app AND (coalesce(p_manage_courses, false) OR coalesce(p_manage_rounds, false)
                                      OR coalesce(p_course_pages, false) OR coalesce(p_add_people, false)
                                      OR coalesce(p_book_course, false)) THEN
        RETURN lkp.fn_fail('needs_service_part', 'Give this user the Support Service part first.');
    END IF;
    UPDATE sst.support_team
       SET can_manage_courses       = coalesce(p_manage_courses, false),
           can_manage_rounds        = coalesce(p_manage_rounds, false),
           can_edit_course_pages    = coalesce(p_course_pages, false),
           can_publish_course_pages = coalesce(p_course_pages, false),
           can_add_people           = coalesce(p_add_people, true),
           can_book_course          = coalesce(p_book_course, true),
           modified_by_id           = p_by
     WHERE id = p_staff_id;
    RETURN lkp.fn_ok('Permissions saved.');
END $$;
REVOKE ALL ON FUNCTION sst.set_staff_permissions(integer, boolean, boolean, boolean, boolean, boolean, integer) FROM PUBLIC;
SELECT lkp.make_api_wrapper('staff_permissions_set');

-- ---------- 6. views: + the two switches ----------
--    (dropped and rebuilt: a view cannot lose a column, and this file must be safe to run twice)
DROP VIEW IF EXISTS api.staff_list;
DROP VIEW IF EXISTS sst.vw_staff_list;
DROP VIEW IF EXISTS api.me;

CREATE VIEW sst.vw_staff_list AS
SELECT s.id AS staff_id, s.user_code, s.username, s.full_name, s.email, s.user_level_id, ul.level_name AS user_level,
       s.can_use_service_app, s.can_use_counselling_app, s.must_change_password, s.last_login_at, s.password_changed_at,
       s.join_date, s.last_working_date, s.is_system_account, s.is_active, s.person_id,
       s.can_edit_course_pages, s.can_publish_course_pages, s.can_manage_courses, s.can_manage_rounds,
       s.access_role, s.can_add_people, s.can_book_course
FROM sst.support_team s JOIN lkp.user_levels ul ON ul.id = s.user_level_id;

CREATE VIEW api.staff_list AS
SELECT staff_id, user_code, username, full_name, email, user_level_id, user_level, can_use_service_app, can_use_counselling_app,
       must_change_password, last_login_at, password_changed_at, join_date, last_working_date, is_system_account, is_active, person_id,
       can_edit_course_pages, can_publish_course_pages, can_manage_courses, can_manage_rounds,
       access_role, can_add_people, can_book_course
FROM sst.vw_staff_list
WHERE NOT is_system_account AND (SELECT sst.fn_i_can('Manager'));

CREATE VIEW api.me AS
SELECT s.id AS staff_id, s.user_code, s.username, s.full_name, s.email, s.user_level_id,
       ul.level_name AS user_level, ul.name_ar AS user_level_ar,
       s.user_level_id = 1 AS is_manager,
       s.access_role, ar.name_ar AS access_role_ar, ar.name_en AS access_role_en,
       ar.can_service, ar.can_counselling, ar.is_combined,
       s.can_use_service_app, s.can_use_counselling_app, s.must_change_password, s.last_login_at,
       (sst.fn_i_can('PagesEdit') OR sst.fn_i_can('PagesPublish') OR sst.fn_i_can('CoursesManage')
        OR sst.fn_i_can('RoundsManage') OR sst.fn_i_can('Instructor')) AS can_edit_pages,
       sst.fn_i_can('Instructor') AS is_instructor,
       sst.fn_i_can('PagesEdit') AS can_write_pages,
       sst.fn_i_can('PagesPublish') AS can_publish_pages,
       sst.fn_i_can('CoursesManage') AS can_manage_courses,
       sst.fn_i_can('RoundsManage') AS can_manage_rounds,
       s.person_id,
       sst.fn_i_can('PeopleAdd') AS can_add_people,
       sst.fn_i_can('BookCourse') AS can_book_course
FROM sst.support_team s
JOIN lkp.user_levels ul ON ul.id = s.user_level_id
JOIN sst.access_roles ar ON ar.code = s.access_role
WHERE s.id = sst.fn_current_staff_id();

GRANT SELECT ON api.me, api.staff_list TO authenticated;
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261227000400_merge_63_combined_for_receptionist.sql
-- =====================================================================================
begin;
-- =====================================================================================================
-- 63. The combined report for the combined receptionist too, and the monthly series behind its charts.
--
--    Until now api.combined_report answered only a manager (fn_i_can('Manager')), so the combined
--    receptionist's own dashboard came back empty. The gate is now: a manager, or an active account
--    whose access role is 'combined' and who is not a manager (the combined receptionist).
--    api.combined_monthly is new: one row per month for the four charts.
--    Safe to run twice.
-- =====================================================================================================

-- 63.1 who counts as the combined receptionist (not a manager, both parts)
create or replace function sst.fn_combined_viewer(p_staff_id integer default null) returns boolean
language sql stable security definer set search_path = '' as $$
    select coalesce((select s.is_active
                            and s.user_level_id <> 1
                            and s.access_role = 'combined'
                       from sst.support_team s
                      where s.id = coalesce(p_staff_id, sst.fn_current_staff_id())), false)
$$;
revoke all on function sst.fn_combined_viewer(integer) from public;

-- 63.2 the same report, opened to the combined receptionist
create or replace function api.combined_report(p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
    v jsonb;
begin
    if not (sst.fn_i_can('Manager') or sst.fn_combined_viewer()) then
        return lkp.fn_fail('not_allowed', 'The combined report is for the combined accounts only.');
    end if;

    select jsonb_build_object(
        'from', p_from, 'to', p_to,
        'money', jsonb_build_object(
            'service_income',      coalesce((select sum(amount) from fin.ledger_entries
                                              where department_id = 1 and cash_flow_type_id = 1 and not is_voided
                                                and entry_date between p_from and p_to), 0),
            'service_expense',     coalesce((select sum(amount) from fin.ledger_entries
                                              where department_id = 1 and cash_flow_type_id = 2 and not is_voided
                                                and entry_date between p_from and p_to), 0),
            'counselling_income',  coalesce((select sum(amount) from fin.ledger_entries
                                              where department_id = 2 and cash_flow_type_id = 1 and not is_voided
                                                and entry_date between p_from and p_to), 0),
            'counselling_expense', coalesce((select sum(amount) from fin.ledger_entries
                                              where department_id = 2 and cash_flow_type_id = 2 and not is_voided
                                                and entry_date between p_from and p_to), 0),
            'shared_expense',      coalesce((select sum(amount) from fin.ledger_entries
                                              where department_id = 3 and cash_flow_type_id = 2 and not is_voided
                                                and entry_date between p_from and p_to), 0),
            'counselling_outstanding', coalesce((select sum(greatest(remaining, 0)) from finance.v_booking_funding f
                                              join booking.bookings b on b.id = f.booking_id
                                              where b.status in ('confirmed', 'attended')
                                                and b.starts_at::date between p_from and p_to), 0),
            'courses_outstanding', coalesce((select sum(greatest(balance_due, 0)) from fin.vw_enrollment_balances
                                              where applied_at::date between p_from and p_to), 0)
        ),
        'courses', jsonb_build_object(
            'new_enrollments', coalesce((select count(*) from prg.enrollments where applied_at::date between p_from and p_to), 0),
            'confirmed',       coalesce((select count(*) from prg.enrollments where confirmed_at::date between p_from and p_to), 0),
            'graduated',       coalesce((select count(*) from prg.enrollments where completed_at::date between p_from and p_to), 0),
            'rounds_running',  coalesce((select count(*) from prg.rounds where round_status_id = 3), 0),
            'active_learners', coalesce((select count(distinct person_id) from prg.enrollments where is_active and status_id in (2, 3)), 0)
        ),
        'counselling', jsonb_build_object(
            'sessions',        coalesce((select count(*) from booking.bookings
                                           where starts_at::date between p_from and p_to), 0),
            'attended',        coalesce((select count(*) from booking.bookings
                                           where status = 'attended' and starts_at::date between p_from and p_to), 0),
            'no_show',         coalesce((select count(*) from booking.bookings
                                           where status = 'no_show' and starts_at::date between p_from and p_to), 0),
            'cancelled',       coalesce((select count(*) from booking.bookings
                                           where status in ('cancelled', 'cancelled_by_therapist', 'expired')
                                             and starts_at::date between p_from and p_to), 0),
            'new_clients',     coalesce((select count(distinct beneficiary_id) from booking.bookings
                                           where starts_at::date between p_from and p_to
                                             and beneficiary_id not in (select beneficiary_id from booking.bookings
                                                                         where starts_at < date_trunc('day', p_from::timestamp))), 0),
            'active_counsellors', coalesce((select count(*) from core.therapists where is_active and archived_at is null), 0),
            'waiting',         coalesce((select count(*) from booking.waiting_list where status = 'waiting'), 0)
        ),
        'people', jsonb_build_object(
            'total',       (select count(*) from prg.persons where is_active),
            'with_courses', (select count(distinct person_id) from prg.enrollments where is_active),
            'with_sessions', (select count(distinct be.person_id) from booking.bookings b join core.beneficiaries be on be.id = b.beneficiary_id where be.person_id is not null),
            'both',        (select count(*) from prg.persons p
                             where exists (select 1 from prg.enrollments e where e.person_id = p.id and e.is_active)
                               and exists (select 1 from core.beneficiaries b join booking.bookings bk on bk.beneficiary_id = b.id
                                            where b.person_id = p.id))
        )
    ) into v;

    return lkp.fn_ok('ok', v);
exception when others then
    return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- 63.3 the monthly series: one row per month, both lines, plus the sessions that took place
create or replace function api.combined_monthly(p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
    v jsonb;
begin
    if not (sst.fn_i_can('Manager') or sst.fn_combined_viewer()) then
        return lkp.fn_fail('not_allowed', 'The combined report is for the combined accounts only.');
    end if;

    with months as (
        select generate_series(date_trunc('month', p_from::timestamp),
                               date_trunc('month', p_to::timestamp),
                               interval '1 month')::date as month
    ),
    money as (
        select date_trunc('month', l.entry_date)::date as month,
               l.department_id,
               sum(l.amount) filter (where l.cash_flow_type_id = 1) as income,
               sum(l.amount) filter (where l.cash_flow_type_id = 2) as expense
        from fin.ledger_entries l
        where not l.is_voided and l.entry_date between p_from and p_to
        group by 1, 2
    ),
    sessions as (
        select date_trunc('month', b.starts_at)::date as month, count(*) as attended
        from booking.bookings b
        where b.status = 'attended' and b.starts_at::date between p_from and p_to
        group by 1
    )
    select coalesce(jsonb_agg(jsonb_build_object(
               'month',              m.month,
               'service_income',     coalesce(si.income, 0),
               'service_expense',    coalesce(si.expense, 0),
               'counselling_income', coalesce(ci.income, 0),
               'counselling_expense', coalesce(ci.expense, 0),
               'shared_expense',     coalesce(sh.expense, 0),
               'sessions_attended',  coalesce(ss.attended, 0)
           ) order by m.month), '[]'::jsonb)
      into v
      from months m
      left join money si on si.month = m.month and si.department_id = 1
      left join money ci on ci.month = m.month and ci.department_id = 2
      left join money sh on sh.month = m.month and sh.department_id = 3
      left join sessions ss on ss.month = m.month;

    return jsonb_build_object('ok', true, 'from', p_from, 'to', p_to, 'months', v);
end $$;
revoke all on function api.combined_monthly(date, date) from public;
grant execute on function api.combined_monthly(date, date) to authenticated;
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261227000500_merge_64_combined_staff_admin.sql
-- =====================================================================================
begin;
-- =====================================================================================================
-- 64. The combined account adds and removes the two lines' accounts (the Staff screen).
--
--     He asked: "the combined accounts get the right to remove an admin or add an admin, for the
--     counselling or for the support" - from the site itself, not from the Supabase dashboard.
--
--     What this file does, in the database (the browser is not what protects it):
--       1. one new access name, 'StaffManage': a manager, or a combined account that is not a manager;
--       2. sst.update_staff   - the combined account may edit / disable / enable an account of the two
--                               lines only. It may not touch a manager, another combined account, or
--                               itself, and it may not make anyone a manager.
--       3. api.staff_set_role - the same limits on the role: the two lines only, never "combined".
--       4. api.staff_list     - the list opens for the combined account (it is the screen it needs).
--       5. api.me             - + can_manage_staff, so the screen and the server part agree.
--     The manager's own rights are untouched: every branch below is either the same as before or
--     wider only for the combined account.
--
--     The manager-only checks still use fn_i_can('Manager'); the combined branch uses the same rule
--     as the combined report (fn_combined_viewer: access role 'combined', active, not a manager).
--     Safe to run twice.
-- =====================================================================================================

-- ---------- 64.1 who counts as the combined account (same body as migration 63, so this file also
--                 works if 63 has not been run yet) ----------
create or replace function sst.fn_combined_viewer(p_staff_id integer default null) returns boolean
language sql stable security definer set search_path = '' as $$
    select coalesce((select s.is_active
                            and s.user_level_id <> 1
                            and s.access_role = 'combined'
                       from sst.support_team s
                      where s.id = coalesce(p_staff_id, sst.fn_current_staff_id())), false)
$$;
revoke all on function sst.fn_combined_viewer(integer) from public;

-- ---------- 64.2 the access check: + 'StaffManage' ----------
create or replace function sst.fn_has_access(p_staff_id integer, p_app text) returns boolean
language sql stable security definer set search_path = '' as $$
    select coalesce((
        select case p_app
                   when 'Any'         then true
                   when 'Service'     then s.can_use_service_app
                   when 'Counselling' then s.can_use_counselling_app
                   when 'Manager'     then s.user_level_id = 1 and not s.is_system_account
                   when 'Instructor'  then s.person_id is not null and exists (
                                               select 1 from prg.person_roles pr join lkp.person_roles lr on lr.id = pr.role_id
                                               where pr.person_id = s.person_id and lr.role_name = 'Instructor')
                   -- sign-in to the course pages part (unchanged: the page lists then show only what is allowed)
                   when 'CourseSite'  then s.can_use_service_app or (s.user_level_id = 1 and not s.is_system_account)
                                           or (s.person_id is not null and exists (
                                               select 1 from prg.person_roles pr join lkp.person_roles lr on lr.id = pr.role_id
                                               where pr.person_id = s.person_id and lr.role_name = 'Instructor'))
                   -- the permissions given on the Permissions page (managers: always)
                   when 'PagesEdit'     then (s.user_level_id = 1 and not s.is_system_account) or (s.can_use_service_app and s.can_edit_course_pages)
                   when 'PagesPublish'  then (s.user_level_id = 1 and not s.is_system_account) or (s.can_use_service_app and s.can_publish_course_pages)
                   when 'CoursesManage' then (s.user_level_id = 1 and not s.is_system_account) or (s.can_use_service_app and s.can_manage_courses)
                   when 'RoundsManage'  then (s.user_level_id = 1 and not s.is_system_account) or (s.can_use_service_app and s.can_manage_rounds)
                   when 'PagesImages'   then (s.user_level_id = 1 and not s.is_system_account) or (s.can_use_service_app and s.can_edit_course_pages)
                                             or (s.person_id is not null and exists (
                                                 select 1 from prg.person_roles pr join lkp.person_roles lr on lr.id = pr.role_id
                                                 where pr.person_id = s.person_id and lr.role_name = 'Instructor'))
                   -- migration 62: people and booking (the Support Service accounts' own switches)
                   when 'PeopleAdd'         then (s.user_level_id = 1 and not s.is_system_account) or s.can_add_people
                   when 'BookCourse'        then (s.user_level_id = 1 and not s.is_system_account) or (s.can_use_service_app and s.can_book_course)
                   -- migration 64: the Staff screen (add / edit / disable an account of the two lines)
                   when 'StaffManage'       then (s.user_level_id = 1 and not s.is_system_account)
                                                or (s.is_active and not s.is_system_account
                                                    and s.access_role = 'combined' and s.user_level_id <> 1)
                   else false end
        from sst.support_team s where s.id = p_staff_id and s.is_active), false)
$$;

-- ---------- 64.3 changing an account: the manager as before, the combined account on the two lines only ----------
create or replace function sst.update_staff(
    p_staff_id                integer,
    p_full_name               text    default null,
    p_email                   text    default null,
    p_user_level_id           integer default null,
    p_can_use_service_app     boolean default null,
    p_can_use_counselling_app boolean default null,
    p_is_active               boolean default null,
    p_last_working_date       date    default null,
    p_by                      integer default null)
returns jsonb language plpgsql volatile set search_path = '' as $$
declare v_level integer; v_active boolean; v_is_manager boolean;
begin
    if not sst.fn_has_access(p_by, 'StaffManage') then
        return lkp.fn_fail('manager_only', 'Only a manager or a combined account can change users.');
    end if;
    if not exists (select 1 from sst.support_team where id = p_staff_id and not is_system_account) then
        return lkp.fn_fail('user_not_found', 'User not found.');
    end if;

    v_is_manager := sst.fn_has_access(p_by, 'Manager');

    -- a combined account: the two lines only, never a manager, never another combined account, never itself
    if not v_is_manager then
        if p_staff_id = p_by then
            return lkp.fn_fail('own_account', 'You cannot change your own account.');
        end if;
        if p_user_level_id = 1 then
            return lkp.fn_fail('manager_only', 'Only a manager can make an account a manager.');
        end if;
        if exists (select 1 from sst.support_team
                    where id = p_staff_id and (user_level_id = 1 or access_role = 'combined')) then
            return lkp.fn_fail('manager_only', 'Only a manager can change a manager or a combined account.');
        end if;
    end if;

    p_full_name := nullif(btrim(p_full_name), '');
    p_email     := nullif(lower(btrim(p_email)), '');
    if p_user_level_id is not null and not exists (select 1 from lkp.user_levels where id = p_user_level_id) then
        return lkp.fn_fail('level_invalid', 'Invalid user level.');
    end if;
    if p_email is not null and p_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
        return lkp.fn_fail('email_invalid', 'The e-mail address is not valid.');
    end if;
    if p_email is not null and exists (select 1 from sst.support_team where lower(email) = p_email and id <> p_staff_id) then
        return lkp.fn_fail('email_taken', 'Another user already has this e-mail.');
    end if;

    select coalesce(p_user_level_id, user_level_id), coalesce(p_is_active, is_active) into v_level, v_active
    from sst.support_team where id = p_staff_id;
    if (v_level <> 1 or not v_active)
       and not exists (select 1 from sst.support_team where user_level_id = 1 and is_active and not is_system_account and id <> p_staff_id) then
        return lkp.fn_fail('last_manager', 'This is the last active manager - the change would lock everyone out of the Managers part.');
    end if;

    update sst.support_team
       set full_name               = coalesce(p_full_name, full_name),
           email                   = coalesce(p_email, email),
           user_level_id           = v_level,
           can_use_service_app     = coalesce(p_can_use_service_app, can_use_service_app),
           can_use_counselling_app = coalesce(p_can_use_counselling_app, can_use_counselling_app),
           is_active               = v_active,
           last_working_date       = coalesce(p_last_working_date, last_working_date),
           modified_by_id          = p_by
     where id = p_staff_id;
    return lkp.fn_ok(case when not v_active then 'User disabled.' else 'User updated.' end);
exception when unique_violation or check_violation then
    return lkp.fn_fail_from_error(sqlstate, sqlerrm);
end $$;

-- ---------- 64.4 the role of an account: the two lines only for the combined account ----------
create or replace function api.staff_set_role(p_staff_id integer, p_role text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_is_manager boolean;
begin
    if not sst.fn_i_can('StaffManage') then
        return lkp.fn_fail('manager_only', 'Only a manager or a combined account can change an account''s role.');
    end if;
    if not exists (select 1 from sst.access_roles where code = p_role) then
        return lkp.fn_fail('role_invalid', 'Unknown role.');
    end if;
    if exists (select 1 from sst.support_team where id = p_staff_id and is_system_account) then
        return lkp.fn_fail('system_account', 'The automation account keeps its role.');
    end if;

    v_is_manager := sst.fn_i_can('Manager');
    if not v_is_manager then
        -- a combined account: the two lines only, and never a manager's or another combined account's row
        if p_role not in ('support_service', 'counselling') then
            return lkp.fn_fail('manager_only', 'A combined account can only set the two lines'' roles.');
        end if;
        if p_staff_id = sst.fn_current_staff_id() then
            return lkp.fn_fail('own_account', 'You cannot change your own role.');
        end if;
        if exists (select 1 from sst.support_team
                    where id = p_staff_id and (user_level_id = 1 or access_role = 'combined')) then
            return lkp.fn_fail('manager_only', 'Only a manager can change a manager or a combined account.');
        end if;
    end if;

    update sst.support_team set access_role = p_role where id = p_staff_id;
    if not found then return lkp.fn_fail('not_found', 'Account not found.'); end if;
    return lkp.fn_ok('Role saved.');
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- ---------- 64.5 the list of accounts opens for the combined account ----------
drop view if exists api.staff_list;
create view api.staff_list as
select staff_id, user_code, username, full_name, email, user_level_id, user_level, can_use_service_app, can_use_counselling_app,
       must_change_password, last_login_at, password_changed_at, join_date, last_working_date, is_system_account, is_active, person_id,
       can_edit_course_pages, can_publish_course_pages, can_manage_courses, can_manage_rounds,
       access_role, can_add_people, can_book_course
from sst.vw_staff_list
where not is_system_account and (select sst.fn_i_can('StaffManage'));
grant select on api.staff_list to authenticated;

-- ---------- 64.6 api.me says whether this account may manage the accounts ----------
create or replace view api.me as
select s.id as staff_id, s.user_code, s.username, s.full_name, s.email, s.user_level_id,
       ul.level_name as user_level, ul.name_ar as user_level_ar,
       s.user_level_id = 1 as is_manager,
       s.access_role, ar.name_ar as access_role_ar, ar.name_en as access_role_en,
       ar.can_service, ar.can_counselling, ar.is_combined,
       s.can_use_service_app, s.can_use_counselling_app, s.must_change_password, s.last_login_at,
       (sst.fn_i_can('PagesEdit') or sst.fn_i_can('PagesPublish') or sst.fn_i_can('CoursesManage')
        or sst.fn_i_can('RoundsManage') or sst.fn_i_can('Instructor')) as can_edit_pages,
       sst.fn_i_can('Instructor') as is_instructor,
       sst.fn_i_can('PagesEdit') as can_write_pages,
       sst.fn_i_can('PagesPublish') as can_publish_pages,
       sst.fn_i_can('CoursesManage') as can_manage_courses,
       sst.fn_i_can('RoundsManage') as can_manage_rounds,
       s.person_id,
       sst.fn_i_can('PeopleAdd') as can_add_people,
       sst.fn_i_can('BookCourse') as can_book_course,
       sst.fn_i_can('StaffManage') as can_manage_staff
from sst.support_team s
join lkp.user_levels ul on ul.id = s.user_level_id
join sst.access_roles ar on ar.code = s.access_role
where s.id = sst.fn_current_staff_id();
grant select on api.me to authenticated;

-- what the change looks like ---------------------------------------------------------------------------
select s.username, s.access_role, s.user_level_id,
       sst.fn_has_access(s.id, 'StaffManage') as can_manage_staff,
       sst.fn_has_access(s.id, 'Manager')      as is_manager
from sst.support_team s
where not s.is_system_account and s.is_active
order by s.user_level_id, s.username;

-- ---------- 64.7 creating an account and resetting its password: the same two-line limits ----------
--   The rules behind the server part are patched, not rewritten, so everything else in them stays as it is.
--   Also: p_by must be the signed-in account. The server part (service key) has no signed-in user, so the
--   check does not fire for it; a browser that calls these two directly cannot pass someone else's id.
do $patch$
declare v_def text; v_new text;
begin
    -- 1. sst.create_staff: a combined account may create the two lines only, never a manager
    v_def := pg_get_functiondef('sst.create_staff'::regproc);
    if position('StaffManage' in v_def) = 0 then
        v_new := replace(v_def,
            'IF NOT v_bootstrap AND NOT sst.fn_has_access(p_by, ''Manager'') THEN',
            'IF NOT v_bootstrap AND NOT sst.fn_has_access(p_by, ''StaffManage'') THEN');
        if v_new = v_def then raise exception 'migration 64: create_staff access check not found'; end if;
        v_def := v_new;
        v_new := replace(v_def,
            '    IF v_bootstrap AND p_user_level_id IS DISTINCT FROM 1 THEN',
            '    IF NOT v_bootstrap AND NOT sst.fn_has_access(p_by, ''Manager'') AND coalesce(p_user_level_id, 2) = 1 THEN' || chr(10) ||
            '        RETURN lkp.fn_fail(''manager_only'', ''Only a manager can create a manager.'');' || chr(10) ||
            '    END IF;' || chr(10) ||
            '    IF p_by IS NOT NULL AND sst.fn_current_staff_id() IS NOT NULL AND p_by <> sst.fn_current_staff_id() THEN' || chr(10) ||
            '        RETURN lkp.fn_fail(''not_allowed'', ''The account does not match the signed-in user.'');' || chr(10) ||
            '    END IF;' || chr(10) ||
            '    IF v_bootstrap AND p_user_level_id IS DISTINCT FROM 1 THEN');
        if v_new = v_def then raise exception 'migration 64: create_staff bootstrap block not found'; end if;
        execute v_new;
    end if;

    -- 2. sst.reset_password: the same limits, and never a manager's or another combined account's password
    v_def := pg_get_functiondef('sst.reset_password'::regproc);
    if position('StaffManage' in v_def) = 0 then
        v_new := replace(v_def,
            'IF NOT sst.fn_has_access(p_by, ''Manager'') THEN RETURN lkp.fn_fail(''manager_only'', ''Only a manager can reset passwords.''); END IF;',
            'IF NOT sst.fn_has_access(p_by, ''StaffManage'') THEN RETURN lkp.fn_fail(''manager_only'', ''Only a manager or a combined account can reset passwords.''); END IF;' || chr(10) ||
            '    IF p_by IS NOT NULL AND sst.fn_current_staff_id() IS NOT NULL AND p_by <> sst.fn_current_staff_id() THEN' || chr(10) ||
            '        RETURN lkp.fn_fail(''not_allowed'', ''The account does not match the signed-in user.'');' || chr(10) ||
            '    END IF;' || chr(10) ||
            '    IF NOT sst.fn_has_access(p_by, ''Manager'') AND EXISTS (' || chr(10) ||
            '           SELECT 1 FROM sst.support_team WHERE id = p_staff_id AND (user_level_id = 1 OR access_role = ''combined'')) THEN' || chr(10) ||
            '        RETURN lkp.fn_fail(''manager_only'', ''Only a manager can reset a manager or a combined account.'');' || chr(10) ||
            '    END IF;');
        if v_new = v_def then raise exception 'migration 64: reset_password access check not found'; end if;
        execute v_new;
    end if;
end $patch$;
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261227000600_merge_65_staff_remove_fixes.sql
-- =====================================================================================
begin;
-- =====================================================================================================
-- 65. Removing an account that has no login left (the disable that failed).
--
--     He pressed "تعطيل" on MGR-0001 (an old account whose Supabase login was deleted long ago) and got
--     the generic "something went wrong". The real reason, from the database:
--
--       insert or update on table "admins" violates foreign key constraint "admins_auth_user_id_fkey"
--
--     The account row kept the id of the deleted login (nothing links sst.support_team.auth_user_id to
--     auth.users), and the trigger that keeps the centre's own admins list in step tried to write that
--     dead id into core.admins, which does point at auth.users. The whole disable was rolled back.
--
--     The account row cannot simply drop the dead id (a check constraint says every account has a login),
--     so the fix is in the trigger: it now (a) only writes core.admins when the login really exists, and
--     (b) keeps core.admins.is_active in step with the account - before this, a disabled counselling or
--     combined account kept its centre access, because the trigger never updated that column.
--     The server part learns the same thing: a login that is gone is no login, so the disable goes through.
--     Safe to run twice.
-- =====================================================================================================

-- ---------- 65.1 the centre's door follows the account, and never a dead login ----------
create or replace function sst.trg_admin_for_counselling() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
    if new.access_role in ('counselling', 'combined') then
        -- the login may be gone (deleted in Supabase while the account row stayed): never write a dead id
        if new.auth_user_id is not null
           and exists (select 1 from auth.users u where u.id = new.auth_user_id) then
            insert into core.admins (auth_user_id, full_name, account_id, person_id, is_active)
            values (new.auth_user_id, new.full_name, new.id, new.person_id, new.is_active)
            on conflict (auth_user_id) do update
                set account_id = excluded.account_id,
                    full_name  = excluded.full_name,
                    person_id  = excluded.person_id,
                    is_active  = excluded.is_active;
        end if;
        -- the door of an account that has no login any more still follows the account
        update core.admins
           set account_id = new.id,
               full_name  = new.full_name,
               person_id  = new.person_id,
               is_active  = new.is_active
         where account_id = new.id;
    else
        -- no longer a centre account: the door closes
        update core.admins set is_active = false where account_id = new.id;
    end if;
    return new;
end $$;

-- ---------- 65.2 the state after it ----------
select s.username, s.access_role, s.user_level_id, s.is_active, s.auth_user_id is null as no_login_left,
       (select a.is_active from core.admins a where a.account_id = s.id) as centre_door_active
from sst.support_team s
where not s.is_system_account
order by s.is_active desc, s.username;
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261227000700_merge_66_delete_staff.sql
-- =====================================================================================
begin;
-- =====================================================================================================
-- 66. Deleting an account for good, from the Staff screen.
--
--     He asked for a third action next to "تعطيل / تشغيل": حذف نهائي. The rules live here, in the
--     database, not in the screen:
--
--       * a manager only - a combined account cannot call it, and never sees the button;
--       * it refuses to delete the last active manager (that would lock everyone out), and it refuses
--         to delete the account that is asking (nobody removes their own login by accident);
--       * nothing is lost: the money rows and the discount rows keep their amounts. Only the two
--         references that cannot be empty move to another active manager - a ledger entry's
--         "responsible staff" and a discount request's "created by";
--       * every other reference to the account is cleared (created_by / modified_by / changed_by /
--         voided_by / decided_by / handled_by in fin, prg, logs and stg): the rows themselves stay;
--       * the centre's own admins row is removed, and the Supabase login is deleted when it still exists.
--
--     This is the same logic as db/oneoff/delete_account_keromedhat873.sql, now a rule the site calls.
--     Safe to run twice.
-- =====================================================================================================

create or replace function sst.delete_staff(p_staff_id integer, p_by integer default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
    v_username text;
    v_auth     uuid;
    v_level    integer;
    v_active   boolean;
    v_keep_id  integer;
    v_money    integer := 0;
    v_discount integer := 0;
    v_login    boolean := false;
    c          record;
begin
    -- 1. a manager only (a combined account manages the two lines, it does not delete accounts)
    if not sst.fn_has_access(p_by, 'Manager') then
        return lkp.fn_fail('manager_only', 'Only a manager can delete an account.');
    end if;
    -- the caller's id must be the signed-in account (the server part has no signed-in user, so this
    -- check only fires for a browser that tries to pass someone else's id)
    if p_by is not null and sst.fn_current_staff_id() is not null and p_by <> sst.fn_current_staff_id() then
        return lkp.fn_fail('not_allowed', 'The account does not match the signed-in user.');
    end if;

    select username, auth_user_id, user_level_id, is_active
      into v_username, v_auth, v_level, v_active
      from sst.support_team
     where id = p_staff_id and not is_system_account;
    if v_username is null then
        return lkp.fn_fail('user_not_found', 'Account not found (it may already be deleted).');
    end if;

    -- 2. never the account that is asking
    if p_staff_id = p_by then
        return lkp.fn_fail('own_account', 'You cannot delete your own account.');
    end if;

    -- 3. never the last active manager
    if v_level = 1 and v_active
       and not exists (select 1 from sst.support_team
                        where user_level_id = 1 and is_active and not is_system_account and id <> p_staff_id) then
        return lkp.fn_fail('last_manager', 'This is the last active manager - deleting it would lock everyone out.');
    end if;

    -- 4. who keeps the money rows: the oldest other active manager
    select id into v_keep_id
      from sst.support_team
     where id <> p_staff_id and user_level_id = 1 and is_active and not is_system_account
     order by id
     limit 1;
    if v_keep_id is null then
        return lkp.fn_fail('last_manager', 'There is no other active manager to carry the money rows.');
    end if;

    -- 5. the two references that cannot be empty: the rows stay, they point at the manager that stays
    select count(*) into v_money from fin.ledger_entries where responsible_staff_id = p_staff_id;
    if v_money > 0 then
        -- the money rule says a saved entry never changes its staff member: its check is off for this
        -- one pointer move only (no amount, date, category or receipt number is touched), and back on at once
        execute 'alter table fin.ledger_entries disable trigger trg_10_validate';
        begin
            update fin.ledger_entries set responsible_staff_id = v_keep_id where responsible_staff_id = p_staff_id;
        exception when others then
            execute 'alter table fin.ledger_entries enable trigger trg_10_validate';
            raise;
        end;
        execute 'alter table fin.ledger_entries enable trigger trg_10_validate';
    end if;

    select count(*) into v_discount from fin.discount_requests where created_by_id = p_staff_id;
    update fin.discount_requests set created_by_id = v_keep_id where created_by_id = p_staff_id;

    -- 6. every other reference is optional: cleared, and the row itself is kept
    for c in
        select quote_ident(nc.nspname) || '.' || quote_ident(cc.relname) as tbl, a.attname as col
          from pg_constraint con
          join pg_class cc     on cc.oid = con.conrelid
          join pg_namespace nc on nc.oid = cc.relnamespace
          join pg_attribute a  on a.attrelid = con.conrelid and a.attnum = con.conkey[1]
         where con.contype = 'f'
           and con.confrelid = 'sst.support_team'::regclass
           and a.attnotnull = false
           and con.conrelid <> 'core.admins'::regclass
    loop
        execute format('update %s set %I = null where %I = $1', c.tbl, c.col, c.col) using p_staff_id;
    end loop;

    -- 7. the centre's own admins row, then the account
    delete from core.admins where account_id = p_staff_id;
    delete from sst.support_team where id = p_staff_id;

    -- 8. the Supabase login, when it still exists and no other account uses it
    if v_auth is not null and not exists (select 1 from sst.support_team where auth_user_id = v_auth) then
        begin
            delete from auth.users where id = v_auth;
            v_login := true;
        exception when others then
            v_login := false;   -- the account is gone either way; the login can be removed in Supabase
        end;
    end if;

    return lkp.fn_ok('Account deleted.', jsonb_build_object(
        'staff_id', p_staff_id, 'username', v_username,
        'money_moved', v_money, 'discounts_moved', v_discount,
        'login_deleted', v_login, 'moved_to', v_keep_id));
end $$;

-- the door the site calls: it finds the signed-in account itself, the same way every other rule does
create or replace function api.staff_delete(p_staff_id integer)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_me integer := sst.fn_current_staff_id();
begin
    if v_me is null then
        return lkp.fn_fail('sign_in_again', 'Please sign in again (unknown or disabled user).');
    end if;
    return sst.delete_staff(p_staff_id, v_me);
exception when others then
    return lkp.fn_fail('error', sqlerrm);
end $$;
grant execute on function api.staff_delete(integer) to authenticated;

-- what a manager may delete, and what a combined account may not -------------------------------------------------
select s.username, s.user_level_id,
       sst.fn_has_access(s.id, 'Manager') as may_delete_accounts
from sst.support_team s
where not s.is_system_account
order by s.user_level_id, s.username;
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261227001100_merge_70_public_site.sql
-- =====================================================================================
begin;
-- =====================================================================================================
--  merge_70 — الموقع العام: محتوى الصفحة الفاضي + صلاحيات الزائر
-- -----------------------------------------------------------------------------------------------------
--  1. api.public_courses كانت بترجّع gallery و questions = null لما صفحة الدورة تبقى من غير صور
--     أو من غير أسئلة (الـjsonb snapshot مش فيه المفتاح)، والموقع كان بيعتبرهم لستة فبيقع.
--     هنا بقوا [] دايمًا.
--  2. العروض العامة بتتثبّت على security_invoker = false (تشتغل بصلاحيات مالكها) — لأن
--     create or replace view بيمسح reloptions، فأي rebuild بيفقد الإعداد ده ويرجّع
--     42501 permission denied for function hourly_price_on للزائر.
--  3. بتدي anon و authenticated صلاحية تنفيذ الدوال اللي العروض العامة بتعتمد عليها فعلاً
--     (من pg_depend) — مش كل دوال core.
--
--  آمن لو اشتغل أكتر من مرة.
-- =====================================================================================================

-- ---------- 1. صفحة الدورة: الصور والأسئلة لستة فاضية مش null ----------
create or replace view api.public_courses as
SELECT c.id AS content_id, c.content_name, ct.type_name AS content_type, ct.name_ar AS content_type_ar,
       sg.segment_name, sg.name_ar AS segment_name_ar, c.segment_id,
       p.published ->> 'headline' AS headline, p.published ->> 'summary' AS summary, p.published ->> 'description' AS description,
       p.published ->> 'audience' AS audience, p.published ->> 'cover_path' AS cover_path,
       coalesce(p.published -> 'gallery', '[]'::jsonb) AS gallery,
       coalesce(p.published -> 'questions', '[]'::jsonb) AS questions, p.published_at,
       coalesce((SELECT jsonb_agg(jsonb_build_object('round_id', s.round_id, 'round_number', s.round_number, 'start_date', s.start_date,
                                                     'end_date', s.end_date, 'price', s.price, 'seats_left', s.seats_left,
                                                     'sessions_count', s.sessions_count, 'session_minutes', s.session_duration_minutes,
                                                     'leader_name', s.leader_name)
                                  ORDER BY s.start_date NULLS LAST, s.round_number)
                 FROM prg.vw_round_summary s
                 WHERE s.content_id = c.id AND s.is_active AND s.round_status_id IN (2, 3)
                   AND (s.end_date IS NULL OR s.end_date >= lkp.fn_today()) AND (s.seats_left IS NULL OR s.seats_left > 0)), '[]'::jsonb) AS open_rounds
FROM prg.course_pages p
JOIN prg.content c          ON c.id = p.content_id AND c.is_active
JOIN lkp.content_types ct   ON ct.id = c.content_type_id
JOIN lkp.segment_types sg   ON sg.id = c.segment_id
WHERE p.is_published;
GRANT SELECT ON api.public_courses TO anon, authenticated;

-- ---------- 2. العروض العامة تشتغل بصلاحيات مالكها ----------
do $$
declare r record;
begin
    for r in
        select c.relname
        from pg_class c
        join pg_namespace n on n.oid = c.relnamespace
        where n.nspname = 'api' and c.relkind = 'v' and c.relname like 'public\_%'
    loop
        execute format('alter view api.%I set (security_invoker = false)', r.relname);
        raise notice 'api.% : reads with its owner''s rights', r.relname;
    end loop;
end $$;

-- ---------- 3. صلاحية تنفيذ الدوال اللي العروض العامة بتعتمد عليها ----------
do $$
declare r record;
begin
    for r in
        select distinct p.oid::regprocedure as sig, n.nspname as sch
        from pg_class v
        join pg_namespace vn on vn.oid = v.relnamespace
             and vn.nspname = 'api' and v.relkind = 'v' and v.relname like 'public\_%'
        join pg_rewrite rw on rw.ev_class = v.oid
        join pg_depend d on d.objid = rw.oid
             and d.classid = 'pg_rewrite'::regclass and d.refclassid = 'pg_proc'::regclass
        join pg_proc p on p.oid = d.refobjid
        join pg_namespace n on n.oid = p.pronamespace
    loop
        execute format('grant usage on schema %I to anon, authenticated', r.sch);
        execute format('grant execute on function %s to anon, authenticated', r.sig);
        raise notice 'granted execute on % to anon and authenticated', r.sig;
    end loop;
end $$;

-- ---------- 4. الفحص: كل عرض عام يتقرأ فعلاً كزائر ----------
do $$
declare r record; v_count bigint;
begin
    for r in
        select c.relname
        from pg_class c
        join pg_namespace n on n.oid = c.relnamespace
        where n.nspname = 'api' and c.relkind = 'v' and c.relname like 'public\_%'
        order by 1
    loop
        begin
            execute 'set local role anon';
            execute format('select count(*) from api.%I', r.relname) into v_count;
            execute 'reset role';
            raise notice 'OK    api.% : a visitor reads % row(s)', r.relname, v_count;
        exception when others then
            execute 'reset role';
            raise notice 'FAILED api.% : %', r.relname, sqlerrm;
        end;
    end loop;
end $$;
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261227001200_merge_71_public_prices.sql
-- =====================================================================================
begin;
-- =====================================================================================================
--  merge_71 — سعر الجلسة على الموقع العام: الرقم اللي الموظف شايفه هو اللي الزائر يشوفه
-- -----------------------------------------------------------------------------------------------------
--  المشكلة (اتأكدت منها على نسخة مطابقة للمشروع):
--    api.public_counsellors بتحسب السعر بـ core.hourly_price_on(t.id, 'individual', current_date).
--    الدالة دي security invoker، فبتتنفّذ بصلاحيات اللي بيناديها. العروض العامة بتشتغل بصلاحيات
--    مالكها للأعمدة المباشرة، لكن الدالة جواها بتشتغل بصلاحيات الزائر (anon) — والزائر عليه RLS على
--    core.therapist_prices مسموح بس لـ authenticated. النتيجة: الدالة مش بتضرب خطأ، بترجّع NULL،
--    فالموقع بيعرض «السعر مش منشور» والموظف على نفس الصف شايف السعر عادي.
--
--    وفوق كده التاريخ: العروض بتستخدم current_date (اللي هي UTC في PostgREST)، وشاشات المركز
--    بتستخدم تاريخ القاهرة util.center_tz(). من 12 بالليل لـ2 الفجر الاتنين مختلفين، فالسعر اللي
--    ساري «النهاردة» في الشاشة مش ساري في العرض.
--
--  الحل:
--    1. دالة واحدة صغيرة api.public_counsellor_price(therapist, type) — security definer، بتقرأ
--       بس عمود السعر من core.therapist_prices، بتاريخ القاهرة. مفيش جدول بيتكشف للزائر.
--    2. api.public_counsellors بتستخدمها بدل core.hourly_price_on + current_date.
--    3. العرض بيتثبّت على security_invoker = false وبيدّي anon صلاحية الدالة بس.
--
--  آمن لو اشتغل أكتر من مرة.
-- =====================================================================================================

-- ---------- 1. السعر للزائر: دالة واحدة، security definer، بتاريخ القاهرة ----------
create or replace function api.public_counsellor_price(p_therapist uuid, p_type text)
returns numeric
language sql
stable
security definer
set search_path = ''
as $$
    select p.hourly_price
    from core.therapist_prices p
    where p.therapist_id = p_therapist
      and p.session_type::text = lower(btrim(coalesce(p_type, '')))
      -- نفس تاريخ شاشات المركز (util.center_tz() = 'Africa/Cairo')، مش تاريخ UTC
      and p.effective_from <= (now() at time zone 'Africa/Cairo')::date
    order by p.effective_from desc
    limit 1
$$;

comment on function api.public_counsellor_price(uuid, text) is
    'The session price a visitor may see: the newest price for that therapist and session type, effective on the centre''s today. Owner rights, so the public view never depends on the visitor''s RLS.';

revoke all on function api.public_counsellor_price(uuid, text) from public;
grant execute on function api.public_counsellor_price(uuid, text) to anon, authenticated;

-- ---------- 2. نفس العرض، بالسعر الصح ----------
create or replace view api.public_counsellors as
select t.id                as counsellor_id,
       btrim(t.full_name)  as full_name,
       t.specialty::text   as specialty,
       case t.specialty::text
           when 'counseling'    then 'استشارات'
           when 'mental_health' then 'صحة نفسية'
           when 'nutrition'     then 'تغذية'
           else 'استشارات' end                     as specialty_ar,
       case t.specialty::text
           when 'counseling'    then 'Counselling'
           when 'mental_health' then 'Mental health'
           when 'nutrition'     then 'Nutrition'
           else 'Counselling' end                  as specialty_en,
       nullif(btrim(coalesce(t.description, '')), '') as description,
       t.photo_path,
       t.accepts_individual,
       t.accepts_couple,
       t.min_age,
       t.max_age,
       t.married_only,
       api.public_counsellor_price(t.id, 'individual') as price_individual,
       api.public_counsellor_price(t.id, 'couple')     as price_couple
from core.therapists t
where t.is_active
  and t.archived_at is null
  and btrim(t.full_name) <> '';
-- NOTE: no phone, no e-mail, no national id, no schedule, no share, no beneficiary data. Display fields only.

-- create or replace view بيمسح reloptions، فالتثبيت بعد الإنشاء مش قبله
alter view api.public_counsellors set (security_invoker = false);
revoke all on api.public_counsellors from public;
grant select on api.public_counsellors to anon, authenticated;

comment on view api.public_counsellors is
    'The public site: an active counsellor''s name, photo, what a visitor needs to choose, and the session price of each type they take. No contact or financial data.';

-- ---------- 3. الفحص: الزائر بيقرأ الأسعار فعلًا ----------
do $$
declare
    v_rows integer;
    v_priced integer;
    v_name text;
    v_ind numeric;
    v_cou numeric;
begin
    execute 'set local role anon';
    select count(*), count(price_individual) into v_rows, v_priced from api.public_counsellors;
    execute 'reset role';
    raise notice 'api.public_counsellors as a visitor: % row(s), % with a published individual price', v_rows, v_priced;

    select full_name, price_individual, price_couple into v_name, v_ind, v_cou
    from api.public_counsellors order by full_name limit 1;
    if v_name is not null then
        raise notice 'example: % -> individual %, couple %', v_name, coalesce(v_ind::text, 'NULL'), coalesce(v_cou::text, 'NULL');
    end if;
exception when others then
    execute 'reset role';
    raise notice 'FAILED reading api.public_counsellors as a visitor: %', sqlerrm;
end $$;
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261227001300_merge_72_course_delete_expenses.sql
-- =====================================================================================
begin;
-- =====================================================================================================
--  merge_72 — حذف كورس اتعمل بالغلط + بنود المصروف الجاهزة
-- -----------------------------------------------------------------------------------------------------
--  1. prg.delete_content: حذف كامل لكورس **نضيف** — مفيش عليه أي حركة فلوس، ولا حضور، ولا أسئلة تقديم،
--     ولا طلبات من الموقع، ولا طلبات خصم. لو أي واحد من دول موجود، الدالة بترفض وبتقول له «اخفيه».
--     مفيش أي لمس لصفوف الدفتر ولا لـtrigger منع الحذف: الفلوس عمرها ما بتتمسح.
--     بتمسح: enrollments وأبناؤها (answers/status history/price changes/attachments) → sessions → rounds →
--     course_pages → صف الشجرة المالي بتاع الكورس → الكورس نفسه. وبترجّع مسارات صور الكورس
--     عشان الشاشة تمسحها من الـStorage (الملفات نفسها بتتمسح من الـAPI مش من SQL).
--
--  2. البنود الجاهزة للمصروف: كهرباء، ميه، مستلزمات مكتبية، نظافة — تحت «مصروفات المركز > عام».
--     الشجرة مفتوحة (fin.create_category) فأي بند جديد بيتضاف من شاشة التصنيفات.
--
--  آمن لو اشتغل أكتر من مرة.
-- =====================================================================================================

-- ---------- 1. حذف كورس نضيف ----------
create or replace function prg.delete_content(p_content_id integer, p_by integer default null)
returns jsonb language plpgsql volatile set search_path = '' as $$
declare
    v_rounds    integer[] := '{}';
    v_enrs      integer[] := '{}';
    v_money     integer;
    v_attend    integer;
    v_questions integer;
    v_subs      integer;
    v_discounts integer;
    v_images    text[]  := '{}';
    v_cat       integer[] := '{}';
    n_rounds    integer := 0;
    n_enrs      integer := 0;
begin
    if not sst.fn_has_access(p_by, 'Manager') then
        return lkp.fn_fail('manager_only', 'Only a manager can delete a course.');
    end if;
    if not exists (select 1 from prg.content where id = p_content_id) then
        return lkp.fn_fail('content_not_found', 'Course not found.');
    end if;

    select coalesce(array_agg(id), '{}') into v_rounds from prg.rounds where content_id = p_content_id;
    select coalesce(array_agg(id), '{}') into v_enrs   from prg.enrollments where round_id = any(v_rounds);
    select coalesce(array_agg(id), '{}') into v_cat    from fin.categories where content_id = p_content_id;

    -- ---------- refusals: anything real means hide, never delete ----------
    select count(*) into v_money from fin.ledger_entries
     where round_id = any(v_rounds) or enrollment_id = any(v_enrs) or category_id = any(v_cat);
    if v_money > 0 then
        return lkp.fn_fail('has_money', 'This course has money recorded on it. Hide it instead of deleting it.');
    end if;

    select count(*) into v_attend from prg.attendance where round_id = any(v_rounds);
    if v_attend > 0 then
        return lkp.fn_fail('has_attendance', 'This course has attendance recorded. Hide it instead of deleting it.');
    end if;

    select count(*) into v_questions from prg.course_questions where content_id = p_content_id;
    if v_questions > 0 then
        return lkp.fn_fail('has_questions', 'This course has application questions. Hide it instead of deleting it.');
    end if;

    select count(*) into v_subs from stg.form_submissions
     where round_id = any(v_rounds) or enrollment_id = any(v_enrs);
    if v_subs > 0 then
        return lkp.fn_fail('has_applications', 'People applied to this course from the site. Hide it instead of deleting it.');
    end if;

    select count(*) into v_discounts from fin.discount_requests where enrollment_id = any(v_enrs);
    if v_discounts > 0 then
        return lkp.fn_fail('has_discounts', 'This course has discount requests on it. Hide it instead of deleting it.');
    end if;

    -- ---------- the images, for the screen to remove from Storage ----------
    select coalesce(array_agg(x), '{}') into v_images from (
        select nullif(btrim(cover_path), '') as x from prg.course_pages where content_id = p_content_id
        union all
        select value from prg.course_pages p, jsonb_array_elements_text(p.gallery) as value where p.content_id = p_content_id
    ) s where s.x is not null;

    -- ---------- the delete itself, children first ----------
    delete from prg.enrollment_answers        where content_id = p_content_id or enrollment_id = any(v_enrs);
    delete from prg.enrollment_status_history where enrollment_id = any(v_enrs);
    delete from prg.enrollment_price_changes  where enrollment_id = any(v_enrs);
    delete from prg.attachments               where enrollment_id = any(v_enrs) or round_id = any(v_rounds);
    select count(*) into n_enrs from prg.enrollments where round_id = any(v_rounds);
    delete from prg.enrollments               where round_id = any(v_rounds);
    delete from prg.sessions                  where round_id = any(v_rounds);
    select count(*) into n_rounds from prg.rounds where content_id = p_content_id;
    delete from prg.rounds                    where content_id = p_content_id;
    delete from prg.course_pages              where content_id = p_content_id;
    delete from fin.categories                where content_id = p_content_id;   -- the auto row (no money, checked above)
    delete from prg.content                   where id = p_content_id;

    return lkp.fn_ok('Course deleted.', jsonb_build_object(
        'content_id', p_content_id, 'rounds', n_rounds, 'enrollments', n_enrs, 'images', to_jsonb(v_images)));
exception when others then
    return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

comment on function prg.delete_content(integer, integer) is
    'Deletes a course that carries no money, attendance, questions, applications or discounts. Refuses (has_money / has_attendance / has_questions / has_applications / has_discounts) so the course is hidden instead.';

-- the website door: the same shape as every other rule
create or replace function api.content_delete(p_content_id integer)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_me integer := sst.fn_current_staff_id(); v_msg text;
begin
    if v_me is null then return lkp.fn_fail('sign_in_again', 'Please sign in again (unknown or disabled user).'); end if;
    return prg.delete_content(p_content_id => p_content_id, p_by => v_me);
exception when others then
    v_msg := sqlerrm;
    insert into logs.activity_log (staff_id, app_name, action_name, is_success, error_message)
    values (v_me, 'api', 'content_delete', false, left(v_msg, 1000));
    return lkp.fn_fail(case sqlstate when '23505' then 'duplicate' when '23514' then 'rule_broken' else 'error' end, v_msg);
end $$;

revoke all on function api.content_delete(integer) from public;
grant execute on function api.content_delete(integer) to authenticated;

-- ---------- 2. البنود الجاهزة للمصروف ----------
do $$
declare
    v_expense integer;
    v_group   integer;
    v_item    integer;
    v_name    text;
begin
    select id into v_expense from fin.categories where level_no = 0 and cash_flow_type_id = 2;
    if v_expense is null then
        raise notice 'no expense root: skipped the expense items';
        return;
    end if;

    select id into v_group from fin.categories
     where parent_id = v_expense and level_no = 1 and category_name = 'مصروفات المركز';
    if v_group is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order)
        values (v_expense, 1, 2, 'مصروفات المركز', 1) returning id into v_group;
        raise notice 'created the expense group مصروفات المركز';
    end if;

    select id into v_item from fin.categories
     where parent_id = v_group and level_no = 2 and category_name = 'عام';
    if v_item is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order)
        values (v_group, 2, 2, 'عام', 1) returning id into v_item;
        raise notice 'created the expense group عام';
    end if;

    foreach v_name in array array['كهرباء', 'ميه', 'مستلزمات مكتبية', 'نظافة'] loop
        if not exists (select 1 from fin.categories where parent_id = v_item and category_name = v_name) then
            insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order)
            values (v_item, 3, 2, v_name, 10);
            raise notice 'added the expense item %', v_name;
        end if;
    end loop;
end $$;
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261228000100_create_counsellor_photos_bucket.sql
-- =====================================================================================
begin;
-- Counsellor photo storage: the bucket the staff app uploads into.
-- Safe to run more than once.

insert into storage.buckets (id, name, public)
values ('center-counselor-photos', 'center-counselor-photos', true)
on conflict (id) do update set public = true;

drop policy if exists "counsellor photos read" on storage.objects;
create policy "counsellor photos read" on storage.objects
  for select
  using (bucket_id = 'center-counselor-photos');

drop policy if exists "counsellor photos upload" on storage.objects;
create policy "counsellor photos upload" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'center-counselor-photos');

drop policy if exists "counsellor photos update" on storage.objects;
create policy "counsellor photos update" on storage.objects
  for update to authenticated
  using (bucket_id = 'center-counselor-photos')
  with check (bucket_id = 'center-counselor-photos');

drop policy if exists "counsellor photos delete" on storage.objects;
create policy "counsellor photos delete" on storage.objects
  for delete to authenticated
  using (bucket_id = 'center-counselor-photos');
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261228000200_merge_73_public_apply.sql
-- =====================================================================================
begin;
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
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261228000300_merge_75_proofs_bucket.sql
-- =====================================================================================
-- =============================================================================================
--  merge_75 — بكت "proofs" (صور إثباتات الدفع) + سياساته
--
--  شاشة المركز بترفع إثبات التحويل على بكت اسمه proofs، والبكت ده مش موجود في المشروع المدمج،
--  فكل رفع كان بيرجع Bucket not found. الملف ده بيعمله.
--
--  NOTE (English, for whoever reads this later): the bucket is private on purpose.
--  DO NOT make this bucket public. It holds payment proofs: a person's name, an amount
--  and a transfer reference. A public bucket means anyone holding a link can open
--  somebody else's transfer screenshot. Reading is limited to signed-in centre staff.
--
--  البكت **خاص** (public = false): دي صور إثباتات دفع فيها اسم الشخص ومبلغه،
--  مش صور تتفتح لأي حد باللينك. القراءة والكتابة لموظفي المركز المسجلين بس.
--
--  محروس بالكامل: تشغيله مرتين مش بيعمل خطأ، ولو المشروع مفيهوش Storage بيتخطى بهدوء.
-- =============================================================================================
begin;

-- ---------- 1) البكت ----------
do $storage$
begin
    if to_regclass('storage.buckets') is null then
        raise notice 'merge_75: مفيش Storage في القاعدة دي — تم تخطي البكت.';
        return;
    end if;
    if exists (select 1 from storage.buckets where id = 'proofs') then
        raise notice 'merge_75: البكت proofs موجود بالفعل — تم تخطيه.';
    else
        insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
        values ('proofs', 'proofs', false, 5242880,
                array['image/jpeg', 'image/png', 'image/webp', 'application/pdf']);
        raise notice 'merge_75: تم إنشاء البكت proofs (خاص، ٥ ميجا، صور و PDF).';
    end if;
end $storage$;

-- ---------- 2) السياسات ----------
do $pol$
begin
    if to_regclass('storage.objects') is null then
        raise notice 'merge_75: مفيش storage.objects — تم تخطي السياسات.';
        return;
    end if;

    execute $p$drop policy if exists proofs_read on storage.objects$p$;
    execute $p$drop policy if exists proofs_insert on storage.objects$p$;
    execute $p$drop policy if exists proofs_update on storage.objects$p$;
    execute $p$drop policy if exists proofs_delete on storage.objects$p$;

    -- القراءة: أي موظف داخل المركز (استشارات أو مدير)
    execute $p$create policy proofs_read on storage.objects for select to authenticated
             using (bucket_id = 'proofs' and (select sst.fn_i_can_any(array['Counselling', 'Manager'])))$p$;

    -- الرفع: نفس الموظفين
    execute $p$create policy proofs_insert on storage.objects for insert to authenticated
             with check (bucket_id = 'proofs' and (select sst.fn_i_can_any(array['Counselling', 'Manager'])))$p$;

    execute $p$create policy proofs_update on storage.objects for update to authenticated
             using (bucket_id = 'proofs' and (select sst.fn_i_can_any(array['Counselling', 'Manager'])))$p$;

    execute $p$create policy proofs_delete on storage.objects for delete to authenticated
             using (bucket_id = 'proofs' and (select sst.fn_i_can_any(array['Counselling', 'Manager'])))$p$;

    raise notice 'merge_75: سياسات proofs جاهزة (قراءة/رفع/تعديل/حذف لموظفي المركز).';
end $pol$;

-- ---------- 3) تأكيد ----------
do $$
declare v_public boolean;
begin
    if to_regclass('storage.buckets') is null then return; end if;
    select public into v_public from storage.buckets where id = 'proofs';
    raise notice 'merge_75 COMPLETE — proofs: %, public = %', (v_public is not null), coalesce(v_public::text, 'n/a');
end $$;

commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261228000400_merge_74_category_features.sql
-- =====================================================================================
-- =============================================================================================
--  merge_74 — the three finance-tree features the merge left behind
--
--  1) حذف بند مالي اتعمل بالغلط (مع اللي جواه) — بشرط إن مفيش إيصال بيستخدمه.
--  2) إظهار / إخفاء بند يدوي للاستقبال (show_to_reception + set_category_reception).
--  3) بند تلقائي بيملا سطر لكل أكتر من نوع كورس (auto_fill_content_type_ids).
--
--  كل الجمل محروسة: تشغيل الملف مرتين مش بيعمل خطأ ومش بيغيّر حاجة في المرة التانية.
--  الملف كله في معاملة واحدة: لو وقع في النص، مفيش حاجة بتتسجّل.
--  SQL عادي — مفيش أوامر psql.
-- =============================================================================================
begin;

-- ---------- 1) العمودين ----------
alter table fin.categories add column if not exists show_to_reception boolean not null default true;
alter table fin.categories add column if not exists auto_fill_content_type_ids integer[];

do $$
begin
    if not exists (select 1 from pg_constraint
                   where conname = 'ck_categories_auto_types'
                     and conrelid = 'fin.categories'::regclass) then
        alter table fin.categories add constraint ck_categories_auto_types check (
            auto_fill_content_type_ids is null
            or (auto_fill_content_type_id is not null
                and auto_fill_content_type_id = any (auto_fill_content_type_ids)
                and cardinality(auto_fill_content_type_ids) >= 2));
        raise notice 'merge_74: added ck_categories_auto_types.';
    else
        raise notice 'merge_74: ck_categories_auto_types already there — skipped.';
    end if;
end $$;

-- ---------- 2) api.categories: بنفس ترتيب المدمج، والعمودين الجديدين في الآخر ----------
drop view if exists api.categories;
create view api.categories as
select c.id, c.parent_id, c.level_no, c.parent_level_no, c.cash_flow_type_id, c.category_name, c.sort_order, c.is_active,
       c.auto_fill_content_type_id, c.auto_fill_counsellors, c.content_id, c.linked_person_id,
       c.created_at, c.created_by_id, c.modified_at, c.modified_by_id,
       c.department_id,
       p.category_name as parent_name,
       c.show_to_reception,
       c.auto_fill_content_type_ids
from fin.categories c
left join fin.categories p on p.id = c.parent_id
where (select sst.fn_i_can('Manager'));

revoke all on api.categories from public;
revoke all on api.categories from anon;
grant select on api.categories to authenticated;

-- ---------- 3) الشجرة المسطّحة بتشيل العلم ----------
--  fin.vw_category_paths: create or replace (بيضيف العمود في الآخر، فمفيش مشكلة).
--  api.category_paths: من جديد، لأن ترتيب الأعمدة ممكن يكون مختلف من نسخة للتانية.
drop view if exists api.category_paths;

create or replace view fin.vw_category_paths as
select c3.id as category_id,
       c3.cash_flow_type_id,
       c0.id as level0_id, c0.category_name as level0_name,
       c1.id as level1_id, c1.category_name as level1_name,
       c2.id as level2_id, c2.category_name as level2_name,
       c3.id as level3_id, c3.category_name as level3_name,
       c0.category_name || ' > ' || c1.category_name || ' > ' || c2.category_name || ' > ' || c3.category_name as full_path,
       c3.content_id,
       c3.linked_person_id,
       c2.auto_fill_counsellors as is_counsellor_row,
       (c0.is_active and c1.is_active and c2.is_active and c3.is_active) as is_selectable,
       c3.show_to_reception
from fin.categories c3
join fin.categories c2 on c2.id = c3.parent_id
join fin.categories c1 on c1.id = c2.parent_id
join fin.categories c0 on c0.id = c1.parent_id
where c3.level_no = 3;

create view api.category_paths as
select v.category_id,
       v.cash_flow_type_id,
       v.level0_id, v.level0_name,
       v.level1_id, v.level1_name,
       v.level2_id, v.level2_name,
       v.level3_id, v.level3_name,
       v.full_path,
       v.content_id,
       v.linked_person_id,
       v.is_counsellor_row,
       v.is_selectable,
       c.department_id,
       v.show_to_reception
from fin.vw_category_paths v
join fin.categories c on c.id = v.category_id
where (select sst.fn_i_can_any(array['Service', 'Counselling', 'Manager']));

revoke all on api.category_paths from public;
revoke all on api.category_paths from anon;
grant select on api.category_paths to authenticated;

-- ---------- 4) إظهار / إخفاء بند للاستقبال ----------
create or replace function fin.set_category_reception(
    p_category_id integer,
    p_show        boolean,
    p_by          integer default null
) returns jsonb language plpgsql volatile set search_path = '' as $$
declare c record;
begin
    if not sst.fn_has_access(p_by, 'Manager') then
        return lkp.fn_fail('manager_only', 'Only a manager can change the finance tree.');
    end if;
    select * into c from fin.categories where id = p_category_id;
    if c.id is null then return lkp.fn_fail('category_not_found', 'Category not found.'); end if;
    if c.level_no <> 3 or c.content_id is not null or c.linked_person_id is not null then
        return lkp.fn_fail('reception_level', 'Only a manual item classification (level 3) can be shown or hidden for the receptionists.');
    end if;
    if p_show is null then return lkp.fn_fail('reception_choice', 'Choose show or hide.'); end if;
    update fin.categories set show_to_reception = p_show, modified_by_id = p_by where id = p_category_id;
    return lkp.fn_ok(case when p_show then 'Shown to the receptionists.' else 'Hidden from the receptionists.' end);
end $$;

revoke all on function fin.set_category_reception(integer, boolean, integer) from public;

insert into lkp.api_map (api_name, rule_name)
values ('category_reception_set', 'fin.set_category_reception')
on conflict (api_name) do update set rule_name = excluded.rule_name;

drop function if exists api.category_reception_set(integer, boolean);
select lkp.make_api_wrapper('category_reception_set');

-- ---------- 5) حذف بند اتعمل بالغلط ----------
create or replace function fin.delete_category(
    p_category_id integer,
    p_by          integer default null
) returns jsonb language plpgsql volatile set search_path = '' as $$
declare c record; v_ids integer[]; v_n integer;
begin
    if not sst.fn_has_access(p_by, 'Manager') then
        return lkp.fn_fail('manager_only', 'Only a manager can change the finance tree.');
    end if;
    select * into c from fin.categories where id = p_category_id;
    if c.id is null then return lkp.fn_fail('category_not_found', 'Category not found.'); end if;
    if c.level_no = 0 then
        return lkp.fn_fail('root_fixed', 'The two level-0 rows (Revenue / Expense) are fixed.');
    end if;
    if c.content_id is not null or c.linked_person_id is not null then
        return lkp.fn_fail('delete_automatic', 'An automatic line cannot be deleted by itself. Turn it off, or delete the item above it.');
    end if;

    with recursive t as (select id from fin.categories where id = p_category_id
                         union all
                         select k.id from fin.categories k join t on k.parent_id = t.id)
    select array_agg(id) into v_ids from t;

    if exists (select 1 from fin.ledger_entries where category_id = any (v_ids)) then
        return lkp.fn_fail('category_used', 'Receipts use this item (or something inside it), so it cannot be deleted. Turn it off instead.');
    end if;

    v_n := array_length(v_ids, 1);
    delete from fin.categories where id = any (v_ids);
    return lkp.fn_ok('Deleted.', jsonb_build_object('deleted', v_n));
exception when foreign_key_violation then
    return lkp.fn_fail('category_used', 'Something still uses this item, so it cannot be deleted. Turn it off instead.');
end $$;

revoke all on function fin.delete_category(integer, integer) from public;

insert into lkp.api_map (api_name, rule_name)
values ('category_delete', 'fin.delete_category')
on conflict (api_name) do update set rule_name = excluded.rule_name;

drop function if exists api.category_delete(integer);
select lkp.make_api_wrapper('category_delete');

-- ---------- 6) ملاحظة على العمود auto_fill_content_type_ids ----------
--  العمود اتعمل فوق وبقى جزء من الشكل، لكن **السلوك** (بند بيملا سطر لكل أكتر من نوع كورس)
--  لسه مش مفعّل: ده محتاج تعديل fin.create_category وfin.sync_auto_categories.
--  نسخة القديم بتعيد كتابة الدالتين من الصفر، وده هيمسح منطق المدمج اللي فيهم،
--  فمش هعملها بالنسخ. لو عايزها: merge_74b بيعدّل الدالتين في مكانهم (تعديل جراحي) وأبعتهولك لوحده.
--  لحد ساعتها: العمود موجود وفاضي، والشجرة شغالة زي ما هي.

commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261228000500_merge_76_counsellor_specialty.sql
-- =====================================================================================
-- =============================================================================================
--  merge_76 — the counsellor's specialty becomes editable
--
--  The staff screens show the specialty (استشارات / صحة نفسية / تغذية) but nothing can change it:
--  api.cns_counsellor_update has no argument for it, so an edit screen has no way to save one.
--  This adds one small rule that sets it, and nothing else changes.
--
--  A separate rule, not a new argument on cns_counsellor_update: adding an argument would create a
--  second overload of the same function name and every existing call would become ambiguous.
--
--  Safe to run more than once. Plain SQL.
-- =============================================================================================
begin;

create or replace function api.cns_counsellor_specialty_set(
    p_therapist_id uuid,
    p_specialty    text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare v text := lower(btrim(coalesce(p_specialty, '')));
begin
    if not sst.fn_i_can('Counselling') then
        return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.');
    end if;
    if v not in ('counseling', 'mental_health', 'nutrition') then
        return lkp.fn_fail('specialty_unknown', 'Unknown specialty.');
    end if;
    update core.therapists set specialty = v::core.specialty_t where id = p_therapist_id;
    if not found then
        return lkp.fn_fail('not_found', 'Counsellor not found.');
    end if;
    return lkp.fn_ok('Specialty saved.');
exception when others then
    return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

revoke all on function api.cns_counsellor_specialty_set(uuid, text) from public;
grant execute on function api.cns_counsellor_specialty_set(uuid, text) to authenticated;

-- check
do $$
begin
    raise notice 'merge_76 COMPLETE — api.cns_counsellor_specialty_set is ready.';
end $$;

commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261228000600_merge_77_move_counsellor_photos.sql
-- =====================================================================================
-- =============================================================================================
--  merge_77 — the nine imported counsellor photos move into this project
--
--  اليوم التسعة مخزّنين كلينكات على مشروع Supabase القديم (dxurselenskgqbjbudqf). شغالين، بس لو
--  المشروع ده اتقفل أو اتمسح، الصور تختفي. الملف ده بيحوّلهم لمسارات نسبية جوه البكت بتاعك.
--
--  الملف **مش بيرفع الصور** — الرفع محتاج جلسة موظف أو مفتاح خدمة، وده حاجة تتعمل من لوحة
--  Supabase أو من شاشة المشيرين. الملف ده بيغيّر photo_path **بس بعد** ما يتأكد إن الملف
--  موجود فعلًا في storage.objects — يعني لو ملف مش مرفوع، سطره مش بيتغير وبيتقالك.
--
--  آمن يتشغّل أكتر من مرة. وفي الآخر جدول بيقول كل صف اتغيّر ولا لأ.
-- =============================================================================================
begin;

-- الصفوف اللي هتتغير: كل واحد بيتغير بس لو الصورة مرفوعة فعلًا
-- باسم ذكي: https://dxurselenskgqbjbudqf.supabase.co/storage/v1/object/public/center-counselor-photos/imports/df556d7c-7115-467b-8d88-c5f608976bb3-6d53159764559216.png
update core.therapists set photo_path = 'counsellors/df556d7c-7115-467b-8d88-c5f608976bb3-6d53159764559216.png'
 where id = 'c4b8d7e6-9773-4df5-8890-3453d20e7598'
   and exists (select 1 from storage.objects o
                where o.bucket_id = 'center-counselor-photos' and o.name = 'counsellors/df556d7c-7115-467b-8d88-c5f608976bb3-6d53159764559216.png');

-- سامح ساويرس: https://dxurselenskgqbjbudqf.supabase.co/storage/v1/object/public/center-counselor-photos/imports/555b7817-cd6c-4f78-aacf-7a9260f52c90-2292c17541c0c305.png
update core.therapists set photo_path = 'counsellors/555b7817-cd6c-4f78-aacf-7a9260f52c90-2292c17541c0c305.png'
 where id = '85ed7bec-f14e-4eda-aba2-7c3e6223a8b1'
   and exists (select 1 from storage.objects o
                where o.bucket_id = 'center-counselor-photos' and o.name = 'counsellors/555b7817-cd6c-4f78-aacf-7a9260f52c90-2292c17541c0c305.png');

-- غادة وجيه: https://dxurselenskgqbjbudqf.supabase.co/storage/v1/object/public/center-counselor-photos/imports/940087fa-165a-4993-840f-ec7974d27ec7-b61592efeaf8cd8e.png
update core.therapists set photo_path = 'counsellors/940087fa-165a-4993-840f-ec7974d27ec7-b61592efeaf8cd8e.png'
 where id = 'd13cbc67-e2df-4825-8b3d-cf49767b198c'
   and exists (select 1 from storage.objects o
                where o.bucket_id = 'center-counselor-photos' and o.name = 'counsellors/940087fa-165a-4993-840f-ec7974d27ec7-b61592efeaf8cd8e.png');

-- فادي خليفة: https://dxurselenskgqbjbudqf.supabase.co/storage/v1/object/public/center-counselor-photos/imports/3646d8c0-eaec-43cf-8b64-a19feb27d08e-8da0354459bfb8a9.png
update core.therapists set photo_path = 'counsellors/3646d8c0-eaec-43cf-8b64-a19feb27d08e-8da0354459bfb8a9.png'
 where id = 'f2fbbae9-4670-45c8-8bc8-bf0d7bf71244'
   and exists (select 1 from storage.objects o
                where o.bucket_id = 'center-counselor-photos' and o.name = 'counsellors/3646d8c0-eaec-43cf-8b64-a19feb27d08e-8da0354459bfb8a9.png');

-- مارسيل عجيب: https://dxurselenskgqbjbudqf.supabase.co/storage/v1/object/public/center-counselor-photos/imports/8a6ee0c7-21bb-4481-b078-915f78a6f1d5-ee7addecee4539e0.png
update core.therapists set photo_path = 'counsellors/8a6ee0c7-21bb-4481-b078-915f78a6f1d5-ee7addecee4539e0.png'
 where id = '6a4ed8ae-7c82-420c-a746-265bf1a8de44'
   and exists (select 1 from storage.objects o
                where o.bucket_id = 'center-counselor-photos' and o.name = 'counsellors/8a6ee0c7-21bb-4481-b078-915f78a6f1d5-ee7addecee4539e0.png');

-- ماري ذكي: https://dxurselenskgqbjbudqf.supabase.co/storage/v1/object/public/center-counselor-photos/imports/5f45bbee-23d8-49f8-af7a-1c0885c18ce1-ff7a02bb14278491.png
update core.therapists set photo_path = 'counsellors/5f45bbee-23d8-49f8-af7a-1c0885c18ce1-ff7a02bb14278491.png'
 where id = 'be6ff311-96d3-4364-99a3-0a476932e487'
   and exists (select 1 from storage.objects o
                where o.bucket_id = 'center-counselor-photos' and o.name = 'counsellors/5f45bbee-23d8-49f8-af7a-1c0885c18ce1-ff7a02bb14278491.png');

-- ماريز أبو غالي: https://dxurselenskgqbjbudqf.supabase.co/storage/v1/object/public/center-counselor-photos/imports/04dedf1a-9a7f-4e59-8979-33e10c5f7471-56dbba88e8ba4218.png
update core.therapists set photo_path = 'counsellors/04dedf1a-9a7f-4e59-8979-33e10c5f7471-56dbba88e8ba4218.png'
 where id = 'a78b9730-3d38-4ef1-8243-b082aa576322'
   and exists (select 1 from storage.objects o
                where o.bucket_id = 'center-counselor-photos' and o.name = 'counsellors/04dedf1a-9a7f-4e59-8979-33e10c5f7471-56dbba88e8ba4218.png');

-- مختارة فوزي: https://dxurselenskgqbjbudqf.supabase.co/storage/v1/object/public/center-counselor-photos/imports/cd517f60-eb9b-4ebe-8ed5-dc4577bec678-0b06f51171423a6e.png
update core.therapists set photo_path = 'counsellors/cd517f60-eb9b-4ebe-8ed5-dc4577bec678-0b06f51171423a6e.png'
 where id = '84c36648-f6d7-4292-99e3-efb76d8ece38'
   and exists (select 1 from storage.objects o
                where o.bucket_id = 'center-counselor-photos' and o.name = 'counsellors/cd517f60-eb9b-4ebe-8ed5-dc4577bec678-0b06f51171423a6e.png');

-- ميرهان سعد: https://dxurselenskgqbjbudqf.supabase.co/storage/v1/object/public/center-counselor-photos/imports/f753935a-5e26-4705-9817-d90d9b9301f4-e8e59f9a50bbdcd5.png
update core.therapists set photo_path = 'counsellors/f753935a-5e26-4705-9817-d90d9b9301f4-e8e59f9a50bbdcd5.png'
 where id = 'ec66f1b9-3e21-4b22-8b37-dcf665b7ec0f'
   and exists (select 1 from storage.objects o
                where o.bucket_id = 'center-counselor-photos' and o.name = 'counsellors/f753935a-5e26-4705-9817-d90d9b9301f4-e8e59f9a50bbdcd5.png');

-- تقرير: إيه اللي اتغيّر وإيه اللي لسه مستني رفع
select t.full_name,
       t.photo_path,
       case when t.photo_path like 'counsellors/%' then 'moved'
            when t.photo_path like 'http%' then 'still on the old project'
            else 'other' end as state
  from core.therapists t
 where t.id in ('c4b8d7e6-9773-4df5-8890-3453d20e7598','85ed7bec-f14e-4eda-aba2-7c3e6223a8b1','d13cbc67-e2df-4825-8b3d-cf49767b198c','f2fbbae9-4670-45c8-8bc8-bf0d7bf71244','6a4ed8ae-7c82-420c-a746-265bf1a8de44','be6ff311-96d3-4364-99a3-0a476932e487','a78b9730-3d38-4ef1-8243-b082aa576322','84c36648-f6d7-4292-99e3-efb76d8ece38','ec66f1b9-3e21-4b22-8b37-dcf665b7ec0f')
 order by t.full_name;

-- لو عايز ترجّع أي صف زي ما كان (عيّن اللي انت عايزه بس):
-- update core.therapists set photo_path = 'https://dxurselenskgqbjbudqf.supabase.co/storage/v1/object/public/center-counselor-photos/imports/df556d7c-7115-467b-8d88-c5f608976bb3-6d53159764559216.png' where id = 'c4b8d7e6-9773-4df5-8890-3453d20e7598';  -- باسم ذكي
-- update core.therapists set photo_path = 'https://dxurselenskgqbjbudqf.supabase.co/storage/v1/object/public/center-counselor-photos/imports/555b7817-cd6c-4f78-aacf-7a9260f52c90-2292c17541c0c305.png' where id = '85ed7bec-f14e-4eda-aba2-7c3e6223a8b1';  -- سامح ساويرس
-- update core.therapists set photo_path = 'https://dxurselenskgqbjbudqf.supabase.co/storage/v1/object/public/center-counselor-photos/imports/940087fa-165a-4993-840f-ec7974d27ec7-b61592efeaf8cd8e.png' where id = 'd13cbc67-e2df-4825-8b3d-cf49767b198c';  -- غادة وجيه
-- update core.therapists set photo_path = 'https://dxurselenskgqbjbudqf.supabase.co/storage/v1/object/public/center-counselor-photos/imports/3646d8c0-eaec-43cf-8b64-a19feb27d08e-8da0354459bfb8a9.png' where id = 'f2fbbae9-4670-45c8-8bc8-bf0d7bf71244';  -- فادي خليفة
-- update core.therapists set photo_path = 'https://dxurselenskgqbjbudqf.supabase.co/storage/v1/object/public/center-counselor-photos/imports/8a6ee0c7-21bb-4481-b078-915f78a6f1d5-ee7addecee4539e0.png' where id = '6a4ed8ae-7c82-420c-a746-265bf1a8de44';  -- مارسيل عجيب
-- update core.therapists set photo_path = 'https://dxurselenskgqbjbudqf.supabase.co/storage/v1/object/public/center-counselor-photos/imports/5f45bbee-23d8-49f8-af7a-1c0885c18ce1-ff7a02bb14278491.png' where id = 'be6ff311-96d3-4364-99a3-0a476932e487';  -- ماري ذكي
-- update core.therapists set photo_path = 'https://dxurselenskgqbjbudqf.supabase.co/storage/v1/object/public/center-counselor-photos/imports/04dedf1a-9a7f-4e59-8979-33e10c5f7471-56dbba88e8ba4218.png' where id = 'a78b9730-3d38-4ef1-8243-b082aa576322';  -- ماريز أبو غالي
-- update core.therapists set photo_path = 'https://dxurselenskgqbjbudqf.supabase.co/storage/v1/object/public/center-counselor-photos/imports/cd517f60-eb9b-4ebe-8ed5-dc4577bec678-0b06f51171423a6e.png' where id = '84c36648-f6d7-4292-99e3-efb76d8ece38';  -- مختارة فوزي
-- update core.therapists set photo_path = 'https://dxurselenskgqbjbudqf.supabase.co/storage/v1/object/public/center-counselor-photos/imports/f753935a-5e26-4705-9817-d90d9b9301f4-e8e59f9a50bbdcd5.png' where id = 'ec66f1b9-3e21-4b22-8b37-dcf665b7ec0f';  -- ميرهان سعد

commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261228000700_merge_78_combined_adds_manager.sql
-- =====================================================================================
begin;
-- merge_78: the combined account adds people, including a manager.
-- Its job is people: from the staff screen it adds an employee to Support (المساندة),
-- to Counselling (المشورة), or makes them a manager. The old rule let only a
-- user_level_id = 1 manager create a manager; a combined account (level 2,
-- access_role = 'combined') was refused. This loosens exactly that one check,
-- for combined accounts only. Nothing else about creating users changes.
-- Run after merge_77. Safe to run twice.
CREATE OR REPLACE FUNCTION sst.create_staff(p_full_name text, p_username text, p_user_level_id integer, p_email text DEFAULT NULL::text, p_can_use_service_app boolean DEFAULT NULL::boolean, p_can_use_counselling_app boolean DEFAULT NULL::boolean, p_person_id integer DEFAULT NULL::integer, p_auth_user_id uuid DEFAULT NULL::uuid, p_by integer DEFAULT NULL::integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE
    v_bootstrap boolean := NOT EXISTS (SELECT 1 FROM sst.support_team WHERE user_level_id = 1 AND NOT is_system_account AND is_active);
    v_prefix    text;
    v_code      text;
    v_id        integer;
    v_svc       boolean;
    v_cns       boolean;
BEGIN
    IF NOT v_bootstrap AND NOT sst.fn_has_access(p_by, 'StaffManage') THEN
        RETURN lkp.fn_fail('manager_only', 'Only a manager can create users.');
    END IF;
    IF NOT v_bootstrap AND coalesce(p_user_level_id, 2) = 1
       AND NOT sst.fn_has_access(p_by, 'Manager')
       AND NOT EXISTS (SELECT 1 FROM sst.support_team s
                        WHERE s.id = p_by AND s.access_role = 'combined' AND s.is_active) THEN
        RETURN lkp.fn_fail('manager_only', 'Only a manager or the combined account can create a manager.');
    END IF;
    IF p_by IS NOT NULL AND sst.fn_current_staff_id() IS NOT NULL AND p_by <> sst.fn_current_staff_id() THEN
        RETURN lkp.fn_fail('not_allowed', 'The account does not match the signed-in user.');
    END IF;
    IF v_bootstrap AND p_user_level_id IS DISTINCT FROM 1 THEN
        RETURN lkp.fn_fail('first_user_manager', 'The first account of the system must be a Manager.');
    END IF;

    p_full_name := btrim(coalesce(p_full_name, ''));
    p_username  := lower(btrim(coalesce(p_username, '')));
    p_email     := nullif(lower(btrim(p_email)), '');
    IF p_full_name = '' THEN RETURN lkp.fn_fail('name_required', 'Full name is required.'); END IF;
    IF p_username !~ '^[a-z0-9._-]{3,30}$' THEN
        RETURN lkp.fn_fail('username_invalid', 'Username: 3 to 30 characters, only English letters, digits, dot, dash or underscore, no spaces.');
    END IF;
    IF EXISTS (SELECT 1 FROM sst.support_team WHERE lower(username) = p_username) THEN
        RETURN lkp.fn_fail('username_taken', 'This username is already taken.');
    END IF;
    SELECT code_prefix INTO v_prefix FROM lkp.user_levels WHERE id = p_user_level_id;
    IF v_prefix IS NULL THEN RETURN lkp.fn_fail('level_invalid', 'Invalid user level.'); END IF;
    IF p_email IS NOT NULL AND p_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN
        RETURN lkp.fn_fail('email_invalid', 'The e-mail address is not valid.');
    END IF;
    IF p_email IS NOT NULL AND EXISTS (SELECT 1 FROM sst.support_team WHERE lower(email) = p_email) THEN
        RETURN lkp.fn_fail('email_taken', 'Another user already has this e-mail.');
    END IF;
    IF p_person_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM prg.persons WHERE id = p_person_id) THEN
        RETURN lkp.fn_fail('person_not_found', 'Linked person not found.');
    END IF;

    IF p_auth_user_id IS NULL THEN
        RETURN lkp.fn_ok('Ready to create the user.',
                         jsonb_build_object('login_email', p_username || '@' ||
                             (SELECT setting_value FROM lkp.app_settings WHERE setting_key = 'StaffLoginDomain')));
    END IF;
    IF EXISTS (SELECT 1 FROM sst.support_team WHERE auth_user_id = p_auth_user_id) THEN
        RETURN lkp.fn_fail('login_in_use', 'This login account already belongs to another user.');
    END IF;

    v_svc := coalesce(p_can_use_service_app,     p_user_level_id = 1);
    v_cns := coalesce(p_can_use_counselling_app, p_user_level_id = 1);
    v_code := v_prefix || '-' || lpad(lkp.fn_next_number(v_prefix)::text, 4, '0');

    INSERT INTO sst.support_team (user_code, username, full_name, email, user_level_id, can_use_service_app, can_use_counselling_app,
                                  auth_user_id, must_change_password, person_id, created_by_id)
    VALUES (v_code, p_username, p_full_name, p_email, p_user_level_id, v_svc, v_cns,
            p_auth_user_id, true, p_person_id, (SELECT id FROM sst.support_team WHERE id = p_by))
    RETURNING id INTO v_id;

    RETURN lkp.fn_ok('User created: ' || v_code || ' (' || p_username || '). The user must change the password at first sign-in.'
                     || CASE WHEN NOT v_svc AND NOT v_cns THEN ' Note: no app access was given yet.' ELSE '' END,
                     jsonb_build_object('staff_id', v_id, 'user_code', v_code));
EXCEPTION WHEN unique_violation OR check_violation OR foreign_key_violation THEN
    RETURN lkp.fn_fail_from_error(SQLSTATE, SQLERRM);
END $function$;
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261228000800_merge_79_finish_merge_74.sql
-- =====================================================================================
-- merge_79: complete merge_74 on a database where it never ran.
-- His database answered 0,0,0,0,0 to the check: none of merge_74 is there.
-- This is merge_74 exactly (the file committed in the repo as
-- 20261228000400_merge_74_category_features.sql, byte for byte), with the
-- five-number check appended at the end so one paste tells you it worked.
-- Safe to run more than once: it only adds columns if missing, appends one
-- column to fin.vw_category_paths with create or replace (fin.vw_ledger depends
-- on that view, so it is never dropped), rebuilds only the two api views, and
-- recreates the two rules and their wrappers.
-- =============================================================================================
--  merge_74 — the three finance-tree features the merge left behind
--
--  1) حذف بند مالي اتعمل بالغلط (مع اللي جواه) — بشرط إن مفيش إيصال بيستخدمه.
--  2) إظهار / إخفاء بند يدوي للاستقبال (show_to_reception + set_category_reception).
--  3) بند تلقائي بيملا سطر لكل أكتر من نوع كورس (auto_fill_content_type_ids).
--
--  كل الجمل محروسة: تشغيل الملف مرتين مش بيعمل خطأ ومش بيغيّر حاجة في المرة التانية.
--  الملف كله في معاملة واحدة: لو وقع في النص، مفيش حاجة بتتسجّل.
--  SQL عادي — مفيش أوامر psql.
-- =============================================================================================
begin;

-- ---------- 1) العمودين ----------
alter table fin.categories add column if not exists show_to_reception boolean not null default true;
alter table fin.categories add column if not exists auto_fill_content_type_ids integer[];

do $$
begin
    if not exists (select 1 from pg_constraint
                   where conname = 'ck_categories_auto_types'
                     and conrelid = 'fin.categories'::regclass) then
        alter table fin.categories add constraint ck_categories_auto_types check (
            auto_fill_content_type_ids is null
            or (auto_fill_content_type_id is not null
                and auto_fill_content_type_id = any (auto_fill_content_type_ids)
                and cardinality(auto_fill_content_type_ids) >= 2));
        raise notice 'merge_74: added ck_categories_auto_types.';
    else
        raise notice 'merge_74: ck_categories_auto_types already there — skipped.';
    end if;
end $$;

-- ---------- 2) api.categories: بنفس ترتيب المدمج، والعمودين الجديدين في الآخر ----------
drop view if exists api.categories;
create view api.categories as
select c.id, c.parent_id, c.level_no, c.parent_level_no, c.cash_flow_type_id, c.category_name, c.sort_order, c.is_active,
       c.auto_fill_content_type_id, c.auto_fill_counsellors, c.content_id, c.linked_person_id,
       c.created_at, c.created_by_id, c.modified_at, c.modified_by_id,
       c.department_id,
       p.category_name as parent_name,
       c.show_to_reception,
       c.auto_fill_content_type_ids
from fin.categories c
left join fin.categories p on p.id = c.parent_id
where (select sst.fn_i_can('Manager'));

revoke all on api.categories from public;
revoke all on api.categories from anon;
grant select on api.categories to authenticated;

-- ---------- 3) الشجرة المسطّحة بتشيل العلم ----------
--  fin.vw_category_paths: create or replace (بيضيف العمود في الآخر، فمفيش مشكلة).
--  api.category_paths: من جديد، لأن ترتيب الأعمدة ممكن يكون مختلف من نسخة للتانية.
drop view if exists api.category_paths;

create or replace view fin.vw_category_paths as
select c3.id as category_id,
       c3.cash_flow_type_id,
       c0.id as level0_id, c0.category_name as level0_name,
       c1.id as level1_id, c1.category_name as level1_name,
       c2.id as level2_id, c2.category_name as level2_name,
       c3.id as level3_id, c3.category_name as level3_name,
       c0.category_name || ' > ' || c1.category_name || ' > ' || c2.category_name || ' > ' || c3.category_name as full_path,
       c3.content_id,
       c3.linked_person_id,
       c2.auto_fill_counsellors as is_counsellor_row,
       (c0.is_active and c1.is_active and c2.is_active and c3.is_active) as is_selectable,
       c3.show_to_reception
from fin.categories c3
join fin.categories c2 on c2.id = c3.parent_id
join fin.categories c1 on c1.id = c2.parent_id
join fin.categories c0 on c0.id = c1.parent_id
where c3.level_no = 3;

create view api.category_paths as
select v.category_id,
       v.cash_flow_type_id,
       v.level0_id, v.level0_name,
       v.level1_id, v.level1_name,
       v.level2_id, v.level2_name,
       v.level3_id, v.level3_name,
       v.full_path,
       v.content_id,
       v.linked_person_id,
       v.is_counsellor_row,
       v.is_selectable,
       c.department_id,
       v.show_to_reception
from fin.vw_category_paths v
join fin.categories c on c.id = v.category_id
where (select sst.fn_i_can_any(array['Service', 'Counselling', 'Manager']));

revoke all on api.category_paths from public;
revoke all on api.category_paths from anon;
grant select on api.category_paths to authenticated;

-- ---------- 4) إظهار / إخفاء بند للاستقبال ----------
create or replace function fin.set_category_reception(
    p_category_id integer,
    p_show        boolean,
    p_by          integer default null
) returns jsonb language plpgsql volatile set search_path = '' as $$
declare c record;
begin
    if not sst.fn_has_access(p_by, 'Manager') then
        return lkp.fn_fail('manager_only', 'Only a manager can change the finance tree.');
    end if;
    select * into c from fin.categories where id = p_category_id;
    if c.id is null then return lkp.fn_fail('category_not_found', 'Category not found.'); end if;
    if c.level_no <> 3 or c.content_id is not null or c.linked_person_id is not null then
        return lkp.fn_fail('reception_level', 'Only a manual item classification (level 3) can be shown or hidden for the receptionists.');
    end if;
    if p_show is null then return lkp.fn_fail('reception_choice', 'Choose show or hide.'); end if;
    update fin.categories set show_to_reception = p_show, modified_by_id = p_by where id = p_category_id;
    return lkp.fn_ok(case when p_show then 'Shown to the receptionists.' else 'Hidden from the receptionists.' end);
end $$;

revoke all on function fin.set_category_reception(integer, boolean, integer) from public;

insert into lkp.api_map (api_name, rule_name)
values ('category_reception_set', 'fin.set_category_reception')
on conflict (api_name) do update set rule_name = excluded.rule_name;

drop function if exists api.category_reception_set(integer, boolean);
select lkp.make_api_wrapper('category_reception_set');

-- ---------- 5) حذف بند اتعمل بالغلط ----------
create or replace function fin.delete_category(
    p_category_id integer,
    p_by          integer default null
) returns jsonb language plpgsql volatile set search_path = '' as $$
declare c record; v_ids integer[]; v_n integer;
begin
    if not sst.fn_has_access(p_by, 'Manager') then
        return lkp.fn_fail('manager_only', 'Only a manager can change the finance tree.');
    end if;
    select * into c from fin.categories where id = p_category_id;
    if c.id is null then return lkp.fn_fail('category_not_found', 'Category not found.'); end if;
    if c.level_no = 0 then
        return lkp.fn_fail('root_fixed', 'The two level-0 rows (Revenue / Expense) are fixed.');
    end if;
    if c.content_id is not null or c.linked_person_id is not null then
        return lkp.fn_fail('delete_automatic', 'An automatic line cannot be deleted by itself. Turn it off, or delete the item above it.');
    end if;

    with recursive t as (select id from fin.categories where id = p_category_id
                         union all
                         select k.id from fin.categories k join t on k.parent_id = t.id)
    select array_agg(id) into v_ids from t;

    if exists (select 1 from fin.ledger_entries where category_id = any (v_ids)) then
        return lkp.fn_fail('category_used', 'Receipts use this item (or something inside it), so it cannot be deleted. Turn it off instead.');
    end if;

    v_n := array_length(v_ids, 1);
    delete from fin.categories where id = any (v_ids);
    return lkp.fn_ok('Deleted.', jsonb_build_object('deleted', v_n));
exception when foreign_key_violation then
    return lkp.fn_fail('category_used', 'Something still uses this item, so it cannot be deleted. Turn it off instead.');
end $$;

revoke all on function fin.delete_category(integer, integer) from public;

insert into lkp.api_map (api_name, rule_name)
values ('category_delete', 'fin.delete_category')
on conflict (api_name) do update set rule_name = excluded.rule_name;

drop function if exists api.category_delete(integer);
select lkp.make_api_wrapper('category_delete');

-- ---------- 6) ملاحظة على العمود auto_fill_content_type_ids ----------
--  العمود اتعمل فوق وبقى جزء من الشكل، لكن **السلوك** (بند بيملا سطر لكل أكتر من نوع كورس)
--  لسه مش مفعّل: ده محتاج تعديل fin.create_category وfin.sync_auto_categories.
--  نسخة القديم بتعيد كتابة الدالتين من الصفر، وده هيمسح منطق المدمج اللي فيهم،
--  فمش هعملها بالنسخ. لو عايزها: merge_74b بيعدّل الدالتين في مكانهم (تعديل جراحي) وأبعتهولك لوحده.
--  لحد ساعتها: العمود موجود وفاضي، والشجرة شغالة زي ما هي.

commit;

-- Read-only check: did merge_74 fully apply? Nothing is changed by this file.
-- Run it in the SQL editor and send me the single row it prints.
select
  (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'api' and p.proname = 'category_reception_set')            as api_reception_set,
  (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'api' and p.proname = 'category_delete')                    as api_category_delete,
  (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'fin' and p.proname in ('set_category_reception','delete_category')) as fin_functions,
  (select count(*) from information_schema.columns
     where table_schema = 'fin' and table_name = 'categories'
       and column_name in ('show_to_reception','auto_fill_content_type_ids'))      as fin_columns,
  (select count(*) from information_schema.columns
     where table_schema = 'api' and table_name = 'categories'
       and column_name = 'show_to_reception')                                      as api_view_column;

-- =====================================================================================
-- FILE: supabase/migrations/20261228000900_merge_80_photos_at_bucket_root.sql
-- =====================================================================================
-- =============================================================================================
--  merge_80 — الصور التسعة اترفعت في جذر البكت، مش جوه مجلد counsellors
--
--  merge_77 كان بيدوّر على counsellors/<file>، فمكانش هيلاقي حاجة. الملف ده بيحوّل photo_path
--  لاسم الملف بس (من غير مجلد) — وده اللي بيخلي الرابط يبقى
--  .../storage/v1/object/public/center-counselor-photos/<file>
--
--  القاعدة: الصف بيتغيّر **بس** لو:
--    1) photo_path بتاعه لسه لينك على المشروع القديم dxurselenskgqbjbudqf، و
--    2) فيه ملف بنفس الاسم موجود فعلًا في storage.objects في جذر البكت.
--  أي صف تاني — بما فيهم الست صور اللي انت رفعتهم بنفسك في مجلد counsellors — مابيتلمسش.
--
--  آمن يتشغّل أكتر من مرة: بعد أول مرة الصفوف بقت أسماء ملفات مش لينكات، فمش هتتطابق تاني.
--  في الآخر صف واحد بالأرقام + جدول بكل مشير وصورة وصورته في أنهي حالة.
-- =============================================================================================
begin;

with targets as (
  select t.id,
         regexp_replace(t.photo_path, '^.*/', '') as fname
    from core.therapists t
   where t.photo_path like '%dxurselenskgqbjbudqf%'
     and coalesce(t.photo_path, '') <> ''
),
ready as (
  select tg.id, tg.fname
    from targets tg
   where exists (select 1 from storage.objects o
                  where o.bucket_id = 'center-counselor-photos'
                    and o.name = tg.fname)
)
update core.therapists t
   set photo_path = r.fname
  from ready r
 where t.id = r.id;

-- صف واحد بالأرقام
select
  (select count(*) from core.therapists t
    where t.photo_path not like 'http%'
      and t.photo_path not like '%/%'
      and exists (select 1 from storage.objects o
                   where o.bucket_id = 'center-counselor-photos' and o.name = t.photo_path)) as at_bucket_root,
  (select count(*) from core.therapists where photo_path like '%dxurselenskgqbjbudqf%')            as still_on_old_project,
  (select count(*) from core.therapists where photo_path like 'counsellors/%')                     as in_counsellors_folder,
  (select count(*) from core.therapists where coalesce(photo_path, '') = '')                       as no_photo;

-- التفصيل: كل مشير ليه صورة، وحالته
select t.full_name,
       t.photo_path,
       case when t.photo_path like '%dxurselenskgqbjbudqf%' then 'still on the old project — file not at the bucket root'
            when t.photo_path like 'counsellors/%'           then 'in the counsellors folder (left alone)'
            when t.photo_path not like '%/%'                 then 'at the bucket root'
            else 'other' end as state
  from core.therapists t
 where coalesce(t.photo_path, '') <> ''
 order by state, t.full_name;

commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261228001000_merge_81_intakes_and_expense_items.sql
-- =====================================================================================
-- =============================================================================================
-- merge_81: public counselling forms, staff review queues, and useful finance categories
--
-- Public requests are kept in the existing staging table. They do not create a counsellor,
-- beneficiary, appointment, or payment until staff have reviewed the request.
-- The finance table remains one ledger; these leaf categories make everyday expenses visible
-- and selectable for either department.
-- =============================================================================================
begin;

alter table stg.form_submissions add column if not exists answers jsonb;
alter table stg.form_submissions add column if not exists applicant_name_ar text;
alter table stg.form_submissions add column if not exists applicant_name_en text;

-- Seed practical expense items for both departments. Every receipt still writes to the one ledger.
do $seed$
declare
    v_exp_root integer;
    v_department integer;
    v_branch integer;
    v_group integer;
    v_branch_name text;
    item record;
begin
    select id into v_exp_root from fin.categories where level_no = 0 and cash_flow_type_id = 2 limit 1;
    if v_exp_root is null then raise exception 'The Expense root category is missing.'; end if;

    for v_department in select id from lkp.departments where id in (1, 2) order by id loop
        v_branch_name := case v_department when 1 then 'مصروفات تشغيلية' else 'مصروفات المشورة' end;
        select id into v_branch from fin.categories
         where parent_id = v_exp_root and category_name = v_branch_name and department_id = v_department;
        if v_branch is null then
            insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
            values (v_exp_root, 1, 2, v_branch_name, 80, v_department) returning id into v_branch;
        end if;

        for item in
            select * from (values
                ('خدمات المكان', 'كهرباء', 1),
                ('خدمات المكان', 'مياه', 2),
                ('خدمات المكان', 'غاز', 3),
                ('خدمات المكان', 'إنترنت واتصالات', 4),
                ('خدمات المكان', 'إيجار', 5),
                ('مستلزمات', 'أدوات مكتبية', 1),
                ('مستلزمات', 'مستلزمات جلسات', 2),
                ('مستلزمات', 'مستلزمات دورات', 3),
                ('مستلزمات', 'نظافة', 4),
                ('مستلزمات', 'طباعة وتصوير', 5),
                ('تشغيل ونقل', 'صيانة', 1),
                ('تشغيل ونقل', 'مواصلات', 2),
                ('تشغيل ونقل', 'ضيافة', 3),
                ('تشغيل ونقل', 'رسوم بنكية', 4),
                ('تشغيل ونقل', 'مصروفات أخرى', 5)
            ) as x(group_name, item_name, item_order)
        loop
            select id into v_group from fin.categories
             where parent_id = v_branch and category_name = item.group_name and department_id = v_department;
            if v_group is null then
                insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
                values (v_branch, 2, 2, item.group_name,
                        case item.group_name when 'خدمات المكان' then 1 when 'مستلزمات' then 2 else 3 end,
                        v_department) returning id into v_group;
            end if;
            if not exists (select 1 from fin.categories where parent_id = v_group and category_name = item.item_name) then
                insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
                values (v_group, 3, 2, item.item_name, item.item_order, v_department);
            end if;
        end loop;
    end loop;
end $seed$;

-- Counselling staff can use the same named leaf categories in their expense form.
create or replace view api.cns_expense_categories as
select p.category_id, p.full_path, p.level1_name, p.level2_name, p.level3_name
from fin.vw_category_paths p
join fin.categories c on c.id = p.category_id
where c.department_id = 2 and c.cash_flow_type_id = 2 and p.is_selectable and not p.is_counsellor_row
  and (select sst.fn_i_can_any(array['Counselling', 'Manager']));
revoke all on api.cns_expense_categories from public, anon;
grant select on api.cns_expense_categories to authenticated;

-- finance.expenses predates the shared ledger and stores the chosen category as text. When the
-- text matches one of the full paths above, replace the mirror's generic fallback with that leaf.
create or replace function fin.trg_map_counselling_expense_category() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
    update fin.ledger_entries l
       set category_id = p.category_id
      from fin.vw_category_paths p
      join fin.categories c on c.id = p.category_id
     where l.source_table = 'expenses' and l.source_id = new.id
       and p.full_path = new.category and c.department_id = 2 and c.cash_flow_type_id = 2;
    return null;
end $$;

drop trigger if exists trg_91_map_counselling_expense_category on finance.expenses;
create trigger trg_91_map_counselling_expense_category
after insert or update of category on finance.expenses
for each row execute function fin.trg_map_counselling_expense_category();

create or replace view api.public_course_submissions as
select f.id as submission_id, f.form_id, f.received_at, f.submitted_at, f.processing_status,
       f.attempt_count, f.error_message, f.applicant_name, f.applicant_name_ar, f.applicant_name_en,
       f.applicant_mobile, f.applicant_email, f.applicant_birth_date, f.applicant_gender,
       f.participant_is_dependent, f.participant_name, f.participant_name_ar, f.participant_name_en,
       f.participant_birth_date, f.participant_gender, f.answers, f.round_id, f.enrollment_id,
       f.handled_note, s.full_name as handled_by, c.content_name, r.round_number, r.form_choice_label
from stg.form_submissions f
left join prg.rounds r on r.id = f.round_id
left join prg.content c on c.id = r.content_id
left join sst.support_team s on s.id = f.handled_by_id
where f.form_id in ('site', 'web') and (select sst.fn_i_can_any(array['Service', 'Manager']));
revoke all on api.public_course_submissions from public, anon;
grant select on api.public_course_submissions to authenticated;

create or replace view api.counselling_submissions as
select f.id as submission_id, f.form_id, f.received_at, f.processing_status, f.applicant_name,
       f.applicant_name_ar, f.applicant_name_en, f.applicant_mobile, f.applicant_email,
       f.answers, f.handled_note, s.full_name as handled_by
from stg.form_submissions f
left join sst.support_team s on s.id = f.handled_by_id
where f.form_id in ('public_counselling_request', 'public_counsellor_application')
  and (select sst.fn_i_can_any(array['Counselling', 'Manager']));
revoke all on api.counselling_submissions from public, anon;
grant select on api.counselling_submissions to authenticated;

create or replace function api.public_counselling_request(
    p_response_id text,
    p_name_ar text,
    p_name_en text,
    p_mobile text,
    p_email text default null,
    p_age integer default null,
    p_is_married boolean default null,
    p_counsellor_id uuid default null,
    p_session_type text default 'individual',
    p_message text default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_mobile text; v_id integer;
begin
    p_response_id := nullif(btrim(p_response_id), '');
    p_name_ar := nullif(btrim(p_name_ar), '');
    p_name_en := nullif(btrim(p_name_en), '');
    v_mobile := prg.fn_normalize_mobile(p_mobile);
    if p_response_id is null or length(p_response_id) > 100 then return lkp.fn_fail('response_id_required', 'Reload the page and try again.'); end if;
    if p_name_ar is null or p_name_en is null then return lkp.fn_fail('name_required', 'Enter the name in Arabic and English.'); end if;
    if length(p_name_ar) > 150 or length(p_name_en) > 150 then return lkp.fn_fail('too_long', 'The name is too long.'); end if;
    if v_mobile is null then return lkp.fn_fail('mobile_invalid', 'Enter a valid mobile number.'); end if;
    if p_email is not null and btrim(p_email) <> '' and btrim(p_email) !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then return lkp.fn_fail('email_invalid', 'The e-mail address is not valid.'); end if;
    if p_age is not null and (p_age < 1 or p_age > 120) then return lkp.fn_fail('age_invalid', 'Enter an age from 1 to 120.'); end if;
    if p_session_type is null or p_session_type not in ('individual', 'couple') then return lkp.fn_fail('session_type_invalid', 'Choose an available session type.'); end if;
    if length(coalesce(p_message, '')) > 1000 then return lkp.fn_fail('message_too_long', 'The message is too long.'); end if;
    if p_counsellor_id is not null and not exists (select 1 from core.therapists where id = p_counsellor_id and is_active and archived_at is null) then
        return lkp.fn_fail('counsellor_not_found', 'Choose a counsellor who is currently available.');
    end if;
    select id into v_id from stg.form_submissions where form_id = 'public_counselling_request' and response_id = p_response_id;
    if v_id is not null then return lkp.fn_ok('Request received.', jsonb_build_object('submission_id', v_id)); end if;
    if (select count(*) from stg.form_submissions where received_at > lkp.fn_now() - interval '1 hour') >= lkp.fn_setting_int('FormMaxPerHour', 300) then
        return lkp.fn_fail('busy', 'We are receiving many requests right now. Try again later.');
    end if;
    if (select count(*) from stg.form_submissions where received_at > lkp.fn_now() - interval '1 hour' and prg.fn_normalize_mobile(applicant_mobile) = v_mobile)
       >= lkp.fn_setting_int('FormMaxPerMobilePerHour', 3) then
        return lkp.fn_fail('too_many', 'Several requests were sent from this number recently.');
    end if;
    insert into stg.form_submissions (form_id, response_id, service_choice, submitted_at, applicant_name,
        applicant_name_ar, applicant_name_en, applicant_mobile, applicant_email, answers)
    values ('public_counselling_request', p_response_id, 'Session request', lkp.fn_now(), p_name_en,
        p_name_ar, p_name_en, btrim(p_mobile), nullif(btrim(p_email), ''),
        jsonb_build_object('age', p_age, 'is_married', p_is_married, 'counsellor_id', p_counsellor_id,
                           'session_type', p_session_type, 'message', nullif(btrim(p_message), '')))
    on conflict (form_id, response_id) do nothing
    returning id into v_id;
    if v_id is null then
        select id into v_id from stg.form_submissions where form_id = 'public_counselling_request' and response_id = p_response_id;
    end if;
    return lkp.fn_ok('Request received.', jsonb_build_object('submission_id', v_id));
exception when others then return lkp.fn_fail('error', 'The request could not be sent. Try again.');
end $$;

create or replace function api.public_counsellor_application(
    p_response_id text,
    p_name_ar text,
    p_name_en text,
    p_mobile text,
    p_email text,
    p_specialty text,
    p_experience_years integer,
    p_qualifications text,
    p_message text default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_mobile text; v_id integer;
begin
    p_response_id := nullif(btrim(p_response_id), '');
    p_name_ar := nullif(btrim(p_name_ar), '');
    p_name_en := nullif(btrim(p_name_en), '');
    v_mobile := prg.fn_normalize_mobile(p_mobile);
    if p_response_id is null or length(p_response_id) > 100 then return lkp.fn_fail('response_id_required', 'Reload the page and try again.'); end if;
    if p_name_ar is null or p_name_en is null then return lkp.fn_fail('name_required', 'Enter the name in Arabic and English.'); end if;
    if length(p_name_ar) > 150 or length(p_name_en) > 150 then return lkp.fn_fail('too_long', 'The name is too long.'); end if;
    if v_mobile is null then return lkp.fn_fail('mobile_invalid', 'Enter a valid mobile number.'); end if;
    if p_email is null or btrim(p_email) !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then return lkp.fn_fail('email_invalid', 'Enter a valid e-mail address.'); end if;
    if p_specialty is null or p_specialty not in ('counseling', 'nutrition', 'mental_health') then return lkp.fn_fail('specialty_invalid', 'Choose a specialty.'); end if;
    if p_experience_years is null or p_experience_years < 0 or p_experience_years > 70 then return lkp.fn_fail('experience_invalid', 'Enter experience from 0 to 70 years.'); end if;
    if length(coalesce(p_qualifications, '')) > 1000 or length(coalesce(p_message, '')) > 1500 then return lkp.fn_fail('message_too_long', 'Some answers are too long.'); end if;
    select id into v_id from stg.form_submissions where form_id = 'public_counsellor_application' and response_id = p_response_id;
    if v_id is not null then return lkp.fn_ok('Application received.', jsonb_build_object('submission_id', v_id)); end if;
    if (select count(*) from stg.form_submissions where received_at > lkp.fn_now() - interval '1 hour') >= lkp.fn_setting_int('FormMaxPerHour', 300) then
        return lkp.fn_fail('busy', 'We are receiving many requests right now. Try again later.');
    end if;
    if (select count(*) from stg.form_submissions where received_at > lkp.fn_now() - interval '1 hour' and prg.fn_normalize_mobile(applicant_mobile) = v_mobile)
       >= lkp.fn_setting_int('FormMaxPerMobilePerHour', 3) then
        return lkp.fn_fail('too_many', 'Several requests were sent from this number recently.');
    end if;
    insert into stg.form_submissions (form_id, response_id, service_choice, submitted_at, applicant_name,
        applicant_name_ar, applicant_name_en, applicant_mobile, applicant_email, answers)
    values ('public_counsellor_application', p_response_id, 'Counsellor application', lkp.fn_now(), p_name_en,
        p_name_ar, p_name_en, btrim(p_mobile), nullif(btrim(p_email), ''),
        jsonb_build_object('specialty', p_specialty, 'experience_years', p_experience_years,
                           'qualifications', nullif(btrim(p_qualifications), ''), 'message', nullif(btrim(p_message), '')))
    on conflict (form_id, response_id) do nothing
    returning id into v_id;
    if v_id is null then
        select id into v_id from stg.form_submissions where form_id = 'public_counsellor_application' and response_id = p_response_id;
    end if;
    return lkp.fn_ok('Application received.', jsonb_build_object('submission_id', v_id));
exception when others then return lkp.fn_fail('error', 'The application could not be sent. Try again.');
end $$;

create or replace function api.cns_intake_decide(p_submission_id integer, p_decision text, p_note text default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_status text;
begin
    if not sst.fn_i_can_any(array['Counselling', 'Manager']) then return lkp.fn_fail('not_allowed', 'You do not have access to Counselling.'); end if;
    if p_decision is null or p_decision not in ('Processed', 'Dismissed') then return lkp.fn_fail('decision_invalid', 'Choose accept or reject.'); end if;
    if p_decision = 'Dismissed' and nullif(btrim(p_note), '') is null then return lkp.fn_fail('reason_required', 'Write a short reason before rejecting.'); end if;
    select processing_status into v_status from stg.form_submissions
     where id = p_submission_id and form_id in ('public_counselling_request', 'public_counsellor_application') for update;
    if not found then return lkp.fn_fail('submission_not_found', 'This request was not found.'); end if;
    if v_status <> 'Pending' then return lkp.fn_fail('already_handled', 'This request has already been handled.'); end if;
    update stg.form_submissions
       set processing_status = p_decision, handled_by_id = sst.fn_current_staff_id(), handled_note = nullif(btrim(p_note), ''),
           processed_at = case when p_decision = 'Processed' then lkp.fn_now() else processed_at end
     where id = p_submission_id;
    return lkp.fn_ok(case when p_decision = 'Processed' then 'Request accepted.' else 'Request declined.' end);
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.course_submission_retry(p_submission_id integer, p_round_id integer default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_status text;
begin
    if not sst.fn_i_can('Service') then return lkp.fn_fail('not_allowed', 'You do not have access to the Service part.'); end if;
    select processing_status into v_status from stg.form_submissions where id = p_submission_id and form_id in ('site', 'web') for update;
    if not found then return lkp.fn_fail('submission_not_found', 'Course application not found.'); end if;
    if v_status not in ('Pending', 'Failed') then return lkp.fn_fail('submission_already_handled', 'Only pending or failed applications can be retried.'); end if;
    return stg.retry_submission(p_submission_id, p_round_id, sst.fn_current_staff_id());
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.course_submission_dismiss(p_submission_id integer, p_note text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_status text;
begin
    if not sst.fn_i_can('Service') then return lkp.fn_fail('not_allowed', 'You do not have access to the Service part.'); end if;
    select processing_status into v_status from stg.form_submissions where id = p_submission_id and form_id in ('site', 'web') for update;
    if not found then return lkp.fn_fail('submission_not_found', 'Course application not found.'); end if;
    if v_status not in ('Pending', 'Failed') then return lkp.fn_fail('submission_already_handled', 'Only pending or failed applications can be closed.'); end if;
    return stg.dismiss_submission(p_submission_id, p_note, sst.fn_current_staff_id());
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

revoke all on function api.public_counselling_request(text, text, text, text, text, integer, boolean, uuid, text, text) from public;
revoke all on function api.public_counsellor_application(text, text, text, text, text, text, integer, text, text) from public;
revoke all on function api.cns_intake_decide(integer, text, text) from public, anon;
revoke all on function api.course_submission_retry(integer, integer) from public, anon;
revoke all on function api.course_submission_dismiss(integer, text) from public, anon;
grant execute on function api.public_counselling_request(text, text, text, text, text, integer, boolean, uuid, text, text) to anon, authenticated;
grant execute on function api.public_counsellor_application(text, text, text, text, text, text, integer, text, text) to anon, authenticated;
grant execute on function api.cns_intake_decide(integer, text, text) to authenticated;
grant execute on function api.course_submission_retry(integer, integer) to authenticated;
grant execute on function api.course_submission_dismiss(integer, text) to authenticated;

commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261229000100_merge_90_counselling_income_item.sql
-- =====================================================================================
-- =============================================================================================
-- merge_90: a plain income item for the counselling department
--
-- Until now the counselling side had only two ways to take money in: a session payment (which needs
-- a booking that was marked Attended) and a donation. A centre also takes money that is neither -
-- a session paid without a booking, a transfer from an old sheet, a refund coming back. The courses
-- side already has "نشاط آخر > عام > إيراد آخر" for exactly this; this file gives the counselling
-- department the same line, and a view that lists the counselling income items for its own screens.
-- =============================================================================================

begin;

do $$
declare
    v_rev integer;
    v_branch integer;
    v_group integer;
begin
    select id into v_rev from fin.categories where level_no = 0 and cash_flow_type_id = 1;
    if v_rev is null then raise exception 'The Revenue root category is missing.'; end if;

    select id into v_branch from fin.categories
     where parent_id = v_rev and level_no = 1 and cash_flow_type_id = 1
       and category_name = 'إيرادات أخرى' and department_id = 2;
    if v_branch is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
        values (v_rev, 1, 1, 'إيرادات أخرى', 30, 2) returning id into v_branch;
    end if;

    select id into v_group from fin.categories
     where parent_id = v_branch and level_no = 2 and category_name = 'عام';
    if v_group is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
        values (v_branch, 2, 1, 'عام', 1, 2) returning id into v_group;
    end if;

    if not exists (select 1 from fin.categories where parent_id = v_group and level_no = 3 and category_name = 'إيراد آخر') then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
        values (v_group, 3, 1, 'إيراد آخر', 1, 2);
    end if;
end $$;

-- The counselling income items its own screens may pick, next to api.cns_expense_categories.
create or replace view api.cns_income_categories as
select p.category_id, p.full_path, p.level1_name, p.level2_name, p.level3_name
from fin.vw_category_paths p
join fin.categories c on c.id = p.category_id
where c.department_id = 2 and c.cash_flow_type_id = 1 and p.is_selectable and not p.is_counsellor_row
  and (select sst.fn_i_can_any(array['Counselling', 'Manager']));
revoke all on api.cns_income_categories from public, anon;
grant select on api.cns_income_categories to authenticated;

commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261229000200_merge_91_counselling_expense_items.sql
-- =====================================================================================
-- =============================================================================================
-- merge_91: the counselling expense items, exactly as he listed them
--
-- Ten items, one group, in this order:
--   ضيافة · مصروفات أخرى · إنترنت واتصالات · إيجار · غاز · كهرباء · مياه · أدوات مكتبية · مستلزمات · نظافة
--
-- Nothing is deleted. An item that already exists in this branch is moved into the one group (so the
-- ledger rows that point at it keep their category and their name on old receipts); an item he removed
-- is switched off, which takes it out of every picker but leaves it readable behind the rows that use it.
-- The counsellor payouts (مدفوعات المشيرين) and the manager's shared costs are not touched.
-- Safe to run twice.
-- =============================================================================================

begin;

do $$
declare
    v_exp integer;
    v_branch integer;
    v_group integer;
    v_id integer;
    item record;
begin
    select id into v_exp from fin.categories where level_no = 0 and cash_flow_type_id = 2;
    if v_exp is null then raise exception 'The Expense root category is missing.'; end if;

    -- the counselling branch of the expense tree
    select id into v_branch from fin.categories
     where parent_id = v_exp and level_no = 1 and cash_flow_type_id = 2 and department_id = 2
       and category_name = 'مصروفات المشورة';
    if v_branch is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
        values (v_exp, 1, 2, 'مصروفات المشورة', 80, 2) returning id into v_branch;
    end if;
    update fin.categories set is_active = true where id = v_branch;

    -- one group holds the ten items; the screens show the items themselves, without this name
    select id into v_group from fin.categories
     where parent_id = v_branch and level_no = 2 and category_name = 'بنود المصروف';
    if v_group is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
        values (v_branch, 2, 2, 'بنود المصروف', 1, 2) returning id into v_group;
    end if;
    update fin.categories set is_active = true where id = v_group;

    for item in
        select * from (values
            ('ضيافة', 1), ('مصروفات أخرى', 2), ('إنترنت واتصالات', 3), ('إيجار', 4), ('غاز', 5),
            ('كهرباء', 6), ('مياه', 7), ('أدوات مكتبية', 8), ('مستلزمات', 9), ('نظافة', 10)
        ) as x(item_name, item_order)
    loop
        v_id := null;

        -- an item of this name anywhere inside the counselling branch (in any of its old groups)
        select c.id into v_id
          from fin.categories c
          join fin.categories p on p.id = c.parent_id
         where c.level_no = 3 and c.cash_flow_type_id = 2 and c.department_id = 2
           and c.category_name = item.item_name and p.parent_id = v_branch
         order by c.id
         limit 1;

        -- "مستلزمات" used to be called "مستلزمات جلسات": the same item, renamed, not a new one
        if v_id is null and item.item_name = 'مستلزمات' then
            select c.id into v_id
              from fin.categories c
              join fin.categories p on p.id = c.parent_id
             where c.level_no = 3 and c.cash_flow_type_id = 2 and c.department_id = 2
               and c.category_name = 'مستلزمات جلسات' and p.parent_id = v_branch
             order by c.id
             limit 1;
        end if;

        if v_id is null then
            insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
            values (v_group, 3, 2, item.item_name, item.item_order, 2) returning id into v_id;
        else
            update fin.categories
               set parent_id = v_group, category_name = item.item_name, sort_order = item.item_order, is_active = true
             where id = v_id;
        end if;
    end loop;

    -- what he took out of the list: switched off, not deleted (old receipts keep their label)
    update fin.categories
       set is_active = false
     where department_id = 2 and cash_flow_type_id = 2 and level_no = 3
       and parent_id <> v_group
       and category_name in ('طباعة وتصوير', 'صيانة', 'مواصلات', 'رسوم بنكية', 'مستلزمات دورات');

    -- and the old grouping itself (خدمات المكان / مستلزمات / تشغيل ونقل) no longer shows
    update fin.categories
       set is_active = false
     where department_id = 2 and cash_flow_type_id = 2 and level_no = 2
       and parent_id = v_branch and id <> v_group;
end $$;

commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261229000300_merge_92_counsellor_share_item.sql
-- =====================================================================================
-- =============================================================================================
-- merge_92: "نسبة المشيرين" as a counselling expense item
--
-- The settlements screen has left the sidebar, so a counsellor's payout is now recorded as an ordinary
-- expense on the accounts screen. This adds that one item at the end of the list merge_91 creates, so
-- he can pay a counsellor from the same place he pays for electricity or cleaning.
--
-- Safe to run twice, and safe to run before merge_91 (it creates the branch and the group if they are
-- not there yet).
-- =============================================================================================

begin;

do $$
declare
    v_exp integer;
    v_branch integer;
    v_group integer;
    v_id integer;
begin
    select id into v_exp from fin.categories where level_no = 0 and cash_flow_type_id = 2;
    if v_exp is null then raise exception 'The Expense root category is missing.'; end if;

    select id into v_branch from fin.categories
     where parent_id = v_exp and level_no = 1 and cash_flow_type_id = 2 and department_id = 2
       and category_name = 'مصروفات المشورة';
    if v_branch is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
        values (v_exp, 1, 2, 'مصروفات المشورة', 80, 2) returning id into v_branch;
    end if;

    select id into v_group from fin.categories
     where parent_id = v_branch and level_no = 2 and category_name = 'بنود المصروف';
    if v_group is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
        values (v_branch, 2, 2, 'بنود المصروف', 1, 2) returning id into v_group;
    end if;
    update fin.categories set is_active = true where id in (v_branch, v_group);

    select id into v_id from fin.categories
     where parent_id = v_group and level_no = 3 and category_name = 'نسبة المشيرين'
     order by id limit 1;
    if v_id is null then
        insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
        values (v_group, 3, 2, 'نسبة المشيرين', 11, 2);
    else
        update fin.categories set sort_order = 11, is_active = true where id = v_id;
    end if;
end $$;

commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261229000400_merge_93_record_session.sql
-- =====================================================================================
begin;
-- =============================================================================================
-- merge_93: record a session that already happened (or did not) from the accounts screen
--
-- The centre's booking rule refuses a start time in the past, needs the counsellor's weekly
-- availability, a price for that day and a free room - all of which are right for taking a booking in
-- advance and all of which are wrong when the receptionist writes up a session that has just ended.
--
-- This adds one door that writes a real booking row (so the dashboard, the beneficiaries screens and
-- the report all see it exactly like any other session) with the outcome already on it:
--   attended  - status attended, the price frozen on it, and the money taken in the same call
--   no_show   - status no_show, nothing charged
--   cancelled - status cancelled, with the reason
--
-- It does NOT create a no-show violation: a violation bans the beneficiary for 7 days, and a quick
-- entry on the money screen should not silently block their next booking.
-- A beneficiary can be typed in here when none exists yet.
-- =============================================================================================

create or replace function api.cns_session_record(
    p_therapist_id      uuid,
    p_beneficiary_id    uuid,                 -- null: make one from the name below
    p_session_type      text,                 -- individual | couple
    p_starts_at         timestamptz,
    p_duration          integer default 60,
    p_outcome           text    default 'attended',   -- attended | no_show | cancelled
    p_price             numeric default null,         -- null: the counsellor's price for that day
    p_paid              numeric default 0,
    p_method            text    default 'cash',
    p_beneficiary_name  text    default null,
    p_beneficiary_phone text    default null,
    p_reason            text    default null,
    p_note              text    default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
    v_ben   uuid := p_beneficiary_id;
    v_price numeric;
    v_due   numeric;
    v_room  uuid;
    v_loc   uuid;
    v_end   timestamptz;
    v_id    uuid;
    v_admin uuid;
    v_paid  numeric := coalesce(p_paid, 0);
    v_phone text;
begin
    if not sst.fn_i_can('Counselling') then
        return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.');
    end if;
    if p_outcome not in ('attended', 'no_show', 'cancelled') then
        return lkp.fn_fail('outcome_invalid', 'Choose attended, no show or cancelled.');
    end if;
    if p_session_type not in ('individual', 'couple') then
        return lkp.fn_fail('session_type_invalid', 'Choose individual or couple.');
    end if;
    if p_starts_at is null then
        return lkp.fn_fail('date_required', 'The session date is required.');
    end if;
    if coalesce(p_duration, 0) < 30 or coalesce(p_duration, 0) > 480 then
        return lkp.fn_fail('duration_invalid', 'The length must be between 30 and 480 minutes.');
    end if;
    if not exists (select 1 from core.therapists t where t.id = p_therapist_id and t.is_active) then
        return lkp.fn_fail('therapist_not_found', 'Choose an active counsellor.');
    end if;

    -- the beneficiary: one that exists, or a new one from the name written here
    if v_ben is null then
        if nullif(btrim(coalesce(p_beneficiary_name, '')), '') is null then
            return lkp.fn_fail('beneficiary_required', 'Choose a beneficiary or write a name.');
        end if;
        insert into core.beneficiaries (full_name) values (btrim(p_beneficiary_name)) returning id into v_ben;
        if nullif(btrim(coalesce(p_beneficiary_phone, '')), '') is not null then
            v_phone := regexp_replace(p_beneficiary_phone, '[^0-9]', '', 'g');
            if v_phone !~ '^[0-9]{8,15}$' then
                return lkp.fn_fail('phone_invalid', 'The phone must be 8 to 15 digits.');
            end if;
            insert into core.beneficiary_phones (beneficiary_id, phone, owner, is_primary)
            values (v_ben, v_phone, 'self', true)
            on conflict do nothing;
        end if;
    elsif not exists (select 1 from core.beneficiaries b where b.id = v_ben and b.is_active) then
        return lkp.fn_fail('beneficiary_not_found', 'That beneficiary is not available.');
    end if;

    v_end := p_starts_at + make_interval(mins => p_duration);

    -- what the session is priced at: what was typed, or the counsellor's price for that day
    v_price := coalesce(
        p_price,
        core.hourly_price_on(p_therapist_id, p_session_type::core.session_type_t,
                             (p_starts_at at time zone util.center_tz())::date));
    v_due := case when p_outcome = 'attended' then round(coalesce(v_price, 0) * p_duration / 60.0, 2) else 0 end;

    if p_outcome = 'attended' and v_due <= 0 then
        return lkp.fn_fail('price_required', 'Write the session price - this counsellor has no price set for that day.');
    end if;
    if v_paid < 0 then
        return lkp.fn_fail('amount_invalid', 'The paid amount cannot be negative.');
    end if;
    if v_paid > v_due then
        return lkp.fn_fail('exceeds_due', 'The paid amount cannot be more than the session price.')
               || jsonb_build_object('due', v_due);
    end if;

    -- a real booking row needs a room, and the centre forbids two sessions in one room at the same time.
    -- Take a room that is free then; if they are all busy, add one for this entry rather than refuse.
    select r.id into v_room
      from core.rooms r
     where r.is_active
       and not exists (select 1 from booking.bookings b
                        where b.room_id = r.id and b.status in ('held', 'confirmed', 'attended')
                          and tstzrange(b.starts_at, b.ends_at) && tstzrange(p_starts_at, v_end))
     order by r.name
     limit 1;
    if v_room is null then
        select l.id into v_loc from core.locations l where l.is_active order by l.name limit 1;
        if v_loc is null then
            return lkp.fn_fail('no_room', 'There is no location to put the session in. Add a room first.');
        end if;
        insert into core.rooms (location_id, name)
        values (v_loc, 'غرفة ' || to_char(now(), 'HH24MISS'))
        returning id into v_room;
    end if;

    v_admin := util.current_admin_id();

    insert into booking.bookings (
        beneficiary_id, therapist_id, room_id, session_type, starts_at, duration_minutes, status,
        hourly_price_snapshot, amount_due, attended_marked_by, attended_marked_at,
        cancelled_at, cancelled_by, cancel_reason, source, created_by)
    values (
        v_ben, p_therapist_id, v_room, p_session_type::core.session_type_t, p_starts_at, p_duration,
        p_outcome::booking.booking_status_t,
        case when p_outcome = 'attended' then v_price end,
        case when p_outcome = 'attended' then v_due end,
        case when p_outcome in ('attended', 'no_show') then v_admin end,
        case when p_outcome in ('attended', 'no_show') then now() end,
        case when p_outcome = 'cancelled' then now() end,
        case when p_outcome = 'cancelled' then 'admin' end,
        case when p_outcome = 'cancelled'
             then coalesce(nullif(btrim(coalesce(p_reason, '')), ''), 'ملغاة') end,
        'dashboard', v_admin)
    returning id into v_id;

    if v_paid > 0 then
        perform finance.record_payment(v_id, v_paid, p_method::finance.pay_method_t, null, p_note);
    end if;

    return lkp.fn_ok(
        case p_outcome when 'attended' then 'The session and its money are recorded.'
                       when 'no_show'  then 'The session is recorded as a no-show.'
                       else 'The session is recorded as cancelled.' end,
        jsonb_build_object('booking_id', v_id, 'beneficiary_id', v_ben,
                           'amount_due', v_due, 'paid', v_paid));
exception when others then
    return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

revoke all on function api.cns_session_record(uuid, uuid, text, timestamptz, integer, text, numeric, numeric, text, text, text, text, text) from public, anon;
grant execute on function api.cns_session_record(uuid, uuid, text, timestamptz, integer, text, numeric, numeric, text, text, text, text, text) to authenticated;
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261229000600_merge_95_counselling_after_removals.sql
-- =====================================================================================
-- =============================================================================================
-- merge_95: what the counselling side still needs after the four screens left the menu
--
-- Removing الجلسات والحجوزات, المركز, المخالفات and تسويات المشيرين left three holes that only show
-- up when the centre is actually used. This file closes them, and it repeats merge_94 so that one run
-- covers everything:
--
--   1. A location and rooms. Nothing in the website ever created them - they came from the install
--      seed - and with the centre's own screen gone there is nothing to point a slot at. Rooms are
--      added per location, because a session has to sit in one.
--   2. api.cns_availability_add no longer needs a location: the counsellor's page sends none, and the
--      column cannot be empty, so adding a working slot - and with it activating a counsellor - failed.
--   3. The report's "اتسدد للمشيرين" figure. It counted only expenses labelled exactly
--      'مدفوعات المشيرين', which the removed settlements screen wrote. Payouts are now the نسبة المشيرين
--      item, so the figure stayed at zero while the money sat in the expenses. It now counts both.
--   4. The counselling income and payout items, if merge_90 / merge_92 were not run.
--
-- Safe to run more than once. It adds no data beyond one location, its rooms, and one category row if
-- it is missing - all of which the centre needs anyway.
-- =============================================================================================

begin;

-- ---------------------------------------------------------------------------------------------
-- 1. a location, and rooms for every location that has none
-- ---------------------------------------------------------------------------------------------
do $$
declare
    v_loc uuid;
    r     record;
begin
    select id into v_loc from core.locations where is_active order by name limit 1;
    if v_loc is null then
        insert into core.locations (name) values ('المركز') returning id into v_loc;
        raise notice 'A location was added: المركز';
    end if;

    for r in select l.id, l.name from core.locations l
              where not exists (select 1 from core.rooms ro where ro.location_id = l.id)
    loop
        insert into core.rooms (location_id, name) values (r.id, 'غرفة 1'), (r.id, 'غرفة 2');
        raise notice 'Two rooms were added to %', r.name;
    end loop;
end $$;

-- ---------------------------------------------------------------------------------------------
-- 2. api.cns_availability_add - the location is optional
-- ---------------------------------------------------------------------------------------------
create or replace function api.cns_availability_add(
    p_therapist_id uuid,
    p_location_id  uuid default null,     -- null: the counsellor's own place, else the centre's
    p_kind         text default 'weekly', -- weekly | exception_open | exception_off
    p_weekday      integer default null,  -- 0 = Sunday ... 6 = Saturday (weekly only)
    p_on_date      date    default null,
    p_start_time   time    default null,
    p_end_time     time    default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
    v_id  uuid;
    v_loc uuid;
begin
    if not sst.fn_i_can('Counselling') then
        return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.');
    end if;
    if not exists (select 1 from core.therapists t where t.id = p_therapist_id) then
        return lkp.fn_fail('not_found', 'Counsellor not found.');
    end if;
    if p_kind not in ('weekly', 'exception_open', 'exception_off') then
        return lkp.fn_fail('kind_invalid', 'Unknown kind of slot.');
    end if;
    if p_kind = 'weekly' and (p_weekday is null or p_start_time is null or p_end_time is null) then
        return lkp.fn_fail('slot_incomplete', 'A weekly slot needs a weekday, a start and an end.');
    end if;
    if p_kind <> 'weekly' and p_on_date is null then
        return lkp.fn_fail('slot_incomplete', 'A one-off slot needs a date.');
    end if;

    if p_location_id is not null
       and exists (select 1 from core.locations l where l.id = p_location_id) then
        v_loc := p_location_id;
    else
        select a.location_id into v_loc
          from core.availability a
         where a.therapist_id = p_therapist_id and a.is_active
         order by a.created_at desc
         limit 1;
        if v_loc is null then
            select l.id into v_loc from core.locations l where l.is_active order by l.name limit 1;
        end if;
        if v_loc is null then
            insert into core.locations (name) values ('المركز') returning id into v_loc;
        end if;
    end if;

    insert into core.availability (therapist_id, location_id, kind, weekday, on_date, start_time, end_time)
    values (p_therapist_id, v_loc, p_kind::core.availability_kind_t,
            case when p_kind = 'weekly' then p_weekday end,
            case when p_kind <> 'weekly' then p_on_date end,
            p_start_time, p_end_time)
    returning id into v_id;

    return lkp.fn_ok('Slot added.', jsonb_build_object('availability_id', v_id, 'location_id', v_loc));
exception when others then
    return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

revoke all on function api.cns_availability_add(uuid, uuid, text, integer, date, time, time) from public, anon;
grant execute on function api.cns_availability_add(uuid, uuid, text, integer, date, time, time) to authenticated;

-- ---------------------------------------------------------------------------------------------
-- 3. the report counts a payout on the new item as well as on the old settlements label
-- ---------------------------------------------------------------------------------------------
create or replace function finance.counselor_share_summary(p_from date, p_to date)
returns jsonb language plpgsql stable security invoker as $$
declare
  result jsonb;
begin
  perform util.require_admin();
  if p_from is null or p_to is null or p_to < p_from then
    raise exception 'INVALID_DATE_RANGE';
  end if;
  with sessions as (
      select v.therapist_id, v.therapist_name, v.status,
        coalesce(v.amount_due, round(core.hourly_price_on(v.therapist_id, v.session_type, v.session_date)*v.duration_minutes/60.0, 2)) as gross,
        case when v.status = 'attended' then v.counselor_share_amount
             else round(core.hourly_price_on(v.therapist_id, v.session_type, v.session_date)*v.duration_minutes/60.0*t.share_percent/100, 2) end as share
      from booking.v_sessions v join core.therapists t on t.id = v.therapist_id
      where v.session_date between p_from and p_to and v.status in ('confirmed', 'attended')
  ), per_counselor as (
      select therapist_id, therapist_name, count(*) filter (where status = 'attended') as attended,
        coalesce(sum(gross) filter (where status = 'attended'), 0) as gross,
        coalesce(sum(share) filter (where status = 'attended'), 0) as share,
        coalesce(sum(gross-share) filter (where status = 'attended'), 0) as center,
        count(*) filter (where status = 'attended' and share is null) as missing
      from sessions group by therapist_id, therapist_name
  )
    select jsonb_build_object(
      'accrued_share', coalesce(sum(share) filter (where status = 'attended'), 0),
      'accrued_center', coalesce(sum(gross-share) filter (where status = 'attended'), 0),
      'expected_share', coalesce(sum(share), 0),
      'expected_center', coalesce(sum(gross-share), 0),
      'missing_attended', count(*) filter (where status = 'attended' and share is null),
      'missing_expected', count(*) filter (where share is null),
      -- a payout is either the old settlements label or the نسبة المشيرين item the accounts screen uses now
      'payout_expenses', coalesce((select sum(amount) from finance.expenses
        where voided_at is null
          and (category = 'مدفوعات المشيرين' or category like '%نسبة المشيرين%')
          and spent_on between p_from and p_to), 0),
      'counselors', coalesce((select jsonb_agg(to_jsonb(c) order by c.therapist_name) from per_counselor c), '[]'::jsonb)
  ) into result from sessions;
  return result;
end
$$;
revoke all on function finance.counselor_share_summary(date, date) from public;
grant execute on function finance.counselor_share_summary(date, date) to authenticated;

-- ---------------------------------------------------------------------------------------------
-- 4. the counselling money items, if merge_90 / merge_92 were not run
-- ---------------------------------------------------------------------------------------------
do $$
declare
    v_rev integer;
    v_exp integer;
    v_branch integer;
    v_group integer;
    v_id integer;
begin
    select id into v_rev from fin.categories where level_no = 0 and cash_flow_type_id = 1;
    select id into v_exp from fin.categories where level_no = 0 and cash_flow_type_id = 2;

    -- income: إيرادات أخرى > عام > إيراد آخر
    if v_rev is not null then
        select id into v_branch from fin.categories
         where parent_id = v_rev and level_no = 1 and cash_flow_type_id = 1
           and category_name = 'إيرادات أخرى' and department_id = 2;
        if v_branch is null then
            insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
            values (v_rev, 1, 1, 'إيرادات أخرى', 30, 2) returning id into v_branch;
        end if;
        select id into v_group from fin.categories
         where parent_id = v_branch and level_no = 2 and category_name = 'عام';
        if v_group is null then
            insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
            values (v_branch, 2, 1, 'عام', 1, 2) returning id into v_group;
        end if;
        if not exists (select 1 from fin.categories where parent_id = v_group and level_no = 3 and category_name = 'إيراد آخر') then
            insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
            values (v_group, 3, 1, 'إيراد آخر', 1, 2);
        end if;
    end if;

    -- expense: مصروفات المشورة > بنود المصروف > نسبة المشيرين
    if v_exp is not null then
        select id into v_branch from fin.categories
         where parent_id = v_exp and level_no = 1 and cash_flow_type_id = 2 and department_id = 2
           and category_name = 'مصروفات المشورة';
        if v_branch is null then
            insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
            values (v_exp, 1, 2, 'مصروفات المشورة', 80, 2) returning id into v_branch;
        end if;
        select id into v_group from fin.categories
         where parent_id = v_branch and level_no = 2 and category_name = 'بنود المصروف';
        if v_group is null then
            insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
            values (v_branch, 2, 2, 'بنود المصروف', 1, 2) returning id into v_group;
        end if;
        select id into v_id from fin.categories
         where parent_id = v_group and level_no = 3 and category_name = 'نسبة المشيرين' order by id limit 1;
        if v_id is null then
            insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
            values (v_group, 3, 2, 'نسبة المشيرين', 11, 2);
        end if;
    end if;
end $$;

-- ---------------------------------------------------------------------------------------------
-- 5. the counselling category views, in case an earlier file did not make them
-- ---------------------------------------------------------------------------------------------
create or replace view api.cns_expense_categories as
select p.category_id, p.full_path, p.level1_name, p.level2_name, p.level3_name
from fin.vw_category_paths p
join fin.categories c on c.id = p.category_id
where c.department_id = 2 and c.cash_flow_type_id = 2 and p.is_selectable and not p.is_counsellor_row
  and (select sst.fn_i_can_any(array['Counselling', 'Manager']));
revoke all on api.cns_expense_categories from public, anon;
grant select on api.cns_expense_categories to authenticated;

create or replace view api.cns_income_categories as
select p.category_id, p.full_path, p.level1_name, p.level2_name, p.level3_name
from fin.vw_category_paths p
join fin.categories c on c.id = p.category_id
where c.department_id = 2 and c.cash_flow_type_id = 1 and p.is_selectable and not p.is_counsellor_row
  and (select sst.fn_i_can_any(array['Counselling', 'Manager']));
revoke all on api.cns_income_categories from public, anon;
grant select on api.cns_income_categories to authenticated;

notify pgrst, 'reload schema';

do $$
begin
    raise notice 'merge_95 COMPLETE - slots save without a location, payouts count in the report, items are in place.';
end $$;

commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261229000800_merge_97_permanent_delete.sql
-- =====================================================================================
-- =============================================================================================
--  merge_97 — الحذف النهائي: مشير أو مستفيد، بشرط إن مفيش حاجة متعلقة بيه
--
--  الأرشفة موجودة (archived_at) وبتشيل السجل من القوايم وتسيبه في الحسابات. الملف ده بيعمل
--  حاجة تانية: حذف حقيقي للصف — بس **بس** لما السجل ميكونش عليه أي تاريخ:
--
--    المشير:   مفيش جلسات (حجوزات)، مفيش دفعات، مفيش تسويات، مفيش صفوف في قائمة الانتظار،
--              مفيش رسائل واتساب متسجلة. المواعيد والأسعار والتسجيلات الأسبوعية بتتشال معاه
--              (دي إعدادات مش تاريخ).
--    المستفيد: مفيش جلسات، مفيش دفعات، مفيش مخالفات، مفيش صفوف في قائمة الانتظار،
--              مفيش رسائل، ومفيش سجل تاني مدموج فيه. الموبايلات بتتشال معاه.
--
--  لو فيه أي حاجة من دي، الدالة بترفض وبتقولك عليه إيه بالظبط وبكام (عدد الجلسات، المبالغ،
--  التسويات، المخالفات) — وبتقولك تستخدم الأرشفة. الحذف عمره ما بيشيل تاريخ بالعافية.
--
--  الفحص جوّه الدالة نفسها، مش في الشاشة: أي حد بينادي الـ API مباشرة بيعدي على نفس الفحص.
--  الصلاحية: نفس صلاحية الأرشفة (core.record_archive_permissions) + صلاحية جزء الاستشارات.
--
--  آمن يتشغّل أكتر من مرة (create or replace).
-- =============================================================================================
begin;

-- ---------- 1) اللي متعلق بالمشير ----------
create or replace function core.cns_counsellor_dependents(p_therapist_id uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'sessions',    (select count(*) from booking.bookings b where b.therapist_id = p_therapist_id),
    'attended',    (select count(*) from booking.bookings b
                     where b.therapist_id = p_therapist_id and b.status = 'attended'),
    'payments',    (select coalesce(sum(p.amount), 0) from finance.payments p
                      join booking.bookings b on b.id = p.booking_id
                     where b.therapist_id = p_therapist_id and p.voided_at is null),
    'settlements', (select count(*) from finance.counselor_settlements s where s.therapist_id = p_therapist_id),
    'settled',     (select coalesce(sum(e.amount), 0) from finance.counselor_settlements s
                      join finance.expenses e on e.id = s.expense_id
                     where s.therapist_id = p_therapist_id),
    'waiting',     (select count(*) from booking.waiting_list w where w.therapist_id = p_therapist_id),
    'messages',    (select count(*) from comms.messages_log m where m.therapist_id = p_therapist_id),
    'checkins',    (select count(*) from booking.weekly_checkins c where c.therapist_id = p_therapist_id),
    'prices',      (select count(*) from core.therapist_prices pr where pr.therapist_id = p_therapist_id),
    'slots',       (select count(*) from core.availability a where a.therapist_id = p_therapist_id)
  );
$$;

-- ---------- 2) اللي متعلق بالمستفيد ----------
create or replace function core.cns_beneficiary_dependents(p_beneficiary_id uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'sessions',   (select count(*) from booking.bookings b where b.beneficiary_id = p_beneficiary_id),
    'attended',   (select count(*) from booking.bookings b
                    where b.beneficiary_id = p_beneficiary_id and b.status = 'attended'),
    'payments',   (select coalesce(sum(p.amount), 0) from finance.payments p
                     join booking.bookings b on b.id = p.booking_id
                    where b.beneficiary_id = p_beneficiary_id and p.voided_at is null),
    'outstanding',(select coalesce(sum(greatest(coalesce(b.amount_due, 0)
                        - coalesce((select sum(p2.amount) from finance.payments p2
                                     where p2.booking_id = b.id and p2.voided_at is null), 0), 0)), 0)
                     from booking.bookings b
                    where b.beneficiary_id = p_beneficiary_id and b.status = 'attended'),
    'violations', (select count(*) from booking.violations v where v.beneficiary_id = p_beneficiary_id),
    'waiting',    (select count(*) from booking.waiting_list w where w.beneficiary_id = p_beneficiary_id),
    'messages',   (select count(*) from comms.messages_log m where m.beneficiary_id = p_beneficiary_id),
    'merged_into_me', (select count(*) from core.beneficiaries x where x.merged_into = p_beneficiary_id),
    'phones',     (select count(*) from core.beneficiary_phones ph where ph.beneficiary_id = p_beneficiary_id)
  );
$$;

-- ---------- 3) حذف المشير ----------
create or replace function api.cns_counsellor_delete(p_therapist_id uuid)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  v_name text;
  v_dep  jsonb;
begin
  if not sst.fn_i_can('Counselling') then
    return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.');
  end if;
  -- الحذف النهائي أخطر من الأرشفة، فبياخد نفس صلاحيتها بالظبط
  if not coalesce((core.my_archive_permissions() ->> 'counselors')::boolean, false) then
    return lkp.fn_fail('ARCHIVE_PERMISSION_REQUIRED', 'You do not have the archive permission.');
  end if;

  select t.full_name into v_name from core.therapists t where t.id = p_therapist_id;
  if v_name is null then
    return lkp.fn_fail('RECORD_NOT_FOUND', 'Record not found.');
  end if;

  v_dep := core.cns_counsellor_dependents(p_therapist_id);

  if (v_dep ->> 'sessions')::int    > 0
     or (v_dep ->> 'payments')::numeric  > 0
     or (v_dep ->> 'settlements')::int  > 0
     or (v_dep ->> 'waiting')::int     > 0
     or (v_dep ->> 'messages')::int    > 0 then
    return jsonb_build_object(
      'ok', false,
      'code', 'HAS_HISTORY',
      'msg', 'This counsellor has history attached, so the record is kept. Archive it instead.',
      'full_name', v_name,
      'dependents', v_dep);
  end if;

  -- إعدادات بس (مش تاريخ): بتتشال مع الصف
  delete from core.availability       where therapist_id = p_therapist_id;
  delete from core.therapist_prices   where therapist_id = p_therapist_id;
  delete from booking.weekly_checkins where therapist_id = p_therapist_id;
  delete from core.therapists         where id = p_therapist_id;

  return lkp.fn_ok('Counsellor deleted.', jsonb_build_object('therapist_id', p_therapist_id, 'full_name', v_name));
exception when others then
  return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- ---------- 4) حذف المستفيد ----------
create or replace function api.cns_beneficiary_delete(p_beneficiary_id uuid)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  v_name text;
  v_dep  jsonb;
begin
  if not sst.fn_i_can('Counselling') then
    return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.');
  end if;
  if not coalesce((core.my_archive_permissions() ->> 'beneficiaries')::boolean, false) then
    return lkp.fn_fail('ARCHIVE_PERMISSION_REQUIRED', 'You do not have the archive permission.');
  end if;

  select b.full_name into v_name from core.beneficiaries b where b.id = p_beneficiary_id;
  if v_name is null then
    return lkp.fn_fail('RECORD_NOT_FOUND', 'Record not found.');
  end if;

  v_dep := core.cns_beneficiary_dependents(p_beneficiary_id);

  if (v_dep ->> 'sessions')::int       > 0
     or (v_dep ->> 'payments')::numeric > 0
     or (v_dep ->> 'violations')::int  > 0
     or (v_dep ->> 'waiting')::int     > 0
     or (v_dep ->> 'messages')::int    > 0
     or (v_dep ->> 'merged_into_me')::int > 0 then
    return jsonb_build_object(
      'ok', false,
      'code', 'HAS_HISTORY',
      'msg', 'This beneficiary has history attached, so the record is kept. Archive it instead.',
      'full_name', v_name,
      'dependents', v_dep);
  end if;

  delete from core.beneficiary_phones where beneficiary_id = p_beneficiary_id;
  delete from core.beneficiaries      where id = p_beneficiary_id;

  return lkp.fn_ok('Beneficiary deleted.', jsonb_build_object('beneficiary_id', p_beneficiary_id, 'full_name', v_name));
exception when others then
  return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- ---------- 5) الصلاحيات ----------
revoke all on function core.cns_counsellor_dependents(uuid), core.cns_beneficiary_dependents(uuid)
  from public, anon, authenticated;
grant execute on function core.cns_counsellor_dependents(uuid), core.cns_beneficiary_dependents(uuid)
  to service_role;

revoke all on function api.cns_counsellor_delete(uuid), api.cns_beneficiary_delete(uuid) from public, anon;
grant execute on function api.cns_counsellor_delete(uuid), api.cns_beneficiary_delete(uuid)
  to authenticated, service_role;

commit;

-- =============================================================================================
--  بعد التشغيل، جرب بنفسك في SQL Editor (غيّر المعرف):
--
--    select core.cns_counsellor_dependents('<therapist uuid>');
--    select api.cns_counsellor_delete('<therapist uuid>');      -- بيرجع ok=false لو عليه تاريخ
--
--  ملاحظة: صف الشخص في prg.persons مابيتشالش — الشخص ممكن يكون ليه دور تاني في المركز.
--  الحذف بيشيل ملف المشير/المستفيد نفسه بس.
-- =============================================================================================

-- =====================================================================================
-- FILE: supabase/migrations/20261229001500_merge_104_waiting_list.sql
-- =====================================================================================
-- =============================================================================================
--  merge_104 — قائمة انتظار المشيرين: لوحة للأدمن، ترتيب بإيده، وخروج تلقائي عند أول جلسة
--
--  الجدول موجود أصلًا: booking.waiting_list (مستفيد + مشير + نوع جلسة + الحالة + تاريخ الانضمام).
--  الملف ده **مابيعملش جدول تاني** — بيوسّعه ويبني عليه:
--
--    1) عمود ترتيب (queue_position) — عشان تقدر تطلّع واحد فوق أو تنزّله تحت.
--    2) خروج تلقائي: أول ما تتسجل جلسة للمستفيد مع المشير ده، صفوفه في قائمته بتتحول «booked»
--       وبتختفي من اللوحة — من أي شاشة اتسجلت منها الجلسة.
--    3) ثلاث دوال للأدمن: اللوحة (كل مشير وعنده كام واقفين ومن إمتى)، قائمة مشير واحد بالترتيب،
--       وتحريك صف لفوق أو تحت.
--
--  الصلاحية: نفس باقي شاشات المركز (sst.fn_i_can('Counselling')). المشير نفسه مالوش حساب في
--  التطبيق، فمفيش طريق يشوف بيه القائمة.
--
--  آمن يتشغّل أكتر من مرة.
-- =============================================================================================
begin;

-- ---------------------------------------------------------------------------------------------
-- 1) عمود الترتيب
-- ---------------------------------------------------------------------------------------------
alter table booking.waiting_list add column if not exists queue_position integer;
create index if not exists waiting_queue_idx
    on booking.waiting_list (therapist_id, status, queue_position, created_at);

-- ---------------------------------------------------------------------------------------------
-- 2) الخروج التلقائي عند تسجيل جلسة
--    أي حجز جديد للمستفيد مع نفس المشير (حضر، لم يحضر، أو ملغي) يعني إنه خرج من قائمة الانتظار.
-- ---------------------------------------------------------------------------------------------
create or replace function booking.clear_waiting_on_booking() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
    update booking.waiting_list
       set status = 'booked'
     where beneficiary_id = new.beneficiary_id
       and therapist_id   = new.therapist_id
       and status in ('waiting', 'offered');
    return null;
end $$;

drop trigger if exists trg_clear_waiting_on_booking on booking.bookings;
create trigger trg_clear_waiting_on_booking after insert on booking.bookings
    for each row execute function booking.clear_waiting_on_booking();

-- ---------------------------------------------------------------------------------------------
-- 3) اللوحة: المشيرين اللي عندهم ناس واقفين، وكام، ومن إمتى
-- ---------------------------------------------------------------------------------------------
create or replace function api.cns_waiting_board()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
    if not sst.fn_i_can('Counselling') then
        return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.');
    end if;
    return lkp.fn_ok('Waiting board.', jsonb_build_object('rows', coalesce((
        select jsonb_agg(to_jsonb(x) order by x.waiting_count desc, x.since)
          from (select t.id as therapist_id, t.full_name, t.photo_path,
                       count(w.id) as waiting_count,
                       min(w.created_at) as since,
                       max(w.created_at) as latest
                  from core.therapists t
                  join booking.waiting_list w
                    on w.therapist_id = t.id and w.status in ('waiting', 'offered')
                 group by t.id, t.full_name, t.photo_path) x
    ), '[]'::jsonb)));
exception when others then
    return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- ---------------------------------------------------------------------------------------------
-- 4) قائمة مشير واحد، بالترتيب: اللي فوق الأول، وبعدين الأقدم انضمامًا
-- ---------------------------------------------------------------------------------------------
create or replace function api.cns_waiting_queue(p_therapist_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
    if not sst.fn_i_can('Counselling') then
        return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.');
    end if;
    return lkp.fn_ok('Waiting queue.', jsonb_build_object(
      'therapist_id', p_therapist_id,
      'therapist_name', (select t.full_name from core.therapists t where t.id = p_therapist_id),
      'rows', coalesce((
        select jsonb_agg(to_jsonb(x) order by x.position)
          from (select w.id as waiting_id,
                       w.beneficiary_id,
                       be.full_name as beneficiary_name,
                       p.person_code,
                       (select ph.phone from core.beneficiary_phones ph
                         where ph.beneficiary_id = be.id
                         order by ph.is_primary desc, ph.created_at limit 1) as phone,
                       w.session_type, w.kind, w.status, w.created_at,
                       row_number() over (order by coalesce(w.queue_position, 2147483647), w.created_at, w.id) as position
                  from booking.waiting_list w
                  join core.beneficiaries be on be.id = w.beneficiary_id
                  left join prg.persons p on p.id = be.person_id
                 where w.therapist_id = p_therapist_id and w.status in ('waiting', 'offered')) x
      ), '[]'::jsonb)));
exception when others then
    return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- ---------------------------------------------------------------------------------------------
-- 5) تحريك صف لفوق أو تحت: بيترقّم الكل من جديد بالترتيب الحالي، وبعدين بيتبدّل مع اللي جنبه
-- ---------------------------------------------------------------------------------------------
create or replace function api.cns_waiting_move(p_waiting_id uuid, p_direction integer)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
    v_therapist uuid;
    v_ids   uuid[];
    v_i     int;
    v_j     int;
    v_tmp   uuid;
    v_n     int;
    k       int;
begin
    if not sst.fn_i_can('Counselling') then
        return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.');
    end if;

    select w.therapist_id into v_therapist from booking.waiting_list w where w.id = p_waiting_id;
    if v_therapist is null then
        return lkp.fn_fail('not_found', 'Waiting row not found.');
    end if;

    select array_agg(w.id order by coalesce(w.queue_position, 2147483647), w.created_at, w.id)
      into v_ids
      from booking.waiting_list w
     where w.therapist_id = v_therapist and w.status in ('waiting', 'offered');

    v_n := coalesce(array_length(v_ids, 1), 0);
    v_i := array_position(v_ids, p_waiting_id);
    if v_i is null then
        return lkp.fn_fail('not_found', 'This row is not on the list any more.');
    end if;

    v_j := v_i + case when p_direction < 0 then -1 else 1 end;
    if v_j between 1 and v_n then
        v_tmp := v_ids[v_i];
        v_ids[v_i] := v_ids[v_j];
        v_ids[v_j] := v_tmp;
    end if;

    for k in 1 .. v_n loop
        update booking.waiting_list set queue_position = k where id = v_ids[k];
    end loop;

    return lkp.fn_ok(case when v_j between 1 and v_n then 'Moved.' else 'It is already at the end.' end,
                     jsonb_build_object('position', case when v_j between 1 and v_n then v_j else v_i end));
exception when others then
    return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- ---------------------------------------------------------------------------------------------
-- 6) الصلاحيات
-- ---------------------------------------------------------------------------------------------
revoke all on function api.cns_waiting_board(), api.cns_waiting_queue(uuid), api.cns_waiting_move(uuid, integer)
  from public, anon;
grant execute on function api.cns_waiting_board(), api.cns_waiting_queue(uuid), api.cns_waiting_move(uuid, integer)
  to authenticated, service_role;

commit;

-- =============================================================================================
--  ملاحظات:
--  • الإضافة للقائمة والقشط منها موجودين أصلًا: api.cns_waiting_add و api.cns_waiting_remove
--    (الشاشة بتستخدمهم زي ما هما).
--  • مستفيد واحد يقدر يكون واقف عند أكتر من مشير: الفهرس الفريد في الجدول (مستفيد + مشير + نوع)
--    بيسمح بكده، وده الصح — كل مشير له طابوره. أول جلسة مع مشير بتشيله من طابور المشير ده بس.
--  • «مستفيد جديد» هنا معناه: مفيش جلسة محضورة مع المشير ده. عمود kind بيتحدد لوحده في
--    booking.join_waiting_list: 'returning' لو ليه جلسة حضرت قبل كده في المركز، وإلا 'new'.
-- =============================================================================================

-- =====================================================================================
-- FILE: supabase/migrations/20261230000100_merge_110_public_apply_identity.sql
-- =====================================================================================
begin;
-- =====================================================================================================
-- MERGE 110 | THE PUBLIC COURSE FORM TAKES A TWO-PART NAME AND A MOBILE; THE CLIENT ID IS OPTIONAL
--
-- The owner's words (30 Dec 2026): "لما حد عايز يحجز كورس معين وهو قديم ميحجزش ب id بتاعو، يحجز باسمه
-- ثنائي ونزود رقم تليفون و id اختياري".
--
-- So the application sheet no longer opens with "first time / already registered", and a returning
-- client no longer has to find a Client ID: everybody writes a two-part name (first name + family name)
-- and a mobile number, and the Client ID is an optional extra that only has to agree with the mobile.
--
-- What this migration changes, and nothing else:
--   1. prg.fn_name_ok: two names are enough (first name + family name), everywhere. His rule for a
--      beneficiary's name is "two names, not one" - the three-name rule was the build's own. The staff
--      rules already carried the words "at least 2 names" while enforcing three; now the words are true.
--      The refusal codes keep their old names (name_ar_three_parts, ...) so every screen's message map
--      keeps working; only the words in them change.
--   2. prg.ensure_person: the site's own way to a person - found by mobile, or created with the name
--      alone (no birth date, no gender needed). Staff entry still goes through prg.create_person and keeps its
--      access, birth-date, gender, mobile, and other checks; it shares this two-part name floor.
--   3. stg.receive_course_application: the birth date and the gender become optional; the names are
--      stored in both languages whether or not a Client ID was given.
--   4. stg.process_form_submission: the applicant is found/created by prg.ensure_person, so a person
--      with no birth date is accepted. Nothing else in the flow changes: the answer is saved in
--      stg.form_submissions first, the person and the enrollment ("Applied") are made after it.
--
-- Not touched: the mobile dedupe (one adult per mobile), the merged_into path of a beneficiary, the
-- seats and the round rules, the money, and the staff forms.
--
-- Safe to run more than once.
-- =====================================================================================================

-- ---------- 1. two names are enough ----------
CREATE OR REPLACE FUNCTION prg.fn_name_ok(p_name text) RETURNS boolean
LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
    SELECT coalesce(btrim(p_name), '') <> ''
       AND array_length(regexp_split_to_array(btrim(p_name), '\s+'), 1) >= 2
$$;

-- the same rule, with its own words for the public site
CREATE OR REPLACE FUNCTION prg.fn_names_check(p_ar text, p_en text, p_prefix text DEFAULT '') RETURNS jsonb
LANGUAGE plpgsql STABLE SET search_path = '' AS $$
DECLARE who text := CASE WHEN p_prefix = 'child_' THEN 'the child''s ' ELSE 'the ' END;
BEGIN
    IF nullif(btrim(p_ar), '') IS NULL THEN RETURN lkp.fn_fail(p_prefix || 'name_ar_required', 'Please write ' || who || 'name in Arabic.'); END IF;
    IF nullif(btrim(p_en), '') IS NULL THEN RETURN lkp.fn_fail(p_prefix || 'name_en_required', 'Please write ' || who || 'name in English.'); END IF;
    IF btrim(p_ar) !~ (U&'^[\0600-\06FF' || ' .''-]+$') THEN
        RETURN lkp.fn_fail(p_prefix || 'name_ar_not_arabic', 'Write ' || who || 'Arabic name in Arabic letters.');
    END IF;
    IF btrim(p_en) !~ '^[A-Za-z .''-]+$' THEN
        RETURN lkp.fn_fail(p_prefix || 'name_en_not_english', 'Write ' || who || 'English name in English letters.');
    END IF;
    IF NOT prg.fn_name_ok(p_ar) THEN RETURN lkp.fn_fail(p_prefix || 'name_ar_three_parts', 'Write ' || who || 'first name and the family name.'); END IF;
    IF NOT prg.fn_name_ok(p_en) THEN RETURN lkp.fn_fail(p_prefix || 'name_en_three_parts', 'Write ' || who || 'first name and the family name.'); END IF;
    IF length(p_ar) > 150 OR length(p_en) > 150 THEN RETURN lkp.fn_fail('too_long', 'The name is too long.'); END IF;
    RETURN NULL;
END $$;

-- (prg.create_person and prg.update_person already carry the words "at least 2 names (first name and
--  family name)" while they were enforcing three: this change makes the words true.)

-- ---------- 2. the site's own door to a person: found by mobile, or made with the name alone ----------
CREATE OR REPLACE FUNCTION prg.ensure_person(
    p_name_ar    text,
    p_name_en    text,
    p_mobile     text,
    p_birth_date date    DEFAULT NULL,
    p_gender     text    DEFAULT NULL,
    p_email      text    DEFAULT NULL,
    p_address    text    DEFAULT NULL,
    p_by         integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_mob text; v_id integer; v_code text; v_ar text; v_en text;
BEGIN
    v_ar  := prg.fn_clean_name(p_name_ar);
    v_en  := prg.fn_clean_name(p_name_en);
    v_mob := prg.fn_normalize_mobile(p_mobile);
    IF v_mob IS NULL THEN RETURN lkp.fn_fail('mobile_invalid', 'Please write a correct mobile number.'); END IF;
    IF v_ar IS NULL AND v_en IS NULL THEN RETURN lkp.fn_fail('name_required', 'Please write your name.'); END IF;
    IF p_birth_date IS NOT NULL AND p_birth_date > lkp.fn_today() THEN
        RETURN lkp.fn_fail('birth_date_invalid', 'The birth date cannot be in the future.');
    END IF;

    -- one adult per mobile number: a returning client is found, never created a second time
    SELECT id, person_code INTO v_id, v_code FROM prg.persons WHERE mobile_e164 = v_mob AND NOT is_dependent LIMIT 1;
    IF v_id IS NOT NULL THEN
        RETURN lkp.fn_ok('Person already exists (matched by mobile number).',
                         jsonb_build_object('person_id', v_id, 'person_code', v_code, 'is_new', false));
    END IF;

    BEGIN
        v_code := 'P-' || lpad(lkp.fn_next_number('PERSON')::text, 6, '0');
        INSERT INTO prg.persons (person_code, full_name, name_ar, name_en, is_dependent, mobile_e164, email,
                                 birth_date, gender, address, created_by_id)
        VALUES (v_code, coalesce(v_en, v_ar), v_ar, v_en, false, v_mob, nullif(btrim(p_email), ''),
                p_birth_date, prg.fn_gender(p_gender), nullif(btrim(p_address), ''), p_by)
        RETURNING id INTO v_id;
        INSERT INTO prg.person_roles (person_id, role_id, created_by_id)
        SELECT v_id, id, p_by FROM lkp.person_roles WHERE role_name = 'Member';
    EXCEPTION WHEN unique_violation THEN
        -- two applicants saved the same mobile at the same moment: return the first one
        SELECT id, person_code INTO v_id, v_code FROM prg.persons WHERE mobile_e164 = v_mob AND NOT is_dependent LIMIT 1;
        IF v_id IS NULL THEN RETURN lkp.fn_fail_from_error(SQLSTATE, SQLERRM); END IF;
        RETURN lkp.fn_ok('Person already exists (matched by mobile number).',
                         jsonb_build_object('person_id', v_id, 'person_code', v_code, 'is_new', false));
    END;
    RETURN lkp.fn_ok('Person created.', jsonb_build_object('person_id', v_id, 'person_code', v_code, 'is_new', true));
END $$;

REVOKE ALL ON FUNCTION prg.ensure_person(text, text, text, date, text, text, text, integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION prg.ensure_person(text, text, text, date, text, text, text, integer) TO authenticated;

-- ---------- 3. receiving one application: name + mobile, and the Client ID only when it is given ----------
CREATE OR REPLACE FUNCTION stg.receive_course_application(
    p_response_id              text,
    p_round_id                 integer,
    p_client_code              text    DEFAULT NULL,   -- OPTIONAL: the client's own ID, when he knows it
    p_applicant_name           text    DEFAULT NULL,   -- the ENGLISH name
    p_applicant_mobile         text    DEFAULT NULL,
    p_applicant_email          text    DEFAULT NULL,
    p_applicant_birth_date     date    DEFAULT NULL,   -- optional
    p_applicant_gender         text    DEFAULT NULL,   -- optional
    p_applicant_address        text    DEFAULT NULL,
    p_participant_is_dependent boolean DEFAULT false,
    p_participant_name         text    DEFAULT NULL,   -- the child's ENGLISH name
    p_participant_birth_date   date    DEFAULT NULL,
    p_participant_gender       text    DEFAULT NULL,
    p_answers                  jsonb   DEFAULT NULL,
    p_applicant_name_ar        text    DEFAULT NULL,   -- the ARABIC name
    p_participant_name_ar      text    DEFAULT NULL)   -- the child's ARABIC name
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_id integer; v_mob text; v_content integer; v_chk jsonb; p record; s record; v_label text;
BEGIN
    p_response_id := nullif(btrim(p_response_id), '');
    p_client_code := upper(nullif(btrim(p_client_code), ''));
    p_participant_is_dependent := coalesce(p_participant_is_dependent, false);
    IF p_response_id IS NULL OR length(p_response_id) > 100 THEN RETURN lkp.fn_fail('response_id_required', 'Please reload the page and try again.'); END IF;

    -- the same answer sent twice: give the same reply again
    SELECT * INTO s FROM stg.form_submissions WHERE form_id = 'site' AND response_id = p_response_id;
    IF s.id IS NOT NULL THEN
        RETURN lkp.fn_ok('Thank you, we received your request.', jsonb_build_object('submission_id', s.id,
               'client_code', CASE WHEN s.applicant_is_new THEN (SELECT person_code FROM prg.persons WHERE id = s.applicant_person_id) END));
    END IF;

    v_content := stg.fn_site_round_open(p_round_id);
    IF v_content IS NULL THEN RETURN lkp.fn_fail('round_closed', 'This course is not open for requests any more.'); END IF;
    v_mob := prg.fn_normalize_mobile(p_applicant_mobile);
    IF v_mob IS NULL THEN RETURN lkp.fn_fail('mobile_invalid', 'Please write a correct mobile number.'); END IF;

    IF p_client_code IS NOT NULL THEN
        -- the Client ID was given: it and the mobile must belong to the same person (no hint which one is wrong)
        SELECT id, full_name, name_ar, name_en, mobile_e164 INTO p FROM prg.persons
        WHERE person_code = p_client_code AND NOT is_dependent AND is_active;
        IF p.id IS NULL OR p.mobile_e164 IS DISTINCT FROM v_mob THEN
            RETURN lkp.fn_fail('client_not_found', 'The Client ID and the mobile number do not match our records.');
        END IF;
        p_applicant_name    := p.full_name;
        p_applicant_name_ar := coalesce(p.name_ar, p.full_name);
        IF p.name_en IS NOT NULL THEN p_applicant_name := p.name_en; END IF;
    ELSE
        p_applicant_name    := prg.fn_clean_name(p_applicant_name);
        p_applicant_name_ar := prg.fn_clean_name(p_applicant_name_ar);
        v_chk := prg.fn_names_check(p_applicant_name_ar, p_applicant_name);
        IF v_chk IS NOT NULL THEN RETURN v_chk; END IF;
        IF p_applicant_email IS NOT NULL AND btrim(p_applicant_email) <> '' AND btrim(p_applicant_email) !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN
            RETURN lkp.fn_fail('email_invalid', 'The e-mail address is not valid.');
        END IF;
        IF p_applicant_birth_date IS NOT NULL AND p_applicant_birth_date > lkp.fn_today() THEN
            RETURN lkp.fn_fail('birth_date_invalid', 'The birth date cannot be in the future.');
        END IF;
        IF length(coalesce(p_applicant_address, '')) > 300 OR length(coalesce(p_applicant_email, '')) > 150 THEN
            RETURN lkp.fn_fail('too_long', 'Some answers are too long.');
        END IF;
    END IF;
    IF p_participant_is_dependent THEN
        p_participant_name    := prg.fn_clean_name(p_participant_name);
        p_participant_name_ar := prg.fn_clean_name(p_participant_name_ar);
        v_chk := prg.fn_names_check(p_participant_name_ar, p_participant_name, 'child_');
        IF v_chk IS NOT NULL THEN RETURN v_chk; END IF;
        IF p_participant_birth_date IS NULL OR prg.fn_gender(p_participant_gender) IS NULL THEN
            RETURN lkp.fn_fail('child_details_required', 'Please write the child''s birth date and gender.');
        END IF;
        IF p_participant_birth_date > lkp.fn_today() THEN RETURN lkp.fn_fail('birth_date_invalid', 'The birth date cannot be in the future.'); END IF;
    END IF;

    v_chk := stg.fn_check_answers(v_content, p_answers);
    IF NOT (v_chk ->> 'ok')::boolean THEN RETURN v_chk; END IF;

    -- flood protection (same settings as the old form)
    IF (SELECT count(*) FROM stg.form_submissions WHERE received_at > lkp.fn_now() - interval '1 hour')
       >= lkp.fn_setting_int('FormMaxPerHour', 300) THEN
        RETURN lkp.fn_fail('busy', 'We receive many requests right now. Please try again later.');
    END IF;
    IF (SELECT count(*) FROM stg.form_submissions
        WHERE received_at > lkp.fn_now() - interval '1 hour' AND prg.fn_normalize_mobile(applicant_mobile) = v_mob)
       >= lkp.fn_setting_int('FormMaxPerMobilePerHour', 3) THEN
        RETURN lkp.fn_fail('too_many', 'You already sent several requests. We will contact you soon.');
    END IF;

    SELECT coalesce(r.form_choice_label, c.content_name || ' - ' || r.round_number) INTO v_label
    FROM prg.rounds r JOIN prg.content c ON c.id = r.content_id WHERE r.id = p_round_id;

    -- save FIRST, then process (a processing failure never loses the answer)
    INSERT INTO stg.form_submissions (form_id, response_id, service_choice, round_id, submitted_at, client_code, answers,
                                      applicant_name, applicant_name_ar, applicant_name_en, applicant_mobile, applicant_email,
                                      applicant_birth_date, applicant_gender, applicant_address,
                                      participant_is_dependent, participant_name, participant_name_ar, participant_name_en,
                                      participant_birth_date, participant_gender)
    VALUES ('site', p_response_id, v_label, p_round_id, lkp.fn_now(), p_client_code, v_chk -> 'answers',
            p_applicant_name, p_applicant_name_ar, p_applicant_name,
            btrim(p_applicant_mobile),
            nullif(btrim(p_applicant_email), ''),
            p_applicant_birth_date,
            nullif(btrim(p_applicant_gender), ''),
            nullif(btrim(p_applicant_address), ''),
            p_participant_is_dependent,
            CASE WHEN p_participant_is_dependent THEN p_participant_name END,
            CASE WHEN p_participant_is_dependent THEN p_participant_name_ar END,
            CASE WHEN p_participant_is_dependent THEN p_participant_name END,
            CASE WHEN p_participant_is_dependent THEN p_participant_birth_date END,
            CASE WHEN p_participant_is_dependent THEN nullif(btrim(p_participant_gender), '') END)
    ON CONFLICT (form_id, response_id) DO NOTHING
    RETURNING id INTO v_id;
    IF v_id IS NULL THEN
        SELECT id INTO v_id FROM stg.form_submissions WHERE form_id = 'site' AND response_id = p_response_id;
        RETURN lkp.fn_ok('Thank you, we received your request.', jsonb_build_object('submission_id', v_id));
    END IF;

    PERFORM stg.process_form_submission(v_id);
    SELECT * INTO s FROM stg.form_submissions WHERE id = v_id;
    -- the Client ID is given ONLY to a person created now (an existing mobile never reveals anyone's ID)
    RETURN lkp.fn_ok('Thank you, we received your request.', jsonb_build_object(
        'submission_id', v_id,
        'client_code', CASE WHEN s.applicant_is_new THEN (SELECT person_code FROM prg.persons WHERE id = s.applicant_person_id) END,
        'known_client', p_client_code IS NULL AND s.applicant_is_new IS FALSE AND s.processing_status = 'Processed'));
END $$;

-- ---------- 4. processing: the applicant is found by mobile, or made with the name alone ----------
CREATE OR REPLACE FUNCTION stg.process_form_submission(p_submission_id integer) RETURNS jsonb
LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE
    f record; v_sys integer := (SELECT id FROM sst.support_team WHERE user_code = 'SYSTEM');
    v_round integer; v_applicant integer; v_participant integer; r jsonb; v_enr integer; v_msg text; v_already boolean := false;
    v_is_new boolean := false; v_content integer;
BEGIN
    SELECT * INTO f FROM stg.form_submissions WHERE id = p_submission_id FOR UPDATE;
    IF f.id IS NULL THEN RETURN lkp.fn_fail('submission_not_found', 'Submission not found.'); END IF;
    IF f.processing_status = 'Processed' THEN
        RETURN lkp.fn_ok('Already processed.', jsonb_build_object('enrollment_id', f.enrollment_id));
    END IF;
    IF f.processing_status = 'Dismissed' THEN RETURN lkp.fn_fail('dismissed', 'This request was dismissed by staff.'); END IF;

    BEGIN
        v_round := f.round_id;
        IF v_round IS NULL THEN
            SELECT id INTO v_round FROM prg.rounds
            WHERE form_choice_label = btrim(f.service_choice) AND is_active AND round_status_id IN (1, 2, 3);
        END IF;
        IF v_round IS NULL OR NOT EXISTS (SELECT 1 FROM prg.rounds WHERE id = v_round AND is_active AND round_status_id IN (1, 2, 3)) THEN
            RAISE EXCEPTION USING ERRCODE = 'P0001',
                  MESSAGE = 'The chosen round "' || coalesce(f.service_choice, '(empty)') || '" is not open any more. Choose the right round, then retry.';
        END IF;
        IF EXISTS (SELECT 1 FROM prg.vw_round_summary WHERE round_id = v_round AND seats_left IS NOT NULL AND seats_left <= 0) THEN
            RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = 'The round is full. Call the client, then choose another round or dismiss.';
        END IF;

        -- 1) the person who filled the form: by Client ID when one was given, else by mobile, else made now
        IF f.client_code IS NOT NULL THEN
            SELECT id INTO v_applicant FROM prg.persons WHERE person_code = f.client_code AND NOT is_dependent;
            IF v_applicant IS NULL THEN RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = 'Client ID ' || f.client_code || ' not found.'; END IF;
        ELSE
            r := prg.ensure_person(f.applicant_name_ar, f.applicant_name_en, f.applicant_mobile,
                                   f.applicant_birth_date, f.applicant_gender, f.applicant_email, f.applicant_address, v_sys);
            IF NOT (r ->> 'ok')::boolean THEN RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = r ->> 'msg'; END IF;
            v_applicant := (r ->> 'person_id')::integer;
            v_is_new := coalesce((r ->> 'is_new')::boolean, false);
        END IF;
        v_participant := v_applicant;

        -- 2) the participant, when it is a child / baby
        IF f.participant_is_dependent THEN
            r := prg.create_person(f.participant_name, NULL, true, v_applicant, NULL, NULL, f.participant_birth_date, f.participant_gender, NULL,
                                   p_name_ar => f.participant_name_ar, p_name_en => f.participant_name_en, p_by => v_sys);
            IF NOT (r ->> 'ok')::boolean THEN RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = r ->> 'msg'; END IF;
            v_participant := (r ->> 'person_id')::integer;
        END IF;

        -- 3) the enrollment (Applied). "Already enrolled" is not an error: the existing enrollment is linked.
        r := prg.create_enrollment(v_participant, v_round, coalesce(f.submitted_at, f.received_at), 'Online request form', v_sys);
        IF NOT (r ->> 'ok')::boolean THEN
            IF r ->> 'code' = 'already_enrolled' THEN v_already := true;
            ELSE RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = r ->> 'msg'; END IF;
        END IF;
        v_enr := (r ->> 'enrollment_id')::integer;

        -- 4) the answers of the course questions (the first answers stay when the person applies twice)
        IF f.answers IS NOT NULL AND v_enr IS NOT NULL THEN
            SELECT content_id INTO v_content FROM prg.rounds WHERE id = v_round;
            INSERT INTO prg.enrollment_answers (enrollment_id, content_id, answers) VALUES (v_enr, v_content, f.answers)
            ON CONFLICT (enrollment_id) DO NOTHING;
        END IF;

        UPDATE stg.form_submissions
           SET round_id = v_round, applicant_person_id = v_applicant, participant_person_id = v_participant, enrollment_id = v_enr,
               applicant_is_new = v_is_new,
               processing_status = 'Processed', processed_at = lkp.fn_now(), error_message = NULL, attempt_count = attempt_count + 1
         WHERE id = p_submission_id;
    EXCEPTION WHEN OTHERS THEN
        v_msg := left(SQLERRM, 500);
        UPDATE stg.form_submissions SET processing_status = 'Failed', error_message = v_msg, attempt_count = attempt_count + 1
         WHERE id = p_submission_id;
        RETURN lkp.fn_fail('processing_failed', v_msg);
    END;

    RETURN lkp.fn_ok(CASE WHEN v_already THEN 'Already enrolled - the existing enrollment was linked.' ELSE 'Application recorded.' END,
                     jsonb_build_object('enrollment_id', v_enr, 'already', v_already));
END $$;

-- -----------------------------------------------------------------------------------------------------
-- Check after running (as the owner): the door still answers, and an unknown Client ID is refused
--   SELECT api.public_course_apply('check-1', <an open round id>, NULL, 'Test User', '01000000000',
--          NULL, NULL, NULL, NULL, false, NULL, NULL, NULL, '{}'::jsonb, 'تجربة مستخدم', NULL);
--   -- expect {"ok": true, "code": ...} and a new row in stg.form_submissions with processing_status Processed
-- -----------------------------------------------------------------------------------------------------
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261230000200_merge_111_course_questions_default.sql
-- =====================================================================================
begin;
-- =====================================================================================================
-- MERGE 111 | EVERY COURSE CARRIES ITS OWN QUESTIONS, AND A NEW COURSE STARTS WITH THE USUAL THREE
--
-- The owner's words (30 Dec 2026): "جزء الأسئلة بتاع كل كورس عايزين نزوده - ليه عايز تاخد الكورس ده وإيه
-- هدفك منه، عرفت عن الكورس ده منين قبل كده، وهكذا - وكل ده بنزوده من الموظفين: لما موظف يزود كورس جديد
-- بيحط سعره ويحط أسئلة مهمة لازم نعرفها، سواء مستفيد جديد ولا قديم".
--
-- The machinery was already in the database and on the site (merge_34): prg.course_questions holds a
-- course's questions, prg.save_course_question writes one, prg.publish_course_page copies them into the
-- public snapshot, the application sheet shows them, stg.fn_check_answers checks them, and the answers
-- are kept in stg.form_submissions.answers and then in prg.enrollment_answers. Nothing of that is
-- rebuilt here.
--
-- What was missing is only the starting set: a course made this morning has no questions, and the
-- manager had to write them one by one on the course page. This migration adds
--   1. prg.fn_default_course_questions(content, by): the three questions he named, in one call.
--   2. prg.add_default_course_questions(content, by): the staff door (permission checked, api wrapper).
--   3. the same three questions put on every course that has none yet. A question only reaches the
--      public site when the manager presses Publish, so nothing changes on the site by running this.
--
-- Safe to run more than once: a course that already has questions is left exactly as it is.
-- =====================================================================================================

-- ---------- 1. the usual three ----------
CREATE OR REPLACE FUNCTION prg.fn_default_course_questions(p_content_id integer, p_by integer DEFAULT NULL)
RETURNS integer LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_have integer; v_next integer;
BEGIN
    SELECT count(*) INTO v_have FROM prg.course_questions WHERE content_id = p_content_id AND is_active;
    IF v_have > 0 THEN RETURN 0; END IF;                       -- the course has its own questions: leave them
    SELECT coalesce(max(sort_order), 0) INTO v_next FROM prg.course_questions WHERE content_id = p_content_id;

    INSERT INTO prg.course_questions (content_id, sort_order, question_text, help_text, question_type, options, is_required, is_active, created_by_id)
    VALUES
      (p_content_id, v_next + 1,
       'ليه عايز تاخد الكورس ده، وإيه الهدف اللي عايز توصله منه؟', NULL, 'long', '[]'::jsonb, true, true, p_by),
      (p_content_id, v_next + 2,
       'عرفت عن الكورس ده منين؟', 'مثال: فيسبوك، واتساب، صاحب، إعلان', 'short', '[]'::jsonb, false, true, p_by),
      (p_content_id, v_next + 3,
       'حضرتك مستفيد جديد ولا عندك ملف عندنا قبل كده؟', NULL, 'single',
       '["مستفيد جديد", "عندي ملف قبل كده"]'::jsonb, true, true, p_by);

    -- the page now has something unpublished, so the manager sees it and can press Publish
    INSERT INTO prg.course_pages (content_id, created_by_id, has_draft_changes) VALUES (p_content_id, p_by, true)
    ON CONFLICT (content_id) DO UPDATE SET has_draft_changes = true, modified_at = lkp.fn_now(), modified_by_id = p_by;
    RETURN 3;
END $$;

-- ---------- 2. the staff door ----------
CREATE OR REPLACE FUNCTION prg.add_default_course_questions(p_content_id integer, p_by integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_n integer; v_have integer;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM prg.content WHERE id = p_content_id) THEN RETURN lkp.fn_fail('content_not_found', 'Course not found.'); END IF;
    IF NOT prg.fn_can_edit_course(p_by, p_content_id) THEN RETURN lkp.fn_fail('no_course_access', 'You cannot edit the form of this course.'); END IF;
    v_n := prg.fn_default_course_questions(p_content_id, p_by);
    IF v_n = 0 THEN
        SELECT count(*) INTO v_have FROM prg.course_questions WHERE content_id = p_content_id AND is_active;
        RETURN lkp.fn_ok('This course already has its questions.', jsonb_build_object('added', 0, 'questions', v_have));
    END IF;
    RETURN lkp.fn_ok('The usual three questions were added (draft). Press Publish to show them on the site.',
                     jsonb_build_object('added', v_n, 'questions', v_n));
END $$;

-- make_api_wrapper creates the api function (it is not CREATE OR REPLACE), so an earlier one is dropped first
DROP FUNCTION IF EXISTS api.course_questions_default(integer);
INSERT INTO lkp.api_map (api_name, rule_name) VALUES ('course_questions_default', 'prg.add_default_course_questions')
ON CONFLICT (api_name) DO UPDATE SET rule_name = excluded.rule_name;
SELECT lkp.make_api_wrapper('course_questions_default');

-- ---------- 3. the courses that have none yet ----------
DO $fill$
DECLARE c record; n integer := 0; k integer;
BEGIN
    FOR c IN SELECT x.id FROM prg.content x
              WHERE x.is_active
                AND NOT EXISTS (SELECT 1 FROM prg.course_questions q WHERE q.content_id = x.id AND q.is_active)
              ORDER BY x.id
    LOOP
        k := prg.fn_default_course_questions(c.id, NULL);
        IF k > 0 THEN n := n + 1; END IF;
    END LOOP;
    RAISE NOTICE 'default course questions: % course(s) got the usual three', n;
END $fill$;

-- -----------------------------------------------------------------------------------------------------
-- Check after running (as the owner)
--   SELECT c.content_name, count(q.id) FILTER (WHERE q.is_active) AS questions
--     FROM prg.content c LEFT JOIN prg.course_questions q ON q.content_id = c.id GROUP BY 1 ORDER BY 1;
--   SELECT has_function_privilege('authenticated', 'api.course_questions_default(integer,integer)', 'EXECUTE');
-- -----------------------------------------------------------------------------------------------------
commit;

-- =====================================================================================
-- FILE: supabase/migrations/20261230000300_merge_112_person_delete.sql
-- =====================================================================================
-- =============================================================================================
--  merge_112 — حذف شخص من شاشة الأشخاص (للمدير)
--
--  التعطيل موجود (is_active) وبيشيل الشخص من القوايم ويسيب كل سجلاته. الملف ده بيضيف الحذف
--  الحقيقي للصف — بس لما الشخص ميكونش عليه أي حاجة:
--
--    مفيش تسجيلات كورسات، مفيش إيصالات (فلوس)، مفيش ملف مشورة (مستفيد/مشير/أدمن)،
--    مفيش حساب موظف، مفيش مجموعات بيدرّسها، مفيش أبناء مسجلين عليه، ومفيش بند مالي مربوط بيه.
--
--  الموقع مش بيمسح سجلات الكورسات ولا الفلوس: قيود fin.ledger_entries عليها trigger بيرفض
--  الحذف (lkp.trg_no_delete) والتسجيل مربوط بالإيصال بمفتاح خارجي. فالشخص اللي عليه تاريخ
--  بيتحفظ، والدالة بترجع HAS_HISTORY ومعاها الأرقام، والشاشة بتقول للمدير يوقفه بدل ما يحذفه.
--
--  الفحص جوّه الدالة نفسها، مش في الشاشة. الصلاحية: مدير + دخول قسم الخدمة.
--  آمن يتشغّل أكتر من مرة (create or replace).
-- =============================================================================================
begin;

-- ---------- 1) اللي متعلق بالشخص ----------
create or replace function core.person_dependents(p_person_id integer)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'enrollments',  (select count(*) from prg.enrollments e where e.person_id = p_person_id),
    'active',       (select count(*) from prg.enrollments e
                      where e.person_id = p_person_id and e.is_active and e.status_id <> 5),
    'receipts',     (select count(*) from fin.ledger_entries l
                       join prg.enrollments e on e.id = l.enrollment_id
                      where e.person_id = p_person_id and not l.is_voided),
    'paid',         (select coalesce(sum(l.amount * f.sign_factor), 0)
                       from fin.ledger_entries l
                       join prg.enrollments e on e.id = l.enrollment_id
                       join lkp.cash_flow_types f on f.id = l.cash_flow_type_id
                      where e.person_id = p_person_id and not l.is_voided),
    'attendance',   (select count(*) from prg.attendance a
                       join prg.enrollments e on e.id = a.enrollment_id
                      where e.person_id = p_person_id),
    'applications', (select count(*) from stg.form_submissions s
                      where s.applicant_person_id = p_person_id or s.participant_person_id = p_person_id),
    'counselling',  (select count(*) from core.beneficiaries b where b.person_id = p_person_id)
                  + (select count(*) from core.therapists t where t.person_id = p_person_id)
                  + (select count(*) from core.admins a where a.person_id = p_person_id),
    'staff',        (select count(*) from sst.support_team s where s.person_id = p_person_id),
    'instructor',   (select count(*) from prg.rounds r where r.leader_person_id = p_person_id)
                  + (select count(*) from prg.sessions ss where ss.instructor_person_id = p_person_id),
    'children',     (select count(*) from prg.persons c where c.guardian_person_id = p_person_id),
    'categories',   (select count(*) from fin.categories k where k.linked_person_id = p_person_id),
    'attachments',  (select count(*) from prg.attachments at where at.person_id = p_person_id)
  );
$$;

-- ---------- 2) الحذف ----------
create or replace function prg.delete_person(p_person_id integer, p_by integer default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_name text; v_code text; v_dep jsonb;
begin
  if not sst.fn_has_access(p_by, 'Manager') then
    return lkp.fn_fail('manager_only', 'Only a manager can delete a person.');
  end if;

  select coalesce(nullif(p.name_en, ''), nullif(p.name_ar, ''), p.full_name), p.person_code
    into v_name, v_code
    from prg.persons p where p.id = p_person_id;
  if v_code is null then
    return lkp.fn_fail('person_not_found', 'Person not found.');
  end if;

  v_dep := core.person_dependents(p_person_id);
  if (v_dep ->> 'enrollments')::int  > 0
     or (v_dep ->> 'receipts')::int  > 0
     or (v_dep ->> 'counselling')::int > 0
     or (v_dep ->> 'staff')::int     > 0
     or (v_dep ->> 'instructor')::int > 0
     or (v_dep ->> 'children')::int  > 0
     or (v_dep ->> 'categories')::int > 0 then
    return jsonb_build_object(
      'ok', false,
      'code', 'HAS_HISTORY',
      'msg', 'This person has course or money records, so the record is kept. Deactivate the person instead.',
      'person_code', v_code,
      'full_name', v_name,
      'dependents', v_dep);
  end if;

  -- اللي بيتشال معاه: أدواره ومرفقاته. طلبات الموقع بتفضل زي ما هي، بس من غير ربط بالشخص.
  update stg.form_submissions set applicant_person_id   = null where applicant_person_id   = p_person_id;
  update stg.form_submissions set participant_person_id = null where participant_person_id = p_person_id;
  delete from prg.attachments  where person_id = p_person_id;
  delete from prg.person_roles where person_id = p_person_id;
  delete from prg.persons      where id        = p_person_id;

  return lkp.fn_ok('Person deleted.',
                   jsonb_build_object('person_id', p_person_id, 'person_code', v_code, 'full_name', v_name));
exception when others then
  return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- ---------- 3) الباب بتاع الموقع (api) ----------
create or replace function api.person_dependents(p_person_id integer)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if sst.fn_current_staff_id() is null then
    return lkp.fn_fail('sign_in_again', 'Please sign in again (unknown or disabled user).');
  end if;
  if not sst.fn_i_can_any(array['Service', 'Counselling', 'Manager']) then
    return lkp.fn_fail('not_allowed', 'You are not allowed to do this.');
  end if;
  return lkp.fn_ok('', core.person_dependents(p_person_id));
end $$;

create or replace function api.person_delete(p_person_id integer)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_me integer := sst.fn_current_staff_id();
begin
  if v_me is null then
    return lkp.fn_fail('sign_in_again', 'Please sign in again (unknown or disabled user).');
  end if;
  if not sst.fn_i_can('Service') then
    return lkp.fn_fail('no_service_access', 'You do not have access to the Service part.');
  end if;
  return prg.delete_person(p_person_id, v_me);
end $$;

revoke all on function core.person_dependents(integer) from public;
revoke all on function prg.delete_person(integer, integer) from public, anon, authenticated;
revoke all on function api.person_dependents(integer), api.person_delete(integer) from public, anon;
grant execute on function api.person_dependents(integer), api.person_delete(integer) to authenticated, service_role;
grant execute on function core.person_dependents(integer), prg.delete_person(integer, integer) to service_role;

notify pgrst, 'reload schema';

do $$
begin
    raise notice 'merge_112 COMPLETE - a person with no records can be deleted; a person with records is kept.';
end $$;

commit;

-- =============================================================================================
--  بعد التشغيل، جرب بنفسك في SQL Editor (غيّر الرقم):
--
--    select core.person_dependents(411);   -- الأرقام اللي متعلقة بالشخص
--    select api.person_delete(411);        -- بيرجع ok=false و HAS_HISTORY لو عليه تاريخ
--
--  ملاحظة: الفلوس عمرها ما بتتحذف في النظام ده. الشخص اللي عليه إيصالات بيتحفظ، والبديل
--  إنك تلغي الإيصال (void) وتوقف الشخص (is_active = false).
-- =============================================================================================

-- =====================================================================================
-- BUNDLE 3 FINISHED. Check it before you open the app:
--     select count(*) from prg.persons;               -- every beneficiary + every counsellor, once each
--     select access_role, count(*) from sst.support_team group by 1 order by 1;
--     select count(*) from api.public_courses;        -- the public site's courses
-- =====================================================================================
do $$ begin raise notice 'BUNDLE 3 COMPLETE — one system, one database.'; end $$;

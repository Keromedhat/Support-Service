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

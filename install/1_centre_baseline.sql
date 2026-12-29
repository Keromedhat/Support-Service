-- =============================================================================================
--  INSTALL 1 of 3 — THE CENTRE DATABASE FROM ZERO
--  The centre's own 13 files: the schema, the lookups, the therapists, the rooms, the rules, the views and the reports.
--
--  Run it in the Supabase SQL Editor as ONE paste, in this order:
--      1_centre_baseline.sql  ->  2_centre_admin.sql  ->  3_merge.sql
--  Read install/README.md first: it says how to check each step and what to do when one fails.
--  Nothing here touches a project that is already installed: each bundle stops with a clear
--  message instead of half-applying itself.
-- =============================================================================================

-- ---------- guard: this bundle is for an EMPTY project ----------
do $$
begin
  if to_regclass('core.admins') is not null or to_regclass('core.beneficiaries') is not null then
    raise exception 'Bundle 1 already ran on this project (the centre tables exist). Run install/2_centre_admin.sql instead.';
  end if;
  raise notice 'Bundle 1: building the centre database from zero.';
end $$;

-- =====================================================================================
-- FILE: 01-new-project/001_schema.sql
-- =====================================================================================
begin;
-- =====================================================================
-- Center Management System  |  001_schema.sql
-- Target: Supabase (PostgreSQL 15+)
-- Contents: enums, helpers, 20 tables, constraints, audit, RLS, views
-- Business functions (create_booking, record_attendance, ...) come in phase 3.
-- =====================================================================

create schema if not exists extensions;
create extension if not exists btree_gist with schema extensions;   -- needed for "no overlap" constraints
set search_path = public, extensions;

-- ---------------------------------------------------------------------
-- 0) Schemas (organization)
--   core    : people and places (admins, therapists, beneficiaries, locations, rooms, availability)
--   booking : bookings, waiting list, weekly check-ins, violations
--   finance : accounts, payments, donations, allocations, expenses, transfers
--   comms   : WhatsApp message log
--   audit   : append-only audit log
--   util    : shared helper functions (not exposed to the API)
-- ---------------------------------------------------------------------
create schema if not exists core;
create schema if not exists booking;
create schema if not exists finance;
create schema if not exists comms;
create schema if not exists audit;
create schema if not exists util;

-- ---------------------------------------------------------------------
-- 1) Enums
-- ---------------------------------------------------------------------
create type core.specialty_t        as enum ('counseling', 'nutrition', 'mental_health');
create type core.session_type_t     as enum ('individual', 'couple');
create type booking.booking_status_t   as enum ('held', 'confirmed', 'attended', 'no_show',
                                        'cancelled', 'cancelled_by_therapist', 'expired');
create type booking.waiting_kind_t     as enum ('returning', 'new');
create type booking.waiting_status_t   as enum ('waiting', 'offered', 'booked', 'cancelled');
create type finance.pay_method_t       as enum ('cash', 'transfer');
create type finance.account_type_t     as enum ('cash', 'bank');
create type core.availability_kind_t as enum ('weekly', 'exception_open', 'exception_off');
create type booking.checkin_status_t   as enum ('pending', 'working', 'not_working', 'no_reply');
create type booking.violation_kind_t   as enum ('late_cancel', 'no_show');
create type comms.msg_direction_t    as enum ('in', 'out');
create type core.phone_owner_t      as enum ('self', 'guardian');

-- ---------------------------------------------------------------------
-- 2) Generic helpers
-- ---------------------------------------------------------------------
create or replace function util.set_updated_at() returns trigger
language plpgsql as $$
begin
  new.updated_at := now();
  return new;
end $$;

-- Normalizes Arabic names so "أحمد" = "احمد", "مُحمد" = "محمد", "هبة" = "هبه"
create or replace function util.normalize_ar(t text) returns text
language sql immutable parallel safe as $$
  select btrim(regexp_replace(
           translate(
             regexp_replace(lower(coalesce(t, '')), '[\u064B-\u0652\u0640]', '', 'g'),
             'أإآىة', 'ااايه'),
           '\s+', ' ', 'g'))
$$;

create or replace function util.forbid_delete() returns trigger
language plpgsql as $$
begin
  raise exception 'Deleting from % is not allowed. Use cancel / void with a reason instead.', tg_table_name;
end $$;

-- ---------------------------------------------------------------------
-- 3) Tables
-- ---------------------------------------------------------------------

-- 3.1 admins (the 3 admins, all equal)
create table core.admins (
  id           uuid primary key default gen_random_uuid(),
  auth_user_id uuid unique references auth.users(id) on delete set null,
  full_name    text not null,
  phone        text,
  is_active    boolean not null default true,
  created_at   timestamptz not null default now()
);

create or replace function util.current_admin_id() returns uuid
language sql stable security definer set search_path = public as $$
  select id from core.admins where auth_user_id = auth.uid() and is_active limit 1
$$;

create or replace function util.is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select util.current_admin_id() is not null
$$;

-- 3.2 therapists (acceptance rules live here)
create table core.therapists (
  id                 uuid primary key default gen_random_uuid(),
  full_name          text not null,
  phone              text unique check (phone ~ '^[0-9]{8,15}$'),   -- WhatsApp wa_id format, digits only, with country code
  specialty          core.specialty_t not null default 'counseling',
  accepts_individual boolean not null default true,
  accepts_couple     boolean not null default false,
  min_age            smallint check (min_age between 1 and 120),    -- null = no lower limit
  max_age            smallint check (max_age between 1 and 120),    -- null = no upper limit
  married_only       boolean not null default false,
  is_active          boolean not null default false,                -- activate after phone + prices + availability are set
  notes              text,
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now(),
  constraint t_accepts_something check (accepts_individual or accepts_couple),
  constraint t_age_order         check (min_age is null or max_age is null or min_age <= max_age),
  constraint t_active_needs_phone check (not is_active or phone is not null)
);
create trigger trg_therapists_updated before update on core.therapists
  for each row execute function util.set_updated_at();

-- 3.3 therapist_prices (hourly price per session type, with effective date)
create table core.therapist_prices (
  id             uuid primary key default gen_random_uuid(),
  therapist_id   uuid not null references core.therapists(id),
  session_type   core.session_type_t not null,
  hourly_price   numeric(10,2) not null check (hourly_price >= 0),
  effective_from date not null,
  created_by     uuid references core.admins(id),
  reason         text,
  created_at     timestamptz not null default now(),
  unique (therapist_id, session_type, effective_from)
);

create or replace function core.hourly_price_on(p_therapist uuid, p_type core.session_type_t, p_date date)
returns numeric language sql stable as $$
  select hourly_price
  from core.therapist_prices
  where therapist_id = p_therapist and session_type = p_type and effective_from <= p_date
  order by effective_from desc
  limit 1
$$;

-- 3.4 beneficiaries (intake answers live here)
create table core.beneficiaries (
  id              uuid primary key default gen_random_uuid(),
  full_name       text not null,
  name_normalized text generated always as (util.normalize_ar(full_name)) stored,
  age             smallint check (age between 1 and 120),
  age_recorded_on date default current_date,
  is_married      boolean,
  guardian_name   text,                                  -- for minors (the guardian chats on WhatsApp)
  is_active       boolean not null default true,
  merged_into     uuid references core.beneficiaries(id),     -- duplicate records are merged, never deleted
  notes           text,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  constraint b_no_self_merge check (merged_into is null or merged_into <> id)
);
create index beneficiaries_name_idx on core.beneficiaries (name_normalized);
create trigger trg_beneficiaries_updated before update on core.beneficiaries
  for each row execute function util.set_updated_at();

-- 3.5 beneficiary_phones (one person may have several numbers; one number may serve several people, e.g. a parent)
create table core.beneficiary_phones (
  id             uuid primary key default gen_random_uuid(),
  beneficiary_id uuid not null references core.beneficiaries(id),
  phone          text not null check (phone ~ '^[0-9]{8,15}$'),
  owner          core.phone_owner_t not null default 'self',
  is_primary     boolean not null default false,
  created_at     timestamptz not null default now(),
  unique (beneficiary_id, phone)
);
create index beneficiary_phones_phone_idx on core.beneficiary_phones (phone);
create unique index beneficiary_one_primary_phone on core.beneficiary_phones (beneficiary_id) where is_primary;

-- 3.6 locations / rooms
create table core.locations (
  id         uuid primary key default gen_random_uuid(),
  name       text not null unique,
  address    text,
  is_active  boolean not null default true,
  created_at timestamptz not null default now()
);

create table core.rooms (
  id          uuid primary key default gen_random_uuid(),
  location_id uuid not null references core.locations(id),
  name        text not null,
  is_active   boolean not null default true,
  created_at  timestamptz not null default now(),
  unique (location_id, name)
);

-- 3.7 availability (weekly fixed slots + one-off exceptions). Weekday: 0 = Sunday ... 6 = Saturday
create table core.availability (
  id           uuid primary key default gen_random_uuid(),
  therapist_id uuid not null references core.therapists(id),
  location_id  uuid not null references core.locations(id),
  kind         core.availability_kind_t not null default 'weekly',
  weekday      smallint check (weekday between 0 and 6),
  on_date      date,
  start_time   time,
  end_time     time,
  is_active    boolean not null default true,
  created_at   timestamptz not null default now(),
  constraint av_shape check (
       (kind = 'weekly'         and weekday is not null and on_date is null     and start_time is not null and end_time is not null)
    or (kind = 'exception_open' and weekday is null     and on_date is not null and start_time is not null and end_time is not null)
    or (kind = 'exception_off'  and weekday is null     and on_date is not null)
  ),
  constraint av_time_order check (end_time is null or start_time is null or end_time > start_time)
);
create index availability_therapist_idx on core.availability (therapist_id, kind);

-- 3.8 weekly_checkins ("will you work this week?")
create table booking.weekly_checkins (
  id                      uuid primary key default gen_random_uuid(),
  therapist_id            uuid not null references core.therapists(id),
  week_start              date not null,
  status                  booking.checkin_status_t not null default 'pending',
  asked_at                timestamptz,
  reply_deadline          timestamptz,
  replied_at              timestamptz,
  wants_new_beneficiaries boolean,
  created_at              timestamptz not null default now(),
  unique (therapist_id, week_start)
);

-- 3.9 bookings (booking + session in one table)
create table booking.bookings (
  id                    uuid primary key default gen_random_uuid(),
  beneficiary_id        uuid not null references core.beneficiaries(id),
  therapist_id          uuid not null references core.therapists(id),
  room_id               uuid not null references core.rooms(id),
  session_type          core.session_type_t not null,
  starts_at             timestamptz not null,
  duration_minutes      integer not null check (duration_minutes between 30 and 480),
  ends_at               timestamptz not null,                      -- computed by trigger
  status                booking.booking_status_t not null default 'held',
  hold_expires_at       timestamptz,                               -- 30 min from the moment the beneficiary picks the slot
  hourly_price_snapshot numeric(10,2),                             -- frozen when attendance is recorded
  amount_due            numeric(10,2) check (amount_due >= 0),     -- hourly price x hours, frozen when attended
  attended_marked_by    uuid references core.admins(id),
  attended_marked_at    timestamptz,
  cancelled_at          timestamptz,
  cancelled_by          text check (cancelled_by in ('beneficiary', 'admin', 'therapist')),
  cancel_reason         text,
  is_late_cancel        boolean,
  source                text not null default 'whatsapp' check (source in ('whatsapp', 'dashboard')),
  created_by            uuid references core.admins(id),
  created_at            timestamptz not null default now(),
  updated_at            timestamptz not null default now(),
  constraint bk_held_needs_expiry   check (status <> 'held' or hold_expires_at is not null),
  constraint bk_attended_has_amount check (status <> 'attended' or amount_due is not null),
  -- Hard guarantees against double booking (enforced by the database itself):
  constraint bk_no_therapist_overlap exclude using gist
    (therapist_id with =, tstzrange(starts_at, ends_at) with &&)
    where (status in ('held', 'confirmed', 'attended')),
  constraint bk_no_room_overlap exclude using gist
    (room_id with =, tstzrange(starts_at, ends_at) with &&)
    where (status in ('held', 'confirmed', 'attended')),
  constraint bk_no_beneficiary_overlap exclude using gist
    (beneficiary_id with =, tstzrange(starts_at, ends_at) with &&)
    where (status in ('held', 'confirmed', 'attended'))
);
create index bookings_starts_idx      on booking.bookings (starts_at);
create index bookings_beneficiary_idx on booking.bookings (beneficiary_id);
create index bookings_therapist_idx   on booking.bookings (therapist_id, starts_at);
create index bookings_held_idx        on booking.bookings (hold_expires_at) where status = 'held';

create or replace function booking.bookings_before_write() returns trigger
language plpgsql as $$
declare t core.therapists%rowtype;
begin
  new.ends_at    := new.starts_at + make_interval(mins => new.duration_minutes);
  new.updated_at := now();

  if tg_op = 'INSERT' then
    select * into t from core.therapists where id = new.therapist_id;
    if new.session_type = 'individual' and not t.accepts_individual then
      raise exception 'Therapist % does not accept individual sessions', t.full_name;
    end if;
    if new.session_type = 'couple' and not t.accepts_couple then
      raise exception 'Therapist % does not accept couple sessions', t.full_name;
    end if;
  end if;
  return new;
end $$;
create trigger trg_bookings_before_write before insert or update on booking.bookings
  for each row execute function booking.bookings_before_write();

-- 3.10 violations (each violation has its own independent ban)
create table booking.violations (
  id             uuid primary key default gen_random_uuid(),
  beneficiary_id uuid not null references core.beneficiaries(id),
  booking_id     uuid not null unique references booking.bookings(id),
  kind           booking.violation_kind_t not null,
  occurred_at    timestamptz not null default now(),
  ban_until      timestamptz not null default (now() + interval '7 days'),
  waived_by      uuid references core.admins(id),
  waived_at      timestamptz,
  waive_reason   text,
  created_at     timestamptz not null default now(),
  constraint v_waive_needs_reason check (waived_by is null or (waive_reason is not null and waived_at is not null))
);
create index violations_beneficiary_idx on booking.violations (beneficiary_id, ban_until);

create or replace function booking.is_banned(p_beneficiary uuid) returns boolean
language sql stable as $$
  select exists (
    select 1 from booking.violations
    where beneficiary_id = p_beneficiary and waived_at is null and ban_until > now()
  )
$$;

-- 3.11 waiting_list (returning + new beneficiaries in one list)
create table booking.waiting_list (
  id             uuid primary key default gen_random_uuid(),
  beneficiary_id uuid not null references core.beneficiaries(id),
  therapist_id   uuid not null references core.therapists(id),
  session_type   core.session_type_t not null,
  kind           booking.waiting_kind_t not null,
  status         booking.waiting_status_t not null default 'waiting',
  checkin_id     uuid references booking.weekly_checkins(id),   -- the weekly check-in in which this person was offered
  offered_at     timestamptz,
  note           text,
  created_at     timestamptz not null default now()
);
create unique index waiting_one_active on booking.waiting_list (beneficiary_id, therapist_id, session_type)
  where status in ('waiting', 'offered');
create index waiting_therapist_idx on booking.waiting_list (therapist_id, status, kind, created_at);

-- 3.12 messages_log (idempotency keys stop duplicate WhatsApp sends)
create table comms.messages_log (
  id              uuid primary key default gen_random_uuid(),
  direction       comms.msg_direction_t not null,
  wa_phone        text not null,
  beneficiary_id  uuid references core.beneficiaries(id),
  therapist_id    uuid references core.therapists(id),
  booking_id      uuid references booking.bookings(id),
  wa_message_id   text unique,
  idempotency_key text unique,
  template_name   text,
  body            text,
  status          text not null default 'queued',
  error           text,
  created_at      timestamptz not null default now()
);
create index messages_phone_idx on comms.messages_log (wa_phone, created_at desc);

-- 3.13 accounts (cash box + bank/transfer account)
create table finance.accounts (
  id              uuid primary key default gen_random_uuid(),
  name            text not null unique,
  type            finance.account_type_t not null,
  opening_balance numeric(12,2) not null default 0,
  is_active       boolean not null default true,
  created_at      timestamptz not null default now()
);

-- 3.14 payments (what the beneficiary paid)
create table finance.payments (
  id          uuid primary key default gen_random_uuid(),
  booking_id  uuid not null references booking.bookings(id),
  amount      numeric(10,2) not null check (amount > 0),
  method      finance.pay_method_t not null,
  account_id  uuid not null references finance.accounts(id),
  received_by uuid not null references core.admins(id),
  received_at timestamptz not null default now(),
  proof_file_path text,                       -- transfer screenshot (private storage path)
  note        text,
  voided_at   timestamptz,
  voided_by   uuid references core.admins(id),
  void_reason text,
  created_at  timestamptz not null default now(),
  constraint p_transfer_needs_proof check (method <> 'transfer' or proof_file_path is not null),
  constraint p_void_complete check ((voided_at is null) = (voided_by is null)
                                    and (voided_at is null or void_reason is not null))
);
create index payments_booking_idx on finance.payments (booking_id);

-- 3.15 donations (general funds, not tied to anyone)
create table finance.donations (
  id          uuid primary key default gen_random_uuid(),
  amount      numeric(10,2) not null check (amount > 0),
  donor_name  text,
  method      finance.pay_method_t not null,
  account_id  uuid not null references finance.accounts(id),
  received_by uuid not null references core.admins(id),
  received_at timestamptz not null default now(),
  proof_file_path text,
  note        text,
  voided_at   timestamptz,
  voided_by   uuid references core.admins(id),
  void_reason text,
  created_at  timestamptz not null default now(),
  constraint d_void_complete check ((voided_at is null) = (voided_by is null)
                                    and (voided_at is null or void_reason is not null))
);

-- 3.16 donation_allocations (an admin assigns part of a donation to a session)
create table finance.donation_allocations (
  id           uuid primary key default gen_random_uuid(),
  donation_id  uuid not null references finance.donations(id),
  booking_id   uuid not null references booking.bookings(id),
  amount       numeric(10,2) not null check (amount > 0),
  allocated_by uuid not null references core.admins(id),
  allocated_at timestamptz not null default now(),
  voided_at    timestamptz,
  voided_by    uuid references core.admins(id),
  void_reason  text,
  constraint da_void_complete check ((voided_at is null) = (voided_by is null)
                                     and (voided_at is null or void_reason is not null))
);
create index allocations_donation_idx on finance.donation_allocations (donation_id);
create index allocations_booking_idx  on finance.donation_allocations (booking_id);

-- 3.17 expenses
create table finance.expenses (
  id           uuid primary key default gen_random_uuid(),
  category     text not null,
  amount       numeric(10,2) not null check (amount > 0),
  spent_on     date not null default current_date,
  method       finance.pay_method_t not null,
  account_id   uuid not null references finance.accounts(id),
  paid_by      uuid not null references core.admins(id),
  description  text,
  receipt_file_path text,
  voided_at    timestamptz,
  voided_by    uuid references core.admins(id),
  void_reason  text,
  created_at   timestamptz not null default now(),
  constraint e_void_complete check ((voided_at is null) = (voided_by is null)
                                    and (voided_at is null or void_reason is not null))
);

-- 3.18 account_transfers (cash box <-> bank)
create table finance.account_transfers (
  id             uuid primary key default gen_random_uuid(),
  from_account   uuid not null references finance.accounts(id),
  to_account     uuid not null references finance.accounts(id),
  amount         numeric(12,2) not null check (amount > 0),
  transferred_at timestamptz not null default now(),
  by_admin       uuid not null references core.admins(id),
  note           text,
  voided_at      timestamptz,
  voided_by      uuid references core.admins(id),
  void_reason    text,
  constraint at_different_accounts check (from_account <> to_account),
  constraint at_void_complete check ((voided_at is null) = (voided_by is null)
                                     and (voided_at is null or void_reason is not null))
);

-- 3.19 audit_log (append-only)
create table audit.log (
  id         bigint generated always as identity primary key,
  admin_id   uuid,
  actor      text not null default 'system',      -- 'admin' (dashboard) or 'system' (n8n / service role)
  action     text not null,                       -- INSERT / UPDATE / DELETE
  table_name text not null,
  record_id  text,
  old_data   jsonb,
  new_data   jsonb,
  reason     text,
  created_at timestamptz not null default now()
);
create index audit_table_idx on audit.log (table_name, record_id);
create index audit_time_idx  on audit.log (created_at desc);

create or replace function audit.audit_log_immutable() returns trigger
language plpgsql as $$
begin
  raise exception 'audit.log is append-only';
end $$;
create trigger trg_audit_immutable before update or delete on audit.log
  for each row execute function audit.audit_log_immutable();

create or replace function audit.audit_row() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into audit.log (admin_id, actor, action, table_name, record_id, old_data, new_data, reason)
  values (
    util.current_admin_id(),
    case when auth.uid() is null then 'system' else 'admin' end,
    tg_op,
    tg_table_name,
    coalesce(to_jsonb(new)->>'id', to_jsonb(old)->>'id'),
    case when tg_op in ('UPDATE', 'DELETE') then to_jsonb(old) end,
    case when tg_op in ('INSERT', 'UPDATE') then to_jsonb(new) end,
    nullif(current_setting('app.reason', true), '')   -- functions set this via set_config('app.reason', ..., true)
  );
  return null;
end $$;

-- ---------------------------------------------------------------------
-- 4) Money rules enforced by the database
-- ---------------------------------------------------------------------

-- 4.1 Payment account must match the method (cash -> cash box, transfer -> bank)
create or replace function finance.check_account_matches_method() returns trigger
language plpgsql as $$
declare v_type finance.account_type_t;
begin
  select type into v_type from finance.accounts where id = new.account_id;
  if (new.method = 'cash' and v_type <> 'cash') or (new.method = 'transfer' and v_type <> 'bank') then
    raise exception 'Account type (%) does not match payment method (%)', v_type, new.method;
  end if;
  return new;
end $$;
create trigger trg_payments_account  before insert or update on finance.payments
  for each row execute function finance.check_account_matches_method();
create trigger trg_donations_account before insert or update on finance.donations
  for each row execute function finance.check_account_matches_method();
create trigger trg_expenses_account  before insert or update on finance.expenses
  for each row execute function finance.check_account_matches_method();

-- 4.2 Payments + donation allocations on a booking can never exceed amount_due
create or replace function finance.check_booking_funding() returns trigger
language plpgsql as $$
declare v_due numeric; v_paid numeric; v_funded numeric;
begin
  if new.voided_at is not null then return new; end if;

  select amount_due into v_due from booking.bookings where id = new.booking_id for update;   -- serializes concurrent writes
  if v_due is null then
    raise exception 'Cannot record money for a session that has not been marked as attended';
  end if;

  select coalesce(sum(amount), 0) into v_paid from finance.payments
   where booking_id = new.booking_id and voided_at is null and id <> new.id;
  select coalesce(sum(amount), 0) into v_funded from finance.donation_allocations
   where booking_id = new.booking_id and voided_at is null and id <> new.id;

  if v_paid + v_funded + new.amount > v_due then
    raise exception 'Total (paid + donation-funded) would exceed the amount due (% of %)',
                    v_paid + v_funded + new.amount, v_due;
  end if;
  return new;
end $$;
create trigger trg_payments_funding before insert or update on finance.payments
  for each row execute function finance.check_booking_funding();
create trigger trg_allocations_funding before insert or update on finance.donation_allocations
  for each row execute function finance.check_booking_funding();

-- 4.3 Allocations from one donation can never exceed the donation amount
create or replace function finance.check_donation_capacity() returns trigger
language plpgsql as $$
declare v_amount numeric; v_used numeric;
begin
  if new.voided_at is not null then return new; end if;

  select amount into v_amount from finance.donations
   where id = new.donation_id and voided_at is null for update;
  if not found then
    raise exception 'Donation not found or already voided';
  end if;

  select coalesce(sum(amount), 0) into v_used from finance.donation_allocations
   where donation_id = new.donation_id and voided_at is null and id <> new.id;

  if v_used + new.amount > v_amount then
    raise exception 'Allocations (%) would exceed donation amount (%)', v_used + new.amount, v_amount;
  end if;
  return new;
end $$;
create trigger trg_allocations_capacity before insert or update on finance.donation_allocations
  for each row execute function finance.check_donation_capacity();

-- 4.4 A donation with active allocations cannot be voided
create or replace function finance.check_donation_void() returns trigger
language plpgsql as $$
begin
  if new.voided_at is not null and old.voided_at is null and exists (
       select 1 from finance.donation_allocations where donation_id = new.id and voided_at is null) then
    raise exception 'Void the donation allocations first';
  end if;
  return new;
end $$;
create trigger trg_donation_void before update on finance.donations
  for each row execute function finance.check_donation_void();

-- ---------------------------------------------------------------------
-- 5) No deletes on important tables + audit triggers
-- ---------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array['core.therapists','core.therapist_prices','core.beneficiaries','booking.bookings',
                           'booking.violations','finance.accounts','finance.payments','finance.donations',
                           'finance.donation_allocations','finance.expenses','finance.account_transfers']
  loop
    execute format('create trigger trg_%s_no_delete before delete on %s
                    for each row execute function util.forbid_delete()', replace(t, '.', '_'), t);
  end loop;

  foreach t in array array['core.admins','core.therapists','core.therapist_prices','core.beneficiaries',
                           'core.beneficiary_phones','core.locations','core.rooms','core.availability',
                           'booking.bookings','booking.violations','booking.waiting_list',
                           'finance.accounts','finance.payments','finance.donations',
                           'finance.donation_allocations','finance.expenses','finance.account_transfers']
  loop
    execute format('create trigger trg_%s_audit after insert or update or delete on %s
                    for each row execute function audit.audit_row()', replace(t, '.', '_'), t);
  end loop;
end $$;

-- ---------------------------------------------------------------------
-- 6) Row Level Security (admins only). n8n uses the service-role key, which bypasses RLS.
-- ---------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array['core.admins','core.therapists','core.therapist_prices','core.beneficiaries',
                           'core.beneficiary_phones','core.locations','core.rooms','core.availability',
                           'booking.weekly_checkins','booking.bookings','booking.violations','booking.waiting_list',
                           'comms.messages_log',
                           'finance.accounts','finance.payments','finance.donations',
                           'finance.donation_allocations','finance.expenses','finance.account_transfers',
                           'audit.log']
  loop
    execute format('alter table %s enable row level security', t);
    if t <> 'audit.log' then
      execute format('create policy admin_all on %s for all to authenticated
                      using (util.is_admin()) with check (util.is_admin())', t);
    end if;
  end loop;
end $$;
create policy admin_read on audit.log for select to authenticated using (util.is_admin());


-- ---------------------------------------------------------------------
-- 6b) Grants (RLS decides the rows; grants decide the operations)
--     'authenticated' (dashboard admins) can read/insert/update but never DELETE.
--     'service_role' (n8n) has full access.
--     Remember: in Supabase > Settings > API > "Exposed schemas" add: core, booking, finance, comms, audit
-- ---------------------------------------------------------------------
grant usage on schema core, booking, finance, comms, audit, util to authenticated, service_role;
grant select, insert, update on all tables in schema core, booking, finance, comms to authenticated;
grant select on audit.log to authenticated;
grant all on all tables    in schema core, booking, finance, comms, audit to service_role;
grant all on all sequences in schema audit to service_role;
grant select on all sequences in schema audit to authenticated;
grant execute on all functions in schema util, core, booking, finance to authenticated, service_role;
alter default privileges in schema core, booking, finance, comms grant select, insert, update on tables to authenticated;
alter default privileges in schema core, booking, finance, comms grant all on tables to service_role;

-- ---------------------------------------------------------------------
-- 7) Private storage bucket for transfer screenshots and receipts
-- ---------------------------------------------------------------------
insert into storage.buckets (id, name, public) values ('proofs', 'proofs', false)
on conflict (id) do nothing;

create policy "core.admins read proofs"   on storage.objects for select to authenticated
  using (bucket_id = 'proofs' and util.is_admin());
create policy "core.admins upload proofs" on storage.objects for insert to authenticated
  with check (bucket_id = 'proofs' and util.is_admin());

-- ---------------------------------------------------------------------
-- 8) Views (keep the three money numbers separate)
-- ---------------------------------------------------------------------
create view finance.v_booking_funding with (security_invoker = true) as
select b.id as booking_id, b.beneficiary_id, b.therapist_id, b.starts_at, b.status,
       b.amount_due,
       coalesce(p.paid, 0)  as paid_by_beneficiary,
       coalesce(d.funded, 0) as funded_by_donations,
       case when b.amount_due is null then null
            else b.amount_due - coalesce(p.paid, 0) - coalesce(d.funded, 0) end as remaining
from booking.bookings b
left join (select booking_id, sum(amount) as paid   from finance.payments
           where voided_at is null group by booking_id) p on p.booking_id = b.id
left join (select booking_id, sum(amount) as funded from finance.donation_allocations
           where voided_at is null group by booking_id) d on d.booking_id = b.id;

create view finance.v_donation_balances with (security_invoker = true) as
select d.id as donation_id, d.amount, d.received_at,
       coalesce(a.used, 0) as allocated,
       d.amount - coalesce(a.used, 0) as remaining
from finance.donations d
left join (select donation_id, sum(amount) as used from finance.donation_allocations
           where voided_at is null group by donation_id) a on a.donation_id = d.id
where d.voided_at is null;

create view finance.v_account_balances with (security_invoker = true) as
select a.id as account_id, a.name, a.type,
       a.opening_balance
       + coalesce((select sum(amount) from finance.payments  where account_id = a.id and voided_at is null), 0)
       + coalesce((select sum(amount) from finance.donations where account_id = a.id and voided_at is null), 0)
       - coalesce((select sum(amount) from finance.expenses  where account_id = a.id and voided_at is null), 0)
       + coalesce((select sum(amount) from finance.account_transfers where to_account   = a.id and voided_at is null), 0)
       - coalesce((select sum(amount) from finance.account_transfers where from_account = a.id and voided_at is null), 0)
       as balance
from finance.accounts a;

create view booking.v_waiting_counts with (security_invoker = true) as
select therapist_id,
       count(*) filter (where kind = 'returning') as returning_waiting,
       count(*) filter (where kind = 'new')       as new_waiting,
       count(*)                                   as total_waiting
from booking.waiting_list
where status = 'waiting'
group by therapist_id;

-- ---------------------------------------------------------------------
-- 9) Starting data
-- ---------------------------------------------------------------------
insert into finance.accounts (name, type) values
  ('الخزنة النقدية', 'cash'),
  ('حساب التحويل / البنك', 'bank');
commit;

-- =====================================================================================
-- FILE: 01-new-project/002_seed_therapists.sql
-- =====================================================================================
begin;
-- =====================================================================
-- Center Management System  |  002_seed_therapists.sql
-- The 27 therapists from the Excel sheet, with their acceptance rules.
-- They start INACTIVE (is_active = false): activate each one from the dashboard
-- after adding: WhatsApp number, hourly prices (individual / couple), weekly availability.
-- min_age / max_age NULL = no limit ("كل الفئات" or "متزوجون").
-- =====================================================================

-- Individual counseling, youth 18-40  (18 therapists)
insert into core.therapists (full_name, specialty, accepts_individual, accepts_couple, min_age, max_age, married_only) values
  ('غادة وجيه',    'counseling', true, false, 18, 40, false),
  ('ساندي لويس',   'counseling', true, false, 18, 40, false),
  ('ماجد حليم',    'counseling', true, false, 18, 40, false),
  ('نرمين جميل',   'counseling', true, false, 18, 40, false),
  ('ماريز أبو غالي', 'counseling', true, false, 18, 40, false),
  ('ماري ذكي',     'counseling', true, false, 18, 40, false),
  ('فادي خليفة',   'counseling', true, false, 18, 40, false),
  ('مارسيل عجيب',  'counseling', true, false, 18, 40, false),
  ('سامح ساويرس',  'counseling', true, false, 18, 40, false),
  ('كارولين يسري', 'counseling', true, false, 18, 40, false),
  ('الهام فايز',   'counseling', true, false, 18, 40, false),
  ('انجيل نجيب',   'counseling', true, false, 18, 40, false),
  ('راعوث',        'counseling', true, false, 18, 40, false),
  ('ميرال ارنست',  'counseling', true, false, 18, 40, false),
  ('ماري نصر',     'counseling', true, false, 18, 40, false),
  ('هويدا',        'counseling', true, false, 18, 40, false),
  ('ابانوب عادل',  'counseling', true, false, 18, 40, false),
  ('جولي',         'counseling', true, false, 18, 40, false);

-- Individual counseling, other age ranges
insert into core.therapists (full_name, specialty, accepts_individual, accepts_couple, min_age, max_age, married_only) values
  ('جون نبيل',   'counseling', true, false, 10, 30, false),   -- children, teens and youth
  ('ميرهان سعد', 'counseling', true, false, 18, 50, false);

-- Individual + couple counseling
insert into core.therapists (full_name, specialty, accepts_individual, accepts_couple, min_age, max_age, married_only) values
  ('رشا ميخائيل', 'counseling', true, true, 18, 50, false),
  ('باسم ذكي',    'counseling', true, true, 18, 50, false),
  ('مختارة فوزي', 'counseling', true, true, null, null, true);  -- married only

-- Couple counseling only (two people, one WhatsApp number, one record)
insert into core.therapists (full_name, specialty, accepts_individual, accepts_couple, min_age, max_age, married_only) values
  ('ايهاب وشيرين', 'counseling', false, true, null, null, true);

-- Doctors (assumed individual sessions only)
insert into core.therapists (full_name, specialty, accepts_individual, accepts_couple, min_age, max_age, married_only, notes) values
  ('د/مارينا فيليب', 'nutrition',     true, false, null, null, false, 'دكتورة تغذية - كل الفئات'),
  ('د/مارينا يوحنا', 'mental_health', true, false, 18,   40,   false, 'دكتورة نفسية'),
  ('د/شهير طلعت',    'mental_health', true, false, null, null, false, 'دكتور نفسي - كل الفئات');
commit;

-- =====================================================================================
-- FILE: 01-new-project/003_seed_location_rooms.sql
-- =====================================================================================
begin;
-- =====================================================================
-- Center Management System  |  003_seed_location_rooms.sql
-- One location, 3 rooms, open 7 days a week.
-- Rename the location / rooms from the dashboard whenever you like.
-- =====================================================================
insert into core.locations (name) values ('المركز');

insert into core.rooms (location_id, name)
select l.id, r.name
from core.locations l,
     (values ('غرفة 1'), ('غرفة 2'), ('غرفة 3')) as r(name)
where l.name = 'المركز';
commit;

-- =====================================================================================
-- FILE: 01-new-project/004_functions.sql
-- =====================================================================================
begin;
-- =====================================================================
-- Center Management System  |  004_functions.sql   (Phase 3: business logic)
-- All sensitive operations run INSIDE the database, in one transaction each.
-- n8n and the dashboard only call these functions (supabase.schema('booking').rpc(...)).
-- Errors are raised as 'CODE' or 'CODE: details' so n8n can branch on them.
-- Business rules implemented:
--   * cancel >= 24h before the session: no violation
--   * cancel < 24h before (confirmed booking), or no-show: violation + 7-day ban from ALL therapists
--   * an admin can waive a violation (reason required) or book a banned beneficiary (reason required)
--   * session price = hourly price x hours, frozen when attendance is recorded
--   * reschedule: if the new slot is free the booking just moves (no violation), but not within 2 hours of the session
-- =====================================================================
set search_path = public, extensions;

-- ---------------------------------------------------------------------
-- 0) Helpers
-- ---------------------------------------------------------------------
create or replace function util.center_tz() returns text
language sql immutable as $$ select 'Africa/Cairo'::text $$;

create or replace function util.require_admin() returns uuid
language plpgsql stable as $$
declare v uuid;
begin
  v := util.current_admin_id();
  if v is null then raise exception 'ADMIN_REQUIRED'; end if;
  return v;
end $$;

-- the reason is picked up by the audit trigger (transaction-local)
create or replace function util.set_reason(p text) returns void
language sql as $$ select set_config('app.reason', coalesce(p, ''), true) $$;

-- ---------------------------------------------------------------------
-- 1) Beneficiaries: identify / register
-- ---------------------------------------------------------------------
-- Look up by phone and/or name. One phone can return several people (parent with 2 kids, spouses).
create or replace function core.find_beneficiaries(p_phone text default null, p_name text default null)
returns table (beneficiary_id uuid, full_name text, age smallint, is_minor boolean)
language sql stable as $$
  select distinct b.id, b.full_name, b.age, (b.age < 18)
  from core.beneficiaries b
  left join core.beneficiary_phones p on p.beneficiary_id = b.id
  where b.is_active and b.merged_into is null
    and (p_phone is null or p.phone = p_phone)
    and (p_name  is null or b.name_normalized = util.normalize_ar(p_name))
    and (p_phone is not null or p_name is not null)
$$;

create or replace function core.register_beneficiary(
  p_phone text, p_full_name text, p_age int, p_is_married boolean, p_guardian_name text default null)
returns uuid language plpgsql as $$
declare v_id uuid;
begin
  insert into core.beneficiaries (full_name, age, is_married, guardian_name)
  values (btrim(p_full_name), p_age, p_is_married, p_guardian_name)
  returning id into v_id;

  insert into core.beneficiary_phones (beneficiary_id, phone, owner, is_primary)
  values (v_id, p_phone, case when p_age < 18 then 'guardian' else 'self' end::core.phone_owner_t, true);
  return v_id;
end $$;

-- Attach a new phone to an existing person (after the bot confirmed name + age)
create or replace function core.link_phone(p_beneficiary uuid, p_phone text, p_owner core.phone_owner_t default 'self')
returns void language sql as $$
  insert into core.beneficiary_phones (beneficiary_id, phone, owner)
  values (p_beneficiary, p_phone, p_owner)
  on conflict (beneficiary_id, phone) do nothing
$$;

-- ---------------------------------------------------------------------
-- 2) Matching therapists for a new beneficiary
-- ---------------------------------------------------------------------
create or replace function core.find_matching_therapists(
  p_age int, p_is_married boolean, p_session_type core.session_type_t,
  p_specialty core.specialty_t default 'counseling')
returns table (therapist_id uuid, full_name text, specialty core.specialty_t, hourly_price numeric)
language sql stable as $$
  select t.id, t.full_name, t.specialty,
         core.hourly_price_on(t.id, p_session_type, (now() at time zone util.center_tz())::date)
  from core.therapists t
  where t.is_active
    and t.specialty = p_specialty
    and ((p_session_type = 'individual' and t.accepts_individual)
      or (p_session_type = 'couple'     and t.accepts_couple))
    and (t.min_age is null or p_age >= t.min_age)
    and (t.max_age is null or p_age <= t.max_age)
    and (not t.married_only or coalesce(p_is_married, false))
    and core.hourly_price_on(t.id, p_session_type, (now() at time zone util.center_tz())::date) is not null
  order by t.full_name
$$;

-- ---------------------------------------------------------------------
-- 3) Slots and rooms
-- ---------------------------------------------------------------------
-- A booking blocks its slot if confirmed/attended, or held and the hold has not expired
create or replace function booking.blocks_slot(p_status booking.booking_status_t, p_hold timestamptz)
returns boolean language sql stable as $$
  select p_status in ('confirmed', 'attended') or (p_status = 'held' and p_hold > now())
$$;

-- Returns the location id if [start, end) is fully inside one of the therapist's availability windows
create or replace function booking.within_availability(p_therapist uuid, p_start timestamptz, p_end timestamptz)
returns uuid language sql stable as $$
  with l as (select (p_start at time zone util.center_tz()) as s, (p_end at time zone util.center_tz()) as e)
  select a.location_id
  from core.availability a, l
  where a.therapist_id = p_therapist and a.is_active
    and l.s::date = l.e::date
    and (
         (a.kind = 'weekly' and a.weekday = extract(dow from l.s)::int
            and not exists (select 1 from core.availability x
                            where x.therapist_id = p_therapist and x.is_active
                              and x.kind = 'exception_off' and x.on_date = l.s::date))
      or (a.kind = 'exception_open' and a.on_date = l.s::date)
    )
    and l.s::time >= a.start_time and l.e::time <= a.end_time
  limit 1
$$;

create or replace function booking.pick_room(p_location uuid, p_start timestamptz, p_end timestamptz)
returns uuid language sql stable as $$
  select r.id
  from core.rooms r
  where r.location_id = p_location and r.is_active
    and not exists (select 1 from booking.bookings b
                    where b.room_id = r.id and booking.blocks_slot(b.status, b.hold_expires_at)
                      and tstzrange(b.starts_at, b.ends_at) && tstzrange(p_start, p_end))
  order by r.name
  limit 1
$$;

-- Free slots for one therapist: inside availability, not already booked, and at least one room free
create or replace function booking.available_slots(
  p_therapist uuid, p_from date, p_to date, p_duration_minutes int default 60, p_step_minutes int default 30)
returns table (slot_start timestamptz, slot_end timestamptz, location_id uuid, free_rooms int)
language sql stable as $$
  with days as (
    select d::date as day from generate_series(p_from, p_to, interval '1 day') d
  ),
  windows as (
    select d.day, a.location_id, a.start_time, a.end_time
    from days d
    join core.availability a
      on a.therapist_id = p_therapist and a.is_active and a.kind = 'weekly'
     and a.weekday = extract(dow from d.day)::int
    where not exists (select 1 from core.availability x
                      where x.therapist_id = p_therapist and x.is_active
                        and x.kind = 'exception_off' and x.on_date = d.day)
    union all
    select a.on_date, a.location_id, a.start_time, a.end_time
    from core.availability a
    where a.therapist_id = p_therapist and a.is_active and a.kind = 'exception_open'
      and a.on_date between p_from and p_to
  ),
  cand as (
    select w.location_id as loc,
           ((w.day + w.start_time + make_interval(mins => m)) at time zone util.center_tz()) as s
    from windows w
    cross join lateral generate_series(
         0, (extract(epoch from (w.end_time - w.start_time)) / 60)::int - p_duration_minutes, p_step_minutes) m
  ),
  slots as (
    select loc, s as st, s + make_interval(mins => p_duration_minutes) as en from cand
  )
  select s.st, s.en, s.loc, fr.free
  from slots s
  cross join lateral (
    select count(*)::int as free
    from core.rooms r
    where r.location_id = s.loc and r.is_active
      and not exists (select 1 from booking.bookings b
                      where b.room_id = r.id and booking.blocks_slot(b.status, b.hold_expires_at)
                        and tstzrange(b.starts_at, b.ends_at) && tstzrange(s.st, s.en))
  ) fr
  where s.st > now()
    and fr.free > 0
    and not exists (select 1 from booking.bookings b
                    where b.therapist_id = p_therapist and booking.blocks_slot(b.status, b.hold_expires_at)
                      and tstzrange(b.starts_at, b.ends_at) && tstzrange(s.st, s.en))
  order by s.st
$$;

-- ---------------------------------------------------------------------
-- 4) Booking lifecycle
-- ---------------------------------------------------------------------
create or replace function booking.expire_holds() returns int
language plpgsql as $$
declare n int;
begin
  update booking.bookings set status = 'expired'
   where status = 'held' and hold_expires_at <= now();
  get diagnostics n = row_count;
  return n;
end $$;

-- Latest active ban end, or null
create or replace function booking.ban_until(p_beneficiary uuid) returns timestamptz
language sql stable as $$
  select max(ban_until) from booking.violations
  where beneficiary_id = p_beneficiary and waived_at is null and ban_until > now()
$$;

-- Creates a 30-minute HOLD. The room is picked automatically.
create or replace function booking.create_booking(
  p_beneficiary uuid, p_therapist uuid, p_session_type core.session_type_t,
  p_starts_at timestamptz, p_duration_minutes int,
  p_source text default 'whatsapp', p_override_reason text default null)
returns uuid language plpgsql as $$
declare
  b core.beneficiaries%rowtype;
  t core.therapists%rowtype;
  v_end timestamptz; v_loc uuid; v_room uuid; v_id uuid;
begin
  perform booking.expire_holds();

  select * into b from core.beneficiaries where id = p_beneficiary and is_active;
  if not found then raise exception 'BENEFICIARY_NOT_FOUND'; end if;
  select * into t from core.therapists where id = p_therapist and is_active;
  if not found then raise exception 'THERAPIST_NOT_ACTIVE'; end if;
  if p_starts_at <= now() then raise exception 'SLOT_IN_PAST'; end if;

  if (t.min_age is not null and b.age < t.min_age) or (t.max_age is not null and b.age > t.max_age) then
    raise exception 'AGE_NOT_ACCEPTED: % does not accept age %', t.full_name, b.age;
  end if;
  if t.married_only and not coalesce(b.is_married, false) then
    raise exception 'MARRIED_ONLY: % accepts married beneficiaries only', t.full_name;
  end if;

  if booking.is_banned(p_beneficiary) then
    if p_override_reason is null or btrim(p_override_reason) = '' then
      raise exception 'BENEFICIARY_BANNED: until %', booking.ban_until(p_beneficiary);
    end if;
    perform util.require_admin();
    perform util.set_reason('ban override: ' || p_override_reason);
  end if;

  v_end := p_starts_at + make_interval(mins => p_duration_minutes);
  v_loc := booking.within_availability(p_therapist, p_starts_at, v_end);
  if v_loc is null then raise exception 'OUTSIDE_AVAILABILITY'; end if;
  if core.hourly_price_on(p_therapist, p_session_type,
                          (p_starts_at at time zone util.center_tz())::date) is null then
    raise exception 'NO_PRICE_SET';
  end if;
  v_room := booking.pick_room(v_loc, p_starts_at, v_end);
  if v_room is null then raise exception 'NO_FREE_ROOM'; end if;

  begin
    insert into booking.bookings (beneficiary_id, therapist_id, room_id, session_type, starts_at,
                                  duration_minutes, status, hold_expires_at, source, created_by)
    values (p_beneficiary, p_therapist, v_room, p_session_type, p_starts_at,
            p_duration_minutes, 'held', now() + interval '30 minutes', p_source, util.current_admin_id())
    returning id into v_id;
  exception when exclusion_violation then
    raise exception 'SLOT_TAKEN';
  end;

  perform util.set_reason('');
  return v_id;
end $$;

create or replace function booking.confirm_booking(p_booking uuid) returns void
language plpgsql as $$
declare b booking.bookings%rowtype;
begin
  select * into b from booking.bookings where id = p_booking for update;
  if not found then raise exception 'BOOKING_NOT_FOUND'; end if;
  if b.status = 'confirmed' then return; end if;                       -- idempotent
  if b.status <> 'held' or b.hold_expires_at <= now() then raise exception 'HOLD_EXPIRED_OR_INVALID'; end if;

  update booking.bookings set status = 'confirmed', hold_expires_at = null where id = p_booking;

  update booking.waiting_list set status = 'booked'
   where beneficiary_id = b.beneficiary_id and therapist_id = b.therapist_id
     and session_type = b.session_type and status in ('waiting', 'offered');
end $$;

-- p_by: 'beneficiary' (applies the late-cancel rule) or 'admin' (never creates a violation)
create or replace function booking.cancel_booking(p_booking uuid, p_by text, p_reason text default null)
returns jsonb language plpgsql as $$
declare b booking.bookings%rowtype; v_late boolean; v_ban timestamptz;
begin
  if p_by not in ('beneficiary', 'admin') then raise exception 'INVALID_CANCEL_SOURCE'; end if;
  if p_by = 'admin' then perform util.require_admin(); end if;

  select * into b from booking.bookings where id = p_booking for update;
  if not found then raise exception 'BOOKING_NOT_FOUND'; end if;
  if b.status in ('cancelled', 'cancelled_by_therapist', 'expired') then
    return jsonb_build_object('already_cancelled', true);              -- idempotent
  end if;
  if b.status not in ('held', 'confirmed') then raise exception 'CANNOT_CANCEL_STATUS: %', b.status; end if;
  if b.starts_at <= now() then raise exception 'SESSION_ALREADY_STARTED'; end if;

  v_late := (b.starts_at - now()) < interval '24 hours';
  update booking.bookings
     set status = 'cancelled', cancelled_at = now(), cancelled_by = p_by,
         cancel_reason = p_reason, is_late_cancel = v_late, hold_expires_at = null
   where id = p_booking;

  if p_by = 'beneficiary' and v_late and b.status = 'confirmed' then
    insert into booking.violations (beneficiary_id, booking_id, kind)
    values (b.beneficiary_id, b.id, 'late_cancel')
    returning ban_until into v_ban;
  end if;
  return jsonb_build_object('late', v_late, 'banned_until', v_ban);
end $$;

create or replace function booking.waive_violation(p_violation uuid, p_reason text) returns void
language plpgsql as $$
declare v_admin uuid;
begin
  v_admin := util.require_admin();
  if p_reason is null or btrim(p_reason) = '' then raise exception 'REASON_REQUIRED'; end if;
  perform util.set_reason('waive violation: ' || p_reason);
  update booking.violations
     set waived_by = v_admin, waived_at = now(), waive_reason = p_reason
   where id = p_violation and waived_at is null;
  if not found then raise exception 'VIOLATION_NOT_FOUND_OR_ALREADY_WAIVED'; end if;
  perform util.set_reason('');
end $$;

-- ---------------------------------------------------------------------
-- 5) Attendance (admin on site)
-- ---------------------------------------------------------------------
create or replace function booking.record_attendance(p_booking uuid, p_attended boolean)
returns jsonb language plpgsql as $$
declare b booking.bookings%rowtype; v_admin uuid; v_price numeric; v_due numeric;
begin
  v_admin := util.require_admin();
  select * into b from booking.bookings where id = p_booking for update;
  if not found then raise exception 'BOOKING_NOT_FOUND'; end if;
  if b.status <> 'confirmed' then raise exception 'INVALID_STATUS_FOR_ATTENDANCE: %', b.status; end if;

  if p_attended then
    v_price := core.hourly_price_on(b.therapist_id, b.session_type,
                                    (b.starts_at at time zone util.center_tz())::date);
    if v_price is null then raise exception 'NO_PRICE_SET'; end if;
    v_due := round(v_price * b.duration_minutes / 60.0, 2);
    update booking.bookings
       set status = 'attended', hourly_price_snapshot = v_price, amount_due = v_due,
           attended_marked_by = v_admin, attended_marked_at = now()
     where id = p_booking;
    return jsonb_build_object('status', 'attended', 'hourly_price', v_price, 'amount_due', v_due);
  end if;

  update booking.bookings
     set status = 'no_show', attended_marked_by = v_admin, attended_marked_at = now()
   where id = p_booking;
  insert into booking.violations (beneficiary_id, booking_id, kind)
  values (b.beneficiary_id, p_booking, 'no_show')
  on conflict (booking_id) do update
     set kind = 'no_show', occurred_at = now(), ban_until = now() + interval '7 days',
         waived_by = null, waived_at = null, waive_reason = null;
  return jsonb_build_object('status', 'no_show', 'banned_until', now() + interval '7 days');
end $$;

-- Fix a wrong click. p_to: 'confirmed' (undo) | 'attended' | 'no_show'. Reason is required.
create or replace function booking.correct_attendance(p_booking uuid, p_to text, p_reason text)
returns jsonb language plpgsql as $$
declare b booking.bookings%rowtype; v_admin uuid; v_result jsonb;
begin
  v_admin := util.require_admin();
  if p_reason is null or btrim(p_reason) = '' then raise exception 'REASON_REQUIRED'; end if;
  if p_to not in ('confirmed', 'attended', 'no_show') then raise exception 'INVALID_TARGET_STATUS'; end if;

  select * into b from booking.bookings where id = p_booking for update;
  if not found then raise exception 'BOOKING_NOT_FOUND'; end if;
  if b.status not in ('confirmed', 'attended', 'no_show') then
    raise exception 'INVALID_STATUS_FOR_CORRECTION: %', b.status;
  end if;
  if exists (select 1 from finance.payments where booking_id = p_booking and voided_at is null)
     or exists (select 1 from finance.donation_allocations where booking_id = p_booking and voided_at is null) then
    raise exception 'VOID_PAYMENTS_FIRST';
  end if;

  perform util.set_reason('attendance correction: ' || p_reason);
  update booking.bookings
     set status = 'confirmed', amount_due = null, hourly_price_snapshot = null,
         attended_marked_by = null, attended_marked_at = null
   where id = p_booking;
  update booking.violations
     set waived_by = v_admin, waived_at = now(), waive_reason = 'attendance corrected: ' || p_reason
   where booking_id = p_booking and waived_at is null;

  if p_to = 'confirmed' then
    v_result := jsonb_build_object('status', 'confirmed');
  else
    v_result := booking.record_attendance(p_booking, p_to = 'attended');
  end if;
  perform util.set_reason('');
  return v_result;
end $$;

-- ---------------------------------------------------------------------
-- 6) Therapist apologizes: cancel his sessions in a time range, return who to message
-- ---------------------------------------------------------------------
create or replace function booking.therapist_cancel(
  p_therapist uuid, p_from timestamptz, p_to timestamptz, p_reason text default null)
returns table (affected_booking uuid, affected_beneficiary uuid, session_start timestamptz,
               therapist_name text, wa_phone text)
language plpgsql as $$
begin
  perform util.require_admin();
  perform util.set_reason('therapist unavailable: ' || coalesce(p_reason, ''));
  return query
    with upd as (
      update booking.bookings bk
         set status = 'cancelled_by_therapist', cancelled_at = now(), cancelled_by = 'therapist',
             cancel_reason = p_reason, hold_expires_at = null
       where bk.therapist_id = p_therapist and bk.status in ('held', 'confirmed')
         and bk.starts_at >= p_from and bk.starts_at < p_to
      returning bk.id, bk.beneficiary_id, bk.starts_at
    )
    select u.id, u.beneficiary_id, u.starts_at, th.full_name,
           (select ph.phone from core.beneficiary_phones ph
             where ph.beneficiary_id = u.beneficiary_id
             order by ph.is_primary desc, ph.created_at limit 1)
    from upd u join core.therapists th on th.id = p_therapist;
  perform util.set_reason('');
end $$;

-- Dashboard list: "affected by a therapist apology" + whether they have booked again since
create view booking.v_affected_by_therapist with (security_invoker = true) as
select b.id as booking_id, b.beneficiary_id, be.full_name as beneficiary_name,
       b.therapist_id, t.full_name as therapist_name, b.starts_at as original_start, b.cancelled_at,
       exists (select 1 from booking.bookings n
               where n.beneficiary_id = b.beneficiary_id and n.id <> b.id
                 and n.created_at > b.cancelled_at
                 and n.status in ('held', 'confirmed', 'attended')) as rebooked
from booking.bookings b
join core.beneficiaries be on be.id = b.beneficiary_id
join core.therapists t on t.id = b.therapist_id
where b.status = 'cancelled_by_therapist';

-- ---------------------------------------------------------------------
-- 7) Waiting list + weekly check-in
-- ---------------------------------------------------------------------
create or replace function booking.join_waiting_list(
  p_beneficiary uuid, p_therapist uuid, p_session_type core.session_type_t)
returns uuid language plpgsql as $$
declare v_kind booking.waiting_kind_t; v_id uuid;
begin
  v_kind := (case when exists (select 1 from booking.bookings
                               where beneficiary_id = p_beneficiary and status = 'attended')
                  then 'returning' else 'new' end)::booking.waiting_kind_t;
  insert into booking.waiting_list (beneficiary_id, therapist_id, session_type, kind)
  values (p_beneficiary, p_therapist, p_session_type, v_kind)
  on conflict (beneficiary_id, therapist_id, session_type) where status in ('waiting', 'offered')
  do nothing
  returning id into v_id;

  if v_id is null then                                                  -- already waiting: idempotent
    select id into v_id from booking.waiting_list
     where beneficiary_id = p_beneficiary and therapist_id = p_therapist
       and session_type = p_session_type and status in ('waiting', 'offered') limit 1;
  end if;
  return v_id;
end $$;

-- What the therapist sees: first name + age + type only. Returning beneficiaries first, then oldest first.
create or replace function booking.waiting_candidates(p_therapist uuid)
returns table (waiting_id uuid, first_name text, age smallint,
               wanted_type core.session_type_t, kind booking.waiting_kind_t, waiting_since timestamptz)
language sql stable as $$
  select w.id, split_part(b.full_name, ' ', 1), b.age, w.session_type, w.kind, w.created_at
  from booking.waiting_list w
  join core.beneficiaries b on b.id = w.beneficiary_id
  where w.therapist_id = p_therapist and w.status = 'waiting'
  order by (w.kind = 'returning') desc, w.created_at
$$;

create or replace function booking.offer_from_waiting(p_waiting_ids uuid[], p_checkin uuid default null)
returns int language plpgsql as $$
declare n int;
begin
  update booking.waiting_list
     set status = 'offered', offered_at = now(), checkin_id = p_checkin
   where id = any (p_waiting_ids) and status = 'waiting';
  get diagnostics n = row_count;
  return n;
end $$;

create or replace function booking.start_weekly_checkin(p_therapist uuid, p_week_start date)
returns uuid language plpgsql as $$
declare v_id uuid;
begin
  insert into booking.weekly_checkins (therapist_id, week_start, status, asked_at, reply_deadline)
  values (p_therapist, p_week_start, 'pending', now(), now() + interval '48 hours')
  on conflict (therapist_id, week_start) do nothing
  returning id into v_id;
  if v_id is null then
    select id into v_id from booking.weekly_checkins
     where therapist_id = p_therapist and week_start = p_week_start;
  end if;
  return v_id;
end $$;

create or replace function booking.record_checkin_reply(
  p_checkin uuid, p_working boolean, p_wants_new boolean default null)
returns void language sql as $$
  update booking.weekly_checkins
     set status = (case when p_working then 'working' else 'not_working' end)::booking.checkin_status_t,
         replied_at = now(),
         wants_new_beneficiaries = case when p_working then p_wants_new end
   where id = p_checkin and status in ('pending', 'no_reply')
$$;

create or replace function booking.close_overdue_checkins() returns int
language plpgsql as $$
declare n int;
begin
  update booking.weekly_checkins set status = 'no_reply'
   where status = 'pending' and reply_deadline < now();
  get diagnostics n = row_count;
  return n;
end $$;

-- ---------------------------------------------------------------------
-- 8) Money (admin on site). The account is chosen from the method: cash -> cash box, transfer -> bank.
-- ---------------------------------------------------------------------
create or replace function finance.account_for(p_method finance.pay_method_t) returns uuid
language sql stable as $$
  select id from finance.accounts
  where is_active and type = (case when p_method = 'cash' then 'cash' else 'bank' end)::finance.account_type_t
  order by created_at limit 1
$$;

create or replace function finance.record_payment(
  p_booking uuid, p_amount numeric, p_method finance.pay_method_t,
  p_proof_path text default null, p_note text default null)
returns uuid language plpgsql as $$
declare v_admin uuid; v_id uuid;
begin
  v_admin := util.require_admin();
  insert into finance.payments (booking_id, amount, method, account_id, received_by, proof_file_path, note)
  values (p_booking, p_amount, p_method, finance.account_for(p_method), v_admin, p_proof_path, p_note)
  returning id into v_id;
  return v_id;
end $$;

create or replace function finance.record_donation(
  p_amount numeric, p_method finance.pay_method_t, p_donor text default null,
  p_proof_path text default null, p_note text default null)
returns uuid language plpgsql as $$
declare v_admin uuid; v_id uuid;
begin
  v_admin := util.require_admin();
  insert into finance.donations (amount, donor_name, method, account_id, received_by, proof_file_path, note)
  values (p_amount, p_donor, p_method, finance.account_for(p_method), v_admin, p_proof_path, p_note)
  returning id into v_id;
  return v_id;
end $$;

create or replace function finance.allocate_donation(p_donation uuid, p_booking uuid, p_amount numeric)
returns uuid language plpgsql as $$
declare v_admin uuid; v_id uuid;
begin
  v_admin := util.require_admin();
  insert into finance.donation_allocations (donation_id, booking_id, amount, allocated_by)
  values (p_donation, p_booking, p_amount, v_admin)
  returning id into v_id;
  return v_id;
end $$;

create or replace function finance.record_expense(
  p_category text, p_amount numeric, p_method finance.pay_method_t,
  p_description text default null, p_receipt_path text default null, p_spent_on date default current_date)
returns uuid language plpgsql as $$
declare v_admin uuid; v_id uuid;
begin
  v_admin := util.require_admin();
  insert into finance.expenses (category, amount, spent_on, method, account_id, paid_by, description, receipt_file_path)
  values (p_category, p_amount, p_spent_on, p_method, finance.account_for(p_method), v_admin, p_description, p_receipt_path)
  returning id into v_id;
  return v_id;
end $$;

create or replace function finance.record_transfer(
  p_from_account uuid, p_to_account uuid, p_amount numeric, p_note text default null)
returns uuid language plpgsql as $$
declare v_admin uuid; v_id uuid;
begin
  v_admin := util.require_admin();
  insert into finance.account_transfers (from_account, to_account, amount, by_admin, note)
  values (p_from_account, p_to_account, p_amount, v_admin, p_note)
  returning id into v_id;
  return v_id;
end $$;

-- Financial records are never deleted: they are voided with a reason
-- p_kind: payment | allocation | donation | expense | transfer
create or replace function finance.void_record(p_kind text, p_id uuid, p_reason text) returns void
language plpgsql as $$
declare v_admin uuid;
begin
  v_admin := util.require_admin();
  if p_reason is null or btrim(p_reason) = '' then raise exception 'REASON_REQUIRED'; end if;
  perform util.set_reason('void ' || p_kind || ': ' || p_reason);

  if p_kind = 'payment' then
    update finance.payments set voided_at = now(), voided_by = v_admin, void_reason = p_reason
     where id = p_id and voided_at is null;
  elsif p_kind = 'allocation' then
    update finance.donation_allocations set voided_at = now(), voided_by = v_admin, void_reason = p_reason
     where id = p_id and voided_at is null;
  elsif p_kind = 'donation' then
    update finance.donations set voided_at = now(), voided_by = v_admin, void_reason = p_reason
     where id = p_id and voided_at is null;
  elsif p_kind = 'expense' then
    update finance.expenses set voided_at = now(), voided_by = v_admin, void_reason = p_reason
     where id = p_id and voided_at is null;
  elsif p_kind = 'transfer' then
    update finance.account_transfers set voided_at = now(), voided_by = v_admin, void_reason = p_reason
     where id = p_id and voided_at is null;
  else
    raise exception 'INVALID_KIND';
  end if;

  if not found then raise exception 'NOT_FOUND_OR_ALREADY_VOIDED'; end if;
  perform util.set_reason('');
end $$;

-- ---------------------------------------------------------------------
-- 4b) Reschedule: if the new slot is available, the booking simply moves (no violation).
--     Not allowed within 2 hours of the session start (TOO_LATE_TO_RESCHEDULE).
--     Works in place (same booking id). Optional: new duration, new therapist.
-- ---------------------------------------------------------------------
create or replace function booking.reschedule_booking(
  p_booking uuid, p_new_starts_at timestamptz,
  p_new_duration_minutes int default null, p_new_therapist uuid default null)
returns jsonb language plpgsql as $$
declare
  b   booking.bookings%rowtype;
  ben core.beneficiaries%rowtype;
  t   core.therapists%rowtype;
  v_ther uuid; v_dur int; v_end timestamptz; v_loc uuid; v_room uuid;
begin
  perform booking.expire_holds();

  select * into b from booking.bookings where id = p_booking for update;
  if not found then raise exception 'BOOKING_NOT_FOUND'; end if;
  if b.status <> 'confirmed' then raise exception 'INVALID_STATUS_FOR_RESCHEDULE: %', b.status; end if;
  if b.starts_at <= now() then raise exception 'SESSION_ALREADY_STARTED'; end if;
  if b.starts_at - now() < interval '2 hours' then raise exception 'TOO_LATE_TO_RESCHEDULE'; end if;   -- not within 2 hours of the session
  if p_new_starts_at <= now() then raise exception 'SLOT_IN_PAST'; end if;

  v_ther := coalesce(p_new_therapist, b.therapist_id);
  v_dur  := coalesce(p_new_duration_minutes, b.duration_minutes);
  v_end  := p_new_starts_at + make_interval(mins => v_dur);

  select * into ben from core.beneficiaries where id = b.beneficiary_id;
  select * into t from core.therapists where id = v_ther and is_active;
  if not found then raise exception 'THERAPIST_NOT_ACTIVE'; end if;
  if (b.session_type = 'individual' and not t.accepts_individual)
     or (b.session_type = 'couple' and not t.accepts_couple) then
    raise exception 'THERAPIST_DOES_NOT_ACCEPT_TYPE: %', t.full_name;
  end if;
  if (t.min_age is not null and ben.age < t.min_age) or (t.max_age is not null and ben.age > t.max_age) then
    raise exception 'AGE_NOT_ACCEPTED: % does not accept age %', t.full_name, ben.age;
  end if;
  if t.married_only and not coalesce(ben.is_married, false) then
    raise exception 'MARRIED_ONLY: % accepts married beneficiaries only', t.full_name;
  end if;

  v_loc := booking.within_availability(v_ther, p_new_starts_at, v_end);
  if v_loc is null then raise exception 'OUTSIDE_AVAILABILITY'; end if;
  if core.hourly_price_on(v_ther, b.session_type,
                          (p_new_starts_at at time zone util.center_tz())::date) is null then
    raise exception 'NO_PRICE_SET';
  end if;

  -- first free room, ignoring this booking itself (so a 30-minute shift keeps working)
  select r.id into v_room
  from core.rooms r
  where r.location_id = v_loc and r.is_active
    and not exists (select 1 from booking.bookings x
                    where x.room_id = r.id and x.id <> p_booking
                      and booking.blocks_slot(x.status, x.hold_expires_at)
                      and tstzrange(x.starts_at, x.ends_at) && tstzrange(p_new_starts_at, v_end))
  order by r.name limit 1;
  if v_room is null then raise exception 'NO_FREE_ROOM'; end if;

  perform util.set_reason('reschedule');
  begin
    update booking.bookings
       set starts_at = p_new_starts_at, duration_minutes = v_dur,
           therapist_id = v_ther, room_id = v_room
     where id = p_booking;
  exception when exclusion_violation then
    raise exception 'SLOT_TAKEN';
  end;
  perform util.set_reason('');

  return jsonb_build_object('booking_id', p_booking, 'old_start', b.starts_at,
                            'new_start', p_new_starts_at, 'room_id', v_room);
end $$;

-- ---------------------------------------------------------------------
-- 9) Who may call what (anonymous visitors: nobody)
-- ---------------------------------------------------------------------
revoke all on all functions in schema core, booking, finance from public;
grant execute on all functions in schema core, booking, finance to authenticated, service_role;
commit;

-- =====================================================================================
-- FILE: 01-new-project/005_views_dashboard.sql
-- =====================================================================================
begin;
-- =====================================================================
-- Center Management System  |  005_views_dashboard.sql
-- One flat view the dashboard reads for "today" and the bookings list.
-- session_date is the date in Cairo time, so "today" is always the Cairo day.
-- =====================================================================
create or replace view booking.v_sessions with (security_invoker = true) as
select b.id                     as booking_id,
       (b.starts_at at time zone 'Africa/Cairo')::date as session_date,
       b.starts_at, b.ends_at, b.duration_minutes, b.status, b.session_type,
       b.beneficiary_id, be.full_name as beneficiary_name, be.age as beneficiary_age,
       b.therapist_id,   t.full_name  as therapist_name,
       r.name                   as room_name,
       b.hourly_price_snapshot, b.amount_due,
       coalesce(p.paid, 0)      as paid,
       coalesce(d.funded, 0)    as funded,
       case when b.amount_due is null then null
            else b.amount_due - coalesce(p.paid, 0) - coalesce(d.funded, 0) end as remaining
from booking.bookings b
join core.beneficiaries be on be.id = b.beneficiary_id
join core.therapists    t  on t.id  = b.therapist_id
join core.rooms         r  on r.id  = b.room_id
left join (select booking_id, sum(amount) as paid from finance.payments
           where voided_at is null group by booking_id) p on p.booking_id = b.id
left join (select booking_id, sum(amount) as funded from finance.donation_allocations
           where voided_at is null group by booking_id) d on d.booking_id = b.id;

grant select on booking.v_sessions to authenticated, service_role;
commit;

-- =====================================================================================
-- FILE: 01-new-project/006_views_screens.sql
-- =====================================================================================
begin;
-- =====================================================================
-- Center Management System  |  006_views_screens.sql
-- Flat views for the beneficiaries screen and the waiting-list screen.
-- =====================================================================
create or replace view core.v_beneficiaries with (security_invoker = true) as
select b.id, b.full_name, b.name_normalized, b.age, b.is_married, b.guardian_name, b.notes, b.is_active,
       coalesce((select string_agg(p.phone, ' ' order by p.is_primary desc, p.created_at)
                 from core.beneficiary_phones p where p.beneficiary_id = b.id), '') as phones_text,
       booking.ban_until(b.id) as banned_until,
       (select count(*) from booking.bookings x
         where x.beneficiary_id = b.id and x.status = 'attended') as sessions_attended
from core.beneficiaries b
where b.merged_into is null;

create or replace view booking.v_waiting with (security_invoker = true) as
select w.id as waiting_id, w.status, w.kind, w.session_type, w.created_at,
       w.therapist_id, t.full_name as therapist_name,
       w.beneficiary_id, be.full_name as beneficiary_name, be.age as beneficiary_age
from booking.waiting_list w
join core.therapists t     on t.id  = w.therapist_id
join core.beneficiaries be on be.id = w.beneficiary_id
where w.status in ('waiting', 'offered');

grant select on core.v_beneficiaries, booking.v_waiting to authenticated, service_role;
commit;

-- =====================================================================================
-- FILE: 01-new-project/007_finance_reports.sql
-- =====================================================================================
begin;
-- =====================================================================
-- Center Management System  |  007_finance_reports.sql
-- Movements list, donations list, report summary, audit view, and merging duplicate beneficiaries.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1) Every money movement in one list (payments, donations, expenses, transfers, allocations)
-- ---------------------------------------------------------------------
create or replace view finance.v_movements with (security_invoker = true) as
select m.*, (m.happened_at at time zone 'Africa/Cairo')::date as happened_date
from (
  select 'payment'::text as kind, p.id, p.received_at as happened_at, p.amount, 1 as direction,
         a.name::text as account_name, ad.full_name::text as by_name,
         ('دفع جلسة: ' || be.full_name)::text as label,
         p.proof_file_path::text as proof, p.voided_at, p.void_reason::text as void_reason
  from finance.payments p
  join finance.accounts a on a.id = p.account_id
  join core.admins ad on ad.id = p.received_by
  join booking.bookings b on b.id = p.booking_id
  join core.beneficiaries be on be.id = b.beneficiary_id
  union all
  select 'donation', d.id, d.received_at, d.amount, 1, a.name, ad.full_name,
         'تبرع' || coalesce(' من ' || d.donor_name, ''), d.proof_file_path, d.voided_at, d.void_reason
  from finance.donations d
  join finance.accounts a on a.id = d.account_id
  join core.admins ad on ad.id = d.received_by
  union all
  select 'expense', e.id, (e.spent_on::timestamp at time zone 'Africa/Cairo'), e.amount, -1, a.name, ad.full_name,
         'مصروف: ' || e.category || coalesce(' - ' || e.description, ''), e.receipt_file_path, e.voided_at, e.void_reason
  from finance.expenses e
  join finance.accounts a on a.id = e.account_id
  join core.admins ad on ad.id = e.paid_by
  union all
  select 'transfer', t.id, t.transferred_at, t.amount, 0, fa.name || ' إلى ' || ta.name, ad.full_name,
         'تحويل بين الحسابات' || coalesce(': ' || t.note, ''), null, t.voided_at, t.void_reason
  from finance.account_transfers t
  join finance.accounts fa on fa.id = t.from_account
  join finance.accounts ta on ta.id = t.to_account
  join core.admins ad on ad.id = t.by_admin
  union all
  select 'allocation', al.id, al.allocated_at, al.amount, 0, null, ad.full_name,
         'تخصيص تبرع لجلسة ' || be.full_name, null, al.voided_at, al.void_reason
  from finance.donation_allocations al
  join core.admins ad on ad.id = al.allocated_by
  join booking.bookings b on b.id = al.booking_id
  join core.beneficiaries be on be.id = b.beneficiary_id
) m;

create or replace view finance.v_donations with (security_invoker = true) as
select d.id as donation_id, d.amount, d.donor_name, d.method::text as method, d.received_at, d.note,
       coalesce(a.used, 0) as allocated, d.amount - coalesce(a.used, 0) as remaining
from finance.donations d
left join (select donation_id, sum(amount) as used from finance.donation_allocations
           where voided_at is null group by donation_id) a on a.donation_id = d.id
where d.voided_at is null;

-- ---------------------------------------------------------------------
-- 2) Report for a date range (Cairo dates). Keeps the three numbers apart:
--    session value due / paid by the beneficiary / funded by donations.
-- ---------------------------------------------------------------------
create or replace function finance.report_summary(p_from date, p_to date) returns jsonb
language sql stable as $$
  with pays as (select * from finance.payments where voided_at is null
                  and (received_at at time zone 'Africa/Cairo')::date between p_from and p_to),
       dons as (select * from finance.donations where voided_at is null
                  and (received_at at time zone 'Africa/Cairo')::date between p_from and p_to),
       alcs as (select * from finance.donation_allocations where voided_at is null
                  and (allocated_at at time zone 'Africa/Cairo')::date between p_from and p_to),
       exps as (select * from finance.expenses where voided_at is null and spent_on between p_from and p_to),
       ses  as (select * from booking.v_sessions where session_date between p_from and p_to)
  select jsonb_build_object(
    'collected_cash',       coalesce((select sum(amount) from pays where method = 'cash'), 0),
    'collected_transfer',   coalesce((select sum(amount) from pays where method = 'transfer'), 0),
    'donations_received',   coalesce((select sum(amount) from dons), 0),
    'donations_allocated',  coalesce((select sum(amount) from alcs), 0),
    'donations_remaining_now', coalesce((select sum(remaining) from finance.v_donations), 0),
    'expenses_total',       coalesce((select sum(amount) from exps), 0),
    'expenses_by_category', coalesce((select jsonb_agg(jsonb_build_object('category', category, 'total', t) order by t desc)
                                      from (select category, sum(amount) as t from exps group by category) x), '[]'::jsonb),
    'unpaid_total',         coalesce((select sum(remaining) from ses where status = 'attended' and remaining > 0), 0),
    'unpaid_sessions',      (select count(*) from ses where status = 'attended' and remaining > 0),
    'sessions_attended',    (select count(*) from ses where status = 'attended'),
    'sessions_no_show',     (select count(*) from ses where status = 'no_show'),
    'sessions_cancelled',   (select count(*) from ses where status in ('cancelled', 'cancelled_by_therapist')),
    'sessions_value',       coalesce((select sum(amount_due) from ses where status = 'attended'), 0),
    'therapists', coalesce((
      select jsonb_agg(jsonb_build_object('therapist', therapist_name, 'sessions', n, 'due', due,
                                          'paid', paid, 'funded', funded, 'no_show', ns) order by n desc)
      from (select therapist_name,
                   count(*) filter (where status = 'attended') as n,
                   coalesce(sum(amount_due) filter (where status = 'attended'), 0) as due,
                   coalesce(sum(paid)       filter (where status = 'attended'), 0) as paid,
                   coalesce(sum(funded)     filter (where status = 'attended'), 0) as funded,
                   count(*) filter (where status = 'no_show') as ns
            from ses group by therapist_name) t
      where n > 0 or ns > 0), '[]'::jsonb),
    'accounts', coalesce((select jsonb_agg(jsonb_build_object('name', name, 'balance', balance))
                          from finance.v_account_balances), '[]'::jsonb)
  )
$$;

-- ---------------------------------------------------------------------
-- 3) Audit log with admin names
-- ---------------------------------------------------------------------
create or replace view audit.v_log with (security_invoker = true) as
select l.id, l.created_at, l.actor, ad.full_name as admin_name, l.action, l.table_name,
       l.record_id, l.reason, l.old_data, l.new_data
from audit.log l
left join core.admins ad on ad.id = l.admin_id;

-- ---------------------------------------------------------------------
-- 4) Merge a duplicate beneficiary into another record (the "into" record stays)
-- ---------------------------------------------------------------------
create or replace function core.merge_beneficiaries(p_from uuid, p_into uuid, p_reason text)
returns jsonb language plpgsql as $$
declare n_ph int; n_bk int; n_vi int; n_wl int;
begin
  perform util.require_admin();
  if p_from = p_into then raise exception 'SAME_BENEFICIARY'; end if;
  if p_reason is null or btrim(p_reason) = '' then raise exception 'REASON_REQUIRED'; end if;
  if (select count(*) from core.beneficiaries where id in (p_from, p_into) and merged_into is null) <> 2 then
    raise exception 'BENEFICIARY_NOT_FOUND';
  end if;

  perform util.set_reason('merge beneficiaries: ' || p_reason);

  insert into core.beneficiary_phones (beneficiary_id, phone, owner)
  select p_into, phone, owner from core.beneficiary_phones where beneficiary_id = p_from
  on conflict (beneficiary_id, phone) do nothing;
  get diagnostics n_ph = row_count;

  update booking.bookings   set beneficiary_id = p_into where beneficiary_id = p_from;  get diagnostics n_bk = row_count;
  update booking.violations set beneficiary_id = p_into where beneficiary_id = p_from;  get diagnostics n_vi = row_count;

  update booking.waiting_list w set status = 'cancelled'
   where w.beneficiary_id = p_from and w.status in ('waiting', 'offered')
     and exists (select 1 from booking.waiting_list x
                 where x.beneficiary_id = p_into and x.therapist_id = w.therapist_id
                   and x.session_type = w.session_type and x.status in ('waiting', 'offered'));
  update booking.waiting_list set beneficiary_id = p_into where beneficiary_id = p_from;  get diagnostics n_wl = row_count;
  update comms.messages_log   set beneficiary_id = p_into where beneficiary_id = p_from;

  update core.beneficiaries
     set is_active = false, merged_into = p_into,
         notes = coalesce(notes || E'\n', '') || 'اتدمج في سجل تاني: ' || p_reason
   where id = p_from;

  perform util.set_reason('');
  return jsonb_build_object('phones', n_ph, 'bookings', n_bk, 'violations', n_vi, 'waiting', n_wl);
end $$;

-- ---------------------------------------------------------------------
-- 5) Grants
-- ---------------------------------------------------------------------
grant select on finance.v_movements, finance.v_donations, audit.v_log to authenticated, service_role;
revoke all on function finance.report_summary(date, date), core.merge_beneficiaries(uuid, uuid, text) from public;
grant execute on function finance.report_summary(date, date), core.merge_beneficiaries(uuid, uuid, text) to authenticated, service_role;
commit;

-- =====================================================================================
-- FILE: 02-updates/updates.sql
-- =====================================================================================
-- تحديثات الحجز والمطابقة وصور المشيرين. يُشغّل بعد مخطط المشروع الأصلي.
-- يُحفظ العمود القديم للتوافق، وتُلغى قيود الحالة الاجتماعية القديمة.
begin;
alter table core.therapists add column if not exists description text;
alter table core.therapists add column if not exists photo_path text;
update core.therapists set married_only = false where married_only;

-- إنشاء حجز والتحقق من التوفر والسعر.
create or replace function booking.create_booking(
  p_beneficiary uuid, p_therapist uuid, p_session_type core.session_type_t,
  p_starts_at timestamptz, p_duration_minutes int,
  p_source text default 'whatsapp', p_override_reason text default null)
returns uuid language plpgsql as $$
declare
  b core.beneficiaries%rowtype;
  t core.therapists%rowtype;
  v_end timestamptz;
  v_loc uuid;
  v_room uuid;
  v_id uuid;
begin
  perform booking.expire_holds();
  select * into b from core.beneficiaries where id = p_beneficiary and is_active;
  if not found then
    raise exception 'BENEFICIARY_NOT_FOUND';
  end if;
  select * into t from core.therapists where id = p_therapist and is_active;
  if not found then
    raise exception 'THERAPIST_NOT_ACTIVE';
  end if;
  if p_starts_at <= now() then
    raise exception 'SLOT_IN_PAST';
  end if;
  if (t.min_age is not null and b.age < t.min_age) or (t.max_age is not null and b.age > t.max_age) then
    raise exception 'AGE_NOT_ACCEPTED: % does not accept age %', t.full_name, b.age;
  end if;
  if booking.is_banned(p_beneficiary) then
    if p_override_reason is null or btrim(p_override_reason) = '' then
      raise exception 'BENEFICIARY_BANNED: until %', booking.ban_until(p_beneficiary);
    end if;
    perform util.require_admin();
    perform util.set_reason('ban override: ' || p_override_reason);
  end if;
  v_end := p_starts_at + make_interval(mins => p_duration_minutes);
  v_loc := booking.within_availability(p_therapist, p_starts_at, v_end);
  if v_loc is null then
    raise exception 'OUTSIDE_AVAILABILITY';
  end if;
  if core.hourly_price_on(p_therapist, p_session_type,
    (p_starts_at at time zone util.center_tz())::date) is null then
    raise exception 'NO_PRICE_SET';
  end if;
  v_room := booking.pick_room(v_loc, p_starts_at, v_end);
  if v_room is null then
    raise exception 'NO_FREE_ROOM';
  end if;
  begin
    insert into booking.bookings (beneficiary_id, therapist_id, room_id, session_type, starts_at,
                                    duration_minutes, status, hold_expires_at, source, created_by)
      values (p_beneficiary, p_therapist, v_room, p_session_type, p_starts_at,
              p_duration_minutes, 'held', now() + interval '30 minutes', p_source, util.current_admin_id())
      returning id into v_id;
  exception
    when exclusion_violation then
      raise exception 'SLOT_TAKEN';
  end;
  perform util.set_reason('');
  return v_id;
end
$$;

-- تغيير موعد الحجز بعد التحقق من الشروط.
create or replace function booking.reschedule_booking(
  p_booking uuid, p_new_starts_at timestamptz,
  p_new_duration_minutes int default null, p_new_therapist uuid default null)
returns jsonb language plpgsql as $$
declare
  b booking.bookings%rowtype;
  ben core.beneficiaries%rowtype;
  t core.therapists%rowtype;
  v_ther uuid;
  v_dur int;
  v_end timestamptz;
  v_loc uuid;
  v_room uuid;
begin
  perform booking.expire_holds();
  select * into b from booking.bookings where id = p_booking for update;
  if not found then
    raise exception 'BOOKING_NOT_FOUND';
  end if;
  if b.status <> 'confirmed' then
    raise exception 'INVALID_STATUS_FOR_RESCHEDULE: %', b.status;
  end if;
  if b.starts_at <= now() then
    raise exception 'SESSION_ALREADY_STARTED';
  end if;
  if b.starts_at - now() < interval '2 hours' then
    raise exception 'TOO_LATE_TO_RESCHEDULE';
  end if;
  -- not within 2 hours of the session
  if p_new_starts_at <= now() then
    raise exception 'SLOT_IN_PAST';
  end if;
  v_ther := coalesce(p_new_therapist, b.therapist_id);
  v_dur := coalesce(p_new_duration_minutes, b.duration_minutes);
  v_end := p_new_starts_at + make_interval(mins => v_dur);
  select * into ben from core.beneficiaries where id = b.beneficiary_id;
  select * into t from core.therapists where id = v_ther and is_active;
  if not found then
    raise exception 'THERAPIST_NOT_ACTIVE';
  end if;
  if (b.session_type = 'individual' and not t.accepts_individual)
    or (b.session_type = 'couple' and not t.accepts_couple) then
    raise exception 'THERAPIST_DOES_NOT_ACCEPT_TYPE: %', t.full_name;
  end if;
  if (t.min_age is not null and ben.age < t.min_age) or (t.max_age is not null and ben.age > t.max_age) then
    raise exception 'AGE_NOT_ACCEPTED: % does not accept age %', t.full_name, ben.age;
  end if;
  v_loc := booking.within_availability(v_ther, p_new_starts_at, v_end);
  if v_loc is null then
    raise exception 'OUTSIDE_AVAILABILITY';
  end if;
  if core.hourly_price_on(v_ther, b.session_type,
    (p_new_starts_at at time zone util.center_tz())::date) is null then
    raise exception 'NO_PRICE_SET';
  end if;
  -- first free room, ignoring this booking itself (so a 30-minute shift keeps working)
  select r.id into v_room
    from core.rooms r
    where r.location_id = v_loc and r.is_active
      and not exists (select 1 from booking.bookings x
                      where x.room_id = r.id and x.id <> p_booking
                        and booking.blocks_slot(x.status, x.hold_expires_at)
                        and tstzrange(x.starts_at, x.ends_at) && tstzrange(p_new_starts_at, v_end))
    order by r.name limit 1;
  if v_room is null then
    raise exception 'NO_FREE_ROOM';
  end if;
  perform util.set_reason('reschedule');
  begin
    update booking.bookings
        set starts_at = p_new_starts_at, duration_minutes = v_dur,
            therapist_id = v_ther, room_id = v_room
      where id = p_booking;
  exception
    when exclusion_violation then
      raise exception 'SLOT_TAKEN';
  end;
  perform util.set_reason('');
  return jsonb_build_object('booking_id', p_booking, 'old_start', b.starts_at,
    'new_start', p_new_starts_at, 'room_id', v_room);
end
$$;

-- البحث عن المشيرين المناسبين لنوع الجلسة والسن.
create or replace function core.find_matching_therapists(
  p_age int, p_is_married boolean, p_session_type core.session_type_t,
  p_specialty core.specialty_t default 'counseling')
returns table (therapist_id uuid, full_name text, specialty core.specialty_t, hourly_price numeric)
language sql stable as $$
  select t.id, t.full_name, t.specialty,
         core.hourly_price_on(t.id, p_session_type, (now() at time zone util.center_tz())::date)
  from core.therapists t
  where t.is_active
    and t.specialty = p_specialty
    and ((p_session_type = 'individual' and t.accepts_individual)
      or (p_session_type = 'couple'     and t.accepts_couple))
    and (t.min_age is null or p_age >= t.min_age)
    and (t.max_age is null or p_age <= t.max_age)
    and core.hourly_price_on(t.id, p_session_type, (now() at time zone util.center_tz())::date) is not null
  order by t.full_name
$$;

-- صور خاصة متاحة لمديري المركز المسجلين.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('center-counselor-photos', 'center-counselor-photos', false, 5242880,
        array['image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;
drop policy if exists center_photos_read on storage.objects;
drop policy if exists center_photos_insert on storage.objects;
drop policy if exists center_photos_delete on storage.objects;
create policy center_photos_read on storage.objects for select to authenticated
  using (bucket_id = 'center-counselor-photos' and util.is_admin());
create policy center_photos_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'center-counselor-photos' and util.is_admin());
create policy center_photos_delete on storage.objects for delete to authenticated
  using (bucket_id = 'center-counselor-photos' and util.is_admin());

-- الإيراد المتوقع يعتمد على الحجوزات المؤكدة والجلسات المنفذة.
-- التحصيل الفعلي يعتمد على تاريخ الدفع مع استبعاد المدفوعات الملغاة.
-- ملخص الجلسات والتحصيل للفترة.
create or replace function booking.dashboard_period_summary(p_from date, p_to date)
returns jsonb language plpgsql stable security invoker as $$
declare
  result jsonb;
begin
  perform util.require_admin();
  if p_from is null or p_to is null or p_to < p_from then
    raise exception 'INVALID_DATE_RANGE';
  end if;
  with sessions as (
      select v.status,
        coalesce(v.amount_due, round(core.hourly_price_on(v.therapist_id, v.session_type, v.session_date)
          * v.duration_minutes / 60.0, 2)) as value
      from booking.v_sessions v
      where v.session_date between p_from and p_to
        and v.status in ('held', 'confirmed', 'attended', 'no_show')
  ), counts as (
      select count(*) as total,
        count(*) filter (where status = 'attended') as attended,
        count(*) filter (where status = 'no_show') as no_show,
        coalesce(sum(value) filter (where status in ('confirmed', 'attended')), 0) as expected,
        count(*) filter (where status in ('confirmed', 'attended') and value is null) as missing_prices
      from sessions
  )
    select jsonb_build_object('total', c.total, 'attended', c.attended, 'no_show', c.no_show,
      'expected', c.expected, 'missing_prices', c.missing_prices,
      'collected', coalesce((select sum(p.amount) from finance.payments p
        where p.voided_at is null
          and p.received_at >= (p_from::timestamp at time zone 'Africa/Cairo')
          and p.received_at < ((p_to + 1)::timestamp at time zone 'Africa/Cairo')), 0))
    into result from counts c;
  return result;
end
$$;
revoke all on function booking.dashboard_period_summary(date, date) from public;
grant execute on function booking.dashboard_period_summary(date, date) to authenticated;
commit;
notify pgrst, 'reload schema';

-- =====================================================================================
-- FILE: 02-updates/counselor_shares.sql
-- =====================================================================================
-- نسب المشيرين وحفظ حصة الجلسة وملخص المستحقات.
-- يُشغّل بعد المخطط الأصلي وملف updates.sql، مع أخذ نسخة احتياطية أولاً.
-- تبقى الجلسات القديمة بلا حصة حتى يطبّق المدير النسبة عليها.
begin;
alter table core.therapists add column if not exists share_percent numeric(5, 2);
alter table core.therapists alter column share_percent set default 100;
alter table booking.bookings add column if not exists counselor_share_percent numeric(5, 2);
alter table booking.bookings add column if not exists counselor_share_amount numeric(10, 2);
do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'therapist_share_percent_range' and conrelid = 'core.therapists'::regclass) then
    alter table core.therapists add constraint therapist_share_percent_range check (share_percent between 0 and 100);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'booking_counselor_share_range' and conrelid = 'booking.bookings'::regclass) then
    alter table booking.bookings add constraint booking_counselor_share_range check (
        (counselor_share_percent is null and counselor_share_amount is null) or
        (counselor_share_percent is not null and counselor_share_amount is not null
         and counselor_share_percent between 0 and 100 and amount_due is not null
         and counselor_share_amount between 0 and amount_due and status = 'attended')
    );
  end if;
end
$$;

-- تثبيت نسبة المشير عند تسجيل الحضور.
create or replace function booking.snapshot_counselor_share() returns trigger
language plpgsql as $$
declare
  pct numeric;
begin
  if new.status <> 'attended' then
    new.counselor_share_percent := null;
    new.counselor_share_amount := null;
    return new;
  end if;
  if tg_op = 'UPDATE' then
    if old.status = 'attended' and old.therapist_id = new.therapist_id then
      new.counselor_share_percent := old.counselor_share_percent;
      if old.counselor_share_percent is null then
        new.counselor_share_amount := null;
      else
        new.counselor_share_amount := round(new.amount_due * old.counselor_share_percent / 100, 2);
      end if;
      return new;
    end if;
  end if;
  select share_percent into strict pct from core.therapists where id = new.therapist_id;
  if pct is null then
    new.counselor_share_percent := null;
    new.counselor_share_amount := null;
    return new;
  end if;
  new.counselor_share_percent := pct;
  new.counselor_share_amount := round(new.amount_due * pct / 100, 2);
  return new;
end
$$;
drop trigger if exists zz_snapshot_counselor_share on booking.bookings;
create trigger zz_snapshot_counselor_share before insert or update of status, amount_due, therapist_id
  on booking.bookings for each row execute function booking.snapshot_counselor_share();

-- تُضاف الأعمدة في نهاية العرض للحفاظ على ترتيب الأعمدة السابقة.
create or replace view booking.v_sessions with (security_invoker = true) as
select b.id as booking_id,
       (b.starts_at at time zone 'Africa/Cairo')::date as session_date,
       b.starts_at, b.ends_at, b.duration_minutes, b.status, b.session_type,
       b.beneficiary_id, be.full_name as beneficiary_name, be.age as beneficiary_age,
       b.therapist_id, t.full_name as therapist_name, r.name as room_name,
       b.hourly_price_snapshot, b.amount_due,
       coalesce(p.paid, 0) as paid, coalesce(d.funded, 0) as funded,
       case when b.amount_due is null then null else b.amount_due-coalesce(p.paid, 0)-coalesce(d.funded, 0) end as remaining,
       b.counselor_share_percent, b.counselor_share_amount,
       case when b.counselor_share_amount is null then null else b.amount_due-b.counselor_share_amount end as center_share_amount
from booking.bookings b
join core.beneficiaries be on be.id = b.beneficiary_id
join core.therapists t on t.id = b.therapist_id
join core.rooms r on r.id = b.room_id
left join (select booking_id, sum(amount) as paid from finance.payments where voided_at is null group by booking_id) p on p.booking_id = b.id
left join (select booking_id, sum(amount) as funded from finance.donation_allocations where voided_at is null group by booking_id) d on d.booking_id = b.id;
grant select on booking.v_sessions to authenticated, service_role;

-- تطبيق النسبة المحفوظة على الجلسات القديمة غير المحسوبة.
create or replace function finance.apply_counselor_shares(p_therapist uuid)
returns integer language plpgsql security invoker as $$
declare
  pct numeric;
  n integer;
begin
  perform util.require_admin();
  select share_percent into strict pct from core.therapists where id = p_therapist;
  if pct is null then
    raise exception 'COUNSELOR_SHARE_REQUIRED';
  end if;
  perform util.set_reason('Apply saved counselor share to unallocated attended sessions');
  update booking.bookings set counselor_share_percent = pct,
      counselor_share_amount = round(amount_due*pct/100, 2)
    where therapist_id = p_therapist and status = 'attended' and counselor_share_percent is null;
  get diagnostics n = row_count;
  perform util.set_reason('');
  return n;
end
$$;

-- حساب مستحقات المشيرين ونصيب المركز.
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
      'payout_expenses', coalesce((select sum(amount) from finance.expenses
        where voided_at is null and category = 'مدفوعات المشيرين' and spent_on between p_from and p_to), 0),
      'counselors', coalesce((select jsonb_agg(to_jsonb(c) order by c.therapist_name) from per_counselor c), '[]'::jsonb)
  ) into result from sessions;
  return result;
end
$$;
revoke all on function finance.apply_counselor_shares(uuid), finance.counselor_share_summary(date, date) from public;
grant execute on function finance.apply_counselor_shares(uuid), finance.counselor_share_summary(date, date) to authenticated;
commit;
notify pgrst, 'reload schema';

-- =====================================================================================
-- FILE: 02-updates/dashboard_layout.sql
-- =====================================================================================
-- ملخص الجلسات والاتجاهات الشهرية للوحة التحكم.
-- يُشغّل بعد updates.sql وcounselor_shares.sql.
begin;
-- تجميع المؤشرات الشهرية للرسوم البيانية.
create or replace function finance.dashboard_trends(p_from date, p_to date)
returns jsonb language plpgsql stable security invoker as $$
declare
  result jsonb;
begin
  perform util.require_admin();
  if p_from is null or p_to is null or p_to < p_from then
    raise exception 'INVALID_DATE_RANGE';
  end if;
  with months as (
      select x::date as month from generate_series(date_trunc('month', p_from::timestamp),
        date_trunc('month', p_to::timestamp), interval '1 month') x
  ), payments as (
      select date_trunc('month', received_at at time zone 'Africa/Cairo')::date as month, sum(amount) as total
      from finance.payments where voided_at is null
        and (received_at at time zone 'Africa/Cairo')::date between p_from and p_to group by 1
  ), donations as (
      select date_trunc('month', received_at at time zone 'Africa/Cairo')::date as month, sum(amount) as total
      from finance.donations where voided_at is null
        and (received_at at time zone 'Africa/Cairo')::date between p_from and p_to group by 1
  ), expenses as (
      select date_trunc('month', spent_on::timestamp)::date as month, sum(amount) as total
      from finance.expenses where voided_at is null and spent_on between p_from and p_to group by 1
  ), sessions as (
      select date_trunc('month', starts_at at time zone 'Africa/Cairo')::date as month,
        count(*) filter (where status = 'attended') as attended,
        count(*) filter (where status = 'no_show') as no_show,
        count(*) filter (where status in ('cancelled', 'cancelled_by_therapist')) as cancelled
      from booking.bookings where (starts_at at time zone 'Africa/Cairo')::date between p_from and p_to group by 1
  )
    select coalesce(jsonb_agg(jsonb_build_object('month', m.month, 'revenue', coalesce(p.total, 0),
      'donations', coalesce(d.total, 0), 'expenses', coalesce(e.total, 0), 'attended', coalesce(s.attended, 0),
      'no_show', coalesce(s.no_show, 0), 'cancelled', coalesce(s.cancelled, 0)) order by m.month), '[]'::jsonb)
    into result from months m left join payments p using(month) left join donations d using(month)
      left join expenses e using(month) left join sessions s using(month);
  return result;
end
$$;
revoke all on function finance.dashboard_trends(date, date) from public;
grant execute on function finance.dashboard_trends(date, date) to authenticated;
commit;
notify pgrst, 'reload schema';

-- =====================================================================================
-- FILE: 02-updates/workspace_features.sql
-- =====================================================================================
-- تسويات المشيرين وربط المصروفات وملخص حساب المستفيد.
-- يُشغّل بعد updates.sql وcounselor_shares.sql وdashboard_layout.sql.
-- يمكن ربط المصروفات السابقة بالمشير دون تكرارها.
begin;
create table if not exists finance.counselor_settlements (
  id uuid primary key default gen_random_uuid(),
  therapist_id uuid not null references core.therapists(id),
  expense_id uuid not null unique references finance.expenses(id),
  created_at timestamptz not null default now()
);
create index if not exists counselor_settlements_therapist_idx
  on finance.counselor_settlements(therapist_id);
alter table finance.counselor_settlements enable row level security;
drop policy if exists counselor_settlements_admin on finance.counselor_settlements;
create policy counselor_settlements_admin on finance.counselor_settlements
  for all to authenticated using (util.is_admin()) with check (util.is_admin());
grant select, insert on finance.counselor_settlements to authenticated;

-- الأرصدة والمدفوعات حتى نهاية الفترة.
create or replace function finance.counselor_settlement_overview(p_from date, p_to date)
returns jsonb language plpgsql stable security invoker as $$
declare
  result jsonb;
begin
  perform util.require_admin();
  if p_from is null or p_to is null or p_to < p_from then
    raise exception 'INVALID_DATE_RANGE';
  end if;
  with earnings as (
      select therapist_id,
        coalesce(sum(counselor_share_amount) filter (where session_date <= p_to), 0) as earned,
        coalesce(sum(counselor_share_amount) filter (where session_date between p_from and p_to), 0) as earned_period,
        count(*) filter (where session_date between p_from and p_to) as attended_period,
        count(*) filter (where session_date <= p_to and counselor_share_amount is null) as missing
      from booking.v_sessions where status = 'attended' and session_date <= p_to group by therapist_id
  ), attendance as (
      select therapist_id, count(*) filter (where status = 'no_show') as no_show_period
      from booking.v_sessions where session_date between p_from and p_to group by therapist_id
  ), payments as (
      select s.therapist_id,
        coalesce(sum(e.amount) filter (where e.spent_on <= p_to), 0) as paid,
        coalesce(sum(e.amount) filter (where e.spent_on between p_from and p_to), 0) as paid_period
      from finance.counselor_settlements s join finance.expenses e on e.id = s.expense_id
      where e.voided_at is null group by s.therapist_id
  ), counselor_rows as (
      select t.id, t.full_name, coalesce(e.earned, 0) as earned, coalesce(e.earned_period, 0) as earned_period,
        coalesce(p.paid, 0) as paid, coalesce(p.paid_period, 0) as paid_period,
        coalesce(e.earned, 0)-coalesce(p.paid, 0) as balance, coalesce(e.missing, 0) as missing,
        coalesce(e.attended_period, 0) as attended_period, coalesce(a.no_show_period, 0) as no_show_period
      from core.therapists t left join earnings e on e.therapist_id = t.id
        left join payments p on p.therapist_id = t.id left join attendance a on a.therapist_id = t.id
  )
    select jsonb_build_object(
      'counselors', coalesce((select jsonb_agg(to_jsonb(r) order by r.full_name) from counselor_rows r), '[]'::jsonb),
      'unlinked_count', (select count(*) from finance.expenses e where e.voided_at is null
        and e.category = 'مدفوعات المشيرين' and not exists
        (select 1 from finance.counselor_settlements s where s.expense_id = e.id)),
      'unlinked_amount', coalesce((select sum(e.amount) from finance.expenses e where e.voided_at is null
        and e.category = 'مدفوعات المشيرين' and not exists
        (select 1 from finance.counselor_settlements s where s.expense_id = e.id)), 0)
  ) into result;
  return result;
end
$$;

-- ربط مصروف سابق بمشير دون تكرار الحركة.
create or replace function finance.link_counselor_expense(p_therapist uuid, p_expense uuid)
returns uuid language plpgsql security invoker as $$
declare
  e finance.expenses%rowtype;
  sid uuid;
begin
  perform util.require_admin();
  perform 1 from core.therapists where id = p_therapist for update;
  if not found then
    raise exception 'THERAPIST_NOT_FOUND';
  end if;
  select * into e from finance.expenses where id = p_expense for update;
  if not found or e.voided_at is not null or e.category <> 'مدفوعات المشيرين' then
    raise exception 'INVALID_COUNSELOR_EXPENSE';
  end if;
  if exists (select 1 from finance.counselor_settlements where expense_id = p_expense) then
    raise exception 'EXPENSE_ALREADY_LINKED';
  end if;
  insert into finance.counselor_settlements(therapist_id, expense_id)
    values (p_therapist, p_expense) returning id into sid;
  return sid;
end
$$;

-- تسجيل صرف مرتبط بمصروف بعد التحقق من الرصيد.
create or replace function finance.record_counselor_settlement(
  p_therapist uuid, p_amount numeric, p_method text, p_spent_on date, p_note text default null)
returns uuid language plpgsql security invoker as $$
declare
  earned numeric;
  paid numeric;
  eid uuid;
  sid uuid;
  today date;
  note text;
  counselor_name text;
begin
  perform util.require_admin();
  today := (now() at time zone 'Africa/Cairo')::date;
  if p_amount is null or p_amount <= 0 or p_amount <> round(p_amount, 2)
    or p_method is null or p_method not in ('cash', 'transfer') or p_spent_on is null or p_spent_on > today then
    raise exception 'INVALID_SETTLEMENT';
  end if;
  perform 1 from core.therapists where id = p_therapist for update;
  if not found then
    raise exception 'THERAPIST_NOT_FOUND';
  end if;
  if exists (select 1 from finance.expenses e where e.voided_at is null
    and e.category = 'مدفوعات المشيرين' and not exists
    (select 1 from finance.counselor_settlements s where s.expense_id = e.id)) then
    raise exception 'LINK_EXISTING_COUNSELOR_EXPENSES_FIRST';
  end if;
  select coalesce(sum(counselor_share_amount), 0) into earned from booking.v_sessions
    where therapist_id = p_therapist and status = 'attended' and session_date <= p_spent_on;
  select coalesce(sum(e.amount), 0) into paid from finance.counselor_settlements s
    join finance.expenses e on e.id = s.expense_id
    where s.therapist_id = p_therapist and e.voided_at is null;
  if p_amount > earned-paid then
    raise exception 'SETTLEMENT_EXCEEDS_BALANCE';
  end if;
  -- تستخدم دالة المصروفات الحالية لاختيار الحساب وتسجيل بيانات العملية.
  select full_name into counselor_name from core.therapists where id = p_therapist;
  note := 'تسوية مستحقات ' || counselor_name || coalesce(' - ' || nullif(p_note, ''), '');
  eid := finance.record_expense(
    'مدفوعات المشيرين', p_amount, p_method::finance.pay_method_t, note, null, p_spent_on
  );
  insert into finance.counselor_settlements(therapist_id, expense_id)
    values (p_therapist, eid) returning id into sid;
  return sid;
end
$$;

-- ملخص حضور المستفيد ومدفوعاته والمتبقي.
create or replace function finance.beneficiary_account_summary(p_beneficiary uuid)
returns jsonb language plpgsql stable security invoker as $$
declare
  result jsonb;
begin
  perform util.require_admin();
  select jsonb_build_object(
      'attended', count(*) filter (where status = 'attended'),
      'no_show', count(*) filter (where status = 'no_show'),
      'upcoming', count(*) filter (where status in ('held', 'confirmed') and starts_at > now()),
      'paid', coalesce(sum(paid) filter (where status in ('confirmed', 'attended', 'no_show')), 0),
      'funded', coalesce(sum(funded) filter (where status in ('confirmed', 'attended', 'no_show')), 0),
      'remaining', coalesce(sum(greatest(remaining, 0)) filter (where status in ('confirmed', 'attended', 'no_show')
        and amount_due is not null), 0),
      'unpriced', count(*) filter (where status in ('confirmed', 'attended') and amount_due is null)
  ) into result from booking.v_sessions where beneficiary_id = p_beneficiary;
  return result;
end
$$;
revoke all on function finance.counselor_settlement_overview(date, date),
  finance.link_counselor_expense(uuid, uuid), finance.record_counselor_settlement(uuid, numeric, text, date, text),
  finance.beneficiary_account_summary(uuid) from public;
grant execute on function finance.counselor_settlement_overview(date, date),
  finance.link_counselor_expense(uuid, uuid), finance.record_counselor_settlement(uuid, numeric, text, date, text),
  finance.beneficiary_account_summary(uuid) to authenticated;
commit;
notify pgrst, 'reload schema';

-- =====================================================================================
-- FILE: 02-updates/counselor_settlements_audit.sql
-- =====================================================================================
-- تدقيق ربط المصروفات بتسويات المشيرين.
-- يُشغّل بعد workspace_features.sql. يمكن إعادة تشغيله بأمان.
begin;

-- يستخدم نفس دالة التدقيق الموجودة لباقي الجداول.
drop trigger if exists trg_finance_counselor_settlements_audit
  on finance.counselor_settlements;
create trigger trg_finance_counselor_settlements_audit
  after insert or update or delete on finance.counselor_settlements
  for each row execute function audit.audit_row();

commit;
notify pgrst, 'reload schema';

-- =====================================================================================
-- FILE: 02-updates/record_archive.sql
-- =====================================================================================
-- إزالة السجلات من القوائم النشطة مع الاحتفاظ بالحجوزات والحسابات.
begin;

alter table core.therapists add column if not exists archived_at timestamptz;
alter table core.beneficiaries add column if not exists archived_at timestamptz;

-- يحدد مالك قاعدة البيانات الحسابات المسموح لها من SQL Editor.
create table if not exists core.record_archive_permissions (
  auth_user_id uuid primary key references auth.users(id),
  counselors boolean not null default false,
  beneficiaries boolean not null default false
);
alter table core.record_archive_permissions enable row level security;
revoke all on core.record_archive_permissions from public, anon, authenticated;
grant all on core.record_archive_permissions to service_role;

create or replace function core.my_archive_permissions() returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'counselors', coalesce((select p.counselors from core.record_archive_permissions p
      where p.auth_user_id = auth.uid() and util.is_admin()), false),
    'beneficiaries', coalesce((select p.beneficiaries from core.record_archive_permissions p
      where p.auth_user_id = auth.uid() and util.is_admin()), false)
  );
$$;

-- حماية تغيير حالة الأرشفة حتى عند تعديل الجدول مباشرة من الواجهة.
create or replace function util.guard_record_archive() returns trigger
language plpgsql security definer set search_path = '' as $$
declare allowed boolean; changed boolean;
begin
  if tg_op = 'INSERT' then
    changed := new.archived_at is not null;
  else
    changed := new.archived_at is distinct from old.archived_at;
    -- تعطيل المستفيد مباشرة يخضع لنفس الصلاحية، مع السماح بدمج السجلات المكررة.
    if tg_table_name = 'beneficiaries' then
      if old.is_active and not new.is_active and new.merged_into is null then changed := true; end if;
    end if;
  end if;
  if changed then
    select case when tg_table_name = 'therapists' then p.counselors else p.beneficiaries end
      into allowed from core.record_archive_permissions p
      where p.auth_user_id = auth.uid() and util.is_admin();
    if not coalesce(allowed, false) then raise exception 'ARCHIVE_PERMISSION_REQUIRED'; end if;
  end if;
  if new.archived_at is not null and new.is_active then raise exception 'ARCHIVED_RECORD_MUST_BE_INACTIVE'; end if;
  return new;
end;
$$;
drop trigger if exists guard_record_archive on core.therapists;
create trigger guard_record_archive before insert or update on core.therapists
  for each row execute function util.guard_record_archive();
drop trigger if exists guard_record_archive on core.beneficiaries;
create trigger guard_record_archive before insert or update on core.beneficiaries
  for each row execute function util.guard_record_archive();

create or replace function core.set_record_archived(p_kind text, p_id uuid, p_archived boolean)
returns void language plpgsql security definer set search_path = '' as $$
declare perms jsonb;
begin
  perms := core.my_archive_permissions();
  if p_kind not in ('counselors', 'beneficiaries') or p_kind is null or p_archived is null then
    raise exception 'INVALID_ARCHIVE_REQUEST';
  end if;
  if not coalesce((perms ->> p_kind)::boolean, false) then raise exception 'ARCHIVE_PERMISSION_REQUIRED'; end if;
  if p_kind = 'counselors' then
    -- بعد الاستعادة يظل المشير غير نشط حتى يتم تفعيله من ملفه.
    update core.therapists set archived_at = case when p_archived then coalesce(archived_at, now()) else null end,
      is_active = case when p_archived then false else is_active end where id = p_id;
  else
    update core.beneficiaries set archived_at = case when p_archived then coalesce(archived_at, now()) else null end,
      is_active = not p_archived where id = p_id and merged_into is null;
  end if;
  if not found then raise exception 'RECORD_NOT_FOUND'; end if;
end;
$$;

create or replace function core.list_archived_records() returns table(kind text, id uuid, full_name text, archived_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select 'counselors'::text, t.id, t.full_name, t.archived_at from core.therapists t
    where t.archived_at is not null and (core.my_archive_permissions()->>'counselors')::boolean
  union all
  select 'beneficiaries'::text, b.id, b.full_name, b.archived_at from core.beneficiaries b
    where b.archived_at is not null and (core.my_archive_permissions()->>'beneficiaries')::boolean;
$$;
revoke all on function core.my_archive_permissions(), core.set_record_archived(text, uuid, boolean),
  core.list_archived_records(), util.guard_record_archive() from public, anon;
grant execute on function core.my_archive_permissions(), core.set_record_archived(text, uuid, boolean),
  core.list_archived_records() to authenticated, service_role;
commit;
notify pgrst, 'reload schema';

-- لمنح الصلاحية لحساب محدد، استبدل البريد ثم نفّذ المثال في SQL Editor:
-- insert into core.record_archive_permissions (auth_user_id, counselors, beneficiaries)
-- select u.id, true, true from auth.users u join core.admins a on a.auth_user_id = u.id
-- where lower(u.email) = lower('admin@example.com') and a.is_active
-- on conflict (auth_user_id) do update set counselors = excluded.counselors, beneficiaries = excluded.beneficiaries;
-- لسحب الصلاحية عدّل القيم إلى false. لا تمنح الصلاحية تلقائيًا لأي حساب.

-- =====================================================================================
-- BUNDLE 1 FINISHED. Check it before going on (the answer must be 1):
--     select count(*) from core.beneficiaries;        -- the centre's beneficiaries (0 before the import)
--     select count(*) from core.therapists;           -- the centre's therapists
--     select count(*) from core.rooms;                -- the centre's rooms
-- =====================================================================================
do $$ begin raise notice 'BUNDLE 1 COMPLETE — the centre database is ready.'; end $$;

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


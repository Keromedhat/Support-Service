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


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

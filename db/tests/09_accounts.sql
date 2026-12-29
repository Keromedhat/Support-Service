-- Account management: only a manager may touch accounts, and a deactivated account cannot get in.
-- Rolls back.
begin;
select (select auth_user_id from sst.support_team where username='combined1') as mgr \gset
select (select auth_user_id from sst.support_team where username='service1')  as svc \gset
select (select id from sst.support_team where username='service4') as target \gset
-- a login id for the new account (in the real project Supabase Auth creates this one)
insert into auth.users (id, email, aud, role) values (gen_random_uuid(), 'trial1@local.test', 'authenticated', 'authenticated') returning id as newauth \gset

-- a) a non-manager cannot create an account, change a role, or change another account
select set_config('request.jwt.claims', json_build_object('sub', :'svc'::uuid, 'role','authenticated')::text, true);
select set_config('role','authenticated',true);
select api.staff_check_new('محاولة موظف', 'nope1', 2, null, true, false, null) as create_by_staff;
select api.staff_set_role(:'target'::int, 'combined') as role_by_staff;
select api.staff_update(:'target'::int, p_is_active := false) as deactivate_by_staff;
select (select count(*) from api.staff_list) as staff_list_rows_for_staff;

-- b) the manager creates an account with the support-service role
select set_config('request.jwt.claims', json_build_object('sub', :'mgr'::uuid, 'role','authenticated')::text, true);
select api.staff_check_new('حساب تجربة محمد', 'trial1', 2, null, true, false, null) as create_ok \gset
select api.server_staff_create(p_by := (select staff_id from api.staff_list where username='combined1'),
        p_auth_user_id := :'newauth'::uuid, p_full_name := 'حساب تجربة محمد', p_username := 'trial1',
        p_user_level_id := 2, p_email := null, p_can_use_service_app := true, p_can_use_counselling_app := false,
        p_person_id := null) as created \gset
select (:'created'::jsonb->>'staff_id') as newid \gset
select (select access_role from api.staff_list where staff_id = :'newid'::int) as role_at_creation;
select api.staff_set_role(:'newid'::int, 'counselling') as role_changed;
select (select access_role from api.staff_list where staff_id = :'newid'::int) as role_now;

-- c) that account signs in and sees only the centre; then it is deactivated and refused
select set_config('request.jwt.claims', json_build_object('sub', (select :'newauth'::uuid), 'role','authenticated')::text, true);
select (select access_role from api.me) as new_account_role,
       (select can_service from api.me) as new_can_service,
       (select can_counselling from api.me) as new_can_counselling;
select api.sign_in_check('Service') as sign_in_service;
select api.sign_in_check('Counselling') as sign_in_counselling;

-- d) the manager deactivates it: the door is closed
select set_config('request.jwt.claims', json_build_object('sub', :'mgr'::uuid, 'role','authenticated')::text, true);
select api.staff_update(:'newid'::int, p_is_active := false) as deactivated;
select set_config('request.jwt.claims', json_build_object('sub', (select :'newauth'::uuid), 'role','authenticated')::text, true);
select count(*) as me_rows_when_disabled from api.me;
select api.sign_in_check('Counselling') as sign_in_when_disabled;

-- e) and reactivated: the door opens again
select set_config('request.jwt.claims', json_build_object('sub', :'mgr'::uuid, 'role','authenticated')::text, true);
select api.staff_update(:'newid'::int, p_is_active := true) as reactivated;
select set_config('request.jwt.claims', json_build_object('sub', (select :'newauth'::uuid), 'role','authenticated')::text, true);
select api.sign_in_check('Counselling') as sign_in_after;
rollback;

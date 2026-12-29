-- one phase per run: the role checks (rolls back at the end)
begin;
select set_config('request.jwt.claims', json_build_object('sub',(select auth_user_id from sst.support_team where username=:'u'),'role','authenticated')::text, true);
select set_config('role','authenticated',true);
select current_user as running_as,
       (select count(*) from api.me) as me_rows,
       (select count(*) from api.cns_beneficiaries) as beneficiaries,
       (select count(*) from api.content_list) as courses,
       (select count(*) from api.ledger) as courses_cash,
       (select count(*) from api.cns_sessions) as sessions;
rollback;

-- =====================================================================================================
-- Test: the merge holds. Runs inside a transaction and undoes everything.
--   psql "$DB" -f db/tests/01_roles_and_merge.sql
-- =====================================================================================================
begin;

-- helpers -------------------------------------------------------------------------------------------
create or replace function pg_temp.as_account(p_username text) returns void language plpgsql as $$
declare v uuid;
begin
    select auth_user_id into v from sst.support_team where username = p_username;
    if v is null then raise exception 'no account %', p_username; end if;
    perform set_config('request.jwt.claims', json_build_object('sub', v, 'role', 'authenticated')::text, true);
    perform set_config('role', 'authenticated', true);
end $$;
create or replace function pg_temp.as_postgres() returns void language plpgsql as $$
begin
    perform set_config('role', 'postgres', true);
    perform set_config('request.jwt.claims', '', true);
end $$;

do $$
declare n integer;
begin
    -- 1. the 381 beneficiaries are still there and every one of them has a person row
    select count(*) into n from core.beneficiaries where merged_into is null;
    raise notice 'beneficiaries: %', n;
    if n < 381 then raise exception 'beneficiaries lost: %', n; end if;

    select count(*) into n from core.beneficiaries where person_id is null;
    if n > 0 then raise exception '% beneficiaries have no person link', n; end if;

    -- 2. one person list
    select count(*) into n from prg.vw_people;
    raise notice 'people in the one list: %', n;
end $$;

-- 3. a support_service account: courses yes, counselling no -------------------------------------------
reset role;
select pg_temp.as_account('service1');

do $$
declare n integer;
begin
    select count(*) into n from api.me;
    if n <> 1 then raise exception 'api.me returned % rows for service1', n; end if;

    select count(*) into n from api.content_list;
    raise notice 'service1 sees % courses', n;

    -- the counselling side must be shut: no rows, and the table itself is refused by RLS
    begin
        select count(*) into n from api.cns_sessions;
        if n > 0 then raise exception 'service1 read % counselling sessions', n; end if;
        raise notice 'service1: api.cns_sessions returns nothing (ok)';
    exception when insufficient_privilege then
        raise notice 'service1: api.cns_sessions refused (ok)';
    end;

    begin
        select count(*) into n from core.beneficiaries;
        if n > 0 then raise exception 'service1 read % beneficiaries directly', n; end if;
        raise notice 'service1: core.beneficiaries returns nothing (ok)';
    exception when insufficient_privilege then
        raise notice 'service1: core.beneficiaries refused (ok)';
    end;
end $$;

-- 4. a counselling account: the centre yes, courses no ------------------------------------------------
reset role;
select pg_temp.as_account('counselling1');

do $$
declare n integer;
begin
    select count(*) into n from api.cns_beneficiaries;
    raise notice 'counselling1 sees % beneficiaries', n;
    if n < 381 then raise exception 'counselling1 sees only % beneficiaries', n; end if;

    select count(*) into n from api.cns_sessions;
    raise notice 'counselling1 sees % sessions', n;

    select count(*) into n from api.content_list;
    if n > 0 then raise exception 'counselling1 read % courses', n; end if;
    raise notice 'counselling1: courses return nothing (ok)';

    select count(*) into n from api.ledger;
    if n > 0 then raise exception 'counselling1 read the courses cash book (% rows)', n; end if;
    raise notice 'counselling1: courses cash book returns nothing (ok)';
end $$;

-- 5. a combined account: both -------------------------------------------------------------------------
reset role;
select pg_temp.as_account('combined1');

do $$
declare n1 integer; n2 integer;
begin
    select count(*) into n1 from api.cns_beneficiaries;
    select count(*) into n2 from api.content_list;
    raise notice 'combined1: % beneficiaries and % courses', n1, n2;
    if n1 = 0 or n2 = 0 then raise exception 'combined1 must see both (%, %)', n1, n2; end if;

    perform api.combined_report(current_date - 30, current_date);
end $$;

-- 6. a session from start to money, through the centre's own rules ------------------------------------
--    (the setup is done as the database owner; the actions below are done as the counselling account)
select set_config('role','postgres', true);
do $$
declare v_th uuid; v_loc uuid;
begin
    select t.id into v_th from core.therapists t order by t.full_name limit 1;
    if v_th is null then raise exception 'no counsellor'; end if;
    update core.therapists set phone = coalesce(phone, '201000000001'), is_active = true where id = v_th;
    insert into core.therapist_prices (therapist_id, session_type, hourly_price, effective_from)
    values (v_th, 'individual', 300, current_date - 10) on conflict do nothing;
    select a.location_id into v_loc from core.availability a where a.therapist_id = v_th limit 1;
    if v_loc is null then
        select id into v_loc from core.locations order by name limit 1;
        insert into core.availability (therapist_id, location_id, kind, weekday, start_time, end_time)
        values (v_th, v_loc, 'weekly', extract(dow from (current_date + 1))::smallint, '09:00', '17:00');
    end if;
end $$;

reset role;
select pg_temp.as_account('counselling1');

do $$
declare
    v_ben uuid; v_th uuid; v_booking uuid; v jsonb; v_ledger integer; v_paid numeric; v_rows integer;
begin
    select t.id into v_th from core.therapists t where t.is_active order by t.full_name limit 1;
    select b.id into v_ben from core.beneficiaries b where b.is_active and b.person_id is not null limit 1;

    v := api.cns_booking_create(v_ben, v_th, 'individual',
                                ((current_date + 1) + time '10:00') at time zone 'Africa/Cairo', 60);
    if not (v->>'ok')::boolean then raise exception 'booking failed: %', v; end if;
    v_booking := (v->>'booking_id')::uuid;

    v := api.cns_booking_confirm(v_booking);
    if not (v->>'ok')::boolean then raise exception 'confirm failed: %', v; end if;

    v := api.cns_booking_attend(v_booking, true);
    if not (v->>'ok')::boolean then raise exception 'attendance failed: %', v; end if;

    v := api.cns_payment_add(v_booking, 300, 'cash', 'test');
    if not (v->>'ok')::boolean then raise exception 'payment failed: %', v; end if;

    select id, amount into v_ledger, v_paid from fin.ledger_entries
     where counselling_booking_id = v_booking and source_table = 'payments' limit 1;
    if v_ledger is null then raise exception 'the payment did not reach fin.ledger_entries'; end if;
    raise notice 'payment mirrored into the one cash book: entry % amount %', v_ledger, v_paid;

    v := api.cns_payment_add(v_booking, 500, 'cash', 'too much');
    if (v->>'ok')::boolean then raise exception 'an overpayment was accepted'; end if;
    raise notice 'overpayment refused by the centre rule (ok)';

    -- the counsellor settlement refuses to overpay what was earned
    v := api.cns_settlement_add(v_th, 100000, 'cash', current_date, 'test');
    if (v->>'ok')::boolean then raise exception 'an overpayment to the counsellor was accepted'; end if;
    raise notice 'counsellor overpayment refused (ok)';

    select count(*) into v_rows from api.combined_money_by_month;
    raise notice 'combined money rows: %', v_rows;
end $$;

reset role;
rollback;

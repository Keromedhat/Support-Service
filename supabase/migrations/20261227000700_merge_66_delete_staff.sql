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

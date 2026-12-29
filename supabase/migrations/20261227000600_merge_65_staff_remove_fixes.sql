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

-- =============================================================================================
--  merge_76 — the counsellor's specialty becomes editable
--
--  The staff screens show the specialty (استشارات / صحة نفسية / تغذية) but nothing can change it:
--  api.cns_counsellor_update has no argument for it, so an edit screen has no way to save one.
--  This adds one small rule that sets it, and nothing else changes.
--
--  A separate rule, not a new argument on cns_counsellor_update: adding an argument would create a
--  second overload of the same function name and every existing call would become ambiguous.
--
--  Safe to run more than once. Plain SQL.
-- =============================================================================================
begin;

create or replace function api.cns_counsellor_specialty_set(
    p_therapist_id uuid,
    p_specialty    text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare v text := lower(btrim(coalesce(p_specialty, '')));
begin
    if not sst.fn_i_can('Counselling') then
        return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.');
    end if;
    if v not in ('counseling', 'mental_health', 'nutrition') then
        return lkp.fn_fail('specialty_unknown', 'Unknown specialty.');
    end if;
    update core.therapists set specialty = v::core.specialty_t where id = p_therapist_id;
    if not found then
        return lkp.fn_fail('not_found', 'Counsellor not found.');
    end if;
    return lkp.fn_ok('Specialty saved.');
exception when others then
    return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

revoke all on function api.cns_counsellor_specialty_set(uuid, text) from public;
grant execute on function api.cns_counsellor_specialty_set(uuid, text) to authenticated;

-- check
do $$
begin
    raise notice 'merge_76 COMPLETE — api.cns_counsellor_specialty_set is ready.';
end $$;

commit;

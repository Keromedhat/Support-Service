-- =====================================================================================================
--  install/4_public_site_counsellors.sql
--  Adds to a database that ALREADY has the merge (his live project):
--    * api.public_counsellors — the counsellors the public site may show (display fields only)
--    * the two WhatsApp numbers in the settings, and in api.public_site_info
--    * the smallest Storage change that lets the public site show the counsellor photos:
--      a read policy for visitors on the "center-counselor-photos" bucket, limited to the photos of an
--      ACTIVE counsellor. Nothing else in that bucket, and no other bucket, becomes readable.
--
--  Safe to run twice: every statement is idempotent (if not exists / create or replace / on conflict).
--  Run it in the Supabase SQL Editor as one paste. It prints NOTICEs and ends with a check query.
-- =====================================================================================================

-- ---------- 1. the two numbers live in the settings, never in the code ----------
insert into lkp.app_settings (setting_key, setting_value, description) values
    ('CoursesWhatsapp',     '201205172552', 'The courses WhatsApp number shown on the public site (digits with country code)'),
    ('CounsellingWhatsapp', '201069978575', 'The counselling WhatsApp number shown on the public site (digits with country code)')
on conflict (setting_key) do update
    set description = excluded.description,
        -- the courses number is set once here; a value the owner already typed is never overwritten
        setting_value = coalesce(lkp.app_settings.setting_value, excluded.setting_value);

-- ---------- 2. what the public site may show about a counsellor ----------
create or replace view api.public_counsellors as
select t.id                as counsellor_id,
       btrim(t.full_name)  as full_name,
       t.specialty::text   as specialty,
       case t.specialty::text
           when 'counseling'    then 'استشارات'
           when 'mental_health' then 'صحة نفسية'
           when 'nutrition'     then 'تغذية'
           else 'استشارات' end                     as specialty_ar,
       case t.specialty::text
           when 'counseling'    then 'Counselling'
           when 'mental_health' then 'Mental health'
           when 'nutrition'     then 'Nutrition'
           else 'Counselling' end                  as specialty_en,
       nullif(btrim(coalesce(t.description, '')), '') as description,
       t.photo_path,
       t.accepts_individual,
       t.accepts_couple,
       t.min_age,
       t.max_age,
       t.married_only,
       core.hourly_price_on(t.id, 'individual', current_date) as price_individual,
       core.hourly_price_on(t.id, 'couple',     current_date) as price_couple
from core.therapists t
where t.is_active
  and t.archived_at is null
  and btrim(t.full_name) <> '';
-- NOTE: no phone, no e-mail, no national id, no schedule, no share, no beneficiary data. Display fields only.
revoke all on api.public_counsellors from public;
grant select on api.public_counsellors to anon, authenticated;

comment on view api.public_counsellors is
    'The public site: an active counsellor''s name, photo and what a visitor needs to choose. No contact or financial data.';

-- ---------- 3. the two numbers reach the site through the same public row ----------
create or replace view api.public_site_info as
select coalesce(nullif(btrim((select setting_value from lkp.app_settings where setting_key = 'OrganizationName')), ''), '') as org_name,
       nullif(btrim((select setting_value from lkp.app_settings where setting_key = 'ContactPhone')), '')        as phone,
       nullif(btrim((select setting_value from lkp.app_settings where setting_key = 'ContactWhatsapp')), '')     as whatsapp,
       nullif(btrim((select setting_value from lkp.app_settings where setting_key = 'ContactAddress')), '')      as address,
       coalesce(nullif(btrim((select setting_value from lkp.app_settings where setting_key = 'BookingNote')), ''),
                'الحجز والدفع بيتم مع المركز مباشرة.') as booking_note,
       nullif(regexp_replace(coalesce((select setting_value from lkp.app_settings where setting_key = 'CoursesWhatsapp'), ''), '[^0-9]', '', 'g'), '')     as courses_whatsapp,
       nullif(regexp_replace(coalesce((select setting_value from lkp.app_settings where setting_key = 'CounsellingWhatsapp'), ''), '[^0-9]', '', 'g'), '') as counselling_whatsapp;
grant select on api.public_site_info to anon, authenticated;

-- ---------- 4. the counsellor photos ----------
-- The bucket stays PRIVATE. A visitor may read one object only if that object is the photo of an ACTIVE
-- counsellor — decided by a SECURITY DEFINER function, so the visitor never needs any right on the tables.
create or replace function api.fn_public_counsellor_photo(p_name text) returns boolean
language sql stable security definer set search_path = '' as $$
    select exists (
        select 1 from core.therapists t
        where t.photo_path = p_name
          and t.is_active
          and t.archived_at is null)
$$;
revoke all on function api.fn_public_counsellor_photo(text) from public;
grant execute on function api.fn_public_counsellor_photo(text) to anon, authenticated;

do $storage$
begin
    if to_regclass('storage.objects') is null then
        raise notice 'No Storage in this database: skipped the photo policy (nothing else to do).';
        return;
    end if;
    if not exists (select 1 from storage.buckets where id = 'center-counselor-photos') then
        raise notice 'The bucket center-counselor-photos does not exist here: skipped the photo policy.';
        return;
    end if;
    -- only the photos of active counsellors, only this bucket, and only reading
    if not exists (select 1 from pg_policies
                   where schemaname = 'storage' and tablename = 'objects' and policyname = 'counsellor_photos_public_read') then
        execute $p$create policy counsellor_photos_public_read on storage.objects for select to anon, authenticated
                 using (bucket_id = 'center-counselor-photos' and api.fn_public_counsellor_photo(name))$p$;
    end if;
    raise notice 'Photo policy ready: visitors can read the photos of active counsellors only.';
end $storage$;

-- ---------- 5. check ----------
do $$
declare v_c integer; v_courses text; v_cns text;
begin
    select count(*) into v_c from api.public_counsellors;
    select courses_whatsapp, counselling_whatsapp into v_courses, v_cns from api.public_site_info;
    raise notice 'public counsellors: % | courses whatsapp: % | counselling whatsapp: %',
        v_c, coalesce(v_courses, '(not set)'), coalesce(v_cns, '(not set — set CounsellingWhatsapp)');
    if v_c = 0 then
        raise notice 'NOTE: no counsellor is active yet, so the counsellors section will be empty until you activate them.';
    end if;
    raise notice 'MIGRATION 4 COMPLETE.';
end $$;

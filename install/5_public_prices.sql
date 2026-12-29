-- =====================================================================================================
--  install/5_public_prices.sql — أسعار الجلسات على الموقع العام (يتشغّل بعد 4_public_site_counsellors)
-- -----------------------------------------------------------------------------------------------------
--  api.public_counsellors كانت بتحسب السعر بـ core.hourly_price_on(..., current_date):
--    * الدالة security invoker، فبتتنفّذ بصلاحيات الزائر (anon)، وRLS على core.therapist_prices
--      مسموح للمستخدمين المسجّلين بس -> الدالة ترجّع NULL من غير خطأ، والموقع يقول «السعر مش منشور».
--    * وcurrent_date هي UTC في PostgREST، بينما شاشات المركز بتستخدم تاريخ القاهرة.
--  الحل: دالة api.public_counsellor_price (security definer، بتاريخ القاهرة) والعرض يستخدمها.
--
--  آمن لو اشتغل أكتر من مرة.
-- =====================================================================================================

-- ---------- 1. السعر للزائر: دالة واحدة، security definer، بتاريخ القاهرة ----------
create or replace function api.public_counsellor_price(p_therapist uuid, p_type text)
returns numeric
language sql
stable
security definer
set search_path = ''
as $$
    select p.hourly_price
    from core.therapist_prices p
    where p.therapist_id = p_therapist
      and p.session_type::text = lower(btrim(coalesce(p_type, '')))
      -- نفس تاريخ شاشات المركز (util.center_tz() = 'Africa/Cairo')، مش تاريخ UTC
      and p.effective_from <= (now() at time zone 'Africa/Cairo')::date
    order by p.effective_from desc
    limit 1
$$;

comment on function api.public_counsellor_price(uuid, text) is
    'The session price a visitor may see: the newest price for that therapist and session type, effective on the centre''s today. Owner rights, so the public view never depends on the visitor''s RLS.';

revoke all on function api.public_counsellor_price(uuid, text) from public;
grant execute on function api.public_counsellor_price(uuid, text) to anon, authenticated;

-- ---------- 2. نفس العرض، بالسعر الصح ----------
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
       api.public_counsellor_price(t.id, 'individual') as price_individual,
       api.public_counsellor_price(t.id, 'couple')     as price_couple
from core.therapists t
where t.is_active
  and t.archived_at is null
  and btrim(t.full_name) <> '';
-- NOTE: no phone, no e-mail, no national id, no schedule, no share, no beneficiary data. Display fields only.

-- create or replace view بيمسح reloptions، فالتثبيت بعد الإنشاء مش قبله
alter view api.public_counsellors set (security_invoker = false);
revoke all on api.public_counsellors from public;
grant select on api.public_counsellors to anon, authenticated;

comment on view api.public_counsellors is
    'The public site: an active counsellor''s name, photo, what a visitor needs to choose, and the session price of each type they take. No contact or financial data.';

-- ---------- 3. الفحص: الزائر بيقرأ الأسعار فعلًا ----------
do $$
declare
    v_rows integer;
    v_priced integer;
    v_name text;
    v_ind numeric;
    v_cou numeric;
begin
    execute 'set local role anon';
    select count(*), count(price_individual) into v_rows, v_priced from api.public_counsellors;
    execute 'reset role';
    raise notice 'api.public_counsellors as a visitor: % row(s), % with a published individual price', v_rows, v_priced;

    select full_name, price_individual, price_couple into v_name, v_ind, v_cou
    from api.public_counsellors order by full_name limit 1;
    if v_name is not null then
        raise notice 'example: % -> individual %, couple %', v_name, coalesce(v_ind::text, 'NULL'), coalesce(v_cou::text, 'NULL');
    end if;
exception when others then
    execute 'reset role';
    raise notice 'FAILED reading api.public_counsellors as a visitor: %', sqlerrm;
end $$;

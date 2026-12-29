-- =====================================================================================================
--  merge_70 — الموقع العام: محتوى الصفحة الفاضي + صلاحيات الزائر
-- -----------------------------------------------------------------------------------------------------
--  1. api.public_courses كانت بترجّع gallery و questions = null لما صفحة الدورة تبقى من غير صور
--     أو من غير أسئلة (الـjsonb snapshot مش فيه المفتاح)، والموقع كان بيعتبرهم لستة فبيقع.
--     هنا بقوا [] دايمًا.
--  2. العروض العامة بتتثبّت على security_invoker = false (تشتغل بصلاحيات مالكها) — لأن
--     create or replace view بيمسح reloptions، فأي rebuild بيفقد الإعداد ده ويرجّع
--     42501 permission denied for function hourly_price_on للزائر.
--  3. بتدي anon و authenticated صلاحية تنفيذ الدوال اللي العروض العامة بتعتمد عليها فعلاً
--     (من pg_depend) — مش كل دوال core.
--
--  آمن لو اشتغل أكتر من مرة.
-- =====================================================================================================

-- ---------- 1. صفحة الدورة: الصور والأسئلة لستة فاضية مش null ----------
create or replace view api.public_courses as
SELECT c.id AS content_id, c.content_name, ct.type_name AS content_type, ct.name_ar AS content_type_ar,
       sg.segment_name, sg.name_ar AS segment_name_ar, c.segment_id,
       p.published ->> 'headline' AS headline, p.published ->> 'summary' AS summary, p.published ->> 'description' AS description,
       p.published ->> 'audience' AS audience, p.published ->> 'cover_path' AS cover_path,
       coalesce(p.published -> 'gallery', '[]'::jsonb) AS gallery,
       coalesce(p.published -> 'questions', '[]'::jsonb) AS questions, p.published_at,
       coalesce((SELECT jsonb_agg(jsonb_build_object('round_id', s.round_id, 'round_number', s.round_number, 'start_date', s.start_date,
                                                     'end_date', s.end_date, 'price', s.price, 'seats_left', s.seats_left,
                                                     'sessions_count', s.sessions_count, 'session_minutes', s.session_duration_minutes,
                                                     'leader_name', s.leader_name)
                                  ORDER BY s.start_date NULLS LAST, s.round_number)
                 FROM prg.vw_round_summary s
                 WHERE s.content_id = c.id AND s.is_active AND s.round_status_id IN (2, 3)
                   AND (s.end_date IS NULL OR s.end_date >= lkp.fn_today()) AND (s.seats_left IS NULL OR s.seats_left > 0)), '[]'::jsonb) AS open_rounds
FROM prg.course_pages p
JOIN prg.content c          ON c.id = p.content_id AND c.is_active
JOIN lkp.content_types ct   ON ct.id = c.content_type_id
JOIN lkp.segment_types sg   ON sg.id = c.segment_id
WHERE p.is_published;
GRANT SELECT ON api.public_courses TO anon, authenticated;

-- ---------- 2. العروض العامة تشتغل بصلاحيات مالكها ----------
do $$
declare r record;
begin
    for r in
        select c.relname
        from pg_class c
        join pg_namespace n on n.oid = c.relnamespace
        where n.nspname = 'api' and c.relkind = 'v' and c.relname like 'public\_%'
    loop
        execute format('alter view api.%I set (security_invoker = false)', r.relname);
        raise notice 'api.% : reads with its owner''s rights', r.relname;
    end loop;
end $$;

-- ---------- 3. صلاحية تنفيذ الدوال اللي العروض العامة بتعتمد عليها ----------
do $$
declare r record;
begin
    for r in
        select distinct p.oid::regprocedure as sig, n.nspname as sch
        from pg_class v
        join pg_namespace vn on vn.oid = v.relnamespace
             and vn.nspname = 'api' and v.relkind = 'v' and v.relname like 'public\_%'
        join pg_rewrite rw on rw.ev_class = v.oid
        join pg_depend d on d.objid = rw.oid
             and d.classid = 'pg_rewrite'::regclass and d.refclassid = 'pg_proc'::regclass
        join pg_proc p on p.oid = d.refobjid
        join pg_namespace n on n.oid = p.pronamespace
    loop
        execute format('grant usage on schema %I to anon, authenticated', r.sch);
        execute format('grant execute on function %s to anon, authenticated', r.sig);
        raise notice 'granted execute on % to anon and authenticated', r.sig;
    end loop;
end $$;

-- ---------- 4. الفحص: كل عرض عام يتقرأ فعلاً كزائر ----------
do $$
declare r record; v_count bigint;
begin
    for r in
        select c.relname
        from pg_class c
        join pg_namespace n on n.oid = c.relnamespace
        where n.nspname = 'api' and c.relkind = 'v' and c.relname like 'public\_%'
        order by 1
    loop
        begin
            execute 'set local role anon';
            execute format('select count(*) from api.%I', r.relname) into v_count;
            execute 'reset role';
            raise notice 'OK    api.% : a visitor reads % row(s)', r.relname, v_count;
        exception when others then
            execute 'reset role';
            raise notice 'FAILED api.% : %', r.relname, sqlerrm;
        end;
    end loop;
end $$;

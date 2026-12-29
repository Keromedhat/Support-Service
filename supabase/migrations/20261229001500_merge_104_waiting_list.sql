-- =============================================================================================
--  merge_104 — قائمة انتظار المشيرين: لوحة للأدمن، ترتيب بإيده، وخروج تلقائي عند أول جلسة
--
--  الجدول موجود أصلًا: booking.waiting_list (مستفيد + مشير + نوع جلسة + الحالة + تاريخ الانضمام).
--  الملف ده **مابيعملش جدول تاني** — بيوسّعه ويبني عليه:
--
--    1) عمود ترتيب (queue_position) — عشان تقدر تطلّع واحد فوق أو تنزّله تحت.
--    2) خروج تلقائي: أول ما تتسجل جلسة للمستفيد مع المشير ده، صفوفه في قائمته بتتحول «booked»
--       وبتختفي من اللوحة — من أي شاشة اتسجلت منها الجلسة.
--    3) ثلاث دوال للأدمن: اللوحة (كل مشير وعنده كام واقفين ومن إمتى)، قائمة مشير واحد بالترتيب،
--       وتحريك صف لفوق أو تحت.
--
--  الصلاحية: نفس باقي شاشات المركز (sst.fn_i_can('Counselling')). المشير نفسه مالوش حساب في
--  التطبيق، فمفيش طريق يشوف بيه القائمة.
--
--  آمن يتشغّل أكتر من مرة.
-- =============================================================================================
begin;

-- ---------------------------------------------------------------------------------------------
-- 1) عمود الترتيب
-- ---------------------------------------------------------------------------------------------
alter table booking.waiting_list add column if not exists queue_position integer;
create index if not exists waiting_queue_idx
    on booking.waiting_list (therapist_id, status, queue_position, created_at);

-- ---------------------------------------------------------------------------------------------
-- 2) الخروج التلقائي عند تسجيل جلسة
--    أي حجز جديد للمستفيد مع نفس المشير (حضر، لم يحضر، أو ملغي) يعني إنه خرج من قائمة الانتظار.
-- ---------------------------------------------------------------------------------------------
create or replace function booking.clear_waiting_on_booking() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
    update booking.waiting_list
       set status = 'booked'
     where beneficiary_id = new.beneficiary_id
       and therapist_id   = new.therapist_id
       and status in ('waiting', 'offered');
    return null;
end $$;

drop trigger if exists trg_clear_waiting_on_booking on booking.bookings;
create trigger trg_clear_waiting_on_booking after insert on booking.bookings
    for each row execute function booking.clear_waiting_on_booking();

-- ---------------------------------------------------------------------------------------------
-- 3) اللوحة: المشيرين اللي عندهم ناس واقفين، وكام، ومن إمتى
-- ---------------------------------------------------------------------------------------------
create or replace function api.cns_waiting_board()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
    if not sst.fn_i_can('Counselling') then
        return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.');
    end if;
    return lkp.fn_ok('Waiting board.', jsonb_build_object('rows', coalesce((
        select jsonb_agg(to_jsonb(x) order by x.waiting_count desc, x.since)
          from (select t.id as therapist_id, t.full_name, t.photo_path,
                       count(w.id) as waiting_count,
                       min(w.created_at) as since,
                       max(w.created_at) as latest
                  from core.therapists t
                  join booking.waiting_list w
                    on w.therapist_id = t.id and w.status in ('waiting', 'offered')
                 group by t.id, t.full_name, t.photo_path) x
    ), '[]'::jsonb)));
exception when others then
    return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- ---------------------------------------------------------------------------------------------
-- 4) قائمة مشير واحد، بالترتيب: اللي فوق الأول، وبعدين الأقدم انضمامًا
-- ---------------------------------------------------------------------------------------------
create or replace function api.cns_waiting_queue(p_therapist_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
    if not sst.fn_i_can('Counselling') then
        return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.');
    end if;
    return lkp.fn_ok('Waiting queue.', jsonb_build_object(
      'therapist_id', p_therapist_id,
      'therapist_name', (select t.full_name from core.therapists t where t.id = p_therapist_id),
      'rows', coalesce((
        select jsonb_agg(to_jsonb(x) order by x.position)
          from (select w.id as waiting_id,
                       w.beneficiary_id,
                       be.full_name as beneficiary_name,
                       p.person_code,
                       (select ph.phone from core.beneficiary_phones ph
                         where ph.beneficiary_id = be.id
                         order by ph.is_primary desc, ph.created_at limit 1) as phone,
                       w.session_type, w.kind, w.status, w.created_at,
                       row_number() over (order by coalesce(w.queue_position, 2147483647), w.created_at, w.id) as position
                  from booking.waiting_list w
                  join core.beneficiaries be on be.id = w.beneficiary_id
                  left join prg.persons p on p.id = be.person_id
                 where w.therapist_id = p_therapist_id and w.status in ('waiting', 'offered')) x
      ), '[]'::jsonb)));
exception when others then
    return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- ---------------------------------------------------------------------------------------------
-- 5) تحريك صف لفوق أو تحت: بيترقّم الكل من جديد بالترتيب الحالي، وبعدين بيتبدّل مع اللي جنبه
-- ---------------------------------------------------------------------------------------------
create or replace function api.cns_waiting_move(p_waiting_id uuid, p_direction integer)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
    v_therapist uuid;
    v_ids   uuid[];
    v_i     int;
    v_j     int;
    v_tmp   uuid;
    v_n     int;
    k       int;
begin
    if not sst.fn_i_can('Counselling') then
        return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.');
    end if;

    select w.therapist_id into v_therapist from booking.waiting_list w where w.id = p_waiting_id;
    if v_therapist is null then
        return lkp.fn_fail('not_found', 'Waiting row not found.');
    end if;

    select array_agg(w.id order by coalesce(w.queue_position, 2147483647), w.created_at, w.id)
      into v_ids
      from booking.waiting_list w
     where w.therapist_id = v_therapist and w.status in ('waiting', 'offered');

    v_n := coalesce(array_length(v_ids, 1), 0);
    v_i := array_position(v_ids, p_waiting_id);
    if v_i is null then
        return lkp.fn_fail('not_found', 'This row is not on the list any more.');
    end if;

    v_j := v_i + case when p_direction < 0 then -1 else 1 end;
    if v_j between 1 and v_n then
        v_tmp := v_ids[v_i];
        v_ids[v_i] := v_ids[v_j];
        v_ids[v_j] := v_tmp;
    end if;

    for k in 1 .. v_n loop
        update booking.waiting_list set queue_position = k where id = v_ids[k];
    end loop;

    return lkp.fn_ok(case when v_j between 1 and v_n then 'Moved.' else 'It is already at the end.' end,
                     jsonb_build_object('position', case when v_j between 1 and v_n then v_j else v_i end));
exception when others then
    return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- ---------------------------------------------------------------------------------------------
-- 6) الصلاحيات
-- ---------------------------------------------------------------------------------------------
revoke all on function api.cns_waiting_board(), api.cns_waiting_queue(uuid), api.cns_waiting_move(uuid, integer)
  from public, anon;
grant execute on function api.cns_waiting_board(), api.cns_waiting_queue(uuid), api.cns_waiting_move(uuid, integer)
  to authenticated, service_role;

commit;

-- =============================================================================================
--  ملاحظات:
--  • الإضافة للقائمة والقشط منها موجودين أصلًا: api.cns_waiting_add و api.cns_waiting_remove
--    (الشاشة بتستخدمهم زي ما هما).
--  • مستفيد واحد يقدر يكون واقف عند أكتر من مشير: الفهرس الفريد في الجدول (مستفيد + مشير + نوع)
--    بيسمح بكده، وده الصح — كل مشير له طابوره. أول جلسة مع مشير بتشيله من طابور المشير ده بس.
--  • «مستفيد جديد» هنا معناه: مفيش جلسة محضورة مع المشير ده. عمود kind بيتحدد لوحده في
--    booking.join_waiting_list: 'returning' لو ليه جلسة حضرت قبل كده في المركز، وإلا 'new'.
-- =============================================================================================

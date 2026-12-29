-- =============================================================================================
--  merge_97 — الحذف النهائي: مشير أو مستفيد، بشرط إن مفيش حاجة متعلقة بيه
--
--  الأرشفة موجودة (archived_at) وبتشيل السجل من القوايم وتسيبه في الحسابات. الملف ده بيعمل
--  حاجة تانية: حذف حقيقي للصف — بس **بس** لما السجل ميكونش عليه أي تاريخ:
--
--    المشير:   مفيش جلسات (حجوزات)، مفيش دفعات، مفيش تسويات، مفيش صفوف في قائمة الانتظار،
--              مفيش رسائل واتساب متسجلة. المواعيد والأسعار والتسجيلات الأسبوعية بتتشال معاه
--              (دي إعدادات مش تاريخ).
--    المستفيد: مفيش جلسات، مفيش دفعات، مفيش مخالفات، مفيش صفوف في قائمة الانتظار،
--              مفيش رسائل، ومفيش سجل تاني مدموج فيه. الموبايلات بتتشال معاه.
--
--  لو فيه أي حاجة من دي، الدالة بترفض وبتقولك عليه إيه بالظبط وبكام (عدد الجلسات، المبالغ،
--  التسويات، المخالفات) — وبتقولك تستخدم الأرشفة. الحذف عمره ما بيشيل تاريخ بالعافية.
--
--  الفحص جوّه الدالة نفسها، مش في الشاشة: أي حد بينادي الـ API مباشرة بيعدي على نفس الفحص.
--  الصلاحية: نفس صلاحية الأرشفة (core.record_archive_permissions) + صلاحية جزء الاستشارات.
--
--  آمن يتشغّل أكتر من مرة (create or replace).
-- =============================================================================================
begin;

-- ---------- 1) اللي متعلق بالمشير ----------
create or replace function core.cns_counsellor_dependents(p_therapist_id uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'sessions',    (select count(*) from booking.bookings b where b.therapist_id = p_therapist_id),
    'attended',    (select count(*) from booking.bookings b
                     where b.therapist_id = p_therapist_id and b.status = 'attended'),
    'payments',    (select coalesce(sum(p.amount), 0) from finance.payments p
                      join booking.bookings b on b.id = p.booking_id
                     where b.therapist_id = p_therapist_id and p.voided_at is null),
    'settlements', (select count(*) from finance.counselor_settlements s where s.therapist_id = p_therapist_id),
    'settled',     (select coalesce(sum(e.amount), 0) from finance.counselor_settlements s
                      join finance.expenses e on e.id = s.expense_id
                     where s.therapist_id = p_therapist_id),
    'waiting',     (select count(*) from booking.waiting_list w where w.therapist_id = p_therapist_id),
    'messages',    (select count(*) from comms.messages_log m where m.therapist_id = p_therapist_id),
    'checkins',    (select count(*) from booking.weekly_checkins c where c.therapist_id = p_therapist_id),
    'prices',      (select count(*) from core.therapist_prices pr where pr.therapist_id = p_therapist_id),
    'slots',       (select count(*) from core.availability a where a.therapist_id = p_therapist_id)
  );
$$;

-- ---------- 2) اللي متعلق بالمستفيد ----------
create or replace function core.cns_beneficiary_dependents(p_beneficiary_id uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'sessions',   (select count(*) from booking.bookings b where b.beneficiary_id = p_beneficiary_id),
    'attended',   (select count(*) from booking.bookings b
                    where b.beneficiary_id = p_beneficiary_id and b.status = 'attended'),
    'payments',   (select coalesce(sum(p.amount), 0) from finance.payments p
                     join booking.bookings b on b.id = p.booking_id
                    where b.beneficiary_id = p_beneficiary_id and p.voided_at is null),
    'outstanding',(select coalesce(sum(greatest(coalesce(b.amount_due, 0)
                        - coalesce((select sum(p2.amount) from finance.payments p2
                                     where p2.booking_id = b.id and p2.voided_at is null), 0), 0)), 0)
                     from booking.bookings b
                    where b.beneficiary_id = p_beneficiary_id and b.status = 'attended'),
    'violations', (select count(*) from booking.violations v where v.beneficiary_id = p_beneficiary_id),
    'waiting',    (select count(*) from booking.waiting_list w where w.beneficiary_id = p_beneficiary_id),
    'messages',   (select count(*) from comms.messages_log m where m.beneficiary_id = p_beneficiary_id),
    'merged_into_me', (select count(*) from core.beneficiaries x where x.merged_into = p_beneficiary_id),
    'phones',     (select count(*) from core.beneficiary_phones ph where ph.beneficiary_id = p_beneficiary_id)
  );
$$;

-- ---------- 3) حذف المشير ----------
create or replace function api.cns_counsellor_delete(p_therapist_id uuid)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  v_name text;
  v_dep  jsonb;
begin
  if not sst.fn_i_can('Counselling') then
    return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.');
  end if;
  -- الحذف النهائي أخطر من الأرشفة، فبياخد نفس صلاحيتها بالظبط
  if not coalesce((core.my_archive_permissions() ->> 'counselors')::boolean, false) then
    return lkp.fn_fail('ARCHIVE_PERMISSION_REQUIRED', 'You do not have the archive permission.');
  end if;

  select t.full_name into v_name from core.therapists t where t.id = p_therapist_id;
  if v_name is null then
    return lkp.fn_fail('RECORD_NOT_FOUND', 'Record not found.');
  end if;

  v_dep := core.cns_counsellor_dependents(p_therapist_id);

  if (v_dep ->> 'sessions')::int    > 0
     or (v_dep ->> 'payments')::numeric  > 0
     or (v_dep ->> 'settlements')::int  > 0
     or (v_dep ->> 'waiting')::int     > 0
     or (v_dep ->> 'messages')::int    > 0 then
    return jsonb_build_object(
      'ok', false,
      'code', 'HAS_HISTORY',
      'msg', 'This counsellor has history attached, so the record is kept. Archive it instead.',
      'full_name', v_name,
      'dependents', v_dep);
  end if;

  -- إعدادات بس (مش تاريخ): بتتشال مع الصف
  delete from core.availability       where therapist_id = p_therapist_id;
  delete from core.therapist_prices   where therapist_id = p_therapist_id;
  delete from booking.weekly_checkins where therapist_id = p_therapist_id;
  delete from core.therapists         where id = p_therapist_id;

  return lkp.fn_ok('Counsellor deleted.', jsonb_build_object('therapist_id', p_therapist_id, 'full_name', v_name));
exception when others then
  return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- ---------- 4) حذف المستفيد ----------
create or replace function api.cns_beneficiary_delete(p_beneficiary_id uuid)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  v_name text;
  v_dep  jsonb;
begin
  if not sst.fn_i_can('Counselling') then
    return lkp.fn_fail('not_allowed', 'You do not have access to the Counselling part.');
  end if;
  if not coalesce((core.my_archive_permissions() ->> 'beneficiaries')::boolean, false) then
    return lkp.fn_fail('ARCHIVE_PERMISSION_REQUIRED', 'You do not have the archive permission.');
  end if;

  select b.full_name into v_name from core.beneficiaries b where b.id = p_beneficiary_id;
  if v_name is null then
    return lkp.fn_fail('RECORD_NOT_FOUND', 'Record not found.');
  end if;

  v_dep := core.cns_beneficiary_dependents(p_beneficiary_id);

  if (v_dep ->> 'sessions')::int       > 0
     or (v_dep ->> 'payments')::numeric > 0
     or (v_dep ->> 'violations')::int  > 0
     or (v_dep ->> 'waiting')::int     > 0
     or (v_dep ->> 'messages')::int    > 0
     or (v_dep ->> 'merged_into_me')::int > 0 then
    return jsonb_build_object(
      'ok', false,
      'code', 'HAS_HISTORY',
      'msg', 'This beneficiary has history attached, so the record is kept. Archive it instead.',
      'full_name', v_name,
      'dependents', v_dep);
  end if;

  delete from core.beneficiary_phones where beneficiary_id = p_beneficiary_id;
  delete from core.beneficiaries      where id = p_beneficiary_id;

  return lkp.fn_ok('Beneficiary deleted.', jsonb_build_object('beneficiary_id', p_beneficiary_id, 'full_name', v_name));
exception when others then
  return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- ---------- 5) الصلاحيات ----------
revoke all on function core.cns_counsellor_dependents(uuid), core.cns_beneficiary_dependents(uuid)
  from public, anon, authenticated;
grant execute on function core.cns_counsellor_dependents(uuid), core.cns_beneficiary_dependents(uuid)
  to service_role;

revoke all on function api.cns_counsellor_delete(uuid), api.cns_beneficiary_delete(uuid) from public, anon;
grant execute on function api.cns_counsellor_delete(uuid), api.cns_beneficiary_delete(uuid)
  to authenticated, service_role;

commit;

-- =============================================================================================
--  بعد التشغيل، جرب بنفسك في SQL Editor (غيّر المعرف):
--
--    select core.cns_counsellor_dependents('<therapist uuid>');
--    select api.cns_counsellor_delete('<therapist uuid>');      -- بيرجع ok=false لو عليه تاريخ
--
--  ملاحظة: صف الشخص في prg.persons مابيتشالش — الشخص ممكن يكون ليه دور تاني في المركز.
--  الحذف بيشيل ملف المشير/المستفيد نفسه بس.
-- =============================================================================================

-- =============================================================================================
--  merge_112 — حذف شخص من شاشة الأشخاص (للمدير)
--
--  التعطيل موجود (is_active) وبيشيل الشخص من القوايم ويسيب كل سجلاته. الملف ده بيضيف الحذف
--  الحقيقي للصف — بس لما الشخص ميكونش عليه أي حاجة:
--
--    مفيش تسجيلات كورسات، مفيش إيصالات (فلوس)، مفيش ملف مشورة (مستفيد/مشير/أدمن)،
--    مفيش حساب موظف، مفيش مجموعات بيدرّسها، مفيش أبناء مسجلين عليه، ومفيش بند مالي مربوط بيه.
--
--  الموقع مش بيمسح سجلات الكورسات ولا الفلوس: قيود fin.ledger_entries عليها trigger بيرفض
--  الحذف (lkp.trg_no_delete) والتسجيل مربوط بالإيصال بمفتاح خارجي. فالشخص اللي عليه تاريخ
--  بيتحفظ، والدالة بترجع HAS_HISTORY ومعاها الأرقام، والشاشة بتقول للمدير يوقفه بدل ما يحذفه.
--
--  الفحص جوّه الدالة نفسها، مش في الشاشة. الصلاحية: مدير + دخول قسم الخدمة.
--  آمن يتشغّل أكتر من مرة (create or replace).
-- =============================================================================================
begin;

-- ---------- 1) اللي متعلق بالشخص ----------
create or replace function core.person_dependents(p_person_id integer)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'enrollments',  (select count(*) from prg.enrollments e where e.person_id = p_person_id),
    'active',       (select count(*) from prg.enrollments e
                      where e.person_id = p_person_id and e.is_active and e.status_id <> 5),
    'receipts',     (select count(*) from fin.ledger_entries l
                       join prg.enrollments e on e.id = l.enrollment_id
                      where e.person_id = p_person_id and not l.is_voided),
    'paid',         (select coalesce(sum(l.amount * f.sign_factor), 0)
                       from fin.ledger_entries l
                       join prg.enrollments e on e.id = l.enrollment_id
                       join lkp.cash_flow_types f on f.id = l.cash_flow_type_id
                      where e.person_id = p_person_id and not l.is_voided),
    'attendance',   (select count(*) from prg.attendance a
                       join prg.enrollments e on e.id = a.enrollment_id
                      where e.person_id = p_person_id),
    'applications', (select count(*) from stg.form_submissions s
                      where s.applicant_person_id = p_person_id or s.participant_person_id = p_person_id),
    'counselling',  (select count(*) from core.beneficiaries b where b.person_id = p_person_id)
                  + (select count(*) from core.therapists t where t.person_id = p_person_id)
                  + (select count(*) from core.admins a where a.person_id = p_person_id),
    'staff',        (select count(*) from sst.support_team s where s.person_id = p_person_id),
    'instructor',   (select count(*) from prg.rounds r where r.leader_person_id = p_person_id)
                  + (select count(*) from prg.sessions ss where ss.instructor_person_id = p_person_id),
    'children',     (select count(*) from prg.persons c where c.guardian_person_id = p_person_id),
    'categories',   (select count(*) from fin.categories k where k.linked_person_id = p_person_id),
    'attachments',  (select count(*) from prg.attachments at where at.person_id = p_person_id)
  );
$$;

-- ---------- 2) الحذف ----------
create or replace function prg.delete_person(p_person_id integer, p_by integer default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_name text; v_code text; v_dep jsonb;
begin
  if not sst.fn_has_access(p_by, 'Manager') then
    return lkp.fn_fail('manager_only', 'Only a manager can delete a person.');
  end if;

  select coalesce(nullif(p.name_en, ''), nullif(p.name_ar, ''), p.full_name), p.person_code
    into v_name, v_code
    from prg.persons p where p.id = p_person_id;
  if v_code is null then
    return lkp.fn_fail('person_not_found', 'Person not found.');
  end if;

  v_dep := core.person_dependents(p_person_id);
  if (v_dep ->> 'enrollments')::int  > 0
     or (v_dep ->> 'receipts')::int  > 0
     or (v_dep ->> 'counselling')::int > 0
     or (v_dep ->> 'staff')::int     > 0
     or (v_dep ->> 'instructor')::int > 0
     or (v_dep ->> 'children')::int  > 0
     or (v_dep ->> 'categories')::int > 0 then
    return jsonb_build_object(
      'ok', false,
      'code', 'HAS_HISTORY',
      'msg', 'This person has course or money records, so the record is kept. Deactivate the person instead.',
      'person_code', v_code,
      'full_name', v_name,
      'dependents', v_dep);
  end if;

  -- اللي بيتشال معاه: أدواره ومرفقاته. طلبات الموقع بتفضل زي ما هي، بس من غير ربط بالشخص.
  update stg.form_submissions set applicant_person_id   = null where applicant_person_id   = p_person_id;
  update stg.form_submissions set participant_person_id = null where participant_person_id = p_person_id;
  delete from prg.attachments  where person_id = p_person_id;
  delete from prg.person_roles where person_id = p_person_id;
  delete from prg.persons      where id        = p_person_id;

  return lkp.fn_ok('Person deleted.',
                   jsonb_build_object('person_id', p_person_id, 'person_code', v_code, 'full_name', v_name));
exception when others then
  return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

-- ---------- 3) الباب بتاع الموقع (api) ----------
create or replace function api.person_dependents(p_person_id integer)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if sst.fn_current_staff_id() is null then
    return lkp.fn_fail('sign_in_again', 'Please sign in again (unknown or disabled user).');
  end if;
  if not sst.fn_i_can_any(array['Service', 'Counselling', 'Manager']) then
    return lkp.fn_fail('not_allowed', 'You are not allowed to do this.');
  end if;
  return lkp.fn_ok('', core.person_dependents(p_person_id));
end $$;

create or replace function api.person_delete(p_person_id integer)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_me integer := sst.fn_current_staff_id();
begin
  if v_me is null then
    return lkp.fn_fail('sign_in_again', 'Please sign in again (unknown or disabled user).');
  end if;
  if not sst.fn_i_can('Service') then
    return lkp.fn_fail('no_service_access', 'You do not have access to the Service part.');
  end if;
  return prg.delete_person(p_person_id, v_me);
end $$;

revoke all on function core.person_dependents(integer) from public;
revoke all on function prg.delete_person(integer, integer) from public, anon, authenticated;
revoke all on function api.person_dependents(integer), api.person_delete(integer) from public, anon;
grant execute on function api.person_dependents(integer), api.person_delete(integer) to authenticated, service_role;
grant execute on function core.person_dependents(integer), prg.delete_person(integer, integer) to service_role;

notify pgrst, 'reload schema';

do $$
begin
    raise notice 'merge_112 COMPLETE - a person with no records can be deleted; a person with records is kept.';
end $$;

commit;

-- =============================================================================================
--  بعد التشغيل، جرب بنفسك في SQL Editor (غيّر الرقم):
--
--    select core.person_dependents(411);   -- الأرقام اللي متعلقة بالشخص
--    select api.person_delete(411);        -- بيرجع ok=false و HAS_HISTORY لو عليه تاريخ
--
--  ملاحظة: الفلوس عمرها ما بتتحذف في النظام ده. الشخص اللي عليه إيصالات بيتحفظ، والبديل
--  إنك تلغي الإيصال (void) وتوقف الشخص (is_active = false).
-- =============================================================================================

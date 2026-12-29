-- =============================================================================================
--  merge_75 — بكت "proofs" (صور إثباتات الدفع) + سياساته
--
--  شاشة المركز بترفع إثبات التحويل على بكت اسمه proofs، والبكت ده مش موجود في المشروع المدمج،
--  فكل رفع كان بيرجع Bucket not found. الملف ده بيعمله.
--
--  NOTE (English, for whoever reads this later): the bucket is private on purpose.
--  DO NOT make this bucket public. It holds payment proofs: a person's name, an amount
--  and a transfer reference. A public bucket means anyone holding a link can open
--  somebody else's transfer screenshot. Reading is limited to signed-in centre staff.
--
--  البكت **خاص** (public = false): دي صور إثباتات دفع فيها اسم الشخص ومبلغه،
--  مش صور تتفتح لأي حد باللينك. القراءة والكتابة لموظفي المركز المسجلين بس.
--
--  محروس بالكامل: تشغيله مرتين مش بيعمل خطأ، ولو المشروع مفيهوش Storage بيتخطى بهدوء.
-- =============================================================================================
begin;

-- ---------- 1) البكت ----------
do $storage$
begin
    if to_regclass('storage.buckets') is null then
        raise notice 'merge_75: مفيش Storage في القاعدة دي — تم تخطي البكت.';
        return;
    end if;
    if exists (select 1 from storage.buckets where id = 'proofs') then
        raise notice 'merge_75: البكت proofs موجود بالفعل — تم تخطيه.';
    else
        insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
        values ('proofs', 'proofs', false, 5242880,
                array['image/jpeg', 'image/png', 'image/webp', 'application/pdf']);
        raise notice 'merge_75: تم إنشاء البكت proofs (خاص، ٥ ميجا، صور و PDF).';
    end if;
end $storage$;

-- ---------- 2) السياسات ----------
do $pol$
begin
    if to_regclass('storage.objects') is null then
        raise notice 'merge_75: مفيش storage.objects — تم تخطي السياسات.';
        return;
    end if;

    execute $p$drop policy if exists proofs_read on storage.objects$p$;
    execute $p$drop policy if exists proofs_insert on storage.objects$p$;
    execute $p$drop policy if exists proofs_update on storage.objects$p$;
    execute $p$drop policy if exists proofs_delete on storage.objects$p$;

    -- القراءة: أي موظف داخل المركز (استشارات أو مدير)
    execute $p$create policy proofs_read on storage.objects for select to authenticated
             using (bucket_id = 'proofs' and (select sst.fn_i_can_any(array['Counselling', 'Manager'])))$p$;

    -- الرفع: نفس الموظفين
    execute $p$create policy proofs_insert on storage.objects for insert to authenticated
             with check (bucket_id = 'proofs' and (select sst.fn_i_can_any(array['Counselling', 'Manager'])))$p$;

    execute $p$create policy proofs_update on storage.objects for update to authenticated
             using (bucket_id = 'proofs' and (select sst.fn_i_can_any(array['Counselling', 'Manager'])))$p$;

    execute $p$create policy proofs_delete on storage.objects for delete to authenticated
             using (bucket_id = 'proofs' and (select sst.fn_i_can_any(array['Counselling', 'Manager'])))$p$;

    raise notice 'merge_75: سياسات proofs جاهزة (قراءة/رفع/تعديل/حذف لموظفي المركز).';
end $pol$;

-- ---------- 3) تأكيد ----------
do $$
declare v_public boolean;
begin
    if to_regclass('storage.buckets') is null then return; end if;
    select public into v_public from storage.buckets where id = 'proofs';
    raise notice 'merge_75 COMPLETE — proofs: %, public = %', (v_public is not null), coalesce(v_public::text, 'n/a');
end $$;

commit;

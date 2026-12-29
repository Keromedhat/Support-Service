-- =============================================================================================
--  merge_77 — the nine imported counsellor photos move into this project
--
--  اليوم التسعة مخزّنين كلينكات على مشروع Supabase القديم (dxurselenskgqbjbudqf). شغالين، بس لو
--  المشروع ده اتقفل أو اتمسح، الصور تختفي. الملف ده بيحوّلهم لمسارات نسبية جوه البكت بتاعك.
--
--  الملف **مش بيرفع الصور** — الرفع محتاج جلسة موظف أو مفتاح خدمة، وده حاجة تتعمل من لوحة
--  Supabase أو من شاشة المشيرين. الملف ده بيغيّر photo_path **بس بعد** ما يتأكد إن الملف
--  موجود فعلًا في storage.objects — يعني لو ملف مش مرفوع، سطره مش بيتغير وبيتقالك.
--
--  آمن يتشغّل أكتر من مرة. وفي الآخر جدول بيقول كل صف اتغيّر ولا لأ.
-- =============================================================================================
begin;

-- الصفوف اللي هتتغير: كل واحد بيتغير بس لو الصورة مرفوعة فعلًا
-- باسم ذكي: https://dxurselenskgqbjbudqf.supabase.co/storage/v1/object/public/center-counselor-photos/imports/df556d7c-7115-467b-8d88-c5f608976bb3-6d53159764559216.png
update core.therapists set photo_path = 'counsellors/df556d7c-7115-467b-8d88-c5f608976bb3-6d53159764559216.png'
 where id = 'c4b8d7e6-9773-4df5-8890-3453d20e7598'
   and exists (select 1 from storage.objects o
                where o.bucket_id = 'center-counselor-photos' and o.name = 'counsellors/df556d7c-7115-467b-8d88-c5f608976bb3-6d53159764559216.png');

-- سامح ساويرس: https://dxurselenskgqbjbudqf.supabase.co/storage/v1/object/public/center-counselor-photos/imports/555b7817-cd6c-4f78-aacf-7a9260f52c90-2292c17541c0c305.png
update core.therapists set photo_path = 'counsellors/555b7817-cd6c-4f78-aacf-7a9260f52c90-2292c17541c0c305.png'
 where id = '85ed7bec-f14e-4eda-aba2-7c3e6223a8b1'
   and exists (select 1 from storage.objects o
                where o.bucket_id = 'center-counselor-photos' and o.name = 'counsellors/555b7817-cd6c-4f78-aacf-7a9260f52c90-2292c17541c0c305.png');

-- غادة وجيه: https://dxurselenskgqbjbudqf.supabase.co/storage/v1/object/public/center-counselor-photos/imports/940087fa-165a-4993-840f-ec7974d27ec7-b61592efeaf8cd8e.png
update core.therapists set photo_path = 'counsellors/940087fa-165a-4993-840f-ec7974d27ec7-b61592efeaf8cd8e.png'
 where id = 'd13cbc67-e2df-4825-8b3d-cf49767b198c'
   and exists (select 1 from storage.objects o
                where o.bucket_id = 'center-counselor-photos' and o.name = 'counsellors/940087fa-165a-4993-840f-ec7974d27ec7-b61592efeaf8cd8e.png');

-- فادي خليفة: https://dxurselenskgqbjbudqf.supabase.co/storage/v1/object/public/center-counselor-photos/imports/3646d8c0-eaec-43cf-8b64-a19feb27d08e-8da0354459bfb8a9.png
update core.therapists set photo_path = 'counsellors/3646d8c0-eaec-43cf-8b64-a19feb27d08e-8da0354459bfb8a9.png'
 where id = 'f2fbbae9-4670-45c8-8bc8-bf0d7bf71244'
   and exists (select 1 from storage.objects o
                where o.bucket_id = 'center-counselor-photos' and o.name = 'counsellors/3646d8c0-eaec-43cf-8b64-a19feb27d08e-8da0354459bfb8a9.png');

-- مارسيل عجيب: https://dxurselenskgqbjbudqf.supabase.co/storage/v1/object/public/center-counselor-photos/imports/8a6ee0c7-21bb-4481-b078-915f78a6f1d5-ee7addecee4539e0.png
update core.therapists set photo_path = 'counsellors/8a6ee0c7-21bb-4481-b078-915f78a6f1d5-ee7addecee4539e0.png'
 where id = '6a4ed8ae-7c82-420c-a746-265bf1a8de44'
   and exists (select 1 from storage.objects o
                where o.bucket_id = 'center-counselor-photos' and o.name = 'counsellors/8a6ee0c7-21bb-4481-b078-915f78a6f1d5-ee7addecee4539e0.png');

-- ماري ذكي: https://dxurselenskgqbjbudqf.supabase.co/storage/v1/object/public/center-counselor-photos/imports/5f45bbee-23d8-49f8-af7a-1c0885c18ce1-ff7a02bb14278491.png
update core.therapists set photo_path = 'counsellors/5f45bbee-23d8-49f8-af7a-1c0885c18ce1-ff7a02bb14278491.png'
 where id = 'be6ff311-96d3-4364-99a3-0a476932e487'
   and exists (select 1 from storage.objects o
                where o.bucket_id = 'center-counselor-photos' and o.name = 'counsellors/5f45bbee-23d8-49f8-af7a-1c0885c18ce1-ff7a02bb14278491.png');

-- ماريز أبو غالي: https://dxurselenskgqbjbudqf.supabase.co/storage/v1/object/public/center-counselor-photos/imports/04dedf1a-9a7f-4e59-8979-33e10c5f7471-56dbba88e8ba4218.png
update core.therapists set photo_path = 'counsellors/04dedf1a-9a7f-4e59-8979-33e10c5f7471-56dbba88e8ba4218.png'
 where id = 'a78b9730-3d38-4ef1-8243-b082aa576322'
   and exists (select 1 from storage.objects o
                where o.bucket_id = 'center-counselor-photos' and o.name = 'counsellors/04dedf1a-9a7f-4e59-8979-33e10c5f7471-56dbba88e8ba4218.png');

-- مختارة فوزي: https://dxurselenskgqbjbudqf.supabase.co/storage/v1/object/public/center-counselor-photos/imports/cd517f60-eb9b-4ebe-8ed5-dc4577bec678-0b06f51171423a6e.png
update core.therapists set photo_path = 'counsellors/cd517f60-eb9b-4ebe-8ed5-dc4577bec678-0b06f51171423a6e.png'
 where id = '84c36648-f6d7-4292-99e3-efb76d8ece38'
   and exists (select 1 from storage.objects o
                where o.bucket_id = 'center-counselor-photos' and o.name = 'counsellors/cd517f60-eb9b-4ebe-8ed5-dc4577bec678-0b06f51171423a6e.png');

-- ميرهان سعد: https://dxurselenskgqbjbudqf.supabase.co/storage/v1/object/public/center-counselor-photos/imports/f753935a-5e26-4705-9817-d90d9b9301f4-e8e59f9a50bbdcd5.png
update core.therapists set photo_path = 'counsellors/f753935a-5e26-4705-9817-d90d9b9301f4-e8e59f9a50bbdcd5.png'
 where id = 'ec66f1b9-3e21-4b22-8b37-dcf665b7ec0f'
   and exists (select 1 from storage.objects o
                where o.bucket_id = 'center-counselor-photos' and o.name = 'counsellors/f753935a-5e26-4705-9817-d90d9b9301f4-e8e59f9a50bbdcd5.png');

-- تقرير: إيه اللي اتغيّر وإيه اللي لسه مستني رفع
select t.full_name,
       t.photo_path,
       case when t.photo_path like 'counsellors/%' then 'moved'
            when t.photo_path like 'http%' then 'still on the old project'
            else 'other' end as state
  from core.therapists t
 where t.id in ('c4b8d7e6-9773-4df5-8890-3453d20e7598','85ed7bec-f14e-4eda-aba2-7c3e6223a8b1','d13cbc67-e2df-4825-8b3d-cf49767b198c','f2fbbae9-4670-45c8-8bc8-bf0d7bf71244','6a4ed8ae-7c82-420c-a746-265bf1a8de44','be6ff311-96d3-4364-99a3-0a476932e487','a78b9730-3d38-4ef1-8243-b082aa576322','84c36648-f6d7-4292-99e3-efb76d8ece38','ec66f1b9-3e21-4b22-8b37-dcf665b7ec0f')
 order by t.full_name;

-- لو عايز ترجّع أي صف زي ما كان (عيّن اللي انت عايزه بس):
-- update core.therapists set photo_path = 'https://dxurselenskgqbjbudqf.supabase.co/storage/v1/object/public/center-counselor-photos/imports/df556d7c-7115-467b-8d88-c5f608976bb3-6d53159764559216.png' where id = 'c4b8d7e6-9773-4df5-8890-3453d20e7598';  -- باسم ذكي
-- update core.therapists set photo_path = 'https://dxurselenskgqbjbudqf.supabase.co/storage/v1/object/public/center-counselor-photos/imports/555b7817-cd6c-4f78-aacf-7a9260f52c90-2292c17541c0c305.png' where id = '85ed7bec-f14e-4eda-aba2-7c3e6223a8b1';  -- سامح ساويرس
-- update core.therapists set photo_path = 'https://dxurselenskgqbjbudqf.supabase.co/storage/v1/object/public/center-counselor-photos/imports/940087fa-165a-4993-840f-ec7974d27ec7-b61592efeaf8cd8e.png' where id = 'd13cbc67-e2df-4825-8b3d-cf49767b198c';  -- غادة وجيه
-- update core.therapists set photo_path = 'https://dxurselenskgqbjbudqf.supabase.co/storage/v1/object/public/center-counselor-photos/imports/3646d8c0-eaec-43cf-8b64-a19feb27d08e-8da0354459bfb8a9.png' where id = 'f2fbbae9-4670-45c8-8bc8-bf0d7bf71244';  -- فادي خليفة
-- update core.therapists set photo_path = 'https://dxurselenskgqbjbudqf.supabase.co/storage/v1/object/public/center-counselor-photos/imports/8a6ee0c7-21bb-4481-b078-915f78a6f1d5-ee7addecee4539e0.png' where id = '6a4ed8ae-7c82-420c-a746-265bf1a8de44';  -- مارسيل عجيب
-- update core.therapists set photo_path = 'https://dxurselenskgqbjbudqf.supabase.co/storage/v1/object/public/center-counselor-photos/imports/5f45bbee-23d8-49f8-af7a-1c0885c18ce1-ff7a02bb14278491.png' where id = 'be6ff311-96d3-4364-99a3-0a476932e487';  -- ماري ذكي
-- update core.therapists set photo_path = 'https://dxurselenskgqbjbudqf.supabase.co/storage/v1/object/public/center-counselor-photos/imports/04dedf1a-9a7f-4e59-8979-33e10c5f7471-56dbba88e8ba4218.png' where id = 'a78b9730-3d38-4ef1-8243-b082aa576322';  -- ماريز أبو غالي
-- update core.therapists set photo_path = 'https://dxurselenskgqbjbudqf.supabase.co/storage/v1/object/public/center-counselor-photos/imports/cd517f60-eb9b-4ebe-8ed5-dc4577bec678-0b06f51171423a6e.png' where id = '84c36648-f6d7-4292-99e3-efb76d8ece38';  -- مختارة فوزي
-- update core.therapists set photo_path = 'https://dxurselenskgqbjbudqf.supabase.co/storage/v1/object/public/center-counselor-photos/imports/f753935a-5e26-4705-9817-d90d9b9301f4-e8e59f9a50bbdcd5.png' where id = 'ec66f1b9-3e21-4b22-8b37-dcf665b7ec0f';  -- ميرهان سعد

commit;

-- =============================================================================================
--  merge_80 — الصور التسعة اترفعت في جذر البكت، مش جوه مجلد counsellors
--
--  merge_77 كان بيدوّر على counsellors/<file>، فمكانش هيلاقي حاجة. الملف ده بيحوّل photo_path
--  لاسم الملف بس (من غير مجلد) — وده اللي بيخلي الرابط يبقى
--  .../storage/v1/object/public/center-counselor-photos/<file>
--
--  القاعدة: الصف بيتغيّر **بس** لو:
--    1) photo_path بتاعه لسه لينك على المشروع القديم dxurselenskgqbjbudqf، و
--    2) فيه ملف بنفس الاسم موجود فعلًا في storage.objects في جذر البكت.
--  أي صف تاني — بما فيهم الست صور اللي انت رفعتهم بنفسك في مجلد counsellors — مابيتلمسش.
--
--  آمن يتشغّل أكتر من مرة: بعد أول مرة الصفوف بقت أسماء ملفات مش لينكات، فمش هتتطابق تاني.
--  في الآخر صف واحد بالأرقام + جدول بكل مشير وصورة وصورته في أنهي حالة.
-- =============================================================================================
begin;

with targets as (
  select t.id,
         regexp_replace(t.photo_path, '^.*/', '') as fname
    from core.therapists t
   where t.photo_path like '%dxurselenskgqbjbudqf%'
     and coalesce(t.photo_path, '') <> ''
),
ready as (
  select tg.id, tg.fname
    from targets tg
   where exists (select 1 from storage.objects o
                  where o.bucket_id = 'center-counselor-photos'
                    and o.name = tg.fname)
)
update core.therapists t
   set photo_path = r.fname
  from ready r
 where t.id = r.id;

-- صف واحد بالأرقام
select
  (select count(*) from core.therapists t
    where t.photo_path not like 'http%'
      and t.photo_path not like '%/%'
      and exists (select 1 from storage.objects o
                   where o.bucket_id = 'center-counselor-photos' and o.name = t.photo_path)) as at_bucket_root,
  (select count(*) from core.therapists where photo_path like '%dxurselenskgqbjbudqf%')            as still_on_old_project,
  (select count(*) from core.therapists where photo_path like 'counsellors/%')                     as in_counsellors_folder,
  (select count(*) from core.therapists where coalesce(photo_path, '') = '')                       as no_photo;

-- التفصيل: كل مشير ليه صورة، وحالته
select t.full_name,
       t.photo_path,
       case when t.photo_path like '%dxurselenskgqbjbudqf%' then 'still on the old project — file not at the bucket root'
            when t.photo_path like 'counsellors/%'           then 'in the counsellors folder (left alone)'
            when t.photo_path not like '%/%'                 then 'at the bucket root'
            else 'other' end as state
  from core.therapists t
 where coalesce(t.photo_path, '') <> ''
 order by state, t.full_name;

commit;

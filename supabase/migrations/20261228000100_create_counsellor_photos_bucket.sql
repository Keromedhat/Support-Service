-- Counsellor photo storage: the bucket the staff app uploads into.
-- Safe to run more than once.

insert into storage.buckets (id, name, public)
values ('center-counselor-photos', 'center-counselor-photos', true)
on conflict (id) do update set public = true;

drop policy if exists "counsellor photos read" on storage.objects;
create policy "counsellor photos read" on storage.objects
  for select
  using (bucket_id = 'center-counselor-photos');

drop policy if exists "counsellor photos upload" on storage.objects;
create policy "counsellor photos upload" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'center-counselor-photos');

drop policy if exists "counsellor photos update" on storage.objects;
create policy "counsellor photos update" on storage.objects
  for update to authenticated
  using (bucket_id = 'center-counselor-photos')
  with check (bucket_id = 'center-counselor-photos');

drop policy if exists "counsellor photos delete" on storage.objects;
create policy "counsellor photos delete" on storage.objects
  for delete to authenticated
  using (bucket_id = 'center-counselor-photos');

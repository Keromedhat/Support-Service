-- reschedule, waive a violation, merge a duplicate, read a beneficiary summary. Rolls back.
begin;
select set_config('request.jwt.claims', json_build_object('sub',(select auth_user_id from sst.support_team where username='counselling1'),'role','authenticated')::text, true);
select set_config('role','authenticated',true);

-- a counsellor with a slot every day so a reschedule has somewhere to go
do $$ declare v_th uuid; v_loc uuid; begin
  select id into v_th from core.therapists order by full_name limit 1;
  update core.therapists set phone = coalesce(phone,'201000000777'), is_active = true where id = v_th;
  insert into core.therapist_prices (therapist_id, session_type, hourly_price, effective_from)
  values (v_th,'individual',300,current_date-10) on conflict do nothing;
  select id into v_loc from core.locations order by name limit 1;
  for i in 0..6 loop
    insert into core.availability (therapist_id, location_id, kind, weekday, start_time, end_time)
    values (v_th, v_loc, 'weekly', i, '08:00', '20:00');
  end loop;
end $$;

select api.cns_booking_create((select id from core.beneficiaries where is_active limit 1),
                              (select id from core.therapists where is_active limit 1),
                              'individual', ((current_date+2)+time '09:00') at time zone 'Africa/Cairo', 60) as created \gset
select (:'created'::jsonb->>'booking_id') as b \gset

select api.cns_booking_reschedule(:'b'::uuid, ((current_date+3)+time '12:00') at time zone 'Africa/Cairo') as rescheduled;
select api.cns_booking_cancel(:'b'::uuid, 'beneficiary', 'test') as cancelled_late;
select api.cns_violation_waive(:'b'::uuid, 'عذر مقبول') as waived;
select api.cns_beneficiary_summary((select id from core.beneficiaries where is_active limit 1)) as summary;
rollback;

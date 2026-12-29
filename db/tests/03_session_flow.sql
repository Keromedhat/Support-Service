-- one session from booking to money, run as the counselling account (rolls back at the end)
begin;
do $$ declare v_th uuid; v_loc uuid; begin
  select t.id into v_th from core.therapists t order by t.full_name limit 1;
  update core.therapists set phone = coalesce(phone,'201000000001'), is_active = true where id = v_th;
  insert into core.therapist_prices (therapist_id, session_type, hourly_price, effective_from)
  values (v_th,'individual',300,current_date-10) on conflict do nothing;
  select a.location_id into v_loc from core.availability a where a.therapist_id = v_th limit 1;
  if v_loc is null then
    select id into v_loc from core.locations order by name limit 1;
    insert into core.availability (therapist_id, location_id, kind, weekday, start_time, end_time)
    values (v_th, v_loc, 'weekly', extract(dow from (current_date+1))::smallint, '09:00','17:00');
  end if;
end $$;

select set_config('request.jwt.claims', json_build_object('sub',(select auth_user_id from sst.support_team where username='counselling1'),'role','authenticated')::text, true);
select set_config('role','authenticated',true);

create temp table b as
select api.cns_booking_create((select id from core.beneficiaries where is_active and person_id is not null limit 1),
                              (select id from core.therapists where is_active limit 1),
                              'individual', ((current_date+1)+time '10:00') at time zone 'Africa/Cairo', 60) as r;

select (r->>'ok') as booked, (r->>'booking_id') as booking_id from b;

select api.cns_booking_confirm(((select r from b)->>'booking_id')::uuid) as confirmed;
select api.cns_booking_attend(((select r from b)->>'booking_id')::uuid, true) as attended;
select api.cns_payment_add(((select r from b)->>'booking_id')::uuid, 300, 'cash', 'test') as paid;
select api.cns_payment_add(((select r from b)->>'booking_id')::uuid, 500, 'cash', 'too much') as overpaid;
select api.cns_settlement_add((select id from core.therapists where is_active limit 1), 100000, 'cash', current_date, 'x') as settlement_overpaid;

-- the counselling account reads the money through its own api view, not the courses' cash book
select m.amount, m.cash_flow_type_id, m.receipt_number, (m.counselling_booking_id is not null) as tagged_with_session
from api.cns_money m where m.source_table = 'payments';

select (select count(*) from api.cns_money) as counselling_rows_in_the_one_cash_book;
rollback;

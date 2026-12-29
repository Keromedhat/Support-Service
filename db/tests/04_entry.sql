-- Every data-entry path, run as the account that owns it. Rolls back at the end.
begin;
select set_config('request.jwt.claims', json_build_object('sub',(select auth_user_id from sst.support_team where username=:'u'),'role','authenticated')::text, true);
select set_config('role','authenticated',true);

-- 1. a new counsellor with a phone and two prices -------------------------------------------------
select api.cns_counsellor_create('د/ تجربة مستشار', '01000000099', 350, 400, 60, true, false) as counsellor_created \gset
select (:'counsellor_created'::jsonb->>'therapist_id') as th \gset

-- activating without a slot must be refused
select api.cns_counsellor_set_active(:'th'::uuid, true) as activate_without_slot;

-- a weekly slot, then activation
select (select id from api.cns_locations limit 1) as loc \gset
select api.cns_availability_add(:'th'::uuid, :'loc'::uuid, 'weekly',
         extract(dow from (current_date + 7))::integer, null, '10:00', '18:00') as slot_added;
select api.cns_counsellor_set_active(:'th'::uuid, true) as activated;

-- a second price with its own effective date, and an edit of the phone
select api.cns_price_set(:'th'::uuid, 'couple', 450, current_date + 30, 'سعر جديد') as price_set;
select api.cns_counsellor_update(:'th'::uuid, p_phone := '01000000100', p_share_percent := 55) as counsellor_edited;

-- 2. a new beneficiary with a phone ---------------------------------------------------------------
select api.cns_beneficiary_create('مستفيد تجربة', '01000000101', 33, true, null) as beneficiary_created \gset
select (:'beneficiary_created'::jsonb->>'beneficiary_id') as ben \gset
select api.cns_phone_add(:'ben'::uuid, '01000000102', 'guardian', false) as phone_added;
select api.cns_beneficiary_update(:'ben'::uuid, p_notes := 'ملاحظة') as beneficiary_edited;

-- 3. the waiting list: add, offer, book from it ----------------------------------------------------
select api.cns_waiting_add(:'ben'::uuid, :'th'::uuid, 'individual') as waiting_added \gset
select (:'waiting_added'::jsonb->>'waiting_id') as w \gset
select api.cns_waiting_set_status(:'w'::uuid, 'offered') as offered;

select api.cns_waiting_book(:'w'::uuid, ((current_date + 7) + time '11:00') at time zone 'Africa/Cairo', 60) as booked_from_waiting;

select w.status as waiting_status, b.status as booking_status, b.starts_at
from booking.waiting_list w
join booking.bookings b on b.beneficiary_id = w.beneficiary_id and b.therapist_id = w.therapist_id
where w.id = :'w'::uuid;

rollback;

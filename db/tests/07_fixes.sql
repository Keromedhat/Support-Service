-- Every parity-audit item that lives in the database, exercised as the app calls it. Rolls back.
begin;
select set_config('request.jwt.claims', json_build_object('sub',(select auth_user_id from sst.support_team where username='combined1'),'role','authenticated')::text, true);
select set_config('role','authenticated',true);

-- A) the category tree carries its department -------------------------------------------------------
select (select count(*) from api.category_paths where department_id = 2) as cns_paths,
       (select count(*) from api.categories   where department_id = 2) as cns_rows,
       (select count(*) from api.category_paths where department_id = 1) as svc_paths;

-- B) a course payment ------------------------------------------------------------------------------
select api.course_create_with_first_round('كورس دفع', 1, 2, 800, p_max_capacity := 15, p_sessions_count := 6,
        p_session_duration_minutes := 90, p_form_choice_label := 'كورس دفع - دفعة ١', p_round_status_id := 2) as course \gset
select (:'course'::jsonb->>'content_id') as cid, (:'course'::jsonb->>'round_id') as rid \gset
select api.person_create('Pay Test Student', '01000000300', p_name_ar := 'طالب دفع تجربة', p_name_en := 'Pay Test Student',
        p_birth_date := '1994-05-05', p_gender := 'F') as person \gset
select (:'person'::jsonb->>'person_id') as pid \gset
select api.enrollment_create(:'pid'::int, :'rid'::int) as enrollment \gset
select (:'enrollment'::jsonb->>'enrollment_id') as eid \gset
select category_id as cat from api.category_paths
 where department_id = 1 and cash_flow_type_id = 1 and content_id = :'cid'::int limit 1 \gset
select api.ledger_create(p_category_id := :'cat'::int, p_amount := 800, p_payment_method_id := 1, p_entry_date := current_date,
        p_receipt_number := 'R-TEST-1', p_department_id := 1, p_round_id := :'rid'::int, p_enrollment_id := :'eid'::int) as course_payment;

-- C) counselling: a counsellor with price, slots, an exception, an apology ---------------------------
select api.cns_counsellor_create('مستشار تجربة', '201000000901', p_price_individual := 300, p_price_couple := 450,
        p_share_percent := 60, p_accepts_couple := true, p_married_only := false) as counsellor \gset
select (:'counsellor'::jsonb->>'therapist_id') as th \gset
select api.cns_availability_add(:'th'::uuid, (select id from core.locations order by name limit 1), 'weekly',
        p_weekday := 1, p_start_time := '09:00', p_end_time := '17:00') as slot;
do $$ declare d int; begin
  for d in 0..6 loop
    perform api.cns_availability_add((select therapist_id from api.cns_therapist_detail where full_name = 'مستشار تجربة'),
        (select id from core.locations order by name limit 1), 'weekly', p_weekday := d, p_start_time := '09:00', p_end_time := '20:00');
  end loop;
end $$;
select api.cns_availability_add(:'th'::uuid, (select id from core.locations order by name limit 1), 'exception_open',
        p_on_date := current_date + 30, p_start_time := '09:00', p_end_time := '12:00') as exception_open;
select api.cns_availability_add(:'th'::uuid, (select id from core.locations order by name limit 1), 'exception_off',
        p_on_date := current_date + 31) as exception_off;
select api.cns_counsellor_set_active(:'th'::uuid, true) as activated;
select api.cns_price_set(:'th'::uuid, 'individual', 350, current_date + 1, 'زيادة') as price_changed;
select price_individual as price_today, slots_count, price_couple from api.cns_therapist_detail where therapist_id = :'th'::uuid;

-- D) the new-booking flow: who can take it, and when is the therapist free --------------------------
select (select id from core.beneficiaries where is_active limit 1) as ben \gset
select (:'ben'::uuid)::text as ben_txt \gset
select api.cns_matching_therapists(:'ben'::uuid, 'individual', ((current_date+7)+time '10:00') at time zone 'Africa/Cairo') as matching;
select api.cns_free_slots(:'th'::uuid, current_date+7, current_date+7, 60, 30) as free_slots;

-- E) booking, paying with a method and a proof, correcting attendance, rescheduling -----------------
select api.cns_booking_create(:'ben'::uuid, :'th'::uuid, 'individual',
        ((current_date+7)+time '10:00') at time zone 'Africa/Cairo', 60) as booking \gset
select (:'booking'::jsonb->>'booking_id') as b \gset
select api.cns_booking_confirm(:'b'::uuid) as confirmed;
select api.cns_booking_reschedule(:'b'::uuid, ((current_date+8)+time '11:00') at time zone 'Africa/Cairo') as rescheduled;
select api.cns_booking_attend(:'b'::uuid, true) as attended;
select api.cns_payment_add2(:'b'::uuid, 100, 'transfer') as transfer_without_proof;
select api.cns_payment_add2(:'b'::uuid, 100, 'transfer', '/proof/transfer-1.png') as transfer_with_proof \gset
select (:'transfer_with_proof'::jsonb->>'payment_id') as pay \gset
select api.cns_attendance_correct(:'b'::uuid, 'no_show', 'المستفيد لم يحضر') as corrected_blocked;
select api.cns_void('payment', :'pay'::uuid, 'تصحيح حضور') as payment_voided;
select api.cns_attendance_correct(:'b'::uuid, 'no_show', 'المستفيد لم يحضر') as corrected;
select api.cns_attendance_correct(:'b'::uuid, 'attended', 'تصحيح') as corrected_back;

-- F) money out, donations, transfers, voids, allocation ---------------------------------------------
select api.cns_expense_add('مصروفات المركز', 250, 'cash', 'مستلزمات', '/receipts/r1.pdf') as expense \gset
select (:'expense'::jsonb->>'expense_id') as exp \gset
select api.cns_donation_add(500, 'cash', 'فاعل خير', null, 'تبرع') as donation \gset
select (:'donation'::jsonb->>'donation_id') as don \gset
select api.cns_transfer_add((select account_id from api.cns_accounts where type = 'cash'),
                            (select account_id from api.cns_accounts where type = 'bank'), 200, 'تحويل') as transfer;
select api.cns_allocate_donation(:'don'::uuid, :'b'::uuid, 100) as allocated;
select api.cns_void('expense', :'exp'::uuid, 'خطأ في التسجيل') as voided_expense;

-- G) beneficiaries: notes, guardian, phones, merge, violations, archive -----------------------------
select api.cns_beneficiary_create('مستفيد تجربة', '201000000902', 30, true, 'ولي أمر') as new_ben \gset
select (:'new_ben'::jsonb->>'beneficiary_id') as nb \gset
select api.cns_beneficiary_update(:'nb'::uuid, p_notes := 'ملاحظة', p_guardian := 'ولي أمر جديد', p_age := 31) as ben_updated;
select api.cns_phone_add(:'nb'::uuid, '201000000903', 'guardian', true) as phone_added;
select api.cns_beneficiary_merge(:'nb'::uuid, :'ben'::uuid, 'تكرار') as merged;
select (select count(*) from api.cns_violations) as violations_visible;
select (select count(*) from api.cns_my_permissions where can_archive_beneficiaries and can_archive_counsellors) as archive_ok;
select api.cns_archive('beneficiary', :'ben'::uuid, true) as archived_ben \gset
select (:'archived_ben'::jsonb->>'ok') as archived_ok \gset
select api.cns_archive('beneficiary', :'ben'::uuid, false) as unarchived;

-- H) a late cancellation by the beneficiary: the ban date, then a waive -----------------------------
select api.cns_booking_create(:'ben'::uuid, :'th'::uuid, 'individual',
        (current_date + 1 + time '09:30') at time zone 'Africa/Cairo', 60) as late_booking \gset
select api.cns_booking_confirm((:'late_booking'::jsonb->>'booking_id')::uuid) as late_confirmed;
select (:'late_booking'::jsonb->>'booking_id') as lb \gset
select api.cns_booking_cancel(:'lb'::uuid, 'beneficiary', 'ظرف') as late_cancel;
select api.cns_booking_cancel(:'lb'::uuid, 'beneficiary', 'ظرف') as cancel_twice;
select (select max(ban_until) from api.cns_violations) as ban_until;
select (select violation_id from api.cns_violations where booking_id = :'lb'::uuid and waived_at is null limit 1) as vid \gset
select api.cns_violation_waive_by_id(:'vid'::uuid, 'عذر') as waived_by_id;

-- I) the waiting list: add, offer, book, remove ------------------------------------------------------
select api.cns_waiting_add(:'ben'::uuid, :'th'::uuid, 'individual') as waiting \gset
select (:'waiting'::jsonb->>'waiting_id') as w \gset
select api.cns_waiting_set_status(:'w'::uuid, 'offered') as offered;
select api.cns_waiting_book(:'w'::uuid, ((current_date+9)+time '10:00') at time zone 'Africa/Cairo', 60) as booked_from_waiting;
select api.cns_waiting_add(:'ben'::uuid, :'th'::uuid, 'individual') as waiting2 \gset
select (:'waiting2'::jsonb->>'waiting_id') as w2 \gset
select api.cns_waiting_remove(:'w2'::uuid) as waiting_removed;

-- J) an apology: cancel a window and see the affected bookings --------------------------------------
select api.cns_therapist_apology(:'th'::uuid, ((current_date+7)+time '00:00') at time zone 'Africa/Cairo',
        ((current_date+10)+time '00:00') at time zone 'Africa/Cairo', 'سفر') as apology;

-- K) the audit log, the reports, the staff role ------------------------------------------------------
select (select count(*) from api.cns_activity) as audit_rows;
select api.cns_report_summary(current_date - 60, current_date) as report_summary \gset
select api.cns_trends() as trends \gset
select api.cns_share_summary(current_date - 60, current_date) as share_summary \gset
select api.combined_report(current_date - 60, current_date) as combined \gset
select (select staff_id from api.staff_list where username = 'service4') as sid \gset
select (select access_role from api.staff_list where username = 'service4') as role_before;
select api.staff_set_role(:'sid'::int, 'combined') as role_set;
select api.staff_set_role(:'sid'::int, 'support_service') as role_back;
select (select access_role from api.staff_list where username = 'service4') as role_after;
select api.staff_set_role(:'sid'::int, 'nonsense') as role_invalid;

rollback;

-- A course discount end to end: request, approve, pay the discounted price, and read the figures.
-- Rolls back.
begin;
-- the two accounts, read before the role switch (the app itself never reads sst directly)
select (select auth_user_id from sst.support_team where username='combined1') as mgr \gset
select (select auth_user_id from sst.support_team where username='service1') as svc \gset
-- the manager opens the course and its first round
select set_config('request.jwt.claims', json_build_object('sub', :'mgr'::uuid, 'role','authenticated')::text, true);
select set_config('role','authenticated',true);

select api.course_create_with_first_round('كورس خصم', 1, 2, 900, p_max_capacity := 10, p_sessions_count := 4,
        p_session_duration_minutes := 60, p_form_choice_label := 'كورس خصم - دفعة ١', p_round_status_id := 2) as course \gset
select (:'course'::jsonb->>'content_id') as cid, (:'course'::jsonb->>'round_id') as rid \gset
select api.person_create('Discount Student', '01000000400', p_name_ar := 'طالب خصم محمد', p_name_en := 'Discount Student Name',
        p_birth_date := '1996-03-03', p_gender := 'M') as person \gset
select (:'person'::jsonb->>'person_id') as pid \gset
select api.enrollment_create(:'pid'::int, :'rid'::int) as enrollment \gset
select (:'enrollment'::jsonb->>'enrollment_id') as eid \gset
select agreed_price, discount_amount, net_price, discount_reason from api.enrollment_balances where enrollment_id = :'eid'::int;

-- the receptionist asks for 700 instead of 900
select set_config('request.jwt.claims', json_build_object('sub', :'svc'::uuid, 'role','authenticated')::text, true);
select api.discount_request(p_enrollment_id := :'eid'::int, p_requested_price := 700, p_reason := 'أخ من خدمة') as requested \gset
select (:'requested'::jsonb->>'request_id') as req \gset

-- a second request is refused while the first is pending
select api.discount_request(p_enrollment_id := :'eid'::int, p_requested_price := 650, p_reason := 'تاني') as second_request;

-- the manager approves it
select set_config('request.jwt.claims', json_build_object('sub', :'mgr'::uuid, 'role','authenticated')::text, true);
select api.discount_decide(:'req'::int, 'Approved', 'موافقة') as decided;
select agreed_price, discount_amount, net_price, discount_reason from api.enrollment_balances where enrollment_id = :'eid'::int;
select status, requested_price, discount_amount from api.discount_requests where request_id = :'req'::int;

-- money: 900 is refused (more than the discounted price), 700 goes through
select api.ledger_create(p_category_id := (select category_id from api.category_paths
          where department_id = 1 and cash_flow_type_id = 1 and content_id = :'cid'::int limit 1),
        p_amount := 900, p_payment_method_id := 1, p_entry_date := current_date, p_receipt_number := 'R-DISC-1',
        p_department_id := 1, p_round_id := :'rid'::int, p_enrollment_id := :'eid'::int) as pay_list_price;
select api.ledger_create(p_category_id := (select category_id from api.category_paths
          where department_id = 1 and cash_flow_type_id = 1 and content_id = :'cid'::int limit 1),
        p_amount := 700, p_payment_method_id := 1, p_entry_date := current_date, p_receipt_number := 'R-DISC-2',
        p_department_id := 1, p_round_id := :'rid'::int, p_enrollment_id := :'eid'::int) as pay_discounted;

-- the figures the screens read
select enrollment_id, agreed_price, discount_amount, net_price, total_paid, balance_due, payment_status from api.enrollment_balances where enrollment_id = :'eid'::int;
select round_id, price as list_price, total_applications, expected_revenue, total_collected, outstanding_balance from api.round_summary where round_id = :'rid'::int;
select coalesce(sum(l.amount), 0) as cash_for_round, count(*) as rows_for_round from api.ledger l
 where l.round_id = :'rid'::int and l.cash_flow_type_id = 1 and not l.is_voided;

-- a discount on a counselling session is refused (the centre prices sessions from the counsellor list)
select api.discount_request(p_counselling_booking_id := gen_random_uuid(), p_requested_price := 100, p_reason := 'خصم جلسة') as session_discount;
rollback;

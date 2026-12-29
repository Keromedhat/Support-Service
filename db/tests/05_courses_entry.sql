-- Courses side entry: a course with its first round, another round, a person and an enrollment.
begin;
select set_config('request.jwt.claims', json_build_object('sub',(select auth_user_id from sst.support_team where username=:'u'),'role','authenticated')::text, true);
select set_config('role','authenticated',true);

select api.course_create_with_first_round('كورس تجربة', 1, 2, 900,
        p_description := 'وصف', p_start_date := current_date + 20, p_end_date := current_date + 60,
        p_max_capacity := 20, p_sessions_count := 8, p_session_duration_minutes := 90,
        p_form_choice_label := 'كورس تجربة - دفعة ١', p_round_status_id := 2) as course_created \gset

select (:'course_created'::jsonb->>'content_id') as cid \gset
select api.round_create(:'cid'::int, 1100, p_start_date := current_date + 90, p_end_date := current_date + 120,
        p_max_capacity := 25, p_sessions_count := 8, p_session_duration_minutes := 90,
        p_form_choice_label := 'كورس تجربة - دفعة ٢', p_round_status_id := 2) as round_created \gset

select (:'round_created'::jsonb->>'round_id') as rid \gset
select api.person_create('Test Student Name', '01000000200', p_name_ar := 'طالب تجربة محمد', p_name_en := 'Test Student Name', p_birth_date := '1995-04-12', p_gender := 'M') as person_created \gset
select :'person_created' as person_result;
select (:'person_created'::jsonb->>'person_id') as pid \gset
select api.enrollment_create(coalesce(:'pid', '0')::int, :'rid'::int) as enrolled;

-- the app reads it back through its own views
select c.content_name, r.round_number, r.price, r.start_date, r.end_date, r.max_capacity, r.seats_left
from api.round_summary r
join api.content_list c on c.content_id = r.content_id
where c.content_id = :'cid'::int order by r.round_number;

-- the public site must see the new open round
select count(*) as public_rows_for_new_course from api.public_courses where content_id = :'cid'::int;
rollback;

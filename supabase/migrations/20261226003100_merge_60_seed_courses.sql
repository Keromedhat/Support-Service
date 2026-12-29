-- =====================================================================================================
-- MERGED SYSTEM  |  migration 9: the courses and rounds that were on the public site
--
-- These are the three courses that were live on support-service-home.pages.dev on 26 December 2026,
-- read from its own public page (api.public_courses) and written here with the SAME content ids, so the
-- public page looks the same after the move. Prices, dates and capacities are the live round values.
--
-- If he adds or edits courses later, he does it from the app - this file only brings the current ones over.
-- =====================================================================================================


insert into prg.content (id, content_code, content_name, content_type_id, segment_id, description, is_active)
values (4, 'S-004', 'Healthy Marriage', 2, 2, 'asd', true)
on conflict (id) do nothing;

insert into prg.course_pages (content_id, headline, summary, description, audience, cover_path, gallery, is_published, published_at)
values (4, 'asd', 'asd', 'asd', 'asd',
        '4/9ba1f1b9-630a-4a04-aa46-d7184b6afa4c.webp', '[]'::jsonb, true, '2026-12-12T13:50:00.756')
on conflict (content_id) do nothing;

insert into prg.content (id, content_code, content_name, content_type_id, segment_id, description, is_active)
values (2, 'C-002', 'Anger Management for Teens', 1, 3, 'description, description, description, description, description description description description v, description, description, description, description description description ,description,description,description description ,description, description,description', true)
on conflict (id) do nothing;

insert into prg.course_pages (content_id, headline, summary, description, audience, cover_path, gallery, is_published, published_at)
values (2, 'Find your donald duck', 'you will know how to manage your anger, what to do and what not to do.', 'description, description, description, description, description description description description v, description, description, description, description description description ,description,description,description description ,description, description,description', 'this course for your teen boy or girl, from 9 to 13 years.',
        '2/e39da39e-7374-4ba0-a099-21cdbe4876a2.webp', '[]'::jsonb, true, '2026-12-18T13:30:44.087')
on conflict (content_id) do nothing;

insert into prg.rounds (id, content_id, round_number, round_status_id, price, start_date, end_date,
                          max_capacity, sessions_count, session_duration_minutes, form_choice_label, is_active)
values (2, 2, 1, 2, 1200.0, '2026-12-24', '2027-02-04',
        null, 6, 90,
        'Anger Management for Teens - دفعة 1', true)
on conflict (id) do nothing;

insert into prg.content (id, content_code, content_name, content_type_id, segment_id, description, is_active)
values (5, 'C-005', 'New Test Course', 1, 2, 'شسي', true)
on conflict (id) do nothing;

insert into prg.course_pages (content_id, headline, summary, description, audience, cover_path, gallery, is_published, published_at)
values (5, 'شسي', 'شسي', 'شسي', 'شسي',
        null, '[]'::jsonb, true, '2026-12-24T20:19:05.524')
on conflict (content_id) do nothing;

insert into prg.rounds (id, content_id, round_number, round_status_id, price, start_date, end_date,
                          max_capacity, sessions_count, session_duration_minutes, form_choice_label, is_active)
values (5, 5, 1, 2, 700.0, '2027-01-20', '2027-04-14',
        null, 12, 90,
        'New Test Course - دفعة 1', true)
on conflict (id) do nothing;

-- the counters continue after the ids above
do $$
begin
    perform setval(pg_get_serial_sequence('prg.content', 'id'), greatest((select max(id) from prg.content), 1));
    perform setval(pg_get_serial_sequence('prg.rounds',  'id'), greatest((select max(id) from prg.rounds), 1));
end $$;

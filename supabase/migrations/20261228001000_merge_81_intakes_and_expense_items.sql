-- =============================================================================================
-- merge_81: public counselling forms, staff review queues, and useful finance categories
--
-- Public requests are kept in the existing staging table. They do not create a counsellor,
-- beneficiary, appointment, or payment until staff have reviewed the request.
-- The finance table remains one ledger; these leaf categories make everyday expenses visible
-- and selectable for either department.
-- =============================================================================================
begin;

alter table stg.form_submissions add column if not exists answers jsonb;
alter table stg.form_submissions add column if not exists applicant_name_ar text;
alter table stg.form_submissions add column if not exists applicant_name_en text;

-- Seed practical expense items for both departments. Every receipt still writes to the one ledger.
do $seed$
declare
    v_exp_root integer;
    v_department integer;
    v_branch integer;
    v_group integer;
    v_branch_name text;
    item record;
begin
    select id into v_exp_root from fin.categories where level_no = 0 and cash_flow_type_id = 2 limit 1;
    if v_exp_root is null then raise exception 'The Expense root category is missing.'; end if;

    for v_department in select id from lkp.departments where id in (1, 2) order by id loop
        v_branch_name := case v_department when 1 then 'مصروفات تشغيلية' else 'مصروفات المشورة' end;
        select id into v_branch from fin.categories
         where parent_id = v_exp_root and category_name = v_branch_name and department_id = v_department;
        if v_branch is null then
            insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
            values (v_exp_root, 1, 2, v_branch_name, 80, v_department) returning id into v_branch;
        end if;

        for item in
            select * from (values
                ('خدمات المكان', 'كهرباء', 1),
                ('خدمات المكان', 'مياه', 2),
                ('خدمات المكان', 'غاز', 3),
                ('خدمات المكان', 'إنترنت واتصالات', 4),
                ('خدمات المكان', 'إيجار', 5),
                ('مستلزمات', 'أدوات مكتبية', 1),
                ('مستلزمات', 'مستلزمات جلسات', 2),
                ('مستلزمات', 'مستلزمات دورات', 3),
                ('مستلزمات', 'نظافة', 4),
                ('مستلزمات', 'طباعة وتصوير', 5),
                ('تشغيل ونقل', 'صيانة', 1),
                ('تشغيل ونقل', 'مواصلات', 2),
                ('تشغيل ونقل', 'ضيافة', 3),
                ('تشغيل ونقل', 'رسوم بنكية', 4),
                ('تشغيل ونقل', 'مصروفات أخرى', 5)
            ) as x(group_name, item_name, item_order)
        loop
            select id into v_group from fin.categories
             where parent_id = v_branch and category_name = item.group_name and department_id = v_department;
            if v_group is null then
                insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
                values (v_branch, 2, 2, item.group_name,
                        case item.group_name when 'خدمات المكان' then 1 when 'مستلزمات' then 2 else 3 end,
                        v_department) returning id into v_group;
            end if;
            if not exists (select 1 from fin.categories where parent_id = v_group and category_name = item.item_name) then
                insert into fin.categories (parent_id, level_no, cash_flow_type_id, category_name, sort_order, department_id)
                values (v_group, 3, 2, item.item_name, item.item_order, v_department);
            end if;
        end loop;
    end loop;
end $seed$;

-- Counselling staff can use the same named leaf categories in their expense form.
create or replace view api.cns_expense_categories as
select p.category_id, p.full_path, p.level1_name, p.level2_name, p.level3_name
from fin.vw_category_paths p
join fin.categories c on c.id = p.category_id
where c.department_id = 2 and c.cash_flow_type_id = 2 and p.is_selectable and not p.is_counsellor_row
  and (select sst.fn_i_can_any(array['Counselling', 'Manager']));
revoke all on api.cns_expense_categories from public, anon;
grant select on api.cns_expense_categories to authenticated;

-- finance.expenses predates the shared ledger and stores the chosen category as text. When the
-- text matches one of the full paths above, replace the mirror's generic fallback with that leaf.
create or replace function fin.trg_map_counselling_expense_category() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
    update fin.ledger_entries l
       set category_id = p.category_id
      from fin.vw_category_paths p
      join fin.categories c on c.id = p.category_id
     where l.source_table = 'expenses' and l.source_id = new.id
       and p.full_path = new.category and c.department_id = 2 and c.cash_flow_type_id = 2;
    return null;
end $$;

drop trigger if exists trg_91_map_counselling_expense_category on finance.expenses;
create trigger trg_91_map_counselling_expense_category
after insert or update of category on finance.expenses
for each row execute function fin.trg_map_counselling_expense_category();

create or replace view api.public_course_submissions as
select f.id as submission_id, f.form_id, f.received_at, f.submitted_at, f.processing_status,
       f.attempt_count, f.error_message, f.applicant_name, f.applicant_name_ar, f.applicant_name_en,
       f.applicant_mobile, f.applicant_email, f.applicant_birth_date, f.applicant_gender,
       f.participant_is_dependent, f.participant_name, f.participant_name_ar, f.participant_name_en,
       f.participant_birth_date, f.participant_gender, f.answers, f.round_id, f.enrollment_id,
       f.handled_note, s.full_name as handled_by, c.content_name, r.round_number, r.form_choice_label
from stg.form_submissions f
left join prg.rounds r on r.id = f.round_id
left join prg.content c on c.id = r.content_id
left join sst.support_team s on s.id = f.handled_by_id
where f.form_id in ('site', 'web') and (select sst.fn_i_can_any(array['Service', 'Manager']));
revoke all on api.public_course_submissions from public, anon;
grant select on api.public_course_submissions to authenticated;

create or replace view api.counselling_submissions as
select f.id as submission_id, f.form_id, f.received_at, f.processing_status, f.applicant_name,
       f.applicant_name_ar, f.applicant_name_en, f.applicant_mobile, f.applicant_email,
       f.answers, f.handled_note, s.full_name as handled_by
from stg.form_submissions f
left join sst.support_team s on s.id = f.handled_by_id
where f.form_id in ('public_counselling_request', 'public_counsellor_application')
  and (select sst.fn_i_can_any(array['Counselling', 'Manager']));
revoke all on api.counselling_submissions from public, anon;
grant select on api.counselling_submissions to authenticated;

create or replace function api.public_counselling_request(
    p_response_id text,
    p_name_ar text,
    p_name_en text,
    p_mobile text,
    p_email text default null,
    p_age integer default null,
    p_is_married boolean default null,
    p_counsellor_id uuid default null,
    p_session_type text default 'individual',
    p_message text default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_mobile text; v_id integer;
begin
    p_response_id := nullif(btrim(p_response_id), '');
    p_name_ar := nullif(btrim(p_name_ar), '');
    p_name_en := nullif(btrim(p_name_en), '');
    v_mobile := prg.fn_normalize_mobile(p_mobile);
    if p_response_id is null or length(p_response_id) > 100 then return lkp.fn_fail('response_id_required', 'Reload the page and try again.'); end if;
    if p_name_ar is null or p_name_en is null then return lkp.fn_fail('name_required', 'Enter the name in Arabic and English.'); end if;
    if length(p_name_ar) > 150 or length(p_name_en) > 150 then return lkp.fn_fail('too_long', 'The name is too long.'); end if;
    if v_mobile is null then return lkp.fn_fail('mobile_invalid', 'Enter a valid mobile number.'); end if;
    if p_email is not null and btrim(p_email) <> '' and btrim(p_email) !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then return lkp.fn_fail('email_invalid', 'The e-mail address is not valid.'); end if;
    if p_age is not null and (p_age < 1 or p_age > 120) then return lkp.fn_fail('age_invalid', 'Enter an age from 1 to 120.'); end if;
    if p_session_type is null or p_session_type not in ('individual', 'couple') then return lkp.fn_fail('session_type_invalid', 'Choose an available session type.'); end if;
    if length(coalesce(p_message, '')) > 1000 then return lkp.fn_fail('message_too_long', 'The message is too long.'); end if;
    if p_counsellor_id is not null and not exists (select 1 from core.therapists where id = p_counsellor_id and is_active and archived_at is null) then
        return lkp.fn_fail('counsellor_not_found', 'Choose a counsellor who is currently available.');
    end if;
    select id into v_id from stg.form_submissions where form_id = 'public_counselling_request' and response_id = p_response_id;
    if v_id is not null then return lkp.fn_ok('Request received.', jsonb_build_object('submission_id', v_id)); end if;
    if (select count(*) from stg.form_submissions where received_at > lkp.fn_now() - interval '1 hour') >= lkp.fn_setting_int('FormMaxPerHour', 300) then
        return lkp.fn_fail('busy', 'We are receiving many requests right now. Try again later.');
    end if;
    if (select count(*) from stg.form_submissions where received_at > lkp.fn_now() - interval '1 hour' and prg.fn_normalize_mobile(applicant_mobile) = v_mobile)
       >= lkp.fn_setting_int('FormMaxPerMobilePerHour', 3) then
        return lkp.fn_fail('too_many', 'Several requests were sent from this number recently.');
    end if;
    insert into stg.form_submissions (form_id, response_id, service_choice, submitted_at, applicant_name,
        applicant_name_ar, applicant_name_en, applicant_mobile, applicant_email, answers)
    values ('public_counselling_request', p_response_id, 'Session request', lkp.fn_now(), p_name_en,
        p_name_ar, p_name_en, btrim(p_mobile), nullif(btrim(p_email), ''),
        jsonb_build_object('age', p_age, 'is_married', p_is_married, 'counsellor_id', p_counsellor_id,
                           'session_type', p_session_type, 'message', nullif(btrim(p_message), '')))
    on conflict (form_id, response_id) do nothing
    returning id into v_id;
    if v_id is null then
        select id into v_id from stg.form_submissions where form_id = 'public_counselling_request' and response_id = p_response_id;
    end if;
    return lkp.fn_ok('Request received.', jsonb_build_object('submission_id', v_id));
exception when others then return lkp.fn_fail('error', 'The request could not be sent. Try again.');
end $$;

create or replace function api.public_counsellor_application(
    p_response_id text,
    p_name_ar text,
    p_name_en text,
    p_mobile text,
    p_email text,
    p_specialty text,
    p_experience_years integer,
    p_qualifications text,
    p_message text default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_mobile text; v_id integer;
begin
    p_response_id := nullif(btrim(p_response_id), '');
    p_name_ar := nullif(btrim(p_name_ar), '');
    p_name_en := nullif(btrim(p_name_en), '');
    v_mobile := prg.fn_normalize_mobile(p_mobile);
    if p_response_id is null or length(p_response_id) > 100 then return lkp.fn_fail('response_id_required', 'Reload the page and try again.'); end if;
    if p_name_ar is null or p_name_en is null then return lkp.fn_fail('name_required', 'Enter the name in Arabic and English.'); end if;
    if length(p_name_ar) > 150 or length(p_name_en) > 150 then return lkp.fn_fail('too_long', 'The name is too long.'); end if;
    if v_mobile is null then return lkp.fn_fail('mobile_invalid', 'Enter a valid mobile number.'); end if;
    if p_email is null or btrim(p_email) !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then return lkp.fn_fail('email_invalid', 'Enter a valid e-mail address.'); end if;
    if p_specialty is null or p_specialty not in ('counseling', 'nutrition', 'mental_health') then return lkp.fn_fail('specialty_invalid', 'Choose a specialty.'); end if;
    if p_experience_years is null or p_experience_years < 0 or p_experience_years > 70 then return lkp.fn_fail('experience_invalid', 'Enter experience from 0 to 70 years.'); end if;
    if length(coalesce(p_qualifications, '')) > 1000 or length(coalesce(p_message, '')) > 1500 then return lkp.fn_fail('message_too_long', 'Some answers are too long.'); end if;
    select id into v_id from stg.form_submissions where form_id = 'public_counsellor_application' and response_id = p_response_id;
    if v_id is not null then return lkp.fn_ok('Application received.', jsonb_build_object('submission_id', v_id)); end if;
    if (select count(*) from stg.form_submissions where received_at > lkp.fn_now() - interval '1 hour') >= lkp.fn_setting_int('FormMaxPerHour', 300) then
        return lkp.fn_fail('busy', 'We are receiving many requests right now. Try again later.');
    end if;
    if (select count(*) from stg.form_submissions where received_at > lkp.fn_now() - interval '1 hour' and prg.fn_normalize_mobile(applicant_mobile) = v_mobile)
       >= lkp.fn_setting_int('FormMaxPerMobilePerHour', 3) then
        return lkp.fn_fail('too_many', 'Several requests were sent from this number recently.');
    end if;
    insert into stg.form_submissions (form_id, response_id, service_choice, submitted_at, applicant_name,
        applicant_name_ar, applicant_name_en, applicant_mobile, applicant_email, answers)
    values ('public_counsellor_application', p_response_id, 'Counsellor application', lkp.fn_now(), p_name_en,
        p_name_ar, p_name_en, btrim(p_mobile), nullif(btrim(p_email), ''),
        jsonb_build_object('specialty', p_specialty, 'experience_years', p_experience_years,
                           'qualifications', nullif(btrim(p_qualifications), ''), 'message', nullif(btrim(p_message), '')))
    on conflict (form_id, response_id) do nothing
    returning id into v_id;
    if v_id is null then
        select id into v_id from stg.form_submissions where form_id = 'public_counsellor_application' and response_id = p_response_id;
    end if;
    return lkp.fn_ok('Application received.', jsonb_build_object('submission_id', v_id));
exception when others then return lkp.fn_fail('error', 'The application could not be sent. Try again.');
end $$;

create or replace function api.cns_intake_decide(p_submission_id integer, p_decision text, p_note text default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_status text;
begin
    if not sst.fn_i_can_any(array['Counselling', 'Manager']) then return lkp.fn_fail('not_allowed', 'You do not have access to Counselling.'); end if;
    if p_decision is null or p_decision not in ('Processed', 'Dismissed') then return lkp.fn_fail('decision_invalid', 'Choose accept or reject.'); end if;
    if p_decision = 'Dismissed' and nullif(btrim(p_note), '') is null then return lkp.fn_fail('reason_required', 'Write a short reason before rejecting.'); end if;
    select processing_status into v_status from stg.form_submissions
     where id = p_submission_id and form_id in ('public_counselling_request', 'public_counsellor_application') for update;
    if not found then return lkp.fn_fail('submission_not_found', 'This request was not found.'); end if;
    if v_status <> 'Pending' then return lkp.fn_fail('already_handled', 'This request has already been handled.'); end if;
    update stg.form_submissions
       set processing_status = p_decision, handled_by_id = sst.fn_current_staff_id(), handled_note = nullif(btrim(p_note), ''),
           processed_at = case when p_decision = 'Processed' then lkp.fn_now() else processed_at end
     where id = p_submission_id;
    return lkp.fn_ok(case when p_decision = 'Processed' then 'Request accepted.' else 'Request declined.' end);
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.course_submission_retry(p_submission_id integer, p_round_id integer default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_status text;
begin
    if not sst.fn_i_can('Service') then return lkp.fn_fail('not_allowed', 'You do not have access to the Service part.'); end if;
    select processing_status into v_status from stg.form_submissions where id = p_submission_id and form_id in ('site', 'web') for update;
    if not found then return lkp.fn_fail('submission_not_found', 'Course application not found.'); end if;
    if v_status not in ('Pending', 'Failed') then return lkp.fn_fail('submission_already_handled', 'Only pending or failed applications can be retried.'); end if;
    return stg.retry_submission(p_submission_id, p_round_id, sst.fn_current_staff_id());
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

create or replace function api.course_submission_dismiss(p_submission_id integer, p_note text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_status text;
begin
    if not sst.fn_i_can('Service') then return lkp.fn_fail('not_allowed', 'You do not have access to the Service part.'); end if;
    select processing_status into v_status from stg.form_submissions where id = p_submission_id and form_id in ('site', 'web') for update;
    if not found then return lkp.fn_fail('submission_not_found', 'Course application not found.'); end if;
    if v_status not in ('Pending', 'Failed') then return lkp.fn_fail('submission_already_handled', 'Only pending or failed applications can be closed.'); end if;
    return stg.dismiss_submission(p_submission_id, p_note, sst.fn_current_staff_id());
exception when others then return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

revoke all on function api.public_counselling_request(text, text, text, text, text, integer, boolean, uuid, text, text) from public;
revoke all on function api.public_counsellor_application(text, text, text, text, text, text, integer, text, text) from public;
revoke all on function api.cns_intake_decide(integer, text, text) from public, anon;
revoke all on function api.course_submission_retry(integer, integer) from public, anon;
revoke all on function api.course_submission_dismiss(integer, text) from public, anon;
grant execute on function api.public_counselling_request(text, text, text, text, text, integer, boolean, uuid, text, text) to anon, authenticated;
grant execute on function api.public_counsellor_application(text, text, text, text, text, text, integer, text, text) to anon, authenticated;
grant execute on function api.cns_intake_decide(integer, text, text) to authenticated;
grant execute on function api.course_submission_retry(integer, integer) to authenticated;
grant execute on function api.course_submission_dismiss(integer, text) to authenticated;

commit;



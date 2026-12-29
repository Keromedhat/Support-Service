-- =====================================================================================================
-- MERGED SYSTEM  |  migration 8: the combined reports
--
-- One set of numbers over both areas, for the combined accounts. Everything comes from the same tables
-- the two modules write: fin.ledger_entries (one cash book, both departments), prg.enrollments (courses),
-- booking.bookings (sessions), prg.persons (one person list).
-- =====================================================================================================

create or replace view api.combined_money_by_month as
select  date_trunc('month', l.entry_date)::date as month,
        d.department_name as department,
        sum(l.amount) filter (where l.cash_flow_type_id = 1 and not l.is_voided) as income,
        sum(l.amount) filter (where l.cash_flow_type_id = 2 and not l.is_voided) as expense,
        sum(case when l.cash_flow_type_id = 1 then l.amount else -l.amount end) filter (where not l.is_voided) as net
from fin.ledger_entries l
join lkp.departments d on d.id = l.department_id
where (select sst.fn_i_can('Manager'))
group by 1, 2;

create or replace view api.combined_people as
select  v.person_id, v.person_code, v.full_name, v.mobile_e164, v.beneficiary_id, v.therapist_id, v.staff_id,
        v.enrollments_count, v.sessions_count, v.has_courses, v.has_sessions, v.last_session_at
from prg.vw_people v
where (select sst.fn_i_can('Manager'));

create or replace view api.combined_activity as
select  h.person_id, h.person_code, h.full_name, h.area, h.event_date, h.item, h.status, h.net_price, h.net_paid, h.record_id
from prg.vw_person_history_combined h
where (select sst.fn_i_can('Manager'));

-- The numbers behind the combined dashboard, in one call.
create or replace function api.combined_report(p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
    v jsonb;
begin
    if not sst.fn_i_can('Manager') then
        return lkp.fn_fail('not_allowed', 'The combined report is for the combined accounts only.');
    end if;

    select jsonb_build_object(
        'from', p_from, 'to', p_to,
        'money', jsonb_build_object(
            'service_income',      coalesce((select sum(amount) from fin.ledger_entries
                                              where department_id = 1 and cash_flow_type_id = 1 and not is_voided
                                                and entry_date between p_from and p_to), 0),
            'service_expense',     coalesce((select sum(amount) from fin.ledger_entries
                                              where department_id = 1 and cash_flow_type_id = 2 and not is_voided
                                                and entry_date between p_from and p_to), 0),
            'counselling_income',  coalesce((select sum(amount) from fin.ledger_entries
                                              where department_id = 2 and cash_flow_type_id = 1 and not is_voided
                                                and entry_date between p_from and p_to), 0),
            'counselling_expense', coalesce((select sum(amount) from fin.ledger_entries
                                              where department_id = 2 and cash_flow_type_id = 2 and not is_voided
                                                and entry_date between p_from and p_to), 0),
            'shared_expense',      coalesce((select sum(amount) from fin.ledger_entries
                                              where department_id = 3 and cash_flow_type_id = 2 and not is_voided
                                                and entry_date between p_from and p_to), 0),
            'counselling_outstanding', coalesce((select sum(greatest(remaining, 0)) from finance.v_booking_funding f
                                              join booking.bookings b on b.id = f.booking_id
                                              where b.status in ('confirmed', 'attended')
                                                and b.starts_at::date between p_from and p_to), 0),
            'courses_outstanding', coalesce((select sum(greatest(balance_due, 0)) from fin.vw_enrollment_balances
                                              where applied_at::date between p_from and p_to), 0)
        ),
        'courses', jsonb_build_object(
            'new_enrollments', coalesce((select count(*) from prg.enrollments where applied_at::date between p_from and p_to), 0),
            'confirmed',       coalesce((select count(*) from prg.enrollments where confirmed_at::date between p_from and p_to), 0),
            'graduated',       coalesce((select count(*) from prg.enrollments where completed_at::date between p_from and p_to), 0),
            'rounds_running',  coalesce((select count(*) from prg.rounds where round_status_id = 3), 0),
            'active_learners', coalesce((select count(distinct person_id) from prg.enrollments where is_active and status_id in (2, 3)), 0)
        ),
        'counselling', jsonb_build_object(
            'sessions',        coalesce((select count(*) from booking.bookings
                                           where starts_at::date between p_from and p_to), 0),
            'attended',        coalesce((select count(*) from booking.bookings
                                           where status = 'attended' and starts_at::date between p_from and p_to), 0),
            'no_show',         coalesce((select count(*) from booking.bookings
                                           where status = 'no_show' and starts_at::date between p_from and p_to), 0),
            'cancelled',       coalesce((select count(*) from booking.bookings
                                           where status in ('cancelled', 'cancelled_by_therapist', 'expired')
                                             and starts_at::date between p_from and p_to), 0),
            'new_clients',     coalesce((select count(distinct beneficiary_id) from booking.bookings
                                           where starts_at::date between p_from and p_to
                                             and beneficiary_id not in (select beneficiary_id from booking.bookings
                                                                         where starts_at < date_trunc('day', p_from::timestamp))), 0),
            'active_counsellors', coalesce((select count(*) from core.therapists where is_active and archived_at is null), 0),
            'waiting',         coalesce((select count(*) from booking.waiting_list where status = 'waiting'), 0)
        ),
        'people', jsonb_build_object(
            'total',       (select count(*) from prg.persons where is_active),
            'with_courses', (select count(distinct person_id) from prg.enrollments where is_active),
            'with_sessions', (select count(distinct be.person_id) from booking.bookings b join core.beneficiaries be on be.id = b.beneficiary_id where be.person_id is not null),
            'both',        (select count(*) from prg.persons p
                             where exists (select 1 from prg.enrollments e where e.person_id = p.id and e.is_active)
                               and exists (select 1 from core.beneficiaries b join booking.bookings bk on bk.beneficiary_id = b.id
                                            where b.person_id = p.id))
        )
    ) into v;

    return lkp.fn_ok('ok', v);
exception when others then
    return lkp.fn_fail(sqlstate, sqlerrm);
end $$;

grant select on all tables in schema api to authenticated;
grant execute on all functions in schema api to authenticated;

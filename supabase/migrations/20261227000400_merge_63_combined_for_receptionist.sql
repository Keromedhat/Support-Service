-- =====================================================================================================
-- 63. The combined report for the combined receptionist too, and the monthly series behind its charts.
--
--    Until now api.combined_report answered only a manager (fn_i_can('Manager')), so the combined
--    receptionist's own dashboard came back empty. The gate is now: a manager, or an active account
--    whose access role is 'combined' and who is not a manager (the combined receptionist).
--    api.combined_monthly is new: one row per month for the four charts.
--    Safe to run twice.
-- =====================================================================================================

-- 63.1 who counts as the combined receptionist (not a manager, both parts)
create or replace function sst.fn_combined_viewer(p_staff_id integer default null) returns boolean
language sql stable security definer set search_path = '' as $$
    select coalesce((select s.is_active
                            and s.user_level_id <> 1
                            and s.access_role = 'combined'
                       from sst.support_team s
                      where s.id = coalesce(p_staff_id, sst.fn_current_staff_id())), false)
$$;
revoke all on function sst.fn_combined_viewer(integer) from public;

-- 63.2 the same report, opened to the combined receptionist
create or replace function api.combined_report(p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
    v jsonb;
begin
    if not (sst.fn_i_can('Manager') or sst.fn_combined_viewer()) then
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

-- 63.3 the monthly series: one row per month, both lines, plus the sessions that took place
create or replace function api.combined_monthly(p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
    v jsonb;
begin
    if not (sst.fn_i_can('Manager') or sst.fn_combined_viewer()) then
        return lkp.fn_fail('not_allowed', 'The combined report is for the combined accounts only.');
    end if;

    with months as (
        select generate_series(date_trunc('month', p_from::timestamp),
                               date_trunc('month', p_to::timestamp),
                               interval '1 month')::date as month
    ),
    money as (
        select date_trunc('month', l.entry_date)::date as month,
               l.department_id,
               sum(l.amount) filter (where l.cash_flow_type_id = 1) as income,
               sum(l.amount) filter (where l.cash_flow_type_id = 2) as expense
        from fin.ledger_entries l
        where not l.is_voided and l.entry_date between p_from and p_to
        group by 1, 2
    ),
    sessions as (
        select date_trunc('month', b.starts_at)::date as month, count(*) as attended
        from booking.bookings b
        where b.status = 'attended' and b.starts_at::date between p_from and p_to
        group by 1
    )
    select coalesce(jsonb_agg(jsonb_build_object(
               'month',              m.month,
               'service_income',     coalesce(si.income, 0),
               'service_expense',    coalesce(si.expense, 0),
               'counselling_income', coalesce(ci.income, 0),
               'counselling_expense', coalesce(ci.expense, 0),
               'shared_expense',     coalesce(sh.expense, 0),
               'sessions_attended',  coalesce(ss.attended, 0)
           ) order by m.month), '[]'::jsonb)
      into v
      from months m
      left join money si on si.month = m.month and si.department_id = 1
      left join money ci on ci.month = m.month and ci.department_id = 2
      left join money sh on sh.month = m.month and sh.department_id = 3
      left join sessions ss on ss.month = m.month;

    return jsonb_build_object('ok', true, 'from', p_from, 'to', p_to, 'months', v);
end $$;
revoke all on function api.combined_monthly(date, date) from public;
grant execute on function api.combined_monthly(date, date) to authenticated;

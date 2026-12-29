-- =====================================================================================================
-- SUPPORT SERVICE + COUNSELLING  |  migration 16: the Managers DASHBOARD (courses per year) - MANAGERS only
--   * api.dash_course_year : one row per (year, course). The year of a round = the year of its start date
--                            (or the year it was created, when it has no start date yet).
--   * api.dash_cash_month  : course money per month (by the receipt's date): cash in, refunds, net.
-- =====================================================================================================
CREATE OR REPLACE VIEW api.dash_course_year AS
SELECT extract(year FROM coalesce(r.start_date, r.created_at::date))::integer         AS year,
       c.id AS content_id, c.content_name, ct.type_name AS content_type, sg.segment_name,
       count(DISTINCT r.id)                                                            AS rounds_count,
       count(b.enrollment_id) FILTER (WHERE b.status_id <> 5)                          AS enrolled_count,
       count(b.enrollment_id) FILTER (WHERE b.status_id = 4)                           AS graduated_count,
       count(b.enrollment_id) FILTER (WHERE b.status_id = 5)                           AS cancelled_count,
       coalesce(sum(b.net_price) FILTER (WHERE b.status_id <> 5), 0)                   AS expected_money,
       coalesce(sum(b.net_paid), 0)                                                    AS money_in,
       coalesce(sum(greatest(b.balance_due, 0)) FILTER (WHERE b.status_id <> 5), 0)    AS money_remaining
FROM prg.rounds r
JOIN prg.content c          ON c.id = r.content_id
JOIN lkp.content_types ct   ON ct.id = c.content_type_id
JOIN lkp.segment_types sg   ON sg.id = c.segment_id
LEFT JOIN fin.vw_enrollment_balances b ON b.round_id = r.id
WHERE r.is_active AND (SELECT sst.fn_i_can('Manager'))
GROUP BY 1, c.id, ct.type_name, sg.segment_name;

CREATE OR REPLACE VIEW api.dash_cash_month AS
SELECT extract(year FROM l.entry_date)::integer  AS year,
       extract(month FROM l.entry_date)::integer AS month,
       coalesce(sum(l.amount) FILTER (WHERE l.cash_flow_type_id = 1), 0) AS cash_in,
       coalesce(sum(l.amount) FILTER (WHERE l.cash_flow_type_id = 2), 0) AS refunds,
       coalesce(sum(l.amount) FILTER (WHERE l.cash_flow_type_id = 1), 0)
     - coalesce(sum(l.amount) FILTER (WHERE l.cash_flow_type_id = 2), 0) AS net
FROM fin.ledger_entries l
WHERE NOT l.is_voided AND l.enrollment_id IS NOT NULL AND (SELECT sst.fn_i_can('Manager'))
GROUP BY 1, 2;

REVOKE ALL ON api.dash_course_year, api.dash_cash_month FROM PUBLIC, anon;
GRANT SELECT ON api.dash_course_year, api.dash_cash_month TO authenticated;

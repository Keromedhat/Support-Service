-- =====================================================================================================
-- SUPPORT SERVICE + COUNSELLING  |  migration 15: little numbers on each course card (MANAGERS only)
--   people enrolled | graduated | money in (net, after refunds) | money still to collect | rounds
-- =====================================================================================================
CREATE OR REPLACE VIEW api.course_stats AS
SELECT c.id AS content_id,
       (SELECT count(*) FROM prg.rounds r WHERE r.content_id = c.id AND r.is_active)                              AS rounds_count,
       (SELECT count(*) FROM prg.rounds r WHERE r.content_id = c.id AND r.is_active AND r.round_status_id IN (2, 3)) AS open_rounds,
       count(b.enrollment_id) FILTER (WHERE b.status_id <> 5)                                AS enrolled_count,
       count(DISTINCT b.person_id) FILTER (WHERE b.status_id <> 5)                           AS people_count,
       count(b.enrollment_id) FILTER (WHERE b.status_id = 4)                                 AS graduated_count,
       count(b.enrollment_id) FILTER (WHERE b.status_id = 5)                                 AS cancelled_count,
       coalesce(sum(b.net_paid), 0)                                                          AS money_in,
       coalesce(sum(greatest(b.balance_due, 0)) FILTER (WHERE b.status_id <> 5), 0)          AS money_remaining
FROM prg.content c
LEFT JOIN prg.rounds r ON r.content_id = c.id AND r.is_active
LEFT JOIN fin.vw_enrollment_balances b ON b.round_id = r.id
WHERE (SELECT sst.fn_i_can('Manager'))
GROUP BY c.id;

REVOKE ALL ON api.course_stats FROM PUBLIC, anon;
GRANT SELECT ON api.course_stats TO authenticated;

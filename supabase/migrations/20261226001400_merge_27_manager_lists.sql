-- =====================================================================================================
-- SUPPORT SERVICE + COUNSELLING  |  migration 11: lists for the Managers "Courses and rounds" screens
--   * api.content_list : every course / seminar, also one that has no round yet (content_summary needs a round)
--   * api.instructors  : the people with the Instructor role = who can lead a round
-- Creating and changing courses and rounds stays MANAGER ONLY (the rules check it, migration 3 and 4).
-- =====================================================================================================

CREATE OR REPLACE VIEW api.content_list AS
SELECT c.id AS content_id, c.content_code, c.content_name,
       c.content_type_id, ct.type_name AS content_type,
       c.segment_id, sg.segment_name,
       c.description, c.is_active, c.created_at,
       count(r.id) FILTER (WHERE r.is_active)                                 AS rounds_count,
       count(r.id) FILTER (WHERE r.is_active AND r.round_status_id IN (1, 2, 3)) AS current_rounds,
       coalesce(max(r.round_number), 0)                                       AS last_round_number,
       max(r.start_date) FILTER (WHERE r.is_active)                           AS last_start_date
FROM prg.content c
JOIN lkp.content_types ct ON ct.id = c.content_type_id
JOIN lkp.segment_types sg ON sg.id = c.segment_id
LEFT JOIN prg.rounds r    ON r.content_id = c.id
WHERE (SELECT sst.fn_i_can_any(ARRAY['Service', 'Manager']))
GROUP BY c.id, ct.type_name, sg.segment_name;

CREATE OR REPLACE VIEW api.instructors AS
SELECT p.id AS person_id, p.person_code, p.full_name, p.is_active
FROM prg.persons p
JOIN prg.person_roles pr ON pr.person_id = p.id
JOIN lkp.person_roles lr ON lr.id = pr.role_id AND lr.role_name = 'Instructor'
WHERE (SELECT sst.fn_i_can_any(ARRAY['Service', 'Manager']));

REVOKE ALL ON api.content_list, api.instructors FROM PUBLIC, anon;
GRANT SELECT ON api.content_list, api.instructors TO authenticated;

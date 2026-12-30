-- =====================================================================================================
-- MERGE 111 | EVERY COURSE CARRIES ITS OWN QUESTIONS, AND A NEW COURSE STARTS WITH THE USUAL THREE
--
-- The owner's words (30 Dec 2026): "جزء الأسئلة بتاع كل كورس عايزين نزوده - ليه عايز تاخد الكورس ده وإيه
-- هدفك منه، عرفت عن الكورس ده منين قبل كده، وهكذا - وكل ده بنزوده من الموظفين: لما موظف يزود كورس جديد
-- بيحط سعره ويحط أسئلة مهمة لازم نعرفها، سواء مستفيد جديد ولا قديم".
--
-- The machinery was already in the database and on the site (merge_34): prg.course_questions holds a
-- course's questions, prg.save_course_question writes one, prg.publish_course_page copies them into the
-- public snapshot, the application sheet shows them, stg.fn_check_answers checks them, and the answers
-- are kept in stg.form_submissions.answers and then in prg.enrollment_answers. Nothing of that is
-- rebuilt here.
--
-- What was missing is only the starting set: a course made this morning has no questions, and the
-- manager had to write them one by one on the course page. This migration adds
--   1. prg.fn_default_course_questions(content, by): the three questions he named, in one call.
--   2. prg.add_default_course_questions(content, by): the staff door (permission checked, api wrapper).
--   3. the same three questions put on every course that has none yet. A question only reaches the
--      public site when the manager presses Publish, so nothing changes on the site by running this.
--
-- Safe to run more than once: a course that already has questions is left exactly as it is.
-- =====================================================================================================

-- ---------- 1. the usual three ----------
CREATE OR REPLACE FUNCTION prg.fn_default_course_questions(p_content_id integer, p_by integer DEFAULT NULL)
RETURNS integer LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_have integer; v_next integer;
BEGIN
    SELECT count(*) INTO v_have FROM prg.course_questions WHERE content_id = p_content_id AND is_active;
    IF v_have > 0 THEN RETURN 0; END IF;                       -- the course has its own questions: leave them
    SELECT coalesce(max(sort_order), 0) INTO v_next FROM prg.course_questions WHERE content_id = p_content_id;

    INSERT INTO prg.course_questions (content_id, sort_order, question_text, help_text, question_type, options, is_required, is_active, created_by_id)
    VALUES
      (p_content_id, v_next + 1,
       'ليه عايز تاخد الكورس ده، وإيه الهدف اللي عايز توصله منه؟', NULL, 'long', '[]'::jsonb, true, true, p_by),
      (p_content_id, v_next + 2,
       'عرفت عن الكورس ده منين؟', 'مثال: فيسبوك، واتساب، صاحب، إعلان', 'short', '[]'::jsonb, false, true, p_by),
      (p_content_id, v_next + 3,
       'حضرتك مستفيد جديد ولا عندك ملف عندنا قبل كده؟', NULL, 'single',
       '["مستفيد جديد", "عندي ملف قبل كده"]'::jsonb, true, true, p_by);

    -- the page now has something unpublished, so the manager sees it and can press Publish
    INSERT INTO prg.course_pages (content_id, created_by_id, has_draft_changes) VALUES (p_content_id, p_by, true)
    ON CONFLICT (content_id) DO UPDATE SET has_draft_changes = true, modified_at = lkp.fn_now(), modified_by_id = p_by;
    RETURN 3;
END $$;

-- ---------- 2. the staff door ----------
CREATE OR REPLACE FUNCTION prg.add_default_course_questions(p_content_id integer, p_by integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path = '' AS $$
DECLARE v_n integer; v_have integer;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM prg.content WHERE id = p_content_id) THEN RETURN lkp.fn_fail('content_not_found', 'Course not found.'); END IF;
    IF NOT prg.fn_can_edit_course(p_by, p_content_id) THEN RETURN lkp.fn_fail('no_course_access', 'You cannot edit the form of this course.'); END IF;
    v_n := prg.fn_default_course_questions(p_content_id, p_by);
    IF v_n = 0 THEN
        SELECT count(*) INTO v_have FROM prg.course_questions WHERE content_id = p_content_id AND is_active;
        RETURN lkp.fn_ok('This course already has its questions.', jsonb_build_object('added', 0, 'questions', v_have));
    END IF;
    RETURN lkp.fn_ok('The usual three questions were added (draft). Press Publish to show them on the site.',
                     jsonb_build_object('added', v_n, 'questions', v_n));
END $$;

-- make_api_wrapper creates the api function (it is not CREATE OR REPLACE), so an earlier one is dropped first
DROP FUNCTION IF EXISTS api.course_questions_default(integer);
INSERT INTO lkp.api_map (api_name, rule_name) VALUES ('course_questions_default', 'prg.add_default_course_questions')
ON CONFLICT (api_name) DO UPDATE SET rule_name = excluded.rule_name;
SELECT lkp.make_api_wrapper('course_questions_default');

-- ---------- 3. the courses that have none yet ----------
DO $fill$
DECLARE c record; n integer := 0; k integer;
BEGIN
    FOR c IN SELECT x.id FROM prg.content x
              WHERE x.is_active
                AND NOT EXISTS (SELECT 1 FROM prg.course_questions q WHERE q.content_id = x.id AND q.is_active)
              ORDER BY x.id
    LOOP
        k := prg.fn_default_course_questions(c.id, NULL);
        IF k > 0 THEN n := n + 1; END IF;
    END LOOP;
    RAISE NOTICE 'default course questions: % course(s) got the usual three', n;
END $fill$;

-- -----------------------------------------------------------------------------------------------------
-- Check after running (as the owner)
--   SELECT c.content_name, count(q.id) FILTER (WHERE q.is_active) AS questions
--     FROM prg.content c LEFT JOIN prg.course_questions q ON q.content_id = c.id GROUP BY 1 ORDER BY 1;
--   SELECT has_function_privilege('authenticated', 'api.course_questions_default(integer,integer)', 'EXECUTE');
-- -----------------------------------------------------------------------------------------------------

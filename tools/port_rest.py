import re, sys, os
sys.path.insert(0,'/tmp/build/tools')
from sqlsplit import split_statements

SRC='/tmp/merge/ss/support-service-main/supabase/migrations'
DST='/tmp/build/supabase/migrations'

# (source file, destination name, drop-cns-vw?)
JOBS = [
 ('20261208000200_functions_views.sql',        '20261226000600_merge_15_courses_functions.sql', False),
 ('20261208000300_rules_staff_people_content.sql','20261226000700_merge_16_rules_people_content.sql', False),
 ('20261208000400_rules_rounds_enrollments.sql','20261226000800_merge_17_rules_rounds.sql', False),
 ('20261208000700_form_history_logs.sql',      '20261226000900_merge_18_form_history_logs.sql', False),
 ('20261208000500_rules_finance.sql',          '20261226001000_merge_23_rules_finance.sql', False),
 ('20261208000800_api_gate.sql',               '20261226001100_merge_24_api_gate.sql', False),
 ('20261208000900_arabic_names.sql',           '20261226001200_merge_25_arabic_names.sql', False),
 ('20261208001000_stricter_rules.sql',         '20261226001300_merge_26_stricter_rules.sql', False),
 ('20261208001100_manager_lists.sql',          '20261226001400_merge_27_manager_lists.sql', False),
 ('20261208001200_round_open_rules.sql',       '20261226001500_merge_28_round_open_rules.sql', False),
 ('20261208001300_receipt_edits.sql',          '20261226001600_merge_29_receipt_edits.sql', False),
 ('20261208001400_price_changes.sql',          '20261226001700_merge_30_price_changes.sql', False),
 ('20261208001500_course_stats.sql',           '20261226001800_merge_31_course_stats.sql', False),
 ('20261208001600_dashboard.sql',              '20261226001900_merge_32_dashboard.sql', False),
 ('20261208001700_targets.sql',                '20261226002000_merge_33_targets.sql', False),
 ('20261208001800_course_site.sql',            '20261226002100_merge_34_course_site.sql', False),
 ('20261208001900_person_names.sql',           '20261226002200_merge_35_person_names.sql', False),
 ('20261208002000_person_names_fix.sql',       '20261226002300_merge_36_person_names_fix.sql', False),
 ('20261208002100_mobile_strict.sql',          '20261226002400_merge_37_mobile_strict.sql', False),
 ('20261208002200_staff_permissions.sql',      '20261226002500_merge_38_staff_permissions.sql', False),
 ('20261208002300_permissions_split.sql',      '20261226002600_merge_39_permissions_split.sql', False),
 ('20261208002500_cancel_side.sql',            '20261226002700_merge_40_cancel_side.sql', False),
]

CNS_VW = re.compile(r'^CREATE VIEW cns\.vw_')

for src, dst, drop_vw in JOBS:
    body = open(os.path.join(SRC, src), encoding='utf-8').read()
    body = body.replace('counselling_session_id', 'counselling_booking_id')
    if drop_vw:
        lines, stmts = split_statements(body)
        out, cursor, dropped = [], 0, []
        for s, e, t in stmts:
            out.extend(lines[cursor:s])
            if CNS_VW.match(t.lstrip()):
                dropped.append(t.strip().split('\n')[0][:60])
            else:
                out.append(t)
            cursor = e
        out.extend(lines[cursor:])
        body = '\n'.join(out)
        if dropped: print(dst, 'dropped cns views:', len(dropped))
    open(os.path.join(DST, dst), 'w', encoding='utf-8').write(body)
print('ported', len(JOBS), 'files')

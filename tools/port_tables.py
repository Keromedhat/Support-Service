import re, sys
sys.path.insert(0, '/tmp/build/tools')
from sqlsplit import split_statements

SRC = '/tmp/merge/ss/support-service-main/supabase/migrations/20261208000100_tables.sql'
DST = '/tmp/build/supabase/migrations/20261226000200_merge_10_courses_tables.sql'
body = open(SRC, encoding='utf-8').read()

def sub(old, new):
    global body
    assert old in body, f'MISSING: {old[:70]!r}'
    body = body.replace(old, new)

# ---- 1. text-level edits (before statements are split) ----------------------------------------------
# counselling links -> the centre's bookings (uuid)
sub("""    counselling_session_id integer REFERENCES cns.sessions(id),""",
    """    counselling_booking_id uuid REFERENCES booking.bookings(id),   -- the centre's session (unified)""")
body = body.replace('counselling_session_id', 'counselling_booking_id')

# the "who did it" FK loop: cns tables are gone
sub("""('prg.attendance'), ('prg.attachments'), ('cns.counsellors'), ('cns.counsellor_terms'), ('cns.profiles'),
                     ('cns.sessions'), ('cns.counsellor_payouts'), ('fin.categories')""",
    """('prg.attendance'), ('prg.attachments'), ('fin.categories')""")
sub("""            ('prg.person_roles', 'created_by_id'), ('cns.session_participants', 'created_by_id'), ('cns.payout_allocations', 'created_by_id'),
            ('prg.enrollment_status_history', 'changed_by_id'), ('cns.profile_events', 'changed_by_id'), ('fin.opening_balances', 'modified_by_id'),
            ('fin.ledger_entries', 'voided_by_id'), ('cns.counsellor_payouts', 'voided_by_id'), ('cns.profiles', 'closed_by_id'),
            ('cns.profiles', 'flag_changed_by_id'), ('cns.sessions', 'status_changed_by_id'), ('fin.discount_requests', 'decided_by_staff_id')""",
    """            ('prg.person_roles', 'created_by_id'),
            ('prg.enrollment_status_history', 'changed_by_id'), ('fin.opening_balances', 'modified_by_id'),
            ('fin.ledger_entries', 'voided_by_id'), ('fin.discount_requests', 'decided_by_staff_id')""")

# RLS loop + revoke: no cns schema
sub("""WHERE schemaname IN ('lkp', 'sst', 'prg', 'cns', 'fin', 'stg', 'logs')""",
    """WHERE schemaname IN ('lkp', 'sst', 'prg', 'fin', 'stg', 'logs')""")
sub("""REVOKE ALL ON SCHEMA lkp, sst, prg, cns, fin, stg, logs FROM PUBLIC;""",
    """REVOKE ALL ON SCHEMA lkp, sst, prg, fin, stg, logs FROM PUBLIC;""")
sub("""CREATE SCHEMA IF NOT EXISTS cns;    -- counselling (restricted)\n""", "")

# people: a beneficiary from the centre's list arrives name-only
sub("""    CONSTRAINT ck_persons_identity CHECK (
           (NOT is_dependent AND guardian_person_id IS NULL     AND mobile_e164 IS NOT NULL)
        OR (is_dependent     AND guardian_person_id IS NOT NULL AND mobile_e164 IS NULL AND birth_date IS NOT NULL)),""",
    """    -- A person from the centre's list may arrive with a name and no phone yet (its import created name-only
    -- records). Adults may therefore have no mobile; the unique index still stops two people sharing a number.
    CONSTRAINT ck_persons_identity CHECK (
           (NOT is_dependent AND guardian_person_id IS NULL)
        OR (is_dependent     AND guardian_person_id IS NOT NULL AND mobile_e164 IS NULL AND birth_date IS NOT NULL)),""")

# ---- 2. drop the cns tables / indexes / constraints that no longer exist ------------------------------
lines, stmts = split_statements(body)
CNS_TABLE = re.compile(r'^(CREATE TABLE cns\.|CREATE UNIQUE INDEX \w+ *ON cns\.|CREATE INDEX \w+ *ON cns\.|ALTER TABLE cns\.|CREATE TRIGGER \w+ .*ON cns\.)')
out, cursor, dropped = [], 0, []
for s, e, t in stmts:
    out.extend(lines[cursor:s])
    if CNS_TABLE.match(t.lstrip()):
        dropped.append(t.strip().split('\n')[0][:70])
    else:
        out.append(t)
    cursor = e
out.extend(lines[cursor:])
body = '\n'.join(out)

header = """-- =====================================================================================================
-- MERGED SYSTEM  |  migration 2: the courses module tables
--
-- Ported from the Support Service database (schemas lkp / sst / prg / fin / stg / logs). Same tables,
-- same rules. Changes made for the merge, and nothing else:
--   * the courses' own counselling tables (cns.*) are NOT created: the centre's counselling model
--     (booking.bookings, core.beneficiaries, core.therapists) is the only one. Migration 4 builds a
--     read-only cns schema on top of it so the courses' reporting keeps working unchanged.
--   * every link that pointed at cns.sessions now points at booking.bookings (counselling_booking_id).
--   * prg.persons may hold a person with no mobile number, because the centre's list arrives name-only.
--   * people, accounts and money are joined to the centre in migrations 30-33 (unify_*).
-- =====================================================================================================

"""
open(DST, 'w', encoding='utf-8').write(header + body)
print("dropped:"); [print("  -", d) for d in dropped]
print("wrote", DST)

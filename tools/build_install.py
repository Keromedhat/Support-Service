#!/usr/bin/env python3
"""Build the three install bundles from the centre baseline and the merge migrations.

install/1_centre_baseline.sql   01-new-project (7) + 02-updates (6), in the order the system was built and tested
install/2_centre_admin.sql      03-admin (3) + 04-beneficiary-links (3)
install/3_merge.sql             the merge migrations, in filename order

Every source file keeps its own text verbatim. A file that does not open its own transaction is wrapped in one,
so a failure rolls that file back and nothing is left half-written. Each bundle starts with a guard that stops
loudly when it is run out of order or twice.
"""
import pathlib
import re

ROOT = pathlib.Path(__file__).resolve().parents[1]
BASE = ROOT / 'db' / 'centre-baseline'
MIGR = ROOT / 'supabase' / 'migrations'
OUT = ROOT / 'install'
OUT.mkdir(exist_ok=True)

# the order that was actually built and tested (db/rebuild_local.ps1), not alphabetical
UPDATES = ['updates.sql', 'counselor_shares.sql', 'dashboard_layout.sql',
           'workspace_features.sql', 'counselor_settlements_audit.sql', 'record_archive.sql']
NEW_PROJECT = ['001_schema.sql', '002_seed_therapists.sql', '003_seed_location_rooms.sql',
               '004_functions.sql', '005_views_dashboard.sql', '006_views_screens.sql', '007_finance_reports.sql']
ADMIN = ['create_admin_template.sql', 'grant_archive_permissions.sql', 'grant_current_admins.sql']
LINKS = ['beneficiary_counselors.sql', 'beneficiary_counselors_import.sql', 'beneficiary_counselors_preview.sql']

HAS_TX = re.compile(r'^\s*(begin|start transaction)\s*;', re.IGNORECASE | re.MULTILINE)


MISSING: list[str] = []


def block(rel: pathlib.Path, note: str | None = None, root: pathlib.Path = BASE) -> str:
    src = rel if rel.is_absolute() else (root / rel)
    if not src.exists():
        MISSING.append(src.as_posix())
        return ''
    body = src.read_text(encoding='utf-8')
    out = [f'\n-- =====================================================================================',
           f'-- FILE: {rel.as_posix()}',
           '-- =====================================================================================']
    if note:
        out.append(f'-- {note}')
    if not HAS_TX.search(body):
        out.append('begin;')
        out.append(body.rstrip())
        out.append('commit;')
    else:
        out.append(body.rstrip())
    return '\n'.join(out) + '\n'


HEAD = """-- =============================================================================================
--  {title}
--  {subtitle}
--
--  Run it in the Supabase SQL Editor as ONE paste, in this order:
--      1_centre_baseline.sql  ->  2_centre_admin.sql  ->  3_merge.sql
--  Read install/README.md first: it says how to check each step and what to do when one fails.
--  Nothing here touches a project that is already installed: each bundle stops with a clear
--  message instead of half-applying itself.
-- =============================================================================================

"""

GUARD1 = """-- ---------- guard: this bundle is for an EMPTY project ----------
do $$
begin
  if to_regclass('core.admins') is not null or to_regclass('core.beneficiaries') is not null then
    raise exception 'Bundle 1 already ran on this project (the centre tables exist). Run install/2_centre_admin.sql instead.';
  end if;
  raise notice 'Bundle 1: building the centre database from zero.';
end $$;
"""

GUARD2 = """-- ---------- guard: bundle 1 must be there first ----------
do $$
begin
  if to_regclass('core.admins') is null or to_regclass('core.beneficiaries') is null then
    raise exception 'The centre database is not there yet. Run install/1_centre_baseline.sql first.';
  end if;
  raise notice 'Bundle 2: the admin account and the beneficiary links.';
end $$;
"""

GUARD3 = """-- ---------- guard: the centre must be there and the merge must NOT be there ----------
do $$
begin
  if to_regclass('core.admins') is null or to_regclass('core.beneficiaries') is null then
    raise exception 'The centre database is not there yet. Run install/1_centre_baseline.sql first.';
  end if;
  if to_regclass('prg.persons') is not null then
    raise exception 'The merge already ran on this project (prg.persons exists). Nothing was changed.';
  end if;
  raise notice 'Bundle 3: merging the courses system into the centre database.';
end $$;
"""

# ---------- 1 ----------
parts = [HEAD.format(title='INSTALL 1 of 3 — THE CENTRE DATABASE FROM ZERO',
                     subtitle='The centre\'s own 13 files: the schema, the lookups, the therapists, the rooms, the rules, the views and the reports.'),
         GUARD1]
for name in NEW_PROJECT:
    parts.append(block(pathlib.Path('01-new-project') / name))
for name in UPDATES:
    parts.append(block(pathlib.Path('02-updates') / name))
parts.append("""
-- =====================================================================================
-- BUNDLE 1 FINISHED. Check it before going on (the answer must be 1):
--     select count(*) from core.beneficiaries;        -- the centre's beneficiaries (0 before the import)
--     select count(*) from core.therapists;           -- the centre's therapists
--     select count(*) from core.rooms;                -- the centre's rooms
-- =====================================================================================
do $$ begin raise notice 'BUNDLE 1 COMPLETE — the centre database is ready.'; end $$;
""")
(OUT / '1_centre_baseline.sql').write_text(''.join(parts), encoding='utf-8', newline='\r\n')

# ---------- 2 ----------
parts = [HEAD.format(title='INSTALL 2 of 3 — THE ADMIN ACCOUNT AND THE BENEFICIARY LINKS',
                     subtitle='Edit the block at the very top of this file BEFORE you run it (the admin email and name).'),
         GUARD2,
         """
-- =====================================================================================
--  EDIT ME — the two values below must be the real ones before this bundle will run.
--  The admin account itself is created in Supabase:  Authentication -> Users -> Add user.
--  This file only links that account to the centre (core.admins) with the manager's name.
--  If you leave the placeholder values, the file REFUSES to run — that is on purpose, so a
--  placeholder name never ends up in the sidebar and in the activity log.
-- =====================================================================================
"""]
parts.append(block(pathlib.Path('03-admin') / 'create_admin_template.sql',
                   note='the "EDIT ME" block is inside this file: v_email and v_name'))
for name in ADMIN[1:]:
    parts.append(block(pathlib.Path('03-admin') / name))
for name in LINKS:
    parts.append(block(pathlib.Path('04-beneficiary-links') / name,
                       note='read-only check (a SELECT, it changes nothing)' if name.endswith('preview.sql') else None))
parts.append("""
-- =====================================================================================
-- BUNDLE 2 FINISHED. Check it before going on:
--     select full_name from core.admins where is_active;      -- the manager's real name
--     select count(*) from core.beneficiaries;                -- 381
--     select count(*) from core.beneficiary_counselors;       -- the linked rows
-- =====================================================================================
do $$ begin raise notice 'BUNDLE 2 COMPLETE — the admin account and the beneficiary links are in.'; end $$;
""")
if MISSING:
    print('install/2_centre_admin.sql was NOT rewritten - these source files are not in this repository:')
    for name in MISSING:
        print('   missing  ' + name)
    print('   the committed bundle is left as it is; put those files back to regenerate it.')
else:
    (OUT / '2_centre_admin.sql').write_text(''.join(parts), encoding='utf-8', newline='\r\n')

# ---------- 3 ----------
migs = sorted(MIGR.glob('*.sql'))
parts = [HEAD.format(title='INSTALL 3 of 3 — THE MERGE (courses + centre in one database)',
                     subtitle=f'{len(migs)} migrations in filename order: one schema, one people table, one cash book, one set of accounts.'),
         GUARD3]
for m in migs:
    parts.append(block(m.relative_to(ROOT), root=ROOT))
parts.append("""
-- =====================================================================================
-- BUNDLE 3 FINISHED. Check it before you open the app:
--     select count(*) from prg.persons;               -- every beneficiary + every counsellor, once each
--     select access_role, count(*) from sst.support_team group by 1 order by 1;
--     select count(*) from api.public_courses;        -- the public site's courses
-- =====================================================================================
do $$ begin raise notice 'BUNDLE 3 COMPLETE — one system, one database.'; end $$;
""")
(OUT / '3_merge.sql').write_text(''.join(parts), encoding='utf-8', newline='\r\n')

for f in sorted(OUT.glob('*.sql')):
    print(f, f.stat().st_size, 'bytes', f.read_text(encoding='utf-8').count('-- FILE:'), 'source files')

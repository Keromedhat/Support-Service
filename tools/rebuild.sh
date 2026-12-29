#!/bin/bash
# Rebuild the scratch database from zero and run every migration in order.
set -u
DB="postgresql://postgres:@/merged?host=/tmp/pgdata"
python3 - <<'PY'
import pgserver
db = pgserver.get_server("/tmp/pgdata", cleanup_mode=None)
db.psql("drop database if exists merged;")
db.psql("create database merged;")
PY
psql "$DB" -v ON_ERROR_STOP=1 -q -f /tmp/build/db/local/00_supabase_stub.sql >/dev/null 2>&1 || { echo "STUB FAILED"; exit 1; }
C=/tmp/merge/doc/Support-Counselling/Database
for f in $C/01-new-project/00[1-7]*.sql \
         $C/02-updates/updates.sql $C/02-updates/counselor_shares.sql $C/02-updates/dashboard_layout.sql \
         $C/02-updates/workspace_features.sql $C/02-updates/counselor_settlements_audit.sql $C/02-updates/record_archive.sql \
         $C/04-beneficiary-links/beneficiary_counselors.sql $C/04-beneficiary-links/beneficiary_counselors_import.sql; do
  out=$(psql "$DB" -v ON_ERROR_STOP=1 -q -f "$f" 2>&1); code=$?
  if [ $code -ne 0 ]; then echo "BASELINE FAIL $f"; echo "$out" | head -6; exit 1; fi
done
echo "centre baseline: ok"
for f in /tmp/build/supabase/migrations/*.sql; do
  out=$(psql "$DB" -v ON_ERROR_STOP=1 -q -f "$f" 2>&1); code=$?
  if [ $code -ne 0 ]; then echo "MIGRATION FAIL $(basename $f)"; echo "$out" | grep -v NOTICE | head -12; exit 1; fi
done
echo "all migrations: ok"

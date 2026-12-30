#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
export PATH="/opt/homebrew/opt/postgresql@17/bin:${PATH}"
DB="${WATCH_AUDIT_DB:-watch_round3}"
dropdb --if-exists "$DB"
createdb "$DB"
psql -d "$DB" -v ON_ERROR_STOP=1 -f "$ROOT/live_schema_fixture.sql"
psql -d "$DB" -v ON_ERROR_STOP=1 -f "$ROOT/apply.sql"
psql -d "$DB" -v ON_ERROR_STOP=1 -f "$ROOT/grant_allowlist.sql"
psql -d "$DB" -v ON_ERROR_STOP=1 -f "$ROOT/round3_suite.sql"
psql -d "$DB" -v ON_ERROR_STOP=1 -f "$ROOT/round4_suite.sql"
python3 "$ROOT/run_merge_vectors.py" "$DB"
psql -d "$DB" -v ON_ERROR_STOP=1 -c "select count(*) as watch_rows from public.watch_live_sets;"
psql -d "$DB" -v ON_ERROR_STOP=1 -f "$ROOT/rollback.sql"
psql -d "$DB" -v ON_ERROR_STOP=1 -c "select public.watch_sync_capability();"
psql -d "$DB" -v ON_ERROR_STOP=1 -c "select count(*) as kept_watch_rows from public.watch_live_sets;"
if psql -d "$DB" -At -c "select has_function_privilege('authenticated', 'public.watch_upsert_own_set(date, text, text, text, integer, text, numeric, timestamptz, text, text, boolean)', 'EXECUTE');" | grep -q t; then
  echo "rollback left watch_upsert_own_set executable" >&2
  exit 1
fi
psql -d "$DB" -v ON_ERROR_STOP=1 -f "$ROOT/apply.sql"
psql -d "$DB" -v ON_ERROR_STOP=1 -c "select public.watch_sync_capability();"
bash "$ROOT/test_postgrest.sh" "$DB"
bash "$ROOT/test_deadlock.sh" "$DB"
echo "round3 local suite passed"

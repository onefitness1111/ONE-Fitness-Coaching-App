#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
DB="${WATCH_AUDIT_DB:-watch_audit}"
dropdb --if-exists "$DB"
createdb "$DB"
psql -d "$DB" -v ON_ERROR_STOP=1 -f real_live_schema.sql
psql -d "$DB" -v ON_ERROR_STOP=1 -f contract_requests.sql
psql -d "$DB" -v ON_ERROR_STOP=1 -f audit_suite.sql
bash ./test_concurrent.sh "$DB"
dropdb --if-exists "$DB"
createdb "$DB"
psql -d "$DB" -v ON_ERROR_STOP=1 -f test_live.sql
echo "watch audit suite passed"

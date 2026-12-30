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
dropdb --if-exists "${DB}_session"
createdb "${DB}_session"
psql -d "${DB}_session" -v ON_ERROR_STOP=1 -f real_live_schema.sql
psql -d "${DB}_session" -v ON_ERROR_STOP=1 -f apply.sql
psql -d "${DB}_session" -v ON_ERROR_STOP=1 -f session_boundary.sql
psql -d "$DB" -v ON_ERROR_STOP=1 -f adversarial_suite.sql
echo "watch audit suite passed"

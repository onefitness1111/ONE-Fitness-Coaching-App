#!/usr/bin/env bash
# One command for the purchase-identity checks. Local Postgres only.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DB="${PURCHASE_IDENTITY_DB:-purchase_identity_test}"
OUT="$ROOT/supabase/tests/purchase_identity_runner.out"
PSQL=(sudo -u postgres psql -v ON_ERROR_STOP=1)

sudo -u postgres dropdb --if-exists "$DB"
sudo -u postgres createdb "$DB"

{
  echo "purchase identity runner"
  echo "database: local $DB"
  "${PSQL[@]}" -d "$DB" -f "$ROOT/supabase/tests/purchase_identity_audit.sql"
  echo "audit sql: passed"

  sudo -u postgres dropdb --if-exists "${DB}_conc"
  sudo -u postgres createdb "${DB}_conc"
  "${PSQL[@]}" -d "${DB}_conc" -f "$ROOT/supabase/tests/session_low_live_schema.sql" >/dev/null
  "${PSQL[@]}" -d "${DB}_conc" -f "$ROOT/supabase/migrations/20261230190000_package_entry_session_count.sql" >/dev/null
  "${PSQL[@]}" -d "${DB}_conc" -f "$ROOT/supabase/migrations/20261230194500_primary_follows_sessions.sql" >/dev/null
  "${PSQL[@]}" -d "${DB}_conc" -f "$ROOT/supabase/migrations/20261230220000_session_low_and_package_end.sql" >/dev/null
  "${PSQL[@]}" -d "${DB}_conc" -f "$ROOT/supabase/migrations/20261231010000_package_purchase_identity.sql" >/dev/null
  "${PSQL[@]}" -d "${DB}_conc" <<'SQL'
insert into public.profiles (id, role) values ('00000000-0000-0000-0000-0000000000e1', 'client');
insert into public.membership_plans (id, data) values ('pkg8', '{"kind":"package","maxSessions":8}');
insert into public.clients (profile_id, membership_plan_id, plans) values (
  '00000000-0000-0000-0000-0000000000e1', 'pkg8',
  '[{"planId":"pkg8","status":"active","startDate":"2026-12-30","entryId":"buy-a"},
    {"planId":"pkg8","status":"active","startDate":"2026-12-30","entryId":"buy-b"}]'
);
SQL

  # Two sessions patch different purchases at the same time.
  "${PSQL[@]}" -d "${DB}_conc" -c "select public.patch_plan_entry('00000000-0000-0000-0000-0000000000e1','buy-a','{\"note\":\"a\"}'::jsonb,'{}'::text[]);" >/tmp/conc-a.log &
  pid_a=$!
  "${PSQL[@]}" -d "${DB}_conc" -c "select public.patch_plan_entry('00000000-0000-0000-0000-0000000000e1','buy-b','{\"note\":\"b\"}'::jsonb,'{}'::text[]);" >/tmp/conc-b.log &
  pid_b=$!
  wait "$pid_a"
  wait "$pid_b"
  notes="$("${PSQL[@]}" -d "${DB}_conc" -Atc "select string_agg(e->>'note', ',' order by e->>'entryId') from public.clients c, jsonb_array_elements(c.plans) e where c.profile_id = '00000000-0000-0000-0000-0000000000e1'")"
  if [[ "$notes" != "a,b" ]]; then
    echo "concurrency failed: $notes"
    exit 1
  fi
  echo "concurrency: both purchases kept their own write ($notes)"

  # A stale whole-list write is refused after the row changed.
  if "${PSQL[@]}" -d "${DB}_conc" -c "select public.replace_client_plans_locked('00000000-0000-0000-0000-0000000000e1', '[]'::jsonb, '[]'::jsonb, null);" >/tmp/cas.log 2>&1; then
    echo "compare-and-swap accepted a stale plans list"
    exit 1
  fi
  echo "compare-and-swap: stale plans list refused"

  node --test "$ROOT/supabase/functions/_shared/membershipEntries.test.mjs" "$ROOT/supabase/tests/edge_handler_contracts.test.mjs"
  echo "handler contracts: passed"
} | tee "$OUT"

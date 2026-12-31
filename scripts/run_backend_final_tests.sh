#!/usr/bin/env bash
# Execute the remaining backend checklist rows against local PostgREST.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PSQL=(sudo -u postgres psql -v ON_ERROR_STOP=1)
SECRET="local-purchase-identity-test-secret-key"
PORT=54322
POSTGREST_BIN="${POSTGREST_BIN:-/tmp/postgrest}"

jwt() {
  python3 - "$SECRET" <<'PY'
import base64, hashlib, hmac, json, sys
secret = sys.argv[1].encode()
def b64(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()
header = b64(json.dumps({"alg":"HS256","typ":"JWT"}, separators=(",", ":")).encode())
payload = b64(json.dumps({"role":"service_role"}, separators=(",", ":")).encode())
sig = b64(hmac.new(secret, f"{header}.{payload}".encode(), hashlib.sha256).digest())
print(f"{header}.{payload}.{sig}")
PY
}

stop_postgrest() {
  if [[ -f /tmp/postgrest.pid ]]; then
    sudo kill "$(cat /tmp/postgrest.pid)" 2>/dev/null || true
    sleep 0.4
  fi
}

start_postgrest() {
  local db="$1"
  stop_postgrest
  cat > /tmp/postgrest.conf <<EOF
db-uri = "postgres://postgres@/${db}?host=/var/run/postgresql"
db-schemas = "public"
db-anon-role = "anon"
jwt-secret = "${SECRET}"
server-port = ${PORT}
EOF
  sudo -u postgres "$POSTGREST_BIN" /tmp/postgrest.conf > /tmp/postgrest.log 2>&1 &
  echo $! > /tmp/postgrest.pid
  for _ in $(seq 1 40); do
    if curl -sf "http://127.0.0.1:${PORT}/" >/dev/null; then
      return 0
    fi
    sleep 0.25
  done
  echo "PostgREST did not start for ${db}"
  cat /tmp/postgrest.log
  exit 1
}

if [[ ! -f /tmp/stage2-firebase.json ]]; then
  openssl genrsa -out /tmp/stage2-firebase.pem 2048 >/dev/null 2>&1
  python3 - <<'PY'
import json
pem = open("/tmp/stage2-firebase.pem").read()
json.dump({
  "project_id": "stage2",
  "client_email": "stage2@example.test",
  "private_key": pem,
}, open("/tmp/stage2-firebase.json", "w"))
PY
fi

TOKEN="$(jwt)"
FIREBASE="$(cat /tmp/stage2-firebase.json)"

stop_postgrest
sudo -u postgres dropdb --if-exists backend_final
sudo -u postgres createdb backend_final
"${PSQL[@]}" -d backend_final -f "$ROOT/supabase/tests/session_low_live_schema.sql" >/dev/null
"${PSQL[@]}" -d backend_final -f "$ROOT/supabase/tests/billing_e2e_schema.sql" >/dev/null
"${PSQL[@]}" -d backend_final -f "$ROOT/supabase/migrations/20261230190000_package_entry_session_count.sql" >/dev/null
"${PSQL[@]}" -d backend_final -f "$ROOT/supabase/migrations/20261230194500_primary_follows_sessions.sql" >/dev/null
"${PSQL[@]}" -d backend_final -f "$ROOT/supabase/tests/backend_final_schema.sql" >/dev/null
"${PSQL[@]}" -d backend_final -f "$ROOT/supabase/migrations/20261230220000_session_low_and_package_end.sql" >/dev/null
"${PSQL[@]}" -d backend_final -f "$ROOT/supabase/migrations/20261230120000_package_expiry_warnings.sql" >/dev/null
"${PSQL[@]}" -d backend_final -f "$ROOT/supabase/tests/billing_e2e_schema.sql" >/dev/null
"${PSQL[@]}" -d backend_final -f "$ROOT/supabase/tests/backend_final_schema.sql" >/dev/null

# A12-a: schedule the alert worker from this database's functions URL.
"${PSQL[@]}" -d backend_final <<'SQL'
update public.session_feature_flags
   set functions_base_url = 'https://stage.example.test'
 where id;
select public.schedule_session_low_alerts();
SQL
cron_cmd="$("${PSQL[@]}" -d backend_final -Atc "select command from cron.job where jobname = 'session-low-alerts'")"
if [[ "$cron_cmd" != *"https://stage.example.test/functions/v1/session-low-alerts"* ]]; then
  echo "alert cron did not use functions_base_url: $cron_cmd"
  exit 1
fi
if [[ "$cron_cmd" == *"rivhgutksyddeckieknc"* ]]; then
  echo "alert cron hardcoded the production endpoint"
  exit 1
fi
echo "PASS A12-a"

# R-P0-6f: removal waits on the client row before it holds the schedule row.
"${PSQL[@]}" -d backend_final <<'SQL'
insert into public.profiles (id, role, name, email) values
  ('00000000-0000-0000-0000-00000000f6a1', 'client', 'Lock', 'lock@example.test')
on conflict do nothing;
insert into public.membership_plans (id, data) values
  ('pkg8', '{"kind":"package","name":"Eight","priceCents":8000,"maxSessions":1}')
on conflict (id) do update set data = excluded.data;
insert into public.clients (profile_id, membership_plan_id, plans) values (
  '00000000-0000-0000-0000-00000000f6a1', 'pkg8',
  '[{"planId":"pkg8","status":"active","startDate":"2026-12-01","entryId":"lock-pkg","maxSessionsOverride":1}]'
) on conflict (profile_id) do update set plans = excluded.plans;
insert into public.bookings (client_id, date, plan_id, attendance_status)
values ('00000000-0000-0000-0000-00000000f6a1', '2026-12-02', 'pkg8', 'checked-in');
update public.session_feature_flags set package_end_removal_enabled = true where id;
insert into public.package_end_schedules (client_id, entry_key, plan_id, enrollment_start, ends_at, created_at)
values ('00000000-0000-0000-0000-00000000f6a1', 'lock-pkg', 'pkg8', '2026-12-01', now() - interval '1 hour', now() - interval '49 hours')
on conflict do nothing;
SQL

sudo -u postgres psql -d backend_final -v ON_ERROR_STOP=1 <<'SQL' >/tmp/lock-holder.log 2>&1 &
begin;
select 1 from public.clients where profile_id = '00000000-0000-0000-0000-00000000f6a1' for update;
select pg_sleep(6);
commit;
SQL
holder_pid=$!
for _ in $(seq 1 30); do
  holder_ready="$("${PSQL[@]}" -d backend_final -Atc "
    select count(*) from pg_stat_activity
    where datname = 'backend_final' and state = 'active' and query like '%pg_sleep(6)%'
  ")"
  if [[ "$holder_ready" != "0" ]]; then
    break
  fi
  sleep 0.2
done
sudo -u postgres psql -d backend_final -v ON_ERROR_STOP=1 -c "select public.apply_due_package_ends();" >/tmp/lock-waiter.log 2>&1 &
waiter_pid=$!
waiting=0
held_schedule=0
for _ in $(seq 1 20); do
  waiting="$("${PSQL[@]}" -d backend_final -Atc "
    select count(*) from pg_stat_activity
    where datname = 'backend_final'
      and wait_event_type = 'Lock'
      and query like '%apply_due_package_ends%'
  ")"
  held_schedule="$("${PSQL[@]}" -d backend_final -Atc "
    select count(*)
    from pg_locks l
    join pg_class c on c.oid = l.relation
    join pg_stat_activity a on a.pid = l.pid
    where l.granted
      and c.relname = 'package_end_schedules'
      and l.mode in ('RowShareLock', 'RowExclusiveLock', 'ShareLock', 'ShareRowExclusiveLock', 'ExclusiveLock', 'AccessExclusiveLock')
      and a.query like '%apply_due_package_ends%'
  ")"
  if [[ "$waiting" != "0" ]]; then
    break
  fi
  sleep 0.2
done
wait "$waiter_pid"
wait "$holder_pid"
if [[ "$waiting" == "0" ]]; then
  echo "removal did not wait on the client lock"
  cat /tmp/lock-waiter.log
  exit 1
fi
if [[ "$held_schedule" != "0" ]]; then
  echo "removal locked the schedule row before the client: $held_schedule"
  exit 1
fi
echo "PASS R-P0-6f"

start_postgrest backend_final
POSTGREST_URL="http://127.0.0.1:${PORT}" TEST_JWT="$TOKEN" TEST_FIREBASE="$FIREBASE" BACKEND_DB=backend_final \
  deno run --allow-net --allow-env --allow-read --allow-run "$ROOT/supabase/tests/backend_final_e2e.ts"

echo "backend final tests passed"

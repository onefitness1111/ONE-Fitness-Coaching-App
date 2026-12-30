#!/usr/bin/env bash
# Execute the billing handlers against local PostgREST and mocked Stripe.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PSQL=(sudo -u postgres psql -v ON_ERROR_STOP=1)
POSTGREST_BIN="${POSTGREST_BIN:-/tmp/postgrest}"
SECRET="local-purchase-identity-test-secret-key"
PORT=54322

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

start_postgrest() {
  local db="$1"
  if [[ -f /tmp/postgrest.pid ]]; then
    sudo kill "$(cat /tmp/postgrest.pid)" 2>/dev/null || true
    sleep 0.3
  fi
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

stop_postgrest() {
  if [[ -f /tmp/postgrest.pid ]]; then
    sudo kill "$(cat /tmp/postgrest.pid)" 2>/dev/null || true
    sleep 0.4
  fi
}

prepare_base() {
  local db="$1"
  stop_postgrest
  sudo -u postgres dropdb --if-exists "$db"
  sudo -u postgres createdb "$db"
  "${PSQL[@]}" -d "$db" -f "$ROOT/supabase/tests/session_low_live_schema.sql" >/dev/null
  "${PSQL[@]}" -d "$db" -f "$ROOT/supabase/tests/billing_e2e_schema.sql" >/dev/null
}

TOKEN="$(jwt)"

prepare_base billing_e2e
"${PSQL[@]}" -d billing_e2e -f "$ROOT/supabase/migrations/20261230190000_package_entry_session_count.sql" >/dev/null
"${PSQL[@]}" -d billing_e2e -f "$ROOT/supabase/migrations/20261230194500_primary_follows_sessions.sql" >/dev/null
"${PSQL[@]}" -d billing_e2e -f "$ROOT/supabase/migrations/20261230220000_session_low_and_package_end.sql" >/dev/null
"${PSQL[@]}" -d billing_e2e -f "$ROOT/supabase/tests/billing_e2e_schema.sql" >/dev/null
"${PSQL[@]}" -d billing_e2e -c "grant execute on all functions in schema public to service_role;" >/dev/null

prepare_base billing_pre

prepare_base billing_rollback
"${PSQL[@]}" -d billing_rollback -f "$ROOT/supabase/migrations/20261230190000_package_entry_session_count.sql" >/dev/null
"${PSQL[@]}" -d billing_rollback -f "$ROOT/supabase/manual/rollback_package_entry_session_count.sql" >/dev/null
"${PSQL[@]}" -d billing_rollback -f "$ROOT/supabase/tests/billing_e2e_schema.sql" >/dev/null
"${PSQL[@]}" -d billing_rollback -c "grant execute on all functions in schema public to service_role;" >/dev/null

start_postgrest billing_e2e
POSTGREST_URL="http://127.0.0.1:${PORT}" TEST_JWT="$TOKEN" BILLING_PHASE=migrated \
  deno run --allow-net --allow-env --allow-read --allow-run "$ROOT/supabase/tests/billing_e2e.ts"

start_postgrest billing_pre
POSTGREST_URL="http://127.0.0.1:${PORT}" TEST_JWT="$TOKEN" BILLING_PHASE=premigration \
  deno run --allow-net --allow-env --allow-read --allow-run "$ROOT/supabase/tests/billing_e2e.ts"

start_postgrest billing_rollback
POSTGREST_URL="http://127.0.0.1:${PORT}" TEST_JWT="$TOKEN" BILLING_PHASE=rollback \
  deno run --allow-net --allow-env --allow-read --allow-run "$ROOT/supabase/tests/billing_e2e.ts"

echo "billing e2e passed"

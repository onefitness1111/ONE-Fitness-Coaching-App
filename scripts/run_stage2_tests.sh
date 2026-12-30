#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
bash "$ROOT/scripts/run_stage2_sql.sh"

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

prep() {
  local db="$1"
  stop_postgrest
  sudo -u postgres dropdb --if-exists "$db"
  sudo -u postgres createdb "$db"
  "${PSQL[@]}" -d "$db" -f "$ROOT/supabase/tests/session_low_live_schema.sql" >/dev/null
  "${PSQL[@]}" -d "$db" -f "$ROOT/supabase/tests/billing_e2e_schema.sql" >/dev/null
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

prep stage2_e2e
"${PSQL[@]}" -d stage2_e2e -f "$ROOT/supabase/migrations/20261230190000_package_entry_session_count.sql" >/dev/null
"${PSQL[@]}" -d stage2_e2e -f "$ROOT/supabase/migrations/20261230194500_primary_follows_sessions.sql" >/dev/null
"${PSQL[@]}" -d stage2_e2e -f "$ROOT/supabase/migrations/20261230220000_session_low_and_package_end.sql" >/dev/null
"${PSQL[@]}" -d stage2_e2e -f "$ROOT/supabase/tests/billing_e2e_schema.sql" >/dev/null
"${PSQL[@]}" -d stage2_e2e -c "grant execute on all functions in schema public to service_role;" >/dev/null
start_postgrest stage2_e2e
POSTGREST_URL="http://127.0.0.1:${PORT}" TEST_JWT="$TOKEN" STAGE2_PHASE=migrated STAGE2_DB=stage2_e2e TEST_FIREBASE="$FIREBASE" \
  deno run --allow-net --allow-env --allow-read --allow-run "$ROOT/supabase/tests/stage2_e2e.ts"

prep stage2_pre
start_postgrest stage2_pre
POSTGREST_URL="http://127.0.0.1:${PORT}" TEST_JWT="$TOKEN" STAGE2_PHASE=premigration STAGE2_DB=stage2_pre \
  deno run --allow-net --allow-env --allow-read --allow-run "$ROOT/supabase/tests/stage2_e2e.ts"

prep stage2_rolled
"${PSQL[@]}" -d stage2_rolled -f "$ROOT/supabase/migrations/20261230190000_package_entry_session_count.sql" >/dev/null
"${PSQL[@]}" -d stage2_rolled -f "$ROOT/supabase/manual/rollback_package_entry_session_count.sql" >/dev/null
"${PSQL[@]}" -d stage2_rolled -f "$ROOT/supabase/tests/billing_e2e_schema.sql" >/dev/null
start_postgrest stage2_rolled
POSTGREST_URL="http://127.0.0.1:${PORT}" TEST_JWT="$TOKEN" STAGE2_PHASE=rollback STAGE2_DB=stage2_rolled \
  deno run --allow-net --allow-env --allow-read --allow-run "$ROOT/supabase/tests/stage2_e2e.ts"

echo "stage2 tests passed"

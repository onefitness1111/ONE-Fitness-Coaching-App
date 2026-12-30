#!/usr/bin/env bash
# One runner for the package audit: billing, SQL, alerts, Flutter, and the
# PostgREST assignment page limit.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${PACKAGE_AUDIT_OUT:-$ROOT/docs/package-audit-test-output.txt}"
POSTGREST_BIN="${POSTGREST_BIN:-/tmp/postgrest}"
SECRET="local-purchase-identity-test-secret-key"
PORT=54322

mkdir -p "$(dirname "$OUT")"
exec > >(tee "$OUT") 2>&1
trap 'status=$?; if [[ $status -ne 0 ]]; then echo "package audit runner failed: $status"; fi' EXIT

echo "package audit runner"
echo "started $(date -u +%Y-%m-%dT%H:%M:%SZ)"

echo
echo "== purchase identity =="
bash "$ROOT/scripts/run_purchase_identity_tests.sh"

echo
echo "== purchase key contract and session review blockers =="
for suite in purchase_key_contract session_review_blockers plan_save_snapshot; do
  db="audit_${suite}"
  sudo -u postgres dropdb --if-exists "$db"
  sudo -u postgres createdb "$db"
  (
    cd "$ROOT"
    sudo -u postgres psql -d "$db" -v ON_ERROR_STOP=1 -f "$ROOT/supabase/tests/${suite}.sql"
  )
  echo "${suite}: passed"
done

echo
echo "== billing handlers =="
bash "$ROOT/scripts/run_billing_e2e.sh"

echo
echo "== stage 2 sql and alerts =="
bash "$ROOT/scripts/run_stage2_tests.sh"

echo
echo "== remaining backend rows =="
bash "$ROOT/scripts/run_backend_final_tests.sh"

echo
echo "== primary switch node test =="
node --test "$ROOT/supabase/migrations/primary_follows_sessions.test.mjs"

echo
echo "== replace_client_plans_locked caller payloads =="
sudo -u postgres dropdb --if-exists slot_callers
sudo -u postgres createdb slot_callers
sudo -u postgres psql -v ON_ERROR_STOP=1 -d slot_callers -f "$ROOT/supabase/tests/session_low_live_schema.sql" >/dev/null
sudo -u postgres psql -v ON_ERROR_STOP=1 -d slot_callers -f "$ROOT/supabase/migrations/20261230190000_package_entry_session_count.sql" >/dev/null
sudo -u postgres psql -v ON_ERROR_STOP=1 -d slot_callers -f "$ROOT/supabase/tests/replace_plans_slot_callers.sql"

echo
echo "== cancel subscription fallback =="
node --test "$ROOT/supabase/functions/_shared/membershipEntries.test.mjs" "$ROOT/supabase/tests/edge_handler_contracts.test.mjs"

echo
echo "== PostgREST assignment row limit =="
sudo -u postgres dropdb --if-exists package_entry_limit
sudo -u postgres createdb package_entry_limit
sudo -u postgres psql -v ON_ERROR_STOP=1 -d package_entry_limit -f "$ROOT/supabase/tests/session_low_live_schema.sql" >/dev/null
sudo -u postgres psql -v ON_ERROR_STOP=1 -d package_entry_limit -f "$ROOT/supabase/migrations/20261230190000_package_entry_session_count.sql" >/dev/null
sudo -u postgres psql -v ON_ERROR_STOP=1 -d package_entry_limit <<'SQL'
insert into public.profiles (id, role, name) values
  ('00000000-0000-0000-0000-00000000aa01', 'client', 'Limit');
insert into public.membership_plans (id, data) values
  ('pkg8', '{"kind":"package","maxSessions":8}');
insert into public.clients (profile_id, membership_plan_id, plans) values (
  '00000000-0000-0000-0000-00000000aa01', 'pkg8',
  '[{"planId":"pkg8","status":"active","startDate":"2026-12-01","entryId":"limit-pkg"}]'
);
insert into public.bookings (id, client_id, date, plan_id, attendance_status)
select ('00000000-0000-0000-0000-' || lpad(g::text, 12, '0'))::uuid,
       '00000000-0000-0000-0000-00000000aa01',
       '2026-12-02', 'pkg8', 'checked-in'
from generate_series(1, 3) g;
grant select on public.package_booking_entries to service_role, anon, authenticated;
SQL
if [[ -f /tmp/postgrest.pid ]]; then
  sudo kill "$(cat /tmp/postgrest.pid)" 2>/dev/null || true
  sleep 0.4
fi
cat > /tmp/postgrest-limit.conf <<EOF
db-uri = "postgres://postgres@/package_entry_limit?host=/var/run/postgresql"
db-schemas = "public"
db-anon-role = "anon"
jwt-secret = "${SECRET}"
server-port = ${PORT}
max-rows = 2
EOF
sudo -u postgres "$POSTGREST_BIN" /tmp/postgrest-limit.conf > /tmp/postgrest-limit.log 2>&1 &
echo $! > /tmp/postgrest.pid
for _ in $(seq 1 40); do
  if curl -sf "http://127.0.0.1:${PORT}/" >/dev/null; then
    break
  fi
  sleep 0.25
done
python3 - "$SECRET" <<'PY'
import base64, hashlib, hmac, json, sys, urllib.request
secret = sys.argv[1].encode()
def b64(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()
header = b64(json.dumps({"alg":"HS256","typ":"JWT"}, separators=(",", ":")).encode())
payload = b64(json.dumps({"role":"service_role"}, separators=(",", ":")).encode())
sig = b64(hmac.new(secret, f"{header}.{payload}".encode(), hashlib.sha256).digest())
token = f"{header}.{payload}.{sig}"

def get(path):
    req = urllib.request.Request(
        "http://127.0.0.1:54322" + path,
        headers={"Authorization": f"Bearer {token}", "apikey": token},
    )
    with urllib.request.urlopen(req) as res:
        return json.loads(res.read().decode())

capped = get("/package_booking_entries?select=booking_id,entry_key")
if len(capped) != 2:
    raise SystemExit(f"PostgREST max-rows did not cap the assignment read: {len(capped)}")
page1 = get("/package_booking_entries?select=booking_id,entry_key&order=booking_id&limit=2&offset=0")
page2 = get("/package_booking_entries?select=booking_id,entry_key&order=booking_id&limit=2&offset=2")
paged = page1 + page2
if len(paged) != 3:
    raise SystemExit(f"paged assignment read missed rows: {len(paged)}")
print("PASS PostgREST max-rows caps an unpaged assignment read at 2")
print("PASS paged assignment read returns all 3 rows")
PY
sudo kill "$(cat /tmp/postgrest.pid)" 2>/dev/null || true

echo
echo "== Flutter package tests =="
(
  cd "$ROOT"
  flutter test \
    test/package_flutter_stage3_test.dart \
    test/plan_save_snapshot_test.dart \
    test/purchase_key_contract_test.dart \
    test/plan_linked_session_count_test.dart \
    test/sessions_remaining_badge_test.dart \
    test/package_renewal_test.dart \
    test/session_allowance_test.dart \
    test/session_low_test.dart
)

echo
echo "== Flutter tests against main =="
MAIN_DIR="$(mktemp -d)"
git -C "$ROOT" worktree add --detach "$MAIN_DIR" origin/main >/dev/null
cleanup_main() {
  git -C "$ROOT" worktree remove --force "$MAIN_DIR" >/dev/null 2>&1 || true
}
trap cleanup_main EXIT
branch_tests=(
  test/plan_linked_session_count_test.dart
  test/sessions_remaining_badge_test.dart
  test/package_renewal_test.dart
  test/session_allowance_test.dart
  test/session_low_test.dart
)
echo "branch:"
(cd "$ROOT" && flutter test "${branch_tests[@]}")
echo "main:"
main_present=()
for t in "${branch_tests[@]}"; do
  if [[ -f "$MAIN_DIR/$t" ]]; then
    main_present+=("$t")
  else
    echo "main does not have $t"
  fi
done
if [[ ${#main_present[@]} -gt 0 ]]; then
  (cd "$MAIN_DIR" && flutter pub get >/dev/null && flutter test "${main_present[@]}")
fi
if [[ -f "$ROOT/test/package_flutter_stage3_test.dart" && ! -f "$MAIN_DIR/test/package_flutter_stage3_test.dart" ]]; then
  echo "main does not have test/package_flutter_stage3_test.dart"
fi
if [[ -f "$ROOT/test/purchase_key_contract_test.dart" && ! -f "$MAIN_DIR/test/purchase_key_contract_test.dart" ]]; then
  echo "main does not have test/purchase_key_contract_test.dart"
fi

echo
echo "package audit runner passed"
echo "finished $(date -u +%Y-%m-%dT%H:%M:%SZ)"

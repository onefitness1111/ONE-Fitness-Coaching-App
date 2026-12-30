#!/usr/bin/env bash
# HTTP contract checks against local PostgREST. Does not touch production.
set -euo pipefail
DB="${1:-watch_n}"
PORT="${POSTGREST_PORT:-3010}"
SECRET="watch-sync-local-test-secret-not-for-production"
ROOT="$(cd "$(dirname "$0")" && pwd)"

psql -d "$DB" -v ON_ERROR_STOP=1 -q <<'SQL'
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'authenticator') then
    create role authenticator login noinherit password 'watch-sync-local';
  end if;
  if not exists (select 1 from pg_roles where rolname = 'anon') then
    create role anon nologin;
  end if;
end $$;
grant anon, authenticated, service_role to authenticator;
grant usage on schema public to anon, authenticated, service_role;
insert into public.profiles(id, role) values
  ('11111111-1111-1111-1111-111111111111', 'client'),
  ('33333333-3333-3333-3333-333333333333', 'coach'),
  ('44444444-4444-4444-4444-444444444444', 'coach')
on conflict do nothing;
insert into public.clients(profile_id) values ('11111111-1111-1111-1111-111111111111')
on conflict do nothing;
delete from public.bookings where client_id = '11111111-1111-1111-1111-111111111111';
delete from public.live_day_runs where client_id = '11111111-1111-1111-1111-111111111111' and ended_at is null;
SQL

CONF="$(mktemp)"
cat > "$CONF" <<EOF
db-uri = "postgres://authenticator:watch-sync-local@127.0.0.1:5432/${DB}"
db-schemas = "public"
db-anon-role = "anon"
jwt-secret = "${SECRET}"
server-port = ${PORT}
EOF

postgrest "$CONF" >/tmp/postgrest-watch.log 2>&1 &
PID=$!
trap 'kill $PID >/dev/null 2>&1 || true; rm -f "$CONF"' EXIT

for _ in $(seq 1 30); do
  if curl -sf "http://127.0.0.1:${PORT}/" >/dev/null; then
    break
  fi
  sleep 0.2
done

python3 - "$SECRET" "$PORT" <<'PY'
import base64, hashlib, hmac, json, sys, time, urllib.request

secret, port = sys.argv[1], sys.argv[2]

def b64(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()

def token(sub: str) -> str:
    header = b64(json.dumps({"alg": "HS256", "typ": "JWT"}).encode())
    payload = b64(json.dumps({
        "role": "authenticated",
        "sub": sub,
        "exp": int(time.time()) + 3600,
    }).encode())
    sig = hmac.new(secret.encode(), f"{header}.{payload}".encode(), hashlib.sha256).digest()
    return f"{header}.{payload}.{b64(sig)}"

def call(method, path, jwt, body=None):
    req = urllib.request.Request(
        f"http://127.0.0.1:{port}{path}",
        data=None if body is None else json.dumps(body).encode(),
        method=method,
        headers={
            "Authorization": f"Bearer {jwt}",
            "Content-Type": "application/json",
            "Accept": "application/json",
        },
    )
    try:
        with urllib.request.urlopen(req) as resp:
            raw = resp.read().decode()
            return resp.status, raw
    except urllib.error.HTTPError as err:
        return err.code, err.read().decode()

client = token("11111111-1111-1111-1111-111111111111")
coach = token("33333333-3333-3333-3333-333333333333")

status, body = call("POST", "/rpc/watch_sync_capability", client, {})
assert status == 200 and body.strip() == "true", (status, body)

status, body = call("POST", "/rpc/watch_upsert_own_set", client, {
    "p_date": "2026-12-30",
    "p_day": "http-day",
    "p_program": "prog",
    "p_exercise": "Bench",
    "p_set": 1,
    "p_field": "reps",
    "p_value": 9,
    "p_at": "2026-12-30T12:00:00Z",
    "p_attempt": "att-http",
})
assert status == 200, (status, body)
saved = json.loads(body)
assert saved["reps"] == 9 and saved["attempt_id"] == "att-http", saved

status, body = call("GET", "/watch_live_sets?attempt_id=eq.att-http&select=reps,weight,time_text,distance_text", client)
assert status == 200, (status, body)
rows = json.loads(body)
assert rows and rows[0]["reps"] == 9, rows

status, body = call("POST", "/rpc/watch_open_attempt", coach, {
    "p_client": "11111111-1111-1111-1111-111111111111",
    "p_date": "2026-12-30",
    "p_day": "http-day",
})
assert status == 200, (status, body)
assert body.strip() in ("", "null"), body

status, body = call("GET", "/watch_live_sets?attempt_id=eq.att-http&select=reps", coach)
assert status == 200, (status, body)
assert json.loads(body) == [], body

print("postgrest contract checks passed")
PY

# Coach RLS over HTTP: a booked session lets the coach read watch_live_sets.
psql -d "$DB" -v ON_ERROR_STOP=1 -q <<'SQL'
delete from public.bookings where client_id = '11111111-1111-1111-1111-111111111111';
insert into public.bookings(client_id, trainer_id, date, slot_min, duration_min, session_type)
values (
  '11111111-1111-1111-1111-111111111111',
  '33333333-3333-3333-3333-333333333333',
  (now() at time zone 'America/Los_Angeles')::date,
  extract(hour from now() at time zone 'America/Los_Angeles')::int * 60
    + extract(minute from now() at time zone 'America/Los_Angeles')::int,
  60,
  'semi-private'
);
SQL

python3 - "$SECRET" "$PORT" <<'PY'
import base64, hashlib, hmac, json, sys, time, urllib.request

secret, port = sys.argv[1], sys.argv[2]

def b64(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()

def token(sub: str) -> str:
    header = b64(json.dumps({"alg": "HS256", "typ": "JWT"}).encode())
    payload = b64(json.dumps({"role": "authenticated", "sub": sub, "exp": int(time.time()) + 3600}).encode())
    sig = hmac.new(secret.encode(), f"{header}.{payload}".encode(), hashlib.sha256).digest()
    return f"{header}.{payload}.{b64(sig)}"

def call(method, path, jwt, body=None):
    req = urllib.request.Request(
        f"http://127.0.0.1:{port}{path}",
        data=None if body is None else json.dumps(body).encode(),
        method=method,
        headers={"Authorization": f"Bearer {jwt}", "Content-Type": "application/json", "Accept": "application/json"},
    )
    try:
        with urllib.request.urlopen(req) as resp:
            return resp.status, resp.read().decode()
    except urllib.error.HTTPError as err:
        return err.code, err.read().decode()

client = token("11111111-1111-1111-1111-111111111111")
coach = token("33333333-3333-3333-3333-333333333333")
today = __import__("datetime").datetime.now().strftime("%Y-%m-%d")
status, body = call("POST", "/rpc/watch_upsert_own_set", client, {
    "p_date": today, "p_day": "http-booked", "p_program": "prog", "p_exercise": "Bench",
    "p_set": 1, "p_field": "time", "p_value": None, "p_at": "2026-12-30T12:00:00Z",
    "p_attempt": "att-http-booked", "p_text": "1:30", "p_cleared": False,
})
assert status == 200, (status, body)
status, body = call("GET", "/watch_live_sets?attempt_id=eq.att-http-booked&select=time_text", coach)
assert status == 200, (status, body)
rows = json.loads(body)
assert rows and rows[0]["time_text"] == "1:30", rows
print("postgrest coach rls checks passed")
PY

TODAY=$(psql -d "$DB" -tAc "select (now() at time zone public.watch_business_timezone())::date::text;")
python3 "$ROOT/test_client_contract.py" "$SECRET" "$PORT" "$TODAY"

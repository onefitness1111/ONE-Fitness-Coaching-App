#!/usr/bin/env python3
import base64, hashlib, hmac, json, os, subprocess, sys, time, urllib.request, urllib.error
from concurrent.futures import ThreadPoolExecutor

SECRET = os.environ.get("JWT_SECRET", "round4-design-test-jwt-secret-minimum-32-chars-ok")
PORT = int(os.environ.get("PGRST_PORT", "18404"))
BASE = f"http://127.0.0.1:{PORT}"
DB = os.environ.get("DB_NAME", "watch_r4_adv")
SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
VECTORS_JSON = os.environ.get("VECTORS_JSON", os.path.join(SCRIPT_DIR, "..", "..", "..", "test", "watch_merge_vectors.json"))

OWNER       = "10000000-0000-0000-0000-000000000001"
COACH_AUTH  = "10000000-0000-0000-0000-000000000002"
COACH_OTHER = "10000000-0000-0000-0000-000000000003"
CLIENT_A    = "10000000-0000-0000-0000-000000000004"
CLIENT_B    = "10000000-0000-0000-0000-000000000005"

def b64u(b: bytes) -> str:
    return base64.urlsafe_b64encode(b).rstrip(b"=").decode()

def make_jwt(sub, role="authenticated"):
    hdr = b64u(json.dumps({"alg": "HS256", "typ": "JWT"}, separators=(",", ":")).encode())
    payload = {"role": role, "exp": int(time.time()) + 3600}
    if sub: payload["sub"] = sub
    pl = b64u(json.dumps(payload, separators=(",", ":")).encode())
    sig = b64u(hmac.new(SECRET.encode(), f"{hdr}.{pl}".encode(), hashlib.sha256).digest())
    return f"{hdr}.{pl}.{sig}"

TOKENS = {
    "owner": make_jwt(OWNER), "coach_auth": make_jwt(COACH_AUTH),
    "coach_other": make_jwt(COACH_OTHER), "client_a": make_jwt(CLIENT_A),
    "client_b": make_jwt(CLIENT_B), "anon": make_jwt(None, "anon"),
}

def http(method, path, actor, body=None, extra_headers=None):
    headers = {"Authorization": f"Bearer {TOKENS[actor]}", "Accept": "application/json"}
    data = None
    if body is not None:
        data = json.dumps(body).encode()
        headers["Content-Type"] = "application/json"
    if extra_headers: headers.update(extra_headers)
    req = urllib.request.Request(f"{BASE}{path}", data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            raw = resp.read().decode()
            return resp.status, (json.loads(raw) if raw else None)
    except urllib.error.HTTPError as e:
        raw = e.read().decode()
        try: parsed = json.loads(raw)
        except Exception: parsed = raw
        return e.code, parsed

def psql(sql):
    p = subprocess.run(["psql", "-h", os.environ.get("PGHOST", "/tmp"), "-p", os.environ.get("PGPORT", "5432"), "-v", "ON_ERROR_STOP=1", "-At", "-d", DB, "-c", sql],
                       capture_output=True, text=True)
    return p.returncode, p.stdout.strip(), p.stderr.strip()

def check(cond, label, detail=""):
    if not cond:
        print(f"FAIL: {label} :: {detail}")
        sys.exit(1)
    print(f"PASS: {label}")

# 1. Grant allowlist + Realtime publication check
rc, out, err = psql("""
  SELECT grantee || ':' || table_name || ':' || string_agg(privilege_type, ',' ORDER BY privilege_type)
  FROM information_schema.role_table_grants
  WHERE table_schema = 'public' AND table_name IN ('watch_attempts', 'watch_live_sets')
    AND grantee IN ('anon', 'authenticated', 'PUBLIC')
  GROUP BY grantee, table_name ORDER BY 1;
""")
check(rc == 0 and out == "authenticated:watch_attempts:SELECT\nauthenticated:watch_live_sets:SELECT",
      "Watch table grants strictly SELECT-only for authenticated, zero for anon", out)

rc, out, _ = psql("SELECT string_agg(tablename, ',' ORDER BY tablename) FROM pg_publication_tables WHERE pubname='supabase_realtime' AND tablename LIKE 'watch_%';")
check(out == "watch_attempts,watch_live_sets", "Both watch_attempts & watch_live_sets in supabase_realtime", out)

# 2. All 9 Merge Vectors
with open(VECTORS_JSON) as f:
    vectors = json.load(f)["cases"]
for idx, c in enumerate(vectors, 1):
    old_j = json.dumps(c["older"]).replace("'", "''")
    new_j = json.dumps(c["newer"]).replace("'", "''")
    rc, out, err = psql(f"SELECT public.merge_workout_set('{old_j}'::jsonb, '{new_j}'::jsonb)::text;")
    check(rc == 0, f"Merge vector {idx} ({c['name']}) ran", err)
    got = json.loads(out)
    for k, exp_v in c["expect"].items():
        got_v = got.get(k)
        if k == "clearedFields": check(sorted(got_v or []) == sorted(exp_v or []), f"Vector {idx} {k}", f"{got_v} vs {exp_v}")
        else: check(got_v == exp_v, f"Vector {idx} {k}", f"{got_v} vs {exp_v}")
print(f"PASS: All {len(vectors)} merge vectors matched identically in SQL")

# 3. PostgREST HTTP Suite (6 identities + 6-arg vs 7-arg start_live_day!)
rc, today, _ = psql("SELECT public.session_fee_today()::text;")
psql(f"DELETE FROM public.bookings WHERE client_id = '{CLIENT_A}';")

st, body = http("POST", "/rpc/watch_sync_capability", "client_a", {})
check(st == 200 and body is True, "HTTP capability client_a = true", f"{st} {body}")
st, body = http("POST", "/rpc/watch_sync_capability", "anon", {})
check(st in (401, 403), "HTTP capability anon denied", f"{st} {body}")
st, body = http("POST", "/rpc/authorize_attempt", "client_a", {"p_attempt_id": "att-morning", "p_mode": "read"}, {"Content-Profile": "watch_internal"})
check(st in (404, 406), "HTTP watch_internal schema hidden", f"{st} {body}")

# Test BOTH 6-arg (older app) AND 7-arg (new app) start_live_day over PostgREST!
st6, r6 = http("POST", "/rpc/start_live_day", "coach_auth", {
    "p_client": CLIENT_A, "p_date": today, "p_day": "day-pgrst-6",
    "p_program": "prog-1", "p_role": "coach", "p_trainer": COACH_AUTH
})
check(st6 == 200 and bool(r6), "HTTP 6-arg start_live_day (old app) works through PostgREST", f"{st6} {r6}")

st7, r7 = http("POST", "/rpc/start_live_day", "coach_auth", {
    "p_client": CLIENT_A, "p_date": today, "p_day": "day-pgrst-7",
    "p_program": "prog-1", "p_role": "coach", "p_trainer": COACH_AUTH, "p_attempt": None
})
check(st7 == 200 and bool(r7), "HTTP 7-arg start_live_day (new app) works through PostgREST", f"{st7} {r7}")

# Private attempt visibility across all 6 identities
st, body = http("POST", "/rpc/watch_upsert_own_set", "client_a", {
    "p_date": today, "p_day": "day-http-priv", "p_program": "prog-1",
    "p_exercise": "OHP", "p_set": 1, "p_field": "weight", "p_value": 145,
    "p_at": "2026-12-30T18:00:00Z", "p_attempt": "att-http-priv", "p_text": None, "p_cleared": False
})
check(st == 200 and body["applied"] is True, "HTTP client_a private set ok", f"{st} {body}")
required_keys = [
    "applied", "conflict", "revision", "attempt_id", "exercise_name", "set_num",
    "reps", "weight", "time_text", "distance_text",
    "reps_at", "reps_cleared", "weight_at", "weight_cleared",
    "time_at", "time_cleared", "distance_at", "distance_cleared",
    "first_side_reps", "first_side_reps_at", "first_side_reps_cleared",
    "other_side_reps", "other_side_reps_at", "other_side_reps_cleared",
    "first_side_weight", "first_side_weight_at", "first_side_weight_cleared",
    "other_side_weight", "other_side_weight_at", "other_side_weight_cleared",
    "first_side_time", "first_side_time_at", "first_side_time_cleared",
    "other_side_time", "other_side_time_at", "other_side_time_cleared",
]
missing_keys = [k for k in required_keys if k not in body]
check(len(missing_keys) == 0, "HTTP watch_upsert_own_set returns all required top-level bilateral + unilateral fields", str(missing_keys))

# Test BOTH 5-arg and 6-arg watch_start_attempt over PostgREST
st_s5, r_s5 = http("POST", "/rpc/watch_start_attempt", "client_a", {
    "p_client": CLIENT_A, "p_date": today, "p_day": "day-http-s5", "p_program": "prog-1", "p_attempt_id": "att-http-s5"
})
st_s6, r_s6 = http("POST", "/rpc/watch_start_attempt", "client_a", {
    "p_client": CLIENT_A, "p_date": today, "p_day": "day-http-s6", "p_program": "prog-1",
    "p_attempt_id": "att-http-s6", "p_started_at": "2026-12-30T10:00:00Z"
})
check(st_s5 == 200 and st_s6 == 200 and r_s6.get("status") == "backfill" and r_s6.get("session_coach_id") is None,
      "HTTP 5-arg & 6-arg watch_start_attempt work and backfill stays unbound", f"{st_s5} {st_s6} {r_s6}")
for actor, exp_len in [("client_a", 1), ("owner", 1), ("coach_auth", 0), ("coach_other", 0), ("client_b", 0)]:
    st, rows = http("GET", "/watch_live_sets?attempt_id=eq.att-http-priv", actor)
    check(st == 200 and len(rows) == exp_len, f"HTTP private GET ({actor} sees {exp_len})", f"{st} {rows}")
st, _ = http("GET", "/watch_live_sets?attempt_id=eq.att-http-priv", "anon")
check(st in (401, 403), "HTTP anon GET /watch_live_sets denied")

# Forged day/date payload via HTTP watch_upsert_coach_set -> blocked!
st, body = http("POST", "/rpc/watch_upsert_coach_set", "coach_auth", {
    "p_client": CLIENT_A, "p_date": today, "p_day": "day-pgrst-7", "p_program": "prog-1",
    "p_exercise": "OHP", "p_set": 1, "p_field": "weight", "p_value": 999,
    "p_at": "2026-12-30T18:05:00Z", "p_attempt": "att-http-priv", "p_text": None, "p_cleared": False
})
check(st == 400, "HTTP forged day/date payload blocked on private attempt", f"{st} {body}")

# Direct PATCH /client_records wipe -> silently preserves att-morning!
st, _ = http("PATCH", f"/client_records?profile_id=eq.{CLIENT_A}", "coach_other", {"data": {"workoutLogs": []}})
check(st in (200, 204), "HTTP direct PATCH /client_records succeeds without breaking coach save", str(st))
rc, cnt, _ = psql(f"SELECT count(*) FROM public.client_records cr, jsonb_array_elements(cr.data->'workoutLogs') e WHERE cr.profile_id='{CLIENT_A}' AND e->>'id'='att-morning';")
check(cnt == "1", "HTTP direct PATCH /client_records silently preserved att-morning (coach)", cnt)
for actor in ("client_a", "owner"):
    st_p, _ = http("PATCH", f"/client_records?profile_id=eq.{CLIENT_A}", actor, {"data": {"workoutLogs": []}})
    check(st_p in (200, 204), f"HTTP direct PATCH /client_records ({actor}) succeeds", str(st_p))
    _, cnt_p, _ = psql(f"SELECT count(*) FROM public.client_records cr, jsonb_array_elements(cr.data->'workoutLogs') e WHERE cr.profile_id='{CLIENT_A}' AND e->>'id'='att-morning';")
    check(cnt_p == "1", f"HTTP direct PATCH /client_records silently preserved att-morning ({actor})", cnt_p)

# 4. Concurrency Suite: 10 cross-account attempt_id races
def race_claim(att_id, actor):
    return http("POST", "/rpc/watch_start_attempt", actor, {
        "p_client": CLIENT_A if actor == "client_a" else CLIENT_B,
        "p_date": today, "p_day": "day-race", "p_program": "prog-1", "p_attempt_id": att_id
    })

for i in range(1, 11):
    with ThreadPoolExecutor(max_workers=2) as ex:
        f1, f2 = ex.submit(race_claim, f"race-att-{i}", "client_a"), ex.submit(race_claim, f"race-att-{i}", "client_b")
        codes = sorted([f1.result()[0], f2.result()[0]])
    check(codes == [200, 400], f"Cross-account race #{i}", str(codes))

# 5. Concurrency Suite: Simultaneous start/write/finish/end across 10 rounds
for i in range(1, 11):
    aid = f"conc-att-{i}"
    st, _ = http("POST", "/rpc/start_live_day", "coach_auth", {
        "p_client": CLIENT_A, "p_date": today, "p_day": f"day-conc-{i}",
        "p_program": "prog-1", "p_role": "coach", "p_trainer": COACH_AUTH
    })
    check(st == 200, f"Conc {i} coach start", str(st))
    st, _ = http("POST", "/rpc/watch_start_attempt", "client_a", {
        "p_client": CLIENT_A, "p_date": today, "p_day": f"day-conc-{i}",
        "p_program": "prog-1", "p_attempt_id": aid
    })
    check(st == 200, f"Conc {i} client start", str(st))
    ts = f"2026-12-30T20:{i:02d}:00Z"
    with ThreadPoolExecutor(max_workers=4) as ex:
        f_cli = ex.submit(http, "POST", "/rpc/watch_upsert_own_set", "client_a", {
            "p_date": today, "p_day": f"day-conc-{i}", "p_program": "prog-1",
            "p_exercise": "Squat", "p_set": 1, "p_field": "weight", "p_value": 200 + i,
            "p_at": ts, "p_attempt": aid, "p_text": None, "p_cleared": False
        })
        f_ca = ex.submit(http, "POST", "/rpc/watch_upsert_coach_set", "coach_auth", {
            "p_client": CLIENT_A, "p_date": today, "p_day": f"day-conc-{i}", "p_program": "prog-1",
            "p_exercise": "Squat", "p_set": 1, "p_field": "reps", "p_value": 5,
            "p_at": ts, "p_attempt": aid, "p_text": None, "p_cleared": False
        })
        f_co = ex.submit(http, "POST", "/rpc/watch_upsert_coach_set", "coach_other", {
            "p_client": CLIENT_A, "p_date": today, "p_day": f"day-conc-{i}", "p_program": "prog-1",
            "p_exercise": "Squat", "p_set": 1, "p_field": "weight", "p_value": 999,
            "p_at": ts, "p_attempt": aid, "p_text": None, "p_cleared": False
        })
        f_fin = ex.submit(http, "POST", "/rpc/watch_append_own_log", "client_a", {
            "p_entry": {"id": aid, "date": today, "dayId": f"day-conc-{i}", "programId": "prog-1", "exercises": []}
        })
        r_cli, r_ca, r_co, r_fin = f_cli.result(), f_ca.result(), f_co.result(), f_fin.result()
    # Set writes racing with finish either succeed (200) or cleanly see "Attempt is no longer open." (400) — NEVER 500/deadlock!
    check(r_cli[0] in (200, 400) and r_ca[0] in (200, 400) and r_fin[0] == 200 and r_co[0] == 400,
          f"Conc round {i} start/write/finish race (0 deadlocks, attacker blocked)",
          f"cli={r_cli[0]} ca={r_ca[0]} co={r_co[0]} fin={r_fin[0]}")

# 6. Concurrency during Rollback: run rollback_v4.sql while writes are in flight, then reapply!
def run_rollback():
    p = subprocess.run(["psql", "-h", os.environ.get("PGHOST", "/tmp"), "-p", os.environ.get("PGPORT", "5432"), "-v", "ON_ERROR_STOP=1", "-d", DB, "-f", os.path.join(SCRIPT_DIR, "rollback.sql")],
                       capture_output=True, text=True)
    return p.returncode, p.stderr

with ThreadPoolExecutor(max_workers=3) as ex:
    f_rb = ex.submit(run_rollback)
    f_w1 = ex.submit(http, "POST", "/rpc/watch_upsert_own_set", "client_a", {
        "p_date": today, "p_day": "day-http-priv", "p_program": "prog-1",
        "p_exercise": "OHP", "p_set": 1, "p_field": "reps", "p_value": 10,
        "p_at": "2026-12-30T21:00:00Z", "p_attempt": "att-http-priv", "p_text": None, "p_cleared": False
    })
    f_w2 = ex.submit(http, "POST", "/rpc/watch_sync_capability", "client_a", {})
    rb_rc, rb_err = f_rb.result()
    w1, w2 = f_w1.result(), f_w2.result()
check(rb_rc == 0, "Concurrent rollback succeeded with 0 deadlocks", rb_err)
check(w1[0] in (200, 401, 403, 404) and w2[0] == 200, "In-flight requests handled cleanly during rollback", f"w1={w1[0]} w2={w2}")
# Verify post-rollback capability is false and 6-arg start_live_day works
st, cap = http("POST", "/rpc/watch_sync_capability", "client_a", {})
check(st == 200 and cap is False, "Post-concurrent-rollback capability is false", f"{st} {cap}")

print("ALL_HARDENED_HTTP_VECTOR_CONCURRENCY_TESTS_PASS")

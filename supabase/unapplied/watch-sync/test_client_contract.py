#!/usr/bin/env python3
"""Extract every watch RPC the Dart and Swift clients call and execute it over PostgREST."""
import base64
import hashlib
import hmac
import json
import os
import re
import sys
import time
import urllib.error
import urllib.request

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "../../.."))
SECRET = sys.argv[1]
PORT = sys.argv[2]
TODAY = sys.argv[3]


def read(path):
    with open(os.path.join(ROOT, path), encoding="utf-8") as handle:
        return handle.read()


def dart_calls():
    calls = []
    requests = read("lib/core/watch/watch_sync_requests.dart")
    for name in re.findall(r'static const \w+Rpc = "([^"]+)"', requests):
        calls.append(("dart", name))
    for path in (
        "lib/core/watch/watch_sync_capability.dart",
        "lib/core/live_log/live_log_sync.dart",
        "lib/features/shared/session_logger_view.dart",
        "lib/core/supabase/supabase_service.dart",
    ):
        source = read(path)
        for name in re.findall(r'\.rpc\(\s*"([a-z0-9_]+)"', source):
            if name.startswith("watch_") or name in (
                "append_watch_workout_log",
                "upsert_live_set",
                "append_workout_log",
                "start_live_day",
                "end_live_logs",
            ):
                calls.append(("dart", name))
        if "WatchSyncRequests.watchSetRpc" in source:
            calls.append(("dart", "watch_upsert_own_set"))
            calls.append(("dart", "watch_upsert_coach_set"))
        if "WatchSyncRequests.capabilityRpc" in source:
            calls.append(("dart", "watch_sync_capability"))
        if "WatchSyncRequests.openAttemptRpc" in source:
            calls.append(("dart", "watch_open_attempt"))
        if "WatchSyncRequests.legacySetRpc" in source:
            calls.append(("dart", "upsert_live_set"))
    return calls


def swift_calls():
    source = read("ios/ONEFitnessWorkoutKit/Sources/ONEFitnessWorkoutKit/WatchSyncRequests.swift")
    return [("swift", name) for name in re.findall(r'rest/v1/rpc/([a-z0-9_]+)', source)]


def b64(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def token(sub: str) -> str:
    header = b64(json.dumps({"alg": "HS256", "typ": "JWT"}).encode())
    payload = b64(json.dumps({"role": "authenticated", "sub": sub, "exp": int(time.time()) + 3600}).encode())
    sig = hmac.new(SECRET.encode(), f"{header}.{payload}".encode(), hashlib.sha256).digest()
    return f"{header}.{payload}.{b64(sig)}"


def call(path, jwt, body):
    req = urllib.request.Request(
        f"http://127.0.0.1:{PORT}{path}",
        data=json.dumps(body).encode(),
        method="POST",
        headers={"Authorization": f"Bearer {jwt}", "Content-Type": "application/json", "Accept": "application/json"},
    )
    try:
        with urllib.request.urlopen(req) as resp:
            return resp.status, resp.read().decode()
    except urllib.error.HTTPError as err:
        return err.code, err.read().decode()


def main():
    extracted = sorted(set(dart_calls() + swift_calls()))
    names = sorted({name for _, name in extracted})
    print("extracted RPCs:", ", ".join(names))
    required = {
        "watch_sync_capability",
        "watch_upsert_own_set",
        "watch_upsert_coach_set",
        "watch_append_own_log",
        "watch_open_attempt",
        "append_watch_workout_log",
        "upsert_live_set",
        "append_workout_log",
        "start_live_day",
        "end_live_logs",
    }
    missing = required - set(names)
    if missing:
        raise SystemExit(f"client sources did not yield required RPCs: {sorted(missing)}")
    if "upsert_watch_live_set" in names:
        raise SystemExit("clients still call revoked upsert_watch_live_set")

    client = token("11111111-1111-1111-1111-111111111111")
    coach = token("33333333-3333-3333-3333-333333333333")
    now = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())

    checks = [
        ("watch_sync_capability", client, {}, 200),
        ("watch_upsert_own_set", client, {
            "p_date": TODAY, "p_day": "contract-day", "p_program": "prog", "p_exercise": "Bench",
            "p_set": 1, "p_field": "reps", "p_value": 8, "p_at": now, "p_attempt": "att-contract",
            "p_text": None, "p_cleared": False,
        }, 200),
        ("watch_open_attempt", client, {"p_client": "11111111-1111-1111-1111-111111111111", "p_date": TODAY, "p_day": "contract-day"}, 200),
        ("watch_append_own_log", client, {"p_entry": {
            "id": "att-contract", "date": TODAY, "dayId": "contract-day", "programId": "prog",
            "watchShared": True, "exercises": [],
        }}, 200),
        ("upsert_live_set", client, {
            "p_client": "11111111-1111-1111-1111-111111111111", "p_date": TODAY, "p_day": "legacy-day",
            "p_program": "prog", "p_exercise": "Bench", "p_set": 1, "p_field": "reps", "p_value": 8, "p_at": now,
        }, 204),
        ("append_workout_log", client, {"p_client": "11111111-1111-1111-1111-111111111111", "p_entry": {
            "id": "legacy-log", "date": TODAY, "dayId": "legacy-day", "exercises": [],
        }}, 204),
        ("start_live_day", coach, {
            "p_client": "11111111-1111-1111-1111-111111111111", "p_date": TODAY, "p_day": "coach-day",
            "p_program": "prog", "p_role": "coach", "p_trainer": "33333333-3333-3333-3333-333333333333",
        }, 200),
        ("watch_upsert_coach_set", coach, {
            "p_client": "11111111-1111-1111-1111-111111111111", "p_date": TODAY, "p_day": "coach-day",
            "p_program": "prog", "p_exercise": "Bench", "p_set": 1, "p_field": "reps", "p_value": 6,
            "p_at": now, "p_attempt": "att-coach-contract", "p_text": None, "p_cleared": False,
        }, 200),
        ("append_watch_workout_log", coach, {"p_client": "11111111-1111-1111-1111-111111111111", "p_entry": {
            "id": "att-coach-contract", "date": TODAY, "dayId": "coach-day", "programId": "prog",
            "watchShared": True, "exercises": [],
        }}, 200),
        ("end_live_logs", coach, {"p_client": "11111111-1111-1111-1111-111111111111", "p_date": TODAY, "p_day": "coach-day"}, 204),
        ("watch_session_active", client, {"p_client": "11111111-1111-1111-1111-111111111111", "p_date": TODAY, "p_day": "contract-day"}, 404),
        ("watch_attempt_known", client, {"p_attempt": "att-contract"}, 404),
        ("upsert_watch_live_set", client, {
            "p_client": "11111111-1111-1111-1111-111111111111", "p_date": TODAY, "p_day": "contract-day",
            "p_program": "prog", "p_exercise": "Bench", "p_set": 1, "p_field": "reps", "p_value": 8,
            "p_at": now, "p_attempt": "att-contract",
        }, 404),
    ]
    failed = 0
    for name, jwt, body, expect in checks:
        status, raw = call(f"/rpc/{name}", jwt, body)
        ok = status == expect or (expect == 404 and status in (401, 403, 404))
        print(f"[{status}] {name} expect {expect}{' OK' if ok else ' FAIL'} {raw[:120]}")
        if not ok:
            failed += 1
    if failed:
        raise SystemExit(f"{failed} contract checks failed")

    other = token("44444444-4444-4444-4444-444444444444")
    status, raw = call("/rpc/watch_upsert_coach_set", other, {
        "p_client": "11111111-1111-1111-1111-111111111111", "p_date": TODAY, "p_day": "coach-day",
        "p_program": "prog", "p_exercise": "Bench", "p_set": 1, "p_field": "reps", "p_value": 6,
        "p_at": now, "p_attempt": "att-coach-contract", "p_text": None, "p_cleared": False,
    })
    print(f"[{status}] unrelated coach watch_upsert_coach_set => {raw[:160]}")
    if status != 400 or "P0001" not in raw or "Not allowed" not in raw:
        raise SystemExit(f"expected HTTP 400 / P0001 Not allowed, got {status} {raw}")
    print(f"client contract passed ({len(checks) + 1} HTTP calls, {len(names)} extracted RPCs)")


if __name__ == "__main__":
    main()

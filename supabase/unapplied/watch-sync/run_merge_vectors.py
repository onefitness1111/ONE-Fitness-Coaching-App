#!/usr/bin/env python3
"""Run the shared merge vectors against SQL merge_workout_set."""
import json
import os
import subprocess
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "../../.."))
VECTORS = os.path.join(ROOT, "test/watch_merge_vectors.json")
DB = sys.argv[1] if len(sys.argv) > 1 else "watch_audit"


def psql(sql: str) -> str:
    result = subprocess.run(
        ["psql", "-d", DB, "-v", "ON_ERROR_STOP=1", "-At", "-c", sql],
        check=True,
        capture_output=True,
        text=True,
    )
    return result.stdout.strip()


def main() -> None:
    cases = json.load(open(VECTORS))["cases"]
    failed = 0
    for case in cases:
        older = json.dumps(case["older"]).replace("'", "''")
        newer = json.dumps(case["newer"]).replace("'", "''")
        merged = json.loads(psql(f"select public.merge_workout_set('{older}'::jsonb, '{newer}'::jsonb)"))
        for key, want in case["expect"].items():
            got = merged.get(key)
            if key == "clearedFields":
                if set(got or []) != set(want or []):
                    print(f"FAIL {case['name']} {key}: {got} != {want}")
                    failed += 1
            elif want is None:
                if got is not None:
                    print(f"FAIL {case['name']} {key}: {got} != null")
                    failed += 1
            elif got != want:
                print(f"FAIL {case['name']} {key}: {got} != {want}")
                failed += 1
        print(f"checked {case['name']}")
    if failed:
        raise SystemExit(f"{failed} merge vector checks failed")
    print(f"{len(cases)} merge vectors passed")


if __name__ == "__main__":
    main()

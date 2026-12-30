#!/usr/bin/env bash
set -euo pipefail
DB="${1:-watch_audit}"
PSQL=(psql -d "$DB" -v ON_ERROR_STOP=1 -q)
CLIENT1="11111111-1111-1111-1111-111111111111"
NEW_CLIENT="55555555-5555-5555-5555-555555555555"

"${PSQL[@]}" <<SQL
INSERT INTO public.profiles(id, role) VALUES ('$NEW_CLIENT', 'client') ON CONFLICT DO NOTHING;
INSERT INTO public.clients(profile_id) VALUES ('$NEW_CLIENT') ON CONFLICT DO NOTHING;
DELETE FROM public.client_records WHERE profile_id = '$NEW_CLIENT';
SQL

echo "=== Concurrent test A: 15 parallel rounds on existing client_records row ==="
LOST=0
ERRORS=0
for round in $(seq 1 15); do
  WID="conc-existing-$round"
  (
    "${PSQL[@]}" <<SQL
BEGIN;
SELECT set_config('request.jwt.claims', '{"sub":"$CLIENT1","role":"authenticated"}', true);
SET LOCAL ROLE authenticated;
SELECT public.watch_append_own_log('{"id":"$WID","date":"2026-12-30","dayId":"conc","watchShared":true,"exercises":[{"name":"Bench","sets":[{"setNum":1,"completedReps":10,"completedWeight":135,"setLoggedAt":"2026-12-30T10:00:01Z"}]}]}'::jsonb);
COMMIT;
SQL
  ) &
  PID1=$!
  (
    "${PSQL[@]}" <<SQL
BEGIN;
SELECT set_config('request.jwt.claims', '{"sub":"$CLIENT1","role":"authenticated"}', true);
SET LOCAL ROLE authenticated;
SELECT public.watch_append_own_log('{"id":"$WID","date":"2026-12-30","dayId":"conc","watchShared":true,"exercises":[{"name":"Bench","sets":[{"setNum":2,"completedReps":8,"completedWeight":155,"setLoggedAt":"2026-12-30T10:00:02Z"}]}]}'::jsonb);
COMMIT;
SQL
  ) &
  PID2=$!
  wait $PID1 || ERRORS=$((ERRORS + 1))
  wait $PID2 || ERRORS=$((ERRORS + 1))

  CNT=$(psql -d "$DB" -tAc "
    SELECT jsonb_array_length(e->'sets')
    FROM public.client_records r,
         jsonb_array_elements(r.data->'workoutLogs') l,
         jsonb_array_elements(l->'exercises') e
    WHERE r.profile_id = '$CLIENT1' AND l->>'id' = '$WID'
    LIMIT 1;
  ")
  if [ "$CNT" != "2" ]; then
    LOST=$((LOST + 1))
  fi
done
echo "Existing-row concurrent saves: rounds=15 errors=$ERRORS lost=$LOST"

echo "=== Concurrent test B: first-ever save when client_records row does NOT exist ==="
FIRST_ERR=0
for round in $(seq 1 5); do
  psql -d "$DB" -v ON_ERROR_STOP=1 -q -c "DELETE FROM public.client_records WHERE profile_id = '$NEW_CLIENT';"
  WID="conc-new-$round"
  (
    "${PSQL[@]}" <<SQL
BEGIN;
SELECT set_config('request.jwt.claims', '{"sub":"$NEW_CLIENT","role":"authenticated"}', true);
SET LOCAL ROLE authenticated;
SELECT public.watch_append_own_log('{"id":"$WID","date":"2026-12-30","dayId":"conc","watchShared":true,"exercises":[{"name":"Bench","sets":[{"setNum":1,"completedReps":10,"setLoggedAt":"2026-12-30T10:00:01Z"}]}]}'::jsonb);
COMMIT;
SQL
  ) &
  PID1=$!
  (
    "${PSQL[@]}" <<SQL
BEGIN;
SELECT set_config('request.jwt.claims', '{"sub":"$NEW_CLIENT","role":"authenticated"}', true);
SET LOCAL ROLE authenticated;
SELECT public.watch_append_own_log('{"id":"$WID","date":"2026-12-30","dayId":"conc","watchShared":true,"exercises":[{"name":"Bench","sets":[{"setNum":2,"completedReps":8,"setLoggedAt":"2026-12-30T10:00:02Z"}]}]}'::jsonb);
COMMIT;
SQL
  ) &
  PID2=$!
  wait $PID1 || FIRST_ERR=$((FIRST_ERR + 1))
  wait $PID2 || FIRST_ERR=$((FIRST_ERR + 1))
done
echo "First-ever-row concurrent saves: rounds=5 errors=$FIRST_ERR"
if [ "$ERRORS" -ne 0 ] || [ "$LOST" -ne 0 ] || [ "$FIRST_ERR" -ne 0 ]; then
  exit 1
fi

#!/usr/bin/env bash
set -uo pipefail
DB="${1:-watch_audit}"
C1="11111111-1111-1111-1111-111111111111"
COACH1="33333333-3333-3333-3333-333333333333"

psql -d "$DB" -v ON_ERROR_STOP=1 -q <<SQL
DELETE FROM public.watch_attempts WHERE client_id = '$C1' AND day_id = 'day-dl';
DELETE FROM public.watch_attempt_runs WHERE client_id = '$C1' AND day_id = 'day-dl';
DELETE FROM public.watch_live_sets WHERE client_id = '$C1' AND day_id = 'day-dl';
DELETE FROM public.live_set_logs WHERE client_id = '$C1' AND day_id = 'day-dl';
BEGIN;
SELECT set_config('request.jwt.claims', '{"sub":"$COACH1","role":"authenticated"}', true);
SET LOCAL ROLE authenticated;
SELECT public.start_live_day('$C1', '2026-12-27', 'day-dl', 'prog1', 'coach', '$COACH1');
COMMIT;
BEGIN;
SELECT set_config('request.jwt.claims', '{"sub":"$C1","role":"authenticated"}', true);
SET LOCAL ROLE authenticated;
SELECT public.watch_upsert_own_set('2026-12-27', 'day-dl', 'prog1', 'Bench', 1, 'reps', 10, '2026-12-27T10:00:00Z', 'att-dl');
COMMIT;
SQL

DEADLOCKS=0
OTHER_ERRS=0
for round in $(seq 1 40); do
  TS1=$(printf "2026-12-27T10:01:%02dZ" $((round % 60)))
  TS2=$(printf "2026-12-27T10:02:%02dZ" $((round % 60)))
  (
    psql -d "$DB" -v ON_ERROR_STOP=1 -q 2>/tmp/dl1_$round.err <<SQL
BEGIN;
SELECT set_config('request.jwt.claims', '{"sub":"$COACH1","role":"authenticated"}', true);
SET LOCAL ROLE authenticated;
SELECT public.upsert_live_set('$C1', '2026-12-27', 'day-dl', 'prog1', 'Bench', 1, 'weight', $((100 + round)), '$TS1');
COMMIT;
SQL
  ) &
  P1=$!
  (
    psql -d "$DB" -v ON_ERROR_STOP=1 -q 2>/tmp/dl2_$round.err <<SQL
BEGIN;
SELECT set_config('request.jwt.claims', '{"sub":"$C1","role":"authenticated"}', true);
SET LOCAL ROLE authenticated;
SELECT public.watch_upsert_own_set('2026-12-27', 'day-dl', 'prog1', 'Bench', 1, 'reps', $((10 + round)), '$TS2', 'att-dl');
COMMIT;
SQL
  ) &
  P2=$!
  wait $P1; E1=$?
  wait $P2; E2=$?
  if [ $E1 -ne 0 ] || [ $E2 -ne 0 ]; then
    if grep -qi "deadlock" /tmp/dl1_$round.err /tmp/dl2_$round.err 2>/dev/null; then
      DEADLOCKS=$((DEADLOCKS + 1))
    else
      OTHER_ERRS=$((OTHER_ERRS + 1))
      cat /tmp/dl1_$round.err /tmp/dl2_$round.err | head -3
    fi
  fi
done
echo "Deadlock stress (40 rounds): DEADLOCKS=$DEADLOCKS OTHER_ERRS=$OTHER_ERRS"
rm -f /tmp/dl*_*.err
if [ $DEADLOCKS -gt 0 ] || [ $OTHER_ERRS -gt 0 ]; then exit 1; fi

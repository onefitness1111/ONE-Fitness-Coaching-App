# Last logged weights carry over to a new program

Draft for owner review. Do not merge or deploy from this note.

When a client starts a new program, the phone now shows the last logged weight and reps for the same exercise, even if the new day has a new day id.

## Matching rule

1. Same day id and exact exercise name, newest completed set first. This is the previous phone rule.
2. If that day has no value for reps or for weight, use the newest completed value for the same exercise from any program or day. Match by library exercise id first, then by exact exercise name.
3. A null reps value is skipped for reps. A null weight value is skipped for weight. The other field can still come from that log.
4. Saved weights stay canonical total pounds. The unit setting only changes a newly typed entry. The displayed saved number keeps the `lbs` label.

The lookup lives in `getLastSetData`. The set grid and the session logger already read that function, so those screens pick up the carry-over without a layout change.

## Client journey

The client opens the new program and starts Push A. Barbell flat bench press has no log on the new day id. The last bench row shows the earlier bench weights. If the newest bench log saved a weight and left reps empty, the weight comes from that log and the reps come from the earlier bench log that recorded them. The client can log the set as usual. Nothing is written until they save.

On Pull A, Barbell bent-over row shows 8 reps and 450 lb from the earlier row log, even though that log used the previous program's day id.

## Coach journey

The coach assigns a new program. The client's previous logs stay on the old day ids. During the next session, last-set numbers still appear for exercises the client has already logged under the same name or library id. A different exercise stays empty. The coach does not re-enter starting weights for a returning lift.

## Owner journey

This changes production iPhone recall. It is a separate draft from the Apple Watch app. Review the matching order, the per-field null skip, and the two returning lifts on the test account before approving a merge. No database migration is required. Workout history is already stored on the client record.

## What this does not change

- A swapped-in row still uses the existing swap lookup.
- Weight suggestions are unchanged.
- Canonical pound storage is unchanged.

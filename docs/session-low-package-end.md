# Session alerts, package counts, and the primary switch

Nothing in this change has been applied to the live database, deployed, or sent.

This pull request supersedes #267. #267 is left open.

## Apply order

1. `supabase/migrations/20261230190000_package_entry_session_count.sql`
2. `supabase/migrations/20261230194500_primary_follows_sessions.sql` only if the owner wants the primary switch installed. It stays off until the flag below is turned on.
3. `supabase/migrations/20261230220000_session_low_and_package_end.sql` only if the owner wants alerts and the 48-hour removal installed. They stay off until the flag below is turned on.

Both flags start off:

```sql
update public.session_feature_flags set primary_switch_enabled = true;
update public.session_feature_flags set session_low_alerts_enabled = true;
```

Each flag gates that feature's triggers and its hourly job. Turning a flag off stops the work. Unscheduling cron alone is not enough, because the triggers would keep running.

Turning alerts on later is a fresh day one. Unsent rows queued while the flag was off are dropped. The first scan after the flag turns on may skip a repeat low-session email when that purchase already has a renewal notice. Later scans do not use that skip.

## Counts

Every package booking is stored on one purchase in `package_booking_entries`. `session_entry_counts`, the primary switch, the 48-hour delay, `sessions_consumed`, and `sessions_toward_booking_limit` read that table. The app reads the same rows when they have loaded. A booking whose plan or client changes is assigned again. A missed assignment is repaired by `repair_package_booking_entries()`.

## Remaining sessions

The app saves the number the owner typed by calling `set_entry_sessions_remaining`. The server adds the sessions already used on that purchase.

An installed build still writes `maxSessionsOverride` itself. After this migration, that direct write does not change the stored override. The owner has to use the updated app, or the RPC, to change remaining sessions. Until then, an old build can show a stale remaining number after a rebuy, but saving from that build does not double the balance.

## Renewal notices

Notice dedupe includes the purchase key. A same-day rebuy dismisses the earlier purchase's open renewal notice.

Do not hardcode a client. Before go-live, delete the two mistaken dismissed renewal notices for the purchase that was corrected, so a later real reminder is not blocked. Match them by client, plan, start date, and kind. Do not delete notices for other clients.

## package-renewal-alerts

Deploy the patched copy of the function that is live now, saved as `supabase/manual/package-renewal-alerts.deployed-v7-patched.ts`. It keeps `held.plan.priceCents`. Do not deploy main's copy. Main prices the offer with `enrollmentChargeCents`.

The patched copy counts each purchase, skips a purchase at 0, and skips a client who still has sessions on another purchase.

## Go live, only after the owner says yes

1. Save the live definitions of `sessions_consumed`, `sessions_toward_booking_limit`, `dismiss_package_renewal`, `prevent_membership_self_grant`, and `gym_membership_cancel_notice`, plus the deployed renewal function.
2. Delete the two mistaken dismissed notices described above.
3. Re-run the read-only day-one list.
4. Apply the counting migration. Leave both flags off.
5. Apply the switch migration and the alert migration only for the features the owner wants installed.
6. Deploy `session-low-alerts` and the patched renewal file.
7. Turn on the chosen flags. Check `package_booking_entries`, `session_alert_outbox`, `package_end_schedules`, and `primary_switch_errors` after the first runs.

## Rollback

- Counting: `supabase/manual/rollback_package_entry_session_count.sql`, then restore the saved count functions.
- Primary switch: `supabase/manual/rollback_primary_follows_sessions.sql`.
- Alerts and 48-hour removal: `supabase/manual/rollback_session_low_and_package_end.sql`.
- Put back the saved renewal function if the patched copy was deployed.
- A package already marked ended stays ended until it is set back to active.

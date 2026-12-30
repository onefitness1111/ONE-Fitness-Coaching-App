# Session alerts and 48-hour package removal

Nothing in this change has been applied to the live database, deployed, or sent.

The Dec 11 migration `20261211120000_session_low_and_package_end.sql` is neutralized. It shared a version with `20261211120000_text_booking.sql` and would have replaced newer live session functions. The file that can be applied later is `supabase/migrations/20261230220000_session_low_and_package_end.sql`.

## What staff see

When a client still has sessions on another package or membership:

- The client does not get a "renew now", "used up", or "running low" message, and does not get a Buy again card, for the empty or low purchase.
- The owner still gets a push. The coach of the next session, or the most recent session, still gets a push.
- The used-up package stays on the profile for 48 hours. The owner can see "Used up, ends …" on that purchase.

When the client has no other purchase with sessions, the client messages from PR #157 stay the same.

## package-renewal-alerts

The deployed copy is version 7. It uses the plan price (`held.plan.priceCents`). Main's copy also skips a package at 0, and it prices the offer with `enrollmentChargeCents`. Deploying main would change renewal prices.

Patch the deployed copy only. In the deployed `package-renewal-alerts` source, immediately after remaining is computed, add the skip. Leave the price line as it is.

Deployed today:

```ts
const remaining = Math.max(0, max - (used.get(`${clientId}|${held.planId}`) || 0));
const price = Number(held.plan.priceCents || 0);
```

Change only that block to:

```ts
const remaining = Math.max(0, max - (used.get(`${clientId}|${held.planId}`) || 0));
// At 0 the used-up notice is sent by session-low-alerts.
if (remaining === 0) continue;
const price = Number(held.plan.priceCents || 0);
```

Do not deploy `supabase/functions/package-renewal-alerts/index.ts` from main as part of this. That file uses `enrollmentChargeCents`.

The renewal job runs at :05. Session alerts run at :07. After the patch, a package at 0 does not get a new "0 sessions left" renewal card.

The hourly session scan also dismisses an open Renew now or discount card when that client still has sessions on another package or membership. The deployed renewal job can create that card again at :05 unless the same deployed copy is patched to skip a client who still has sessions on another purchase. Do that on the deployed copy only. Do not deploy main's pricing change to get this skip.

## Repeat low-session email

`session_alert_skip_repeat_low_email()` returns true. On the first runs, a package at 1 or 2 left does not send the extra low-session email when that purchase already has a `package_full` or `package_discount` notice. Change the function to `select false` to send that email.

## Renewal notices after a corrected balance

`package-renewal-alerts` treats any existing notice of the same kind and start date as already sent, including a dismissed one. A notice for an earlier purchase has a different start date and does not block the current purchase.

A dismissed notice is removed only when that purchase now has more sessions left than the notice claimed. That is the corrected-balance case. A client who dismissed a real reminder stays dismissed while the count is still at or below the number in that notice. The deployed function needs this same check. Do not deploy main's pricing change to get it.

## Package counts after a rebuy

Live `sessions_consumed` and `sessions_toward_booking_limit` count every booking on the client and plan id. After an earlier package ends or is cancelled, those sessions still reduce the new package. `client_plan_allowance` returns the allowance; it does not count bookings. The app paths `_planBookings` and `_assignBookings`, and `package-renewal-alerts`, use the same plan-wide count.

`20261230233000_package_entry_session_count.sql` changes those two live count functions. Membership windows stay the same. Every package entry already on a profile is stamped `legacyPlanCount`, so today's remaining number stays. A purchase after go-live gets `startedAt` and counts bookings created at or after that timestamp.

Installed app builds that do not know `startedAt` still count every booking on the plan. After a rebuy they can show fewer sessions left than the server. Booking on the server follows the new count. Ship an app build before relying on the phone display.

Do not rewrite a current override to "correct" a rebuy. The owner decides that separately.

## Go live, only after the owner says yes

1. Save the live definitions of `client_plan_allowance`, `sessions_consumed`, and `enrollment_session_allowance`, the `client_notices` constraint, and the deployed `package-renewal-alerts` source.
2. Re-run the read-only day-one list.
3. Deploy `session-low-alerts`. Patch and deploy the deployed `package-renewal-alerts` as above.
4. Apply `20261230220000_session_low_and_package_end.sql`. The first hourly run at :07 queues the day-one messages and starts the 48-hour clocks.
5. Check `session_alert_outbox`, `client_notices`, and `package_end_schedules` after that run.

## Primary switch

`20261230194500_primary_follows_sessions.sql` moves primary to an open purchase that still has sessions. It counts package sessions from `package_booking_entries` when that table exists, and it does not write `bookedIds`. A closed entry loses its `primary` flag. The self-grant guard lets that write through only when the change is the primary flag and the plan slot, and only from a trigger or a database-owner job.

Apply the counting migration before turning the switch on if both will be used. Either job can run without the other:

- Primary switch only: apply the switch migration. Leave `session-low-alerts` unscheduled.
- 48-hour removal only: apply the alert and counting migrations. Do not apply the switch, or unschedule `sync-primary-membership`.
- Both: apply counting, then the switch, then the alert migration. The hourly jobs stay separate (`sync-primary-membership` at :27, `session-low-alerts` at :07).

This pull request supersedes #267. #267 is left open.

## Turn it off

- Pause the 48-hour job only: `select cron.unschedule('session-low-alerts');`
- Pause the primary switch only: `select cron.unschedule('sync-primary-membership');`
- Put back the saved `package-renewal-alerts` if it was patched.
- A package already marked ended stays in `plans` with status ended. Set it back to active and restore `membership_plan_id` if the slot was cleared.
- The new tables can stay. The live allowance functions are not replaced by this migration, so they do not need to be restored.

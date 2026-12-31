# Session alerts, package counts, and the primary switch

Nothing in this change has been applied to the live database, deployed, or sent.

This pull request supersedes #267. #267 is left open.

## Apply order

Apply these files in this order. Do not skip ahead.

1. Save the live definitions named in the go-live list below.
2. Merge or deploy the web app from this pull request whenever it is ready. The app works before the migrations, with them applied, and after a rollback.
3. Apply `supabase/migrations/20261230190000_package_entry_session_count.sql`. Leave every flag off. Purchase identity is part of this file. It does not rewrite `clients.plans`.
4. Apply `supabase/migrations/20261230194500_primary_follows_sessions.sql` only if the owner wants the primary switch installed. The flag stays off.
5. Apply `supabase/migrations/20261230220000_session_low_and_package_end.sql` only if the owner wants alerts or 48-hour removal installed. Both flags stay off.
6. Set `session_feature_flags.functions_base_url` to this database's project URL.
7. Deploy the function changes that the owner wants, in the list below.
8. Turn on `session_low_alerts_enabled` and check the recipients.
9. Turn on `package_end_removal_enabled` only after that check.
10. Turn on `primary_switch_enabled` only if the owner wants the display primary to follow remaining sessions.

Counting can be applied alone. The switch migration and the alert migration each apply on top of counting. There is no separate identity migration.

The flags start off:

```sql
update public.session_feature_flags set session_low_alerts_enabled = true;
update public.session_feature_flags set package_end_removal_enabled = true;
update public.session_feature_flags set primary_switch_enabled = true;
```

Turn alerts on first. Turn removal on only after the alert recipients have been checked. An empty `functions_base_url` does not call the production project.

Each flag gates that feature's triggers and its hourly job. Turning a flag off stops the work. Unscheduling cron alone is not enough, because the triggers would keep running.

Turning alerts on later is a fresh day one. Unsent rows queued while the flag was off are dropped. The first scan after the flag turns on may skip a repeat low-session email when that purchase already has a renewal notice. Later scans do not use that skip.

## Counts

Every package booking is stored on one purchase in `package_booking_entries`. `session_entry_counts`, the primary switch, the 48-hour delay, `sessions_consumed`, and `sessions_toward_booking_limit` read that table. The app reads the same rows when they have loaded, and pages past the PostgREST row cap. A booking whose plan or client changes is assigned again. A missed assignment is repaired by `repair_package_booking_entries()`. Backfill uses the same assignment rules as a new booking.

The purchase key stored on an assignment is the entry id, or `legacy:plan:start:index`. A row with no entry id also has a side-table id in `purchase_identities`: `sid:{client}:{plan}|{start}|{payment}|{index}`. The app computes both forms. Cancel still sends the older wire key, the entry id or `legacy:plan:start:payment:index`.

## Remaining sessions

Memberships, and a package with no earlier purchase of the same plan, still save the way the installed app saves them today.

A package uses `set_entry_sessions_remaining` when that function exists. The save names the selected purchase and adds back that purchase's used count. If the web app is deployed before the migration, the save falls back to the old plan write. A rebought package save from an old build raises `Update the app to edit remaining sessions on a rebought package.` It does not silently restore the old number.

Dismiss tries the purchase-key argument first. If that function signature is not installed, including before the migration and after a rollback, the app calls the three-argument dismiss. A local dismiss removes only the notice with the same plan, start, kind, and entry key. Renewal checkout may send the purchase key. The deployed payment function ignores that extra field.

A plans write reads the current array, refuses the write when that array no longer matches the snapshot the screen edited, and uses `replace_client_plans_locked` when that function exists. Before the migration, and after a rollback, the same snapshot check runs and the previous plan write is used.

## Renewal notices

Notice dedupe includes the purchase key. A same-day rebuy dismisses the earlier purchase's open renewal notice.

Do not delete the two mistaken dismissed renewal notices first. The renewal reminder job is already active and could recreate or send them before the corrected counting and dedupe logic is live. Back those two notices up, confirm the exact purchase, and correct only those rows after the fixed counting and dedupe logic is live and approved.

## package-renewal-alerts

Deploy the patched copy of the function that is live now, saved as `supabase/manual/package-renewal-alerts.deployed-v7-patched.ts`. It keeps `held.plan.priceCents`. Do not deploy main's copy. Main prices the offer with `enrollmentChargeCents`.

The patched copy counts each purchase, skips a purchase at 0, and skips a client who still has sessions on another purchase.

## Go live, only after the owner says yes

1. Save the live definitions of `sessions_consumed`, `sessions_toward_booking_limit`, `dismiss_package_renewal`, `prevent_membership_self_grant`, and `gym_membership_cancel_notice`, plus the deployed renewal function, `cancel-membership`, `admin-cancel-membership`, and `create-payment-intent`.
2. Back up the two mistaken dismissed notices. Do not delete them yet.
3. Re-run the read-only day-one list and `select * from public.package_booking_reconciliation();`.
4. The web app from this pull request can be merged before or after the database and function deploys.
5. Apply the counting migration. Leave every flag off.
6. Apply the switch migration and the alert migration only for the features the owner wants installed.
7. Deploy the changed functions when those changes are wanted:
   - `session-low-alerts`
   - the patched renewal file, not main's `package-renewal-alerts`
   - `create-payment-intent`. Safe before the counting migration: if `client_notices.entry_key` is missing, it uses the previous notice query. Any other notice read error stops checkout instead of granting a forfeited discount.
   - `cancel-membership` and `admin-cancel-membership`. Both check a supplied key before any Stripe call or write. Safe before the migration.
   - `stripe-webhook`. Required once the primary switch is on, so a renewal rollover does not write back plans from before the switch. The extra plans read is safe before the migration.
   - `enroll-free-plan` and `record-cash-purchase` import `_shared/bankPaymentGrant.mjs`, which now stamps `startedAt` on a new purchase. `stripe-webhook` imports that file too. The stamp is safe before and after the migration. Counting does not read `startedAt`. Redeploy those three if new purchases should carry the stamp. They are not required for the session counts.
   - `create-payment-intent`, `cancel-membership`, and `admin-cancel-membership` import the changed `_shared/membershipEntries.mjs`. Redeploy those three together with that file.
8. Set `functions_base_url` for this database. Turn on alerts first and check the recipients. Turn on removal only after that check. The primary switch moves `plans[].primary`. It changes `membership_plan_id` only when that cannot attach the live subscription to a different purchase.
9. After the fixed counting and dedupe logic is live and approved, correct only the two backed-up dismissed notices for the confirmed purchase.

## Installed apps

Old iOS and Android builds do not read `package_booking_entries` or `plans[].primary`.

- After a rebuy they still count every checked-in or no-show booking of that plan, so they can show fewer sessions left than the new purchase actually has.
- They still show `membership_plan_id` as the current plan. After a switch that leaves the billed membership in the slot, an old app keeps showing that membership. The updated app shows the purchase marked `primary`.
- Booking limits are enforced on the server from the purchase assignment, so an old app cannot book a session the server has already counted as used.
- A remaining-session save from an old app on a rebought package is rejected.
- Cancel from an old app still sends the older key, and the server accepts that key only when it matches one purchase.
- Session-low notices load on the updated app even when `client_notices.entry_key` is not installed yet.

The updated web app treats a missing assignment table as the previous plan-level count, a successful load as purchase counts, a partial load as the plan-level count so a missing booking cannot add a session, and a failed load as no package sessions left until the client is loaded again.

## Rollback

- Counting: `supabase/manual/rollback_package_entry_session_count.sql`. That file restores the live `dismiss_package_renewal` body and grants. Then restore the saved count functions.
- Primary switch: `supabase/manual/rollback_primary_follows_sessions.sql`.
- Alerts and 48-hour removal: `supabase/manual/rollback_session_low_and_package_end.sql`.
- Put back the saved renewal function if the patched copy was deployed.
- A package already marked ended stays ended until it is set back to active.
- The updated app keeps working after rollback: assignment reads see the missing table, dismiss and remaining-session saves use the previous calls, and a plans write uses the snapshot check with the previous update.

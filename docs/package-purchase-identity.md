# Package purchase identity inventory

This inventory lists every read and write of `clients.plans`, `membership_plan_id`, `stripe_subscription_id`, and the other slot-level billing fields, plus every lookup by plan id or plan and start date. It is the map for PR #268. The root cause of the audit findings is that several paths still act on a package type or the primary slot instead of one exact purchase.

Nothing in this file has been applied to the live database.

## Identity model

| Layer | Fields | What it identifies |
|---|---|---|
| Purchase row | One object in `clients.plans` | One held purchase. Fields include `planId`, `status`, `startDate`, `entryId`, `subscriptionId`, `paymentIntentId`, `cashReceiptKey`, `primary`, `maxSessionsOverride*`, `billingPeriod*`, freeze holds, `endsAt`, `priceCents`, `paymentMethod`, `renewalDueOn`, `startedAt`, `cancelsAt`. |
| Primary slot | `clients.membership_plan_id` | A plan id, not a purchase. |
| Slot billing | `clients.stripe_subscription_id`, `stripe_customer_id`, `stripe_schedule_id`, `membership_cancels_at`, `billing_anchor_day`, `pending_plan_id`, `pending_plan_effective_at` | One current billed membership. |
| Slot freeze and overrides | `membership_paused*`, `membership_freeze_ends_at`, `session_count_override`, `session_count_override_month`, `has_outstanding_balance`, `outstanding_*` | Client-level. |
| Purchase key in this PR | `package_entry_match_key` / `session_entry_key` | `entryId` when present, otherwise `legacy:{planId}:{start}:{index}`. |
| Cancel wire key from installed apps | `membershipCancelKey` | `entryId`, otherwise `legacy:{planId}:{startDate}:{paymentIntentId\|cashReceiptKey}:{index}`. |

`membership_status`, `sessions_remaining`, `custom_price`, and `payment_method` are not columns on `clients`. Status and payment live on the enrollment JSON. Remaining sessions are computed.

The live project currently has no overlapping active purchases of the same package. Same-day rebought packages are still a required case.

## Canonical rule this change must enforce

Every mutation and every billed or counted read must name one purchase. A plan id, a plan and start date, or the primary slot is not enough when more than one purchase can match. Legacy keys from installed apps are accepted only when they match exactly one purchase.

## SQL writes of `clients.plans`

| File | Function or job | How the purchase is chosen | Locks the client row | Replaces the whole JSON |
|---|---|---|---|---|
| `20261122120000_membership_rollover.sql` | one-shot backfill | Active entry matching `membership_plan_id`, else newest active | No | Yes |
| `20261209120000_custom_price_flag.sql` | one-shot backfill | Walks every element | No | Yes, when changed |
| `20261222044938_membership_billing_period.sql` | one-shot backfill | Active memberships missing `billingPeriodStart` | No | Yes, when changed |
| `20261229201000_package_expiry_plan_linked_sessions.sql` | `expire_due_packages` | Active package whose `endsAt` has passed. Outbox and end-schedule cancel still use plan and start | No | Yes |
| `20261122120000_membership_rollover.sql` | `preserve_session_override_on_plan_change` | First active entry matching the old slot plan id | Trigger row | Mutates `NEW.plans` |
| `20261223120000_reconcile_billing_periods_and_retry_binding.sql` | `preserve_membership_billing_period_on_plans_update` | planId + subscriptionId + entryId, else planId + subscriptionId | Trigger row | Rebuilds `NEW.plans` |
| `20261229201000_package_expiry_plan_linked_sessions.sql` | `preserve_package_expiry_keys_on_plans_update` | planId + subscriptionId + entryId + startDate | Trigger row | Rebuilds `NEW.plans` |
| `20261230190000_package_entry_session_count.sql` | `set_entry_sessions_remaining` | entry key | Yes, `FOR UPDATE` | Rebuilds the array, changing one override |
| `20261230194500_primary_follows_sessions.sql` | `sync_primary_membership` | Winner by sessions left. Writes `primary` and `membership_plan_id`. Leaves `stripe_subscription_id` unchanged | Yes, `FOR UPDATE` | Yes |
| `20261230220000_session_low_and_package_end.sql` | `mark_enrollment_ended` | Prefers entry key, else plan id and start date | No | Returns a new array |
| `20261230220000_session_low_and_package_end.sql` | `promote_after_package_end` | Newest active entry with sessions | No | Yes, plus `membership_plan_id` |
| `20261230220000_session_low_and_package_end.sql` | `apply_due_package_ends` | Schedule row keyed by entry key, then reads plans without a lock and writes the whole array | No | Yes |

Guards that block or revert a plans write, without authoring a purchase:

- `guard_coach_plan_edits` in `20261126140000_coach_permissions.sql`
- `guard_plan_session_override` in `20261230190000_package_entry_session_count.sql`. Pairs by `entryId`, else plan + start + payment, else index. Rejects a remaining-session edit on a rebought package from an old app. Adding a second purchase is allowed.
- `prevent_membership_self_grant`, replaced in `20261230194500_primary_follows_sessions.sql`. Allows the primary switch to change only the `primary` flag and `membership_plan_id` while `stripe_subscription_id` stays put.

## SQL reads and lookups

### Plan id only

These pick the first active enrollment for a plan, or sum every active enrollment of that plan:

- `client_plan_allowance`, latest body in `20261223120000_reconcile_billing_periods_and_retry_binding.sql`
- `client_plan_hold`, latest body in the same file
- `reject_lapsed_cash_membership` in `20261212180000_cash_purchases.sql`
- `sessions_consumed` and `sessions_toward_booking_limit`, replaced in `20261230190000_package_entry_session_count.sql`. Membership windows still come from the first active match. Package counts use `package_booking_entries`.
- `client_holds_plan` in `20261122140000_plan_visibility_status.sql` reads `membership_plan_id`, `pending_plan_id`, or any active `plans[].planId`
- `dashboard_bootstrap` and the text-booking path read the slot and the plans array
- `gym_membership_cancel_notice`, replaced in the primary-switch migration, checks the slot and whether any active entry still holds the old membership plan id

### Plan and start date

- Live `dismiss_package_renewal(plan, start, kind)` and the unique notice key `(client_id, kind, plan_id, enrollment_start)`
- `expire_due_packages` outbox and `package_end_schedules` cancel in `20261229201000_package_expiry_plan_linked_sessions.sql`
- `queue_package_expiry_warnings` in `20261230120000_package_expiry_warnings.sql`
- `mark_enrollment_ended` fallback in the alerts migration
- Notice backfill in the counting migration fills `entry_key` only when plan and start match exactly one enrollment

### Purchase key

- `package_entry_match_key`, `assign_package_booking`, `backfill_package_booking_entries`, `repair_package_booking_entries`, `package_booking_counts_now`
- `session_entry_counts`, `client_session_counts`, `set_entry_sessions_remaining`
- Four-argument `dismiss_package_renewal`. A blank key still falls back to the first active purchase of that plan and start when the count is one. The ended-notice branch can dismiss more than one row.
- Primary-switch helpers
- Alert scan, outbox, and `package_end_schedules.entry_key`
- `client_has_other_sessions` treats any other entry with sessions left, or unlimited sessions, as a reason to hide a renewal reminder. It does not check expiry, freeze, or a processing bank payment.

### Backfill attribution

`backfill_package_booking_entries` assigns every historical booking of a package type to the sole active purchase of that plan, including bookings dated before that purchase started. Assignment does not apply the same eligibility and allowance rules as a new booking. `assign_package_booking` does not lock the client row.

## Slot-level billing columns in SQL

| Column | Readers and writers |
|---|---|
| `membership_plan_id` | `client_holds_plan`, allowance fallback, booking assignment fallback, `sync_primary_membership`, `promote_after_package_end`, gym cancel trigger, coach plan guard, private-column locks, dashboard bootstrap |
| `stripe_subscription_id`, `stripe_customer_id` | Billing guards revert client writes. `prevent_membership_self_grant` reverts them. `client_billing_for` returns them. The primary switch deliberately leaves `stripe_subscription_id` unchanged. |
| `membership_paused*`, `membership_freeze_ends_at` | Freeze helpers, coach gate, primary-switch trigger column list, dashboard |
| `membership_cancels_at` | Gym cancel notice, text booking, coach plan guard |
| `session_count_override*` | Rollover, allowance fallback, primary-switch trigger, session-state trigger |
| `billing_anchor_day`, outstanding-balance columns, `pending_plan_id` | Billing window, allowance, holds, guards |

## Edge function writes of `clients.plans`

Every writer below reads the plans array, changes it in process memory, and writes the whole array back. None of them lock the client row.

| Function | How the purchase is chosen | Slot fields written with plans |
|---|---|---|
| `admin-cancel-membership` | Supplied key is checked for existence. Immediate cancel then marks the requested key, or the primary or first active entry of the slot plan. Stripe always uses `clients.stripe_subscription_id`. Stripe errors are logged and the function continues. | `membership_plan_id`, `stripe_subscription_id`, `membership_cancels_at`, pending plan, schedule |
| `cancel-membership` | A key for a non-slot plan must match that plan only loosely: the finder accepts the key if the entry is active, and does not also require the supplied `planId`. The slot path uses the slot subscription. A supplied key that matches a different plan can still be selected. Stripe errors on the slot path are swallowed. | Same slot fields on an immediate cancel |
| `stripe-webhook` | Paid renewal matches `subscriptionId`, else the slot plan. Grant and revoke match `paymentIntentId`. `subscription.deleted` cancels every active entry with that `subscriptionId` or the same `planId`. The extra plans re-read before a rollover write is not atomic with the write. | Slot plan and subscription when the ended subscription owned the slot |
| `enroll-free-plan` | Appends a new `entryId`, or adds beside a processing bank purchase | May set `membership_plan_id` |
| `record-cash-purchase` | Cash receipt key, or extend an active cash entry of the same plan id. Taking the slot cancels the slot subscription. | Slot plan and subscription when cash takes the slot |
| `change-membership-plan` | Slot only | Slot plan, pending plan, schedule |
| `freeze-membership`, `unfreeze-membership`, `apply-due-requests` | Every active membership entry | Freeze columns. Stripe pause uses the slot subscription and every entry `subscriptionId`. |
| `rollover-membership-sessions` | Each active membership with a billing period | None besides plans |
| `apply-membership-defaults` | Every active entry of the catalog plan id | None besides plans |
| `owner-subscription-terms` | Match `subscriptionId`, else the active plan id. Stripe uses the slot subscription. | Plans only |
| `backfill-membership-billing-period` | Entry `subscriptionId`, else the slot subscription | Plans only |

`create-payment-intent`, `confirm-package-renewal`, `package-renewal-alerts`, `session-low-alerts`, `package-expiry-alerts`, and `package-expiry-warnings` do not write `clients.plans`. They still look purchases up by plan and start, or by plan id.

## Edge function reads and Stripe identity

| Function | Lookup | Stripe subscription source |
|---|---|---|
| `admin-cancel-membership` | Requires `membership_plan_id`. Key check does not bind the key to that slot. | Slot |
| `cancel-membership` | Slot plan, or supplied plan id | Slot on the primary path. Entry `subscriptionId` on the additional-plan path. |
| `create-payment-intent` renewal | Plan id, start date, optional entry key. Used sessions are counted from bookings by plan id. Paid renewal and idempotency are keyed by client, plan, and start. | Creates a new payment. Does not cancel a subscription. |
| `confirm-package-renewal` | Payment-intent metadata plan id and enrollment start | Retrieves the payment intent |
| `package-renewal-alerts` on main | One package per plan id. `sessions_consumed(plan)`. | None |
| `supabase/manual/package-renewal-alerts.deployed-v7-patched.ts` | Entry key and `session_entry_counts`. Paid-renewal lookup is still plan and start. Keeps `held.plan.priceCents`. | None |
| `session-low-alerts` | Outbox entry key. Channel claim continues after a non-unique database error. Does not recheck the flag or the balance immediately before send. | None |
| `change-membership-plan`, `owner-subscription-terms`, `change-billing-anchor`, `preview-billing-anchor-change`, `list-payment-methods`, `delete-account`, `redeem-points` | Slot | Slot |
| `clientBySubscription` | Slot subscription, or `plans` containing that `subscriptionId` | The event subscription |

## Dart reads and writes

Dart never writes `stripe_subscription_id`. It reads that field through `client_billing_for`.

| File | What it does | Purchase identity |
|---|---|---|
| `lib/core/supabase/supabase_service.dart` `updateClientPlans` | Writes the whole plans array | Whatever list the caller built |
| `setEntrySessionsRemaining` | RPC by entry key. Missing function returns false so the caller can fall back. | Entry key |
| `_packageEntriesFor` | Loads `package_booking_entries`. Any error returns an empty map. | Booking id to entry key |
| `dismissPackageRenewal` / `dismissSessionNotice` | Sends plan, start, kind, and optional entry key. Falls back to the three-argument function when the four-argument signature is missing. | Entry key when present |
| `cancelMembership` / `adminCancelMembership` | Sends the cancel wire key | Wire key |
| `lib/core/utils/membership_entries.dart` | Board keys, booking assignment, local cancel | Entry id or legacy plan, start, and index. An empty assignment map falls through to sticky ids or the oldest purchase with room. |
| `lib/core/utils/membership_utils.dart` | Package booking filter | Uses the assignment map when it is non-empty. An empty map counts every booking of that plan. |
| `lib/core/utils/membership_rollover.dart` `activeEnrollment` | First active entry of a plan, preferring `primary` | Plan id |
| `lib/features/trainer/clients/profile_tab.dart` remaining-session save | `activeEnrollment(plan.id)`, then the entry key. If the RPC is missing, writes the whole list. Used count is the plan-level used count. | Plan id, then key |
| `lib/features/trainer/clients/plan_allowance_section.dart` | Same `activeEnrollment` path. After a successful package RPC it may still write a stale plans list for a rollover edit. | Plan id |
| `lib/features/trainer/clients/plan_expiry_row.dart`, `plan_price_row.dart` | First active entry of the plan id. Writes the whole list. | Plan id |
| `lib/features/trainer/clients/profile_tab.dart` make primary | Rewrites `primary` on the local list and may update `membership_plan_id` | Board key |
| `lib/features/client/dashboard/session_low_card.dart` | Dismiss sends the notice entry key. The local list then drops every notice of that plan and kind. | Plan id after the server call |
| `lib/core/utils/package_renewal.dart` | Keeps one package enrollment per plan id | Plan id |
| `lib/core/utils/session_low.dart` `activeEnrollmentStart` | First active entry of the plan id | Plan id |
| `lib/features/client/drawer_screens/membership_hub_screen.dart` | Cancel uses the wire key when the board has one | Wire key, else plan id |

## Cron jobs that interact with counting

| Job | Schedule | What it assumes |
|---|---|---|
| `package-renewal-alerts` | Hourly, 09:00 Pacific | Live worker counts by plan. The patched worker counts by purchase, and must be deployed with the counting schema. |
| `package-expiry-alerts` | Hourly | `expire_due_packages` ends a package by `endsAt` and rewrites plans. It can race a payment or a staff edit. |
| `package-expiry-warnings` | Hourly | Notices keyed by plan and start |
| `membership-month-rollover` | Hourly, 1st of the month Pacific | Rewrites membership billing periods on the plans array |
| `repair-package-booking-entries` | Hourly, from the counting migration | SQL repair of missing assignments |
| `sync-primary-membership` | Hourly, from the switch migration | Flag starts off |
| `session-low-alerts` | Hourly, from the alerts migration | The schedule URL is the production project. The same flag currently gates alerts and 48-hour removal. |

## Rollback objects that currently destroy history

- `supabase/manual/rollback_package_entry_session_count.sql` drops `package_booking_entries` and deletes duplicate notice rows so the old unique constraint can return.
- `supabase/manual/rollback_session_low_and_package_end.sql` drops `package_end_schedules`, `session_alert_outbox`, and `plan_session_adjustments`.

## Paths that must change

1. Give every purchase a stable `entryId`. Keep accepting an old key only when it matches one purchase.
2. Resolve cancel, renewal, remaining-session edits, dismiss, alerts, and removal by that id.
3. Lock the client row and change only the target entry.
4. Keep `stripe_subscription_id` on the purchase that owns the subscription. Do not auto-switch a client whose live subscription would be left behind.
5. Keep current remaining balances. Record a booking dated before the purchase start as preserved historical attribution.
6. Treat a failed or partial assignment load as unknown, and enforce balances on the server for installed apps that cannot read the new table.
7. Gate alerts and 48-hour removal with separate flags, both off.
8. Schedule the alert worker without a hardcoded production URL.
9. Archive attribution, notices, and removal history on rollback.

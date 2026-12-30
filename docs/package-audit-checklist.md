# Package audit checklist

One row per finding in the independent review of `d0a212e`, and one row per sub-requirement of the earlier audit. Status is `open` until the named test has been executed. Rows stay open until the named test has been executed.

| Id | Source | Requirement | Stage | Status | Test |
|---|---|---|---|---|---|
| R-P0-1a | REVIEW P0-1 | Counting migration applies without the optional switch and alert migrations | sql | tested | run_stage2_sql counting alone |
| R-P0-1b | REVIEW P0-1 | `client_has_other_sessions` does not require `primary_access_frozen` at create time | sql | tested | run_stage2_sql counting alone |
| R-P0-1c | REVIEW P0-1 | Switch grants do not fail when the switch migration is absent | sql | tested | run_stage2_sql counting plus alerts |
| R-P0-2 | REVIEW P0-2 | `append_plan_entry` runs without an ambiguous `plans` column | later | tested | run_backend_final_tests R-P0-2 |
| R-P0-3a | REVIEW P0-3 | Pre-migration cancel still stops a subscription that lives only on the slot | billing | tested | T-premigration |
| R-P0-3b | REVIEW P0-3 | A Stripe retrieve error does not turn `period_end` into an immediate cancel | billing | tested | T-stripe-retrieve-fail |
| R-P0-3c | REVIEW P0-3 | Cancelling a secondary membership clears `stripe_subscription_id` when that subscription was the slot subscription | billing | tested | T-cancel-secondary-slot-sub |
| R-P0-3d | REVIEW P0-3 | Cancel rejects an inactive entry before any Stripe call | billing | tested | T-cancel-inactive |
| R-P0-3e | REVIEW P0-3 | Admin cancel resolves the purchase before calling Stripe | billing | tested | T-cancel-inactive |
| R-P0-3f | REVIEW P0-3 | Client cancel resolves the purchase before calling Stripe | billing | tested | T-cancel-plan-mismatch |
| R-P0-3g | REVIEW P0-3 | Secondary cancel confirms `cancel_at_period_end` | billing | tested | R-P0-3g |
| R-P0-3h | REVIEW P0-3 | Slot subscription fallback is used only for the one active slot membership | billing | tested | T-cancel-slot-only |
| R-P0-3i | REVIEW P0-3 | A cancel key for a different plan than `planId` is rejected | billing | tested | T-cancel-plan-mismatch |
| R-P0-4 | REVIEW P0-4 | Legacy plans are not rewritten, so deployed cancel functions still resolve old keys | later | tested | run_backend_final_tests R-P0-4 |
| R-P0-5a | REVIEW P0-5 | Auto-switch still runs for clients with a live subscription, without moving billing onto another purchase | sql | tested | run_stage2_sql switch |
| R-P0-5b | REVIEW P0-5 | `promote_after_package_end` reconciles slot billing fields | sql | tested | run_stage2_sql promote |
| R-P0-6a | REVIEW P0-6 | Removal can run while alerts are off | alerts | tested | R-P0-6a |
| R-P0-6b | REVIEW P0-6 | Alert flag read fails closed | alerts | tested | R-P0-6b |
| R-P0-6c | REVIEW P0-6 | Retry claim is atomic | alerts | tested | R-P0-6c |
| R-P0-6d | REVIEW P0-6 | Pre-send recheck includes other sessions, bank processing, and active status | later | tested | run_backend_final_tests R-P0-6d |
| R-P0-6e | REVIEW P0-6 | Removal schedules are not created while the removal flag is off | sql | tested | run_stage2_sql removal off |
| R-P0-6f | REVIEW P0-6 | Removal locks the client before the schedule row | later | tested | run_backend_final_tests R-P0-6f |
| R-P1-1a | REVIEW P1-1 | Renewal workers skip a purchase whose bank payment is processing in `plan_payment_grants` | billing | tested | T-renew-processing |
| R-P1-1b | REVIEW P1-1 | Repo `package-renewal-alerts` counts one purchase and uses `entry_key` | billing | tested | R-P1-1b |
| R-P1-1c | REVIEW P1-1 | `confirm-package-renewal` stores `entry_key` on the confirmation notice | billing | tested | R-P1-1c |
| R-P1-2a | REVIEW P1-2 | Session-low notice load works before `entry_key` exists | later | tested | package_flutter_stage3 R-P1-2a |
| R-P1-2b | REVIEW P1-2 | Roster load includes package booking assignments | later | tested | package_flutter_stage3 R-P1-2b |
| R-P1-3a | REVIEW P1-3 | Remaining-session save uses the selected purchase and that purchase's used count | later | tested | package_flutter_stage3 R-P1-3a |
| R-P1-3b | REVIEW P1-3 | `set_entry_sessions_remaining` accepts a non-zero legacy index | sql | tested | run_stage2_sql remaining |
| R-P1-3c | REVIEW P1-3 | Freeze, rollover, plan change, expiry, and price writes are locked or compare-and-swap | billing | tested | run_backend_final_tests R-P1-3c |
| R-P1-4a | REVIEW P1-4 | Rollbacks run in one transaction and drop functions they introduced | sql | tested | run_stage2_sql rollback |
| R-P1-4b | REVIEW P1-4 | Duplicate notices are archived and can be restored on reapply | sql | tested | run_stage2_sql reapply |
| R-P1-5a | REVIEW P1-5 | A paused membership does not hide another usable package | billing | tested | R-P1-5a |
| R-P1-5b | REVIEW P1-5 | A future-start package is not treated as usable sessions | billing | tested | R-P1-5b |
| R-P1-6 | REVIEW P1-6 | Local dismiss removes only the notice with the same plan, start, kind, and entry key | later | tested | package_flutter_stage3 R-P1-6 |
| A1-a | Audit 1 | Admin cancel uses the requested purchase's subscription, not the slot subscription | billing | tested | T-cancel-secondary |
| A1-b | Audit 1 | Client cancel cannot select a key that belongs to a different plan than `planId` | billing | tested | T-cancel-plan-mismatch |
| A1-c | Audit 1 | Stripe failure is not recorded as a successful cancellation | billing | tested | T-stripe-cancel-fail |
| A1-d | Audit 1 | The exact active purchase and its subscription are revalidated before confirmation | billing | tested | T-cancel-inactive |
| A1-e | Audit 1 | Legacy cancel keys still resolve when they match one purchase | billing | tested | T-post-rollback |
| A2-a | Audit 2 | Renewal checkout counts sessions on the named purchase | billing | tested | T-renew-same-day |
| A2-b | Audit 2 | Paid renewal lookup and Stripe idempotency include the purchase key | billing | tested | T-renew-same-day |
| A2-c | Audit 2 | Two same-day purchases renew independently | billing | tested | T-renew-same-day |
| A2-d | Audit 2 | An ambiguous legacy renewal request is rejected before payment | billing | tested | T-renew-ambiguous |
| A2-e | Audit 2 | Renewal worker paid lookup is purchase-scoped | billing | tested | A2-e |
| A3-a | Audit 3 | Removal locks and re-reads the purchase before ending it | alerts | tested | A3-a |
| A3-b | Audit 3 | Removal dismisses the used-up notice by entry key | later | tested | run_backend_final_tests A3-b |
| A4-a | Audit 4 | Display primary is separate from the subscription owner | sql | tested | run_stage2_sql switch |
| A4-b | Audit 4 | Webhook plan writes are atomic | billing | tested | A4-b |
| A5-a | Audit 5 | Rollback keeps attribution and notice history | sql | tested | run_stage2_sql reapply |
| A5-b | Audit 5 | Rollback followed by reapply does not reassign used sessions | sql | tested | run_stage2_sql reapply |
| A6-a | Audit 6 | Pre-start bookings stay on the current purchase and keep the current balance | sql | tested | run_stage2_sql attribution |
| A6-b | Audit 6 | Backfill and new assignment use the same eligibility and allowance rules | later | tested | run_backend_final_tests A6-b |
| A7-a | Audit 7 | Remaining-session edit names the exact purchase | later | tested | package_flutter_stage3 A7-a |
| A7-b | Audit 7 | A stale older-app write cannot remove a newer purchase | sql | tested | A7-b |
| A7-c | Audit 7 | Staff can still add a second purchase | later | tested | run_backend_final_tests A7-c |
| A8-a | Audit 8 | Assignment load distinguishes absent, loaded, partial, and failed | later | tested | package_flutter_stage3 A8-a |
| A8-b | Audit 8 | A failed or partial load does not show extra available sessions | later | tested | package_flutter_stage3 A8-b |
| A8-c | Audit 8 | Server booking limits stay authoritative for installed apps | later | tested | package_flutter_stage3 A8-c |
| A9-a | Audit 9 | Dismiss matches the exact purchase key | sql | tested | run_stage2_sql dismiss |
| A9-b | Audit 9 | An ambiguous legacy dismiss is rejected | later | tested | run_backend_final_tests A9-b |
| A10-a | Audit 10 | Other-session helper ignores expired, frozen, future, and processing balances | billing | tested | run_stage2_sql other sessions |
| A10-b | Audit 10 | A processing bank payment is not marketed for renewal | billing | tested | T-renew-processing |
| A10-c | Audit 10 | A processing purchase is not marked used up | sql | tested | run_stage2_sql processing |
| A11-a | Audit 11 | Channel claims fail closed on database errors | later | tested | run_backend_final_tests A11-a |
| A11-b | Audit 11 | A failed send is released for retry | alerts | tested | A11-b |
| A11-c | Audit 11 | Turning alerts off stops unsent notifications | alerts | tested | A11-c |
| A12-a | Audit 12 | Alert cron does not hardcode the production endpoint | later | tested | run_backend_final_tests A12-a |
| A12-b | Audit 12 | Renewal worker is updated with the counting schema | billing | tested | T-renew-processing |
| A12-c | Audit 12 | Existing renewal and package-expiry jobs stay compatible with purchase counts | later | tested | run_backend_final_tests A12-c |
| T-cancel-secondary | Stage test | Secondary package cancel leaves the membership subscription | billing | tested | T-cancel-secondary |
| T-cancel-slot-only | Stage test | Cancel of a membership whose subscription is only in the slot stops that subscription | billing | tested | T-cancel-slot-only |
| T-cancel-secondary-slot-sub | Stage test | Cancel of a secondary membership that holds the slot subscription clears that slot subscription | billing | tested | T-cancel-secondary-slot-sub |
| T-cancel-inactive | Stage test | Inactive entry is rejected | billing | tested | T-cancel-inactive |
| T-cancel-plan-mismatch | Stage test | Mismatched plan id is rejected | billing | tested | T-cancel-plan-mismatch |
| T-stripe-retrieve-fail | Stage test | Stripe retrieve failure does not cancel | billing | tested | T-stripe-retrieve-fail |
| T-stripe-cancel-fail | Stage test | Stripe cancel failure does not record success | billing | tested | T-stripe-cancel-fail |
| T-unconfirmed-period-end | Stage test | Unconfirmed `cancel_at_period_end` does not record success | billing | tested | T-unconfirmed-period-end |
| T-premigration | Stage test | Cancel works before the counting migration, using the slot subscription only for the sole slot membership | billing | tested | T-premigration |
| T-post-rollback | Stage test | Cancel still resolves a legacy key after rollback | billing | tested | T-post-rollback |
| T-renew-same-day | Stage test | Two same-day purchases renew as separate purchases | billing | tested | T-renew-same-day |
| T-renew-ambiguous | Stage test | Ambiguous legacy renewal is rejected | billing | tested | T-renew-ambiguous |
| T-renew-processing | Stage test | Processing bank payment is excluded through `plan_payment_grants` | billing | tested | T-renew-processing |

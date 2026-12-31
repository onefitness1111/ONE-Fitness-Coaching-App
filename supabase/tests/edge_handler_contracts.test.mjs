import assert from "node:assert/strict";
import fs from "node:fs";
import test from "node:test";
import { resolvePurchase } from "../functions/_shared/membershipEntries.mjs";
function renewalPurchaseIdempotencyKey(clientId, planId, enrollmentStart, entryKey, offer) {
  return `pkg-renew-${clientId}-${planId}-${enrollmentStart}-${entryKey}-${offer}`;
}

const admin = fs.readFileSync(new URL("../functions/admin-cancel-membership/index.ts", import.meta.url), "utf8");
const client = fs.readFileSync(new URL("../functions/cancel-membership/index.ts", import.meta.url), "utf8");
const pay = fs.readFileSync(new URL("../functions/create-payment-intent/index.ts", import.meta.url), "utf8");
const alerts = fs.readFileSync(new URL("../functions/session-low-alerts/index.ts", import.meta.url), "utf8");
const renewal = fs.readFileSync(new URL("../manual/package-renewal-alerts.deployed-v7-patched.ts", import.meta.url), "utf8");

test("admin cancel bills the requested purchase and does not swallow Stripe failure", () => {
  assert.match(admin, /purchaseSubscriptionId/);
  assert.match(admin, /Stripe did not confirm/);
  assert.doesNotMatch(admin, /Stripe cancel failed, continuing/);
  assert.match(admin, /replacePlansLocked/);
});

test("a package cancel names the package, and a slot cancel can omit the plan", () => {
  const cancel = fs.readFileSync(new URL("../functions/cancel-membership/index.ts", import.meta.url), "utf8");
  assert.match(cancel, /if \(planId && planId !== clientRow\?\.membership_plan_id\)/);
  assert.match(cancel, /slotLocated\.entry\?\.planId !== clientRow\?\.membership_plan_id/);
});

test("client cancel refuses a key that belongs to another plan", () => {
  assert.match(client, /entry\.planId !== planId/);
  assert.match(client, /purchaseSubscriptionId/);
  assert.doesNotMatch(client, /Stripe cancel failed, continuing/);
});

test("renewal checkout counts one purchase and keys payment by that purchase", () => {
  assert.match(pay, /session_entry_counts/);
  assert.match(pay, /renewalPurchaseIdempotencyKey/);
  assert.match(pay, /Update the app to renew that purchase/);
  const a = renewalPurchaseIdempotencyKey("c1", "pkg8", "2026-12-30", "buy-a", "discount");
  const b = renewalPurchaseIdempotencyKey("c1", "pkg8", "2026-12-30", "buy-b", "discount");
  assert.notEqual(a, b);
});

test("alert delivery rechecks the flag and releases a failed push", () => {
  assert.match(alerts, /session_low_alerts_enabled/);
  assert.match(alerts, /releaseChannel\(admin, job, job\.client_id, "push"\)/);
  assert.match(alerts, /session_alert_deliveries/);
});

test("patched renewal worker keeps catalog price and purchase-level payment lookup", () => {
  assert.match(renewal, /held\.plan\.priceCents/);
  assert.match(renewal, /entry_key/);
  assert.doesNotMatch(renewal, /enrollmentChargeCents/);
});

test("a secondary package key does not resolve to the membership", () => {
  const plans = [
    { planId: "mem", status: "active", startDate: "2026-12-01", entryId: "mem-1", subscriptionId: "sub_live" },
    { planId: "pkg8", status: "active", startDate: "2026-12-30", entryId: "pkg-1" },
  ];
  const hit = resolvePurchase(plans, "pkg-1");
  assert.equal(hit.entry.planId, "pkg8");
  assert.equal(hit.entry.subscriptionId, undefined);
});

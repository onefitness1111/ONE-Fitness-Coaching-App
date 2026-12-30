import assert from "node:assert/strict";
import test from "node:test";
import { cancelOneMembership, legacyOwnedSubscription, membershipEntryKey, membershipEntryKeyMatches, requireCancelKey, resolvePurchase } from "./membershipEntries.mjs";

function deployedCancelKey(entry, index) {
  const id = String(entry?.entryId || "").trim();
  if (id) return id;
  const payment = entry?.paymentIntentId || entry?.cashReceiptKey || "";
  return `legacy:${entry?.planId || ""}:${entry?.startDate || ""}:${payment}:${index}`;
}

test("changing nothing is not required to cancel one membership", () => {
  const plans = [
    { planId: "pkg", status: "active", startDate: "2026-12-10", entryId: "dec10", primary: true, maxSessionsOverride: 8 },
    { planId: "pkg", status: "active", startDate: "2026-12-15", entryId: "dec15", maxSessionsOverride: 8 },
  ];
  const cancelled = cancelOneMembership(plans, "dec10");
  assert.equal(cancelled.plans.length, 2);
  assert.equal(cancelled.plans[0].status, "cancelled");
  assert.equal(cancelled.plans[1].status, "active");
  assert.equal(cancelled.plans[1].primary, true);
  assert.equal(cancelled.plans[1].maxSessionsOverride, 8);
  assert.equal(cancelled.promotedPlanId, "pkg");
});

test("cancelling the other membership leaves the primary", () => {
  const plans = [
    { planId: "pkg", status: "active", startDate: "2026-12-10", entryId: "dec10", primary: true },
    { planId: "pkg", status: "active", startDate: "2026-12-15", entryId: "dec15" },
  ];
  const cancelled = cancelOneMembership(plans, "dec15");
  assert.equal(cancelled.plans[0].status, "active");
  assert.equal(cancelled.plans[0].primary, true);
  assert.equal(cancelled.plans[1].status, "cancelled");
  assert.equal(cancelled.promotedPlanId, "pkg");
});

test("a legacy cancel key still matches after the entry id is stored", () => {
  const entry = { planId: "pkg", status: "active", startDate: "2026-12-10", entryId: "bf-1", paymentIntentId: "pi_1" };
  assert.equal(membershipEntryKeyMatches(entry, 0, "bf-1"), true);
  assert.equal(membershipEntryKeyMatches(entry, 0, "legacy:pkg:2026-12-10:pi_1:0"), true);
  assert.equal(resolvePurchase([entry], "legacy:pkg:2026-12-10:pi_1:0")?.index, 0);
});

test("a key that matches no purchase is rejected", () => {
  const plans = [
    { planId: "pkg", status: "active", startDate: "2026-12-10", entryId: "buy-a" },
    { planId: "pkg", status: "active", startDate: "2026-12-10", entryId: "buy-b" },
  ];
  assert.equal(resolvePurchase(plans, "legacy:pkg:2026-12-10"), null);
  assert.equal(resolvePurchase(plans, "buy-a")?.index, 0);
  assert.equal(resolvePurchase(plans, "buy-b")?.index, 1);
  assert.throws(() => requireCancelKey(plans, "legacy:pkg:2026-12-10:pi_1:9"));
});

test("the deployed cancel key is still the entry id when one is stored", () => {
  const entry = { planId: "pkg", entryId: "dec10", startDate: "2026-12-10" };
  assert.equal(deployedCancelKey(entry, 0), membershipEntryKey(entry, 0));
});

test("legacy slot subscription fallback stays on a membership", () => {
  const membership = { planId: "mem", status: "active", startDate: "2026-12-01" };
  const pack = { planId: "pack", status: "active", startDate: "2026-12-01" };
  assert.equal(legacyOwnedSubscription([membership], membership, "mem", "sub_slot", "membership"), "sub_slot");
  assert.equal(legacyOwnedSubscription([pack], pack, "pack", "sub_slot", "package"), null);
  assert.equal(legacyOwnedSubscription([pack], pack, "pack", "sub_slot"), null);
});

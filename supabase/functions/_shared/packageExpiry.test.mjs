import test from "node:test";
import assert from "node:assert/strict";
import {
  clientExpiryBody,
  expiryEmailDue,
  ownerExpiryBody,
  PACKAGE_EXPIRY_SIGNOFF,
} from "./packageExpiry.mjs";

test("client expiry mail names the plan, date, remaining sessions, and rebuy link", () => {
  const body = clientExpiryBody({
    firstName: "Alex",
    planName: "8 Semi-Private Package",
    expiredOn: "December 19, 2026",
    sessionsRemaining: 7,
  });
  assert.match(body, /Your 8 Semi-Private Package expired on December 19, 2026/);
  assert.match(body, /7 sessions were still remaining/);
  assert.match(body, /Buy a new package/);
  assert.match(body, /portal\.onefitnessworkout\.com/);
  assert.match(body, new RegExp(PACKAGE_EXPIRY_SIGNOFF));
});

test("owner expiry mail includes the client, plan, date, and sessions remaining", () => {
  const body = ownerExpiryBody({
    clientName: "Alex Client",
    planName: "8 Semi-Private Package",
    expiredOn: "December 19, 2026",
    sessionsRemaining: 7,
  });
  assert.match(body, /Alex Client's 8 Semi-Private Package expired/);
  assert.match(body, /7 sessions were remaining at expiry/);
});

test("an expiry email is due only until it has been sent", () => {
  assert.equal(expiryEmailDue(null), true);
  assert.equal(expiryEmailDue("2026-12-28T00:00:00Z"), false);
});

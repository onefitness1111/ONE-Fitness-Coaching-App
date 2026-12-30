import test from "node:test";
import assert from "node:assert/strict";
import {
  daysUntilEnd,
  packageExpiryWarningBody,
  packageExpiryWarningEmail,
  packageExpiryWarningKind,
  pacificCalendarDay,
  warningSendDue,
} from "./packageExpiryWarnings.mjs";
import { PACKAGE_EXPIRY_SIGNOFF } from "./packageExpiry.mjs";

test("warnings fire at 7 days, 1 day, and the last usable day", () => {
  assert.equal(packageExpiryWarningKind({ today: "2027-05-26", endsAt: "2027-06-02", sessionsLeft: 36 }), "7d");
  assert.equal(packageExpiryWarningKind({ today: "2027-06-01", endsAt: "2027-06-02", sessionsLeft: 36 }), "1d");
  assert.equal(packageExpiryWarningKind({ today: "2027-06-02", endsAt: "2027-06-02", sessionsLeft: 4 }), "day_of");
});

test("no warning for 0 sessions, no endsAt, already ended, or the day after", () => {
  assert.equal(packageExpiryWarningKind({ today: "2027-05-26", endsAt: "2027-06-02", sessionsLeft: 0 }), null);
  assert.equal(packageExpiryWarningKind({ today: "2027-05-26", endsAt: null, sessionsLeft: 8 }), null);
  assert.equal(packageExpiryWarningKind({ today: "2027-06-03", endsAt: "2027-06-02", sessionsLeft: 8 }), null);
  assert.equal(packageExpiryWarningKind({
    today: "2027-05-26",
    endsAt: "2027-06-02",
    sessionsLeft: 8,
    status: "expired",
  }), null);
});

test("day-of copy names today and the sessions left, and never says marketplace", () => {
  const body = packageExpiryWarningBody({
    kind: "day_of",
    planName: "36 One-on-One Sessions",
    endsAt: "2027-06-02",
    sessionsLeft: 4,
  });
  assert.match(body, /ends today/);
  assert.match(body, /4 sessions left/);
  assert.doesNotMatch(body, /marketplace/i);
  const email = packageExpiryWarningEmail({
    firstName: "Alex",
    kind: "7d",
    planName: "36 One-on-One Sessions",
    endsAt: "2027-06-02",
    sessionsLeft: 36,
  });
  assert.match(email, /Hi Alex/);
  assert.match(email, new RegExp(PACKAGE_EXPIRY_SIGNOFF));
  assert.doesNotMatch(email, /marketplace/i);
});

test("Pacific day boundaries: 7:59 UTC in winter is still the previous Pacific day", () => {
  assert.equal(pacificCalendarDay(new Date("2026-12-03T07:59:00Z")), "2026-12-02");
  assert.equal(pacificCalendarDay(new Date("2026-12-03T08:00:00Z")), "2026-12-03");
  assert.equal(pacificCalendarDay(new Date("2026-06-03T06:59:00Z")), "2026-06-02");
  assert.equal(pacificCalendarDay(new Date("2026-06-03T07:00:00Z")), "2026-06-03");
  assert.equal(daysUntilEnd("2026-12-02", "2026-12-09"), 7);
  assert.equal(
    packageExpiryWarningKind({
      today: pacificCalendarDay(new Date("2026-12-03T07:59:00Z")),
      endsAt: "2026-12-09",
      sessionsLeft: 5,
    }),
    "7d",
  );
  assert.equal(
    packageExpiryWarningKind({
      today: pacificCalendarDay(new Date("2026-12-03T08:00:00Z")),
      endsAt: "2026-12-09",
      sessionsLeft: 5,
    }),
    null,
  );
});

test("a warning send is due only until that channel has been marked sent", () => {
  assert.equal(warningSendDue(null), true);
  assert.equal(warningSendDue("2026-12-30T00:00:00Z"), false);
});

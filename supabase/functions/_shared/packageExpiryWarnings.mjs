// Pre-expiry warnings for a package with a calendar end date.
// Client only. The owner still gets the existing next-morning expired email.
// Day boundaries are America/Los_Angeles. One log row per enrollment per kind.

import { PACKAGE_BUY_URL, PACKAGE_EXPIRY_SIGNOFF } from "./packageExpiry.mjs";

export const PACKAGE_EXPIRY_WARNING_KINDS = ["7d", "1d", "day_of"];

const MONTHS = [
  "January", "February", "March", "April", "May", "June",
  "July", "August", "September", "October", "November", "December",
];

export function pacificCalendarDay(now = new Date()) {
  return new Intl.DateTimeFormat("en-CA", {
    timeZone: "America/Los_Angeles",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).format(now);
}

export function calendarDay(iso) {
  const raw = String(iso || "").trim();
  if (!/^\d{4}-\d{2}-\d{2}/.test(raw)) return null;
  return raw.slice(0, 10);
}

export function daysUntilEnd(today, endsAt) {
  const start = calendarDay(today);
  const end = calendarDay(endsAt);
  if (!start || !end) return null;
  const a = Date.UTC(+start.slice(0, 4), +start.slice(5, 7) - 1, +start.slice(8, 10));
  const b = Date.UTC(+end.slice(0, 4), +end.slice(5, 7) - 1, +end.slice(8, 10));
  return Math.round((b - a) / 86400000);
}

/// 7d, 1d, or day_of. Null when nothing is due.
export function packageExpiryWarningKind({ today, endsAt, sessionsLeft, status = "active" }) {
  if (status !== "active") return null;
  if (!(Number(sessionsLeft) > 0)) return null;
  const days = daysUntilEnd(today, endsAt);
  if (days === 7) return "7d";
  if (days === 1) return "1d";
  if (days === 0) return "day_of";
  return null;
}

export function prettyExpiryDate(iso) {
  const day = calendarDay(iso);
  if (!day) return String(iso || "");
  const month = MONTHS[Number(day.slice(5, 7)) - 1] || "";
  return `${month} ${Number(day.slice(8, 10))}, ${day.slice(0, 4)}`;
}

export function packageExpiryWarningTitle(kind) {
  if (kind === "7d") return "Package ends in 7 days";
  if (kind === "1d") return "Package ends tomorrow";
  if (kind === "day_of") return "Package ends today";
  return "Package ending soon";
}

export function packageExpiryWarningBody({ kind, planName, endsAt, sessionsLeft }) {
  const name = String(planName || "package").trim() || "package";
  const date = prettyExpiryDate(endsAt);
  const n = Math.max(0, Math.trunc(Number(sessionsLeft) || 0));
  const word = n === 1 ? "session" : "sessions";
  if (kind === "7d") {
    return `Your ${name} ends on ${date}. You have ${n} ${word} left. Use them before then, or renew if you'd like to keep going.`;
  }
  if (kind === "1d") {
    return `Your ${name} ends tomorrow, ${date}. You have ${n} ${word} left. Book one if you can, or renew to keep going.`;
  }
  return `Your ${name} ends today. You have ${n} ${word} left. Use them today, or renew to keep booking.`;
}

export function packageExpiryWarningEmail({ firstName, kind, planName, endsAt, sessionsLeft }) {
  const who = String(firstName || "").trim() || "there";
  return [
    `Hi ${who},`,
    "",
    packageExpiryWarningBody({ kind, planName, endsAt, sessionsLeft }),
    "",
    `Book a session or renew: ${PACKAGE_BUY_URL}`,
    "",
    PACKAGE_EXPIRY_SIGNOFF,
  ].join("\n");
}

export function warningSendDue(sentAt) {
  return sentAt == null || sentAt === "";
}

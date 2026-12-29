// Package calendar-expiry mail. One client email and one owner email
// per purchase. The database row is the once-only guard.

export const PACKAGE_EXPIRY_SIGNOFF = "Coach Chris, One body, One life";
export const PACKAGE_BUY_URL = "https://portal.onefitnessworkout.com/?screen=memberships";

export function clientExpirySubject(planName) {
  return `Your ${planName} has expired`;
}

export function clientExpiryBody({ firstName, planName, expiredOn, sessionsRemaining }) {
  const who = String(firstName || "").trim() || "there";
  const left = Number(sessionsRemaining) || 0;
  const sessionWord = left === 1 ? "session" : "sessions";
  return [
    `Hi ${who},`,
    "",
    `Your ${planName} expired on ${expiredOn}.`,
    `${left} ${sessionWord} ${left === 1 ? "was" : "were"} still remaining, and ${left === 1 ? "it" : "they"} can no longer be used.`,
    "",
    `Buy a new package: ${PACKAGE_BUY_URL}`,
    "",
    PACKAGE_EXPIRY_SIGNOFF,
  ].join("\n");
}

export function ownerExpirySubject(planName) {
  return `Package expired: ${planName}`;
}

export function ownerExpiryBody({ clientName, planName, expiredOn, sessionsRemaining }) {
  const left = Number(sessionsRemaining) || 0;
  const sessionWord = left === 1 ? "session" : "sessions";
  return [
    `${clientName}'s ${planName} expired on ${expiredOn}.`,
    `${left} ${sessionWord} ${left === 1 ? "was" : "were"} remaining at expiry.`,
    "",
    PACKAGE_EXPIRY_SIGNOFF,
  ].join("\n");
}

/// True when this outbox side still needs its one email.
export function expiryEmailDue(sentAt) {
  return sentAt == null || sentAt === "";
}

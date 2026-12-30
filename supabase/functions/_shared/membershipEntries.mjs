// One purchase is one membership. Cancelling one does not cancel the others.
// When the primary is cancelled and another active membership remains, the
// newest of those becomes the primary.

export function membershipEntryKey(entry, index) {
  const id = String(entry?.entryId || "").trim();
  if (id) return id;
  const start = String(entry?.startDate || "").slice(0, 10);
  return `legacy:${entry?.planId || ""}:${start}:${index}`;
}

/// A supplied cancel key must match one entry before Stripe or the database
/// is changed. An omitted key keeps the older slot behavior.
export function requireCancelKey(plans, entryId) {
  if (typeof entryId !== "string" || entryId === "") return;
  const list = Array.isArray(plans) ? plans : [];
  if (!list.some((entry, index) => membershipEntryKeyMatches(entry, index, entryId))) {
    throw new Error("That membership was not found.");
  }
}

/// Installed apps still send the older key that includes the payment id.
export function membershipEntryKeyMatches(entry, index, key) {
  if (membershipEntryKey(entry, index) === key) return true;
  if (String(entry?.entryId || "").trim()) return false;
  const payment = entry?.paymentIntentId || entry?.cashReceiptKey || "";
  const previous = `legacy:${entry?.planId || ""}:${entry?.startDate || ""}:${payment}:${index}`;
  return previous === key;
}

function activeEntries(plans) {
  return (plans || []).filter((entry) => entry && entry.status === "active" && entry.planId);
}

/**
 * Cancel the membership whose key is [entryId]. [cancelsAt] keeps it usable
 * until that date (a paid period). Otherwise it ends now.
 * Returns null when no entry has that key.
 */
export function cancelOneMembership(plans, entryId, { cancelsAt } = {}) {
  const list = Array.isArray(plans) ? plans : [];
  const index = list.findIndex((entry, i) => membershipEntryKeyMatches(entry, i, entryId));
  if (index < 0) return null;
  const removed = list[index];
  const scheduled = typeof cancelsAt === "string" && cancelsAt.length > 0;
  let next = list.map((entry, i) => {
    if (i !== index) return entry;
    if (scheduled) return { ...entry, cancelsAt, primary: false };
    const copy = { ...entry, status: "cancelled", primary: false };
    return copy;
  });
  const before = activeEntries(list);
  const marked = before.find((entry) => entry.primary === true);
  const oldest = [...before].sort((a, b) => String(a.startDate || "").localeCompare(String(b.startDate || "")))[0];
  const wasPrimary = removed === marked || (!marked && removed === oldest);
  const remaining = next.filter((entry) => entry && entry.status === "active" && entry.planId && !entry.cancelsAt);
  if (wasPrimary && !remaining.some((entry) => entry.primary === true) && remaining.length > 0) {
    const chosen = [...remaining].sort((a, b) => String(b.startDate || "").localeCompare(String(a.startDate || "")))[0];
    next = next.map((entry) => (entry === chosen ? { ...entry, primary: true } : entry));
  }
  const promoted = next.find((entry) => entry && entry.status === "active" && entry.primary) || null;
  return {
    plans: next,
    removed,
    promotedPlanId: promoted?.planId ?? null,
    cleared: remaining.length === 0,
  };
}

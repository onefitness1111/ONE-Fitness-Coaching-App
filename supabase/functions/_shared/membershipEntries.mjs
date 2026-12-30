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
  if (!resolvePurchase(list, entryId)) {
    throw new Error("That membership was not found.");
  }
}

/// Installed apps still send the older key that includes the payment id.
/// After entryId is backfilled, that older key still matches the same row
/// when the plan, start, payment, and index agree.
export function membershipEntryKeyMatches(entry, index, key) {
  if (membershipEntryKey(entry, index) === key) return true;
  if (String(entry?.entryId || "").trim() === key) return true;
  const payment = entry?.paymentIntentId || entry?.cashReceiptKey || "";
  const start = String(entry?.startDate || "");
  const previous = `legacy:${entry?.planId || ""}:${start}:${payment}:${index}`;
  const previousDay = `legacy:${entry?.planId || ""}:${start.slice(0, 10)}:${payment}:${index}`;
  return previous === key || previousDay === key;
}

/// Resolve a supplied key to exactly one entry. Ambiguous or missing keys
/// return null so the caller can refuse before Stripe or a write.
export function resolvePurchase(plans, key) {
  const list = Array.isArray(plans) ? plans : [];
  if (typeof key !== "string" || key === "") return null;
  const hits = [];
  list.forEach((entry, index) => {
    if (membershipEntryKeyMatches(entry, index, key)) hits.push({ entry, index });
  });
  return hits.length === 1 ? hits[0] : null;
}

/// Side-table ids (`sid:...`) are not stored on the plans JSON. When the
/// local key does not match, ask the database which purchase the key names.
export async function resolvePurchaseForClient(admin, clientId, plans, key) {
  const local = resolvePurchase(plans, key);
  if (local) return local;
  if (!admin || typeof key !== "string" || key === "") return null;
  const { data, error } = await admin.rpc("resolve_client_purchase_index", {
    p_client: clientId,
    p_key: key,
  });
  if (error || data == null || data === "") return null;
  const index = Number(data);
  const list = Array.isArray(plans) ? plans : [];
  if (!Number.isInteger(index) || index < 0 || index >= list.length) return null;
  return { entry: list[index], index };
}

/// Before purchase_subscription_id exists, a slot subscription with no
/// entry owner belongs to the one active slot membership, or to the one
/// active purchase that has no subscription of its own.
export function legacyOwnedSubscription(plans, entry, slotPlanId, slotSubId, kind) {
  if (!entry) return null;
  const own = String(entry.subscriptionId || "").trim();
  if (own) return own;
  if (kind !== "membership") return null;
  const slot = String(slotSubId || "").trim();
  if (!slot) return null;
  const list = Array.isArray(plans) ? plans : [];
  if (list.some((item) => String(item?.subscriptionId || "").trim() === slot)) return null;
  const slotActives = list.filter((item) => item?.planId === slotPlanId && item?.status === "active");
  if (entry.planId === slotPlanId && entry.status === "active" && slotActives.length === 1) return slot;
  const unowned = list.filter((item) => item?.status === "active" && item?.planId && !String(item?.subscriptionId || "").trim());
  if (unowned.length === 1 && unowned[0] === entry) return slot;
  return null;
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

// The one name the business (the owner) goes by, in chat, texts and emails.
// Coach Chris picked "ONE Fitness | Coaching App" (Dec 27, 2026). Change it
// here only. The app's copy is kMarketplaceName in
// lib/core/utils/chat_channels.dart, and the database label is
// public.business_display_name().

export const OWNER_DISPLAY_NAME = "ONE Fitness | Coaching App";

/** Previous display names that still appear in stored settings and prefixes. */
export const LEGACY_BUSINESS_NAMES = [
  "ONE Fitness Marketplace",
  "One Fitness Marketplace",
  "The ONE Fitness Marketplace",
  "The ONE Fitness | Coaching App",
];

/** Empty values and the previous Marketplace names become the current name. */
export function resolvedBusinessName(configured) {
  const name = String(configured ?? "").trim();
  if (!name) return OWNER_DISPLAY_NAME;
  const lower = name.toLowerCase();
  if (lower === OWNER_DISPLAY_NAME.toLowerCase()) return OWNER_DISPLAY_NAME;
  for (const legacy of LEGACY_BUSINESS_NAMES) {
    if (lower === legacy.toLowerCase()) return OWNER_DISPLAY_NAME;
  }
  return name;
}

/** Prefix on every automatic text the business sends. */
export const SMS_PREFIX = `${OWNER_DISPLAY_NAME}: `;

/** Sign-off line on plain-text emails. */
export const EMAIL_SIGNOFF = `— ${OWNER_DISPLAY_NAME}`;

const LEGACY_SMS_PREFIXES = ["ONE Fitness Marketplace:", "ONE Fitness Market:"];

/** Adds the business prefix once. A text that already starts with it is left alone. */
export function businessText(text) {
  const body = String(text ?? "").trim();
  if (body.startsWith(SMS_PREFIX.trim()) || body.startsWith(`${OWNER_DISPLAY_NAME}:`)) return body;
  for (const prefix of LEGACY_SMS_PREFIXES) {
    if (body.startsWith(prefix)) {
      const rest = body.slice(prefix.length).trim();
      return rest ? `${SMS_PREFIX}${rest}` : `${OWNER_DISPLAY_NAME}:`;
    }
  }
  return `${SMS_PREFIX}${body}`;
}

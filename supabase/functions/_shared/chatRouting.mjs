// The messaging rules, in one place, with no database and no Twilio.
//
// The inbound text handler and the app-send texter both use these functions.
// test/chat_routing.test.mjs walks the scenarios Coach Chris asked for.
// Keep the wording of the business name identical to the app:
// "ONE Fitness | Coaching App". Older messages may still carry the
// previous "ONE Fitness Marketplace" prefix.

import { OWNER_DISPLAY_NAME, SMS_PREFIX } from "./businessName.mjs";
import {
  INVITE_SMS_BODY,
  INVITE_YES_CONFIRMATION,
  inviteConsentRecord,
  isInviteYes,
  staffClientSmsAction,
} from "./smsInvite.mjs";

export {
  INVITE_SMS_BODY,
  INVITE_SMS_VERSION,
  INVITE_YES_CONFIRMATION,
  inviteConsentRecord,
  inviteEligible,
  isInviteYes,
  smsInviteEnabledFlag,
  staffClientSmsAction,
} from "./smsInvite.mjs";

export const WINDOW_MS = 6 * 60 * 60 * 1000;

export const BUSINESS_NAME = OWNER_DISPLAY_NAME;

// The App Store page is app_config.app_store_url. The live row may still
// hold the previous listing; this fallback is the Coaching App page.
// The Android app is not on Google Play yet, so app_config.play_store_url
// is empty and the text points Android phones at the website instead.
// The inbound handler reads both from app_config on every text; these
// are only the fallbacks.
export const APP_STORE_URL = "https://apps.apple.com/us/app/one-fitness-coaching-app/id6811959585";
export const PLAY_STORE_URL = "";
export const WEBSITE_URL = "https://www.onefitnessworkout.com";

export const HELP_TEXT =
  `${SMS_PREFIX}for help call (818) 223-7001 or email info@onefitnessworkout.com. ` +
  "Reply STOP to unsubscribe. Msg & data rates may apply.";

export const COACH_TEXTING_OFF_TEXT =
  `${SMS_PREFIX}Texting clients is turned off for your account, so this went to ${OWNER_DISPLAY_NAME} instead. Please message clients in the app.`;

const OPT_OUT = new Set(["STOP", "STOPALL", "CANCEL", "END", "QUIT", "UNSUBSCRIBE", "REVOKE", "OPTOUT"]);
const OPT_IN = new Set(["START", "UNSTOP", "JOIN"]);
const HELP = new Set(["HELP", "INFO"]);

export function coachNameKey(name) {
  const key = String(name || "").toLowerCase().replace(/\s+/g, "");
  return key || null;
}

/** Broadcast label for a saved message. Empty keeps the stored coach prefix. */
export function sanitizeBroadcastName(raw) {
  const cleaned = String(raw ?? "").replace(/[\r\n\t]+/g, " ").replace(/\s+/g, " ").trim();
  if (!cleaned) return "";
  return cleaned.length <= 40 ? cleaned : cleaned.slice(0, 40).trimEnd();
}

export function prefixBody(displayName, text) {
  const name = String(displayName || "").trim();
  const body = String(text || "");
  if (!name) return body;
  const prefix = `${name}:`;
  if (body.trimStart().startsWith(prefix)) return body;
  const trimmed = body.trim();
  if (!trimmed) return `${name}:`;
  return `${name}: ${trimmed}`;
}

export function businessNotice(senderName) {
  const name = String(senderName || "").trim() || "Someone";
  return `New message from ${name} in ${BUSINESS_NAME}.`;
}

export function unknownSenderLabel(phone) {
  const digits = String(phone || "").replace(/\D/g, "");
  const tail = digits.slice(-4);
  return tail ? `a new number ending ${tail}` : "a new number";
}

/** Only real https links are used. A placeholder or blank falls back. */
function realLink(value, fallback) {
  const text = String(value ?? "").trim();
  return /^https:\/\/\S+$/.test(text) ? text : fallback;
}

export function leadReply({ appStoreUrl, playStoreUrl } = {}) {
  const apple = realLink(appStoreUrl, APP_STORE_URL);
  const play = realLink(playStoreUrl, PLAY_STORE_URL);
  const android = play ? `Google Play: ${play}` : `Android: ${WEBSITE_URL}`;
  return (
    `Hey, we see you're not a ${BUSINESS_NAME} client yet! Create your profile so we can help you further. ` +
    `iPhone: ${apple}\n${android}`
  );
}

export function windowOpen(lastActivityAt, now) {
  if (lastActivityAt == null) return false;
  const at = typeof lastActivityAt === "number" ? lastActivityAt : new Date(lastActivityAt).getTime();
  if (Number.isNaN(at)) return false;
  const age = now - at;
  return age >= 0 && age < WINDOW_MS;
}

/** Whole message is a keyword, ignoring spaces and punctuation. "Yes" is a reply, not an opt-in. */
export function keywordKind(body) {
  const keyword = String(body || "").trim().toUpperCase().replace(/[^A-Z]/g, "");
  if (!keyword) return null;
  if (HELP.has(keyword)) return "help";
  if (OPT_OUT.has(keyword)) return "stop";
  if (OPT_IN.has(keyword)) return "start";
  return null;
}

/**
 * @returns {{id: string, coachName: string} | null}
 * Clients are never candidates. An @ that matches nobody is ignored.
 * The longest coach name wins, so Coach Christina beats Coach Chris.
 */
export function matchCoachTag(body, coaches) {
  const list = (coaches || [])
    .filter((c) => c && c.role === "coach")
    .map((c) => ({ id: c.id, coachName: c.coachName || c.displayName || "", key: coachNameKey(c.coachName || c.displayName) }))
    .filter((c) => c.key)
    .sort((a, b) => b.key.length - a.key.length || a.key.localeCompare(b.key));
  const source = String(body || "");
  for (let i = 0; i < source.length; i++) {
    if (source[i] !== "@") continue;
    const after = coachNameKey(source.slice(i + 1));
    for (const coach of list) {
      if (after.startsWith(coach.key)) return { id: coach.id, coachName: coach.coachName };
    }
  }
  return null;
}

function personName(person) {
  return String(person?.displayName || person?.name || "").trim();
}

function firstToken(value) {
  return String(value || "").trim().split(/\s+/)[0].replace(/[^a-zA-Z'-]/g, "").toLowerCase();
}

function clientNameRows(clients) {
  return (clients || [])
    .filter((c) => c && c.role === "client")
    .map((c) => ({ id: c.id, name: personName(c), key: coachNameKey(personName(c)) }))
    .filter((c) => c.key);
}

function clientInitials(name) {
  const parts = String(name || "").trim().split(/\s+/).filter(Boolean);
  if (parts.length === 0) return "";
  if (parts.length === 1) return parts[0];
  const last = parts[parts.length - 1];
  return `${parts[0]} ${last[0].toUpperCase()}`;
}

/** Drop the leading @Name. The delivered text is only what follows. */
export function stripStaffClientTag(body, clientName) {
  const source = String(body || "").trim();
  if (!source.startsWith("@")) return source;
  const tokens = source.slice(1).trim().split(/\s+/).filter(Boolean);
  if (tokens.length === 0) return "";
  const nameKey = coachNameKey(clientName);
  if (!nameKey) return tokens.slice(1).join(" ");
  let consumed = 0;
  let built = "";
  while (consumed < tokens.length) {
    const next = coachNameKey(built + tokens[consumed]);
    if (!next) {
      consumed += 1;
      continue;
    }
    const first = consumed === 0;
    const prefixOk = first && (nameKey.startsWith(next) || firstToken(clientName).startsWith(firstToken(tokens[0])));
    if (next === nameKey || nameKey.startsWith(next) || prefixOk) {
      built = next;
      consumed += 1;
      if (built === nameKey) break;
      if (consumed < tokens.length && !nameKey.startsWith(coachNameKey(built + tokens[consumed]))) break;
      continue;
    }
    break;
  }
  if (consumed === 0) consumed = 1;
  return tokens.slice(consumed).join(" ");
}

/**
 * Staff SMS replies must start with @Name. Full name, first name, or a
 * unique prefix, case-insensitive.
 * @returns {{ status: "missing"|"ok"|"ambiguous"|"unknown", id?: string, name?: string, rest?: string, candidates?: {id: string, name: string, label: string}[], query?: string }}
 */
export function matchStaffClientTag(body, clients) {
  const source = String(body || "").trim();
  if (!source.startsWith("@")) return { status: "missing" };
  const afterRaw = source.slice(1);
  const afterKey = coachNameKey(afterRaw);
  const query = afterRaw.trim().split(/\s+/)[0] || "";
  if (!afterKey) return { status: "missing" };
  const list = clientNameRows(clients);

  const full = list
    .filter((c) => afterKey.startsWith(c.key))
    .sort((a, b) => b.key.length - a.key.length || a.key.localeCompare(b.key));
  let hit = null;
  if (full.length === 1) hit = full[0];
  else if (full.length > 1 && full[0].key.length > full[1].key.length) hit = full[0];
  else if (full.length > 1) {
    return {
      status: "ambiguous",
      query,
      candidates: full.map((c) => ({ id: c.id, name: c.name, label: clientInitials(c.name) })),
    };
  }

  if (!hit) {
    const firstKey = coachNameKey((afterRaw.trim().split(/\s+/)[0] || ""));
    const prefix = list.filter((c) =>
      (firstKey && (c.key.startsWith(firstKey) || firstToken(c.name).startsWith(firstToken(afterRaw))))
    );
    if (prefix.length === 1) hit = prefix[0];
    else if (prefix.length > 1) {
      return {
        status: "ambiguous",
        query,
        candidates: prefix.map((c) => ({ id: c.id, name: c.name, label: clientInitials(c.name) })),
      };
    }
  }

  if (!hit) return { status: "unknown", query };
  return {
    status: "ok",
    id: hit.id,
    name: hit.name,
    rest: stripStaffClientTag(source, hit.name),
  };
}

/**
 * A coach or the owner naming a client. Full name is case-insensitive.
 * A first name or a shorter piece matches only when one client fits.
 * Staff SMS uses matchStaffClientTag, which also requires the @ at the start.
 * @returns {{id: string, name: string} | null}
 */
export function matchClientTag(body, clients) {
  const list = clientNameRows(clients);
  const source = String(body || "");
  for (let i = 0; i < source.length; i++) {
    if (source[i] !== "@") continue;
    const afterRaw = source.slice(i + 1);
    const afterKey = coachNameKey(afterRaw);
    if (!afterKey) continue;
    const full = list
      .filter((c) => afterKey.startsWith(c.key))
      .sort((a, b) => b.key.length - a.key.length || a.key.localeCompare(b.key));
    if (full.length === 1) return { id: full[0].id, name: full[0].name };
    if (full.length > 1 && full[0].key.length > full[1].key.length) {
      return { id: full[0].id, name: full[0].name };
    }
    if (full.length > 1) return null;
    const prefix = list.filter((c) => c.key.startsWith(afterKey));
    if (prefix.length === 1) return { id: prefix[0].id, name: prefix[0].name };
    if (prefix.length > 1) return null;
    const firstName = list.filter((c) => firstToken(c.name) === firstToken(afterRaw));
    if (firstName.length === 1) return { id: firstName[0].id, name: firstName[0].name };
  }
  return null;
}

/** iOS tapbacks we store as a like. Anything else returns null and is a normal text. */
export function parseTapback(body) {
  const text = String(body || "").trim();
  const loved = text.match(/^(Liked|Loved)\s+["“](.+)["”]$/i);
  if (loved) {
    return {
      reaction: loved[1].toLowerCase() === "loved" ? "heart" : "thumb",
      quote: loved[2],
    };
  }
  const reacted = text.match(/^Reacted\s+(.+?)\s+to\s+["“](.+)["”]$/i);
  if (!reacted) return null;
  const glyph = reacted[1].trim().toLowerCase();
  if (glyph.includes("👍") || glyph === "thumb" || glyph === "+1") {
    return { reaction: "thumb", quote: reacted[2] };
  }
  if (glyph.includes("❤") || glyph.includes("♥") || glyph === "heart") {
    return { reaction: "heart", quote: reacted[2] };
  }
  return null;
}

export function quoteMatches(storedBody, quote) {
  const q = String(quote || "").trim();
  if (!q) return false;
  const body = String(storedBody || "").trim();
  if (body === q) return true;
  const split = body.indexOf(": ");
  if (split !== -1 && body.slice(split + 2).trim() === q) return true;
  return body.endsWith(q);
}

/** Last 10 digits, or null when there are not enough digits to match. */
export function smsPhoneKey(raw) {
  const digits = String(raw || "").replace(/\D/g, "");
  if (digits.length < 7) return null;
  return digits.slice(-Math.min(10, digits.length));
}

/** Coach and owner. Clients are not staff, and neither is any other role. */
export function isStaffRole(role) {
  return role === "coach" || role === "owner";
}

/**
 * Several profiles can share a last-10. One match is used.
 * Several matches with exactly one client: that client (a coach must not
 * share a number with a client; if they do, the client wins and we say so).
 * Several staff profiles and no client: staff, preferring the owner.
 * Otherwise we do not guess.
 */
export function pickProfileForSms(matches) {
  const rows = matches || [];
  if (rows.length === 0) return null;
  if (rows.length === 1) return rows[0];
  const clients = rows.filter((row) => row.role === "client");
  if (clients.length === 1) return clients[0];
  const staff = rows.filter((row) => isStaffRole(row.role));
  if (clients.length === 0 && staff.length > 0) {
    return staff.find((row) => row.role === "owner") || staff[0];
  }
  return null;
}

/**
 * Who an inbound number belongs to.
 * Exactly one client keeps client behavior. Any owner/coach phone with no
 * unique client is staff, including a number saved on several staff profiles.
 */
export function classifySmsSender(matches) {
  const rows = matches || [];
  if (rows.length === 0) return { kind: "unknown", profile: null, matches: rows };
  const clients = rows.filter((row) => row.role === "client");
  if (clients.length === 1) return { kind: "client", profile: clients[0], matches: rows };
  if (clients.length > 1) return { kind: "unknown", profile: null, matches: rows };
  const staff = rows.filter((row) => isStaffRole(row.role));
  if (staff.length > 0) {
    const profile = staff.find((row) => row.role === "owner") || staff[0];
    return { kind: "staff", profile, matches: rows, staff };
  }
  if (rows.length === 1) return { kind: "member", profile: rows[0], matches: rows };
  return { kind: "unknown", profile: null, matches: rows };
}

export function staffNeedNamePrompt(recentFirstNames) {
  const names = [...new Set((recentFirstNames || []).map((n) => String(n || "").trim()).filter(Boolean))];
  const example = names[0] || "Matthew";
  let text = `Start your reply with @Name so we know who it's for (e.g. @${example} …).`;
  if (names.length > 1) text += ` Recent: ${names.join(", ")}.`;
  return text;
}

export function staffAmbiguousNamePrompt(candidates) {
  const labels = (candidates || []).map((c) => c.label || clientInitials(c.name)).filter(Boolean);
  if (labels.length === 0) return "That name matches more than one client. Reply with a clearer @Name.";
  return `That name matches more than one client. Reply with a clearer @Name: ${labels.join(", ")}.`;
}

export function staffUnknownNamePrompt(query) {
  const name = String(query || "").replace(/^@/, "").trim();
  return name ? `No client named ${name} was found.` : "No client with that name was found.";
}

export function staffSentConfirmation(clientName, asName) {
  const client = String(clientName || "").trim() || "the client";
  const who = String(asName || "").trim() || BUSINESS_NAME;
  return `Sent to ${client} as ${who}`;
}

function pairKey(a, b) {
  return [a, b].sort().join("|");
}

let _seq = 1;
function nextId(prefix) {
  _seq += 1;
  return `${prefix}-${_seq}`;
}

/**
 * Who a saved chat row should text.
 *
 * A client message keeps the staff route: the coach on the row, or null
 * when the row is Business Chat (the caller then uses the owner).
 * The owner or any coach texts the client, including an owner reply inside
 * a coach's thread, where trainer_id stays that coach and sender_id is the
 * owner. Consent and the invite hold are applied to that client afterwards.
 * Coach assignment is not read.
 */
export function smsRecipientId({ sender, clientId, trainerId } = {}) {
  const senderId = sender?.id ?? null;
  if (!senderId) return null;
  if (isStaffRole(sender?.role) && senderId !== clientId) return clientId ?? null;
  if (senderId === clientId) return trainerId ?? null;
  if (senderId !== trainerId) return trainerId ?? null;
  return clientId ?? null;
}

/**
 * Clients need sms_consent_at or clients.sms_opt_in.
 * A coach or the owner does not: a phone and not having opted out is enough.
 */
export function hasSmsConsent({ role, smsConsentAt, smsOptIn } = {}) {
  if (isStaffRole(role)) return true;
  return smsConsentAt != null || smsOptIn === true;
}

/**
 * Whether a person can be texted.
 * Staff: a phone number, and sms_opted_out is not true.
 * Clients: that, plus consent. No coach assignment is consulted.
 */
export function canText(person) {
  if (!person) return false;
  const phone = String(person.phone || "").trim();
  if (!phone || person.optedOut === true) return false;
  if (isStaffRole(person.role)) return true;
  return person.hasConsent === true;
}

/**
 * Why a person cannot be texted, in the words the sender sees under the
 * message. null when they can be. Never reveals the number.
 */
export function smsSkipReason(person) {
  if (!person) return "no mobile number";
  if (!String(person.phone || "").trim()) return "no mobile number";
  if (person.optedOut === true) return "replied STOP";
  if (isStaffRole(person.role)) return null;
  if (person.declined === true) return "turned texts off";
  if (person.hasConsent !== true) return "not opted in to texts";
  return null;
}

/** The text a tagged coach gets: the owner's words and which client it is about. */
export function tagNoticeText(body, clientName) {
  const name = String(clientName || "").trim();
  const text = String(body || "").trim();
  return name ? `${text} (re: ${name})` : text;
}

/** A client writing to a coach or the owner. The channel picker does not apply. */
export function clientToStaff(sender, recipient) {
  return sender?.role === "client" && isStaffRole(recipient?.role);
}

/**
 * SMS body for a row that is already saved.
 * Client to staff uses the conversation relay ("Name: text"). A body that
 * already starts with that name is left alone. An inbound text that landed
 * in Business Chat keeps the existing notice.
 */
export function savedMessageText({ sender, recipient, body, originChannel, routedTo, groupName }) {
  if (originChannel === "sms" && routedTo === "business") {
    return businessNotice(sender?.displayName);
  }
  if (clientToStaff(sender, recipient)) {
    return prefixBody(sender?.displayName, body);
  }
  const named = sanitizeBroadcastName(groupName);
  if (named) return prefixBody(named, body);
  return body;
}

/** Title and body for the staff push. Same words client-notify already uses. */
export function staffPushCopy(clientName, messageBody) {
  const name = String(clientName || "").trim() || "a client";
  const text = String(messageBody || "").trim().slice(0, 500);
  return {
    title: `New message from ${name}`,
    body: text || "New message",
  };
}

/**
 * In-memory gym used by the tests and mirrored by the text handler.
 * People: {id, role, displayName, coachName, phone, optedOut, hasConsent}
 */
export class ThreadBook {
  constructor(people) {
    this.people = new Map(people.map((p) => [p.id, {
      optedOut: false,
      hasConsent: false,
      declined: false,
      inviteSentAt: null,
      inviteText: null,
      phone: "",
      coachName: "",
      ...p,
    }]));
    this.conversations = new Map();
    this.messages = [];
    this.likes = [];
    this.outbox = [];
    this.leads = [];
    // Client messages texted to a staff phone. A later staff @Name reply
    // uses the newest row for that phone and client to pick the thread.
    this.forwards = [];
    // Owner @CoachName tags: clientId -> { coachId, openedAt }. For 6 hours
    // the client's untagged texts go to that coach (sms_reply_routes).
    this.replyRoutes = new Map();
    // app_config.app_store_url / play_store_url, for the lead reply.
    this.storeLinks = {};
    // Coaches whose "Text clients" switch is off. Their texts to the business
    // number are never relayed to a client.
    this.textingOff = new Set();
    // Matches app_config.sms_invite_enabled. Off until a test or the
    // server turns it on. No invite is queued while this is false.
    this.inviteEnabled = false;
  }

  person(id) {
    const found = this.people.get(id);
    if (!found) throw new Error(`unknown person ${id}`);
    return found;
  }

  coaches() {
    return [...this.people.values()].filter((p) => p.role === "coach");
  }

  clients() {
    return [...this.people.values()].filter((p) => p.role === "client");
  }

  /** The client this person messaged most recently inside the 6-hour window. */
  lastMessagedClient(personId, now) {
    for (const convo of this.activeConvos(personId, now)) {
      const otherId = convo.a === personId ? convo.b : convo.a;
      const other = this.people.get(otherId);
      if (other && other.role === "client") return other;
    }
    return null;
  }

  owner() {
    return [...this.people.values()].find((p) => p.role === "owner") || null;
  }

  canText(person) {
    return canText(person);
  }

  convoBetween(a, b) {
    return this.conversations.get(pairKey(a, b)) || null;
  }

  /**
   * Existing threads and saved messages, so a new text can see the window.
   * @param {{ conversations?: any[], messages?: any[], replyRoutes?: any[] }} [seedData]
   */
  seed({ conversations = [], messages = [], replyRoutes = [], forwards = [] } = {}) {
    for (const row of forwards) {
      if (row?.clientId) this.forwards.push(row);
    }
    for (const route of replyRoutes) {
      if (route?.clientId && route?.coachId) {
        this.replyRoutes.set(route.clientId, { coachId: route.coachId, openedAt: route.openedAt });
      }
    }
    for (const convo of conversations) {
      this.conversations.set(convo.key, {
        key: convo.key,
        a: convo.a,
        b: convo.b,
        lastActivityAt: convo.lastActivityAt ?? null,
        routedTo: convo.routedTo,
      });
    }
    for (const message of messages) this.messages.push(message);
  }

  ensureConvo(a, b) {
    const key = pairKey(a.id, b.id);
    const existing = this.conversations.get(key);
    if (existing) return existing;
    const routedTo = a.role === "owner" || b.role === "owner" ? "business" : "conversation";
    const created = { key, a: a.id, b: b.id, lastActivityAt: null, routedTo };
    this.conversations.set(key, created);
    return created;
  }

  bump(convo, now) {
    convo.lastActivityAt = now;
  }

  /**
   * The coach an owner tag points this client's replies to, or null.
   * The tag opens a fresh 6-hour window. It stops applying when the window
   * ends or when the client has newer activity in another thread.
   */
  taggedCoachFor(clientId, now) {
    const route = this.replyRoutes.get(clientId);
    if (!route || !windowOpen(route.openedAt, now)) return null;
    const coach = this.people.get(route.coachId);
    if (!coach || coach.role !== "coach") return null;
    const opened = typeof route.openedAt === "number" ? route.openedAt : Date.parse(route.openedAt);
    const coachKey = pairKey(clientId, coach.id);
    const newerElsewhere = [...this.conversations.values()].some((c) =>
      (c.a === clientId || c.b === clientId) && c.key !== coachKey && c.lastActivityAt != null && c.lastActivityAt > opened
    );
    return newerElsewhere ? null : coach;
  }

  activeConvos(personId, now) {
    return [...this.conversations.values()]
      .filter((c) => (c.a === personId || c.b === personId) && windowOpen(c.lastActivityAt, now))
      .sort((a, b) => b.lastActivityAt - a.lastActivityAt || a.key.localeCompare(b.key));
  }

  addMessage({ convo, sender, raw, at, channel, direction, routedTo, alreadyPrefixed = false }) {
    const body = alreadyPrefixed ? raw : prefixBody(sender.displayName, raw);
    const message = {
      id: nextId("msg"),
      conversationKey: convo.key,
      senderId: sender.id,
      body,
      raw,
      at,
      channel,
      direction,
      routedTo: routedTo || convo.routedTo,
    };
    this.messages.push(message);
    this.bump(convo, at);
    return message;
  }

  textPerson(person, body) {
    if (!this.canText(person)) return false;
    this.outbox.push({ toId: person.id, body, at: this.outbox.length });
    return true;
  }

  /**
   * App send. The message is in the shared thread.
   * A client writing a coach or the owner is always texted the prefixed
   * message. includeSms false is the in-app choice for everyone else,
   * including whether that client is texted back.
   */
  sendApp({ fromId, toId, text, now, includeSms = true }) {
    const from = this.person(fromId);
    const to = this.person(toId);
    const before = this.outbox.length;
    const convo = this.ensureConvo(from, to);
    const message = this.addMessage({
      convo,
      sender: from,
      raw: text,
      at: now,
      channel: "app",
      direction: "outbound",
    });
    this._relaySaved({ from, to, message, includeSms, now });

    if (from.role === "owner" && convo.routedTo === "business" && to.role === "client") {
      const tagged = matchCoachTag(text, this.coaches()) || matchCoachTag(message.body, this.coaches());
      if (tagged && tagged.id !== to.id && tagged.id !== from.id) {
        const coach = this.person(tagged.id);
        const coachThread = this.ensureConvo(to, coach);
        const copy = this.addMessage({
          convo: coachThread,
          sender: from,
          raw: message.body,
          at: now,
          channel: "app",
          direction: "outbound",
          routedTo: "conversation",
          alreadyPrefixed: true,
        });
        // The copy is in-app only, so the client is not texted twice.
        if (includeSms) this.textPerson(coach, tagNoticeText(copy.body, to.displayName));
        // The tag opens a fresh 6-hour window: the client's replies go to the coach.
        this.replyRoutes.set(to.id, { coachId: coach.id, openedAt: now });
      }
    }

    return { message, sms: this.outbox.slice(before) };
  }

  /**
   * Staff to a client follows the invite rules. Everyone else is texted
   * only when canText says so. A client writing staff still ignores the
   * channel picker.
   */
  _relaySaved({ from, to, message, includeSms, now }) {
    if (includeSms && isStaffRole(from.role) && to.role === "client") {
      const action = staffClientSmsAction(to, { inviteEnabled: this.inviteEnabled === true });
      if (action === "send") this.textPerson(to, message.body);
      else if (action === "invite") {
        this.outbox.push({ toId: to.id, body: INVITE_SMS_BODY, at: this.outbox.length, kind: "invite" });
        to.inviteSentAt = new Date(now).toISOString();
        to.inviteText = INVITE_SMS_BODY;
        message.smsPending = true;
      } else if (action === "hold" || action === "disabled") {
        message.smsPending = true;
      }
      return;
    }
    if (includeSms || clientToStaff(from, to)) this.textPerson(to, message.body);
    if (from.role === "client" && isStaffRole(to.role)) {
      this.recordForward({
        staffPhone: to.phone,
        staffProfileId: to.id,
        clientId: from.id,
        conversationKind: message.routedTo === "business" ? "business" : "coach",
        coachId: message.routedTo === "business" ? null : (to.role === "coach" ? to.id : null),
        at: message.at,
      });
    }
  }

  recordForward(row) {
    const staffPhone = smsPhoneKey(row.staffPhone);
    if (!staffPhone || !row.clientId) return;
    this.forwards.push({
      staffPhone,
      staffProfileId: row.staffProfileId || null,
      clientId: row.clientId,
      conversationId: row.conversationId || null,
      conversationKind: row.conversationKind === "coach" ? "coach" : "business",
      coachId: row.coachId || null,
      twilioSid: row.twilioSid || null,
      at: row.at ?? Date.now(),
    });
  }

  peopleOnPhone(phone) {
    const key = smsPhoneKey(phone);
    if (!key) return [];
    return [...this.people.values()].filter((p) => smsPhoneKey(p.phone) === key);
  }

  recentForwardNames(phone, now) {
    const key = smsPhoneKey(phone);
    if (!key) return [];
    const seen = new Set();
    const names = [];
    const rows = this.forwards
      .filter((row) => row.staffPhone === key && windowOpen(row.at, now))
      .sort((a, b) => b.at - a.at);
    for (const row of rows) {
      if (seen.has(row.clientId)) continue;
      seen.add(row.clientId);
      const client = this.people.get(row.clientId);
      const first = String(client?.displayName || client?.name || "").trim().split(/\s+/)[0];
      if (first) names.push(first);
    }
    return names;
  }

  lastForwardFor(phone, clientId) {
    const key = smsPhoneKey(phone);
    if (!key || !clientId) return null;
    const rows = this.forwards
      .filter((row) => row.staffPhone === key && row.clientId === clientId)
      .sort((a, b) => b.at - a.at);
    return rows[0] || null;
  }

  /**
   * Who the staff reply is posted as, and which thread it lands in.
   * Last forward to this phone for that client wins. Otherwise a coach
   * thread only when this phone belongs to exactly one coach and that
   * thread already exists. Else Business Chat.
   */
  staffReplyIdentity({ phone, clientId, staffMatches }) {
    const last = this.lastForwardFor(phone, clientId);
    if (last?.conversationKind === "coach" && last.coachId && this.people.get(last.coachId)?.role === "coach") {
      return { sender: this.person(last.coachId), kind: "coach" };
    }
    if (last?.conversationKind === "business") {
      const owner = this.owner();
      if (owner) return { sender: owner, kind: "business" };
    }
    const coaches = (staffMatches || []).filter((p) => p.role === "coach");
    if (coaches.length === 1) {
      const coach = this.people.get(coaches[0].id);
      if (coach && this.convoBetween(clientId, coach.id)) {
        return { sender: coach, kind: "coach" };
      }
    }
    const owner = this.owner();
    return owner ? { sender: owner, kind: "business" } : null;
  }

  likeApp({ userId, messageId, reaction, now }) {
    const message = this.messages.find((m) => m.id === messageId);
    if (!message) throw new Error("message missing");
    const convo = this.conversations.get(message.conversationKey);
    const beforeActivity = convo.lastActivityAt;
    const beforeOutbox = this.outbox.length;
    this.likes.push({
      messageId,
      userId,
      reaction,
      source: "app",
      at: now,
      channel: "app",
      direction: "outbound",
      routedTo: message.routedTo,
    });
    if (convo.lastActivityAt !== beforeActivity) throw new Error("a like moved the window");
    return { likes: this.likesFor(messageId), sms: this.outbox.slice(beforeOutbox), lastActivityAt: convo.lastActivityAt };
  }

  likesFor(messageId) {
    return this.likes.filter((like) => like.messageId === messageId);
  }

  newestMatch(conversationKey, quote) {
    const hits = this.messages.filter((m) => m.conversationKey === conversationKey && quoteMatches(m.body, quote));
    hits.sort((a, b) => b.at - a.at);
    return hits[0] || null;
  }

  /**
   * A text to the business number.
   * Returns { kind, message, like, sms, twiml, routedTo }.
   */
  receiveSms({ fromId, text, now, phone }) {
    const before = this.outbox.length;
    const phoneMatches = phone ? this.peopleOnPhone(phone) : [];
    const idMatch = fromId && this.people.has(fromId) ? [this.person(fromId)] : [];
    const matches = phoneMatches.length > 0 ? phoneMatches : idMatch;
    const classified = classifySmsSender(matches);
    const resolvedId = classified.profile?.id || fromId || null;

    // STOP / HELP / START from a number we don't know: answer the keyword,
    // never the signup text. Twilio also blocks that number after STOP.
    const unknownKeyword = resolvedId ? null : keywordKind(text);
    if (unknownKeyword === "stop" || unknownKeyword === "start") {
      return { kind: unknownKeyword, twiml: null, sms: [], routedTo: null };
    }
    if (unknownKeyword === "help") {
      return { kind: "help", twiml: HELP_TEXT, sms: [], routedTo: null };
    }
    if (!resolvedId) {
      this.leads.push({
        phone: phone || "",
        body: text,
        at: now,
        channel: "sms",
        direction: "inbound",
        routedTo: "business",
      });
      const owner = this.owner();
      if (owner) this.textPerson(owner, businessNotice(unknownSenderLabel(phone)));
      return { kind: "lead", twiml: leadReply(this.storeLinks), sms: this.outbox.slice(before), routedTo: "business" };
    }

    const keyword = keywordKind(text);
    if (keyword === "stop") {
      for (const row of matches.length ? matches : [this.person(resolvedId)]) {
        const person = this.people.get(row.id);
        if (!person) continue;
        person.optedOut = true;
        person.hasConsent = false;
      }
      return { kind: "stop", twiml: null, sms: [], routedTo: null };
    }
    if (keyword === "help") {
      return { kind: "help", twiml: HELP_TEXT, sms: [], routedTo: null };
    }
    if (keyword === "start") {
      for (const row of matches.length ? matches : [this.person(resolvedId)]) {
        const person = this.people.get(row.id);
        if (!person) continue;
        person.optedOut = false;
        person.hasConsent = true;
      }
      return { kind: "start", twiml: null, sms: [], routedTo: null };
    }

    if (classified.kind === "staff") {
      return this._receiveStaffSms({
        text,
        now,
        phone: phone || classified.profile.phone,
        staffMatches: classified.staff || matches.filter((p) => isStaffRole(p.role)),
        before,
      });
    }

    const from = this.person(resolvedId);
    // YES accepts the invite. It is not a chat message. A client who already
    // agreed, or who never got an invite, is saying yes to a person.
    if (
      from.role === "client" &&
      isInviteYes(text) &&
      from.inviteSentAt &&
      from.optedOut !== true &&
      from.declined !== true &&
      from.hasConsent !== true
    ) {
      from.hasConsent = true;
      from.declined = false;
      return {
        kind: "invite-yes",
        twiml: null,
        confirmation: INVITE_YES_CONFIRMATION,
        consentText: inviteConsentRecord(from.inviteText || INVITE_SMS_BODY),
        sms: [],
        deliverHeld: true,
        routedTo: null,
      };
    }

    const tap = parseTapback(text);
    if (tap) {
      const active = this.activeConvos(from.id, now);
      const convo = active[0];
      const hit = convo ? this.newestMatch(convo.key, tap.quote) : null;
      if (hit) {
        const activity = convo.lastActivityAt;
        this.likes.push({
          messageId: hit.id,
          userId: from.id,
          reaction: tap.reaction,
          source: "sms_tapback",
          at: now,
          channel: "sms",
          direction: "inbound",
          routedTo: hit.routedTo,
        });
        return {
          kind: "like",
          like: this.likes.at(-1),
          message: hit,
          sms: [],
          windowReset: convo.lastActivityAt !== activity,
          lastActivityAt: convo.lastActivityAt,
          routedTo: hit.routedTo,
        };
      }
    }

    const blockedCoach = from.role === "coach" && this.textingOff.has(from.id);
    if (from.role !== "coach") {
      const tagged = matchCoachTag(text, this.coaches());
      if (tagged && tagged.id !== from.id) {
        const coach = this.person(tagged.id);
        return this._deliverInbound(from, coach, text, now, "tag", before);
      }
      if (from.role === "client") {
        const routed = this.taggedCoachFor(from.id, now);
        if (routed) return this._deliverInbound(from, routed, text, now, "owner-tag", before);
      }
    }

    const active = this.activeConvos(from.id, now).filter((convo) => {
      if (!blockedCoach) return true;
      const other = this.people.get(convo.a === from.id ? convo.b : convo.a);
      return other?.role !== "client";
    });
    if (active.length > 0) {
      const convo = active[0];
      const otherId = convo.a === from.id ? convo.b : convo.a;
      const delivered = this._deliverInbound(from, this.person(otherId), text, now, "active", before);
      if (blockedCoach) delivered.twiml = COACH_TEXTING_OFF_TEXT;
      return delivered;
    }

    const owner = this.owner();
    if (!owner || owner.id === from.id) {
      this.leads.push({
        phone: from.phone || phone || "",
        body: text,
        at: now,
        channel: "sms",
        direction: "inbound",
        routedTo: "business",
        senderId: from.id,
      });
      return { kind: "business", message: null, sms: [], twiml: null, routedTo: "business" };
    }
    const delivered = this._deliverInbound(from, owner, text, now, "fallthrough", before);
    if (blockedCoach) delivered.twiml = COACH_TEXTING_OFF_TEXT;
    return delivered;
  }

  _deliverInbound(from, to, text, now, how, before) {
    const convo = this.ensureConvo(from, to);
    const message = this.addMessage({
      convo,
      sender: from,
      raw: text,
      at: now,
      channel: "sms",
      direction: "inbound",
    });
    if (how === "fallthrough") {
      this.textPerson(to, businessNotice(from.displayName));
    } else {
      this.textPerson(to, message.body);
    }
    if (from.role === "client" && isStaffRole(to.role)) {
      this.recordForward({
        staffPhone: to.phone,
        staffProfileId: to.id,
        clientId: from.id,
        conversationKind: message.routedTo === "business" ? "business" : "coach",
        coachId: message.routedTo === "business" ? null : (to.role === "coach" ? to.id : (from.role === "coach" ? from.id : null)),
        at: now,
      });
    }
    return {
      kind: how,
      message,
      sms: this.outbox.slice(before),
      twiml: null,
      routedTo: message.routedTo,
      conversationKey: convo.key,
    };
  }

  _staffPrompt(kind, twiml, before) {
    return { kind, message: null, sms: this.outbox.slice(before), twiml, routedTo: null };
  }

  /**
   * Staff SMS: never a lead, never the signup text, never an AI/booking
   * reply. A client message is sent only when the text starts with @Name.
   */
  _receiveStaffSms({ text, now, phone, staffMatches, before }) {
    const tap = parseTapback(text);
    if (tap) {
      for (const staff of staffMatches) {
        const active = this.activeConvos(staff.id, now);
        const convo = active[0];
        const hit = convo ? this.newestMatch(convo.key, tap.quote) : null;
        if (hit) {
          const activity = convo.lastActivityAt;
          this.likes.push({
            messageId: hit.id,
            userId: staff.id,
            reaction: tap.reaction,
            source: "sms_tapback",
            at: now,
            channel: "sms",
            direction: "inbound",
            routedTo: hit.routedTo,
          });
          return {
            kind: "like",
            like: this.likes.at(-1),
            message: hit,
            sms: [],
            windowReset: convo.lastActivityAt !== activity,
            lastActivityAt: convo.lastActivityAt,
            routedTo: hit.routedTo,
          };
        }
      }
    }

    const tagged = matchStaffClientTag(text, this.clients());
    if (tagged.status === "missing") {
      return this._staffPrompt("staff-need-name", staffNeedNamePrompt(this.recentForwardNames(phone, now)), before);
    }
    if (tagged.status === "ambiguous") {
      return this._staffPrompt("staff-ambiguous", staffAmbiguousNamePrompt(tagged.candidates), before);
    }
    if (tagged.status !== "ok") {
      return this._staffPrompt("staff-unknown", staffUnknownNamePrompt(tagged.query), before);
    }
    if (!tagged.rest) {
      return this._staffPrompt("staff-need-name", staffNeedNamePrompt(this.recentForwardNames(phone, now)), before);
    }

    const identity = this.staffReplyIdentity({ phone, clientId: tagged.id, staffMatches });
    if (!identity) {
      return this._staffPrompt("staff-unknown", staffUnknownNamePrompt(tagged.query), before);
    }
    if (identity.sender.role === "coach" && this.textingOff.has(identity.sender.id)) {
      return this._staffPrompt("staff-texting-off", COACH_TEXTING_OFF_TEXT, before);
    }

    const client = this.person(tagged.id);
    const delivered = this._deliverInbound(identity.sender, client, tagged.rest, now, "staff-reply", before);
    const asName = identity.kind === "coach" ? identity.sender.displayName : BUSINESS_NAME;
    delivered.twiml = staffSentConfirmation(client.displayName, asName);
    delivered.asName = asName;
    delivered.clientName = client.displayName;
    return delivered;
  }
}

/**
 * Staff messages held for SMS, oldest first, in the same wording a live
 * send would have used. who must be "trainer". The sender name is the
 * coach name already on the row.
 */
export function heldStaffTexts(rows) {
  return (rows || [])
    .filter((row) => row && row.smsPending === true && row.who === "trainer")
    .slice()
    .sort((a, b) => (a.at || 0) - (b.at || 0) || String(a.id).localeCompare(String(b.id)))
    .map((row) => ({
      id: row.id,
      body: savedMessageText({
        sender: row.sender,
        recipient: row.recipient,
        body: row.body,
        originChannel: row.originChannel || "app",
        routedTo: row.routedTo || "conversation",
        groupName: row.groupName,
      }),
    }));
}

/**
 * What the app-send texter should send for a row that is already saved.
 * @param {{ sender: any, recipient: any, body: string, originChannel?: string, routedTo?: string, coaches?: any[], includeSms?: boolean, groupName?: any, inviteEnabled?: boolean, trainerId?: string | null }} input
 */
export function planTextsForSavedMessage({ sender, recipient, body, originChannel, routedTo, coaches, includeSms = true, groupName, inviteEnabled = false, trainerId = null }) {
  const sms = [];
  const passAlong = [];
  let clientSms = null;
  let invite = null;
  let hold = false;
  const staffToClient = Boolean(includeSms && isStaffRole(sender?.role) && recipient?.role === "client");
  if (staffToClient) {
    // Never reads primary_trainer_id. The action only looks at consent,
    // opt-out, an in-app decline, a phone, whether the invite went out,
    // and the server flag that defaults to off.
    clientSms = staffClientSmsAction(recipient, { inviteEnabled });
    if (clientSms === "send") {
      sms.push({
        toId: recipient.id,
        body: savedMessageText({ sender, recipient, body, originChannel, routedTo, groupName }),
      });
    } else if (clientSms === "invite") {
      invite = { toId: recipient.id, body: INVITE_SMS_BODY };
      hold = true;
    } else if (clientSms === "hold" || clientSms === "disabled") {
      hold = true;
    }
  } else if ((includeSms || clientToStaff(sender, recipient)) && recipient && canText(recipient)) {
    // Client to staff ignores the channel picker. Staff to client still honors it.
    sms.push({
      toId: recipient.id,
      body: savedMessageText({ sender, recipient, body, originChannel, routedTo, groupName }),
    });
  }
  // The owner tagging a coach in a client's thread (Business Chat or another
  // coach's thread): copy it into the tagged coach's thread unless that is
  // already the thread, and open a 6-hour reply window to that coach.
  let replyRoute = null;
  if (sender.role === "owner" && recipient?.role === "client") {
    const tagged = matchCoachTag(body, coaches);
    if (tagged && tagged.id !== recipient.id && tagged.id !== sender.id) {
      replyRoute = { clientId: recipient.id, coachId: tagged.id };
      if (routedTo === "business" || (trainerId && trainerId !== tagged.id)) {
        passAlong.push({ coachId: tagged.id, clientId: recipient.id, body });
      }
    }
  }
  const skipReason = staffToClient && clientSms === "skip" ? smsSkipReason(recipient)
    : (!staffToClient && sms.length === 0 && (includeSms || clientToStaff(sender, recipient))) ? smsSkipReason(recipient) || "no mobile number"
    : null;
  return { sms, passAlong, clientSms, invite, hold, replyRoute, skipReason };
}

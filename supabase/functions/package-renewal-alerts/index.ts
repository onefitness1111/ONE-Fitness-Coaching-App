// @ts-nocheck
// package-renewal-alerts/index.ts
import { serve } from "https://deno.land/std@0.190.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

// _shared/sendEmail.ts
var TOKEN_HOST = "https://login.microsoftonline.com";
var GRAPH = "https://graph.microsoft.com/v1.0";
var cachedToken = null;
function emailFrom() {
  return Deno.env.get("EMAIL_FROM") || Deno.env.get("SMTP_USER") || "";
}
async function graphToken() {
  if (cachedToken && Date.now() < cachedToken.expiresAt) return cachedToken.value;
  const tenant = Deno.env.get("MS_TENANT_ID");
  const clientId = Deno.env.get("MS_CLIENT_ID");
  const clientSecret = Deno.env.get("MS_CLIENT_SECRET");
  if (!tenant || !clientId || !clientSecret) {
    throw new Error("MS_TENANT_ID / MS_CLIENT_ID / MS_CLIENT_SECRET are not configured as function secrets.");
  }
  const res = await fetch(`${TOKEN_HOST}/${tenant}/oauth2/v2.0/token`, {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      client_id: clientId,
      client_secret: clientSecret,
      scope: "https://graph.microsoft.com/.default",
      grant_type: "client_credentials"
    })
  });
  const body = await res.text();
  if (!res.ok) throw new Error(`Microsoft token request failed (${res.status}): ${body}`);
  const json = JSON.parse(body);
  cachedToken = { value: json.access_token, expiresAt: Date.now() + (json.expires_in - 60) * 1e3 };
  return cachedToken.value;
}
async function sendEmailOrThrow(to, subject, text, htmlOrAttachments) {
  const from = emailFrom();
  if (!from) throw new Error("No sender address configured (set EMAIL_FROM or SMTP_USER).");
  if (!to) throw new Error("No recipient given.");
  const html = typeof htmlOrAttachments === "string" ? htmlOrAttachments : void 0;
  const attachments = Array.isArray(htmlOrAttachments) ? htmlOrAttachments : [];
  const token = await graphToken();
  const res = await fetch(`${GRAPH}/users/${encodeURIComponent(from)}/sendMail`, {
    method: "POST",
    headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
    body: JSON.stringify({
      message: {
        subject,
        body: { contentType: html ? "HTML" : "Text", content: html || text },
        toRecipients: [{ emailAddress: { address: to } }],
        // Graph accepts inline file attachments up to 3 MB each.
        ...attachments.length ? {
          attachments: attachments.map((a) => ({
            "@odata.type": "#microsoft.graph.fileAttachment",
            name: a.name,
            contentType: a.contentType,
            contentBytes: a.base64
          }))
        } : {}
      },
      saveToSentItems: true
    })
  });
  if (!res.ok) throw new Error(`Microsoft Graph sendMail failed (${res.status}): ${await res.text()}`);
}
async function sendEmail(to, subject, text, htmlOrAttachments) {
  if (!to) return;
  try {
    await sendEmailOrThrow(to, subject, text, htmlOrAttachments);
  } catch (e) {
    console.error(`sendEmail: ${e instanceof Error ? e.message : String(e)}`);
  }
}

// _shared/pushErrors.mjs
function deadPushToken(status, bodyText) {
  let body = null;
  try {
    body = JSON.parse(String(bodyText || ""));
  } catch {
    body = null;
  }
  const error = body?.error || {};
  const details = Array.isArray(error.details) ? error.details : [];
  const codes = new Set(details.map((d) => String(d?.errorCode || "")).filter(Boolean));
  if (codes.has("UNREGISTERED")) return true;
  if (codes.has("THIRD_PARTY_AUTH_ERROR") || codes.has("QUOTA_EXCEEDED") || codes.has("UNAVAILABLE") || codes.has("INTERNAL")) return false;
  if (Number(status) === 404) return true;
  const message = String(error.message || "");
  if (Number(status) === 400 && codes.has("INVALID_ARGUMENT") && /registration token/i.test(message)) return true;
  if (Number(status) === 400 && /not a valid FCM registration token/i.test(message)) return true;
  return false;
}

// _shared/sendPush.ts
function base64UrlFromBytes(bytes) {
  let binary = "";
  for (let i = 0; i < bytes.length; i++) binary += String.fromCharCode(bytes[i]);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}
function pemToPkcs8(pem) {
  const b64 = pem.replace(/-----BEGIN PRIVATE KEY-----/, "").replace(/-----END PRIVATE KEY-----/, "").replace(/\s+/g, "");
  const binary = atob(b64);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
  return bytes.buffer;
}
async function getAccessToken(sa) {
  const now = Math.floor(Date.now() / 1e3);
  const header = { alg: "RS256", typ: "JWT" };
  const claims = {
    iss: sa.client_email,
    scope: "https://www.googleapis.com/auth/firebase.messaging",
    aud: "https://oauth2.googleapis.com/token",
    iat: now,
    exp: now + 3600
  };
  const enc = (obj) => base64UrlFromBytes(new TextEncoder().encode(JSON.stringify(obj)));
  const unsigned = `${enc(header)}.${enc(claims)}`;
  const key = await crypto.subtle.importKey(
    "pkcs8",
    pemToPkcs8(sa.private_key),
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["sign"]
  );
  const signature = await crypto.subtle.sign("RSASSA-PKCS1-v1_5", key, new TextEncoder().encode(unsigned));
  const jwt = `${unsigned}.${base64UrlFromBytes(new Uint8Array(signature))}`;
  const res = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({ grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer", assertion: jwt })
  });
  const data = await res.json();
  if (!res.ok || !data.access_token) throw new Error(`FCM auth failed: ${JSON.stringify(data)}`);
  return data.access_token;
}
async function withoutOptedOut(tokens) {
  const url = Deno.env.get("SUPABASE_URL");
  const key = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !key || tokens.length === 0) return tokens;
  try {
    const headers = { apikey: key, Authorization: `Bearer ${key}` };
    const list = tokens.map((t) => `"${t.replace(/"/g, "")}"`).join(",");
    const rows = await (await fetch(`${url}/rest/v1/device_tokens?select=token,profile_id&token=in.(${encodeURIComponent(list)})`, { headers })).json();
    const ids = [...new Set(rows.map((r) => r.profile_id))];
    if (ids.length === 0) return tokens;
    const muted = await (await fetch(`${url}/rest/v1/profiles?select=id&push_opt_in=eq.false&id=in.(${ids.join(",")})`, { headers })).json();
    if (!Array.isArray(muted) || muted.length === 0) return tokens;
    const mutedIds = new Set(muted.map((m) => m.id));
    const mutedTokens = new Set(rows.filter((r) => mutedIds.has(r.profile_id)).map((r) => r.token));
    return tokens.filter((t) => !mutedTokens.has(t));
  } catch (e) {
    console.error("sendPush: opt-out lookup failed:", e instanceof Error ? e.message : String(e));
    return tokens;
  }
}
async function removeDeadTokens(tokens) {
  const url = Deno.env.get("SUPABASE_URL");
  const key = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !key || tokens.length === 0) return;
  try {
    const list = tokens.map((t) => `"${t.replace(/"/g, "")}"`).join(",");
    const res = await fetch(`${url}/rest/v1/device_tokens?token=in.(${encodeURIComponent(list)})`, {
      method: "DELETE",
      headers: { apikey: key, Authorization: `Bearer ${key}`, Prefer: "return=minimal" }
    });
    if (!res.ok) console.error(`sendPush: dead token cleanup failed (${res.status})`);
    else console.log(`sendPush: removed ${tokens.length} dead device token(s)`);
  } catch (e) {
    console.error("sendPush: dead token cleanup error:", e instanceof Error ? e.message : String(e));
  }
}
async function sendPush(allTokens, title, body, data) {
  const raw = Deno.env.get("FIREBASE_SERVICE_ACCOUNT_JSON");
  if (!raw || allTokens.length === 0) return;
  const tokens = await withoutOptedOut(allTokens);
  if (tokens.length === 0) return;
  let sa;
  try {
    sa = JSON.parse(raw);
  } catch {
    console.error("sendPush: FIREBASE_SERVICE_ACCOUNT_JSON is not valid JSON");
    return;
  }
  let accessToken;
  try {
    accessToken = await getAccessToken(sa);
  } catch (e) {
    console.error("sendPush: couldn't get an access token:", e instanceof Error ? e.message : String(e));
    return;
  }
  const dead = [];
  for (const token of tokens) {
    try {
      const res = await fetch(`https://fcm.googleapis.com/v1/projects/${sa.project_id}/messages:send`, {
        method: "POST",
        headers: { Authorization: `Bearer ${accessToken}`, "Content-Type": "application/json" },
        body: JSON.stringify({ message: { token, notification: { title, body }, data: data ?? {} } })
      });
      if (!res.ok) {
        const text = await res.text();
        if (deadPushToken(res.status, text)) {
          dead.push(token);
        } else {
          console.error(`sendPush: send failed for token \u2026${token.slice(-6)} (${res.status}): ${text}`);
        }
      }
    } catch (e) {
      console.error(`sendPush: send error for token \u2026${token.slice(-6)}:`, e instanceof Error ? e.message : String(e));
    }
  }
  await removeDeadTokens(dead);
}

// _shared/businessName.mjs
var OWNER_DISPLAY_NAME = "ONE Fitness | Coaching App";
var LEGACY_BUSINESS_NAMES = [
  "ONE Fitness Marketplace",
  "One Fitness Marketplace",
  "The ONE Fitness Marketplace",
  "The ONE Fitness | Coaching App"
];
function resolvedBusinessName(configured) {
  const name = String(configured ?? "").trim();
  if (!name) return OWNER_DISPLAY_NAME;
  const lower = name.toLowerCase();
  if (lower === OWNER_DISPLAY_NAME.toLowerCase()) return OWNER_DISPLAY_NAME;
  for (const legacy of LEGACY_BUSINESS_NAMES) {
    if (lower === legacy.toLowerCase()) return OWNER_DISPLAY_NAME;
  }
  return name;
}
var SMS_PREFIX = `${OWNER_DISPLAY_NAME}: `;
var EMAIL_SIGNOFF = `\u2014 ${OWNER_DISPLAY_NAME}`;
var LEGACY_SMS_PREFIXES = ["ONE Fitness Marketplace:", "ONE Fitness Market:"];
function businessText(text) {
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

// _shared/requestNotify.ts
async function notifyProfile(admin, profileId, title, body, alsoEmail, data) {
  if (!profileId) return;
  try {
    const { data: rows } = await admin.from("device_tokens").select("token").eq("profile_id", profileId);
    const tokens = (rows || []).map((r) => r.token).filter(Boolean);
    await sendPush(tokens, title, body, data);
  } catch (e) {
    console.error("request push failed:", e instanceof Error ? e.message : String(e));
  }
  if (!alsoEmail) return;
  try {
    const { data: profile } = await admin.from("profiles").select("email, name").eq("id", profileId).maybeSingle();
    const email = String(profile?.email ?? "").trim();
    if (email) await sendEmail(email, title, `${body}

${EMAIL_SIGNOFF}`);
  } catch (e) {
    console.error("request email failed:", e instanceof Error ? e.message : String(e));
  }
}

// _shared/membershipRollover.mjs
function num(value) {
  if (value == null || value === "") return null;
  const n = Number(value);
  return Number.isFinite(n) ? Math.trunc(n) : null;
}
function planKind(plan) {
  return plan?.kind || plan?.data?.kind || "";
}
function planMaxSessions(plan) {
  const raw = plan?.maxSessions ?? plan?.data?.maxSessions;
  return Math.max(0, num(raw) ?? 0);
}
function baseSessionAllowance(plan, enrollment, month, legacy) {
  let base = planMaxSessions(plan);
  let override = num(enrollment?.maxSessionsOverride);
  let overrideMonth = enrollment?.maxSessionsOverrideMonth || null;
  if (override == null && legacy?.applies) {
    override = num(legacy.value);
    overrideMonth = legacy.month || null;
  }
  if (override != null) {
    const stale = planKind(plan) === "membership" && !!overrideMonth && overrideMonth !== month;
    if (!stale) base = Math.max(0, override);
  }
  return base;
}
function sessionAllowance(plan, enrollment, month, legacy) {
  let base = baseSessionAllowance(plan, enrollment, month, legacy);
  if (planKind(plan) === "membership" && enrollment?.rolloverMonth === month) {
    base += Math.max(0, num(enrollment.rolloverSessions) ?? 0);
  }
  return base;
}

// _shared/packageRenewal.ts
var RENEW_DISCOUNT_AT = 8;
var RENEW_FULL_AT = 2;
var RENEW_PERCENT = 5;
var RENEW_PERCENT_MIN = 1;
var RENEW_PERCENT_MAX = 50;
var RENEW_SESSIONS_MIN = 3;
var RENEW_SESSIONS_MAX = 99;
var DEFAULT_RENEWAL_OFFER = {
  enabled: true,
  percent: RENEW_PERCENT,
  sessionsLeft: RENEW_DISCOUNT_AT
};
function wholeInRange(value, min, max) {
  if (typeof value !== "number" || !Number.isInteger(value)) return null;
  if (value < min || value > max) return null;
  return value;
}
function renewalOfferFromSettings(data) {
  const root = data && typeof data === "object" ? data : null;
  const raw = root?.packageRenewal;
  if (!raw || typeof raw !== "object") return { ...DEFAULT_RENEWAL_OFFER };
  const row = raw;
  return {
    enabled: typeof row.enabled === "boolean" ? row.enabled : true,
    percent: wholeInRange(row.percent, RENEW_PERCENT_MIN, RENEW_PERCENT_MAX) ?? RENEW_PERCENT,
    sessionsLeft: wholeInRange(row.sessionsLeft, RENEW_SESSIONS_MIN, RENEW_SESSIONS_MAX) ?? RENEW_DISCOUNT_AT
  };
}
function renewalDiscountCents(priceCents, percent = RENEW_PERCENT) {
  if (priceCents <= 0) return 0;
  const rate = wholeInRange(percent, RENEW_PERCENT_MIN, RENEW_PERCENT_MAX) ?? RENEW_PERCENT;
  return Math.round(priceCents * rate / 100);
}
function renewalOffer(remaining, maxSessions, priceCents, forfeited, alreadyRenewed, config = DEFAULT_RENEWAL_OFFER) {
  const settings = {
    enabled: config.enabled !== false,
    percent: wholeInRange(config.percent, RENEW_PERCENT_MIN, RENEW_PERCENT_MAX) ?? RENEW_PERCENT,
    sessionsLeft: wholeInRange(config.sessionsLeft, RENEW_SESSIONS_MIN, RENEW_SESSIONS_MAX) ?? RENEW_DISCOUNT_AT
  };
  if (alreadyRenewed || priceCents <= 0 || maxSessions <= 0 || remaining >= maxSessions) return "none";
  if (remaining <= RENEW_FULL_AT) return "full";
  if (settings.enabled && remaining <= settings.sessionsLeft && !forfeited) return "discount";
  return "none";
}
function renewalDiscountTitle(percent) {
  return `Renew now at ${percent}% off`;
}
function renewalDiscountBody(name, remaining, percent) {
  return `Your ${name} has ${remaining} sessions left. Renew now and the price is ${percent}% off. If you skip this, that discount is gone for this package.`;
}
function effectivePackageMax(plan, enrollment, todayMonth, legacy) {
  return sessionAllowance(plan, enrollment, todayMonth, legacy ?? null);
}

// _shared/planVisibility.mjs
function planStatus(plan) {
  const raw = String(plan?.status ?? "").trim().toLowerCase();
  if (raw === "active" || raw === "ghost" || raw === "archived") return raw;
  if (plan?.archived === true) return "archived";
  return "active";
}

// package-renewal-alerts/index.ts
var CORS_HEADERS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type, x-cron-secret"
};
function pacificMonth() {
  const iso = new Intl.DateTimeFormat("en-CA", { timeZone: "America/Los_Angeles", year: "numeric", month: "2-digit" }).format(/* @__PURE__ */ new Date());
  return iso.slice(0, 7);
}
function activePackages(plansJson, planById) {
  const list = Array.isArray(plansJson) ? plansJson : [];
  const active = list.filter((e) => e && e.status === "active" && e.planId);
  active.sort((a, b) => String(a.startDate || "").localeCompare(String(b.startDate || "")));
  const seen = /* @__PURE__ */ new Set();
  const out = [];
  for (const e of active) {
    const planId = String(e.planId);
    const plan = planById.get(planId);
    if (!plan || plan.kind !== "package" || planStatus(plan) === "archived") continue;
    const start = String(e.startDate || "").slice(0, 10);
    if (!/^\d{4}-\d{2}-\d{2}$/.test(start)) continue;
    const index = list.indexOf(e);
    const entryKey = String(e.entryId || "").trim() || `legacy:${planId}:${start}:${index}`;
    if (seen.has(entryKey)) continue;
    seen.add(entryKey);
    out.push({ planId, start, plan, enrollment: e, entryKey });
  }
  return out;
}
export async function handlePackageRenewalAlerts(req) {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS_HEADERS });
  try {
    const url = Deno.env.get("SUPABASE_URL") ?? "";
    const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
    const admin = createClient(url, serviceKey);
    const cron = req.headers.get("x-cron-secret");
    const { data: secretRow, error: secretErr } = await admin.rpc("cron_vault_secret");
    if (secretErr) console.error("cron vault read failed");
    const expected = typeof secretRow === "string" ? secretRow : "";
    const cronOk = expected.length > 0 && cron === expected;
    let onlyClient = null;
    if (!cronOk) {
      const authed = createClient(url, Deno.env.get("SUPABASE_ANON_KEY") ?? "", {
        global: { headers: { Authorization: req.headers.get("Authorization") ?? "" } }
      });
      const { data: { user } } = await authed.auth.getUser();
      if (!user) throw new Error("Not signed in.");
      const { data: profile } = await admin.from("profiles").select("role").eq("id", user.id).maybeSingle();
      if (profile?.role === "client") onlyClient = user.id;
      else if (profile?.role !== "owner") throw new Error("Not allowed.");
    }
    const { data: settingsRow, error: settingsErr } = await admin.from("platform_settings").select("data").eq("id", "global").maybeSingle();
    if (settingsErr) throw new Error("Couldn't read the renewal offer.");
    const renewalConfig = renewalOfferFromSettings(settingsRow?.data);
    let clientQuery = admin.from("clients").select("profile_id, membership_plan_id, plans, session_count_override, session_count_override_month");
    if (onlyClient) clientQuery = clientQuery.eq("profile_id", onlyClient);
    const { data: clientRows, error: clientErr } = await clientQuery;
    if (clientErr) throw clientErr;
    const { data: planRows, error: planErr } = await admin.from("membership_plans").select("id, data");
    if (planErr) throw planErr;
    const planById = /* @__PURE__ */ new Map();
    for (const row of planRows || []) {
      if (row?.id && row.data) planById.set(String(row.id), row.data);
    }
    const ids = (clientRows || []).map((c) => c.profile_id).filter(Boolean);
    if (ids.length === 0) {
      return new Response(JSON.stringify({ ok: true, sent: 0, offers: [] }), {
        headers: { ...CORS_HEADERS, "Content-Type": "application/json" }
      });
    }
    const { data: noticeRows, error: noticeErr } = await admin.from("client_notices").select("id, client_id, kind, plan_id, enrollment_start, entry_key, forfeited, dismissed_at").in("client_id", ids).in("kind", ["package_discount", "package_full"]);
    if (noticeErr) throw noticeErr;
    const { data: paidRows, error: paidErr } = await admin.from("package_renewal_charges").select("client_id, plan_id, enrollment_start, entry_key").in("client_id", ids).eq("status", "succeeded");
    if (paidErr) throw paidErr;
    const month = pacificMonth();
    let sent = 0;
    const offers = [];
    for (const client of clientRows || []) {
      const clientId = String(client.profile_id || "");
      if (!clientId) continue;
      for (const held of activePackages(client.plans, planById)) {
        const max = effectivePackageMax(held.plan, held.enrollment, month, {
          value: client.session_count_override == null ? null : Number(client.session_count_override),
          month: client.session_count_override_month ?? null,
          applies: client.membership_plan_id === held.planId
        });
        const entryKey = String(held.entryKey || held.enrollment?.entryId || "");
        const { data: counts, error: countErr } = await admin.rpc("session_entry_counts", { p_client: clientId });
        if (countErr) throw countErr;
        const entryCount = (counts || []).find((row) => row.plan_id === held.planId && row.entry_key === entryKey && String(row.enrollment_start || "").slice(0, 10) === held.start);
        const remaining = entryCount ? Math.max(0, Number(entryCount.sessions_left ?? 0)) : Math.max(0, max);
        // At 0 the used-up notice is sent by session-low-alerts.
        if (remaining === 0) continue;
        const { data: otherSessions, error: otherErr } = await admin.rpc("client_has_other_sessions", { p_client: clientId, p_entry_key: entryCount?.entry_key || entryKey });
        if (otherErr) throw otherErr;
        if (otherSessions) continue;
        const price = Number(held.plan.priceCents || 0);
        const sameStart = (client.plans || []).filter((e) => e && e.planId === held.planId && String(e.startDate || "").slice(0, 10) === held.start).length;
        const notices = (noticeRows || []).filter((n) => n.client_id === clientId && n.plan_id === held.planId && String(n.enrollment_start || "").slice(0, 10) === held.start && (String(n.entry_key || "") === String(entryCount?.entry_key || entryKey || "") || (String(n.entry_key || "") === "" && sameStart === 1)));
        const forfeited = notices.some((n) => n.kind === "package_discount" && n.forfeited);
        const already = (paidRows || []).some(
          (p) => p.client_id === clientId && p.plan_id === held.planId && String(p.enrollment_start || "").slice(0, 10) === held.start
            && (String(p.entry_key || "") === String(entryCount?.entry_key || entryKey || "") || (String(p.entry_key || "") === "" && sameStart === 1))
        );
        const processing = await admin.rpc("session_entry_bank_processing", { p_client: clientId, p_entry: entryCount?.entry || held.enrollment });
        if (processing.error) throw processing.error;
        if (processing.data === true) continue;
        const offer = renewalOffer(remaining, max, price, forfeited, already, renewalConfig);
        if (offer === "none") continue;
        const kind = offer === "discount" ? "package_discount" : "package_full";
        const existing = notices.find((n) => n.kind === kind);
        const name = String(held.plan.name || "package");
        const percent = renewalConfig.percent;
        const off = offer === "discount" ? renewalDiscountCents(price, percent) : 0;
        const title = offer === "discount" ? renewalDiscountTitle(percent) : "Renew now";
        const body = offer === "discount" ? renewalDiscountBody(name, remaining, percent) : `Your ${name} has ${remaining} sessions left. Renew now to keep your sessions going.`;
        if (!existing) {
          const { error: insertErr } = await admin.from("client_notices").insert({
            client_id: clientId,
            kind,
            plan_id: held.planId,
            enrollment_start: held.start,
            entry_key: String(entryCount?.entry_key || entryKey || ""),
            title,
            body,
            forfeited: false
          });
          if (insertErr && insertErr.code !== "23505") {
            console.error("renewal notice insert failed");
            continue;
          }
          if (!insertErr) {
            await notifyProfile(admin, clientId, title, body, false, {
              type: kind,
              plan_id: String(held.planId),
              client_id: clientId
            });
            sent += 1;
          }
        }
        const dismissed = existing && existing.dismissed_at;
        if (!dismissed && (onlyClient === clientId || !onlyClient && cronOk)) {
          if (onlyClient === clientId) {
            offers.push({
              planId: held.planId,
              planName: name,
              enrollmentStart: held.start,
              entryKey: String(entryCount?.entry_key || entryKey || ""),
              offer,
              remaining,
              priceCents: price,
              chargeCents: price - off,
              ...offer === "discount" ? { discountPercent: percent } : {}
            });
          }
        }
      }
    }
    return new Response(JSON.stringify({ ok: true, sent, offers: onlyClient ? offers : [] }), {
      headers: { ...CORS_HEADERS, "Content-Type": "application/json" }
    });
  } catch (e) {
    const message = e instanceof Error ? e.message : "Could not check package renewals.";
    console.error("package-renewal-alerts failed");
    return new Response(JSON.stringify({ error: message }), {
      status: 400,
      headers: { ...CORS_HEADERS, "Content-Type": "application/json" }
    });
  }
}

if (import.meta.main) serve(handlePackageRenewalAlerts);

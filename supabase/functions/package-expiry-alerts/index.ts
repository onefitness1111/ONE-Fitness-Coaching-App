// Closes packages whose calendar end date has passed, then emails once.
//
// Proposed. Not deployed until the owner deploys this function.
// Apply 20261228233000_package_calendar_expiry.sql first.
// The hourly timer calls this with x-cron-secret. Nothing here is logged
// that contains an email address, a phone number, or a secret.
//
// Memberships are not expired. A package with no endsAt is not expired.
import { serve } from "https://deno.land/std@0.190.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { businessName, renderEmail } from "../_shared/emailTemplates.ts";
import { sendHtmlEmailOrThrow } from "../_shared/sendEmail.ts";
import {
  clientExpiryBody,
  clientExpirySubject,
  expiryEmailDue,
  ownerExpiryBody,
  ownerExpirySubject,
} from "../_shared/packageExpiry.mjs";

const CORS_HEADERS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type, x-cron-secret",
};

export async function handlePackageExpiryAlerts(req: Request): Promise<Response> {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS_HEADERS });

  const url = Deno.env.get("SUPABASE_URL") ?? "";
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
  const admin = createClient(url, serviceKey);

  try {
    const cron = req.headers.get("x-cron-secret");
    const { data: secretRow } = await admin.rpc("cron_vault_secret");
    const expected = typeof secretRow === "string" ? secretRow : "";
    if (!(expected.length > 0 && cron === expected)) {
      return new Response(JSON.stringify({ error: "Not allowed." }), {
        status: 401,
        headers: { ...CORS_HEADERS, "Content-Type": "application/json" },
      });
    }

    const { error: expireErr } = await admin.rpc("expire_due_packages");
    if (expireErr) throw new Error("Couldn't close expired packages.");

    const { data: rows, error: readErr } = await admin
      .from("package_expiry_outbox")
      .select("client_id, plan_id, enrollment_start, plan_name, client_name, expired_on, sessions_remaining, client_email_sent_at, owner_email_sent_at");
    if (readErr) throw new Error("Couldn't read expiry notices.");

    const business = await businessName(admin);
    let sent = 0;
    for (const row of rows || []) {
      if (expiryEmailDue(row.client_email_sent_at)) {
        const ok = await sendClient(admin, row, business);
        if (ok) sent += 1;
      }
      if (expiryEmailDue(row.owner_email_sent_at)) {
        const ok = await sendOwners(admin, row, business);
        if (ok) sent += 1;
      }
    }

    return new Response(JSON.stringify({ ok: true, sent }), {
      headers: { ...CORS_HEADERS, "Content-Type": "application/json" },
    });
  } catch (e) {
    const message = e instanceof Error ? e.message : "Could not send package expiry notices.";
    console.error("package-expiry-alerts failed");
    return new Response(JSON.stringify({ error: message }), {
      status: 400,
      headers: { ...CORS_HEADERS, "Content-Type": "application/json" },
    });
  }
}

// deno-lint-ignore no-explicit-any
async function sendClient(admin: any, row: any, business: string): Promise<boolean> {
  const { data: claimed } = await admin
    .from("package_expiry_outbox")
    .update({ client_email_sent_at: new Date().toISOString() })
    .eq("client_id", row.client_id)
    .eq("plan_id", row.plan_id)
    .eq("enrollment_start", row.enrollment_start)
    .is("client_email_sent_at", null)
    .select("client_id")
    .maybeSingle();
  if (!claimed) return false;

  const { data: profile } = await admin.from("profiles").select("name, email").eq("id", row.client_id).maybeSingle();
  const email = String(profile?.email || "").trim();
  if (!email) return true;
  const first = String(profile?.name || "").trim().split(/\s+/)[0] || "there";
  const body = clientExpiryBody({
    firstName: first,
    planName: row.plan_name,
    expiredOn: row.expired_on,
    sessionsRemaining: row.sessions_remaining,
  });
  const { subject, html } = renderEmail({
    template: { key: "package_expired", enabled: true, subject: clientExpirySubject(row.plan_name), body },
    business,
    vars: {},
  });
  try {
    await sendHtmlEmailOrThrow(email, subject, html);
    return true;
  } catch (_) {
    await admin
      .from("package_expiry_outbox")
      .update({ client_email_sent_at: null })
      .eq("client_id", row.client_id)
      .eq("plan_id", row.plan_id)
      .eq("enrollment_start", row.enrollment_start);
    console.error("package expiry client email failed");
    return false;
  }
}

// deno-lint-ignore no-explicit-any
async function sendOwners(admin: any, row: any, business: string): Promise<boolean> {
  const { data: claimed } = await admin
    .from("package_expiry_outbox")
    .update({ owner_email_sent_at: new Date().toISOString() })
    .eq("client_id", row.client_id)
    .eq("plan_id", row.plan_id)
    .eq("enrollment_start", row.enrollment_start)
    .is("owner_email_sent_at", null)
    .select("client_id")
    .maybeSingle();
  if (!claimed) return false;

  const { data: owners } = await admin.from("profiles").select("email").eq("role", "owner");
  const body = ownerExpiryBody({
    clientName: row.client_name,
    planName: row.plan_name,
    expiredOn: row.expired_on,
    sessionsRemaining: row.sessions_remaining,
  });
  const { subject, html } = renderEmail({
    template: { key: "package_expired_owner", enabled: true, subject: ownerExpirySubject(row.plan_name), body },
    business,
    vars: {},
  });
  try {
    for (const owner of owners || []) {
      const email = String(owner.email || "").trim();
      if (!email) continue;
      await sendHtmlEmailOrThrow(email, subject, html);
    }
    return true;
  } catch (_) {
    await admin
      .from("package_expiry_outbox")
      .update({ owner_email_sent_at: null })
      .eq("client_id", row.client_id)
      .eq("plan_id", row.plan_id)
      .eq("enrollment_start", row.enrollment_start);
    console.error("package expiry owner email failed");
    return false;
  }
}

if (import.meta.main) serve(handlePackageExpiryAlerts);

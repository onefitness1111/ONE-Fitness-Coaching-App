// Warns the client 7 days before a package ends, 1 day before, and on the
// last usable day. Email plus push. The in-app card uses the same copy.
//
// Proposed. Not deployed until the owner deploys this function.
// Apply 20261230120000_package_expiry_warnings.sql first.
// The hourly timer calls this with x-cron-secret. The owner is not emailed.
// The next-morning expired notice stays on package-expiry-alerts.
import { serve } from "https://deno.land/std@0.190.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { businessName, renderEmail } from "../_shared/emailTemplates.ts";
import { notifyProfile } from "../_shared/requestNotify.ts";
import { sendHtmlEmailOrThrow } from "../_shared/sendEmail.ts";
import {
  packageExpiryWarningEmail,
  packageExpiryWarningTitle,
  warningSendDue,
} from "../_shared/packageExpiryWarnings.mjs";

const CORS_HEADERS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type, x-cron-secret",
};

export async function handlePackageExpiryWarnings(req: Request): Promise<Response> {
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

    const { error: queueErr } = await admin.rpc("queue_package_expiry_warnings");
    if (queueErr) throw new Error("Couldn't queue package expiry warnings.");

    const { data: rows, error: readErr } = await admin
      .from("package_expiry_warning_log")
      .select("client_id, plan_id, enrollment_start, kind, plan_name, ends_on, sessions_remaining, title, body, email_sent_at, push_sent_at");
    if (readErr) throw new Error("Couldn't read package expiry warnings.");

    const business = await businessName(admin);
    let sent = 0;
    for (const row of rows || []) {
      if (warningSendDue(row.push_sent_at)) {
        const ok = await sendPushOnce(admin, row);
        if (ok) sent += 1;
      }
      if (warningSendDue(row.email_sent_at)) {
        const ok = await sendEmailOnce(admin, row, business);
        if (ok) sent += 1;
      }
    }

    return new Response(JSON.stringify({ ok: true, sent }), {
      headers: { ...CORS_HEADERS, "Content-Type": "application/json" },
    });
  } catch (e) {
    const message = e instanceof Error ? e.message : "Could not send package expiry warnings.";
    console.error("package-expiry-warnings failed");
    return new Response(JSON.stringify({ error: message }), {
      status: 400,
      headers: { ...CORS_HEADERS, "Content-Type": "application/json" },
    });
  }
}

// deno-lint-ignore no-explicit-any
async function sendPushOnce(admin: any, row: any): Promise<boolean> {
  const { data: claimed } = await admin
    .from("package_expiry_warning_log")
    .update({ push_sent_at: new Date().toISOString() })
    .eq("client_id", row.client_id)
    .eq("plan_id", row.plan_id)
    .eq("enrollment_start", row.enrollment_start)
    .eq("kind", row.kind)
    .is("push_sent_at", null)
    .select("client_id")
    .maybeSingle();
  if (!claimed) return false;
  try {
    await notifyProfile(
      admin,
      row.client_id,
      row.title || packageExpiryWarningTitle(row.kind),
      row.body,
      false,
      {
        type: "package-expiry-warning",
        plan_id: String(row.plan_id),
        client_id: String(row.client_id),
        kind: String(row.kind),
      },
    );
    return true;
  } catch (_) {
    await admin
      .from("package_expiry_warning_log")
      .update({ push_sent_at: null })
      .eq("client_id", row.client_id)
      .eq("plan_id", row.plan_id)
      .eq("enrollment_start", row.enrollment_start)
      .eq("kind", row.kind);
    console.error("package expiry warning push failed");
    return false;
  }
}

// deno-lint-ignore no-explicit-any
async function sendEmailOnce(admin: any, row: any, business: string): Promise<boolean> {
  const { data: claimed } = await admin
    .from("package_expiry_warning_log")
    .update({ email_sent_at: new Date().toISOString() })
    .eq("client_id", row.client_id)
    .eq("plan_id", row.plan_id)
    .eq("enrollment_start", row.enrollment_start)
    .eq("kind", row.kind)
    .is("email_sent_at", null)
    .select("client_id")
    .maybeSingle();
  if (!claimed) return false;

  const { data: profile } = await admin.from("profiles").select("name, email").eq("id", row.client_id).maybeSingle();
  const email = String(profile?.email || "").trim();
  if (!email) return true;
  const first = String(profile?.name || "").trim().split(/\s+/)[0] || "there";
  const body = packageExpiryWarningEmail({
    firstName: first,
    kind: row.kind,
    planName: row.plan_name,
    endsAt: row.ends_on,
    sessionsLeft: row.sessions_remaining,
  });
  const { subject, html } = renderEmail({
    template: {
      key: "package_expiry_warning",
      enabled: true,
      subject: row.title || packageExpiryWarningTitle(row.kind),
      body,
    },
    business,
    vars: {},
  });
  try {
    await sendHtmlEmailOrThrow(email, subject, html);
    return true;
  } catch (_) {
    await admin
      .from("package_expiry_warning_log")
      .update({ email_sent_at: null })
      .eq("client_id", row.client_id)
      .eq("plan_id", row.plan_id)
      .eq("enrollment_start", row.enrollment_start)
      .eq("kind", row.kind);
    console.error("package expiry warning email failed");
    return false;
  }
}

if (import.meta.main) serve(handlePackageExpiryWarnings);

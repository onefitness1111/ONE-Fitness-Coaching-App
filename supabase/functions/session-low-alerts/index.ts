// Session alerts at 2 left and at 0.
//
// Proposed. Not deployed until you deploy this function.
// A timer calls it every hour with the header x-cron-secret set to the
// Vault secret apply_requests_cron. The password is not stored in this file.
//
// The database decides who is due and writes it once. This function sends
// that queue. Each channel is claimed in session_alert_deliveries before
// the send. A failed send is released for retry. The flag and the current
// balance are checked again immediately before each send.
import { serve } from "https://deno.land/std@0.190.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { businessName, loadTemplate, renderEmail } from "../_shared/emailTemplates.ts";
import { sendPush } from "../_shared/sendPush.ts";
import { sendHtmlEmailOrThrow } from "../_shared/sendEmail.ts";
import { smsClientIfOptedIn } from "../_shared/notifySms.ts";
import {
  emailTemplateKey,
  firstName,
  staffSessionAlert,
} from "../_shared/sessionLow.mjs";

const CORS_HEADERS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type, x-cron-secret",
};

type Job = {
  client_id: string;
  entry_key: string;
  plan_id: string;
  enrollment_start: string;
  cycle_key: string;
  threshold: string;
  plan_kind: string;
  plan_name: string;
  remaining: number;
  renewal_label: string | null;
  title: string;
  body: string;
  notify_client: boolean;
  skip_client_email: boolean;
};

export async function handleSessionLowAlerts(req: Request): Promise<Response> {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS_HEADERS });

  const url = Deno.env.get("SUPABASE_URL") ?? "";
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
  const admin = createClient(url, serviceKey);

  try {
    const cron = req.headers.get("x-cron-secret");
    const { data: secretRow, error: secretErr } = await admin.rpc("cron_vault_secret");
    if (secretErr) console.error("cron vault read failed");
    const expected = typeof secretRow === "string" ? secretRow : "";
    if (!(expected.length > 0 && cron === expected)) {
      return new Response(JSON.stringify({ error: "Not allowed." }), {
        status: 401,
        headers: { ...CORS_HEADERS, "Content-Type": "application/json" },
      });
    }

    const { data: flagRow, error: flagErr } = await admin.from("session_feature_flags").select("session_low_alerts_enabled, package_end_removal_enabled").eq("id", true).maybeSingle();
    if (flagErr || !flagRow) throw new Error("Couldn't read the session flags.");
    const alertsOn = flagRow.session_low_alerts_enabled === true;
    const removalOn = flagRow.package_end_removal_enabled === true;
    if (!alertsOn && !removalOn) {
      return new Response(JSON.stringify({ ok: true, sent: 0, stopped: true }), {
        headers: { ...CORS_HEADERS, "Content-Type": "application/json" },
      });
    }

    const { error: scanErr } = await admin.rpc("scan_session_alerts");
    if (scanErr) throw new Error("Couldn't check session counts.");
    if (!alertsOn) {
      return new Response(JSON.stringify({ ok: true, sent: 0, removal: removalOn }), {
        headers: { ...CORS_HEADERS, "Content-Type": "application/json" },
      });
    }

    const { data: claimed, error: claimErr } = await admin
      .from("session_alert_outbox")
      .select("client_id, entry_key, plan_id, enrollment_start, cycle_key, threshold, plan_kind, plan_name, remaining, renewal_label, title, body, notify_client, skip_client_email")
      .is("processed_at", null);
    if (claimErr) throw new Error("Couldn't claim session alerts.");

    const jobs = (claimed || []) as Job[];
    const business = await businessName(admin);
    let sent = 0;

    for (const job of jobs) {
      try {
        const stillOn = await admin.from("session_feature_flags").select("session_low_alerts_enabled").eq("id", true).maybeSingle();
        if (stillOn.error || stillOn.data?.session_low_alerts_enabled !== true) break;
        const counts = await admin.rpc("session_entry_counts", { p_client: job.client_id });
        if (counts.error) throw new Error("Couldn't recheck the session count.");
        const row = (counts.data || []).find((item: { entry_key?: string; entry?: { status?: string } }) => item.entry_key === job.entry_key);
        const left = row ? Number(row.sessions_left) : null;
        const stillDue = row?.entry?.status === "active" && (job.threshold === "0" ? left === 0 : left === 1 || left === 2);
        if (stillDue && job.threshold === "2") {
          const other = await admin.rpc("client_has_other_sessions", { p_client: job.client_id, p_entry_key: job.entry_key });
          if (other.error) throw new Error("Couldn't recheck other sessions.");
          if (other.data === true) continue;
        }
        if (stillDue && row?.entry) {
          const processing = await admin.rpc("session_entry_bank_processing", { p_client: job.client_id, p_entry: row.entry });
          if (processing.error) throw new Error("Couldn't recheck the bank payment.");
          if (processing.data === true) continue;
        }
        if (!stillDue) {
          await admin.from("session_alert_outbox").update({ processed_at: new Date().toISOString() })
            .eq("client_id", job.client_id).eq("entry_key", job.entry_key).eq("cycle_key", job.cycle_key).eq("threshold", job.threshold)
            .is("processed_at", null);
          continue;
        }
        await deliver(admin, job, business);
        const { error: doneErr } = await admin
          .from("session_alert_outbox")
          .update({ processed_at: new Date().toISOString() })
          .eq("client_id", job.client_id)
          .eq("entry_key", job.entry_key)
          .eq("cycle_key", job.cycle_key)
          .eq("threshold", job.threshold)
          .is("processed_at", null);
        if (doneErr) throw new Error("Couldn't mark the session alert sent.");
        sent += 1;
      } catch (e) {
        console.error("session alert send failed:", e instanceof Error ? e.message : String(e));
      }
    }

    return new Response(JSON.stringify({ ok: true, sent }), {
      headers: { ...CORS_HEADERS, "Content-Type": "application/json" },
    });
  } catch (e) {
    const message = e instanceof Error ? e.message : "Could not send session alerts.";
    console.error("session-low-alerts failed");
    return new Response(JSON.stringify({ error: message }), {
      status: 400,
      headers: { ...CORS_HEADERS, "Content-Type": "application/json" },
    });
  }
}

if (import.meta.main) serve(handleSessionLowAlerts);

// deno-lint-ignore no-explicit-any
async function pushClientOrThrow(admin: any, profileId: string, title: string, body: string, data: Record<string, string>) {
  const { data: rows, error } = await admin.from("device_tokens").select("token").eq("profile_id", profileId);
  if (error) throw new Error("Couldn't read the device tokens.");
  const tokens = (rows || []).map((r: { token: string }) => r.token).filter(Boolean);
  if (tokens.length === 0) return;
  const raw = Deno.env.get("FIREBASE_SERVICE_ACCOUNT_JSON");
  if (!raw) throw new Error("Push is not configured.");
  await sendPush(tokens, title, body, data, true);
}

function coachIdOf(row: unknown): string {
  if (typeof row === "string") return row;
  if (row && typeof row === "object") {
    for (const value of Object.values(row as Record<string, unknown>)) {
      if (typeof value === "string" && value.length > 0) return value;
    }
  }
  return "";
}

// deno-lint-ignore no-explicit-any
async function claimChannel(admin: any, job: Job, recipientId: string, channel: string): Promise<boolean> {
  const row = {
    client_id: job.client_id,
    entry_key: job.entry_key,
    cycle_key: job.cycle_key,
    threshold: job.threshold,
    channel,
    recipient_id: recipientId,
    status: "claimed",
  };
  const claimed = await admin.rpc("claim_session_alert_delivery", {
    p_client: job.client_id,
    p_entry: job.entry_key,
    p_cycle: job.cycle_key,
    p_threshold: job.threshold,
    p_channel: channel,
    p_recipient: recipientId,
  });
  if (!claimed.error) return claimed.data === true;
  const code = String((claimed.error as { code?: string }).code || "");
  const missing = code === "PGRST202" || code === "42883"
    || /Could not find the function/i.test(claimed.error.message || "");
  if (!missing) throw new Error("Couldn't claim the session alert.");
  const legacy = await admin.from("client_event_alerts").insert({
    kind: job.threshold === "0" ? "sessions-0" : "sessions-2",
    ref: `${job.entry_key || job.plan_id}|${job.cycle_key}|${channel}`,
    recipient_id: recipientId,
    caller_id: job.client_id,
  });
  if (!legacy.error) return true;
  if ((legacy.error as { code?: string }).code === "23505") return false;
  throw new Error("Couldn't claim the session alert.");
}

// deno-lint-ignore no-explicit-any
async function releaseChannel(admin: any, job: Job, recipientId: string, channel: string): Promise<void> {
  const updated = await admin.from("session_alert_deliveries")
    .update({ status: "retry", last_error: "send failed" })
    .eq("client_id", job.client_id)
    .eq("entry_key", job.entry_key)
    .eq("cycle_key", job.cycle_key)
    .eq("threshold", job.threshold)
    .eq("channel", channel)
    .eq("recipient_id", recipientId);
  if (!updated.error) return;
  await admin.from("client_event_alerts").delete()
    .eq("kind", job.threshold === "0" ? "sessions-0" : "sessions-2")
    .eq("ref", `${job.entry_key || job.plan_id}|${job.cycle_key}|${channel}`)
    .eq("recipient_id", recipientId);
}

// deno-lint-ignore no-explicit-any
async function markSent(admin: any, job: Job, recipientId: string, channel: string): Promise<void> {
  await admin.from("session_alert_deliveries")
    .update({ status: "sent", sent_at: new Date().toISOString() })
    .eq("client_id", job.client_id)
    .eq("entry_key", job.entry_key)
    .eq("cycle_key", job.cycle_key)
    .eq("threshold", job.threshold)
    .eq("channel", channel)
    .eq("recipient_id", recipientId);
}

// deno-lint-ignore no-explicit-any
async function deliver(admin: any, job: Job, business: string): Promise<void> {
  const { data: profile } = await admin.from("profiles").select("name, email").eq("id", job.client_id).maybeSingle();
  const { data: client } = await admin.from("clients").select("marketing_opt_out").eq("profile_id", job.client_id).maybeSingle();
  const name = String(profile?.name || "");
  const who = firstName(name);
  const email = String(profile?.email || "").trim();
  const optedOut = client?.marketing_opt_out === true;
  const data = {
    type: "sessions-low",
    client_id: job.client_id,
    plan_id: job.plan_id,
    threshold: job.threshold,
  };

  const notifyClient = job.notify_client !== false;
  const pushClient = notifyClient && !(job.plan_kind === "package" && job.threshold === "2");
    if (pushClient && await claimChannel(admin, job, job.client_id, "push")) {
    try {
      await pushClientOrThrow(admin, job.client_id, job.title, job.body, data);
      try {
        await markSent(admin, job, job.client_id, "push");
      } catch (_) {
        // The push already went out. Leave the claim in place so a retry cannot send it again.
      }
    } catch (e) {
      await releaseChannel(admin, job, job.client_id, "push");
      throw e;
    }
  }

  const sendEmail = notifyClient && !job.skip_client_email && !optedOut && email && await claimChannel(admin, job, job.client_id, "email");
  if (sendEmail) {
    const key = emailTemplateKey(job.plan_kind, job.threshold);
    const stored = await loadTemplate(admin, key);
    const template = stored && stored.enabled
      ? stored
      : stored && stored.enabled === false
        ? null
        : {
          key,
          enabled: true,
          subject: job.threshold === "0"
            ? (job.plan_kind === "membership" ? "Your sessions refill on {{renewal_date}}" : "Your {{plan_name}} is used up")
            : "{{sessions_left}} sessions left on {{plan_name}}",
          body: "Hi {{client_first_name}},\n\n{{message}}\n",
        };
    if (template) {
      const sessionsLeft = `${job.remaining} session${Number(job.remaining) === 1 ? "" : "s"}`;
      const { subject, html } = renderEmail({
        template,
        business,
        vars: {
          client_first_name: who === "A client" ? "there" : who,
          business_name: business,
          plan_name: job.plan_name,
          sessions_left: sessionsLeft,
          renewal_date: job.renewal_label || "your next renewal",
          message: job.body,
        },
      });
      try {
        await sendHtmlEmailOrThrow(email, subject, html);
        await markSent(admin, job, job.client_id, "email");
      } catch (e) {
        await releaseChannel(admin, job, job.client_id, "email");
        throw e;
      }
    }
  }

  if (notifyClient && job.threshold === "0" && await claimChannel(admin, job, job.client_id, "sms")) {
    try {
      await smsClientIfOptedIn(admin, job.client_id, `${job.title}. ${job.body}`, "sessions-low");
      await markSent(admin, job, job.client_id, "sms");
    } catch (e) {
      await releaseChannel(admin, job, job.client_id, "sms");
      throw e;
    }
  }

  const staffBody = staffSessionAlert({
    clientFirstName: who,
    planName: job.plan_name,
    threshold: job.threshold,
    kind: job.plan_kind,
    remaining: job.remaining,
    renewalLabel: job.renewal_label,
  });
  const staffTitle = job.threshold === "0" ? "Sessions used up" : "Sessions running low";

  const { data: owners } = await admin.from("profiles").select("id").eq("role", "owner");
  for (const owner of owners || []) {
    const id = String(owner.id || "");
    if (!id || !await claimChannel(admin, job, id, "owner")) continue;
    try {
      await pushClientOrThrow(admin, id, staffTitle, staffBody, data);
      await markSent(admin, job, id, "owner");
    } catch (e) {
      await releaseChannel(admin, job, id, "owner");
      throw e;
    }
  }

  const { data: coachIds, error: coachErr } = await admin.rpc("session_alert_coach_ids", { p_client: job.client_id });
  if (coachErr) throw new Error("Couldn't read the coaches for that alert.");
  const coaches = Array.isArray(coachIds) ? coachIds : [];
  for (const row of coaches) {
    const id = coachIdOf(row);
    if (!id || !await claimChannel(admin, job, id, "coach")) continue;
    try {
      await pushClientOrThrow(admin, id, staffTitle, staffBody, data);
      await markSent(admin, job, id, "coach");
    } catch (e) {
      await releaseChannel(admin, job, id, "coach");
      throw e;
    }
  }
}

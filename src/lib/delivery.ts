import "server-only";

import { emailConfig, escapeHtml, sendEmail } from "@/lib/email";
import { phoneConfig, sendPhoneMessage } from "@/lib/phone";
import { createAdminClient } from "@/lib/supabase/admin";
import type { Tables } from "@/types/database";

function siteUrl(): string {
  return (process.env.NEXT_PUBLIC_SITE_URL || "https://coldchain.lexconv.com").replace(/\/$/, "");
}

/** Queued body = message, blank line, app path (the path is always the last part). */
function splitBody(body: string): { message: string; link: string } {
  const cut = body.lastIndexOf("\n\n");
  const message = cut >= 0 ? body.slice(0, cut) : body;
  const path = cut >= 0 ? body.slice(cut + 2).trim() : "";
  const safePath = /^\/[^/]/.test(path) ? path : "/app/alerts";
  return { message, link: `${siteUrl()}${safePath}` };
}

/** Renders a queued delivery as an alert or daily-summary e-mail. */
export function renderAlertEmail(subject: string, body: string): { text: string; html: string } {
  const { message, link } = splitBody(body);
  const isSummary = link.endsWith("/app/reports");
  const isIncident = link.includes("/app/incidents/");
  const kicker = isSummary ? "ColdChain OS summary" : isIncident ? "ColdChain OS incident" : "ColdChain OS alert";
  const button = isSummary ? "Open reports" : isIncident ? "Open the incident" : "Open the alert";
  const footer = isSummary
    ? "You receive this because you manage a ColdChain OS team. Turn summaries off under Your account."
    : "You receive this because you are on a ColdChain OS team. Turn alert e-mails off under Your account.";
  const text = `${subject}\n\n${message}\n\n${button}: ${link}\n\n${footer}`;
  const html = `<!doctype html><html><body style="margin:0;padding:24px;background:#f5f7f8;font-family:Arial,Helvetica,sans-serif;color:#10202b">
<table role="presentation" width="100%" style="max-width:560px;margin:0 auto;background:#ffffff;border:1px solid #dce3e7;border-radius:12px">
<tr><td style="padding:24px">
<p style="margin:0 0 4px;font-size:13px;color:#4e5f6b">${kicker}</p>
<h1 style="margin:0 0 16px;font-size:20px;line-height:1.3">${escapeHtml(subject)}</h1>
<p style="margin:0 0 24px;font-size:15px;line-height:1.6;white-space:pre-line">${escapeHtml(message)}</p>
<a href="${escapeHtml(link)}" style="display:inline-block;background:#165e78;color:#ffffff;text-decoration:none;padding:12px 20px;border-radius:6px;font-size:15px">${button}</a>
<p style="margin:24px 0 0;font-size:12px;color:#6b7c87">${footer}</p>
</td></tr></table></body></html>`;
  return { text, html };
}

/** Short text for SMS / WhatsApp: the subject and a link. Phone bodies hold only the app path. */
export function renderPhoneText(subject: string, body: string): { text: string; title: string; link: string } {
  const { link } = splitBody(`x\n\n${body.trim()}`);
  const title = subject.slice(0, 120);
  return { text: `ColdChain OS: ${title}. ${link}`, title, link };
}

type Delivery = Tables<"notification_deliveries">;
type Outcome = { ok: true; id: string } | { ok: false; error: string; retry: boolean };

/**
 * Sends queued e-mails, SMS and WhatsApp messages. Safe to run from several
 * places at once: rows are claimed atomically in the database.
 */
export async function processDeliveries(limit = 50): Promise<{ sent: number; failed: number; skipped: number }> {
  const admin = createAdminClient();
  const { data, error } = await admin.rpc("claim_deliveries", { p_limit: limit });
  if (error) throw new Error(`claim_deliveries failed: ${error.message}`);
  // The function returns notification_deliveries rows (setof).
  const rows = (data ?? []) as unknown as Delivery[];

  const mail = emailConfig();
  const phone = phoneConfig();
  const result = { sent: 0, failed: 0, skipped: 0 };

  for (const row of rows) {
    let outcome: Outcome | null = null;
    let provider = "resend";

    if (row.channel === "email") {
      if (mail) {
        const subject = row.subject ?? "ColdChain OS alert";
        const { text, html } = renderAlertEmail(subject, row.body);
        outcome = await sendEmail(mail, { to: row.recipient, subject, text, html });
      }
    } else {
      provider = "twilio";
      const channel = row.channel === "whatsapp" ? "whatsapp" : "sms";
      const ready = phone && (channel === "whatsapp" ? phone.whatsappFrom : phone.smsFrom);
      if (phone && ready) {
        outcome = await sendPhoneMessage(phone, channel, row.recipient, renderPhoneText(row.subject ?? "Alert", row.body));
      }
    }

    if (!outcome) {
      await admin.from("notification_deliveries").update({ status: "provider_not_configured", provider: null }).eq("id", row.id);
      result.skipped += 1;
    } else if (outcome.ok) {
      await admin
        .from("notification_deliveries")
        .update({ status: "sent", provider, provider_message_id: outcome.id, sent_at: new Date().toISOString(), last_error: null })
        .eq("id", row.id);
      result.sent += 1;
    } else {
      const giveUp = !outcome.retry || row.attempts >= 5;
      await admin
        .from("notification_deliveries")
        .update({
          status: giveUp ? "failed" : "pending",
          provider,
          last_error: outcome.error,
          // back off: 1, 4, 9, 16 minutes
          scheduled_at: new Date(Date.now() + row.attempts * row.attempts * 60_000).toISOString(),
        })
        .eq("id", row.id);
      result.failed += 1;
    }
  }
  return result;
}

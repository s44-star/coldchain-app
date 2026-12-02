import "server-only";

/**
 * SMS and WhatsApp through Twilio (https://www.twilio.com). Each channel is
 * switched on by its own variables; without them deliveries are marked
 * "provider_not_configured" and nothing is sent.
 *
 * TWILIO_ACCOUNT_SID, TWILIO_AUTH_TOKEN      required for both
 * TWILIO_SMS_FROM                            sender number (+1…) or Messaging Service SID (MG…)
 * TWILIO_WHATSAPP_FROM                       e.g. whatsapp:+14155238886
 * TWILIO_WHATSAPP_CONTENT_SID                approved template (HX…) with {{1}} = alert, {{2}} = link;
 *                                            needed for messages outside a 24-hour chat window
 */
export type PhoneConfig = {
  sid: string;
  token: string;
  smsFrom: string | null;
  whatsappFrom: string | null;
  whatsappContentSid: string | null;
};

export function phoneConfig(): PhoneConfig | null {
  const sid = process.env.TWILIO_ACCOUNT_SID;
  const token = process.env.TWILIO_AUTH_TOKEN;
  if (!sid || !token) return null;
  return {
    sid,
    token,
    smsFrom: process.env.TWILIO_SMS_FROM || null,
    whatsappFrom: process.env.TWILIO_WHATSAPP_FROM || null,
    whatsappContentSid: process.env.TWILIO_WHATSAPP_CONTENT_SID || null,
  };
}

export async function sendPhoneMessage(
  config: PhoneConfig,
  channel: "sms" | "whatsapp",
  to: string,
  message: { text: string; title: string; link: string },
): Promise<{ ok: true; id: string } | { ok: false; error: string; retry: boolean }> {
  const form = new URLSearchParams();
  if (channel === "whatsapp") {
    const from = config.whatsappFrom!;
    form.set("From", from.startsWith("whatsapp:") ? from : `whatsapp:${from}`);
    form.set("To", `whatsapp:${to}`);
    if (config.whatsappContentSid) {
      form.set("ContentSid", config.whatsappContentSid);
      form.set("ContentVariables", JSON.stringify({ 1: message.title, 2: message.link }));
    } else {
      form.set("Body", message.text);
    }
  } else {
    const from = config.smsFrom!;
    form.set(from.startsWith("MG") ? "MessagingServiceSid" : "From", from);
    form.set("To", to);
    form.set("Body", message.text);
  }

  try {
    const response = await fetch(`https://api.twilio.com/2010-04-01/Accounts/${encodeURIComponent(config.sid)}/Messages.json`, {
      method: "POST",
      headers: {
        Authorization: `Basic ${Buffer.from(`${config.sid}:${config.token}`).toString("base64")}`,
        "Content-Type": "application/x-www-form-urlencoded",
      },
      body: form.toString(),
      signal: AbortSignal.timeout(10_000),
      cache: "no-store",
    });
    const body = (await response.json().catch(() => ({}))) as { sid?: string; message?: string; code?: number };
    if (response.ok && body.sid) return { ok: true, id: body.sid };
    return {
      ok: false,
      error: `${response.status} ${body.code ?? ""} ${body.message ?? ""}`.trim().slice(0, 500),
      retry: response.status === 429 || response.status >= 500,
    };
  } catch (error) {
    return { ok: false, error: String(error).slice(0, 500), retry: true };
  }
}

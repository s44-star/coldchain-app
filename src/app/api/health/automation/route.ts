import { NextResponse } from "next/server";
import { emailConfig, escapeHtml, sendEmail } from "@/lib/email";
import { isServerEnvConfigured } from "@/lib/env";
import { clientIp, rateLimit } from "@/lib/rate-limit";
import { createAdminClient } from "@/lib/supabase/admin";

export const dynamic = "force-dynamic";

type Check = { check: string; ok: boolean; details: string };

/**
 * Automation health for uptime monitors (UptimeRobot, Better Stack, …).
 * 200 = healthy, 503 = something is wrong. The public answer lists only the
 * names of failing checks. Each call also records state changes and e-mails
 * super admins once per change, so a stopped scheduler is noticed even though
 * the scheduler itself can no longer report it.
 */
export async function GET() {
  if (!isServerEnvConfigured()) return NextResponse.json({ status: "unconfigured" }, { status: 503 });
  if (!(await rateLimit(`health:${await clientIp()}`, 30, 60))) {
    return NextResponse.json({ status: "busy" }, { status: 429, headers: { "Retry-After": "60" } });
  }
  const admin = createAdminClient();

  const { data, error } = await admin.rpc("record_automation_health");
  if (error) {
    console.error("automation health check failed", error.message);
    return NextResponse.json({ status: "down", failing: ["database"] }, { status: 503, headers: { "Cache-Control": "no-store" } });
  }
  const checks = (data ?? []) as unknown as Check[];
  const failing = checks.filter((c) => !c.ok);

  try {
    await notifySuperAdmins(admin);
  } catch (e) {
    console.error("automation health notification failed", e);
  }

  return NextResponse.json(
    { status: failing.length ? "degraded" : "ok", failing: failing.map((c) => c.check), checked_at: new Date().toISOString() },
    { status: failing.length ? 503 : 200, headers: { "Cache-Control": "no-store" } },
  );
}

/** E-mails every super admin about health changes not yet reported. */
async function notifySuperAdmins(admin: ReturnType<typeof createAdminClient>) {
  const { data: events } = await admin
    .from("automation_health_events")
    .select("id, check_name, status, details, detected_at")
    .is("notified_at", null)
    .order("detected_at")
    .limit(20);
  if (!events?.length) return;

  const mail = emailConfig();
  const { data: admins } = await admin.from("platform_admins").select("user_id, profiles(email)");
  const recipients = (admins ?? [])
    .map((a) => {
      const p = a.profiles as { email: string } | { email: string }[] | null;
      return Array.isArray(p) ? p[0]?.email : p?.email;
    })
    .filter((e): e is string => Boolean(e));

  if (mail && recipients.length) {
    const failing = events.filter((e) => e.status === "failing");
    const subject = failing.length
      ? `[ColdChain OS] Automation problem: ${failing.map((e) => e.check_name.replace(/_/g, " ")).join(", ")}`
      : "[ColdChain OS] Automation recovered";
    const lines = events.map((e) => `${e.status === "failing" ? "FAILING" : "Recovered"}: ${e.check_name.replace(/_/g, " ")}. ${e.details ?? ""}`);
    const site = (process.env.NEXT_PUBLIC_SITE_URL || "https://coldchain.lexconv.com").replace(/\/$/, "");
    const text = `${lines.join("\n")}\n\nDetails: ${site}/admin/automation`;
    const html = `<p>${lines.map(escapeHtml).join("<br>")}</p><p><a href="${escapeHtml(`${site}/admin/automation`)}">Open the automation log</a></p>`;
    for (const to of recipients) {
      const sent = await sendEmail(mail, { to, subject, text, html });
      if (!sent.ok) console.error("health e-mail failed", sent.error);
    }
  }
  // Marked even without e-mail configured, so a later fix does not send a backlog.
  await admin
    .from("automation_health_events")
    .update({ notified_at: new Date().toISOString() })
    .in(
      "id",
      events.map((e) => e.id),
    );
}

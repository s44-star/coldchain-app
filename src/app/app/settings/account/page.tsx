import type { Metadata } from "next";
import { PageHeader } from "@/components/app/page-header";
import { Callout } from "@/components/ui/callout";
import { Panel, PanelBody, PanelHeader } from "@/components/ui/panel";
import { getAppContext } from "@/lib/auth/context";
import { adminMfaRequired, getMfaStatus } from "@/lib/auth/mfa";
import { PasswordForm, ProfileForm } from "./forms";
import { MfaPanel } from "./mfa-panel";

export const metadata: Metadata = { title: "Your account" };

export default async function AccountPage({ searchParams }: { searchParams: Promise<{ mfa?: string }> }) {
  const { mfa: reason } = await searchParams;
  const ctx = await getAppContext();
  const [mfa, { data: isAdmin }, { data: company }] = await Promise.all([
    getMfaStatus(ctx.supabase),
    ctx.supabase.from("platform_admins").select("user_id").eq("user_id", ctx.userId).maybeSingle(),
    ctx.supabase.from("companies").select("require_mfa_for_admins").eq("id", ctx.company.companyId).maybeSingle(),
  ]);
  const required =
    (Boolean(isAdmin) && adminMfaRequired()) || (Boolean(company?.require_mfa_for_admins) && (ctx.role === "owner" || ctx.role === "admin"));

  return (
    <>
      <PageHeader title="Your account" />
      {reason && !mfa.enrolled ? (
        <div className="mb-6">
          <Callout tone="warn" title="Set up two-step sign-in to continue">
            {reason === "admin"
              ? "The super admin panel requires two-step sign-in."
              : "Your company requires two-step sign-in for owners and admins."}{" "}
            It takes a minute with any authenticator app.
          </Callout>
        </div>
      ) : null}
      <div className="grid gap-6 lg:grid-cols-2">
        <Panel>
          <PanelHeader title="Details" />
          <PanelBody>
            <ProfileForm
              email={ctx.email}
              fullName={ctx.profile?.full_name ?? ""}
              phone={ctx.profile?.phone ?? ""}
              emailAlerts={ctx.profile?.email_alerts ?? true}
              dailySummary={ctx.profile?.daily_summary ?? true}
              weeklySummary={ctx.profile?.weekly_summary ?? true}
              monthlyReport={ctx.profile?.monthly_report ?? true}
              phoneChannel={ctx.profile?.phone_alert_channel ?? "whatsapp"}
            />
          </PanelBody>
        </Panel>
        <div className="grid content-start gap-6">
          <Panel>
            <PanelHeader title="Two-step sign-in and devices" />
            <PanelBody>
              <MfaPanel enrolled={mfa.enrolled} factorId={mfa.factorId} required={required} />
            </PanelBody>
          </Panel>
          <Panel>
            <PanelHeader title="Password" />
            <PanelBody>
              <PasswordForm />
            </PanelBody>
          </Panel>
        </div>
      </div>
    </>
  );
}
